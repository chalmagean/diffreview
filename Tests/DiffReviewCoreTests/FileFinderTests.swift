import Foundation
import Testing
@testable import DiffReviewCore

@Suite("File finder")
struct FileFinderTests {
    private func search(_ query: String, in paths: [String]) -> [String] {
        FileFinder(paths: paths).search(query).map(\.path)
    }

    @Test("matches letters in order, not necessarily next to each other, ignoring case")
    func subsequence() {
        let paths = ["app/models/user.rb", "app/models/invoice.rb", "README.md"]
        #expect(search("usr", in: paths) == ["app/models/user.rb"])
        #expect(search("readme", in: paths) == ["README.md"])
        #expect(search("USER", in: paths) == ["app/models/user.rb"])
        #expect(search("rsu", in: paths).isEmpty)
    }

    @Test("a match in the file's name beats one in its folders")
    func nameFirst() {
        #expect(search("user", in: ["app/user/show.rb", "lib/deep/down/super_user.rb"])
            == ["lib/deep/down/super_user.rb", "app/user/show.rb"])
    }

    @Test("names starting with the query come first, the shortest of them on top")
    func prefixFirst() {
        #expect(search("user", in: ["a/super_user.rb", "a/user_spec.rb", "a/user.rb"])
            == ["a/user.rb", "a/user_spec.rb", "a/super_user.rb"])
    }

    @Test("starts of words beat letters scattered through a name")
    func wordStarts() {
        #expect(search("uc", in: ["a/launcher.rb", "a/the_users_controller.rb"]).first == "a/the_users_controller.rb")
        #expect(search("dt", in: ["a/Mydebt.swift", "a/MyDiffTable.swift"]).first == "a/MyDiffTable.swift")
    }

    @Test("a slash matches folders")
    func folders() {
        let paths = ["spec/models/user_spec.rb", "app/models/user.rb", "app/views/user.rb"]
        #expect(search("models/user", in: paths) == ["app/models/user.rb", "spec/models/user_spec.rb"])
    }

    @Test("words separated by spaces match in any order")
    func words() {
        let paths = ["spec/models/user_spec.rb", "app/models/user.rb", "spec/models/team_spec.rb"]
        #expect(search("spec user", in: paths) == ["spec/models/user_spec.rb"])
        #expect(search("user models", in: paths).first == "app/models/user.rb")
    }

    @Test("says which characters matched, as offsets into the path")
    func positions() {
        #expect(FileFinder(paths: ["app/user.rb"]).search("uer").first?.positions == [4, 6, 7])
        #expect(FileFinder(paths: ["app/user.rb"]).search("rb app").first?.positions == [0, 1, 2, 9, 10])
        // UTF-16 offsets: the emoji is two.
        #expect(FileFinder(paths: ["🎉/a.rb"]).search("a").first?.positions == [3])
    }

    @Test("returns no more than the limit, the best ones")
    func limit() {
        let paths = (0..<50).map { "x/other_user\($0).rb" } + ["x/user.rb"]
        #expect(FileFinder(paths: paths).search("user", limit: 1).map(\.path) == ["x/user.rb"])
    }

    @Test("with nothing typed: recent files, then changed ones, then the rest")
    func suggestions() {
        let finder = FileFinder(paths: ["a", "b", "c", "d", "e"])
        let found = finder.suggestions(recent: ["d", "gone", "b"], changed: ["c", "b"], current: nil)
        #expect(found.map(\.path) == ["d", "b", "c", "a", "e"])
    }

    @Test("the open file isn't suggested first, so Return goes back to the one before")
    func suggestionsSkipCurrent() {
        let finder = FileFinder(paths: ["a", "b", "c"])
        #expect(finder.suggestions(recent: ["c", "b"], changed: ["c"], current: "c").map(\.path) == ["b", "a", "c"])
    }

    @Test("a line number can follow the name")
    func lineNumbers() {
        #expect(FileQuery("user.rb:42") == FileQuery(text: "user.rb", line: 42))
        #expect(FileQuery("user.rb:42:7") == FileQuery(text: "user.rb", line: 42))
        #expect(FileQuery("user.rb:") == FileQuery(text: "user.rb", line: nil))
        #expect(FileQuery("user.rb") == FileQuery(text: "user.rb", line: nil))
        #expect(FileQuery("a:b") == FileQuery(text: "a:b", line: nil))
    }
}

@Suite("Repository files", .serialized)
struct RepositoryFilesTests {
    @Test("uncommitted changes: what's in the working tree, without ignored and deleted files")
    func workingTree() throws {
        let repo = try TempRepo()
        try repo.write(".gitignore", "ignored.txt\n")
        try repo.write("kept.txt", "old\n")
        try repo.write("deleted.txt", "x\n")
        try repo.commitAll()
        try repo.write("kept.txt", "new\n")
        try repo.write("dir/únew.txt", "u\n")
        try repo.write("ignored.txt", "i\n")
        try FileManager.default.removeItem(at: repo.url.appendingPathComponent("deleted.txt"))

        let git = try Git(directory: repo.url)
        #expect(Set(try git.filePaths(range: nil)) == [".gitignore", "kept.txt", "dir/únew.txt"])
        #expect(try git.content(atPath: "kept.txt", range: nil) == "new\n")
        #expect(throws: GitError.self) { try git.content(atPath: "deleted.txt", range: nil) }
    }

    @Test("committed work: the files as of the last commit under review")
    func committed() throws {
        let repo = try TempRepo()
        try repo.write("a.txt", "one\n")
        try repo.commitAll()
        try repo.write("sub/b.txt", "two\n")
        try repo.commitAll()
        try repo.write("later.txt", "three\n")
        try repo.write("a.txt", "changed\n")
        try repo.commitAll()

        // From a subfolder too: paths are always from the repository's root.
        let git = try Git(directory: repo.url.appendingPathComponent("sub"))
        let range = try git.commitRange(for: .commits("HEAD~1"))
        #expect(Set(try git.filePaths(range: range)) == ["a.txt", "sub/b.txt"])
        #expect(try git.content(atPath: "a.txt", range: range) == "one\n")
    }
}
