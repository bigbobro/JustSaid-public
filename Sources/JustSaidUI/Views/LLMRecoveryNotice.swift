import AppKit
import JustSaidCore
import SwiftUI

public struct RecoverySettingsRequest: Equatable, Identifiable {
  public let id = UUID()
  public let context: LLMFailureContext
  public let action: LLMRecoveryAdvice.Action
  public init(context: LLMFailureContext, action: LLMRecoveryAdvice.Action) {
    self.context = context
    self.action = action
  }
}

@MainActor
public struct LLMRecoveryServices {
  public let settings: ProviderSettingsStore?
  public let navigate: (RecoverySettingsRequest) -> Void
  private let defaults: UserDefaults
  public init(
    settings: ProviderSettingsStore?, defaults: UserDefaults = .standard,
    navigate: @escaping (RecoverySettingsRequest) -> Void
  ) {
    self.settings = settings
    self.navigate = navigate
    self.defaults = defaults
  }
  public var safeSettings: String {
    guard let settings else { return "设置快照不可用；未读取密钥。" }
    return DiagnosticsSettingsSnapshot.render(store: settings, defaults: defaults)
  }
}
private struct LLMRecoveryServicesKey: EnvironmentKey {
  static let defaultValue: LLMRecoveryServices? = nil
}
extension EnvironmentValues {
  public var llmRecoveryServices: LLMRecoveryServices? {
    get { self[LLMRecoveryServicesKey.self] }
    set { self[LLMRecoveryServicesKey.self] = newValue }
  }
}

/// Identity includes the failure and meeting. An old export can finish in its old model,
/// but can never publish its ZIP next to a new failure or another meeting.
public struct LLMRecoveryNotice: View {
  public let advice: LLMRecoveryAdvice
  public var paths: MeetingPaths?
  public var recovering: String?
  public var affectedArea: String?
  public var retry: (() -> Void)?
  var retryDisabled = false
  /// 给了名字，又原因不明、现在能重试：条上只放重试，导出诊断包留在详情里。
  var retryTitle: String?
  var returnToChinese: (() -> Void)?
  private let diagnostics: RecoveryDiagnosticsModel?

  public init(
    advice: LLMRecoveryAdvice, paths: MeetingPaths? = nil, recovering: String? = nil,
    affectedArea: String? = nil, retry: (() -> Void)? = nil,
    retryDisabled: Bool = false, retryTitle: String? = nil, returnToChinese: (() -> Void)? = nil,
    diagnostics: RecoveryDiagnosticsModel? = nil
  ) {
    self.advice = advice
    self.paths = paths
    self.recovering = recovering
    self.affectedArea = affectedArea
    self.retry = retry
    self.retryDisabled = retryDisabled
    self.retryTitle = retryTitle
    self.returnToChinese = returnToChinese
    self.diagnostics = diagnostics
  }

  public var body: some View {
    RecoveryNoticeContents(
      advice: advice, paths: paths, recovering: recovering, affectedArea: affectedArea,
      retry: retry, retryDisabled: retryDisabled, retryTitle: retryTitle,
      returnToChinese: returnToChinese, diagnostics: diagnostics
    )
    .id(PresentationIdentity(advice: advice, directory: paths?.directory))
  }

  private struct PresentationIdentity: Hashable {
    let advice: LLMRecoveryAdvice
    let directory: URL?
  }
}

/// Every LLM surface uses this small notice and the same actual export flow.
private struct RecoveryNoticeContents: View {
  public let advice: LLMRecoveryAdvice
  public var paths: MeetingPaths?
  public var recovering: String?
  public var affectedArea: String?
  public var retry: (() -> Void)?
  var retryDisabled = false
  /// 给了名字，又原因不明、现在能重试：条上只放重试，导出诊断包留在详情里。
  var retryTitle: String?
  var returnToChinese: (() -> Void)?
  @Environment(\.llmRecoveryServices) private var services
  @State private var showsDetails = false
  @State private var showsSupportText = false
  @State private var copied = false
  @StateObject private var diagnostics: RecoveryDiagnosticsModel

