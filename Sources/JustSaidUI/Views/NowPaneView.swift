import JustSaidCore
import SwiftUI

/// 实时小结和历史共用外层滚动区。点名靠前，暂停时保留已经整理的内容。
struct NowPaneView: View {
  @Environment(\.liveReferenceNames) private var names
  @Environment(\.textScale) private var textScale
  @Environment(\.meetingClockUsesHours) private var usesHours
  let state: SummaryNowState
  var isSessionLive = true
  var isPaused = false
  var onJumpToTranscript: (TimeInterval) -> Void = { _ in }
  var isReviewing = false
  var onToggleReview: (() -> Void)? = nil
  var onReturnFromChart: (() -> Void)? = nil
  var currentSource: TimeInterval? = nil
  /// 当前话题从哪一刻开始；取不到就不写。
  var since: TimeInterval? = nil
  var initialStatus: SummaryEngineStatus? = nil

  @State private var reviewStart: CGSize?

  private func display(_ value: String) -> String {
    MeetingTranscriptSnapshot.renderSpeakerReferences(value, names: names)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: Tokens.V1.Space.sm) {
          summaryLabel
          freshness
          readingActions
          Spacer(minLength: 0)
        }
        VStack(alignment: .leading, spacing: Tokens.V1.Space.s3xs) {
          HStack(spacing: Tokens.V1.Space.sm) { summaryLabel; readingActions; Spacer(minLength: 0) }
          freshness
        }
      }
      .frame(minHeight: Tokens.V1.Size.controlSm)
      if let context = state.context {
        Text(display(context.topicTitle))
          .readingText(Tokens.V1.Text.hero, size: textScale.size(Tokens.V1.Text.hero.size))
          .foregroundStyle(Tokens.V1.Color.ink)
          .fixedSize(horizontal: false, vertical: true)
          .padding(.top, Tokens.V1.Space.s2xs)
        let start = since.map { "\(MeetingClock.label(seconds: $0, usesHours: usesHours)) 起" }
        if isSessionLive, !isPaused, let speaker = context.speaker, !speaker.isEmpty {
          // 模型给的词有时自己带着「正在」，那就照它的说，不再套一层。
          let speaking = context.speakingAbout.map(display).map {
            $0.hasPrefix("正在") ? "\(display(speaker)) \($0)" : "\(display(speaker)) 正在就\($0)发言"
          } ?? "\(display(speaker)) 正在发言"
          contextLine([start, speaking].compactMap { $0 }.joined(separator: " · "))
            .runtimeAccessibilityIdentifier("cockpit.now.speaker")
        } else if let start {
          contextLine(start)
            .runtimeAccessibilityIdentifier("cockpit.now.since")
        }
      }
      if !state.hasCurrentContent {
        emptyState
      } else {
        let lines = state.lines.filter(\.isCallout) + state.lines.filter { !$0.isCallout }
        ForEach(lines) { line in
          NowLineRow(line: line, fontSize: textScale.size(Tokens.V1.Text.stageBody.size))
        }
      }
    }
    // 进入回看时记住正文占用的空间。多出一行先利用上下留白，继续增长才移动列表。
    .onGeometryChange(for: CGSize?.self) { [isReviewing] geometry in
      isReviewing ? geometry.size : nil
    } action: { size in
      guard let size, let reviewStart, size.width == reviewStart.width else {
        self.reviewStart = size
        return
      }
      // 长段收为一句时不留整段空白，最多为下一行预留空间。
      let oneLine = ceil(textScale.size(Tokens.V1.Text.stageBody.lineHeight)) + Tokens.V1.Space.xs
      if reviewStart.height > size.height + oneLine {
        self.reviewStart = CGSize(width: size.width, height: size.height + oneLine)
      }
    }
    .frame(minHeight: reviewStart?.height, alignment: .top)
    .frame(minHeight: reviewStart.map { $0.height + 2 * (Tokens.V1.Space.lg - Tokens.V1.Space.xs) })
    .padding(.vertical, reviewStart == nil ? Tokens.V1.Space.lg : Tokens.V1.Space.xs)
    .frame(maxWidth: .infinity, alignment: .topLeading)
    .accessibilityElement(children: .contain)
  }

  private func contextLine(_ text: String) -> some View {
    Text(text)
      .font(Tokens.V1.Text.meta.font.monospacedDigit())
      .foregroundStyle(Tokens.V1.Color.ink3)
      .fixedSize(horizontal: false, vertical: true)
  }

  private var showsFreshness: Bool { isSessionLive && !isPaused && state.hasCurrentContent }

  private var coverageLabel: String {
    state.coveredUntil.map { MeetingClock.label(seconds: $0, usesHours: usesHours) }
      ?? state.coveredUntilLabel
  }

  private var summaryLabel: some View {
    Text("实时小结")
      .font(Tokens.V1.Text.strong.font)
      .foregroundStyle(isPaused || !isSessionLive ? Tokens.V1.Color.ink3 : Tokens.V1.Color.accent)
      .fixedSize()
    .accessibilityElement(children: .combine)
    .accessibilityLabel(
      showsFreshness && !coverageLabel.isEmpty
        ? "当前正在聊，已整理到 \(coverageLabel)，实时小结" : "当前正在聊，实时小结")
  }

  @ViewBuilder
  private var freshness: some View {
    // 临时话题与实时小结内容重合时没有单独的分段标题，仍要交代服务状态。
    if let status = initialStatus, status.isDegraded {
      EngineStatusChip(status: status, through: nil)
    } else if showsFreshness {
      let indicator = FreshnessIndicator(coveredUntilLabel: coverageLabel, updatedAt: state.updatedAt)
        .fixedSize()
      if case .idle = initialStatus {
        indicator.runtimeAccessibilityIdentifier("dashboard.engine-chip.idle")
      } else {
        indicator
      }
    } else if let status = initialStatus, case .idle = status, state.hasCurrentContent, !isPaused {
      EngineStatusChip(status: status, through: nil)
    }
  }

  @ViewBuilder
  private var readingActions: some View {
    if let onReturnFromChart {
      readingAction("返回整理", symbol: "arrow.left", action: onReturnFromChart)
        .runtimeAccessibilityIdentifier("cockpit.diagram.return")
    }
    if let onToggleReview {
      readingAction(
        isReviewing ? "返回整理" : "回看", symbol: isReviewing ? "arrow.left" : nil,
        action: onToggleReview)
        .runtimeAccessibilityIdentifier("cockpit.moments.toggle")
    }
    if let seconds = currentSource ?? state.sourceAnchorSeconds {
      readingAction("原话", symbol: nil) { onJumpToTranscript(seconds) }
        .help("看这段原文")
        .accessibilityLabel("展开转写区并查看最新原文")
        .runtimeAccessibilityIdentifier("cockpit.now.source")
    }
  }

  private func readingAction(
    _ title: String, symbol: String?, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      HStack(spacing: Tokens.V1.Space.s2xs) {
        if let symbol { Image(systemName: symbol).accessibilityHidden(true) }
        Text(title)
      }
      .font(Tokens.V1.Text.meta.font.weight(.medium))
      .foregroundStyle(Tokens.V1.Color.accent)
      .frame(minHeight: Tokens.V1.Size.controlSm)
      .contentShape(Rectangle())
      .fixedSize()
    }
    .buttonStyle(.textAction)
  }

  @ViewBuilder
  private var emptyState: some View {
    if isSessionLive {
      Text("正在听…")
        .readingText(size: textScale.size(Tokens.V1.Text.body.size))
        .foregroundStyle(Tokens.V1.Color.ink3)
        .opacity(isPaused ? 0 : 1)
        .accessibilityHidden(isPaused)
        .runtimeAccessibilityIdentifier("cockpit.now.listening")
    } else {
      Text("未在录制")
        .font(Tokens.V1.Text.heading.font)
        .foregroundStyle(Tokens.V1.Color.ink2)
      Text("开始后，话题与要点会实时整理在这里")
        .readingText(size: textScale.size(Tokens.V1.Text.body.size))
        .foregroundStyle(Tokens.V1.Color.ink3)
        .runtimeAccessibilityIdentifier("dashboard.organizer.empty-copy")
    }
  }
}

