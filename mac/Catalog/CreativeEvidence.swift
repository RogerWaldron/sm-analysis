import Foundation

func distinctLines(_ lines: some Sequence<String>, limit: Int) -> [String] {
    guard limit > 0 else { return [] }
    var seen = Set<String>()
    var result: [String] = []
    for line in lines {
        let value = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, seen.insert(value).inserted else { continue }
        result.append(value)
        if result.count == limit { break }
    }
    return result
}

func sourceExcerpt(_ candidate: String, in sources: [String]) -> String? {
    let phrase = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !phrase.isEmpty else { return nil }
    for source in sources {
        if let range = source.firstRange(of: phrase) { return String(source[range]) }
    }
    return nil
}
