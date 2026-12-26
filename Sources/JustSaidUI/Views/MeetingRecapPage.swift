import JustSaidCore
import SwiftUI

/// 同页阅读的一份输入：结构、显示文字与章节视图来自同一版中文纪要。
struct MeetingRecapReading {
  let recap: MeetingRecap
  let display: MeetingMinutesDocument
  let chapterMarkdown: String?
  /// minutes.md 标题下 App 写的引言行（睡眠暂停的注意行等），原样画在概要上面。
  var preambleLines: [String] = []
  /// 按显示名结算后的文档重建的同一版投影，给「原话」用（只建一次）。
  var quoteRecap: MeetingRecap? = nil
  var references: [String: String] = [:]
}

/// 「这场会」最新中文版的同页阅读（meeting-recap 票 02）。
///
/// 结构来自 `MeetingRecap`（按原始文档建，下标与 UUID 只在这一版里有效）；
/// 文字取自同一版按显示名结算后的 `display`，两者条目顺序一致，所以下标可以直接对读。
/// 给最新中文版和带结构的中文历史版本用，后者行动只读；没有结构的由宿主改画所选正文。
struct MeetingRecapPage: View {
  let recap: MeetingRecap
  let display: MeetingMinutesDocument
  /// minutes.md 里管线追加的「章节视图」。和 sidecar 不是同一版时宿主传 nil。
  let chapterMarkdown: String?
  var preambleLines: [String] = []
  /// 录音时长（已扣睡眠暂停），只用来决定给不给目录。
  let durationSeconds: TimeInterval?
  let onJumpToTranscript: (TimeInterval) -> Void
  var scrollOffset: Binding<CGFloat>? = nil
  /// 展开的撤回证据与修订痕。宿主按场、语言与版本记住，去转写再回来先恢复展开再定位。
  var expanded: Binding<Set<String>> = .constant([])
  var quoteSource: MeetingRecap? = nil
  var actionInput: RecapActionInput?
  var todos: TodoPageModel?
  var actionOutputs: AnyView?
  /// 本场的提示：在正文顶部，和正文同一左缘，随正文滚。
  var notice: AnyView? = nil
  /// 读到哪一节、要跳到哪一节，和外框的目录共用。
  var focus = MeetingContentsFocus()
  /// 目录画在旁边时页内回程放在目录标题下；没有时浮在正文右上。
  var hasContentsColumn = false
  var actionFocus = RecapActionFocus()
  /// 行动清单在右栏里：正文不再排一份，要看清单都去右栏，正文不动。
  var listBeside = false
  /// 右栏被补全表单占着，这时去不了清单。
  var hasOpenForm = false

