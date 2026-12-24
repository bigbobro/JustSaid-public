import AppKit
import JustSaidCore
import SwiftUI

// 2026-08-20 批4 拆分:自 ProviderSettingsView.swift 机械迁出,零行为变更。
// MARK: - 渠道编辑器

/// 预设切换的字段替换判定:Base URL 与模型列表只在「当前值为空,或仍等于上一个预设的
/// 默认值(用户没动过)」时才跟随新预设默认;用户手填的值一律保留——静默覆盖会把
/// 中转站地址/模型列表悄悄换成官方默认(2026-08-13 事故)。纯函数,验证程序直接断言。
public enum ChannelPresetSwitchPolicy {
  public static func resolvedBaseURL(
    current: String,
    previousDefault: String,
    newDefault: String
  ) -> String {
    current.isEmpty || current == previousDefault ? newDefault : current
  }

  public static func resolvedModels(
    current: [String],
    previousDefault: [String],
    newDefault: [String]
  ) -> [String] {
    current.isEmpty || current == previousDefault ? newDefault : current
  }
}

/// 渠道编辑 sheet(ui-polish D-13):一张表单填完,右下「保存」时才建渠道或改渠道、写密钥,
/// 「取消」什么都不写。编辑已有渠道时密钥行仍可单独点「保存」立即入 Keychain。
/// 连接测试与模型拉取用表单里的草稿值(含没保存的密钥),渠道还没建也能测。
///
/// 公开是为了让 `UIHierarchyVerification` 能独立摆出这一页断言地址/密钥字段只出现在这里。
public struct ChannelEditorView: View {
  private let existingChannel: ProviderChannel?
  private let registry: ProviderRegistry
  @ObservedObject private var settingsStore: ProviderSettingsStore
  private let secretDigest: any StoredSecretDigest

  @Environment(\.dismiss) private var dismiss

  @State private var name: String
  @State private var providerID: String
  @State private var baseURL: String
  @State private var appID: String
  @State private var supportedRoles: Set<ProviderRole>
  @State private var availableModels: [String]
  @State private var newModelDraft = ""
  @State private var apiKeyDraft = ""
  @State private var accessTokenDraft = ""
  @State private var probeGeneration = UUID()
  @State private var keyFocusRequest: UUID?
  @FocusState private var isConfigurationFocused: Bool
  @FocusState private var isModelFocused: Bool
  @FocusState private var isNewKeyFocused: Bool
  private var initialRecoveryAction: LLMRecoveryAdvice.Action? = nil
  @State private var connectionState: ConnectionTestState = .idle
  @State private var modelRequest: UUID?
  @State private var pickerSource: [String]?  // nil 关闭，空数组只整理已有模型。
  @State private var modelsHint: String?
  @State private var saveError: String?
  @State private var confirmingDeletion = false
  @State private var choices: [ProviderSelectionSlot: String] = [:]
  @AppStorage(MeetingQASettings.defaultsKey) private var qaEnabled = MeetingQASettings.enabledByDefault
  @State private var submitting = false
  @State private var presentation: UUID?

  /// 只有 ChatGPT 账户渠道新建时用:先保存拿到渠道,留在编辑器里登录。
  @State private var createdChannel: ProviderChannel?
  // 本表单在密钥行保存成功后改持新发布的渠道。旧对象此后按过期处理，不能再用来保存或探测。
  @State private var reboundChannel: ProviderChannel?

  /// 新建表单打开时就定下的渠道 ID:测试、拉取用它组装探针渠道,保存用它建渠道,失败重试不换。
  @State private var draftChannelID = UUID().uuidString

  /// - Parameter channel: nil = 新建模式。
  public init(
    channel: ProviderChannel?,
    registry: ProviderRegistry,
    settingsStore: ProviderSettingsStore,
    secretDigest: any StoredSecretDigest
  ) {
    self.existingChannel = channel
    self.registry = registry
    self.settingsStore = settingsStore
    self.secretDigest = secretDigest
    let descriptor = channel.flatMap { ch in
      registry.providers.first { $0.id == ch.providerID }
    }
    _name = State(initialValue: channel?.name ?? "")
    _providerID = State(initialValue: channel?.providerID ?? "custom-openai-compatible")
    _baseURL = State(initialValue: channel?.baseURL ?? descriptor?.defaultBaseURL ?? "")
    _appID = State(initialValue: channel?.appID ?? "")
    _supportedRoles = State(
      initialValue: channel?.supportedRoles ?? descriptor?.supportedRoles ?? [.minutesLLM]
    )
    _availableModels = State(initialValue: channel?.availableModels ?? [])
  }

  init(
    request: ChannelEditorRequest,
    registry: ProviderRegistry,
    settingsStore: ProviderSettingsStore,
    secretDigest: any StoredSecretDigest
  ) {
    self.init(
      channel: request.channel,
      registry: registry,
      settingsStore: settingsStore,
      secretDigest: secretDigest
    )
    self.initialRecoveryAction = request.recoveryAction
  }

