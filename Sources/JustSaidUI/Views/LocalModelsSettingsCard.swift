import JustSaidCore
import SwiftUI

public struct LocalModelsSettingsCard: View {
  @ObservedObject var manager: LocalModelAssetManager
  /// 录音中(开始中、记录中、结束中)不能下载或删除本机模型。
  let isRecording: Bool
  /// 点了「删除」、正等确认框回话的那项能力。
  @State private var removalCandidate: String?
  /// 删除被拒绝或没做完时,按能力记下要给用户看的原因。
  @State private var removalErrors: [String: String] = [:]
  /// 删除做成之后告诉调用方是哪项能力(删除 Pro 模型、分离模型要把对应开关关掉)。
  private let onRemoved: (String) -> Void

  public init(
    manager: LocalModelAssetManager, isRecording: Bool = false,
    onRemoved: @escaping (String) -> Void = { _ in }
  ) {
    self.manager = manager
    self.isRecording = isRecording
    self.onRemoved = onRemoved
  }

  /// 下载、修复与删除共用一道门:录音中,或已有下载/修复/删除作业在跑,三个按钮一起置灰。
  private var actionsLocked: Bool {
    isRecording || manager.isBusy
  }

  #if DEBUG
    /// 后台验图注入混合安装状态。只影响试用面板的取值，不改模型操作。
    var verificationSnapshots: [String: LocalModelCapabilitySnapshot] = [:]
  #endif

  public var body: some View {
    modelsList
  }

  /// 删除确认框。确认前后的门在 `remove` 里。
  private func removalDialog(_ capabilityID: String, title: String, message: String)
    -> ModelRemovalDialog
  {
    ModelRemovalDialog(
      title: title, message: message,
      isPresented: Binding(
        get: { removalCandidate == capabilityID },
        set: { presented in
          if !presented, removalCandidate == capabilityID { removalCandidate = nil }
        }
      ),
      confirm: {
        removalCandidate = nil
        remove(capabilityID)
      },
      cancel: { removalCandidate = nil })
  }

  private func prepare(_ capabilityID: String) {
    HangSentinel.shared.note("models:settings:prepare:\(capabilityID)")
    removalErrors[capabilityID] = nil
    manager.dismissPreparationFailure(capabilityID: capabilityID)
    Task { await manager.prepare(capabilityID: capabilityID) }
  }

  private func isMissing(_ snapshot: LocalModelCapabilitySnapshot?) -> Bool {
    if case .missing? = snapshot?.status { return true }
    return false
  }

  private func remove(_ capabilityID: String) {
    // 确认框开着的时候也可能开始录音或开始下载:真动手前再看一次门。
    guard !actionsLocked else { return }
    HangSentinel.shared.note("models:settings:remove:\(capabilityID)")
    removalErrors[capabilityID] = nil
    Task { @MainActor in
      do {
        try await manager.remove(capabilityID: capabilityID)
        onRemoved(capabilityID)
      } catch let error as LocalModelRemoveError {
        removalErrors[capabilityID] = error.userMessage
      } catch {
        removalErrors[capabilityID] = LocalModelRemoveError.removeFailed.userMessage
      }
    }
  }

  private func removableDownloadBytes(_ capabilityID: String) -> Int64 {
    (manager.catalog?.removableAssets(forCapabilityID: capabilityID) ?? [])
      .reduce(into: Int64(0)) { $0 += $1.downloadBytes }
  }

  private func shouldShowRemove(
    _ snapshot: LocalModelCapabilitySnapshot?,
    removableBytes: Int64
  ) -> Bool {
    guard let snapshot, !snapshot.required, removableBytes > 0 else { return false }
    switch snapshot.status {
    case .ready, .updateRequired, .damaged:
      return true
    case .checking, .missing, .configurationFailed:
      return false
    }
  }

  private func statusText(_ snapshot: LocalModelCapabilitySnapshot?) -> String {
    switch snapshot?.status {
    case .checking, nil:
      return "检查中"
    case .ready:
      return "已安装"
    case .missing:
      return "未安装"
    case .updateRequired:
      return "需要更新"
    case .damaged:
      return "校验未通过"
    case .configurationFailed:
      return "配置不可用"
    }
  }

