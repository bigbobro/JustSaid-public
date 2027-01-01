import JustSaidCore
import SwiftUI

/// 同场投影只取一份。右侧在切换转写、章节与回看时保持原有身份。
struct SummaryPaneView<Feed: SummaryFeed>: View {
  @ObservedObject var feed: Feed
  @Environment(\.workspaceTopHeight) private var topHeight
  @ObservedObject var notesController: NotesController
  @Binding var scrollRequest: UUID?
  // 草稿留在同一扇窗口。切页和散会都不自动提交，下一场只能由用户明确提交。
  @State private var pendingNote = ""

  private var noteDraft: Binding<String> {
    let owner = notesController.owner
    return Binding(
      get: { owner == notesController.owner ? pendingNote : "" },
      set: { text in
        // 已经卸载的旧输入框可能延迟回写，不能替新的一场改草稿。
        guard let owner, owner == notesController.owner, notesController.canAcceptNotes else { return }
        pendingNote = text
      }
    )
  }

  let onSaveSourceAsNote: (SummarySourceReference) -> Void
  let onJumpToTranscript: (TimeInterval) -> Void
  /// 排除入口透传(08-14):整理区 bullet/话题块右键;nil = 不出菜单。
  var onExcludeBullet: ((UUID) -> Void)? = nil
  var onExcludeTopic: ((SummaryTopic) -> Void)? = nil
  /// G4(08-15):会话是否活跃(启动中/录制/停止)。false(idle/completed/failed)时
  /// 整理区空态换「未在录制」语义;true 时保留录制态「正在听…」空态原样。
  /// 默认 true = 既有调用点(验证夹具)行为不变。
  /// 08-19:空态不再自带「开始记录」按钮——驾驶舱唯一入口在顶栏。
  var isSessionLive = true
  /// 整场暂停中(主动或合盖,manual-pause 票 06):空态不写「正在听…」、不画扫光,也不换成「未在录制」。
  var isPaused = false
  /// 由工作台独家持有；正文、轨道、标题共用同一呈现意图。
  @Binding var transcriptPresentation: LiveTranscriptPresentationState
  /// 抽屉正文数据与交互全部透传给 `TranscriptPaneView`,本视图不复制一份呈现逻辑。
  var transcriptSegments: [TranscriptSegment] = []
  /// 系统声行的说话人标注，没有的行显示「对方」。
  var transcriptSpeakerLabels: [LiveTranscriptRowID: LiveSpeakerLabel] = [:]
  var transcriptExcludedRanges: [ExcludedRange] = []
  /// 本场睡眠暂停;闭合的那几条在实时转写的接缝处画分隔行。
  var transcriptSleepPauses: [SleepPause] = []
  var onMarkChatFrom: ((TimeInterval) -> Void)? = nil
  var onRemoveExclusion: ((UUID) -> Void)? = nil
  /// 会中问答(10-09 实验性):nil 或开关关着时右栏与原来一样。
  var meetingQA: MeetingQAHost? = nil
  /// 放在实时转写标题行右端的动作（闲聊），由工作台给；转写收起后跟着到底部那一条上。
  var transcriptActions: AnyView? = nil
  /// 右键排除以后的回执，由工作台给。
  var receipt: AnyView? = nil
  /// 转写是不是单独一列。只有排布层知道，工作台要用就从这里收。
  var onSplitsChange: ((Bool) -> Void)? = nil
  @AppStorage(MeetingQASettings.defaultsKey) private var meetingQAEnabled = MeetingQASettings.enabledByDefault

