import SwiftUI
import AppKit
import Combine

enum Screen: Equatable {
    case setup, document(DocumentSlot), answers, workspace(WorkspacePage), providerSettings
}

@MainActor final class Router: ObservableObject {
    @Published var screen = Screen.setup
}

struct MenuBarView: View {
    @ObservedObject var session: Session
    @ObservedObject var router: Router
    @ObservedObject var workspace: InterviewWorkspace
    let hideForScreenSharing: (() -> Void)?
    let beginScreenSelection: () -> (() -> Void)
    let registeredShortcuts: Set<CueDeskShortcut>

    var body: some View {
        ZStack(alignment: .topLeading) {
            switch router.screen {
            case .setup:
                HomeView(session: session, editDocument: { router.screen = .document($0) },
                         openWorkspace: { router.screen = .workspace($0) },
                         openProvider: { router.screen = .providerSettings },
                         activeProfileName: workspace.activeProfileName, registeredShortcuts: registeredShortcuts)
                    .transition(.opacity)
            case .document(let slot):
                DocumentEditor(slot: slot, original: slot == .resume ? session.resume : session.job) { value in
                    if slot == .resume { session.resume = value } else { session.job = value }
                } close: {
                    router.screen = .setup
                }
                .transition(.move(edge: .trailing).combined(with: .opacity))
            case .answers:
                LiveView(session: session, showSetup: { router.screen = .setup },
                         hideForScreenSharing: hideForScreenSharing, beginScreenSelection: beginScreenSelection,
                         registeredShortcuts: registeredShortcuts)
                    // The live window's title bar is transparent; its header takes that space.
                    .ignoresSafeArea(.container, edges: .top)
                    .transition(.opacity)
            case .workspace(let page):
                WorkspaceView(page: page, workspace: workspace, session: session,
                              open: { router.screen = .workspace($0) }) { router.screen = .setup }
                    .transition(.opacity)
            case .providerSettings:
                ProviderSettingsView(language: session.transcriptionLanguage) { router.screen = .setup }
                    .transition(.opacity)
            }
        }
        .animation(.snappy(duration: 0.22), value: router.screen)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.workspaceSurface)
        .tint(.brand)
    }
}

// Drops down from the status item. Non-activating, so the call app keeps focus during a session.
final class MenuBarPanel: NSPanel {
    private static let setupSize = NSSize(width: 400, height: 600)
    private static let workspaceSize = NSSize(width: 416, height: 600)
    private static let emptyReviewSize = NSSize(width: 400, height: 196)
    private static let answerSize = NSSize(width: 460, height: 640)
    private static let answerMinimum = NSSize(width: 360, height: 320)
    private enum Presentation: Equatable { case dropdown(NSSize), answers }
    private var answerFrame: NSRect?
    private var presentation = Presentation.dropdown(setupSize)

