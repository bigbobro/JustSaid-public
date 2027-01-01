import AppKit
import JustSaidCore
import SwiftUI

// 2026-08-20 批4 拆分:自 ProviderSettingsView.swift 机械迁出,零行为变更。
// MARK: - 角色卡(只做选择)

/// 瘦身后的角色卡:渠道 + 模型 + 推理强度(LLM),不再出现 Base URL 与 API Key——
/// 那些在渠道管理区统一维护。各卡各自独立,互不同步。LLM 卡按 `LLMLane` 工作:
/// 会中总结拆成快、慢两张卡(10-01 三路配置),旧的按角色构造等同快路。
///
/// 公开是为了让 `UIHierarchyVerification` 能独立摆出卡片做反向断言
/// (卡内不得出现地址/密钥输入)。
/// 泛型类型里不能有 static stored property,常量挪到外面。
enum ChannelRoleCardConstants {
  static let automaticSelection = "automatic-language-routing"
  static let automaticLabel = "自动（Qwen3-ASR）"
}

public struct ChannelRoleCard<Extra: View>: View {
  private let role: ProviderRole
  /// LLM 卡对应的用途;非 LLM 角色为 nil。读写选择、档位与连接测试一律按它走,
  /// 慢路卡的改动不得落到共有的会中总结角色上。
  private let lane: LLMLane?
  private let registry: ProviderRegistry
  @ObservedObject private var settingsStore: ProviderSettingsStore
  private let secretDigest: any StoredSecretDigest
  private let connectionTestAction: (() -> Void)?
  private let modelAssetManager: LocalModelAssetManager?
  /// 开始中、记录中、结束中。只有会中速记组的「Pro 模式」「区分发言人」两行用它(记录中不能更改)。
  private let isRecording: Bool
  /// 挂在本组末尾的额外行。设计稿把「本机模型」并进会中速记、把「对象存储」并进
  /// 会后精转——它们是这个角色要配的东西,不是另一张卡。
  @ViewBuilder private let extraRows: () -> Extra

  @State private var lastSavedAt: Date?
  @State private var probeTask: Task<Void, Never>?
  @State private var connectionState: ConnectionTestState

  public init(
    role: ProviderRole,
    lane: LLMLane? = nil,
    registry: ProviderRegistry,
    settingsStore: ProviderSettingsStore,
    secretDigest: any StoredSecretDigest,
    connectionTestState: ConnectionTestState = .idle,
    connectionTestAction: (() -> Void)? = nil,
    modelAssetManager: LocalModelAssetManager? = nil,
    isRecording: Bool = false,
    @ViewBuilder extraRows: @escaping () -> Extra
  ) {
    self.role = lane?.role ?? role
    self.lane = lane ?? LLMLane(role: role)
    self.registry = registry
    self.settingsStore = settingsStore
    self.secretDigest = secretDigest
    self.connectionTestAction = connectionTestAction
    self.modelAssetManager = modelAssetManager
    self.isRecording = isRecording
    self.extraRows = extraRows
    _connectionState = State(initialValue: connectionTestState)
  }

  private var selection: RoleChannelSelection? {
    lane.map { settingsStore.selection(for: $0) } ?? settingsStore.selection(for: role)
  }

  /// 无障碍标识里的身份:快路沿用旧 `liveSummaryLLM`,慢路、会中问答各单独一个,其余照旧按角色。
  private var identifierKey: String {
    switch lane {
    case .slowSummary: return "liveSummarySlowLLM"
    case .meetingQA: return "meetingQALLM"
    default: return role.rawValue
    }
  }

  private var title: String {
    lane?.displayName ?? role.displayName
  }

  private var selectionIssue: String? {
    lane.flatMap { settingsStore.selectionIssue(for: $0) }
  }

  private var channel: ProviderChannel? {
    selection.flatMap { settingsStore.configuration.channel(id: $0.channelID) }
  }

  /// 缺少配置时保留默认描述符供本机引擎展示。LLM 选择器另行显示缺失状态。
  private var effectiveChannel: ProviderChannel {
    channel ?? registry.defaultChannel(for: role)
  }