  @Environment(\.textScale) private var textScale
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.meetingHeaderScroll) private var header
  @State private var collapsedCharts: Set<Int> = []
  @State private var focused: RecapSectionID = .overview
  @State private var tracker = RecapSectionTracker()
  @State private var position = ScrollPosition()
  /// 从概要跳到某一题后的临时回程：回到跳之前的阅读位置。
  @State private var returnPoint: RecapReturnPoint?
  @State private var returnTask: Task<Void, Never>?
  /// 回到这一页时要恢复的位置：等内容排好、能滚到那里再滚，不在出现那一刻就被夹回顶部。
  @State private var pendingRestore: CGFloat?

  nonisolated static let coordinateSpace = "meeting-recap-scroll"
  /// 吸顶条高，见设计系统 README「当前在读哪一题」。
  private static let pinnedHeight = Tokens.V1.Size.control + Tokens.V1.Space.xs
  @Environment(\.liveReferenceNames) private var referenceNames
  /// 吸顶的议题：它的标题已滚出视口顶边时，在顶上照画一份。
  @State private var pinned: RecapSectionID?

  var body: some View {
    ScrollView {
      MeetingHeaderScrollContent {
        VStack(alignment: .leading, spacing: .zero) {
          if let notice {
            notice.leadingReadingColumn().runtimeAccessibilityIdentifier("meeting.recap.notice")
          }
          VStack(alignment: .leading, spacing: .zero) {
            overviewSection
            ForEach(visibleTopics) { topic in
              section(.topic(topic.id), title: title(for: .topic(topic.id))) {
                itemLanes(
                  topic.items, charts: topic.chartIndices, withdrawn: topic.withdrawn, showsResults: true,
                  place: RecapSectionID.topic(topic.id).probeKey)
                if let actionInput {
                  RecapTopicActions(
                    input: actionInput, topicID: topic.id, todos: todos, onJump: onJumpToTranscript,
                    onOpen: openAction)
                }
              }
            }
            if hasOtherSection {
              section(.other, title: "其他") {
                itemLanes(recap.unassigned, charts: recap.unassignedCharts, withdrawn: unassignedWithdrawn, showsResults: true, place: "other")
                if let actionInput {
                  RecapOtherActions(
                    input: actionInput, todos: todos, onJump: onJumpToTranscript, onOpen: openAction)
                }
              }
            }
            if let actionInput, hasActionList, !listBeside {
              section(.actions, title: nil) { actionList(actionInput) }
            }
            if hasSkeleton {
              section(.skeleton, title: title(for: .skeleton)) {
                VStack(alignment: .leading, spacing: Tokens.V1.Space.sm) {
                  ForEach(Array(skeletonBlocks.enumerated()), id: \.offset) { _, block in
                    block.makeView(onJumpToTranscript: onJumpToTranscript)
                      .runtimeAccessibilityIdentifier("meeting.recap.skeleton.block")
                      // 图里没有「原话」，右端跟上面各节的分隔线齐。
                      .padding(.trailing, recapQuoteGutter)
                  }
                  // 画不出图时的要点（原一页纸「图表」的兜底），照旧保留。
                  if skeletonBlocks.isEmpty {
                    ForEach(Array(skeletonFallback.enumerated()), id: \.offset) { index, point in
                      RecapLine(
                        text: bodyText(point.text, color: Tokens.V1.Color.ink2),
                        quote: AnyView(OriginalQuoteButton(sources: OriginalQuote.sources(for: point))),
                        marks: evidenceMarks(
                          point, key: "skeleton.\(index)", sources: OriginalQuote.sources(for: point)),
                        isToVerify: point.evidence == .toVerify
                      ) {
                        revisionDetail(point, key: "skeleton.\(index)")
                      }
                    }
                    .runtimeAccessibilityIdentifier("meeting.recap.skeleton-fallback")
                  }
                }
              }
            }
            if let chapterLines {
              section(.chapters, title: "章节视图") {
                VStack(alignment: .leading, spacing: .zero) {
                  ForEach(Array(chapterLines.enumerated()), id: \.offset) { _, line in
                    MarkdownLineView(line: line, fontSize: textScale.size(Tokens.V1.Text.body.size))
                  }
                }
                .bodyColumnIndent(textScale)
              }
            }
          }
          .scrollTargetLayout()
          .recapColumn()
        }
        .padding(.bottom, Tokens.V1.Space.s2xl)
      }
    }
    .coordinateSpace(.named(Self.coordinateSpace))
    .overlay(alignment: .top) {
      if let pinned {
        RecapSectionHeader(
          title: title(for: pinned), number: topicNumber(for: pinned), phase: .current, lineLimit: 1
        )
        .frame(height: Self.pinnedHeight)
        .recapColumn()
        .background(Tokens.V1.Color.paper)
        .overlay(alignment: .bottom) {
          Rectangle().fill(Tokens.V1.Color.rule).frame(height: Tokens.V1.Size.controlRuleWidth)
        }
        .allowsHitTesting(false)
        .belowMeetingHeader()
        .runtimeAccessibilityIdentifier("meeting.recap.pinned.\(pinned.probeKey)")
      }
    }
    .meetingHeaderScrollIndicators()
    .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { _, y in
      tracker.offset = y
    }
    .onScrollGeometryChange(for: CGFloat.self) { $0.containerSize.height } action: { _, height in
      tracker.viewportHeight = height
    }
    .onScrollGeometryChange(for: Bool.self) { geometry in
      // 内容不满一屏时谈不上「滚到底」，不拿它把选中推到最后一节。
      geometry.contentSize.height > geometry.containerSize.height + 2
        && geometry.contentOffset.y + geometry.containerSize.height
          >= geometry.contentSize.height - 2
    } action: { _, atBottom in
      tracker.isAtBottom = atBottom
      refreshFocus()
    }
    .onScrollPhaseChange { _, phase in
      // 点目录的程序滚动结束（或人手接管）后，再按几何重新认当前节。
      guard phase != .animating else { return }
      tracker.suppressUntilSettled = false
      refreshFocus()
    }
    .onScrollGeometryChange(for: CGFloat.self) {
      max(0, $0.contentSize.height - $0.containerSize.height)
    } action: { _, reachable in
      applyPendingRestore(reachable: reachable)
    }
    .rememberedScrollOffset(containerOffset, restoresOnAppear: false, position: $position)
    .overlay(alignment: .topTrailing) {
      if !hasContentsColumn {
        returnControl.background(Tokens.V1.Color.panel, in: Capsule()).belowMeetingHeader()
      }
    }
    .onAppear {
      // 在别的页签的清单里点了题名：直接去那一节，不回上次的位置。
      if let section = actionFocus.section {
        actionFocus.section = nil
        Task { @MainActor in
          await Task.yield()
          jump(to: section)
        }
      } else if let offset = containerOffset?.wrappedValue, offset > 0.5 {
        pendingRestore = offset
        tracker.suppressUntilSettled = true
        // 内容一出现就已排满时几何不会再变：稍后兜底滚一次。
        Task { @MainActor in
          try? await Task.sleep(for: .milliseconds(200))
          guard let target = pendingRestore else { return }
          pendingRestore = nil
          header?.hold()
          position.scrollTo(y: target)
          await Task.yield()
          tracker.suppressUntilSettled = false
          refreshFocus()
        }
      }
    }
    .onChange(of: focused, initial: true) { _, section in focus.current = section.probeKey }
    .onChange(of: returnPoint, initial: true) { _, point in focus.returnTitle = point.map(returnTitle) }
    .onChange(of: focus.request) { _, request in
      guard let request else { return }
      focus.request = nil
      switch request {
      case .section(RecapSectionID.actions.probeKey) where listBeside:
        if !hasOpenForm { actionFocus.target = .top }
      case .section(let key):
        guard let id = navigableSections.first(where: { $0.probeKey == key }) else { return }
        returnPoint = nil
        jump(to: id)
      case .returnToReading: returnToReadingPoint()
      case .dismissReturn: returnPoint = nil
      }
    }
    .onChange(of: pendingJump) { _, target in
      guard let target else { return }
      pendingJump = nil
      follow(target)
    }
    .onChange(of: actionFocus.section) { _, target in
      guard let target else { return }
      actionFocus.section = nil
      follow(target)
    }
    // 右栏收起或打开，正文里那一节跟着来去：不留它原来的位置。
    .onChange(of: listBeside) { _, _ in
      tracker.tops[.actions] = nil
      actionFocus.selected = nil
    }
    .onDisappear {
      returnTask?.cancel()
      focus.returnTitle = nil
      // 去转写或别的页签前记下此刻的位置（程序滚动和手势都算），回来接着读。
      if pendingRestore == nil, let containerOffset { containerOffset.wrappedValue = tracker.offset }
    }
    .surfaceBackground(Tokens.V1.Color.paper)
    .runtimeAccessibilityIdentifier("meeting.recap")
  }

  /// 滚动容器用的位置，含页头收起的那一段。
  private var containerOffset: Binding<CGFloat>? { header.containerOffset(scrollOffset) }

  // MARK: - 分节

  // 临时回程只占导航区。若挤短正文视口，查原话再回来会被新的滚动下限截掉一行。
  @ViewBuilder
  private var returnControl: some View {
    if let point = returnPoint {
      LibraryReturnTrailBanner(
        backTitle: returnTitle(point),
        onBack: returnToReadingPoint, onDismiss: { returnPoint = nil }
      )
      .fixedSize()
      .padding(.horizontal, Tokens.V1.Space.xs)
    }
  }

  private func actionList(_ input: RecapActionInput) -> some View {
    var list = RecapActionList(
      input: input, todos: todos, isProcessing: expansion(RecapActionList.processingKey),
      onJump: onJumpToTranscript, onOpenTopic: { pendingJump = $0.map(RecapSectionID.topic) ?? .other })
    list.outputs = actionOutputs
    list.focus = actionFocus
    return list
  }

  /// 点议题里的一条行动：清单在右栏就定位右栏那一行，正文不动；在正文里就滚过去，带回程。
  private var openAction: ((String) -> Void)? {
    if listBeside { return hasOpenForm ? nil : { actionFocus.open($0) } }
    return { id in
      actionFocus.selected = id
      showReturn(readingPoint)
      focused = .actions
      tracker.suppressUntilSettled = true
      let middle = tracker.offset + (actionFocus.rowMiddles[id] ?? 0) - tracker.viewportHeight / 2
      scroll(toReading: max(0, middle - (header?.limit ?? 0)))
    }
  }

  private func returnTitle(_ point: RecapReturnPoint) -> String {
    point.section == .overview ? "回到概要" : "返回原处"
  }

  private var visibleTopics: [MeetingRecap.Topic] {
    recap.topics.filter { !$0.chartIndices.isEmpty || !readable($0.items).isEmpty || $0.withdrawn.contains { withdrawnText($0) != nil } }
  }

  /// 有题时，没归进任何题的条目单列「其他」，不丢；没有题就整场按类别读，放在概要里。
  private var hasOtherSection: Bool {
    !visibleTopics.isEmpty && (!recap.unassignedCharts.isEmpty || !readable(recap.unassigned).isEmpty || !unassignedWithdrawn.isEmpty
      || actionInput?.board(nil).unassigned.isEmpty == false)
  }

  private var hasActionList: Bool {
    guard let actionInput else { return false }
    return !actionInput.rows.isEmpty || !actionInput.board(todos?.recapCandidateSnapshot).records.isEmpty
  }

  private var unassignedWithdrawn: [MeetingRecap.Item] {
    let inTopics = Set(recap.topics.flatMap(\.withdrawn))
    return recap.withdrawn.filter { !inTopics.contains($0) }
  }

  private var skeletonBlocks: [SummaryVisualization] { display.skeleton?.charts == nil ? display.skeleton?.blocks ?? [] : [] }
  private var skeletonFallback: [AnchoredText] { display.skeleton?.charts == nil ? display.skeleton?.fallbackPoints ?? [] : [] }
  private var hasSkeleton: Bool { !skeletonBlocks.isEmpty || !skeletonFallback.isEmpty }

  private var chapterLines: [String]? {
    guard let chapterMarkdown else { return nil }
    let lines = chapterMarkdown.components(separatedBy: "\n").filter {
      $0.trimmingCharacters(in: .whitespaces) != "## 章节视图"
    }
    return lines.contains { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ? lines : nil
  }

  private var navigableSections: [RecapSectionID] {
    var ids: [RecapSectionID] = [.overview]
    // 只剩撤回证据的题照常画出，但不占目录：那一节没有现行内容可读。
    ids += visibleTopics.filter { !$0.chartIndices.isEmpty || !readable($0.items).isEmpty }.map { .topic($0.id) }
    if hasOtherSection { ids.append(.other) }
    if hasActionList { ids.append(.actions) }
    if hasSkeleton { ids.append(.skeleton) }
    if chapterLines != nil { ids.append(.chapters) }
    return ids
  }

  /// 正文里真排出来的几节。行动清单在右栏时不在里面。
  private var bodySections: [RecapSectionID] { navigableSections.filter { $0 != .actions || !listBeside } }

  /// 议题多或会长才给目录（阈值取自已选原型 v2：议题 ≥3 或时长 ≥45 分钟）；
  /// 没有可定位的议题时不因时长挂一列只有概要和附录的目录。
  var showsTableOfContents: Bool {
    visibleTopics.count >= 3 || (!visibleTopics.isEmpty && (durationSeconds ?? 0) >= 45 * 60)
  }

  /// 给外框的目录：概要、议题与「其他」在前，分隔线下是行动清单、骨架、章节。
  var contents: MeetingContents {
    var contents = MeetingContents(emptyHint: "还没有归纳出话题", identifier: "meeting.recap.toc")
    contents.onSelect = { [focus] in focus.request = .section($0) }
    // 左栏在不在由 `showsTableOfContents` 和会中话题定；栏在、正文有议题就列出来，短会也一样。
    guard !visibleTopics.isEmpty else { return contents }
    contents.entries = navigableSections.map { id in
      let grouped = if case .topic = id { true } else { id == .other }
      if !grouped, id != .overview, contents.dividerBefore == nil { contents.dividerBefore = id.probeKey }
      return .init(
        id: id.probeKey, number: topicNumber(for: id), title: title(for: id), help: title(for: id),
        fadesWhenRead: grouped, identifier: "meeting.recap.toc.\(id.probeKey)")
    }
    return contents
  }

  private func title(for id: RecapSectionID) -> String {
    switch id {
    case .overview: return "概要"
    // 题名用同一版按显示名结算后的文字，不把原始说话人标记露给人看。
    case .topic(let index):
      return display.topicTrail.indices.contains(index)
        ? display.topicTrail[index].trimmingCharacters(in: .whitespacesAndNewlines)
        : recap.topics.first { $0.id == index }?.title ?? ""
    case .other: return "其他"
    case .actions: return "行动清单"
    case .skeleton: return skeletonBlocks.isEmpty ? "要点" : "图表"
    case .chapters: return "章节视图"
    }
  }

  /// 议题序号：按画出来的可读议题排，从 1 起。只剩撤回证据的题不编号。
  private func topicNumber(for id: RecapSectionID) -> Int? {
    guard case .topic = id else { return nil }
    let topics = navigableSections.filter { if case .topic = $0 { true } else { false } }
    return topics.firstIndex(of: id).map { $0 + 1 }
  }

  /// 本次阅读滚到哪：当前题实心，滚过去的题变浅。只看当前选中节，不存盘。
  private func topicPhase(for id: RecapSectionID) -> RecapTopicNumber.Phase {
    if id == focused { return .current }
    let order = navigableSections
    guard let here = order.firstIndex(of: id), let now = order.firstIndex(of: focused) else { return .upcoming }
    return here < now ? .read : .upcoming
  }

  // MARK: - 概要

  @ViewBuilder
  private var overviewSection: some View {
    let topicCount = visibleTopics.count
    // 单题时结果就在那一题里，概要不再铺一遍。
    let allResults = conclusions(in: recap.items)
    let overviewResults = topicCount >= 2 && usesBriefs ? Array(allResults.sorted {
      display.coreConclusions[$0].kind == .decision && display.coreConclusions[$1].kind != .decision
    }.prefix(3)) : allResults
    let results = topicCount == 1 ? [] : overviewResults
    let pending = topicCount >= 2 ? questions(in: recap.items) : []
    let lanes = visibleTopics.isEmpty ? recap.unassigned : []
    // 不写大标题「概要」，左侧目录里仍叫概要。
    section(.overview, title: nil) {
      VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
        if !preambleLines.isEmpty {
          VStack(alignment: .leading, spacing: .zero) {
            ForEach(Array(preambleLines.enumerated()), id: \.offset) { _, line in
              MarkdownLineView(line: line, fontSize: textScale.size(Tokens.V1.Text.body.size))
            }
          }
          .bodyColumnIndent(textScale)
          .runtimeAccessibilityIdentifier("meeting.recap.preamble")
        }
        if !results.isEmpty {
          RecapSectionHeader(title: "关键结论", textStyle: Tokens.V1.Text.chapter)
          ForEach(results, id: \.self) { index in
            resultRow(index, topicLink: topicCount >= 2)
          }
          if results.count < allResults.count {
            let more = "还有 \(allResults.count - results.count) 条在议题里"
            Text(more)
              .font(Tokens.V1.Text.meta.font)
              .foregroundStyle(Tokens.V1.Color.ink3)
              .bodyColumnIndent(textScale)
              .runtimeAccessibilityIdentifier("meeting.recap.more-results", probeLabel: more)
          }
        }
        if !pending.isEmpty {
          RecapSectionHeader(
            title: "待确认事项", textStyle: results.isEmpty ? Tokens.V1.Text.chapter : Tokens.V1.Text.title
          )
          .padding(.top, results.isEmpty ? 0 : Tokens.V1.Space.md)
          ForEach(pending, id: \.self) { index in
            questionRow(index, topicLink: true)
          }
        }
        if results.isEmpty && pending.isEmpty && readable(lanes).isEmpty && recap.unassignedCharts.isEmpty {
          Text(visibleTopics.isEmpty ? "本版纪要未列出结论" : "见下方议题")
            .font(Tokens.V1.Text.meta.font)
            .foregroundStyle(Tokens.V1.Color.ink3)
            .runtimeAccessibilityIdentifier("meeting.recap.overview.empty")
        }
        // 没有可画的议题时整场按类别读；只剩无题撤回时撤回证据照样在概要里可展开（不计现行）。
        if visibleTopics.isEmpty && (!lanes.isEmpty || !unassignedWithdrawn.isEmpty || !recap.unassignedCharts.isEmpty) {
          itemLanes(lanes, charts: recap.unassignedCharts, withdrawn: unassignedWithdrawn, showsResults: false, place: "overview")
            .environment(\.recapLaneInset, 0)
        }
        if let actionInput {
          RecapActionSummary(
            input: actionInput, todos: todos, onOpenList: listBeside ? nil : { pendingJump = .actions }
          )
          .padding(.top, Tokens.V1.Space.md)
        }
      }
    }
  }

  // MARK: - 题内按类别连续读：结论、讨论、取舍、还没定；空段省略

  @ViewBuilder
  private func itemLanes(
    _ items: [MeetingRecap.Item], charts: [Int], withdrawn: [MeetingRecap.Item], showsResults: Bool, place: String
  ) -> some View {
    let results = showsResults ? conclusions(in: items) : []
    let discussions = items.compactMap { item -> Int? in
      if case .discussion(let index) = item, display.keyDiscussions.indices.contains(index) {
        return index
      }
      return nil
    }
    let decisions = items.compactMap { item -> Int? in
      if case .decision(let index) = item, display.decisions.indices.contains(index) { return index }
      return nil
    }
    let open = questions(in: items)
    VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      if !results.isEmpty {
        RecapLaneTitle(title: "结论")
        ForEach(results, id: \.self) { resultRow($0, topicLink: false) }
      }
      ForEach(Array(charts.enumerated()), id: \.element) { position, index in
        if let entries = display.skeleton?.charts, entries.indices.contains(index) {
          let chart = entries[index]
          if let block = chart.visualization {
            let firstRow = position == 0 && results.isEmpty
            let bothClosed = position > 0 && collapsedCharts.contains(charts[position - 1]) && collapsedCharts.contains(index)
            block.makeView(onJumpToTranscript: onJumpToTranscript)
              .environment(\.figureExpansion, Binding(
                get: { !collapsedCharts.contains(index) },
                set: { open in
                  if open { collapsedCharts.remove(index) } else { collapsedCharts.insert(index) }
                }))
              .runtimeAccessibilityIdentifier("meeting.recap.topic.chart")
              .padding(.trailing, recapQuoteGutter)
              .padding(.top, firstRow || bothClosed ? 0 : Tokens.V1.Space.md - Tokens.V1.Space.xs)
          } else if let anchors = chart.relationAnchors, let sentence = chart.fallback.first {
            let sources = anchors.map { OriginalQuoteSource(role: .statement, anchor: $0) }
            RecapLine(
              text: bodyText(sentence, color: Tokens.V1.Color.ink2),
              quote: AnyView(OriginalQuoteButton(sources: sources))
            ) { EmptyView() }
          } else {
            ForEach(Array(chart.fallback.enumerated()), id: \.offset) { _, line in
              bodyText(line, color: Tokens.V1.Color.ink2)
                .bodyColumnIndent(textScale)
                .padding(.trailing, recapQuoteGutter)
            }
          }
        }
      }
      if !discussions.isEmpty {
        RecapLaneTitle(title: "讨论")
        ForEach(discussions, id: \.self) { index in
          let content = display.keyDiscussions[index]
          let item = MeetingRecap.Item.discussion(index)
          RecapLine(
            text: bodyText(content.text, color: Tokens.V1.Color.ink2), quote: AnyView(quote(item)),
            marks: evidenceMarks(content, key: itemKey(item), sources: quoteSources(item)), hoverID: itemKey(item),
            isToVerify: content.evidence == .toVerify
          ) {
            revisionDetail(content, key: itemKey(item))
          }
        }
      }
      if !decisions.isEmpty {
        RecapLaneTitle(title: "取舍")
        ForEach(decisions, id: \.self) { decisionRow($0) }
      }
      if !open.isEmpty {
        RecapLaneTitle(title: "还没定")
        ForEach(open, id: \.self) { questionRow($0, topicLink: false) }
      }
      if !withdrawn.isEmpty {
        RecapWithdrawnEvidence(
          rows: withdrawn.compactMap(withdrawnText), isExpanded: expansion("withdrawn.\(place)"),
          quote: { AnyView(quote($0.item, sources: $0.actionSources)) })
      }
    }
  }

  private func conclusions(in items: [MeetingRecap.Item]) -> [Int] {
    items.compactMap { item in
      if case .conclusion(let index) = item, display.coreConclusions.indices.contains(index) {
        return index
      }
      return nil
    }
  }

  private func questions(in items: [MeetingRecap.Item]) -> [Int] {
    items.compactMap { item in
      if case .question(let index) = item, display.openQuestions.indices.contains(index) {
        return index
      }
      return nil
    }
  }

  /// 只有能定位的行动才占议题目录；冲突编号只列在其他行动。
  private func readable(_ items: [MeetingRecap.Item]) -> [MeetingRecap.Item] {
    items.filter {
      if case .action(let id) = $0 {
        return actionInput?.topicIDs[id]?.isEmpty == false && !recap.conflictingActionIDs.contains(id)
      }
      return true
    }
  }

  /// 正文：条目字号，结果加重。
  private func bodyText(_ text: String, color: Color = Tokens.V1.Color.ink, isResult: Bool = false) -> Text {
    Text(text)
      .font(.system(size: textScale.size(Tokens.V1.Text.body.size), weight: isResult ? .semibold : .regular))
      .foregroundStyle(color)
  }

  /// 证据标记与修订：已确认是状态、待核是提醒、已修正是能展开的状态。
  private func evidenceMarks(
    _ content: AnchoredText, key: String, sources: [OriginalQuoteSource], overview: Bool = false
  ) -> [RecapMark] {
    var marks: [RecapMark] = []
    if overview {
      return content.evidence == .toVerify ? [.remind("待核", probe: "library.minutes.evidence.to-verify")] : []
    }
    switch content.evidence {
    case .confirmed: marks.append(.status("✓ 已确认", probe: "library.minutes.evidence.confirmed"))
    case .toVerify:
      marks.append(.toVerify(hasQuote: !sources.isEmpty, probe: "library.minutes.evidence.to-verify"))
    case .corrected where content.revision == nil:
      marks.append(.status("✎ 已修正", probe: "library.minutes.evidence.corrected"))
    case .corrected, nil: break
    }
    if let revision = content.revision {
      marks.append(.toggle(
        "✎ 已修正",
        isOn: expansion("revision.\(key)"), probe: "library.minutes.revision-toggle",
        accessibilityLabel: "展开修订原说法"))
    }
    return marks
  }

  /// 展开的修订原说法：同样是出处，原话长在句子上。
  @ViewBuilder
  private func revisionDetail(_ content: AnchoredText, key: String) -> some View {
    if let revision = content.revision, expansion("revision.\(key)").wrappedValue {
      let original = MeetingTranscriptSnapshot.renderSpeakerReferences(revision.originalText, names: referenceNames)
      let reason = revision.reason.map { MeetingTranscriptSnapshot.renderSpeakerReferences($0, names: referenceNames) }
      RecapEvidenceLine(
        text: Text("原说法：") + Text(original).strikethrough() + Text(reason.map { "　\($0)" } ?? "")
          + Text(revision.revisedAt.map { "　\(MeetingClock.label($0))" } ?? "").font(Tokens.V1.Text.timecode.font),
        quote: revision.revisedAt.map {
          AnyView(OriginalQuoteButton(sources: [OriginalQuoteSource(role: .revision(originalText: original), anchor: $0)]))
        })
        .runtimeAccessibilityIdentifier("library.minutes.revision-trace")
    }
  }

  private var usesBriefs: Bool {
    display.usesTopicLayout == true
  }

  private func resultRow(_ index: Int, topicLink: Bool) -> some View {
    let conclusion = display.coreConclusions[index]
    let item = MeetingRecap.Item.conclusion(index)
    let compact = topicLink && usesBriefs
    var marks = evidenceMarks(conclusion.content, key: itemKey(item), sources: quoteSources(item), overview: compact)
    if topicLink, let link = topicLinkMark(for: item) { marks.append(link) }
    return RecapLine(
      tag: RecapTypeTag(label: conclusion.kind.recapLabel, emphasized: conclusion.kind == .decision),
      text: bodyText(topicLink ? conclusion.brief ?? conclusion.content.text : conclusion.content.text, isResult: true), quote: AnyView(quote(item)), marks: marks,
      inlineMarks: compact, hoverID: itemKey(item), isToVerify: conclusion.content.evidence == .toVerify
    ) {
      if !compact { revisionDetail(conclusion.content, key: itemKey(item)) }
    }
    .runtimeAccessibilityIdentifier("meeting.recap.result")
  }

  private func questionRow(_ index: Int, topicLink: Bool) -> some View {
    let question = display.openQuestions[index]
    let item = MeetingRecap.Item.question(index)
    let compact = topicLink && usesBriefs
    var marks = evidenceMarks(question.content, key: itemKey(item), sources: quoteSources(item), overview: compact)
    if topicLink, let link = topicLinkMark(for: item) { marks.append(link) }
    // 未决分两类：等确认、尚有分歧（沿用原一页纸「遗留的活」两列的说法）。
    return RecapLine(
      tag: RecapTypeTag(label: question.kind == .toVerify ? "等确认" : "尚有分歧"),
      tagProbe: "meeting.recap.question-kind.\(question.kind.rawValue)",
      text: bodyText(topicLink ? question.brief ?? question.content.text : question.content.text, color: topicLink ? Tokens.V1.Color.ink : Tokens.V1.Color.ink2),
      quote: AnyView(quote(item)), marks: marks, inlineMarks: compact, hoverID: itemKey(item),
      isToVerify: question.content.evidence == .toVerify
    ) {
      if !compact { revisionDetail(question.content, key: itemKey(item)) }
      if !topicLink, let disagreement = question.disagreement {
        RecapDisagreementBox(disagreement: disagreement, names: referenceNames)
          .padding(.trailing, recapQuoteGutter)
          .runtimeAccessibilityIdentifier("library.minutes.disagreement")
      }
    }
  }

  /// 一条取舍的原话（议题与各方提议的出处）收在议题后面一个「原话」里，由 03 的弹层逐条列出。
  private func decisionRow(_ index: Int) -> some View {
    let decision = display.decisions[index]
    let size = textScale.size(Tokens.V1.Text.body.size)
    return RecapLine(text: bodyText(decision.issue, color: Tokens.V1.Color.ink2, isResult: true), quote: AnyView(quote(.decision(index)))) {
      VStack(alignment: .leading, spacing: Tokens.V1.Space.s3xs) {
        ForEach(decision.options) { option in
          (Text("\(option.speaker)：").font(.system(size: size, weight: .semibold))
            + Text(option.proposal).font(.system(size: size)))
            .foregroundStyle(Tokens.V1.Color.ink2)
            .fixedSize(horizontal: false, vertical: true)
        }
        if !decision.rationale.isEmpty {
          Text("依据：\(decision.rationale)")
            .font(.system(size: size))
            .foregroundStyle(Tokens.V1.Color.ink2)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      .padding(.trailing, recapQuoteGutter)
    }
    .runtimeAccessibilityIdentifier("meeting.recap.decision")
  }

  private func topicLinkMark(for item: MeetingRecap.Item) -> RecapMark? {
    guard let topic = recap.topics.first(where: { $0.items.contains(item) }),
      visibleTopics.contains(where: { $0.id == topic.id })
    else { return nil }
    let name = title(for: .topic(topic.id))
    let action = { pendingJump = .topic(topic.id) }
    // 题链：序号圆圈加截断题名，全名在悬停提示里（ui-polish F-13）。
    let short = Self.truncated(name, limit: Self.topicLinkTitleLimit)
    guard let number = topicNumber(for: .topic(topic.id)) else {
      return .link("\(short) ›", probe: "meeting.recap.topic-link", help: "看「\(name)」", action: action)
    }
    return .topicLink(number: number, "\(short) ›", probe: "meeting.recap.topic-link", help: "看「\(name)」", action: action)
  }

  /// 题链里的题名最多约 12 字。
  static let topicLinkTitleLimit = 12

  /// 超过 `limit` 个字时截断加省略号。
  static func truncated(_ text: String, limit: Int) -> String {
    text.count > limit ? String(text.prefix(limit)) + "…" : text
  }

  private func withdrawnText(_ item: MeetingRecap.Item) -> RecapWithdrawnEvidence.Row? {
    switch item {
    case .conclusion(let index) where display.coreConclusions.indices.contains(index):
      return .init(item: item, content: display.coreConclusions[index].content)
    case .discussion(let index) where display.keyDiscussions.indices.contains(index):
      return .init(item: item, content: display.keyDiscussions[index])
    case .question(let index) where display.openQuestions.indices.contains(index):
      return .init(item: item, content: display.openQuestions[index].content)
    case .decision(let index) where display.decisions.indices.contains(index):
      let decision = display.decisions[index]
      return .init(item: item, content: AnchoredText(text: decision.issue, anchor: decision.anchor))
    case .action(let id) where !recap.conflictingActionIDs.contains(id):
      guard let action = display.actionItems.first(where: { $0.id == id }) else { return nil }
      // 完全重复的行动共享 ID，按 ID 反查会丢失已确认的这一行和它的更新出处。
      return .init(
        item: item, content: AnchoredText(text: action.text, anchor: action.recordedAt),
        actionSources: OriginalQuote.sources(for: action))
    default:
      return nil
    }
  }

  private func section<Content: View>(
    _ id: RecapSectionID, title: String?, @ViewBuilder content: () -> Content
  ) -> some View {
    let number = topicNumber(for: id)
    let isTopic = if case .topic = id { true } else { false }
    return VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      if let title {
        RecapSectionHeader(
          title: title, number: number, phase: topicPhase(for: id),
          textStyle: isTopic ? Tokens.V1.Text.topic : Tokens.V1.Text.chapter
        )
        .onGeometryChange(for: CGFloat.self) {
          $0.frame(in: .named(Self.coordinateSpace)).maxY
        } action: { maxY in
          tracker.titleBottoms[id] = maxY
          refreshFocus()
        }
        .padding(.bottom, Tokens.V1.Space.s2xs)
        .padding(.trailing, recapQuoteGutter)
      }
      content()
        .environment(
          \.recapLaneInset, number == nil ? nil : Tokens.V1.Size.meetingTopicNumber + Tokens.V1.Space.sm)
    }
    .padding(.top, id == .overview ? Tokens.V1.Space.lg : Tokens.V1.Space.xl)
    .padding(.bottom, Tokens.V1.Space.md)
    .frame(maxWidth: .infinity, alignment: .leading)
    .overlay(alignment: .top) {
      if id != .overview {
        Rectangle().fill(Tokens.V1.Color.rule).frame(height: Tokens.V1.Size.controlRuleWidth)
          .padding(.trailing, recapQuoteGutter)
      }
    }
    .id(id)
    .onGeometryChange(for: CGFloat.self) {
      $0.frame(in: .named(Self.coordinateSpace)).minY
    } action: { minY in
      tracker.tops[id] = minY
      refreshFocus()
    }
    .runtimeAccessibilityIdentifier("meeting.recap.section.\(id.probeKey)", probeLabel: title ?? self.title(for: id))
  }

  // MARK: - 导航

  /// 概要里的「议题 ›」在行内；记下目标，由外层统一执行。
  @State private var pendingJump: RecapSectionID?

  /// 行内链接是「去看一眼再回来」：记下出发点，顶上给一条临时回程，和跨页签 ⏱ 回程同一个样子。
  private func follow(_ target: RecapSectionID) {
    showReturn(readingPoint)
    jump(to: target)
  }

  private func showReturn(_ point: RecapReturnPoint) {
    returnPoint = point
    returnTask?.cancel()
    returnTask = Task { @MainActor in
      try? await Task.sleep(for: .seconds(Self.returnDisplaySeconds))
      guard !Task.isCancelled else { return }
      returnPoint = nil
    }
  }

  /// 页内回程比跨页签的 4 秒长：读完一题再回来要时间（原型 12 秒）。
  static let returnDisplaySeconds: Double = 12

  private func returnToReadingPoint() {
    guard let point = returnPoint else { return }
    returnPoint = nil
    returnTask?.cancel()
    focused = point.section
    tracker.suppressUntilSettled = true
    scroll(toReading: point.offset)
  }

  private var scrollAnimation: Animation? {
    reduceMotion ? nil : .easeOut(duration: Tokens.V1.Motion.base)
  }

  private var readingPoint: RecapReturnPoint {
    .init(section: focused, offset: header.readingOffset(tracker.offset))
  }

  /// 滚到正文里的这个位置，页头跟着收好或放出来。
  private func scroll(toReading offset: CGFloat) {
    let target =
      header?.move(toReading: offset, animation: scrollAnimation, lasting: Tokens.V1.Motion.base) ?? offset
    withAnimation(scrollAnimation) { position.scrollTo(y: target) }
  }

  /// 「原话」：出处取自同一版结算名字后的投影，撤回只认 `recap.withdrawn`。
  /// 探针标签带上各条出处的角色，验证弹层不露原始说话人占位符。
  private func quote(_ item: MeetingRecap.Item, sources resolved: [OriginalQuoteSource]? = nil) -> some View {
    let sources = resolved ?? quoteSources(item)
    return OriginalQuoteButton(sources: sources, isWithdrawn: recap.withdrawn.contains(item))
      .runtimeAccessibilityIdentifier(
        "meeting.recap.quote.\(itemKey(item))",
        probeLabel: sources.map { String(describing: $0.role) }.joined(separator: "|"))
  }

  private func quoteSources(_ item: MeetingRecap.Item) -> [OriginalQuoteSource] {
    OriginalQuote.sources(for: item, in: quoteRecap)
  }

  /// 「原话」用的同一版投影（宿主按显示名结算过的文档重建一次传进来）：下标、撤回与行键与
  /// `recap` 一致，弹层里的发言人与正文同名（票 02 规则表 2）。没传时用原始投影。
  private var quoteRecap: MeetingRecap { quoteSource ?? recap }

  private func itemKey(_ item: MeetingRecap.Item) -> String {
    switch item {
    case .conclusion(let index): return "conclusion-\(index)"
    case .discussion(let index): return "discussion-\(index)"
    case .decision(let index): return "decision-\(index)"
    case .question(let index): return "question-\(index)"
    case .action(let id): return "action-\(id.uuidString)"
    }
  }

  private func expansion(_ key: String) -> Binding<Bool> {
    Binding(
      get: { expanded.wrappedValue.contains(key) },
      set: { isOn in
        if isOn { expanded.wrappedValue.insert(key) } else { expanded.wrappedValue.remove(key) }
      })
  }

  /// 内容排到能滚到目标处再滚：展开态先恢复（随首帧一起排版），再定位。
  private func applyPendingRestore(reachable: CGFloat) {
    guard let target = pendingRestore, reachable + 0.5 >= target else { return }
    pendingRestore = nil
    header?.hold()
    position.scrollTo(y: target)
    Task { @MainActor in
      await Task.yield()
      tracker.suppressUntilSettled = false
      refreshFocus()
    }
  }

  private func jump(to id: RecapSectionID) {
    focused = id
    tracker.suppressUntilSettled = true
    header?.move(toStart: id == .overview, animation: scrollAnimation, lasting: Tokens.V1.Motion.base)
    withAnimation(scrollAnimation) {
      // 概要在最上面，前面还有本场的提示：回到开头，提示也看得到。
      if id == .overview { position.scrollTo(edge: .top) } else { position.scrollTo(id: id, anchor: .top) }
    }
  }

  /// 滚动时只在当前节真变了才写状态，不把每一帧升级成 SwiftUI 发布。
  private func refreshFocus() {
    if tracker.suppressUntilSettled { return }
    let covered = header.coveredHeight
    let order = bodySections
    var current = order.first ?? .overview
    for id in order {
      if let top = tracker.tops[id], top <= covered + Tokens.V1.Space.xl { current = id }
    }
    if tracker.isAtBottom, let last = order.last, (tracker.tops[last] ?? .infinity) < .infinity {
      current = last
    }
    if current != focused { focused = current }
    // 吸顶：当前是议题（或「其他」）且它的标题已经整个滚到吸顶条后面。
    var pin: RecapSectionID?
    switch current {
    case .topic, .other: pin = (tracker.titleBottoms[current] ?? .infinity) <= covered + Self.pinnedHeight ? current : nil
    default: pin = nil
    }
    if pin != pinned { pinned = pin }
  }
}

