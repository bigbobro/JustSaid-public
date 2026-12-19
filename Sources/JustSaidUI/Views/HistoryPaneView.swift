import JustSaidCore
import SwiftUI

private let bottomSentinelID = "history-bottom-sentinel"

/// 整理区：每个话题是一张持续更新的活文档卡；最后一张进行中卡置底。
/// 用户上翻即停止跟随并浮出「↓ 回到最新」，`scrollRequest` 由章节目录触发。
struct HistoryPaneView: View {
  let topics: [SummaryTopic]
  let engineStatus: SummaryEngineStatus
  @Binding var scrollRequest: UUID?
  let onSaveSourceAsNote: (SummarySourceReference) -> Void
  let onJumpToTranscript: (TimeInterval) -> Void
  /// 排除入口(08-14):bullet 右键排除锚定段、话题块头部右键整块排除。
  /// optional——会议库留痕页不传,那里不出菜单。
  var onExcludeBulletAnchor: ((TimeInterval) -> Void)? = nil
  var onExcludeTopicRange: ((ClosedRange<TimeInterval>) -> Void)? = nil

  @Environment(\.textScale) private var textScale
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var isFollowing = true
  @State private var openSourceBulletID: UUID?
  @State private var highlightedTopicID: UUID?

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      topBar
      ScrollViewReader { proxy in
        ZStack(alignment: .bottom) {
          ScrollView {
            timeline
              .padding(.horizontal, Tokens.V1.Space.lg)
          }
          .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.contentOffset.y + geometry.containerSize.height
              >= geometry.contentSize.height - 32
          } action: { _, atBottom in
            isFollowing = atBottom
          }
          .onChange(of: topics) { _, _ in
            guard isFollowing else { return }
            scrollToBottom(proxy)
          }
          .onChange(of: engineStatus) { _, _ in
            guard isFollowing else { return }
            scrollToBottom(proxy)
          }
          .onChange(of: scrollRequest) { _, request in
            guard let request else { return }
            handleScrollRequest(request, proxy: proxy)
          }
          .onAppear {
            if let request = scrollRequest {
              handleScrollRequest(request, proxy: proxy)
            } else {
              scrollToBottom(proxy, animated: false)
            }
          }

          if !isFollowing {
            JumpToLatestButton {
              scrollToBottom(proxy)
              isFollowing = true
            }
            .padding(.bottom, Tokens.Spacing.sm)
          }
        }
      }
    }
    .background(Tokens.V1.Color.paper)
    .environment(\.meetingClockUsesHours, timeRangeUsesHours)
  }

  private func handleScrollRequest(_ topicID: UUID, proxy: ScrollViewProxy) {
    withAnimation(reduceMotion ? nil : .easeInOut(duration: Tokens.Motion.scroll)) {
      proxy.scrollTo(topicID, anchor: .top)
    }
    highlightedTopicID = topicID
    Task {
      try? await Task.sleep(for: .seconds(1.2))
      if highlightedTopicID == topicID {
        highlightedTopicID = nil
      }
    }
    scrollRequest = nil
  }

  private func scrollToBottom(_ proxy: ScrollViewProxy, animated: Bool = true) {
    if animated && !reduceMotion {
      withAnimation(.easeOut(duration: Tokens.Motion.scroll)) {
        proxy.scrollTo(bottomSentinelID, anchor: .bottom)
      }
    } else {
      proxy.scrollTo(bottomSentinelID, anchor: .bottom)
    }
  }

  /// 整理区头部:「整理区」加一句状态元信息。工作画面上不放图例(ui-polish E-06):
  /// 标注改成和「这场会」同一套标记,字面就是意思,不用再查对照表。
  private var topBar: some View {
    HStack(spacing: Tokens.V1.Space.sm) {
      Text("整理区")
        .font(Tokens.V1.Text.strong.font)
        .foregroundStyle(Tokens.V1.Color.ink)
      EngineStatusChip(status: engineStatus)
      Spacer()
    }
    .padding(.horizontal, Tokens.V1.Space.lg)
    .frame(height: Tokens.V1.Size.controlLg)
  }

  private var timeRangeUsesHours: Bool {
    TopicTimeRangeDisplay.usesHours(topics.map(\.timeRangeLabel))
  }

  private var timeline: some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(Array(topics.enumerated()), id: \.element.id) { index, topic in
        SummaryTopicCardView(
          topic: topic,
          isHighlighted: highlightedTopicID == topic.id,
          fontSize: textScale.size(Tokens.FontSize.body),
          timeRangeUsesHours: timeRangeUsesHours,
          // P3 层级:「最新」= topics 末张(一个布尔,不动数据);旧卡退成 calm。
          tier: index == topics.count - 1 ? .focus : .calm,
          openSourceBulletID: $openSourceBulletID,
          onSaveSourceAsNote: onSaveSourceAsNote,
          onJumpToTranscript: onJumpToTranscript,
          onExcludeBulletAnchor: onExcludeBulletAnchor,
          onExcludeTopicRange: onExcludeTopicRange,
          // 细线只画在两块普通话题之间:浅井自己有边界,它的上下都不再压一条线。
          showsTopRule: index > 0 && !topic.isInProgress && !topics[index - 1].isInProgress
        )
        .id(topic.id)
        .transition(reduceMotion ? .identity : .topicCardEntrance)
      }

      if case .generatingNewTopic = engineStatus {
        // 它占的是下一块的位置:前一块不是浅井时,同样以一条细线隔开。
        GeneratingTopicNode(showsTopRule: topics.last.map { !$0.isInProgress } ?? false)
      }

      Color.clear.frame(height: 1).id(bottomSentinelID)
    }
    .padding(.bottom, Tokens.V1.Space.md)
    // 整栏宽:文字条目在话题块里各自封顶 `reading-measure`,部件用整栏宽(ui-polish A-06)。
    .frame(maxWidth: .infinity, alignment: .leading)
    // 新卡片入场淡入+上移 160ms（ui-spec §4）；用 `topics.count` 而非整个数组作为
    // 动画触发键，这样“已有卡片内容变更”命中同一 count、不会被误动画（另一条 §4 规则）。
    .animation(
      reduceMotion ? nil : .easeOut(duration: Tokens.Motion.listShift), value: topics.count)
  }
}