  private var channels: [ProviderChannel] {
    var listed = settingsStore.channelsSupporting(role: role)
    if role == .liveTranscriber {
      for descriptor in LiveTranscriberProviderPresentation.descriptors(in: registry)
      where !listed.contains(where: { $0.providerID == descriptor.id }) {
        listed.append(localTranscriberCandidate(for: descriptor))
      }
    }
    guard !role.isLLMRole, !listed.contains(where: { $0.id == effectiveChannel.id }) else {
      return listed
    }
    return [effectiveChannel] + listed
  }

  private func localTranscriberCandidate(for descriptor: ProviderDescriptor) -> ProviderChannel {
    let id = "local-transcriber-option.\(descriptor.id)"
    return ProviderChannel(
      id: id,
      name: descriptor.displayName,
      providerID: descriptor.id,
      baseURL: descriptor.defaultBaseURL,
      appID: "",
      secretReference: "channel.\(id)",
      supportedRoles: [.liveTranscriber],
      availableModels: descriptor.defaultModel.isEmpty ? [] : [descriptor.defaultModel]
    )
  }

  private var binding: RoleProviderBinding { settingsStore.binding(for: role) }

  private var connectionTestSubject: ProviderSettingsStore.ProbeVersion? {
    let slot = lane.map { ProviderSelectionSlot(lane: $0) } ?? ProviderSelectionSlot(role: role)
    return settingsStore.probeVersion(channel: effectiveChannel, slot: slot)
  }

  private var descriptor: ProviderDescriptor? {
    registry.provider(id: effectiveChannel.providerID, for: role)
  }

  private var missingBatchChannel: Bool {
    role == .batchASR && !settingsStore.hasAssignedBatchChannel
  }

  private var isVolcengineASR: Bool {
    role == .batchASR && descriptor?.asrVendorKind == .volcengine
  }

  /// 选的是 ChatGPT 计划用量渠道:模型来自账户目录,用量不按量计费。
  private var isChatGPTChannel: Bool {
    descriptor?.authentication == .chatGPTAccount
  }

  private func modelLabel(_ model: String) -> String {
    effectiveChannel.modelDisplayNames?[model] ?? model
  }

  private var selectedModelLabel: String {
    let model = modelTextBinding.wrappedValue
    guard !model.isEmpty else { return "请选择模型" }
    return effectiveChannel.availableModels.contains(model)
      ? modelLabel(model) : "\(modelLabel(model))（已不可用）"
  }

  @Environment(\.openSettingsChannel) private var openChannel
  @State private var selectionError: String?

  private var subtitle: String? {
    switch lane {
    case .slowSummary: return "用在话题和待办"
    case .meetingQA: return "用在提问和视角"
    case .fastSummary: return "用在实时小结、标记重点、认发言人"
    case .minutes: return nil
    case nil: return role == .batchASR ? "按时长计费" : nil
    }
  }

  private var channelDetail: String? {
    if role == .liveTranscriber {
      if isAutomaticSelection || descriptor?.requiresAPIKey == false { return nil }
      return "按用量计费"
    }
    guard channel != nil, role.isLLMRole else { return nil }
    return isChatGPTChannel ? "消耗 ChatGPT 用量" : "按用量计费"
  }