/// 一节在阅读页里的身份。议题用 01 的 topicTrail 下标，只在这一版里有效。
enum RecapSectionID: Hashable {
  case overview
  case topic(Int)
  case other
  case actions
  case skeleton
  case chapters

  var probeKey: String {
    switch self {
    case .overview: return "overview"
    case .topic(let index): return "topic-\(index)"
    case .other: return "other"
    case .actions: return "actions"
    case .skeleton: return "skeleton"
    case .chapters: return "chapters"
    }
  }
}

/// 行宽右侧留给「原话」的边距。
private let recapQuoteGutter = Tokens.V1.Space.sm + Tokens.V1.Size.meetingRecapQuoteWidth

private extension View {
  /// 正文列：从类型标签列左缘起算行宽，右侧另留「原话」的边距。
  func recapColumn() -> some View {
    leadingReadingColumn(trailingGutter: recapQuoteGutter)
  }
}

/// 页内跳转前的阅读位置。
private struct RecapReturnPoint: Equatable {
  let section: RecapSectionID
  /// 读到的位置，不含页头收起的那一段。
  let offset: CGFloat
}

/// 滚动几何的落脚处：引用类型、不被观察，逐帧写入不触发重算。
private final class RecapSectionTracker {
  var tops: [RecapSectionID: CGFloat] = [:]
  /// 各节标题的下沿。
  var titleBottoms: [RecapSectionID: CGFloat] = [:]
  var isAtBottom = false
  var offset: CGFloat = 0
  var viewportHeight: CGFloat = 0
  var suppressUntilSettled = false
}

