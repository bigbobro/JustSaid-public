import AppKit
import JustSaidCore
import SwiftUI

// 2026-08-20 批4 拆分:自 ProviderSettingsView.swift 机械迁出,零行为变更。
/// 弹层里的一个字段：标签在上，框高 32。
struct LabeledField<Content: View>: View {
  let label: String
  /// 传入被编辑的值:它一变就说明已经落盘了,旁边闪一下「已保存」。
  var savedTrigger: String?
  @ViewBuilder let content: () -> Content

  var body: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
      HStack(spacing: Tokens.V1.Space.xs) {
        SettingsFieldLabel(label)
        if let savedTrigger {
          SavedFlashLabel(trigger: savedTrigger)
        }
      }
      content()
        .textFieldStyle(.plain)
        .font(Tokens.V1.Text.body.font)
        .padding(.horizontal, Tokens.V1.Space.xs)
        .frame(maxWidth: .infinity, minHeight: Tokens.V1.Size.control, alignment: .leading)
        .modifier(V1FormSurface())
        .accessibilityLabel(label)
    }
  }
}

/// 字段和密钥行共用的标签。
private struct SettingsFieldLabel: View {
  let text: String

  init(_ text: String) { self.text = text }

  var body: some View {
    Text(text).font(Tokens.V1.Text.meta.font).foregroundStyle(Tokens.V1.Color.ink2)
  }
}

struct HintText: View {
  let text: String

  var body: some View {
    Label(text, systemImage: "exclamationmark.triangle.fill")
      .font(Tokens.V1.Text.meta.font)
      .foregroundStyle(Tokens.V1.Color.warn)
  }
}

// MARK: - 自动保存的两层回执

/// 字段级回执:值一变就淡入「已保存」,停手 1.5 秒后淡出。
///
/// 设置页没有保存键,所有非密钥字段随打随存(`ProviderSettingsStore.update` 每次都落盘)。
/// 但「静默地存了」和「没存」在屏幕上长得一模一样——用户 2026-07-29 实测就卡在这:
/// 失焦之后无从判断到底存没存。这一闪就是那句缺失的回答。
struct SavedFlashLabel: View {
  /// 保存回执统一时长(批4):字段级「已保存」与词典卡青闪共用一个常量。
  static let flashDuration: TimeInterval = 1.5

  let trigger: String

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var isVisible = false
  @State private var hideTask: Task<Void, Never>?

  var body: some View {
    Label("已保存", systemImage: "checkmark.circle.fill")
      .font(Tokens.V1.Text.micro.font)
      .foregroundStyle(Tokens.V1.Color.accent)
      // 用 opacity 而不是条件插入:提示出现/消失不会把这一行的高度顶来顶去。
      .opacity(isVisible ? 1 : 0)
      .animation(reduceMotion ? nil : .easeOut(duration: Tokens.V1.Motion.base), value: isVisible)
      .accessibilityHidden(!isVisible)
      .onChange(of: trigger) { _, _ in
        isVisible = true
        hideTask?.cancel()
        hideTask = Task { @MainActor in
          try? await Task.sleep(for: .seconds(Self.flashDuration))
          guard !Task.isCancelled else { return }
          isVisible = false
        }
      }
  }
}

/// 区块级回执的文案拼装。
///
/// 纯函数,不碰视图:`UIHierarchyVerification` 直接断言它拼出来的句子,
/// 这样「回执行有没有、写没写对」是被真的验过,而不是只验了"这块布局没崩"。
public enum ProviderEffectiveSummary {
  /// `当前生效:api.siliconflow.cn · deepseek-ai/DeepSeek-V3 · key ····ddqe · 保存于 14:32`
  /// 空段自动省略;`savedAt` 只在本次会话里真发生过保存时才有值,不知道就不写。
  public static func text(segments: [String?], savedAt: Date? = nil) -> String {
    var parts = segments.compactMap { segment -> String? in
      guard let segment, !segment.isEmpty else { return nil }
      return segment
    }
    if parts.isEmpty {
      return "当前生效：还没有配置"
    }
    if let savedAt {
      parts.append("保存于 \(timeLabel(savedAt))")
    }
    return "当前生效：" + parts.joined(separator: " · ")
  }