  public var body: some View {
    SettingsFormGroup(title, hint: subtitle) {
      channelRow
      if let selectionError { SettingsFormNote(selectionError, tone: .warn) }

      // 「转写引擎」下一行「Pro 模式」(PR-10):只对「自动」与 Qwen3-ASR 画,换成别的引擎整行不画,
      // 开关记的选择不变。清单里没有 Pro 这项能力(清单不可用)也不画。
      if role == .liveTranscriber, let modelAssetManager, showsProModeRow(modelAssetManager) {
        ProModeSettingsRow(
          manager: modelAssetManager, settingsStore: settingsStore, isRecording: isRecording)
      }

      // Pro 下面一行「区分发言人」(local-speaker-diarization 票 06):只对用采集时间的本机引擎画
      // (「自动」、Qwen3-ASR、SenseVoice),苹果与云端引擎不分人,整行不画,开关记的选择不变。
      if role == .liveTranscriber, let modelAssetManager,
        showsSpeakerDiarizationRow(modelAssetManager)
      {
        SpeakerDiarizationSettingsRow(
          manager: modelAssetManager, settingsStore: settingsStore, isRecording: isRecording)
      }

      if missingBatchChannel {
        SettingsFormRow("识别版本") {
          Text("未选择").font(Tokens.V1.Text.label.font).foregroundStyle(Tokens.V1.Color.ink3)
        }
      } else if isVolcengineASR {
        asrResourceRow
      } else if role.isLLMRole ? channel?.supportedRoles.contains(role) == true
        : role != .liveTranscriber || descriptor?.requiresAPIKey == true
      {
        modelRow
      }

      if role.isLLMRole, channel?.supportedRoles.contains(role) == true {
        reasoningRow
      }
      // 两句都说的是上面「推理强度」。档位被换掉要你重选,用警示;中高档的后果只是提醒,灰字。
      if role.isLLMRole, channel != nil {
        if let notice = reasoningFallbackNotice { SettingsFormNote(notice, tone: .warn) }
        if let hint = reasoningHint { SettingsFormNote(hint) }
      }

      if role.isLLMRole, isChatGPTChannel {
        ChatGPTUsageRow()
      }

      // 缺失引用不能让出厂渠道看起来已经生效。
      if let selectionIssue, selection != nil {
        SettingsFormNote(selectionIssue, tone: .warn)
      }

      // 「当前生效」只在它**和你刚选的不一样**时才说话,用警示写明差在哪(ui-polish D-11)。
      //
      // 原来每组底部都有一行「当前生效:DeepSeek · deepseek-flash · 密钥 ····ddqe」,
      // 和正上方三个下拉一字不差。它真正该守的是下拉里看不到的落差:密钥没填、
      // 存的模型不在渠道列表里;没有落差就什么都不显示(设计系统:没有状态就什么都不显示)。
      // 选择失效时没有「生效中」的配置,不能拿兜底展示的渠道冒充。
      // 说的是上面的渠道、模型和密钥,排在附加行(对象存储、本机模型)之前,免得和那几行自己的提示挨着。
      if !missingBatchChannel, selectionIssue == nil, hasEffectiveGap {
        SettingsFormNote(
          ProviderEffectiveSummary.text(segments: effectiveSegments, savedAt: lastSavedAt),
          tone: .warn)
      }

      extraRows()
    } accessory: {
      if let openChannel, let channel, let descriptor, descriptor.authentication != .none {
        Button("渠道详情") { openChannel(channel) }
          .buttonStyle(.plain)
          .font(Tokens.V1.Text.strong.font)
          .foregroundStyle(Tokens.V1.Color.accent)
          .runtimeAccessibilityIdentifier("settings.role-detail.\(identifierKey)")
      }
      if role.isLLMRole || isVolcengineASR {
        Button(connectionState.isRunning ? "测试中…" : "测试连接") {
          if let connectionTestAction {
            connectionTestAction()
          } else if isVolcengineASR {
            runBatchASRConnectionTest()
          } else {
            runRoleConnectionTest()
          }
        }
        .buttonStyle(.v1Outline)
        .disabled(
          connectionState.isRunning || missingBatchChannel
            || (role.isLLMRole && channel?.supportedRoles.contains(role) != true))
        .runtimeAccessibilityIdentifier("settings.role-test.\(identifierKey)")
      }
    } titleAccessory: {
      if lane == .minutes || lane == .meetingQA {
        // 图标按钮本身的左右留白已约 8 点，保留原点击面积。
        NoteImageHelp(key: identifierKey)
          .padding(.leading, -Tokens.V1.Space.xs)
          .frame(height: .zero)
      }
    } feedback: { split in
      connectionTestResult(split: split)
    }
    .runtimeAccessibilityIdentifier("settings.role-card.\(identifierKey)")
    .onDisappear {
      probeTask?.cancel()
      connectionState = .idle
    }
    // 测的对象变了(渠道、模型、模型版本、Key),上一次的结果不再说明现在的配置,清掉(PR #338 评审 S3)。
    .onChange(of: connectionTestSubject) { _, _ in
      probeTask?.cancel()
      connectionState = .idle
    }
  }