  /// 已落盘的渠道,一律按 ID 读 store 里最新的那份(ChatGPT 登录后刷新的目录不被旧快照盖掉)。
  private var persistedChannel: ProviderChannel? {
    guard let saved = createdChannel ?? reboundChannel ?? existingChannel else { return nil }
    // 目录刷新跟随账户，普通编辑始终绑定打开时的渠道。
    return isChatGPTAccount ? settingsStore.configuration.channel(id: saved.id) ?? saved : saved
  }

  /// 表单此刻对准的目标(服务商 + 接口地址的源)。
  private var draftTarget: ChannelSecretTarget {
    ChannelSecretTarget(providerID: providerID, baseURL: baseURL)
  }

  /// 改了目标:编辑已存的 API 渠道时,服务商或源和已存的不同。这时旧密钥一律不用,
  /// 只能在右下「保存」里和新配置一起重填(ui-polish D-13)。改回已存目标就恢复原样。
  private var isRetargeted: Bool {
    guard let persisted = persistedChannel, !isChatGPTAccount else { return false }
    return persisted.secretTarget != draftTarget
  }

  /// 密钥区是不是新填的空框:新建,或改了目标。
  private var usesDraftSecretFields: Bool {
    persistedChannel == nil || isRetargeted
  }

  private var hasAPIKeyDraft: Bool {
    !apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  private var canSave: Bool {
    guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
    guard isRetargeted else { return true }
    return settingsStore.requiredSecretsFilled(
      providerID: providerID, appID: appID, secrets: secretDrafts)
  }

  private var descriptor: ProviderDescriptor? {
    registry.providers.first { $0.id == providerID }
  }

  private var isVolcengineASR: Bool {
    descriptor?.asrVendorKind == .volcengine
  }

  private var isLocalEngine: Bool {
    descriptor?.authentication == ProviderAuthentication.none
  }

  /// ChatGPT 计划用量渠道:地址固定、没有 API Key,模型目录来自账户。
  private var isChatGPTAccount: Bool {
    descriptor?.authentication == .chatGPTAccount
  }

  private var showsBaseURL: Bool {
    descriptor?.requiresAPIKey == true && !isVolcengineASR
  }

  private var supportsLLM: Bool {
    descriptor?.supportedRoles.contains(where: \.isLLMRole) == true
  }

  /// 测试连接与拉取模型要有一把钥匙:新建或改了目标时只认新填的(空白算没填,不发请求,
  /// 也不回读已存的);没改目标的已存渠道可以用已存的。ChatGPT 渠道只认已登录的落盘渠道。
  private var probeVersion: ProviderSettingsStore.ProbeVersion? {
    persistedChannel.flatMap { settingsStore.probeVersion(channel: $0) }
  }

  private var canProbe: Bool {
    if isChatGPTAccount { return persistedChannel != nil }
    return hasAPIKeyDraft || !usesDraftSecretFields
  }

  private var showsBaseURLWarning: Bool {
    showsBaseURL && !baseURL.isEmpty && !baseURL.hasSuffix("/v1")
  }

  /// 探针用的渠道:按**当前草稿**组装(地址以用户正在看的为准),但 secretReference
  /// 必须沿用已落盘渠道——Keychain 账户按它派生,换一个就等于读别人的钥匙。
  private var probeChannel: ProviderChannel {
    let persisted = persistedChannel
    // ChatGPT 渠道的模型与档位来自账户目录(只在已落盘的渠道上),测试用落盘版本。
    if isChatGPTAccount, let persisted { return persisted }
    let id = persisted?.id ?? draftChannelID
    var channel = ProviderChannel(
      id: id,
      name: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "未命名渠道" : name,
      providerID: providerID,
      baseURL: baseURL,
      appID: appID,
      secretReference: persisted?.secretReference ?? "channel.\(id)",
      legacySecretAccountBase: usesDraftSecretFields ? nil : persisted?.legacySecretAccountBase,
      supportedRoles: supportedRoles,
      availableModels: availableModels
    )
    // 新建或改了目标时探针只用草稿密钥(没填时 canProbe 拦住,两个入口也各自再守一次)。
    // 这里只关掉迁移来源和派生账户的回落;改目标时本渠道账户仍是原账户,不能单靠它挡旧钥匙。
    channel.readsOwnSecretsOnly = usesDraftSecretFields || (persisted?.readsOwnSecretsOnly ?? false)
    return channel
  }

  private var testModel: String {
    (isChatGPTAccount ? probeChannel.availableModels : availableModels)
      .first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
      ?? descriptor?.defaultModel
      ?? ""
  }

  public var body: some View {
    Group {
      if let pickerSource {
        ModelPickerView(picker: ModelPicker(existing: availableModels, fetched: pickerSource)) { result in
          if let result { availableModels = result }
          self.pickerSource = nil
        }
      } else {
        editor
      }
    }
    .disabled(submitting || settingsStore.savingCredentials)
    .interactiveDismissDisabled(submitting || settingsStore.savingCredentials)
    .onAppear {
      presentation = UUID()
      if initialRecoveryAction == .editKey { keyFocusRequest = UUID() }
    }
    .focusedOnAppear($isModelFocused, when: initialRecoveryAction == .editModel)
    .focusedOnAppear($isConfigurationFocused, when: initialRecoveryAction == .editConfiguration)
    // 目标变了(和上一次草稿比):两把密钥草稿清空,在途和已显示的测试、拉取结果作废。
    .onChange(of: draftTarget) {
      choices.removeAll()
      apiKeyDraft = ""
      accessTokenDraft = ""
      resetProbeResults()
    }
    .onChange(of: probeVersion) { resetProbeResults() }
    .onChange(of: baseURL) { resetProbeResults() }
    .onChange(of: apiKeyDraft) { resetProbeResults() }
    .onChange(of: accessTokenDraft) { resetProbeResults() }
    .onChange(of: testModel) { resetProbeResults() }
    .onChange(of: keyFocusRequest) {
      if usesDraftSecretFields, keyFocusRequest != nil { isNewKeyFocused = true }
    }
    .onChange(of: newModelDraft) {
      if modelRequest != nil { invalidateModels() }
    }
    .onChange(of: availableModels) { invalidateModels() }
    .onChange(of: persistedChannel?.id) { invalidateModels() }
    .onDisappear {
      presentation = nil
      resetProbeResults()
    }
  }

  private var editor: some View {
    // 组与组之间只有外壳给的留白；保存失败钉在底栏上方。
    SettingsSheetShell(
      persistedChannel == nil ? "新建渠道" : "编辑渠道", saveError: saveError
    ) {
      VStack(alignment: .leading, spacing: Tokens.V1.Space.sm) {
        HStack(alignment: .top, spacing: Tokens.V1.Space.md) {
          LabeledField(label: "渠道名称") {
            TextField("如「公司 DeepSeek 网关」", text: $name)
          }
          .runtimeAccessibilityIdentifier("settings.channel.editor.name")

          LabeledField(label: "服务商") {
            Picker("", selection: providerSelection) {
              ForEach(ConnectionManagedProviderPresentation.descriptors(in: registry)) { provider in
                Text(provider.displayName).tag(provider.id)
              }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .trailing) {
              Image(systemName: "chevron.down")
                .font(Tokens.V1.Text.micro.font)
                .foregroundStyle(Tokens.V1.Color.ink3)
                .allowsHitTesting(false)
            }
            .runtimeAccessibilityIdentifier("settings.channel.editor.provider.control")
          }
          .runtimeAccessibilityIdentifier("settings.channel.editor.provider")
        }

        if showsBaseURL {
          LabeledField(label: "接口地址") {
            // 字符串字面量会按 Markdown 把网址画成链接,占位要原样显示。
            TextField(String("如 https://api.example.com/v1"), text: $baseURL)
              .focused($isConfigurationFocused)
              .runtimeAccessibilityIdentifier("settings.channel.editor.url-input")
          }
          .runtimeAccessibilityIdentifier("settings.channel.editor.base-url")
          if showsBaseURLWarning {
            HintText(text: "通常应以 /v1 结尾")
          }
        }

        if isVolcengineASR {
          LabeledField(label: "APP ID（旧版鉴权，备用）") {
            TextField("控制台中的 APP ID", text: $appID)
          }
        }

        if !isChatGPTAccount {
          credentialSection
          capabilitySection
        }
      }
      // 账户区自成一组，可用范围跟在它后面；其余渠道的这两样都是上面的字段。
      if isChatGPTAccount {
        credentialSection
        capabilitySection
      }
      if let channel = persistedChannel, !isRetargeted {
        assignmentSection(channel)
      }
      if supportsLLM && !isChatGPTAccount {
        modelListSection
      }
      if supportsLLM {
        ConnectionTestRow(
          state: connectionState,
          action: canProbe ? { runConnectionTest() } : nil
        )
        .runtimeAccessibilityIdentifier("settings.channel.editor.test")
      }
    } footer: {
      if let channel = persistedChannel {
        // 弹层一打开就问一次有没有密钥要删，弹框时已经有答案。
        let deletionMessage = deletionMessage(channel)
        Button("删除渠道", role: .destructive) { confirmingDeletion = true }
          .buttonStyle(.v1DestructiveText)
          // 无框按钮的字左缘和正文齐。
          .padding(.leading, -Tokens.V1.Space.sm)
          .disabled(!settingsStore.channelReferences(id: channel.id).isEmpty)
          .runtimeAccessibilityIdentifier("settings.channel.editor.delete")
          .confirmationDialog(
            "删除渠道「\(channel.name)」？", isPresented: $confirmingDeletion, titleVisibility: .visible
          ) {
            Button("删除", role: .destructive) { deleteChannel(channel) }
            Button("取消", role: .cancel) {}
              .keyboardShortcut(.defaultAction)
          } message: { Text(deletionMessage) }
          .escapeDismissesDialog($confirmingDeletion)
      }
      Spacer(minLength: Tokens.V1.Space.sm)
      Button("取消") { dismiss() }
        .buttonStyle(.v1Outline)
        .keyboardShortcut(.cancelAction)
        .help("Esc")
        .runtimeAccessibilityIdentifier("settings.channel.editor.dismiss")
      Button("保存") { saveChannel() }
        .buttonStyle(.v1Primary)
        .keyboardShortcut(.return, modifiers: .command)
        .disabled(!canSave)
        .help("⌘↩")
        .runtimeAccessibilityIdentifier("settings.channel.editor.save")
    }
    .runtimeAccessibilityIdentifier("settings.channel.editor")
    .environment(
      \.llmRecoveryServices,
      LLMRecoveryServices(settings: settingsStore) { request in
        if request.action == .editKey {
          keyFocusRequest = UUID()
        } else if request.action == .editModel {
          isModelFocused = true
        } else {
          isConfigurationFocused = true
        }
      })
  }

  /// 只有确知没有密钥会被删时才不提密钥，读不到时照会删说。
  private func deletionMessage(_ channel: ProviderChannel) -> String {
    if channel.providerID == ChatGPTPlanContract.providerID {
      return "这个渠道的设置会一起删除，不能恢复。要再用，得重新添加并登录。"
    }
    return secretDigest.summaryRemoved(with: channel) == .missing
      ? "地址、模型等设置会一起删除，不能恢复。要再用，得重新添加。"
      : "地址、模型和密钥会一起删除，不能恢复。要再用，得重新添加。"
  }

  private func deleteChannel(_ channel: ProviderChannel) {
    guard !submitting, !settingsStore.savingCredentials else { return }
    let owner = presentation
    submitting = true
    resetProbeResults()
    Task { @MainActor in
      defer { submitting = false }
      do {
        try settingsStore.requireCurrent(channel)
        try await settingsStore.deleteChannel(id: channel.id)
        if presentation == owner { dismiss() }
      } catch {
        if presentation == owner { saveError = error.localizedDescription }
      }
    }
  }

  /// 跟随只影响预览，不把慢总结草稿写成问答的独立分配。
  private func draftChoice(for slot: ProviderSelectionSlot) -> String? {
    if slot == .meetingQA, settingsStore.configuration.meetingQASelection == nil {
      return choices[.meetingQA] ?? choices[.slowSummary]
    }
    return choices[slot]
  }

  @ViewBuilder private func assignmentSection(_ channel: ProviderChannel) -> some View {
    let uses = settingsStore.displayedUses(of: channel.id, includingQA: qaEnabled)
    if !uses.isEmpty {
      VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
        groupTitle("当前分配")
        ForEach(uses, id: \.self) { slot in
          HStack {
            VStack(alignment: .leading, spacing: Tokens.V1.Space.s3xs) {
              Text(slot.displayName).font(Tokens.V1.Text.label.font)
              if choices[slot] == nil, let source = settingsStore.follows(slot) {
                Text(source).font(Tokens.V1.Text.micro.font).foregroundStyle(Tokens.V1.Color.ink3)
              }
            }
            Spacer()
            ChannelAssignmentPicker(channel: probeChannel, slot: slot, registry: registry,
              store: settingsStore, draft: Binding(
                get: { draftChoice(for: slot) }, set: { choices[slot] = $0 }),
              onError: { saveError = $0 })
              .frame(width: Tokens.V1.Size.meetingRecapTextMinWidth, alignment: .trailing)
          }
        }
      }
    }
  }