extension AnyTransition {
  fileprivate static var topicCardEntrance: AnyTransition {
    .modifier(
      active: TopicCardEntranceModifier(progress: 0),
      identity: TopicCardEntranceModifier(progress: 1)
    )
  }
}

private struct TopicCardEntranceModifier: ViewModifier {
  let progress: Double

  func body(content: Content) -> some View {
    content
      .opacity(progress)
      .offset(y: (1 - progress) * 4)
  }
}

/// 整理区表头那颗状态 chip。它说的是**整理区自己**跟进到哪儿——
/// 文案与配色都由 `SummaryEngineStatus.organizerStatusText` 单一来源给出，
/// 健康态与降级态因此不会再渲染成同一句「已跟进到 X」（08-10：慢通道明明在正常出话题，
/// 这里与上方横幅一起把它说成了不可用）。
private struct EngineStatusChip: View {
  let status: SummaryEngineStatus

  var body: some View {
    // 跟在「整理区」后面的一句元信息,不画胶囊:它是这一栏的状态,不是一颗能点的东西。
    Group {
      if let text = status.organizerStatusText {
        Text(text)
          .foregroundStyle(status.isDegraded ? Tokens.V1.Color.warn : Tokens.V1.Color.ink3)
          .runtimeAccessibilityIdentifier(status.engineChipIdentifier)
      } else {
        HStack(spacing: Tokens.V1.Space.s2xs) {
          BreathingDots()
          Text("AI 分析中")
        }
        .foregroundStyle(Tokens.V1.Color.accent)
        .runtimeAccessibilityIdentifier("dashboard.engine-chip.analyzing")
      }
    }
    .font(Tokens.V1.Text.meta.font)
    .accessibilityElement(children: .combine)
  }
}

