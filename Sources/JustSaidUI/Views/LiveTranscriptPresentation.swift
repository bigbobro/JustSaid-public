import JustSaidCore
import SwiftUI

/// 只属于当前工作台的呈现意图；正文、轨道和溯源入口共用这一份状态。
public struct LiveTranscriptPresentationState: Equatable {
  public enum Mode: Equatable { case closed, quick, pinned }

  public private(set) var mode: Mode
  public private(set) var lastVisibleMode: Mode = .quick
  public private(set) var isFollowing = true
  public private(set) var pendingJump: TranscriptJumpRequest?
  public private(set) var latestRequest = UUID()
  public private(set) var readingAnchor: LiveTranscriptRowID?
  public private(set) var highlightedRow: LiveTranscriptRowID?

  public init(isExpanded: Bool = false) { mode = isExpanded ? .quick : .closed }
  public var isExpanded: Bool { mode != .closed }
  static let openLabel = "展开实时转写"
  public var toggleLabel: String { isExpanded ? "收起实时转写" : Self.openLabel }

  public mutating func toggle() {
    if isExpanded { close() } else { open() }
  }

  /// 已经开着就不动，读到哪也留着。
  public mutating func open() {
    guard !isExpanded else { return }
    mode = lastVisibleMode
    returnToLatest()
  }

  public mutating func close() {
    if isExpanded { lastVisibleMode = mode }
    mode = .closed
    invalidateReading()
  }

  public mutating func togglePin() {
    mode = mode == .pinned ? .quick : .pinned
    lastVisibleMode = mode
  }

  public mutating func show(at seconds: TimeInterval) {
    if !isExpanded { mode = lastVisibleMode }
    isFollowing = false
    pendingJump = TranscriptJumpRequest(seconds: seconds)
    readingAnchor = nil
    highlightedRow = nil
  }

  public mutating func returnToLatest() {
    invalidateReading()
    latestRequest = UUID()
  }

  public mutating func userScrollBegan() {
    isFollowing = false
    pendingJump = nil
    highlightedRow = nil
  }

  public mutating func userScrollEnded(anchor: LiveTranscriptRowID?, atBottom: Bool) {
    isFollowing = atBottom
    readingAnchor = atBottom ? nil : anchor
  }

  public mutating func rememberReadingAnchor(_ anchor: LiveTranscriptRowID?) {
    if !isFollowing, pendingJump == nil, let anchor { readingAnchor = anchor }
  }

  public mutating func consumeJump(_ request: TranscriptJumpRequest, row: LiveTranscriptRowID) {
    guard pendingJump?.id == request.id else { return }
    pendingJump = nil
    isFollowing = false
    readingAnchor = row
    highlightedRow = row
  }

  public mutating func resetForMeeting() {
    invalidateReading()
    latestRequest = UUID()
  }

  private mutating func invalidateReading() {
    isFollowing = true
    pendingJump = nil
    readingAnchor = nil
    highlightedRow = nil
  }
}

/// 会中主列这一刻的排法。只在 `LiveTranscriptPresentation` 按尺寸算一次，里面的视图从环境读。
struct LiveColumns: Equatable {
  /// 够宽，转写打开时在右边单独一列；否则排在整理区下面。
  var splits = false
  /// 左右分的宽度，但转写收起了，整理区占满：文字仍封顶，表格和图可以更宽。
  var organizerIsAlone = false
  /// 分段小结没被用户动过时，是展开还是只列标题。转写排在下面、又开着时地方小，只列标题。
  var opensTopics = false
  /// 窗口本身很矮，整场进展收成一行。只看窗口高度，不看内容多少。
  var isShort = false

  /// 视觉密度跟随顶栏；「整场进展」的折叠规则仍只看窗口高度。
  var isCompact = false
  var summaryInset: CGFloat { isCompact ? Tokens.V1.Space.lg : Tokens.V1.Space.xl }
  var currentInset: CGFloat { isCompact ? Tokens.V1.Space.md : Tokens.V1.Space.lg }
  var recordInset: CGFloat { splits ? Tokens.V1.Space.xs : Tokens.V1.Space.s2xs }

