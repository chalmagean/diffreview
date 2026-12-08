import Foundation
import Testing
@testable import DiffReviewCore

/// A modified file: line 3 replaced, line 4 added (new numbering), old line 3 deleted.
private let modified = FileDiff(oldPath: "app/refunds.rb", newPath: "app/refunds.rb", hunks: [
    Hunk(oldStart: 2, oldCount: 2, newStart: 2, newCount: 3, lines: [
        DiffLine(kind: .context, text: "def create", oldNumber: 2, newNumber: 2),
        DiffLine(kind: .deletion, text: "  refund!", oldNumber: 3, newNumber: nil),
        DiffLine(kind: .addition, text: "  policy.check", oldNumber: nil, newNumber: 3),
        DiffLine(kind: .addition, text: "  refund!", oldNumber: nil, newNumber: 4),
    ]),
])

private let added = FileDiff(oldPath: nil, newPath: "app/policy.rb", status: .added, hunks: [
    Hunk(oldStart: 0, oldCount: 0, newStart: 1, newCount: 2, lines: [
        DiffLine(kind: .addition, text: "class Policy", oldNumber: nil, newNumber: 1),
        DiffLine(kind: .addition, text: "end", oldNumber: nil, newNumber: 2),
    ]),
])

@Suite("Answers: folded sections")
struct AnswerFoldTests {
    @Test("a <details> section is a fold: its summary is the title, its body more blocks")
    func fold() {
        let text = """
            The policy now decides.

            <details>
            <summary>Why it's built this way</summary>

            So refunds have **one** place to change.

            - It's easy to test.
            </details>

            That's it.
            """
        #expect(AnswerBlocks.split(text) == [
            .prose("The policy now decides."),
            .fold(title: "Why it's built this way", body: [
                .prose("So refunds have **one** place to change."),
                .listItem(marker: "•", depth: 0, text: "It's easy to test."),
            ]),
            .prose("That's it."),
        ])
    }

    @Test("the summary can share a line with <details>, and the body can follow it on that line")
    func oneLine() {
        let text = "<details><summary>How it's better</summary>Fewer calls.</details>"
        #expect(AnswerBlocks.split(text) == [.fold(title: "How it's better", body: [.prose("Fewer calls.")])])
    }

    @Test("a fold still being streamed shows what's come so far")
    func streaming() {
        let text = "Intro.\n\n<details>\n<summary>Worth checking</summary>\n\nThe time"
        #expect(AnswerBlocks.split(text) == [
            .prose("Intro."),
            .fold(title: "Worth checking", body: [.prose("The time")]),
        ])
    }

    @Test("a fold with no summary is called More")
    func untitled() {
        #expect(AnswerBlocks.split("<details>\nHidden.\n</details>") == [.fold(title: "More", body: [.prose("Hidden.")])])
    }

    @Test("<details> inside a code block is code")
    func inCode() {
        let text = "```html\n<details>\n<summary>x</summary>\n</details>\n```"
        #expect(AnswerBlocks.split(text) == [.code("<details>\n<summary>x</summary>\n</details>", language: "html")])
    }
}

@Suite("Guide: the branch's goal")
struct BranchBriefTests {
    @Test("the goal is read from Claude's JSON; the approach can be left out")
    func decoding() throws {
        let json = #"{"goal": "G", "problem": "P"}"#
        let brief = try JSONDecoder().decode(BranchBrief.self, from: Data(json.utf8))
        #expect(brief == BranchBrief(goal: "G", problem: "P", approach: ""))
    }

    @Test("the prompt asks for the problem the branch solves, not a description of the new code")
    func prompt() {
        let prompt = BriefPrompt.make(reviewing: "Changes since main", context: "Reviewing a..b (2 commits).",
                                      files: [modified, added])
        #expect(prompt.contains("Changes since main"))
        #expect(prompt.contains("Reviewing a..b (2 commits)."))
        #expect(prompt.contains("- `app/refunds.rb` (+2 −1)"))
        #expect(prompt.contains("new to this codebase"))
        #expect(prompt.contains("Don't change any files"))
        #expect(prompt.contains("problem"))
        #expect(prompt.contains("git log"))
    }

    @Test("claude runs read-only, like a chat, held to the goal's schema")
    func arguments() throws {
        let args = BriefCommand.arguments(resume: "s1")
        #expect(args.starts(with: ClaudeCommand.arguments(resume: "s1", fork: true)))
        let schema = try #require(args.firstIndex(of: "--json-schema").map { args[$0 + 1] })
        let object = try #require(try JSONSerialization.jsonObject(with: Data(schema.utf8)) as? [String: Any])
        #expect(object["required"] as? [String] == ["goal", "problem", "approach"])
        #expect(!BriefCommand.arguments(resume: nil).contains("--resume"))
    }
}

@Suite("Guide: reading Claude's result")
struct StructuredOutputTests {
    private let body = #"{"goal": "G", "problem": "P", "approach": "A"}"#

