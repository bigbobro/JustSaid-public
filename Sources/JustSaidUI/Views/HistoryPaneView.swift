import JustSaidCore
import SwiftUI

private let liveStartID = "live-reading-start"

private extension View {
  /// 深色实时区铺满整栏，下面的节各自对齐同一条阅读线。仅图表可以占用额外的宽度。
  func liveReadingSection(_ columns: LiveColumns, allowsWideFigures: Bool = false) -> some View {
    frame(
      maxWidth: allowsWideFigures && columns.organizerIsAlone ? .infinity : Tokens.V1.Size.readingMeasure,
      alignment: .leading)
      .padding(.horizontal, columns.summaryInset)
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// 实时小结、跨话题进展和分段小结使用同一条阅读轴。原话有独立的滚动位置。
struct HistoryPaneView: View {
  let topics: [SummaryTopic]
  let engineStatus: SummaryEngineStatus
  let current: SummaryNowState
  let moments: [LiveSummaryMoment]
  let organizedThrough: TimeInterval?
  let isSessionLive: Bool
  let isPaused: Bool
  let isShown: Bool
  let meetingID: UUID?
  @Binding var scrollRequest: UUID?
  let onSaveSourceAsNote: (SummarySourceReference) -> Void
  let onJumpToTranscript: (TimeInterval) -> Void
  var onExcludeBullet: ((UUID) -> Void)? = nil
  var onExcludeTopic: ((SummaryTopic) -> Void)? = nil

  @Environment(\.textScale) private var textScale
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.meetingClockUsesHours) private var usesHours
  @Environment(\.liveColumns) private var columns
  @State private var figures = FigureReading()
  @State private var atTop = true
  @State private var openSourceBulletID: UUID?
  @State private var highlightedTopicID: UUID?
  @State private var reviewThrough: UUID?
  @State private var diagramTarget: LiveDiagramTarget?
  @State private var selectedMoment: UUID?
  @State private var readingPosition = ScrollPosition()
  @State private var beforeResize: CGFloat?
  @State private var selectionFrame: CGRect = .zero
  @State private var userScrolling = false
  // 手势和惯性滚动共用同一份布局。只延迟展示，数据源持续接收最新一轮。
  @State private var scrollingTopics: [SummaryTopic]?
  private var displayedTopics: [SummaryTopic] { scrollingTopics ?? topics }

  /// 只记用户自己展开（true）、收起（false）过的分段；没动过的跟着 `opensTopics` 走。换宽度、开合转写时不改写。
  @State private var folds: [UUID: Bool] = [:]
  @State private var readingOrder: [UUID] = []
  /// 眼前看得到的分段。开合转写会让没动过的分段一起展开或收起，靠它留在原来读的那一段。
  @State private var visibleTopics: [UUID] = []
  private struct Refold: Equatable {
    let id = UUID()
    let topic: UUID?
  }
  @State private var refolded: Refold?

  // 慢总结第一次到来前，引擎为章节导航保留一份实时小结。只有完全相同的占位段才合在一起。
  private var repeatsCurrent: Bool {
    guard organizedThrough == nil, displayedTopics.count == 1, let only = displayedTopics.first,
      only.title == current.context?.topicTitle, !current.lines.isEmpty,
      only.visualizations.isEmpty, only.disagreements.isEmpty, only.revisions.isEmpty,
      only.bullets.allSatisfy({ $0.sourceRef == nil && $0.annotations.isEmpty
        && $0.revision == nil && $0.disagreement == nil })
    else { return false }
    return only.bullets.map(\.text) == current.lines.map(\.text)
  }

  // 只持有定位信息。新一轮在原位更新，图已撤回或被另一张替代时不沿用旧内容。
  private var selectedChart: (topic: SummaryTopic, index: Int, block: SummaryBlock)? {
    guard let target = diagramTarget, let topic = topics.first(where: { $0.id == target.topic }) else { return nil }
    let charts = topic.currentBlocks.filter { $0.visualization != nil }
    guard let index = charts.firstIndex(where: { $0.id == target.chart }) else { return nil }
    return (topic, index, charts[index])
  }

  private func refreshFigures() {
    guard isSessionLive else { return }
    let current = displayedTopics.last(where: \.isInProgress)
    let blocks = ordered.flatMap { $0.currentBlocks.reversed() }
    figures.update(blocks, current: Set(current?.currentBlocks.map(\.id) ?? []), reading: !atTop)
  }

  private var showsReview: Bool { reviewThrough != nil && moments.count > 1 }

  // 在回看列表上方插入新一轮会把眼前正在读的那行推走。新轮次在再次进入回看时一起展示。
  private var history: ArraySlice<LiveSummaryMoment> {
    guard let reviewThrough, let index = moments.dropLast().firstIndex(where: { $0.id == reviewThrough })
    else { return moments.dropLast() }
    return moments[...index]
  }

  private func isExpanded(_ topic: UUID) -> Bool { folds[topic] ?? columns.opensTopics }

  /// 分段和实时小结各有自己的时间。只在分段与小结合并时补出段落起点。
  private var currentStart: TimeInterval? {
    topics.last(where: \.isInProgress)
      .flatMap { ExclusionUI.topicRangeSeconds($0.timeRangeLabel)?.lowerBound }
  }

  private func toggleReview() {
    closeDiagram()
    reviewThrough = showsReview ? nil : moments.dropLast().last?.id
    selectedMoment = nil
  }

  private func closeDiagram() {
    diagramTarget = nil
    openSourceBulletID = nil
  }

  // 回看时不把后来讨论的旧议题突然挪到眼前。回到顶部再按当前话题排序。
  private var ordered: [SummaryTopic] {
    let latest = displayedTopics.reversed()
    let ranked = latest.filter(\.isInProgress) + latest.filter { !$0.isInProgress }
    guard !atTop, !readingOrder.isEmpty else { return ranked }
    let byID = Dictionary(displayedTopics.map { ($0.id, $0) }, uniquingKeysWith: { _, b in b })
    let known = Set(readingOrder)
    return readingOrder.compactMap { byID[$0] } + ranked.filter { !known.contains($0.id) }
  }

  private func finishScrolling() {
    userScrolling = false
    scrollingTopics = nil
  }

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        readingColumn(proxy)
      }
      .scrollPosition($readingPosition)
      .onScrollPhaseChange { _, phase in
        guard isShown, phase.isScrolling, phase != .animating else {
          finishScrolling()
          return
        }
        userScrolling = true
        beforeResize = nil
        if isSessionLive, diagramTarget == nil, !showsReview, scrollingTopics == nil {
          scrollingTopics = topics
        }
      }
      .modifier(ScrollRecovery(active: userScrolling, finish: finishScrolling))
      .onChange(of: isShown) { _, shown in if !shown { finishScrolling() } }
      .onChange(of: meetingID) { _, _ in finishScrolling() }
      .onChange(of: isSessionLive) { _, _ in finishScrolling() }
      .onScrollGeometryChange(for: ScrollGeometry?.self) { [reviewing = showsReview] in
        reviewing ? $0 : nil
      } action: { old, new in
        guard let old, let new, !userScrolling, let selectedMoment else { return }
        guard old.containerSize.width == new.containerSize.width else {
          beforeResize = nil
          return
        }
        if old.containerSize.height < new.containerSize.height, let beforeResize {
          self.beforeResize = nil
          readingPosition.scrollTo(y: max(0, beforeResize))
          return
        }
        // 只有缩小前能完整读到的选中行需要让位。读者已滚走时，返回行出现也不能拉回旧选择。
        let shrank = old.containerSize.height > new.containerSize.height
        guard shrank || old.contentInsets.bottom < new.contentInsets.bottom,
          !selectionFrame.isEmpty, selectionFrame.minY >= old.contentOffset.y,
          selectionFrame.maxY <= old.contentOffset.y + old.containerSize.height
        else { return }
        if shrank, beforeResize == nil { beforeResize = old.contentOffset.y }
        proxy.scrollTo(selectedMoment)
      }
      .onScrollGeometryChange(for: Bool.self) { geometry in
        geometry.contentOffset.y <= Tokens.V1.Space.xl
      } action: { _, isNearStart in
        if !isNearStart, atTop { readingOrder = ordered.map(\.id) }
        atTop = isNearStart
      }
      .safeAreaInset(edge: .bottom, spacing: 0) {
        if !atTop {
          Button {
            if showsReview { toggleReview() } else { closeDiagram() }
            withAnimation(reduceMotion ? nil : .easeOut(duration: Tokens.V1.Motion.base)) {
              // 回看和整理切换时，旧列的标题会被移除。直接定位共同滚动区的顶部。
              readingPosition.scrollTo(edge: .top)
            }
          } label: {
            Label(showsReview || diagramTarget != nil ? "返回整理" : "回到实时小结", systemImage: "arrow.up")
              .font(Tokens.V1.Text.meta.font.weight(.medium))
              .foregroundStyle(Tokens.V1.Color.accent)
          }
          .buttonStyle(.v1Quiet.height(Tokens.V1.Size.controlSm))
          .frame(maxWidth: .infinity, minHeight: Tokens.V1.Size.control)
          .background(Tokens.V1.Color.paper)
          .runtimeAccessibilityIdentifier("cockpit.organizer.return")
        }
      }
      .task(id: selectedMoment) {
        beforeResize = nil
        guard let id = selectedMoment else { return }
        await Task.yield()
        guard !Task.isCancelled, selectedMoment == id else { return }
        // 只滚到可见，避免点最上面几条时把正在讨论的标题挤出视野。
        proxy.scrollTo(id)
      }
      .task(id: scrollRequest) {
        guard let request = scrollRequest else { return }
        reviewThrough = nil
        closeDiagram()
        if repeatsCurrent {
          proxy.scrollTo(liveStartID, anchor: .top)
          scrollRequest = nil
          return
        }
        folds[request] = true
        // 章节可以从回看页直接点。先把分段列表装回树里，再按稳定话题 ID 定位。
        await Task.yield()
        guard !Task.isCancelled, scrollRequest == request else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: Tokens.V1.Motion.base)) {
          proxy.scrollTo(request, anchor: .top)
        }
        highlightedTopicID = request
        scrollRequest = nil
      }
      .task(id: highlightedTopicID) {
        guard let id = highlightedTopicID else { return }
        try? await Task.sleep(for: .seconds(1.2))
        if !Task.isCancelled, highlightedTopicID == id { highlightedTopicID = nil }
      }
      .onScrollTargetVisibilityChange(idType: UUID.self, threshold: 0.01) { visibleTopics = $0 }
      .onChange(of: columns.opensTopics) { _, _ in
        guard !atTop, !showsReview, scrollRequest == nil else { return }
        refolded = Refold(topic: ordered.first { visibleTopics.contains($0.id) }?.id)
      }
      .task(id: refolded) {
        guard let refold = refolded else { return }
        // 分段一起展开或收起后，懒加载的列表还按旧高度排，停在原处会是一片空白。
        // 先回到顶部让它重新量，再回到刚才读的那一段。
        proxy.scrollTo(liveStartID, anchor: .top)
        try? await Task.sleep(for: .milliseconds(50))
        if !Task.isCancelled, !userScrolling, scrollRequest == nil, let topic = refold.topic {
          proxy.scrollTo(topic, anchor: .top)
        }
        if refolded == refold { refolded = nil }
      }
      .onChange(of: moments.isEmpty) { _, empty in
        if empty { reviewThrough = nil; selectedMoment = nil }
      }
      .onChange(of: displayedTopics, initial: true) { _, _ in refreshFigures() }
      .onChange(of: atTop) { _, top in if top { refreshFigures() } }
      .onChange(of: selectedChart?.topic.id) { _, id in
        if id == nil { closeDiagram() }
      }
      .onChange(of: topics.isEmpty) { _, empty in
        if empty {
          finishScrolling()
          folds.removeAll()
          readingOrder.removeAll()
          openSourceBulletID = nil
        }
      }
    }
    .surfaceBackground(Tokens.V1.Color.paper)
  }

  private struct ReviewFrame: Equatable {
    let rect: CGRect
    let scale: TextScale
  }

  private var currentSummary: some View {
    NowPaneView(
      state: current, isSessionLive: isSessionLive, isPaused: isPaused,
      onJumpToTranscript: onJumpToTranscript, isReviewing: showsReview,
      onToggleReview: moments.count > 1 ? { toggleReview() } : nil,
      onReturnFromChart: diagramTarget != nil ? { closeDiagram() } : nil,
      currentSource: moments.last?.transcriptAnchor,
      since: repeatsCurrent ? currentStart : nil,
      initialStatus: repeatsCurrent || topics.isEmpty || diagramTarget != nil ? engineStatus : nil
    )
    .onGeometryChange(for: ReviewFrame?.self) { [reviewing = showsReview, textScale] geometry in
      reviewing ? ReviewFrame(rect: geometry.frame(in: .scrollView), scale: textScale) : nil
    } action: { previous, current in
      // 小结下沿就是回看列表的起点。只补偿更新造成的位移，尊重系统滚动和用户正在拖动的位置。
      guard let previous, let current, !userScrolling else { return }
      let old = previous.rect
      let new = current.rect
      guard old.width == new.width, old.height != new.height else { return }
      // 换字号后，若维持原位置会裁掉标题操作，优先保留可读的列首。
      if previous.scale != current.scale, new.height - old.maxY > Tokens.V1.Space.xs { return }
      if let beforeResize { self.beforeResize = beforeResize + new.height - old.height }
      guard old.maxY != new.maxY else { return }
      readingPosition.scrollTo(y: max(0, new.height - old.maxY))
    }
    .onChange(of: textScale) { beforeResize = nil }
    .anchorPreference(key: LaunchAnchors.self, value: .bounds) { [.summary: $0] }
    .runtimeAccessibilityIdentifier("dashboard.current")
    .runtimeAccessibilityIdentifier("cockpit.now-stage")
    .id(liveStartID)
  }

  private func readingColumn(_ proxy: ScrollViewProxy) -> some View {
    Group {
      if showsReview {
        reviewColumn
      } else {
        discussionColumn(proxy)
          .environment(\.liveFigure, isSessionLive)
          .environment(\.figureReading, isSessionLive ? $figures : nil)
          .preserveReading(position: $readingPosition, enabled: isSessionLive && !atTop
            && !userScrolling && refolded == nil && scrollRequest == nil && diagramTarget == nil)
      }
    }
    .padding(.bottom, Tokens.V1.Space.lg)
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  // 保持当前小结参与布局。滚远后若只估算它的高度，长文更新后第一次向上滚会停在半句。
  private var reviewColumn: some View {
    VStack(alignment: .leading, spacing: 0) {
      currentSummary
      LazyVStack(alignment: .leading, spacing: 0) {
        LiveMomentList(
          previous: history, selection: $selectedMoment,
          onJump: onJumpToTranscript, onSelectionFrame: { selectionFrame = $0 })
      }
      .liveReadingSection(columns)
    }
    .coordinateSpace(name: LiveMomentList.readingSpace)
  }

  private func discussionColumn(_ proxy: ScrollViewProxy) -> some View {
    LazyVStack(alignment: .leading, spacing: 0) {
      currentSummary
        .padding(.bottom, columns.currentInset)

      if let target = diagramTarget, let selected = selectedChart {
        SummaryBlocksView(blocks: [selected.block], fontSize: textScale.size(Tokens.V1.Text.body.size),
          openSourceID: $openSourceBulletID, onSaveSourceAsNote: onSaveSourceAsNote,
          onJumpToTranscript: onJumpToTranscript)
          .environment(\.figureReading, nil)
          .environment(\.figureTopic, selected.topic.title)
          .liveReadingSection(columns, allowsWideFigures: true)
          .runtimeAccessibilityIdentifier("cockpit.diagram.selected")
          .id(target)
        topicBlock(selected.topic, shownChart: selected.index)
      } else if !displayedTopics.isEmpty, !repeatsCurrent {
        if organizedThrough != nil {
          MeetingProgressView(
            topics: ordered, figureOrder: figures.order, onJump: onJumpToTranscript,
            showTopic: { scrollRequest = $0 },
            showDiagram: { target in
              openSourceBulletID = nil
              diagramTarget = target
              proxy.scrollTo(liveStartID, anchor: .top)
            })
            .liveReadingSection(columns)
        }
        if case .generatingNewTopic = engineStatus {
          GeneratingTopicNode()
            .liveReadingSection(columns)
        }
        sectionHeading
          .liveReadingSection(columns)
        timeline
      }
    }
    .scrollTargetLayout()
  }

  private var showsSectionStatus: Bool {
    // 已整理到的时间在实时小结里显示。尚无整理进度时仍保留引擎状态。
    if case .idle = engineStatus { return organizedThrough == nil }
    return true
  }

  private var sectionHeading: some View {
    let titlesOnly = displayedTopics.allSatisfy { !isExpanded($0.id) }
    return HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.sm) {
      Text("分段小结")
        .readingText(Tokens.V1.Text.title, size: textScale.size(Tokens.V1.Text.title.size))
        .foregroundStyle(Tokens.V1.Color.readInk)
        .fixedSize()
      if showsSectionStatus { EngineStatusChip(status: engineStatus) }
      Spacer(minLength: 0)
      LiveFoldButton(title: titlesOnly ? "展开全部" : "只看标题", isExpanded: !titlesOnly) {
        for topic in displayedTopics { folds[topic.id] = titlesOnly }
        openSourceBulletID = nil
      }
      .runtimeAccessibilityIdentifier("cockpit.topics.collapse")
    }
    .padding(.bottom, Tokens.V1.Space.xs)
    .runtimeAccessibilityIdentifier("dashboard.organizer.header")
  }

  private var timeline: some View {
    ForEach(Array(ordered.enumerated()), id: \.element.id) { index, topic in
      topicBlock(topic, isFirst: index == 0)
        .id(topic.id)
        .transition(reduceMotion ? .identity : .topicCardEntrance)
    }
  }

  private func topicBlock(_ topic: SummaryTopic, isFirst: Bool = true, shownChart: Int? = nil) -> some View {
    SummaryTopicCardView(
      topic: topic,
      isHighlighted: highlightedTopicID == topic.id,
      fontSize: textScale.size(Tokens.V1.Text.body.size),
      timeRangeUsesHours: usesHours,
      tier: isFirst ? .focus : .calm,
      openSourceBulletID: $openSourceBulletID,
      onSaveSourceAsNote: onSaveSourceAsNote,
      onJumpToTranscript: onJumpToTranscript,
      onExcludeBullet: onExcludeBullet,
      onExcludeTopic: onExcludeTopic,
      isCollapsed: shownChart == nil && !isExpanded(topic.id),
      shownChart: shownChart,
      onToggle: shownChart != nil ? nil : {
        folds[topic.id] = !isExpanded(topic.id)
        openSourceBulletID = nil
      }
    )
    .liveReadingSection(columns, allowsWideFigures: true)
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
      .offset(y: (1 - progress) * Tokens.V1.Space.s2xs)
  }
}