private struct NowLineRow: View {
  @Environment(\.liveReferenceNames) private var names
  let line: SummaryNowLine
  let fontSize: CGFloat

  private var isCallout: Bool { line.isCallout }

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
      // 点名片段的字也用 `color-call`，不再是琥珀（ui-polish A-09）。
      Text(line.text.renderingSpeakers(names).attributedString(calloutForeground: Tokens.V1.Color.call))
        .readingText(Tokens.V1.Text.stageBody, size: fontSize)
        .foregroundStyle(Tokens.V1.Color.content)
        .fixedSize(horizontal: false, vertical: true)
      if isCallout {
        Spacer(minLength: 0)
      }
    }
    .padding(.horizontal, isCallout ? Tokens.V1.Space.sm : 0)
    .padding(.vertical, isCallout ? Tokens.V1.Space.xs : 0)
    .background {
      if isCallout {
        RoundedRectangle(cornerRadius: Tokens.V1.Radius.md).fill(Tokens.V1.Color.callSoft)
      }
    }
    .runtimeAccessibilityIdentifier(
      isCallout ? "dashboard.current.callout-row" : "dashboard.current.line"
    )
  }
}

/// 新鲜度文案（纯函数，验证程序直接断言）。
///
/// 三档：45 秒内只写「已整理到 32:10」，正常状态不多写；之后接「更新于 N 秒前」（5 秒粒度，
/// 每秒跳一次是注意力噪声）；超过 90 秒才换成告警语气抢一次注意力。
/// 2026-07-31 文案改判:「落后 N 秒」被读成"总结比现场慢 N 秒",实义是"距上次刷新 N 秒"
/// (安静期没有新内容也会涨),改说「更新于 N 秒前」——数字没变,话说对了。
/// 2026-12-16「覆盖至 16:58」改「已整理到 16:58」(ui-polish A-05):「覆盖至」跟轨上计时
/// 放在一起像钟点。时间本来就是会议计时、和轨上同一个格式(`ElapsedTime.shortLabel` 同一算法)。
public enum SummaryFreshness {
  /// 报数粒度：滞后秒数向下取整到 5 的倍数，同时也是刷新节拍。
  public static let granularity = 5
  /// 不到这个滞后只写整理到哪，不提更新。
  private static let freshThreshold = 45
  /// 超过这个滞后转入告警语气。
  private static let staleThreshold = 90

