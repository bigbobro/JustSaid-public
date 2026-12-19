import Foundation
import JustSaidCore
import SwiftUI

/// 会中速记组里「转写引擎」下一行「Pro 模式」(PR-10)。各态与点开关做什么由 `ProModeSwitchState` 定,
/// 这里只负责画与执行。下载与校验都在这一行里发生,不跳转、不弹窗;离开设置页不打断下载。
public struct ProModeSettingsRow: View {
  @ObservedObject var manager: LocalModelAssetManager
  @ObservedObject var settingsStore: ProviderSettingsStore
  let isRecording: Bool
  let memoryGB: Int

  public init(
    manager: LocalModelAssetManager,
    settingsStore: ProviderSettingsStore,
    isRecording: Bool,
    memoryGB: Int = ProModeSwitchState.memoryGB(
      physicalMemory: ProcessInfo.processInfo.physicalMemory)
  ) {
    self.manager = manager
    self.settingsStore = settingsStore
    self.isRecording = isRecording
    self.memoryGB = memoryGB
  }

  public var body: some View {
    ModelSwitchSettingsRow(
      manager: manager, kind: .pro, wording: .pro(memoryGB: memoryGB),
      intent: settingsStore.liveProModeEnabled, isRecording: isRecording,
      setIntent: { settingsStore.setLiveProMode($0) })
  }
}

/// 会中速记组里 Pro 下面一行「区分发言人」(local-speaker-diarization 票 06)。行样式、各态和点开关做什么
/// 都照「Pro 模式」那一行,只换名字和三句小字;开关记在 `speakerDiarizationEnabled`,默认关。
public struct SpeakerDiarizationSettingsRow: View {
  @ObservedObject var manager: LocalModelAssetManager
  @ObservedObject var settingsStore: ProviderSettingsStore
  let isRecording: Bool

  public init(
    manager: LocalModelAssetManager, settingsStore: ProviderSettingsStore, isRecording: Bool
  ) {
    self.manager = manager
    self.settingsStore = settingsStore
    self.isRecording = isRecording
  }

  public var body: some View {
    ModelSwitchSettingsRow(
      manager: manager, kind: .speakerDiarization,
      wording: .speakerDiarization(
        downloadBytes: manager.snapshot(
          forCapabilityID: LocalModelKnownIDs.speakerDiarization)?.downloadBytes ?? 0),
      intent: settingsStore.speakerDiarizationEnabled, isRecording: isRecording,
      setIntent: { settingsStore.setSpeakerDiarization($0) })
  }
}

/// 「一个可选本机模型加一个开关」的设置行属于哪一项:名字、能力、标识前缀。
public enum ModelSwitchRowKind: Sendable {
  case pro
  case speakerDiarization

  public var title: String {
    switch self {
    case .pro: return "Pro 模式"
    case .speakerDiarization: return "区分发言人"
    }
  }

  var capabilityID: String {
    switch self {
    case .pro: return LocalModelKnownIDs.qwenLivePro
    case .speakerDiarization: return LocalModelKnownIDs.speakerDiarization
    }
  }

  /// 无障碍标识与卡死哨兵用的短名。
  var key: String {
    switch self {
    case .pro: return "pro-mode"
    case .speakerDiarization: return "speaker-diarization"
    }
  }
}

/// 把模型管理器和开关记的选择投影成 `ProModeSwitchState`,执行点开关与「取消」。
private struct ModelSwitchSettingsRow: View {
  @ObservedObject var manager: LocalModelAssetManager
  let kind: ModelSwitchRowKind
  let wording: ProModeSwitchState.Wording
  let intent: Bool
  let isRecording: Bool
  let setIntent: (Bool) -> Void

  private var state: ProModeSwitchState {
    let job = ProModeSwitchState.job(
      from: manager.preparation, proCapabilityID: kind.capabilityID)
    var otherJobRunning = manager.isBusy
    if case .downloading = job { otherJobRunning = false }
    return ProModeSwitchState(
      .init(
        intent: intent,
        proStatus: manager.snapshot(forCapabilityID: kind.capabilityID)?.status,
        job: job,
        otherJobRunning: otherJobRunning,
        isRecording: isRecording),
      wording: wording)
  }

  var body: some View {
    ModelSwitchRowContent(
      kind: kind, state: state, onToggle: toggle, onCancel: cancel, onPrepare: prepare
    )
    // 失败说明在下一次切换或离开页面时消失。
    .onDisappear { manager.dismissPreparationFailure(capabilityID: kind.capabilityID) }
  }

  private func toggle(_ action: ProModeSwitchState.ToggleAction) {
    manager.dismissPreparationFailure(capabilityID: kind.capabilityID)
    switch action {
    case .enable, .enableJoiningDownload:
      setIntent(true)
    case .enableAndDownload:
      setIntent(true)
      HangSentinel.shared.note("models:settings:\(kind.key):download")
      Task { await manager.prepare(capabilityID: kind.capabilityID) }
    case .disable:
      setIntent(false)
    }
  }

  /// 「修复」与模型已在时的「重试」:只重新下载这项模型,不动开关记的选择。
  private func prepare() {
    manager.dismissPreparationFailure(capabilityID: kind.capabilityID)
    HangSentinel.shared.note("models:settings:\(kind.key):prepare")
    Task { await manager.prepare(capabilityID: kind.capabilityID) }
  }