/// 整理区表头那颗状态 chip。它说的是**整理区自己**跟进到哪儿——
/// 文案与配色都由 `SummaryEngineStatus.organizerStatusText` 单一来源给出，
/// 健康态与降级态因此不会再渲染成同一句「已跟进到 X」（08-10：慢通道明明在正常出话题，
/// 这里与上方横幅一起把它说成了不可用）。
struct EngineStatusChip: View {
  let status: SummaryEngineStatus
  var onCurrent = false
  private var quiet: Color { onCurrent ? Tokens.V1.Color.nowQuiet : Tokens.V1.Color.quietInk }
  private var warning: Color { onCurrent ? Tokens.V1.Color.wingWarning : Tokens.V1.Color.warn }
  var body: some View {
    Group {
      if let text = status.organizerStatusText {
        Text(text)
          .foregroundStyle(status.isDegraded ? warning : quiet)
          .runtimeAccessibilityIdentifier(status.engineChipIdentifier)
      } else {
        HStack(spacing: Tokens.V1.Space.s2xs) {
          BreathingDots(color: onCurrent ? Tokens.V1.Color.nowLink : Tokens.V1.Color.accent)
          Text("AI 分析中")
        }
        .foregroundStyle(quiet)
        .runtimeAccessibilityIdentifier("dashboard.engine-chip.analyzing")
      }
    }
    .font(Tokens.V1.Text.meta.font)
    .accessibilityElement(children: .combine)
  }
}

