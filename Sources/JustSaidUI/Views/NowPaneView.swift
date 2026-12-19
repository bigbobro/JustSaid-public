import JustSaidCore
import SwiftUI

/// 「此刻舞台」（2026-08-19 A+C 混搭，由原右栏「当前区」升格）：顶栏之下的整宽定高带，
/// 只做一眼——话题、谁正就什么发言、最近两三句。完整内容留在下方整理区。
///
/// **为什么升格**：它是「开会回来第一眼」要落的地方，塞在右栏第三分之一里与替你记、
/// 补充记录抢高度，层级和它承担的任务不匹配（08-19 用户诊断 L1/V1）。升格后**不含
/// 控制轨宽度**、不带卡片外壳（整宽带 + 底部细线），高度由 `Tokens.Layout.nowStageHeight` 定。
///
/// **点名高亮画整行**（V10 / R3）：`.callout` 片段原先只给行内文字上琥珀底，一屏里
/// 是个几毫米的色块；被点到名字是这一屏唯一需要抢注意力的事，所以画整行。「被点名」全应用
/// 只用 `color-call` 一种颜色：整行 `color-call-soft` 底、不描边（ui-polish A-09）。
///
/// **本区不放「标记」入口**（08-10）：它和右栏补充记录区的按钮调的是同一个
/// `NotesController.beginMark()`，同一屏两颗同名按钮属于重复入口。唯一入口连同
/// ⌥⌘M 一起收在 `NotesPaneView` 的「标记重点」上。
struct NowPaneView: View {
  @Environment(\.liveReferenceNames) private var names
  private func display(_ value: String) -> String {
    MeetingTranscriptSnapshot.renderSpeakerReferences(value, names: names)
  }