  public init(
    advice: LLMRecoveryAdvice, paths: MeetingPaths? = nil, recovering: String? = nil,
    affectedArea: String? = nil, retry: (() -> Void)? = nil,
    retryDisabled: Bool = false, retryTitle: String? = nil, returnToChinese: (() -> Void)? = nil,
    diagnostics: RecoveryDiagnosticsModel? = nil
  ) {
    self.advice = advice
    self.paths = paths
    self.recovering = recovering
    self.affectedArea = affectedArea
    self.retry = retry
    self.retryDisabled = retryDisabled
    self.retryTitle = retryTitle
    self.returnToChinese = returnToChinese
    _diagnostics = StateObject(wrappedValue: diagnostics ?? RecoveryDiagnosticsModel())
  }

  private var version: String { ProviderSettingsView.buildLabel }
  private var supportText: String {
    advice.supportText(version: version) + (diagnostics.failure.map { "\n导出结果：\($0)" } ?? "")
  }
  private var settings: String { services?.safeSettings ?? "设置快照不可用；未读取密钥。" }

  private var retriesInline: Bool {
    retryTitle != nil && retry != nil && !retryDisabled && recovering == nil && advice.retryMessage != nil
  }
  private var message: String {
    if let recovering { return recovering }
    if advice.cause == .authentication { return "密钥没通过渠道验证" }
    return (retriesInline ? advice.retryMessage : nil) ?? advice.message
  }

  private var steps: [String] {
    retriesInline ? ["先重试；仍失败，再导出诊断包。"] + advice.steps.dropFirst() : advice.steps
  }

  private var isMeetingQA: Bool { advice.context.feature == .meetingQA }