  /// 回执里只显示主机名:完整 URL 太长,一行装不下反而看不清是哪一家。
  public static func host(from baseURL: String) -> String {
    let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return "" }
    return URL(string: trimmed)?.host ?? trimmed
  }

  public static func keySegment(label: String, suffix: String?) -> String {
    guard let suffix, !suffix.isEmpty else {
      return "\(label) 未填"
    }
    return "\(label) ····\(suffix)"
  }

  /// 「已保存 17:00」的钟点。走 `ChineseDateText` 与别处同一套时区与缓存。
  private static func timeLabel(_ date: Date) -> String {
    ChineseDateText.time(date)
  }
}

/// 存储配置浮层底部的一行「当前生效」。
///
/// 刻意读**已存值**渲染(设置存档 + Keychain 末四位),而不是表单里正在敲的东西:
/// 用户要的是「到底什么在生效」,不是「我刚打了什么」。
/// 有没保存的草稿时换成警示,走 `NoticeShell` 的细带一档(ui-polish E-05),不在这里自己画底色。
struct EffectiveConfigurationRow: View {
  let summary: String
  var pendingWarning: String?

  var body: some View {
    if let pendingWarning {
      NoticeShell(
        level: .warn, systemImage: "exclamationmark.triangle", text: pendingWarning,
        density: .compact
      ) { EmptyView() }
      .textSelection(.enabled)
    } else {
      Text(summary)
        .font(Tokens.V1.Text.meta.font)
        .foregroundStyle(Tokens.V1.Color.ink3)
        .fixedSize(horizontal: false, vertical: true)
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}

/// 密钥行：标签在上。已保存时只写一行灰字和末四位；点“更改”才重新露出输入框（密钥永不回显全文）。
/// 保存失败保留草稿与输入框，并就地给出钥匙串失败原因；成功才清草稿收起。
struct SecretRow: View {
  let label: String
  let summary: StoredSecretSummary
  private var isSaved: Bool { summary.suffix != nil }
  @Binding var draft: String
  let onSave: (String) async throws -> Void
  @State private var saving = false

  var focusRequest: UUID? = nil
  var identifierPrefix: String? = nil
  @FocusState private var isKeyFocused: Bool
  @State private var isEditing = false
  @State private var saveError: String?

  var body: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
      SettingsFieldLabel(label)
      if summary == .loading {
        ProgressView().controlSize(.small)
      } else if isSaved && !isEditing {
        HStack(spacing: Tokens.V1.Space.sm) {
          Text("已保存 ····\(summary.suffix ?? "")")
            .font(Tokens.V1.Text.meta.font)
            .foregroundStyle(Tokens.V1.Color.ink3)
          Button("更改") {
            saveError = nil
            isEditing = true
          }
          .buttonStyle(.plain)
          .font(Tokens.V1.Text.meta.font.weight(.semibold))
          .foregroundStyle(Tokens.V1.Color.accent)
          .runtimeAccessibilityIdentifier(identifierPrefix.map { "\($0).change" } ?? "")
        }
      }
      if summary != .loading && (!isSaved || isEditing) {
        if summary == .unconfirmed { HintText(text: "暂时无法确认凭证") }
        HStack(spacing: Tokens.V1.Space.xs) {
          SecureField("粘贴密钥", text: $draft)
            .focused($isKeyFocused)
            .textFieldStyle(.plain)
            .font(Tokens.V1.Text.body.font)
            .padding(.horizontal, Tokens.V1.Space.xs)
            .frame(minHeight: Tokens.V1.Size.control)
            .modifier(V1FormSurface())
            .accessibilityLabel(label)
          Button("保存") {
            guard !saving else { return }
            saving = true
            let submitted = draft
            Task { @MainActor in
              defer { saving = false }
              do {
                try await onSave(submitted)
                guard draft == submitted else { return }
                draft = ""
                isEditing = false
                saveError = nil
              } catch {
                guard draft == submitted else { return }
                isEditing = true
                saveError = Self.saveFailureText(error)
              }
            }
          }
          .buttonStyle(.textAction)
          .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
          .runtimeAccessibilityIdentifier(identifierPrefix.map { "\($0).save" } ?? "")
          if isSaved && isEditing {
            Button("取消") {
              draft = ""
              isEditing = false
              saveError = nil
            }
            .buttonStyle(.textAction)
            .font(Tokens.V1.Text.label.font)
            .foregroundStyle(Tokens.V1.Color.ink3)
            .runtimeAccessibilityIdentifier("settings.secret.cancel")
          }
        }
        if let saveError {
          HintText(text: saveError)
            .fixedSize(horizontal: false, vertical: true)
            .runtimeAccessibilityIdentifier("settings.secret.save-error")
        }
      }
    }
    .disabled(saving)
    .onAppear { focusKey() }
    .onChange(of: summary) { old, _ in
      if old == .loading && isEditing { focusKey() }
    }
    .onChange(of: focusRequest) { _, _ in focusKey() }
  }