/// 明确撤回的旧说法：只作证据，默认收起，不进结果。展开态由页面按场与版本记住。
private struct RecapWithdrawnEvidence: View {
  struct Row {
    let item: MeetingRecap.Item
    let content: AnchoredText
    var actionSources: [OriginalQuoteSource]? = nil
  }

  let rows: [Row]
  @Binding var isExpanded: Bool
  let quote: (Row) -> AnyView
  @Environment(\.textScale) private var textScale

  var body: some View {
    if !rows.isEmpty {
      VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
        RecapMarksRow(marks: [
          .toggle("已撤回的说法 · \(rows.count) 条", isOn: $isExpanded, probe: "meeting.recap.withdrawn.toggle")
        ])
        .padding(.top, Tokens.V1.Space.xs)
        .bodyColumnLead()
        if isExpanded {
          VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
              RecapEvidenceLine(text: Text(row.content.text).strikethrough(true, color: Tokens.V1.Color.ink4), quote: quote(row))
            }
          }
          .bodyColumnIndent(textScale)
          .runtimeAccessibilityIdentifier("meeting.recap.withdrawn.rows")
        }
      }
    }
  }
}

private extension View {
  /// 没有类型标签的成段文字（引言行、章节视图）：缩进到正文列，宽度封顶 `reading-measure`，左缘和条目正文对齐。
  func bodyColumnIndent(_ scale: TextScale) -> some View {
    frame(maxWidth: Tokens.V1.Size.readingMeasure(at: scale), alignment: .leading)
      .bodyColumnLead()
  }

