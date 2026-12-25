import AppKit
import JustSaidCore
import SwiftUI

/// 完整转写读到哪：露出来的第一句，和它离正文视口顶多远。记句子不记像素：没排到的句子高度是估的，
/// 重新打开、换了一份稿以后，同样的像素对着别的句子。
public struct TranscriptReadingPlace: Equatable, Sendable {
  /// 还停在第一句之前（最上面的提示和留白）时是 nil，`offset` 是从正文最上面往下多远。
  let lineKey: String?
  let seconds: TimeInterval?
  let offset: CGFloat
}

/// 详情页「完整转写」的正文 seam。
///
/// 调用方只交付已经结算好的 `TranscriptDisplayRow` 与业务动作；原生文档、字符 range、
/// hit testing、菜单和滚动提交全部封装在 `TranscriptTextView` 内。本层不读盘、不改映射，
/// `transcript.md` 始终保持权威原文。
public struct TranscriptDocumentView: View {
  let rows: [TranscriptDisplayRow]
  let recognitionFlagIndexes: Set<Int>
  /// 空集 = 不筛。原来是 `String?`,只能盯一个人;实际读会是「发言人 1 和 3 聊得多,
  /// 把 2 关掉」,一次只能看一个人等于每看一句都要切一次(owner 2026-09-20)。
  let speakerFilters: Set<String>
  let searchQuery: String
  let speakers: [String]
  let nameableLabels: [String]?
  let onSelectSpeaker: (String) -> Void
  let onOverride: (TranscriptSpeechLine, String?) -> Void
  let onRequestNewName: (TranscriptSpeechLine) -> Void
  var excludedRanges: [ExcludedRange] = []
  var excludedSpeakers: [String] = []
  /// 本场睡眠暂停;闭合的那几条在接缝处画一条分隔行(只在呈现层,`transcript.md` 不动)。
  var sleepPauses: [SleepPause] = []
  /// 缺口发生处的分隔行(capture-source-exit 票 04 第二轮),和暂停接缝同样插入、同样排版。
  var captureGapNotes: [TranscriptGapNote] = []
  private var rosterChoices: [RosterCandidate] = []
  private var onChoosePerson: (TranscriptSpeechLine, Roster.Person) -> Void = { _, _ in }
  var onExcludeLine: ((TranscriptSpeechLine) -> Void)? = nil
  var onRemoveExclusion: ((UUID) -> Void)? = nil
  var onSetSpeakerExcluded: ((String, Bool) -> Void)? = nil
  var onRequestNaming: ((String) -> Void)? = nil
  var onRequestNamingLine: ((TranscriptSpeechLine) -> Void)? = nil
  var isBatchSelecting = false
  var onCancelBatch: (() -> Void)? = nil
  var onViewportLine: ((TranscriptSpeechLine?) -> Void)? = nil
  var onToggleSpeakerHighlight: ((String) -> Void)? = nil
  var highlightedSpeaker: String? = nil
  var selection: Binding<TranscriptLineSelection?>? = nil
  var onExcludeRange: ((TranscriptSpeechLine, TranscriptSpeechLine) -> Void)? = nil
  var readingPlace: Binding<TranscriptReadingPlace?>? = nil
  var onViewportAnchor: ((TimeInterval?) -> Void)? = nil
  /// 各章的起点，没有时间的章是 nil。
  var chapterStarts: [TimeInterval?] = []
  /// 正在读第几章，换章才回调。
  var onChapterChange: ((Int?) -> Void)? = nil
  @Binding var jumpRequest: TranscriptJumpRequest?

