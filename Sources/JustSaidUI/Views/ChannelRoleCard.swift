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
  /// 「自动」选项名只写引擎,说明挪到行下(ui-polish D-11:原来下拉被截成「自动（Qwen3-ASR，质量…」)。
  static let automaticLabel = "自动（Qwen3-ASR）"
  static let automaticDetail = "质量优先，会有数秒延迟"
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

  /// 选择悬空(半迁移)或尚未选择时退回出厂默认渠道做展示——绝不渲染一张空卡。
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
    guard !listed.contains(where: { $0.id == effectiveChannel.id }) else {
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
    let model = modelPickerBinding.wrappedValue
    guard isChatGPTChannel else { return modelLabel(model) }
    guard !model.isEmpty else { return "请选择模型" }
    return effectiveChannel.availableModels.contains(model)
      ? modelLabel(model) : "\(modelLabel(model))（已不可用）"
  }

  private var subtitle: String {
    switch role {
    case .liveTranscriber:
      return descriptor?.requiresAPIKey == false ? "在本机转写，无需密钥。" : "云端按量使用，转写会中对话。"
    case .batchASR:
      return "云端按量使用，重新整理整场转写。"
    case .liveSummaryLLM:
      let source = isChatGPTChannel ? "使用 ChatGPT 计划用量" : "云端按量使用"
      switch lane {
      case .slowSummary:
        return "\(source)，约每 150 秒整理话题与待办。"
      case .meetingQA:
        return "\(source)，会中提问时才调用；没单独选过时跟随会中慢总结。"
      default:
        return "\(source)，约每 40 秒概括最近发言；标记与认名沿用此项。"
      }
    case .minutesLLM:
      return (isChatGPTChannel ? "使用 ChatGPT 计划用量" : "云端按量使用") + "，与会中两路分别选择。"
    }
  }

  public var body: some View {
    SettingsFormGroup(title, hint: subtitle) {
      channelRow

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

      if isVolcengineASR {
        asrResourceRow
      } else if role != .liveTranscriber || descriptor?.requiresAPIKey == true {
        modelRow
      }

      if role.isLLMRole {
        reasoningRow
      }

      if role.isLLMRole, isChatGPTChannel {
        ChatGPTUsageRow()
      }

      // 推理强度的提示是**后果**(选到中高档会中总结可能缺轮),不是解释,所以留着。
      if role.isLLMRole, let hint = reasoningHint {
        SettingsFormNote(hint, tone: .warn)
      }

      // 失效选择(渠道已删、渠道不再支持本角色、没填模型)照实说;卡面上仍退回默认渠道展示,
      // 但运行时不会悄悄换成它。
      if let selectionIssue {
        SettingsFormNote(selectionIssue, tone: .warn)
      }

      extraRows()

      // 「当前生效」只在它**和你刚选的不一样**时才说话,用警示写明差在哪(ui-polish D-11)。
      //
      // 原来每组底部都有一行「当前生效:DeepSeek · deepseek-flash · 密钥 ····ddqe」,
      // 和正上方三个下拉一字不差。它真正该守的是下拉里看不到的落差:密钥没填、凭证读不出、
      // 存的模型不在渠道列表里;没有落差就什么都不显示(设计系统:没有状态就什么都不显示)。
      // 选择失效时没有「生效中」的配置,不能拿兜底展示的渠道冒充。
      if selectionIssue == nil, hasEffectiveGap {
        SettingsFormNote(
          ProviderEffectiveSummary.text(segments: effectiveSegments, savedAt: lastSavedAt),
          tone: .warn)
      }

      // 连接测试的**结果**整行宽:出错时是一段带原因的长文,塞不进控件行。
      if case .recovery(let advice) = connectionState {
        LLMRecoveryNotice(advice: advice)
      } else if role.isLLMRole, let detail = connectionState.settingsNote {
        SettingsFormNote(detail, tone: connectionState.isFailure ? .warn : .meta)
      } else if isVolcengineASR, let detail = BatchASRConnectionTest.note(for: connectionState) {
        SettingsFormNote(detail, tone: connectionState.isFailure ? .warn : .meta)
          .runtimeAccessibilityIdentifier("settings.role-test-result.\(identifierKey)")
      }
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

  /// 渠道行。下拉只列**声明支持该角色**的渠道——能力不兼容的选项不该出现在界面上。
  /// 两个 LLM 角色在同一行右边带「测试连接」(08-13 D3:纪要角色此前是遗漏不是设计——
  /// ConnectionProbe 的 30 秒外层硬超时本来就为纪要角色的 600s 超时准备)。
  /// 会后精转选豆包时也有「测试连接」(2026-12-08):只发一次查询、不建任务不计费,
  /// 见 `BatchASRConnectionTest`;另有一个「怎么申请」。会中速记(本机引擎)没有测试入口。
  private var isAutomaticSelection: Bool {
    channelSelection.wrappedValue == ChannelRoleCardConstants.automaticSelection
  }

  @ViewBuilder
  private var channelRow: some View {
    SettingsFormRow(
      role == .liveTranscriber ? "转写引擎" : "渠道",
      labelDetail: isAutomaticSelection ? ChannelRoleCardConstants.automaticDetail : nil,
      isFirst: true
    ) {
      V1Dropdown(
        value: isAutomaticSelection ? ChannelRoleCardConstants.automaticLabel : channelLabel(effectiveChannel),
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
      .help(isAutomaticSelection ? ChannelRoleCardConstants.automaticLabel : channelLabel(effectiveChannel))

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
        .disabled(connectionState.isRunning)
        .runtimeAccessibilityIdentifier("settings.role-test.\(identifierKey)")
        if connectionState.isRunning {
          BreathingDots()
        }
      }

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
        .accessibilityLabel("模型名称")
      } else {
        V1Dropdown(
          value: selectedModelLabel,
          identifier: "settings.model-select.\(identifierKey)"
        ) {
          ForEach(effectiveChannel.availableModels, id: \.self) { model in
            Button(modelLabel(model)) { modelPickerBinding.wrappedValue = model }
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
      return "\(level.displayName)（按 \(executed.rawValue) 执行）"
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
    SettingsFormRow("模型版本") {
      V1SegmentedPicker(
        "模型版本", selection: asrResourceSelection,
        options: [
          .init("volc.seedasr.auc", "2.0 · 质量优先"),
          .init("volc.bigasr.auc", "1.0 · 额度充裕"),
        ]
      )
      .fixedSize()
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
        key == .unconfirmed ? "暂时无法确认凭证" : key.suffix != nil || effectiveChannel.appID.isEmpty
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
      key == .unconfirmed ? "暂时无法确认凭证"
        : ProviderEffectiveSummary.keySegment(label: "密钥", suffix: key.suffix),
    ]
  }

  /// 实际生效的和下拉里看得到的不一样:凭证没有或读不出、存的模型不在渠道列表里(ui-polish D-11)。
  /// 钥匙串还没读完时不算,免得一闪。ChatGPT 渠道的模型状态在模型下拉里已经写着。
  private var hasEffectiveGap: Bool {
    if role == .liveTranscriber, binding.usesAutomaticLanguageRouting { return false }
    if !isChatGPTChannel, !effectiveChannel.availableModels.isEmpty,
      let model = selection?.model, !model.isEmpty,
      !effectiveChannel.availableModels.contains(model)
    {
      return true
    }
    guard isVolcengineASR || descriptor?.requiresAPIKey == true else { return false }
    let key = secretDigest.summary(slot: .apiKey, forChannel: effectiveChannel)
    switch key {
    case .loading: return false
    case .unconfirmed: return true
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

  private func channelLabel(_ candidate: ProviderChannel) -> String {
    if isChannelDisabled(candidate) {
      return "\(candidate.name)（请先在下方下载）"
    }
    return candidate.name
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

  private var modelPickerBinding: Binding<String> {
    Binding(
      get: {
        let current = selection?.model ?? ""
        if isChatGPTChannel { return current }
        return effectiveChannel.availableModels.contains(current)
          ? current
          : (effectiveChannel.availableModels.first ?? "")
      },
      set: { newValue in
        select(newValue)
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
    if let lane {
      try? settingsStore.selectChannel(channelID: channelID, for: lane)
    } else {
      try? settingsStore.selectChannel(channelID: channelID, for: role)
    }
  }

  /// 模型改动要落到本卡的选择;选择还没建(极端的半迁移数据)先按当前渠道建一个再写。
  private func select(_ model: String) {
    if selection == nil {
      selectChannel(effectiveChannel.id)
    }
    if let lane {
      try? settingsStore.selectModel(model, for: lane)
    } else {
      try? settingsStore.selectModel(model, for: role)
    }
    lastSavedAt = Date()
  }

  private var asrResourceSelection: Binding<String> {
    Binding(
      get: { binding.selectedASRResourceID },
      set: { [binding] newValue in
        var updated = binding
        updated.asrResourceID = newValue
        settingsStore.update(updated)
        lastSavedAt = Date()
      }
    )
  }

  /// 显示的是「这次真会发出去的档」——用户存的档若超出当前渠道能力,
  /// 界面就该照实显示降级后的结果,而不是显示一个发不出去的档。存的值不动。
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

  private var reasoningHint: String? {
    let fallbackNotice =
      lane.map { settingsStore.reasoningFallbackNotice(for: $0) }
      ?? settingsStore.reasoningFallbackNotice(for: role)
    let combined: (String) -> String = { warning in
      [fallbackNotice, warning].compactMap { $0 }.joined(separator: "\n")
    }
    switch role {
    case .liveSummaryLLM:
      // 高档思考可能拖过会中总结的首帧墙(等不到首帧 45 秒即放弃本轮)——
      // 不拦用户选(快的渠道如 DeepSeek 用得上),但选到「中」及以上要照实提示。
      if effectiveReasoning >= .medium, lane == .meetingQA {
        return combined("中高推理档会让回答变慢：等不到首帧 45 秒即放弃这一问。")
      }
      if effectiveReasoning >= .medium {
        return combined(
          "中高推理档会让每轮总结变慢：会中总结等不到首帧 45 秒即放弃本轮，"
            + "高档可能导致总结延时或缺轮。")
      }
      return fallbackNotice
    case .minutesLLM:
      // 这里原来有一句「会后纪要不赶时间,默认取这家可用的最高档。」——
      // 它不是后果,是解释,而且挂在警告样式下像是出了事(设计系统原则 1)。
      // 当前档位下拉自己写着,不用再说一遍。
      return fallbackNotice
    case .liveTranscriber, .batchASR:
      return fallbackNotice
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

  /// 卡片里结果那一行。进行中不另写一行:按钮已经是「测试中…」。
  public static func note(for state: ConnectionTestState) -> String? {
    switch state {
    case .idle, .running: return nil
    case .succeeded: return "连接成功"
    case .failed(let message): return message
    case .recovery(let advice): return advice.message
    }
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
