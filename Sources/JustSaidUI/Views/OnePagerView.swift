import AppKit
import JustSaidCore
import SwiftUI

/// 速记要点的一节。没有二级标题，进目录的是各节的标题。
enum OnePagerSection: String, CaseIterable {
  case conclusions = "关键结论"
  case skeleton = "要点"
  case actions = "替你记"
  case openWork = "遗留的活"

  var key: String { "quick-\(self)" }

  func title(in document: MeetingMinutesDocument) -> String {
    self == .skeleton && document.skeleton?.blocks.isEmpty == false ? "图表" : rawValue
  }

  /// 画出来的各节，按先后。
  static func shown(in document: MeetingMinutesDocument) -> [OnePagerSection] {
    allCases.filter { section in
      switch section {
      case .conclusions: !document.coreConclusions.isEmpty || !document.decisions.isEmpty
      case .skeleton:
        document.skeleton?.blocks.isEmpty == false || document.skeleton?.fallbackPoints.isEmpty == false
          || !document.keyDiscussions.isEmpty
      case .actions: !document.actionItems.isEmpty
      case .openWork: !document.openQuestions.isEmpty
      }
    }
  }
}

/// 会后详情的默认首屏。结构化 sidecar 可用时忠实呈现六原语；旧会议只显示
/// 从现有纪要保守提取的要点，不反推结论类型、负责人或转写锚点。
struct OnePagerView<Trailing: View>: View {
  let document: MeetingMinutesDocument
  let isLegacyFallback: Bool
  /// 退化来源是会中速记(正式纪要还没生成),不是没有骨架的旧会议(10-06)。
  let isQuickDraft: Bool
  let hidesAllHistoryTopics: Bool
  /// 落盘留痕话题，只用于给既有 topicTrail 证明章节起点；不改写一页纸内容。
  let topics: [SummaryTopic]
  let onJumpToTranscript: (TimeInterval) -> Void
  var scrollOffset: Binding<CGFloat>? = nil
  /// 本场的提示，排在滚动内容最上面。
  let notice: AnyView?
  /// 和目录共用：读到哪一节、要跳到哪一节。
  let focus: MeetingContentsFocus?
  /// 尾部插槽:正式纪要正文挂在这里。一页纸就是结构化纪要本身
  /// (`MeetingArtifactProjection.onePager` 直接返回 `structuredMinutes`),
  /// 两者同一份、同一版本,所以合成一页(owner 2026-09-20)。
  let trailing: Trailing

  @Environment(\.textScale) private var textScale

  init(
    document: MeetingMinutesDocument,
    isLegacyFallback: Bool,
    isQuickDraft: Bool = false,
    hidesAllHistoryTopics: Bool = false,
    topics: [SummaryTopic] = [],
    onJumpToTranscript: @escaping (TimeInterval) -> Void,
    scrollOffset: Binding<CGFloat>? = nil,
    notice: AnyView? = nil,
    focus: MeetingContentsFocus? = nil,
    @ViewBuilder trailing: () -> Trailing = { EmptyView() }
  ) {
    self.document = document
    self.isLegacyFallback = isLegacyFallback
    self.isQuickDraft = isQuickDraft
    self.hidesAllHistoryTopics = hidesAllHistoryTopics
    self.topics = topics
    self.onJumpToTranscript = onJumpToTranscript
    self.scrollOffset = scrollOffset
    self.notice = notice
    self.focus = focus
    self.trailing = trailing()
  }

  var body: some View {
    let sections = OnePagerSection.shown(in: document)
    TrackedReadingScroll(sections: sections.map(\.key), focus: focus, offset: scrollOffset) {
      VStack(alignment: .leading, spacing: .zero) {
        Group {
          if isLegacyFallback {
            NoticeAfter(inset: Tokens.V1.Space.md) {
              VStack(spacing: .zero) { notice }
              legacyNotice(empty: sections.isEmpty)
            }
          } else {
            notice
          }
        }
        .leadingReadingColumn()
        // 节距 32，一半算在各节里，点目录跳过来时标题不贴着顶边。
        VStack(alignment: .leading, spacing: Tokens.V1.Space.md) {
          if !document.topicTrail.isEmpty { topicTrail.padding(.top, Tokens.V1.Space.md) }
          ForEach(sections, id: \.self) { section in
            switch section {
            case .conclusions: conclusionsBand
            case .skeleton: skeletonSection
            case .actions: actionsSection
            case .openWork: openWorkSection
            }
          }
          trailing
        }
        .padding(.top, Tokens.V1.Space.xs)
        .padding(.bottom, Tokens.V1.Space.lg)
        .leadingReadingColumn()
      }
    }
    .runtimeAccessibilityIdentifier("library.one-page")
  }

