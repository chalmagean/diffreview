import AppKit
import DiffReviewCore
import Observation

/// The repository's files, and opening them in VS Code. Any file of the repository, as it is
/// in the working tree.
@MainActor
@Observable
final class RepositoryFiles {
    /// Finds the files Claude's answers mention, to make them links: the changed files at
    /// first, every file of the repository once they're listed (at startup, in the background).
    private(set) var mentions: FileMentionFinder

    @ObservationIgnored private let root: URL

    init(root: URL, changed: [String], list: @escaping @Sendable () throws -> [String]) {
        self.root = root
        mentions = FileMentionFinder(changed: changed, all: [])
        Task {
            // When they can't be listed, only the changed files become links.
            guard let paths = try? await Task.detached(operation: { try list() }).value else { return }
            mentions = FileMentionFinder(changed: changed, all: paths)
        }
    }

    /// Opens `path`, a path from the repository's root, in VS Code at `line`, in a window with
    /// the repository open as its folder, so the rest of the project is at hand.
    func openInEditor(_ path: String, line: Int?) {
        if let code = VSCode.locate(environment: ProcessInfo.processInfo.environment, home: NSHomeDirectory()) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: code)
            process.arguments = VSCode.arguments(path: path, root: root, line: line)
            // stdout is the review's output: nothing of code's may end up in it.
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            if (try? process.run()) != nil { return }
        }
        // Without the code command: the folder and the file, given to the app together. The
        // file opens in the folder's window, at its top.
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: VSCode.bundleIdentifier) else {
            NSSound.beep()
            return
        }
        NSWorkspace.shared.open([root, root.appendingPathComponent(path)], withApplicationAt: app,
                                configuration: NSWorkspace.OpenConfiguration())
    }
}