  static let shortHeight: CGFloat = 640
}

private struct LiveColumnsKey: EnvironmentKey {
  static let defaultValue = LiveColumns()
}

extension EnvironmentValues {
  var liveColumns: LiveColumns {
    get { self[LiveColumnsKey.self] }
    set { self[LiveColumnsKey.self] = newValue }
  }
}

/// 会中的主列和记录栏。主列够宽时小结和转写左右分，否则上下排；两种排法是同一棵视图，
/// 换排法不重建，回看、打开的图和阅读位置都留着。固定只改变转写的高度，保持同一份滚动意图。
public struct LiveTranscriptPresentation<Organizer: View, Sidebar: View>: View {
  @Environment(\.workspaceTopHeight) private var topHeight
  @Binding var presentation: LiveTranscriptPresentationState
  var transcriptSegments: [TranscriptSegment]
  var transcriptSpeakerLabels: [LiveTranscriptRowID: LiveSpeakerLabel]
  var transcriptExcludedRanges: [ExcludedRange]
  var transcriptSleepPauses: [SleepPause]
  var onMarkChatFrom: ((TimeInterval) -> Void)?
  var onRemoveExclusion: ((UUID) -> Void)?
  var onSplitsChange: ((Bool) -> Void)?
  var transcriptActions: AnyView?
  /// 贴在整理列右下，转写和记录栏都不压。
  var receipt: AnyView?
  let organizer: Organizer
  let sidebar: Sidebar

  public init(
    presentation: Binding<LiveTranscriptPresentationState>,
    transcriptSegments: [TranscriptSegment],
    transcriptSpeakerLabels: [LiveTranscriptRowID: LiveSpeakerLabel] = [:],
    transcriptExcludedRanges: [ExcludedRange] = [],
    transcriptSleepPauses: [SleepPause] = [],
    onMarkChatFrom: ((TimeInterval) -> Void)? = nil,
    onRemoveExclusion: ((UUID) -> Void)? = nil,
    onSplitsChange: ((Bool) -> Void)? = nil,
    transcriptActions: AnyView? = nil,
    receipt: AnyView? = nil,
    @ViewBuilder organizer: () -> Organizer,
    @ViewBuilder sidebar: () -> Sidebar
  ) {
    _presentation = presentation
    self.transcriptSegments = transcriptSegments
    self.transcriptSpeakerLabels = transcriptSpeakerLabels
    self.transcriptExcludedRanges = transcriptExcludedRanges
    self.transcriptSleepPauses = transcriptSleepPauses
    self.onMarkChatFrom = onMarkChatFrom
    self.onRemoveExclusion = onRemoveExclusion
    self.onSplitsChange = onSplitsChange
    self.transcriptActions = transcriptActions
    self.receipt = receipt
    self.organizer = organizer()
    self.sidebar = sidebar()
  }

