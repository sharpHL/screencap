import Foundation
import GRDB

public enum SearchText {
  public static func isCJK(_ scalar: UnicodeScalar) -> Bool {
    switch scalar.value {
    case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x2A6DF:
      true
    default:
      false
    }
  }

  public static func containsCJK(_ text: String) -> Bool {
    text.unicodeScalars.contains(where: isCJK)
  }

  public static func indexText(_ text: String) -> String {
    guard containsCJK(text) else { return text }
    var out = String()
    out.reserveCapacity(text.utf8.count * 2)
    var previousWasSpace = true
    for scalar in text.unicodeScalars {
      if isCJK(scalar) {
        if !previousWasSpace { out.append(" ") }
        out.unicodeScalars.append(scalar)
        out.append(" ")
        previousWasSpace = true
      } else {
        out.unicodeScalars.append(scalar)
        previousWasSpace = CharacterSet.whitespacesAndNewlines.contains(scalar)
      }
    }
    return out
  }

  public static func pattern(for query: String) -> FTS5Pattern? {
    guard containsCJK(query) else {
      return FTS5Pattern(matchingAllPrefixesIn: query)
    }
    var clauses: [String] = []
    var currentCJK: [UnicodeScalar] = []
    var currentOther = ""

    func flushCJK() {
      guard !currentCJK.isEmpty else { return }
      let phrase = currentCJK.map { String($0) }.joined(separator: " ")
      clauses.append("\"\(phrase)\"")
      currentCJK.removeAll(keepingCapacity: true)
    }

    func flushOther() {
      guard !currentOther.isEmpty else { return }
      if let sub = FTS5Pattern(matchingAllPrefixesIn: currentOther) {
        clauses.append(sub.rawPattern)
      }
      currentOther.removeAll(keepingCapacity: true)
    }

    for scalar in query.unicodeScalars {
      if isCJK(scalar) {
        flushOther()
        currentCJK.append(scalar)
      } else if CharacterSet.alphanumerics.contains(scalar) {
        flushCJK()
        currentOther.unicodeScalars.append(scalar)
      } else {
        flushCJK()
        flushOther()
      }
    }
    flushCJK()
    flushOther()

    guard !clauses.isEmpty else { return nil }
    return try? FTS5Pattern(rawPattern: clauses.joined(separator: " "))
  }

  public static func cleanSnippet(_ snippet: String) -> String {
    guard containsCJK(snippet) else { return snippet }
    let scalars = Array(snippet.unicodeScalars)
    var result: [UnicodeScalar] = []
    result.reserveCapacity(scalars.count)
    let openMark: UnicodeScalar = "«"
    let closeMark: UnicodeScalar = "»"

    func prevNonMark(_ index: Int) -> UnicodeScalar? {
      var i = index - 1
      while i >= 0 {
        if scalars[i] != openMark && scalars[i] != closeMark { return scalars[i] }
        i -= 1
      }
      return nil
    }

    func nextNonMark(_ index: Int) -> UnicodeScalar? {
      var i = index + 1
      while i < scalars.count {
        if scalars[i] != openMark && scalars[i] != closeMark { return scalars[i] }
        i += 1
      }
      return nil
    }

    for i in scalars.indices {
      if scalars[i] == " ",
        let prev = prevNonMark(i), let next = nextNonMark(i),
        isCJK(prev) && isCJK(next)
      {
        continue
      }
      result.append(scalars[i])
    }
    return String(String.UnicodeScalarView(result))
  }
}