  private func shouldShowDownload(_ snapshot: LocalModelCapabilitySnapshot?) -> Bool {
    switch snapshot?.status {
    case .missing, .updateRequired, .damaged:
      return true
    default:
      return false
    }
  }

  private func actionTitle(_ snapshot: LocalModelCapabilitySnapshot?) -> String {
    switch snapshot?.status {
    case .damaged, .updateRequired:
      return "重新下载并修复"
    default:
      return "下载并安装"
    }
  }
}

// 模型清单：下载、删除、确认与录音中置灰沿用上面的同一套。
extension LocalModelsSettingsCard {
  fileprivate func snapshot(_ capabilityID: String) -> LocalModelCapabilitySnapshot? {
    #if DEBUG
      if let injected = verificationSnapshots[capabilityID] { return injected }
    #endif
    return manager.snapshot(forCapabilityID: capabilityID)
  }

  fileprivate var modelsList: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.md) {
      // 一张清单：每行名称，下面「状态 · 可选 · 与当下动作相关的大小」，尾部一列动作。
      // 可选模型写「可选」（ui-polish D-17）；说明句和完整体积只在悬停提示里。
      VStack(spacing: .zero) {
        modelRow(
          title: "Qwen3-ASR（0.6B）",
          help: "默认完整能力",
          capabilityID: LocalModelKnownIDs.qwenLive,
          identifier: "settings.models.qwen", isFirst: true
        )
        modelRow(
          title: "SenseVoice-Small",
          help: "可选",
          capabilityID: LocalModelKnownIDs.sensevoiceLive,
          identifier: "settings.models.sensevoice", isOptional: true
        )
        // Pro 模式的模型(PR-10)。在这里下载只装模型,不打开 Pro 模式。清单里没有这项就不画。
        if snapshot(LocalModelKnownIDs.qwenLivePro) != nil {
          modelRow(
            title: "Qwen3-ASR Pro（1.7B）",
            help: "可选。在这里下载只装模型，不打开 Pro 模式。",
            capabilityID: LocalModelKnownIDs.qwenLivePro,
            identifier: "settings.models.pro", isOptional: true,
            removalName: "Qwen3-ASR Pro",
            removalLead: "删除后 Pro 模式关闭，"
          )
        }
        // 区分发言人的分离模型(local-speaker-diarization 票 06)。在这里下载只装模型,不打开开关。
        if snapshot(LocalModelKnownIDs.speakerDiarization) != nil {
          modelRow(
            title: "区分发言人",
            help: "可选。在这里下载只装模型，不打开开关。",
            capabilityID: LocalModelKnownIDs.speakerDiarization,
            identifier: "settings.models.speaker-diarization", isOptional: true,
            removalTitle: "删除区分发言人模型？",
            removalLead: "删除后区分发言人关闭，"
          )
        }
        if VoiceprintMode.current.includesSelf, snapshot(LocalModelKnownIDs.voiceprint) != nil {
          // 档案在「声纹管理」里，删模型不动档案。
          modelRow(
            title: "声纹模型",
            help: "本机试用，识别结果可能有误。登记和档案在「声纹管理」。",
            capabilityID: LocalModelKnownIDs.voiceprint,
            identifier: "settings.models.voiceprint",
            removalLead: "已登记的声音会保留。"
          )
        }
        HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.sm) {
          VStack(alignment: .leading, spacing: Tokens.V1.Space.s3xs) {
            Text("苹果系统语音识别")
              .font(Tokens.V1.Text.label.font)
              .foregroundStyle(Tokens.V1.Color.ink)
            // 不由 JustSaid 下载，所以没有大小和动作。
            Text("由 macOS 管理")
              .font(Tokens.V1.Text.meta.font)
              .foregroundStyle(Tokens.V1.Color.ink3)
          }
          .help("语言资源由 macOS 管理，不占用 JustSaid 模型下载。")
          Spacer(minLength: .zero)
        }
        .modifier(ModelsListRowFrame(isFirst: false))
        .runtimeAccessibilityIdentifier("settings.models.apple")
      }
      .modifier(ModelsListBox())
    }
    .runtimeAccessibilityIdentifier("settings.models")
    // 确认框开着时开始了录音或下载:收起它。
    .onChange(of: actionsLocked) { _, locked in
      if locked { removalCandidate = nil }
    }
  }

  @ViewBuilder
  fileprivate func modelRow(
    title: String,
    help: String,
    capabilityID: String,
    identifier: String,
    isFirst: Bool = false,
    isOptional: Bool = false,
    removalName: String? = nil,
    removalTitle: String? = nil,
    removalLead: String = ""
  ) -> some View {
    let snapshot = self.snapshot(capabilityID)
    // 删除只删这项能力独占的资产(共用的 Silero 留下),确认框里的体积也只算这几项。
    let removableBytes = removableDownloadBytes(capabilityID)
    let dialogTitle = removalTitle ?? "删除 \(removalName ?? title)？"
    let dialogMessage =
      "\(removalLead)需要时可重新下载 \(LocalModelByteDisplay.size(removableBytes))。"
    let running = runningPhase(capabilityID)
    let failure = preparationFailure(capabilityID)
    let needsAction = shouldShowDownload(snapshot)
    VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
      HStack(alignment: .center, spacing: Tokens.V1.Space.sm) {
        VStack(alignment: .leading, spacing: Tokens.V1.Space.s3xs) {
          Text(title)
            .font(Tokens.V1.Text.label.font)
            .foregroundStyle(Tokens.V1.Color.ink)
            .lineLimit(1)
          // 状态在前、大小在后；只给一个数：装好写占用，没装写要下载多少。
          HStack(spacing: .zero) {
            // 只有必需的 Qwen3-ASR 没装好才用 warn；可选模型没装是常态（ui-polish D-17）。
            Text(running.map(progressText) ?? statusText(snapshot))
              .foregroundStyle(
                needsAction && running == nil && snapshot?.required == true
                  ? Tokens.V1.Color.warn : Tokens.V1.Color.ink3)
            if isOptional {
              Text(" · 可选").foregroundStyle(Tokens.V1.Color.ink3)
            }
            if running == nil, let size = sizeText(snapshot) {
              Text(" · \(size)").foregroundStyle(Tokens.V1.Color.ink3)
            }
          }
          .font(Tokens.V1.Text.meta.font)
          .lineLimit(1)
        }
        .help(helpText(help, snapshot))
        Spacer(minLength: Tokens.V1.Space.xs)
        if running != nil {
          Button("取消") {
            HangSentinel.shared.note("models:settings:cancel:\(capabilityID)")
            manager.cancelActivePreparation()
          }
          .buttonStyle(.v1Quiet)
          .runtimeAccessibilityIdentifier("\(identifier).cancel")
        } else if failure == nil, needsAction {
          Button(actionTitle(snapshot)) { prepare(capabilityID) }
            .buttonStyle(.v1Outline)
          .fixedSize()
          .disabled(actionsLocked)
          .runtimeAccessibilityIdentifier(
            actionsLocked ? "\(identifier).download.disabled" : "\(identifier).download")
        }
        // 必需能力(Qwen)永远没有「删除」;可选能力装着(含需要更新、校验未通过)才有。
        if running == nil, shouldShowRemove(snapshot, removableBytes: removableBytes) {
          Button("删除") {
            HangSentinel.shared.note("models:settings:remove-request:\(capabilityID)")
            removalErrors[capabilityID] = nil
            removalCandidate = capabilityID
          }
          .buttonStyle(.v1DestructiveText)
          .fixedSize()
          .disabled(actionsLocked)
          .runtimeAccessibilityIdentifier(
            actionsLocked ? "\(identifier).delete.disabled" : "\(identifier).delete")
        }
      }
      if let running {
        progressBar(running)
          .runtimeAccessibilityIdentifier("\(identifier).progress")
      }
      if let (message, retryable) = failure {
        SettingsFormNote(
          ProModeSwitchState.failureText(
            message, hasInstalledModel: !isMissing(snapshot)),
          tone: .warn, isFirst: true
        ) {
          if retryable {
            Button("重试") { prepare(capabilityID) }
              .buttonStyle(.v1Outline)
              .disabled(actionsLocked)
              .runtimeAccessibilityIdentifier("\(identifier).retry")
          }
        }
        .runtimeAccessibilityIdentifier("\(identifier).failure")
      }
      if let removalError = removalErrors[capabilityID] {
        Text(removalError)
          .font(Tokens.V1.Text.meta.font)
          .foregroundStyle(Tokens.V1.Color.warn)
          .fixedSize(horizontal: false, vertical: true)
          .runtimeAccessibilityIdentifier("\(identifier).delete.error")
      }
    }
    .modifier(ModelsListRowFrame(isFirst: isFirst))
    .runtimeAccessibilityIdentifier(identifier)
    .modifier(removalDialog(capabilityID, title: dialogTitle, message: dialogMessage))
  }

  private func sizeText(_ snapshot: LocalModelCapabilitySnapshot?) -> String? {
    guard let snapshot else { return nil }
    switch snapshot.status {
    case .ready: return LocalModelByteDisplay.size(snapshot.installedBytes)
    case .missing, .updateRequired, .damaged:
      return "下载 \(LocalModelByteDisplay.size(snapshot.downloadBytes))"
    case .checking, .configurationFailed: return nil
    }
  }

  /// 原来写在画面上的说明与两个体积，悬停仍可查。
  private func helpText(_ help: String, _ snapshot: LocalModelCapabilitySnapshot?) -> String {
    ([help]
      + (snapshot.map {
        [
          "下载 \(LocalModelByteDisplay.size($0.downloadBytes))",
          "安装后约 \(LocalModelByteDisplay.size($0.installedBytes))",
        ]
      } ?? []))
      .joined(separator: " · ")
  }

  private func runningPhase(_ capabilityID: String) -> LocalModelPreparationPhase? {
    if case .running(let id, let phase) = manager.preparation, id == capabilityID { return phase }
    return nil
  }

  private func preparationFailure(_ capabilityID: String) -> (String, Bool)? {
    if case .failed(let id, _, let message, let retryable) = manager.preparation, id == capabilityID {
      return (message, retryable)
    }
    return nil
  }

  private func progressText(_ phase: LocalModelPreparationPhase) -> String {
    switch phase {
    case .preflightingSpace: return "正在检查空间"
    case .downloading(_, let received, let total):
      guard let total, total > 0 else { return "正在下载" }
      return "正在下载 \(Int(min(1, Double(received) / Double(total)) * 100))%"
    case .verifyingArchive, .inspectingArchive, .verifyingInstalledFiles: return "正在校验"
    case .extracting, .installing: return "正在安装"
    }
  }

  @ViewBuilder
  private func progressBar(_ phase: LocalModelPreparationPhase) -> some View {
    if case .downloading(_, let received, let total) = phase, let total, total > 0 {
      ProgressView(value: min(1, Double(received) / Double(total))).controlSize(.small)
    } else {
      ProgressView().progressViewStyle(.linear).controlSize(.small)
    }
  }
}

