import JustSaidCore
import SwiftUI

/// 「替你记」呈现会中承诺与待办的当前版本、时限和时间痕。
struct ActionItemsPaneView: View {
  let items: [SummaryActionItem]
  let onJumpToTranscript: (TimeInterval) -> Void
  @Environment(\.textScale) private var textScale
  @Environment(\.liveReferenceNames) private var names
  /// 整场到了一小时,跳不了的时间也写 `0:mm:ss`,和整理区同一种写法(A-05)。
  @Environment(\.meetingClockUsesHours) private var usesHours

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text("替你记")
        .readingText(Tokens.V1.Text.title, size: textScale.size(Tokens.V1.Text.title.size))
        .foregroundStyle(Tokens.V1.Color.ink)
        .frame(minHeight: Tokens.V1.Size.control)
        .accessibilityLabel("替你记，承诺与待办 \(items.count) 条")

      if items.isEmpty {
        Text("听到明确承诺或待办后，会记在这里。")
          .font(.system(size: textScale.size(Tokens.V1.Text.label.size)))
          .foregroundStyle(Tokens.V1.Color.ink3)
          .padding(.top, Tokens.V1.Space.xs)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      } else {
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
      .fill(Tokens.V1.Color.rule)
      .frame(height: Tokens.V1.Size.controlRuleWidth)
  }

  private var sortedItems: [SummaryActionItem] {
    SummaryActionItem.mineFirst(items).map { $0.renderingSpeakers(names) }
  }

  /// 时码在左，和上面补充记录的时码对齐；右边先负责人和时限，再事项，提醒和更新在最后。
  private func actionRow(_ item: SummaryActionItem) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 0) {
      Group {
        if let recorded = item.recordedAt {
          if canJump(recorded) {
            TranscriptAnchorButton(anchor: recorded, onJump: onJumpToTranscript)
          } else {
            Text(MeetingClock.label(recorded, usesHours: usesHours))
              .font(Tokens.V1.Text.timecode.font)
              .foregroundStyle(Tokens.V1.Color.ink3)
          }
        } else {
          Color.clear.frame(height: 0)
        }
      }
      .frame(width: Tokens.V1.Size.transcriptColTime, alignment: .leading)
      VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
        ownerLine(item)
          .font(Tokens.V1.Text.meta.font)
          .fixedSize(horizontal: false, vertical: true)
        Text(item.text)
          .readingText(size: textScale.size(Tokens.V1.Text.body.size))
          .foregroundStyle(Tokens.V1.Color.ink)
          .fixedSize(horizontal: false, vertical: true)
        if item.evidence == .toVerify {
          SummaryMarkerBadge(kind: .toVerify)
        }
        // 「更新」整行是状态:`type-meta` `color-ink-3`,不用紫色(ui-polish A-11);
        // 跳不了的时间同一种计时写法(A-05),能跳的时间仍是墨青按钮。
        ForEach(item.updates) { update in
          let line = updateLine(update)
          SentenceWithAnchor(
            text: Text(line), spoken: line, anchor: update.anchor, onJump: onJumpToTranscript
          ) { $0.fixedSize(horizontal: false, vertical: true) }
          .font(.system(size: textScale.size(Tokens.V1.Text.meta.size)))
          .foregroundStyle(Tokens.V1.Color.ink3)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.vertical, Tokens.V1.Space.sm)
  }

  /// 「负责人 · 1 月初」。「我」用自己的颜色并加重，时限跟在名字最后一行后面；放不下时整个换到下一行。
  @ViewBuilder
  private func ownerLine(_ item: SummaryActionItem) -> some View {
    let label = ownerLabel(item)
    let owner = Text(label)
      .fontWeight(item.ownership == .me ? .medium : .regular)
      .foregroundStyle(item.ownership == .me ? Tokens.V1.Color.me : Tokens.V1.Color.ink3)
    if let deadline = item.deadline {
      OwnerDeadlineLine(
        inline: owner + Text(" · \(deadline)").foregroundStyle(Tokens.V1.Color.ink3),
        stacked: owner + Text("\n\(deadline)").foregroundStyle(Tokens.V1.Color.ink3)
      )
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("\(label) · \(deadline)")
    } else {
      owner
    }
  }

  private func canJump(_ anchor: TranscriptAnchor?) -> Bool {
    TranscriptAnchorButton.canRender(anchor, onJump: onJumpToTranscript)
  }

  /// 能回跳的时间接在句末；跳不了的写在「更新」后面。
  private func updateLine(_ update: SummaryActionUpdate) -> String {
    guard let anchor = update.anchor, !canJump(anchor) else { return "更新 · \(update.text)" }
    return "更新 \(MeetingClock.label(anchor, usesHours: usesHours)) · \(update.text)"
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
