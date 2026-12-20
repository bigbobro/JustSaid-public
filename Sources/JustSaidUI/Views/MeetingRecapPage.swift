import JustSaidCore
import SwiftUI

/// 同页阅读的一份输入：结构、显示文字与章节视图来自同一版最新中文纪要。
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
/// 只给最新中文版用：英文与中文历史版本没有这份结构，由宿主改画所选正文。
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
  var actionPreviewOffset: Binding<CGFloat>? = nil
  /// 展开的撤回证据与修订痕。宿主按场、语言与版本记住，去转写再回来先恢复展开再定位。
  var expanded: Binding<Set<String>> = .constant([])
  var quoteSource: MeetingRecap? = nil
  var actionInput: RecapActionInput?
  var todos: TodoPageModel?
  var actionOutputs: AnyView?
  /// 页面级提示（纪要较旧等）：画在阅读列顶部，和正文同一左缘、同一列宽；有侧栏目录时对齐正文列。
  var notice: AnyView? = nil

  @Environment(\.textScale) private var textScale
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var focused: RecapSectionID = .overview
  @State private var tracker = RecapSectionTracker()
  @State private var position = ScrollPosition()
  /// 从概要跳到某一题后的临时回程：回到跳之前的阅读位置。
  @State private var returnPoint: RecapReturnPoint?
  @State private var returnTask: Task<Void, Never>?
  /// 回到这一页时要恢复的位置：等内容排好、能滚到那里再滚，不在出现那一刻就被夹回顶部。
  @State private var pendingRestore: CGFloat?

  private nonisolated static let coordinateSpace = "meeting-recap-scroll"
  @Environment(\.liveReferenceNames) private var referenceNames
  /// 吸顶的议题：它的标题已滚出视口顶边时，在顶上照画一份。
  @State private var pinned: RecapSectionID?

  var body: some View {
    // 正文左距和目录宽度都取自视口。若量排版后的内容宽度再回写，换行舍入会让页宽反复变化。
    GeometryReader { viewport in
      page(width: viewport.size.width)
    }
  }

  private func page(width pageWidth: CGFloat) -> some View {
    let sections = navigableSections
    let showsContents = showsTableOfContents && sections.count > 1
    let sideContents =
      showsContents
      && pageWidth >= Tokens.V1.Size.meetingTocWidth + Tokens.V1.Size.meetingReadingMinWidth
    return HStack(alignment: .top, spacing: .zero) {
        VStack(alignment: .leading, spacing: .zero) {
          if let notice {
            notice
              .padding(.top, Tokens.V1.Space.md)
              .modifier(RecapColumn(hasSidebar: sideContents, pageWidth: pageWidth))
              .runtimeAccessibilityIdentifier("meeting.recap.notice")
          }
          if showsContents && !sideContents {
            HStack(spacing: .zero) {
              returnControl
              RecapContentsBar(
                sections: sections, focused: focused, title: title(for:), number: topicNumber(for:),
                onSelect: { returnPoint = nil; jump(to: $0) })
            }
            .frame(height: Tokens.V1.Size.controlLg + Tokens.V1.Space.xs)
          }
          ScrollView {
            VStack(alignment: .leading, spacing: .zero) {
              overviewSection
              ForEach(visibleTopics) { topic in
                section(.topic(topic.id), title: title(for: .topic(topic.id))) {
                  itemLanes(
                    topic.items, withdrawn: topic.withdrawn, showsResults: true,
                    place: RecapSectionID.topic(topic.id).probeKey)
                  if let actionInput {
                    RecapTopicActions(input: actionInput, topicID: topic.id, todos: todos, onJump: onJumpToTranscript)
                  }
                }
              }
              if hasOtherSection {
                section(.other, title: "其他") {
                  itemLanes(recap.unassigned, withdrawn: unassignedWithdrawn, showsResults: true, place: "other")
                  if let actionInput {
                    RecapOtherActions(input: actionInput, todos: todos, onJump: onJumpToTranscript)
                  }
                }
              }
              if let actionInput, hasActionList {
                section(.actions, title: nil) {
                  RecapActionList(
                    input: actionInput, todos: todos, isProcessing: expansion("actions.processing"),
                    onJump: onJumpToTranscript,
                    onOpenTopic: { pendingJump = $0.map(RecapSectionID.topic) ?? .other })
                  actionOutputs
                }
              }
              if hasSkeleton {
                section(.skeleton, title: "会议骨架") {
                  VStack(alignment: .leading, spacing: Tokens.V1.Space.sm) {
                    ForEach(Array(skeletonBlocks.enumerated()), id: \.offset) { _, block in
                      block.makeView(onJumpToTranscript: onJumpToTranscript)
                    }
                    // 画不出图时的要点（原一页纸「会议骨架」的兜底），照旧保留。
                    if skeletonBlocks.isEmpty {
                      ForEach(Array(skeletonFallback.enumerated()), id: \.offset) { index, point in
                        RecapLine(
                          text: bodyText(point.text, color: Tokens.V1.Color.ink2),
                          quote: AnyView(OriginalQuoteButton(sources: OriginalQuote.sources(for: point))),
                          marks: evidenceMarks(point, key: "skeleton.\(index)")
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
                  .bodyColumnIndent()
                }
              }
            }
            .scrollTargetLayout()
            .padding(.bottom, Tokens.V1.Space.s2xl)
            .modifier(RecapColumn(hasSidebar: sideContents, pageWidth: pageWidth))
          }
          .coordinateSpace(.named(Self.coordinateSpace))
          .overlay(alignment: .top) {
            if let pinned {
              RecapSectionHeader(title: title(for: pinned), number: topicNumber(for: pinned), phase: .current)
                .padding(.vertical, Tokens.V1.Space.sm)
                .modifier(RecapColumn(hasSidebar: sideContents, pageWidth: pageWidth))
                .background(Tokens.V1.Color.paper)
                .overlay(alignment: .bottom) {
                  Rectangle().fill(Tokens.V1.Color.rule).frame(height: Tokens.V1.Size.controlRuleWidth)
                }
                .allowsHitTesting(false)
                .runtimeAccessibilityIdentifier("meeting.recap.pinned.\(pinned.probeKey)")
            }
          }
          .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { _, y in
            tracker.offset = y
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
          .rememberedScrollOffset(scrollOffset, restoresOnAppear: false, position: $position)
        }
        if sideContents {
          VStack(alignment: .leading, spacing: .zero) {
            returnControl
            if let actionInput, !actionInput.rows.isEmpty {
              RecapActionPreview(input: actionInput, todos: todos, scrollOffset: actionPreviewOffset) {
                pendingJump = .actions
              }
              Divider()
            }
            RecapContentsSidebar(
              sections: sections, focused: focused, title: title(for:), number: topicNumber(for:),
              onSelect: { returnPoint = nil; jump(to: $0) })
          }
          .frame(width: railWidth(in: pageWidth) - Tokens.V1.Space.md)
          .background(Tokens.V1.Color.panel, in: RoundedRectangle(cornerRadius: Tokens.V1.Radius.lg))
          .padding(.trailing, Tokens.V1.Space.md)
          .padding(.vertical, Tokens.V1.Space.sm)
        }
    }
    .overlay(alignment: .topTrailing) {
      if !showsContents, returnPoint != nil {
        returnControl.background(Tokens.V1.Color.panel, in: Capsule())
      }
    }
    .onAppear {
      if let offset = scrollOffset?.wrappedValue, offset > 0.5 {
        pendingRestore = offset
        tracker.suppressUntilSettled = true
        // 内容一出现就已排满时几何不会再变：稍后兜底滚一次。
        Task { @MainActor in
          try? await Task.sleep(for: .milliseconds(200))
          guard let target = pendingRestore else { return }
          pendingRestore = nil
          position.scrollTo(y: target)
          await Task.yield()
          tracker.suppressUntilSettled = false
          refreshFocus()
        }
      }
    }
    .onChange(of: pendingJump) { _, target in
      guard let target else { return }
      pendingJump = nil
      // 行内链接是「去看一眼再回来」：记下出发点，顶上给一条临时回程，和跨页签 ⏱ 回程同一个样子。
      showReturn(RecapReturnPoint(section: focused, offset: tracker.offset))
      jump(to: target)
    }
    .onDisappear {
      returnTask?.cancel()
      // 去转写或别的页签前记下此刻的位置（程序滚动和手势都算），回来接着读。
      if pendingRestore == nil, let scrollOffset { scrollOffset.wrappedValue = tracker.offset }
    }
    .background(Tokens.V1.Color.paper)
    .runtimeAccessibilityIdentifier("meeting.recap")
  }

  // MARK: - 分节

  private func railWidth(in pageWidth: CGFloat) -> CGFloat {
    min(Tokens.V1.Size.meetingRailWidth,
        max(Tokens.V1.Size.meetingTocWidth, (pageWidth - ReadingColumn.width) / 2 - Tokens.V1.Space.xl))
  }

  // 临时回程只占导航区。若挤短正文视口，查原话再回来会被新的滚动下限截掉一行。
  @ViewBuilder
  private var returnControl: some View {
    if let point = returnPoint {
      LibraryReturnTrailBanner(
        backTitle: point.section == .overview ? "回到概要" : "返回原处",
        onBack: returnToReadingPoint, onDismiss: { returnPoint = nil }
      )
      .fixedSize()
      .padding(.horizontal, Tokens.V1.Space.xs)
    }
  }

  private var visibleTopics: [MeetingRecap.Topic] {
    recap.topics.filter { !readable($0.items).isEmpty || $0.withdrawn.contains { withdrawnText($0) != nil } }
  }

  /// 有题时，没归进任何题的条目单列「其他」，不丢；没有题就整场按类别读，放在概要里。
  private var hasOtherSection: Bool {
    !visibleTopics.isEmpty && (!readable(recap.unassigned).isEmpty || !unassignedWithdrawn.isEmpty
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

  private var skeletonBlocks: [SummaryVisualization] { display.skeleton?.blocks ?? [] }
  private var skeletonFallback: [AnchoredText] { display.skeleton?.fallbackPoints ?? [] }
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
    ids += visibleTopics.filter { !readable($0.items).isEmpty }.map { .topic($0.id) }
    if hasOtherSection { ids.append(.other) }
    if hasActionList { ids.append(.actions) }
    if hasSkeleton { ids.append(.skeleton) }
    if chapterLines != nil { ids.append(.chapters) }
    return ids
  }

  /// 议题多或会长才给目录（阈值取自已选原型 v2：议题 ≥3 或时长 ≥45 分钟）；
  /// 没有可定位的议题时不因时长挂一列只有概要和附录的目录。
  private var showsTableOfContents: Bool {
    visibleTopics.count >= 3 || (!visibleTopics.isEmpty && (durationSeconds ?? 0) >= 45 * 60)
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
    case .skeleton: return "会议骨架"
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
    let results = topicCount == 1 ? [] : conclusions(in: recap.items)
    let pending = topicCount >= 2 ? questions(in: recap.items) : []
    let lanes = visibleTopics.isEmpty ? recap.unassigned : []
    section(.overview, title: "概要") {
      VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
        if !preambleLines.isEmpty {
          VStack(alignment: .leading, spacing: .zero) {
            ForEach(Array(preambleLines.enumerated()), id: \.offset) { _, line in
              MarkdownLineView(line: line, fontSize: textScale.size(Tokens.V1.Text.body.size))
            }
          }
          .bodyColumnIndent()
          .runtimeAccessibilityIdentifier("meeting.recap.preamble")
        }
        if !results.isEmpty {
          RecapLaneTitle(title: "结论")
          ForEach(results, id: \.self) { index in
            resultRow(index, topicLink: topicCount >= 2)
          }
        }
        if !pending.isEmpty {
          RecapLaneTitle(title: "还没定")
          ForEach(pending, id: \.self) { index in
            questionRow(index, topicLink: true)
          }
        }
        if results.isEmpty && pending.isEmpty && readable(lanes).isEmpty {
          Text(visibleTopics.isEmpty ? "本版纪要未列出结论" : "见下方议题")
            .font(Tokens.V1.Text.meta.font)
            .foregroundStyle(Tokens.V1.Color.ink3)
            .runtimeAccessibilityIdentifier("meeting.recap.overview.empty")
        }
        // 没有可画的议题时整场按类别读；只剩无题撤回时撤回证据照样在概要里可展开（不计现行）。
        if visibleTopics.isEmpty && (!lanes.isEmpty || !unassignedWithdrawn.isEmpty) {
          itemLanes(lanes, withdrawn: unassignedWithdrawn, showsResults: false, place: "overview")
        }
        if let actionInput {
          RecapActionSummary(input: actionInput, todos: todos) { pendingJump = .actions }
            .padding(.top, Tokens.V1.Space.sm)
        }
      }
    }
  }

  // MARK: - 题内按类别连续读：结论（浅底块）、讨论、取舍、还没定；空段省略

  @ViewBuilder
  private func itemLanes(
    _ items: [MeetingRecap.Item], withdrawn: [MeetingRecap.Item], showsResults: Bool, place: String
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
      // 先读结论：结论段放在一块浅底里，其余段落在它下面（票 08 方案 B）。
      if !results.isEmpty {
        VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
          RecapLaneTitle(title: "结论")
          ForEach(results, id: \.self) { resultRow($0, topicLink: false) }
        }
        .padding(.horizontal, Tokens.V1.Space.sm)
        .padding(.bottom, Tokens.V1.Space.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.recapSurface, .conclusion)
        .background(Tokens.V1.Color.recapConclusion, in: RoundedRectangle(cornerRadius: Tokens.V1.Radius.md))
        .padding(.horizontal, -Tokens.V1.Space.sm)
      }
      if !discussions.isEmpty {
        RecapLaneTitle(title: "讨论")
        ForEach(discussions, id: \.self) { index in
          let content = display.keyDiscussions[index]
          let item = MeetingRecap.Item.discussion(index)
          RecapLine(
            text: bodyText(content.text, color: Tokens.V1.Color.ink2), quote: AnyView(quote(item)),
            marks: evidenceMarks(content, key: itemKey(item)), hoverID: itemKey(item)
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
  private func evidenceMarks(_ content: AnchoredText, key: String) -> [RecapMark] {
    var marks: [RecapMark] = []
    switch content.evidence {
    case .confirmed: marks.append(.status("✓ 已确认", probe: "library.minutes.evidence.confirmed"))
    case .toVerify: marks.append(.remind("待核", probe: "library.minutes.evidence.to-verify"))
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

  private func resultRow(_ index: Int, topicLink: Bool) -> some View {
    let conclusion = display.coreConclusions[index]
    let item = MeetingRecap.Item.conclusion(index)
    var marks = evidenceMarks(conclusion.content, key: itemKey(item))
    if topicLink, let link = topicLinkMark(for: item) { marks.append(link) }
    return RecapLine(
      tag: RecapTypeTag(label: conclusion.kind.recapLabel, emphasized: conclusion.kind == .decision),
      text: bodyText(conclusion.content.text, isResult: true), quote: AnyView(quote(item)), marks: marks,
      hoverID: itemKey(item)
    ) {
      revisionDetail(conclusion.content, key: itemKey(item))
    }
    .runtimeAccessibilityIdentifier("meeting.recap.result")
  }

  private func questionRow(_ index: Int, topicLink: Bool) -> some View {
    let question = display.openQuestions[index]
    let item = MeetingRecap.Item.question(index)
    var marks = evidenceMarks(question.content, key: itemKey(item))
    if topicLink, let link = topicLinkMark(for: item) { marks.append(link) }
    // 未决分两类：等确认、尚有分歧（沿用原一页纸「遗留的活」两列的说法）。
    return RecapLine(
      tag: RecapTypeTag(label: question.kind == .toVerify ? "等确认" : "尚有分歧"),
      tagProbe: "meeting.recap.question-kind.\(question.kind.rawValue)",
      text: bodyText(question.content.text, color: topicLink ? Tokens.V1.Color.ink : Tokens.V1.Color.ink2),
      quote: AnyView(quote(item)), marks: marks, hoverID: itemKey(item)
    ) {
      revisionDetail(question.content, key: itemKey(item))
      if !topicLink, let disagreement = question.disagreement {
        RecapDisagreementBox(disagreement: disagreement, names: referenceNames)
          .frame(maxWidth: Tokens.V1.Size.meetingReadingMeasure, alignment: .leading)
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
      .frame(maxWidth: Tokens.V1.Size.meetingReadingMeasure, alignment: .leading)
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
  private static let topicLinkTitleLimit = 12

  /// 超过 `limit` 个字时截断加省略号。
  fileprivate static func truncated(_ text: String, limit: Int) -> String {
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
    VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      if let title {
        RecapSectionHeader(title: title, number: topicNumber(for: id), phase: topicPhase(for: id))
          .padding(.bottom, Tokens.V1.Space.s2xs)
      }
      content()
    }
    .padding(.top, id == .overview ? Tokens.V1.Space.lg : Tokens.V1.Space.xl)
    .padding(.bottom, Tokens.V1.Space.md)
    .frame(maxWidth: .infinity, alignment: .leading)
    .overlay(alignment: .top) {
      if id != .overview {
        Rectangle().fill(Tokens.V1.Color.rule).frame(height: Tokens.V1.Size.controlRuleWidth)
      }
    }
    .id(id)
    .onGeometryChange(for: CGFloat.self) {
      $0.frame(in: .named(Self.coordinateSpace)).minY
    } action: { minY in
      tracker.tops[id] = minY
      refreshFocus()
    }
    .runtimeAccessibilityIdentifier("meeting.recap.section.\(id.probeKey)", probeLabel: title)
  }

  // MARK: - 导航

  /// 概要里的「议题 ›」在行内；记下目标，由外层统一执行。
  @State private var pendingJump: RecapSectionID?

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
    if reduceMotion {
      position.scrollTo(y: point.offset)
    } else {
      withAnimation(.easeOut(duration: Tokens.V1.Motion.base)) { position.scrollTo(y: point.offset) }
    }
  }

  /// 「原话」：出处取自同一版结算名字后的投影，撤回只认 `recap.withdrawn`。
  /// 探针标签带上各条出处的角色，验证弹层不露原始说话人占位符。
  private func quote(_ item: MeetingRecap.Item, sources resolved: [OriginalQuoteSource]? = nil) -> some View {
    let sources = resolved ?? OriginalQuote.sources(for: item, in: quoteRecap)
    return OriginalQuoteButton(sources: sources, isWithdrawn: recap.withdrawn.contains(item))
      .runtimeAccessibilityIdentifier(
        "meeting.recap.quote.\(itemKey(item))",
        probeLabel: sources.map { String(describing: $0.role) }.joined(separator: "|"))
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
    if reduceMotion {
      position.scrollTo(id: id, anchor: .top)
    } else {
      withAnimation(.easeOut(duration: Tokens.V1.Motion.base)) {
        position.scrollTo(id: id, anchor: .top)
      }
    }
  }

  /// 滚动时只在当前节真变了才写状态，不把每一帧升级成 SwiftUI 发布。
  private func refreshFocus() {
    if tracker.suppressUntilSettled { return }
    let order = navigableSections
    var current = order.first ?? .overview
    for id in order {
      if let top = tracker.tops[id], top <= Tokens.V1.Space.xl { current = id }
    }
    if tracker.isAtBottom, let last = order.last, (tracker.tops[last] ?? .infinity) < .infinity {
      current = last
    }
    if current != focused { focused = current }
    // 吸顶：当前是议题（或「其他」）且它的标题已滚出视口顶边。
    var pin: RecapSectionID?
    switch current {
    case .topic, .other: pin = (tracker.tops[current] ?? 0) < -Tokens.V1.Space.s3xs ? current : nil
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

private extension ReadingColumn {
  static func leadingInset(in pageWidth: CGFloat) -> CGFloat {
    max(Tokens.V1.Space.xl, (pageWidth - width) / 2)
  }
}

/// 右栏只收窄正文右侧，仍按整页宽度与会名对齐。
private struct RecapColumn: ViewModifier {
  let hasSidebar: Bool
  let pageWidth: CGFloat

  func body(content: Content) -> some View {
    if hasSidebar {
      content
        .frame(maxWidth: ReadingColumn.width, alignment: .leading)
        .padding(.leading, ReadingColumn.leadingInset(in: pageWidth))
        .padding(.trailing, Tokens.V1.Space.xl)
        .frame(maxWidth: .infinity, alignment: .leading)
    } else {
      content.readingColumn()
    }
  }
}

/// 页内跳转前的阅读位置。
private struct RecapReturnPoint: Equatable {
  let section: RecapSectionID
  let offset: CGFloat
}

/// 横条里的按钮身份，和正文分节的 id 分开，免得外层跳转滚到横条上。
private struct RecapBarItem: Hashable {
  let section: RecapSectionID
}

/// 滚动几何的落脚处：引用类型、不被观察，逐帧写入不触发重算。
private final class RecapSectionTracker {
  var tops: [RecapSectionID: CGFloat] = [:]
  var isAtBottom = false
  var offset: CGFloat = 0
  var suppressUntilSettled = false
}

/// 宽窗右侧目录。概要、议题与「其他」在前，分隔线下是行动清单、骨架、章节。
/// 不画整高竖线，目录与正文靠留白分开（票 08）。
private struct RecapContentsSidebar: View {
  let sections: [RecapSectionID]
  let focused: RecapSectionID
  let title: (RecapSectionID) -> String
  let number: (RecapSectionID) -> Int?
  let onSelect: (RecapSectionID) -> Void

  private var grouped: [RecapSectionID] {
    sections.filter { if case .topic = $0 { true } else { $0 == .other } }
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Tokens.V1.Space.s3xs) {
        Text("会议目录")
          .font(Tokens.V1.Text.strong.font)
          .foregroundStyle(Tokens.V1.Color.ink)
          .padding(.horizontal, Tokens.V1.Space.xs)
          .padding(.bottom, Tokens.V1.Space.xs)
        ForEach(sections, id: \.self) { id in
          if id != .overview, !grouped.contains(id), id == sections.first(where: { $0 != .overview && !grouped.contains($0) }) {
            Rectangle().fill(Tokens.V1.Color.rule)
              .frame(height: Tokens.V1.Size.controlRuleWidth)
              .padding(Tokens.V1.Space.xs)
          }
          item(id)
        }
      }
      .padding(.horizontal, Tokens.V1.Space.xs)
      .padding(.vertical, Tokens.V1.Space.sm)
    }

    .frame(maxHeight: .infinity, alignment: .top)
    .runtimeAccessibilityIdentifier("meeting.recap.toc")
  }

  private func phase(_ id: RecapSectionID) -> RecapTopicNumber.Phase {
    if id == focused { return .current }
    guard let here = sections.firstIndex(of: id), let now = sections.firstIndex(of: focused) else { return .upcoming }
    return here < now ? .read : .upcoming
  }

  private func item(_ id: RecapSectionID) -> some View {
    let selected = focused == id
    let read = phase(id) == .read && grouped.contains(id)
    return Button { onSelect(id) } label: {
      HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
        if grouped.contains(id) {
          Group {
            if let number = number(id) {
              RecapTopicNumber(number: number, phase: phase(id))
            } else {
              Color.clear.frame(width: Tokens.V1.Size.meetingTopicNumberSmall, height: 1)
            }
          }
          .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + Tokens.V1.Text.body.size * 0.35 }
        }
        Text(title(id))
          .font(Tokens.V1.Text.body.font)
          .foregroundStyle(selected ? Tokens.V1.Color.accent : read ? Tokens.V1.Color.ink3 : Tokens.V1.Color.ink2)
          .lineLimit(4)
          .fixedSize(horizontal: false, vertical: true)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, Tokens.V1.Space.xs)
      .padding(.vertical, Tokens.V1.Space.s2xs)
      .background(
        selected ? Tokens.V1.Color.accentSoft : .clear,
        in: RoundedRectangle(cornerRadius: Tokens.V1.Radius.sm))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .hoverRowBackground(cornerRadius: Tokens.V1.Radius.sm)
    .accessibilityAddTraits(selected ? .isSelected : [])
    .runtimeAccessibilityIdentifier(
      "meeting.recap.toc.\(id.probeKey)", probeLabel: selected ? "selected" : nil)
  }
}

/// 窄窗：目录收成正文上方一行，可横向滚动。序号和侧栏目录同一个组件、读过变浅（ui-polish F-08）；
/// 题名最多约 14 字，全名在悬停提示里；右缘渐隐，提示后面还有。
private struct RecapContentsBar: View {
  let sections: [RecapSectionID]
  let focused: RecapSectionID
  let title: (RecapSectionID) -> String
  let number: (RecapSectionID) -> Int?
  let onSelect: (RecapSectionID) -> Void

  private static let titleLimit = 14
  @State private var width: CGFloat = 0

  /// 横条首枚和正文阅读列左缘对齐：阅读列在可用宽度里居中，窄到不够时退到 `space-xl`。
  private var leadingInset: CGFloat {
    ReadingColumn.leadingInset(in: width)
  }

  private func phase(_ id: RecapSectionID) -> RecapTopicNumber.Phase {
    if id == focused { return .current }
    guard let here = sections.firstIndex(of: id), let now = sections.firstIndex(of: focused) else { return .upcoming }
    return here < now ? .read : .upcoming
  }

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: Tokens.V1.Space.xs) {
          ForEach(sections, id: \.self) { id in
            let selected = focused == id
            let name = title(id)
            Button { onSelect(id) } label: {
              HStack(spacing: Tokens.V1.Space.s2xs) {
                if let number = number(id) {
                  RecapTopicNumber(number: number, phase: phase(id))
                }
                Text(MeetingRecapPage.truncated(name, limit: Self.titleLimit))
                  .font(Tokens.V1.Text.meta.font)
                  .lineLimit(1)
                  .foregroundStyle(
                    selected ? Tokens.V1.Color.accent
                      : phase(id) == .read && number(id) != nil ? Tokens.V1.Color.ink3 : Tokens.V1.Color.ink2)
              }
              .padding(.horizontal, Tokens.V1.Space.sm)
              .frame(height: Tokens.V1.Size.controlSm)
              .background(
                selected ? Tokens.V1.Color.accentSoft : Tokens.V1.Color.paper,
                in: Capsule())
              .overlay {
                Capsule().strokeBorder(
                  selected ? Tokens.V1.Color.accentSoft : Tokens.V1.Color.rule,
                  lineWidth: Tokens.V1.Size.controlRuleWidth)
              }
              .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help(name)
            .accessibilityLabel(name)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .id(RecapBarItem(section: id))
            .runtimeAccessibilityIdentifier(
              "meeting.recap.tocbar.\(id.probeKey)", probeLabel: selected ? "selected" : nil)
          }
        }
        .padding(.leading, leadingInset)
        .padding(.trailing, Tokens.V1.Space.xl)
        .padding(.vertical, Tokens.V1.Space.xs)
      }
      .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
      .mask {
        HStack(spacing: .zero) {
          Rectangle()
          LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
            .frame(width: Tokens.V1.Space.xl)
        }
      }
      .onChange(of: focused) { _, id in proxy.scrollTo(RecapBarItem(section: id), anchor: .center) }
    }
    .overlay(alignment: .bottom) {
      Rectangle().fill(Tokens.V1.Color.rule).frame(height: Tokens.V1.Size.controlRuleWidth)
    }
    .runtimeAccessibilityIdentifier("meeting.recap.tocbar")
  }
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

  var body: some View {
    if !rows.isEmpty {
      VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
        RecapMarksRow(marks: [
          .toggle("已撤回的说法 · \(rows.count) 条", isOn: $isExpanded, probe: "meeting.recap.withdrawn.toggle")
        ])
        .padding(.top, Tokens.V1.Space.xs)
        .padding(.leading, Tokens.V1.Size.meetingRecapTagWidth + Tokens.V1.Space.sm)
        if isExpanded {
          VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
              RecapEvidenceLine(text: Text(row.content.text).strikethrough(true, color: Tokens.V1.Color.ink4), quote: quote(row))
            }
          }
          .frame(maxWidth: Tokens.V1.Size.meetingReadingMeasure, alignment: .leading)
          .padding(.leading, Tokens.V1.Size.meetingRecapTagWidth + Tokens.V1.Space.sm)
          .runtimeAccessibilityIdentifier("meeting.recap.withdrawn.rows")
        }
      }
    }
  }
}

private extension View {
  /// 没有类型标签的成段文字（引言行、章节视图）：缩进到正文列，宽度封顶 `reading-measure`，左缘和条目正文对齐。
  func bodyColumnIndent() -> some View {
    frame(maxWidth: Tokens.V1.Size.readingMeasure, alignment: .leading)
      .padding(.leading, Tokens.V1.Size.meetingRecapTagWidth + Tokens.V1.Space.sm)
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
        Text("✓ 已收敛")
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
