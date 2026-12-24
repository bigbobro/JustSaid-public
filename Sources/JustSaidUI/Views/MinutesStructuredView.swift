import JustSaidCore
import SwiftUI

/// 有规范化 `minutes.json` 时的中文纪要正文；这里只换呈现数据源，不改写落盘产物。
struct MinutesStructuredView: View {
  let document: MeetingMinutesDocument
  let titleMarkdownLine: String?
  /// 标题与第一节之间由 App 写的引言行(睡眠暂停的注意行等),原样画在标题下面。
  let preambleMarkdownLines: [String]
  let chapterMarkdown: String
  let onJumpToTranscript: ((TimeInterval) -> Void)?

  init?(
    document: MeetingMinutesDocument,
    minutesMarkdown: String,
    onJumpToTranscript: ((TimeInterval) -> Void)? = nil
  ) {
    guard
      let chapterMarkdown = Self.chapterMarkdown(in: minutesMarkdown),
      Self.hasEquivalentFiveSections(document: document, markdown: minutesMarkdown)
    else {
      return nil
    }
    self.document = Self.currentSections(document)
    self.titleMarkdownLine = Self.titleMarkdownLine(in: minutesMarkdown)
    self.preambleMarkdownLines = Self.preambleMarkdownLines(in: minutesMarkdown)
    self.chapterMarkdown = chapterMarkdown
    self.onJumpToTranscript = onJumpToTranscript
  }

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: Tokens.V1.Space.md) {
        if let titleMarkdownLine {
          MarkdownLineView(
            line: titleMarkdownLine,
            fontSize: textScale.size(Tokens.V1.Text.body.size)
          )
        }
        ForEach(Array(preambleMarkdownLines.enumerated()), id: \.offset) { _, line in
          MarkdownLineView(line: line, fontSize: textScale.size(Tokens.V1.Text.body.size))
        }

        MinutesSectionView(section: .coreConclusions) {
          let conclusions = document.markdownConclusions
          if conclusions.isEmpty {
            MinutesTextRow(text: MinutesSection.coreConclusions.emptyText)
          } else {
            ForEach(conclusions) { conclusion in
              MinutesTraceableTextRow(
                content: conclusion.content,
                onJumpToTranscript: onJumpToTranscript
              )
            }
          }
        }

        MinutesSectionView(section: .keyDiscussions) {
          if document.keyDiscussions.isEmpty {
            MinutesTextRow(text: MinutesSection.keyDiscussions.emptyText)
          } else {
            ForEach(Array(document.keyDiscussions.enumerated()), id: \.offset) { _, discussion in
              MinutesTraceableTextRow(
                content: discussion,
                onJumpToTranscript: onJumpToTranscript
              )
            }
          }
        }

        MinutesSectionView(section: .decisions) {
          if document.decisions.isEmpty {
            MinutesTextRow(text: MinutesSection.decisions.emptyText)
          } else {
            ForEach(Array(document.decisions.enumerated()), id: \.element.id) { index, decision in
              MinutesDecisionView(
                index: index + 1,
                decision: decision,
                onJumpToTranscript: onJumpToTranscript
              )
            }
          }
        }

        MinutesSectionView(section: .actionItems) {
          if document.actionItems.isEmpty {
            MinutesTextRow(text: MinutesSection.actionItems.emptyText)
          } else {
            ForEach(document.actionItems) { action in
              MinutesTraceableTextRow(
                text: action.text,
                anchor: action.recordedAt,
                evidence: action.evidence,
                onJumpToTranscript: onJumpToTranscript
              )
            }
          }
        }

        MinutesSectionView(section: .openQuestions) {
          if document.openQuestions.isEmpty {
            MinutesTextRow(text: MinutesSection.openQuestions.emptyText)
          } else {
            ForEach(document.openQuestions) { question in
              MinutesTraceableTextRow(
                content: question.content,
                disagreement: question.disagreement,
                onJumpToTranscript: onJumpToTranscript
              )
            }
          }
        }

        LazyVStack(alignment: .leading, spacing: 0) {
          ForEach(Array(chapterMarkdown.components(separatedBy: "\n").enumerated()), id: \.offset) {
            _, line in
            MarkdownLineView(
              line: line,
              fontSize: textScale.size(Tokens.V1.Text.body.size)
            )
          }
        }
        .runtimeAccessibilityIdentifier("library.minutes.structured.chapters")
      }
      .padding(.vertical, Tokens.V1.Space.lg)
      .leadingReadingColumn()
    }
    .runtimeAccessibilityIdentifier("library.minutes.structured")
  }

  @Environment(\.textScale) private var textScale

  /// 与失败构造同一组门:核对工作台入口要在「结构化视图可构造」时才出现,
  /// 复用这里的判定,不许在别处抄一份五节全等逻辑。
  static func canRender(document: MeetingMinutesDocument, minutesMarkdown: String) -> Bool {
    chapterMarkdown(in: minutesMarkdown) != nil
      && hasEquivalentFiveSections(document: document, markdown: minutesMarkdown)
  }

  /// 去掉同版关联里明确撤回的条目，与生成时写 minutes.md 的过滤同一口径
  /// （`PostMeetingPipeline` 按 `recapLinks.withdrawn` 跳过五类）。撤回只作证据，
  /// 不进五节；手改正文或错版本照样对不上，守卫不放松。
  static func currentSections(_ document: MeetingMinutesDocument) -> MeetingMinutesDocument {
    let withdrawn = Set(document.recapLinks?.withdrawn ?? [])
    guard !withdrawn.isEmpty else { return document }
    func current<T>(_ rows: [T], _ reference: (Int) -> MeetingRecap.Item) -> [T] {
      rows.enumerated().compactMap { withdrawn.contains(reference($0.offset)) ? nil : $0.element }
    }
    return MeetingMinutesDocument(
      version: document.version, suggestedTitle: document.suggestedTitle,
      topicTrail: document.topicTrail, usesTopicLayout: document.usesTopicLayout,
      coreConclusions: current(document.coreConclusions, MeetingRecap.Item.conclusion),
      keyDiscussions: current(document.keyDiscussions, MeetingRecap.Item.discussion),
      decisions: current(document.decisions, MeetingRecap.Item.decision),
      actionItems: document.actionItems.filter { !withdrawn.contains(.action($0.id)) },
      openQuestions: current(document.openQuestions, MeetingRecap.Item.question),
      skeleton: document.skeleton, unknownProperNouns: document.unknownProperNouns,
      speakerSuggestions: document.speakerSuggestions)
  }

  /// `章节视图` 是管线追加的最后一个二级标题。拿不准格式时返回 nil，宿主整页回落。
  static func chapterMarkdown(in markdown: String) -> String? {
    let lines = markdown.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    guard
      let chapterIndex = lines.lastIndex(where: {
        $0.trimmingCharacters(in: .whitespacesAndNewlines) == "## 章节视图"
      })
    else {
      return nil
    }
    if lines.indices.contains(chapterIndex + 1) {
      let hasLaterSection = lines[(chapterIndex + 1)...].contains {
        $0.trimmingCharacters(in: .whitespaces).hasPrefix("## ")
      }
      guard !hasLaterSection else { return nil }
    }
    return lines[chapterIndex...].joined(separator: "\n")
  }

  private static func titleMarkdownLine(in markdown: String) -> String? {
    markdown.split(separator: "\n", omittingEmptySubsequences: false)
      .map(String.init)
      .first {
        let line = $0.trimmingCharacters(in: .whitespacesAndNewlines)
        return line.hasPrefix("# ")
      }
  }

  /// 标题之后、第一个二级标题之前的引言行(`> ` 开头)。
  static func preambleMarkdownLines(in markdown: String) -> [String] {
    var lines: [String] = []
    for rawLine in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
      let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
      if line.hasPrefix("## ") { break }
      if line.hasPrefix("> ") { lines.append(line) }
    }
    return lines
  }

  private static let sectionHeadings = MinutesSection.allCases.map(\.rawValue)

  /// 存量会议可能同时留着旧 `minutes-full.md` 与较新的 sidecar；不同版绝不能混着画。
  private static func hasEquivalentFiveSections(
    document: MeetingMinutesDocument,
    markdown: String
  ) -> Bool {
    let chartLines = MeetingRecap(document: document).chartDiscussionLines
    guard let projected = projectedSections(in: markdown, hasCharts: chartLines != nil) else { return false }
    var expected = expectedSections(from: currentSections(document))
    if let chartLines {
      expected[1] = chartLines.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }
    return projected == expected
  }

  private static func expectedSections(
    from document: MeetingMinutesDocument
  ) -> [[String]] {
    let conclusions = document.markdownConclusions.map(\.content.text)
    let discussions = document.keyDiscussions.map {
      document.usesTopicLayout == true ? MeetingRecap.singleLine($0.text) : $0.text
    }
    var decisions: [String] = []
    for (index, decision) in document.decisions.enumerated() {
      decisions += [
        "决定 \(index + 1)",
        "问题：\(decision.issue)",
        "讨论方案：",
      ]
      if decision.options.isEmpty {
        decisions.append("未记录具体方案。")
      } else {
        decisions += decision.options.map { "\($0.speaker)：\($0.proposal)" }
      }
      decisions.append("决策依据：\(decision.rationale)")
    }
    let actions = document.actionItems.map(\.text)
    let openQuestions = document.openQuestions.map(\.content.text)
    return [
      conclusions.isEmpty ? [MinutesSection.coreConclusions.emptyText] : conclusions,
      discussions.isEmpty ? [MinutesSection.keyDiscussions.emptyText] : discussions,
      decisions.isEmpty ? [MinutesSection.decisions.emptyText] : decisions,
      actions.isEmpty ? [MinutesSection.actionItems.emptyText] : actions,
      openQuestions.isEmpty ? [MinutesSection.openQuestions.emptyText] : openQuestions,
    ]
  }

  private static func projectedSections(in markdown: String, hasCharts: Bool) -> [[String]]? {
    var result = Array(repeating: [String](), count: sectionHeadings.count)
    var seenHeadings: [String] = []
    var currentSection: Int?
    for rawLine in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
      let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
      if line.hasPrefix("## ") {
        let heading = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
        seenHeadings.append(heading)
        currentSection = sectionHeadings.firstIndex(of: heading)
        continue
      }
      guard !line.isEmpty else { continue }
      guard let currentSection else {
        // 第一节之前只认标题行与 App 写的引言行(睡眠暂停的注意行)。
        if seenHeadings.last == "章节视图"
          || (seenHeadings.isEmpty && (line.hasPrefix("# ") || line.hasPrefix("> ")))
        {
          continue
        }
        return nil
      }
      if currentSection == 1, hasCharts {
        result[currentSection].append(line)
        continue
      }
      if currentSection == 2, line.hasPrefix("### ") {
        result[currentSection].append(
          String(line.dropFirst(4)).trimmingCharacters(in: .whitespaces)
        )
        continue
      }
      guard line.hasPrefix("- ") || line.hasPrefix("* ") else { return nil }
      var text = String(line.dropFirst(2))
      if currentSection == 2 {
        for label in ["问题", "讨论方案", "决策依据"] {
          let marker = "**\(label)**"
          if text.hasPrefix(marker) {
            text = label + text.dropFirst(marker.count)
            break
          }
        }
      }
      result[currentSection].append(text)
    }
    guard seenHeadings == sectionHeadings + ["章节视图"] else { return nil }
    return result
  }
}