  private func focusKey() {
    guard focusRequest != nil else { return }
    isEditing = true
    Task { @MainActor in
      await Task.yield()
      isKeyFocused = true
    }
  }

  private static func saveFailureText(_ error: Error) -> String {
    "保存失败。\(error.localizedDescription)"
  }
}

// MARK: - LLM 测试连接（真实请求）

/// 一次「测试连接」的四种呈现状态。
public enum ConnectionTestState: Equatable, Sendable {
  case idle
  case running
  /// 拿到了非空回复:记下往返耗时与回复开头,让用户一眼确认「答话的确实是我选的那个模型」。
  case succeeded(latencyMilliseconds: Int, replyPreview: String)
  /// Legacy/storage safe description; new LLM failures carry typed recovery advice.
  case failed(message: String)
  case recovery(LLMRecoveryAdvice)

  var isRunning: Bool { self == .running }
}

/// 测的是什么：四态画法一样,措辞不同。
public enum ConnectionTestKind: Equatable, Sendable {
  /// 大模型探针:发一条短请求。
  case llm
  /// 会后精转(豆包):只查询一次,不建任务。
  case recognition
  /// 对象存储自检。
  case storage

  /// 测试中那一行:在做什么、最多等多久。识别没有现成的句子,按钮已经写着「测试中…」。
  fileprivate var runningText: String? {
    switch self {
    case .llm: return "正在测试，最多等 30 秒。"
    case .recognition: return nil
    case .storage: return "正在检查，最多等 15 秒。"
    }
  }

  fileprivate func successTitle(latency: Int) -> String {
    self == .llm ? "连接成功 · \(latency) ms" : "连接成功"
  }

  /// 通过后放进悬停提示的话:模型的回话,或连上的是哪个存储。读屏也念。
  package func successTip(reply: String) -> String {
    self == .llm && !reply.isEmpty ? "模型回话：\(reply)" : reply
  }
}

/// 「测试连接」的结果,各处同一种画法。一律靠左,左缘和行名对齐,换状态不左右跳:
/// 组头按钮的放组说明下、第一行上,行内按钮的放那一行的说明下。没测过什么都不画。
struct ConnectionTestResult: View {
  let state: ConnectionTestState
  let kind: ConnectionTestKind

  var body: some View {
    switch state {
    case .idle:
      EmptyView()
    case .running:
      if let text = kind.runningText {
        Text(text)
          .font(Tokens.V1.Text.meta.font)
          .foregroundStyle(Tokens.V1.Color.ink3)
          .fixedSize(horizontal: false, vertical: true)
      }
    case .succeeded(let latency, let reply):
      HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
        Image(systemName: "checkmark")
          .font(Tokens.V1.Text.micro.font)
          .foregroundStyle(Tokens.V1.Color.ink3)
        // 只说成功，不写没测什么：写了反而让人去想那要怎么测。
        Text(kind.successTitle(latency: latency))
          .font(Tokens.V1.Text.meta.font)
          .foregroundStyle(Tokens.V1.Color.ink2)
      }
      .contentShape(Rectangle())
      .accessibilityElement(children: .combine)
      .accessibilityValue(kind.successTip(reply: reply))
      .help(kind.successTip(reply: reply))
      .runtimeAccessibilityIdentifier(
        "settings.connection-test.success", probeLabel: kind.successTip(reply: reply))
    case .recovery(let advice):
      LLMRecoveryNotice(advice: advice)
    case .failed(let message):
      HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
        Image(systemName: "exclamationmark.triangle.fill")
          .font(Tokens.V1.Text.micro.font)
        // 旧描述沿用；新 LLM 失败只显示安全投影。
        Text(message)
          .font(Tokens.V1.Text.meta.font)
          .fixedSize(horizontal: false, vertical: true)
          .textSelection(.enabled)
      }
      .foregroundStyle(Tokens.V1.Color.warn)
      .accessibilityElement(children: .combine)
    }
  }
}