  private func groupTitle(_ title: String) -> some View {
    Text(title).font(Tokens.V1.Text.heading.font).foregroundStyle(Tokens.V1.Color.ink)
      .accessibilityAddTraits(.isHeader)
  }

  /// 能力角色勾选:只列这家服务商声明支持的角色。正在被某个阶段使用的角色不能取消勾选,
  /// 悬停说是谁在用(ui-polish D-13),不再等到保存时才由 store 报能力不匹配。
  @ViewBuilder
  private var capabilitySection: some View {
    HStack(spacing: Tokens.V1.Space.md) {
      Text("可用范围").font(Tokens.V1.Text.meta.font).foregroundStyle(Tokens.V1.Color.ink2)
      let candidates = descriptor?.supportedRoles ?? []
      if candidates.isEmpty {
        Text("该供应商当前没有可分配的角色")
          .font(Tokens.V1.Text.meta.font)
          .foregroundStyle(Tokens.V1.Color.ink3)
      } else {
        let references = persistedChannel.map { settingsStore.displayedUses(of: $0.id, includingQA: true) } ?? []
        ForEach(candidates.sorted(by: { $0.rawValue < $1.rawValue })) { role in
          let users = references.filter { $0.role == role }.map(\.displayName)
          let inUse = !users.isEmpty && supportedRoles.contains(role)
          Toggle(inUse ? "\(role.displayName)（使用中）" : role.displayName, isOn: roleToggle(role))
            .toggleStyle(ChannelCheckboxStyle())
            .font(Tokens.V1.Text.label.font)
            .disabled(inUse)
            // 置灰的控件收不到悬停提示,提示挂在盖在上面的透明层上。
            .overlay {
              if inUse {
                Color.clear
                  .contentShape(Rectangle())
                  .help("正在被\(users.joined(separator: "、"))使用")
              }
            }
            .runtimeAccessibilityIdentifier("settings.channel.editor.role.\(role.rawValue)")
        }
      }
    }
  }

