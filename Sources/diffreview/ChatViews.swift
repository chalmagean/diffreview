import AppKit
import DiffReviewCore
import SwiftUI

/// Text in the chats, as chosen in Settings. Reading it from a view body makes that view
/// follow changes.
@MainActor private var chatFont: Font { ChatTextSettings.shared.font() }
@MainActor private var chatTheme: ChatTheme { ChatTextSettings.shared.theme }

/// The "Ask Claude" chats, on the right of the diff: the guide's take on the branch at the top,
/// then like an accordion: the list of chats, or one chat opened to fill the sidebar, folding
/// back into the list when closed. With the guide on, the file on screen's conversation opens
/// by itself.
struct ChatSidebar: View {
    @Bindable var chats: ChatStore
    let guide: GuideStore
    /// Scrolls the diff to the code a chat is about.
    let onReveal: (Chat) -> Void
    /// Scrolls the diff to the lines a question was about.
    let onRevealLines: (ChatContext) -> Void
    /// Shows a file an answer mentions (the chat stays as it is).
    let onOpenMention: (FileMention) -> Void
    /// Finds the files answers mention.
    let mentions: FileMentionFinder
    /// Starts a chat about the whole diff.
    let onAskAboutReview: (String) -> Void

    var body: some View {
        VStack(spacing: 0) {
            GuideCard(guide: guide)
            Divider()
            Group {
                if let chat = chats.active {
                    ChatView(chats: chats, chat: chat, onRevealLines: onRevealLines,
                             onCollapse: { withAnimation(.easeOut(duration: 0.15)) { chats.collapse() } })
                        // A fresh view per chat, so scroll position and focus don't carry over.
                        .id(chat.id)
                        .transition(.opacity)
                } else {
                    ChatList(chats: chats,
                             onOpen: { chat in
                                 withAnimation(.easeOut(duration: 0.15)) { chats.activeID = chat.id }
                                 onReveal(chat)
                             },
                             onAskAboutReview: onAskAboutReview)
                        .transition(.opacity)
                }
            }
            .frame(maxHeight: .infinity)
        }
        .chatThemed(chatTheme)
        // Links (files mentioned, and others) in the theme's accent.
        .tint(chatTheme.accent)
        // Files mentioned in answers are links: they open in the diff or beside it; other
        // links open as usual.
        .environment(\.fileMentions, mentions)
        .environment(\.openURL, OpenURLAction { url in
            guard let mention = FileMention(url: url) else { return .systemAction }
            onOpenMention(mention)
            return .handled
        })
    }
}