    @Test("structured_output on the result line is used when it's there")
    func structured() {
        let line = #"{"type":"result","is_error":false,"result":"","structured_output":"# + body + "}"
        #expect(StructuredOutput.decode(BranchBrief.self, resultLine: line)?.goal == "G")
    }

    @Test("the result line is found whatever order its keys come in (claude puts type late)")
    func keyOrder() {
        let line = #"{"duration_api_ms":87299,"is_error":false,"type":"result","structured_output":"# + body + "}"
        #expect(StructuredOutput.isResultLine(line))
        #expect(StructuredOutput.decode(BranchBrief.self, resultLine: line)?.problem == "P")
        #expect(!StructuredOutput.isResultLine(#"{"type":"stream_event","event":{"type":"result"}}"#))
    }

    @Test("without structured_output, JSON in the answer text is used, fenced or bare")
    func text() throws {
        let fenced = "Here:\n\n```json\n\(body)\n```\n"
        let line = try String(decoding: JSONSerialization.data(withJSONObject: ["type": "result", "result": fenced]), as: UTF8.self)
        #expect(StructuredOutput.decode(BranchBrief.self, resultLine: line)?.approach == "A")
        #expect(StructuredOutput.decode(BranchBrief.self, text: "Sure. " + body + " Done.")?.goal == "G")
    }

    @Test("other lines, and answers with nothing in them, give nothing")
    func nothing() {
        #expect(StructuredOutput.decode(BranchBrief.self, resultLine: #"{"type":"assistant","message":{}}"#) == nil)
        #expect(StructuredOutput.decode(BranchBrief.self, resultLine: #"{"type":"result","result":"I couldn't."}"#) == nil)
        #expect(StructuredOutput.decode(BranchBrief.self, resultLine: "not json") == nil)
    }
}

@Suite("Guide: explaining a file")
struct FileGuidePromptTests {
    @Test("the opening asks for a short explanation tied to the branch's goal, with folds for more")
    func prompt() {
        let prompt = FileGuidePrompt.make(file: modified)
        #expect(prompt.contains("`app/refunds.rb`"))
        #expect(prompt.contains("goal"))
        #expect(prompt.contains("<details>"))
        #expect(prompt.contains("<summary>"))
        #expect(prompt.contains("Don't change any files"))
    }

    @Test("the file's diff is in the message, as a unified diff")
    func diff() {
        let prompt = FileGuidePrompt.make(file: modified)
        #expect(prompt.contains("```diff\n@@ -2,2 +2,3 @@\n def create\n-  refund!\n+  policy.check\n+  refund!\n```"))
    }

    @Test("a new file says so")
    func newFile() {
        #expect(FileGuidePrompt.make(file: added).contains("`app/policy.rb` (added, +2)"))
    }

    @Test("a long diff is cut, and says where to read the rest")
    func long() {
        let lines = (1...900).map { (n: Int) in DiffLine(kind: .addition, text: "line \(n)", oldNumber: nil, newNumber: n) }
        let big = FileDiff(oldPath: nil, newPath: "big.rb", status: .added,
                           hunks: [Hunk(oldStart: 0, oldCount: 0, newStart: 1, newCount: 900, lines: lines)])
        let prompt = FileGuidePrompt.make(file: big)
        #expect(prompt.contains("+line 400\n"))
        #expect(!prompt.contains("+line 401\n"))
        #expect(prompt.contains("500 more lines"))
    }
}

@Suite("Guide: fingerprint")
struct DiffFingerprintTests {
    @Test("the same diff always gives the same fingerprint")
    func stable() {
        #expect(DiffFingerprint.of([modified, added]) == DiffFingerprint.of([modified, added]))
        #expect(DiffFingerprint.of([modified]).count == 16)
    }

    @Test("any change to the diff gives another fingerprint")
    func changes() {
        var edited = modified
        edited.hunks[0].lines[2].text = "  policy.check!"
        #expect(DiffFingerprint.of([edited]) != DiffFingerprint.of([modified]))
        #expect(DiffFingerprint.of([added]) != DiffFingerprint.of([modified]))
    }
}

@Suite("Guide: cache")
struct BriefCacheTests {
    private func temporaryGitDir() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("brief-\(UUID().uuidString)")
    }

    @Test("a saved goal comes back for the same diff only, with the session that wrote it")
    func roundTrip() throws {
        let cache = BriefCache(gitDir: temporaryGitDir())
        let brief = BranchBrief(goal: "G", problem: "P", approach: "A")
        try cache.save(brief, session: "s1", fingerprint: "abc")
        #expect(cache.load(fingerprint: "abc") == BriefCache.Entry(brief: brief, session: "s1"))
        #expect(cache.load(fingerprint: "other") == nil)
        try? FileManager.default.removeItem(at: cache.url.deletingLastPathComponent().deletingLastPathComponent())
    }

    @Test("nothing saved, nothing loaded")
    func empty() {
        #expect(BriefCache(gitDir: temporaryGitDir()).load(fingerprint: "abc") == nil)
    }
}
