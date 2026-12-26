import SwiftUI

// 「这场会」阅读版式的组件（meeting-recap 票 08）。七类信息各有一种画法，规则见设计系统 README
// 「「这场会」的阅读版式」：一行是「类型 → 内容」，提醒与状态在内容下一行，出处长在句子上。
// 标记、类型标签、展开的出处和悬停出「原话」在设计系统 `MeetingMarks.swift`，阅读列在 `ReadingColumn.swift`。

// MARK: - 议题里的左缘

private struct RecapLaneInsetKey: EnvironmentKey {
  static let defaultValue: CGFloat? = nil
}

extension EnvironmentValues {
  /// 小节标题和各行的左缘离正文栏左缘多远（见设计系统 README「议题内的小节」）。带序号的议题让出
  /// 序号圆圈，没有分题的纪要是 0。nil：「其他」和多题概要，照有类型列的排法。
  var recapLaneInset: CGFloat? {
    get { self[RecapLaneInsetKey.self] }
    set { self[RecapLaneInsetKey.self] = newValue }
  }
}

// MARK: - 一条内容

/// 一条内容的统一排法：类型列（没有就留空，行动写全场序号）、正文（封顶行宽）、标记行、展开的明细。
/// 有 `recapLaneInset` 时，没有类型的行不留类型列，行动的序号只占清单序号那么宽。
struct RecapLine<Detail: View>: View {
  var tag: RecapTypeTag?
  var tagProbe: String? = nil
  var number: Int? = nil
  let text: Text
  var quote: AnyView? = nil
  var marks: [RecapMark] = []
  var inlineMarks = false
  /// 离屏渲染悬停态时认这一条用的标识（`recapHoverPreview`）。
  var hoverID: String? = nil
  /// 写着「待核」：平时就露出「原话」，请人去核对就得看得到从哪里核对。
  var isToVerify = false
  @ViewBuilder var detail: () -> Detail
  @Environment(\.textScale) private var textScale
  @Environment(\.recapLaneInset) private var laneInset

  /// 正文前面那一格的宽；nil 是不留。
  private var leadWidth: CGFloat? {
    guard laneInset != nil, tag == nil else { return Tokens.V1.Size.meetingRecapTagWidth }
    return number == nil ? nil : RecapActionColumns.number
  }

  var body: some View {
    let isLaneNumber = laneInset != nil && tag == nil && number != nil
    let leadGap = isLaneNumber ? Tokens.V1.Space.xs : Tokens.V1.Space.sm
    let lead = leadWidth.map { $0 + leadGap } ?? 0
    // 议题里各行从里面起排，行宽扣掉左边让出的，右缘和页首对齐。
    let measure =
      Tokens.V1.Size.readingMeasure(at: textScale) - (laneInset.map { $0 + (tag == nil ? lead : 0) } ?? 0)
    HStack(alignment: .firstTextBaseline, spacing: leadGap) {
      if let leadWidth {
        Group {
          if let tag {
            tag.recapProbe(tagProbe)
          } else if let number {
            Text("\(number)")
              .font(Tokens.V1.Text.meta.font.monospacedDigit())
              .foregroundStyle(Tokens.V1.Color.ink3)
              .frame(maxWidth: .infinity, alignment: isLaneNumber ? .leading : .trailing)
          } else {
            Color.clear.frame(height: 1)
          }
        }
        .frame(width: leadWidth, alignment: .leading)
      }
      VStack(alignment: .leading, spacing: Tokens.V1.Space.s3xs) {
        HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.sm) {
          Group {
            if inlineMarks {
              RecapMarksRow(marks: marks, leadingText: text)
            } else {
              text.fixedSize(horizontal: false, vertical: true)
            }
          }
          .frame(maxWidth: tag == nil ? measure : measure - lead, alignment: .leading)
          .recapProbe(hoverID.map { "meeting.recap.text.\($0)" })
          RecapQuoteGutter(quote: quote)
        }
        if !inlineMarks {
          RecapMarksRow(marks: marks)
            .frame(maxWidth: measure, alignment: .leading)
        }
        detail()
      }
      .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
    }
    .recapHoverHighlight(id: hoverID, pinsQuote: isToVerify)
    .padding(.leading, laneInset ?? 0)
  }
}

extension RecapLine where Detail == EmptyView {
  init(
    tag: RecapTypeTag? = nil, tagProbe: String? = nil, number: Int? = nil, text: Text,
    quote: AnyView? = nil, marks: [RecapMark] = [], hoverID: String? = nil
  ) {
    self.init(
      tag: tag, tagProbe: tagProbe, number: number, text: text, quote: quote, marks: marks, hoverID: hoverID
    ) { EmptyView() }
  }
}

// MARK: - 小节标题

/// 小节标题：结论、讨论、取舍、还没定、行动。不带数量。有 `recapLaneInset` 时用组标题字号，随阅读字号。
struct RecapLaneTitle: View {
  let title: String
  @Environment(\.textScale) private var textScale
  @Environment(\.recapLaneInset) private var laneInset

  var body: some View {
    if let laneInset {
      Text(title)
        .font(.system(size: textScale.size(Tokens.V1.Text.heading.size), weight: Tokens.V1.Text.heading.weight))
        .foregroundStyle(Tokens.V1.Color.ink)
        .padding(.top, Tokens.V1.Space.md)
        .padding(.leading, laneInset)
    } else {
      Text(title)
        .font(Tokens.V1.Text.micro.font)
        .foregroundStyle(Tokens.V1.Color.ink3)
        .padding(.top, Tokens.V1.Space.sm)
    }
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

/// 分区标题：议题带序号；吸顶时用同一个视图。字号随阅读字号。
struct RecapSectionHeader: View {
  let title: String
  var number: Int? = nil
  var phase: RecapTopicNumber.Phase = .upcoming
  /// 正文里的章题用 `Text.chapter`，议题用 `Text.topic`，栏里和吸顶时用默认的。
  var textStyle = Tokens.V1.Text.title
  /// 吸顶时只占一行。
  var lineLimit: Int? = nil
  /// 标题后面还要接东西时不占满整行。
  var fillsWidth = true
  @Environment(\.textScale) private var textScale

  var body: some View {
    let header = HStack(alignment: .center, spacing: Tokens.V1.Space.sm) {
      if let number {
        RecapTopicNumber(number: number, phase: phase, large: true)
      }
      Text(title)
        .font(.system(size: textScale.size(textStyle.size), weight: textStyle.weight))
        .foregroundStyle(Tokens.V1.Color.ink)
        .lineLimit(lineLimit)
        .fixedSize(horizontal: false, vertical: true)
    }
    if fillsWidth { header.frame(maxWidth: .infinity, alignment: .leading) } else { header }
  }
}