/// The top of the sidebar: the branch's goal, once the guide has worked it out, or the button
/// that starts the guide.
private struct GuideCard: View {
    let guide: GuideStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch guide.state {
            case .off:
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "graduationcap").foregroundStyle(.secondary).padding(.top, 2)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("New to this code?").font(ChatTextSettings.shared.font(weight: .semibold))
                        Text("Claude works out why these changes were made, then explains any file you ask it to. You can ask about anything it says.")
                            .font(ChatTextSettings.shared.font(scale: 0.9))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Explain this branch", action: guide.start)
                            .controlSize(.small)
                            .pointingHandCursor()
                    }
                }
            case .working:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Working out what this branch is for…").font(ChatTextSettings.shared.font(scale: 0.95))
                    Spacer()
                    Button("Stop", action: guide.stop).controlSize(.small).pointingHandCursor()
                }
                if let step = guide.activity.last {
                    Text(step)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
            case .ready(let brief):
                HStack(alignment: .firstTextBaseline) {
                    Text("WHAT THIS BRANCH IS FOR")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Color.accentColor)
                    Spacer()
                    Button(action: guide.start) {
                        Image(systemName: "arrow.clockwise").font(.system(size: 10))
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .pointingHandCursor()
                    .help("Work out the branch’s goal again")
                }
                Text(AnswerText.inline(brief.goal))
                    .font(ChatTextSettings.shared.font(scale: 1.05, weight: .semibold))
                    .lineSpacing(ChatTextSettings.shared.lineSpacing)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: ChatTextSettings.shared.preference.size * 38, alignment: .leading)
                // The same boxed folds as in the answers, so the long text reads the same way.
                if !brief.problem.isEmpty || !brief.approach.isEmpty {
                    VStack(alignment: .leading, spacing: ChatTextSettings.shared.paragraphSpacing * 0.4) {
                        if !brief.problem.isEmpty {
                            FoldView(title: "The problem", body: AnswerBlocks.split(brief.problem),
                                     stripe: chatTheme.problem)
                        }
                        if !brief.approach.isEmpty {
                            FoldView(title: "The approach", body: AnswerBlocks.split(brief.approach),
                                     stripe: chatTheme.approach)
                        }
                    }
                    .padding(.top, 6)
                }
                // Explaining a file is a Claude run of its own, so it waits to be asked for.
                if guide.canExplainShownFile, let path = guide.shownPath {
                    HStack(spacing: 8) {
                        Button(action: guide.explainShownFile) {
                            Label("Explain this file", systemImage: "text.magnifyingglass")
                        }
                        .controlSize(.small)
                        .pointingHandCursor()
                        .help("Ask Claude to explain this file's change, in its own thread")
                        Text((path as NSString).lastPathComponent)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                            .help(path)
                    }
                    .padding(.top, 6)
                }
            case .failed(let error):
                Label {
                    Text(error)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.red)
                }
                .font(.system(size: 11))
                Button("Try again", action: guide.start).controlSize(.small).pointingHandCursor()
            }
            if let error = guide.forkError {
                Text("Couldn't fork the Claude Code session that opened this review, so the guide comes from a new session that doesn't know the code's history. claude said: \(error)")
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(chatTheme.panel.opacity(0.5))
    }
}

/// Every chat, newest first, with a box at the bottom for asking about the whole diff.
private struct ChatList: View {
    let chats: ChatStore
    let onOpen: (Chat) -> Void
    let onAskAboutReview: (String) -> Void
    @State private var question = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Chats").font(ChatTextSettings.shared.font(scale: 1.05, weight: .semibold))
                Spacer()
                Button {
                    chats.isOpen = false
                } label: {
                    Image(systemName: "sidebar.right")
                }
                .buttonStyle(.borderless)
                .pointingHandCursor()
                .help("Hide the chats (⌥⌘C)")
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            Divider()
            if chats.chats.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "bubble.left.and.bubble.right").font(.system(size: 28)).foregroundStyle(.tertiary)
                    Text("Ask about the whole diff below, or select code and use **Ask Claude** in the comment box.")
                        .font(ChatTextSettings.shared.font(scale: 0.9))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(chats.chats.reversed()) { chat in
                            ChatRow(chat: chat, onOpen: { onOpen(chat) }, onDelete: { chats.delete(chat) })
                            Divider()
                        }
                    }
                }
            }
            Divider()
            ChatInput(text: $question, placeholder: "Ask about the whole diff…", isRunning: false,
                      focusOnAppear: chats.chats.isEmpty,
                      onSend: {
                          let text = question
                          question = ""
                          onAskAboutReview(text)
                      },
                      onStop: {})
        }
    }
}

/// A folded chat in the list: what it's about and what was asked first.
private struct ChatRow: View {
    let chat: Chat
    let onOpen: () -> Void
    let onDelete: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.top, 4)
            VStack(alignment: .leading, spacing: 3) {
                Text(chat.context.title)
                    .font(ChatTextSettings.shared.font(scale: 0.95, weight: .semibold))
                    .lineLimit(1).truncationMode(.middle)
                // What was asked first; for a conversation Claude opened, how its answer starts.
                let preview = chat.messages.first(where: { $0.role == .user })?.text
                    ?? chat.messages.first?.answer.text.components(separatedBy: "\n").first
                if let preview, !preview.isEmpty {
                    Text(preview)
                        .font(ChatTextSettings.shared.font(scale: 0.9))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 4)
            if chat.isRunning {
                ProgressView().controlSize(.small)
            }
            Button(action: onDelete) {
                Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .opacity(hovering ? 1 : 0)
            .padding(.top, 3)
            .help("Delete this chat")
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(Color.secondary.opacity(hovering ? 0.08 : 0))
        .contentShape(Rectangle())
        .onTapGesture(perform: onOpen)
        .onHover { hovering = $0 }
        .pointingHandCursor()
    }
}

