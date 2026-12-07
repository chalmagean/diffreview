import Foundation

/// A stretch of code that folds: the lines after `start`, through `end`, hide behind it.
public struct FoldRegion: Equatable, Sendable {
    /// The line that stays visible (a method's signature, an `if`), as an index into the lines.
    public var start: Int
    /// The last line folded away.
    public var end: Int
    /// Whether `start` defines a function or method, which "fold all methods" folds.
    public var isDefinition: Bool

    public init(start: Int, end: Int, isDefinition: Bool) {
        self.start = start
        self.end = end
        self.isDefinition = isDefinition
    }

    /// The lines folded away.
    public var hidden: ClosedRange<Int> { (start + 1)...end }
}

/// Where code folds, by indentation, as VS Code folds languages it has no grammar for: a line
/// followed by more indented ones folds them. The closing line (`end`, `}`) is as indented as
/// the opening one, so it stays visible, and a folded method reads `def a … end`.
public enum Folding {
    /// The regions in `lines`, ordered by their start; a region inside another comes after it.
    public static func regions(lines: [String], tabWidth: Int = 4) -> [FoldRegion] {
        var regions: [FoldRegion] = []
        // Lines that might start a region, still open: each more indented than the one before.
        var open: [(line: Int, indent: Int)] = []
        var lastNonBlank: Int?

        func close(downTo indent: Int) {
            while let top = open.last, top.indent >= indent {
                open.removeLast()
                // Only lines with more indented ones after them fold anything.
                if let end = lastNonBlank, end > top.line {
                    regions.append(FoldRegion(start: top.line, end: end,
                                              isDefinition: isDefinition(lines[top.line])))
                }
            }
        }

        for (index, line) in lines.enumerated() {
            guard let indent = indentation(of: line, tabWidth: tabWidth) else { continue }
            close(downTo: indent)
            open.append((index, indent))
            lastNonBlank = index
        }
        close(downTo: Int.min)
        return regions.sorted { $0.start < $1.start }
    }

    /// The columns a line is indented by; nil for a blank line, which has no indentation of
    /// its own (it doesn't end a block).
    static func indentation(of line: String, tabWidth: Int) -> Int? {
        var columns = 0
        for character in line {
            switch character {
            case " ": columns += 1
            case "\t": columns += tabWidth - columns % tabWidth
            default: return columns
            }
        }
        return nil
    }

    // MARK: Definitions

    /// Whether a line starts a function or method definition, in the common languages: a
    /// keyword (`def`, `func`, `function`, `fn`…) after any modifiers, an arrow function
    /// assigned to a name, or a typed signature (`public void run(`) as in Java or C#.
    public static func isDefinition(_ line: String) -> Bool {
        let text = line.trimmingCharacters(in: .whitespaces)
        if text.firstMatch(of: keyword) != nil || text.firstMatch(of: arrowFunction) != nil
            || text.firstMatch(of: testCase) != nil { return true }
        guard let match = text.firstMatch(of: typedSignature) else { return false }
        let words = match.1.split(whereSeparator: \.isWhitespace)
        guard let first = words.first, let last = words.last else { return false }
        // `return make(x)`, `else if (y)` and calls like `validates :name, presence(` aren't.
        return !notDefinitionStarts.contains(String(first)) && !last.hasSuffix(",")
    }

    /// Modifiers that can come before a definition's keyword or signature.
    private static let modifiers = #"(?:export|default|public|private|protected|internal|fileprivate|open|static|class|final|override|abstract|async|mutating|nonmutating|nonisolated|virtual|inline|unsafe|extern|required|convenience|pub(?:\(\w+\))?|@\w+(?:\([^)]*\))?)"#

    // Built from strings, since regex literals can't share `modifiers`. Never mutated.
    nonisolated(unsafe) private static let keyword = try! Regex(
        #"^(?:"# + modifiers + #"\s+)*(?:(?:def|defp|func|function|fn|fun|sub|init|deinit)\b|function\*)"#)
    nonisolated(unsafe) private static let arrowFunction = try! Regex(
        #"^(?:export\s+)?(?:const|let|var)\s+[\w$]+\s*=\s*(?:async\s+)?(?:function\b|\([^)]*\)\s*=>|[\w$]+\s*=>)"#)
    /// A test case, named by a string: Minitest's `test "…" do`, RSpec's `it "…" do`, Jest's
    /// `it("…", () => {`, `it.each(cases)("…"`. Not `describe` or `context`, which group them.
    nonisolated(unsafe) private static let testCase = try! Regex(
        #"^(?:test|it|specify|example|scenario|should)(?:\.each\([^)]*\))?\s*\(?\s*["'`]"#)
    nonisolated(unsafe) private static let typedSignature = try! Regex(
        #"^((?:[\w$@][\w$<>\[\],.?*&:]*\s+)+)[\w$]+\s*\("#, as: (Substring, Substring).self)

    /// First words of lines that look like a typed signature but are statements or calls.
    private static let notDefinitionStarts: Set<String> = [
        "if", "else", "elif", "elsif", "unless", "until", "for", "foreach", "while", "do", "switch",
        "case", "when", "catch", "rescue", "return", "new", "await", "throw", "throws", "yield", "try",
        "assert", "puts", "print", "raise", "delete", "typeof", "not", "and", "or", "in", "is", "lock",
        "using", "with", "goto", "defer", "guard", "let", "var", "const", "import", "from", "include",
        "require", "expect", "it", "describe", "context",
        // Types: `class Foo(Base):` in Python.
        "class", "struct", "enum", "interface", "module", "object", "trait", "impl", "extension",
        "protocol", "record",
    ]
}
