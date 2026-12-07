import Foundation
import Testing
@testable import DiffReviewCore

@Suite("Opening files in VS Code")
struct EditorTests {
    private let root = URL(fileURLWithPath: "/Users/me/Work/app")

    @Test("a file of the repository opens at the line given, first column")
    func atLine() {
        #expect(VSCode.url(path: "app/models/user.rb", root: root, line: 42)?.absoluteString ==
            "vscode://file/Users/me/Work/app/app/models/user.rb:42:1")
    }

    @Test("with no line, at the top")
    func noLine() {
        #expect(VSCode.url(path: "README.md", root: root, line: nil)?.absoluteString ==
            "vscode://file/Users/me/Work/app/README.md:1:1")
    }

    @Test("spaces and other characters in the path are escaped")
    func escaping() {
        let url = VSCode.url(path: "docs/my notes#1.md", root: URL(fileURLWithPath: "/Users/me/My Work"), line: 3)
        #expect(url?.absoluteString == "vscode://file/Users/me/My%20Work/docs/my%20notes%231.md:3:1")
    }

    @Test("a changed file opens at its first added line")
    func firstAddedLine() {
        let file = FileDiff(oldPath: "a.rb", newPath: "a.rb", hunks: [
            Hunk(oldStart: 10, oldCount: 3, newStart: 10, newCount: 3, lines: [
                DiffLine(kind: .context, text: "x", oldNumber: 10, newNumber: 10),
                DiffLine(kind: .deletion, text: "y", oldNumber: 11, newNumber: nil),
                DiffLine(kind: .addition, text: "z", oldNumber: nil, newNumber: 11),
            ]),
        ])
        #expect(file.firstChangedLine == 11)
    }

    @Test("a file whose first change only deletes opens where the lines were")
    func deletionOnly() {
        let file = FileDiff(oldPath: "a.rb", newPath: "a.rb", hunks: [
            Hunk(oldStart: 5, oldCount: 2, newStart: 5, newCount: 1, lines: [
                DiffLine(kind: .context, text: "x", oldNumber: 5, newNumber: 5),
                DiffLine(kind: .deletion, text: "y", oldNumber: 6, newNumber: nil),
            ]),
        ])
        #expect(file.firstChangedLine == 6)
    }

    @Test("a file with no hunks (binary, a mode change) opens at the top")
    func noHunks() {
        #expect(FileDiff(oldPath: "a.png", newPath: "a.png", isBinary: true).firstChangedLine == nil)
    }
}
