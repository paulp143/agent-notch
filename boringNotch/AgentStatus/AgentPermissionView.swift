//
//  AgentPermissionView.swift
//  boringNotch
//
//  Answer Claude Code permission requests in the open notch (#13, #14).
//

import AgentStatusCore
import AppKit
import SwiftUI

struct AgentPermissionView: View {
    let request: PermissionRequest
    let total: Int
    @ObservedObject var manager = AgentStatusManager.shared
    @State private var isArmed = false
    @State private var isEnteringReason = false
    @State private var reason = ""
    @FocusState private var reasonFocused: Bool

    private var iconName: String {
        switch request.detail.kind {
        case .command: return "terminal"
        case .filePath: return "doc.text"
        case .url: return "globe"
        case .pattern: return "magnifyingglass"
        case .other: return "wrench.and.screwdriver"
        }
    }

    private var alwaysAllowHelp: String {
        guard let suggestion = request.suggestion else { return "Claude Code offered no rule for this request" }
        return "Adds the rule \(suggestion.ruleLabel) for \(suggestion.destinationLabel)"
    }

    private func alwaysAllowText(_ suggestion: PermissionSuggestion) -> String {
        var text = "Always allow adds \(suggestion.ruleLabel) for \(suggestion.destinationLabel)."
        if suggestion.isBroad { text += " This allows more than this one request." }
        return text
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            parameters
            if isEnteringReason {
                reasonRow
            } else {
                if let suggestion = request.suggestion {
                    Text(alwaysAllowText(suggestion))
                        .font(.caption2)
                        .foregroundStyle(suggestion.needsWarning ? Color.orange : Color.gray)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(alwaysAllowHelp)
                }
                buttonRow
            }
        }
        .padding(.horizontal, 4)
        .padding(.top, 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: request.id) {
            isArmed = false
            isEnteringReason = false
            reason = ""
            try? await Task.sleep(nanoseconds: 600_000_000)
            if !Task.isCancelled { isArmed = true }
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.bubble.fill")
                .foregroundStyle(.orange)
            Text(request.toolName)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
            Text(request.projectName)
                .font(.caption)
                .foregroundStyle(.gray)
                .lineLimit(1)
            Spacer(minLength: 8)
            if total > 1 {
                Text("1 of \(total)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.gray)
            }
        }
    }

    private var parameters: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: iconName)
                        .font(.caption)
                        .foregroundStyle(.gray)
                    Text(request.detail.primary)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.white)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if request.detail.hasHiddenCharacters {
                    Text("Contains hidden or control characters, shown as ⟨U+…⟩. Check carefully.")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
                if request.detail.primary.count > 200 || request.detail.primary.contains("\n") {
                    Text("Long input (\(request.detail.primary.count) characters) – scroll to read all of it before allowing.")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
                if let removed = request.detail.removed {
                    Text("Replaces:")
                        .font(.caption2)
                        .foregroundStyle(.gray)
                    Text(removed)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.red.opacity(0.85))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("With:")
                        .font(.caption2)
                        .foregroundStyle(.gray)
                }
                if let secondary = request.detail.secondary {
                    if request.detail.kind == .filePath {
                        Text(secondary)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.green.opacity(0.85))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Text(secondary)
                            .font(.caption)
                            .foregroundStyle(.gray)
                            .lineLimit(3)
                    }
                }
            }
            .padding(6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 8).fill(.white.opacity(0.06)))
    }

    private var buttonRow: some View {
        HStack(spacing: 8) {
            Button("Terminal") { manager.answerInTerminal(request.id) }
                .help("Answer this request in the terminal instead")
            Spacer(minLength: 4)
            Button("Deny") { isEnteringReason = true }
                .tint(.red)
            Button("Always allow") {
                if let suggestion = request.suggestion {
                    manager.decide(request.id, .allowAlways(suggestion))
                }
            }
            .disabled(request.suggestion == nil)
            .help(alwaysAllowHelp)
            Button("Allow") { manager.decide(request.id, .allow) }
                .buttonStyle(.borderedProminent)
                .tint(.green)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(!isArmed)
    }

    private var reasonRow: some View {
        HStack(spacing: 8) {
            TextField("Reason for Claude (optional)", text: $reason)
                .textFieldStyle(.roundedBorder)
                .focused($reasonFocused)
                .onSubmit { deny() }
            Button("Back") {
                isEnteringReason = false
                reason = ""
            }
            Button("Deny") { deny() }
                .buttonStyle(.borderedProminent)
                .tint(.red)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(!isArmed)
        .background(NotchKeyboardFocus())
        .onAppear {
            DispatchQueue.main.async { reasonFocused = true }
        }
    }

    private func deny() {
        let message = reason
        isEnteringReason = false
        reason = ""
        manager.decide(request.id, .deny(message: message))
    }
}

/// While this view is in a notch window, that window may become key so the reason field accepts typing.
/// When it goes away, keyboard focus returns to the frontmost app (usually the terminal).
struct NotchKeyboardFocus: NSViewRepresentable {
    func makeNSView(context: Context) -> FocusView { FocusView() }

    func updateNSView(_ nsView: FocusView, context: Context) {}

    static func dismantleNSView(_ nsView: FocusView, coordinator: ()) {
        nsView.relinquishKeyboardFocus()
    }

    final class FocusView: NSView {
        private weak var notchWindow: BoringNotchSkyLightWindow?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window = window as? BoringNotchSkyLightWindow else {
                relinquishKeyboardFocus()
                return
            }
            notchWindow = window
            window.allowsKeyboardFocus = true
            window.makeKey()
        }

        func relinquishKeyboardFocus() {
            guard let window = notchWindow else { return }
            notchWindow = nil
            let wasKey = window.isKeyWindow
            window.allowsKeyboardFocus = false
            if wasKey, let app = NSWorkspace.shared.frontmostApplication, app != NSRunningApplication.current {
                app.activate()
            }
        }
    }
}