  /// 组头测试的结果只排一次，随左栏一起移动。识别测试中按钮已写着「测试中…」。
  @ViewBuilder
  private func connectionTestResult(split: Bool) -> some View {
    if connectionState != .idle, !(isVolcengineASR && connectionState.isRunning) {
      ConnectionTestResult(state: connectionState, kind: isVolcengineASR ? .recognition : .llm)
        .runtimeAccessibilityIdentifier("settings.role-test-result.\(identifierKey)")
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, split ? 0 : Tokens.V1.Space.s2xs)
    }
  }

  /// 渠道行。下拉只列**声明支持该角色**的渠道——能力不兼容的选项不该出现在界面上。
  /// 连接测试放在用途组头，复用对应角色与用途的探针。
  /// 会后精转选豆包时也有「测试连接」(2026-12-08):只发一次查询、不建任务不计费,
  /// 见 `BatchASRConnectionTest`;另有一个「怎么申请」。会中速记(本机引擎)没有测试入口。
  private var isAutomaticSelection: Bool {
    channelSelection.wrappedValue == ChannelRoleCardConstants.automaticSelection
  }

  @ViewBuilder
  private var channelRow: some View {
    SettingsFormRow(
      role == .liveTranscriber ? "转写引擎" : "渠道",
      labelDetail: channelDetail,
      isFirst: true
    ) {
      V1Dropdown(
        value: isAutomaticSelection ? ChannelRoleCardConstants.automaticLabel : currentChannelLabel,
        identifier: "settings.channel-select.\(identifierKey)"
      ) {
        if role == .liveTranscriber {
          Button(ChannelRoleCardConstants.automaticLabel) {
            channelSelection.wrappedValue = ChannelRoleCardConstants.automaticSelection
          }
        }
        ForEach(channels) { candidate in
          Button(channelLabel(candidate)) { channelSelection.wrappedValue = candidate.id }
            .disabled(isChannelDisabled(candidate))
        }
      }
      .frame(width: Tokens.V1.Size.settingsModelField)
      .help(isAutomaticSelection ? ChannelRoleCardConstants.automaticLabel : currentChannelLabel)

      // 选的是豆包（火山引擎）时给一个申请教程入口，打开随包的本地 HTML。
      if isVolcengineASR {
        Button("怎么申请") { BundledTutorial.doubaoASR.open() }
          .buttonStyle(.v1Outline)
          .help("打开豆包录音文件识别的申请教程")
          .runtimeAccessibilityIdentifier("settings.tutorial.doubao")
      }
    }
  }

  /// 模型行。渠道声明了列表就只能从列表挑(不支持的组合在界面上就不存在);
  /// 空列表 = 不约束,保留自由填写(很多网关不实现 /models)。
  /// 推理强度另起一行，为每个控件保留完整的操作宽度。
  @ViewBuilder
  private var modelRow: some View {
    SettingsFormRow("模型") {
      if isChatGPTChannel, effectiveChannel.availableModels.isEmpty {
        Text("先在渠道管理里用 ChatGPT 登录，获取模型目录")
          .font(Tokens.V1.Text.meta.font)
          .foregroundStyle(Tokens.V1.Color.ink3)
      } else if effectiveChannel.availableModels.isEmpty {
        V1TextField(
          placeholder: "自由填写，如 deepseek-flash", text: modelTextBinding,
          identifier: "settings.model-input.\(identifierKey)"
        )
        .frame(width: Tokens.V1.Size.settingsModelField)
        .background { SettingsEditorViewport() }
        .accessibilityLabel("模型名称")
      } else {
        V1Dropdown(
          value: selectedModelLabel,
          identifier: "settings.model-select.\(identifierKey)"
        ) {
          ForEach(effectiveChannel.availableModels, id: \.self) { model in
            Button(modelLabel(model)) { modelTextBinding.wrappedValue = model }
          }
        }
        .frame(width: Tokens.V1.Size.settingsModelField)
      }
    }
    .runtimeAccessibilityIdentifier("settings.model.\(identifierKey)")
  }

  private func reasoningLabel(_ level: ReasoningEffortLevel) -> String {
    if let executed = registry.provider(id: effectiveChannel.providerID, for: role)?
      .reasoningExecutionLevels[level], executed != level
    {
      return "\(level.displayName)（实际用\(executed.displayName)档）"
    }
    return level.displayName
  }

  private var reasoningRow: some View {
    SettingsFormRow("推理强度") {
      // 下拉只列渠道声明内的档；等效档在选项和当前值旁注明。
      V1Dropdown(
        value: reasoningLabel(reasoningBinding.wrappedValue),
        identifier: "settings.reasoning.\(identifierKey)"
      ) {
        ForEach(supportedReasoningLevels, id: \.self) { level in
          Button(reasoningLabel(level)) { reasoningBinding.wrappedValue = level }
        }
      }
      .frame(width: Tokens.V1.Size.settingsModelField)
    }
    .runtimeAccessibilityIdentifier("settings.reasoning-row.\(identifierKey)")
  }

  private var supportedReasoningLevels: [ReasoningEffortLevel] {
    lane.map { settingsStore.supportedReasoningLevels(for: $0) }
      ?? settingsStore.supportedReasoningLevels(for: role)
  }

  private var effectiveReasoning: ReasoningEffortLevel {
    lane.map { settingsStore.effectiveReasoningEffort(for: $0) }
      ?? settingsStore.effectiveReasoningEffort(for: role)
  }

  /// 火山精转的模型版本是角色级资源选择,不进渠道模型列表。
  @ViewBuilder
  private var asrResourceRow: some View {
    SettingsFormRow("识别版本") {
      ChannelAssignmentPicker(channel: effectiveChannel, slot: .batchASR,
        registry: registry, store: settingsStore, onError: { selectionError = $0 })
        .frame(width: Tokens.V1.Size.settingsModelField, alignment: .trailing)
    }
    .runtimeAccessibilityIdentifier("settings.model.\(role.rawValue)")
  }

  private var effectiveSegments: [String?] {
    if role == .liveTranscriber, binding.usesAutomaticLanguageRouting {
      return ["自动路由 · Qwen3-ASR 质量优先"]
    }
    let channelName = effectiveChannel.name
    if isVolcengineASR {
      let key = secretDigest.summary(slot: .apiKey, forChannel: effectiveChannel)
      let model = binding.selectedASRResourceID == "volc.bigasr.auc" ? "模型 1.0" : "模型 2.0"
      if key == .loading { return [channelName, model] }
      return [
        channelName, model,
        // 新版 API Key 和旧版 APP ID 都没有时照实写「密钥 未填」,不说「旧版鉴权未配置」(ui-polish D-10)。
        key == .unconfirmed ? "读不到密钥" : key.suffix != nil || effectiveChannel.appID.isEmpty
          ? ProviderEffectiveSummary.keySegment(label: "密钥", suffix: key.suffix)
          : "旧版 APP ID \(effectiveChannel.appID)",
      ]
    }
    if isChatGPTChannel {
      return [channelName, selectedModelLabel, "ChatGPT 计划用量"]
    }
    let model = selection?.model ?? effectiveChannel.availableModels.first ?? ""
    if descriptor?.requiresAPIKey == false {
      return [channelName, model]
    }
    let key = secretDigest.summary(slot: .apiKey, forChannel: effectiveChannel)
    if key == .loading { return [channelName, model] }
    return [
      channelName,
      model,
      key == .unconfirmed ? "读不到密钥"
        : ProviderEffectiveSummary.keySegment(label: "密钥", suffix: key.suffix),
    ]
  }

  /// 实际生效的和下拉里看得到的不一样:凭证没有、存的模型不在渠道列表里(ui-polish D-11)。
  /// 钥匙串还没读完时不算,免得一闪。ChatGPT 渠道的模型状态在模型下拉里已经写着。
  private var hasEffectiveGap: Bool {
    if role == .liveTranscriber, binding.usesAutomaticLanguageRouting { return false }
    // 豆包的识别版本由资源 ID 决定，模型清单里只有出厂那一版的名字，不能拿来比。
    if !isChatGPTChannel, !isVolcengineASR, !effectiveChannel.availableModels.isEmpty,
      let model = selection?.model, !model.isEmpty,
      !effectiveChannel.availableModels.contains(model)
    {
      return true
    }
    guard isVolcengineASR || descriptor?.requiresAPIKey == true else { return false }
    let key = secretDigest.summary(slot: .apiKey, forChannel: effectiveChannel)
    switch key {
    case .loading: return false
    // 上面渠道表里这一条已经写着「凭证待确认」，每个用途下不再各说一遍。
    case .unconfirmed: return false
    default:
      if key.suffix != nil { return false }
      return !(isVolcengineASR && !effectiveChannel.appID.isEmpty)
    }
  }

  private func showsProModeRow(_ manager: LocalModelAssetManager) -> Bool {
    guard manager.snapshot(forCapabilityID: LocalModelKnownIDs.qwenLivePro) != nil else {
      return false
    }
    return binding.usesAutomaticLanguageRouting
      || effectiveChannel.providerID == LocalModelKnownIDs.qwenProvider
  }

  private func showsSpeakerDiarizationRow(_ manager: LocalModelAssetManager) -> Bool {
    guard manager.snapshot(forCapabilityID: LocalModelKnownIDs.speakerDiarization) != nil else {
      return false
    }
    return binding.usesAutomaticLanguageRouting
      || effectiveChannel.providerID == LocalModelKnownIDs.qwenProvider
      || effectiveChannel.providerID == LocalModelKnownIDs.sensevoiceProvider
  }

  private func isChannelDisabled(_ candidate: ProviderChannel) -> Bool {
    guard role == .liveTranscriber else { return false }
    guard candidate.providerID == LocalModelKnownIDs.sensevoiceProvider else { return false }
    guard let manager = modelAssetManager else { return false }
    return manager.snapshot(forCapabilityID: LocalModelKnownIDs.sensevoiceLive)?.isReady != true
  }

  private var currentChannelLabel: String {
    if missingBatchChannel { return selection == nil ? "请选择渠道" : "原渠道不可用" }
    if role.isLLMRole && channel == nil {
      if selection != nil { return "原渠道已删除" }
      return channels.isEmpty ? "请先新建渠道" : "请选择渠道"
    }
    return channelLabel(effectiveChannel)
  }

  private func channelLabel(_ candidate: ProviderChannel) -> String {
    if isChannelDisabled(candidate) {
      return "\(candidate.name)（请先在下方下载）"
    }
    return settingsStore.connectionTitle(candidate)
  }

  private var channelSelection: Binding<String> {
    Binding(
      get: {
        if role == .liveTranscriber, binding.usesAutomaticLanguageRouting {
          return ChannelRoleCardConstants.automaticSelection
        }
        return effectiveChannel.id
      },
      set: { newValue in
        if newValue == ChannelRoleCardConstants.automaticSelection {
          settingsStore.selectAutomaticLiveTranscriberRouting()
        } else if let candidate = channels.first(where: { $0.id == newValue }) {
          if isChannelDisabled(candidate) { return }
          if settingsStore.configuration.channel(id: newValue) == nil {
            if let lane {
              settingsStore.selectProvider(id: candidate.providerID, for: lane)
            } else {
              settingsStore.selectProvider(id: candidate.providerID, for: role)
            }
          } else {
            selectChannel(newValue)
          }
        } else {
          selectChannel(newValue)
        }
        lastSavedAt = Date()
      }
    )
  }

  private var modelTextBinding: Binding<String> {
    Binding(
      get: { selection?.model ?? "" },
      set: { newValue in
        select(newValue)
      }
    )
  }

  private func selectChannel(_ channelID: String) {
    do {
      if let lane {
        try settingsStore.selectChannel(channelID: channelID, for: lane)
      } else {
        try settingsStore.selectChannel(channelID: channelID, for: role)
      }
      selectionError = nil
    } catch {
      selectionError = error.localizedDescription
    }
  }

  private func select(_ model: String) {
    if selection == nil { selectChannel(effectiveChannel.id) }
    do {
      if let lane {
        try settingsStore.selectModel(model, for: lane)
      } else {
        try settingsStore.selectModel(model, for: role)
      }
      selectionError = nil
      lastSavedAt = Date()
    } catch {
      selectionError = error.localizedDescription
    }
  }

  private var reasoningBinding: Binding<ReasoningEffortLevel> {
    Binding(
      get: { effectiveReasoning },
      set: { newValue in
        if let lane {
          settingsStore.updateReasoningEffort(newValue, for: lane)
        } else {
          settingsStore.updateReasoningEffort(newValue, for: role)
        }
        lastSavedAt = Date()
      }
    )
  }

  /// 选的档位渠道不支持、被换成了别的档。
  private var reasoningFallbackNotice: String? {
    lane.map { settingsStore.reasoningFallbackNotice(for: $0) }
      ?? settingsStore.reasoningFallbackNotice(for: role)
  }

  private var reasoningHint: String? {
    switch role {
    case .liveSummaryLLM:
      // 高档思考可能拖过会中总结的首帧墙(等不到首帧 45 秒即放弃本轮)——
      // 不拦用户选(快的渠道如 DeepSeek 用得上),但选到「中」及以上要照实提示。
      if effectiveReasoning >= .medium {
        return "中、高会更慢"
      }
      return nil
    case .minutesLLM:
      // 这里原来有一句「会后纪要不赶时间,默认取这家可用的最高档。」——
      // 它不是后果,是解释,而且挂在警告样式下像是出了事(设计系统原则 1)。
      // 当前档位下拉自己写着,不用再说一遍。
      return nil
    case .liveTranscriber, .batchASR:
      return nil
    }
  }

  /// 探针走角色解析入口,拿到的是该角色当前真正生效的渠道与模型;推理档由
  /// `makeConnectionTestLLMClient` 强制降到「关闭」——纪要角色配置高档时,
  /// 高档思考在 30 秒外层硬超时内可能出不了首句,按原档发就是假超时(08-13 D3)。
  private func runRoleConnectionTest() {
    guard connectionState != .running else { return }
    let version = connectionTestSubject
    connectionState = .running
    let lane = lane
    let role = role
    let context =
      lane.map { settingsStore.failureContext(feature: .connectionTest, lane: $0) }
      ?? settingsStore.failureContext(feature: .connectionTest, role: role)
    probeTask = Task { @MainActor in
      guard !Task.isCancelled, version == connectionTestSubject else { return }
      let result = await ConnectionTestRunner.runAsync(context: context) {
        let slot = lane.map { ProviderSelectionSlot(lane: $0) } ?? ProviderSelectionSlot(role: role)
        return try await settingsStore.roleProbeClient(for: slot)
      }
      guard !Task.isCancelled, version == connectionTestSubject else { return }
      connectionState = result
    }
  }
}

