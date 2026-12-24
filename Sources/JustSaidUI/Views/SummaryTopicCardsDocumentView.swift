import JustSaidCore
import SwiftUI

/// 会中记录的话题：序号圈、题名、起止时间，下面是要点。旧会议由 Core 的保守解析器
/// 退化成要点，新会议优先读取 JSON sidecar 并保留六原语与修订/分歧状态。
/// 不画卡、不画左侧竖条，话题之间靠间距。宽度和滚动由外层的阅读列定。
struct SummaryTopicCardsDocumentView: View {
  let topics: [SummaryTopic]
  /// 第几个话题在目录里的键。按先后对，不按话题 ID：旧留痕每次读都换 ID。
  let section: (Int) -> String
  let onJumpToTranscript: (TimeInterval) -> Void

  @Environment(\.textScale) private var textScale
  @Environment(\.meetingClockUsesHours) private var meetingUsesHours
  @State private var openSourceBulletID: UUID?

  var body: some View {
    let usesHours = meetingUsesHours || TopicTimeRangeDisplay.usesHours(topics.map(\.timeRangeLabel))
    VStack(alignment: .leading, spacing: .zero) {
      ForEach(Array(topics.enumerated()), id: \.offset) { index, topic in
        HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
          RecapTopicNumber(number: index + 1, phase: .upcoming, large: true)
            .firstLineBullet(fontSize: textScale.size(Tokens.V1.Text.title.size))
          SummaryTopicCardView(
            topic: topic,
            isHighlighted: false,
            fontSize: textScale.size(Tokens.V1.Text.body.size),
            timeRangeUsesHours: usesHours,
            openSourceBulletID: $openSourceBulletID,
            onSaveSourceAsNote: nil,
            onJumpToTranscript: onJumpToTranscript
          )
        }
        // 留白算在话题里，点目录跳过来时题名不贴着顶边。
        .padding(.top, index == 0 ? .zero : Tokens.V1.Space.lg)
        .readingSection(section(index))
        .runtimeAccessibilityIdentifier("library.in-meeting.\(section(index))")
      }
    }
    .environment(\.meetingClockUsesHours, usesHours)
    .frame(maxWidth: .infinity, alignment: .leading)
    .runtimeAccessibilityIdentifier("library.typed-summary-cards")
  }
}
