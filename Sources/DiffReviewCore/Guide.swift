import Foundation

// The guide: Claude explaining the changes the way a senior developer would to a colleague new
// to the codebase. First the branch's goal (the problem it solves), worked out once; then, for
// each file the reviewer looks at, a short explanation of that file's change in the light of
// the goal, which opens a conversation about it.

/// Why the branch exists, in a few sentences.
public struct BranchBrief: Codable, Equatable, Sendable {
    /// What the branch sets out to achieve, in one sentence.
    public var goal: String
    /// What was wrong, risky or missing before it: the reason for the work.
    public var problem: String
    /// How the branch goes about it, in broad strokes.
    public var approach: String

    public init(goal: String, problem: String, approach: String) {
        self.goal = goal
        self.problem = problem
        self.approach = approach
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        goal = try c.decode(String.self, forKey: .goal)
        problem = try c.decodeIfPresent(String.self, forKey: .problem) ?? ""
        approach = try c.decodeIfPresent(String.self, forKey: .approach) ?? ""
    }
}

public enum BriefPrompt {
    /// - Parameters:
    ///   - reviewing: what's under review ("Changes since main").
    ///   - context: the commits under review, when they're committed.
    public static func make(reviewing: String, context: String?, files: [FileDiff]) -> String {
        var prompt = """
            I'm reviewing these changes (\(reviewing)) in diffreview, and I'm new to this codebase. \
            Before I go through the files, I need to understand why this work was done. Don't \
            change any files: this is for reading, not a request for changes.

            """
        if let context { prompt += "\n\(context)\n" }
        prompt += """

            The files changed are:

            \(ChatContext.fileList(files))

            Work out the problem these changes solve. Read the commit messages (`git log`, \
            `git show`), the branch's name, any docs, READMEs or notes the changes add or edit, \
            and the code itself, and what you know of how it was written, if anything.

            Find the reason, not a description of the result. If the changes add a service, the \
            problem is not "there was no service": it's what went wrong, or could, without it \
            (say, untrusted input reaching vulnerable libraries inside the main app). If you \
            can't tell, say what's most likely and that it's a guess.

            Answer with:
            - goal: what the branch sets out to achieve, in one plain sentence.
            - problem: what was wrong, risky or missing before, as a markdown list ("- ") of \
            two to four short items, one problem each, one sentence each.
            - approach: how the changes go about it, in broad strokes, as a markdown list \
            ("- ") of two to five short items, one main change each, one sentence each, naming \
            the files that make it in `code`.

            Write for someone who doesn't know this codebase's names yet: plain words, markdown \
            for lists and `code` names only.
            """
        return prompt
    }
}

/// How `claude` is run for the branch's goal: like a chat (read-only, forking the reviewing
/// session), held to the goal's JSON schema.
public enum BriefCommand {
    public static func arguments(resume: String?) -> [String] {
        ClaudeCommand.arguments(resume: resume, fork: true) + ["--json-schema", schema]
    }

    public static let schema: String = {
        let text: [String: Any] = ["type": "string"]
        let schema: [String: Any] = [
            "type": "object",
            "properties": ["goal": text, "problem": text, "approach": text],
            "required": ["goal", "problem", "approach"],
        ]
        let data = try! JSONSerialization.data(withJSONObject: schema, options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }()
}

/// The opening of a file's conversation: what's sent, when the reviewer asks for the file, to a
/// fork of the session that worked out the branch's goal.
public enum FileGuidePrompt {
    /// Diff lines put in the message; past this, Claude is told to read the rest.
    static let lineLimit = 400

    public static func make(file: FileDiff) -> String {
        """
        I'm now looking at `\(file.path)` (\(ChatContext.summary(of: file))). Explain this file's \
        change to me the way a senior developer would to a colleague new to the codebase, in \
        the light of the branch's goal you worked out. Don't change any files.

        Keep it short and easy to read:
        - Start with two or three plain sentences: what changed in this file and what it does \
        for the branch's goal.
        - Then, for going deeper, two to four folded sections, each written as \
        `<details><summary>A short title</summary>` followed by a short paragraph or a few \
        bullets and `</details>`, with a blank line around the body. Pick what's useful for \
        this file: why it's built this way (and what else could have been done), how it's \
        better than before, how it connects to the rest of the change, what's worth checking.
        - A small or routine change needs only a sentence or two, and no sections.
        - No headings, no preamble, and don't repeat the branch's goal.

        Read the code around it if you need to. The file's diff:

        \(diffText(file))
        """
    }