private enum MinutesSection: String, CaseIterable {
  case coreConclusions = "核心结论"
  case keyDiscussions = "关键讨论"
  case decisions = "决定"
  case actionItems = "待办"
  case openQuestions = "未决"

  var emptyText: String {
    self == .decisions ? "暂无明确决定。" : "无。"
  }

  var identifier: String {
    switch self {
    case .coreConclusions: return "library.minutes.structured.core-conclusions"
    case .keyDiscussions: return "library.minutes.structured.key-discussions"
    case .decisions: return "library.minutes.structured.decisions"
    case .actionItems: return "library.minutes.structured.action-items"
    case .openQuestions: return "library.minutes.structured.open-questions"
    }
  }
}

private struct MinutesSectionView<Content: View>: View {
  let section: MinutesSection
  @ViewBuilder let content: () -> Content

  @Environment(\.textScale) private var textScale

  var body: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      Text(section.rawValue)
        .readingText(Tokens.V1.Text.title, size: textScale.size(Tokens.V1.Text.title.size))
        .foregroundStyle(Tokens.V1.Color.ink)
        .padding(.top, Tokens.V1.Space.xs)
      content()
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .runtimeAccessibilityIdentifier(section.identifier)
  }
}

private struct MinutesTextRow: View {
  let text: String
  var isNested = false