/// 模型删除确认框：默认按钮是「取消」，回车不能删掉模型（设计系统 README）。
struct ModelRemovalDialog: ViewModifier {
  let title: String
  let message: String
  @Binding var isPresented: Bool
  let confirm: () -> Void
  let cancel: () -> Void

  func body(content: Content) -> some View {
    content.confirmationDialog(title, isPresented: $isPresented, titleVisibility: .visible) {
      Button("删除", role: .destructive, action: confirm)
      Button("取消", role: .cancel, action: cancel)
        .keyboardShortcut(.defaultAction)
    } message: {
      Text(message)
    }
  }
}

/// 「本机模型」与「声纹管理」清单的一行：左边名称与副行，右边一列动作，行间细线。
struct ModelsListRowFrame: ViewModifier {
  let isFirst: Bool

  func body(content: Content) -> some View {
    content
      .padding(.horizontal, Tokens.V1.Space.sm)
      .padding(.vertical, Tokens.V1.Space.xs)
      .frame(minHeight: Tokens.V1.Size.settingsRow)
      .frame(maxWidth: .infinity, alignment: .leading)
      .overlay(alignment: .top) {
        if !isFirst {
          Rectangle().fill(Tokens.V1.Color.rule)
            .frame(height: Tokens.V1.Size.controlRuleWidth)
        }
      }
  }
}

