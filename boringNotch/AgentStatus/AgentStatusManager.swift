//
//  AgentStatusManager.swift
//  boringNotch
//
//  Receives Claude Code hook events and publishes session state for the notch (#5).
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

    let paths = AgentPaths.standard()

    private var store = AgentSessionStore()
    private var server: AgentSocketServer?
    private var expiryTimer: Timer?
    private var finishedFlashUntil: Date?
    private var finishedFlashTask: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()
    private var didStart = false

    private init() {}

    var showsClosedIndicator: Bool {
        Defaults[.agentStatusEnabled] && Defaults[.agentStatusShowInClosedNotch] && closedIndicator.isVisible
    }

    var showsWaitingIndicator: Bool { showsClosedIndicator && closedIndicator.isWaiting }

    var showsMusicBadge: Bool { showsClosedIndicator && !closedIndicator.isWaiting }

    var configDirectory: URL {
        ClaudeConfigLocator.configDirectory(
            override: Defaults[.agentClaudeConfigDirOverride],
            environment: ProcessInfo.processInfo.environment,
            homeDirectory: AgentPaths.realHomeDirectory()
        )
    }

    private var installer: ClaudeHookInstaller {
        ClaudeHookInstaller(paths: paths, configDirectory: configDirectory)
    }

    func start() {
        guard !didStart else { return }
        didStart = true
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
        if Defaults[.agentStatusEnabled] { startServer() }
        refreshHookStatus()
    }

    func stop() {
        stopServer()
        cancellables.removeAll()
        didStart = false
    }

    func handle(_ event: HookEvent) {
        guard Defaults[.agentStatusEnabled] else { return }
        let now = Date()
        let change = store.apply(event, at: now)
        if let change, change.to == .done, change.from == .working || change.from == .waitingForInput,
           event.kind == .stop || event.kind == .stopFailure || event.kind == .interrupt {
            startFinishedFlash(now: now)
        }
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
    }

    func uninstallHooks() {
        do {
            let backup = try installer.uninstall()
            lastInstallMessage = backup.map { "Removed. Backup: \($0.lastPathComponent)" } ?? "Removed."
        } catch {
            lastInstallMessage = "Error: \(Self.describe(error))"
        }
        refreshHookStatus()
    }

    func refreshHookStatus() {
        hookStatus = installer.status()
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
        let newServer = AgentSocketServer(socketURL: paths.socketURL) { data in
            do {
                let event = try HookWireProtocol.parse(data)
                Task { @MainActor in AgentStatusManager.shared.handle(event) }
            } catch {
                Logger.log("Dropped hook message: \(error)", category: .warning)
            }
        }
        do {
            try newServer.start()
            server = newServer
            isListening = true
            serverError = nil
        } catch {
            isListening = false
            serverError = "Could not listen on \(paths.socketURL.path): \(Self.describe(error))"
            Logger.log(serverError ?? "", category: .error)
        }
        expiryTimer?.invalidate()
        expiryTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in
            Task { @MainActor in AgentStatusManager.shared.expireNow() }
        }
    }

    private func stopServer() {
        server?.stop()
        server = nil
        isListening = false
        expiryTimer?.invalidate()
        expiryTimer = nil
        finishedFlashTask?.cancel()
        finishedFlashTask = nil
        finishedFlashUntil = nil
        store.removeAll()
        publish()
    }

    private func expireNow() {
        if !store.expire(at: Date()).isEmpty { publish() }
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

    private func publish() {
        sessions = store.sortedSessions
        let flash = (finishedFlashUntil ?? .distantPast) > Date()
        closedIndicator = store.closedIndicator(showFinishedFlash: flash)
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
