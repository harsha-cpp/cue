import Foundation

enum AnswerProvider: String, CaseIterable, Identifiable, Codable, Sendable {
    case elevenLabs = "elevenlabs"
    case fireworks

    var id: Self { self }

    var title: String {
        switch self {
        case .elevenLabs: "ElevenLabs"
        case .fireworks: "Fireworks AI"
        }
    }
}

struct ProviderConfiguration: Codable, Equatable, Sendable {
    static let defaultFireworksModel = "accounts/fireworks/models/glm-5p3-flash"

    var apiKey: String = ""
    var agentID: String = ""
    var answerProvider: AnswerProvider?
    var fireworksAPIKey: String?
    var fireworksModel: String?

    var isEmpty: Bool {
        apiKey.isEmpty && agentID.isEmpty && answerProvider == nil &&
            fireworksAPIKey == nil && fireworksModel == nil
    }

    func selectedAnswerProvider(environment: [String: String] = ProcessInfo.processInfo.environment) -> AnswerProvider {
        if let answerProvider { return answerProvider }
        let savedKey = fireworksAPIKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return !savedKey.isEmpty || ProviderConfigurationStore.isManaged("FIREWORKS_API_KEY", environment: environment)
            ? .fireworks : .elevenLabs
    }

    static func validated(apiKey: String, agentID: String, answerProvider: AnswerProvider? = nil,
                          fireworksAPIKey: String? = nil, fireworksModel: String? = nil) throws -> Self {
        let key = try normalizedKey(apiKey, provider: "ElevenLabs")
        let fireworksKey = try normalizedKey(fireworksAPIKey ?? "", provider: "Fireworks")
        let agent = agentID.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = fireworksModel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard agent.isEmpty || agent.range(of: #"^[A-Za-z0-9_-]{1,180}$"#, options: .regularExpression) != nil else {
            throw CueError("The agent ID can contain letters, digits, underscores, and hyphens.")
        }
        guard model.isEmpty || isFireworksModel(model) else {
            throw CueError("Use a Fireworks model or deployment ID such as accounts/fireworks/models/glm-5p3-flash.")
        }
        return Self(apiKey: key, agentID: agent, answerProvider: answerProvider,
                    fireworksAPIKey: fireworksKey.isEmpty ? nil : fireworksKey,
                    fireworksModel: model.isEmpty ? nil : model)
    }

    static func isFireworksModel(_ model: String) -> Bool {
        model.utf8.count <= 256 && model.range(
            of: #"^accounts/[A-Za-z0-9_.-]+/(models|deployments)/[A-Za-z0-9_.-]+$"#,
            options: .regularExpression
        ) != nil
    }

    private static func normalizedKey(_ value: String, provider: String) throws -> String {
        let key = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard key.utf8.count <= 512, !key.unicodeScalars.contains(where: {
            CharacterSet.controlCharacters.contains($0) || CharacterSet.whitespacesAndNewlines.contains($0)
        }) else {
            throw CueError("Enter the \(provider) API key as a single line without spaces.")
        }
        return key
    }
}

struct ProviderConfigurationStore: Sendable {
    let fileURL: URL

    init(fileURL: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/CueDesk/providers.env")) {
        self.fileURL = fileURL
    }

    func loadForHelper(environment: [String: String] = ProcessInfo.processInfo.environment) throws -> ProviderConfiguration {
        let managedKey = Self.isManaged("ELEVENLABS_API_KEY", environment: environment)
        let managedAgent = Self.isManaged("ELEVENLABS_AGENT_ID", environment: environment)
        var configuration = try load()
        if managedKey { configuration.apiKey = "" }
        if managedAgent { configuration.agentID = "" }
        return configuration
    }

    func configureFireworksFromEnvironment(environment: [String: String] = ProcessInfo.processInfo.environment) throws -> String {
        let key = (environment["FIREWORKS_API_KEY"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw CueError("Set FIREWORKS_API_KEY before importing Fireworks settings.") }
        let previous = try load()
        let managedModel = environment["FIREWORKS_MODEL"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let model = managedModel.isEmpty
            ? previous.fireworksModel ?? ProviderConfiguration.defaultFireworksModel : managedModel
        let configuration = try ProviderConfiguration.validated(
            apiKey: previous.apiKey, agentID: previous.agentID, answerProvider: .fireworks,
            fireworksAPIKey: key, fireworksModel: model
        )
        try save(configuration)
        return model
    }

    static func isManaged(_ name: String, environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        !(environment[name] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func load() throws -> ProviderConfiguration {
        let contents: String
        do {
            contents = try String(contentsOf: fileURL, encoding: .utf8)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return ProviderConfiguration()
        } catch {
            throw CueError("CueDesk couldn’t read providers.env. Check Provider connections.")
        }
        var values: [String: String] = [:]
        for line in contents.split(whereSeparator: \.isNewline) {
            let field = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard field.count == 2, !field[0].hasPrefix("#") else { continue }
            values[String(field[0])] = String(field[1])
        }
        return try ProviderConfiguration.validated(
            apiKey: values["ELEVENLABS_API_KEY"] ?? "", agentID: values["ELEVENLABS_AGENT_ID"] ?? "",
            answerProvider: values["CUEDESK_ANSWER_PROVIDER"].flatMap(AnswerProvider.init(rawValue:)),
            fireworksAPIKey: values["FIREWORKS_API_KEY"], fireworksModel: values["FIREWORKS_MODEL"]
        )
    }

    func save(_ value: ProviderConfiguration) throws {
        let files = FileManager.default
        do {
            if value.isEmpty {
                if files.fileExists(atPath: fileURL.path) { try files.removeItem(at: fileURL) }
                return
            }
            let directory = fileURL.deletingLastPathComponent()
            try files.createDirectory(at: directory, withIntermediateDirectories: true,
                                      attributes: [.posixPermissions: 0o700])
            let fields: [(String, String?)] = [
                ("ELEVENLABS_API_KEY", value.apiKey),
                ("ELEVENLABS_AGENT_ID", value.agentID),
                ("CUEDESK_ANSWER_PROVIDER", value.answerProvider?.rawValue),
                ("FIREWORKS_API_KEY", value.fireworksAPIKey),
                ("FIREWORKS_MODEL", value.fireworksModel),
            ]
            let contents = fields.compactMap { name, setting in
                setting.flatMap { $0.isEmpty ? nil : "\(name)=\($0)\n" }
            }.joined()
            try Data(contents.utf8).write(to: fileURL, options: .atomic)
            try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        } catch {
            throw CueError("CueDesk couldn’t update its private providers.env file.")
        }
    }
}