  public var body: some View {
    GeometryReader { bounds in
      let side = Sidebar.self == EmptyView.self ? 0 : min(
        Tokens.V1.Size.liveSideMax,
        max(Tokens.V1.Size.liveSideMin, bounds.size.width * Tokens.V1.Size.liveSideFraction))
      let main = bounds.size.width - side
      let expanded = presentation.isExpanded
      let columns = LiveColumns(
        splits: main >= Tokens.V1.Size.liveSplitMin,
        organizerIsAlone: main >= Tokens.V1.Size.liveSplitMin && !expanded,
        opensTopics: main >= Tokens.V1.Size.liveSplitMin || !expanded,
        isShort: bounds.size.height < LiveColumns.shortHeight,
        isCompact: topHeight == Tokens.V1.Size.barHeight)
      // 左右分时整理列是正文宽加两侧边距，其余给转写；别的时候整理区占满。
      let beside = columns.splits && expanded
      let organizerWidth: CGFloat? = beside
        ? min(
          Tokens.V1.Size.readingMeasure + columns.summaryInset * 2,
          main - Tokens.V1.Size.liveTranscriptMinWidth)
        : nil
      // 收起后两种宽度一样：底部一条「实时转写」和最新一句。
      let arrangement = beside
        ? AnyLayout(HStackLayout(alignment: .top, spacing: 0))
        : AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
      HStack(alignment: .top, spacing: 0) {
        arrangement {
          organizer
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .runtimeAccessibilityIdentifier("dashboard.organizer")
            .receiptCorner { receipt }
            .frame(width: organizerWidth)
          Rectangle().fill(Tokens.V1.Color.rule)
            .frame(
              width: beside ? Tokens.V1.Size.controlRuleWidth : nil,
              height: beside ? nil : Tokens.V1.Size.controlRuleWidth)
          if expanded {
            let pinned = presentation.mode == .pinned
            transcript
              .frame(height: columns.splits ? nil : pinned
                ? bounds.size.height * Tokens.V1.Size.livePinnedFraction
                : min(Tokens.V1.Size.liveTranscriptMaxHeight,
                      bounds.size.height * Tokens.V1.Size.liveTranscriptFraction))
              .runtimeAccessibilityIdentifier(
                pinned ? "cockpit.transcript-pinned" : "cockpit.transcript-drawer")
          } else {
            TranscriptStripView(
              segments: transcriptSegments, speakerLabels: transcriptSpeakerLabels,
              presentation: $presentation, actions: transcriptActions)
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .surfaceBackground(Tokens.V1.Color.paper)
        if Sidebar.self != EmptyView.self {
          sidebar
            .frame(width: side)
            .frame(maxHeight: .infinity, alignment: .topLeading)
            .background(Tokens.V1.Color.warmPaper)
            .overlay(alignment: .leading) {
              Rectangle().fill(Tokens.V1.Color.rule)
                .frame(width: Tokens.V1.Size.controlRuleWidth)
                .allowsHitTesting(false)
            }
        }
      }
      .environment(\.liveColumns, columns)
      .onChange(of: columns.splits, initial: true) { _, splits in onSplitsChange?(splits) }
    }
    .runtimeAccessibilityIdentifier("dashboard.two-column")
  }

  private var transcript: some View {
    TranscriptPaneView(
      segments: transcriptSegments, speakerLabels: transcriptSpeakerLabels,
      presentation: $presentation,
      excludedRanges: transcriptExcludedRanges,
      sleepPauses: transcriptSleepPauses,
      onMarkChatFrom: onMarkChatFrom, onRemoveExclusion: onRemoveExclusion,
      actions: transcriptActions
    )
  }
}

/// 实际控制轨按钮也用于无服务呈现验证，避免另造一套测试动作。
public struct LiveTranscriptRailButton: View {
  @Binding var presentation: LiveTranscriptPresentationState
  /// 人在会中页。不在时转写看不见，点它是要回去看，不能把它收起。
  let isOnMeetingPage: Bool

  public init(presentation: Binding<LiveTranscriptPresentationState>, isOnMeetingPage: Bool = true) {
    _presentation = presentation
    self.isOnMeetingPage = isOnMeetingPage
  }

  private var label: String {
    isOnMeetingPage ? presentation.toggleLabel : LiveTranscriptPresentationState.openLabel
  }

  public var body: some View {
    RailButton(
      // 不画选中底，免得和「当前页」混淆；开着没有由读屏名说。
      systemImage: "text.quote", label: "转写", isOn: false,
      statusDotIdentifier: nil
    ) {
      if isOnMeetingPage { presentation.toggle() } else { presentation.open() }
    }
    .help(label)
    .accessibilityLabel(label)
    .runtimeAccessibilityIdentifier("cockpit.rail.transcript")
  }
}
