import Foundation

/// 查一段输出是不是在背词典。门槛沿用 71 分钟录音上的实验：一段里至少 8 个不同的词典词。
/// 词典本身不足 8 个词时查不出来。
struct HotwordEcho: Sendable {
  static let minimumDistinctWords = 8

  /// 只留字母、数字和汉字，不分大小写和全半角。
  private struct Folded {
    var scalars: [Unicode.Scalar] = []
    /// 每个字前面有没有空格或标点，末尾多一格。
    var separators: [Bool] = []

    init(_ text: String) {
      var separated = true
      for scalar in text.precomposedStringWithCompatibilityMapping.lowercased().unicodeScalars {
        guard scalar.properties.isAlphabetic || scalar.properties.numericType != nil else {
          separated = true
          continue
        }
        separators.append(separated)
        scalars.append(scalar)
        separated = false
      }
      separators.append(true)
    }

    /// 空格、标点，或西文和汉字相接处。
    func isBoundary(_ index: Int) -> Bool {
      separators[index] || Self.isLatin(scalars[index - 1]) != Self.isLatin(scalars[index])
    }

    var isLatin: Bool { scalars.allSatisfy(Self.isLatin) }

    /// 西文字母和数字，含带附加符号的。
    private static func isLatin(_ scalar: Unicode.Scalar) -> Bool { scalar.value < 0x250 }
  }

  /// 单字太容易碰上，不算。
  private let words: Set<[Unicode.Scalar]>
  private let latinWords: Set<[Unicode.Scalar]>

  init(hotwords: [String]) {
    let folded = hotwords.map(Folded.init).filter { $0.scalars.count > 1 }
    words = Set(folded.map(\.scalars))
    latinWords = Set(folded.filter(\.isLatin).map(\.scalars))
  }

  func matches(_ text: String) -> Bool {
    let text = Folded(text)
    var hits: [(word: [Unicode.Scalar], range: Range<Int>)] = []
    for word in words where word.count <= text.scalars.count {
      // 缩写要整词才算，免得 "IN" 碰上 "interesting"。
      let wholeWord = latinWords.contains(word)
      for start in 0...(text.scalars.count - word.count) {
        let range = start..<start + word.count
        guard text.scalars[range].elementsEqual(word) else { continue }
        if wholeWord, !(text.isBoundary(range.lowerBound) && text.isBoundary(range.upperBound)) { continue }
        hits.append((word, range))
      }
    }
    // 称呼常互相包含，说一次全称只算一个词。中间隔着空格或标点的，是几个短词连着念，不算全称。
    let whole = hits.filter { !text.separators[($0.range.lowerBound + 1)..<$0.range.upperBound].contains(true) }
    let longest = hits.filter { hit in
      !whole.contains { $0.range.count > hit.range.count && $0.range.contains(hit.range) }
    }
    return Set(longest.map(\.word)).count >= Self.minimumDistinctWords
  }
}
