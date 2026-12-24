import SwiftUI

extension View {
  /// 左对齐的阅读列：从 `page-pad` 起，内容最宽 `reading-measure`，阅读字号 130% 起放宽到
  /// `reading-measure-large`。宽从类型标签列左缘算起；多出来的宽度留在右边。
  /// `trailingGutter` 是行宽右侧给「原话」留的边距，算在行宽之外。
  func leadingReadingColumn(trailingGutter: CGFloat = 0) -> some View {
    modifier(LeadingReadingColumn(trailingGutter: trailingGutter))
  }
}

private struct LeadingReadingColumn: ViewModifier {
  let trailingGutter: CGFloat
  @Environment(\.textScale) private var textScale

  func body(content: Content) -> some View {
    content
      .frame(
        maxWidth: Tokens.V1.Size.readingMeasure(at: textScale) + trailingGutter, alignment: .leading)
      .padding(.horizontal, Tokens.V1.Size.pagePad)
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}

extension Tokens.V1.Size {
  /// 会后和单列阅读页的正文最大宽。
  static func readingMeasure(at scale: TextScale) -> CGFloat {
    scale.percentage >= TextScale.percent130.percentage ? readingMeasureLarge : readingMeasure
  }
}