  /// 取消:开关回关,小字回到关着的那句,不出提示。已下部分由下载器保留,下次接着下。
  private func cancel() {
    HangSentinel.shared.note("models:settings:\(kind.key):cancel")
    manager.cancelActivePreparation()
    setIntent(false)
  }
}

/// 开关行本身,只按 `ProModeSwitchState` 画。public 是为了截图装置不起模型管理器也能逐态摆出来。
public struct ModelSwitchRowContent: View {
  let kind: ModelSwitchRowKind
  let state: ProModeSwitchState
  let onToggle: (ProModeSwitchState.ToggleAction) -> Void
  let onCancel: () -> Void
  /// 重新下载这项模型(「修复」,以及模型已在时的「重试」)。
  let onPrepare: () -> Void
  @Environment(\.settingsCardLayout) private var cardLayout

  public init(
    kind: ModelSwitchRowKind, state: ProModeSwitchState,
    onToggle: @escaping (ProModeSwitchState.ToggleAction) -> Void = { _ in },
    onCancel: @escaping () -> Void = {},
    onPrepare: @escaping () -> Void = {}
  ) {
    self.kind = kind
    self.state = state
    self.onToggle = onToggle
    self.onCancel = onCancel
    self.onPrepare = onPrepare
  }

  /// 下载失败后的「重试」:模型没装时就是再点一次开关(打开并下载),同 docs/features/live-pro-mode/prd.md「再点开关就是重试」;
  /// 模型已在(修复失败)时只重新下载。
  private func retry() {
    if state.toggleAction == .enableAndDownload {
      onToggle(.enableAndDownload)
    } else {
      onPrepare()
    }
  }

  public var body: some View {
    let id = "settings.\(kind.key)"
    VStack(alignment: .leading, spacing: .zero) {
      SettingsFormRow(kind.title, labelDetail: state.labelDetail) {
        if state.showsCancel {
          Button("取消") { onCancel() }
            .buttonStyle(.v1Quiet)
            .runtimeAccessibilityIdentifier("\(id).cancel")
        }
        Toggle(
          kind.title,
          isOn: Binding(
            get: { state.isOn },
            set: { _ in if let action = state.toggleAction { onToggle(action) } })
        )
        .toggleStyle(.v1Switch)
        .labelsHidden()
        .disabled(!state.isEnabled)
        .runtimeAccessibilityIdentifier(state.isEnabled ? "\(id).switch" : "\(id).switch.disabled")
      }
      if state.showsProgress {
        // 同首页「正在准备本机模型」那条:知道总量画确定进度,不知道画不定进度;不显示百分比。
        SettingsProgressBar(fraction: state.progress)
          .padding(.horizontal, cardLayout ? Tokens.V1.Space.md : Tokens.V1.Space.sm)
          .padding(.bottom, Tokens.V1.Space.xs)
          .runtimeAccessibilityIdentifier("\(id).progress")
      }
      // 行下警示,右端一颗描边动作(ui-polish D-09、D-16)。
      if let note = state.failureNote {
        SettingsFormNote(note, tone: .warn) {
          Button("重试", action: retry)
            .buttonStyle(.v1Outline)
            .disabled(state.toggleAction == nil)
            .runtimeAccessibilityIdentifier("\(id).retry")
        }
        .runtimeAccessibilityIdentifier("\(id).failure")
      } else if state.showsNeedsRepair {
        SettingsFormNote(ProModeSwitchState.needsRepairText, tone: .warn) {
          Button("修复", action: onPrepare)
            .buttonStyle(.v1Outline)
            .disabled(!state.canRepair)
            .runtimeAccessibilityIdentifier("\(id).repair")
        }
        .runtimeAccessibilityIdentifier("\(id).needs-repair")
      }
    }
    .runtimeAccessibilityIdentifier(id)
    .runtimeAccessibilityIdentifier(
      "\(id).state.\(state.phase.rawValue).\(state.isOn ? "on" : "off")"
    )
  }
}

/// 会中 Pro 模式那一句(PR-10):中性级,不自动收起,散会消失。
/// 「Pro 模型需要修复」那句跟一颗文字动作「去设置」,打开设置 › 模型与服务(ui-polish A-20);
/// 「已改用标准识别继续」没有按钮。public 是为了截图装置把它和其他提示摆在一起。
public struct ProModeNotice: View {
  public static let needsRepairText = "本场使用标准识别：Pro 模型需要修复"
  public static let fellBackText = "已改用标准识别继续"

  let fellBack: Bool
  let onOpenSettings: (() -> Void)?

  public init(fellBack: Bool, onOpenSettings: (() -> Void)? = nil) {
    self.fellBack = fellBack
    self.onOpenSettings = onOpenSettings
  }

  public var body: some View {
    HintBanner(
      systemImage: "info.circle",
      text: fellBack ? Self.fellBackText : Self.needsRepairText
    ) {
      if !fellBack, let onOpenSettings {
        // 和其他提示条的动作同一种:文字动作、加粗,中性级用墨青(同语言错配「本场改用英语」)。
        Button("去设置", action: onOpenSettings)
          .buttonStyle(.textAction)
          .fontWeight(.semibold)
          .foregroundStyle(Tokens.V1.Color.accent)
          .runtimeAccessibilityIdentifier("banner.pro-standard-needs-repair.open-settings")
      }
    }
    .runtimeAccessibilityIdentifier(
      fellBack ? "banner.pro-fell-back" : "banner.pro-standard-needs-repair")
  }
}