  /// 本场的提示，排在正文最上面，随正文滚。
  private let notice: AnyView?
  @Environment(\.textScale) private var textScale
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  public init(
    rows: [TranscriptDisplayRow],
    recognitionFlagIndexes: Set<Int> = [],
    speakerFilter: String? = nil,
    speakerFilters: Set<String>? = nil,
    searchQuery: String = "",
    speakers: [String],
    nameableLabels: [String]? = nil,
    onSelectSpeaker: @escaping (String) -> Void,
    onOverride: @escaping (TranscriptSpeechLine, String?) -> Void,
    onRequestNewName: @escaping (TranscriptSpeechLine) -> Void,
    excludedRanges: [ExcludedRange] = [],
    excludedSpeakers: [String] = [],
    sleepPauses: [SleepPause] = [],
    captureGapNotes: [TranscriptGapNote] = [],
    onExcludeLine: ((TranscriptSpeechLine) -> Void)? = nil,
    onRemoveExclusion: ((UUID) -> Void)? = nil,
    onSetSpeakerExcluded: ((String, Bool) -> Void)? = nil,
    onRequestNaming: ((String) -> Void)? = nil,
    onRequestNamingLine: ((TranscriptSpeechLine) -> Void)? = nil,
    isBatchSelecting: Bool = false,
    onCancelBatch: (() -> Void)? = nil,
    onViewportLine: ((TranscriptSpeechLine?) -> Void)? = nil,
    onToggleSpeakerHighlight: ((String) -> Void)? = nil,
    highlightedSpeaker: String? = nil,
    selection: Binding<TranscriptLineSelection?>? = nil,
    onExcludeRange: ((TranscriptSpeechLine, TranscriptSpeechLine) -> Void)? = nil,
    readingPlace: Binding<TranscriptReadingPlace?>? = nil,
    onViewportAnchor: ((TimeInterval?) -> Void)? = nil,
    chapterStarts: [TimeInterval?] = [],
    onChapterChange: ((Int?) -> Void)? = nil,
    jumpRequest: Binding<TranscriptJumpRequest?> = .constant(nil),
    notice: AnyView? = nil
  ) {
    self.rows = rows
    self.recognitionFlagIndexes = recognitionFlagIndexes
    // 单人入口保留:验证程序与旧调用点照原样传 `speakerFilter:`。
    self.speakerFilters = speakerFilters ?? Set([speakerFilter].compactMap { $0 })
    self.onViewportAnchor = onViewportAnchor
    self.chapterStarts = chapterStarts
    self.onChapterChange = onChapterChange
    self.searchQuery = searchQuery
    self.speakers = speakers
    self.nameableLabels = nameableLabels
    self.onSelectSpeaker = onSelectSpeaker
    self.onOverride = onOverride
    self.onRequestNewName = onRequestNewName
    self.excludedRanges = excludedRanges
    self.excludedSpeakers = excludedSpeakers
    self.sleepPauses = sleepPauses
    self.captureGapNotes = captureGapNotes
    self.onExcludeLine = onExcludeLine
    self.onRemoveExclusion = onRemoveExclusion
    self.onSetSpeakerExcluded = onSetSpeakerExcluded
    self.onRequestNaming = onRequestNaming
    self.onRequestNamingLine = onRequestNamingLine
    self.isBatchSelecting = isBatchSelecting
    self.onCancelBatch = onCancelBatch
    self.onViewportLine = onViewportLine
    self.onToggleSpeakerHighlight = onToggleSpeakerHighlight
    self.highlightedSpeaker = highlightedSpeaker
    self.selection = selection
    self.onExcludeRange = onExcludeRange
    self.readingPlace = readingPlace
    _jumpRequest = jumpRequest
    self.notice = notice
  }

  /// 名册里的人，排在单句改人的菜单后面。
  func offering(
    _ people: [RosterCandidate], onChoose: @escaping (TranscriptSpeechLine, Roster.Person) -> Void
  ) -> Self {
    var copy = self
    copy.rosterChoices = people
    copy.onChoosePerson = onChoose
    return copy
  }