/// 话题块整体排除(08-14):时间范围解析不出时置灰而不是藏掉——
/// 藏起来用户会以为这个功能不存在。没有回调则整条菜单不存在(不是空菜单)。
private struct TopicExcludeContextMenu: ViewModifier {
  let timeRangeLabel: String
  let onExcludeTopicRange: ((ClosedRange<TimeInterval>) -> Void)?

  func body(content: Content) -> some View {
    if let onExcludeTopicRange {
      let range = ExclusionUI.topicRangeSeconds(timeRangeLabel)
      content.contextMenu {
        Button("这个话题是闲聊，整块排除") {
          if let range { onExcludeTopicRange(range) }
        }
        .disabled(range == nil)
      }
    } else {
      content
    }
  }
}

struct SummaryTopicCardView: View {
  @Environment(\.liveReferenceNames) private var names
  private var displayTitle: String {
    MeetingTranscriptSnapshot.renderSpeakerReferences(topic.title, names: names)
  }
  let topic: SummaryTopic
  let isHighlighted: Bool
  let fontSize: CGFloat
  /// 这场会的卡是否写小时(`TopicTimeRangeDisplay.usesHours`),由调用方按整场话题算好传入,
  /// 同一场会所有卡一种写法。
  let timeRangeUsesHours: Bool
  /// 话题卡层级(P3,用户拍板原型 08-驾驶舱卡片层级-v1):驾驶舱时间线由调用方
  /// 按「末张 focus、旧卡 calm」传入;会议页会中记录保持 .standard。
  var tier: Tokens.CardTier = .standard
  @Binding var openSourceBulletID: UUID?
  let onSaveSourceAsNote: ((SummarySourceReference) -> Void)?
  let onJumpToTranscript: (TimeInterval) -> Void
  /// 排除入口(08-14),optional:留痕页不传 = 无菜单,不污染只读留痕。
  var onExcludeBulletAnchor: ((TimeInterval) -> Void)? = nil
  var onExcludeTopicRange: ((ClosedRange<TimeInterval>) -> Void)? = nil
  /// 平铺画法下块顶那条 1 点细线。第一块、进行中的浅井、紧跟浅井的那一块不画,由调用方算好传入。
  var showsTopRule: Bool = false

  /// 会中整理区(focus / calm)按设计系统「板块隔离」平铺:话题块之间一条细线,
  /// 进行中的那一块是浅井。会议页会中记录(standard)不画块,块间细线由调用方画(ui-polish B-22)。
  private var isFlat: Bool { tier != .standard }