  @Environment(\.textScale) private var textScale

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
      Circle()
        .fill(Tokens.V1.Color.ink4)
        .frame(width: Tokens.V1.Space.s2xs, height: Tokens.V1.Space.s2xs)
        .firstLineBullet(fontSize: textScale.size(Tokens.V1.Text.body.size))
      Text(text)
        .font(.system(size: textScale.size(Tokens.V1.Text.body.size)))
        .foregroundStyle(Tokens.V1.Color.ink2)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(.leading, isNested ? Tokens.V1.Space.sm : 0)
    .padding(.vertical, Tokens.V1.Space.s3xs)
  }
}

struct MinutesTraceableTextRow: View {
  let text: String
  let anchor: TranscriptAnchor?
  let evidence: SummaryEvidenceMark?
  let revision: SummaryRevisionTrace?
  let disagreement: SummaryDisagreement?
  let onJumpToTranscript: ((TimeInterval) -> Void)?
  /// 会议页的结果行前面已有结论类型徽标，不再画圆点，正文加重。
  var isResult = false

  @Environment(\.textScale) private var textScale
  @State private var localRevisionExpanded = false
  /// 宿主要记住展开态时(会议页去转写再回来)传进来;不传就只在这一行里记。
  var revisionExpanded: Binding<Bool>? = nil