  public var body: some View {
    // 分隔行在筛选之前插入:筛选或搜索时只留发言行,分隔行和 plain 行一样隐藏。
    // 缺口行在暂停接缝之后插:缺口正好从暂停处开始时,先说暂停了多久,再说这里起没录到。
    let visibleRows = Self.filtering(
      TranscriptGapNote.inserting(
        into: SleepPause.insertingSeams(into: rows, pauses: sleepPauses), notes: captureGapNotes),
      to: speakerFilters, matching: searchQuery)
    let selectedIndexes = selectedLineIndexes
    Group {
      if visibleRows.isEmpty, !normalizedSearchQuery.isEmpty {
        // 能滚：收着的页头要拉得回来。
        ScrollView {
          MeetingHeaderScrollContent {
            VStack(alignment: .leading, spacing: .zero) {
              if let notice { notice.leadingReadingColumn() }
              Text("当前过滤组合没有找到包含「\(normalizedSearchQuery)」的转写。")
                .font(Tokens.V1.Text.body.font)
                .foregroundStyle(Tokens.V1.Color.ink3)
                .fixedSize(horizontal: false, vertical: true)
                .runtimeAccessibilityIdentifier("transcript.search.empty")
                .padding(.top, Tokens.V1.Space.lg)
                .leadingReadingColumn()
            }
          }
        }
        .meetingHeaderScrollIndicators()
        .scrollBounceBehavior(.basedOnSize)
      } else {
        TranscriptTextView(
          rows: visibleRows,
          unfilteredRows: rows,
          recognitionFlagIndexes: recognitionFlagIndexes,
          speakers: speakers,
          nameableLabels: nameableLabels,
          isSpeakerFiltered: !speakerFilters.isEmpty,
          bodyFontSize: textScale.size(Tokens.V1.Text.body.size),
          excludedRanges: excludedRanges,
          excludedSpeakers: Set(excludedSpeakers),
          highlightedSpeaker: highlightedSpeaker,
          selectedLineIndexes: selectedIndexes,
          selectionAnchorIndex: selection?.wrappedValue?.anchorIndex,
          selectionEnabled: selection != nil,
          reduceMotion: reduceMotion,
          savedPlace: readingPlace,
          jumpRequest: $jumpRequest,
          onSelectSpeaker: onSelectSpeaker,
          onSelectTimestamp: selectTimestamp,
          onDragTimestamp: dragTimestamp,
          onOverride: onOverride,
          onRequestNewName: onRequestNewName,
          rosterChoices: rosterChoices,
          onChoosePerson: onChoosePerson,
          onExcludeLine: onExcludeLine,
          // 批量标记与选段条同一个入口:选中多段后右键标记闲聊,
          // 结算的是整个选区,不是光标底下那一段(issue #25)。
          onExcludeSelection: onExcludeRange == nil ? nil : { applySelection() },
          onRemoveExclusion: onRemoveExclusion,
          onSetSpeakerExcluded: onSetSpeakerExcluded,
          onRequestNaming: onRequestNaming,
          onToggleSpeakerHighlight: onToggleSpeakerHighlight,
          onViewportAnchor: onViewportAnchor,
          onRequestNamingLine: onRequestNamingLine,
          isBatchSelecting: isBatchSelecting,
          onSelectBatchEndpoint: { selectTimestamp($0, shiftPressed: true) },
          onCancelBatch: onCancelBatch,
          onViewportLine: onViewportLine,
          notice: notice,
          chapterStarts: chapterStarts,
          onChapterChange: onChapterChange
        )
      }
    }
    .onChange(of: rows) { _, newRows in
      clearInvalidSelection(in: newRows)
    }
  }