  let state: SummaryNowState
  /// G4(08-15):会话是否活跃(启动中/录制/停止)。false 时空态换「未在录制」语义,
  /// 隐藏总结新鲜度，保留已有话题与要点。
  /// 08-19:空态不再自带「开始记录」按钮——驾驶舱唯一入口在顶栏。
  var isSessionLive = true
  /// 整场暂停中(主动或合盖,manual-pause 票 06):不画「X 正在发言」、不显示新鲜度
  /// (暂停超过 90 秒会变「更新较慢」),空态不写「正在听…」。话题标题和要点照留。不借 `isSessionLive = false`:
  /// 那会让没要点时的空态写「未在录制」。
  var isPaused = false
  @Environment(\.textScale) private var textScale
  var onJumpToTranscript: (TimeInterval) -> Void = { _ in }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      // 「看这段原文」在标题行右端，不再单占舞台底部一行：舞台高度固定，那一行 30 来点
      // 正好是多放一条要点的高度（2026-11-11 设计走查，截图「驾驶舱-细条」）。
      HStack(spacing: Tokens.Spacing.xsm) {
        header
        actions
      }
      .frame(minHeight: Tokens.V1.Size.controlSm)
      if let context = state.context {
        contextContent(context)
      } else if state.lines.isEmpty {
        emptyState
      } else {
        ScrollView {
          VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            ForEach(state.lines) { line in
              NowLineRow(line: line, fontSize: textScale.size(Tokens.FontSize.bodyMinimum))
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.top, Tokens.Spacing.xsm)
        }
      }
    }
    .padding(.horizontal, Tokens.Spacing.xxl)
    .padding(.vertical, Tokens.Spacing.smd)
    // 没有话题也没有要点时不撑高：舞台按头行加空态那一行排（ui-polish A-12）。
    .frame(
      maxWidth: .infinity, maxHeight: state.hasCurrentContent ? .infinity : nil,
      alignment: .topLeading
    )
    .background(NowPaneBackground())
    .accessibilityElement(children: .contain)
  }

  private func contextContent(_ context: SummaryNowContext) -> some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
        // 舞台标题按整宽带的层级放大(原右栏 12.5 在整宽下读起来像小标签)。
        Text(display(context.topicTitle))
          .font(.system(size: textScale.size(Tokens.FontSize.stageTitle), weight: .semibold))
          .foregroundStyle(Tokens.Color.ink)
          .fixedSize(horizontal: false, vertical: true)
        if isSessionLive, !isPaused, let speaker = context.speaker, !speaker.isEmpty {
          HStack(spacing: Tokens.Spacing.xxs) {
            BreathingDots()
            Text(
              context.speakingAbout.map { "\(display(speaker)) 正在就\(display($0))发言" }
                ?? "\(display(speaker)) 正在发言"
            )
            .font(.system(size: textScale.size(Tokens.FontSize.bodyMinimum)))
            .foregroundStyle(Tokens.Color.ink2)
          }
          .runtimeAccessibilityIdentifier("cockpit.now.speaker")
        }
        // 2026-07-31 用户拍板:当前区不放转写原文(原文自有转写栏,这里要的是轻加工)。
        // recentLines 仍在数据里,只用作「看这段原文」的回跳锚点,不再逐行渲染。
        ForEach(calloutFirstLines) { line in
          NowLineRow(line: line, fontSize: textScale.size(Tokens.FontSize.bodyMinimum))
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.top, Tokens.Spacing.xsm)
    }
  }

  /// 点名行排在最前，其余保持原顺序。舞台高度固定，内容多一行就要滚；点名行原来按时间
  /// 排在最后，正好是被裁掉的那一行（2026-11-11 设计走查，截图「驾驶舱-细条」：
  /// 「刚点到你的名字」只露出上半截）。回神时第一眼要接住的就是这一行。
  private var calloutFirstLines: [SummaryNowLine] {
    state.lines.filter(\.isCallout) + state.lines.filter { !$0.isCallout }
  }

  private var showsFreshness: Bool { isSessionLive && !isPaused && state.hasCurrentContent }

  private var header: some View {
    HStack(spacing: Tokens.Spacing.xsm) {
      // 这颗点不呼吸,会中、暂停、散会都一样(Shaobo 2026-12-09 定「不跳，保持以前的样子」:
      // 旧写法只在 onAppear 看一次闸门,主窗一般开会前就开着,会中实际一直不跳)。
      PulsingDot(
        color: Tokens.Color.ac,
        size: 7,
        haloColor: Tokens.Color.ac.opacity(0.14),
        isPulsing: false
      )
      Text("当前正在聊")
        .font(.system(size: Tokens.FontSize.bodyMinimum, weight: .bold))
        .foregroundStyle(Tokens.Color.acDeep)
      Spacer()
      if showsFreshness {
        FreshnessIndicator(
          coveredUntilLabel: state.coveredUntilLabel,
          updatedAt: state.updatedAt,
          allowsStaleAlert: isSessionLive
        )
      }
    }
    .accessibilityElement(children: .combine)
    .accessibilityLabel(
      !showsFreshness || state.coveredUntilLabel.isEmpty
        ? "当前正在聊，" : "当前正在聊，已整理到 \(state.coveredUntilLabel)")
  }

  private var emptyState: some View {
    VStack(alignment: .leading, spacing: Tokens.Spacing.xsm) {
      HStack {
        Spacer(minLength: 0)
        if isPaused {
          // 整场暂停中空态不写字(票 06):「正在听…」不成立,也不换成「未在录制」。
          // 位置照留(隐藏):舞台不随暂停变矮,点名名字区也不会顶出舞台、压到顶栏
          // (#501 评审;实测暂停且空时舞台只剩 49 点,名字区 51.5 点)。
          listeningLine.hidden()
        } else if isSessionLive {
          // 只留一行「正在听…」：「有内容后会出现第一个话题」由整理区说，舞台不重复；
          // 舞台空着时按这一行的高度排，不占定高（ui-polish A-12）。
          listeningLine.runtimeAccessibilityIdentifier("cockpit.now.listening")
        } else {
          // G4(08-15):非录制态不装「在听」——直说未在录制。
          // 08-19 撤掉这里的「开始记录」按钮:舞台升格到顶栏正下方后,它与顶栏那颗
          // 只隔 40pt,同屏两颗同名按钮正是 08-10「唯一入口」要消灭的重复。
          // 空态只说明现状与将会发生什么,动作交给顶栏那颗唯一入口。
          VStack(spacing: Tokens.Spacing.xs) {
            Text("未在录制")
              .font(.system(size: textScale.size(Tokens.FontSize.body), weight: .semibold))
              .foregroundStyle(Tokens.Color.ink2)
            Text("开始后，这里显示当前在聊什么")
              .font(.system(size: textScale.size(Tokens.FontSize.body)))
              .foregroundStyle(Tokens.Color.ink3)
          }
        }
        Spacer(minLength: 0)
      }
    }
    .frame(maxWidth: .infinity)
  }

  private var listeningLine: some View {
    Text("正在听…")
      .font(.system(size: textScale.size(Tokens.V1.Text.body.size)))
      .foregroundStyle(Tokens.V1.Color.ink3)
      .padding(.vertical, Tokens.V1.Space.xs)
  }

  /// 「按不动又占着位」的空钮才不渲染(红线 6 的同一口径:结构不存在,不退化成占位)。
  /// 判据是两条的或:**已经有锚点**——散会后人还留在舱里时,内容与锚点都还在,
  /// 这颗钮照样点得动;**或会中舞台上有内容**——录制中锚点会反复有无,按显隐会让
  /// 头行一直跳,那种情况下禁用态才是对的。
  /// 舞台空着又没锚点时它是纯死钮,不画,有没有点名都一样:右下角的名字区会压在这颗
  /// 灰按钮上(ui-polish 第二轮 U7)。头行定高,收起它不改舞台高度。
  @ViewBuilder
  private var actions: some View {
    if state.sourceAnchorSeconds != nil || (isSessionLive && state.hasCurrentContent) {
      liveActions
    }
  }

  private var liveActions: some View {
    HStack(spacing: Tokens.Spacing.xsm) {
      Button {
        guard let seconds = state.sourceAnchorSeconds else { return }
        onJumpToTranscript(seconds)
      } label: {
        HStack(spacing: Tokens.Spacing.xxs) {
          Text("看这段原文")
          Image(systemName: "arrow.up.right")
            .accessibilityHidden(true)
        }
      }
      .buttonStyle(V1ButtonStyle.v1Quiet.height(Tokens.V1.Size.controlSm))
      .disabled(state.sourceAnchorSeconds == nil)
      .accessibilityLabel("展开转写区并查看最新原文")
    }
  }
}

