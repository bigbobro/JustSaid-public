import JustSaidCore
import SwiftUI

/// 已保存留痕与会中整理区共用同一张类型化话题卡；旧会议由 Core 的保守解析器
/// 退化成要点卡，新会议优先读取 JSON sidecar 并保留六原语与修订/分歧状态。
struct SummaryTopicCardsDocumentView: View {
  let topics: [SummaryTopic]
  let emptyHint: String
  let onJumpToTranscript: (TimeInterval) -> Void
  var scrollOffset: Binding<CGFloat>? = nil
  /// 嵌进会中记录页外层滚动时不再自建 ScrollView。
  var embedded: Bool = false

  @Environment(\.textScale) private var textScale
  @State private var openSourceBulletID: UUID?

  /// 会中记录的话题块:不画卡、不画左侧竖条,块与块之间一条 `color-rule` 细线(ui-polish B-22)。
  /// 宽度由外层的居中阅读列定(ui-polish Q3)。
  private var cardsStack: some View {
    let usesHours = TopicTimeRangeDisplay.usesHours(topics.map(\.timeRangeLabel))
    return LazyVStack(alignment: .leading, spacing: 0) {
      ForEach(Array(topics.enumerated()), id: \.element.id) { index, topic in
        SummaryTopicCardView(
          topic: topic,
          isHighlighted: false,
          fontSize: textScale.size(Tokens.FontSize.body),
          timeRangeUsesHours: usesHours,
          openSourceBulletID: $openSourceBulletID,
          onSaveSourceAsNote: nil,
          onJumpToTranscript: onJumpToTranscript
        )
        .padding(.vertical, Tokens.V1.Space.md)
        .overlay(alignment: .top) {
          if index > 0 {
            Rectangle()
              .fill(Tokens.V1.Color.rule)
              .frame(height: Tokens.V1.Size.controlRuleWidth)
          }
        }
      }
    }
    .environment(\.meetingClockUsesHours, usesHours)
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  var body: some View {
    if topics.isEmpty {
      Text(emptyHint)
        .font(.system(size: textScale.size(Tokens.FontSize.bodyMinimum)))
        .foregroundStyle(Tokens.V1.Color.ink3)
        .multilineTextAlignment(embedded ? .leading : .center)
        .frame(
          maxWidth: embedded ? .infinity : Tokens.Layout.emptyStateContentWidth,
          maxHeight: embedded ? nil : .infinity,
          alignment: embedded ? .leading : .center
        )
        .padding(embedded ? 0 : Tokens.Spacing.lg)
        .frame(maxWidth: .infinity, maxHeight: embedded ? nil : .infinity)
    } else if embedded {
      cardsStack
        .runtimeAccessibilityIdentifier("library.typed-summary-cards")
    } else {
      ScrollView {
        cardsStack
      }
      .rememberedScrollOffset(scrollOffset)
      .runtimeAccessibilityIdentifier("library.typed-summary-cards")
    }
  }
}
