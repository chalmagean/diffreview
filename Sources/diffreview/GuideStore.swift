import AppKit
import DiffReviewCore
import Observation

/// The guide: Claude explaining the changes like a senior developer to a colleague new to the
/// codebase. Asked for once (it costs a Claude run), it first works out the branch's goal, the
/// problem it solves; then, for each file the reviewer asks about, a conversation in the chats
/// opens with Claude explaining that file's change in the light of the goal. Each file's
/// conversation forks the session that worked out the goal, so it knows the whole change.
@MainActor
@Observable
final class GuideStore {
    enum State: Equatable {
        /// Not asked for (and nothing saved for this diff).
        case off
        case working
        case ready(BranchBrief)
        case failed(String)
    }

    private(set) var state: State = .off
    /// What Claude has done so far while working out the goal ("Reading refunds.rb").
    private(set) var activity: [String] = []
    /// The reviewing session couldn't be forked, so the guide only knows the code.
    private(set) var forkError: String?

    private let files: [FileDiff]
    private let reviewing: String
    private let context: String?
    private let directory: URL
    private let chats: ChatStore
    private let cache: BriefCache
    private let fingerprint: String
    private let log: ClaudeLog
    /// The session that worked out the goal: each file's conversation forks it.
    @ObservationIgnored private var session: String?
    @ObservationIgnored private var run: ClaudeRun?
    @ObservationIgnored private var result: BranchBrief?
    @ObservationIgnored private var resultError: String?
    @ObservationIgnored private var runSession: String?
    /// The file on screen: the one **Explain** is for.
    private(set) var shownPath: String?
    @ObservationIgnored private var dwell: Task<Void, Never>?

    /// How long a file has to stay on screen before its thread is brought up: scrolling past
    /// files doesn't flick through their threads.
    static let dwellTime: Duration = .milliseconds(1200)

    init(files: [FileDiff], reviewing: String, context: String?, directory: URL, gitDir: URL, chats: ChatStore) {
        self.files = files
        self.reviewing = reviewing
        self.context = context
        self.directory = directory
        self.chats = chats
        cache = BriefCache(gitDir: gitDir)
        fingerprint = DiffFingerprint.of(files)
        log = ClaudeLog(url: gitDir.appendingPathComponent("diffreview/guide.log"))
        if let saved = cache.load(fingerprint: fingerprint) {
            state = .ready(saved.brief)
            session = saved.session
            chats.threadSource = saved.session
        }
    }

    var isAvailable: Bool { chats.isAvailable }
    var isOn: Bool { state != .off }

    var brief: BranchBrief? {
        if case .ready(let brief) = state { brief } else { nil }
    }

    /// Works out the branch's goal (again).
    func start() {
        guard state != .working else { return }
        forkError = nil
        begin(resume: chats.parentSession)
    }

    func stop() {
        run?.stop()
        dwell?.cancel()
    }

    // MARK: - Following the diff

    /// The file on screen can be explained: the goal is known and the file has no thread yet.
    var canExplainShownFile: Bool {
        guard isAvailable, brief != nil, let shownPath else { return false }
        return chats.thread(for: shownPath) == nil
    }

    /// The reviewer scrolled to a file. Once they've stayed on it a moment, its thread, if it
    /// has one, is brought up in the chats. Explaining a file costs a Claude run, so that only
    /// happens when they ask, with `explainShownFile`.
    func fileShown(_ path: String) {
        guard path != shownPath else { return }
        shownPath = path
        dwell?.cancel()
        guard brief != nil else { return }
        dwell = Task { [weak self] in
            try? await Task.sleep(for: Self.dwellTime)
            guard !Task.isCancelled else { return }
            self?.showThread(for: path)
        }
    }

    /// Opens a thread for the file on screen that starts with Claude explaining its change.
    func explainShownFile() {
        guard canExplainShownFile, let shownPath,
              let file = files.first(where: { $0.path == shownPath }) else { return }
        let chat = chats.open(file: shownPath, opening: FileGuidePrompt.make(file: file), forking: session, activate: false)
        chats.activeID = chat.id
        chats.isOpen = true
    }

    /// Brings up the file's thread, when it has one. A chat about the whole diff the reviewer
    /// is in isn't taken away from them.
    private func showThread(for path: String) {
        guard isAvailable, let chat = chats.thread(for: path) else { return }
        let inWholeDiffChat = chats.active.map { $0.file == nil } ?? false
        if !inWholeDiffChat { chats.activeID = chat.id }
    }

    // MARK: - Working out the goal

    private func begin(resume: String?) {
        guard let claudePath = chats.claudePath else {
            state = .failed("The claude command wasn't found on PATH or in ~/.local/bin.")
            return
        }
        state = .working
        activity = []
        result = nil
        resultError = nil
        runSession = nil
        let prompt = BriefPrompt.make(reviewing: reviewing, context: context, files: files)
        do {
            run = try ClaudeRun(
                executable: claudePath, arguments: BriefCommand.arguments(resume: resume),
                directory: directory, prompt: prompt, log: log,
                onLines: { [weak self] lines in self?.read(lines) },
                onEnd: { [weak self] ending in self?.ended(ending, resume: resume) })
        } catch {
            state = .failed("Couldn't start claude: \(error.localizedDescription)")
        }
    }

    private func read(_ lines: [String]) {
        for line in lines {
            for event in ClaudeStream.parse(line) {
                switch event {
                case .session(let id):
                    runSession = id
                case .tool(let description):
                    activity.append(description)
                case .result(let text, let isError, let session):
                    if let session { runSession = session }
                    if isError { resultError = text }
                default:
                    break
                }
            }
            if StructuredOutput.isResultLine(line), let brief = StructuredOutput.decode(BranchBrief.self, resultLine: line) {
                result = brief
            }
        }
    }

    private func ended(_ ending: ClaudeRun.Ending, resume: String?) {
        run = nil
        if let result {
            try? cache.save(result, session: runSession, fingerprint: fingerprint)
            session = runSession
            chats.threadSource = runSession
            state = .ready(result)
            return
        }
        if ending.stopped {
            state = .off
            return
        }
        let reason = resultError ?? ending.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        // The reviewing session couldn't be forked (it may not have been saved yet): try
        // again in a fresh session, which only knows the code.
        if resume != nil, ending.status != 0 {
            forkError = reason.isEmpty ? "claude exited with status \(ending.status)." : reason
            begin(resume: nil)
            return
        }
        state = .failed(reason.isEmpty
            ? "Claude finished without working out the branch's goal. The run is logged in .git/diffreview/guide.log."
            : reason)
    }
}