  private var normalizedSearchQuery: String {
    searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private var selectedLineIndexes: Set<Int> {
    guard let bound = selection?.wrappedValue else { return [] }
    return Self.selectedLineIndexes(in: rows, anchor: bound.anchorIndex, focus: bound.focusIndex)
  }

  private func clearInvalidSelection(in newRows: [TranscriptDisplayRow]) {
    guard let selection, let bound = selection.wrappedValue else { return }
    let speechIndexes = Set(
      newRows.compactMap { row -> Int? in
        guard case .speech(let line) = row else { return nil }
        return line.index
      }
    )
    guard !speechIndexes.contains(bound.anchorIndex) || !speechIndexes.contains(bound.focusIndex)
    else { return }
    selection.wrappedValue = nil
  }

  private func selectTimestamp(_ lineIndex: Int, shiftPressed: Bool) {
    guard let selection else { return }
    if shiftPressed, let current = selection.wrappedValue {
      selection.wrappedValue = TranscriptLineSelection(
        anchorIndex: current.anchorIndex,
        focusIndex: lineIndex
      )
    } else {
      selection.wrappedValue = TranscriptLineSelection(
        anchorIndex: lineIndex,
        focusIndex: lineIndex
      )
    }
  }

  private func dragTimestamp(_ anchorIndex: Int, _ focusIndex: Int) {
    selection?.wrappedValue = TranscriptLineSelection(
      anchorIndex: anchorIndex,
      focusIndex: focusIndex
    )
  }

  private func applySelection() {
    guard let selection = selection?.wrappedValue,
      let ends = Self.selectionEnds(in: rows, selection)
    else { return }
    onExcludeRange?(ends.first, ends.last)
  }

  /// 选区首尾两句，按全文行序；被过滤隐藏的也算。
  static func selectionEnds(
    in rows: [TranscriptDisplayRow], _ selection: TranscriptLineSelection
  ) -> (first: TranscriptSpeechLine, last: TranscriptSpeechLine)? {
    let selected = selectedLineIndexes(in: rows, anchor: selection.anchorIndex, focus: selection.focusIndex)
    let covered = rows.compactMap { row -> TranscriptSpeechLine? in
      guard case .speech(let line) = row, selected.contains(line.index) else { return nil }
      return line
    }
    guard let first = covered.min(by: { $0.index < $1.index }), let last = covered.max(by: { $0.index < $1.index })
    else { return nil }
    return (first, last)
  }

  /// 纯呈现过滤：搜索与说话人「只看」取交集；任一激活时 plain 行隐藏。
  public static func filtering(
    _ rows: [TranscriptDisplayRow],
    to speaker: String?
  ) -> [TranscriptDisplayRow] {
    filtering(rows, to: speaker, matching: "")
  }

  public static func filtering(
    _ rows: [TranscriptDisplayRow],
    to speaker: String?,
    matching query: String
  ) -> [TranscriptDisplayRow] {
    filtering(rows, to: Set([speaker].compactMap { $0 }), matching: query)
  }

  public static func filtering(
    _ rows: [TranscriptDisplayRow],
    to speakers: Set<String>,
    matching query: String
  ) -> [TranscriptDisplayRow] {
    let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let selected = speakers.filter { !$0.isEmpty }
    guard !selected.isEmpty || !normalizedQuery.isEmpty else { return rows }
    return rows.filter { row in
      guard case .speech(let line) = row else { return false }
      let matchesSpeaker = selected.isEmpty || selected.contains(line.speaker)
      let matchesSearch =
        normalizedQuery.isEmpty
        || line.text.localizedCaseInsensitiveContains(normalizedQuery)
      return matchesSpeaker && matchesSearch
    }
  }

  public static func filteredSpeechCount(
    in rows: [TranscriptDisplayRow],
    speaker: String?,
    query: String
  ) -> Int {
    filtering(rows, to: speaker, matching: query).reduce(into: 0) { count, row in
      if case .speech = row { count += 1 }
    }
  }

  /// anchor/focus 闭区间按全文行序结算；被过滤隐藏的中间行仍在选区内。
  public static func selectedLineIndexes(
    in rows: [TranscriptDisplayRow],
    anchor: Int,
    focus: Int
  ) -> Set<Int> {
    let range = min(anchor, focus)...max(anchor, focus)
    return Set(
      rows.compactMap { row -> Int? in
        guard case .speech(let line) = row, range.contains(line.index) else { return nil }
        return line.index
      }
    )
  }

  public static func nearestSpeechLine(
    in rows: [TranscriptDisplayRow],
    to seconds: TimeInterval
  ) -> TranscriptSpeechLine? {
    rows.compactMap { row -> (TranscriptSpeechLine, TimeInterval)? in
      guard
        case .speech(let line) = row,
        let lineSeconds = TranscriptAnchor(timecode: line.timestamp).seconds
      else {
        return nil
      }
      return (line, lineSeconds)
    }.min { lhs, rhs in
      abs(lhs.1 - seconds) < abs(rhs.1 - seconds)
    }?.0
  }

  public static func highlightAnchors(
    in rows: [TranscriptDisplayRow],
    of speaker: String
  ) -> [TimeInterval] {
    rows.compactMap { row in
      guard case .speech(let line) = row, line.speaker == speaker else { return nil }
      return TranscriptAnchor(timecode: line.timestamp).seconds
    }
  }
}

/// 选段条，钉在正文上面；正文与命中由 TextKit 模块承担。
struct TranscriptSelectionBar: View {
  let count: Int?
  let onApply: () -> Void
  let onClear: () -> Void
  var isBatchSelecting = false
  var hiddenCount = 0
  var onReselect: (() -> Void)?