  private var isRevisionExpanded: Binding<Bool> { revisionExpanded ?? $localRevisionExpanded }

  init(
    text: String,
    anchor: TranscriptAnchor?,
    evidence: SummaryEvidenceMark?,
    revision: SummaryRevisionTrace? = nil,
    disagreement: SummaryDisagreement? = nil,
    onJumpToTranscript: ((TimeInterval) -> Void)?,
    isResult: Bool = false
  ) {
    self.text = text
    self.anchor = anchor
    self.evidence = evidence
    self.revision = revision
    self.disagreement = disagreement
    self.onJumpToTranscript = onJumpToTranscript
    self.isResult = isResult
  }

  init(
    content: AnchoredText,
    disagreement: SummaryDisagreement? = nil,
    onJumpToTranscript: ((TimeInterval) -> Void)?,
    isResult: Bool = false,
    revisionExpanded: Binding<Bool>? = nil
  ) {
    self.init(
      text: content.text,
      anchor: content.anchor,
      evidence: content.evidence,
      revision: content.revision,
      disagreement: disagreement,
      onJumpToTranscript: onJumpToTranscript,
      isResult: isResult
    )
    self.revisionExpanded = revisionExpanded
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
      HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
        if !isResult {
          Circle()
            .fill(Tokens.V1.Color.ink4)
            .frame(width: Tokens.V1.Space.s2xs, height: Tokens.V1.Space.s2xs)
            .firstLineBullet(fontSize: textScale.size(Tokens.V1.Text.body.size))
        }
        VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
          Text(text)
            .font(.system(size: textScale.size(Tokens.V1.Text.body.size), weight: isResult ? .semibold : .regular))
            .foregroundStyle(isResult ? Tokens.V1.Color.ink : Tokens.V1.Color.ink2)
            .fixedSize(horizontal: false, vertical: true)
          HStack(spacing: Tokens.V1.Space.s2xs) {
            MinutesEvidenceBadge(
              mark: evidence,
              isRepresentedByRevision: revision != nil
            )
            MinutesAnchorButton(anchor: anchor, onJump: onJumpToTranscript)
            if let revision {
              RevisionDisclosureButton(
                revision: revision,
                isExpanded: isRevisionExpanded
              )
              .runtimeAccessibilityIdentifier("library.minutes.revision-toggle")
            }
          }
        }
      }

      if isRevisionExpanded.wrappedValue, let revision {
        RevisionTraceView(
          revision: revision,
          onJumpToTranscript: onJumpToTranscript
        )
        .padding(.leading, Tokens.V1.Space.sm)
        .runtimeAccessibilityIdentifier("library.minutes.revision-trace")
      }
      if let disagreement {
        DisagreementTraceView(
          disagreement: disagreement,
          onJumpToTranscript: onJumpToTranscript
        )
        .padding(.leading, Tokens.V1.Space.sm)
        .runtimeAccessibilityIdentifier("library.minutes.disagreement")
      }
    }
    .padding(.vertical, Tokens.V1.Space.s3xs)
  }
}