  /// 模型列表:手填逐条添加,或从网关拉取(许多网关不实现 /models,失败只提示不阻断)。
  /// 空列表 = 不约束,角色卡里自由填写;非空 = 角色只能从这里挑。
  @ViewBuilder
  private var modelListSection: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      HStack(spacing: Tokens.V1.Space.xs) {
        groupTitle("可用模型")
        V1CountText(availableModels.count)
        Spacer()
        if !availableModels.isEmpty {
          Button("管理已选") {
            invalidateModels()
            pickerSource = []
          }
          .buttonStyle(.plain)
          .font(Tokens.V1.Text.strong.font)
          .foregroundStyle(Tokens.V1.Color.accent)
          .runtimeAccessibilityIdentifier("settings.channel.editor.manage")
        }
        Button { fetchModels() } label: {
          Label(modelRequest != nil ? "拉取中…" : "从网关拉取", systemImage: "arrow.clockwise")
        }
        .buttonStyle(.v1Outline)
        .disabled(modelRequest != nil || !canProbe)
        .runtimeAccessibilityIdentifier("settings.channel.editor.fetch-models")
      }
      if !availableModels.isEmpty {
        Text(verbatim: availableModels.prefix(3).joined(separator: "  ·  "))
          .font(Tokens.V1.Text.label.font)
          .foregroundStyle(Tokens.V1.Color.ink2)
          .lineLimit(1).truncationMode(.middle)
      }