  var body: some View {
    if count != nil || isBatchSelecting {
      HStack(spacing: Tokens.V1.Space.md) {
        VStack(alignment: .leading, spacing: Tokens.V1.Space.s3xs) {
          Text(count == nil ? "点一段设起点，滚动后点另一段设终点" : "已选原文连续 \(count ?? 0) 段")
            .font(Tokens.V1.Text.meta.font)
            .foregroundStyle(Tokens.V1.Color.ink2)
          if hiddenCount > 0 {
            Text("包含当前筛选隐藏的 \(hiddenCount) 段，也会不进纪要")
              .font(Tokens.V1.Text.meta.font)
              .foregroundStyle(Tokens.V1.Color.warn)
              .runtimeAccessibilityIdentifier("transcript.selection-bar.hidden-count")
          }
          Text(
            isBatchSelecting
              ? "↑ ↓ 移动候选，空格设首尾，Tab 到操作，Esc 取消。原文保留。"
              : "只影响之后生成的纪要，原文保留；Esc 取消"
          )
          .font(Tokens.V1.Text.micro.font)
          .foregroundStyle(Tokens.V1.Color.ink3)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        HStack(spacing: Tokens.V1.Space.xs) {
          Button("不进纪要（\(count ?? 0) 段）", action: onApply)
            .buttonStyle(.v1Primary)
            .disabled(count == nil)
            .help("保存一条排除记录；撤销时恢复该记录涉及的整个范围")
            .runtimeAccessibilityIdentifier("transcript.selection-bar.apply")
          if isBatchSelecting {
            Button("重选") { onReselect?() }
              .buttonStyle(.v1Outline)
              .disabled(count == nil)
              .runtimeAccessibilityIdentifier("transcript.batch.reselect")
            Button("取消", action: onClear)
              .buttonStyle(.v1Quiet)
              .runtimeAccessibilityIdentifier("transcript.batch.cancel")
          } else {
            Button("清除选段", action: onClear)
              .buttonStyle(.v1Quiet)
              .runtimeAccessibilityIdentifier("transcript.selection-bar.clear")
          }
        }
        .fixedSize()
      }
      .padding(.horizontal, Tokens.V1.Space.sm)
      .padding(.vertical, Tokens.V1.Space.xs)
      .background(Tokens.V1.Color.raised, in: RoundedRectangle(cornerRadius: Tokens.V1.Radius.md))
      .overlay(
        RoundedRectangle(cornerRadius: Tokens.V1.Radius.md)
          .stroke(Tokens.V1.Color.rule, lineWidth: Tokens.V1.Size.controlRuleWidth)
      )
      .runtimeAccessibilityIdentifier("transcript.selection-bar")
    }
  }
}

/// 发言人配色。「我」固定为 me 蓝且不占其他人的色环位次。
public enum SpeakerAccents {
  public static func accentIndex(for speaker: String, in speakers: [String]) -> Int? {
    guard speaker != TranscriptSpeakerNaming.selfSpeakerLabel else { return nil }
    return
      speakers
      .filter { $0 != TranscriptSpeakerNaming.selfSpeakerLabel }
      .firstIndex(of: speaker)
  }

  /// 彩虹说话人色退役(批2 早就在 `Tokens.Color.speakerAccents` 上标了「v1:第 2 批退役」,
  /// 只是没执行)。六个人六种高饱和色,既没有图例解释,又和上面筛选行里的灰字对不上,
  /// 一屏读下来全是彩字(owner 2026-09-20 走查完整转写)。
  /// 现在只区分「我」和其他人:我用 `color-me`,其余走正文墨色,靠字重分辨。
  public static func color(for speaker: String, in speakers: [String]) -> Color {
    speaker == TranscriptSpeakerNaming.selfSpeakerLabel
      ? Tokens.V1.Color.me
      : Tokens.V1.Color.ink2
  }
}