  func bodyColumnLead() -> some View { modifier(BodyColumnLead()) }
}

/// 没有类型标签的文字从哪起排：议题里和议题名称对齐，别处和条目正文对齐。
private struct BodyColumnLead: ViewModifier {
  @Environment(\.recapLaneInset) private var laneInset

  func body(content: Content) -> some View {
    content.padding(.leading, laneInset ?? Tokens.V1.Size.meetingRecapTagWidth + Tokens.V1.Space.sm)
  }
}

extension MeetingConclusionKind {
  /// 结论类型的短名（行首类型标签）。
  var recapLabel: String {
    switch self {
    case .decision: "拍板"
    case .consensus: "共识"
    case .direction: "方向"
    }
  }
}

/// 尚有分歧时各方的说法；已收敛的加一行收敛结论。类型标签已写「尚有分歧」，框里不再重复（票 08）。
private struct RecapDisagreementBox: View {
  let disagreement: SummaryDisagreement
  let names: [String: String]
  @Environment(\.textScale) private var textScale

  var body: some View {
    let resolved = disagreement.status == .resolved
    VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
      if resolved {
        Text("✓ 分歧已解决")
          .foregroundStyle(Tokens.V1.Color.ink3)
      }
      ForEach(disagreement.positions) { position in
        (Text(MeetingTranscriptSnapshot.renderSpeakerReferences(position.speaker, names: names)).fontWeight(.semibold)
          + Text("　") + Text(MeetingTranscriptSnapshot.renderSpeakerReferences(position.text, names: names)))
          .foregroundStyle(Tokens.V1.Color.ink2)
          .fixedSize(horizontal: false, vertical: true)
      }
      if let resolution = disagreement.resolution, !resolution.isEmpty {
        Text("收敛：\(MeetingTranscriptSnapshot.renderSpeakerReferences(resolution, names: names))")
          .foregroundStyle(Tokens.V1.Color.ink)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .font(.system(size: textScale.size(Tokens.V1.Text.body.size)))
    .padding(.horizontal, Tokens.V1.Space.sm)
    .padding(.vertical, Tokens.V1.Space.xs)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      resolved ? Tokens.V1.Color.paper2 : Tokens.V1.Color.disagreementSoft,
      in: RoundedRectangle(cornerRadius: Tokens.V1.Radius.md))
  }
}

