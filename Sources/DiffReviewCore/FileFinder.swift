import Foundation

/// What's typed in the file finder: a name, optionally followed by a line (`user.rb:42`).
public struct FileQuery: Equatable, Sendable {
    public var text: String
    public var line: Int?

    public init(text: String, line: Int?) {
        self.text = text
        self.line = line
    }

    public init(_ typed: String) {
        // A column can follow the line, as in compiler output; it's ignored.
        if let match = typed.firstMatch(of: #/:(\d*)(:\d*)?$/#) {
            self.init(text: String(typed[..<match.range.lowerBound]), line: Int(match.1))
        } else {
            self.init(text: typed, line: nil)
        }
    }
}

/// A file the finder found.
public struct FileMatch: Equatable, Sendable {
    public var path: String
    /// The characters that matched, as UTF-16 offsets into `path`, in order.
    public var positions: [Int]

    public init(path: String, positions: [Int] = []) {
        self.path = path
        self.positions = positions
    }
}

/// Fuzzy search over file paths, ranked the way VS Code's Quick Open does: the typed letters
/// must appear in order, a match in a file's name beats one in its folders, and letters that
/// follow each other or start words count for more.
public struct FileFinder: Sendable {
    private struct Candidate {
        let path: String
        let units: [UInt16]
        /// Where the file's name starts in `units`.
        let nameStart: Int
    }

    private let candidates: [Candidate]

    public init(paths: [String]) {
        candidates = paths.map { path in
            let units = Array(path.utf16)
            return Candidate(path: path, units: units, nameStart: (units.lastIndex(of: slash) ?? -1) + 1)
        }
    }

    /// The best matches for `query`, best first. Its words (separated by spaces) can match in
    /// any order, but all must.
    public func search(_ query: String, limit: Int = 100) -> [FileMatch] {
        let words = query.split(whereSeparator: \.isWhitespace).map { Array($0.utf16) }
        guard !words.isEmpty else { return candidates.prefix(limit).map { FileMatch(path: $0.path) } }

        var matcher = Matcher()
        var found: [(score: Int, candidate: Candidate)] = []
        for candidate in candidates {
            var total = 0
            let matchesAll = words.allSatisfy { word in
                guard let score = Self.score(word, candidate, &matcher)?.score else { return false }
                total += score
                return true
            }
            if matchesAll { found.append((total, candidate)) }
        }
        found.sort { a, b in
            if a.score != b.score { return a.score > b.score }
            // Equally good: the name with the least besides what was typed, then the shallowest.
            let names = (a.candidate.units.count - a.candidate.nameStart, b.candidate.units.count - b.candidate.nameStart)
            if names.0 != names.1 { return names.0 < names.1 }
            if a.candidate.units.count != b.candidate.units.count { return a.candidate.units.count < b.candidate.units.count }
            return a.candidate.path < b.candidate.path
        }
        // Only what's shown needs to know which characters matched.
        return found.prefix(limit).map { _, candidate in
            var positions: Set<Int> = []
            for word in words {
                guard let range = Self.score(word, candidate, &matcher)?.range else { continue }
                positions.formUnion(matcher.positions(word, range: range))
            }
            return FileMatch(path: candidate.path, positions: positions.sorted())
        }
    }

    /// What to offer before anything is typed: recently opened files (latest first), the
    /// changed ones, then the rest. `current`, the open file, is left to the rest, so the first
    /// suggestion is the file that was open before it.
    public func suggestions(recent: [String], changed: [String], current: String?, limit: Int = 100) -> [FileMatch] {
        let known = Set(candidates.map(\.path))
        var seen: Set<String> = []
        let first = (recent + changed).filter { $0 != current && known.contains($0) && seen.insert($0).inserted }
        let rest = candidates.lazy.map(\.path).filter { !seen.contains($0) }
        return (first + rest.prefix(limit)).prefix(limit).map { FileMatch(path: $0) }
    }

    /// Any match in a name outranks one that needs the folders, and any name that starts with
    /// what was typed outranks other names.
    private static let nameBonus = 1 << 17
    private static let prefixBonus = 1 << 18

    /// How well `word` matches, and the part of the path it was matched against.
    private static func score(_ word: [UInt16], _ candidate: Candidate,
                              _ matcher: inout Matcher) -> (score: Int, range: Range<Int>)? {
        let units = candidate.units
        let name = candidate.nameStart..<units.count
        // A typed slash asks for folders.
        if !word.contains(slash), let score = matcher.score(word, in: units, range: name) {
            let isPrefix = zip(word, units[name]).allSatisfy { folded($0) == folded($1) }
            return (isPrefix ? prefixBonus : nameBonus + score, name)
        }
        return matcher.score(word, in: units, range: units.indices).map { ($0, units.indices) }
    }
}