/// 话题块整体排除(08-14):没有来源、时间范围也解析不出时置灰而不是藏掉——
/// 藏起来用户会以为这个功能不存在。没有回调则整条菜单不存在(不是空菜单)。
private struct TopicExcludeContextMenu: ViewModifier {
  let topic: SummaryTopic
  let onExcludeTopic: ((SummaryTopic) -> Void)?

  func body(content: Content) -> some View {
    if let onExcludeTopic {
      content.contextMenu {
        Button("这个话题是闲聊，整块排除") { onExcludeTopic(topic) }
          .disabled(ExcludedTopic(topic, others: [], segments: []) == nil)
      }
    } else {
      content
    }
  }
}

struct SummaryTopicCardView: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.figureReading) private var reading
  @Environment(\.liveReferenceNames) private var names
  private var displayTitle: String {
    titleOverride ?? MeetingTranscriptSnapshot.renderSpeakerReferences(topic.title, names: names)
  }
  let topic: SummaryTopic
  var titleOverride: String? = nil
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
  var onExcludeBullet: ((UUID) -> Void)? = nil
  var onExcludeTopic: ((SummaryTopic) -> Void)? = nil
  var isCollapsed = false
  var shownChart: Int? = nil
  var onToggle: (() -> Void)? = nil

  /// 会中分段可以折叠，会后留痕保持完整阅读。
  private var isFlat: Bool { tier != .standard }

  var body: some View {
    Group {
      if isFlat { flatBlock } else { plainBlock }
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("话题：\(displayTitle)，\(displayedTimeRange)")
    .runtimeAccessibilityIdentifier(tier.accessibilityID)
  }

  private var flatBlock: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      titleRow
        // 从章节跳过来的那一段，标题行亮一下。
        .background(
          isHighlighted ? Tokens.V1.Color.rowHover : .clear,
          in: RoundedRectangle(cornerRadius: Tokens.V1.Radius.sm))
      if !isCollapsed {
        content.transition(V1Disclosure.transition)
      }
    }
    .padding(.vertical, Tokens.V1.Space.sm)
    .frame(maxWidth: .infinity, alignment: .leading)
    .overlay(alignment: .bottomLeading) {
      Rectangle().fill(Tokens.V1.Color.rule)
        .frame(height: Tokens.V1.Size.controlRuleWidth)
        .frame(maxWidth: Tokens.V1.Size.readingMeasure)
    }
  }

  /// 标题行只写起点，下一段的起点就是它的终点；读屏仍念整段。
  private var displayedStart: String {
    ExclusionUI.topicRangeSeconds(topic.timeRangeLabel)
      .map { MeetingClock.label(seconds: $0.lowerBound, usesHours: timeRangeUsesHours) }
      ?? displayedTimeRange
  }

  /// 会议页会中记录:不画卡、不画左侧竖条,标题与要点直接落在阅读列里(ui-polish B-22)。
  /// 标题行是题名、起止时间，没收尾的才写状态；★ 和分歧在题名前，提醒和状态在下一行。
  private var plainBlock: some View {
    let annotations = topic.annotations.filter { $0.kind != .inProgress }
    return VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.sm) {
        ForEach(annotations.filter(\.kind.isMarkType)) { annotation in
          SummaryMarkerBadge(kind: annotation.kind, label: annotation.label)
        }
        Text(displayTitle)
          .readingText(
            Tokens.V1.Text.title,
            size: fontSize * Tokens.V1.Text.title.size / Tokens.V1.Text.body.size)
          .foregroundStyle(Tokens.V1.Color.ink)
          .fixedSize(horizontal: false, vertical: true)
        Text(displayedTimeRange)
          .font(Tokens.V1.Text.timecode.font)
          .foregroundStyle(Tokens.V1.Color.ink3)
          .fixedSize()
        statusGlyph
      }
      .frame(maxWidth: Tokens.V1.Size.readingMeasure, alignment: .leading)
      SummaryAnnotationMarksLine(
        annotations: annotations.filter { !$0.kind.isMarkType },
        onJumpToTranscript: onJumpToTranscript)
      content
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private var displayedTimeRange: String {
    TopicTimeRangeDisplay.label(topic.timeRangeLabel, usesHours: timeRangeUsesHours)
  }

  /// 会已经开完，整理好的不说；没收尾的才写出来。
  @ViewBuilder
  private var statusGlyph: some View {
    if topic.isInProgress {
      Text("进行中")
        .font(Tokens.V1.Text.meta.font)
        .foregroundStyle(Tokens.V1.Color.ink3)
        .fixedSize()
    }
  }

  /// 类型(★ 重点、分歧)排在标题前;提醒与状态在标题下一行(ui-polish E-06)。
  /// 进行中由状态字形表达,不再重复。
  private var titleRow: some View {
    let annotations = topic.annotations.filter { $0.kind != .inProgress }
    return VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
      if let onToggle {
        Button {
          V1Disclosure.change(expanding: isCollapsed, reduceMotion: reduceMotion, onToggle)
        } label: {
          flatHeading(annotations)
            .hoverRowBackground(cornerRadius: Tokens.V1.Radius.sm)
        }
        .buttonStyle(.plain)
        // 按钮连同箭头一起伸进页边距，保留箭头的命中范围。
        .padding(.leading, -Tokens.V1.Space.md)
        .help(isCollapsed ? "展开这段小结" : "收起这段小结")
        .accessibilityLabel("\(displayTitle)，\(displayedTimeRange)，\(topic.isInProgress ? "进行中" : "已整理")")
        .accessibilityValue(isCollapsed ? "已收起" : "已展开")
        .runtimeAccessibilityIdentifier("cockpit.topic.toggle.\(topic.id)")
      } else {
        // 单独看一张图时，所属分段一直展开，不给折叠。
        flatHeading(annotations)
      }
      SummaryAnnotationMarksLine(
        annotations: annotations.filter { !$0.kind.isMarkType },
        onJumpToTranscript: onJumpToTranscript)
    }
    .frame(maxWidth: Tokens.V1.Size.readingMeasure, alignment: .leading)
    // 没有回调就整条菜单不挂：空的右键菜单让人以为这里本该有东西、是坏了。
    .modifier(
      TopicExcludeContextMenu(
        topic: topic,
        onExcludeTopic: onExcludeTopic
      ))
  }

  private func flatHeading(_ annotations: [SummaryAnnotation]) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 0) {
      if onToggle != nil {
        V1Disclosure.chevron(isExpanded: !isCollapsed)
          .foregroundStyle(Tokens.V1.Color.quietInk)
          .frame(width: Tokens.V1.Space.md)
      }
      HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
        topicHeading(annotations)
        if topic.isInProgress { RecapTypeTag(label: "当前") }
      }
      Spacer(minLength: Tokens.V1.Space.xs)
      Text(displayedStart)
        .font(Tokens.V1.Text.timecode.font)
        .foregroundStyle(Tokens.V1.Color.quietInk)
        .fixedSize()
    }
    .contentShape(Rectangle())
  }

  @ViewBuilder
  private func topicHeading(_ annotations: [SummaryAnnotation]) -> some View {
    ForEach(annotations.filter(\.kind.isMarkType)) { annotation in
      SummaryMarkerBadge(kind: annotation.kind, label: annotation.label)
    }
    Text(displayTitle)
      .readingText(
        Tokens.V1.Text.heading, size: fontSize * Tokens.V1.Text.heading.size / Tokens.V1.Text.body.size)
      .foregroundStyle(Tokens.V1.Color.readInk)
      .fixedSize(horizontal: false, vertical: true)
  }


  private var bodyColor: Color { isFlat ? Tokens.V1.Color.readInk : Tokens.V1.Color.content }

  /// 文字限宽，图形可以用整栏。
  @ViewBuilder private var content: some View {
    if let blocks = topic.blocks {
      VStack(alignment: .leading, spacing: Tokens.V1.Space.sm) {
        SummaryBlocksView(
          blocks: blocks, fontSize: fontSize, textColor: bodyColor,
          textMeasure: Tokens.V1.Size.readingMeasure,
          openSourceID: $openSourceBulletID, hiddenChart: shownChart,
          onSaveSourceAsNote: onSaveSourceAsNote, onJumpToTranscript: onJumpToTranscript,
          onExcludeBullet: onExcludeBullet)
        .environment(\.figureTopic, displayTitle)
        topicTraces
      }
    } else {
      legacyContent
    }
  }

  @ViewBuilder private var topicTraces: some View {
    ForEach(topic.revisions) { revision in
      TopicRevisionView(revision: revision, onJumpToTranscript: onJumpToTranscript)
        .frame(maxWidth: Tokens.V1.Size.readingMeasure, alignment: .leading)
    }
    ForEach(topic.disagreements) { disagreement in
      DisagreementTraceView(disagreement: disagreement, onJumpToTranscript: onJumpToTranscript)
        .frame(maxWidth: Tokens.V1.Size.readingMeasure, alignment: .leading)
    }
  }

  private var legacyContent: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.sm) {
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
          onExcludeBullet: onExcludeBullet
        )
        .frame(maxWidth: Tokens.V1.Size.readingMeasure, alignment: .leading)
        .readingRow(bullet.id, enabled: reading != nil)
      }

      let charts = topic.currentBlocks.filter { $0.visualization != nil }
      ForEach(Array(charts.enumerated()), id: \.element.id) { index, block in
        if index != shownChart, let visualization = block.visualization {
          visualization.makeView(onJumpToTranscript: onJumpToTranscript)
            .environment(\.figureTopic, displayTitle)
            .liveChart(block.id, reading: reading)
        }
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

struct BulletRow: View {
  let bullet: SummaryBullet
  /// 行首的额外类型标签，例如原生块的「推断」。
  var typeTag: String? = nil
  let fontSize: CGFloat
  var textColor: Color = Tokens.V1.Color.ink2
  let isSourceOpen: Bool
  let onToggleSource: () -> Void
  let onSaveSourceAsNote: ((SummarySourceReference) -> Void)?
  let onJumpToTranscript: (TimeInterval) -> Void
  /// bullet 右键排除(08-14):回调这一条的 id;没有来源的 bullet 不出这个菜单项——不知道该排除哪几句。
  var onExcludeBullet: ((UUID) -> Void)? = nil
  @State private var isRevisionExpanded = false

  var body: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
      VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
        HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
          // 类型在行首(ui-polish E-06)。
          if let typeTag { RecapTypeTag(label: typeTag) }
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
      if let onExcludeBullet, bullet.sourceRef != nil {
        Button("这段是闲聊，排除") { onExcludeBullet(bullet.id) }
      }
    }
  }
}

