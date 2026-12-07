import AppKit
import DiffReviewCore
import Observation

/// The guide: Claude explaining the changes like a senior developer to a colleague new to the
/// codebase. Asked for once (it costs a Claude run), it first works out the branch's goal, the
/// problem it solves; then each file the reviewer stays on gets a conversation in the chats
/// that opens with Claude explaining that file's change in the light of the goal. Each file's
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
    /// The file on screen, explained once the reviewer has stayed on it a moment.
    @ObservationIgnored private var shownPath: String?
    @ObservationIgnored private var dwell: Task<Void, Never>?

    /// How long a file has to stay on screen before it's explained: scrolling past files
    /// doesn't start a Claude run for each.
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

    /// Works out the branch's goal (again), then explains the file on screen.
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

    /// The reviewer scrolled to a file. Once they've stayed on it a moment (and the goal is
    /// known), its conversation is opened, explaining it if that hasn't been done yet.
    func fileShown(_ path: String) {
        guard path != shownPath else { return }
        shownPath = path
        dwell?.cancel()
        guard brief != nil else { return }
        dwell = Task { [weak self] in
            try? await Task.sleep(for: Self.dwellTime)
            guard !Task.isCancelled else { return }
            self?.follow(path)
        }
    }

    /// Opens the file's thread in the chats, explaining the file first when it has none yet (a
    /// thread started by a question already has its conversation going). A chat about the whole
    /// diff the reviewer is in isn't taken away from them.
    private func follow(_ path: String) {
        guard isAvailable, brief != nil, let file = files.first(where: { $0.path == path }) else { return }
        let chat = chats.thread(for: path)
            ?? chats.open(file: path, opening: FileGuidePrompt.make(file: file), forking: session, activate: false)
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
            if let shownPath { follow(shownPath) }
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