private let slash = UInt16(UInt8(ascii: "/"))

private func isUppercase(_ unit: UInt16) -> Bool { unit >= 65 && unit <= 90 }

/// Lowercased, for ASCII letters.
private func folded(_ unit: UInt16) -> UInt16 { isUppercase(unit) ? unit + 32 : unit }

/// Finds the best way to match a word's letters, in order, in a piece of a path.
/// Keeps its tables between calls, as it's called for every file on every keystroke.
private struct Matcher {
    /// For each letter of the word (rows) and unit of the text (columns): the best score using
    /// the text up to there, and how many letters in a row match ending there (0: no match there).
    private var scores: [Int] = []
    private var runs: [Int] = []

    mutating func score(_ word: [UInt16], in units: [UInt16], range: Range<Int>) -> Int? {
        // Most files don't have the letters at all.
        var next = 0
        for i in range where next < word.count && folded(units[i]) == folded(word[next]) { next += 1 }
        guard next == word.count else { return nil }

        let width = range.count
        let size = word.count * width
        if scores.count < size {
            scores = Array(repeating: 0, count: size)
            runs = scores
        }
        for row in word.indices {
            for column in 0..<width {
                let cell = row * width + column
                let left = column > 0 ? scores[cell - 1] : 0
                let hasDiagonal = row > 0 && column > 0
                let before = hasDiagonal ? scores[cell - width - 1] : 0
                let run = hasDiagonal ? runs[cell - width - 1] : 0
                let unit = units[range.lowerBound + column]
                // The letters before this one must have matched by now.
                if folded(unit) == folded(word[row]), row == 0 || before > 0 {
                    let score = before + Self.value(of: unit, typed: word[row], run: run,
                                                    previous: column > 0 ? units[range.lowerBound + column - 1] : nil)
                    if score >= left {
                        scores[cell] = score
                        runs[cell] = run + 1
                        continue
                    }
                }
                scores[cell] = left
                runs[cell] = 0
            }
        }
        return scores[size - 1]
    }

    /// Where the letters matched, right after `score` for the same word and range.
    func positions(_ word: [UInt16], range: Range<Int>) -> [Int] {
        var result: [Int] = []
        var row = word.count - 1
        var column = range.count - 1
        while row >= 0, column >= 0 {
            if runs[row * range.count + column] > 0 {
                result.append(range.lowerBound + column)
                row -= 1
            }
            column -= 1
        }
        return result
    }

    /// What one matched letter is worth, `run` letters into a stretch of matches.
    private static func value(of unit: UInt16, typed: UInt16, run: Int, previous: UInt16?) -> Int {
        var value = 1 + min(run, 3) * 6 + max(0, run - 3) * 3
        if unit == typed { value += 1 }
        switch previous {
        case nil: value += 8
        case slash: value += 5
        // _ - . space : and quotes start words too.
        case 95, 45, 46, 32, 58, 39, 34: value += 4
        case let previous?: if isUppercase(unit), !isUppercase(previous), run == 0 { value += 2 }
        }
        return value
    }
}

extension Git {
    /// Every file of the version under review, as paths from the repository's root: the
    /// working tree (without ignored files) for uncommitted changes, otherwise what's
    /// committed at the end of `range`.
    public func filePaths(range: CommitRange?) throws -> [String] {
        func list(_ args: [String]) throws -> [String] {
            try git(args).split(separator: "\0").map(String.init)
        }
        if let range { return try list(["ls-tree", "-r", "-z", "--name-only", "--full-tree", range.to]) }
        // Deleted files are still in the index, and files in conflict are in it several times.
        var seen = Set(try list(["ls-files", "-z", "--deleted"]))
        return try list(["ls-files", "-z", "--cached", "--others", "--exclude-standard"])
            // Entries ending in "/" are nested repositories.
            .filter { !$0.hasSuffix("/") && seen.insert($0).inserted }
    }

    /// A file's text in the version under review (see `filePaths`).
    public func content(atPath path: String, range: CommitRange?) throws -> String {
        guard let range else {
            guard let data = FileManager.default.contents(atPath: root.appendingPathComponent(path).path) else {
                throw GitError(message: "Could not read \(path)")
            }
            return String(decoding: data, as: UTF8.self)
        }
        return try git(["cat-file", "blob", "\(range.to):\(path)"])
    }
}