// MARK: - 「这场会」交给外框的东西

extension MeetingLibraryView {
  /// 「这场会」(meeting-recap 票 02、10):最新中文版和中文历史版本有自己的结构时同页阅读,历史版本
  /// 的行动只读、没有右栏;英文版、生成中草稿与没有结构的纪要只画所选正文。都不混入别的版本。
  func recapParts(_ item: MeetingLibraryItem) -> MeetingDetailParts {
    let notice = AnyView(meetingNotices(item))
    // 内部核对工作台开着时整块交给正文 pane(它自带工作台),不被同页阅读挡住。
    let isChecking =
      model.verifyWorkbenchEnabled && model.showsCheckWorkbench && model.canOpenCheckWorkbench(for: item)
    let isLatest = model.isReadingLatestChinese
    if !isChecking, let reading = isLatest ? model.recapReading(for: item) : model.historyReading(for: item) {
      let key = meetingPageKey(for: item, block: .recap)
      let actions = RecapActionInput(
        recap: reading.recap, meetingID: item.meetingID, editable: isLatest, references: reading.references)
      let focus = meetingPageMemory.contents
      let page = MeetingRecapPage(
        recap: reading.recap,
        display: reading.display,
        chapterMarkdown: reading.chapterMarkdown,
        preambleLines: reading.preambleLines,
        durationSeconds: item.endedAt.map(item.recordedDuration(until:)),
        onJumpToTranscript: model.jumpToTranscript,
        scrollOffset: meetingPageMemory.offset(for: key),
        expanded: meetingPageMemory.expansion(for: key),
        quoteSource: reading.quoteRecap,
        actionInput: actions, todos: isLatest ? todoPage : nil,
        actionOutputs: isLatest ? AnyView(actionOutputs(item)) : nil,
        notice: notice, focus: focus, actionFocus: meetingPageMemory.actions)
      return MeetingDetailParts(
        contents: page.contents, rail: isLatest ? actionListRail(item, input: actions) : nil,
        body: { columns in
          var page = page
          page.hasContentsColumn = columns.contentsWidth > 0
          // 历史版本没有右栏，清单总排在正文末尾。
          page.listBeside = isLatest && columns.listBeside
          page.hasOpenForm = columns.mode == .form
          return AnyView(page.modifier(RecapActionQuotes(input: actions)).id(key))
        })
    }
    return documentParts(item, notice: notice, isChecking: isChecking)
  }

