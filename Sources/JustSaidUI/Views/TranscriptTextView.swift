import AppKit
import Combine
import JustSaidCore
import SwiftUI
import Synchronization

/// 独立压力目标读取的轻量计数器。计数只记录真正的 attributed rebuild 与滚动提交，
/// 不参与渲染快照，因此 verification 自己不会制造额外更新。
@MainActor
public enum TranscriptTextKitDiagnostics {
  static func bodyIsVisible(_ key: String, in view: NSTextView) -> Bool {
    (view as? InteractiveTranscriptTextView)?.bodyIsVisible(key) == true
  }

  static func candidateIsMarked(in view: NSTextView) -> Bool {
    (view as? InteractiveTranscriptTextView)?.candidateIsMarked == true
  }

  /// 正文当成「不进纪要」画的句子。
  static func excludedLineIndexes(in view: NSTextView) -> Set<Int>? {
    (view as? InteractiveTranscriptTextView)?.excludedLineIndexes
  }

  /// 屏幕上挂着的全名提示。
  static func speakerToolTips(in view: NSTextView) -> [String] {
    (view as? InteractiveTranscriptTextView)?.speakerToolTipNames ?? []
  }

  /// 屏幕上第一处「清除」。
  static func clearUnusableRect(in view: NSTextView) -> NSRect? {
    (view as? InteractiveTranscriptTextView)?.clearUnusableRect
  }

  /// 正文正在换时，点名字弹出的菜单。
  static func pendingMenus(for line: TranscriptSpeechLine, in view: NSTextView, _ body: (NSMenu) throws -> Void) rethrows {
    guard let view = view as? InteractiveTranscriptTextView else { return }
    view.setDocumentPending(true)
    defer { view.setDocumentPending(false) }
    try body(view.speakerMenu(for: line, turn: TranscriptTurn.turns(of: line).last))
  }

  /// 屏幕上分了行的段，每行画的名字、位置和悬停写的全名。第一行的名字在正文里，不在这里。
  static func turnNames(in view: NSTextView) -> [(text: NSAttributedString, rect: NSRect, title: String)] {
    (view as? InteractiveTranscriptTextView)?.turnNames ?? []
  }

  /// 选段条下面盖住的那半句，它的下缘。
  static func cutRowCover(in view: NSTextView) -> NSRect? {
    (view as? InteractiveTranscriptTextView)?.cutRowCoverFrame
  }

  /// 跳转落点在正文视图里的位置，长转写检查没落准时写进失败说明。
  public static func jumpPosition(in view: NSTextView) -> NSRect? {
    (view as? InteractiveTranscriptTextView)?.jumpGeometry.map { view.convert($0.row, from: nil) }
  }

  /// 读取 TextKit 实际高亮的发言行，不从跳转请求反推落点。
  static func jumpGeometry(in view: NSView) -> (key: String, row: NSRect, viewport: NSRect)? {
    if let text = view as? InteractiveTranscriptTextView { return text.jumpGeometry }
    for child in view.subviews {
      if let result = jumpGeometry(in: child) { return result }
    }
    return nil
  }

  public private(set) static var attributedRebuildCount = 0
  public private(set) static var scrollCommitCount = 0
  public private(set) static var boundsChangeCount = 0
  public private(set) static var liveScrollEndCount = 0
  public private(set) static var documentBuildStartCount = 0
  public private(set) static var documentBuildCompletionCount = 0
  public private(set) static var documentBuildCancellationCount = 0
  public private(set) static var maximumCancelledDocumentBuildRowCount = 0
  public private(set) static var maximumAttributedConstructionDuration: TimeInterval = 0
  public private(set) static var maximumTextStorageInstallDuration: TimeInterval = 0

  /// 定向探针复用灰显、右键与徽章撤销的实际覆盖判定。
  public static func excludedRangeID(
    for line: TranscriptSpeechLine, in ranges: [ExcludedRange]
  ) -> UUID? {
    guard let seconds = TranscriptAnchor(timecode: line.timestamp).seconds else { return nil }
    return ExclusionUI.coveringRange(
      at: seconds, in: ranges, transcriptLineKey: line.overrideKey
    )?.id
  }

  public static func reset() {
    attributedRebuildCount = 0
    scrollCommitCount = 0
    boundsChangeCount = 0
    liveScrollEndCount = 0
    documentBuildStartCount = 0
    documentBuildCompletionCount = 0
    documentBuildCancellationCount = 0
    maximumCancelledDocumentBuildRowCount = 0
    maximumAttributedConstructionDuration = 0
    maximumTextStorageInstallDuration = 0
  }

  static func recordAttributedRebuild() {
    attributedRebuildCount += 1
  }

  static func recordScrollCommit() {
    scrollCommitCount += 1
  }

  static func recordBoundsChange() {
    boundsChangeCount += 1
  }

  static func recordLiveScrollEnd() {
    liveScrollEndCount += 1
  }

  static func recordDocumentBuildStart() {
    documentBuildStartCount += 1
  }

  static func recordDocumentBuildCompletion() {
    documentBuildCompletionCount += 1
  }

  static func recordDocumentBuildCancellation(processedRowCount: Int) {
    documentBuildCancellationCount += 1
    maximumCancelledDocumentBuildRowCount = max(
      maximumCancelledDocumentBuildRowCount,
      processedRowCount
    )
  }

  static func recordAttributedConstruction(duration: TimeInterval) {
    maximumAttributedConstructionDuration = max(maximumAttributedConstructionDuration, duration)
  }

  static func recordTextStorageInstall(duration: TimeInterval) {
    maximumTextStorageInstallDuration = max(maximumTextStorageInstallDuration, duration)
  }
}

enum SpeakerLineChoices {
  /// 稿子里的各个编号，原来的编号一定在里面。
  static func choices(
    for current: TranscriptSpeechLine, in unfilteredRows: [TranscriptDisplayRow]
  ) -> [(label: String, title: String, name: String)] {
    var seen = Set<String>()
    var choices: [(String, String, String)] = []
    for case .speech(let line) in unfilteredRows {
      let label = line.originalSpeaker
      guard seen.insert(label).inserted else { continue }
      let name = line.speakerWithoutOverride
      let duplicate = unfilteredRows.contains { row in
        guard case .speech(let other) = row else { return false }
        return other.originalSpeaker != label && other.speakerWithoutOverride == name
      }
      choices.append((label, duplicate ? "\(name)（\(label)）" : name, name))
    }
    return choices
  }

  typealias Now = (name: String, label: String?, person: UUID?)

  /// 名单里该打勾的那一项：编号，或名册里那个人的 id。名单里没有他是空字串，几个人说的是 nil。
  /// 手填的、自动写上的只能按名字找。
  static func current(
    _ now: Now?, labels: [(label: String, title: String, name: String)], people: [RosterCandidate]
  ) -> String? {
    guard let now else { return nil }
    if let label = now.label, labels.contains(where: { $0.label == label }) { return label }
    if let id = now.person, people.contains(where: { $0.id == id }) { return id.uuidString }
    return labels.first { $0.name == now.name }?.label
      ?? people.first { $0.person.name == now.name }?.id.uuidString ?? ""
  }

  /// 认得准就是他，再点一次不用写。只是名字一样的照写。
  static func isCertain(_ now: Now?, _ key: String) -> Bool { now?.label == key || now?.person?.uuidString == key }
}

/// 列宽跟着文档用途走。开合右栏不会改动截短的名字或重建 TextKit 字符串。
private struct TranscriptColumns: Equatable, Sendable {
  let nameX: CGFloat
  let bodyX: CGFloat
  let nameLimit: CGFloat
  let nameSize: CGFloat

  init(review: Bool) {
    if review {
      nameX = Tokens.V1.Size.transcriptReviewTime + Tokens.V1.Space.md
      nameLimit = Tokens.V1.Size.transcriptReviewName
      bodyX = nameX + nameLimit + Tokens.V1.Space.md
      nameSize = Tokens.V1.Text.label.size
    } else {
      nameX = Tokens.V1.Size.transcriptColTime
      nameLimit = Tokens.V1.Size.transcriptColName - Tokens.V1.Space.xs
      bodyX = nameX + Tokens.V1.Size.transcriptColName
      nameSize = Tokens.V1.Text.meta.size
    }
  }
}

private struct TranscriptDocumentSnapshot: Equatable, Sendable {
  let rows: [TranscriptDisplayRow]
  let unfilteredRows: [TranscriptDisplayRow]
  let usesHours: Bool

  func choices(for current: TranscriptSpeechLine) -> [(label: String, title: String, name: String)] {
    SpeakerLineChoices.choices(for: current, in: unfilteredRows)
  }
  let recognitionFlagIndexes: Set<Int>
  let speakers: [String]
  /// 只看这几个人。一句里有几个人时，别人的字变淡。
  let readingSpeakers: Set<String>
  var isSpeakerFiltered: Bool { !readingSpeakers.isEmpty }
  let bodyFontSize: CGFloat
  let columns: TranscriptColumns
  /// 阅读字号 130% 起一句两行：时码和发言人一行，文字另起一行。
  let isStacked: Bool
  /// 发言人记录坏了的段。
  let unusableLines: Set<String>
  /// 发言人一列放不下的名字，截断以后的写法；放得下的不在里面。
  let shortSpeakers: [String: String]
}

private struct TranscriptStyleSnapshot: Equatable, Sendable {
  let excludedRanges: [ExcludedRange]
  let excludedSpeakers: Set<String>
  let highlightedSpeaker: String?
  let selectedLineIndexes: Set<Int>
  /// 核对栏选中的那句。
  let reviewedKey: String?
  /// 核对时姓名旁的标记，与跟读、筛选、回听分开。
  var inspectedSpeaker: String?
}

private struct RenderedSpeechRange: Sendable {
  let line: TranscriptSpeechLine
  /// 从时码到这句最后的换行；两行排法时是两段。
  let paragraphRange: NSRange
  let timestampRange: NSRange
  let speakerRange: NSRange
  let bodyRange: NSRange
  let seconds: TimeInterval?
  /// 发言人记录坏了，下面多一行提示。
  let isUnusable: Bool
  /// 一段里有几个人时按人分行，一个人的是空的。
  let turns: [RenderedTurn]

  /// 正文里写着的那个名字。
  var firstName: String { turns.first?.turn.name ?? line.columnSpeaker }
  var firstTitle: String { turns.first?.turn.title ?? line.columnSpeaker }

  /// 时码、发言人和它们后面的一个分隔符（制表符或换行）。
  var headerRange: NSRange {
    NSRange(location: timestampRange.location, length: bodyRange.location - timestampRange.location)
  }
}

private struct RenderedTurn: Sendable {
  let turn: TranscriptTurn
  /// 显示在这一行的字，按整份正文算。
  let range: NSRange
}

/// Detached builder 的纯值结果。这里刻意不携带任何 AppKit 对象：`NSFont`、`NSColor`、
/// `NSParagraphStyle` 和 attributed string 都只在主线程安装阶段创建。
private struct BuiltTranscriptDocument: Sendable {
  let string: String
  let speechRanges: [RenderedSpeechRange]
  /// 有时间的句子按时间排，同一秒按先后；`index` 是它在 `speechRanges` 里的位置。
  let timeline: [(seconds: TimeInterval, index: Int)]
  /// 分隔行(睡眠暂停接缝与缺口行)的正文 range(不含换行)。
  var seamRanges: [NSRange] = []
  /// 有分了行的段，或者有坏了的记录。
  var hasExtras = false
  /// 其中缺口行的那几条(capture-source-exit 票 04 第二轮),只用来给标识区分。
  var captureGapSeamRanges: [NSRange] = []
}

private enum TranscriptDocumentBuildResult: Sendable {
  case completed(BuiltTranscriptDocument)
  case cancelled(processedRowCount: Int)
}

private struct VisibleTranscriptDecoration {
  let rendered: RenderedSpeechRange
  /// 这一句的文字，左右占满三列。
  let textRect: NSRect
  let speakerRect: NSRect?
  let timestampRect: NSRect?
  /// 标记接在它后面；没有标记时不量。
  let markAnchor: NSRect?
  let note: (layout: TranscriptUnusableNote, frame: NSRect)?
  /// 分了行的段，第二行起画出来的名字。
  let names: [TurnName]

  struct TurnName {
    let index: Int
    let text: NSAttributedString
    let rect: NSRect
    let title: String
    /// 这一行从哪开始。
    let top: CGFloat
  }

  /// 整行的底：上下到相邻两句中间，左边含进 ▶。
  var rowRect: NSRect {
    NSRect(
      x: textRect.minX - TranscriptRowMetrics.leadingBleed, y: textRect.minY - TranscriptRowMetrics.paddingY,
      width: textRect.width + TranscriptRowMetrics.leadingBleed + Tokens.V1.Space.xs,
      height: textRect.height + TranscriptRowMetrics.paddingY * 2)
  }
}

private enum TranscriptRowMetrics {
  /// 每句上下各留的空。
  static let paddingY = Tokens.V1.Space.sm / 2
  static let leadingBleed = Tokens.V1.Size.pagePad - Tokens.V1.Space.xs
  /// 原话和下面的提示之间。
  static let noteGap = Tokens.V1.Space.s2xs
  /// 两行排法里，分行的名字和上一行话之间。
  static let turnGap = Tokens.V1.Space.xs
}

/// 发言人一列放不下时截断加「…」。制表位不会截字，名字超宽会把这一句的文字推到下一个制表位。
@MainActor
private struct TranscriptSpeakerColumn {
  private(set) var names: [String] = []
  private(set) var short: [String: String] = [:]

  private var columns: TranscriptColumns?

  mutating func update(_ names: [String], columns: TranscriptColumns) {
    guard names != self.names || columns != self.columns else { return }
    self.names = names
    self.columns = columns
    let font = NSFont.systemFont(ofSize: columns.nameSize)
    let limit = columns.nameLimit
    func fits(_ text: String) -> Bool { (text as NSString).size(withAttributes: [.font: font]).width <= limit }
    short = [:]
    for name in names where !fits(name) {
      var kept = Substring(name)
      while !kept.isEmpty, !fits(kept + "…") { kept.removeLast() }
      short[name] = kept.trimmingCharacters(in: .whitespaces) + "…"
    }
  }
}

private struct TranscriptTextActions {
  var onSelectSpeaker: (String) -> Void = { _ in }
  var onSelectTimestamp: (Int, Bool) -> Void = { _, _ in }
  var onDragTimestamp: (Int, Int) -> Void = { _, _ in }
  var onOverride: (TranscriptSpeechLine, String?) -> Void = { _, _ in }
  var onRequestNewName: (TranscriptSpeechLine) -> Void = { _ in }
  var rosterChoices: [RosterCandidate] = []
  var onChoosePerson: (TranscriptSpeechLine, Roster.Person) -> Void = { _, _ in }
  var onExcludeLine: ((TranscriptSpeechLine) -> Void)?
  /// 右键落在选区内时用的批量排除:与底部动作条同一个入口,按整个选区结算。
  var onExcludeSelection: (() -> Void)?
  var onRemoveExclusion: ((UUID) -> Void)?
  var onSetSpeakerExcluded: ((String, Bool) -> Void)?
  var nameableLabels: [String]?
  /// 点正文里的说话人名字 → 打开右栏认名面板并聚焦这一位。
  var onRequestNaming: ((String) -> Void)?
  /// 跟读:高亮此人发言并逐处跳转。
  var onToggleSpeakerHighlight: ((String) -> Void)?
  var onRequestNamingLine: ((TranscriptSpeechLine) -> Void)?
  var onSelectBatchEndpoint: ((Int) -> Void)?
  var onCancelBatch: (() -> Void)?
  /// 选中几个字改人。没给的地方没有这件事，选着字右键还是没选字的菜单。
  var words: TranscriptWordsEditing?
  var beginProgrammaticScroll: () -> Void = {}
}

/// 无障碍动作元素。AppKit 的无障碍方法没有隔离标注(NSAccessibilityProtocols.h 无 NS_SWIFT_UI_ACTOR),
/// 所以这个类不隔离到主 actor,按下回调可以在任何线程进来：读动作不依赖调用线程，执行动作再切到主 actor。
private final class TranscriptAccessibilityActionElement: NSAccessibilityElement {
  // Mutex 保护：宿主视图在主 actor 上设置，无障碍回调在任意线程读取。
  private let pressAction = Mutex<(@MainActor @Sendable () -> Void)?>(nil)

  var onPress: (@MainActor @Sendable () -> Void)? {
    get { pressAction.withLock { $0 } }
    set { pressAction.withLock { $0 = newValue } }
  }

  override func accessibilityPerformPress() -> Bool {
    guard let action = pressAction.withLock({ $0 }) else { return false }
    if Thread.isMainThread {
      // Safety invariant: 上一行已确认在主线程，主线程即主 actor 的执行器；就地执行，保持同步按下的时序。
      MainActor.assumeIsolated { action() }
    } else {
      Task { @MainActor in action() }
    }
    return true
  }
}

/// SwiftUI 只在此 seam 与 AppKit 交接；真正的文档树始终是一份 TextKit 2 storage。
struct TranscriptTextView: NSViewRepresentable {
  @Environment(\.originalQuoteContext) private var playbackContext
  @Environment(\.meetingClockUsesHours) private var usesHours
  @Environment(\.textScale) private var textScale
  let rows: [TranscriptDisplayRow]
  var unfilteredRows: [TranscriptDisplayRow] = []
  var recognitionFlagIndexes: Set<Int> = []
  let speakers: [String]
  var nameableLabels: [String]? = nil
  var unusableLines: Set<String> = []
  var words: TranscriptWordsEditing?
  let readingSpeakers: Set<String>
  let bodyFontSize: CGFloat
  var hasReview = false
  var inspectedSpeaker: String?
  let excludedRanges: [ExcludedRange]
  let excludedSpeakers: Set<String>
  let highlightedSpeaker: String?
  let selectedLineIndexes: Set<Int>
  var reviewedKey: String?
  let selectionAnchorIndex: Int?
  let selectionEnabled: Bool
  let reduceMotion: Bool
  let savedPlace: Binding<TranscriptReadingPlace?>?
  @Binding var jumpRequest: TranscriptJumpRequest?
  let onSelectSpeaker: (String) -> Void
  let onSelectTimestamp: (Int, Bool) -> Void
  let onDragTimestamp: (Int, Int) -> Void
  let onOverride: (TranscriptSpeechLine, String?) -> Void
  let onRequestNewName: (TranscriptSpeechLine) -> Void
  var rosterChoices: [RosterCandidate] = []
  var onChoosePerson: (TranscriptSpeechLine, Roster.Person) -> Void = { _, _ in }
  let onExcludeLine: ((TranscriptSpeechLine) -> Void)?
  let onExcludeSelection: (() -> Void)?
  let onRemoveExclusion: ((UUID) -> Void)?
  let onSetSpeakerExcluded: ((String, Bool) -> Void)?
  var onRequestNaming: ((String) -> Void)?
  var onToggleSpeakerHighlight: ((String) -> Void)?
  /// 视口最上面那一句的时间,换筛选时用来落回原处。
  var onViewportAnchor: ((TimeInterval?) -> Void)?
  var onRequestNamingLine: ((TranscriptSpeechLine) -> Void)?
  var isBatchSelecting = false
  var onSelectBatchEndpoint: ((Int) -> Void)?
  var onCancelBatch: (() -> Void)?
  var onViewportLine: ((TranscriptSpeechLine?) -> Void)?
  /// 本场的提示，画在正文最上面，随正文滚。
  var notice: AnyView?
  /// 各章的起点，没有时间的章是 nil。
  var chapterStarts: [TimeInterval?] = []
  /// 正在读第几章，换章才回调；第一章之前是 nil。
  var onChapterChange: ((Int?) -> Void)?
  @Environment(\.meetingHeaderScroll) private var header

  func makeCoordinator() -> Coordinator {
    Coordinator()
  }

