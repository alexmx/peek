/// Picks labels that look like the one a search missed, to help spot a typo or a renamed button.
enum LabelSimilarity {
    private static let threshold = 0.4

    /// Up to `limit` of `labels` that resemble the text `filter` looks for, best first.
    static func closest(to filter: ElementFilter, in labels: [String], limit: Int = 5) -> [String] {
        let wanted = [filter.title, filter.value, filter.description].compactMap(\.self)
        var seen: Set<String> = []
        return labels
            .map { String($0.prefix(120)) }
            .filter { seen.insert($0).inserted }
            .map { label in (label, score: wanted.map { score($0, label) }.max() ?? 0) }
            .filter { $0.score >= threshold }
            .sorted { $0.score > $1.score }
            .prefix(limit)
            .map(\.0)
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
