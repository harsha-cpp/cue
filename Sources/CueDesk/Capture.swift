import AppKit
import AVFoundation
import CoreAudio

struct CueError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct AudioSource: Identifiable, Hashable {
    let id: String
    let name: String
    var processes: [AudioObjectID]
    static let system = AudioSource(id: "*", name: "All system audio", processes: [])
    /// The saved source value that asks CueDesk to find the call app itself.
    static let automaticID = ""
}

enum AudioDevices {
    static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        .init(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    static func integer(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32 {
        var property = address(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout.size(ofValue: value))
        _ = AudioObjectGetPropertyData(id, &property, 0, nil, &size, &value)
        return value
    }

    static var output: UInt32 {
        integer(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice)
    }

    static var input: UInt32 {
        integer(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice)
    }

    static func isPlaying(_ source: AudioSource) -> Bool {
        source.processes.contains { integer($0, kAudioProcessPropertyIsRunningOutput) != 0 }
    }

    static func sources() -> [AudioSource] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var property = address(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &property, 0, nil, &size) == noErr, size > 0 else { return [.system] }
        var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        let status = objects.withUnsafeMutableBytes { buffer in
            AudioObjectGetPropertyData(system, &property, 0, nil, &size, buffer.baseAddress!)
        }
        guard status == noErr else { return [.system] }
        var groups = [String: AudioSource]()
        for object in objects {
            let pid = pid_t(bitPattern: integer(object, kAudioProcessPropertyPID))
            guard pid > 0, pid != ProcessInfo.processInfo.processIdentifier,
                  let app = NSRunningApplication(processIdentifier: pid),
                  let url = app.bundleURL ?? app.executableURL,
                  let range = url.path.range(of: ".app/", options: .caseInsensitive)
                    ?? url.path.range(of: #"\.app$"#, options: [.regularExpression, .caseInsensitive]) else { continue }
            let appPath = String(url.path[..<range.lowerBound]) + ".app"
            let id = Bundle(path: appPath)?.bundleIdentifier ?? appPath
            let name = URL(fileURLWithPath: appPath).deletingPathExtension().lastPathComponent
            groups[id, default: AudioSource(id: id, name: name, processes: [])].processes.append(object)
        }
        return [.system] + groups.values.map { AudioSource(id: $0.id, name: $0.name, processes: $0.processes.sorted()) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

protocol AudioCapturing {
    func start(source: AudioSource) throws -> AsyncThrowingStream<Data, Error>
    func stop()
}

final class CallCapture: AudioCapturing {
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var proc: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "CueDesk.capture", qos: .userInitiated)
    private var pcmSource: LivePCMSource?

    func start(source: AudioSource) throws -> AsyncThrowingStream<Data, Error> {
        stop()
        guard source.id == "*" || !source.processes.isEmpty else { throw CueError("The selected app is unavailable. Refresh the source list.") }
        let description = source.id == "*"
            ? CATapDescription(monoGlobalTapButExcludeProcesses: [])
            : CATapDescription(monoMixdownOfProcesses: source.processes)
        description.name = "CueDesk call audio"
        description.uuid = UUID()
        description.isPrivate = true
        description.muteBehavior = .unmuted
        do {
            try check(AudioHardwareCreateProcessTap(description, &tap), "Open the audio source")
            var streamFormat = AudioStreamBasicDescription()
            var size = UInt32(MemoryLayout.size(ofValue: streamFormat))
            var address = AudioDevices.address(kAudioTapPropertyFormat)
            try check(AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &streamFormat), "Read the audio format")
            let spec: [String: Any] = [
                kAudioAggregateDeviceNameKey: "CueDesk input",
                kAudioAggregateDeviceUIDKey: UUID().uuidString,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString]]
            ]
            try check(AudioHardwareCreateAggregateDevice(spec as CFDictionary, &device), "Create the capture device")
            guard let input = AVAudioFormat(streamDescription: &streamFormat) else { throw CueError("Unsupported call audio format.") }
            let source = try LivePCMSource(format: input, overflow: "The audio connection fell behind. Resume to reconnect.")
            pcmSource = source
            try check(AudioDeviceCreateIOProcIDWithBlock(&proc, device, queue) { _, buffers, _, _, _ in
                guard buffers.pointee.mBuffers.mDataByteSize > 0, buffers.pointee.mBuffers.mData != nil,
                      let buffer = AVAudioPCMBuffer(pcmFormat: input, bufferListNoCopy: buffers) else { return }
                source.submit(buffer)
            }, "Prepare audio capture")
            try check(AudioDeviceStart(device, proc), "Start system audio. Check System Settings → Privacy & Security → Screen & System Audio Recording")
            return source.stream
        } catch { stop(); throw error }
    }

    func stop() {
        if let proc {
            AudioDeviceStop(device, proc)
            AudioDeviceDestroyIOProcID(device, proc)
        }
        proc = nil
        if device != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(device); device = 0 }
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap); tap = 0 }
        pcmSource?.finish()
        pcmSource = nil
    }

    deinit { stop() }
    private func check(_ status: OSStatus, _ operation: String) throws {
        if status != noErr { throw CueError("\(operation) failed (\(status)). Check the audio source and macOS capture permission.") }
    }
}