/// 弹层里的「测试连接」:按钮,下面是结果。
///
/// 公开是为了让 `UIHierarchyVerification` 能把成功/失败/进行中三态直接摆出来布局,
/// 而不必真的发一次网络请求(红线:验证不做真实云端调用)。
public struct ConnectionTestRow: View {
  private let state: ConnectionTestState
  private let kind: ConnectionTestKind
  private let action: (() -> Void)?

  public init(
    state: ConnectionTestState = .idle,
    kind: ConnectionTestKind = .llm,
    action: (() -> Void)? = nil
  ) {
    self.state = state
    self.kind = kind
    self.action = action
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      Button(state.isRunning ? "测试中…" : "测试连接") {
        action?()
      }
      .buttonStyle(.v1Outline)
      .disabled(state.isRunning || action == nil)
      ConnectionTestResult(state: state, kind: kind)
    }
  }
}

/// 「测试连接」实际发出的那一次调用。
///
/// 刻意不复用 `makeLLMClient` 自带的超时:会后纪要角色的超时是 600 秒(长文纪要要那么久),
/// 但配置页面等十分钟毫无意义。这里统一在外面卡 30 秒。
enum ConnectionProbe {
  struct TimedOut: LocalizedError {
    var errorDescription: String? { "测试连接超时：30 秒内没有收到回复" }
  }

  /// 用户拍板的探针内容:system 留空,user 是一句最短的英文自我介绍请求。
  static let request = LLMRequest(
    systemPrompt: "",
    userPrompt: "Hello, please reply with one short sentence: which model are you?"
  )

  static func run(
    _ client: any LLMClient,
    timeout: TimeInterval = 30
  ) async throws -> LLMResponse {
    try await withThrowingTaskGroup(of: LLMResponse.self) { group in
      group.addTask {
        try await client.complete(request)
      }
      group.addTask {
        try await Task.sleep(for: .seconds(timeout))
        throw TimedOut()
      }
      guard let first = try await group.next() else {
        throw TimedOut()
      }
      group.cancelAll()
      return first
    }
  }

  /// 回复只取前 60 字符、并把换行压成空格,免得一段长回答把卡片撑开。
  static func preview(of text: String, limit: Int = 60) -> String {
    let flattened =
      text
      .components(separatedBy: .newlines)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
      .joined(separator: " ")
    return flattened.count <= limit ? flattened : String(flattened.prefix(limit)) + "…"
  }
}

/// The same short-request operation is used by channel and role tests. No business error state is touched.
@MainActor
public enum ConnectionTestRunner {
  public static func run(
    context: LLMFailureContext,
    makeClient: () throws -> any LLMClient
  ) async -> ConnectionTestState {
    await runAsync(context: context) { try makeClient() }
  }

  package static func runAsync(
    context: LLMFailureContext,
    makeClient: () async throws -> any LLMClient
  ) async -> ConnectionTestState {
    let started = Date()
    do {
      try Task.checkCancellation()
      let client = try await makeClient()
      try Task.checkCancellation()
      let response = try await ConnectionProbe.run(client)
      try Task.checkCancellation()
      return .succeeded(
        latencyMilliseconds: Int(Date().timeIntervalSince(started) * 1_000),
        replyPreview: ConnectionProbe.preview(of: response.text))
    } catch {
      return LLMRecoveryAdvice.project(error, context: context).map(ConnectionTestState.recovery)
        ?? .idle
    }
  }
}
