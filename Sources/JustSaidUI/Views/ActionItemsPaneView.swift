import JustSaidCore
import SwiftUI

/// 「替你记」呈现会中承诺与待办的当前版本、时限和时间痕。
struct ActionItemsPaneView: View {
  let items: [SummaryActionItem]
  let onJumpToTranscript: (TimeInterval) -> Void
  @Environment(\.textScale) private var textScale
  /// 整场到了一小时,跳不了的时间也写 `0:mm:ss`,和整理区同一种写法(A-05)。
  @Environment(\.meetingClockUsesHours) private var usesHours

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: Tokens.V1.Space.sm) {
        Text("替你记")
          .font(Tokens.V1.Text.heading.font)
          .foregroundStyle(Tokens.V1.Color.ink)
        if !items.isEmpty {
          Text("\(items.count)")
            .font(Tokens.V1.Text.meta.font.monospacedDigit())
            .foregroundStyle(Tokens.V1.Color.ink3)
        }
        Spacer()
      }
      .frame(height: Tokens.V1.Size.controlLg)
      .accessibilityElement(children: .combine)
      .accessibilityLabel("替你记，承诺与待办 \(items.count) 条")

      rowRule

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
    SummaryActionItem.mineFirst(items)
  }

  private func actionRow(_ item: SummaryActionItem) -> some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
        Text(ownerLabel(item))
          .font(Tokens.V1.Text.meta.font.weight(.medium))
          .foregroundStyle(item.ownership == .me ? Tokens.V1.Color.me : Tokens.V1.Color.ink2)
          .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
        if let recorded = item.recordedAt {
          if canJump(recorded) {
            TranscriptAnchorButton(anchor: recorded, onJump: onJumpToTranscript)
          } else {
            Text(MeetingClock.label(recorded, usesHours: usesHours))
              .font(Tokens.V1.Text.timecode.font)
              .foregroundStyle(Tokens.V1.Color.ink3)
          }
        }
      }
      VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
        Text(item.text)
          .readingText(Tokens.V1.Text.strong, size: textScale.size(Tokens.V1.Text.strong.size))
          .foregroundStyle(Tokens.V1.Color.ink)
          .fixedSize(horizontal: false, vertical: true)
        if item.evidence == .toVerify {
          SummaryMarkerBadge(kind: .toVerify)
        }
        if let deadline = item.deadline {
          Text("时限：\(deadline)")
            .font(.system(size: textScale.size(Tokens.V1.Text.meta.size)))
            .foregroundStyle(Tokens.V1.Color.ink3)
            .runtimeAccessibilityIdentifier("dashboard.action-deadline")
        }
        // 「更新」整行是状态:`type-meta` `color-ink-3`,不用紫色(ui-polish A-11);
        // 跳不了的时间同一种计时写法(A-05),能跳的时间仍是墨青按钮。
        ForEach(item.updates) { update in
          HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.s2xs) {
            if let anchor = update.anchor, !canJump(anchor) {
              Text("更新 \(MeetingClock.label(anchor, usesHours: usesHours))")
            } else if update.anchor != nil {
              Text("更新")
            }
            Text(updateLead(update))
              .fixedSize(horizontal: false, vertical: true)
            TranscriptAnchorButton(anchor: update.anchor, onJump: onJumpToTranscript)
          }
          .font(.system(size: textScale.size(Tokens.V1.Text.meta.size)))
          .foregroundStyle(Tokens.V1.Color.ink3)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.vertical, Tokens.V1.Space.xs)
  }

  private func canJump(_ anchor: TranscriptAnchor?) -> Bool {
    TranscriptAnchorButton.canRender(anchor, onJump: onJumpToTranscript)
  }

  /// 有锚点时「更新」标签已单独画出（文字时间或芯片前），正文只写「· 文」；无锚点才由「更新」领头。
  private func updateLead(_ update: SummaryActionUpdate) -> String {
    if update.anchor != nil { return "· \(update.text)" }
    return "更新 · \(update.text)"
  }

  private func ownerLabel(_ item: SummaryActionItem) -> String {
    if item.ownership == .me {
      return item.kind == .commitment ? "我 · 承诺" : "我"
    }
    return item.displayOwner
  }
}
