import Foundation
import Testing
@testable import DiffReviewCore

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