  private var topicTrail: some View {
    HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.sm) {
      Text("话题脉络")
        .font(Tokens.V1.Text.micro.scaled(textScale).font)
        .foregroundStyle(Tokens.V1.Color.ink3)
        .fixedSize()
      OnePagerTopicTrailLayout {
        ForEach(Array(document.topicTrail.enumerated()), id: \.offset) { index, item in
          HStack(spacing: Tokens.V1.Space.xs) {
            topicTrailItem(item, index: index)
            if index < document.topicTrail.count - 1 {
              Image(systemName: "arrow.right")
                .font(Tokens.V1.Text.micro.scaled(textScale).font)
                .foregroundStyle(Tokens.V1.Color.ink4)
                .accessibilityHidden(true)
            }
          }
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .runtimeAccessibilityIdentifier("one-page.topic-trail")
  }

  /// 只给能由同名留痕或纪要自身锚定讨论证明位置的项补点击；拿不准就保持文字。
  @ViewBuilder
  private func topicTrailItem(_ item: String, index: Int) -> some View {
    if let seconds = OnePagerTopicNavigation.startSeconds(
      for: item,
      in: topics,
      anchoredDiscussions: document.keyDiscussions
    ) {
      Button(item) {
        onJumpToTranscript(seconds)
      }
      .buttonStyle(.textAction)
      .font(.system(size: textScale.size(Tokens.V1.Text.label.size)))
      .foregroundStyle(Tokens.V1.Color.accent)
      .help("跳到完整转写 \(MeetingClock.label(seconds: seconds))")
      .runtimeAccessibilityIdentifier("one-page.topic-trail.item-\(index)")
    } else {
      Text(item)
        .font(.system(size: textScale.size(Tokens.V1.Text.label.size)))
        .foregroundStyle(Tokens.V1.Color.ink2)
        .runtimeAccessibilityIdentifier("one-page.topic-trail.unavailable-\(index)")
    }
  }

  private func legacyNotice(empty: Bool) -> some View {
    let text: String
    if isQuickDraft && empty && hidesAllHistoryTopics {
      text = "正式纪要还没生成。会中的要点都来自不进纪要的内容，没有显示。"
    } else if isQuickDraft {
      text = empty
        ? "正式纪要还没生成，会中也没有记下要点。"
        : "正式纪要还没生成，下面是会中速记拼出的要点。"
    } else {
      text = "这场旧会议没有类型化骨架，已退化为纪要要点；原文没有被改写。"
    }
    return NoticeShell(level: .info, systemImage: "list.bullet.rectangle", text: text) { EmptyView() }
      .runtimeAccessibilityIdentifier(
        isQuickDraft ? "one-page.quick-draft-notice" : "one-page.legacy-fallback", probeLabel: text)
  }

  private var conclusionsBand: some View {
    section(.conclusions, identifier: "one-page.conclusions", count: orderedConclusions.count) {
      VStack(alignment: .leading, spacing: Tokens.V1.Space.sm) {
        ForEach(orderedConclusions) { conclusion in
          OnePagerHoverCopyRow(
            copyText: OnePagerCopyText.conclusion(conclusion),
            identifier: "one-page.conclusion-copy"
          ) {
            HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
              RecapTypeTag(label: conclusion.kind.recapLabel, emphasized: conclusion.kind == .decision)
                .accessibilityLabel("结论类型：\(conclusion.kind.recapLabel)")
              VStack(alignment: .leading, spacing: Tokens.V1.Space.s3xs) {
                bodyText(conclusion.content.text, isStrong: true)
                EvidenceText(mark: conclusion.content.evidence)
              }
              .frame(maxWidth: .infinity, alignment: .leading)
              anchorColumn(conclusion.content.anchor)
            }
          }
        }
        if !document.decisions.isEmpty {
          Text("取舍")
            .font(Tokens.V1.Text.micro.font)
            .foregroundStyle(Tokens.V1.Color.ink3)
            .padding(.top, Tokens.V1.Space.xs)
          ForEach(document.decisions) { decision in
            OnePagerHoverCopyRow(
              copyText: OnePagerCopyText.decision(decision),
              identifier: "one-page.decision-copy"
            ) {
              VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
                HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
                  bodyText(decision.issue, isStrong: true).frame(maxWidth: .infinity, alignment: .leading)
                  anchorColumn(decision.anchor)
                }
                ForEach(decision.options) { option in
                  HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.s2xs) {
                    bodyText("\(option.speaker)：", color: Tokens.V1.Color.ink3, isStrong: true)
                    bodyText(option.proposal, color: Tokens.V1.Color.ink2)
                      .frame(maxWidth: .infinity, alignment: .leading)
                    anchorColumn(option.anchor)
                  }
                }
                if !decision.rationale.isEmpty {
                  bodyText("依据：\(decision.rationale)", color: Tokens.V1.Color.ink3)
                }
              }
            }
          }
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  /// 会议内容的正文字，跟着阅读字号走。
  private func bodyText(
    _ text: String, color: Color = Tokens.V1.Color.ink, isStrong: Bool = false
  ) -> some View {
    Text(text)
      .fontWeight(isStrong ? .semibold : nil)
      .readingText(size: textScale.size(Tokens.V1.Text.body.size))
      .foregroundStyle(color)
      .fixedSize(horizontal: false, vertical: true)
  }

  private func anchorColumn(_ anchor: TranscriptAnchor?) -> some View {
    TranscriptAnchorButton(anchor: anchor, onJump: onJumpToTranscript)
      .frame(width: Tokens.V1.Size.meetingAnchorWidth, alignment: .trailing)
  }

  @ViewBuilder
  private var skeletonSection: some View {
    let blocks = document.skeleton?.blocks ?? []
    let fallback =
      document.skeleton?.fallbackPoints.isEmpty == false
      ? document.skeleton?.fallbackPoints ?? []
      : document.keyDiscussions

    section(.skeleton, identifier: "one-page.skeleton") {
      if !blocks.isEmpty {
        VStack(alignment: .leading, spacing: Tokens.V1.Space.sm) {
          ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
            block.makeView(onJumpToTranscript: onJumpToTranscript)
          }
        }
      } else if !fallback.isEmpty {
        VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
          ForEach(Array(fallback.enumerated()), id: \.offset) { _, point in
            AnchoredOnePagerRow(
              content: point,
              onJumpToTranscript: onJumpToTranscript
            )
          }
        }
        .runtimeAccessibilityIdentifier("one-page.skeleton-fallback")
      }
    }
  }

