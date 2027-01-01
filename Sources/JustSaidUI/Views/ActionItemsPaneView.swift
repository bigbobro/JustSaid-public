import JustSaidCore
import SwiftUI

/// 「替你记」呈现会中承诺与待办的当前版本、时限和时间痕。
struct ActionItemsPaneView: View {
  let items: [SummaryActionItem]
  let onJumpToTranscript: (TimeInterval) -> Void
  @Environment(\.textScale) private var textScale
  @Environment(\.liveColumns) private var columns
  @Environment(\.liveReferenceNames) private var names
  /// 整场到了一小时,跳不了的时间也写 `0:mm:ss`,和整理区同一种写法(A-05)。
  @Environment(\.meetingClockUsesHours) private var usesHours

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text("替你记")
        .readingText(Tokens.V1.Text.heading, size: textScale.size(Tokens.V1.Text.heading.size))
        .foregroundStyle(Tokens.V1.Color.readInk)
        .frame(minHeight: Tokens.V1.Size.control)
        .accessibilityLabel("替你记，承诺与待办 \(items.count) 条")

      if !items.isEmpty {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(sortedItems) { item in
              actionRow(item)
              rowRule
            }
          }
        }
      }
    }
  }

  private var rowRule: some View {
    Rectangle()
      .fill(Tokens.V1.Color.matrix)
      .frame(height: Tokens.V1.Size.controlRuleWidth)
  }

  private var sortedItems: [SummaryActionItem] {
    SummaryActionItem.mineFirst(items).map { $0.renderingSpeakers(names) }
  }

  /// 事项先占整行。每次记录与更新各有自己的原话时间，不给无时间的行留空列。
  private func actionRow(_ item: SummaryActionItem) -> some View {
    let commitment = item.ownership == .me && item.kind == .commitment && item.evidence != .toVerify
    let style = commitment && !columns.isCompact ? Tokens.V1.Text.stageBody : Tokens.V1.Text.body
    return VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
      Text(item.text)
        .fontWeight(commitment ? .semibold : .medium)
        .readingText(style, size: textScale.size(style.size))
        .foregroundStyle(Tokens.V1.Color.readInk)
        .fixedSize(horizontal: false, vertical: true)
      detailLine(at: item.recordedAt) {
        ownerLine(item)
          .font(Tokens.V1.Text.meta.font)
      }
      if item.evidence == .toVerify {
        SummaryMarkerBadge(kind: .toVerify)
      }
      ForEach(item.updates) { update in
        detailLine(at: update.anchor) {
          Text("更新 · \(update.text)")
            .readingText(Tokens.V1.Text.meta, size: textScale.size(Tokens.V1.Text.meta.size))
            .foregroundStyle(Tokens.V1.Color.quietInk)
        }
      }
    }
    .padding(.vertical, columns.recordInset)
  }

  private func detailLine<Label: View>(
    at anchor: TranscriptAnchor?, @ViewBuilder label: () -> Label
  ) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
      label()
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
      if let anchor {
        if TranscriptAnchorButton.canRender(anchor, onJump: onJumpToTranscript) {
          TranscriptAnchorButton(anchor: anchor, onJump: onJumpToTranscript)
            .fixedSize()
        } else {
          Text(MeetingClock.label(anchor, usesHours: usesHours))
            .font(Tokens.V1.Text.timecode.font)
            .foregroundStyle(Tokens.V1.Color.quietInk)
            .fixedSize()
        }
      }
    }
  }

  /// 「负责人 · 1 月初」。「我」用自己的颜色并加重，时限跟在名字最后一行后面；放不下时整个换到下一行。
  @ViewBuilder
  private func ownerLine(_ item: SummaryActionItem) -> some View {
    let label = ownerLabel(item)
    let owner = Text(label)
      .fontWeight(item.ownership == .me ? .medium : .regular)
      .foregroundStyle(item.ownership == .me ? Tokens.V1.Color.me : Tokens.V1.Color.quietInk)
    if let deadline = item.deadline {
      OwnerDeadlineLine(
        inline: owner + Text(" · \(deadline)").foregroundStyle(Tokens.V1.Color.quietInk),
        stacked: owner + Text("\n\(deadline)").foregroundStyle(Tokens.V1.Color.quietInk)
      )
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("\(label) · \(deadline)")
    } else {
      owner
    }
  }

  private func ownerLabel(_ item: SummaryActionItem) -> String {
    if item.ownership == .me {
      return item.kind == .commitment ? "我 · 承诺" : "我"
    }
    return item.displayOwner
  }
}

/// 两种排法里挑一种：接在后面不比另起一行省行数，说明时限没有完整落在名字最后一行里，就用另起一行的。
private struct OwnerDeadlineLine: View {
  let inline: Text
  let stacked: Text

  var body: some View {
    OwnerDeadlineLayout {
      inline.runtimeAccessibilityIdentifier("dashboard.action-deadline")
      stacked.runtimeAccessibilityIdentifier("dashboard.action-deadline.stacked")
    }
    // 没挑中的那份紧挨着放在左边，在这里遮掉。
    .mask { Rectangle() }
  }
}

private struct OwnerDeadlineLayout: Layout {
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    subviews[choice(proposal.width, subviews)].sizeThatFits(fitted(proposal.width))
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    let chosen = choice(proposal.width, subviews)
    let size = fitted(proposal.width)
    subviews[chosen].place(at: bounds.origin, proposal: size)
    subviews[1 - chosen].place(at: bounds.origin, anchor: .topTrailing, proposal: size)
  }

  private func choice(_ width: CGFloat?, _ subviews: Subviews) -> Int {
    let heights = subviews.map { $0.sizeThatFits(fitted(width)).height }
    return heights[0] < heights[1] ? 0 : 1
  }

  private func fitted(_ width: CGFloat?) -> ProposedViewSize { ProposedViewSize(width: width, height: nil) }
}
