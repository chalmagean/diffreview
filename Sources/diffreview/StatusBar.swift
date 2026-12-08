import AppKit
import DiffReviewCore
import SwiftUI

/// Along the bottom of the window: the Claude account chats and the guide run as (you may
/// have several, one per config folder), and a warning when its sign-in is about to stop them.
struct StatusBar: View {
    let account: AccountStore

    var body: some View {
        HStack(spacing: 8) {
            content
            Spacer(minLength: 8)
            if account.isChecking, case .known = account.state {
                ProgressView().controlSize(.mini)
            }
            if account.state != .unavailable {
                Button {
                    account.refresh()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .pointingHandCursor()
                .disabled(account.isChecking)
                .help("Check the Claude account again")
            }
        }
        .font(.system(size: 11))
        .lineLimit(1)
        .padding(.horizontal, 12)
        .frame(height: 24)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    @ViewBuilder private var content: some View {
        switch account.state {
        case .unavailable:
            Label("Claude Code isn't installed, so chats and the guide are off", systemImage: "person.crop.circle.badge.xmark")
                .foregroundStyle(.secondary)
        case .checking:
            ProgressView().controlSize(.mini)
            Text("Checking the Claude account…").foregroundStyle(.secondary)
        case .failed(let message):
            Label("Couldn't check the Claude account", systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange)
                .help(message)
        case .known(let known):
            AccountSummary(account: known)
        }
    }
}

private struct AccountSummary: View {
    let account: ClaudeAccount

    var body: some View {
        let home = NSHomeDirectory()
        let warning = account.warning()
        Image(systemName: account.loggedIn ? "person.crop.circle" : "person.crop.circle.badge.exclamationmark")
            .foregroundStyle(warning == nil ? Color.secondary : Color.orange)
        Text(account.name).fontWeight(.medium)
            .textSelection(.enabled)
        if let plan = account.plan {
            Text(plan).foregroundStyle(.secondary)
        }
        if let folder = account.folder(home: home) {
            Text("·").foregroundStyle(.tertiary)
            Text(folder)
                .foregroundStyle(.secondary)
                .help("The Claude Code config folder (CLAUDE_CONFIG_DIR) chats and the guide use: each has its own sign-in")
        }
        if let warning {
            let command = account.signInCommand(home: home)
            Text("·").foregroundStyle(.tertiary)
            Label(warning, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
            } label: {
                Text("Copy sign-in command")
            }
            .buttonStyle(.link)
            .pointingHandCursor()
            .help(command)
        }
    }
}
