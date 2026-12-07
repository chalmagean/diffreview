import Foundation

/// Opening a file in VS Code, in the context of the project: its `code` command opens the
/// repository as the window's folder (or brings forward the window that has it open), and the
/// file in it at a line (code.visualstudio.com/docs/configure/command-line).
public enum VSCode {
    /// The bundle identifier of VS Code, to open the folder and file without the `code` command.
    public static let bundleIdentifier = "com.microsoft.VSCode"

    /// The arguments to `code` that open `path`, a path from the repository's root, at `line`
    /// (the top when there's none). The file opens as it is on disk, in the working tree.
    public static func arguments(path: String, root: URL, line: Int?) -> [String] {
        [root.path, "--goto", "\(root.appendingPathComponent(path).path):\(line ?? 1):1"]
    }

    /// The `code` executable: on PATH, else where "Shell Command: Install 'code' … in PATH"
    /// puts it, else inside the app (code.visualstudio.com/docs/setup/mac).
    public static func locate(environment: [String: String], home: String,
                              isExecutable: (String) -> Bool = FileManager.default.isExecutableFile(atPath:)) -> String? {
        let pathDirs = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        let inApp = "Visual Studio Code.app/Contents/Resources/app/bin"
        let fallbacks = ["/usr/local/bin", "/opt/homebrew/bin", "/Applications/" + inApp, home + "/Applications/" + inApp]
        for dir in pathDirs + fallbacks where !dir.isEmpty {
            let candidate = (dir as NSString).appendingPathComponent("code")
            if isExecutable(candidate) { return candidate }
        }
        return nil
    }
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