/// The message box at the bottom of the list and of each chat. ⌘↩ sends.
private struct ChatInput: View {
    @Binding var text: String
    let placeholder: String
    let isRunning: Bool
    var focusOnAppear = true
    let onSend: () -> Void
    let onStop: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        let isEmpty = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        VStack(alignment: .trailing, spacing: 6) {
            TextEditor(text: $text)
                .font(chatFont)
                .focused($focused)
                .onKeyPress(.return, phases: .down) { press in
                    guard press.modifiers.contains(.command) else { return .ignored }
                    if !isRunning && !isEmpty { onSend() }
                    return .handled
                }
                .frame(minHeight: 44, maxHeight: 160)
                .fixedSize(horizontal: false, vertical: true)
                .scrollContentBackground(.hidden)
                .overlay(alignment: .topLeading) {
                    if text.isEmpty {
                        // Where TextEditor draws its first line.
                        Text(placeholder).font(chatFont).foregroundStyle(.tertiary)
                            .padding(.leading, 5).allowsHitTesting(false)
                    }
                }
                .padding(4)
                .background(RoundedRectangle(cornerRadius: 6).fill(chatTheme.panel))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))
            HStack {
                Text("⌘↩ to send").font(.caption2).foregroundStyle(.tertiary)
                Spacer()
                if isRunning {
                    Button("Stop", action: onStop)
                        .pointingHandCursor()
                } else {
                    Button("Send", action: onSend)
                        .buttonStyle(.borderedProminent)
                        .pointingHandCursor()
                        .disabled(isEmpty)
                }
            }
        }
        .padding(10)
        .onAppear {
            if focusOnAppear { DispatchQueue.main.async { focused = true } }
        }
    }
}

private struct ChatView: View {
    let chats: ChatStore
    @Bindable var chat: Chat
    let onRevealLines: (ChatContext) -> Void
    let onCollapse: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ChatHeader(chat: chat, onCollapse: onCollapse)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: ChatTextSettings.shared.paragraphSpacing * 1.6) {
                        ForEach(chat.messages) { message in
                            MessageView(message: message, isRunning: chat.isRunning && message.id == chat.answering,
                                        onRevealLines: onRevealLines)
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding(.horizontal, 20).padding(.vertical, 18)
                }
                .onChange(of: chat.messages.last?.answer) { proxy.scrollTo("bottom", anchor: .bottom) }
                .onChange(of: chat.messages.count) { proxy.scrollTo("bottom", anchor: .bottom) }
                .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            Divider()
            ChatInput(text: $chat.draft, placeholder: "Ask a follow-up…", isRunning: chat.isRunning,
                      onSend: send, onStop: { chats.stop(chat) })
        }
    }

    private func send() {
        guard !chat.isRunning else { return }
        let text = chat.draft
        chat.draft = ""
        chats.send(text, in: chat)
    }
}

/// The open chat's top bar: a close button back to the list (the code it's about is
/// highlighted in the diff), and a warning when the reviewing session couldn't be forked.
private struct ChatHeader: View {
    let chat: Chat
    let onCollapse: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(chat.context.title)
                    .font(ChatTextSettings.shared.font(scale: 0.95, weight: .semibold))
                    .lineLimit(1).truncationMode(.middle)
                    .padding(.leading, 6)
                Spacer()
                Button(action: onCollapse) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .pointingHandCursor()
                .keyboardShortcut(.cancelAction)
                .help("Close this chat, back to all chats (esc)")
            }
            if let error = chat.forkError {
                Label {
                    Text("Couldn't continue from the Claude Code session this chat started from, so a new session is answering. It can read the code but doesn't know its history. claude said: \(error)")
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 4)
    }
}