  private var actionsSection: some View {
    section(.actions, identifier: "one-page.actions", count: orderedActions.count) {
      VStack(alignment: .leading, spacing: Tokens.V1.Space.sm) {
        ForEach(Array(orderedActions.enumerated()), id: \.element.id) { index, item in
          OnePagerHoverCopyRow(
            copyText: OnePagerCopyText.actionItem(index: index, action: item),
            identifier: "one-page.action-copy"
          ) {
            HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
              RecapTypeTag(label: item.ownership == .me ? "我的" : "行动", emphasized: item.ownership == .me)
              VStack(alignment: .leading, spacing: Tokens.V1.Space.s3xs) {
                bodyText(item.text)
                HStack(spacing: Tokens.V1.Space.xs) {
                  Text(item.displayOwner)
                    .font(Tokens.V1.Text.meta.font)
                    .foregroundStyle(Tokens.V1.Color.ink2)
                  EvidenceText(mark: item.evidence)
                }
                if let deadline = item.deadline {
                  Text("时限：\(deadline)")
                    .font(Tokens.V1.Text.meta.font)
                    .foregroundStyle(Tokens.V1.Color.ink2)
                    .runtimeAccessibilityIdentifier("one-page.action-deadline")
                }
                ForEach(item.updates) { update in
                  HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.s2xs) {
                    Image(systemName: "arrow.turn.down.right")
                      .font(Tokens.V1.Text.micro.font)
                      .foregroundStyle(Tokens.V1.Color.ink4)
                      .accessibilityHidden(true)
                    bodyText(update.text, color: Tokens.V1.Color.ink3)
                      .frame(maxWidth: .infinity, alignment: .leading)
                    anchorColumn(update.anchor)
                  }
                }
              }
              .frame(maxWidth: .infinity, alignment: .leading)
              anchorColumn(item.recordedAt)
            }
          }
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  private var openWorkSection: some View {
    section(.openWork, identifier: "one-page.open-work", count: document.openQuestions.count) {
      // 没有内容的那一类整块不画，不留一块写着「无」的空栏（README「整块没内容不画」）。
      let kinds = [MeetingOpenItemKind.toVerify, .disagreement].filter { kind in
        document.openQuestions.contains { $0.kind == kind }
      }
      VStack(alignment: .leading, spacing: Tokens.V1.Space.md) {
        ForEach(kinds, id: \.self) { openWorkGroup(kind: $0) }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  private func openWorkGroup(kind: MeetingOpenItemKind) -> some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      Text(kind == .toVerify ? "待核" : "⚑ 尚有分歧")
        .font(Tokens.V1.Text.micro.font)
        .foregroundStyle(kind == .toVerify ? Tokens.V1.Color.warn : Tokens.V1.Color.disagreement)
      ForEach(document.openQuestions.filter { $0.kind == kind }) { item in
        HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
          VStack(alignment: .leading, spacing: Tokens.V1.Space.s3xs) {
            bodyText(item.content.text, color: Tokens.V1.Color.ink2)
            EvidenceText(mark: item.content.evidence)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          anchorColumn(item.content.anchor)
        }
      }
    }
  }

  private var orderedConclusions: [MeetingConclusion] {
    document.coreConclusions.enumerated().sorted { lhs, rhs in
      let lhsRank = conclusionRank(lhs.element.kind)
      let rhsRank = conclusionRank(rhs.element.kind)
      return lhsRank == rhsRank ? lhs.offset < rhs.offset : lhsRank < rhsRank
    }.map(\.element)
  }

  private var orderedActions: [SummaryActionItem] {
    SummaryActionItem.mineFirst(document.actionItems)
  }

  private func conclusionRank(_ kind: MeetingConclusionKind) -> Int {
    switch kind {
    case .decision: return 0
    case .consensus: return 1
    case .direction: return 2
    }
  }

  /// 正文里的一节：章题加内容，不套卡，节与节之间靠留白。计数是灰字，贴行宽右缘。
  private func section<Content: View>(
    _ section: OnePagerSection,
    identifier: String,
    count: Int? = nil,
    @ViewBuilder content: () -> Content
  ) -> some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.sm) {
      HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
        RecapSectionHeader(title: section.title(in: document), textStyle: Tokens.V1.Text.chapter)
        if let count { sectionNote("\(count) 项") }
      }
      content()
    }
    .padding(.top, Tokens.V1.Space.md)
    .frame(maxWidth: .infinity, alignment: .leading)
    .readingSection(section.key)
    .runtimeAccessibilityIdentifier(identifier)
  }