    var onEscape: () -> Void = {}
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(content: NSView) {
        super.init(contentRect: NSRect(origin: .zero, size: Self.setupSize),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        title = "CueDesk"
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovable = false
        isReleasedWhenClosed = false
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        let background = NSVisualEffectView()
        background.material = .popover
        background.blendingMode = .behindWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 12
        background.layer?.cornerCurve = .continuous
        background.layer?.masksToBounds = true
        background.layer?.borderWidth = 0.5
        background.layer?.borderColor = NSColor.separatorColor.cgColor
        content.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            content.topAnchor.constraint(equalTo: background.topAnchor),
            content.bottomAnchor.constraint(equalTo: background.bottomAnchor)
        ])
        contentView = background
    }

    override func cancelOperation(_ sender: Any?) { onEscape() }

    func present(_ screen: Screen, hasReview: Bool, below button: NSStatusBarButton) {
        let next: Presentation = switch screen {
        case .answers: .answers
        case .workspace(.review) where !hasReview: .dropdown(Self.emptyReviewSize)
        case .workspace, .providerSettings: .dropdown(Self.workspaceSize)
        case .setup, .document: .dropdown(Self.setupSize)
        }
        guard presentation != next else { return }
        let wasShowingAnswers = presentation == .answers
        if wasShowingAnswers { answerFrame = frame }
        presentation = next
        isMovable = next == .answers
        switch next {
        case .answers:
            // A resizable window whose title bar is hidden behind the live view's own header.
            styleMask.formUnion([.titled, .resizable, .fullSizeContentView])
            title = "CueDesk Answers"
            titleVisibility = .hidden
            titlebarAppearsTransparent = true
            contentMinSize = Self.answerMinimum
            for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                standardWindowButton(button)?.isHidden = true
            }
            let desired = answerFrame ?? frameRect(forContentRect: NSRect(origin: frame.origin, size: Self.answerSize))
            setFrame(desired, display: isVisible)
            if answerFrame == nil || !frameIsAccessible { position(below: button) }
        case .dropdown(let size):
            if wasShowingAnswers {
                styleMask.remove([.titled, .resizable, .fullSizeContentView])
                title = "CueDesk"
                contentMinSize = .zero
            }
            setContentSize(size)
            position(below: button)
        }
    }

    private var frameIsAccessible: Bool {
        let titleBar = NSRect(x: frame.minX, y: frame.maxY - 28, width: frame.width, height: 28)
        return NSScreen.screens.contains {
            let visible = $0.visibleFrame.intersection(titleBar)
            return visible.width >= 120 && visible.height >= 20
        }
    }

    private func position(below button: NSStatusBarButton?) {
        if let button, let window = button.window, let screen = window.screen {
            let anchor = window.convertToScreen(button.convert(button.bounds, to: nil))
            if screen.frame.intersects(anchor) {
                position(on: screen.visibleFrame, centeredAt: anchor.midX, below: anchor.minY - 6)
                return
            }
        }
        if let screen = NSScreen.main ?? NSScreen.screens.first {
            let visible = screen.visibleFrame
            position(on: visible, centeredAt: visible.midX, below: visible.maxY - 12)
        }
    }

    private func position(on visible: NSRect, centeredAt center: CGFloat, below top: CGFloat) {
        let left = visible.minX + 8
        let right = max(left, visible.maxX - frame.width - 8)
        let x = min(max(center - frame.width / 2, left), right)
        let y = min(max(top, visible.minY + frame.height), visible.maxY)
        setFrameTopLeftPoint(NSPoint(x: x, y: y))
    }

    func show(below button: NSStatusBarButton?) {
        if presentation != .answers || !frameIsAccessible { position(below: button) }
        orderFrontRegardless()
        makeKey()
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    private let checkPanelOnLaunch: Bool
    private var session: Session!
    private let router = Router()
    private let workspace = InterviewWorkspace()
    private var statusItem: NSStatusItem!
    private var panel: MenuBarPanel!
    private var phaseWatch: AnyCancellable?
    private var screenWatch: AnyCancellable?
    private var outsideClicks: Any?
    private var shortcuts: GlobalShortcuts?
    private var hiddenForScreenSharing = false

    // Clicks elsewhere only dismiss the panel while it is a plain setup menu.
    private var dismissible: Bool { session.phase == .idle && !session.preflightActive && router.screen == .setup }

    init(checkPanelOnLaunch: Bool) {
        self.checkPanelOnLaunch = checkPanelOnLaunch
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        session = Session()
        session.showPanel = { [weak self] in self?.showScreen(.answers) }
        session.hidePanel = { [weak self] in
            self?.workspace.clearActiveProfile()
            self?.router.screen = .setup
        }
        session.onStop = { [weak workspace] review in
            workspace?.review = review
        }

        shortcuts = GlobalShortcuts { [weak self] command in self?.runShortcut(command) }
        let content = NSHostingView(rootView: MenuBarView(
            session: session, router: router, workspace: workspace,
            hideForScreenSharing: shortcuts?.isRegistered(.sharing) == true
                ? { [weak self] in self?.hideForScreenSharing() }
                : nil,
            beginScreenSelection: { [weak self] in self?.beginScreenSelection() ?? {} },
            registeredShortcuts: Set(CueDeskShortcut.allCases.filter { shortcuts?.isRegistered($0) == true })
        ))
        content.sizingOptions = []
        panel = MenuBarPanel(content: content)
        panel.onEscape = { [weak self] in
            guard let self else { return }
            if session.preflightActive { session.endPreflight() }
            else { hidePanel() }
        }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.target = self
        statusItem.button?.action = #selector(statusItemClicked)
        statusItem.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        phaseWatch = session.$phase.combineLatest(session.$repeatingQuestionFromMicrophone)
            .sink { [weak self] phase, repeating in self?.updateStatusIcon(phase, repeating: repeating) }
        statusItem.isVisible = true
        screenWatch = router.$screen
            .combineLatest(workspace.$review.map { $0?.items.isEmpty == false }.removeDuplicates())
            .sink { [weak self] screen, hasReview in
                guard let self, let button = statusItem.button else { return }
                if screen != .setup && session.preflightActive { session.endPreflight() }
                panel.present(screen, hasReview: hasReview, below: button)
            }

        outsideClicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated {
                if self?.dismissible == true { self?.hidePanel() }
            }
        }

        installMenu()
        if checkPanelOnLaunch {
            DispatchQueue.main.async { self.checkMenuBarPanel() }
        }
    }

    private func checkMenuBarPanel() -> Never {
        func fail(_ message: String) -> Never {
            FileHandle.standardError.write(Data("\(message)\n".utf8))
            exit(1)
        }

        guard statusItem.isVisible, let button = statusItem.button, button.image != nil else {
            fail("CueDesk did not register its menu bar icon.")
        }
        guard let window = button.window, let screen = window.screen,
              screen.frame.intersects(window.convertToScreen(button.convert(button.bounds, to: nil))) else {
            fail("The CueDesk menu bar icon was outside the visible displays.")
        }
        guard !panel.isVisible else { fail("CueDesk opened its panel before the menu bar click.") }

        button.performClick(nil)
        let onDisplay = NSScreen.screens.contains { $0.visibleFrame.intersects(panel.frame) }
        guard panel.isVisible && onDisplay else {
            fail("Clicking the CueDesk menu bar icon did not open the panel on a display.")
        }

        button.performClick(nil)
        guard !panel.isVisible && statusItem.isVisible else {
            fail("Clicking the CueDesk menu bar icon again did not close only the panel.")
        }

        runShortcut(.togglePanel)
        guard panel.isVisible else { fail("The panel shortcut action did not open CueDesk.") }
        runShortcut(.togglePanel)
        guard !panel.isVisible else { fail("The panel shortcut action did not close CueDesk.") }
        let unavailable = CueDeskShortcut.allCases.filter { shortcuts?.isRegistered($0) != true }
        if unavailable.isEmpty {
            print("CueDesk registered all \(CueDeskShortcut.allCases.count) global shortcuts.")
        } else {
            print("Unavailable global shortcuts: \(unavailable.map(\.display).joined(separator: ", ")).")
        }
        print("CueDesk menu bar icon opened and closed its panel on screen.")
        exit(0)
    }

    @objc private func statusItemClicked() {
        if NSApp.currentEvent?.type == .rightMouseUp { showStatusMenu(); return }
        togglePanel()
    }

    @objc private func togglePanel() {
        if panel.isVisible { hidePanel() } else { showPanel() }
    }

    @objc private func showPanel() {
        guard !hiddenForScreenSharing else { return }
        panel.show(below: statusItem.button)
        statusItem.button?.highlight(true)
    }

    private func hidePanel() {
        if router.screen == .workspace(.practice) { stopPracticeVoice() }
        if session.preflightActive { session.endPreflight() }
        panel.orderOut(nil)
        statusItem.button?.highlight(false)
    }

    private func beginScreenSelection() -> () -> Void {
        let wasVisible = panel.isVisible
        hidePanel()
        return { [weak self] in
            guard wasVisible, let self, router.screen == .answers else { return }
            showPanel()
        }
    }

    @objc private func hideForScreenSharing() {
        guard shortcuts?.isRegistered(.sharing) == true, !hiddenForScreenSharing else { return }
        hiddenForScreenSharing = true
        if NSApp.modalWindow != nil { NSApp.abortModal() }
        hidePanel()
        let statusWindow = statusItem.button?.window
        for window in NSApp.windows where window.isVisible && window !== statusWindow {
            window.orderOut(nil)
        }
        statusItem.isVisible = false
    }

    private func toggleScreenSharingVisibility() {
        if hiddenForScreenSharing {
            hiddenForScreenSharing = false
            statusItem.isVisible = true
            DispatchQueue.main.async { self.showPanel() }
        } else {
            hideForScreenSharing()
        }
    }

    private func runShortcut(_ command: CueDeskShortcut) {
        switch command {
        case .sharing: toggleScreenSharingVisibility()
        case .pauseResume: togglePause()
        case .stop: endSession()
        case .answerLatest: answerLatest()
        case .togglePanel: togglePanel()
        case .startLive: startLive()
        case .repeatQuestion: repeatQuestion()
        }
    }

    @objc private func togglePause() {
        if session.phase == .paused {
            session.start(showInterface: false)
        } else if session.phase != .idle {
            session.pause()
        } else if router.screen == .workspace(.practice) {
            stopPracticeVoice()
        }
    }

    @objc private func answerLatest() {
        if session.repeatingQuestionFromMicrophone { session.toggleQuestionRepeat() }
        else { session.answerLatestQuestion() }
    }

    @objc private func repeatQuestion() {
        let wasRepeating = session.repeatingQuestionFromMicrophone
        session.toggleQuestionRepeat()
        if !wasRepeating && session.repeatingQuestionFromMicrophone { showAnswers() }
    }

    private func showScreen(_ screen: Screen) {
        router.screen = screen
        showPanel()
    }

    @objc private func showSetup() { showScreen(.setup) }
    @objc private func startLive() {
        guard session.phase == .idle else { return }
        session.start()
        // Without a call to capture, the home screen explains what to do next.
        if session.phase == .idle { showScreen(.setup) }
    }
    @objc private func showAnswers() { if session.phase != .idle { showScreen(.answers) } }
    @objc private func endSession() {
        if session.phase != .idle {
            session.stop()
        } else if router.screen == .workspace(.practice) {
            stopPracticeVoice()
        }
    }

    private func stopPracticeVoice() {
        NotificationCenter.default.post(name: .stopPracticeVoiceInput, object: nil)
    }

    private func updateStatusIcon(_ phase: Phase, repeating: Bool) {
        let symbol = switch phase {
        case .idle: "waveform"
        case .connecting: "waveform.circle"
        case .listening: "waveform.circle.fill"
        case .paused: "waveform.slash"
        }
        let status = repeating ? "Repeating question" : phase.rawValue
        let image = NSImage(systemSymbolName: repeating ? "mic.fill" : symbol,
                            accessibilityDescription: "CueDesk, \(status)")
        image?.isTemplate = true
        statusItem.button?.image = image
        statusItem.button?.toolTip = phase == .idle ? "CueDesk" : "CueDesk · \(status)"
    }

    private func showStatusMenu() {
        let menu = NSMenu()
        let active = session.phase != .idle
        let controlsAvailable = active || router.screen == .workspace(.practice)
        if active {
            menu.addItem(withTitle: "Show Answers", action: #selector(showAnswers), keyEquivalent: "").target = self
        } else {
            addShortcut(.startLive, title: "Start Live Interview", menu: menu, action: #selector(startLive))
        }
        menu.addItem(withTitle: "Open CueDesk", action: #selector(showSetup), keyEquivalent: "").target = self
        addShortcut(.togglePanel, title: panel.isVisible ? "Close CueDesk Panel" : "Show CueDesk Panel",
                    menu: menu, action: #selector(togglePanel))
        menu.addItem(.separator())
        addShortcut(.answerLatest, title: "Send Latest Question", menu: menu,
                    action: session.phase == .listening && !session.isWritten ? #selector(answerLatest) : nil)
        addShortcut(.repeatQuestion, title: session.repeatingQuestionFromMicrophone ? "Send Repeated Question" : "Repeat Question by Voice",
                    menu: menu, action: session.phase == .listening && !session.isWritten && !session.isSample ? #selector(repeatQuestion) : nil)
        addShortcut(.pauseResume, title: session.phase == .paused ? "Resume Session" : "Pause Session", menu: menu,
                    action: controlsAvailable ? #selector(togglePause) : nil)
        addShortcut(.stop, title: "End Session", menu: menu, action: active ? #selector(endSession) : nil)
        menu.addItem(.separator())
        addShortcut(.sharing, title: "Hide for Screen Sharing", menu: menu,
                    action: shortcuts?.isRegistered(.sharing) == true ? #selector(hideForScreenSharing) : nil)
        menu.addItem(.separator())
        menu.addItem(withTitle: "About CueDesk", action: #selector(showAbout), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Quit CueDesk", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    private func addShortcut(_ shortcut: CueDeskShortcut, title: String, menu: NSMenu, action: Selector?) {
        let registered = shortcuts?.isRegistered(shortcut) == true
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: registered ? shortcut.menuKey : "")
        item.keyEquivalentModifierMask = [.control, .option, .command]
        item.target = self
    }

    @objc private func showAbout() {
        guard !hiddenForScreenSharing else { return }
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(nil)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { showPanel(); return true }
    func applicationWillTerminate(_ notification: Notification) {
        if let outsideClicks { NSEvent.removeMonitor(outsideClicks) }
        shortcuts?.unregister()
        session?.onStop = nil
        session?.hidePanel = {}; session?.stop()
    }

    private func installMenu() {
        let bar = NSMenu()
        let appItem = NSMenuItem()
        bar.addItem(appItem)
        let appMenu = NSMenu()
        appItem.submenu = appMenu
        appMenu.addItem(withTitle: "Home", action: #selector(showSetup), keyEquivalent: "1").target = self
        appMenu.addItem(withTitle: "Show Answers", action: #selector(showAnswers), keyEquivalent: "2").target = self
        appMenu.addItem(withTitle: "Quit CueDesk", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let edit = NSMenu(title: "Edit")
        let editItem = NSMenuItem(); editItem.submenu = edit; bar.addItem(editItem)
        for (name, action, key) in [("Undo", "undo:", "z"), ("Redo", "redo:", "Z"), ("Cut", "cut:", "x"), ("Copy", "copy:", "c"), ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")] {
            edit.addItem(withTitle: name, action: NSSelectorFromString(action), keyEquivalent: key)
        }
        NSApp.mainMenu = bar
    }
}

@main enum CueDeskApp {
    private enum Command: String {
        case checkBackend = "--check-backend"
        case configureFireworks = "--configure-fireworks-from-environment"
        case checkAnswers = "--check-answer-provider"
        case checkLiveProviders = "--check-live-providers"

        func run() async throws {
            switch self {
            case .checkBackend:
                try await LocalBackend().check()
                print("CueDesk backend handshake passed.")
            case .configureFireworks:
                let model = try ProviderConfigurationStore().configureFireworksFromEnvironment()
                print("Fireworks AI is selected in CueDesk. Model \(model).")
            case .checkAnswers:
                let settings = try ProviderConfigurationStore().load()
                try await ProviderCheck.sampleAnswer.verify(timeout: .seconds(32)) { check in
                    try await LocalBackend.shared.socket(check.route)
                }
                print("\(settings.selectedAnswerProvider().title) answered the CueDesk sample prompt.")
            case .checkLiveProviders:
                async let answers: Void = ProviderCheck.sampleAnswer.verify(timeout: .seconds(32)) { check in
                    try await LocalBackend.shared.socket(check.route)
                }
                try await ProviderCheck.transcription.verify { check in
                    try await LocalBackend.shared.socket(check.route)
                }
                print("CueDesk connected to ElevenLabs transcription.")
                try await answers
                let settings = try ProviderConfigurationStore().load()
                print("\(settings.selectedAnswerProvider().title) answered the CueDesk sample prompt.")
            }
        }
    }

    @MainActor static func main() {
        let arguments = CommandLine.arguments.dropFirst()
        if arguments.count == 1, let flag = arguments.first, let command = Command(rawValue: flag) {
            Task.detached {
                do {
                    try await command.run()
                    exit(0)
                } catch {
                    FileHandle.standardError.write(Data("CueDesk: \(error.localizedDescription)\n".utf8))
                    exit(1)
                }
            }
            dispatchMain()
        }

        // Enter AppKit from synchronous startup so its run loop can service the main queue.
        let app = NSApplication.shared
        let delegate = AppDelegate(checkPanelOnLaunch: arguments.elementsEqual(["--check-panel"]))
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
