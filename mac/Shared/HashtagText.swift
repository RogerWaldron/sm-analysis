import Foundation

enum HashtagText {
  // The catalog trims Unicode whitespace before stripping leading ASCII hashes.
  static func structuredName(_ raw: String) -> String? {
    let scalars = raw.unicodeScalars
    guard let first = scalars.firstIndex(where: { !$0.properties.isWhitespace }),
      let last = scalars.lastIndex(where: { !$0.properties.isWhitespace })
    else { return nil }
    let name = scalars[first...last].drop(while: { $0 == "#" })
    guard !name.isEmpty, !name.contains(where: { $0 == "#" || $0.properties.isWhitespace }) else { return nil }
    return String(name)
  }

  static func names(in caption: String) -> [String] {
    let pattern = /#([\p{L}\p{M}\p{N}_]+)/.matchingSemantics(.unicodeScalar)
    return caption.matches(of: pattern).map { String($0.1) }
  }
}