      HStack(spacing: Tokens.V1.Space.xs) {
        TextField("手动添加模型名（注意大小写）", text: $newModelDraft)
          .focused($isModelFocused)
          .runtimeAccessibilityIdentifier("settings.channel.editor.manual")
          .textFieldStyle(.plain)
          .font(Tokens.V1.Text.body.font)
          .padding(.horizontal, Tokens.V1.Space.xs)
          .frame(minHeight: Tokens.V1.Size.control)
          .modifier(V1FormSurface(focused: isModelFocused))
          .onSubmit {
            addModelDraft()
          }
        Button("添加") {
          addModelDraft()
        }
        .buttonStyle(.textAction)
        .font(Tokens.V1.Text.label.font)
        .runtimeAccessibilityIdentifier("settings.channel.editor.add")
        .disabled(newModelDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
      if let modelsHint {
        ConnectionTestResult(state: .failed(message: modelsHint), kind: .llm)
          .runtimeAccessibilityIdentifier("settings.channel.editor.models-hint")
      }
    }
    .runtimeAccessibilityIdentifier("settings.channel.editor.models")
  }

  @ViewBuilder
  private var credentialSection: some View {
    if isChatGPTAccount {
      if let channel = persistedChannel,
        channel.providerID == ChatGPTPlanContract.providerID,
        let service = settingsStore.chatGPTPlan
      {
        ChatGPTAccountSection(channel: channel, settingsStore: settingsStore, service: service)
      } else {
        Text("先点右下「保存」，再在这里用 ChatGPT 登录。")
          .font(Tokens.V1.Text.meta.font)
          .foregroundStyle(Tokens.V1.Color.ink3)
      }
    } else if isLocalEngine {
      Label("本地引擎无需 API 密钥", systemImage: "lock.shield")
        .font(Tokens.V1.Text.label.font)
        .foregroundStyle(Tokens.V1.Color.ink3)
    } else if usesDraftSecretFields {
      // 新建或改了目标:密钥是草稿,按右下「保存」时和配置一起写进钥匙串;没有单独的「保存」。
      VStack(alignment: .leading, spacing: Tokens.V1.Space.sm) {
        LabeledField(label: apiKeyLabel) {
          SecureField("粘贴密钥", text: $apiKeyDraft)
            .focused($isNewKeyFocused)
        }
        .runtimeAccessibilityIdentifier("settings.channel.editor.apikey")
        if isVolcengineASR {
          LabeledField(label: accessTokenLabel) {
            SecureField("粘贴密钥", text: $accessTokenDraft)
          }
        }
      }
    } else {
      let channel = persistedChannel ?? probeChannel
      VStack(alignment: .leading, spacing: Tokens.V1.Space.sm) {
        SecretRow(
          label: apiKeyLabel,
          summary: secretDigest.summary(slot: .apiKey, forChannel: channel),
          draft: $apiKeyDraft,
          onSave: { submitted in
            let owner = presentation
            let saved = try await settingsStore.saveSecretDraft(
              submitted, slot: .apiKey, forChannel: channel)
            if owner == presentation { reboundChannel = saved }
          },
          focusRequest: keyFocusRequest
        )
        .runtimeAccessibilityIdentifier("settings.channel.editor.apikey")
        if isVolcengineASR {
          SecretRow(
            label: accessTokenLabel,
            summary: secretDigest.summary(slot: .accessToken, forChannel: channel),
            draft: $accessTokenDraft,
            onSave: { submitted in
              let owner = presentation
              let saved = try await settingsStore.saveSecretDraft(
                submitted, slot: .accessToken, forChannel: channel)
              if owner == presentation { reboundChannel = saved }
            }
          )
        }
      }
    }
  }

