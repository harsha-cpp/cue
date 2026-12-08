import AVFoundation
import XCTest
@testable import CueDesk

final class AudioTransportTests: XCTestCase {
    func testPacketizerKeepsPCMInOrderAcrossSlicedAndOversizedCallbacks() {
        let size = AudioPacket.packetSize
        let source = Data((0..<(2 * size + 13)).map { UInt8(truncatingIfNeeded: $0) })
        var packetizer = AudioPacketizer()
        XCTAssertTrue(packetizer.append(source[0..<173]).isEmpty)
        let packets = packetizer.append(source[173..<source.count])
        XCTAssertEqual(packets, [source[0..<size], source[size..<(2 * size)]])
        XCTAssertEqual(packetizer.finish(), source[(2 * size)..<(source.count - 1)])
        XCTAssertNil(packetizer.finish())
    }

    func testCaptureQueueCapsOutstandingAudioAtEightHundredMilliseconds() async throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_800))
        buffer.frameLength = 4_800
        let samples = try XCTUnwrap(buffer.floatChannelData?[0])
        for index in 0..<Int(buffer.frameLength) { samples[index] = 0.05 }
        let capture = try LivePCMSource(format: format, overflow: "Fixture buffer overflow")
        for _ in 0..<16 { capture.submit(buffer) }

        var received = [Data]()
        do {
            for try await packet in capture.stream { received.append(packet) }
            XCTFail("The audio source should report an error when it cannot stay live.")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Fixture buffer overflow")
        }
        XCTAssertEqual(received.count, 8)
        XCTAssertTrue(received.allSatisfy { $0.count == AudioPacket.packetSize })
        XCTAssertTrue(received.contains { AudioPacket(data: $0).measure().audible })
    }

    func testBackendSharesOneStartupAndReadsFragmentedHandshake() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let helper = directory.appendingPathComponent("relay")
        try """
        #!/bin/sh
        printf 'started\n' >> "$0.counter"
        printf '{"port":9,'
        /bin/sleep 0.10
        printf '"token":"fixture"}\n'
        /bin/cat >/dev/null
        """.write(to: helper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        let backend = LocalBackend(helper: helper)
        async let calls = backend.socket("transcription", keyterms: ["C++"])
        async let answers = backend.socket("answers")
        let (call, answer) = try await (calls, answers)
        defer { call.cancel(); answer.cancel() }
        XCTAssertEqual(call.originalRequest?.url?.absoluteString,
                       "ws://127.0.0.1:9/transcription?language_code=en&keyterms=C%2B%2B")
        XCTAssertEqual(answer.originalRequest?.url?.absoluteString, "ws://127.0.0.1:9/answers")
        XCTAssertEqual(try String(contentsOf: directory.appendingPathComponent("relay.counter"), encoding: .utf8),
                       "started\n")
    }

    func testBackendPassesSavedProviderSettingsThroughThePrivatePipe() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let helper = directory.appendingPathComponent("relay")
        try #"""
        #!/bin/sh
        [ "$#" -eq 1 ] && [ "$1" = "--configuration-pipe" ] || exit 2
        [ "$ELEVENLABS_API_KEY" != "private-fixture" ] || exit 3
        IFS= read -r setup || exit 4
        case "$setup" in
            *'"apiKey":"private-fixture"'*) ;;
            *) exit 5 ;;
        esac
        printf '{"port":9,"token":"fixture"}\n'
        /bin/cat >/dev/null
        """#.write(to: helper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        let backend = LocalBackend(helper: helper) {
            ProviderConfiguration(apiKey: "private-fixture", agentID: "agent-fixture")
        }
        let socket = try await backend.socket("answers")
        socket.cancel()
        await backend.reloadConfiguration()
        XCTAssertEqual(socket.originalRequest?.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")
    }
}
