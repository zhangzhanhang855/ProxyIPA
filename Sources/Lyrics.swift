import Foundation

struct LyricLine: Identifiable, Equatable {
    let id: Int
    let time: TimeInterval?
    let text: String
}

enum Lyrics {
    private static let timestamp = try! NSRegularExpression(pattern: #"\[(\d{1,4}):([0-5]\d)(?:[.:](\d{1,3}))?\]"#)
    private static let offset = try! NSRegularExpression(pattern: #"\[offset\s*:\s*([+-]?\d+)\s*\]"#, options: .caseInsensitive)
    private static let metadata = try! NSRegularExpression(pattern: #"^\[[a-z]+\s*:.*\]$"#, options: .caseInsensitive)
    private static let translation = try! NSRegularExpression(pattern: #"（\s*(?:翻译|译文|translation)\s*[:：][^）]*）|\(\s*(?:翻译|译文|translation)\s*[:：][^)]*\)"#, options: .caseInsensitive)

    static func parse(_ input: String, clean: Bool) -> [LyricLine] {
        let source = input.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}"))
        let ns = source as NSString
        let whole = NSRange(location: 0, length: ns.length)
        let shift = offset.matches(in: source, range: whole).last.map { (Double(ns.substring(with: $0.range(at: 1))) ?? 0) / 1000 } ?? 0
        var timed: [LyricLine] = []
        var plain: [LyricLine] = []
        for original in source.components(separatedBy: .newlines) {
            let line = original.trimmingCharacters(in: .whitespacesAndNewlines)
            let text = line as NSString
            let range = NSRange(location: 0, length: text.length)
            let matches = timestamp.matches(in: line, range: range)
            guard !line.isEmpty, metadata.firstMatch(in: line, range: range) == nil else { continue }
            var words = timestamp.stringByReplacingMatches(in: line, range: range, withTemplate: "")
            if clean {
                words = translation.stringByReplacingMatches(in: words, range: NSRange(location: 0, length: (words as NSString).length), withTemplate: "")
            }
            words = words.trimmingCharacters(in: .whitespaces)
            if matches.isEmpty, !words.isEmpty {
                plain.append(.init(id: plain.count, time: nil, text: words))
            }
            for match in matches {
                let minutes = Double(text.substring(with: match.range(at: 1))) ?? 0
                let seconds = Double(text.substring(with: match.range(at: 2))) ?? 0
                let fractionRange = match.range(at: 3)
                let fraction = fractionRange.location == NSNotFound ? 0 : (Double("0." + text.substring(with: fractionRange)) ?? 0)
                timed.append(.init(id: timed.count, time: minutes * 60 + seconds + fraction + shift, text: words))
            }
        }
        return timed.isEmpty ? plain : timed.sorted {
            let a = $0.time ?? 0, b = $1.time ?? 0
            return a == b ? $0.id < $1.id : a < b
        }
    }

    static func activeIndex(in lines: [LyricLine], at position: TimeInterval) -> Int? {
        guard lines.first?.time != nil, position.isFinite else { return nil }
        var low = 0, high = lines.count
        while low < high {
            let mid = low + (high - low) / 2
            if (lines[mid].time ?? .infinity) <= position { low = mid + 1 }
            else { high = mid }
        }
        return low == 0 ? nil : low - 1
    }
}