  func makeNSView(context: Context) -> NSScrollView {
    let contentStorage = NSTextContentStorage()
    let layoutManager = TranscriptLayoutManager()
    let textContainer = NSTextContainer(size: .zero)
    contentStorage.addTextLayoutManager(layoutManager)
    layoutManager.textContainer = textContainer

    let textView = InteractiveTranscriptTextView(
      contentStorage: contentStorage,
      layoutManager: layoutManager,
      textContainer: textContainer
    )
    layoutManager.selectionFrame = { [weak textView] in textView?.selectionFrame($0) ?? $0 }
    textContainer.widthTracksTextView = false
    textContainer.heightTracksTextView = false

    let scrollView = TranscriptScrollView(frame: .zero)
    scrollView.drawsBackground = false
    scrollView.hasVerticalScroller = true
    scrollView.hasHorizontalScroller = false
    scrollView.autohidesScrollers = true
    scrollView.borderType = .noBorder
    scrollView.documentView = textView

    let contentSize = scrollView.contentSize
    textView.frame = NSRect(origin: .zero, size: contentSize)
    textView.minSize = NSSize(width: 0, height: contentSize.height)
    textView.maxSize = NSSize(
      width: CGFloat.greatestFiniteMagnitude,
      height: CGFloat.greatestFiniteMagnitude
    )
    textView.isVerticallyResizable = true
    textView.isHorizontallyResizable = false
    textView.autoresizingMask = [.width]
    context.coordinator.attach(to: scrollView, textView: textView)
    return scrollView
  }

  func updateNSView(_ scrollView: NSScrollView, context: Context) {
    guard let textView = scrollView.documentView as? InteractiveTranscriptTextView else { return }
    let coordinator = context.coordinator
    coordinator.savedPlace = savedPlace
    (scrollView as? TranscriptScrollView)?.header = header
    // 滚动条从展开的页头下面开始，不被盖住。
    scrollView.scrollerInsets.top = header?.limit ?? 0
    textView.updateHeader(header)
    textView.onViewportAnchor = onViewportAnchor
    textView.onViewportLine = onViewportLine
    textView.onChapterChange = onChapterChange
    textView.chapterStarts = chapterStarts
    textView.showsSelectionBar = isBatchSelecting || (onExcludeSelection != nil && !selectedLineIndexes.isEmpty)
    textView.actions = TranscriptTextActions(
      onSelectSpeaker: onSelectSpeaker,
      onSelectTimestamp: onSelectTimestamp,
      onDragTimestamp: onDragTimestamp,
      onOverride: onOverride,
      onRequestNewName: onRequestNewName,
      rosterChoices: rosterChoices,
      onChoosePerson: onChoosePerson,
      onExcludeLine: onExcludeLine,
      onExcludeSelection: onExcludeSelection,
      onRemoveExclusion: onRemoveExclusion,
      onSetSpeakerExcluded: onSetSpeakerExcluded,
      nameableLabels: nameableLabels,
      onRequestNaming: onRequestNaming,
      onToggleSpeakerHighlight: onToggleSpeakerHighlight,
      onRequestNamingLine: onRequestNamingLine,
      onSelectBatchEndpoint: onSelectBatchEndpoint,
      onCancelBatch: onCancelBatch,
      words: words,
      beginProgrammaticScroll: { [weak coordinator] in
        coordinator?.beginProgrammaticScroll()
      }
    )
    textView.readingMeasure = Tokens.V1.Size.readingMeasure(at: textScale)
    textView.updateNotice(notice, environment: context.environment)
    textView.selectionEnabled = selectionEnabled
    textView.selectionAnchorIndex = selectionAnchorIndex
    textView.updateBatchInput(isBatchSelecting)
    textView.bindPlayback(playbackContext)

    let isStacked = textScale.percentage >= TextScale.percent130.percentage
    let columns = TranscriptColumns(review: hasReview)
    coordinator.speakerColumn.update(speakers, columns: columns)
    let documentSnapshot = TranscriptDocumentSnapshot(
      rows: rows,
      unfilteredRows: unfilteredRows.isEmpty ? rows : unfilteredRows,
      usesHours: usesHours,
      recognitionFlagIndexes: recognitionFlagIndexes,
      speakers: speakers,
      readingSpeakers: readingSpeakers,
      bodyFontSize: bodyFontSize,
      columns: columns,
      isStacked: isStacked,
      unusableLines: unusableLines,
      shortSpeakers: isStacked ? [:] : coordinator.speakerColumn.short
    )
    let styleSnapshot = TranscriptStyleSnapshot(
      excludedRanges: excludedRanges,
      excludedSpeakers: excludedSpeakers,
      highlightedSpeaker: highlightedSpeaker,
      selectedLineIndexes: selectedLineIndexes,
      reviewedKey: reviewedKey,
      inspectedSpeaker: inspectedSpeaker
    )
    coordinator.updateDocument(
      snapshot: documentSnapshot,
      style: styleSnapshot,
      in: textView
    )

    coordinator.restoreIfNeeded(pendingJump: jumpRequest != nil)
    if let request = jumpRequest, coordinator.lastJumpID != request.id {
      coordinator.lastJumpID = request.id
      let jumpBinding = $jumpRequest
      Task { @MainActor in
        guard jumpBinding.wrappedValue?.id == request.id else { return }
        jumpBinding.wrappedValue = nil
      }
      coordinator.requestJump(request, in: textView, reduceMotion: reduceMotion)
    }
  }

  static func dismantleNSView(_ nsView: NSScrollView, coordinator: Coordinator) {
    let textView = nsView.documentView as? InteractiveTranscriptTextView
    coordinator.keepPlace()
    textView?.setDocumentPending(true)
    textView?.header?.detach(nsView)
    coordinator.detach()
  }

  @MainActor
  final class Coordinator {
    fileprivate var documentSnapshot: TranscriptDocumentSnapshot?
    fileprivate var styleSnapshot: TranscriptStyleSnapshot?
    fileprivate var lastJumpID: UUID?
    fileprivate var speakerColumn = TranscriptSpeakerColumn()

    private weak var scrollView: NSScrollView?
    private weak var textView: InteractiveTranscriptTextView?
    private var documentTask: Task<Void, Never>?
    private var documentGeneration: UUID?
    private var pendingDocumentSnapshot: TranscriptDocumentSnapshot?
    private var desiredStyleSnapshot: TranscriptStyleSnapshot?
    private var pendingJump: (request: TranscriptJumpRequest, reduceMotion: Bool)?
    /// 还没回到读过的地方：等有正文、滚动区也有了尺寸。
    private var awaitsRestore = false
    private var observers: [NSObjectProtocol] = []
    private var idleCommit: DispatchWorkItem?
    /// A cancelled DispatchWorkItem can already be queued on the main queue.  Keep a
    /// monotonic generation beside cancellation so an old bounds callback can never
    /// commit after a newer live-scroll phase has started or ended.
    private var idleCommitGeneration: UInt = 0
    private var viewportRefreshPending = false
    private var readerScrolled = false
    private var didRestore = false
    private var isLiveScrolling = false
    private var isProgrammaticScrolling = false
    private var programmaticScrollGeneration: UInt = 0
    fileprivate var savedPlace: Binding<TranscriptReadingPlace?>?

    fileprivate func attach(to scrollView: NSScrollView, textView: InteractiveTranscriptTextView) {
      self.scrollView = scrollView
      self.textView = textView
      (scrollView as? TranscriptScrollView)?.onSized = { [weak self] in self?.performPendingRestore() }
      let center = NotificationCenter.default
      scrollView.contentView.postsBoundsChangedNotifications = true
      observers.append(
        center.addObserver(
          forName: NSView.boundsDidChangeNotification,
          object: scrollView.contentView,
          queue: .main
        ) { [weak self] _ in
          MainActor.assumeIsolated { self?.boundsDidChange() }
        }
      )
      observers.append(
        center.addObserver(
          forName: NSScrollView.willStartLiveScrollNotification,
          object: scrollView,
          queue: .main
        ) { [weak self] _ in
          MainActor.assumeIsolated {
            self?.textView?.stopFollowingPlayback()
            self?.isLiveScrolling = true
            self?.invalidateIdleCommit()
          }
        }
      )
      observers.append(
        center.addObserver(
          forName: NSScrollView.didEndLiveScrollNotification,
          object: scrollView,
          queue: .main
        ) { [weak self] _ in
          MainActor.assumeIsolated {
            self?.isLiveScrolling = false
            self?.invalidateIdleCommit()
            TranscriptTextKitDiagnostics.recordLiveScrollEnd()
            self?.textView?.refreshViewportDecorations()
            self?.commitReaderScroll()
          }
        }
      )
    }

    func detach() {
      documentTask?.cancel()
      documentGeneration = nil
      invalidateIdleCommit()
      programmaticScrollGeneration &+= 1
      viewportRefreshPending = false
      observers.forEach(NotificationCenter.default.removeObserver)
      observers.removeAll()
    }

    /// 正文拆掉之前记下现在停在哪句。切分页会拆，会后任务结束整场重读也会拆。点章节、跟随播放停的地方也算。
    fileprivate func keepPlace() {
      guard !awaitsRestore, let savedPlace, let place = textView?.currentPlace() else { return }
      savedPlace.wrappedValue = place
    }

    fileprivate func updateDocument(
      snapshot: TranscriptDocumentSnapshot,
      style: TranscriptStyleSnapshot,
      in textView: InteractiveTranscriptTextView
    ) {
      desiredStyleSnapshot = style
      if documentSnapshot == snapshot {
        // The desired snapshot may have returned to the installed value while a
        // different document is still building (A -> B -> A).  Cancel B before it
        // can win its generation guards and overwrite A after this update returns.
        if pendingDocumentSnapshot != nil {
          documentTask?.cancel()
          documentTask = nil
          pendingDocumentSnapshot = nil
          documentGeneration = nil
          textView.setDocumentPending(false)
        }
        if styleSnapshot != style {
          textView.updateStyle(from: styleSnapshot, to: style)
          styleSnapshot = style
        }
        return
      }
      guard pendingDocumentSnapshot != snapshot else { return }
      documentTask?.cancel()
      pendingDocumentSnapshot = snapshot
      textView.setDocumentPending(true)
      let generation = UUID()
      documentGeneration = generation
      TranscriptTextKitDiagnostics.recordDocumentBuildStart()
      let buildTask = Task.detached(priority: .userInitiated) {
        TranscriptDocumentBuilder.build(snapshot: snapshot)
      }
      documentTask = Task { [weak self, weak textView] in
        let result = await withTaskCancellationHandler {
          await buildTask.value
        } onCancel: {
          buildTask.cancel()
        }
        guard case .completed(let document) = result else {
          guard case .cancelled(let processedRowCount) = result else { return }
          TranscriptTextKitDiagnostics.recordDocumentBuildCancellation(
            processedRowCount: processedRowCount
          )
          return
        }
        TranscriptTextKitDiagnostics.recordDocumentBuildCompletion()
        guard !Task.isCancelled,
          let self,
          let textView,
          self.pendingDocumentSnapshot == snapshot,
          self.documentGeneration == generation
        else { return }
        let latestStyle = self.desiredStyleSnapshot ?? style
        textView.install(document, snapshot: snapshot, style: latestStyle)
        self.documentSnapshot = snapshot
        self.styleSnapshot = latestStyle
        self.pendingDocumentSnapshot = nil
        self.documentGeneration = nil
        self.documentTask = nil
        if self.pendingJump != nil {
          self.awaitsRestore = false
          self.performPendingJump(in: textView)
        } else {
          self.performPendingRestore()
        }
      }
    }

    func restoreIfNeeded(pendingJump: Bool) {
      guard !didRestore else { return }
      didRestore = true
      guard !pendingJump else { return }
      awaitsRestore = savedPlace?.wrappedValue != nil
      performPendingRestore()
    }

    /// 正文装好、滚动区也有了尺寸才放得回去。忙的时候正文先装好，那时滚了会被顶回开头。
    private func performPendingRestore() {
      guard awaitsRestore, documentSnapshot?.rows.isEmpty == false, pendingDocumentSnapshot == nil,
        let scrollView, scrollView.window != nil, !scrollView.contentView.bounds.isEmpty
      else { return }
      awaitsRestore = false
      if let place = savedPlace?.wrappedValue { textView?.returnTo(place) }
    }

    func beginProgrammaticScroll() {
      isProgrammaticScrolling = true
      programmaticScrollGeneration &+= 1
      let generation = programmaticScrollGeneration
      readerScrolled = false
      invalidateIdleCommit()
      let suppressionDuration = Tokens.V1.Motion.base + Tokens.V1.Motion.listShift
      textView?.header?.hold(for: suppressionDuration)
      DispatchQueue.main.asyncAfter(deadline: .now() + suppressionDuration) { [weak self] in
        MainActor.assumeIsolated {
          guard let self, self.programmaticScrollGeneration == generation else { return }
          self.readerScrolled = false
          self.invalidateIdleCommit()
          self.isProgrammaticScrolling = false
          self.textView?.refreshViewportDecorations()
          self.textView?.finishJumpCheck()
        }
      }
    }

    fileprivate func requestJump(
      _ request: TranscriptJumpRequest,
      in textView: InteractiveTranscriptTextView,
      reduceMotion: Bool
    ) {
      guard documentSnapshot != nil, pendingDocumentSnapshot == nil else {
        pendingJump = (request, reduceMotion)
        return
      }
      performJump(request, in: textView, reduceMotion: reduceMotion)
    }

    private func performPendingJump(in textView: InteractiveTranscriptTextView) {
      guard let pendingJump else { return }
      self.pendingJump = nil
      performJump(
        pendingJump.request,
        in: textView,
        reduceMotion: pendingJump.reduceMotion
      )
    }

    private func performJump(
      _ request: TranscriptJumpRequest,
      in textView: InteractiveTranscriptTextView,
      reduceMotion: Bool
    ) {
      // 排版期间可能已经重新点播。按操作发起顺序丢弃旧跳转，连旧标记和居中也不执行。
      if let newer = textView.lastFollowRequest, newer > request.requestedAt { return }
      guard
        let target = textView.speechRange(matching: request.lineKey)
          ?? (request.requiresExactLine ? nil : textView.nearestSpeechRange(to: request.seconds))
      else { return }
      // 回程显式跳转优先于旧回听位置，首次布局完成后再核对落点。
      let overridesPlayback = textView.overridesFollow(for: request, target: target.line.overrideKey)
      if overridesPlayback || request.isReview { textView.stopFollowingPlayback() }
      textView.setJumpLine(request.isReview ? nil : target.line.index)
      // 上一次滚动还没停时，现在看得到的过一会儿不一定看得到。
      if request.isReview, !isProgrammaticScrolling, textView.showsWhole(target) { return }
      textView.pendingJumpCheck = (target.line.index, request)
      textView.scrollToCenter(target, animated: !reduceMotion)
    }

    private func boundsDidChange() {
      TranscriptTextKitDiagnostics.recordBoundsChange()
      textView?.updateHeaderRoom()
      guard !isProgrammaticScrolling else { return }
      readerScrolled = true
      textView?.readerDidScroll()
      scheduleViewportRefresh()
      invalidateIdleCommit()
      let generation = idleCommitGeneration
      let work = DispatchWorkItem { [weak self] in
        MainActor.assumeIsolated {
          guard let self,
            self.idleCommitGeneration == generation,
            self.isLiveScrolling == false,
            self.isProgrammaticScrolling == false
          else { return }
          self.textView?.refreshViewportDecorations()
          self.commitReaderScroll()
        }
      }
      idleCommit = work
      DispatchQueue.main.asyncAfter(deadline: .now() + Tokens.V1.Motion.listShift, execute: work)
    }

    /// Bounds notifications can arrive many times per display frame.  Refresh decoration
    /// geometry once on the next main-queue turn while keeping offset persistence on
    /// the independent end-live-scroll/idle path.
    private func scheduleViewportRefresh() {
      guard !viewportRefreshPending else { return }
      viewportRefreshPending = true
      DispatchQueue.main.async { [weak self] in
        MainActor.assumeIsolated {
          guard let self, self.viewportRefreshPending else { return }
          self.viewportRefreshPending = false
          self.textView?.refreshViewportDecorations()
        }
      }
    }

    private func invalidateIdleCommit() {
      idleCommit?.cancel()
      idleCommit = nil
      idleCommitGeneration &+= 1
    }

    private func commitReaderScroll() {
      invalidateIdleCommit()
      guard readerScrolled, !isProgrammaticScrolling, !awaitsRestore, let savedPlace, let scrollView,
        let place = textView?.currentPlace(), place != savedPlace.wrappedValue
      else {
        readerScrolled = false
        return
      }
      readerScrolled = false
      savedPlace.wrappedValue = place
      HangSentinel.shared.note("scroll-commit:\(Int(scrollView.contentView.bounds.minY))")
      TranscriptTextKitDiagnostics.recordScrollCommit()
    }
  }
}

private enum TranscriptDocumentBuilder {
  static func build(snapshot: TranscriptDocumentSnapshot) -> TranscriptDocumentBuildResult {
    var output = ""
    var utf16Length = 0
    var speechRanges: [RenderedSpeechRange] = []
    var seamRanges: [NSRange] = []
    var captureGapSeamRanges: [NSRange] = []
    var hasExtras = false

    // AppKit's character ranges are UTF-16 based. Track that offset explicitly while building a
    // Swift String so this detached phase stays Foundation-value-only and does not repeatedly walk
    // the accumulated string.
    func append(_ value: String) -> Int {
      let start = utf16Length
      output.append(value)
      utf16Length += value.utf16.count
      return start
    }

    // 旧会议可能缺结束时间。筛选后仍按全稿决定小时位。
    let usesHours = snapshot.usesHours || snapshot.unfilteredRows.reversed().contains { row in
      guard case .speech(let line) = row, !line.timestamp.hasPrefix("00:") else { return false }
      return (TranscriptAnchor(timecode: line.timestamp).seconds ?? 0) >= 3_600
    }
    for (rowIndex, row) in snapshot.rows.enumerated() {
      if rowIndex.isMultiple(of: 256), Task.isCancelled {
        return .cancelled(processedRowCount: rowIndex)
      }
      switch row {
      case .plain(let text):
        _ = append(text)
        _ = append("\n")
      case .sleepPauseSeam(let text):
        let start = append(text)
        seamRanges.append(NSRange(location: start, length: text.utf16.count))
        _ = append("\n")
      case .captureGapSeam(let text):
        // 缺口分隔行和暂停接缝同一种样子(capture-source-exit 票 04 第二轮):同进 seamRanges 排版、画两侧细线,
        // 另记一份只为标识区分。
        let start = append(text)
        let range = NSRange(location: start, length: text.utf16.count)
        seamRanges.append(range)
        captureGapSeamRanges.append(range)
        _ = append("\n")
      case .speech(let line):
        let timestamp = MeetingClock.label(timecode: line.timestamp, usesHours: usesHours)
        let timestampRange = NSRange(location: append(timestamp), length: timestamp.utf16.count)
        _ = append("\t")
        let turns = TranscriptTurn.turns(of: line)
        let title = turns.first?.name ?? line.columnSpeaker
        let speaker = snapshot.shortSpeakers[title] ?? title
        let speakerRange = NSRange(location: append(speaker), length: speaker.utf16.count)
        _ = append(snapshot.isStacked ? "\n" : "\t")
        let bodyStart = append(line.text)
        _ = append("\n")
        let bodyRange = NSRange(
          location: bodyStart,
          length: line.text.utf16.count + 1
        )
        let isUnusable = snapshot.unusableLines.contains(line.overrideKey)
        if isUnusable || !turns.isEmpty { hasExtras = true }
        speechRanges.append(
          RenderedSpeechRange(
            line: line,
            paragraphRange: NSRange(
              location: timestampRange.location,
              length: utf16Length - timestampRange.location
            ),
            timestampRange: timestampRange,
            speakerRange: speakerRange,
            bodyRange: bodyRange,
            seconds: TranscriptAnchor(timecode: line.timestamp).seconds,
            isUnusable: isUnusable,
            turns: turns.map { turn in
              let start = line.text.utf8.index(line.text.startIndex, offsetBy: turn.shown.lowerBound)
              let end = line.text.utf8.index(line.text.startIndex, offsetBy: turn.shown.upperBound)
              return RenderedTurn(turn: turn, range: NSRange(start..<end, in: line.text).shifted(by: bodyStart))
            }
          )
        )
      }
    }
    guard !Task.isCancelled else {
      return .cancelled(processedRowCount: snapshot.rows.count)
    }
    var timeline = speechRanges.enumerated().compactMap { index, range in
      range.seconds.map { (seconds: $0, index: index) }
    }
    if !zip(timeline, timeline.dropFirst()).allSatisfy({ $0.seconds <= $1.seconds }) {
      timeline.sort { ($0.seconds, $0.index) < ($1.seconds, $1.index) }
    }
    return .completed(
      BuiltTranscriptDocument(
        string: output,
        speechRanges: speechRanges,
        timeline: timeline,
        seamRanges: seamRanges,
        hasExtras: hasExtras,
        captureGapSeamRanges: captureGapSeamRanges
      )
    )
  }
}