  private func sectionNote(_ text: String) -> some View {
    Text(text)
      .font(Tokens.V1.Text.meta.font)
      .monospacedDigit()
      .foregroundStyle(Tokens.V1.Color.ink3)
      .fixedSize()
  }
}

/// 速记要点自己的提示接在本场别的提示后面；上面一条都没有时补上离页头的距离。
private struct NoticeAfter: Layout {
  let inset: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let (top, own) = heights(proposal.width, subviews)
    return CGSize(width: proposal.width ?? 0, height: top + own)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    let (top, own) = heights(bounds.width, subviews)
    subviews[0].place(at: bounds.origin, proposal: .init(width: bounds.width, height: nil))
    subviews[1].place(
      at: CGPoint(x: bounds.minX, y: bounds.minY + top), proposal: .init(width: bounds.width, height: own))
  }

  private func heights(_ width: CGFloat?, _ subviews: Subviews) -> (CGFloat, CGFloat) {
    let sizes = subviews.map { $0.sizeThatFits(.init(width: width, height: nil)).height }
    return (sizes[0] > 0 ? sizes[0] : inset, sizes[1])
  }
}

/// 一页纸话题脉络的保守导航：同名留痕优先；真实产物标题不一致时，只从纪要自身
/// 已落盘的关键讨论锚点里做确定性词项匹配。没有足够文字证据就保持不可点。
/// public：验证程序可直接覆盖同名、锚点兜底与弱匹配三臂。
public enum OnePagerTopicNavigation {
  public static func startSeconds(
    for trailItem: String,
    in topics: [SummaryTopic],
    anchoredDiscussions: [AnchoredText] = []
  ) -> TimeInterval? {
    let title = trailItem.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !title.isEmpty else { return nil }

    if let topic = topics.first(where: {
      $0.title.trimmingCharacters(in: .whitespacesAndNewlines) == title
    }),
      let seconds = ChapterNavigation.startSeconds(for: topic)
    {
      return seconds
    }

    let queryTerms = navigationTerms(in: title)
    guard !queryTerms.isEmpty else { return nil }
    let candidates = anchoredDiscussions.compactMap { discussion -> NavigationCandidate? in
      guard let seconds = discussion.anchor?.seconds else { return nil }
      let candidateTerms = navigationTerms(in: discussion.text)
      let asciiMatches = queryTerms.ascii.intersection(candidateTerms.ascii)
      let hanMatches = queryTerms.hanBigrams.intersection(candidateTerms.hanBigrams)
      let score: Int
      if !asciiMatches.isEmpty {
        score = asciiMatches.reduce(0) { $0 + $1.count + 2 } * 4 + hanMatches.count
      } else {
        guard hanMatches.count >= 2 else { return nil }
        score = hanMatches.count
      }
      return NavigationCandidate(seconds: seconds, score: score)
    }
    return candidates.sorted {
      $0.score == $1.score
        ? $0.seconds < $1.seconds
        : $0.score > $1.score
    }.first?.seconds
  }