  private var apiKeyLabel: String {
    isVolcengineASR ? "API Key（新版控制台，推荐）" : "API Key"
  }

  private let accessTokenLabel = "Access Token（旧版鉴权，备用）"

  /// 表单里填了还没存的密钥;本机引擎和 ChatGPT 渠道没有密钥。
  private var secretDrafts: [ProviderSecretSlot: String] {
    guard !isChatGPTAccount, !isLocalEngine else { return [:] }
    var drafts: [ProviderSecretSlot: String] = [.apiKey: apiKeyDraft]
    if isVolcengineASR { drafts[.accessToken] = accessTokenDraft }
    return drafts.filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
  }

  private func roleToggle(_ role: ProviderRole) -> Binding<Bool> {
    Binding(
      get: { supportedRoles.contains(role) },
      set: { isOn in
        if isOn {
          supportedRoles.insert(role)
        } else {
          supportedRoles.remove(role)
        }
      }
    )
  }

  private var providerSelection: Binding<String> {
    Binding(
      get: { providerID },
      set: { newID in
        if let persisted = persistedChannel,
          (persisted.providerID == ChatGPTPlanContract.providerID)
            != (newID == ChatGPTPlanContract.providerID)
        {
          saveError =
            ProviderChannelError.authenticationTypeChangeRequiresNewChannel.localizedDescription
          return
        }
        saveError = nil
        let previous = registry.providers.first { $0.id == providerID }
        providerID = newID
        let descriptor = registry.providers.first { $0.id == newID }
        if descriptor?.authentication == .chatGPTAccount,
          name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
          name = "ChatGPT"
        }
        // 换供应商 = 换一套协议默认值;但 Base URL 与模型列表只在用户没动过
        // (为空或仍是上一个预设的默认)时才替换,手填值一律保留——在下拉里
        // 碰一下别的供应商不该把中转站配置静默重置成官方默认。
        baseURL = ChannelPresetSwitchPolicy.resolvedBaseURL(
          current: baseURL,
          previousDefault: previous?.defaultBaseURL ?? "",
          newDefault: descriptor?.defaultBaseURL ?? ""
        )
        appID = ""
        availableModels = ChannelPresetSwitchPolicy.resolvedModels(
          current: availableModels,
          previousDefault: Self.defaultModels(of: previous),
          newDefault: Self.defaultModels(of: descriptor)
        )
        // 能力集合仍收敛到它真支持的角色——别家的角色留着只会在运行时报能力不匹配。
        supportedRoles = supportedRoles.intersection(descriptor?.supportedRoles ?? [])
        if supportedRoles.isEmpty {
          supportedRoles = descriptor?.supportedRoles ?? []
        }
        connectionState = .idle
      }
    )
  }

  private static func defaultModels(of descriptor: ProviderDescriptor?) -> [String] {
    let defaultModel = descriptor?.defaultModel ?? ""
    return defaultModel.isEmpty ? [] : [defaultModel]
  }

  private func addModelDraft() {
    let trimmed = newModelDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    if !availableModels.contains(trimmed) {
      availableModels.append(trimmed)
    }
    newModelDraft = ""
  }

  /// 右下「保存」:建渠道或改渠道,连同表单里的密钥草稿在 store 的同一次保存里生效
  /// 成功才关闭本次表单，写入未证实时保留草稿供重试。
  /// 新建 ChatGPT 账户渠道例外:保存后留在表单里登录。
  private func saveChannel() {
    guard !submitting, !settingsStore.savingCredentials else { return }
    resetProbeResults()
    saveError = nil
    let persisted = persistedChannel
    var draft = persisted ?? probeChannel
    draft.name = name
    draft.providerID = providerID
    draft.baseURL = baseURL
    draft.appID = appID
    draft.supportedRoles = supportedRoles
    // ChatGPT 的模型来自账户目录，不用打开表单时的旧目录覆盖它。
    draft.availableModels = isChatGPTAccount ? (persisted?.availableModels ?? []) : availableModels
    let secrets = secretDrafts
    let assignments = choices
    guard assignments[.meetingQA] == nil || qaEnabled else {
      saveError = "用途或可用模型有变化，请重新选择。"
      return
    }
    if secrets.isEmpty {
      // 只改配置不等钥匙串，保存返回时即可重开并读到新模型列表。
      do {
        if let persisted {
          try settingsStore.requireCurrent(persisted)
          if draft != persisted || !assignments.isEmpty {
            try settingsStore.updateChannel(draft, choices: assignments)
          }
        } else {
          let created = try settingsStore.createChannel(
            id: draft.id, name: draft.name, providerID: draft.providerID,
            baseURL: draft.baseURL, appID: draft.appID, supportedRoles: draft.supportedRoles,
            availableModels: draft.availableModels)
          if isChatGPTAccount {
            createdChannel = created
            return
          }
        }
        dismiss()
      } catch {
        saveError = error.localizedDescription
      }
      return
    }
    guard let owner = presentation else { return }
    submitting = true
    Task { @MainActor in
      defer { submitting = false }
      do {
        if let persisted { try settingsStore.requireCurrent(persisted) }
        _ = try await settingsStore.saveChannelDraft(
          draft, creating: persisted == nil, secrets: secrets, choices: assignments)
        guard owner == presentation else { return }
        dismiss()
      } catch {
        guard owner == presentation else { return }
        saveError = error.localizedDescription
      }
    }
  }

  /// 测试结果回到空白,还在跑的测试和拉取作废(换目标、改密钥、改地址、测试模型变了)。
  private func resetProbeResults() {
    connectionState = .idle
    probeGeneration = UUID()
    invalidateModels()
  }

  private func invalidateModels() {
    modelRequest = nil
    modelsHint = nil
    pickerSource = nil
  }

  private func fetchModels() {
    guard canProbe, modelRequest == nil else { return }
    let request = UUID()
    modelRequest = request
    modelsHint = nil
    let channel = probeChannel
    let model = testModel
    let draftKey = apiKeyDraft
    let version = probeVersion
    let creating = persistedChannel == nil
    func current() -> Bool {
      modelRequest == request && version == probeVersion && !Task.isCancelled
    }
    Task { @MainActor in
      guard current() else { return }
      defer {
        if modelRequest == request { modelRequest = nil }
      }
      do {
        let client = try await settingsStore.channelProbeClient(
          forChannel: channel, model: model.isEmpty ? "model-list-probe" : model,
          apiKey: draftKey, editing: version, creating: creating)
        guard current() else { return }
        let models = await client.availableModels()
        guard current() else { return }
        if let models, !models.isEmpty {
          pickerSource = models
        } else {
          modelsHint = "该服务商未提供模型列表，请手动添加（注意大小写）"
        }
      } catch {
        guard current() else { return }
        modelsHint = error.localizedDescription
      }
    }
  }

  /// 真发一次最短的对话请求:能不能连通、是不是那个模型在答话、慢不慢,一次说清。
  /// 失败只呈现类型化安全建议；凭证与响应正文不进入建议。
  /// 用表单草稿:地址、模型和没保存的密钥都以用户正在看的为准。
  private func runConnectionTest() {
    guard canProbe, connectionState != .running else { return }
    let version = probeVersion
    connectionState = .running
    let generation = UUID()
    probeGeneration = generation
    let capturedChannel = probeChannel
    let capturedModel = testModel
    let capturedKey = apiKeyDraft
    let creating = persistedChannel == nil
    let context = LLMFailureContext(
      feature: .connectionTest, channelID: capturedChannel.id,
      providerID: capturedChannel.providerID, model: capturedModel, baseURL: capturedChannel.baseURL
    )
    Task { @MainActor in
      let result = await ConnectionTestRunner.runAsync(context: context) {
        guard probeGeneration == generation, version == probeVersion else {
          throw CancellationError()
        }
        let client = try await settingsStore.channelProbeClient(
          forChannel: capturedChannel, model: capturedModel, apiKey: capturedKey,
          editing: version, creating: creating)
        guard probeGeneration == generation, version == probeVersion else {
          throw CancellationError()
        }
        return client
      }
      guard probeGeneration == generation, version == probeVersion, !Task.isCancelled else { return }
      connectionState = result
    }
  }
}

