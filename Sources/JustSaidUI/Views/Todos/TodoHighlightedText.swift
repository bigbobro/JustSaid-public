import SwiftUI

struct TodoHighlightedText: View {
  let text: String
  var query: String

  var body: some View { Text(highlighted) }

  /// 清单、四象限和拖动预览共用正文层级，紧凑的象限降低一档字号。
  func todoTitle(selected: Bool, completed: Bool, inMatrix: Bool = false) -> some View {
    let style = inMatrix ? Tokens.V1.Text.stageBody : Tokens.V1.Text.title
    return self
      .fontWeight(selected ? .semibold : .medium)
      .readingText(style)
      .foregroundStyle(completed ? Tokens.V1.Color.ink3 : Tokens.V1.Color.readInk)
  }

  private var highlighted: AttributedString {
    var result = AttributedString(text)
    guard !query.isEmpty else { return result }
    var start = text.startIndex
    while start < text.endIndex,
      let range = text.range(
        of: query, options: [.caseInsensitive, .diacriticInsensitive], range: start..<text.endIndex),
      let lower = AttributedString.Index(range.lowerBound, within: result),
      let upper = AttributedString.Index(range.upperBound, within: result)
    {
      result[lower..<upper].foregroundColor = Tokens.V1.Color.accent
      result[lower..<upper].backgroundColor = Tokens.V1.Color.searchHit
      start = range.upperBound
    }
    return result
  }
}