  var body: some View {
    LiveTranscriptPresentation(
      presentation: $transcriptPresentation,
      transcriptSegments: transcriptSegments,
      transcriptSpeakerLabels: transcriptSpeakerLabels,
      transcriptExcludedRanges: transcriptExcludedRanges,
      transcriptSleepPauses: transcriptSleepPauses,
      onMarkChatFrom: onMarkChatFrom,
      onRemoveExclusion: onRemoveExclusion,
      onSplitsChange: onSplitsChange,
      transcriptActions: transcriptActions,
      receipt: AnyView(
        NoteDeletionReceipt(
          deletion: notesController.deletion, enabled: notesController.availability == .accepting,
          fallback: receipt)),
      organizer: { organizer },
      sidebar: { sidebar }
    )
    // 整理区、替你记、补充记录一场会一种计时写法(ui-polish A-05):整场话题到了一小时都写 h:mm:ss。
    .environment(
      \.meetingClockUsesHours,
      (transcriptSegments.last?.t1 ?? 0) >= 3_600
        || TopicTimeRangeDisplay.usesHours(feed.topics.map(\.timeRangeLabel)))

  }

  /// 会中问答开着时右栏顶部多一行「记录 / 问答」页签;关着时原样。
  @ViewBuilder
  private var sidebar: some View {
    if meetingQAEnabled, isSessionLive, let host = meetingQA {
      MeetingQASidebar(
        host: host,
        segments: transcriptSegments,
        topics: feed.topics,
        excludedRanges: transcriptExcludedRanges,
        actionItemCount: feed.actionItems.count,
        onJumpToTranscript: onJumpToTranscript
      ) { recordsSidebar }
    } else {
      recordsSidebar
    }
  }

  private var recordsSidebar: some View {
    let compact = topHeight == Tokens.V1.Size.barHeight
    return RecordsLayout(gap: compact ? Tokens.V1.Space.sm : Tokens.V1.Space.md) {
      NotesPaneView(
        controller: notesController, draft: noteDraft,
        exclusions: ExclusionPolicy(excludedRanges: transcriptExcludedRanges),
        onJumpToTranscript: onJumpToTranscript
      )
      .runtimeAccessibilityIdentifier("dashboard.notes")
      ActionItemsPaneView(items: feed.actionItems, onJumpToTranscript: onJumpToTranscript)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .runtimeAccessibilityIdentifier("dashboard.actions")
    }
    .padding(.horizontal, Tokens.V1.Space.md)
    .padding(.top, compact ? Tokens.V1.Space.xs : Tokens.V1.Space.sm)
    .padding(.bottom, compact ? Tokens.V1.Space.xs : Tokens.V1.Space.sm)
  }

  private var organizer: some View {
    HistoryPaneView(
      topics: feed.topics,
      engineStatus: feed.engineStatus,
      current: feed.now,
      moments: feed.liveMoments,
      organizedThrough: feed.organizedThrough,
      isSessionLive: isSessionLive, isPaused: isPaused,
      isShown: meetingQA?.isShown ?? true, meetingID: meetingQA?.meetingID,
      scrollRequest: $scrollRequest,
      onSaveSourceAsNote: onSaveSourceAsNote,
      onJumpToTranscript: onJumpToTranscript,
      onExcludeBullet: onExcludeBullet,
      onExcludeTopic: onExcludeTopic
    )
    .environment(\.notesEntryAvailability, notesController.availability)
    .environment(\.notesEntryOwner, notesController.owner)
    .environment(\.diagramHistory, diagramHistory)
  }

  private var diagramHistory: DiagramHistorySource? {
    // 主窗始终提供这份录音会话读口。问答是否启用只影响侧栏。
    guard isSessionLive, !isPaused, let read = meetingQA?.focusSource else { return nil }
    return DiagramHistorySource(excludedRanges: transcriptExcludedRanges) {
      [weak feed, weak notesController] graph in
      guard let live = read(), notesController?.owner == .meeting(live.meetingID),
        let topics = feed?.topics else { return nil }
      // makeView 不持有话题。按完整节点与边（含 UUID）找唯一归属，不能按标题跨话题猜。
      let owners = topics.filter { $0.visualizations.contains(graph) }
      guard owners.count == 1 else { return nil }
      return (owners[0].id, live)
    }
  }
}