extension ChannelRoleCard {
  /// 会后精转(豆包)的「测试连接」:探针只查询、不提交,见 `ProviderSettingsStore.testBatchASRConnection`。
  fileprivate func runBatchASRConnectionTest() {
    guard connectionState != .running else { return }
    let version = connectionTestSubject
    connectionState = .running
    probeTask = Task { @MainActor in
      guard !Task.isCancelled, version == connectionTestSubject else { return }
      let result = await BatchASRConnectionTest.run(settingsStore: settingsStore)
      guard !Task.isCancelled, version == connectionTestSubject else { return }
      connectionState = result
    }
  }
}

/// 会后精转「测试连接」的结果投影。文字全部沿用现有字样,不新造:
/// 通过 = 对象存储测试连接的「连接成功」;HTTP 401/403 或 2xx 鉴权错误码 = 会后精转失败「精转服务拒绝了请求，密钥或权限不对」;
/// 网络错误 = 模型渠道测试连接对同一错误的说法(`LLMRecoveryAdvice`,如「当前未连接网络，请连接网络后再试」);
/// 其余失败(配置不全、别的状态码)照对象存储测试连接的做法显示错误本身的说明。
@MainActor
public enum BatchASRConnectionTest {
  public static func run(settingsStore: ProviderSettingsStore) async -> ConnectionTestState {
    let context = settingsStore.failureContext(feature: .connectionTest, role: .batchASR)
    let started = Date()
    do {
      try await settingsStore.testBatchASRConnection()
      try Task.checkCancellation()
      return .succeeded(
        latencyMilliseconds: Int(Date().timeIntervalSince(started) * 1_000), replyPreview: "")
    } catch {
      return state(for: error, context: context)
    }
  }