private struct ModelPicker {
  let candidates: [String]
  let saveOrder: [String]
  var selected: Set<String>
  var search = ""

  init(existing: [String], fetched: [String]) {
    var seen = Set<String>()
    let stored = existing.filter { seen.insert($0).inserted }
    let initial = seen
    let additions = fetched.filter { seen.insert($0).inserted }
    candidates = (stored + additions).sorted { lhs, rhs in
      let order = lhs.compare(rhs, options: [.caseInsensitive, .numeric])
      return order == .orderedSame ? lhs < rhs : order == .orderedAscending
    }
    // 角色会回退到渠道首项，展示排序不能改变已有模型的优先级。
    saveOrder = stored + candidates.filter { !initial.contains($0) }
    selected = initial
  }

  var visible: [String] {
    search.isEmpty ? candidates : candidates.filter { $0.localizedCaseInsensitiveContains(search) }
  }
}

/// 勾选框：设计系统的勾，整行可点。读屏仍按系统勾选框念名称和勾选状态。
private struct ChannelCheckboxStyle: ToggleStyle {
  func makeBody(configuration: Configuration) -> some View {
    Button {
      configuration.isOn.toggle()
    } label: {
      HStack(spacing: Tokens.V1.Space.xs) {
        V1CheckboxMark(isOn: configuration.isOn)
        configuration.label.foregroundStyle(Tokens.V1.Color.ink)
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityRepresentation {
      Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.checkbox)
    }
  }
}

private struct ModelPickerView: View {
  @State var picker: ModelPicker
  let finish: ([String]?) -> Void
  @State private var listHeight: CGFloat = 0