  var body: some View {
    Group {
      if isFlat { flatBlock } else { plainBlock }
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("话题：\(displayTitle)，\(displayedTimeRange)")
    .runtimeAccessibilityIdentifier(tier.accessibilityID)
  }

  /// 2026-11-11 设计走查(截图「驾驶舱-细条」):原来每个话题是标题在外、要点在一只带描边
  /// 与投影的盒子里,最新一张再加 3 点墨青左缘与 1.5 点墨青描边。README 写的是话题块之间
  /// 只用细线、进行中的那一块用浅井、不用左侧竖条也不用粗边表示状态;`live.html` 同此。
  private var flatBlock: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      titleRow
      content
    }
    .padding(.top, Tokens.V1.Space.xs)
    .padding(.horizontal, Tokens.V1.Space.md)
    .padding(.bottom, Tokens.V1.Space.sm)
    .frame(maxWidth: .infinity, alignment: .leading)
    // 浅井用 surface2(浅色 paper-2、深色 paper-3):深色下 paper-2 与纸面只差 7 级,井几乎看不见。
    .background(
      topic.isInProgress ? Tokens.Color.surface2 : Color.clear,
      in: RoundedRectangle(cornerRadius: Tokens.V1.Radius.md)
    )
    .overlay {
      // 章节目录跳过来时闪一下的定位框,1.2 秒后由调用方收回。
      if isHighlighted {
        RoundedRectangle(cornerRadius: Tokens.V1.Radius.md)
          .strokeBorder(Tokens.V1.Color.focus, lineWidth: Tokens.V1.Size.focusWidth)
      }
    }
    .overlay(alignment: .top) {
      if showsTopRule {
        Rectangle()
          .fill(Tokens.V1.Color.rule)
          .frame(height: Tokens.V1.Size.controlRuleWidth)
      }
    }
  }

  /// 会议页会中记录:不画卡、不画左侧竖条,标题与要点直接落在阅读列里(ui-polish B-22)。
  private var plainBlock: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      titleRow
      content
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private var displayedTimeRange: String {
    TopicTimeRangeDisplay.label(topic.timeRangeLabel, usesHours: timeRangeUsesHours)
  }

  /// 状态用设计系统的状态字形(勾 / 环),名字在悬停提示与无障碍标签里。
  private var statusGlyph: some View {
    StatusGlyph(
      topic.isInProgress ? .running : .done,
      label: topic.isInProgress ? "进行中" : "已沉淀",
      width: Tokens.V1.Size.controlSm)
  }

  /// 类型(★ 重点、分歧)排在标题前;提醒与状态在标题下一行(ui-polish E-06)。
  /// 进行中由状态字形表达,不再重复。
  private var titleRow: some View {
    let annotations = topic.annotations.filter { $0.kind != .inProgress }
    return VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
      HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
        ForEach(annotations.filter(\.kind.isMarkType)) { annotation in
          SummaryMarkerBadge(kind: annotation.kind, label: annotation.label)
        }
        Text(displayTitle)
          .font(.system(size: fontSize, weight: isFlat ? .semibold : .bold))
          .foregroundStyle(titleColor)
          .fixedSize(horizontal: false, vertical: true)
        Text(displayedTimeRange)
          .font(Tokens.V1.Text.timecode.font)
          .foregroundStyle(Tokens.V1.Color.ink3)
          .fixedSize()
        // 字形紧跟时间段,跟着首行文字走(ui-polish B-22)。整理区原来放在标题行右端,
        // 标题行封顶 reading-measure、部件却是整栏宽,有部件时勾悬在一行中间(#495 评审)。
        statusGlyph
        Spacer(minLength: 0)
      }
      SummaryAnnotationMarksLine(
        annotations: annotations.filter { !$0.kind.isMarkType },
        onJumpToTranscript: onJumpToTranscript)
    }
    .frame(maxWidth: Tokens.V1.Size.readingMeasure, alignment: .leading)
    // 留痕页不传 onExcludeTopicRange,原来仍然挂着 .contextMenu,右键弹出一个**空菜单**。
    // 空菜单比没有菜单更糟:它让人以为这里本该有东西、是坏了。没有回调就整条不挂。
    .modifier(
      TopicExcludeContextMenu(
        timeRangeLabel: topic.timeRangeLabel,
        onExcludeTopicRange: onExcludeTopicRange
      ))
  }

  /// 平铺画法:进行中的那一块标题与要点都用正文色;其余要点 ink-2,旧块标题也降到 ink-2
  /// (`live.html` 的 is-calm)。要点不再降到 ink-3:活文档是拿来读的。
  private var titleColor: Color {
    isFlat && topic.isInProgress ? Tokens.V1.Color.ink : tier.titleColor
  }

  private var bodyColor: Color {
    isFlat && topic.isInProgress ? Tokens.V1.Color.ink : Tokens.V1.Color.ink2
  }

  /// 文字条目(要点、修订、分歧)封顶 `reading-measure`;部件用整栏宽(ui-polish A-06)。
  private var content: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
      ForEach(topic.bullets) { bullet in
        BulletRow(
          bullet: bullet,
          fontSize: fontSize,
          textColor: bodyColor,
          isSourceOpen: openSourceBulletID == bullet.id,
          onToggleSource: {
            openSourceBulletID = openSourceBulletID == bullet.id ? nil : bullet.id
          },
          onSaveSourceAsNote: onSaveSourceAsNote,
          onJumpToTranscript: onJumpToTranscript,
          onExcludeBulletAnchor: onExcludeBulletAnchor
        )
        .frame(maxWidth: Tokens.V1.Size.readingMeasure, alignment: .leading)
      }

      ForEach(Array(topic.visualizations.enumerated()), id: \.offset) { _, visualization in
        visualization.makeView(onJumpToTranscript: onJumpToTranscript)
      }

      ForEach(topic.revisions) { revision in
        TopicRevisionView(revision: revision, onJumpToTranscript: onJumpToTranscript)
          .frame(maxWidth: Tokens.V1.Size.readingMeasure, alignment: .leading)
      }

      ForEach(topic.disagreements) { disagreement in
        DisagreementTraceView(
          disagreement: disagreement,
          onJumpToTranscript: onJumpToTranscript
        )
        .frame(maxWidth: Tokens.V1.Size.readingMeasure, alignment: .leading)
      }
    }
  }
}