  static func state(for error: Error, context: LLMFailureContext) -> ConnectionTestState {
    if error is CancellationError || (error as? URLError)?.code == .cancelled { return .idle }
    if Self.isCredentialRejection(error) {
      return .failed(
        message: PostMeetingFailureAdvice(cause: .transcriptionCredentials, reason: "").message)
    }
    if error is URLError, let advice = LLMRecoveryAdvice.project(error, context: context) {
      return .failed(message: advice.message)
    }
    return .failed(message: error.localizedDescription)
  }

  /// HTTP 401/403,或 2xx 但火山业务码是明确的鉴权错误(`authenticationStatusCodes`)。
  private static func isCredentialRejection(_ error: Error) -> Bool {
    if let status = (error as? HTTPTransportError)?.statusCode {
      return status == 401 || status == 403
    }
    if case .serviceFailed(let code, _, _) = error as? VolcengineBatchTranscriptionError {
      return VolcengineBatchTranscriptionProvider.authenticationStatusCodes.contains(code)
    }
    return false
  }
}

extension ChannelRoleCard where Extra == EmptyView {
  /// 按用途构造的 LLM 卡(会中快总结 / 会中慢总结 / 会后纪要)。
  public init(
    lane: LLMLane,
    registry: ProviderRegistry,
    settingsStore: ProviderSettingsStore,
    secretDigest: any StoredSecretDigest,
    connectionTestState: ConnectionTestState = .idle,
    connectionTestAction: (() -> Void)? = nil
  ) {
    self.init(
      role: lane.role,
      lane: lane,
      registry: registry,
      settingsStore: settingsStore,
      secretDigest: secretDigest,
      connectionTestState: connectionTestState,
      connectionTestAction: connectionTestAction,
      extraRows: { EmptyView() })
  }