  public static func isStale(lag: Int) -> Bool {
    lag > staleThreshold
  }

  /// 既有两参口径 = 永远允许告警(UIHierarchy 逐条断言,行为一字不动)。
  public static func label(coveredUntil: String, lag: Int) -> String {
    label(coveredUntil: coveredUntil, lag: lag, allowsStaleAlert: true)
  }

  /// G4(08-15):`allowsStaleAlert = false` 时只报时不告警——非录制态没有
  /// 「总结覆盖进度」,stale>90s 也不许换成告警语气抢注意力。
  public static func label(coveredUntil: String, lag: Int, allowsStaleAlert: Bool) -> String {
    let covered = "已整理到 \(coveredUntil)"
    if allowsStaleAlert && isStale(lag: lag) {
      return "\(covered) · \(staleText)"
    }
    if lag < freshThreshold {
      return covered
    }
    return "\(covered) · 更新于 \(lag / granularity * granularity) 秒前"
  }

  static let staleText = "更新较慢"
}

private struct FreshnessIndicator: View {
  let coveredUntilLabel: String
  let updatedAt: Date
  /// G4:仅会话活跃时为 true;false 时点不转琥珀、文案不转「更新较慢」。
  var allowsStaleAlert = true

  var body: some View {
    TimelineView(.periodic(from: updatedAt, by: TimeInterval(SummaryFreshness.granularity))) {
      context in
      let lag = max(0, Int(context.date.timeIntervalSince(updatedAt)))
      Text(label(lag: lag))
        .font(Tokens.V1.Text.meta.font.monospacedDigit())
        .foregroundStyle(Tokens.V1.Color.ink3)
    }
  }

  /// 只有「更新较慢」这几个字用警示色，整理到哪仍是灰字。
  private func label(lag: Int) -> AttributedString {
    var text = AttributedString(
      SummaryFreshness.label(
        coveredUntil: coveredUntilLabel, lag: lag, allowsStaleAlert: allowsStaleAlert))
    if let slow = text.range(of: SummaryFreshness.staleText) {
      text[slow].foregroundColor = Tokens.V1.Color.warn
    }
    return text
  }
}

extension SummaryNowLine {
  /// 点名高亮的载体是 `.callout` 片段（V10 语义），行级判定就读它——
  /// 不在 UI 层另发明一个「这行重要吗」的第二事实源。
  fileprivate var isCallout: Bool {
    text.runs.contains { $0.style == .callout }
  }
}