extension Tokens.CardTier {
  /// 层级进标识:断言直接区分「末张 focus / 旧卡 calm / 留痕 standard」。
  fileprivate var accessibilityID: String {
    switch self {
    case .standard: return "dashboard.topic-card"
    case .focus: return "dashboard.topic-card.focus"
    case .calm: return "dashboard.topic-card.calm"
    }
  }
}

private struct BulletRow: View {
  let bullet: SummaryBullet
  let fontSize: CGFloat
  var textColor: Color = Tokens.V1.Color.ink2
  let isSourceOpen: Bool
  let onToggleSource: () -> Void
  let onSaveSourceAsNote: ((SummarySourceReference) -> Void)?
  let onJumpToTranscript: (TimeInterval) -> Void
  /// bullet 右键排除(08-14):回调 `sourceRef.transcriptAnchor`;无锚点的
  /// bullet 不出这个菜单项——锚不到时间轴的排除区间是瞎排。
  var onExcludeBulletAnchor: ((TimeInterval) -> Void)? = nil
  @State private var isRevisionExpanded = false

  var body: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
      HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
        Circle()
          .fill(Tokens.V1.Color.ink4)
          .frame(width: 4, height: 4)
          .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 3 }
        VStack(alignment: .leading, spacing: Tokens.V1.Space.s3xs) {
          HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
            // 类型在行首(ui-polish E-06)。
            ForEach(bullet.annotations.filter(\.kind.isMarkType)) { annotation in
              SummaryMarkerBadge(kind: annotation.kind, label: annotation.label)
            }
            WrappingBulletText(
              bullet: bullet,
              fontSize: fontSize,
              textColor: textColor,
              isSourceOpen: isSourceOpen,
              onToggleSource: onToggleSource,
              onSaveSourceAsNote: onSaveSourceAsNote,
              onJumpToTranscript: onJumpToTranscript
            )
          }
          // 提醒与状态在内容下一行;修订只写「✎ 已修正」,点开看原说法与时间(ui-polish A-10)。
          SummaryAnnotationMarksLine(
            annotations: bullet.annotations.filter { !$0.kind.isMarkType },
            onJumpToTranscript: onJumpToTranscript,
            revisionToggle: bullet.revision == nil ? nil : $isRevisionExpanded)
        }
      }

      if isRevisionExpanded, let revision = bullet.revision {
        RevisionTraceView(
          revision: revision,
          onJumpToTranscript: onJumpToTranscript
        )
        .padding(.leading, Tokens.V1.Space.sm)
      }
      if let disagreement = bullet.disagreement {
        DisagreementTraceView(
          disagreement: disagreement,
          onJumpToTranscript: onJumpToTranscript
        )
        .padding(.leading, Tokens.V1.Space.sm)
      }
    }
    .contextMenu {
      if let onExcludeBulletAnchor, let anchor = bullet.sourceRef?.transcriptAnchor {
        Button("这段是闲聊，排除") {
          onExcludeBulletAnchor(anchor)
        }
      }
    }
  }
}