private struct MessageView: View {
    let message: Chat.Message
    let isRunning: Bool
    let onRevealLines: (ChatContext) -> Void

    var body: some View {
        switch message.role {
        case .user:
            VStack(alignment: .trailing, spacing: 5) {
                // In a file's thread, which lines the question is about; click to see them.
                if let about = message.about {
                    Button {
                        onRevealLines(about)
                    } label: {
                        Label(Self.linesLabel(about), systemImage: "text.alignleft")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .pointingHandCursor()
                    .help("Show these lines in the diff")
                }
                Text(message.text)
                    .font(chatFont)
                    .lineSpacing(ChatTextSettings.shared.lineSpacing)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: 12).fill(chatTheme.bubble))
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.leading, 30)
        case .assistant:
            VStack(alignment: .leading, spacing: 6) {
                let answer = message.answer
                // Who's speaking, so answers are easy to find in a long thread.
                Label("Claude", systemImage: "sparkle")
                    .font(ChatTextSettings.shared.font(scale: 0.8, weight: .semibold))
                    .foregroundStyle(chatTheme.accent)
                if !answer.activity.isEmpty {
                    ActivityList(activity: answer.activity, isRunning: isRunning && answer.text.isEmpty)
                }
                if !answer.text.isEmpty {
                    AnswerText(text: answer.text)
                }
                if let error = answer.error {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(chatFont).foregroundStyle(.red)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if isRunning && answer.text.isEmpty && answer.activity.isEmpty {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Thinking…").font(chatFont).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// "Lines 3–4" from a lines context's title ("a.rb · Lines 3–4"): the file is the thread's.
    private static func linesLabel(_ context: ChatContext) -> String {
        context.title.components(separatedBy: " · ").last ?? context.title
    }
}

/// The tools Claude used while answering: the last one, or all of them when expanded.
private struct ActivityList: View {
    let activity: [String]
    let isRunning: Bool
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Button {
                expanded.toggle()
            } label: {
                HStack(spacing: 4) {
                    if isRunning { ProgressView().controlSize(.mini) }
                    Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.system(size: 8))
                    Text(expanded || activity.count == 1 ? activity[0] : "\(activity.last!) (\(activity.count) steps)")
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            .buttonStyle(.plain)
            .pointingHandCursor()
            if expanded {
                ForEach(Array(activity.dropFirst().enumerated()), id: \.offset) { _, step in
                    Text(step).lineLimit(1).truncationMode(.middle).padding(.leading, 12)
                }
            }
        }
        .font(.system(size: 12)).foregroundStyle(.secondary)
    }
}

/// Finds the files an answer mentions, to make them links (none, outside the chats).
extension EnvironmentValues {
    @Entry var fileMentions: FileMentionFinder = .empty
}

/// Markdown from Claude, block by block: paragraphs, headings, lists, quotes, tables and
/// code. Text inside them gets inline styling (bold, italics, `code`, links), and the files
/// it mentions are links (opened through the `openURL` action the chats set).
struct AnswerText: View {
    let blocks: [AnswerBlocks.Block]
    @Environment(\.fileMentions) private var mentions

    init(text: String) {
        blocks = AnswerBlocks.split(text)
    }

    init(blocks: [AnswerBlocks.Block]) {
        self.blocks = blocks
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                view(for: block)
                    .padding(.top, index == 0 ? 0 : gap(before: block, after: blocks[index - 1]))
            }
        }
        // Lines of about 70 characters, however wide the sidebar: longer ones are hard to follow
        // back to the start of the next.
        .frame(maxWidth: ChatTextSettings.shared.preference.size * 38, alignment: .leading)
    }

    /// List items and folds sit close together, as one group; other blocks get a paragraph's
    /// space, headings more above them.
    private func gap(before block: AnswerBlocks.Block, after previous: AnswerBlocks.Block) -> CGFloat {
        let paragraph = ChatTextSettings.shared.paragraphSpacing
        switch (previous, block) {
        case (.listItem, .listItem): return paragraph * 0.45
        case (.fold, .fold): return paragraph * 0.4
        case (_, .heading): return paragraph * 1.5
        default: return paragraph
        }
    }

    @ViewBuilder private func view(for block: AnswerBlocks.Block) -> some View {
        switch block {
        case .prose(let prose):
            styled(prose)
        case .heading(let level, let title):
            Text(Self.inline(title, mentions: mentions))
                .font(ChatTextSettings.shared.font(scale: level == 1 ? 1.35 : level == 2 ? 1.2 : 1.05, weight: .semibold))
                .foregroundStyle(chatTheme.accent)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        case .listItem(let marker, let depth, let item):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(marker)
                    .font(ChatTextSettings.shared.font(weight: marker == "•" ? .bold : .semibold))
                    .foregroundStyle(chatTheme.accent)
                    .frame(minWidth: 16, alignment: .trailing)
                styled(item)
            }
            .padding(.leading, CGFloat(depth) * 22 + 2)
        case .quote(let quote):
            styled(quote)
                .foregroundStyle(.secondary)
                .padding(.leading, 12)
                .overlay(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 1.5).fill(chatTheme.accent.opacity(0.55)).frame(width: 3)
                }
        case .rule:
            Divider()
        case .fold(let title, let body):
            FoldView(title: title, body: body)
        case .table(let header, let rows):
            ScrollView(.horizontal) {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 5) {
                    GridRow {
                        ForEach(Array(header.enumerated()), id: \.offset) { _, cell in
                            Text(Self.inline(cell, mentions: mentions)).font(ChatTextSettings.shared.font(scale: 0.9, weight: .semibold))
                        }
                    }
                    Divider()
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        GridRow {
                            ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                                Text(Self.inline(cell, mentions: mentions)).font(ChatTextSettings.shared.font(scale: 0.9))
                            }
                        }
                    }
                }
                .textSelection(.enabled)
                .fixedSize()
                .padding(8)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 6).fill(chatTheme.panel))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.2)))
        case .code(let code, let language):
            ScrollView(.horizontal) {
                Text(Self.highlighted(code, language: language))
                    .font(codeFont)
                    .lineSpacing(4)
                    .textSelection(.enabled)
                    .fixedSize()
                    .padding(.horizontal, 14).padding(.vertical, 12)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(chatTheme.panel))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.18)))
        }
    }

    /// Running text in the chat font.
    private func styled(_ text: String) -> some View {
        Text(Self.inline(text, mentions: mentions))
            .font(chatFont)
            .lineSpacing(ChatTextSettings.shared.lineSpacing)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Inline markdown, with `code` in a monospaced font, a little smaller, on a tinted
    /// background with a thin space of padding either side (a run of text can't be padded, but
    /// the spaces take the background too), and bold a touch heavier than the text around it.
    /// Files it mentions that `mentions` knows become links to them.
    static func inline(_ text: String, mentions: FileMentionFinder = .empty) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        guard let parsed = try? AttributedString(markdown: text, options: options) else { return AttributedString(text) }
        let size = ChatTextSettings.shared.preference.size
        var styled = AttributedString()
        for run in parsed.runs {
            let intent = run.inlinePresentationIntent ?? []
            if intent.contains(.code) {
                var code = AttributedString("\u{202F}" + String(parsed[run.range].characters) + "\u{202F}")
                code.font = .system(size: size * 0.88, weight: .medium, design: .monospaced)
                code.foregroundColor = chatTheme.inlineCode
                code.backgroundColor = chatTheme.inlineCode.opacity(0.1)
                styled += code
            } else {
                var piece = AttributedString(parsed[run.range])
                if intent.contains(.stronglyEmphasized) {
                    piece.font = ChatTextSettings.shared.font(weight: .semibold)
                }
                styled += piece
            }
        }
        return linkingFiles(in: styled, mentions)
    }

    /// Code in the diff's syntax colours, when its language is one the diff knows; plain
    /// otherwise. Token positions count UTF-16 units of their line.
    static func highlighted(_ code: String, language: String?) -> AttributedString {
        let lines = code.components(separatedBy: "\n")
        let tokens = language.map { Syntax.tokenize(lines: lines, language: $0) } ?? lines.map { _ in [] }
        var out = AttributedString()
        for (number, line) in lines.enumerated() {
            if number > 0 { out += AttributedString("\n") }
            let units = Array(line.utf16)
            // Appends units[from..<to], in `color` if given.
            func piece(_ from: Int, _ to: Int, _ color: NSColor? = nil) {
                guard to > from else { return }
                var part = AttributedString(String(decoding: units[from..<to], as: UTF16.self))
                if let color { part.foregroundColor = Color(nsColor: color) }
                out += part
            }
            var at = 0
            for token in tokens[number].sorted(by: { $0.location < $1.location }) {
                let start = max(token.location, at)
                let end = min(token.location + token.length, units.count)
                guard end > start else { continue }
                piece(at, start)
                piece(start, end, SyntaxColors.color(for: token.kind))
                at = end
            }
            piece(at, units.count)
        }
        return out
    }

    /// Puts a link on every file mentioned in the text, and points links Claude wrote to a file
    /// ("[a.rb](app/a.rb#L3)") at that file.
    private static func linkingFiles(in text: AttributedString, _ mentions: FileMentionFinder) -> AttributedString {
        var text = text
        let written = text.runs.compactMap { run -> (Range<AttributedString.Index>, URL)? in
            guard let link = run.link, link.scheme == nil,
                  let mention = mentions.resolve(link.relativeString) else { return nil }
            return (run.range, mention.url)
        }
        for (range, url) in written { text[range].link = url }

        // Mentions are found in the plain characters; the same character offsets are used to
        // find them in the attributed text.
        let plain = String(text.characters)
        for match in mentions.mentions(in: plain) {
            let offset = plain.distance(from: plain.startIndex, to: match.range.lowerBound)
            let length = plain.distance(from: match.range.lowerBound, to: match.range.upperBound)
            let start = text.characters.index(text.startIndex, offsetBy: offset)
            let end = text.characters.index(start, offsetBy: length)
            // A mention inside a link Claude wrote keeps that link.
            guard !text[start..<end].runs.contains(where: { $0.link != nil }) else { continue }
            text[start..<end].link = match.mention.url
        }
        return text
    }
}