extension SummaryRichText {
  func renderingSpeakers(_ names: [String: String]) -> Self {
    Self(runs: runs.map {
      SummaryTextRun(MeetingTranscriptSnapshot.renderSpeakerReferences($0.text, names: names), style: $0.style)
    })
  }
}

private struct NowLineRow: View {
  @Environment(\.liveReferenceNames) private var names
  let line: SummaryNowLine
  let fontSize: CGFloat

  private var isCallout: Bool { line.isCallout }

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
      Circle()
        .fill(isCallout ? Tokens.V1.Color.call : Tokens.Color.acLine)
        .frame(width: 5, height: 5)
        .firstLineBullet(fontSize: fontSize)
      // 点名片段的字也用 `color-call`，不再是琥珀（ui-polish A-09）。
      Text(line.text.renderingSpeakers(names).attributedString(calloutForeground: Tokens.V1.Color.call))
        .font(.system(size: fontSize, weight: isCallout ? .medium : .regular))
        .foregroundStyle(Tokens.Color.nowBody)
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
/// 原先每秒跳一次「落后 N 秒」：开会时余光扫过来看到的是一只秒表在走，而不是「总结覆盖到哪了」
/// ——那是注意力噪声，不是信息。改成 5 秒粒度、15 秒内不报数字，
/// 只有真的开始落后（>90s）时才换成告警语气抢一次注意力。
/// 2026-07-31 文案改判:「落后 N 秒」被读成"总结比现场慢 N 秒",实义是"距上次刷新 N 秒"
/// (安静期没有新内容也会涨),改说「更新于 N 秒前」——数字没变,话说对了。
/// 2026-12-16「覆盖至 16:58」改「已整理到 16:58」(ui-polish A-05):「覆盖至」跟轨上计时
/// 放在一起像钟点。时间本来就是会议计时、和轨上同一个格式(`ElapsedTime.shortLabel` 同一算法)。
public enum SummaryFreshness {
  /// 报数粒度：滞后秒数向下取整到 5 的倍数，同时也是刷新节拍。
  public static let granularity = 5
  /// 低于这个滞后不报数字，直接说「刚刚更新」。
  private static let freshThreshold = 15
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
    let prefix = "已整理到 \(coveredUntil) · "
    if allowsStaleAlert && isStale(lag: lag) {
      return prefix + "更新较慢"
    }
    if lag < freshThreshold {
      return prefix + "刚刚更新"
    }
    return prefix + "更新于 \(lag / granularity * granularity) 秒前"
  }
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
      let stale = allowsStaleAlert && SummaryFreshness.isStale(lag: lag)
      HStack(spacing: Tokens.V1.Space.xs) {
        Circle()
          .fill(stale ? Tokens.V1.Color.warn : Tokens.V1.Color.accent)
          .frame(width: 5, height: 5)
        Text(
          SummaryFreshness.label(
            coveredUntil: coveredUntilLabel,
            lag: lag,
            allowsStaleAlert: allowsStaleAlert
          )
        )
        .font(Tokens.V1.Text.meta.font.monospacedDigit())
        .foregroundStyle(Tokens.V1.Color.ink3)
      }
    }
  }
}

/// 径向渐变（左上最亮）：GeometryReader 撑满宽高后取一个足够覆盖对角线的半径近似
/// CSS 的 `120% 140%` 扩散比例。
private struct NowPaneBackground: View {
  var body: some View {
    GeometryReader { geometry in
      let radius = max(geometry.size.width, geometry.size.height) * 1.3
      RadialGradient(
        colors: [Tokens.Color.acSoft, Tokens.Color.washMint, Tokens.Color.card],
        center: .topLeading,
        startRadius: 0,
        endRadius: max(radius, 1)
      )
    }
  }
}

extension SummaryNowLine {
  /// 点名高亮的载体是 `.callout` 片段（V10 语义），行级判定就读它——
  /// 不在 UI 层另发明一个「这行重要吗」的第二事实源。
  fileprivate var isCallout: Bool {
    text.runs.contains { $0.style == .callout }
  }
}
