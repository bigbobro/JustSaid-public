import JustSaidCore
import SwiftUI

/// 失败原因的来源不统一:`URLError.localizedDescription` 自带句号(「网络连接已中断。」),
/// 仓里的 typed error 多数不带(「会后管线尚未填写模型名称」)。所有要在原因后面再接
/// 一句话的失败文案,拼接前都过这里削掉尾部句号,否则会粘成「…尚未填写模型名称录音已保留」。
/// (issue #27:用户看到的失败提示只有原因、没有下一步。)
func trimmedFailureReason(_ reason: String) -> String {
  var text = reason.trimmingCharacters(in: .whitespacesAndNewlines)
  while let last = text.last, last == "。" || last == "." {
    text.removeLast()
  }
  return text
}

/// 会后处理/纪要生成两条状态条的共享核(2026-08-20 批2 收编:两份逐行同构实现合并)。
/// 公开类型 `PostMeetingStatusBanner` / `MinutesGenerationStatusBanner` 保持原名原 init——
/// UIHierarchy 对这两个名字有源码级断言与直接实例化,合并的是实现,不是契约面。
///
/// 探针标识全部由外壳传入,核不自带任何 id:library.post-meeting 整窗反断言的覆盖
/// 依赖各态 id 不漂移。
///
/// 横幅纪律(批2 成文):正文 uiEmphasis 档;底缘 1pt 色线(警示 amberLine/信息 acLine),
/// 弃 Divider(08-18 已证其在行 Button 语境有朝向陷阱)。
struct StatusBannerCore: View {
  struct Action {
    let title: String
    let isEnabled: Bool
    let tint: Color?
    let probeID: String
    let onTap: () -> Void
  }

  let stage: PostMeetingStage
  /// 失败正文,由外壳带各自的前缀口径(「会后转写没做完」/「纪要生成未成功」)。
  let failedText: (String) -> String
  let failedReasonProbeID: String?
  let probeID: (PostMeetingStage) -> String
  let action: Action?
  let horizontalPadding: CGFloat
  let containsChildren: Bool

  @ViewBuilder
  var body: some View {
    if stage.isRunning || isFailure || isFinished || stage.unavailableBannerText != nil {
      // 2026-09-20 并进 NoticeShell:原来失败态用 amber、其余用 acSoft(绿),
      // 而设计系统那张分级表写的是**警示 = warn-soft 底 + warn 图标,
      // 信息 = paper-2 底 + accent 图标**。绿底绿勾是另起的一套,
      // 在截图装置里把十三种摆在一起才看出来(owner 2026-09-20 要的验收材料)。
      NoticeShell(
        level: isFailure ? .warn : (stage.unavailableBannerText != nil ? .hint : .info),
        systemImage: iconName,
        text: bodyText
      ) {
        if let action {
          Button(action.title) {
            action.onTap()
          }
          .buttonStyle(.textAction)
          .font(Tokens.V1.Text.label.font)
          .fontWeight(.semibold)
          .foregroundStyle(isFailure ? Tokens.V1.Color.warn : Tokens.V1.Color.accent)
          .disabled(!action.isEnabled)
          .runtimeAccessibilityIdentifier(action.probeID)
        }
      }
      .modifier(FailedReasonProbe(id: isFailure ? failedReasonProbeID : nil))
      .modifier(ContainChildrenIfNeeded(isEnabled: containsChildren))
      .runtimeAccessibilityIdentifier(probeID(stage))
    }
  }

  private var isFailure: Bool {
    if case .failed = stage { return true }
    return false
  }

  private var isFinished: Bool {
    if case .finished = stage { return true }
    return false
  }

  private var iconName: String {
    switch stage {
    case .running: return "arrow.triangle.2.circlepath"
    case .finished: return "checkmark.circle.fill"
    case .failed: return "exclamationmark.triangle.fill"
    case .unavailable: return "info.circle"
    case .none: return ""
    }
  }

  private var bodyText: String {
    switch stage {
    // 文案只跟真实进度事件;无事件时说「会后处理中」,不编造阶段名。
    // 原来是光秃秃一句「处理中…」,不说是什么在处理。
    case .running(let detail): return detail ?? "会后处理中"
    case .finished(let notice): return notice
    case .failed(let reason): return failedText(reason)
    // M14: neutral, no retry. The two sentences belong only to their own reasons.
    case .unavailable: return stage.unavailableBannerText ?? ""
    case .none: return ""
    }
  }
}

/// 失败原因的探针标识挂在整条上——正文已经并进外壳,拿不到单独那一段 Text。
private struct FailedReasonProbe: ViewModifier {
  let id: String?

  func body(content: Content) -> some View {
    if let id {
      content.runtimeAccessibilityIdentifier(id)
    } else {
      content
    }
  }
}

private struct ContainChildrenIfNeeded: ViewModifier {
  let isEnabled: Bool
  func body(content: Content) -> some View {
    if isEnabled {
      content.accessibilityElement(children: .contain)
    } else {
      content
    }
  }
}

