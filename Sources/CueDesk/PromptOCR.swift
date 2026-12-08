import AppKit
import ImageIO
import UniformTypeIdentifiers
import Vision

enum PromptOCR {
    private static let maxImageBytes = 25_000_000

    static func clipboardImage() throws -> Data {
        let clipboard = NSPasteboard.general
        for type in [NSPasteboard.PasteboardType.png, .tiff] {
            if let data = clipboard.data(forType: type) { return data }
        }
        throw CueError("Copy a screenshot first, or choose an image file.")
    }

    static func readImage(at url: URL) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize
            if let size, size > maxImageBytes { throw CueError("Choose an image smaller than 25 MB.") }
            return try recognize(Data(contentsOf: url))
        }.value
    }

    static func readImage(_ data: Data) async throws -> String {
        try await Task.detached(priority: .userInitiated) { try recognize(data) }.value
    }

    private static func recognize(_ data: Data) throws -> String {
        guard data.count <= maxImageBytes else { throw CueError("Choose an image smaller than 25 MB.") }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 5200
              ] as CFDictionary) else {
            throw CueError("The selected file could not be opened as an image.")
        }

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: image).perform([request])

        let observations = (request.results ?? []).sorted {
            $0.boundingBox.midY > $1.boundingBox.midY
        }
        var rows: [[VNRecognizedTextObservation]] = []
        for observation in observations {
            if let first = rows.last?.first,
               abs(first.boundingBox.midY - observation.boundingBox.midY) <
                min(first.boundingBox.height, observation.boundingBox.height) * 0.45 {
                rows[rows.count - 1].append(observation)
            } else {
                rows.append([observation])
            }
        }

        let text = rows.map { row in
            row.sorted { $0.boundingBox.minX < $1.boundingBox.minX }
                .compactMap { $0.topCandidates(1).first?.string }
                .joined(separator: " ")
        }.filter { !$0.isEmpty }.joined(separator: "\n")
        guard !text.isEmpty else { throw CueError("No text was found. Try a tighter or clearer selection.") }
        return text
    }
}

@MainActor
final class PromptRegionCapture: ObservableObject {
    private var process: Process?

    func recognizeSelection() async throws -> String? {
        guard process == nil else { return nil }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
            "CueDesk-" + UUID().uuidString, isDirectory: true
        )
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                               attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let image = folder.appendingPathComponent("selected-region.png")

        let capture = Process()
        capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        capture.arguments = ["-i", "-s", "-x", image.path]
        capture.standardOutput = FileHandle.nullDevice
        capture.standardError = FileHandle.nullDevice
        process = capture
        defer { process = nil }

        let status = try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int32, Error>) in
                capture.terminationHandler = { process in continuation.resume(returning: process.terminationStatus) }
                do { try capture.run() } catch { continuation.resume(throwing: error) }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel() }
        }
        try Task.checkCancellation()
        if FileManager.default.fileExists(atPath: image.path) { return try await PromptOCR.readImage(at: image) }
        if status != 0 && !CGPreflightScreenCaptureAccess() {
            throw CueError("Allow screen capture for CueDesk in Privacy & Security, or import a screenshot.")
        }
        // The native picker leaves no image when Escape cancels a selection.
        return nil
    }

    func cancel() {
        if let process, process.isRunning { process.terminate() }
    }
}
