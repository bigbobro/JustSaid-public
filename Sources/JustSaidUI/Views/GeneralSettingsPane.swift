import AppKit
import JustSaidCore
import SwiftUI

// 2026-08-20 批4 拆分:自 ProviderSettingsView.swift 机械迁出,零行为变更。
public struct GeneralSettingsPane: View {
  let settingsStore: ProviderSettingsStore?
  let nameAlertPreferences: NameAlertPreferencesStore?
  let appUpdates: AppUpdatesModel?
  let displayTimeZone: DisplayTimeZone?
  let meetingDetection: MeetingDetectionPreferencesStore?

  public init(
    settingsStore: ProviderSettingsStore? = nil,
    nameAlertPreferences: NameAlertPreferencesStore? = nil,
    appUpdates: AppUpdatesModel? = nil,
    displayTimeZone: DisplayTimeZone? = nil,
    meetingDetection: MeetingDetectionPreferencesStore? = nil
  ) {
    self.settingsStore = settingsStore
    self.nameAlertPreferences = nameAlertPreferences
    self.appUpdates = appUpdates
    self.displayTimeZone = displayTimeZone
    self.meetingDetection = meetingDetection
  }

  public var body: some View {
    SettingsPage {
      VStack(alignment: .leading, spacing: Tokens.V1.Space.lg) {
        AppearanceSettingsCard()
        GlobalHotkeySettingsCard()
        if let displayTimeZone {
          TimeZoneSettingsCard(displayTimeZone: displayTimeZone)
        }

        if let meetingDetection {
          MeetingDetectionSettingsCard(preferences: meetingDetection)
        }
        MicrophoneAECSettingsCard()
        MeetingQASettingsCard()
        AudioRetentionSettingsCard()
        if let appUpdates {
          AppUpdateSettingsCard(model: appUpdates)
        } else {
          SettingsFormGroup(
            "应用更新", hint: "从公开正式版获取新版本。"
          ) {
            SettingsFormRow("状态", isFirst: true) {
              Text("本地构建，应用内更新未启用")
                .font(Tokens.V1.Text.meta.font)
                .foregroundStyle(Tokens.V1.Color.ink3)
                .fixedSize(horizontal: false, vertical: true)
            }
          }
          .runtimeAccessibilityIdentifier("settings.app-updates.disabled")
        }
        DiagnosticsExportCard(settingsStore: settingsStore)
      }
    }
    .runtimeAccessibilityIdentifier("settings.general")
  }
}

/// 渠道编辑器 sheet 的请求:nil 渠道 = 新建。

// MARK: - 外观

private struct AppearanceSettingsCard: View {
  @AppStorage(AppAppearance.defaultsKey) private var appearanceRawValue =
    AppAppearance.system.rawValue
  // 阅读缩放是全局持久化的(justsaid.textScale),按性质就该和外观在一起。
  // 会中顶栏那颗留着:那是读的时候临时调,这里是你会去找它的地方
  // (macOS 自己也是两处:设置里有字号,控制中心也能调)。
  @AppStorage(TextScale.defaultsKey) private var textScaleRawValue = TextScale.standard.rawValue

  var body: some View {
    SettingsFormGroup("外观") {
      SettingsFormRow("界面", labelDetail: "跟随系统，或为 JustSaid 单独选择。", isFirst: true) {
        V1SegmentedPicker(
          "外观", selection: $appearanceRawValue,
          options: AppAppearance.allCases.map { .init($0.rawValue, $0.displayName) }
        )
        .fixedSize()
        .runtimeAccessibilityIdentifier("settings.appearance.picker")
      }
      // 只缩放会议正文(转写、纪要),首页与列表按设计系统的字阶不动,标签照实写(owner 2026-09-22)。
      SettingsFormRow("字号", labelDetail: "只调整转写与纪要的正文。") {
        V1SegmentedPicker(
          "字号", selection: $textScaleRawValue,
          options: TextScale.allCases.map { .init($0.rawValue, $0.displayName) }
        )
        .fixedSize()
        .runtimeAccessibilityIdentifier("settings.text-scale.picker")
      }
    }
    .runtimeAccessibilityIdentifier("settings.appearance")
  }
}

// MARK: - 会议检测提醒

private struct MeetingDetectionSettingsCard: View {
  @ObservedObject var preferences: MeetingDetectionPreferencesStore