/// 清单外框，与 `SettingsFormGroup` 在浮层里的框同一画法（浅井底、细边、radius-md）。
struct ModelsListBox: ViewModifier {
  func body(content: Content) -> some View {
    content
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(Tokens.V1.Color.paper2)
      .clipShape(RoundedRectangle(cornerRadius: Tokens.V1.Radius.md))
      .overlay {
        RoundedRectangle(cornerRadius: Tokens.V1.Radius.md)
          .strokeBorder(Tokens.V1.Color.rule, lineWidth: Tokens.V1.Size.controlRuleWidth)
      }
  }
}

/// 会中速记组里的「本机模型」一行。设计稿(`settings-models.html`)把它并进了这一组:
/// 它就是这个角色要用的东西,不是另一张卡。三个模型的清单收进浮层——
/// 装好之后你不会再看它,只会在没装的时候来一次。
public struct LocalModelsSettingsRow: View {
  @ObservedObject var manager: LocalModelAssetManager
  let isRecording: Bool
  private let onRemoved: (String) -> Void
  @State private var isManaging = false

  public init(
    manager: LocalModelAssetManager, isRecording: Bool = false,
    onRemoved: @escaping (String) -> Void = { _ in }
  ) {
    self.manager = manager
    self.isRecording = isRecording
    self.onRemoved = onRemoved
  }