/// 要点文本 + 句末「原话」(ui-polish B-23)。会议页有原话上下文时直接用「这场会」那颗
/// 「原话」和它的弹层(回听、在完整转写中打开);会中用溯源弹层,能「存为补充记录」。
private struct WrappingBulletText: View {
  let bullet: SummaryBullet
  let fontSize: CGFloat
  var textColor: Color = Tokens.V1.Color.ink2
  let isSourceOpen: Bool
  let onToggleSource: () -> Void
  let onSaveSourceAsNote: ((SummarySourceReference) -> Void)?
  let onJumpToTranscript: (TimeInterval) -> Void
  @Environment(\.liveSpeakerLabels) private var speakerLabels
  @Environment(\.liveReferenceNames) private var names
  @Environment(\.originalQuoteContext) private var quoteContext
  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
      RichText(bullet.text.renderingSpeakers(names))
        .font(.system(size: fontSize))
        .foregroundStyle(textColor)
        .fixedSize(horizontal: false, vertical: true)
      if let sourceRef = bullet.sourceRef {
        if quoteContext != nil {
          OriginalQuoteButton(anchor: TranscriptAnchor(seconds: sourceRef.transcriptAnchor))
            // 常显的句末入口,字样与「这场会」悬停时露出的那颗一致。
            .environment(\.originalQuoteInlineReveal, true)
            .fixedSize()
        } else {
          Button(action: onToggleSource) {
            Text("原话")
              .font(RecapReading.quoteFont)
              .foregroundStyle(Tokens.V1.Color.accent)
              .underline(isSourceOpen)
              .fixedSize()
          }
          .buttonStyle(.plain)
          .popover(isPresented: sourcePopoverBinding, arrowEdge: .trailing) {
            SourcePopoverView(
              reference: sourceRef,
              speakerLabels: speakerLabels,
              onSaveAsNote: onSaveSourceAsNote.map { saveSourceAsNote in
                {
                  saveSourceAsNote(sourceRef)
                  onToggleSource()
                }
              },
              onJumpToTranscript: {
                onJumpToTranscript(sourceRef.transcriptAnchor)
                onToggleSource()
              }
            )
          }
          .accessibilityLabel("原话，展开查看原文")
        }
      }
    }
  }

  private var sourcePopoverBinding: Binding<Bool> {
    Binding(get: { isSourceOpen }, set: { newValue in if !newValue { onToggleSource() } })
  }
}

extension SummaryAnnotationKind {
  /// 按「这场会」的标记规则分类(ui-polish E-06):★ 重点、分歧是类型,排在行首;
  /// 待核是提醒;已收敛、已修正、进行中是状态。后两类在内容下一行。
  var isMarkType: Bool { self == .highlight || self == .disagreement }
  fileprivate var isRemind: Bool { self == .toVerify }
}

/// 内容下一行:先提醒、再状态,各自跟着能点的时间;有修订时最后是「✎ 已修正」展开开关。
struct SummaryAnnotationMarksLine: View {
  let annotations: [SummaryAnnotation]
  let onJumpToTranscript: ((TimeInterval) -> Void)?
  var revisionToggle: Binding<Bool>? = nil

  var body: some View {
    let ordered = annotations.filter(\.kind.isRemind) + annotations.filter { !$0.kind.isRemind }
    if !ordered.isEmpty || revisionToggle != nil {
      RecapFlowLayout(spacing: Tokens.V1.Space.sm, lineSpacing: Tokens.V1.Space.s3xs) {
        ForEach(ordered) { annotation in
          HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.s2xs) {
            SummaryMarkerBadge(kind: annotation.kind, label: annotation.label)
            TranscriptAnchorButton(anchor: annotation.anchor, onJump: onJumpToTranscript)
          }
        }
        if let revisionToggle {
          RevisionToggle(isExpanded: revisionToggle)
        }
      }
    }
  }
}

/// 标注。2026-12-16 起和「这场会」同一套画法(ui-polish E-06):不画胶囊、不用紫和绿。
/// 类型(★ 重点、分歧)是行首中性小标签;提醒(待核)`type-meta` `color-warn`、不画底;
/// 状态(已收敛、已确认、已修正、进行中)`type-meta` `color-ink-3`。位置由调用方按类别放。
struct SummaryMarkerBadge: View {
  let kind: SummaryAnnotationKind
  var label: String?