    /// The file's changes as a fenced unified diff, cut at `lineLimit` lines.
    static func diffText(_ file: FileDiff) -> String {
        if file.isBinary { return "(a binary file)" }
        var lines: [String] = []
        var total = 0
        for hunk in file.hunks {
            lines.append(hunk.header)
            for line in hunk.lines {
                total += 1
                guard total <= lineLimit else { continue }
                switch line.kind {
                case .addition: lines.append("+" + line.text)
                case .deletion: lines.append("-" + line.text)
                case .context: lines.append(" " + line.text)
                }
            }
        }
        var text = "```diff\n" + lines.joined(separator: "\n") + "\n```"
        if total > lineLimit {
            text += "\n\n(\(total - lineLimit) more lines aren't shown: read the file for the rest.)"
        }
        return text
    }
}

/// Finds a `--json-schema` answer in what `claude` returned.
public enum StructuredOutput {
    /// Whether a stream-json line is the run's `result` message. Its keys come in no fixed
    /// order ("type" is near the end), so the line is parsed, but only when it could be one.
    public static func isResultLine(_ line: String) -> Bool {
        guard line.contains(#""type":"result""#),
              let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { return false }
        return object["type"] as? String == "result"
    }

    /// From the `result` line of `--output-format stream-json`: its `structured_output` (what
    /// `--json-schema` produces), else JSON in the answer text. nil for any other line.
    public static func decode<T: Decodable>(_ type: T.Type, resultLine line: String) -> T? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              object["type"] as? String == "result" else { return nil }
        if let structured = object["structured_output"] as? [String: Any],
           let data = try? JSONSerialization.data(withJSONObject: structured),
           let value = try? JSONDecoder().decode(T.self, from: data) {
            return value
        }
        return (object["result"] as? String).flatMap { decode(T.self, text: $0) }
    }

    /// From answer text: a fenced JSON block, or the outermost `{…}`.
    public static func decode<T: Decodable>(_ type: T.Type, text: String) -> T? {
        var candidates: [String] = []
        // Each fenced block's contents, the last first (the answer usually ends with it).
        let fences = text.components(separatedBy: "```")
        if fences.count >= 3 {
            for i in stride(from: fences.count - 2, through: 1, by: -2) {
                var block = fences[i]
                if block.hasPrefix("json") { block.removeFirst(4) }
                candidates.append(block)
            }
        }
        if let open = text.firstIndex(of: "{"), let close = text.lastIndex(of: "}"), open < close {
            candidates.append(String(text[open...close]))
        }
        for candidate in candidates {
            if let value = try? JSONDecoder().decode(T.self, from: Data(candidate.utf8)) { return value }
        }
        return nil
    }
}

/// Identifies a diff, to tell whether something saved is about it: 16 hex digits of a 64-bit
/// FNV-1a hash of every file's paths, status and lines. (Swift's `Hasher` is seeded
/// differently on every run, so it can't be used.)
public enum DiffFingerprint {
    public static func of(_ files: [FileDiff]) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        func add(_ text: String) {
            for byte in text.utf8 {
                hash ^= UInt64(byte)
                hash &*= 0x0000_0100_0000_01B3
            }
            // A separator, so "ab"+"c" and "a"+"bc" differ.
            hash ^= 0xFF
            hash &*= 0x0000_0100_0000_01B3
        }
        for file in files {
            add(file.oldPath ?? "")
            add(file.newPath ?? "")
            add(file.status.rawValue)
            for line in file.allLines {
                add(line.kind.rawValue + line.text)
            }
        }
        return String(format: "%016llx", hash)
    }
}

/// The branch's goal, at `<git-dir>/diffreview/brief.json`, with the fingerprint of the diff
/// it's about and the Claude Code session that worked it out (each file's conversation forks
/// it): reopening the same diff starts from it again.
public struct BriefCache: Sendable {
    public let url: URL

    public struct Entry: Codable, Equatable, Sendable {
        public var brief: BranchBrief
        public var session: String?

        public init(brief: BranchBrief, session: String?) {
            self.brief = brief
            self.session = session
        }
    }

    private struct Saved: Codable {
        var fingerprint: String
        var brief: BranchBrief
        var session: String?
    }

    public init(gitDir: URL) {
        url = gitDir.appendingPathComponent("diffreview", isDirectory: true).appendingPathComponent("brief.json")
    }

    public func load(fingerprint: String) -> Entry? {
        guard let data = try? Data(contentsOf: url),
              let saved = try? JSONDecoder().decode(Saved.self, from: data),
              saved.fingerprint == fingerprint else { return nil }
        return Entry(brief: saved.brief, session: saved.session)
    }

    public func save(_ brief: BranchBrief, session: String?, fingerprint: String) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(Saved(fingerprint: fingerprint, brief: brief, session: session)).write(to: url, options: .atomic)
    }
}
