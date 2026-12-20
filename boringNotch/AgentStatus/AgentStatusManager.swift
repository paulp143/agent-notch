//
//  AgentStatusManager.swift
//  boringNotch
//
//  Receives Claude Code hook events and publishes session state for the notch (#5).
//  Phase 3 (#11): permission requests answered from the notch.
//  Phase 4 (#15): Claude's questions (AskUserQuestion) answered from the notch.
//  Usage limits from the Claude Code status line (5-hour window, weekly limit).
//

import AgentStatusCore
import AppKit
import Combine
import Defaults
import Foundation

@MainActor
final class AgentStatusManager: ObservableObject {
    static let shared = AgentStatusManager()

    @Published private(set) var sessions: [AgentSession] = []
    @Published private(set) var closedIndicator: ClosedNotchIndicator = .hidden
    @Published private(set) var isListening = false
    @Published private(set) var serverError: String?
    @Published private(set) var hookStatus: HookInstallStatus = .notInstalled
    @Published private(set) var lastInstallMessage: String?
    @Published private(set) var otherInstallations: [String] = []
    /// Open permission requests, oldest first. The notch shows the first one.
    @Published private(set) var permissionRequests: [PermissionRequest] = []
    /// Increases for every new request that should open the notch (#14).
    @Published private(set) var autoOpenToken = 0
    /// Latest account-wide usage limits from the Claude Code status line.
    @Published private(set) var usageLimits: UsageLimits = .empty

    let paths = AgentPaths.standard()

    private var store = AgentSessionStore()
    private var usageStore = UsageLimitsStore()
    private var permissionQueue = PermissionQueue()
    private var replyChannels: [UUID: AgentReplyChannel] = [:]
    private var server: AgentSocketServer?
    private var expiryTimer: Timer?
    private var finishedFlashUntil: Date?
    private var finishedFlashTask: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()
    private var didStart = false
    private var screenLockObserver: NSObjectProtocol?

    private init() {}

    var showsClosedIndicator: Bool {
        Defaults[.agentStatusEnabled] && Defaults[.agentStatusShowInClosedNotch] && closedIndicator.isVisible
    }

    var showsWaitingIndicator: Bool { showsClosedIndicator && closedIndicator.isWaiting }

    var showsMusicBadge: Bool { showsClosedIndicator && !closedIndicator.isWaiting }

    var hasPendingPermissions: Bool { !permissionRequests.isEmpty }

    var usageThresholds: UsageLimitThresholds {
        UsageLimitThresholds(fiveHour: Defaults[.agentUsageFiveHourThreshold],
                             sevenDay: Defaults[.agentUsageSevenDayThreshold])
    }

    var usageClosedNotchMode: ClosedNotchUsageMode {
        ClosedNotchUsageMode(rawValue: Defaults[.agentUsageClosedNotchMode]) ?? .atWarning
    }

    /// The window the closed notch shows, or nil.
    var usageClosedIndicator: UsageLimitIndicator? {
        guard Defaults[.agentStatusEnabled] else { return nil }
        return usageLimits.closedIndicator(mode: usageClosedNotchMode, thresholds: usageThresholds)
    }

    /// A limit is at or above its threshold: shown before music.
    var showsUsageAlert: Bool { usageClosedIndicator?.isAlert ?? false }

    /// Something to show at all (also below the threshold in mode "when idle").
    var showsUsageIndicator: Bool { usageClosedIndicator != nil }

    var resolvedConfigDirectory: ClaudeConfigDirectory {
        ClaudeConfigLocator.resolve(override: Defaults[.agentClaudeConfigDirOverride],
                                    environment: ProcessInfo.processInfo.environment,
                                    homeDirectory: AgentPaths.realHomeDirectory())
    }
    var configDirectory: URL { resolvedConfigDirectory.url }

    private var installer: ClaudeHookInstaller {
        ClaudeHookInstaller(paths: paths, configDirectory: configDirectory, permissionTimeout: Defaults[.agentPermissionTimeout])
    }

