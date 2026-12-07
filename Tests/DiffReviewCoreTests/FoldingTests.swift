import Testing
@testable import DiffReviewCore

@Suite("Code folding")
struct FoldingTests {
    /// The regions found, as "start-end" (line indices; the start stays visible).
    private func found(_ lines: [String]) -> [String] {
        Folding.regions(lines: lines).map { "\($0.start)-\($0.end)" }
    }

    @Test("a line followed by more indented ones folds them, leaving the closing line visible")
    func indentedBlock() {
        #expect(found([
            "def a",
            "  one",
            "  two",
            "end",
        ]) == ["0-2"])
    }

    @Test("nested blocks are regions of their own, inside their parent's")
    func nested() {
        #expect(found([
            "class A",       // 0
            "  def b",       // 1
            "    x",         // 2
            "  end",         // 3
            "end",           // 4
        ]) == ["0-3", "1-2"])
    }

    @Test("blank lines inside a block don't end it, and trailing ones aren't folded")
    func blankLines() {
        #expect(found([
            "def a():",      // 0
            "    x = 1",     // 1
            "",              // 2
            "    return x",  // 3
            "",              // 4
            "def b():",      // 5
            "    pass",      // 6
        ]) == ["0-3", "5-6"])
    }

    @Test("a line with nothing more indented after it isn't a region")
    func flat() {
        #expect(found(["a", "b", "  ", "c"]).isEmpty)
    }

    @Test("tabs count as indentation")
    func tabs() {
        #expect(found(["func a() {", "\tb()", "}"]) == ["0-1"])
    }

    @Test("definitions of functions and methods are told apart from other blocks")
    func definitions() {
        let definitions = [
            "def call", "  private def helper(x)", "def self.build", "async def fetch(url):",
            "func load() throws {", "public func run() {", "private static func make() -> A {",
            "init(store: Store) {", "function render() {", "export async function get(req) {",
            "const handle = (event) => {", "const go = async () => {", "fn main() {",
            "pub fn new() -> Self {", "pub(crate) fn parse(input: &str) {", "fun start() {",
            "defp format(x) do", "public void run() {", "private static List<String> names(int n) {",
            "public async Task<int> CountAsync() {", "sub process {",
        ]
        for line in definitions {
            #expect(Folding.isDefinition(line), "\(line)")
        }
        let blocks = [
            "if x > 1 {", "for item in items {", "while true {", "} else if (y) {", "switch kind {",
            "class Store {", "struct Row {", "describe \"x\" do", "items.each do |item|",
            "return foo(x) {", "Button(\"OK\") {", "let x = make(y) {", "expect(a).to eq(b)",
            "var body: some View {", "module Tools", "case .a:", "catch (e) {",
        ]
        for line in blocks {
            #expect(!Folding.isDefinition(line), "\(line)")
        }
    }

    @Test("test cases count as methods, so a test file folds to its list of tests")
    func testCases() {
        let tests = [
            "test \"an empty upload is refused\" do", "test 'it works' do", "it \"refuses it\" do",
            "it 'refuses it' do", "specify \"x\" do", "scenario \"signing in\" do", "should \"work\" do",
            "it(\"adds\", () => {", "test('adds', async () => {", "it.each(cases)(\"adds %i\", (n) => {",
        ]
        for line in tests {
            #expect(Folding.isDefinition(line), "\(line)")
        }
        // Groups of tests hold all of a file's tests: folding them would hide every test.
        let groups = [
            "describe \"Uploads\" do", "context \"when signed in\" do", "describe(\"uploads\", () => {",
            "RSpec.describe Upload do", "class UploadTest < ActiveSupport::TestCase", "items.each do |item|",
            "it", "test_helper.call(x)",
        ]
        for line in groups {
            #expect(!Folding.isDefinition(line), "\(line)")
        }
    }

    @Test("regions say whether they're a definition")
    func regionKind() {
        let regions = Folding.regions(lines: ["class A", "  def b", "    x", "  end", "end"])
        #expect(regions.map(\.isDefinition) == [false, true])
    }
}
