import Foundation

/// Opening a file in VS Code, through its URL scheme: `vscode://file/{full path}:line:column`
/// (code.visualstudio.com/docs/configure/command-line, "Opening VS Code with URLs").
public enum VSCode {
    /// The link that opens `path`, a path from the repository's root, at `line` (the top when
    /// there's none). The file opens as it is on disk, in the working tree.
    public static func url(path: String, root: URL, line: Int?) -> URL? {
        let file = root.appendingPathComponent(path).path
        guard let escaped = file.addingPercentEncoding(withAllowedCharacters: pathAllowed) else { return nil }
        return URL(string: "vscode://file\(escaped):\(line ?? 1):1")
    }

    /// What can stay as it is in the path: URL path characters, but not ":" (it separates the
    /// line) nor ";" (some parsers end the path there).
    private static let pathAllowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: ":;"))
}

extension FileDiff {
    /// Where the file's first change is in its new version: the first added line, or where the
    /// first deleted lines were. Nil when there's no text change (binary, a mode change).
    public var firstChangedLine: Int? {
        guard let hunk = hunks.first else { return nil }
        // The new version's line before the one being looked at.
        var previous = hunk.newStart - 1
        for line in hunk.lines {
            switch line.kind {
            case .addition: return line.newNumber
            // A file emptied has its hunk start at line 0.
            case .deletion: return max(1, previous + 1)
            case .context: previous = line.newNumber ?? previous
            }
        }
        return max(1, hunk.newStart)
    }
}