  /// 外壳正文区放得下的清单高：去掉头、底栏、上下内距、搜索框、批量按钮和它们的间距。
  /// 只滚清单，搜索框和批量按钮留在原处。
  private static let listMaxHeight =
    Tokens.V1.Size.settingsSheetMaxHeight - 2 * Tokens.V1.Size.barHeight
    - 2 * Tokens.V1.Space.md - 2 * Tokens.V1.Size.control - 2 * Tokens.V1.Space.xs

  var body: some View {
    let visible = picker.visible
    SettingsSheetShell(
      "选择模型", status: "已选 \(picker.selected.count) / \(picker.candidates.count)"
    ) {
      VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
        V1TextField(
          placeholder: "搜索模型", text: $picker.search,
          identifier: "settings.channel.editor.search")
        HStack(spacing: Tokens.V1.Space.xs) {
          Button(picker.search.isEmpty ? "全选" : "全选搜索结果") {
            picker.selected.formUnion(visible)
          }
          .disabled(visible.allSatisfy(picker.selected.contains))
          .runtimeAccessibilityIdentifier("settings.channel.editor.select")
          Button(picker.search.isEmpty ? "取消全选" : "取消选择匹配项") {
            picker.selected.subtract(visible)
          }
          .disabled(picker.selected.isDisjoint(with: visible))
          .runtimeAccessibilityIdentifier("settings.channel.editor.clear")
        }
        .buttonStyle(.v1Quiet)
        // 无框按钮的字左缘和搜索框齐。
        .padding(.leading, -Tokens.V1.Space.sm)
        modelList(visible)
      }
    } footer: {
      Button("取消") { finish(nil) }
        .buttonStyle(.v1Outline)
        .keyboardShortcut(.cancelAction)
        .runtimeAccessibilityIdentifier("settings.channel.editor.cancel")
      Button("确认") { finish(picker.saveOrder.filter(picker.selected.contains)) }
        .buttonStyle(.v1Primary)
        .runtimeAccessibilityIdentifier("settings.channel.editor.confirm")
    }
    .scrollBounceBehavior(.basedOnSize)
  }

  private func modelList(_ visible: [String]) -> some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
        if visible.isEmpty {
          Text("没有匹配的模型").font(Tokens.V1.Text.body.font)
            .foregroundStyle(Tokens.V1.Color.ink2)
        }
        ForEach(visible, id: \.self) { model in
          Toggle(isOn: Binding(
            get: { picker.selected.contains(model) },
            set: { checked in
              if checked { picker.selected.insert(model) } else { picker.selected.remove(model) }
            }
          )) {
            Text(verbatim: model)
              .font(Tokens.V1.Text.body.font)
              .fixedSize(horizontal: false, vertical: true)
          }
          .toggleStyle(ChannelCheckboxStyle())
          .runtimeAccessibilityIdentifier("settings.channel.editor.option.\(model)")
        }
      }
      // 右边让开滚动条。
      .padding(.trailing, Tokens.V1.Space.lg)
      // 弹层按全部模型收高，搜索时不跟着变矮。
      .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
        if picker.search.isEmpty { listHeight = $0 }
      }
    }
    .id(picker.search)
    .frame(height: min(max(listHeight, 1), Self.listMaxHeight))
  }
}