  private struct NavigationTerms {
    let ascii: Set<String>
    let hanBigrams: Set<String>

    var isEmpty: Bool {
      ascii.isEmpty && hanBigrams.isEmpty
    }
  }

  private struct NavigationCandidate {
    let seconds: TimeInterval
    let score: Int
  }

  private static let ignoredASCIITerms: Set<String> = [
    "and", "are", "for", "from", "in", "into", "of", "on", "that", "the", "this", "to",
    "was", "with",
  ]

  private static let ignoredHanBigrams: Set<String> = [
    "方案", "讨论", "确认", "调整", "内容", "问题", "时间", "应用", "是否", "计划", "反馈",
    "后续", "进行", "相关", "以及", "中的", "后的", "可以", "需要", "实现", "能力", "流程",
    "设备", "范围", "评估", "路径", "会议", "工作", "情况", "关于",
  ]

  private static func navigationTerms(in text: String) -> NavigationTerms {
    let ascii = Set(
      runs(in: text, matching: isASCIIAlphaNumeric)
        .map { $0.lowercased() }
        .filter { $0.count >= 2 && !ignoredASCIITerms.contains($0) }
    )
    let hanBigrams = Set(
      runs(in: text, matching: isHan).flatMap { run -> [String] in
        let characters = Array(run)
        guard characters.count >= 2 else { return [] }
        return (0..<(characters.count - 1)).compactMap { index in
          let bigram = String(characters[index...index + 1])
          return ignoredHanBigrams.contains(bigram) ? nil : bigram
        }
      }
    )
    return NavigationTerms(ascii: ascii, hanBigrams: hanBigrams)
  }

  private static func runs(
    in text: String,
    matching predicate: (Unicode.Scalar) -> Bool
  ) -> [String] {
    var result: [String] = []
    var current = ""
    for scalar in text.unicodeScalars {
      if predicate(scalar) {
        current.append(contentsOf: String(scalar))
      } else if !current.isEmpty {
        result.append(current)
        current = ""
      }
    }
    if !current.isEmpty {
      result.append(current)
    }
    return result
  }

  private static func isASCIIAlphaNumeric(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 48...57, 65...90, 97...122:
      return true
    default:
      return false
    }
  }

  private static func isHan(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x3400...0x4DBF, 0x4E00...0x9FFF:
      return true
    default:
      return false
    }
  }
}

/// 单用途换行布局：保持既有“话题 → 话题”阅读顺序，同时让每个话题拥有独立点击热区。
private struct OnePagerTopicTrailLayout: Layout {
  private struct Placement {
    let origin: CGPoint
    let size: CGSize
  }