  public var body: some View {
    VStack(spacing: .zero) {
      SettingsFormRow("本机模型", labelDetail: summary) {
        Button("管理…") { isManaging = true }
          .buttonStyle(.v1Outline)
          .runtimeAccessibilityIdentifier("settings.models.manage")
      }
      .runtimeAccessibilityIdentifier("settings.models")
      // 「有模型未安装」从按钮左边的小字挪到行下警示(ui-polish D-09);动作就是上面的「管理…」。
      if needsAttention {
        SettingsFormNote("有模型未安装", tone: .warn)
          .runtimeAccessibilityIdentifier("settings.models.needs-attention")
      }
    }
    // 浮层没有副题(ui-polish D-17)。
    .sheet(isPresented: $isManaging) {
      TrialSettingsSheets.models(
        card: LocalModelsSettingsCard(
          manager: manager, isRecording: isRecording, onRemoved: onRemoved),
        onDone: { isManaging = false })
    }
  }

  /// 一行说清「现在装了什么」。全装好就报已装的那个,有缺的就点名缺谁——只点必需的:
  /// 可选的 SenseVoice、Pro 没装是常态,不算缺,装好才进名单(Pro 不带「（1.7B）」)。
  private var summary: String {
    let entries: [(String, LocalModelCapabilitySnapshot?)] = [
      ("Qwen3-ASR", manager.snapshot(forCapabilityID: LocalModelKnownIDs.qwenLive)),
      ("Qwen3-ASR Pro", manager.snapshot(forCapabilityID: LocalModelKnownIDs.qwenLivePro)),
      ("SenseVoice-Small", manager.snapshot(forCapabilityID: LocalModelKnownIDs.sensevoiceLive)),
      ("区分发言人", manager.snapshot(forCapabilityID: LocalModelKnownIDs.speakerDiarization)),
    ]
    let ready = entries.filter { isReady($0.1) }.map(\.0)
    let missing = entries.filter { $0.1?.required == true && !isReady($0.1) }.map(\.0)
    if !missing.isEmpty {
      return "\(missing.joined(separator: "、")) 未安装"
    }
    if ready.isEmpty {
      return "检查中"
    }
    return "\(ready.joined(separator: "、")) 已安装"
  }

  /// 「有模型未安装」只数必需能力(按快照的 `required`):可选的 SenseVoice、Pro 没装或坏了
  /// 不催,它们在「管理…」里各自显示状态。
  private var needsAttention: Bool {
    manager.capabilityStates.values
      .filter(\.required)
      .contains { snapshot in
        switch snapshot.status {
        case .ready, .checking: return false
        default: return true
        }
      }
  }

  /// `.ready` 带关联值(revision/validatedFiles),只能模式匹配,不能 `==`。
  private func isReady(_ snapshot: LocalModelCapabilitySnapshot?) -> Bool {
    guard let snapshot else { return false }
    if case .ready = snapshot.status { return true }
    return false
  }
}