  var body: some View {
    SettingsFormGroup(
      "会议检测提醒", hint: "别的 App 开始通话时提醒你开始记录，通话结束时提醒你结束。检测只在这台 Mac 上进行。"
    ) {
      SettingsFormRow("检测通话", isFirst: true) {
        Toggle(
          "检测通话",
          isOn: Binding(get: { preferences.isEnabled }, set: { preferences.setEnabled($0) })
        )
        .toggleStyle(.v1Switch)
        .labelsHidden()
        .runtimeAccessibilityIdentifier("settings.meeting-detection.enabled")
      }
      SettingsFormRow("不再提醒的 App") {
        if preferences.excludedList.isEmpty {
          Text("没有")
            .font(Tokens.V1.Text.meta.font)
            .foregroundStyle(Tokens.V1.Color.ink3)
            .runtimeAccessibilityIdentifier("settings.meeting-detection.excluded-empty")
        } else {
          VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
            ForEach(preferences.excludedList) { app in
              HStack(spacing: Tokens.V1.Space.sm) {
                Text(app.name)
                  .font(Tokens.V1.Text.body.font)
                  .foregroundStyle(Tokens.V1.Color.ink)
                  .lineLimit(1)
                  .truncationMode(.tail)
                Spacer(minLength: Tokens.V1.Space.sm)
                Button("移除") { preferences.removeExclusion(key: app.key) }
                  .buttonStyle(.v1Quiet)
                  .runtimeAccessibilityIdentifier("settings.meeting-detection.remove")
              }
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
    }
    .runtimeAccessibilityIdentifier("settings.meeting-detection")
  }
}

// MARK: - 麦克风回声消除（AEC / VPIO）

private struct MicrophoneAECSettingsCard: View {
  // 默认值必须与 `MicrophoneAECSettings.isEnabled` 的键缺失分支一致(默认关),
  // 否则 UI 显示与实际采集路由打架。
  @AppStorage(MicrophoneAECSettings.defaultsKey) private var aecEnabled = false

  var body: some View {
    // 只有一行的组不写组说明(ui-polish D-07)。
    SettingsFormGroup("麦克风采集") {
      // 「实验」是类型,挂在标题后面的小标签上,不写进说明位,也不并进标签文字——
      // 「回声消除（实验性功能）」会折成两行,那正是 owner 一开始就指出的毛病(2026-09-21)。
      SettingsFormRow("回声消除", tag: "实验", isFirst: true) {
        Toggle("回声消除", isOn: $aecEnabled)
          .toggleStyle(.v1Switch)
          .labelsHidden()
          .help("开了它，别的会议软件里对方可能听不到你")
          .runtimeAccessibilityIdentifier("settings.microphone-aec")
      }

    }
    .runtimeAccessibilityIdentifier("settings.microphone")
  }
}

// MARK: - 音频保留期

@MainActor
final class AudioRetentionSelection: ObservableObject {
  private let meetingsRoot: URL
  private let diagnosticsRoot: URL
  private var task: Task<Void, Never>?
  weak var anchor: NSView?
  var window: NSWindow? { anchor?.window }
  private var alert: NSAlert?
  private let present: @MainActor (NSAlert, NSWindow) async -> NSApplication.ModalResponse
  @Published private(set) var busy = false

  init(meetingsRoot: URL = MeetingStore.defaultRootDirectory(),
    diagnosticsRoot: URL = DiagnosticEventLedger.defaultRootDirectory(),
    present: @escaping @MainActor (NSAlert, NSWindow) async -> NSApplication.ModalResponse = {
      await $0.beginSheetModal(for: $1)
    }
  ) {
    self.meetingsRoot = meetingsRoot
    self.diagnosticsRoot = diagnosticsRoot
    self.present = present
  }

  func cancel() {
    task?.cancel()
    if let sheet = alert?.window, let parent = sheet.sheetParent {
      parent.endSheet(sheet, returnCode: .cancel)
    }
  }

  // 与会议列表展示同一时区。按截止时刻取偏移，区分夏令时回拨时的两个同名小时。
  static func cutoffText(_ cutoff: Date) -> String {
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.timeZone = SystemTimeZone.current
    format.dateFormat = "yyyy-MM-dd HH:mm（'UTC'xxx）"
    return format.string(from: cutoff)
  }

  func choose(_ policy: AudioRetentionPolicy) {
    guard !busy, policy != AudioRetentionPolicy.current(), let window, window.isVisible else { return }
    let change = AudioRetentionScheduler.shared.change(to: policy)
    let prompt = NSAlert()
    prompt.messageText = policy == .never ? "改为不删除录音？" : "改为\(policy.displayName)？"
    prompt.addButton(withTitle: "取消")
    if let cutoff = change.cutoff {
      prompt.alertStyle = .warning
      prompt.informativeText = "将删除 \(Self.cutoffText(cutoff))前开始且已有完整转写的会议录音。删除无法撤销，转写和纪要会保留。今后按此期限自动清理。"
      prompt.addButton(withTitle: "删除并应用").hasDestructiveAction = true
    } else {
      prompt.alertStyle = .informational
      prompt.informativeText = "将停止自动清理录音。"
      prompt.addButton(withTitle: "应用")
    }
    busy = true
    task = Task {
      defer {
        alert = nil
        busy = false
        task = nil
      }
      guard !Task.isCancelled, window.isVisible else { return }
      alert = prompt
      let response = await present(prompt, window)
      guard response == .alertSecondButtonReturn, !Task.isCancelled, window.isVisible else { return }
      AudioRetentionScheduler.shared.apply(change, meetingsRoot: meetingsRoot, diagnosticsRoot: diagnosticsRoot)
    }
  }
}

// 按点击时的实际归属取窗口，视图创建时可能还没有挂到窗口。
private struct RetentionAnchor: NSViewRepresentable {
  let selection: AudioRetentionSelection

  func makeNSView(context: Context) -> NSView {
    let view = NSView()
    selection.anchor = view
    return view
  }

  func updateNSView(_ view: NSView, context: Context) {}
}

struct AudioRetentionSettingsCard: View {
  @StateObject var selection = AudioRetentionSelection()
  @AppStorage(AudioRetentionPolicy.defaultsKey) private var policyRaw =
    AudioRetentionPolicy.never.rawValue

  var body: some View {
    // 在卡片本身读取，避免嵌套表单复用旧的标签。
    let current = AudioRetentionPolicy(rawValue: policyRaw) ?? .never
    let busy = selection.busy
    SettingsFormGroup(
      "音频保留期", hint: "到期删除已有完整转写会议的录音，转写和纪要留下。"
    ) {
      SettingsFormRow("保留录音", isFirst: true) {
        V1Dropdown(value: current.displayName, identifier: "settings.audio-retention.picker") {
          ForEach(AudioRetentionPolicy.allCases) { policy in
            Button(policy.displayName) { selection.choose(policy) }
          }
        }
        .frame(width: Tokens.V1.Size.settingsModelField)
        .disabled(busy)
      }
    }
    .background(RetentionAnchor(selection: selection))
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { note in
      if note.object as? NSWindow === selection.window { selection.cancel() }
    }
    .onDisappear { selection.cancel() }
    .runtimeAccessibilityIdentifier("settings.audio-retention")
  }
}

// MARK: - 全局热键(标记重点 / 闲聊 / 暂停麦克风)

private struct GlobalHotkeySettingsCard: View {
  @ObservedObject private var manager = GlobalHotkeyManager.shared

  var body: some View {
    SettingsFormGroup(
      "全局热键", hint: "录制中，在其他应用前台也能用。"
    ) {
      ForEach(Array(GlobalHotkeyAction.allCases.enumerated()), id: \.element) { index, action in
        GlobalHotkeyRow(action: action, manager: manager, isFirst: index == 0)
      }
    }
    .runtimeAccessibilityIdentifier("settings.global-hotkeys")
    .onDisappear {
      manager.cancelCapture()
    }
  }
}

private struct GlobalHotkeyRow: View {
  let action: GlobalHotkeyAction
  @ObservedObject var manager: GlobalHotkeyManager
  var isFirst = false

  private var isCapturingThis: Bool { manager.capturingAction == action }
  private var chord: MarkHotkeyChord { manager.configuration(for: action) }

  var body: some View {
    // 没改过键时,原来同一件事说四遍:标签下「默认 ⌥⌘M」、键帽「⌥⌘M」、
    // 「点击改键」、还有一颗「恢复默认」。「默认 X」只在**你改过**之后才有信息
    // (它回答「本来是什么」);没改过时它和键帽一字不差(owner 2026-09-21)。
    SettingsFormRow(
      action.title,
      labelDetail: chord == action.defaultChord ? nil : "默认 \(action.defaultLabel)",
      isFirst: isFirst
    ) {
      HStack(spacing: Tokens.V1.Space.sm) {
        Button {
          if isCapturingThis {
            manager.cancelCapture()
          } else {
            manager.beginCapture(action)
          }
        } label: {
          Text(isCapturingThis ? "按下新的组合键…" : (chord.isEnabled ? chord.displayLabel : "已停用"))
            .font(Tokens.V1.Text.body.font.monospaced())
            .foregroundStyle(isCapturingThis ? Tokens.V1.Color.accent : Tokens.V1.Color.ink2)
            .fixedSize()
            .frame(minWidth: Tokens.V1.Size.settingsLabel - Tokens.V1.Space.sm * 2)
        }
        .buttonStyle(.v1Outline)
        .runtimeAccessibilityIdentifier("\(action.accessibilityPrefix).keycap")
        .help(chord.isEnabled ? "点击改键" : "点击设置快捷键")
        .runtimeAccessibilityIdentifier("\(action.accessibilityPrefix).recorder")

        Menu {
          Button("恢复默认") { manager.restoreDefault(action) }
            .disabled(chord == action.defaultChord)
            .runtimeAccessibilityIdentifier("\(action.accessibilityPrefix).restore")
          Button("停用") { manager.disable(action) }
            .disabled(!chord.isEnabled)
            .runtimeAccessibilityIdentifier("\(action.accessibilityPrefix).disable")
        } label: {
          Image(systemName: "ellipsis")
            .frame(width: Tokens.V1.Space.sm)
        }
        .menuStyle(.button).menuIndicator(.hidden)
        .buttonStyle(.v1Outline)
        .accessibilityLabel("\(action.title)选项")
        .runtimeAccessibilityIdentifier("\(action.accessibilityPrefix).menu")
      }

      if isCapturingThis, let hint = manager.captureHint {
        Text(hint)
          .font(.system(size: Tokens.V1.Text.meta.size))
          .foregroundStyle(Tokens.V1.Color.warn)
          .fixedSize(horizontal: false, vertical: true)
      }

      if let status = manager.statusMessage(for: action) {
        Group {
          if manager.statusIsError(for: action) {
            HintText(text: status)
          } else {
            Text(status)
              .font(.system(size: Tokens.V1.Text.meta.size))
              .foregroundStyle(Tokens.V1.Color.ink3)
          }
        }
        .fixedSize(horizontal: false, vertical: true)
        .runtimeAccessibilityIdentifier("\(action.accessibilityPrefix).status")
      }
    }
    .runtimeAccessibilityIdentifier(action.accessibilityPrefix)
  }
}

// MARK: - 诊断包

private struct DiagnosticsExportCard: View {
  let settingsStore: ProviderSettingsStore?
  @StateObject private var diagnostics = RecoveryDiagnosticsModel()

  var body: some View {
    SettingsFormGroup("诊断", hint: "导出诊断包，帮助定位问题。") {
      // 必须包在标准行里:裸按钮直接进组卡会贴着卡片左沿,读成「按钮粘在一根空长条上」。
      SettingsFormRow("诊断包", labelDetail: "不含会议内容与密钥。", isFirst: true) {
        Button(diagnostics.isExporting ? "正在收集诊断资料" : "导出…") {
          let services = LLMRecoveryServices(settings: settingsStore, navigate: { _ in })
          diagnostics.chooseDestination(paths: nil, settings: services.safeSettings, advice: nil)
        }
        .buttonStyle(.v1Outline)
        .disabled(diagnostics.isExporting)
        .help("包内只有哨兵日志、构建标识、设置快照（不读取密钥，地址与标识只留指纹）和本机系统信息。")
        .runtimeAccessibilityIdentifier("settings.diagnostics-export")
        // 导出结果贴在按钮旁边,不另起一行:它是这次点击的回执,不是一条常驻状态。
        // 行内容是横排,路径与附注必须并成一段文字,拆成多个 Text 会排成并列的几栏。
        if let result = diagnostics.result {
          Text(
            (["已导出到 \(result.url.path)。请将此诊断包发送给 JustSaid 开发者。"] + result.notes)
              .joined(separator: "\n")
          )
          .font(Tokens.V1.Text.meta.font)
          .foregroundStyle(Tokens.V1.Color.ink3)
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
          .runtimeAccessibilityIdentifier("settings.diagnostics-export.status")
          Button("在 Finder 中显示") { diagnostics.reveal() }.buttonStyle(.v1Quiet)
        }
        if let failure = diagnostics.failure {
          Text(failure)
            .font(Tokens.V1.Text.meta.font)
            .foregroundStyle(Tokens.V1.Color.warn)
            .fixedSize(horizontal: false, vertical: true)
            .runtimeAccessibilityIdentifier("settings.diagnostics-export.status")
        }
      }
    }
    .runtimeAccessibilityIdentifier("settings.diagnostics")
  }
}