  func sizeThatFits(
    proposal: ProposedViewSize,
    subviews: Subviews,
    cache: inout ()
  ) -> CGSize {
    measure(proposedWidth: proposal.width, subviews: subviews).size
  }

  func placeSubviews(
    in bounds: CGRect,
    proposal: ProposedViewSize,
    subviews: Subviews,
    cache: inout ()
  ) {
    let measured = measure(proposedWidth: bounds.width, subviews: subviews)
    for (subview, placement) in zip(subviews, measured.placements) {
      subview.place(
        at: CGPoint(
          x: bounds.minX + placement.origin.x,
          y: bounds.minY + placement.origin.y
        ),
        anchor: .topLeading,
        proposal: ProposedViewSize(placement.size)
      )
    }
  }

  private func measure(
    proposedWidth: CGFloat?,
    subviews: Subviews
  ) -> (size: CGSize, placements: [Placement]) {
    let maximumWidth =
      proposedWidth.flatMap { $0.isFinite ? max(0, $0) : nil }
      ?? CGFloat.greatestFiniteMagnitude
    let childProposal = ProposedViewSize(
      width: maximumWidth.isFinite ? maximumWidth : nil,
      height: nil
    )
    var placements: [Placement] = []
    var x: CGFloat = 0
    var y: CGFloat = 0
    var rowHeight: CGFloat = 0
    var contentWidth: CGFloat = 0

    for subview in subviews {
      let size = subview.sizeThatFits(childProposal)
      if x > 0, x + size.width > maximumWidth {
        x = 0
        y += rowHeight + Tokens.V1.Space.s2xs
        rowHeight = 0
      }
      placements.append(Placement(origin: CGPoint(x: x, y: y), size: size))
      contentWidth = max(contentWidth, x + size.width)
      x += size.width + Tokens.V1.Space.xs
      rowHeight = max(rowHeight, size.height)
    }

    return (
      CGSize(
        width: maximumWidth.isFinite ? min(maximumWidth, contentWidth) : contentWidth,
        height: placements.isEmpty ? 0 : y + rowHeight
      ),
      placements
    )
  }
}

/// 一页纸单条复制文本。行动项直接用 `ActionItemsRenderer.renderPlainText` 渲染这一条
/// （含 [待核] 与更新行），只换掉序号，与整份行动清单同一套写法，不在 UI 侧另拼。
enum OnePagerCopyText {
  static func actionItem(index: Int, action: SummaryActionItem) -> String {
    let single = MeetingMinutesDocument(
      coreConclusions: [], keyDiscussions: [], decisions: [], actionItems: [action], openQuestions: [])
    guard
      let rendered = ActionItemsRenderer.renderPlainText(
        title: "", recap: MeetingRecap(document: single), names: [:])
    else { return action.text }
    let body = rendered.split(separator: "\n", omittingEmptySubsequences: false).dropFirst()
      .joined(separator: "\n").trimmingCharacters(in: .newlines)
    return body.hasPrefix("1. ") ? "\(index + 1). " + body.dropFirst(3) : body
  }

  /// 结论正文。拍板/共识/方向与 [待核]/已修正/已确认不混入。
  static func conclusion(_ conclusion: MeetingConclusion) -> String {
    conclusion.content.text
  }

  /// 决策对账一条：议题 + 各方方案 + 依据。无徽标。
  static func decision(_ decision: MeetingDecision) -> String {
    var lines = [decision.issue]
    for option in decision.options {
      lines.append("\(option.speaker)：\(option.proposal)")
    }
    if !decision.rationale.isEmpty {
      lines.append("依据：\(decision.rationale)")
    }
    return lines.joined(separator: "\n")
  }
}

/// 行 hover 出复制小钮。钮走 overlay，不挤既有布局；成功反馈对齐 G2：
/// 仅 pasteboard 写入成功后亮「已复制 ✓」，1.5 秒后熄。
private struct OnePagerHoverCopyRow<Content: View>: View {
  let copyText: String
  let identifier: String
  let content: Content

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var isHovering = false
  @State private var didCopy = false
  @State private var resetTask: Task<Void, Never>?

