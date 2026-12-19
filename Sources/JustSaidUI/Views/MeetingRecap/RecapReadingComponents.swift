import SwiftUI

// 「这场会」阅读版式的组件（meeting-recap 票 08）。七类信息各有一种画法，规则见设计系统 README
// 「「这场会」的阅读版式」：一行是「类型 → 内容」，提醒与状态在内容下一行，出处长在句子上。
// 标记、类型标签、展开的出处和悬停出「原话」在设计系统 `MeetingMarks.swift`，阅读列在 `ReadingColumn.swift`。

// MARK: - 一条内容

/// 一条内容的统一排法：类型列（没有就留空）、正文（封顶行宽）、标记行、展开的明细，行尾可挂处理按钮。
struct RecapLine<Detail: View>: View {
  var tag: RecapTypeTag?
  var tagProbe: String? = nil
  /// 整块都没有类型的列表（全场行动清单）不留类型列，把宽度让给正文。
  var reservesTagColumn = true
  let text: Text
  var quote: AnyView? = nil
  var marks: [RecapMark] = []
  var trailing: AnyView? = nil
  /// 离屏渲染悬停态时认这一条用的标识（`recapHoverPreview`）。
  var hoverID: String? = nil
  @ViewBuilder var detail: () -> Detail
  @State private var rowWidth: CGFloat = 0
  @State private var trailingWidth: CGFloat = 0

  /// 行尾处理按钮放在旁边会把正文挤到最小可读宽以下时，改放到这条下面一行。
  private var trailingBelow: Bool {
    guard trailing != nil, rowWidth > 0 else { return false }
    let tag = reservesTagColumn || self.tag != nil ? Tokens.V1.Size.meetingRecapTagWidth + Tokens.V1.Space.sm : 0
    let gutter = Tokens.V1.Space.sm + Tokens.V1.Size.meetingRecapQuoteWidth
    let text = rowWidth - tag - gutter - Tokens.V1.Space.sm - trailingWidth
    return text < Tokens.V1.Size.meetingRecapTextMinWidth
  }

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.sm) {
      if reservesTagColumn || tag != nil {
        Group {
          if let tag {
            tag.recapProbe(tagProbe)
          } else {
            Color.clear.frame(height: 1)
          }
        }
        .frame(width: Tokens.V1.Size.meetingRecapTagWidth, alignment: .leading)
      }
      VStack(alignment: .leading, spacing: Tokens.V1.Space.s3xs) {
        HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.sm) {
          text
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: Tokens.V1.Size.meetingReadingMeasure, alignment: .leading)
          RecapQuoteGutter(quote: quote)
        }
        RecapMarksRow(marks: marks)
          .frame(maxWidth: Tokens.V1.Size.meetingReadingMeasure, alignment: .leading)
        detail()
        if trailingBelow, let trailing { measured(trailing) }
      }
      .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
      if !trailingBelow, let trailing { measured(trailing) }
    }
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { rowWidth = $0 }
    .recapHoverHighlight(id: hoverID)
  }

  /// 处理按钮只画一份，在哪个位置都量它的自然宽度，用来决定放旁边还是下一行。
  private func measured(_ trailing: AnyView) -> some View {
    trailing
      .fixedSize()
      .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { trailingWidth = $0 }
  }
}

extension RecapLine where Detail == EmptyView {
  init(
    tag: RecapTypeTag? = nil, tagProbe: String? = nil, reservesTagColumn: Bool = true, text: Text,
    quote: AnyView? = nil, marks: [RecapMark] = [], trailing: AnyView? = nil, hoverID: String? = nil
  ) {
    self.init(
      tag: tag, tagProbe: tagProbe, reservesTagColumn: reservesTagColumn, text: text, quote: quote,
      marks: marks, trailing: trailing, hoverID: hoverID
    ) { EmptyView() }
  }
}

// MARK: - 段落小标题

/// 题内段落小标题：结论、讨论、取舍、还没定、行动。不带数量。
struct RecapLaneTitle: View {
  let title: String

  var body: some View {
    Text(title)
      .font(Tokens.V1.Text.micro.font)
      .foregroundStyle(Tokens.V1.Color.ink3)
      .padding(.top, Tokens.V1.Space.sm)
  }
}

// MARK: - 议题序号

/// 议题序号：描边圆圈。当前题实心强调色（与目录当前项一致），本次阅读滚过去的题变浅。
struct RecapTopicNumber: View {
  enum Phase { case upcoming, current, read }
  let number: Int
  let phase: Phase
  var large = false

  var body: some View {
    let diameter = large ? Tokens.V1.Size.meetingTopicNumber : Tokens.V1.Size.meetingTopicNumberSmall
    Text("\(number)")
      .font(large ? Tokens.V1.Text.strong.font : Tokens.V1.Text.micro.font)
      .monospacedDigit()
      .foregroundStyle(foreground)
      .frame(width: diameter, height: diameter)
      .background(Circle().fill(phase == .current ? Tokens.V1.Color.accent : .clear))
      .overlay(Circle().strokeBorder(stroke, lineWidth: Tokens.V1.Size.controlRuleWidth))
      .accessibilityHidden(true)
  }

  private var foreground: Color {
    switch phase {
    case .current: Tokens.V1.Color.accentInk
    case .read: Tokens.V1.Color.ink3
    case .upcoming: Tokens.V1.Color.ink2
    }
  }

  private var stroke: Color {
    switch phase {
    case .current: Tokens.V1.Color.accent
    case .read: Tokens.V1.Color.recapTopicReadRule
    case .upcoming: Tokens.V1.Color.ink3
    }
  }
}

/// 分区标题：议题带序号；吸顶时用同一个视图。
struct RecapSectionHeader: View {
  let title: String
  var number: Int? = nil
  var phase: RecapTopicNumber.Phase = .upcoming

  var body: some View {
    HStack(alignment: .center, spacing: Tokens.V1.Space.sm) {
      if let number {
        RecapTopicNumber(number: number, phase: phase, large: true)
      }
      Text(title)
        .font(Tokens.V1.Text.title.font)
        .foregroundStyle(Tokens.V1.Color.ink)
        .fixedSize(horizontal: false, vertical: true)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}
