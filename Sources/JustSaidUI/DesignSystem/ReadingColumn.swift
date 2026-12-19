import SwiftUI

/// 成段正文的居中阅读列（ui-polish Q3）：「这场会」、完整转写、会中记录共用。
/// 列宽是类型列、正文行宽 `reading-measure`、右侧「原话」边距加两道间距；整列在可用宽度里居中，
/// 三个页签的左缘因此对齐。表格类宽内容不用它，用 `reading-w`。
enum ReadingColumn {
  static let width =
    Tokens.V1.Size.meetingRecapTagWidth + Tokens.V1.Space.sm + Tokens.V1.Size.readingMeasure
    + Tokens.V1.Space.sm + Tokens.V1.Size.meetingRecapQuoteWidth
}

extension View {
  /// 放进居中阅读列：内容最宽 `ReadingColumn.width`、左对齐，两侧留 `space-xl`，整列居中。
  func readingColumn() -> some View {
    frame(maxWidth: ReadingColumn.width, alignment: .leading)
      .padding(.horizontal, Tokens.V1.Space.xl)
      .frame(maxWidth: .infinity, alignment: .center)
  }
}
