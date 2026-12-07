import Foundation
import Testing
@testable import DiffReviewCore

@Suite("Opening files in VS Code")
struct EditorTests {
    private let root = URL(fileURLWithPath: "/Users/me/Work/app")

    @Test("the repository opens as the window's folder, with the file at the line given")
    func atLine() {
        #expect(VSCode.arguments(path: "app/models/user.rb", root: root, line: 42) ==
            ["/Users/me/Work/app", "--goto", "/Users/me/Work/app/app/models/user.rb:42:1"])
    }

    @Test("with no line, at the top")
    func noLine() {
        #expect(VSCode.arguments(path: "README.md", root: root, line: nil) ==
            ["/Users/me/Work/app", "--goto", "/Users/me/Work/app/README.md:1:1"])
    }

    @Test("paths with spaces are passed as they are, one argument each")
    func spaces() {
        let arguments = VSCode.arguments(path: "docs/my notes.md", root: URL(fileURLWithPath: "/Users/me/My Work"), line: 3)
        #expect(arguments == ["/Users/me/My Work", "--goto", "/Users/me/My Work/docs/my notes.md:3:1"])
    }

    @Test("code is found on PATH first, then where VS Code installs it")
    func locate() {
        let home = "/Users/me"
        let onPath = VSCode.locate(environment: ["PATH": "/usr/bin:/opt/x/bin"], home: home) {
            $0 == "/opt/x/bin/code" || $0 == "/usr/local/bin/code"
        }
        #expect(onPath == "/opt/x/bin/code")
        let shellCommand = VSCode.locate(environment: ["PATH": "/usr/bin"], home: home) {
            $0 == "/usr/local/bin/code"
        }
        #expect(shellCommand == "/usr/local/bin/code")
        let inApp = VSCode.locate(environment: [:], home: home) {
            $0 == "/Applications/Visual Studio Code.app/Contents/Resources/app/bin/code"
        }
        #expect(inApp == "/Applications/Visual Studio Code.app/Contents/Resources/app/bin/code")
        let inHomeApps = VSCode.locate(environment: [:], home: home) {
            $0 == "/Users/me/Applications/Visual Studio Code.app/Contents/Resources/app/bin/code"
        }
        #expect(inHomeApps == "/Users/me/Applications/Visual Studio Code.app/Contents/Resources/app/bin/code")
        #expect(VSCode.locate(environment: [:], home: home) { _ in false } == nil)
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