/// 补充记录按内容长高，最多占一半；替你记接在后面，占其余。两块各自滚动。
private struct RecordsLayout: Layout {
  let gap: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    proposal.replacingUnspecifiedDimensions()
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    guard subviews.count == 2 else { return }
    let content = subviews[0].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil)).height
    let notes = min(content, max(0, (bounds.height - gap) / 2))
    subviews[0].place(
      at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: notes))
    subviews[1].place(
      at: CGPoint(x: bounds.minX, y: bounds.minY + notes + gap),
      proposal: ProposedViewSize(width: bounds.width, height: max(0, bounds.height - notes - gap)))
  }
}

/// 会中总结的降级细带。**显隐判断收在视图内部**：调用点无条件实例化，健康态整条结构不存在。
///
/// 三件事必须都说清楚（08-10 用户被界面误导约 30 分钟的直接对症）：
/// **是哪一路**挂了（快慢两条 lane 独立，健康的一路不许被连坐）、**为什么**挂（渠道配置
/// 还是网络，用户据此决定是去改设置还是等一等）、**现在是不是在重试**。
/// 那颗「重试」只在按下去真的会发生事情时才画——散会后两条 lane 都已取消，
/// 它此前仍挂在横幅上，按下去可证明毫无作用。
struct SummaryDegradedBanner: View {
  @Environment(\.toolbarNotice) private var toolbarNotice
  let status: SummaryEngineStatus
  let onRetry: () -> Void

  var body: some View {
    if case .unavailable(let degradation) = status {
      if let toolbarNotice {
        let areas = degradation.issues.map(\.source.displayName).joined(separator: "、")
        ToolbarNoticeLabel(
          style: ToolbarNoticeStyle(
            shortText: "\(areas)未更新", showsAction: false, reveal: toolbarNotice.reveal),
          level: .warn, systemImage: "exclamationmark.triangle.fill", text: degradation.bannerText
        ) { EmptyView() }
        .runtimeAccessibilityIdentifier("dashboard.summary-degraded")
      } else {
        VStack(spacing: Tokens.V1.Space.xs) {
          ForEach(Array(degradation.issues.enumerated()), id: \.offset) { _, issue in
            if let advice = issue.recoveryAdvice {
              LLMRecoveryNotice(
                advice: advice,
                recovering: issue.retryState.displayText ?? (degradation.canRetry ? advice.selfRetryMessage : nil),
                affectedArea: "\(issue.source.displayName)未更新",
                retry: degradation.canRetry ? onRetry : nil)
            }
          }
          if degradation.issues.contains(where: { $0.recoveryAdvice == nil }) {
            DegradedBanner(
              text: degradation.bannerText,
              retryAction: degradation.canRetry ? onRetry : nil,
              retryIdentifier: "dashboard.summary-degraded.retry",
              trailingNote: degradation.isRetryInFlight ? "重试中…" : nil
            )
          }
        }
        .background(
          ZStack {
            ForEach(Self.probeIdentifiers(for: degradation), id: \.self) { identifier in
              Color.clear.runtimeAccessibilityIdentifier(identifier)
            }
          }
        )
      }
    }
  }

  /// 结构探针:把"横幅到底在说什么"变成可断言的标识,而不是让验证去 grep 文案。
  static func probeIdentifiers(for degradation: SummaryDegradation) -> [String] {
    var identifiers = ["dashboard.summary-degraded"]
    for issue in degradation.issues {
      identifiers.append("dashboard.summary-degraded.\(issue.source.rawValue)")
      identifiers.append("dashboard.summary-degraded.cause.\(issue.cause.rawValue)")
    }
    if degradation.isRetryInFlight {
      identifiers.append("dashboard.summary-degraded.retrying")
    }
    if degradation.isPersistent {
      identifiers.append("dashboard.summary-degraded.escalated")
    }
    return identifiers
  }
}
