import JustSaidCore
import SwiftUI

/// 会中/会后共用章节目录：含图表标记，点击后由调用方决定滚动目标。
/// public 与横幅同理：headless 验证弹不出 popover，只能把它单独摆进一页布局探针。
public struct ChapterDirectoryView: View {
  @Environment(\.liveReferenceNames) private var names
  let topics: [SummaryTopic]
  let nowCoveredLabel: String?
  /// 会后看转写时,一行标题回答不了「凭什么这是一章」,点进去只能落到第一句
  /// (owner 2026-09-20)。话题自己的要点就是答案,它一直在数据里,只是没画出来。
  /// 会中那一份目录是边聊边长的,要点还在变,所以默认关,只有会后的转写页打开。
  let showsBullets: Bool
  let onSelectTopic: (UUID) -> Void

  public init(
    topics: [SummaryTopic],
    nowCoveredLabel: String? = nil,
    showsBullets: Bool = false,
    onSelectTopic: @escaping (UUID) -> Void
  ) {
    self.topics = topics
    self.nowCoveredLabel = nowCoveredLabel
    self.showsBullets = showsBullets
    self.onSelectTopic = onSelectTopic
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if topics.isEmpty {
        V1EmptyState(inline: "还没有归纳出话题")
          .padding(Tokens.V1.Space.md)
      } else if topics.count > 12 {
        ScrollView {
          topicRows
        }
        .frame(height: Tokens.Layout.windowMinHeight - Tokens.Layout.toolbarHeight * 2)
      } else {
        topicRows
      }
    }
    .padding(.vertical, Tokens.V1.Space.xs)
    .frame(width: Tokens.Layout.chapterDirectoryWidth)
    .runtimeAccessibilityIdentifier("chapter-directory")
  }

  @ViewBuilder
  private var topicRows: some View {
    // 与话题卡同一种写法(TopicTimeRangeDisplay):整场会一种,满一小时才写小时。
    let usesHours = TopicTimeRangeDisplay.usesHours(topics.map(\.timeRangeLabel))
    LazyVStack(alignment: .leading, spacing: 0) {
      ForEach(Array(topics.enumerated()), id: \.element.id) { index, topic in
        let title = MeetingTranscriptSnapshot.renderSpeakerReferences(topic.title, names: names)
        let rangeLabel = TopicTimeRangeDisplay.label(topic.timeRangeLabel, usesHours: usesHours)
        Button {
          onSelectTopic(topic.id)
        } label: {
          VStack(alignment: .leading, spacing: .zero) {
            row(
              title: title,
              rangeLabel: rangeLabel,
              hasVisualization: topic.hasVisualization,
              isAccent: false
            )
            if showsBullets {
              bullets(topic)
            }
          }
        }
        .buttonStyle(.plain)
        .hoverRowBackground()
        .disabled(showsBullets && ChapterNavigation.startSeconds(for: topic) == nil)
        .accessibilityLabel("\(title)，\(rangeLabel)")
        .runtimeAccessibilityIdentifier("chapter.row-\(index)")
      }

      if let nowCoveredLabel {
        row(
          title: "当前正在聊",
          rangeLabel: nowCoveredLabel,
          hasVisualization: false,
          isAccent: true
        )
        .runtimeAccessibilityIdentifier("chapter.now")
      }
    }
  }

  /// 这一章聊了什么:最多三条要点。三条以上再列就成了第二份纪要,
  /// 目录的活是让你决定跳不跳,不是替代正文。
  @ViewBuilder
  private func bullets(_ topic: SummaryTopic) -> some View {
    let lines = topic.bullets.prefix(3)
    if !lines.isEmpty {
      VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
        ForEach(lines) { bullet in
          Text(bullet.text.renderingSpeakers(names).plainText)
            .font(Tokens.V1.Text.meta.font)
            .foregroundStyle(Tokens.V1.Color.ink3)
            .lineLimit(2)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        if topic.bullets.count > lines.count {
          Text("还有 \(topic.bullets.count - lines.count) 条")
            .font(Tokens.V1.Text.meta.font)
            .foregroundStyle(Tokens.V1.Color.ink3)
        }
      }
      .padding(.leading, Tokens.V1.Space.xl)
      .padding(.trailing, Tokens.V1.Space.md)
      .padding(.bottom, Tokens.V1.Space.xs)
      .runtimeAccessibilityIdentifier("chapter.bullets")
    }
  }

  private func row(
    title: String,
    rangeLabel: String,
    hasVisualization: Bool,
    isAccent: Bool
  ) -> some View {
    HStack(spacing: Tokens.V1.Space.xs) {
      // 章节不按颜色区分:一律 ink-3 描边圆环,当前那一章用强调色(ui-polish E-12)。
      Circle()
        .strokeBorder(isAccent ? Tokens.V1.Color.accent : Tokens.V1.Color.ink3, lineWidth: Tokens.V1.Size.chapterRingWidth)
        .frame(width: Tokens.V1.Size.chapterRingDiameter, height: Tokens.V1.Size.chapterRingDiameter)
      Text(title)
        .font(.system(size: Tokens.V1.Text.body.size, weight: isAccent ? .semibold : .regular))
        .foregroundStyle(isAccent ? Tokens.V1.Color.accent : Tokens.V1.Color.ink)
        .lineLimit(1)
        .help(title)
      if hasVisualization {
        ChapterVisualizationTag()
      }
      Spacer()
      Text(rangeLabel)
        .font(.system(size: Tokens.V1.Text.micro.size, design: .monospaced))
        .foregroundStyle(Tokens.V1.Color.ink3)
    }
    .padding(.horizontal, Tokens.V1.Space.md)
    .padding(.vertical, Tokens.V1.Space.xs)
    .contentShape(Rectangle())
    .accessibilityElement(children: .combine)
  }
}

/// 会后章节只认落盘话题时间范围的下界，不从标题或正文猜时间。
/// public：验证程序可直接钉住合法/非法范围的导航边界。
public enum ChapterNavigation {
  public static func startSeconds(for topic: SummaryTopic) -> TimeInterval? {
    ExclusionUI.topicRangeSeconds(topic.timeRangeLabel)?.lowerBound
  }
}
