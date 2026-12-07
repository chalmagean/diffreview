import AppKit
import DiffReviewCore
import Observation

/// One "Ask Claude" conversation: a file's thread (every question about the file or its lines,
/// and the guide's explanation of it), or a question about the whole diff. Its first message
/// forks the Claude Code session that opened the review (or the guide's), so it answers knowing
/// how the code came to be; follow-ups continue the fork. That session is never changed.
@MainActor
@Observable
final class Chat: Identifiable {
    struct Message: Identifiable {
        enum Role { case user, assistant }
        let id = UUID()
        let role: Role
        /// What the user typed (user messages).
        var text: String
        /// The lines a question is about, when it's about some (user messages).
        var about: ChatContext?
        var answer = ChatAnswer()
    }

    let id = UUID()
    let context: ChatContext
    /// The file this chat is the thread of; nil for a question about the whole diff.
    let file: String?
    var messages: [Message] = []
    /// Questions asked while Claude was still answering, sent in turn.
    var queued: [(question: String, about: ChatContext?)] = []
    /// This chat's own session, once Claude has started it.
    var sessionID: String?
    /// The session the chat began as a copy of: the reviewing one, or the one that worked out
    /// the branch's goal (the guide's). nil: a fresh session.
    let forkSource: String?
    /// The chat began as a copy of `forkSource` (false: a fresh session).
    var isForked: Bool
    /// Why the session couldn't be forked, when the chat fell back to a fresh one.
    var forkError: String?
    var isRunning: Bool { run != nil }
    var draft = ""

    @ObservationIgnored fileprivate var run: ClaudeRun?

    init(context: ChatContext, forkSource: String?, file: String? = nil) {
        self.context = context
        self.forkSource = forkSource
        self.isForked = forkSource != nil
        self.file = file
    }

    /// What's highlighted in the diff while the chat is open: the lines of the latest question
    /// about some, else what the chat is about.
    var focus: ChatContext {
        messages.last(where: { $0.about != nil })?.about ?? context
    }

    /// The message Claude is writing, or wrote last.
    var answering: Message.ID? {
        messages.last(where: { $0.role == .assistant })?.id
    }
}

@MainActor
@Observable
final class ChatStore {
    var chats: [Chat] = []
    var activeID: UUID?
    var isOpen = false

    /// The `claude` executable; nil when it isn't installed, and asking is unavailable.
    let claudePath: String?
    /// The Claude Code session that opened the review.
    let parentSession: String?
    /// What's under review, named in each chat's first message.
    private let reviewing: String
    private let directory: URL
    private let log: ClaudeLog

    init(directory: URL, gitDir: URL, reviewing: String, sessionArgument: String?) {
        let env = ProcessInfo.processInfo.environment
        self.directory = directory
        self.log = ClaudeLog(url: gitDir.appendingPathComponent("diffreview/chats.log"))
        self.reviewing = reviewing
        parentSession = ClaudeCommand.parentSession(argument: sessionArgument, environment: env)
        claudePath = ClaudeCommand.locate(environment: env, home: NSHomeDirectory())
    }

    var isAvailable: Bool { claudePath != nil }
    var active: Chat? { chats.first { $0.id == activeID } }

    /// The session new file threads fork: the guide's, once it has worked out the branch's
    /// goal, so they know the whole change. nil: the session that opened the review.
    var threadSource: String?

    /// The file's thread, if it has one.
    func thread(for path: String) -> Chat? {
        chats.first { $0.file == path }
    }

    /// Asks about `context` and opens the chat. A question about a file or its lines goes into
    /// that file's thread (started if there's none yet), with the lines quoted; a question
    /// about the whole diff starts a chat of its own.
    func ask(_ question: String, about context: ChatContext) {
        let chat: Chat
        if context.path.isEmpty {
            chat = Chat(context: context, forkSource: parentSession)
            chats.append(chat)
        } else {
            chat = thread(for: context.path) ?? startThread(context.path)
        }
        activeID = chat.id
        isOpen = true
        submit(ChatPrompt.followUp(question), about: context.startAnchor == nil ? nil : context, in: chat)
    }

    /// Starts a file's thread with Claude speaking first: `prompt` is sent but not shown, and
    /// its answer is the thread's first message (the guide's explanation of the file). It forks
    /// `session` when given, else `threadSource`, else the session that opened the review.
    @discardableResult
    func open(file path: String, opening prompt: String, forking session: String?, activate: Bool) -> Chat {
        let chat = startThread(path, forking: session)
        if activate {
            activeID = chat.id
            isOpen = true
        }
        chat.messages.append(.init(role: .assistant, text: ""))
        run(prompt, resume: chat.isForked ? chat.forkSource : nil, fork: true, in: chat)
        return chat
    }

    private func startThread(_ path: String, forking session: String? = nil) -> Chat {
        let chat = Chat(context: .file(path: path), forkSource: session ?? threadSource ?? parentSession, file: path)
        chats.append(chat)
        return chat
    }

    /// A follow-up typed in the chat.
    func send(_ text: String, in chat: Chat) {
        submit(ChatPrompt.followUp(text), about: nil, in: chat)
    }

