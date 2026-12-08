import Foundation
import Darwin

// The UI receives a random capability for a loopback connection. Only the backend
// opens the vendor connections. The pipe lifetime ties the helper to this app.
actor LocalBackend {
    static let shared = LocalBackend(loadConfiguration: { try ProviderConfigurationStore().loadForHelper() })
    private struct Address: Decodable, Sendable { let port: UInt16; let token: String }
    private struct Service: Sendable {
        let process: Process
        let owner: Pipe
        let address: Address
    }
    private var service: Service?
    private var startup: (id: UUID, task: Task<Service, Error>)?
    private var generation = UUID()
    private let helper: URL
    private let loadConfiguration: @Sendable () throws -> ProviderConfiguration

    init(helper: URL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/CueDeskBackend"),
         loadConfiguration: @escaping @Sendable () throws -> ProviderConfiguration = { ProviderConfiguration() }) {
        self.helper = helper
        self.loadConfiguration = loadConfiguration
    }

    deinit { try? service?.owner.fileHandleForWriting.close() }

    func reloadConfiguration() {
        generation = UUID()
        startup?.task.cancel()
        startup = nil
        try? service?.owner.fileHandleForWriting.close()
        service = nil
    }

    func check() async throws {
        let address = try await connectionAddress()
        defer {
            try? service?.owner.fileHandleForWriting.close()
            service = nil
        }
        var endpoint = URLComponents()
        endpoint.scheme = "http"
        endpoint.host = "127.0.0.1"
        endpoint.port = Int(address.port)
        endpoint.path = "/health"
        guard let url = endpoint.url else { throw Self.launchError }
        var request = URLRequest(url: url, timeoutInterval: 4)
        request.setValue("Bearer " + address.token, forHTTPHeaderField: "Authorization")
        let (_, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 204 else {
            throw CueError("The local interview service failed its health check.")
        }
    }

    func socket(_ route: String, keyterms: [String] = [],
                language: TranscriptionLanguage = .english) async throws -> URLSessionWebSocketTask {
        let expectedGeneration = generation
        let address = try await connectionAddress()
        try Task.checkCancellation()
        guard generation == expectedGeneration else { throw CancellationError() }
        var endpoint = URLComponents()
        endpoint.scheme = "ws"
        endpoint.host = "127.0.0.1"
        endpoint.port = Int(address.port)
        endpoint.path = "/" + route
        if route == "transcription" {
            endpoint.queryItems = [URLQueryItem(name: "language_code", value: language.rawValue)]
                + keyterms.map { URLQueryItem(name: "keyterms", value: $0) }
            // Go's query parser interprets an unescaped plus as whitespace.
            endpoint.percentEncodedQuery = endpoint.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let url = endpoint.url else { throw CueError("The interview service address is invalid.") }
        var request = URLRequest(url: url)
        request.setValue("Bearer " + address.token, forHTTPHeaderField: "Authorization")
        let socket = URLSession.shared.webSocketTask(with: request)
        socket.resume()
        return socket
    }

    private func connectionAddress() async throws -> Address {
        try Task.checkCancellation()
        if let service, service.process.isRunning { return service.address }
        service = nil
        if startup == nil {
            let task = Task.detached(priority: .userInitiated) { [helper, loadConfiguration] in
                try Task.checkCancellation()
                let configuration = try loadConfiguration()
                try Task.checkCancellation()
                let ready = try Self.launch(helper: helper, configuration: configuration)
                if Task.isCancelled {
                    try? ready.owner.fileHandleForWriting.close()
                    throw CancellationError()
                }
                return ready
            }
            startup = (UUID(), task)
        }
        guard let attempt = startup else { throw Self.launchError }
        let expectedGeneration = generation
        defer { if startup?.id == attempt.id { startup = nil } }
        let ready = try await attempt.task.value
        guard generation == expectedGeneration else {
            try? ready.owner.fileHandleForWriting.close()
            throw CancellationError()
        }
        if startup?.id == attempt.id { service = ready }
        guard ready.process.isRunning else { throw Self.launchError }
        return ready.address
    }

    private static var launchError: CueError {
        CueError("The local interview service could not start. Reopen CueDesk and try again.")
    }

    private static func launch(helper: URL, configuration: ProviderConfiguration) throws -> Service {
        let task = Process()
        task.executableURL = helper
        let input = Pipe(), output = Pipe()
        task.standardInput = input
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        if !configuration.isEmpty {
            task.arguments = ["--configuration-pipe"]
            var data = try JSONEncoder().encode(configuration)
            data.append(10)
            guard data.count < 4096 else { throw launchError }
            // Queue the small record while the local read end is open. The pipe
            // remains open to tie the helper's lifetime to this process.
            try input.fileHandleForWriting.write(contentsOf: data)
        }
        do { try task.run() } catch { throw launchError }
        // Do not keep duplicate ends in the parent. EOF must reliably stop both peers.
        try? output.fileHandleForWriting.close()
        try? input.fileHandleForReading.close()
        let reader = output.fileHandleForReading
        defer { try? reader.close() }
        guard let bytes = readHandshake(from: reader.fileDescriptor),
              let result = try? JSONDecoder().decode(Address.self, from: bytes),
              result.port > 0, !result.token.isEmpty else {
            if task.isRunning { task.terminate() }
            throw launchError
        }
        return Service(process: task, owner: input, address: result)
    }

    private static func readHandshake(from descriptor: Int32) -> Data? {
        var pollFD = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
        var buffer = [UInt8](repeating: 0, count: 256)
        var received = Data()
        let deadline = DispatchTime.now().uptimeNanoseconds + 4_000_000_000
        while received.count < 1024 {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline else { return nil }
            let remainingMS = Int32((deadline - now + 999_999) / 1_000_000)
            let ready = poll(&pollFD, 1, remainingMS)
            if ready < 0, errno == EINTR { continue }
            guard ready > 0 else { return nil }
            let count = buffer.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, $0.count) }
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { return nil }
            let bytes = buffer.prefix(count)
            if let newline = bytes.firstIndex(of: 10) {
                received.append(contentsOf: bytes[..<newline])
                return received.count <= 1024 ? received : nil
            }
            received.append(contentsOf: bytes)
        }
        return nil
    }
}