  @ViewBuilder
  private func actions<Content: View>(@ViewBuilder _ buttons: () -> Content) -> some View {
    if isMeetingQA {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: Tokens.V1.Space.xs, content: buttons).fixedSize()
        VStack(alignment: .leading, spacing: Tokens.V1.Space.xs, content: buttons)
      }
    } else {
      buttons()
    }
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      NoticeShell(
        level: .warn, systemImage: "exclamationmark.triangle",
        text:
          "\(affectedArea ?? advice.context.feature.title) · \(message)",
        density: isMeetingQA ? .compact : .regular, actionsBelowText: isMeetingQA
      ) {
        actions {
          if retriesInline, let retryTitle, let retry {
            Button(retryTitle, action: retry)
              .buttonStyle(.v1Outline)
              .runtimeAccessibilityIdentifier("recovery.retry")
          } else if recovering == nil, advice.action != .retry || retry != nil {
            Button(advice.actionTitle) { perform(advice.action) }
              .buttonStyle(.v1Outline)
              .disabled(diagnostics.isExporting || (advice.action == .retry && retryDisabled))
              .runtimeAccessibilityIdentifier("recovery.primary.\(advice.action.rawValue)")
          }
          if let returnToChinese {
            Button("回到最新中文版", action: returnToChinese)
              .buttonStyle(.v1Quiet)
              .runtimeAccessibilityIdentifier("meeting.version.latest")
          }
          Button("查看详情") { showsDetails.toggle() }
            .buttonStyle(.v1Quiet)
            .runtimeAccessibilityIdentifier("recovery.details")
        }
      }
      // 展开的内容都和条内文字同一左缘。
      Group {
        if showsDetails {
          VStack(alignment: .leading, spacing: Tokens.V1.Space.sm) {
            ForEach(steps, id: \.self) {
              Text($0).fixedSize(horizontal: false, vertical: true)
                .runtimeAccessibilityIdentifier("recovery.step", probeLabel: $0)
            }
            if advice.channelIssue, services != nil {
              Button("修改渠道设置") { perform(.editKey) }.buttonStyle(.v1Quiet)
            }
            if let retry, advice.action != .retry, !retriesInline {
              Button("重试…", action: retry).buttonStyle(.v1Quiet)
                .disabled(retryDisabled)
                .runtimeAccessibilityIdentifier("recovery.retry")
            }
            Button(showsSupportText ? "收起排查信息" : "查看排查信息") { showsSupportText.toggle() }
              .buttonStyle(.v1Quiet)
            if showsSupportText {
              Text(supportText).textSelection(.enabled).font(Tokens.V1.Text.meta.font)
            }
            HStack {
              actions {
                Button(copied ? "已复制" : advice.channelIssue ? "复制渠道排查信息" : "复制排查信息") { copy() }
                  .buttonStyle(.v1Outline).runtimeAccessibilityIdentifier("recovery.copy")
                Button("导出诊断包") { perform(.exportDiagnostics) }.buttonStyle(.v1Quiet)
                  .disabled(diagnostics.isExporting)
              }
            }
          }
          .padding(.vertical, Tokens.V1.Space.xs)
          .font(Tokens.V1.Text.body.font)
        }
        if diagnostics.isExporting {
          HStack {
            ProgressView().controlSize(.small)
            Text("正在收集诊断资料")
          }
          .runtimeAccessibilityIdentifier("recovery.export.running")
        }
        if let result = diagnostics.result {
          Text("已导出到 \(result.url.path)。请将此诊断包发送给 JustSaid 开发者。")
            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
          ForEach(result.notes, id: \.self) { Text($0).fixedSize(horizontal: false, vertical: true) }
          Button("在 Finder 中显示") { diagnostics.reveal() }.buttonStyle(.v1Quiet)
            .runtimeAccessibilityIdentifier("recovery.export.reveal")
        }
        if let failure = diagnostics.failure {
          Text(failure).foregroundStyle(Tokens.V1.Color.warn)
          HStack {
            actions {
              Button(diagnostics.canExportGlobal ? "导出全局诊断" : "重新选择保存位置") {
                diagnostics.chooseDestination(
                  paths: diagnostics.canExportGlobal ? nil : paths, settings: settings, advice: advice)
              }.buttonStyle(.v1Outline)
              // 详情里已经有这一颗。
              if !showsDetails { Button("复制排查信息") { copy() }.buttonStyle(.v1Quiet) }
            }
          }
        }
      }
      .padding(.leading, isMeetingQA ? Tokens.V1.Space.xl : NoticeMetrics.textInset)
      .padding(.trailing, Tokens.V1.Space.sm)
    }
    .font(Tokens.V1.Text.meta.font)
    .foregroundStyle(Tokens.V1.Color.ink)
    .runtimeAccessibilityIdentifier("recovery.notice.\(advice.cause.rawValue)")
  }

  private func copy() {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(supportText, forType: .string)
    copied = true
  }
  private func perform(_ action: LLMRecoveryAdvice.Action) {
    switch action {
    case .retry: retry?()
    case .steps: showsDetails = true
    case .exportDiagnostics:
      diagnostics.chooseDestination(paths: paths, settings: settings, advice: advice)
    case .editKey, .editModel, .editConfiguration, .chooseChannel, .signInChatGPT:
      services?.navigate(.init(context: advice.context, action: action))
    case .manageChatGPTUsage:
      // 外部网页,只打开不发请求;额度由用户在 ChatGPT 设置里查看与调整。
      NSWorkspace.shared.open(ChatGPTPlanContract.usageSettingsURL)
    }
  }
}

public struct RecoverySettingsDestination: Equatable {
  public let channelID: String?
  public let role: ProviderRole?
  /// 失败所属的用途;设置页按它定位卡片,慢路失败不能跳到快路卡。
  public let lane: LLMLane?
  public let changed: Bool

  public static func resolve(
    _ request: RecoverySettingsRequest, configuration: ProviderConfiguration
  ) -> Self {
    let context = request.context
    let channel = context.channelID.flatMap { configuration.channel(id: $0) }
    let lane = context.effectiveLane
    let selection =
      lane.map { configuration.selection(for: $0) }
      ?? context.role.flatMap { configuration.selection(for: $0) }
    let roleChanged =
      context.role != nil
      && (selection?.channelID != context.channelID
        || selection.map { LLMFailureContext.fingerprint($0.model) } != context.modelFingerprint)
    let endpointChanged =
      channel.map { LLMFailureContext.fingerprint($0.baseURL) != context.endpointFingerprint }
      ?? true
    let providerChanged =
      channel.map { LLMFailureContext.fingerprint($0.providerID) != context.providerFingerprint }
      ?? true
    let changed = channel == nil || roleChanged || endpointChanged || providerChanged
    return Self(
      channelID: request.action == .chooseChannel
        || (request.action == .editModel && context.role != nil) || changed ? nil : channel?.id,
      role: context.role, lane: lane, changed: changed)
  }
}