    func start() {
        guard !didStart else { return }
        didStart = true
        // Locking the screen hands every open request to the terminal (decision 19.12.2026).
        screenLockObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.screenIsLocked"), object: nil, queue: .main
        ) { _ in
            Task { @MainActor in AgentStatusManager.shared.cancelAllPermissions() }
        }
        Defaults.publisher(.agentStatusEnabled, options: [])
            .sink { [weak self] change in
                Task { @MainActor in
                    guard let self else { return }
                    if change.newValue { self.startServer() } else { self.stopServer() }
                }
            }
            .store(in: &cancellables)
        Defaults.publisher(.agentStatusShowInClosedNotch, options: [])
            .sink { [weak self] _ in
                Task { @MainActor in self?.objectWillChange.send() }
            }
            .store(in: &cancellables)
        Defaults.publisher(.agentPermissionsEnabled, options: [])
            .sink { [weak self] change in
                Task { @MainActor in
                    guard let self, !change.newValue else { return }
                    self.cancelAllPermissions()
                }
            }
            .store(in: &cancellables)
        Defaults.publisher(.agentPermissionTimeout, options: [])
            .sink { [weak self] change in
                Task { @MainActor in
                    guard let self else { return }
                    self.server?.setReplyTimeout(PermissionHookScript.replyTimeout(forHookTimeout: change.newValue))
                    self.refreshHookStatus()
                }
            }
            .store(in: &cancellables)
        Publishers.MergeMany(
            Defaults.publisher(.agentUsageShowInAgentsTab, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.agentUsageClosedNotchMode, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.agentUsageFiveHourThreshold, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.agentUsageSevenDayThreshold, options: []).map { _ in () }.eraseToAnyPublisher()
        )
        .sink { [weak self] _ in
            Task { @MainActor in self?.objectWillChange.send() }
        }
        .store(in: &cancellables)
        if Defaults[.agentStatusEnabled] { startServer() }
        refreshHookStatus()
    }

    func stop() {
        stopServer()
        cancellables.removeAll()
        if let observer = screenLockObserver {
            DistributedNotificationCenter.default().removeObserver(observer)
            screenLockObserver = nil
        }
        didStart = false
    }

    func handle(_ event: HookEvent, request: PermissionRequest? = nil, channel: AgentReplyChannel? = nil) {
        guard Defaults[.agentStatusEnabled] else {
            channel?.cancel()
            return
        }
        let now = Date()
        let change = store.apply(event, at: now)
        if let change, change.to == .done, change.from == .working || change.from == .waitingForInput,
           event.kind == .stop || event.kind == .stopFailure || event.kind == .interrupt {
            startFinishedFlash(now: now)
        }
        if PermissionQueue.endsPendingRequests(event.kind) {
            for id in permissionQueue.removeAll(sessionID: event.sessionID) {
                replyChannels.removeValue(forKey: id)?.cancel()
            }
        } else if PermissionQueue.answersPendingQuestion(event) {
            // Answered in the terminal or editor: the notch question is stale.
            for id in permissionQueue.removeQuestions(sessionID: event.sessionID) {
                replyChannels.removeValue(forKey: id)?.cancel()
            }
        }
        if let channel { enqueuePermission(request, channel: channel) }
        publish()
    }

    /// Status line data: only rate_limits arrives here.
    func handleUsage(_ update: UsageLimits) {
        guard Defaults[.agentStatusEnabled] else { return }
        if usageStore.apply(update, at: Date()) { publish() }
    }

    func decide(_ id: UUID, _ decision: PermissionDecision) {
        // Changed input is only ever sent for an AskUserQuestion the notch parsed itself.
        if case .allowWithInput = decision,
           permissionQueue.items.first(where: { $0.id == id })?.questionSet == nil {
            answerInTerminal(id)
            return
        }
        permissionQueue.remove(id)
        if let channel = replyChannels.removeValue(forKey: id) {
            channel.reply(PermissionResponseBuilder.json(for: decision))
        }
        publish()
    }

    /// Closes without an answer: Claude Code asks in the terminal.
    func answerInTerminal(_ id: UUID) {
        permissionQueue.remove(id)
        replyChannels.removeValue(forKey: id)?.cancel()
        publish()
    }

    /// Sends the answers of an AskUserQuestion request. Anything incomplete goes to the terminal instead.
    func answerQuestions(_ id: UUID, _ answers: [AgentQuestionAnswer]) {
        guard let questionSet = permissionQueue.items.first(where: { $0.id == id })?.questionSet,
              let input = questionSet.updatedInput(answers: answers)
        else {
            answerInTerminal(id)
            return
        }
        decide(id, .allowWithInput(input))
    }

    func replyChannelClosed(_ id: UUID) {
        let hadChannel = replyChannels.removeValue(forKey: id) != nil
        guard hadChannel || permissionQueue.contains(id) else { return }
        permissionQueue.remove(id)
        publish()
    }

    func installHooks() {
        do {
            let backup = try installer.install()
            lastInstallMessage = backup.map { "Installed. Backup: \($0.lastPathComponent)" } ?? "Installed."
        } catch {
            lastInstallMessage = "Error: \(Self.describe(error))"
        }
        refreshHookStatus()
        refreshOtherInstallations()
    }

    func uninstallHooks() {
        do {
            let backup = try installer.uninstall()
            let kept = installer.otherInstallations().count
            let base = backup.map { "Removed. Backup: \($0.lastPathComponent)" } ?? "Removed."
            lastInstallMessage = kept == 0 ? base : base + " Scripts kept: still used by \(kept) other config " + (kept == 1 ? "directory." : "directories.")
        } catch {
            lastInstallMessage = "Error: \(Self.describe(error))"
        }
        refreshHookStatus()
        refreshOtherInstallations()
    }

    /// Cheap status refresh. Does not touch `otherInstallations` (file reads), see `refreshOtherInstallations()`.
    func refreshHookStatus() {
        hookStatus = installer.status()
    }

    /// Reads the registry and other settings files, so call it only where the list is shown (Agents settings)
    /// and after install/uninstall, never on the main-thread hot path of the session list.
    func refreshOtherInstallations() {
        let others = installer.otherInstallations()
        if others != otherInstallations { otherInstallations = others }
    }

    func activateTerminal(for session: AgentSession) {
        guard let bundleID = session.terminalBundleID,
              let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
        else { return }
        app.activate()
    }

    // MARK: - Private

    private func startServer() {
        guard server == nil else { return }
        try? installer.ensureHookScript()
        // The last known usage survives an app restart.
        if usageStore.apply(UsageLimitsFile.load(from: paths.usageLimitsURL), at: Date()) { publish() }
        let newServer = AgentSocketServer(
            socketURL: paths.socketURL,
            replyTimeout: PermissionHookScript.replyTimeout(forHookTimeout: Defaults[.agentPermissionTimeout]),
            onMessage: { data, channel in
                if StatusLineWireProtocol.isStatusLineMessage(data) {
                    // Status line data: never logged, errors are dropped silently.
                    channel?.cancel()
                    if let update = try? StatusLineWireProtocol.parse(data) {
                        Task { @MainActor in AgentStatusManager.shared.handleUsage(update) }
                    }
                    return
                }
                do {
                    let event = try HookWireProtocol.parse(data)
                    let request = AgentStatusManager.permissionRequest(from: data, event: event, channel: channel)
                    Task { @MainActor in AgentStatusManager.shared.handle(event, request: request, channel: channel) }
                } catch {
                    channel?.cancel()
                    print("Agent Notch: dropped hook message: \(error)")
                }
            },
            onReplyClosed: { id, _ in
                Task { @MainActor in AgentStatusManager.shared.replyChannelClosed(id) }
            }
        )
        do {
            try newServer.start()
            server = newServer
            isListening = true
            serverError = nil
        } catch {
            isListening = false
            serverError = "Could not listen on \(paths.socketURL.path): \(Self.describe(error))"
            print("Agent Notch: \(serverError ?? "")")
        }
        expiryTimer?.invalidate()
        expiryTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in
            Task { @MainActor in AgentStatusManager.shared.expireNow() }
        }
    }

    private func stopServer() {
        cancelAllPermissions()
        server?.stop()
        server = nil
        isListening = false
        expiryTimer?.invalidate()
        expiryTimer = nil
        finishedFlashTask?.cancel()
        finishedFlashTask = nil
        finishedFlashUntil = nil
        store.removeAll()
        usageStore.removeAll()
        publish()
        // The Agents tab disappears when the feature is off; do not leave the open notch stuck on it.
        if BoringViewCoordinator.shared.currentView == .agents {
            BoringViewCoordinator.shared.currentView = .home
        }
    }

    /// Runs on the server's worker queue; never logs request contents.
    nonisolated static func permissionRequest(from data: Data, event: HookEvent,
                                              channel: AgentReplyChannel?) -> PermissionRequest? {
        guard let channel, event.kind == .permissionRequest else { return nil }
        return try? PermissionRequestParser.parse(data, id: channel.id, receivedAt: Date())
    }

    private func enqueuePermission(_ request: PermissionRequest?, channel: AgentReplyChannel) {
        guard let request, Defaults[.agentPermissionsEnabled], channel.isOpen,
              !Self.isScreenLocked,
              request.isShownInNotch(questionsEnabled: Defaults[.agentQuestionsEnabled]),
              permissionQueue.enqueue(request)
        else {
            channel.cancel()
            return
        }
        replyChannels[request.id] = channel
        if Defaults[.agentPermissionSound] { NSSound(named: NSSound.Name("Ping"))?.play() }
        if Defaults[.agentPermissionAutoOpen] { autoOpenToken &+= 1 }
    }

    /// True while the login session's screen is locked. Requests then go to the terminal,
    /// so nobody can allow anything from a notch shown on the lock screen (Paul, 19.12.2026).
    /// Fails closed: without session information the screen counts as locked.
    static var isScreenLocked: Bool {
        guard let info = CGSessionCopyCurrentDictionary() as? [String: Any] else { return true }
        return (info["CGSSessionScreenIsLocked"] as? Bool) ?? false
    }

    /// Closes every open request without an answer, so Claude Code asks in the terminal.
    func cancelAllPermissions() {
        permissionQueue.removeAll()
        for channel in replyChannels.values { channel.cancel() }
        replyChannels.removeAll()
        publish()
    }

    private func expireNow() {
        let now = Date()
        let sessionsChanged = !store.expire(at: now).isEmpty
        let usageChanged = usageStore.expire(at: now)
        if sessionsChanged || usageChanged { publish() }
    }

    private func startFinishedFlash(now: Date) {
        finishedFlashUntil = now.addingTimeInterval(4)
        finishedFlashTask?.cancel()
        finishedFlashTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard let self, !Task.isCancelled else { return }
            self.finishedFlashUntil = nil
            self.publish()
        }
    }

    /// Assigns only on change, so views observing the manager do not re-render on every hook event.
    private func publish() {
        let newSessions = store.sortedSessions
        if newSessions != sessions { sessions = newSessions }
        let flash = (finishedFlashUntil ?? .distantPast) > Date()
        let newIndicator = store.closedIndicator(showFinishedFlash: flash)
        if newIndicator != closedIndicator { closedIndicator = newIndicator }
        let newRequests = permissionQueue.items
        if newRequests != permissionRequests { permissionRequests = newRequests }
        let newUsage = usageStore.limits
        if newUsage != usageLimits {
            usageLimits = newUsage
            // Only a non-empty value is saved; an empty one never overwrites the last known state (E9).
            if !newUsage.isEmpty { try? UsageLimitsFile.save(newUsage, to: paths.usageLimitsURL) }
        }
    }

    private static func describe(_ error: Error) -> String {
        if let installerError = error as? HookInstallerError {
            switch installerError {
            case .configDirectoryMissing(let path):
                return "Claude config directory not found: \(path)"
            case .settings(let settingsError):
                return "settings.json could not be read (\(settingsError)). Nothing was changed."
            case .io(let message):
                return message
            }
        }
        if let serverError = error as? AgentSocketServer.ServerError {
            switch serverError {
            case .anotherInstanceRunning:
                return "Another Agent Notch instance is already listening."
            case .notASocket:
                return "A file that is not a socket blocks the path."
            case .pathTooLong:
                return "Socket path is too long."
            case .posix(let call, let code):
                return "\(call) failed: \(String(cString: strerror(code)))"
            }
        }
        return String(describing: error)
    }
}