  /// 不挂额外行的角色组(会中总结 = 快路 / 会后纪要)。
  public init(
    role: ProviderRole,
    registry: ProviderRegistry,
    settingsStore: ProviderSettingsStore,
    secretDigest: any StoredSecretDigest,
    connectionTestState: ConnectionTestState = .idle,
    connectionTestAction: (() -> Void)? = nil,
    modelAssetManager: LocalModelAssetManager? = nil
  ) {
    self.init(
      role: role,
      registry: registry,
      settingsStore: settingsStore,
      secretDigest: secretDigest,
      connectionTestState: connectionTestState,
      connectionTestAction: connectionTestAction,
      modelAssetManager: modelAssetManager,
      extraRows: { EmptyView() })
  }
}

private struct NoteImageHelp: View {
  let key: String
  @State private var presented = false
  @FocusState private var focused: Bool
  private let explanation = "截图可能发给模型，并产生费用"

  var body: some View {
    Button { focused = true; presented.toggle() } label: {
      Image(systemName: "info.circle")
        .foregroundStyle(Tokens.V1.Color.ink2)
    }
    .buttonStyle(.v1Icon.height(Tokens.V1.Size.controlSm))
    .focusable()
    .focused($focused)
    .onKeyPress(.escape) {
      guard presented else { return .ignored }
      presented = false
      return .handled
    }
    .onKeyPress(.space) { presented.toggle(); return .handled }
    .help(explanation)
    .accessibilityLabel("截图如何使用")
    .accessibilityHint(explanation)
    .runtimeAccessibilityIdentifier("settings.note-image.help.\(key)")
    .popover(isPresented: $presented) {
      Text(explanation)
        .font(Tokens.V1.Text.body.font)
        .foregroundStyle(Tokens.V1.Color.ink)
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: Tokens.V1.Size.popoverCompactWidth)
        .padding(Tokens.V1.Space.md)
        .runtimeAccessibilityIdentifier("settings.note-image.explanation")
    }
  }
}