private struct MinutesEvidenceBadge: View {
  let mark: SummaryEvidenceMark?
  let isRepresentedByRevision: Bool

  @ViewBuilder
  var body: some View {
    switch mark {
    case .confirmed:
      SummaryMarkerBadge(kind: .convergence, label: "✓ 已确认")
        .runtimeAccessibilityIdentifier("library.minutes.evidence.confirmed")
    case .toVerify:
      SummaryMarkerBadge(kind: .toVerify)
        .runtimeAccessibilityIdentifier("library.minutes.evidence.to-verify")
    case .corrected where !isRepresentedByRevision:
      SummaryMarkerBadge(kind: .revision)
        .runtimeAccessibilityIdentifier("library.minutes.evidence.corrected")
    case .corrected, nil:
      EmptyView()
    }
  }
}

private struct MinutesAnchorButton: View {
  let anchor: TranscriptAnchor?
  let onJump: ((TimeInterval) -> Void)?

  var body: some View {
    if let anchor, anchor.seconds != nil, let onJump {
      TranscriptAnchorButton(anchor: anchor, onJump: onJump)
        .runtimeAccessibilityIdentifier("library.minutes.anchor")
    }
  }
}

private struct MinutesDecisionView: View {
  let index: Int
  let decision: MeetingDecision
  let onJumpToTranscript: ((TimeInterval) -> Void)?

  @Environment(\.textScale) private var textScale

  var body: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
      HStack(spacing: Tokens.V1.Space.s2xs) {
        Text("决定 \(index)")
          .font(.system(size: textScale.size(Tokens.V1.Text.body.size), weight: .semibold))
          .foregroundStyle(Tokens.V1.Color.ink)
        MinutesAnchorButton(anchor: decision.anchor, onJump: onJumpToTranscript)
      }
      .padding(.top, Tokens.V1.Space.xs)
      MinutesTextRow(text: "问题：\(decision.issue)")
      MinutesTextRow(text: "讨论方案：")
      if decision.options.isEmpty {
        MinutesTextRow(text: "未记录具体方案。", isNested: true)
      } else {
        ForEach(decision.options) { option in
          MinutesTextRow(
            text: "\(option.speaker)：\(option.proposal)",
            isNested: true
          )
        }
      }
      MinutesTextRow(text: "决策依据：\(decision.rationale)")
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}