  init(
    copyText: String,
    identifier: String,
    @ViewBuilder content: () -> Content
  ) {
    self.copyText = copyText
    self.identifier = identifier
    self.content = content()
  }

  var body: some View {
    // 常驻槽位,不用 overlay。overlay 放在哪都会压住东西:压右上角就盖掉时间戳,
    // 让开时间戳就压到长文本的末行(owner 2026-09-20 两次实拍)。
    // 给它一条自己的窄列,内容永远排不到那里,就压不着任何东西;
    // 不悬停时只是透明,布局不跳。
    HStack(alignment: .top, spacing: Tokens.V1.Space.xs) {
      content
        .frame(maxWidth: .infinity, alignment: .leading)
      Button(action: copy) {
        Image(systemName: didCopy ? "checkmark" : "doc.on.doc")
          .font(Tokens.V1.Text.micro.font)
          .foregroundStyle(didCopy ? Tokens.V1.Color.ok : Tokens.V1.Color.ink3)
      }
      .buttonStyle(.plain)
      .help(didCopy ? "已复制" : "复制这条")
      .accessibilityLabel(didCopy ? "已复制" : "复制")
      .runtimeAccessibilityIdentifier(identifier)
      .frame(width: Tokens.V1.Size.control, alignment: .trailing)
      .opacity(isHovering || didCopy ? 1 : 0)
      .allowsHitTesting(isHovering || didCopy)
      .animation(reduceMotion ? nil : .easeOut(duration: Tokens.V1.Motion.fast), value: isHovering)
      .animation(reduceMotion ? nil : .easeOut(duration: Tokens.V1.Motion.fast), value: didCopy)
    }
    .onHover { hovering in
      isHovering = hovering
    }
  }

  private func copy() {
    NSPasteboard.general.clearContents()
    guard NSPasteboard.general.setString(copyText, forType: .string) else { return }
    didCopy = true
    resetTask?.cancel()
    resetTask = Task { @MainActor in
      try? await Task.sleep(for: .seconds(1.5))
      guard !Task.isCancelled else { return }
      didCopy = false
    }
  }
}

private struct AnchoredOnePagerRow: View {
  let content: AnchoredText
  let onJumpToTranscript: (TimeInterval) -> Void
  @Environment(\.textScale) private var textScale

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
      Circle()
        .fill(Tokens.V1.Color.ink4)
        .frame(width: Tokens.V1.Space.s2xs, height: Tokens.V1.Space.s2xs)
        .firstLineBullet(fontSize: textScale.size(Tokens.V1.Text.body.size))
      VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
        Text(content.text)
          .readingText(size: textScale.size(Tokens.V1.Text.body.size))
          .foregroundStyle(Tokens.V1.Color.ink2)
          .fixedSize(horizontal: false, vertical: true)
        EvidenceText(mark: content.evidence)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      EvidenceConfirmedTick(mark: content.evidence)
      TranscriptAnchorButton(anchor: content.anchor, onJump: onJumpToTranscript)
        .frame(width: Tokens.V1.Size.meetingAnchorWidth, alignment: .trailing)
    }
  }
}

/// 证据记号。
///
/// 「待核」与「已修正」要你动手或者提醒你这句被改过,值得单独一行;
/// 「已确认」是常态,原来也占一整行,一屏十条结论就多出十行只写着「已确认」的字,
/// 读起来很碎(owner 2026-09-20)。它缩成句末一枚小勾,不再另占一行。
private struct EvidenceText: View {
  let mark: SummaryEvidenceMark?

  @ViewBuilder
  var body: some View {
    switch mark {
    case .toVerify:
      Text("待核")
        .font(Tokens.V1.Text.meta.font)
        .foregroundStyle(Tokens.V1.Color.warn)
    case .corrected:
      SummaryMarkerBadge(kind: .revision, label: "已修正")
    case .confirmed:
      EmptyView()
    case nil:
      EmptyView()
    }
  }
}

/// 句末的「已确认」小勾。只在确认态出现,不占行。
private struct EvidenceConfirmedTick: View {
  let mark: SummaryEvidenceMark?

  @ViewBuilder
  var body: some View {
    if mark == .confirmed {
      SummaryMarkerBadge(kind: .convergence, label: "✓")
        .accessibilityLabel("已确认")
    }
  }
}
