import Carbon
import Foundation

enum CueDeskShortcut: UInt32, CaseIterable {
    case sharing = 1, pauseResume, stop, answerLatest, togglePanel, startLive, repeatQuestion

    var display: String {
        switch self {
        case .answerLatest: "⌃⌥⌘↩"
        case .togglePanel: "⌃⌥⌘Space"
        default: "⌃⌥⌘" + menuKey.uppercased()
        }
    }

    var title: String {
        switch self {
        case .sharing: "Hide or restore for screen sharing"
        case .pauseResume: "Pause or resume the session"
        case .stop: "End the session"
        case .answerLatest: "Send the latest question"
        case .togglePanel: "Show or close the panel"
        case .startLive: "Start a live interview"
        case .repeatQuestion: "Start or send a voice repeat"
        }
    }

    var menuKey: String {
        switch self {
        case .sharing: "h"
        case .pauseResume: "p"
        case .stop: "s"
        case .answerLatest: "\r"
        case .togglePanel: " "
        case .startLive: "i"
        case .repeatQuestion: "r"
        }
    }

    var virtualKeyCode: UInt32 {
        switch self {
        case .sharing: UInt32(kVK_ANSI_H)
        case .pauseResume: UInt32(kVK_ANSI_P)
        case .stop: UInt32(kVK_ANSI_S)
        case .answerLatest: UInt32(kVK_Return)
        case .togglePanel: UInt32(kVK_Space)
        case .startLive: UInt32(kVK_ANSI_I)
        case .repeatQuestion: UInt32(kVK_ANSI_R)
        }
    }
}

enum ScreenSharingShortcut {
    static let keys = CueDeskShortcut.sharing.display
}

/// Registers discrete key combinations without observing general keyboard input.
@MainActor final class GlobalShortcuts {
    private static let signature: OSType = 0x43554544 // CUED
    private let action: (CueDeskShortcut) -> Void
    private var handler: EventHandlerRef?
    private var hotKeys: [CueDeskShortcut: EventHotKeyRef] = [:]

    init?(action: @escaping (CueDeskShortcut) -> Void) {
        self.action = action
        let target = GetApplicationEventTarget()
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))
        let context = Unmanaged.passUnretained(self).toOpaque()
        let installed = InstallEventHandler(target, { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &id)
            return MainActor.assumeIsolated {
                guard status == noErr, id.signature == GlobalShortcuts.signature,
                      let command = CueDeskShortcut(rawValue: id.id) else { return OSStatus(eventNotHandledErr) }
                let shortcuts = Unmanaged<GlobalShortcuts>.fromOpaque(context).takeUnretainedValue()
                guard shortcuts.isRegistered(command) else { return OSStatus(eventNotHandledErr) }
                shortcuts.action(command)
                return noErr
            }
        }, 1, &eventType, context, &handler)
        guard installed == noErr else { return nil }

        for command in CueDeskShortcut.allCases {
            var hotKey: EventHotKeyRef?
            let id = EventHotKeyID(signature: Self.signature, id: command.rawValue)
            let registered = RegisterEventHotKey(command.virtualKeyCode, UInt32(controlKey | optionKey | cmdKey),
                                                 id, target, 0, &hotKey)
            if registered == noErr, let hotKey { hotKeys[command] = hotKey }
        }
        guard !hotKeys.isEmpty else {
            unregister()
            return nil
        }
    }

    func isRegistered(_ command: CueDeskShortcut) -> Bool { hotKeys[command] != nil }

    func unregister() {
        for hotKey in hotKeys.values { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
        hotKeys.removeAll()
        handler = nil
    }
}
