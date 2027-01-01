import SwiftUI

/// 一行先给主句，再给需要核对的证据和回到议题的入口。出处贴着所属句子，悬停不改变行宽。
struct RecapLine<Detail: View>: View {
  let text: Text
  var quote: AnyView? = nil
  var marks: [RecapMark] = []
  var hoverID: String? = nil
  var tagProbe: String? = nil
  var isToVerify = false
  var isLead = false
  var speaksConfirmation = false
  @ViewBuilder var detail: () -> Detail
  @Environment(\.textScale) private var textScale

  var body: some View {
    let gutter = Tokens.V1.Size.meetingRecapQuoteWidth + Tokens.V1.Space.sm
    content
      .frame(maxWidth: Tokens.V1.Size.readingMeasure(at: textScale) + gutter, alignment: .leading)
      .modifier(RecapQuoteArea())
      .revealRecapFocus()
      .focusSection()
      .recapHoverHighlight(id: hoverID, pinsQuote: isToVerify)
  }

  private var content: some View {
    let style = isLead ? Tokens.V1.Text.lead : Tokens.V1.Text.body
    let pinsInMarks = isToVerify && marks.contains(where: { $0.kind == .remind })
    return VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
      HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.sm) {
        text
          .readingText(style, size: textScale.size(style.size))
          .accessibilityLabel(text + Text(speaksConfirmation ? " 已确认" : ""))
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading)
          .recapProbe(tagProbe)
          .recapProbe(hoverID.map { "meeting.recap.text.\($0)" })
        RecapQuoteGutter(quote: pinsInMarks ? nil : quote)
      }
      if !marks.isEmpty {
        RecapMarksRow(marks: marks, verificationQuote: pinsInMarks ? quote : nil)
          .padding(.trailing, Tokens.V1.Size.meetingRecapQuoteWidth + Tokens.V1.Space.sm)
      }
      detail()
    }
    .fixedSize(horizontal: false, vertical: true)
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// 小节标题和议题名共用左缘，随阅读字号变化。
struct RecapLaneTitle: View {
  let title: String
  @Environment(\.textScale) private var textScale

  var body: some View {
    Text(title)
      .font(Tokens.V1.Text.heading.font(at: textScale.size(Tokens.V1.Text.heading.size)))
      .foregroundStyle(Tokens.V1.Color.ink)
      .padding(.top, Tokens.V1.Space.md)
  }
}

/// 正文与吸顶显示同一题名，滚动时不改变文字起点。
struct RecapSectionHeader: View {
  let title: String
  /// 正文里的章题用 `Text.chapter`，议题用 `Text.topic`，栏里和吸顶时用默认的。
  var textStyle = Tokens.V1.Text.title
  /// 吸顶时只占一行。
  var lineLimit: Int? = nil
  /// 标题后面还要接东西时不占满整行。
  var fillsWidth = true
  @Environment(\.textScale) private var textScale

  var body: some View {
    let header = Text(title)
      .font(.system(size: textScale.size(textStyle.size), weight: textStyle.weight))
      .foregroundStyle(Tokens.V1.Color.ink)
      .lineLimit(lineLimit)
      .fixedSize(horizontal: false, vertical: true)
    if fillsWidth { header.frame(maxWidth: .infinity, alignment: .leading) } else { header }
  }
}