extension NSRange {
  fileprivate func shifted(by offset: Int) -> NSRange { NSRange(location: location + offset, length: length) }
  fileprivate func dropping(last count: Int) -> NSRange {
    NSRange(location: location, length: max(0, length - count))
  }
}

/// 视口的上缘被上面的条推动时告诉正文。改窗口高度不算。
private final class TranscriptScrollView: NSScrollView {
  private var windowHeight: CGFloat?
  /// 进了窗口、尺寸变了以后，下一拍叫一次。
  var onSized: (() -> Void)?
  weak var header: MeetingHeaderScroll? {
    didSet { if header !== oldValue { attachHeader() } }
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    attachHeader()
    announceSize()
  }

  private func announceSize() {
    DispatchQueue.main.async { [weak self] in self?.onSized?() }
  }

  private func attachHeader() {
    if window == nil { header?.detach(self) } else { header?.attach(self) }
  }

  override func setFrameSize(_ newSize: NSSize) {
    let change = frame.height - newSize.height
    let isSameWindow = windowHeight == window?.frame.height
    super.setFrameSize(newSize)
    windowHeight = window?.frame.height
    announceSize()
    (documentView as? InteractiveTranscriptTextView)?.updateHeaderRoom()
    guard isSameWindow, change != 0 else { return }
    (documentView as? InteractiveTranscriptTextView)?.viewportTopMoved(by: change)
  }
}

/// 有标记或提示的那一段。每行照常占满；最后一行后面放不下标记时，这一段多出一行给它；提示排在最下面。
private final class TranscriptMarkedFragment: NSTextLayoutFragment {
  /// 标记连同和文字之间的空。
  var marksWidth: CGFloat = 0
  var marksLineHeight: CGFloat = 0
  var note: TranscriptUnusableNote?
  /// 提示的左缘，从文字列的左缘算。
  var noteIndent: CGFloat = 0

  var noteWidth: CGFloat {
    guard let container = textLayoutManager?.textContainer else { return 0 }
    return container.size.width - container.lineFragmentPadding * 2 - noteIndent
  }

  /// 提示连同和上面的空，没有就是 0。
  var noteHeight: CGFloat {
    note.map { $0.height(in: noteWidth) + TranscriptRowMetrics.noteGap } ?? 0
  }

  var wrapsMarks: Bool {
    guard marksWidth > 0, let container = textLayoutManager?.textContainer,
      let last = textLineFragments.last(where: { $0.characterRange.length > 0 })
    else { return false }
    return last.typographicBounds.maxX + marksWidth > container.size.width - container.lineFragmentPadding * 2
  }

  override var layoutFragmentFrame: CGRect {
    var frame = super.layoutFragmentFrame
    if wrapsMarks { frame.size.height += marksLineHeight }
    frame.size.height += noteHeight
    return frame
  }
}

/// 选中的底色从这里取。分了行的段只铺在话上，不铺进画名字的地方。
private final class TranscriptLayoutManager: NSTextLayoutManager {
  var selectionFrame: @MainActor (CGRect) -> CGRect = { $0 }

  override func enumerateTextSegments(
    in textRange: NSTextRange, type: NSTextLayoutManager.SegmentType, options: NSTextLayoutManager.SegmentOptions = [],
    using block: (NSTextRange?, CGRect, CGFloat, NSTextContainer) -> Bool
  ) {
    guard type == .selection else {
      return super.enumerateTextSegments(in: textRange, type: type, options: options, using: block)
    }
    let selectionFrame = selectionFrame
    super.enumerateTextSegments(in: textRange, type: type, options: options) { range, frame, baseline, container in
      // Safety invariant：选区只在主线程排和画。
      let shown = MainActor.assumeIsolated { selectionFrame(frame) }
      return shown.isEmpty && !frame.isEmpty ? true : block(range, shown, baseline, container)
    }
  }
}

/// 选段条刚出现时，盖住被它切掉一半的那句。点它不算点中底下的句子。
private final class TranscriptCutRowCover: NSView {
  override var isFlipped: Bool { true }
  override func draw(_ dirtyRect: NSRect) {
    NSColor(Tokens.V1.Color.paper).setFill()
    bounds.fill()
  }
  override func mouseDown(with event: NSEvent) {}
  override func rightMouseDown(with event: NSEvent) {}
}

