/// Picks elements whose text looks like the one a search missed, to help spot a typo, a renamed
/// button, or text held in a field the search didn't look in.
enum LabelSimilarity {
    private static let threshold = 0.4

    /// An element's role, and the field holding text like the one looked for, named as in a step.
    struct Suggestion: Equatable, Encodable {
        enum Field: String {
            case title, desc, value
        }

        let role: String
        let field: Field
        let text: String

        /// `StaticText value "Idle"`
        var description: String {
            "\(role) \(field.rawValue) \"\(text)\""
        }

        /// `{"role": "StaticText", "value": "Idle"}`, so it can be pasted into a step.
        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: Key.self)
            try container.encode(role, forKey: Key("role"))
            try container.encode(text, forKey: Key(field.rawValue))
        }

        private struct Key: CodingKey {
            let stringValue: String
            var intValue: Int? { nil }
            init(_ name: String) { self.stringValue = name }
            init?(stringValue: String) { self.stringValue = stringValue }
            init?(intValue _: Int) { nil }
        }
    }

    /// Up to `limit` of `nodes` with a field that resembles the text `filter` looks for, best
    /// first, each with its best field.
    static func closest(to filter: ElementFilter, in nodes: [AXNode], limit: Int = 5) -> [Suggestion] {
        let wanted = [filter.title, filter.value, filter.description].compactMap(\.self)
        var seen: Set<String> = []
        return nodes
            .compactMap { best(of: $0, for: wanted) }
            .filter { $0.score >= threshold }
            .filter { seen.insert("\($0.suggestion.field) \($0.suggestion.text)").inserted }
            .sorted { $0.score > $1.score }
            .prefix(limit)
            .map(\.suggestion)
    }

    /// The node's field most like any of `wanted`; title first on a tie.
    private static func best(of node: AXNode, for wanted: [String]) -> (suggestion: Suggestion, score: Double)? {
        let fields: [(Suggestion.Field, String?)] = [
            (.title, node.title), (.desc, node.description), (.value, node.value)
        ]
        var best: (suggestion: Suggestion, score: Double)?
        for case let (field, text?) in fields where !text.isEmpty {
            let text = String(text.prefix(120))
            let score = wanted.map { self.score($0, text) }.max() ?? 0
            if score > best?.score ?? -1 {
                best = (Suggestion(role: node.role, field: field, text: text), score)
            }
        }
        return best
    }

    /// How alike two texts are, ignoring case: 1 for equal, 0 for nothing in common. The better
    /// of the letter pairs they share, which finds reworded labels, and the edits between them,
    /// which find typos too short to share pairs ("Cuont" and "Count" share only "nt").
    static func score(_ a: String, _ b: String) -> Double {
        let a = Array(a.lowercased())
        let b = Array(b.lowercased())
        if a == b { return 1 }
        return max(sharedPairs(a, b), 1 - Double(edits(a, b)) / Double(max(a.count, b.count)))
    }

    /// Share of letter pairs two texts have in common.
    private static func sharedPairs(_ a: [Character], _ b: [Character]) -> Double {
        let first = pairs(in: a)
        var second = pairs(in: b).reduce(into: [:]) { $0[$1, default: 0] += 1 }
        guard !first.isEmpty, !second.isEmpty else { return 0 }
        let total = first.count + second.values.reduce(0, +)
        var common = 0
        for pair in first where second[pair, default: 0] > 0 {
            second[pair, default: 0] -= 1
            common += 1
        }
        return 2 * Double(common) / Double(total)
    }

    private static func pairs(in text: [Character]) -> [String] {
        zip(text, text.dropFirst()).map { String([$0, $1]) }
    }

    /// Letters inserted, deleted, replaced or swapped with the next one to turn `a` into `b`.
    private static func edits(_ a: [Character], _ b: [Character]) -> Int {
        guard !a.isEmpty, !b.isEmpty else { return max(a.count, b.count) }
        // rows[i][j]: edits between the first i letters of a and the first j of b.
        var rows = [[Int]](repeating: [Int](repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in 0...a.count {
            rows[i][0] = i
        }
        for j in 0...b.count {
            rows[0][j] = j
        }
        for i in 1...a.count {
            for j in 1...b.count {
                let replace = a[i - 1] == b[j - 1] ? 0 : 1
                rows[i][j] = min(rows[i - 1][j] + 1, rows[i][j - 1] + 1, rows[i - 1][j - 1] + replace)
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] {
                    rows[i][j] = min(rows[i][j], rows[i - 2][j - 2] + 1)
                }
            }
        }
        return rows[a.count][b.count]
    }
}
