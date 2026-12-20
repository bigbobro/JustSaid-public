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
  public var toggleLabel: String { isExpanded ? "收起实时转写" : "展开实时转写" }

  public mutating func toggle() {
    if isExpanded {
      close()
    } else {
      mode = lastVisibleMode
      returnToLatest()
    }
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

/// 转写与小结分别占据阅读列的实际高度。固定只改变比例，保持同一份滚动意图。
public struct LiveTranscriptPresentation<Header: View, Organizer: View, Sidebar: View>: View {
  @Binding var presentation: LiveTranscriptPresentationState
  var transcriptSegments: [TranscriptSegment]
  var transcriptSpeakerLabels: [LiveTranscriptRowID: LiveSpeakerLabel]
  var transcriptExcludedRanges: [ExcludedRange]
  var transcriptSleepPauses: [SleepPause]
  var onMarkChatFrom: ((TimeInterval) -> Void)?
  var onRemoveExclusion: ((UUID) -> Void)?
  let organizerHeader: Header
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
    @ViewBuilder organizerHeader: () -> Header,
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
    self.organizerHeader = organizerHeader()
    self.organizer = organizer()
    self.sidebar = sidebar()
  }

  public var body: some View {
    GeometryReader { bounds in
      let width = min(
        Tokens.V1.Size.liveSideMax,
        max(Tokens.V1.Size.liveSideMin, bounds.size.width * Tokens.V1.Size.liveSideFraction))
      HStack(alignment: .top, spacing: 0) {
        VStack(spacing: 0) {
          organizerHeader
          organizer
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .runtimeAccessibilityIdentifier("dashboard.organizer")
          Rectangle().fill(Tokens.V1.Color.rule).frame(height: Tokens.V1.Size.controlRuleWidth)
          if presentation.isExpanded {
            let pinned = presentation.mode == .pinned
            transcript
              .frame(maxWidth: Tokens.V1.Size.liveMeasure + Tokens.V1.Space.xl)
              .frame(height: pinned
                ? bounds.size.height * Tokens.V1.Size.livePinnedFraction
                : min(Tokens.V1.Size.liveTranscriptMaxHeight,
                      bounds.size.height * Tokens.V1.Size.liveTranscriptFraction))
              .runtimeAccessibilityIdentifier(
                pinned ? "cockpit.transcript-pinned" : "cockpit.transcript-drawer")
          } else {
            TranscriptStripView(
              segments: transcriptSegments, speakerLabels: transcriptSpeakerLabels,
              presentation: $presentation)
              .frame(maxWidth: Tokens.V1.Size.liveMeasure + Tokens.V1.Space.xl)
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Tokens.V1.Color.paper)
        if Sidebar.self != EmptyView.self {
          sidebar
            .frame(width: width)
            .frame(maxHeight: .infinity, alignment: .topLeading)
            .background(Tokens.V1.Color.panel)
            .clipShape(RoundedRectangle(cornerRadius: Tokens.V1.Radius.panel, style: .continuous))
            .overlay {
              RoundedRectangle(cornerRadius: Tokens.V1.Radius.panel, style: .continuous)
                .strokeBorder(Tokens.V1.Color.rule, lineWidth: Tokens.V1.Size.controlRuleWidth)
                .allowsHitTesting(false)
            }
            .padding([.trailing, .bottom], Tokens.V1.Space.sm)
        }
      }
    }
    .runtimeAccessibilityIdentifier("dashboard.two-column")
  }

  private var transcript: some View {
    TranscriptPaneView(
      segments: transcriptSegments, speakerLabels: transcriptSpeakerLabels,
      presentation: $presentation,
      excludedRanges: transcriptExcludedRanges,
      sleepPauses: transcriptSleepPauses,
      onMarkChatFrom: onMarkChatFrom, onRemoveExclusion: onRemoveExclusion
    )
  }
}

/// 实际控制轨按钮也用于无服务呈现验证，避免另造一套测试动作。
public struct LiveTranscriptRailButton: View {
  @Binding var presentation: LiveTranscriptPresentationState

  public init(presentation: Binding<LiveTranscriptPresentationState>) {
    _presentation = presentation
  }

  public var body: some View {
    RailButton(
      systemImage: "text.quote", label: "转写", isOn: presentation.isExpanded,
      statusDotIdentifier: nil
    ) { presentation.toggle() }
    .help(presentation.toggleLabel)
    .accessibilityLabel(presentation.toggleLabel)
    .runtimeAccessibilityIdentifier("cockpit.rail.transcript")
  }
}