/// 驾驶舱散会后的会后处理状态条。**只有驾驶舱这一处**(08-10 用户改判):
/// 状态本来就属于某一场会议,该跟着会议库那一行走,不该飘在详情页顶部。保留驾驶舱这一条
/// 的理由是散会那一刻用户人在驾驶舱、不在会议库,完全取消会让人不知道后台在跑。
///
/// **是否显示的判断只有这一处**:调用方无条件实例化,`.none` 由本视图自己收成空。
///
/// 成功提示活多久不在这里定:它跟着 `PostMeetingTaskCoordinator` 的快照走,
/// 快照被展示门(约 5 秒)或 ⌘L 边界收掉,这里就自然收成空。视图不持有计时器,
/// 所以关窗/remount 也不会重开一轮倒计时。
public struct PostMeetingStatusBanner: View {
  public let stage: PostMeetingStage
  public let actionTitle: String?
  public let isActionEnabled: Bool
  public let onAction: (() -> Void)?

  public init(
    stage: PostMeetingStage,
    actionTitle: String? = nil,
    isActionEnabled: Bool = true,
    onAction: (() -> Void)? = nil
  ) {
    self.stage = stage
    self.actionTitle = actionTitle
    self.isActionEnabled = isActionEnabled
    self.onAction = onAction
  }

  public var body: some View {
    StatusBannerCore(
      stage: stage,
      // 会后这一轮只有转写会失败(纪要要手动生成)。一句说清哪一步没做完、为什么、录音还在
      // (issue #27:光说未完成,用户不知道录音还在不在);处理入口是右边「查看本场会议」。
      // ui-polish A-04:原来「会后处理未完成 · …」,分隔只用「：」,句末不加句号。
      failedText: { reason in
        // 原因只是换个说法说「没做完」时(云端还没跑完)不重复,带来新信息才写出来。
        let trimmed = trimmedFailureReason(reason)
        if Self.restatesTitle(trimmed) { return "会后转写没做完，录音已保留" }
        // Core 的原因自己带冒号时(「精转失败：…」)拼进来会是「没做完：…：…」,原因里的冒号换成逗号。
        let reasonText = trimmed
          .replacingOccurrences(of: "：", with: "，")
          .replacingOccurrences(of: ": ", with: ", ")
        return "会后转写没做完：\(reasonText)，录音已保留"
      },
      failedReasonProbeID: "cockpit.post-meeting.reason",
      probeID: { stage in
        let prefix = "cockpit.post-meeting"
        switch stage {
        case .running: return "\(prefix).running"
        case .finished: return "\(prefix).finished"
        case .failed: return "\(prefix).failed"
        case .unavailable(let reason):
          return stage.unavailableBannerText == nil ? "\(prefix).none" : "\(prefix).unavailable.\(reason)"
        case .none: return "\(prefix).none"
        }
      },
      action: bannerAction,
      horizontalPadding: Tokens.Spacing.md,
      containsChildren: true
    )
  }

  /// 和「会后转写没做完」同义的原因。取 Core 自己的错误文案,不另抄一份。
  static func restatesTitle(_ reason: String) -> Bool {
    let synonyms = [PostMeetingPipelineError.unfinishedCloudTranscription.errorDescription]
      .compactMap { $0.map(trimmedFailureReason) }
    return synonyms.contains(reason)
  }

  private var bannerAction: StatusBannerCore.Action? {
    guard let actionTitle, let onAction else { return nil }
    let isFailure: Bool
    if case .failed = stage { isFailure = true } else { isFailure = false }
    return StatusBannerCore.Action(
      title: actionTitle,
      isEnabled: isActionEnabled,
      tint: isFailure ? Tokens.Color.warn : Tokens.Color.acDeep,
      probeID: "cockpit.post-meeting.action",
      onTap: onAction
    )
  }
}

/// 会议库详情的纪要生成状态条。显隐判断只在这里:`.none` 收成空,调用方无条件实例化。
/// 探针族 library.minutes-generation-* 的后缀不同构(running 态历史命名为 -progress),
/// 保持原样——断言按这些 id 匹配。
public struct MinutesGenerationStatusBanner: View {
  public let stage: PostMeetingStage
  public let onRetry: () -> Void

  public init(stage: PostMeetingStage, onRetry: @escaping () -> Void) {
    self.stage = stage
    self.onRetry = onRetry
  }

  public var body: some View {
    StatusBannerCore(
      stage: stage,
      // issue #27:补上「重试贵不贵」这个用户真正在犹豫的点——重试只读盘上的转写重生成
      // 纪要,不重新上传、不按录音时长计费(口径与「生成纪要」确认弹窗一致)。
      failedText: { "纪要生成未成功 · \(trimmedFailureReason($0))。转写已保留，重试不会重新精转。" },
      failedReasonProbeID: nil,
      probeID: { stage in
        switch stage {
        case .running: return "library.minutes-generation-progress"
        case .finished: return "library.minutes-generation-finished"
        case .failed: return "library.minutes-generation-failed"
        case .none, .unavailable: return "library.minutes-generation-none"
        }
      },
      action: retryAction,
      horizontalPadding: Tokens.Spacing.lg,
      containsChildren: false
    )
  }

  private var retryAction: StatusBannerCore.Action? {
    guard case .failed = stage else { return nil }
    return StatusBannerCore.Action(
      title: "重试",
      isEnabled: true,
      // 重试只在失败态渲染:警示级横幅上按钮随级取 warn(旧实现靠继承外层色,收编后显式传)。
      tint: Tokens.Color.warn,
      probeID: "library.minutes-generation-retry",
      onTap: onRetry
    )
  }
}