  /// 右栏的行动清单，处理待办候选时原地换成处理面。三个页签用同一份内容、同一个滚动位置。
  /// 没有行动、也没有对不上的候选时没有这一栏。
  func actionListRail(_ item: MeetingLibraryItem, input: RecapActionInput) -> MeetingDetailRail? {
    let snapshot = todoPage?.recapCandidateSnapshot
    guard !input.rows.isEmpty || !input.board(snapshot).records.isEmpty else { return nil }
    let memory = meetingPageMemory
    let key = meetingPageKey(for: item, block: .recap)
    let count = input.board(nil).entries.count
    return MeetingDetailRail(
      title: "行动清单", count: count > 0 ? count : nil,
      reveal: { memory.contents.request = .section(RecapSectionID.actions.probeKey) },
      panel: { width in
        AnyView(
          RecapActionRail(
            input: input, todos: todoPage, width: width, isProcessing: memory.processing(for: key),
            listOffset: memory.offset(for: key?.with(block: .actionPreview)),
            processingOffset: memory.offset(for: key?.with(block: .actionProcessing)),
            focus: memory.actions, onJump: model.jumpToTranscript,
            onOpenSection: { section in
              memory.actions.section = section
              if model.tab != .onePage { model.tab = .onePage }
            },
            onCollapse: { memory.railCollapsed = true }
          )
          .modifier(RecapActionQuotes(input: input))
          .runtimeAccessibilityIdentifier("recap.preview"))
      })
  }