    /// Shows the question in the chat and sends it, or queues it while Claude is still answering.
    private func submit(_ question: String, about lines: ChatContext?, in chat: Chat) {
        guard !question.isEmpty else { return }
        chat.messages.append(.init(role: .user, text: question, about: lines))
        if chat.isRunning {
            chat.queued.append((question, lines))
        } else {
            dispatch(question, about: lines, in: chat)
        }
    }

    private func dispatch(_ question: String, about lines: ChatContext?, in chat: Chat) {
        chat.messages.append(.init(role: .assistant, text: ""))
        // Until Claude has started the chat's session (or if it never did), a message is the
        // chat's first: it frames the question and carries the code it's about.
        if let session = chat.sessionID {
            let prompt = lines.map { ChatPrompt.question(question, about: $0) } ?? question
            run(prompt, resume: session, fork: false, in: chat)
        } else {
            let prompt = ChatPrompt.first(question: question, context: lines ?? chat.context, reviewing: reviewing)
            run(prompt, resume: chat.isForked ? chat.forkSource : nil, fork: true, in: chat)
        }
    }

    /// Sends the next queued question, once Claude has finished answering.
    private func sendQueued(_ chat: Chat) {
        guard !chat.isRunning, !chat.queued.isEmpty else { return }
        let next = chat.queued.removeFirst()
        dispatch(next.question, about: next.about, in: chat)
    }

    /// Stops the answer, and drops the questions waiting behind it (they stay shown, unanswered).
    func stop(_ chat: Chat) {
        chat.queued.removeAll()
        chat.run?.stop()
    }

    /// Removes a chat (stopping its answer); if it was open, the sidebar goes back to the list.
    func delete(_ chat: Chat) {
        stop(chat)
        chats.removeAll { $0.id == chat.id }
        if activeID == chat.id { activeID = nil }
    }

    /// Back to the list of chats.
    func collapse() {
        activeID = nil
    }

    /// Before the app exits: no `claude` is left running on its own.
    func stopAll() {
        for chat in chats { chat.run?.stop() }
    }

    // MARK: - Running claude

    private func run(_ prompt: String, resume: String?, fork: Bool, in chat: Chat) {
        guard let claudePath else {
            finish(chat, error: "The claude command wasn't found on PATH or in ~/.local/bin.")
            return
        }
        do {
            chat.run = try ClaudeRun(
                executable: claudePath, arguments: ClaudeCommand.arguments(resume: resume, fork: fork),
                directory: directory, prompt: prompt, log: log,
                onLines: { [weak self] lines in self?.apply(lines.flatMap(ClaudeStream.parse), to: chat) },
                onEnd: { [weak self] ending in self?.ended(chat, ending, resume: resume, fork: fork, prompt: prompt) })
        } catch {
            finish(chat, error: "Couldn't start claude: \(error.localizedDescription)")
        }
    }

    /// The answer being written: the last of Claude's messages (questions queued meanwhile
    /// come after it).
    private func answerIndex(_ chat: Chat) -> Int? {
        chat.messages.lastIndex { $0.role == .assistant }
    }

    private func apply(_ events: [ClaudeEvent], to chat: Chat) {
        guard let last = answerIndex(chat) else { return }
        for event in events {
            switch event {
            case .session(let id):
                chat.sessionID = id
            case .result(_, _, let session?):
                chat.sessionID = session
            default:
                break
            }
            chat.messages[last].answer.apply(event)
        }
    }

    private func ended(_ chat: Chat, _ ending: ClaudeRun.Ending, resume: String?, fork: Bool, prompt: String) {
        chat.run = nil
        // Whatever happened, the next question asked meanwhile goes now (unless a retry is running).
        defer { if !ending.stopped { sendQueued(chat) } }
        guard let last = answerIndex(chat) else { return }
        var answer = chat.messages[last].answer
        // The reviewing session couldn't be forked (it may not have been saved yet):
        // ask again in a fresh session, which only knows the code.
        if fork, resume != nil, !ending.stopped, answer.text.isEmpty, ending.status != 0 || answer.error != nil {
            let reason = answer.error ?? ending.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            chat.forkError = reason.isEmpty ? "claude exited with status \(ending.status)." : reason
            chat.isForked = false
            chat.sessionID = nil
            chat.messages[last].answer = ChatAnswer()
            run(prompt, resume: nil, fork: true, in: chat)
            return
        }
        guard !answer.isDone else { return }
        if ending.stopped {
            answer.apply(.result(text: answer.text.isEmpty ? "Stopped." : "", isError: answer.text.isEmpty, session: nil))
        } else {
            let message = ending.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            answer.apply(.result(text: message.isEmpty ? "claude exited with status \(ending.status)." : message,
                                 isError: true, session: nil))
        }
        chat.messages[last].answer = answer
    }

    private func finish(_ chat: Chat, error: String) {
        guard let last = answerIndex(chat) else { return }
        chat.messages[last].answer.apply(.result(text: error, isError: true, session: nil))
    }
}
