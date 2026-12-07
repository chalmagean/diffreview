import Foundation

extension Git {
    /// Every file of the version under review, as paths from the repository's root: the
    /// working tree (without ignored files) for uncommitted changes, otherwise what's
    /// committed at the end of `range`.
    public func filePaths(range: CommitRange?) throws -> [String] {
        func list(_ args: [String]) throws -> [String] {
            try git(args).split(separator: "\0").map(String.init)
        }
        if let range { return try list(["ls-tree", "-r", "-z", "--name-only", "--full-tree", range.to]) }
        // Deleted files are still in the index, and files in conflict are in it several times.
        var seen = Set(try list(["ls-files", "-z", "--deleted"]))
        return try list(["ls-files", "-z", "--cached", "--others", "--exclude-standard"])
            // Entries ending in "/" are nested repositories.
            .filter { !$0.hasSuffix("/") && seen.insert($0).inserted }
    }

    /// A file's text in the version under review (see `filePaths`).
    public func content(atPath path: String, range: CommitRange?) throws -> String {
        guard let range else {
            guard let data = FileManager.default.contents(atPath: root.appendingPathComponent(path).path) else {
                throw GitError(message: "Could not read \(path)")
            }
            return String(decoding: data, as: UTF8.self)
        }
        return try git(["cat-file", "blob", "\(range.to):\(path)"])
    }
}
