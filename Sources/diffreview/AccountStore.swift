import AppKit
import DiffReviewCore
import Observation

/// The Claude account chats and the guide run as, shown in the status bar. Checked with
/// `claude auth status` in the same environment they get, at startup and again when the app
/// comes back to the front (after signing in elsewhere, say).
@MainActor
@Observable
final class AccountStore {
    enum State: Equatable {
        /// No `claude` to ask.
        case unavailable
        case checking
        case known(ClaudeAccount)
        case failed(String)
    }

    private(set) var state: State
    private(set) var isChecking = false

    private let claudePath: String?
    private let directory: URL
    @ObservationIgnored private var lastCheck: Date?
    @ObservationIgnored private var observer: NSObjectProtocol?

    init(claudePath: String?, directory: URL) {
        self.claudePath = claudePath
        self.directory = directory
        state = claudePath == nil ? .unavailable : .checking
        refresh()
        observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                // Not on every switch back: at most every 15 seconds.
                guard let self, Date().timeIntervalSince(self.lastCheck ?? .distantPast) > 15 else { return }
                self.refresh()
            }
        }
    }

    func refresh() {
        guard let claudePath, !isChecking else { return }
        isChecking = true
        lastCheck = Date()
        let directory = directory
        Task {
            let result = await Task.detached { Self.status(claudePath: claudePath, directory: directory) }.value
            isChecking = false
            switch result {
            case .success(let account): state = .known(account)
            case .failure(let error): state = .failed(error.message)
            }
        }
    }

    struct CheckError: Error {
        let message: String
    }

    /// Runs `claude auth status` and reads its JSON. It exits 1 when signed out, still printing
    /// it, so the output is read whatever the exit status.
    nonisolated private static func status(claudePath: String, directory: URL) -> Result<ClaudeAccount, CheckError> {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: claudePath)
        process.arguments = ClaudeAccount.statusArguments
        process.environment = ClaudeCommand.environment(ProcessInfo.processInfo.environment)
        process.currentDirectoryURL = directory
        let stdout = Pipe(), stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return .failure(CheckError(message: "Couldn't run claude: \(error.localizedDescription)"))
        }
        // A check that hangs is given up on rather than left running.
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 15, execute: timeout)
        let output = stdout.fileHandleForReading.readDataToEndOfFile()
        let errors = stderr.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timeout.cancel()
        if let account = ClaudeAccount.parse(output) { return .success(account) }
        let message = String(decoding: errors.isEmpty ? output : errors, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return .failure(CheckError(message: message.isEmpty ? "claude auth status exited with status \(process.terminationStatus)." : message))
    }
}