  /// 切到别的页签时照旧占着右边的处理面。
  func processingRail(_ item: MeetingLibraryItem) -> MeetingDetailRail? {
    recapInput(item).flatMap { actionListRail(item, input: $0) }
  }

  /// 补全表单里写在原句下面的题名。
  func topicTitle(ofCandidate id: UUID, in item: MeetingLibraryItem) -> String? {
    guard let input = recapInput(item), let snapshot = todoPage?.recapCandidateSnapshot else { return nil }
    return input.topicTitle(ofCandidate: id, in: snapshot)
  }

  private func recapInput(_ item: MeetingLibraryItem) -> RecapActionInput? {
    model.recapReading(for: item).map {
      RecapActionInput(recap: $0.recap, meetingID: item.meetingID, editable: true, references: $0.references)
    }
  }
}

/// 行动行的「原话」。冲突 UUID 的行各有原话，不能拿 ID 反查第一条。
private struct RecapActionQuotes: ViewModifier {
  let input: RecapActionInput

  func body(content: Content) -> some View {
    content.environment(\.recapActionQuote) { row in
      let sources = OriginalQuote.sources(for: row).map { source in
        guard case .update(let text) = source.role else { return source }
        return OriginalQuoteSource(role: .update(input.render(text)), anchor: source.anchor)
      }
      return AnyView(OriginalQuoteButton(sources: sources))
    }
  }
}
