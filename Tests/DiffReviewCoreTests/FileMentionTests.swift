import Foundation
import Testing
@testable import DiffReviewCore

@Suite("File mentions in answers")
struct FileMentionTests {
    private let finder = FileMentionFinder(
        changed: ["app/services/render.rb", "app/models/report.rb"],
        all: ["app/services/render.rb", "app/models/report.rb", "lib/pdf/render.rb", "config/routes.rb",
              "README.md", "app/views/report.html.erb"])

    /// The mentions found, as "text → path:start-end".
    private func found(_ text: String) -> [String] {
        finder.mentions(in: text).map { match in
            let lines = match.mention.startLine.map { start in
                ":\(start)" + (match.mention.endLine.map { $0 == start ? "" : "-\($0)" } ?? "")
            } ?? ""
            return "\(text[match.range]) → \(match.mention.path)\(lines)"
        }
    }

    @Test("a full path is a mention of that file")
    func fullPath() {
        #expect(found("See app/services/render.rb for how.") == ["app/services/render.rb → app/services/render.rb"])
    }

    @Test("lines after a colon, a range with a hyphen or an en dash, or GitHub's #L form")
    func lines() {
        #expect(found("config/routes.rb:12") == ["config/routes.rb:12 → config/routes.rb:12"])
        #expect(found("config/routes.rb:12-20 and config/routes.rb:3–4") ==
                ["config/routes.rb:12-20 → config/routes.rb:12-20", "config/routes.rb:3–4 → config/routes.rb:3-4"])
        #expect(found("config/routes.rb#L5-L9") == ["config/routes.rb#L5-L9 → config/routes.rb:5-9"])
    }

    @Test("a file name alone is a mention when only one file has it, preferring the changed one")
    func fileName() {
        #expect(found("report.rb") == ["report.rb → app/models/report.rb"])
        // render.rb is in two places, but only one of them is changed.
        #expect(found("render.rb:3") == ["render.rb:3 → app/services/render.rb:3"])
        #expect(found("services/render.rb") == ["services/render.rb → app/services/render.rb"])
    }

    @Test("a name more than one unchanged file has is left alone")
    func ambiguous() {
        let finder = FileMentionFinder(changed: [], all: ["a/x.rb", "b/x.rb"])
        #expect(finder.mentions(in: "x.rb").isEmpty)
    }

    @Test("an absolute path inside the repository, or one starting ./, is a mention")
    func absolute() {
        #expect(found("/Users/me/repo/config/routes.rb:7") == ["/Users/me/repo/config/routes.rb:7 → config/routes.rb:7"])
        #expect(found("./README.md") == ["./README.md → README.md"])
    }

    @Test("punctuation after a mention isn't part of it")
    func punctuation() {
        #expect(found("Read README.md.") == ["README.md → README.md"])
        #expect(found("(config/routes.rb:12),") == ["config/routes.rb:12 → config/routes.rb:12"])
    }

    @Test("files with more than one dot, and words that only look like files, aren't confused")
    func lookalikes() {
        #expect(found("app/views/report.html.erb") == ["app/views/report.html.erb → app/views/report.html.erb"])
        #expect(found("e.g. the Report.call method, version 1.2, nothing.rb") == [])
    }

    @Test("several mentions in one text, in order")
    func several() {
        #expect(found("README.md then report.rb") == ["README.md → README.md", "report.rb → app/models/report.rb"])
    }

    @Test("a link's target is resolved the same way")
    func resolve() {
        #expect(finder.resolve("app/models/report.rb#L3") == FileMention(path: "app/models/report.rb", startLine: 3, endLine: 3))
        #expect(finder.resolve("https://example.com/report.rb") == nil)
        #expect(finder.resolve("nowhere.rb") == nil)
    }

    @Test("a mention round-trips through the link the chat puts on it")
    func url() {
        let mention = FileMention(path: "app/a b.rb", startLine: 3, endLine: 9)
        #expect(FileMention(url: mention.url) == mention)
        #expect(FileMention(url: FileMention(path: "x.rb").url) == FileMention(path: "x.rb"))
        #expect(FileMention(url: URL(string: "https://example.com")!) == nil)
    }
}