/// 要点文本 + 句末这一句的时码,点开看原话。会议页有原话上下文时用「这场会」那颗按钮和它的弹层(回听、在完整转写中打开);会中用溯源弹层,能「存为补充记录」。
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
  @Environment(\.meetingClockUsesHours) private var usesHours
  var body: some View {
    let content = bullet.text.renderingSpeakers(names)
    Group {
      if let sourceRef = bullet.sourceRef {
        let time = MeetingClock.label(seconds: sourceRef.transcriptAnchor, usesHours: usesHours)
        SentenceWithTail(text: Text(content.attributedString()), time: time) { text in
          sentence(text).accessibilityLabel(content.plainText)
        } tail: {
          if quoteContext != nil {
            OriginalQuoteButton(
              anchor: TranscriptAnchor(seconds: sourceRef.transcriptAnchor),
              title: time)
              .environment(\.originalQuoteInlineReveal, true)
              .fixedSize()
          } else {
            Button(action: onToggleSource) {
              Text(time)
                .font(Tokens.V1.Text.timecode.font.weight(isSourceOpen ? .semibold : .regular))
                .foregroundStyle(Tokens.V1.Color.accent)
                .underline()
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
                },
                onJumpToLine: sourceRef.lines.count > 1 ? { time in
                  onJumpToTranscript(time)
                  onToggleSource()
                } : nil
              )
            }
            .help("展开查看原话，或保存为补充记录")
            .accessibilityLabel("原话，展开查看原文")
            .runtimeAccessibilityIdentifier("cockpit.bullet.source.\(bullet.id)")
          }
        }
      } else {
        sentence(Text(content.attributedString()))
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func sentence(_ text: Text) -> some View {
    text
      .readingText(size: fontSize)
      .foregroundStyle(textColor)
      .fixedSize(horizontal: false, vertical: true)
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
      V1FlowLayout(spacing: Tokens.V1.Space.sm, lineSpacing: Tokens.V1.Space.s2xs) {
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
  @Environment(\.liveReferenceNames) private var names
  let kind: SummaryAnnotationKind
  var label: String?

  private var text: String {
    let label = label.map { MeetingTranscriptSnapshot.renderSpeakerReferences($0, names: names) }
    switch kind {
    case .highlight: return label ?? "★ 重点"
    case .disagreement: return label ?? "⚑ 分歧"
    case .convergence: return label ?? "✓ 已说定"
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
    SentenceWithAnchor(
      text: Text("原说法：") + Text(original).strikethrough() + Text(reason.map { "　\($0)" } ?? "")
        + Text(time.map { "　\($0)" } ?? "").font(Tokens.V1.Text.timecode.font),
      spoken: "原说法：\(original)" + (reason.map { "　\($0)" } ?? ""),
      anchor: revision.revisedAt, onJump: onJumpToTranscript
    ) { RecapEvidenceLine(text: $0) }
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
      SummaryMarkerBadge(kind: resolved ? .convergence : .disagreement, label: resolved ? "✓ 分歧已解决" : nil)
      ForEach(disagreement.positions) { position in
        let speaker = MeetingTranscriptSnapshot.renderSpeakerReferences(position.speaker, names: names)
        let said = MeetingTranscriptSnapshot.renderSpeakerReferences(position.text, names: names)
        SentenceWithAnchor(
          text: Text(speaker).fontWeight(.semibold) + Text("　") + Text(said),
          spoken: "\(speaker)　\(said)", anchor: position.anchor, onJump: onJumpToTranscript
        ) {
          $0.foregroundStyle(Tokens.V1.Color.ink2).fixedSize(horizontal: false, vertical: true)
        }
      }
      if let resolution = disagreement.resolution, !resolution.isEmpty {
        let line = "收敛：\(MeetingTranscriptSnapshot.renderSpeakerReferences(resolution, names: names))"
        SentenceWithAnchor(
          text: Text(line), spoken: line, anchor: disagreement.resolvedAt, onJump: onJumpToTranscript
        ) {
          $0.foregroundStyle(Tokens.V1.Color.ink).fixedSize(horizontal: false, vertical: true)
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
  var body: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      Text("正在归纳新话题…")
        .font(Tokens.V1.Text.label.font)
        .foregroundStyle(Tokens.V1.Color.ink3)
      SkeletonCard()
    }
    .padding(.bottom, Tokens.V1.Space.lg)
    .frame(maxWidth: Tokens.V1.Size.readingMeasure, alignment: .leading)
    .accessibilityLabel("正在归纳新话题")
  }
}

/// 滚动的结束通知可能随窗口隐藏而丢失。只在滚动中跟踪位置，避免每帧刷新分段正文。
private struct ScrollRecovery: ViewModifier {
  let active: Bool
  let finish: () -> Void
  @State private var offset: CGFloat = 0
  @State private var windowID: ObjectIdentifier?

  func body(content: Content) -> some View {
    content
      .background(WindowAccessor { window in windowID = window.map(ObjectIdentifier.init) })
      .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { _, y in
        if active { offset = y }
      }
      .task(id: active ? offset : nil) {
        guard active else { return }
        do { try await Task.sleep(for: .seconds(1)) } catch { return }
        finish()
      }
      .onReceive(NotificationCenter.default.publisher(for: NSWindow.didMiniaturizeNotification)) { event in
        if active, let window = event.object as? NSWindow, ObjectIdentifier(window) == windowID { finish() }
      }
      .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { event in
        if active, let window = event.object as? NSWindow, ObjectIdentifier(window) == windowID,
          !window.occlusionState.contains(.visible) { finish() }
      }
      .onReceive(NotificationCenter.default.publisher(for: NSApplication.didHideNotification)) { _ in
        if active { finish() }
      }
      .onDisappear(perform: finish)
  }
}