/// A folded section of an answer (`<details>`): its title, and the rest when it's opened.
private struct FoldView: View {
    let title: String
    let body_: [AnswerBlocks.Block]
    /// A colour down the fold's left edge (and on its chevron), telling it apart from others.
    let stripe: Color?
    @State private var open = false
    @State private var hovering = false

    init(title: String, body: [AnswerBlocks.Block], stripe: Color? = nil) {
        self.title = title
        self.body_ = body
        self.stripe = stripe
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeOut(duration: 0.15)) { open.toggle() }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .rotationEffect(.degrees(open ? 90 : 0))
                        .foregroundStyle(stripe ?? chatTheme.accent)
                    Text(AnswerText.inline(title))
                        .font(ChatTextSettings.shared.font(weight: .medium))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .pointingHandCursor()
            if open {
                Divider().padding(.horizontal, 14)
                // AnyView: a fold's body is an answer of its own, and could hold folds.
                AnyView(AnswerText(blocks: body_))
                    .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 14)
            }
        }
        .background(RoundedRectangle(cornerRadius: 10).fill(chatTheme.panel.opacity(hovering || open ? 1 : 0.65)))
        .overlay(alignment: .leading) {
            if let stripe { Rectangle().fill(stripe).frame(width: 3) }
        }
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.15)))
    }
}