private final class TranscriptRecognitionFlagLabel: NSTextField {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
private final class InteractiveTranscriptTextView: NSTextView, @MainActor NSTextContentStorageDelegate,
  @MainActor NSTextLayoutManagerDelegate
{
  let transcriptContentStorage: NSTextContentStorage
  let transcriptLayoutManager: NSTextLayoutManager
  let transcriptTextContainer: NSTextContainer

  var actions = TranscriptTextActions()
  var selectionEnabled = false
  var selectionAnchorIndex: Int?
  private var isBatchSelecting = false
  private var batchCandidateIndex: Int?
  private let batchAccessibilityElement = TranscriptAccessibilityActionElement()
  private(set) var jumpLineIndex: Int?
  var jumpGeometry: (key: String, row: NSRect, viewport: NSRect)? {
    guard let range = jumpLineIndex.flatMap({ speechRangeByLineIndex[$0] }) ?? speechRange(matching: styleSnapshot.reviewedKey),
      let row = localRect(for: range.paragraphRange), let clip = enclosingScrollView?.contentView
    else { return nil }
    return (range.line.overrideKey, convert(row, to: nil), clip.convert(clip.bounds, to: nil))
  }

  private var documentSnapshot: TranscriptDocumentSnapshot?
  private var styleSnapshot = TranscriptStyleSnapshot(
    excludedRanges: [],
    excludedSpeakers: [],
    highlightedSpeaker: nil,
    selectedLineIndexes: [],
    reviewedKey: nil
  )
  private var speechRanges: [RenderedSpeechRange] = []
  private var timeline: [(seconds: TimeInterval, index: Int)] = []
  /// 睡眠暂停接缝分隔行;两侧细线在 `draw` 里按可见的那几条画。
  private var seamRanges: [NSRange] = []
  private var captureGapSeamCount = 0
  private var visibleSeamRects: [NSRect] = []
  private var speechRangeByLineIndex: [Int: RenderedSpeechRange] = [:]
  private var lineSelectionAnchor: Int?
  private var markerViews: [NSView] = []
  private var visibleDecorations: [VisibleTranscriptDecoration] = []
  private var recognitionFlagLabels: [TranscriptRecognitionFlagLabel] = []
  private lazy var recognitionFlagSize = makeRecognitionFlagLabel().fittingSize
  /// 视口最上面那一句的时间。筛选发言人会把可见行整组换掉,原来的滚动偏移在新内容里
  /// 指向别处,于是画面直接弹走,人不知道自己刚才看到哪了(owner 2026-09-20)。
  /// 记住这个时间,换完内容再落回同一处。
  var onViewportAnchor: ((TimeInterval?) -> Void)?
  var onViewportLine: ((TranscriptSpeechLine?) -> Void)?
  private var lastReportedAnchor: TimeInterval??
  private var markerRefreshPending = false
  private var viewportRefreshPending = false
  private let speakerAccessibilityElement = TranscriptAccessibilityActionElement()
  private let timestampAccessibilityElement = TranscriptAccessibilityActionElement()
  private var exposesAccessibilityChrome = false

  init(
    contentStorage: NSTextContentStorage,
    layoutManager: NSTextLayoutManager,
    textContainer: NSTextContainer
  ) {
    transcriptContentStorage = contentStorage
    transcriptLayoutManager = layoutManager
    transcriptTextContainer = textContainer
    super.init(frame: .zero, textContainer: textContainer)
    contentStorage.delegate = self
    layoutManager.delegate = self
    isEditable = false
    isSelectable = true
    isRichText = false
    importsGraphics = false
    drawsBackground = false
    backgroundColor = .clear
    allowsUndo = false
    usesFindBar = true
    isIncrementalSearchingEnabled = true
    isContinuousSpellCheckingEnabled = false
    isGrammarCheckingEnabled = false
    isAutomaticSpellingCorrectionEnabled = false
    isAutomaticTextReplacementEnabled = false
    isAutomaticQuoteSubstitutionEnabled = false
    isAutomaticDashSubstitutionEnabled = false
    isAutomaticLinkDetectionEnabled = false
    isAutomaticDataDetectionEnabled = false
    linkTextAttributes = [:]
    identifier = NSUserInterfaceItemIdentifier("transcript.document.body")
    setAccessibilityElement(true)
    setAccessibilityIdentifier("transcript.document.body")
    setAccessibilityLabel("完整转写正文")
    speakerAccessibilityElement.setAccessibilityParent(self)
    speakerAccessibilityElement.setAccessibilityRole(.button)
    speakerAccessibilityElement.setAccessibilityIdentifier("transcript.document.speaker")
    batchAccessibilityElement.setAccessibilityParent(self)
    batchAccessibilityElement.setAccessibilityRole(.button)
    batchAccessibilityElement.setAccessibilityIdentifier("transcript.batch.candidate")
    timestampAccessibilityElement.setAccessibilityParent(self)
    timestampAccessibilityElement.setAccessibilityRole(.button)
    timestampAccessibilityElement.setAccessibilityIdentifier(
      "transcript.document.chrome.timestamp"
    )
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  /// 时码和名字的字体、颜色，排除后的灰，都在 TextKit 2 物化段落时给，存储里全篇
  /// 一种样式：五万行时几种样式交替写进存储，安装会慢几十倍、主线程心跳过一秒。
  /// 滚到以后再装也不行：没装之前按正文字号排，名字会顶过制表位，滚到时整句重折。
  func textContentStorage(
    _ textContentStorage: NSTextContentStorage, textParagraphWith range: NSRange
  ) -> NSTextParagraph? {
    guard let snapshot = documentSnapshot, let storage = textContentStorage.textStorage,
      range.length > 0, NSMaxRange(range) <= storage.length
    else { return nil }
    guard let rendered = speechRange(at: range.location) else {
      // 不是发言的行从最左排，折行也回到最左；暂停行和缺口行在存储里就是居中的。
      let style = storage.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle
      guard !snapshot.isStacked, style?.alignment != .center else { return nil }
      return paragraph(range, in: storage) { text, whole in
        text.addAttribute(.paragraphStyle, value: bodyStyle(for: snapshot, hangs: false), range: whole)
      }
    }
    let isHeader = range.location == rendered.timestampRange.location
    let excluded = isExcluded(rendered)
    let isMixed = !rendered.turns.isEmpty
    guard isHeader || excluded || isMixed else { return nil }
    return paragraph(range, in: storage) { text, whole in
      let alpha: CGFloat = excluded ? 0.45 : 1
      if excluded {
        text.addAttribute(.foregroundColor, value: NSColor.excludedTranscript, range: whole)
      } else if isMixed {
        for turn in rendered.turns {
          guard let isRead = isRead(turn.turn.name, in: snapshot) else { break }
          let part = turn.range
          let shown = NSIntersectionRange(part, range)
          guard shown.length > 0 else { continue }
          text.addAttribute(
            .foregroundColor, value: NSColor(isRead ? Tokens.V1.Color.ink : Tokens.V1.Color.ink3),
            range: shown.shifted(by: -range.location))
        }
      }
      breakTurns(of: rendered, in: text, at: range, snapshot)
      guard isHeader else { return }
      if snapshot.isStacked {
        text.addAttribute(.paragraphStyle, value: headerStyle(for: snapshot), range: whole)
        // 制表符和换行符留着正文字号，会把这一行撑高。
        text.addAttribute(.font, value: NSFont.systemFont(ofSize: Tokens.V1.Text.meta.size), range: whole)
      }
      let timeColor = isLit(rendered) ? Tokens.V1.Color.accent : Tokens.V1.Color.quietInk
      text.addAttributes(
        [
          .font: NSFont.monospacedSystemFont(ofSize: Tokens.V1.Text.timecode.size, weight: .regular),
          .foregroundColor: NSColor(timeColor).withAlphaComponent(alpha),
        ], range: rendered.timestampRange.shifted(by: -range.location))
      // 满十小时是八个字，按原字距比时码列宽一点点。
      if rendered.timestampRange.length > 7 {
        text.addAttribute(
          .kern, value: -Tokens.V1.Size.controlRuleWidth / 2, range: rendered.timestampRange.shifted(by: -range.location))
      }
      text.addAttributes(
        [
          .font: NSFont.systemFont(ofSize: snapshot.columns.nameSize),
          .foregroundColor: NSColor(
            nameColor(rendered.firstName, in: rendered, snapshot: snapshot))
            .withAlphaComponent(alpha),
        ], range: rendered.speakerRange.shifted(by: -range.location))
    }
  }

  /// 只看或跟读时，这是不是正在看的人；一句里有几个人时，别人的字变淡。没在看谁是 nil。
  private func isRead(_ speaker: String, in snapshot: TranscriptDocumentSnapshot) -> Bool? {
    let reading = styleSnapshot.highlightedSpeaker.map { [$0] } ?? snapshot.readingSpeakers
    return reading.isEmpty ? nil : reading.contains(speaker)
  }

  /// 跟读和只看时保留多人段的深浅。核对栏选中的那句才换姓名字色，避免选人时让长稿整篇重排。
  private func nameColor(
    _ name: String, in range: RenderedSpeechRange, snapshot: TranscriptDocumentSnapshot
  ) -> Color {
    if !range.turns.isEmpty, let isRead = isRead(name, in: snapshot) {
      return isRead ? Tokens.V1.Color.ink : Tokens.V1.Color.ink3
    }
    if isReviewed(range), !isExcluded(range), name != TranscriptSpeakerNaming.selfSpeakerLabel,
      name == styleSnapshot.inspectedSpeaker {
      return Tokens.V1.Color.accent
    }
    return SpeakerAccents.color(for: name, in: snapshot.speakers)
  }

  // MARK: - 按说话人分行

  private var bodyWidth: CGFloat {
    let width = transcriptTextContainer.containerSize.width - transcriptTextContainer.lineFragmentPadding * 2
    guard let snapshot = documentSnapshot, !snapshot.isStacked else { return width }
    return width - snapshot.columns.bodyX
  }

  /// 一个字不加，让每个人的话各起一行：把上一行最后一个字的字距撑到列宽，系统就从下一个字起换行。
  /// 换行点有的在英文词中间或左括号后面，按词折行断不开，所以整段按字折行，每一处该折在哪都先按词折行算好。
  /// 两行排法里名字写在话的上面：那一行的字一起往下移，上面空出来的画名字。
  private func breakTurns(
    of rendered: RenderedSpeechRange, in text: NSMutableAttributedString, at range: NSRange,
    _ snapshot: TranscriptDocumentSnapshot
  ) {
    let width = bodyWidth
    guard !rendered.turns.isEmpty, NSIntersectionRange(range, rendered.bodyRange).length > 0,
      width > snapshot.bodyFontSize * 2, let turnStart = rendered.turns.first?.range.location
    else { return }
    var lines: [NSRange] = []
    var cursor = turnStart - range.location
    let natural = CTTypesetterCreateWithAttributedString(text)
    for turn in rendered.turns {
      let end = NSMaxRange(turn.range) - range.location
      while cursor < end {
        let count = min(max(1, CTTypesetterSuggestLineBreak(natural, cursor, Double(width - 1))), end - cursor)
        lines.append(NSRange(location: cursor, length: count))
        cursor += count
      }
    }
    if let style = (text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?.mutableCopy()
      as? NSMutableParagraphStyle
    {
      style.lineBreakMode = .byCharWrapping
      text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))
    }
    fill(Array(lines.dropLast()), to: width - 0.5, in: text)
    guard snapshot.isStacked else { return }
    let starts = Set(rendered.turns.dropFirst().map { $0.range.location - range.location })
    let font = NSFont.systemFont(ofSize: snapshot.bodyFontSize)
    let drop = turnHeaderHeight + bodyLineHeight(snapshot) - (font.ascender - font.descender)
    for line in lines where starts.contains(line.location) { text.addAttribute(.baselineOffset, value: -drop, range: line) }
  }

  /// 两行排法里，第二行起每行话上面给名字留的高度。
  private var turnHeaderHeight: CGFloat { TranscriptRowMetrics.turnGap + Tokens.V1.Text.meta.lineHeight }

  /// 给每行最后一个字加字距，这一行正好这么宽。加了字距，字自己的宽也会变一点，所以量过再校。
  private func fill(_ lines: [NSRange], to width: CGFloat, in text: NSMutableAttributedString) {
    var tried: [(kern: CGFloat, width: CGFloat)?] = Array(repeating: nil, count: lines.count)
    for _ in 0..<4 {
      let typesetter = CTTypesetterCreateWithAttributedString(text)
      var isSettled = true
      for (index, line) in lines.enumerated() {
        let now = CTLineGetTypographicBounds(
          CTTypesetterCreateLine(typesetter, CFRange(location: line.location, length: line.length)), nil, nil, nil)
        let last = (text.string as NSString).rangeOfComposedCharacterSequence(at: NSMaxRange(line) - 1)
        let kern = text.attribute(.kern, at: last.location, effectiveRange: nil) as? CGFloat ?? 0
        guard tried[index] == nil || abs(width - now) > 0.1 else { continue }
        isSettled = false
        // 几个字符拼成的一个字，字距可能算了几份，按前后两次量到的斜率算。
        var slope: CGFloat = 1
        if let previous = tried[index], kern != previous.kern {
          slope = (now - previous.width) / (kern - previous.kern)
        }
        tried[index] = (kern, now)
        text.addAttribute(.kern, value: kern + (width - now) / (slope > 0.5 ? slope : 1), range: last)
      }
      if isSettled { return }
    }
  }

  /// 第二行起每行的名字画在哪。三列时在名字那一列、和话同一条基线；两行时在话的上面、和话左对齐。
  private func turnNames(for range: RenderedSpeechRange) -> [VisibleTranscriptDecoration.TurnName] {
    guard let snapshot = documentSnapshot, !range.turns.isEmpty else { return [] }
    let font = NSFont.systemFont(ofSize: snapshot.columns.nameSize)
    let alpha: CGFloat = isExcluded(range) ? 0.45 : 1
    return range.turns.enumerated().dropFirst().compactMap { index, rendered in
      let turn = rendered.turn
      var first: (frame: NSRect, baseline: CGFloat)?
      // 开头可能是几个字符拼成的一个表情。
      let head = (string as NSString).rangeOfComposedCharacterSequence(at: rendered.range.location)
      enumerateSegments(of: head) { frame, baseline in
        if first == nil { first = (frame, baseline) }
      }
      guard let first else { return nil }
      let text = NSAttributedString(
        string: snapshot.shortSpeakers[turn.name] ?? turn.name,
        attributes: [
          .font: font,
          .foregroundColor: NSColor(nameColor(turn.name, in: range, snapshot: snapshot)).withAlphaComponent(alpha),
        ])
      let size = text.size()
      let baseline = snapshot.isStacked
        ? first.frame.minY + turnHeaderHeight + font.descender : first.frame.minY + first.baseline
      let x = textColumn.lowerBound + (snapshot.isStacked ? 0 : snapshot.columns.nameX)
      return .init(
        index: index, text: text, rect: NSRect(x: x, y: (baseline - font.ascender).rounded(.down), width: size.width, height: size.height),
        title: turn.title, top: first.frame.minY)
    }
  }

  var turnNames: [(text: NSAttributedString, rect: NSRect, title: String)] {
    visibleDecorations.flatMap(\.names).map { ($0.text, $0.rect, $0.title) }
  }

  /// 选中的底色去掉名字那一列、名字那一行，和撑到列宽的字距右边剩的一条细缝。坐标是排版容器的。
  func selectionFrame(_ frame: CGRect) -> CGRect {
    guard hasExtras, let snapshot = documentSnapshot,
      let fragment = transcriptLayoutManager.textLayoutFragment(for: CGPoint(x: 0, y: frame.midY))
    else { return frame }
    let offset = transcriptContentStorage.offset(
      from: transcriptContentStorage.documentRange.location, to: fragment.rangeInElement.location)
    guard let range = speechRange(at: offset), !range.turns.isEmpty else { return frame }
    var frame = frame
    if snapshot.isStacked {
      let extra = frame.height - bodyLineHeight(snapshot)
      if offset == range.bodyRange.location, extra >= turnHeaderHeight - 1 {
        frame.origin.y += turnHeaderHeight
        frame.size.height -= turnHeaderHeight
      }
    } else if frame.minY > fragment.layoutFragmentFrame.minY + 1 {
      let left = transcriptTextContainer.lineFragmentPadding + snapshot.columns.bodyX
      if frame.minX < left { frame = CGRect(x: left, y: frame.minY, width: max(0, frame.maxX - left), height: frame.height) }
    }
    return frame.width <= 1 && frame.width > 0 && frame.minX > bodyWidth ? .zero : frame
  }

  /// 点在分了行的段的哪一行。
  private func turn(at point: NSPoint, in range: RenderedSpeechRange) -> TranscriptTurn? {
    guard !range.turns.isEmpty else { return nil }
    let names = visibleDecorations.first { $0.rendered.line.index == range.line.index }?.names ?? []
    return range.turns[names.last { $0.top <= point.y }?.index ?? 0].turn
  }

  /// 标记、提示排在哪一段的哪几个字后面。两行排法里标记在名字后面，分了行的在最后一行话后面。
  private func marksHost(of range: RenderedSpeechRange, in snapshot: TranscriptDocumentSnapshot) -> NSRange {
    snapshot.isStacked && range.turns.isEmpty ? range.speakerRange : range.bodyRange.dropping(last: 1)
  }

  /// 有标记、提示的那一段换成会给它们留位置的片段。
  func textLayoutManager(
    _ textLayoutManager: NSTextLayoutManager, textLayoutFragmentFor location: any NSTextLocation, in textElement: NSTextElement
  ) -> NSTextLayoutFragment {
    let offset = transcriptContentStorage.offset(from: transcriptContentStorage.documentRange.location, to: location)
    guard let snapshot = documentSnapshot, let range = speechRange(at: offset) else {
      return NSTextLayoutFragment(textElement: textElement, range: textElement.elementRange)
    }
    let isBody = !snapshot.isStacked || range.bodyRange.location == offset
    let hostsMarks = !snapshot.isStacked || isBody == !range.turns.isEmpty
    let width = hostsMarks ? marksWidth(for: range) : 0
    let note = isBody && range.isUnusable ? unusableNote : nil
    guard width > 0 || note != nil else { return NSTextLayoutFragment(textElement: textElement, range: textElement.elementRange) }
    let fragment = TranscriptMarkedFragment(textElement: textElement, range: textElement.elementRange)
    fragment.marksWidth = width
    fragment.marksLineHeight = marksLineHeight(snapshot)
    fragment.note = note
    fragment.noteIndent = snapshot.isStacked ? 0 : snapshot.columns.bodyX
    return fragment
  }

  private var savedNote: TranscriptUnusableNote?

  /// 各段的提示都一样，只有一份。
  private var unusableNote: TranscriptUnusableNote? {
    guard let snapshot = documentSnapshot else { return nil }
    if savedNote == nil { savedNote = .init(scale: snapshot.bodyFontSize / Tokens.V1.Text.stageBody.size) }
    return savedNote
  }

  /// 提示画在哪。片段里最后一行字的下面，标记另起一行时再往下。
  private func placedNote(for range: RenderedSpeechRange) -> (layout: TranscriptUnusableNote, frame: NSRect)? {
    guard range.isUnusable, let layout = unusableNote, let snapshot = documentSnapshot,
      let start = textRange(for: snapshot.isStacked ? range.bodyRange : range.paragraphRange)?.location,
      let fragment = transcriptLayoutManager.textLayoutFragment(for: start) as? TranscriptMarkedFragment,
      let text = localRect(for: snapshot.isStacked ? range.bodyRange : range.paragraphRange)
    else { return nil }
    let width = fragment.noteWidth
    let marks = fragment.wrapsMarks ? marksLineHeight(snapshot) : 0
    return (
      layout,
      NSRect(
        x: textColumn.lowerBound + fragment.noteIndent, y: text.maxY + textDrop.body + marks + TranscriptRowMetrics.noteGap,
        width: width, height: layout.height(in: width))
    )
  }

  private func paragraph(
    _ range: NSRange, in storage: NSTextStorage, _ edit: (NSMutableAttributedString, NSRange) -> Void
  ) -> NSTextParagraph {
    let text = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: range))
    edit(text, NSRange(location: 0, length: text.length))
    return NSTextParagraph(attributedString: text)
  }

  /// 三列折行对齐文字列；不是发言的行不缩进。
  private func bodyStyle(for snapshot: TranscriptDocumentSnapshot, hangs: Bool = true) -> NSMutableParagraphStyle {
    let style = NSMutableParagraphStyle()
    // 只设最小值：表情和少见字比一行高时撑开，不切掉。
    style.minimumLineHeight = bodyLineHeight(snapshot)
    let drop = textDrop(in: snapshot)
    style.paragraphSpacing = TranscriptRowMetrics.paddingY * 2 + drop.body - drop.firstLine
    if !snapshot.isStacked, hangs {
      style.tabStops = [snapshot.columns.nameX, snapshot.columns.bodyX]
        .map { NSTextTab(textAlignment: .left, location: $0) }
      // 没截断的长名字顶过文字列时，文字紧跟在后面，不丢出这一行。
      style.defaultTabInterval = Tokens.V1.Space.xs
      style.headIndent = snapshot.columns.bodyX
    }
    return style
  }

  private func bodyLineHeight(_ snapshot: TranscriptDocumentSnapshot) -> CGFloat {
    let body = Tokens.V1.Text.stageBody
    return (snapshot.bodyFontSize * body.lineHeight / body.size).rounded()
  }

  /// 最小行高多出来的空全在字的上面，字比这一行的正中低这么多。底色、▶ 和标记跟着字往下让。
  /// 两行排法里原话比名字那一行低得更多，上下间距按差额补，名字才靠着自己这一句。
  private func textDrop(in snapshot: TranscriptDocumentSnapshot) -> (firstLine: CGFloat, body: CGFloat) {
    func drop(_ size: CGFloat, in lineHeight: CGFloat) -> CGFloat {
      let font = NSFont.systemFont(ofSize: size)
      return max(0, (lineHeight - (font.ascender - font.descender)) / 2).rounded()
    }
    let body = drop(snapshot.bodyFontSize, in: bodyLineHeight(snapshot))
    let meta = Tokens.V1.Text.meta
    return (snapshot.isStacked ? drop(meta.size, in: meta.lineHeight) : body, body)
  }

  private var textDrop: (firstLine: CGFloat, body: CGFloat) {
    documentSnapshot.map(textDrop(in:)) ?? (0, 0)
  }

  /// 两行排法里时码和发言人那一行。和原话之间的空已经在原话那一行的字上面。
  private func headerStyle(for snapshot: TranscriptDocumentSnapshot) -> NSMutableParagraphStyle {
    let style = NSMutableParagraphStyle()
    style.minimumLineHeight = Tokens.V1.Text.meta.lineHeight
    style.tabStops = [NSTextTab(textAlignment: .left, location: snapshot.columns.nameX)]
    style.headIndent = snapshot.columns.nameX
    return style
  }

  private static let restyleGap = 2_000

  /// 让这几句按现在的状态重新物化，只排屏幕上的，其余滚到再排。系统每作废一段都要花时间，整人排除一次
  /// 几千段会卡住主线程，所以隔得近的连中间的句子并成一段；隔得远的（跳转前后的落点）仍各算各的。
  private func restyle(_ ranges: [RenderedSpeechRange]) {
    guard let storage = transcriptContentStorage.textStorage, !ranges.isEmpty else { return }
    transcriptContentStorage.performEditingTransaction {
      var pending: NSRange?
      for range in ranges.map(\.paragraphRange).sorted(by: { $0.location < $1.location }) {
        if let previous = pending, range.location - NSMaxRange(previous) < Self.restyleGap {
          pending = NSUnionRange(previous, range)
        } else {
          if let pending { storage.edited(.editedAttributes, range: pending, changeInLength: 0) }
          pending = range
        }
      }
      if let pending { storage.edited(.editedAttributes, range: pending, changeInLength: 0) }
    }
    // 视口最上面那段作废以后位置读出来是 0，系统会当成上面少了这么多，把滚动位置往下补，正文跳走。
    // 所以当场排好视口里的，不留给系统。
    if let visible = transcriptLayoutManager.textViewportLayoutController.viewportRange {
      transcriptLayoutManager.ensureLayout(for: visible)
    }
  }

  override func accessibilityChildren() -> [Any]? {
    var nativeChildren = super.accessibilityChildren() ?? []
    if let notice = noticeController?.view, !notice.isHidden,
      !nativeChildren.contains(where: { $0 as AnyObject === notice })
    {
      nativeChildren.insert(notice, at: 0)
    }
    guard exposesAccessibilityChrome else { return nativeChildren }
    if isBatchSelecting { return nativeChildren + [batchAccessibilityElement] }
    return nativeChildren + [speakerAccessibilityElement, timestampAccessibilityElement]
  }

  /// 正文行宽上限，跟阅读字号走。
  var readingMeasure = Tokens.V1.Size.readingMeasure {
    didSet { if readingMeasure != oldValue { setFrameSize(frame.size) } }
  }

  /// 正文上面的提示是一块 SwiftUI 视图，由上边距给它让位置，不动文档。
  private var noticeController: NSHostingController<AnyView>?
  private var noticeSize = CGSize.zero

  /// 正文上面空出来的：页头能收起的高度，再是提示。
  private var leadingSpace: CGFloat { headerInset + noticeSize.height }

  /// 上下内距是对称的。上面空出的高度摊进两边各一半，原点再往下挪一半：只有顶部让位，底部仍是 `space-lg`。
  override var textContainerOrigin: NSPoint {
    NSPoint(x: textContainerInset.width, y: leadingSpace + Tokens.V1.Space.lg)
  }

  /// 会后页头往下滚时先收起，见 `MeetingHeaderScroll`。单独渲染的转写没有它。
  private(set) weak var header: MeetingHeaderScroll?
  private var headerInset: CGFloat = 0

  func updateHeader(_ header: MeetingHeaderScroll?) {
    self.header = header
    let inset = header?.limit ?? 0
    let change = inset - headerInset
    guard change != 0 else { return updateHeaderRoom() }
    headerInset = inset
    layoutNotice(width: frame.width)
    setFrameSize(frame.size)
    updateHeaderRoom()
    if documentSnapshot != nil { header?.leadingSpaceChanged(by: change, in: enclosingScrollView) }
  }

  private struct HeaderRoom: Equatable {
    var viewport: CGSize
    var isCollapsed: Bool
    var headerInset: CGFloat
    var noticeHeight: CGFloat
    var isInstalled: Bool
  }
  private var headerRoom: HeaderRoom?
  /// 短转写撑到这么高，0 是没撑。系统会按滚动区的大小把文档缩回去，所以在 `setFrameSize` 里兜底。
  private var raisedHeight: CGFloat = 0

  /// 转写不满一屏时，页头收着也要滚得动，不然页头会自己弹出来。撑高只给短的：长的本来就够，
  /// 而且长的一设下限，换列宽以后系统就不再把文档撑回原来那么高。
  func updateHeaderRoom() {
    guard let header, let clip = enclosingScrollView?.contentView else { return }
    let room = HeaderRoom(
      viewport: clip.bounds.size, isCollapsed: header.value > 0, headerInset: headerInset,
      noticeHeight: noticeSize.height, isInstalled: documentSnapshot != nil)
    guard headerRoom != room else { return }
    headerRoom = room
    let needed = room.viewport.height + headerInset
    var isShort = false
    // 一句至少占一行，句数够多就一定比一屏长，不用排。
    if room.isCollapsed, CGFloat(speechRanges.count) * Tokens.V1.Text.stageBody.lineHeight < needed {
      transcriptLayoutManager.ensureLayout(for: transcriptContentStorage.documentRange)
      isShort = laidOutHeight < needed
    }
    guard raisedHeight != (isShort ? needed : 0) else { return }
    raisedHeight = isShort ? needed : 0
    if isShort { setFrameSize(frame.size) } else { sizeToFit() }
  }

  func updateNotice(_ notice: AnyView?, environment: EnvironmentValues) {
    guard let notice else {
      noticeController?.view.removeFromSuperview()
      noticeController = nil
      applyNoticeSize(.zero)
      return
    }
    let root = AnyView(
      notice.leadingReadingColumn()
        .fixedSize(horizontal: false, vertical: true)
        // 点开「处理建议」「查看详情」时高度从里面变，外面不会重新传一次。
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [weak self] _ in
          DispatchQueue.main.async { self?.layoutNotice(width: self?.frame.width ?? 0) }
        }
        .environment(\.self, environment))
    if let noticeController {
      noticeController.rootView = root
    } else {
      let controller = NSHostingController(rootView: root)
      controller.sizingOptions = []
      noticeController = controller
      addSubview(controller.view)
    }
    layoutNotice(width: frame.width)
  }

  private func layoutNotice(width: CGFloat) {
    guard let noticeController, width > 0 else { return }
    let height = noticeController.sizeThatFits(in: CGSize(width: width, height: 100_000)).height.rounded(.up)
    noticeController.view.frame = NSRect(x: 0, y: headerInset, width: width, height: height)
    noticeController.view.isHidden = height == 0
    applyNoticeSize(CGSize(width: width, height: height))
  }

  /// 读到中间时提示变高或收起，按高度差补滚动，正在读的那一行不跳。
  private func applyNoticeSize(_ size: CGSize) {
    let change = size.height - noticeSize.height
    let top = textContainerOrigin.y
    noticeSize = size
    guard change != 0 else { return }
    let clip = enclosingScrollView?.contentView
    let y = clip?.bounds.minY ?? 0
    setFrameSize(frame.size)
    guard let clip, documentSnapshot != nil, y > top else { return }
    actions.beginProgrammaticScroll()
    clip.scroll(to: NSPoint(x: 0, y: max(0, y + change)))
    enclosingScrollView?.reflectScrolledClipView(clip)
  }

  /// 读到的那一句和它离视口顶多远。宽度变了、排除后折行变了，照它放回原处；
  /// 放回去以后没再滚过就一直用同一句，来回开关核对栏不会越挪越远。
  private var readingPlace: (lineIndex: Int, offset: CGFloat, scrolledY: CGFloat)?
  /// 还要再试几次；大于零时正在放回途中，视口的位置不算数。
  private var readingPlaceRetries = 0

  /// 现在读到哪。正文还是空的就没有。容器位置里不算页头收起的高度，去别的分页收放过页头也对得上。
  func currentPlace() -> TranscriptReadingPlace? {
    guard let clip = enclosingScrollView?.contentView, documentSnapshot?.rows.isEmpty == false else { return nil }
    let y = clip.bounds.minY
    let collapsed = header?.value ?? 0
    guard y - collapsed > textContainerOrigin.y - headerInset, let (range, row) = firstRow(from: y + header.coveredHeight)
    else { return TranscriptReadingPlace(lineKey: nil, seconds: nil, offset: max(0, y - collapsed)) }
    return TranscriptReadingPlace(
      lineKey: range.line.overrideKey, seconds: range.seconds, offset: row.minY - y + collapsed)
  }

  /// `y` 以下第一句整句。一句比一屏还长时就是它自己。
  private func firstRow(from y: CGFloat) -> (range: RenderedSpeechRange, row: NSRect)? {
    guard let clip = enclosingScrollView?.contentView,
      let fragment = transcriptLayoutManager.textLayoutFragment(for: CGPoint(x: 0, y: y - textContainerOrigin.y))
    else { return nil }
    let start = transcriptContentStorage.offset(
      from: transcriptContentStorage.documentRange.location, to: fragment.rangeInElement.location)
    var first: (range: RenderedSpeechRange, row: NSRect)?
    for range in speechRanges[firstSpeechIndex(endingAfter: start)...] {
      guard let row = localRect(for: range.paragraphRange), row.minY < clip.bounds.maxY else { break }
      if row.minY >= y { return (range, row) }
      first = first ?? (range, row)
    }
    return first
  }

  /// 回到记下的那句。换过稿、找不到原来那句时，按时间落到最近的一句。
  func returnTo(_ place: TranscriptReadingPlace) {
    let collapsed = header?.value ?? 0
    guard place.lineKey != nil,
      let range = speechRange(matching: place.lineKey) ?? place.seconds.flatMap(nearestSpeechRange)
    else {
      actions.beginProgrammaticScroll()
      enclosingScrollView?.contentView.scroll(to: NSPoint(x: 0, y: place.offset + collapsed))
      enclosingScrollView.map { $0.reflectScrolledClipView($0.contentView) }
      return
    }
    readingPlaceRetries = 0
    readingPlace = (range.line.index, place.offset - collapsed, 0)
    returnToReadingPlace()
    recheckReadingPlace()
    scheduleViewportRefresh()
  }

  private func holdReadingPlace() {
    if readingPlaceRetries > 0 { return }
    guard let clip = enclosingScrollView?.contentView, documentSnapshot != nil,
      clip.bounds.minY > textContainerOrigin.y
    else {
      readingPlace = nil
      return
    }
    let y = clip.bounds.minY
    if let readingPlace, abs(readingPlace.scrolledY - y) < 1 { return }
    let visible = visibleDecorations.filter { $0.textRect.maxY > y && $0.textRect.minY < clip.bounds.maxY }
    readingPlace = (visible.first { $0.textRect.minY >= y } ?? visible.first)
      .map { ($0.rendered.line.index, $0.textRect.minY - textDrop.firstLine - y, y) }
  }

  private func returnToReadingPlace() {
    guard let place = readingPlace, let clip = enclosingScrollView?.contentView,
      let range = speechRangeByLineIndex[place.lineIndex]
    else {
      readingPlaceRetries = 0
      return
    }
    settle(on: range) { $0.minY - place.offset }
    readingPlace?.scrolledY = clip.bounds.minY
    guard let row = localRect(for: range.paragraphRange),
      abs(row.minY - place.offset - clip.bounds.minY) >= 1, row.minY > place.offset
    else {
      readingPlaceRetries = 0
      return
    }
    // 宽度刚变时文档高度会先缩成一屏，滚不过去；等它长回来再放。读到末尾时本来就放不到，试完为止。
    readingPlaceRetries = readingPlaceRetries == 0 ? 4 : readingPlaceRetries - 1
    guard readingPlaceRetries > 0 else { return }
    let retries = readingPlaceRetries
    DispatchQueue.main.async { [weak self] in
      guard let self, self.readingPlaceRetries == retries else { return }
      self.returnToReadingPlace()
    }
  }

  /// 换宽以后系统还会按滚动区的大小把文档再缩一次，刚放回去的位置跟着丢。下一拍还没回到那里就再放一次。
  private func recheckReadingPlace() {
    DispatchQueue.main.async { [weak self] in
      guard let self, self.readingPlaceRetries == 0, let place = self.readingPlace,
        let clip = self.enclosingScrollView?.contentView, abs(clip.bounds.minY - place.scrolledY) >= 1
      else { return }
      self.returnToReadingPlace()
    }
  }

  /// 选段的候选换一句时，旧候选那句可能刚好在视口上面。它的排版作废以后，系统偶尔按估的高度算，下面的句子整体挪
  /// 十几点，滚动位置不跟着动。人还没滚过就再对一次。
  private func keepReadingPlace() {
    guard readingPlaceRetries == 0, let held = readingPlace, let clip = enclosingScrollView?.contentView,
      abs(clip.bounds.minY - held.scrolledY) < 1
    else { return }
    DispatchQueue.main.async { [weak self] in
      guard let self, self.readingPlaceRetries == 0, let place = self.readingPlace, place == held,
        abs(clip.bounds.minY - place.scrolledY) < 1, let range = self.speechRangeByLineIndex[place.lineIndex],
        let row = self.localRect(for: range.paragraphRange), abs(row.minY - place.offset - clip.bounds.minY) >= 1
      else { return }
      self.returnToReadingPlace()
    }
  }

  /// 滚到这一句，`position` 由它的外框算出视口上缘。上面的句子没排过时位置是估的，滚过去排出视口再量，
  /// 差开就再挪，最多几次。`isReader`：读的人按键滚的，页头照样跟着收放。
  private func settle(on range: RenderedSpeechRange, isReader: Bool = false, position: (NSRect) -> CGFloat) {
    guard let scrollView = enclosingScrollView else { return }
    let clip = scrollView.contentView
    for _ in 0..<6 {
      // 系统空下来会往视口外多排一屏，那时上面多折出的行会把这一句推走，所以现在就排完再量。
      transcriptLayoutManager.ensureLayout(for: visibleRect.insetBy(dx: 0, dy: -visibleRect.height))
      guard let row = localRect(for: range.paragraphRange) else { return }
      // 刚换过宽的文档只剩一屏高，读在开头几句时那一句也在一屏以内，照排出来的高度撑开才滚得过去。
      if row.maxY > bounds.height {
        sizeToFit()
      } else if laidOutHeight > bounds.height + 1 {
        setFrameSize(NSSize(width: frame.width, height: laidOutHeight))
      }
      let y = min(max(0, bounds.height - clip.bounds.height), max(0, position(row)))
      if abs(clip.bounds.minY - y) < 1 { return }
      if !isReader { actions.beginProgrammaticScroll() }
      clip.scroll(to: NSPoint(x: 0, y: y))
      scrollView.reflectScrolledClipView(clip)
      transcriptLayoutManager.textViewportLayoutController.layoutViewport()
    }
  }

  /// 选段条在不在。它出现和消失时屏幕上的句子留在原位，读在最上面时也一样。
  var showsSelectionBar = false {
    didSet { if showsSelectionBar != oldValue { selectionBarToggled = true } }
  }
  private var selectionBarToggled = false

  /// 正文上面钉着的条出现、消失或变高，视口的上缘跟着动；屏幕上的句子留在原位。
  func viewportTopMoved(by change: CGFloat) {
    guard let clip = enclosingScrollView?.contentView, documentSnapshot != nil,
      clip.bounds.minY > (header?.value ?? 0) || selectionBarToggled || showsSelectionBar
    else { return }
    selectionBarToggled = false
    coversCutRow = showsSelectionBar
    var seen = clip.bounds
    seen.size.height += change
    let reviewed = speechRange(matching: styleSnapshot.reviewedKey)
      .flatMap { range in localRect(for: range.paragraphRange).map { seen.contains($0) } == true ? range : nil }
    // 右栏一播，回听条就出来，不能把正在核对的那段盖住。
    defer { if let reviewed, !showsWhole(reviewed) { scrollToCenter(reviewed, animated: false) } }
    holdReadingPlace()
    if readingPlace != nil {
      readingPlace?.offset -= change
      returnToReadingPlace()
    } else {
      actions.beginProgrammaticScroll()
      clip.scroll(to: NSPoint(x: 0, y: max(0, clip.bounds.minY + change)))
      enclosingScrollView?.reflectScrolledClipView(clip)
    }
    scheduleViewportRefresh()
  }

  /// 选段条出现时句子留在原位，条的下缘多半切在一句中间。这半句先盖住，读的人一滚就撤。
  private var coversCutRow = false
  private let cutRowCover = TranscriptCutRowCover()
  var cutRowCoverFrame: NSRect? { cutRowCover.superview == nil ? nil : cutRowCover.frame }

  private func updateCutRowCover() {
    let top = visibleRect.minY + header.coveredHeight
    guard coversCutRow, showsSelectionBar, let bottom = cutRowBottom(at: top) else {
      cutRowCover.removeFromSuperview()
      return
    }
    cutRowCover.frame = NSRect(x: 0, y: top, width: bounds.width, height: bottom - top)
    addSubview(cutRowCover, positioned: .above, relativeTo: nil)
    // 还没选的时候，键盘候选不能停在条底下看不见的那句上。
    if isBatchSelecting, styleSnapshot.selectedLineIndexes.isEmpty, let candidate = batchCandidateIndex,
      !visibleDecorations.contains(where: { $0.rendered.line.index == candidate && $0.textRect.minY >= top }),
      let first = visibleDecorations.first(where: { $0.rowRect.minY >= bottom - 1 })
    {
      setBatchCandidate(first.rendered)
    }
  }

  /// 被 `top` 切开的那句到哪里为止。一句长到占了三分之一屏，就只到切开的那一行为止。
  private func cutRowBottom(at top: CGFloat) -> CGFloat? {
    if let seam = visibleSeamRects.first(where: { $0.minY < top && $0.maxY > top }) { return seam.maxY }
    guard let row = visibleDecorations.first(where: { $0.textRect.minY < top && $0.textRect.maxY > top }) else { return nil }
    if row.rowRect.maxY - top <= visibleRect.height / 3 { return row.rowRect.maxY }
    let drop = textDrop.body
    var bottom: CGFloat?
    enumerateSegments(of: row.rendered.paragraphRange) { line in
      if line.minY + drop < top, line.maxY + drop > top { bottom = line.maxY + drop }
    }
    return bottom
  }

  override func setFrameSize(_ newSize: NSSize) {
    let newSize = NSSize(width: newSize.width, height: max(newSize.height, raisedHeight))
    let widthChanges = newSize.width != frame.width
    if widthChanges { holdReadingPlace() }
    if newSize.height > frame.height {
      hasOutgrownText = true
      scheduleViewportRefresh()
    }
    super.setFrameSize(newSize)
    if noticeController != nil, newSize.width != noticeSize.width { layoutNotice(width: newSize.width) }
    // 和「这场会」同一条左缘、同一个行宽，左对齐，多出来的宽度留在右边。
    let padding = transcriptTextContainer.lineFragmentPadding
    let pagePad = Tokens.V1.Size.pagePad
    let contentWidth = min(readingMeasure, max(0, newSize.width - pagePad * 2)) + padding * 2
    let inset = NSSize(width: max(0, pagePad - padding), height: leadingSpace / 2 + Tokens.V1.Space.lg)
    let containerSize = NSSize(
      width: contentWidth,
      height: CGFloat.greatestFiniteMagnitude
    )
    var needsViewportRefresh = false
    if textContainerInset != inset {
      textContainerInset = inset
      needsViewportRefresh = true
    }
    if transcriptTextContainer.containerSize != containerSize {
      let reflows = hasExtras && transcriptTextContainer.containerSize.width != containerSize.width
      transcriptTextContainer.containerSize = containerSize
      needsViewportRefresh = true
      // 分行是按列宽撑出来的，列宽变了要重算。
      if reflows { restyle(speechRanges.filter { !$0.turns.isEmpty }) }
    }
    if needsViewportRefresh {
      if widthChanges {
        returnToReadingPlace()
        recheckReadingPlace()
      }
      scheduleViewportRefresh()
    }
    if !widthChanges { keepReadingPlace() }
    header?.containerGrew()
  }

  func install(
    _ document: BuiltTranscriptDocument,
    snapshot: TranscriptDocumentSnapshot,
    style: TranscriptStyleSnapshot
  ) {
    let constructionStart = ProcessInfo.processInfo.systemUptime
    let attributedString = makeAttributedString(from: document, snapshot: snapshot)
    TranscriptTextKitDiagnostics.recordAttributedConstruction(
      duration: ProcessInfo.processInfo.systemUptime - constructionStart
    )
    let installStart = ProcessInfo.processInfo.systemUptime
    // 存储事务里 TextKit 就会按段问代理要段落：句子的位置和状态要先换成这份文档的。
    let words = selectedWords?.words
    documentSnapshot = snapshot
    savedNote = nil
    hasExtras = document.hasExtras
    speechRanges = document.speechRanges
    timeline = document.timeline
    styleSnapshot = style
    excludedLineIndexes = excludedLineIndexes(for: style)
    jumpLineIndex = nil
    centeredLineIndex = nil
    readingPlace = nil
    readingPlaceRetries = 0
    visibleDecorations = []
    transcriptContentStorage.performEditingTransaction {
      guard let storage = transcriptContentStorage.textStorage else { return }
      storage.setAttributedString(attributedString)
    }
    // 改完人选区还在原来的字上，接着能撤销或再改。
    if let words, let range = speechRange(matching: words.line.overrideKey), range.line.text == words.line.text {
      let text = words.line.text
      let start = text.utf8.index(text.startIndex, offsetBy: words.range.lowerBound)
      let end = text.utf8.index(text.startIndex, offsetBy: words.range.upperBound)
      setSelectedRange(NSRange(start..<end, in: text).shifted(by: range.bodyRange.location))
    }
    TranscriptTextKitDiagnostics.recordTextStorageInstall(
      duration: ProcessInfo.processInfo.systemUptime - installStart
    )
    documentPending = false
    invalidatePlaybackPermissions()
    seamRanges = document.seamRanges
    captureGapSeamCount = document.captureGapSeamRanges.count
    speechRangeByLineIndex = Dictionary(
      uniqueKeysWithValues: document.speechRanges.map { ($0.line.index, $0) }
    )
    locateChapters()
    headerRoom = nil
    updateHeaderRoom()
    if playbackContext != nil { DispatchQueue.main.async { [weak self] in self?.syncPlayback() } }
    scheduleMarkerRefresh()
    scheduleViewportRefresh()
    TranscriptTextKitDiagnostics.recordAttributedRebuild()
  }

  /// TextKit storage is MainActor-owned. Keep all AppKit object construction here, after the
  /// detached phase has produced only the document string and primitive character ranges.
  private func makeAttributedString(
    from document: BuiltTranscriptDocument, snapshot: TranscriptDocumentSnapshot
  ) -> NSAttributedString {
    let attributedString = NSMutableAttributedString(
      string: document.string,
      attributes: [
        .font: NSFont.systemFont(ofSize: snapshot.bodyFontSize),
        .foregroundColor: NSColor(Tokens.V1.Color.content),
        .paragraphStyle: bodyStyle(for: snapshot),
      ]
    )
    // 接缝分隔行用次要文字居中，两侧细线在 draw 里画
    // (与会中问答「新问题」分隔线同一写法,设计系统「电脑睡眠暂停」)。
    let seamStyle = NSMutableParagraphStyle()
    seamStyle.alignment = .center
    // 上一句段后已有两份行内边距，下方补同样的，上下对称(ui-polish B-17)。
    seamStyle.paragraphSpacing = TranscriptRowMetrics.paddingY * 2
    for range in document.seamRanges {
      attributedString.addAttributes(
        [
          .font: NSFont.systemFont(ofSize: Tokens.V1.Text.meta.size),
          .foregroundColor: NSColor(Tokens.V1.Color.quietInk),
          .paragraphStyle: seamStyle,
        ],
        range: NSRange(location: range.location, length: range.length + 1)
      )
    }
    return attributedString
  }

  func updateStyle(
    from old: TranscriptStyleSnapshot?,
    to new: TranscriptStyleSnapshot
  ) {
    if old?.excludedRanges != new.excludedRanges || old?.excludedSpeakers != new.excludedSpeakers {
      invalidatePlaybackPermissions()
      let excluded = excludedLineIndexes(for: new)
      let changed = excluded.symmetricDifference(excludedLineIndexes)
      excludedLineIndexes = excluded
      DispatchQueue.main.async { [weak self] in
        guard let self, !changed.isEmpty else { return }
        // 标记放不下会多出一行，读到的那句不能跟着挪。
        self.holdReadingPlace()
        self.restyle(changed.compactMap { self.speechRangeByLineIndex[$0] })
        self.returnToReadingPlace()
      }
    }
    styleSnapshot = new
    if old?.highlightedSpeaker != new.highlightedSpeaker {
      restyle(speechRanges.filter { !$0.turns.isEmpty })
    }
    if old?.reviewedKey != new.reviewedKey || old?.inspectedSpeaker != new.inspectedSpeaker {
      restyle([old?.reviewedKey, new.reviewedKey].compactMap { speechRange(matching: $0) })
    }
    scheduleMarkerRefresh()
    scheduleViewportRefresh()
  }

  func setJumpLine(_ lineIndex: Int?) {
    guard jumpLineIndex != lineIndex else { return }
    let changed = [jumpLineIndex, lineIndex].compactMap { $0.flatMap { speechRangeByLineIndex[$0] } }
    jumpLineIndex = lineIndex
    readerLeftJump = false
    restyle(changed)
    scheduleViewportRefresh()
  }

  /// 跳转以后读的人自己滚过。落点的底色等这一句滚出视口再撤。
  private var readerLeftJump = false

  func readerDidScroll() {
    readingPlaceRetries = 0
    coversCutRow = false
    cutRowCover.removeFromSuperview()
    readerLeftJump = true
    centeredLineIndex = nil
    // 两行排法里，顶部可能只露出半句。先排好视口和上下各一屏，连同上面的姓名一起排。
    // 否则下一帧量整句时才补排姓名，会把正在读的字往下推。
    guard documentSnapshot?.isStacked == true, window != nil else { return }
    let visible = visibleRect
    guard !visible.isInfinite, !visible.isEmpty else { return }
    let viewport = visible.offsetBy(dx: -textContainerOrigin.x, dy: -textContainerOrigin.y)
    transcriptLayoutManager.ensureLayout(for: viewport.insetBy(dx: 0, dy: -viewport.height))
  }

  // MARK: - 正在读哪一章

  var onChapterChange: ((Int?) -> Void)?
  var chapterStarts: [TimeInterval?] = [] {
    didSet {
      guard chapterStarts != oldValue else { return }
      locateChapters()
      scheduleViewportRefresh()
    }
  }
  /// 每一章从哪一句开始。和点章节时落在的那句同一个算法，点第三章就是第三章。
  private var chapterFirstLines: [(chapter: Int, lineIndex: Int)] = []
  private var lastReportedChapter: Int??
  /// 点章节、跟随播放放到正中的那一句。文首文末放不到正中，读的人自己滚之前以它为准。
  private var centeredLineIndex: Int?

  private func locateChapters() {
    lastReportedChapter = nil
    chapterFirstLines = chapterStarts.enumerated().compactMap { chapter, start in
      start.flatMap(nearestSpeechRange).map { (chapter, $0.line.index) }
    }
  }

  /// 视口中线那一句；滚到顶取第一句，滚到底取最后一句。
  private var readingLineIndex: Int? {
    if let centeredLineIndex { return centeredLineIndex }
    let visible = visibleRect
    if visible.minY <= textContainerOrigin.y { return visibleDecorations.first?.rendered.line.index }
    if visible.maxY >= bounds.height - 1 { return visibleDecorations.last?.rendered.line.index }
    return (visibleDecorations.last { $0.rowRect.minY <= visible.midY } ?? visibleDecorations.first)?
      .rendered.line.index
  }

  private func reportChapter() {
    guard let onChapterChange, let line = readingLineIndex else { return }
    let chapter = chapterFirstLines.last { $0.lineIndex <= line }?.chapter
    guard lastReportedChapter != .some(chapter) else { return }
    lastReportedChapter = .some(chapter)
    onChapterChange(chapter)
  }

  /// AppKit geometry/accessibility mutation must not happen synchronously inside
  /// `NSViewRepresentable.updateNSView` or `setFrameSize`; doing so feeds an invalidation
  /// back into SwiftUI's current AttributeGraph transaction. Defer both marker subviews and
  /// visible-range measurement to the next main-queue turn.
  private func scheduleMarkerRefresh() {
    guard !markerRefreshPending else { return }
    markerRefreshPending = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.markerRefreshPending = false
      self.refreshMarkers()
    }
  }

  private func scheduleViewportRefresh() {
    guard !viewportRefreshPending else { return }
    viewportRefreshPending = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.viewportRefreshPending = false
      self.refreshViewportDecorations()
    }
  }

  func speechRange(matching key: String?) -> RenderedSpeechRange? {
    guard let key else { return nil }
    return speechRanges.first { $0.line.overrideKey == key }
  }

  func updateBatchInput(_ enabled: Bool) {
    guard isBatchSelecting != enabled else { return }
    isBatchSelecting = enabled
    // 选段中不标正在播的和刚跳到的，时码的颜色跟着换。
    restyle(
      [jumpLineIndex.flatMap { speechRangeByLineIndex[$0] }, speechRange(matching: playbackKey),
        speechRange(matching: styleSnapshot.reviewedKey)].compactMap { $0 })
    lineSelectionAnchor = nil
    batchCandidateIndex = nil
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      if self.isBatchSelecting {
        self.window?.makeFirstResponder(self)
        self.setBatchCandidate(self.visibleSpeechRanges().first)
      } else {
        self.setJumpLine(nil)
        self.setAccessibilityHelp(nil)
      }
      self.refreshViewportDecorations()
    }
  }

  private func setBatchCandidate(_ range: RenderedSpeechRange?) {
    batchCandidateIndex = range?.line.index
    setJumpLine(range?.line.index)
    guard let range else { return }
    batchAccessibilityElement.setAccessibilityLabel("选段候选，空格设置首尾")
    batchAccessibilityElement.setAccessibilityValue(
      "\(range.line.index) · \(range.line.timestamp) · \(range.line.speaker)")
    batchAccessibilityElement.setAccessibilityHelp(range.line.text)
    batchAccessibilityElement.onPress = { [weak self] in
      self?.actions.onSelectBatchEndpoint?(range.line.index)
    }
    if let rect = localRect(for: range.paragraphRange) {
      batchAccessibilityElement.setAccessibilityFrameInParentSpace(rect)
    }
    setAccessibilityHelp("选段中：上下方向键移动候选，空格设置首尾，Tab 到操作，Esc 取消")
  }

  override func keyDown(with event: NSEvent) {
    guard isBatchSelecting else {
      // 只读的文本视图不认空格，照浏览器的习惯翻一屏，按着 ⇧ 往回翻。
      let pagesBySpace = event.keyCode == 49 && event.modifierFlags.isDisjoint(with: [.command, .option, .control])
      if pagesBySpace || [115, 116, 119, 121, 125, 126].contains(event.keyCode) {
        stopFollowingPlayback()
        header?.readerTookOver()
      }
      // 往上去的那一屏先排好：没排过的句子高度是估的，边滚边排会把系统的滚动打断在半路。
      let isBack = pagesBySpace && event.modifierFlags.contains(.shift)
      if isBack || event.keyCode == 116 || event.keyCode == 126 { layOutAbove() }
      guard pagesBySpace else { return super.keyDown(with: event) }
      if isBack { pageUp(nil) } else { pageDown(nil) }
      return
    }
    switch event.keyCode {
    case 53:
      actions.onCancelBatch?()
    case 48 where event.movesKeyFocus:
      if event.modifierFlags.contains(.shift) {
        window?.selectPreviousKeyView(self)
      } else {
        window?.selectNextKeyView(self)
      }
    case 125, 126:
      guard !speechRanges.isEmpty else { return }
      let current = speechRanges.firstIndex { $0.line.index == batchCandidateIndex } ?? 0
      let next = min(speechRanges.count - 1, max(0, current + (event.keyCode == 125 ? 1 : -1)))
      let range = speechRanges[next]
      setBatchCandidate(range)
      header?.readerTookOver()
      scrollRangeToVisible(range.paragraphRange)
      // 页头展开着、正文却停在中间时，往上移到的那句会在页头底下。
      if let row = localRect(for: range.paragraphRange), row.minY < visibleRect.minY + header.coveredHeight {
        moveHeader(toStart: false, animated: false)
      }
    case 49:
      if let index = batchCandidateIndex { actions.onSelectBatchEndpoint?(index) }
    case 36, 76:
      break  // Return in the document never commits a persistent batch operation.
    default:
      super.keyDown(with: event)
    }
  }

  /// 系统的 Home、End 是带动画滚过去的，路上排出来的句子一改文档高度，就停在半路。这里直接到头到尾。
  override func scrollToBeginningOfDocument(_ sender: Any?) {
    guard let first = speechRanges.first, !isBatchSelecting else { return super.scrollToBeginningOfDocument(sender) }
    settle(on: first, isReader: true) { _ in 0 }
  }

  override func scrollToEndOfDocument(_ sender: Any?) {
    guard let last = speechRanges.last, !isBatchSelecting else { return super.scrollToEndOfDocument(sender) }
    settle(on: last, isReader: true) { _ in .greatestFiniteMagnitude }
  }

  private func layOutAbove() {
    guard let y = enclosingScrollView?.contentView.bounds.minY, let (range, row) = firstRow(from: y) else { return }
    settle(on: range, isReader: true) { $0.minY - (row.minY - y) }
  }

  func nearestSpeechRange(to seconds: TimeInterval) -> RenderedSpeechRange? {
    func firstEntry(from seconds: TimeInterval) -> Int {
      var lower = 0
      var upper = timeline.count
      while lower < upper {
        let middle = (lower + upper) / 2
        if timeline[middle].seconds < seconds { lower = middle + 1 } else { upper = middle }
      }
      return lower
    }
    // 前后各取最近的一个时刻里最早的那句；一样近时取先说的。
    let next = firstEntry(from: seconds)
    var candidates = timeline.indices.contains(next) ? [timeline[next]] : []
    if next > 0 { candidates.append(timeline[firstEntry(from: timeline[next - 1].seconds)]) }
    return candidates.min { (abs($0.seconds - seconds), $0.index) < (abs($1.seconds - seconds), $1.index) }
      .map { speechRanges[$0.index] }
  }

  private var scrollGeneration = 0

  func scrollToCenter(_ range: RenderedSpeechRange, animated: Bool) {
    scrollGeneration &+= 1
    scrollToCenter(range, animated: animated, attempts: 8)
  }

  /// 转写视图刚出现时高度还是一屏，目标行要么没有几何，要么落在当前文档高度外面。
  /// 这时能滚到的最大位置是 0，回跳就停在顶部。等布局把文档撑开再滚。
  /// 窗口不在屏幕上时不走动画：离屏窗口的 animator 有时不跑，位置会停在动画起点。
  private func scrollToCenter(_ range: RenderedSpeechRange, animated: Bool, attempts: Int) {
    guard let scrollView = enclosingScrollView else { return }
    centeredLineIndex = range.line.index
    // 切回来时正在播的那句要放到正中，正等着再核对的旧位置作废，不然又被放回去。
    readingPlace = nil
    readingPlaceRetries = 0
    layoutSubtreeIfNeeded()
    // 首次挂载时视口可能仍为零，TextKit 此时按临时宽度估算的行高不能用来定位。
    guard !scrollView.contentView.bounds.isEmpty, let localRect = localRect(for: range.paragraphRange) else {
      retryScrollToCenter(range, animated: animated, attempts: attempts)
      return
    }
    let clipView = scrollView.contentView
    // 行还在当前文档高度之外，说明布局没长开；末行居中会超过最大滚距，那是正常夹紧，不是没布局。
    let lineOutsideDocument = localRect.maxY > bounds.height + 1
    if lineOutsideDocument, attempts > 0 {
      retryScrollToCenter(range, animated: animated, attempts: attempts)
      return
    }
    let onScreen = window?.screen?.frame.intersects(window?.frame ?? .zero) == true
    let desiredY = centeredPosition(of: localRect, range)
    moveHeader(toStart: desiredY <= 0, animated: animated && onScreen)
    actions.beginProgrammaticScroll()
    scrollRangeToVisible(range.paragraphRange)
    if animated && onScreen {
      let targetY = min(max(0, bounds.height - clipView.bounds.height), max(0, desiredY))
      NSAnimationContext.runAnimationGroup { context in
        context.duration = Tokens.V1.Motion.base
        context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        clipView.animator().setBoundsOrigin(NSPoint(x: 0, y: targetY))
      }
    } else {
      settle(on: range) { self.centeredPosition(of: $0, range) }
    }
  }

  /// 把这一句放到正中，视口上缘在哪。离开头太近放不到正中：第一句回到开头，页头放出来；
  /// 别的停在正文开头，页头收好。
  private func centeredPosition(of row: NSRect, _ range: RenderedSpeechRange) -> CGFloat {
    let y = row.midY - (enclosingScrollView?.contentView.bounds.height ?? 0) / 2
    guard y < headerInset else { return y }
    return range.line.index == speechRanges.first?.line.index ? 0 : headerInset
  }

  private func moveHeader(toStart: Bool, animated: Bool) {
    header?.move(
      toStart: toStart, animation: animated ? .easeInOut(duration: Tokens.V1.Motion.base) : nil,
      lasting: Tokens.V1.Motion.base, isUpdatingView: true)
    updateHeaderRoom()
  }

  private func retryScrollToCenter(_ range: RenderedSpeechRange, animated: Bool, attempts: Int) {
    guard attempts > 0 else { return }
    let generation = scrollGeneration
    let follow = lastFollowRequest
    DispatchQueue.main.async { [weak self] in
      guard self?.scrollGeneration == generation, self?.lastFollowRequest == follow else { return }
      self?.scrollToCenter(range, animated: animated, attempts: attempts - 1)
    }
  }

  override func mouseDown(with event: NSEvent) {
    stopFollowingPlayback()
    let point = convert(event.locationInWindow, from: nil)
    if isBatchSelecting {
      window?.makeFirstResponder(self)
      let range =
        visibleDecorations.first {
          $0.rowRect.minY <= point.y && point.y <= $0.rowRect.maxY
        }?.rendered
        ?? speechRange(at: characterIndex(at: event))
      if let range {
        setBatchCandidate(range)
        actions.onSelectBatchEndpoint?(range.line.index)
      }
      return
    }
    if let onRemoveExclusion = actions.onRemoveExclusion,
      let hit = badgeRects.first(where: { $0.value.contains(point) }),
      let rendered = visibleDecorations.first(where: { $0.rendered.line.index == hit.key })?
        .rendered,
      let seconds = rendered.seconds,
      let covering = ExclusionUI.coveringRange(
        at: seconds, in: styleSnapshot.excludedRanges, transcriptLineKey: rendered.line.overrideKey
      )
    {
      onRemoveExclusion(covering.id)
      return
    }
    if let words = actions.words, words.isEnabled, !documentPending,
      let hit = visibleDecorations.first(where: { clearRect(in: $0)?.contains(point) == true })
    {
      words.onClearUnusable(hit.rendered.line)
      return
    }
    for decoration in visibleDecorations {
      guard let name = decoration.names.first(where: { $0.rect.contains(point) }) else { continue }
      clickName(decoration.rendered.turns[name.index].turn, of: decoration.rendered.line, at: event)
      return
    }
    let characterIndex = characterIndex(at: event)
    if let range = speechRange(at: characterIndex) {
      if selectionEnabled, isOn(range.timestampRange, point) {
        let shiftPressed = event.modifierFlags.contains(.shift)
        lineSelectionAnchor =
          shiftPressed
          ? selectionAnchorIndex ?? range.line.index
          : range.line.index
        actions.onSelectTimestamp(range.line.index, shiftPressed)
        trackTimestampSelection(from: event)
        return
      }
      if isOn(range.speakerRange, point) {
        // Let NSTextView own double-click and drag selection starting on the speaker name.  A
        // simple click still selects the speaker once the native gesture has completed.
        super.mouseDown(with: event)
        if selectedRange().length == 0 { clickName(range.turns.first?.turn, of: range.line, at: event) }
        return
      }
    }
    super.mouseDown(with: event)
  }

  /// 名字就是这个人的入口。原来单击直接「只看此人」——一个没有任何提示的
  /// 隐藏行为,还占掉了最自然的手势(owner 2026-09-20)。现在弹这个人的菜单,
  /// 「只看」是其中一项;⌥点保留为快捷路径,菜单里印着这个快捷键。
  private func clickName(_ turn: TranscriptTurn?, of line: TranscriptSpeechLine, at event: NSEvent) {
    if event.modifierFlags.contains(.option) {
      actions.onSelectSpeaker(turn?.name ?? line.columnSpeaker)
    } else {
      speakerMenu(for: line, turn: turn)
        .popUp(positioning: nil, at: convert(event.locationInWindow, from: nil), in: self)
    }
  }

  /// 三列之间空得宽，插入点会落到最近的字上；按字的外框判，空白处不算点中。
  private func isOn(_ range: NSRange, _ point: NSPoint) -> Bool {
    localRect(for: range)?.contains(point) == true
  }

  private func trackTimestampSelection(from mouseDown: NSEvent) {
    guard let window else { return }
    let eventMask: NSEvent.EventTypeMask = [.leftMouseDragged, .leftMouseUp]
    while let next = window.nextEvent(matching: eventMask) {
      switch next.type {
      case .leftMouseDragged:
        mouseDragged(with: next)
      case .leftMouseUp:
        mouseUp(with: next)
        return
      default:
        continue
      }
    }
    lineSelectionAnchor = nil
  }

  override func mouseDragged(with event: NSEvent) {
    if isBatchSelecting { return }
    guard let anchor = lineSelectionAnchor else {
      super.mouseDragged(with: event)
      return
    }
    // 拖出视口:先滚屏、再排版、最后才把命中点夹回可见区去问位置。
    //
    // TextKit 2 只为当前视口物化 fragment,直接拿视口外的点问 `characterIndexForInsertion`
    // 会解析成**文档末尾**(与 `visibleSpeechRanges()` 顶边同一个陷阱),焦点一跳到底,
    // 选区把后面的全文都吞进去——issue #25 的「继续拖拽会把剩下来的所有内容全部选上」。
    // 夹回可见区后焦点停在当前可见的首/末行,autoscroll 把下一屏搬进视口,下一个拖拽
    // 事件接着往下延伸,锚点始终不动,跨页因此连续。
    autoscroll(with: event)
    transcriptLayoutManager.ensureLayout(for: visibleRect)
    let point = clampedToVisibleContent(convert(event.locationInWindow, from: nil))
    guard let target = speechRange(nearest: point) else { return }
    actions.onDragTimestamp(anchor, target.line.index)
  }

  /// 把点夹进当前可见区。贴边退 1pt:正好落在边界上会解析到相邻行。
  private func clampedToVisibleContent(_ point: NSPoint) -> NSPoint {
    let visible = visibleRect
    guard visible.width > 2, visible.height > 2 else { return point }
    let inset = visible.insetBy(dx: 1, dy: 1)
    return NSPoint(
      x: min(max(point.x, inset.minX), inset.maxX),
      y: min(max(point.y, inset.minY), inset.maxY)
    )
  }

  /// 视口内某点落在哪一段。顶边那一格必须**绕开**插入点查询:贴着 textContainerInset
  /// 问 `characterIndexForInsertion` 同样会拿到文档末尾(`visibleSpeechRanges()` 记的
  /// 就是这条),向上拖出视口时选区因此一路甩到全文末段。那一格直接取当前视口的首段。
  private func speechRange(nearest point: NSPoint) -> RenderedSpeechRange? {
    if point.y <= textContainerOrigin.y {
      return visibleSpeechRanges().first ?? speechRanges.first
    }
    return nearestSpeechRange(toCharacterIndex: characterIndexForInsertion(at: point))
  }

  override func mouseUp(with event: NSEvent) {
    if isBatchSelecting { return }
    guard lineSelectionAnchor != nil else {
      super.mouseUp(with: event)
      return
    }
    lineSelectionAnchor = nil
  }

  override func menu(for event: NSEvent) -> NSMenu? {
    if isBatchSelecting { return nil }
    // 正文正在换时，屏幕上的字和新的手改对不上。
    if documentPending { return copyMenu() }
    if let editing = actions.words, isOnSelection(event), let selected = selectedWords {
      guard editing.isEnabled else { return copyMenu() }
      if let words = selected.words { return menu(for: words, editing) }
      let menu = NSMenu()
      menu.addInformation("一次只能改一段里的字")
      menu.addItem(.separator())
      addCopyItem(to: menu)
      return menu
    }
    let characterIndex = characterIndex(at: event)
    guard let rendered = speechRange(at: characterIndex) else {
      return copyMenu()
    }
    let menu = NSMenu()
    let line = rendered.line
    let content = lineMenu(for: line)
    let selected = styleSnapshot.selectedLineIndexes
    let selection = actions.onExcludeSelection.flatMap { exclude in
      selected.count > 1 && selected.contains(line.index) ? (count: selected.count, exclude: exclude) : nil
    }
    content.addExclusion(selection: selection, to: menu)

    let fromPointer = [.rightMouseDown, .leftMouseDown, .otherMouseDown].contains(event.type)
    let point = fromPointer ? convert(event.locationInWindow, from: nil) : nil
    content.addQuestion(turn: point.flatMap { turn(at: $0, in: rendered) } ?? rendered.turns.first?.turn, to: menu)
    content.addClearUnusable(to: menu)
    menu.addItem(.separator())
    addCopyItem(to: menu)
    return menu
  }

  // MARK: - 选中几个字

  private enum SelectedWords {
    case one(TranscriptWords)
    case acrossLines

    var words: TranscriptWords? {
      if case .one(let words) = self { return words }
      return nil
    }
  }

  /// 选中的字碰到一段还是几段原话，带到的名字、时间不算。没选到完整的字是 nil。
  private var selectedWords: SelectedWords? {
    let selections = selectedRanges.map(\.rangeValue).filter { $0.length > 0 }
    var touched: [RenderedSpeechRange] = []
    for selection in selections {
      for range in speechRanges[firstSpeechIndex(endingAfter: selection.location)...] {
        guard range.paragraphRange.location < NSMaxRange(selection), touched.count < 2 else { break }
        let covered = NSIntersectionRange(range.bodyRange.dropping(last: 1), selection)
        if covered.length > 0, touched.last?.line.index != range.line.index { touched.append(range) }
      }
    }
    guard let range = touched.first else { return nil }
    guard touched.count == 1, selections.count == 1 else { return .acrossLines }
    return TranscriptWords(line: range.line, selection: selections[0].shifted(by: -range.bodyRange.location)).map { .one($0) }
  }

  /// 右键点在选中的字上。按字的外框算；键盘打开的菜单没有位置，算点在选区里。
  private func isOnSelection(_ event: NSEvent) -> Bool {
    let ranges = selectedRanges.map(\.rangeValue).filter { $0.length > 0 }
    guard !ranges.isEmpty else { return false }
    guard [.rightMouseDown, .leftMouseDown, .otherMouseDown].contains(event.type) else { return true }
    let point = convert(event.locationInWindow, from: nil)
    // 只看屏幕上的句子：选了全文时不把整篇排一遍。
    for visible in visibleDecorations {
      for range in ranges {
        let shown = NSIntersectionRange(range, visible.rendered.paragraphRange)
        guard shown.length > 0 else { continue }
        var hit = false
        enumerateSegments(of: shown) { hit = hit || $0.contains(point) }
        if hit { return true }
      }
    }
    return false
  }

  private func menu(for words: TranscriptWords, _ editing: TranscriptWordsEditing) -> NSMenu {
    let menu = NSMenu()
    let content = lineMenu(for: words.line)
    content.addQuestion(about: words, to: menu)
    menu.addItem(.separator())
    content.addExclusionChoice(to: menu)
    addCopyItem(to: menu)
    return menu
  }

  private func lineMenu(for line: TranscriptSpeechLine) -> TranscriptLineMenu {
    TranscriptLineMenu(
      line: line, labels: documentSnapshot?.choices(for: line) ?? [],
      isUnusable: documentSnapshot?.unusableLines.contains(line.overrideKey) == true,
      excludedRanges: styleSnapshot.excludedRanges, excludedSpeakers: styleSnapshot.excludedSpeakers,
      actions: .init(
        onOverride: actions.onOverride, onChoosePerson: actions.onChoosePerson, onRequestNewName: actions.onRequestNewName,
        rosterChoices: actions.rosterChoices, onExcludeLine: actions.onExcludeLine,
        onRemoveExclusion: actions.onRemoveExclusion, onSetSpeakerExcluded: actions.onSetSpeakerExcluded,
        words: actions.words))
  }

  var clearUnusableRect: NSRect? { visibleDecorations.lazy.compactMap { self.clearRect(in: $0) }.first }

  private func clearRect(in decoration: VisibleTranscriptDecoration) -> NSRect? {
    decoration.note.map { $0.layout.clearRect(in: $0.frame) }
  }

  /// 说话人菜单。按作用域分两区:上半管这个人(全部 N 段),下半管这一段或这一行。
  /// 不分区会把「这段说错人了」误操作成「全体改名」(Fable 评审 2026-09-20)。
  func speakerMenu(for line: TranscriptSpeechLine, turn: TranscriptTurn?) -> NSMenu {
    let speaker = turn?.name ?? line.columnSpeaker
    let total =
      documentSnapshot?.rows.reduce(into: 0) { count, row in
        if case .speech(let other) = row, other.isSpoken(by: speaker) { count += 1 }
      } ?? 0
    let menu = NSMenu()
    menu.addInformation("「\(speaker)」· 全部 \(total) 段")
    let isSelf = line.originalSpeaker == TranscriptSpeakerNaming.selfSpeakerLabel
    let inRoster = actions.nameableLabels?.contains(line.originalSpeaker) != false
    if !isSelf && inRoster {
      if let onRequestNamingLine = actions.onRequestNamingLine {
        menu.addAction("给「\(line.speaker)」填昵称…") { onRequestNamingLine(line) }
      } else if let onRequestNaming = actions.onRequestNaming {
        menu.addAction("给「\(line.speaker)」填昵称…") { onRequestNaming(line.originalSpeaker) }
      }
    }
    if let onToggleSpeakerHighlight = actions.onToggleSpeakerHighlight {
      menu.addAction("跟读「\(speaker)」的发言") { onToggleSpeakerHighlight(speaker) }
    }
    menu.addAction("只看「\(speaker)」的发言　⌥点") { [actions] in
      actions.onSelectSpeaker(speaker)
    }
    // 有编号速记稿的「其他人」是未归属的散句，不能一起排除。「我」和已有排除的恢复入口照旧。
    let excluded = styleSnapshot.excludedSpeakers.contains(line.originalSpeaker)
    if let onSetSpeakerExcluded = actions.onSetSpeakerExcluded, inRoster || isSelf || excluded {
      menu.addAction(excluded ? "恢复「\(line.speaker)」的纪要参与" : "「\(line.speaker)」不参会") {
        onSetSpeakerExcluded(line.originalSpeaker, !excluded)
      }
    }
    if !documentPending {
      menu.addItem(.separator())
      lineMenu(for: line).addQuestion(turn: turn, to: menu)
    }
    return menu
  }

  /// 「不进纪要」标签的命中区,draw 时记下。
  private var badgeRects: [Int: NSRect] = [:]
  private lazy var exclusionBadgeText = NSAttributedString(
    string: "不进纪要",
    attributes: [
      .font: NSFont.systemFont(ofSize: Tokens.V1.Text.micro.size, weight: .semibold),
      .foregroundColor: NSColor(Tokens.V1.Color.ink2),
    ]
  )

  private lazy var exclusionBadgeSize: NSSize = {
    let text = exclusionBadgeText.size()
    return NSSize(width: text.width + Tokens.V1.Space.s2xs * 2, height: text.height + 2)
  }()

  /// 标记排在 `anchor` 后面隔 8：三列时是最后一行文字，两行时是发言人名字。
  private func exclusionBadgeFrame(after anchor: NSRect) -> NSRect {
    NSRect(
      x: anchor.maxX + Tokens.V1.Space.xs, y: anchor.midY - exclusionBadgeSize.height / 2,
      width: exclusionBadgeSize.width, height: exclusionBadgeSize.height)
  }

  /// 这一句的标记一共多宽，每个前面隔 8。没有标记是 0。
  private func marksWidth(for range: RenderedSpeechRange) -> CGFloat {
    var width: CGFloat = 0
    if isExcluded(range) { width += Tokens.V1.Space.xs + exclusionBadgeSize.width }
    if hasRecognitionFlag(range) { width += Tokens.V1.Space.xs + recognitionFlagSize.width }
    return width.rounded(.up)
  }

  private func marksLineHeight(_ snapshot: TranscriptDocumentSnapshot) -> CGFloat {
    snapshot.isStacked ? Tokens.V1.Text.meta.lineHeight : bodyLineHeight(snapshot)
  }

  /// 最后一行放不下，标记另起了一行。
  private func wrapsMarks(_ range: RenderedSpeechRange) -> Bool {
    guard let snapshot = documentSnapshot, let start = textRange(for: marksHost(of: range, in: snapshot))?.location
    else { return false }
    return (transcriptLayoutManager.textLayoutFragment(for: start) as? TranscriptMarkedFragment)?.wrapsMarks == true
  }

  private func hasRecognitionFlag(_ range: RenderedSpeechRange) -> Bool {
    documentSnapshot?.recognitionFlagIndexes.contains(range.line.index) == true
  }

  private func markAnchor(for range: RenderedSpeechRange) -> NSRect? {
    guard let snapshot = documentSnapshot, hasRecognitionFlag(range) || isExcluded(range) else { return nil }
    let host = marksHost(of: range, in: snapshot)
    var last: NSRect?
    enumerateSegments(of: host) { last = $0 }
    guard let last, wrapsMarks(range) else { return last }
    // 另起一行时和文字列对齐；标记总是排在它后面隔 8，所以往左退 8。
    let indent = !snapshot.isStacked ? snapshot.columns.bodyX
      : range.turns.isEmpty ? snapshot.columns.nameX : 0
    return NSRect(
      x: textColumn.lowerBound + indent - Tokens.V1.Space.xs, y: last.maxY, width: 0, height: marksLineHeight(snapshot))
  }

  override func resetCursorRects() {
    super.resetCursorRects()
    for decoration in visibleDecorations {
      if let speakerRect = decoration.speakerRect {
        addCursorRect(speakerRect, cursor: .pointingHand)
      }
      for name in decoration.names { addCursorRect(name.rect, cursor: .pointingHand) }
      // 时间戳本来就是「选中这一段」的手势(Shift 可扩选),但看不出能点。
      // 给一个手型光标,不另加把手——少一个常驻元素。
      if let timestampRect = decoration.timestampRect, selectionEnabled {
        addCursorRect(timestampRect, cursor: .pointingHand)
      }
    }
    for rect in badgeRects.values + visibleDecorations.compactMap({ clearRect(in: $0) }) {
      addCursorRect(rect, cursor: .pointingHand)
    }
  }

  override func draw(_ dirtyRect: NSRect) {
    let snapshot = styleSnapshot
    let decorations = visibleDecorations
    // 圆角都一样；连着几句同一种底色（选段、跟读）并成一块，中间不留缺口。
    var blocks: [(rect: NSRect, color: NSColor, joins: Bool)] = []
    for decoration in decorations {
      let range = decoration.rendered
      guard let color = backgroundColor(for: range, snapshot: snapshot) else { continue }
      let joins = !isLit(range) && !(isBatchSelecting && batchCandidateIndex == range.line.index)
      if joins, let last = blocks.last, last.joins, last.color == color, decoration.rowRect.minY - last.rect.maxY < 1 {
        blocks[blocks.count - 1].rect = last.rect.union(decoration.rowRect)
      } else {
        blocks.append((decoration.rowRect, color, joins))
      }
    }
    let radius = Tokens.V1.Radius.md
    for block in blocks {
      block.color.setFill()
      NSBezierPath(roundedRect: block.rect, xRadius: radius, yRadius: radius).fill()
    }

    super.draw(dirtyRect)
    NSColor(Tokens.V1.Color.matrix).setFill()
    // 两侧细线随阅读列：只画到正文列的左右缘。
    let (lineMinX, lineMaxX) = (textColumn.lowerBound, textColumn.upperBound)
    for rect in visibleSeamRects {
      let y = rect.midY.rounded(.down)
      let height = Tokens.V1.Size.controlRuleWidth
      if rect.minX - Tokens.V1.Space.xs > lineMinX {
        NSRect(x: lineMinX, y: y, width: rect.minX - Tokens.V1.Space.xs - lineMinX, height: height)
          .fill()
      }
      if lineMaxX > rect.maxX + Tokens.V1.Space.xs {
        NSRect(
          x: rect.maxX + Tokens.V1.Space.xs, y: y,
          width: lineMaxX - rect.maxX - Tokens.V1.Space.xs, height: height
        ).fill()
      }
    }
    for decoration in decorations {
      let range = decoration.rendered
      if let speaker = snapshot.inspectedSpeaker, !isExcluded(range) {
        drawReviewEdges(for: speaker, in: decoration)
      }
      for name in decoration.names { name.text.draw(at: name.rect.origin) }
      if let note = decoration.note { note.layout.draw(in: note.frame) }
      if isExcluded(range), let anchor = decoration.markAnchor {
        // 标签画成一枚实心胶囊,不再是半透明的字。它同时是撤销入口,点一下就恢复,
        // 半透明的东西看着像装饰,没人会去点。
        let pill = exclusionBadgeFrame(after: anchor)
        NSColor(Tokens.V1.Color.paper3).setFill()
        NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()
        exclusionBadgeText.draw(at: NSPoint(x: pill.minX + Tokens.V1.Space.s2xs, y: pill.minY + 1))
        badgeRects[range.line.index] = pill.insetBy(dx: -2, dy: -2)
      }
    }
  }

  /// 逐句核对按显示名找原话。只画屏幕上的姓名侧线，不改文字、跟读底或命中区。
  private func drawReviewEdges(for speaker: String, in decoration: VisibleTranscriptDecoration) {
    let range = decoration.rendered
    guard let snapshot = documentSnapshot,
      !snapshot.isSpeakerFiltered || snapshot.readingSpeakers.contains(speaker) else { return }
    func drawEdge(x: CGFloat, y: CGFloat) {
      NSColor(Tokens.V1.Color.accent).setFill()
      NSRect(
        x: x - Tokens.V1.Space.xs - Tokens.V1.Size.selectionEdge, y: y.rounded(),
        width: Tokens.V1.Size.selectionEdge, height: Tokens.V1.Text.meta.lineHeight
      ).fill()
    }
    if range.firstName == speaker, let rect = decoration.speakerRect {
      drawEdge(x: rect.minX, y: decoration.textRect.minY)
    }
    for name in decoration.names where range.turns[name.index].turn.name == speaker {
      drawEdge(x: name.rect.minX, y: name.rect.minY)
    }
  }

  /// 现在不进纪要的句子。状态一变整篇只算一遍，画的时候只查这里：逐句去翻所有排除段，
  /// 五万行、三百条单句排除时主线程要停几秒。
  fileprivate var excludedLineIndexes: Set<Int> = []

  private func isExcluded(_ range: RenderedSpeechRange) -> Bool {
    excludedLineIndexes.contains(range.line.index)
  }

  /// 判定和 `ExclusionUI.coveringRange` 一样：有行键的只认行键，没有的按时间，两头都算。
  private func excludedLineIndexes(for style: TranscriptStyleSnapshot) -> Set<Int> {
    guard !style.excludedRanges.isEmpty || !style.excludedSpeakers.isEmpty else { return [] }
    var keys: Set<String> = []
    var spans: [ClosedRange<TimeInterval>] = []
    for range in style.excludedRanges { keys.formUnion(range.transcriptLineKeys ?? []) }
    let bounds = style.excludedRanges.filter { $0.transcriptLineKeys == nil }.flatMap(\.wholeSecondBounds)
    for range in bounds.sorted(by: { $0.lowerBound < $1.lowerBound }) {
      if let last = spans.last, range.lowerBound <= last.upperBound {
        spans[spans.count - 1] = last.lowerBound...max(last.upperBound, range.upperBound)
      } else {
        spans.append(range)
      }
    }
    // 并过的时间段前后不相叠，只可能落在最后一个开始得不比它晚的里面。
    func isCovered(_ seconds: TimeInterval) -> Bool {
      var lower = 0
      var upper = spans.count
      while lower < upper {
        let middle = (lower + upper) / 2
        if spans[middle].lowerBound <= seconds { lower = middle + 1 } else { upper = middle }
      }
      return lower > 0 && seconds <= spans[lower - 1].upperBound
    }
    var result: Set<Int> = []
    for range in speechRanges {
      if style.excludedSpeakers.contains(range.line.originalSpeaker) {
        result.insert(range.line.index)
      } else if let seconds = range.seconds,
        isCovered(seconds) || (!keys.isEmpty && keys.contains(range.line.overrideKey))
      {
        result.insert(range.line.index)
      }
    }
    return result
  }

  private func textRange(for range: NSRange) -> NSTextRange? {
    guard
      let start = transcriptContentStorage.location(
        transcriptContentStorage.documentRange.location,
        offsetBy: range.location
      ),
      let end = transcriptContentStorage.location(start, offsetBy: range.length)
    else { return nil }
    return NSTextRange(location: start, end: end)
  }

  /// 整段都露在外面，没被页头盖住。
  func showsWhole(_ range: RenderedSpeechRange) -> Bool {
    guard let row = localRect(for: range.paragraphRange) else { return false }
    let shown = visibleRect
    return row.minY >= shown.minY + header.coveredHeight && row.maxY <= shown.maxY
  }

  func bodyIsVisible(_ key: String) -> Bool {
    guard let range = speechRange(matching: key), let row = localRect(for: range.paragraphRange) else { return false }
    return row.intersects(visibleRect)
  }

  var candidateIsMarked: Bool {
    guard let batchCandidateIndex, let range = speechRangeByLineIndex[batchCandidateIndex] else { return false }
    return backgroundColor(for: range, snapshot: styleSnapshot) == NSColor(Tokens.V1.Color.accentSoft)
  }

  private func backgroundColor(
    for range: RenderedSpeechRange,
    snapshot: TranscriptStyleSnapshot
  ) -> NSColor? {
    if isPlaying(range) { return NSColor(Tokens.V1.Color.accentSoft) }
    if isBatchSelecting, batchCandidateIndex == range.line.index {
      return NSColor(Tokens.V1.Color.accentSoft)
    }
    if isJumpTarget(range) || isReviewed(range) { return NSColor(Tokens.V1.Color.accentSoft) }
    if snapshot.selectedLineIndexes.contains(range.line.index) {
      return NSColor(Tokens.V1.Color.me).withAlphaComponent(0.10)
    }
    if let speaker = snapshot.highlightedSpeaker, range.line.isSpoken(by: speaker) {
      return NSColor(
        SpeakerAccents.color(for: speaker, in: documentSnapshot?.speakers ?? [])
      ).withAlphaComponent(0.12)
    }
    return nil
  }

  /// 选段中不标正在播的那句，只留声波。
  private func isPlaying(_ range: RenderedSpeechRange) -> Bool {
    !isBatchSelecting && playbackKey == range.line.overrideKey
  }

  private func isJumpTarget(_ range: RenderedSpeechRange) -> Bool {
    !isBatchSelecting && jumpLineIndex == range.line.index
  }

  /// 核对栏选中的，一直亮到那边换一段。
  private func isReviewed(_ range: RenderedSpeechRange) -> Bool {
    !isBatchSelecting && styleSnapshot.reviewedKey == range.line.overrideKey
  }

  /// 正在播的、刚跳到的、正在核对的：选中底，时码墨青。
  private func isLit(_ range: RenderedSpeechRange) -> Bool {
    isPlaying(range) || isJumpTarget(range) || isReviewed(range)
  }

  // MARK: - 复制

  /// ⌘C、右键「复制」和把选中的字拖出去都从这里写剪贴板，写成改三列之前的格式。
  override func writeSelection(to pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
    guard type == .string || writablePasteboardTypes.contains(type) else {
      return super.writeSelection(to: pboard, type: type)
    }
    return pboard.setString(copiedText(), forType: type)
  }

  private func copiedText() -> String {
    let source = string as NSString
    return selectedRanges.map { copiedText(in: $0.rangeValue, of: source) }.joined(separator: "\n")
  }

  private func copiedText(in selection: NSRange, of source: NSString) -> String {
    let end = NSMaxRange(selection)
    var output = ""
    var cursor = selection.location
    for range in speechRanges[firstSpeechIndex(endingAfter: selection.location)...] {
      guard range.paragraphRange.location < end else { break }
      let covered = NSIntersectionRange(range.headerRange, selection)
      guard covered.length > 0 else { continue }
      output += source.substring(with: NSRange(location: cursor, length: covered.location - cursor))
      if let mixed = copiedSegments(of: range, selection: selection, source: source) {
        output += mixed.text
        cursor = mixed.end
        continue
      }
      output += copiedHeader(of: range, covered: covered, source: source)
      cursor = NSMaxRange(covered)
    }
    return output + source.substring(with: NSRange(location: cursor, length: end - cursor))
  }

  /// 几个人说的一句，从头选进正文时逐段写名字和原来的时间，每段只带选中的字。
  private func copiedSegments(
    of range: RenderedSpeechRange, selection: NSRange, source: NSString
  ) -> (text: String, end: Int)? {
    guard range.line.attribution != nil, NSIntersectionRange(range.headerRange, selection) == range.headerRange
    else { return nil }
    let time = source.substring(with: range.timestampRange)
    let parts = range.line.segments.compactMap { segment -> (text: String, end: Int)? in
      let part = NSIntersectionRange(NSRange(segment.utf16Range).shifted(by: range.bodyRange.location), selection)
      guard part.length > 0 else { return nil }
      return ("\(segment.speaker)  \(time)  \n\(source.substring(with: part))", NSMaxRange(part))
    }
    guard let last = parts.last else { return nil }
    return (parts.map(\.text).joined(separator: "\n"), last.end)
  }

  /// 时码和名字都选全了：「名字、两个空格、时码、两个空格、换行」，名字写全名。只选到一部分时选到什么
  /// 是什么，制表符换成两个空格。
  private func copiedHeader(of range: RenderedSpeechRange, covered: NSRange, source: NSString) -> String {
    let includesSeparator = NSMaxRange(covered) == NSMaxRange(range.headerRange)
    let hasWholeName = NSIntersectionRange(covered, range.speakerRange) == range.speakerRange
    if covered.location == range.headerRange.location, hasWholeName {
      return "\(range.firstName)  \(source.substring(with: range.timestampRange))" + (includesSeparator ? "  \n" : "")
    }
    var text = source.substring(with: covered)
    if hasWholeName {
      let beforeName = NSRange(location: covered.location, length: range.speakerRange.location - covered.location)
      let afterName = NSRange(
        location: NSMaxRange(range.speakerRange), length: NSMaxRange(covered) - NSMaxRange(range.speakerRange))
      text = source.substring(with: beforeName) + range.firstName + source.substring(with: afterName)
    }
    return text.replacingOccurrences(of: "\t", with: "  ")
  }

  // MARK: - 读屏

  /// 读屏按范围取字来念。截断的名字换回全名，字的位置仍按屏幕上的算。
  override func accessibilityString(for range: NSRange) -> String? {
    accessibilityAttributedString(for: range)?.string
  }

  override func accessibilityAttributedString(for range: NSRange) -> NSAttributedString? {
    guard let text = super.accessibilityAttributedString(for: range), text.length == range.length,
      let short = documentSnapshot?.shortSpeakers, !short.isEmpty || hasExtras
    else { return super.accessibilityAttributedString(for: range) }
    let spoken = NSMutableAttributedString(attributedString: text)
    var edits: [(range: NSRange, text: String)] = []
    for speech in speechRanges[firstSpeechIndex(endingAfter: range.location)...] {
      guard speech.timestampRange.location < NSMaxRange(range) else { break }
      let written = short[speech.firstName] ?? speech.firstName
      if written != speech.firstTitle, NSIntersectionRange(speech.speakerRange, range) == speech.speakerRange {
        edits.append((speech.speakerRange, speech.firstTitle))
      }
      // 每行先念名字再念话。
      for turn in speech.turns.dropFirst() where NSLocationInRange(turn.range.location, range) {
        edits.append((NSRange(location: turn.range.location, length: 0), " \(turn.turn.title)："))
      }
      // 提示跟在原话后面念。
      let end = NSMaxRange(speech.bodyRange) - 1
      if speech.isUnusable, range.location < end, end <= NSMaxRange(range) {
        edits.append((NSRange(location: end, length: 0), " " + TranscriptUnusableNote.message))
      }
    }
    for edit in edits.reversed() {
      spoken.replaceCharacters(in: edit.range.shifted(by: -range.location), with: edit.text)
    }
    return spoken
  }

  private var hasExtras = false

  private func copyMenu() -> NSMenu {
    let menu = NSMenu()
    addCopyItem(to: menu)
    return menu
  }

  private func addCopyItem(to menu: NSMenu) {
    let item = NSMenuItem(title: "复制", action: #selector(NSTextView.copy(_:)), keyEquivalent: "c")
    item.target = self
    item.isEnabled = selectedRange().length > 0
    menu.addItem(item)
  }

  private func characterIndex(at event: NSEvent) -> Int {
    characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
  }

  private func speechRange(at characterIndex: Int) -> RenderedSpeechRange? {
    let index = firstSpeechIndex(endingAfter: characterIndex)
    guard speechRanges.indices.contains(index),
      NSLocationInRange(characterIndex, speechRanges[index].paragraphRange)
    else { return nil }
    return speechRanges[index]
  }

  private func firstSpeechIndex(endingAfter characterIndex: Int) -> Int {
    var lower = 0
    var upper = speechRanges.count
    while lower < upper {
      let middle = (lower + upper) / 2
      if NSMaxRange(speechRanges[middle].paragraphRange) <= characterIndex {
        lower = middle + 1
      } else {
        upper = middle
      }
    }
    return lower
  }

  private func nearestSpeechRange(toCharacterIndex characterIndex: Int) -> RenderedSpeechRange? {
    if let exact = speechRange(at: characterIndex) { return exact }
    return speechRanges.min { lhs, rhs in
      distance(from: characterIndex, to: lhs.paragraphRange)
        < distance(from: characterIndex, to: rhs.paragraphRange)
    }
  }

  private func distance(from location: Int, to range: NSRange) -> Int {
    if location < range.location { return range.location - location }
    if location >= NSMaxRange(range) { return location - NSMaxRange(range) }
    return 0
  }

  private func visibleSpeechRanges() -> ArraySlice<RenderedSpeechRange> {
    guard !speechRanges.isEmpty else { return [] }
    let visible = visibleRect
    // At the top edge AppKit's insertion lookup can resolve to the document end
    // while TextKit is still materializing the first fragment. Keep the first
    // viewport anchored to the first speech range instead of hiding chrome until
    // a later bounds change.
    let firstCharacter: Int
    if visible.minY <= textContainerOrigin.y {
      firstCharacter = 0
    } else {
      firstCharacter = characterIndexForInsertion(
        at: NSPoint(x: textContainerInset.width, y: visible.minY)
      )
    }
    // 底边同样退 1pt 再问(同 `clampedToVisibleContent`):正好落在视口下沿时那一格可能还没物化,
    // 会解析成文档末尾,把五万行全当成可见行逐段排版,主线程卡十几秒(ui-polish T6 换行距后撞上)。
    let lastCharacter = characterIndexForInsertion(
      at: NSPoint(x: textContainerInset.width, y: max(visible.minY, visible.maxY - 1))
    )
    var firstIndex = 0
    var upper = speechRanges.count
    while firstIndex < upper {
      let middle = (firstIndex + upper) / 2
      if NSMaxRange(speechRanges[middle].paragraphRange) < firstCharacter {
        firstIndex = middle + 1
      } else {
        upper = middle
      }
    }
    var lastIndex = firstIndex
    while lastIndex < speechRanges.count,
      speechRanges[lastIndex].paragraphRange.location <= lastCharacter
    {
      lastIndex += 1
    }
    return speechRanges[firstIndex..<lastIndex]
  }

  /// 屏幕外还没排过的句子要给整段的范围；从句子中间量，TextKit 不给外框。
  private func localRect(for range: NSRange) -> NSRect? {
    var union = NSRect.null
    enumerateSegments(of: range) { union = union.union($0) }
    return union.isNull || union.isEmpty ? nil : union
  }

  /// 逐行给出这段文字的外框，坐标是正文视图的。
  private func enumerateSegments(of range: NSRange, _ body: (NSRect) -> Void) {
    enumerateSegments(of: range) { frame, _ in body(frame) }
  }

  /// 基线从外框的上缘算。
  private func enumerateSegments(of range: NSRange, _ body: (NSRect, _ baseline: CGFloat) -> Void) {
    guard
      let start = transcriptContentStorage.location(
        transcriptContentStorage.documentRange.location,
        offsetBy: range.location
      ),
      let end = transcriptContentStorage.location(start, offsetBy: range.length),
      let textRange = NSTextRange(location: start, end: end)
    else { return }
    transcriptLayoutManager.ensureLayout(for: textRange)
    let origin = textContainerOrigin
    transcriptLayoutManager.enumerateTextSegments(
      in: textRange,
      type: .standard,
      options: [.rangeNotRequired]
    ) { _, segmentFrame, baseline, _ in
      body(segmentFrame.offsetBy(dx: origin.x, dy: origin.y), baseline)
      return true
    }
  }

  /// 三列合起来的左右缘。
  private var textColumn: ClosedRange<CGFloat> {
    let minX = textContainerOrigin.x + transcriptTextContainer.lineFragmentPadding
    let width = transcriptTextContainer.containerSize.width - transcriptTextContainer.lineFragmentPadding * 2
    return minX...(minX + max(0, width))
  }

  /// 状态一变，视口上面的句子可能要重排，系统先按估的高度把字画出来，排准以后不会自己挪。
  /// 画字时的总高就是这个视图的高度，对不上就再画一次，不然底色、▶ 和字差开，要滚一下才对上。
  private func redrawIfLayoutMoved() {
    guard documentSnapshot != nil, abs(max(laidOutHeight, minSize.height, raisedHeight) - frame.height) >= 1 else { return }
    transcriptLayoutManager.textViewportLayoutController.layoutViewport()
  }

  /// 按现在排出来的（没排到的是估的），整份正文多高。
  private var laidOutHeight: CGFloat {
    transcriptLayoutManager.usageBoundsForTextContainer.height + textContainerInset.height * 2
  }

  /// 系统把字画在里面一层，那层只在 `layout()` 里跟着变高。这个视图常在同一次排版里又长高，那层就停在原来的
  /// 高度，把下面的字裁掉，要滚一下才补上。所以长高以后下一拍再排一次。
  private var hasOutgrownText = false

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil { scheduleViewportRefresh() }
  }

  func refreshViewportDecorations() {
    // 下一拍可能已经切走，脱窗后的无限视口会让 TextKit 排完整篇。重新挂窗时再量。
    guard window != nil, !visibleRect.isInfinite, !visibleRect.isEmpty else { return }
    if hasOutgrownText {
      hasOutgrownText = false
      needsLayout = true
    }
    layoutSubtreeIfNeeded()
    transcriptLayoutManager.ensureLayout(for: visibleRect)
    redrawIfLayoutMoved()
    let visibleRanges = visibleSpeechRanges()
    let column = textColumn
    let drop = textDrop
    visibleDecorations = visibleRanges.compactMap { range in
      guard var text = localRect(for: range.paragraphRange) else { return nil }
      if let documentSnapshot, !documentSnapshot.isStacked || !range.turns.isEmpty, wrapsMarks(range) {
        text.size.height += marksLineHeight(documentSnapshot)
      }
      let note = placedNote(for: range)
      if let note { text.size.height = note.frame.maxY - drop.body - text.minY }
      return VisibleTranscriptDecoration(
        rendered: range,
        textRect: NSRect(
          x: column.lowerBound, y: text.minY + drop.firstLine, width: column.upperBound - column.lowerBound,
          height: text.height - drop.firstLine + drop.body),
        speakerRect: localRect(for: range.speakerRange),
        timestampRect: localRect(for: range.timestampRange),
        markAnchor: markAnchor(for: range)?.offsetBy(dx: 0, dy: drop.firstLine),
        note: note,
        names: turnNames(for: range)
      )
    }
    if readerLeftJump, !isBatchSelecting, let jumpLineIndex,
      !visibleRanges.contains(where: { $0.line.index == jumpLineIndex })
    {
      setJumpLine(nil)
    }
    refreshSpeakerToolTips()
    refreshPlayButtons()
    updateRecognitionFlagLabels()
    // 只量可见发言段附近的分隔行:远处的 range 去 ensureLayout 会把长转写整段排版一遍。
    let nearbyStart = (visibleRanges.first?.paragraphRange.location ?? 0) - 256
    let nearbyEnd = visibleRanges.last.map { NSMaxRange($0.paragraphRange) + 256 } ?? Int.max
    visibleSeamRects = seamRanges.compactMap { range in
      guard range.location >= nearbyStart, range.location <= nearbyEnd,
        let rect = localRect(for: range), rect.intersects(visibleRect)
      else { return nil }
      return rect
    }
    updateCutRowCover()
    refreshAccessibilityChrome()
    reportViewportAnchor()
    reportChapter()
    window?.invalidateCursorRects(for: self)
    needsDisplay = true
  }

  /// 截断的名字悬停出全名，同一段里同名的再写上编号。提示不留住拥有者，字串由这里留着。
  private var speakerToolTips: [(tag: NSView.ToolTipTag, name: NSString)] = []

  var speakerToolTipNames: [String] { speakerToolTips.map { $0.name as String } }

  private func refreshSpeakerToolTips() {
    for tip in speakerToolTips { removeToolTip(tip.tag) }
    speakerToolTips = visibleDecorations.flatMap { decoration in
      let range = decoration.rendered
      let first = decoration.speakerRect.map { (rect: $0, name: range.firstName, title: range.firstTitle) }
      let others = decoration.names.map { (rect: $0.rect, name: range.turns[$0.index].turn.name, title: $0.title) }
      return ((first.map { [$0] } ?? []) + others)
        .filter { documentSnapshot?.shortSpeakers[$0.name] != nil || $0.title != $0.name }
        .map { name in
          let text = name.title as NSString
          return (addToolTip(name.rect, owner: text, userData: nil), text)
        }
    }
  }

  private var playbackContext: OriginalQuoteContext?
  private var playbackObservation: AnyCancellable?
  private var playbackKey: String?
  func overridesFollow(for request: TranscriptJumpRequest, target: String) -> Bool {
    guard let context = playbackContext else { return false }
    return context.playback.overridesFollow(for: request, target: target, context: context)
  }

  private var documentPending = false

  func setDocumentPending(_ pending: Bool) {
    documentPending = pending
    if pending { invalidatePlaybackPermissions() }
    else { scheduleViewportRefresh() }
  }

  private var permissions: OriginalQuoteLinePermissions?
  private var permissionTask: Task<Void, Never>?
  private var playButtons: [Int: NSButton] = [:]

  private func invalidatePlaybackPermissions() {
    permissionTask?.cancel()
    permissionTask = nil
    permissions = nil
    for button in playButtons.values { button.removeFromSuperview() }
    playButtons.removeAll(keepingCapacity: true)
  }

  private func preparePlaybackPermissions() {
    guard !documentPending, permissions == nil, permissionTask == nil, let rows = documentSnapshot?.unfilteredRows,
      let context = playbackContext, context.hasAudio else { return }
    let duration = context.recordedDuration
    let policy = ExclusionPolicy(excludedRanges: styleSnapshot.excludedRanges,
      excludedSpeakers: Array(styleSnapshot.excludedSpeakers))
    if policy == .none {
      permissions = OriginalQuoteLinePermissions(rows: rows, duration: duration, exclusions: policy)
      return
    }
    let build = Task.detached(priority: .userInitiated) {
      OriginalQuoteLinePermissions(rows: rows, duration: duration, exclusions: policy)
    }
    permissionTask = Task { [weak self] in
      let result = await withTaskCancellationHandler { await build.value } onCancel: { build.cancel() }
      guard let self, !Task.isCancelled else { return }
      self.permissions = result
      self.permissionTask = nil
      self.scheduleViewportRefresh()
    }
  }

  private func canPlay(at seconds: TimeInterval) -> Bool {
    if let duration = playbackContext?.playback.duration, duration > 0, seconds >= duration { return false }
    return permissions?.canListenToLine(at: seconds) == true
  }

  private let batchPlaybackMarker: NSImageView = {
    let marker = NSImageView()
    marker.image = NSImage(systemSymbolName: "waveform", accessibilityDescription: nil)
    marker.contentTintColor = NSColor(Tokens.V1.Color.accent)
    marker.identifier = NSUserInterfaceItemIdentifier("playback.batch.current")
    marker.setAccessibilityElement(false)
    return marker
  }()

  func bindPlayback(_ context: OriginalQuoteContext?) {
    let previous = playbackContext
    playbackContext = context
    guard previous?.playback !== context?.playback || previous?.paths.directory != context?.paths.directory
      || previous?.hasAudio != context?.hasAudio || previous?.transcriptVersion != context?.transcriptVersion
      || previous?.recordedDuration != context?.recordedDuration else { return }
    invalidatePlaybackPermissions()
    playbackObservation = nil
    setPlaybackKey(nil)
    scheduleViewportRefresh()
    guard let player = context?.playback else { return }
    playbackObservation = player.$currentLineKey
      .combineLatest(player.$followsPlayback, player.$clipLineKey)
      .sink { [weak self] _, _, _ in
        // Published 在赋值前通知，下一轮读取最新行，忽略已经被快跳替换的位置。
        DispatchQueue.main.async { self?.syncPlayback() }
      }
  }

  var lastFollowRequest: ContinuousClock.Instant? { playbackContext?.playback.lastFollowRequest }
  var pendingJumpCheck: (Int, TranscriptJumpRequest)?

  func finishJumpCheck() {
    defer { pendingJumpCheck = nil }
    guard let (index, request) = pendingJumpCheck else { return }
    if let lastFollowRequest, lastFollowRequest > request.requestedAt { return }
    let needsWhole = request.isLibrarySearchHit || request.isReview
    guard !isBatchSelecting,
      request.isReview ? styleSnapshot.reviewedKey == request.lineKey : jumpLineIndex == index,
      needsWhole || !isFollowingPlayback,
      let range = speechRangeByLineIndex[index], let row = localRect(for: range.paragraphRange),
      needsWhole ? !visibleRect.contains(row) : !visibleRect.intersects(row) else { return }
    // TextKit 初次估算的文档高度可能偏小，首次滚动后才能量到远处段落。
    scrollToCenter(range, animated: false)
  }

  private var isFollowingPlayback: Bool {
    guard let player = playbackContext?.playback else { return false }
    return player.followsPlayback && player.state != .idle
  }

  func stopFollowingPlayback() {
    scrollGeneration &+= 1
    pendingJumpCheck = nil
    guard isFollowingPlayback else { return }
    playbackContext?.playback.followsPlayback = false
  }

  override func scrollWheel(with event: NSEvent) {
    stopFollowingPlayback()
    header?.readerTookOver()
    super.scrollWheel(with: event)
  }

  private func setPlaybackKey(_ key: String?) {
    guard playbackKey != key else { return }
    let previous = playbackKey
    playbackKey = key
    restyle([previous, key].compactMap { speechRange(matching: $0) })
  }

  func syncPlayback() {
    let player = playbackContext?.playback
    setPlaybackKey(player?.currentLineKey ?? player?.clipLineKey)
    if !isBatchSelecting, player?.followsPlayback == true,
      let range = speechRange(matching: playbackKey) {
      if jumpLineIndex != range.line.index { setJumpLine(nil) }
      scrollToCenter(range, animated: false)
    }
    scheduleViewportRefresh()
  }

  // 复用可见行按钮，保持 TextKit 字符串、选区与时间码命中范围不变。
  private func refreshPlayButtons() {
    preparePlaybackPermissions()
    var remaining = playButtons
    var showMarker = false
    let drop = textDrop.firstLine
    if playbackContext?.hasAudio == true {
      for decoration in visibleDecorations {
        let range = decoration.rendered
        let current = playbackKey == range.line.overrideKey
        guard !isBatchSelecting || current,
          let timestamp = decoration.timestampRect, let seconds = range.seconds, canPlay(at: seconds),
          !isExcluded(range) else { continue }
        let size = Tokens.V1.Size.controlSm
        // 页边距 32 = 播放键 28 + 间隔 4。保留整个原生命中区。
        let frame = NSRect(x: timestamp.minX - Tokens.V1.Space.s2xs - size,
          y: timestamp.midY + drop - size / 2, width: size, height: size)
        guard frame.intersects(visibleRect) else { continue }
        if isBatchSelecting {
          showMarker = true
          batchPlaybackMarker.frame = frame
          if batchPlaybackMarker.superview == nil { addSubview(batchPlaybackMarker) }
          continue
        }
        let button: NSButton
        if let existing = remaining.removeValue(forKey: range.line.index) {
          button = existing
        } else {
          button = NSButton(title: "", target: self, action: #selector(playLine(_:)))
          button.isBordered = false
          button.imagePosition = .imageOnly
          addSubview(button)
          playButtons[range.line.index] = button
        }
        button.tag = range.line.index
        button.identifier = NSUserInterfaceItemIdentifier("playback.line.\(range.line.index)")
        button.frame = frame
        button.contentTintColor = NSColor(current ? Tokens.V1.Color.accent : Tokens.V1.Color.quietInk)
        button.image = NSImage(systemSymbolName: current ? "waveform" : "play", accessibilityDescription: nil)
        button.setAccessibilityLabel("从 \(range.line.timestamp) 播放")
        button.toolTip = "从这句播放"
      }
    }
    if !showMarker { batchPlaybackMarker.removeFromSuperview() }
    for (index, button) in remaining {
      button.removeFromSuperview()
      playButtons[index] = nil
    }
  }

  @objc private func playLine(_ sender: NSButton) {
    guard !isBatchSelecting, playButtons[sender.tag] === sender, let range = speechRangeByLineIndex[sender.tag] else { return }
    playbackContext?.listen(range.line, single: false)
  }

  private func updateRecognitionFlagLabels() {
    let viewport = visibleRect
    let positions = visibleDecorations.compactMap { decoration -> (index: Int, frame: NSRect)? in
      let range = decoration.rendered
      guard hasRecognitionFlag(range), let anchor = decoration.markAnchor else { return nil }
      let trailingX = isExcluded(range)
        ? exclusionBadgeFrame(after: anchor).maxX : anchor.maxX
      let size = recognitionFlagSize
      let frame = NSRect(
        x: trailingX + Tokens.V1.Space.xs, y: anchor.midY - size.height / 2,
        width: size.width, height: size.height)
      return viewport.contains(frame) ? (range.line.index, frame) : nil
    }

    // Reuse the visible labels as rows scroll by. They stay outside the text layout and storage.
    while recognitionFlagLabels.count > positions.count {
      recognitionFlagLabels.removeLast().removeFromSuperview()
    }
    while recognitionFlagLabels.count < positions.count {
      let label = makeRecognitionFlagLabel()
      addSubview(label)
      recognitionFlagLabels.append(label)
    }
    for (label, position) in zip(recognitionFlagLabels, positions) {
      let identifier = NSUserInterfaceItemIdentifier(
        "transcript.document.recognition-flag.\(position.index)")
      if label.identifier != identifier { label.identifier = identifier }
      if label.frame != position.frame { label.frame = position.frame }
    }
  }

  private func makeRecognitionFlagLabel() -> TranscriptRecognitionFlagLabel {
    let label = TranscriptRecognitionFlagLabel(labelWithString: "疑似误识别")
    label.font = NSFont.systemFont(ofSize: Tokens.V1.Text.meta.size, weight: .regular)
    label.textColor = NSColor(Tokens.V1.Color.ink3)
    return label
  }

  private func reportViewportAnchor() {
    onViewportLine?(visibleDecorations.first?.rendered.line)
    guard let onViewportAnchor else { return }
    let anchor = visibleDecorations.first?.rendered.seconds
    // 视口刷新很频繁;只有最上面那一句真的换了才回传,免得每帧都推一次状态。
    guard lastReportedAnchor != .some(anchor) else { return }
    lastReportedAnchor = .some(anchor)
    onViewportAnchor(anchor)
  }

  private func refreshAccessibilityChrome() {
    guard let first = visibleDecorations.first,
      let speakerRect = first.speakerRect,
      let timestampRect = first.timestampRect
    else {
      exposesAccessibilityChrome = false
      speakerAccessibilityElement.onPress = nil
      timestampAccessibilityElement.onPress = nil
      return
    }
    exposesAccessibilityChrome = true
    if isBatchSelecting {
      setBatchCandidate(
        batchCandidateIndex.flatMap { speechRangeByLineIndex[$0] } ?? first.rendered)
      return
    }
    let range = first.rendered
    let stateHelp = accessibilityStateHelp(for: range)

    speakerAccessibilityElement.setAccessibilityFrameInParentSpace(speakerRect)
    speakerAccessibilityElement.setAccessibilityLabel(
      documentSnapshot?.isSpeakerFiltered == true
        ? "取消只看「\(range.firstName)」"
        : "只看「\(range.firstName)」的发言"
    )
    speakerAccessibilityElement.setAccessibilityValue(range.firstName)
    let speakerHelp =
      documentSnapshot?.isSpeakerFiltered == true
      ? "按下以查看全部发言"
      : "按下以只看这位说话人"
    speakerAccessibilityElement.setAccessibilityHelp(
      [speakerHelp, stateHelp].compactMap { $0 }.joined(separator: "；")
    )
    speakerAccessibilityElement.onPress = { [weak self] in
      self?.actions.onSelectSpeaker(range.firstName)
    }

    timestampAccessibilityElement.setAccessibilityFrameInParentSpace(timestampRect)
    timestampAccessibilityElement.setAccessibilityLabel("时间戳")
    timestampAccessibilityElement.setAccessibilityValue(range.line.timestamp)
    timestampAccessibilityElement.setAccessibilityRole(selectionEnabled ? .button : .staticText)
    timestampAccessibilityElement.setAccessibilityHelp(
      [selectionEnabled ? "按下以设置选段锚点" : nil, stateHelp]
        .compactMap { $0 }
        .joined(separator: "；")
    )
    if selectionEnabled {
      timestampAccessibilityElement.onPress = { [weak self] in
        self?.actions.onSelectTimestamp(range.line.index, false)
      }
    } else {
      timestampAccessibilityElement.onPress = nil
    }
  }

  private func accessibilityStateHelp(for range: RenderedSpeechRange) -> String? {
    var states: [String] = []
    if isExcluded(range) { states.append("不进纪要") }
    if let speaker = styleSnapshot.highlightedSpeaker, range.line.isSpoken(by: speaker) { states.append("正在高亮通读") }
    if styleSnapshot.selectedLineIndexes.contains(range.line.index) { states.append("已选中，将不进纪要") }
    if let playbackKey, playbackKey == range.line.overrideKey {
      states.append("当前回听位置")
    }
    if (isBatchSelecting ? batchCandidateIndex : jumpLineIndex) == range.line.index { states.append("当前跳转位置") }
    if isReviewed(range) { states.append("正在核对") }
    return states.isEmpty ? nil : states.joined(separator: "，")
  }

  private func refreshMarkers() {
    for markerView in markerViews {
      markerView.removeFromSuperview()
    }
    markerViews.removeAll(keepingCapacity: true)
    guard !speechRanges.isEmpty else { return }
    addMarker("transcript.document.chrome.timestamp")
    for _ in 0..<max(0, seamRanges.count - captureGapSeamCount) {
      addMarker("transcript.document.sleep-seam")
    }
    for _ in 0..<captureGapSeamCount {
      addMarker("transcript.document.capture-gap-seam")
    }
    if !excludedLineIndexes.isEmpty {
      addMarker("transcript.document.excluded")
    }
    if let highlightedSpeaker = styleSnapshot.highlightedSpeaker,
      speechRanges.contains(where: { $0.line.isSpoken(by: highlightedSpeaker) })
    {
      addMarker("transcript.document.highlighted")
    }
    let selectedCount = speechRanges.reduce(into: 0) { count, range in
      if styleSnapshot.selectedLineIndexes.contains(range.line.index) { count += 1 }
    }
    // 常规选段保持精确 occurrence；极端压力选段用一个摘要 marker，绝不造 5 万个 NSView。
    let markerCount = selectedCount <= 128 ? selectedCount : selectedCount > 0 ? 1 : 0
    for _ in 0..<markerCount {
      addMarker("transcript.document.selected")
    }
  }

  private func addMarker(_ identifier: String) {
    let marker = NSView(
      frame: NSRect(
        x: textContainerInset.width,
        y: textContainerOrigin.y,
        width: 1,
        height: 1
      )
    )
    marker.identifier = NSUserInterfaceItemIdentifier(identifier)
    marker.setAccessibilityElement(false)
    markerViews.append(marker)
    addSubview(marker)
  }
}