  private var text: String {
    switch kind {
    case .highlight: return label ?? "★ 重点"
    case .disagreement: return label ?? "⚑ 分歧"
    case .convergence: return label ?? "✓ 已收敛"
    case .revision: return label ?? "✎ 已修正"
    case .inProgress: return label ?? "● 进行中"
    // 「[待核]」去括号(ui-polish A-17)。
    case .toVerify:
      return (label ?? "待核").trimmingCharacters(in: CharacterSet(charactersIn: "[]［］"))
    }
  }

  var body: some View {
    if kind.isMarkType {
      RecapTypeTag(label: text)
    } else {
      Text(text)
        .font(Tokens.V1.Text.meta.font)
        .foregroundStyle(kind.isRemind ? Tokens.V1.Color.warn : Tokens.V1.Color.ink3)
        .lineLimit(1)
        .fixedSize()
    }
  }
}

/// 「✎ 已修正 ▸」:状态,能展开看原说法。不带时间,时间只在展开的原说法里(ui-polish A-10)。
private struct RevisionToggle: View {
  @Binding var isExpanded: Bool

  var body: some View {
    RecapMarksRow(marks: [
      .toggle("✎ 已修正", isOn: $isExpanded, accessibilityLabel: "展开修订原说法")
    ])
    .fixedSize()
  }
}

struct RevisionDisclosureButton: View {
  let revision: SummaryRevisionTrace
  @Binding var isExpanded: Bool

  var body: some View {
    RevisionToggle(isExpanded: $isExpanded)
  }
}

/// 话题级修订:不挂在哪条要点上,同样先只写「✎ 已修正」,点开看原说法。
private struct TopicRevisionView: View {
  let revision: SummaryRevisionTrace
  let onJumpToTranscript: (TimeInterval) -> Void
  @State private var isExpanded = false

  var body: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
      RevisionToggle(isExpanded: $isExpanded)
      if isExpanded {
        RevisionTraceView(revision: revision, onJumpToTranscript: onJumpToTranscript)
      }
    }
  }
}

/// 展开的修订原说法:`type-meta` `color-ink-3`,左侧一道 `color-rule` 细竖线,不铺紫底
/// (ui-polish A-10、E-06)。时间写在这里:能跳就是一颗时间按钮,跳不了就是 ink-3 的字。
struct RevisionTraceView: View {
  @Environment(\.liveReferenceNames) private var names
  @Environment(\.meetingClockUsesHours) private var usesHours
  let revision: SummaryRevisionTrace
  let onJumpToTranscript: ((TimeInterval) -> Void)?

  var body: some View {
    let original = MeetingTranscriptSnapshot.renderSpeakerReferences(revision.originalText, names: names)
    let reason = revision.reason.flatMap { $0.isEmpty ? nil : $0 }
      .map { MeetingTranscriptSnapshot.renderSpeakerReferences($0, names: names) }
    let canJump = TranscriptAnchorButton.canRender(revision.revisedAt, onJump: onJumpToTranscript)
    let time = canJump ? nil : revision.revisedAt.map { MeetingClock.label($0, usesHours: usesHours) }
    HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
      RecapEvidenceLine(
        text: Text("原说法：") + Text(original).strikethrough() + Text(reason.map { "　\($0)" } ?? "")
          + Text(time.map { "　\($0)" } ?? "").font(Tokens.V1.Text.timecode.font))
      TranscriptAnchorButton(anchor: revision.revisedAt, onJump: onJumpToTranscript)
    }
  }
}

/// 分歧:与「这场会」的分歧框同一画法(未收敛 `color-disagreement-soft` 底,已收敛 `paper-2` 底),
/// 不再用旧的红绿两色(ui-polish E-06)。
struct DisagreementTraceView: View {
  @Environment(\.liveReferenceNames) private var names
  let disagreement: SummaryDisagreement
  let onJumpToTranscript: ((TimeInterval) -> Void)?
  @Environment(\.textScale) private var textScale

