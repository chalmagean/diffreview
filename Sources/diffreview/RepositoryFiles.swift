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

    /// Opens `path`, a path from the repository's root, in VS Code at `line`.
    func openInEditor(_ path: String, line: Int?) {
        guard let url = VSCode.url(path: path, root: root, line: line) else { return }
        NSWorkspace.shared.open(url)
    }
}