  var body: some View {
    let resolved = disagreement.status == .resolved
    VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
      SummaryMarkerBadge(kind: resolved ? .convergence : .disagreement)
      ForEach(disagreement.positions) { position in
        HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.s2xs) {
          (Text(MeetingTranscriptSnapshot.renderSpeakerReferences(position.speaker, names: names))
            .fontWeight(.semibold)
            + Text("　") + Text(MeetingTranscriptSnapshot.renderSpeakerReferences(position.text, names: names)))
            .foregroundStyle(Tokens.V1.Color.ink2)
            .fixedSize(horizontal: false, vertical: true)
          TranscriptAnchorButton(
            anchor: position.anchor,
            onJump: onJumpToTranscript
          )
        }
      }
      if let resolution = disagreement.resolution, !resolution.isEmpty {
        HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.s2xs) {
          Text("收敛：\(MeetingTranscriptSnapshot.renderSpeakerReferences(resolution, names: names))")
            .foregroundStyle(Tokens.V1.Color.ink)
            .fixedSize(horizontal: false, vertical: true)
          TranscriptAnchorButton(
            anchor: disagreement.resolvedAt,
            onJump: onJumpToTranscript
          )
        }
      }
    }
    .font(.system(size: textScale.size(Tokens.V1.Text.meta.size)))
    .padding(.horizontal, Tokens.V1.Space.sm)
    .padding(.vertical, Tokens.V1.Space.xs)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      resolved ? Tokens.V1.Color.paper2 : Tokens.V1.Color.disagreementSoft,
      in: RoundedRectangle(cornerRadius: Tokens.V1.Radius.md))
  }
}

private struct GeneratingTopicNode: View {
  var showsTopRule = false

  var body: some View {
    // 与话题块同一套内边距(上 8、左右 16、下 12),骨架三行落在纸面上。
    VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      HStack(spacing: Tokens.Spacing.xsm) {
        Circle()
          .strokeBorder(Tokens.Color.ink4, lineWidth: 2.5)
          .frame(width: 11, height: 11)
        Text("正在归纳新话题…")
          .font(.system(size: Tokens.FontSize.body, weight: .medium))
          .foregroundStyle(Tokens.Color.ink3)
      }
      SkeletonCard()
    }
    .padding(.top, Tokens.V1.Space.xs)
    .padding(.horizontal, Tokens.V1.Space.md)
    .padding(.bottom, Tokens.V1.Space.sm)
    .frame(maxWidth: .infinity, alignment: .leading)
    .overlay(alignment: .top) {
      if showsTopRule {
        Rectangle()
          .fill(Tokens.V1.Color.rule)
          .frame(height: Tokens.V1.Size.controlRuleWidth)
      }
    }
    .accessibilityLabel("正在归纳新话题")
  }
}

private struct JumpToLatestButton: View {
  let action: () -> Void
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var isHovering = false

  init(action: @escaping () -> Void) {
    self.action = action
  }

  var body: some View {
    Button(action: action) {
      HStack(spacing: Tokens.Spacing.xxs) {
        Image(systemName: "arrow.down")
        Text("回到最新")
      }
      .font(.system(size: Tokens.FontSize.ui, weight: .semibold))
      .foregroundStyle(Tokens.Color.acDeep)
      .padding(.horizontal, Tokens.Spacing.smd)
      .padding(.vertical, Tokens.Spacing.xxs)
      .background(.thinMaterial, in: Capsule())
      .overlay(
        Capsule().stroke(isHovering ? Tokens.Color.acDeep : Tokens.Color.acLine, lineWidth: 1)
      )
      .tokenShadow(Tokens.Shadow.sh2)
      .onHover { isHovering = $0 }
      .animation(reduceMotion ? nil : .easeOut(duration: Tokens.Motion.hover), value: isHovering)
    }
    .buttonStyle(.plain)
  }
}
