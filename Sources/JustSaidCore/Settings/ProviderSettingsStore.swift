import Combine
import CryptoKit
import Foundation
import OSLog

/// Keychain 里区分“这是哪一个密钥”的槽位。同一个 (role, providerID) 在火山型 ASR 下
/// 需要同时保存 Access Token 与 TOS 的 AK/SK 三个互相独立的密钥，因此不能只有一个槽位。
public enum ProviderSecretSlot: String, Sendable {
  case apiKey
  case accessToken
  case tosAccessKey
  case tosSecretKey
  /// 旧版单 SAS 槽保留用于读取既有 Keychain 项；新代码不会把管理权限 SAS 交给外部 ASR。
  case azureSAS
  case azureManagementSAS
  case azureReadOnlySAS
  case azureAccountKey
  case r2AccessKey
  case r2SecretKey

  /// 没存这把密钥时给用户看的话，用设置页上的叫法。钥匙串账户名和槽位名只用来查找，不写进文字。
  fileprivate func missingText(owner: String) -> String {
    switch self {
    case .apiKey:
      return "\(owner)还没保存 API Key"
    case .accessToken:
      return "\(owner)还没保存 Access Token"
    case .tosAccessKey:
      return "对象存储还没保存 Access Key"
    case .tosSecretKey:
      return "对象存储还没保存 Secret Key"
    case .azureSAS, .azureManagementSAS, .azureReadOnlySAS, .azureAccountKey:
      return "对象存储还没保存账户密钥"
    case .r2AccessKey:
      return "对象存储还没保存 Access Key ID"
    case .r2SecretKey:
      return "对象存储还没保存 Secret Access Key"
    }
  }
}

struct PostMeetingSettingsChanged: LocalizedError {
  static let message = "设置已更改，请重试。"
  var errorDescription: String? { Self.message }
}

public enum ProviderRuntimeConfigurationError: LocalizedError, Equatable, Sendable {
  case unsupportedRole
  case missingBaseURL(ProviderRole)
  case invalidBaseURL(ProviderRole)
  case insecureBaseURL(ProviderRole, providerID: String = "custom-openai-compatible")
  case missingModel(ProviderRole)
  case missingSecret(ProviderRole, ProviderSecretSlot, key: String)
  /// 名字用输入框上的叫法，直接给用户看。
  case missingField(String)
  case invalidField(String)
  case unsupportedBatchProvider(String)
  /// 角色没有任何渠道选择(v2 数据损坏);不得静默回落默认渠道。
  case missingRoleSelection(ProviderRole)
  /// 选择引用的渠道 ID 不存在(半迁移/悬空引用);不得静默回落默认渠道。
  case unknownChannel(ProviderRole, channelID: String)
  /// 渠道声明的能力不含该角色。
  case channelDoesNotSupportRole(ProviderRole, channelName: String)

  public var errorDescription: String? {
    switch self {
    case .unsupportedRole:
      return "该角色不是 LLM 角色"
    case .missingBaseURL(let role):
      return "\(role.displayName)尚未填写 Base URL"
    case .invalidBaseURL(let role):
      return "\(role.displayName)的 Base URL 无效"
    case .insecureBaseURL(_, let providerID):
      return LLMEndpointPolicy(providerID: providerID).rejectionMessage
    case .missingModel(let role):
      return "\(role.displayName)尚未填写模型名称"
    case .missingSecret(let role, let slot, _):
      return slot.missingText(owner: role.displayName)
    case .missingField(let name):
      // 只有英文名字前留空格。
      return "对象存储还没填写\(name.first?.isASCII == true ? " " : "")\(name)"
    case .invalidField(let name):
      return "对象存储的\(name)无效"
    case .unsupportedBatchProvider(let providerID):
      return "当前会后精转供应商尚无运行时 adapter：\(providerID)"
    case .missingRoleSelection(let role):
      return "\(role.displayName)没有配置渠道选择,请在设置中重新选择渠道"
    case .unknownChannel(let role, let channelID):
      return "\(role.displayName)引用的渠道已不存在(\(channelID)),请在设置中重新选择渠道"
    case .channelDoesNotSupportRole(let role, let channelName):
      return "渠道「\(channelName)」不支持\(role.displayName),请更换渠道或调整渠道能力"
    }
  }
}

/// 渠道 CRUD 的可诊断错误。全部只含渠道可见名称/角色/槽位,绝不含秘密值。
public enum ProviderChannelError: LocalizedError, Sendable {
  case notFound(channelID: String)
  case emptyName
  case invalidBaseURL(String)
  case capabilityMismatch(channelName: String, role: ProviderRole)
  /// 白名单拒绝。`slots` 是正在引用该模型的选择(updateChannel 的引用完整性路径非空,
  /// 文案据此给出解锁出路;会中快/慢两路分开列出);selectModel 路径没有引用方,传空。
  case modelNotDeclared(channelName: String, model: String, slots: [ProviderSelectionSlot])
  /// 仍被选择引用的渠道不能直接删除;错误列出全部引用处(会中快/慢两路分开列出)。
  case channelInUse(channelName: String, slots: [ProviderSelectionSlot])
  /// 渠道上下文探针(连接测试/模型拉取)的前置缺失;渠道可能尚未被任何角色引用,
  /// 不能借用角色语义的错误。
  case missingChannelBaseURL(channelName: String)
  case insecureChannelBaseURL(channelName: String, providerID: String = "custom-openai-compatible")
  case missingChannelModel(channelName: String)
  case missingChannelSecret(channelName: String, slot: ProviderSecretSlot)
  /// ChatGPT 认证所有者尚未确认本地授权已清除,不能移除管理入口。
  case chatGPTSignedIn(channelName: String)
  case authenticationTypeChangeRequiresNewChannel
  /// 新建时预先生成的渠道 ID 已被占用(ui-polish D-13)。
  case channelIDInUse
  /// 换了服务商或接口地址的源,却没带新目标必填的密钥(ui-polish D-13)。
  case retargetRequiresSecret(channelName: String)
  /// 删除渠道时密钥读不到、被拒绝或没证实删掉。渠道还在，可以再试。
  case secretNotDeleted

  public var errorDescription: String? {
    switch self {
    case .secretNotDeleted:
      return "没能删除密钥，渠道已保留。请重试。"
    case .channelIDInUse:
      return "渠道 ID 已被占用，请重新打开新建渠道"
    case .retargetRequiresSecret(let channelName):
      return "渠道「\(channelName)」换了服务商或接口地址，请重新填写密钥"
    case .chatGPTSignedIn(let channelName):
      return "渠道「\(channelName)」尚未确认 ChatGPT 授权已清除，请取消登录或完成退出后再删除"
    case .authenticationTypeChangeRequiresNewChannel:
      return "渠道的认证方式不能更改，请新建渠道"
    case .notFound(let channelID):
      return "渠道不存在(\(channelID))"
    case .emptyName:
      return "渠道名称不能为空"
    case .invalidBaseURL(let baseURL):
      return "渠道地址无效:\(baseURL)"
    case .capabilityMismatch(let channelName, let role):
      return "渠道「\(channelName)」不支持\(role.displayName)"
    case .modelNotDeclared(let channelName, let model, let slots):
      guard !slots.isEmpty else {
        return "渠道「\(channelName)」的模型列表不包含「\(model)」，清空渠道模型列表可自由填写"
      }
      let usingRoles = slots.map(\.displayName).joined(separator: "、")
      return "渠道「\(channelName)」的模型列表不包含「\(model)」,\(usingRoles)正在使用它"
        + "，请先在角色卡换成列表内模型,或保留/补上「\(model)」,或清空列表转为自由填写"
    case .channelInUse(let channelName, let slots):
      let roleNames = slots.map(\.displayName).joined(separator: "、")
      return "渠道「\(channelName)」仍被\(roleNames)使用,请先重新分配这些角色"
    case .missingChannelBaseURL(let channelName):
      return "渠道「\(channelName)」尚未填写 Base URL"
    case .insecureChannelBaseURL(_, let providerID):
      return LLMEndpointPolicy(providerID: providerID).rejectionMessage
    case .missingChannelModel(let channelName):
      return "渠道「\(channelName)」尚未选择用于测试的模型"
    case .missingChannelSecret(let channelName, let slot):
      return slot.missingText(owner: "渠道「\(channelName)」")
    }
  }
}

public enum StoredSecretSummary: Equatable, Sendable {
  case loading, unconfirmed, missing, saved(String)

  public var suffix: String? {
    if case .saved(let suffix) = self { return suffix }
    return nil
  }
}

@MainActor
public final class ProviderSettingsStore: ObservableObject {
  public nonisolated static let applicationDefaultsSuiteName = "com.justsaid.app"
  private static let postMeetingModeKey = "justsaid.postMeetingTranscriptionMode"

  @Published private var savedPostMeetingMode: PostMeetingTranscriptionMode? = .liveTranscript
  @Published public private(set) var cloudTranscriptionReadiness: CloudTranscriptionReadiness =
    .credentialsUnconfirmed

  /// 清理只依赖存储，不要求精转渠道可用。nil 表示还不能确定。
  @Published public private(set) var cleanupStorageAvailable: Bool?
  @Published package private(set) var checkingStorageCredentials = false
  private struct ReadinessInputs: Equatable {
    let batch: VolcengineBatchRequirements?
    let storage: StorageConfiguration
    let missing: [ProviderRuntimeConfigurationError]
  }

  private var lastReadinessInputs: ReadinessInputs?
  private var interactionObservation: AnyCancellable?
  package private(set) var readinessTask: Task<Void, Never>?
  /// 最近一次缺密钥检查,只留有没有,不留密钥。
  private var setupProbe: Task<Bool, Error>?

  public var postMeetingTranscriptionMode: PostMeetingTranscriptionMode {
    savedPostMeetingMode ?? .liveTranscript
  }

  public var postMeetingTranscriptionModeNeedsSelection: Bool { savedPostMeetingMode == nil }

  private var restoring = true
  private var configurationSetDepth = 0
  @Published public private(set) var configuration: ProviderConfiguration {
    willSet { if !restoring { configurationSetDepth += 1 } }
    didSet {
      guard !restoring else { return }
      defer { configurationSetDepth -= 1 }
      // 凭证发布窗口内，@Published 自动通知回调里再写配置一律撤回，发布完成前不让它插进来。
      if publication.writing && configurationSetDepth > 1 {
        restoring = true
        configuration = oldValue
        restoring = false
        return
      }
      // 整份配置持久化。旧实例不能因改选其他角色而覆盖另一个实例刚发布的地址。
      guard ownsConfiguration else {
        // @Published 的回写会再次触发观察者，借恢复标记跳过，避免无限递归。
        restoring = true
        configuration = oldValue
        restoring = false
        return
      }
      for slot in ProviderSelectionSlot.allCases {
        let previous = slot.lane.map { oldValue.selection(for: $0) } ?? oldValue.selection(for: slot.role)
        if previous != currentSelection(slot) { probeSelections[slot, default: 0] &+= 1 }
      }
      if oldValue.channels != configuration.channels {
        // 新增也要登记：没见过这次新增的实例不能再整份覆盖配置，或用同一 ID 新建。
        if !Set(configuration.channels.map(\.id)).isSubset(of: oldValue.channels.map(\.id)) {
          publication.layout &+= 1
          boundLayout = publication.layout
        }
        var changed = Set<String>()
        for var original in oldValue.channels {
          let updated = configuration.channel(id: original.id)
          // 展示名变化不影响已经冻结的请求。删除后保留代次，避免同 ID 重建复活旧读取。
          original.name = updated?.name ?? original.name
          original.modelDisplayNames = updated?.modelDisplayNames
          if original != updated { changed.insert(original.id) }
        }
        restoring = true
        for id in changed {
          publication.targets[id, default: 0] &+= 1
          boundTargets[id] = publication.targets[id]
          if let index = configuration.channels.firstIndex(where: { $0.id == id }) {
            configuration.channels[index].credentialOrigin.version = boundTargets[id, default: 0]
          }
        }
        restoring = false
      }
      if oldValue.storage != configuration.storage {
        // 整份存储配置的代次只管所有权和展示绑定；请求只随实际选中的目标失效。
        publication.storage &+= 1
        storageRevision = publication.storage
        if Self.storageTarget(oldValue.storage) != Self.storageTarget(configuration.storage) {
          invalidateStorageHealth()
          publication.storageTarget &+= 1
          storageTargetRevision = publication.storageTarget
          postMeetingVersions[.batchASR, default: 0] &+= 1
        }
      }
      for role in Self.postMeetingRoles {
        let old = oldValue.selection(for: role)
        let new = configuration.selection(for: role)
        if old != new || Self.postMeetingChannel(oldValue, role) != Self.postMeetingChannel(configuration, role) {
          postMeetingVersions[role, default: 0] &+= 1
        }
      }
      // 档位偏好变更不清记忆；渠道内容或任一选择(含慢路)的渠道/模型变化使旧请求的回写失效。
      let oldModels = (oldValue.selectionsBySlot.map(\.selection)
        + [oldValue.meetingQASelection].compactMap { $0 }).map {
          ReasoningCacheKey(channelID: $0.channelID, model: $0.model)
        }
      let newModels = (configuration.selectionsBySlot.map(\.selection)
        + [configuration.meetingQASelection].compactMap { $0 }).map {
          ReasoningCacheKey(channelID: $0.channelID, model: $0.model)
        }
      if oldValue.channels != configuration.channels || oldModels != newModels {
        reasoningFallbackGeneration = UUID()
        reasoningFallbackKnowledge.removeAll()
      }
    }
  }
  private struct ReasoningCacheKey: Hashable {
    let channelID: String
    let model: String
  }
  @Published private var reasoningFallbackKnowledge:
    [ReasoningCacheKey: ReasoningFallbackKnowledge] = [:]
  private var reasoningFallbackGeneration = UUID()
  @Published public private(set) var storageHealthMessage: String?
  @Published public private(set) var storageHealthFailureMessage: String?
  /// 存储设置保存后、或设置页手动「测试连接」时,连通检查通过就发一次。云端临时录音的
  /// 自动重试挂在上面(#257 第 4 条)。启动探测不发:启动时的重试挂在续查入口旁边,不重复。
  public let storageConnectionVerified = PassthroughSubject<Void, Never>()
  /// 新旧格式都无法解码时的可诊断错误;旧数据保留未动,不为 nil 时界面上必须能看到。
  @Published public private(set) var migrationFailureMessage: String?
  /// 仅保存成功时递增，供界面判断连接测试所用的密钥是否已变。
  @Published public private(set) var secretRevision = 0

  @Published package private(set) var savingCredentials = false
  private var probeSelections: [ProviderSelectionSlot: UInt64] = [:]

  public let registry: ProviderRegistry
  /// ChatGPT 计划用量账户的所有者(App 注入;未注入时 ChatGPT 渠道一律按未登录处理)。
  public var chatGPTPlan: ChatGPTPlanService?

  private let defaults: UserDefaults
  private let secretStore: any ProviderSecretStore
  private let healthCheckTransport: any HTTPTransport
  private var storageHealthTask: Task<Void, Never>?
  private var storageHealthGeneration = 0
  private var storageRevision: UInt64 = 0
  private var storageTargetRevision: UInt64 = 0

  // 只保留实际选中后端会用到的字段。未选后端的编辑不影响请求和清理。
  private static func storageTarget(_ storage: StorageConfiguration) -> StorageConfiguration {
    var target = storage
    target.kind = storage.selectedKind
    if storage.selectedKind != .volcengineTOS {
      target.tosBucket = ""
      target.tosRegion = ""
      target.tosSecretEndpointSource = ""
    }
    if storage.selectedKind != .azureBlob { target.azureContainerURL = nil }
    if storage.selectedKind != .cloudflareR2 {
      target.r2AccountID = nil
      target.r2Bucket = nil
    }
    return target
  }

  // 只让依赖该目标的会后请求失效。切走又切回同一渠道也不能复用旧结果。
  private static let postMeetingRoles: [ProviderRole] = [.batchASR, .minutesLLM, .liveSummaryLLM]
  private var postMeetingVersions: [ProviderRole: Int] = [:]

  // 展示名、其他模型的目录和其他角色的勾选不改变本次请求。
  private static func postMeetingChannel(
    _ config: ProviderConfiguration, _ role: ProviderRole
  ) -> ProviderChannel? {
    guard let selection = config.selection(for: role),
      var channel = config.channel(id: selection.channelID)
    else { return nil }
    channel.name = ""
    channel.modelDisplayNames = nil
    channel.availableModels = []
    channel.supportedRoles = channel.supportedRoles.intersection([role])
    channel.modelReasoningLevels = channel.modelReasoningLevels?.filter { $0.key == selection.model }
    return channel
  }

  public func postMeetingVersion(_ role: ProviderRole) -> Int {
    postMeetingVersions[role, default: 0]
  }

  package struct CredentialReadStamp: Sendable, Equatable {
    package let channelID: String?
    package let targetVersion: UInt64
    package let accounts: [String: UInt64]
  }

  // 与服务互斥锁同寿命。每个设置实例保留读入配置时的版本，不能在别的实例发布后追认。
  @MainActor final class Publication {
    var targets: [String: UInt64] = [:]
    var accounts: [String: UInt64] = [:]
    var storage: UInt64 = 0
    var storageTarget: UInt64 = 0
    var layout: UInt64 = 0
    var writing = false
    var pending: Set<String> = []
    let readers = NSHashTable<ProviderSettingsStore>.weakObjects()
  }

  private let publication: Publication
  private var boundTargets: [String: UInt64] = [:]
  private var boundLayout: UInt64 = 0

  private var ownsConfiguration: Bool {
    boundTargets == publication.targets && storageRevision == publication.storage
      && boundLayout == publication.layout
  }

  package func requireCurrent(_ channel: ProviderChannel) throws {
    guard let current = configuration.channel(id: channel.id),
      current.baseURL == channel.baseURL, current.secretTarget == channel.secretTarget,
      current.secretReference == channel.secretReference,
      current.appID == channel.appID,
      channel.credentialOrigin.version == publication.targets[channel.id, default: 0],
      boundTargets[channel.id, default: 0] == channel.credentialOrigin.version
    else { throw PostMeetingSettingsChanged() }
  }

  /// 只在发起时捕获一次。跨等待始终核对原渠道及全部候选，不重新跟随角色选择。
  package func captureCredentialRead(channelID: String?, accounts: [String]) throws -> CredentialReadStamp {
    let stamp = CredentialReadStamp(
      channelID: channelID,
      targetVersion: channelID.map { boundTargets[$0, default: 0] } ?? 0,
      accounts: Dictionary(uniqueKeysWithValues: Set(accounts).map {
        ($0, publication.accounts[$0, default: 0])
      }))
    try validateCredentialRead(stamp)
    return stamp
  }

  package func validateCredentialRead(_ stamp: CredentialReadStamp) throws {
    if let id = stamp.channelID,
      configuration.channel(id: id) == nil || publication.targets[id, default: 0] != stamp.targetVersion
    { throw PostMeetingSettingsChanged() }
    guard policyValid, unavailableAccounts.isDisjoint(with: stamp.accounts.keys),
      publication.pending.isDisjoint(with: stamp.accounts.keys)
    else { throw PostMeetingSettingsChanged() }
    guard stamp.accounts.allSatisfy({ publication.accounts[$0.key, default: 0] == $0.value })
    else { throw PostMeetingSettingsChanged() }
  }

  package struct ProbeVersion: Equatable, Sendable {
    let stamp: CredentialReadStamp
    let slot: ProviderSelectionSlot?
    let selection: UInt64
  }

  package func probeVersion(
    channel: ProviderChannel, slot: ProviderSelectionSlot? = nil
  ) -> ProbeVersion? {
    guard (try? requireCurrent(channel)) != nil else { return nil }
    let role = slot?.role ?? channel.supportedRoles.first ?? .minutesLLM
    let slots: [ProviderSecretSlot] = channel.providerID == ChatGPTPlanContract.providerID
      ? [] : (role == .batchASR ? [.apiKey, .accessToken] : [.apiKey])
    let accounts = slots.flatMap { channelSecretCandidates(slot: $0, channel: channel, role: role) }
    guard let stamp = try? captureCredentialRead(channelID: channel.id, accounts: accounts) else { return nil }
    return ProbeVersion(stamp: stamp, slot: slot, selection: slot.map { probeSelections[$0, default: 0] } ?? 0)
  }

  private func validateProbe(_ version: ProbeVersion) throws {
    try validateCredentialRead(version.stamp)
    if let slot = version.slot, version.selection != probeSelections[slot, default: 0] {
      throw CancellationError()
    }
  }

  private func checkedTransport(
    _ transport: any HTTPTransport, version: ProbeVersion?
  ) -> any HTTPTransport {
    guard let version else { return transport }
    return transport.checkingAdmission { [self] in
      try Task.checkCancellation()
      try validateProbe(version)
    }
  }

  private func roleVersion(_ slot: ProviderSelectionSlot, probe: Bool) throws -> ProbeVersion {
    let (channel, _) = try resolveChannel(in: slot)
    guard let version = probeVersion(channel: channel, slot: slot) else { throw PostMeetingSettingsChanged() }
    if probe { return version }
    return ProbeVersion(stamp: version.stamp, slot: nil, selection: 0)
  }

  private func noteCredentialChange(_ account: String) {
    publication.accounts[account, default: 0] &+= 1
    invalidateDependentRequests(account)
  }

  private func invalidateDependentRequests(_ account: String) {
    for role in Self.postMeetingRoles {
      guard let selection = configuration.selection(for: role),
        let channel = configuration.channel(id: selection.channelID)
      else { continue }
      let slots: [ProviderSecretSlot] = role == .batchASR ? [.apiKey, .accessToken] : [.apiKey]
      if slots.contains(where: { channelSecretCandidates(slot: $0, channel: channel, role: role).contains(account) }) {
        postMeetingVersions[role, default: 0] &+= 1
      }
    }
    if storageAccounts.contains(account) {
      invalidateStorageHealth()
      postMeetingVersions[.batchASR, default: 0] &+= 1
    }
  }

  private var storageAccounts: [String] {
    let storage = configuration.storage
    let slots: [ProviderSecretSlot]
    switch storage.selectedKind {
    case .volcengineTOS: slots = [.tosAccessKey, .tosSecretKey]
    case .cloudflareR2: slots = [.r2AccessKey, .r2SecretKey]
    case .azureBlob: slots = [.azureAccountKey, .azureManagementSAS, .azureReadOnlySAS, .azureSAS]
    }
    return slots.map { Self.secretAccount(slot: $0, forStorage: storage) }
  }

  /// 「测试连接」测的是哪一份对象存储：选中的目标和它的密钥。任一变化，旧结果就不再说明现在的配置。
  package struct StorageProbeVersion: Equatable, Sendable {
    let target: UInt64
    let accounts: [String: UInt64]
  }

  package var storageProbeVersion: StorageProbeVersion {
    StorageProbeVersion(
      target: storageTargetRevision,
      accounts: Dictionary(uniqueKeysWithValues: Set(storageAccounts).map {
        ($0, publication.accounts[$0, default: 0])
      }))
  }

  private func storageTransport(_ transport: any HTTPTransport) throws -> any HTTPTransport {
    guard storageTargetRevision == publication.storageTarget else { throw PostMeetingSettingsChanged() }
    let stamp = try captureCredentialRead(channelID: nil, accounts: storageAccounts)
    return transport.checkingAdmission { [self, storageTargetRevision] in
      try Task.checkCancellation()
      guard storageTargetRevision == self.publication.storageTarget else { throw PostMeetingSettingsChanged() }
      try validateCredentialRead(stamp)
    }
  }

  private func invalidateStorageHealth() {
    storageHealthGeneration &+= 1
    storageHealthTask?.cancel()
    storageHealthMessage = nil
    storageHealthFailureMessage = nil
  }

  private let defaultsKey = "provider-configuration"
  /// 读路径不回写:数据损坏且尚未发生任何显式保存动作时,persist 一律跳过,
  /// 绝不用出厂默认覆盖原始 UserDefaults(旧行为是静默换掉,违反迁移红线)。
  private var allowPersist = true
  private let logger = Logger(
    subsystem: "com.justsaid.app",
    category: "provider-settings"
  )

  public init(
    registry: ProviderRegistry = ProviderRegistry(),
    defaults: UserDefaults = .standard,
    secretStore: any ProviderSecretStore = KeychainStore(),
    healthCheckTransport: any HTTPTransport = URLSessionHTTPTransport()
  ) {
    let publication = (secretStore as? KeychainStore)?.publication ?? Publication()
    self.publication = publication
    boundTargets = publication.targets
    boundLayout = publication.layout
    storageRevision = publication.storage
    storageTargetRevision = publication.storageTarget
    self.registry = registry
    self.defaults = defaults
    self.secretStore = secretStore
    self.healthCheckTransport = healthCheckTransport
    configuration = registry.defaultConfiguration()
    publication.readers.add(self)
    applyAccountPolicy()
    defer {
      restoring = false
      migratePostMeetingTranscriptionMode()
      updateCloudTranscriptionReadiness(probe: false)
    }

    guard let data = defaults.data(forKey: defaultsKey) else {
      return
    }
    guard let saved = try? JSONDecoder().decode(ProviderConfiguration.self, from: data) else {
      allowPersist = false
      migrationFailureMessage =
        "供应商配置数据损坏,已暂时使用出厂默认;原始数据保留未改动,重新选择并保存渠道后生效。"
      logger.error("供应商配置新旧格式均解码失败,保留原始数据不落盘")
      return
    }
    // 票 09（owner 2026-12-05 定「要，启动时自动清洗」）：先按**盘上原值**清洗已保存的
    // Azure 容器地址，只在结果与盘上不同时写回；两种配置格式都覆盖。
    let sanitizedSaved = Self.sanitizingStoredAzureContainerURLs(in: saved)
    if sanitizedSaved != saved {
      // 与 `persist()` 同一口径：编码失败就不写盘。绝不能写成 `set(try? …)`,
      // 那等于 `set(nil)`,会把整份配置键删掉，下次启动回到出厂默认。
      if let data = try? JSONEncoder().encode(sanitizedSaved) {
        defaults.set(data, forKey: defaultsKey)
        // 只记事实，不记旧值，也不记被切掉的那一段。
        logger.notice("已清洗旧配置里保存的 Azure 容器地址:去掉了查询串、片段或用户信息")
      } else {
        // 内存里仍用清洗后的值；写盘失败下次启动会再清洗一次。同样不记地址。
        logger.error("旧配置里保存的 Azure 容器地址已清洗，但配置编码失败，本次未写盘")
      }
    }
    if let legacy = sanitizedSaved.legacyBindings {
      // 旧格式:内存里迁移成渠道模型(稳定确定性 ID,重建不产生新身份);
      // 盘上旧数据保持原样,首次显式保存才写新格式与迁移后的 Keychain 引用。
      configuration = Self.migratingConfiguration(from: legacy, registry: registry)
    } else {
      var restored = sanitizedSaved
      for i in restored.channels.indices {
        restored.channels[i].credentialOrigin.version = boundTargets[restored.channels[i].id, default: 0]
      }
      configuration = restored
    }
  }

  public func setPostMeetingTranscriptionMode(_ mode: PostMeetingTranscriptionMode) {
    defaults.set(mode.rawValue, forKey: Self.postMeetingModeKey)
    savedPostMeetingMode = mode
  }

  private func migratePostMeetingTranscriptionMode() {
    if let stored = defaults.object(forKey: Self.postMeetingModeKey) {
      savedPostMeetingMode = (stored as? String).flatMap(PostMeetingTranscriptionMode.init(rawValue:))
      return
    }
    let cloudConfigured = (try? makeVolcengineBatchRequirements()) != nil
      && (try? CloudStorageRequirements(configuration.storage)) != nil
    setPostMeetingTranscriptionMode(cloudConfigured ? .cloudBatch : .liveTranscript)
  }

  /// 首次实际探测时订阅，避免依赖宿主接线，也不让仅构造设置的宿主触发钥匙串访问。
  private func observeKeychainInteractions() {
    guard interactionObservation == nil else { return }
    interactionObservation = NotificationCenter.default.publisher(for: SystemSecurityItemAccess.interactionEnded)
      .sink { @Sendable [weak self] _ in
        Task { @MainActor [weak self] in
          // 在途探测仍显示上一次结果，可能已经读到忙，尚未回到主线程。
          guard let self, readinessTask?.isCancelled == false
            || cloudTranscriptionReadiness == .credentialsUnconfirmed
            || cleanupStorageAvailable == nil else { return }
          refreshCloudTranscriptionReadiness()
        }
      }
  }

  public func refreshCloudTranscriptionReadiness() {
    updateCloudTranscriptionReadiness(probe: true)
  }

  private func updateCloudTranscriptionReadiness(probe: Bool) {
    // 非交互查询要独占 Security 交互开关。等旧查询退出再开始，避免自己的探测互相报忙。
    let previous = readinessTask
    previous?.cancel()
    var missing: [ProviderRuntimeConfigurationError] = []
    func check<Value>(_ requirements: () throws -> Value) -> Value? {
      do {
        return try requirements()
      } catch let issue as ProviderRuntimeConfigurationError {
        missing.append(issue)
      } catch {
        // 读取失败不算缺项。
      }
      return nil
    }
    let batch = check { try makeVolcengineBatchRequirements() }
    let storage = check { try CloudStorageRequirements(configuration.storage) }
    // 仅当依赖的非密配置改变时撤下旧结果。切换 Pro 模式等无关保存不应闪回未知。
    let inputs = ReadinessInputs(batch: batch, storage: configuration.storage, missing: missing)
    if inputs != lastReadinessInputs {
      cloudTranscriptionReadiness = missing.isEmpty ? .credentialsUnconfirmed : .missing(missing)
    }
    if inputs.storage != lastReadinessInputs?.storage {
      cleanupStorageAvailable = storage == nil ? false : nil
    }
    lastReadinessInputs = inputs
    checkingStorageCredentials = probe && cleanupStorageAvailable == nil && secretStore is KeychainStore
    guard probe, let storage, let keychain = secretStore as? KeychainStore else { return }
    observeKeychainInteractions()
    let knownMissing = missing
    readinessTask = Task { [weak self, setupProbe] in
      await previous?.value
      _ = await setupProbe?.result
      guard !Task.isCancelled else { return }
      let result = await Task.detached(priority: .userInitiated) {
        Self.probeReadiness(batch: batch, storage: storage, missing: knownMissing,
          load: keychain.nonInteractiveReader())
      }.value
      guard let self, !Task.isCancelled else { return }
      readinessTask = nil
      cleanupStorageAvailable = result.storage
      checkingStorageCredentials = false
      cloudTranscriptionReadiness = result.cloud
    }
  }

  private nonisolated static func probeReadiness(
    batch: VolcengineBatchRequirements?, storage: CloudStorageRequirements,
    missing: [ProviderRuntimeConfigurationError], load: (String) throws -> String?
  ) -> (cloud: CloudTranscriptionReadiness, storage: Bool?) {
    var issues = missing
    var authenticated = false
    if let batch {
      do {
        _ = try batch.authentication { try firstAvailableSecret($0, load: load) }
        authenticated = true
      } catch let issue as ProviderRuntimeConfigurationError { issues.append(issue) }
      catch {} // 暂不可读，不能当作缺项。
    }
    let available: Bool?
    do {
      _ = try storage.resolve(load: load)
      available = true
    } catch let issue as ProviderRuntimeConfigurationError {
      issues.append(issue)
      available = false
    } catch { available = nil }
    if !issues.isEmpty { return (.missing(issues), available) }
    return (authenticated && available == true ? .ready : .credentialsUnconfirmed, available)
  }

  // MARK: - 旧格式迁移(内存级,读路径不回写)

  /// 旧 bindings → 渠道模型。去重键 = 角色 + provider + 标准化地址 + 旧凭证账户基址:
  /// 同 provider、同标准化地址、同旧凭证账户的绑定复用一个渠道,避免无意复制秘密。
  /// 渠道 ID 由去重键确定性派生,每次读取重建迁移结果身份不变。
  static func migratingConfiguration(
    from legacyBindings: [RoleProviderBinding],
    registry: ProviderRegistry
  ) -> ProviderConfiguration {
    var channels: [ProviderChannel] = []
    var selections: [RoleChannelSelection] = []
    var channelIDsByKey: [String: String] = [:]
    var storage = StorageConfiguration.default

    for rawBinding in legacyBindings {
      // 沿用既有载入期清理:Azure 容器地址剥掉误粘的 SAS/用户信息(内存级)。
      var binding = sanitizingAzureContainerURL(in: rawBinding)
      // 沿用既有防线:已移除的本地引擎落回当前默认(内存级,不触碰盘上旧数据)。
      if binding.role == .liveTranscriber,
        registry.provider(id: binding.providerID, for: binding.role) == nil
      {
        binding = registry.defaultBinding(for: .liveTranscriber)
      }
      let legacyBase = legacySecretAccountBase(
        role: binding.role,
        providerID: binding.providerID,
        baseURL: binding.baseURL
      )
      let dedupeKey =
        "\(binding.role.rawValue)|\(binding.providerID)"
        + "|\(normalizedEndpoint(binding.baseURL))|\(legacyBase)"
      let channelID: String
      if let existing = channelIDsByKey[dedupeKey] {
        channelID = existing
      } else {
        let id = ProviderChannel.deterministicID(
          seed: "justsaid.migrated-channel.v1|\(dedupeKey)"
        )
        let descriptor = registry.provider(id: binding.providerID, for: binding.role)
        channels.append(
          ProviderChannel(
            id: id,
            name: "\(descriptor?.displayName ?? binding.providerID)(\(binding.role.displayName))",
            providerID: binding.providerID,
            baseURL: binding.baseURL,
            appID: binding.appID,
            secretReference: "channel.\(id)",
            legacySecretAccountBase: legacyBase,
            supportedRoles: [binding.role],
            availableModels:
              binding.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
              ? [] : [binding.model]
          )
        )
        channelIDsByKey[dedupeKey] = id
        channelID = id
      }
      selections.append(
        RoleChannelSelection(
          role: binding.role,
          channelID: channelID,
          model: binding.model,
          reasoningEffort: binding.reasoningEffort,
          thinkingEnabled: binding.thinkingEnabled,
          asrResourceID: binding.asrResourceID,
          automaticLanguageRouting: binding.automaticLanguageRouting
        )
      )
      if binding.role == .batchASR {
        // 对象存储迁成独立配置并冻结账户基址:旧存储密钥账户逐字节保持可读。
        storage = StorageConfiguration(
          kind: binding.storageProviderKind,
          tosBucket: binding.tosBucket,
          tosRegion: binding.tosRegion,
          azureContainerURL: binding.azureContainerURL,
          r2AccountID: binding.r2AccountID,
          r2Bucket: binding.r2Bucket,
          secretAccountBase: "\(binding.role.rawValue).\(binding.providerID)",
          tosSecretEndpointSource: binding.baseURL
        )
      }
    }
    // 缺失的角色不回填默认:旧行为是访问时惰性回落,迁移保持同一语义。
    return ProviderConfiguration(
      channels: channels,
      roleSelections: selections,
      storage: storage
    )
  }

  // MARK: - 旧绑定表示的读取(投影,供 UI 与历史快照沿用)

  public func binding(for role: ProviderRole) -> RoleProviderBinding {
    guard var saved = configuration.binding(for: role) else {
      var fallback = registry.defaultBinding(for: role)
      fallback.credentialOrigin = bindingOrigin(for: role)
      return fallback
    }
    // 防御：若持久化的 providerID 在当前 registry 里已解析不出供应商
    // （例如未来供应商改名/下线后读到旧存档），不要把这个悬空绑定交给界面渲染——
    // 那会让厂商专属字段（如火山引擎的 TOS 分区）按错误的“通用”分支显示。
    // 干净地退回默认绑定，比展示一个 ID 对不上号的表单更安全。
    guard registry.provider(id: saved.providerID, for: role) != nil else {
      var fallback = registry.defaultBinding(for: role)
      fallback.credentialOrigin = bindingOrigin(for: role)
      return fallback
    }
    saved.credentialOrigin = bindingOrigin(for: role)
    return saved
  }

  private func bindingOrigin(for role: ProviderRole) -> CredentialOrigin {
    let id = configuration.selection(for: role)?.channelID
    return CredentialOrigin(
      version: storageRevision, channelID: id, target: id.map { boundTargets[$0, default: 0] } ?? 0)
  }

  /// 整绑定只按展示时的原渠道和存储代次核对，不在提交时改签当前版本。凭证写入也递增这些代次。
  private func requireBound(_ binding: RoleProviderBinding, storage: Bool) throws {
    let origin = binding.credentialOrigin
    guard origin.channelID == configuration.selection(for: binding.role)?.channelID
    else { throw PostMeetingSettingsChanged() }
    if let id = origin.channelID {
      guard configuration.channel(id: id) != nil, boundTargets[id, default: 0] == origin.target,
        publication.targets[id, default: 0] == origin.target
      else { throw PostMeetingSettingsChanged() }
    }
    if storage {
      guard storageRevision == publication.storage, origin.version == storageRevision
      else { throw PostMeetingSettingsChanged() }
    }
  }

  public func bindings(for language: MeetingLanguage) -> [RoleProviderBinding] {
    var bindings = configuration.bindings
    let liveBinding = binding(for: .liveTranscriber)
    let index: Int
    if let existingIndex = bindings.firstIndex(where: { $0.role == .liveTranscriber }) {
      index = existingIndex
      bindings[index] = liveBinding
    } else {
      index = bindings.endIndex
      bindings.append(liveBinding)
    }
    guard liveBinding.usesAutomaticLanguageRouting else {
      return bindings
    }

    // 08-11 纯 Qwen 体验分支:自动路由对 Auto/中/英一律选择 Qwen3-ASR。
    // 语言选择器仍管会中识别语种意图,由 Qwen actual stream 翻成 option;
    // 它不决定纪要份数。SenseVoice 与 Apple 只保留为设置页显式手选项。
    // Qwen 缺模型或启动失败由转写引擎如实报错,这里不得静默回退。
    let preferredID = "qwen3-asr-0.6b"
    guard
      let descriptor = registry.provider(
        id: preferredID,
        for: .liveTranscriber
      )
    else {
      return bindings
    }
    bindings[index].providerID = descriptor.id
    bindings[index].baseURL = descriptor.defaultBaseURL
    bindings[index].model = descriptor.defaultModel
    bindings[index].automaticLanguageRouting = true
    return bindings
  }

  /// 切换供应商：baseURL/model/APP ID/TOS 桶与区域重置为新供应商的默认值
  /// （这些是与供应商绑定的配置）；推理强度（`thinkingEnabled` 与 `reasoningEffort`）
  /// 是角色层面的偏好，不随供应商重置。
  ///
  /// 保留的是用户**原样选定**的档位，不是能力协商后的结果——存降级后的值会让
  /// 「自定义 → qwen → 自定义」把用户原本选的最高档悄悄毁掉。
  public func selectProvider(id: String, for role: ProviderRole) {
    selectProvider(id: id, in: ProviderSelectionSlot(role: role))
  }

  public func selectProvider(id: String, for lane: LLMLane) {
    selectProvider(id: id, in: ProviderSelectionSlot(lane: lane))
  }

  private func selectProvider(id: String, in slot: ProviderSelectionSlot) {
    let role = slot.role
    guard let descriptor = registry.provider(id: id, for: role) else {
      return
    }
    allowPersist = true
    // 档位偏好取本处选择原样存的值;慢路跟随快路时取到的就是快路的值(问答跟随慢路同理)。
    let previous: (effort: ReasoningEffortLevel?, thinking: Bool)
    if slot == .slowSummary || slot == .meetingQA, let current = currentSelection(slot) {
      previous = (current.reasoningEffort, current.thinkingEnabled)
    } else {
      let binding = binding(for: role)
      previous = (binding.reasoningEffort, binding.thinkingEnabled)
    }
    let channel = findOrCreateChannel(
      providerID: descriptor.id,
      baseURL: descriptor.defaultBaseURL,
      appID: "",
      role: role,
      name: descriptor.displayName,
      model: descriptor.defaultModel
    )
    var selection =
      currentSelection(slot)
      ?? RoleChannelSelection(
        role: role,
        channelID: channel.id,
        model: descriptor.defaultModel,
        reasoningEffort: previous.effort,
        thinkingEnabled: previous.thinking
      )
    selection.channelID = channel.id
    selection.model = descriptor.defaultModel
    selection.reasoningEffort = previous.effort
    selection.thinkingEnabled = previous.thinking
    if role == .liveTranscriber {
      selection.automaticLanguageRouting = false
    }
    storeSelection(selection, in: slot)
    persist()
    if role == .batchASR {
      scheduleStorageHealthCheck()
    }
  }

  /// 用户在设置页选定推理档位。写入新字段的同时回写旧布尔，保证降级回旧版本仍可用；
  /// **回写只发生在用户主动选档时**——否则会把只有 `thinkingEnabled` 的旧配置改坏。
  public func updateReasoningEffort(
    _ level: ReasoningEffortLevel,
    for role: ProviderRole
  ) {
    updateReasoningEffort(level, in: ProviderSelectionSlot(role: role))
  }

  public func updateReasoningEffort(_ level: ReasoningEffortLevel, for lane: LLMLane) {
    updateReasoningEffort(level, in: ProviderSelectionSlot(lane: lane))
  }

  private func updateReasoningEffort(_ level: ReasoningEffortLevel, in slot: ProviderSelectionSlot)
  {
    allowPersist = true
    var selection = currentSelection(slot) ?? defaultSelection(for: slot.role)
    selection.reasoningEffort = level
    selection.thinkingEnabled = level != .off
    storeSelection(selection, in: slot)
    persist()
  }

  /// 这一次真正会发出去的档位（用户选择 → 供应商能力协商后的结果）。
  /// 供设置页显示与运行时构造客户端共用；**不回写配置**。
  public func effectiveReasoningEffort(for role: ProviderRole) -> ReasoningEffortLevel {
    reasoningResolution(in: ProviderSelectionSlot(role: role)).level
  }

  public func effectiveReasoningEffort(for lane: LLMLane) -> ReasoningEffortLevel {
    reasoningResolution(in: ProviderSelectionSlot(lane: lane)).level
  }

  /// 只提示运行时识别造成的落差，不改用户选择，也不把待尝试档称作已成功。
  public func reasoningFallbackNotice(for role: ProviderRole) -> String? {
    reasoningFallbackNotice(in: ProviderSelectionSlot(role: role))
  }

  public func reasoningFallbackNotice(for lane: LLMLane) -> String? {
    reasoningFallbackNotice(in: ProviderSelectionSlot(lane: lane))
  }

  private func reasoningFallbackNotice(in slot: ProviderSelectionSlot) -> String? {
    guard let selection = currentSelection(slot),
      configuration.channel(id: selection.channelID)?.providerID == "custom-openai-compatible",
      let knowledge = reasoningFallbackKnowledge[
        ReasoningCacheKey(
          channelID: selection.channelID,
          model: selection.model.trimmingCharacters(in: .whitespacesAndNewlines))]
    else { return nil }
    let requested = reasoningResolution(in: slot).level
    guard let next = knowledge.resolve(requested) else {
      // 关思考的写法都试过、但曾有写法拿到 200：调用仍成功，只是关不掉思考。
      // 不能提示「请检查配置」，改配置会清空已识别的结果。
      if requested == .off, knowledge.ignoredOffStyle != nil {
        return "该模型无法关闭思考，按服务端默认档位执行。"
      }
      return "该模型已拒绝可用推理档位，请检查渠道与模型配置。"
    }
    if next.level != requested {
      let execution =
        knowledge.confirmedLevels[requested]?.contains(next.level) == true ? "已按" : "下次按"
      if requested == .off {
        return "该模型无法通过已有写法关闭思考，\(execution)\(next.level.displayName)执行。"
      }
      return "不支持\(requested.displayName)，\(execution)\(next.level.displayName)执行。"
    }
    if requested == .off, knowledge.observedIgnoredOff,
      !knowledge.confirmedOffStyles.contains(next.offStyle)
    {
      return "关闭思考的写法未生效，已保留本次结果，下次尝试其它写法。"
    }
    return nil
  }

  private func reasoningFallbackContext(channelID: String, model: String)
    -> ReasoningFallbackContext
  {
    let key = ReasoningCacheKey(channelID: channelID, model: model)
    let generation = reasoningFallbackGeneration
    return ReasoningFallbackContext(
      read: { @MainActor [weak self] in
        guard let self, self.reasoningFallbackGeneration == generation else {
          return ReasoningFallbackKnowledge()
        }
        return self.reasoningFallbackKnowledge[key] ?? ReasoningFallbackKnowledge()
      },
      merge: { @MainActor [weak self] update in
        guard let self, self.reasoningFallbackGeneration == generation else { return update }
        var knowledge = self.reasoningFallbackKnowledge[key] ?? ReasoningFallbackKnowledge()
        knowledge.formUnion(update)
        if self.reasoningFallbackKnowledge[key] != knowledge {
          self.reasoningFallbackKnowledge[key] = knowledge
        }
        return knowledge
      }
    )
  }

  public func supportedReasoningLevels(for role: ProviderRole) -> [ReasoningEffortLevel] {
    supportedReasoningLevels(in: ProviderSelectionSlot(role: role))
  }

  public func supportedReasoningLevels(for lane: LLMLane) -> [ReasoningEffortLevel] {
    supportedReasoningLevels(in: ProviderSelectionSlot(lane: lane))
  }

  private func supportedReasoningLevels(in slot: ProviderSelectionSlot) -> [ReasoningEffortLevel] {
    let role = slot.role
    if let selection = currentSelection(slot),
      let channel = configuration.channel(id: selection.channelID)
    {
      // ChatGPT 账户渠道:档位按模型来自账户目录;未知就是空,不并入「关」。
      if channel.providerID == ChatGPTPlanContract.providerID {
        return channel.modelReasoningLevels?[selection.model] ?? []
      }
      // 渠道自己的声明优先;没有声明跟随 ProviderDescriptor。
      if let levels = channel.supportedReasoningLevels {
        return levels.union([.off]).sorted()
      }
      guard let descriptor = registry.provider(id: channel.providerID, for: role) else {
        return [.off]
      }
      return descriptor.supportedReasoningLevels.sorted()
    }
    let binding = binding(for: role)
    guard let descriptor = registry.provider(id: binding.providerID, for: role) else {
      return [.off]
    }
    return descriptor.supportedReasoningLevels.sorted()
  }

  private func reasoningResolution(
    in slot: ProviderSelectionSlot
  ) -> ReasoningEffortPolicy.Resolution {
    let role = slot.role
    let requested: ReasoningEffortLevel
    let supported: Set<ReasoningEffortLevel>
    let providerID: String
    if let selection = currentSelection(slot) {
      requested = selection.effectiveReasoningEffort
      let channel = configuration.channel(id: selection.channelID)
      // ChatGPT 账户渠道不就近降级:不支持的档位由 selectionIssue 提示、发出前拒绝。
      if channel?.providerID == ChatGPTPlanContract.providerID {
        return ReasoningEffortPolicy.Resolution(level: requested, downgradeNotice: nil)
      }
      providerID = channel?.providerID ?? ""
      supported =
        channel?.supportedReasoningLevels
        ?? registry.provider(id: providerID, for: role)?
        .supportedReasoningLevels
        ?? [.off]
    } else {
      let binding = binding(for: role)
      requested = binding.effectiveReasoningEffort
      providerID = binding.providerID
      supported =
        registry.provider(id: providerID, for: role)?
        .supportedReasoningLevels ?? [.off]
    }
    return ReasoningEffortPolicy.resolve(
      requested: requested,
      supported: supported,
      role: role,
      providerID: providerID
    )
  }

  public func selectAutomaticLiveTranscriberRouting() {
    allowPersist = true
    let binding = registry.defaultBinding(for: .liveTranscriber)
    let channel = findOrCreateChannel(
      providerID: binding.providerID,
      baseURL: binding.baseURL,
      appID: binding.appID,
      role: .liveTranscriber,
      name: registry.provider(id: binding.providerID, for: .liveTranscriber)?
        .displayName ?? binding.providerID,
      model: binding.model
    )
    var selection =
      configuration.selection(for: .liveTranscriber)
      ?? RoleChannelSelection(role: .liveTranscriber, channelID: channel.id, model: binding.model)
    selection.channelID = channel.id
    selection.model = binding.model
    selection.automaticLanguageRouting = true
    Self.upsert(selection, in: &configuration)
    persist()
  }

  /// 旧 UI 的整绑定写入入口(兼容层):模型/推理档位/角色专属字段落到角色选择,存储字段落到独立存储配置。
  /// 只收展示时取得、渠道和存储代次仍未变的绑定，过期即忽略。连接信息(providerID/地址/APP ID)
  /// 与当前渠道不同时只改选或新建渠道，绝不就地改已有渠道的地址而沿用它的凭证。
  public func update(_ binding: RoleProviderBinding) {
    guard (try? requireBound(binding, storage: binding.role == .batchASR)) != nil else {
      logger.notice("整绑定写入已过期，未保存")
      return
    }
    allowPersist = true
    let safeBinding = Self.sanitizingAzureContainerURL(in: binding)
    syncChannelAndSelection(for: safeBinding)
    if safeBinding.role == .batchASR {
      syncStorage(from: safeBinding)
    }
    persist()
    if safeBinding.role == .batchASR {
      scheduleStorageHealthCheck()
    }
  }

  private func syncChannelAndSelection(for binding: RoleProviderBinding) {
    let selection = configuration.selection(for: binding.role)
    let currentChannel = selection.flatMap { configuration.channel(id: $0.channelID) }
    let matchesCurrent =
      currentChannel != nil
      && currentChannel?.providerID == binding.providerID
      && Self.normalizedEndpoint(currentChannel?.baseURL ?? "")
        == Self.normalizedEndpoint(binding.baseURL)
      && (currentChannel?.appID ?? "") == binding.appID

    let targetChannelID: String
    if let currentChannel, matchesCurrent {
      targetChannelID = currentChannel.id
    } else if let reusable = configuration.channels.first(where: {
      $0.providerID == binding.providerID
        && Self.normalizedEndpoint($0.baseURL) == Self.normalizedEndpoint(binding.baseURL)
        && $0.appID == binding.appID
        && $0.supportedRoles.contains(binding.role)
    }) {
      targetChannelID = reusable.id
    } else {
      // 连接信息变了就另用 ID:原渠道的地址和凭证保持一致,共用它的角色也不受影响;
      // 原 ChatGPT 渠道必须留下,让用户仍能退出或重试清理。
      targetChannelID =
        findOrCreateChannel(
          providerID: binding.providerID,
          baseURL: binding.baseURL,
          appID: binding.appID,
          role: binding.role,
          name: registry.provider(id: binding.providerID, for: binding.role)?
            .displayName ?? binding.providerID,
          model: binding.model
        ).id
    }

    var updatedSelection =
      selection
      ?? RoleChannelSelection(
        role: binding.role,
        channelID: targetChannelID,
        model: binding.model
      )
    updatedSelection.channelID = targetChannelID
    updatedSelection.model = binding.model
    updatedSelection.thinkingEnabled = binding.thinkingEnabled
    updatedSelection.reasoningEffort = binding.reasoningEffort
    updatedSelection.asrResourceID = binding.asrResourceID
    // 切换火山模型版本时,存下的模型名跟着换(读路径 `bindings` 本来就按版本给)。
    updatedSelection.model = ProviderConfiguration.batchModelName(
      for: updatedSelection, providerID: binding.providerID)
    updatedSelection.automaticLanguageRouting = binding.automaticLanguageRouting
    Self.upsert(updatedSelection, in: &configuration)
  }

  /// 存储字段落到独立配置;账户基址与 TOS endpoint 来源保持冻结,不随编辑漂移。
  private func syncStorage(from binding: RoleProviderBinding) {
    var storage = configuration.storage
    storage.kind = binding.storageProviderKind
    storage.tosBucket = binding.tosBucket
    storage.tosRegion = binding.tosRegion
    storage.azureContainerURL = binding.azureContainerURL
    storage.r2AccountID = binding.r2AccountID
    storage.r2Bucket = binding.r2Bucket
    configuration.storage = storage
  }

  private func findOrCreateChannel(
    providerID: String,
    baseURL: String,
    appID: String,
    role: ProviderRole,
    name: String,
    model: String
  ) -> ProviderChannel {
    if let existing = configuration.channels.first(where: {
      $0.providerID == providerID
        && Self.normalizedEndpoint($0.baseURL) == Self.normalizedEndpoint(baseURL)
        && $0.appID == appID
        && $0.supportedRoles.contains(role)
    }) {
      return existing
    }
    let id = UUID().uuidString
    let channel = ProviderChannel(
      id: id,
      name: name,
      providerID: providerID,
      baseURL: baseURL,
      appID: appID,
      secretReference: "channel.\(id)",
      supportedRoles: [role],
      availableModels:
        model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? [] : [model]
    )
    configuration.channels.append(channel)
    return channel
  }

  private func defaultSelection(for role: ProviderRole) -> RoleChannelSelection {
    let binding = registry.defaultBinding(for: role)
    let channel = findOrCreateChannel(
      providerID: binding.providerID,
      baseURL: binding.baseURL,
      appID: binding.appID,
      role: role,
      name: registry.provider(id: binding.providerID, for: role)?
        .displayName ?? binding.providerID,
      model: binding.model
    )
    return RoleChannelSelection(
      role: role,
      channelID: channel.id,
      model: binding.model,
      reasoningEffort: binding.reasoningEffort,
      thinkingEnabled: binding.thinkingEnabled,
      asrResourceID: binding.asrResourceID,
      automaticLanguageRouting: binding.automaticLanguageRouting
    )
  }

  /// `roleSelections` 的唯一写入口。写会中总结(快路)前先物化慢路:只改快路时,
  /// 尚未单独保存过的慢路必须保留改动前的值,不能隐式跟着变。
  private static func upsert(_ selection: RoleChannelSelection, in configuration: inout ProviderConfiguration) {
    if selection.role == .liveSummaryLLM, configuration.slowSummarySelection == nil {
      configuration.slowSummarySelection = configuration.selection(for: .liveSummaryLLM)
    }
    if let index = configuration.roleSelections.firstIndex(where: {
      $0.role == selection.role
    }) {
      configuration.roleSelections[index] = selection
    } else {
      configuration.roleSelections.append(selection)
    }
  }

  private func currentSelection(_ slot: ProviderSelectionSlot) -> RoleChannelSelection? {
    slot.lane.map { configuration.selection(for: $0) } ?? configuration.selection(for: slot.role)
  }

  /// 按处写回选择:慢路、会中问答各写独立键,其余写 `roleSelections`(经 `upsert` 物化慢路)。
  private func storeSelection(_ selection: RoleChannelSelection, in slot: ProviderSelectionSlot) {
    Self.storeSelection(selection, in: slot, of: &configuration)
  }

  private static func storeSelection(
    _ selection: RoleChannelSelection, in slot: ProviderSelectionSlot, of configuration: inout ProviderConfiguration
  ) {
    switch slot {
    case .slowSummary:
      var slow = selection
      slow.role = .liveSummaryLLM
      configuration.slowSummarySelection = slow
    case .meetingQA:
      var qa = selection
      qa.role = .liveSummaryLLM
      configuration.meetingQASelection = qa
    case .liveTranscriber, .fastSummary, .batchASR, .minutes:
      upsert(selection, in: &configuration)
    }
  }

  /// 会中问答的单独选择不参与引用完整性检查;它引用的渠道被删、不再支持会中总结,
  /// 或声明的模型里没有它用的模型时,清回 nil,回到跟随慢路。
  private func dropInvalidMeetingQASelection() {
    Self.dropInvalidMeetingQASelection(in: &configuration)
  }

  private static func dropInvalidMeetingQASelection(in configuration: inout ProviderConfiguration) {
    guard let qa = configuration.meetingQASelection else { return }
    guard let channel = configuration.channel(id: qa.channelID),
      channel.supportedRoles.contains(.liveSummaryLLM),
      channel.availableModels.isEmpty
        || declaredModel(matching: qa.model, in: channel.availableModels) != nil
    else {
      configuration.meetingQASelection = nil
      return
    }
  }

  // MARK: - 渠道 CRUD 与角色选择(新信息架构的核心 API)

  /// 创建渠道。`id` 是新建表单打开时预先生成的渠道 ID(不给就现生成),`secrets` 是表单里一起填的
  /// 凭证(ui-polish D-13)。一次保存:校验 → 编码候选配置 → 一次提交密钥 → 发布配置,
  /// 前一步失败后面都不做,钥匙串和配置都不变。
  @discardableResult
  public func createChannel(
    id requestedID: String? = nil,
    name: String,
    providerID: String,
    baseURL: String,
    appID: String = "",
    supportedRoles: Set<ProviderRole>,
    availableModels: [String] = [],
    supportedReasoningLevels: Set<ReasoningEffortLevel>? = nil,
    secrets: [ProviderSecretSlot: String] = [:]
  ) throws -> ProviderChannel {
    guard requestedID == nil || requestedID != pendingChannelID else { throw CancellationError() }
    let plan = try prepareCreation(
      id: requestedID, name: name, providerID: providerID, baseURL: baseURL, appID: appID,
      supportedRoles: supportedRoles, availableModels: availableModels,
      supportedReasoningLevels: supportedReasoningLevels, secrets: secrets)
    try commitChannelSave(plan)
    return configuration.channel(id: plan.channel.id) ?? plan.channel
  }

  private typealias ChannelSave = (
    candidate: ProviderConfiguration, channel: ProviderChannel, changes: [String: String?],
    tombstones: Set<String>
  )

  private func prepareCreation(
    id requestedID: String? = nil,
    name: String,
    providerID: String,
    baseURL: String,
    appID: String = "",
    supportedRoles: Set<ProviderRole>,
    availableModels: [String] = [],
    supportedReasoningLevels: Set<ReasoningEffortLevel>? = nil,
    secrets: [ProviderSecretSlot: String] = [:]
  ) throws -> ChannelSave {
    allowPersist = true
    let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedName.isEmpty else {
      throw ProviderChannelError.emptyName
    }
    // ChatGPT 账户渠道的地址固定,不接受用户填写(令牌只发往契约端点)。
    let trimmedURL =
      providerID == ChatGPTPlanContract.providerID
      ? ChatGPTPlanContract.apiBaseURL.absoluteString
      : baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmedURL.isEmpty {
      guard let url = URL(string: trimmedURL), url.scheme != nil, url.host != nil else {
        throw ProviderChannelError.invalidBaseURL(baseURL)
      }
    }
    let id = requestedID ?? UUID().uuidString
    guard configuration.channel(id: id) == nil, !retiredIDs.contains(id) else {
      throw ProviderChannelError.channelIDInUse
    }
    var channel = ProviderChannel(
      id: id,
      name: trimmedName,
      providerID: providerID,
      baseURL: trimmedURL,
      appID: appID,
      secretReference: "channel.\(id)",
      supportedRoles: supportedRoles,
      availableModels: availableModels,
      supportedReasoningLevels: supportedReasoningLevels
    )
    // 新建渠道只用这次填的鉴权(ui-polish D-13 第 2a 行):不回落旧版按角色、服务商和地址派生的账户。
    // 否则新建火山只填 APP ID 加 Access Token 时,旧派生账户里的 API Key 会优先生效。
    channel.readsOwnSecretsOnly = true
    let changes = Self.secretChanges(filled: secrets, for: channel)
    // 写后未证实的新建 ID 只能由原表单整组重存，不能被空提交或部分重填占用。
    let own = Set(secretSlots(providerID: providerID).map { Self.secretAccount(slot: $0, for: channel) })
    guard isolatedGroups.allSatisfy({ own.isDisjoint(with: $0) || Set(changes.keys).isSuperset(of: $0) })
    else { throw PostMeetingSettingsChanged() }
    var candidate = configuration
    candidate.channels.append(channel)
    let unfilled = secretSlots(providerID: providerID).filter { !Self.isFilled(secrets[$0]) }
    return (candidate, channel, changes, Set(unfilled.map { Self.secretAccount(slot: $0, for: channel) }))
  }

  /// 编辑渠道:ID 及其 ChatGPT / 非 ChatGPT 认证类型不可变;
  /// 不得把仍引用它的角色移出能力集(引用完整性)。
  ///
  /// `secrets` 是表单里一起填的密钥,和配置在同一次保存里生效(ui-polish D-13):校验 → 编码候选
  /// 配置 → 一次提交密钥 → 发布配置。改目标(换服务商或换源)时必须带上新目标的必填密钥;
  /// 提交时删掉新服务商用得到、这次没填的槽位,并让渠道只读本渠道账户,旧目标的钥匙不再被读到。
  public func updateChannel(
    _ channel: ProviderChannel, secrets: [ProviderSecretSlot: String] = [:]
  ) throws {
    try updateChannel(channel, secrets: secrets, choices: [:])
  }

  package func updateChannel(
    _ channel: ProviderChannel, secrets: [ProviderSecretSlot: String] = [:],
    choices: [ProviderSelectionSlot: String]
  ) throws {
    guard channel.id != pendingChannelID else { throw CancellationError() }
    let plan = try prepareUpdate(channel, secrets: secrets, choices: choices)
    try commitChannelSave(plan)
  }

  /// 详情只能改本渠道已有的分配。沿用单项选择的写入规则，但在完整校验前不发布。
  private func applyChannelChoices(
    _ choices: [ProviderSelectionSlot: String], for channel: ProviderChannel,
    to candidate: inout ProviderConfiguration
  ) throws {
    for (slot, value) in choices {
      guard var selection = currentSelection(slot), selection.channelID == channel.id,
        channel.supportedRoles.contains(slot.role),
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      else { throw PostMeetingSettingsChanged() }
      if slot == .batchASR,
        registry.provider(id: channel.providerID, for: .batchASR)?.asrVendorKind == .volcengine {
        guard let name = ASRModelNaming.selectionModelName(forVolcengineResource: value) else {
          throw PostMeetingSettingsChanged()
        }
        selection.asrResourceID = value
        selection.model = name
      } else {
        guard let model = Self.declaredModel(matching: value, in: channel.availableModels) else {
          throw PostMeetingSettingsChanged()
        }
        selection.model = model
      }
      Self.storeSelection(selection, in: slot, of: &candidate)
    }
  }

  private func prepareUpdate(
    _ channel: ProviderChannel, secrets: [ProviderSecretSlot: String], choices: [ProviderSelectionSlot: String]
  ) throws -> ChannelSave {
    allowPersist = true
    guard let index = configuration.channels.firstIndex(where: { $0.id == channel.id }) else {
      throw ProviderChannelError.notFound(channelID: channel.id)
    }
    guard
      (configuration.channels[index].providerID == ChatGPTPlanContract.providerID)
        == (channel.providerID == ChatGPTPlanContract.providerID)
    else {
      throw ProviderChannelError.authenticationTypeChangeRequiresNewChannel
    }
    let trimmedName = channel.name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedName.isEmpty else {
      throw ProviderChannelError.emptyName
    }
    let trimmedURL =
      channel.providerID == ChatGPTPlanContract.providerID
      ? ChatGPTPlanContract.apiBaseURL.absoluteString
      : channel.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmedURL.isEmpty {
      guard let url = URL(string: trimmedURL), url.scheme != nil, url.host != nil else {
        throw ProviderChannelError.invalidBaseURL(channel.baseURL)
      }
    }
    // 先应用同次改选，移除旧模型时按最终分配校验，含跟随快路的隐式慢路。
    var candidate = configuration
    try applyChannelChoices(choices, for: channel, to: &candidate)
    for (slot, selection) in candidate.selectionsBySlot
    where selection.channelID == channel.id {
      guard channel.supportedRoles.contains(slot.role) else {
        throw ProviderChannelError.capabilityMismatch(
          channelName: trimmedName,
          role: slot.role
        )
      }
      // 火山识别版本由资源 ID 决定，渠道清单里可能只保留出厂版本的显示名。
      if slot == .batchASR,
        registry.provider(id: channel.providerID, for: .batchASR)?.asrVendorKind == .volcengine,
        selection.model == ASRModelNaming.selectionModelName(forVolcengineResource: selection.selectedASRResourceID)
      { continue }
      // 引用完整性延伸到模型:非空模型列表必须仍包含引用角色正在用的模型
      // (大小写不敏感)——否则保存一生效,该角色的选择就成了渠道声明外的组合。
      // 校验全部在写入前,拒绝就是整体拒绝,不存在写了一半的状态。
      guard
        channel.availableModels.isEmpty
          || Self.declaredModel(matching: selection.model, in: channel.availableModels)
            != nil
      else {
        // 报错要给出路:带上正在引用该模型的角色,用户才知道去哪个角色卡解锁。
        // 收集与匹配同一口径(大小写折叠):既然白名单匹配不分大小写,大小写变体
        // 引用同一被删模型的角色也一样被挡,漏列会让用户少解锁一张角色卡。
        let foldedModel = selection.model.lowercased()
        let referencingSlots = candidate.selectionsBySlot
          .filter {
            $0.selection.channelID == channel.id
              && $0.selection.model.lowercased() == foldedModel
          }
          .map(\.slot)
        throw ProviderChannelError.modelNotDeclared(
          channelName: trimmedName,
          model: selection.model,
          slots: referencingSlots
        )
      }
    }
    var sanitized = channel
    sanitized.name = trimmedName
    sanitized.baseURL = trimmedURL
    let stored = configuration.channels[index]
    var secretChanges: [String: String?]
    if channel.providerID != ChatGPTPlanContract.providerID,
      stored.secretTarget != sanitized.secretTarget
    {
      guard requiredSecretsFilled(providerID: sanitized.providerID, appID: sanitized.appID, secrets: secrets)
      else { throw ProviderChannelError.retargetRequiresSecret(channelName: trimmedName) }
      sanitized.legacySecretAccountBase = nil
      sanitized.readsOwnSecretsOnly = true
      secretChanges = Self.secretChanges(filled: secrets, for: sanitized)
      for slot in secretSlots(providerID: sanitized.providerID) where !Self.isFilled(secrets[slot]) {
        secretChanges[Self.secretAccount(slot: slot, for: sanitized)] = .some(nil)
      }
    } else {
      secretChanges = Self.secretChanges(filled: secrets, for: sanitized)
    }
    candidate.channels[index] = sanitized
    Self.dropInvalidMeetingQASelection(in: &candidate)
    return (candidate, sanitized, secretChanges, [])
  }

  /// 这家服务商用得到的密钥槽位:火山两把,其他要密钥的一把,本机引擎和 ChatGPT 没有。
  public func secretSlots(providerID: String) -> [ProviderSecretSlot] {
    guard let descriptor = registry.providers.first(where: { $0.id == providerID }),
      descriptor.requiresAPIKey
    else { return [] }
    return descriptor.asrVendorKind == .volcengine ? [.apiKey, .accessToken] : [.apiKey]
  }

  /// 必填密钥是否齐:火山是 API Key,或 APP ID 加 Access Token;其他要密钥的是 API Key。
  public func requiredSecretsFilled(
    providerID: String, appID: String, secrets: [ProviderSecretSlot: String]
  ) -> Bool {
    let slots = secretSlots(providerID: providerID)
    guard !slots.isEmpty else { return true }
    if Self.isFilled(secrets[.apiKey]) { return true }
    return slots.contains(.accessToken) && Self.isFilled(appID) && Self.isFilled(secrets[.accessToken])
  }

  private static func isFilled(_ value: String?) -> Bool {
    !(value ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  /// 填了的密钥(空白算没填,不写也不清旧值)按渠道账户展开,去首尾空白。
  private static func secretChanges(
    filled secrets: [ProviderSecretSlot: String], for channel: ProviderChannel
  ) -> [String: String?] {
    var changes: [String: String?] = [:]
    for (slot, value) in secrets where isFilled(value) {
      changes[secretAccount(slot: slot, for: channel)] =
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    return changes
  }

  // 只互斥设置写入。已进入读改写的操作必须结算，即使视图随后消失。
  private var pendingChannelID: String?

  // 仅记录非密账户名。每组必须整笔重存，不能以单槽重试放行其他未核实的槽。
  private var retiredIDs: Set<String> {
    Set(defaults.stringArray(forKey: "provider-retired-channel-ids") ?? [])
  }

  private var policyValid: Bool {
    let groups = defaults.object(forKey: "provider-unconfirmed-writes")
    let retired = defaults.object(forKey: "provider-retired-channel-ids")
    guard retired == nil || retired is [String] else { return false }
    let removed = defaults.object(forKey: "provider-removed-slots")
    return (groups == nil || groups is [[String]]) && (removed == nil || removed is [String])
  }

  private var isolatedGroups: [[String]] {
    defaults.array(forKey: "provider-unconfirmed-writes") as? [[String]] ?? []
  }

  private var unavailableAccounts: Set<String> { Set(isolatedGroups.joined()) }
  private var removedAccounts: Set<String> {
    Set(defaults.stringArray(forKey: "provider-removed-slots") ?? [])
  }

  private func applyAccountPolicy() {
    (secretStore as? KeychainStore)?.setAccountPolicy(
      unavailable: unavailableAccounts, removed: removedAccounts, valid: policyValid)
  }

  private func setIsolation(_ groups: [[String]]) throws {
    defaults.set(groups, forKey: "provider-unconfirmed-writes")
    applyAccountPolicy()
    guard policyValid, isolatedGroups == groups else { throw PostMeetingSettingsChanged() }
  }

  private func confirmRemoval(_ changes: [String: String?]) throws {
    let keys = Set(changes.keys)
    var removed = removedAccounts.subtracting(keys)
    for (account, value) in changes where value == nil { removed.insert(account) }
    if removed != removedAccounts {
      defaults.set(removed.sorted(), forKey: "provider-removed-slots")
      guard policyValid, removedAccounts == removed else { throw PostMeetingSettingsChanged() }
    }
  }

  // 写前封住的账户在配置、代次和摘要都落定前保持隔离。只清隔离和摘要，通知留到写入结束。
  private func clearIsolation(_ changes: [String: String?]) throws {
    let keys = Set(changes.keys)
    try setIsolation(isolatedGroups.filter { !keys.isSuperset(of: $0) })
    for reader in publication.readers.allObjects where reader !== self {
      for key in keys { reader.invalidateDigests(savedAccount: key) }
    }
  }

  /// 新建渠道没填的槽位禁回退：同 ID 的总包项和独立旧项在显式保存新钥前都不可读。
  private func tombstone(_ accounts: Set<String>) throws {
    let removed = removedAccounts.union(accounts)
    guard removed != removedAccounts else { return }
    defaults.set(removed.sorted(), forKey: "provider-removed-slots")
    applyAccountPolicy()
    guard policyValid, removedAccounts == removed else { throw PostMeetingSettingsChanged() }
  }

  private func beginWrite(_ changes: [String: String?]) throws -> [[String]] {
    guard ownsConfiguration else { throw PostMeetingSettingsChanged() }
    guard !publication.writing else { throw CancellationError() }
    let keys = Set(changes.keys)
    let previous = isolatedGroups
    guard policyValid, previous.allSatisfy({ keys.isDisjoint(with: $0) || keys.isSuperset(of: $0) })
    else { throw PostMeetingSettingsChanged() }
    try setIsolation(previous.filter { keys.isDisjoint(with: $0) } + [keys.sorted()])
    publication.writing = true
    publication.pending = keys
    savingCredentials = true
    for account in keys {
      publication.accounts[account, default: 0] &+= 1
      invalidateDependentRequests(account)
    }
    return previous
  }

  /// 写入占用保持到发布结束，之后才通知其他实例。观察者重入只会被拒或看到完整的新组合。
  private func endWrite() {
    publication.writing = false
    publication.pending = []
    savingCredentials = false
    for reader in publication.readers.allObjects where reader !== self {
      reader.objectWillChange.send()
    }
  }

  private func settleFailedCommit(_ error: Error, previous: [[String]]) throws {
    if !(error is KeychainStore.UnconfirmedWrite) {
      try setIsolation(previous)
    }
    objectWillChange.send()
    invalidateDigests(savedAccount: nil)
  }

  /// 仅供无生产调用方的同步兼容入口。与异步写入共用准入、发布和结算。
  private func writeSynchronously(
    _ changes: [String: String?], candidates: Set<String>, single: Bool = false,
    publish: () throws -> Void
  ) throws {
    let previous = try beginWrite(changes)
    defer { endWrite() }
    do {
      try Self.commit(changes, candidates: candidates, single: single, to: secretStore)
    } catch {
      try settleFailedCommit(error, previous: previous)
      throw error
    }
    try publish()
  }

  private nonisolated static func commit(
    _ changes: [String: String?], candidates: Set<String>, purging: Set<String> = [], single: Bool,
    to secretStore: any ProviderSecretStore
  ) throws {
    if let keychain = secretStore as? KeychainStore {
      try keychain.commitVerified(changes, candidates: candidates.union(changes.keys), purging: purging)
    } else if single, let (account, value) = changes.first, let value {
      try secretStore.save(value, account: account)
    } else {
      try secretStore.commit(changes)
    }
  }

  private func writeCredentials(
    _ changes: [String: String?], candidates: Set<String>, purging: Set<String> = [], single: Bool = false,
    publish: () throws -> Void
  ) async throws {
    try Task.checkCancellation()
    let previous = try beginWrite(changes)
    defer { endWrite() }
    do {
      try await Task.detached(priority: .userInitiated) { [secretStore] in
        try Self.commit(changes, candidates: candidates, purging: purging, single: single, to: secretStore)
      }.value
    } catch {
      try settleFailedCommit(error, previous: previous)
      throw error
    }
    try publish()
  }

  private func candidateAccounts(for channel: ProviderChannel) -> Set<String> {
    var accounts = Set<String>()
    for role in channel.supportedRoles {
      for slot in secretSlots(providerID: channel.providerID) {
        accounts.formUnion(channelSecretCandidates(slot: slot, channel: channel, role: role))
      }
    }
    return accounts
  }

  private static let storageSlots: [ProviderSecretSlot] = [
    .tosAccessKey, .tosSecretKey, .r2AccessKey, .r2SecretKey,
    .azureAccountKey, .azureManagementSAS, .azureReadOnlySAS, .azureSAS,
  ]

  // 凭证改动也是目标改动。持有旧渠道对象或旧绑定的调用方不能再读到这次写入的新钥。
  private func noteCredentialTargets(_ accounts: Set<String>, skipping added: Set<String> = []) {
    var channels = configuration.channels
    for index in channels.indices where !added.contains(channels[index].id)
      && !candidateAccounts(for: channels[index]).isDisjoint(with: accounts) {
      let id = channels[index].id
      publication.targets[id, default: 0] &+= 1
      boundTargets[id] = publication.targets[id]
      channels[index].credentialOrigin.version = boundTargets[id, default: 0]
    }
    configuration.channels = channels
    let storage = configuration.storage
    if Self.storageSlots.contains(where: { accounts.contains(Self.secretAccount(slot: $0, forStorage: storage)) }) {
      publication.storage &+= 1
      storageRevision = publication.storage
    }
  }

  package func saveChannelDraft(
    _ channel: ProviderChannel, creating: Bool, secrets: [ProviderSecretSlot: String],
    choices: [ProviderSelectionSlot: String] = [:]
  ) async throws -> ProviderChannel {
    try Task.checkCancellation()
    guard !savingCredentials else { throw CancellationError() }
    guard ownsConfiguration, !creating || choices.isEmpty,
      creating || channel.credentialOrigin.version == boundTargets[channel.id, default: 0]
    else { throw PostMeetingSettingsChanged() }
    let plan = try creating
      ? prepareCreation(
        id: channel.id, name: channel.name, providerID: channel.providerID,
        baseURL: channel.baseURL, appID: channel.appID, supportedRoles: channel.supportedRoles,
        availableModels: channel.availableModels, secrets: secrets)
      : prepareUpdate(channel, secrets: secrets, choices: choices)
    var candidate = plan.candidate
    var data = try JSONEncoder().encode(candidate)
    if plan.changes.isEmpty {
      try publishChannel(candidate, data: data, secretChanges: [:], tombstones: plan.tombstones)
    } else {
      let original = configuration
      pendingChannelID = channel.id
      defer { pendingChannelID = nil }
      var candidates = candidateAccounts(for: plan.channel)
      if let old = original.channel(id: channel.id) { candidates.formUnion(candidateAccounts(for: old)) }
      try await writeCredentials(plan.changes, candidates: candidates) {
        // 等待期间目录刷新、其他设置可能变化，仅发布当前编辑的渠道。
        if configuration != original {
          candidate = configuration
          if let index = candidate.channels.firstIndex(where: { $0.id == channel.id }) {
            candidate.channels[index] = plan.channel
          } else {
            candidate.channels.append(plan.channel)
          }
          try applyChannelChoices(choices, for: plan.channel, to: &candidate)
          Self.dropInvalidMeetingQASelection(in: &candidate)
          data = try JSONEncoder().encode(candidate)
        }
        try publishChannel(candidate, data: data, secretChanges: plan.changes, tombstones: plan.tombstones)
      }
    }
    return configuration.channel(id: plan.channel.id) ?? plan.channel
  }

  /// 仅供同步兼容入口。设置页只有不含密钥的保存走这里。
  private func commitChannelSave(_ plan: ChannelSave) throws {
    let data = try JSONEncoder().encode(plan.candidate)
    guard !plan.changes.isEmpty else {
      return try publishChannel(plan.candidate, data: data, secretChanges: [:], tombstones: plan.tombstones)
    }
    var candidates = candidateAccounts(for: plan.channel)
    if let old = configuration.channel(id: plan.channel.id) { candidates.formUnion(candidateAccounts(for: old)) }
    try writeSynchronously(plan.changes, candidates: candidates) {
      try publishChannel(plan.candidate, data: data, secretChanges: plan.changes, tombstones: plan.tombstones)
    }
  }

  private func publishChannel(
    _ candidate: ProviderConfiguration, data: Data, secretChanges: [String: String?],
    tombstones: Set<String>
  ) throws {
    guard !insidePublishCallback else { throw CancellationError() }
    guard ownsConfiguration, policyValid else { throw PostMeetingSettingsChanged() }
    if !secretChanges.isEmpty { try confirmRemoval(secretChanges) }
    try tombstone(tombstones)
    let previous = defaults.data(forKey: defaultsKey)
    if allowPersist {
      defaults.set(data, forKey: defaultsKey)
      guard defaults.data(forKey: defaultsKey) == data else {
        for account in secretChanges.keys { invalidateDigests(savedAccount: account) }
        throw PostMeetingSettingsChanged()
      }
    }
    if !secretChanges.isEmpty {
      do {
        try clearIsolation(secretChanges)
      } catch {
        // 解除隔离被拒，保留原表单及其绑定供整组重试。绝不回写旧凭证包。
        defaults.set(previous, forKey: defaultsKey)
        if defaults.data(forKey: defaultsKey) != previous { configuration = candidate }
        throw error
      }
    }
    let added = Set(candidate.channels.map(\.id)).subtracting(configuration.channels.map(\.id))
    configuration = candidate
    if !secretChanges.isEmpty {
      for account in secretChanges.keys {
        noteCredentialChange(account)
        invalidateDigests(savedAccount: account)
      }
      // 本次新建的渠道此前没有可持有的旧对象。
      noteCredentialTargets(Set(secretChanges.keys), skipping: added)
      secretRevision += 1
    }
    refreshCloudTranscriptionReadiness()
  }

  /// 删除渠道:仍被任一角色选择引用的渠道不能删(错误列出全部引用角色)。
  /// 历史会议只存快照不反向引用。先删这个渠道的密钥并读回证实,再删渠道设置:密钥没证实删掉时渠道保留;
  /// 密钥删了、设置没删成时,这几个账户仍隔离着,再删一次会接着删完。
  /// ChatGPT 渠道必须由认证所有者确认清盘,删除期间不得开始新授权。
  public func deleteChannel(id: String) async throws {
    allowPersist = true
    guard let channel = configuration.channel(id: id) else {
      throw ProviderChannelError.notFound(channelID: id)
    }
    guard id != pendingChannelID else { throw CancellationError() }
    try checkUnreferenced(channel)
    if channel.providerID == ChatGPTPlanContract.providerID {
      guard let chatGPTPlan,
        try await chatGPTPlan.removeAccountIfSignedOut(
          account: id, performRemoval: { try removeConfiguration(of: channel, secretChanges: [:]) })
      else { throw ProviderChannelError.chatGPTSignedIn(channelName: channel.name) }
      return
    }
    let accounts = secretAccountsRemoved(with: channel)
    guard mayStoreSecret(in: accounts, of: channel) else {
      return try removeConfiguration(of: channel, secretChanges: [:])
    }
    try requireCurrent(channel)
    pendingChannelID = id
    defer { pendingChannelID = nil }
    let changes = Dictionary(uniqueKeysWithValues: accounts.map { ($0, String?.none) })
    var secretsDeleted = false
    do {
      try await writeCredentials(changes, candidates: accounts, purging: accounts) {
        secretsDeleted = true
        try removeConfiguration(of: channel, secretChanges: changes)
      }
    } catch {
      throw secretsDeleted ? error : ProviderChannelError.secretNotDeleted
    }
  }

  private func checkUnreferenced(_ channel: ProviderChannel) throws {
    guard configuration.channel(id: channel.id) != nil else {
      throw ProviderChannelError.notFound(channelID: channel.id)
    }
    let referencingSlots = channelReferences(id: channel.id)
    guard referencingSlots.isEmpty else {
      throw ProviderChannelError.channelInUse(channelName: channel.name, slots: referencingSlots)
    }
  }

  private func removeConfiguration(of channel: ProviderChannel, secretChanges: [String: String?]) throws {
    // 认证检查跨 actor、密钥删除跨线程返回后,用户可能已经把某一路切到此渠道。
    try checkUnreferenced(channel)
    try requireCurrent(channel)
    let retired = retiredIDs.union([channel.id])
    defaults.set(retired.sorted(), forKey: "provider-retired-channel-ids")
    guard retiredIDs == retired else { throw PostMeetingSettingsChanged() }
    var candidate = configuration
    candidate.channels.removeAll { $0.id == channel.id }
    Self.dropInvalidMeetingQASelection(in: &candidate)
    try publishChannel(
      candidate, data: JSONEncoder().encode(candidate), secretChanges: secretChanges, tombstones: [])
  }

  /// 删这个渠道时一起删的密钥账户:它自己的两把(换过服务商时,原来那把在另一个槽里),
  /// 加上它读得到、删掉后没有别的渠道和对象存储会再读的旧派生账户。
  private func secretAccountsRemoved(with channel: ProviderChannel) -> Set<String> {
    guard !secretSlots(providerID: channel.providerID).isEmpty else { return [] }
    let channelSlots: [ProviderSecretSlot] = [.apiKey, .accessToken]
    var stillRead = Set<String>()
    // 别的渠道按它支持的用途、两把都算上;服务商认不出来也照算,宁可少删。
    for other in configuration.channels where other.id != channel.id {
      for role in other.supportedRoles {
        for slot in channelSlots {
          stillRead.formUnion(channelSecretCandidates(slot: slot, channel: other, role: role))
        }
      }
    }
    for slot in Self.storageSlots {
      stillRead.insert(Self.secretAccount(slot: slot, forStorage: configuration.storage))
    }
    let own = channelSlots.map { Self.secretAccount(slot: $0, for: channel) }
    return candidateAccounts(for: channel).union(own).subtracting(stillRead)
  }

  /// 按候选顺序分槽,只留会删的账户。
  private func removedCandidates(_ accounts: Set<String>, of channel: ProviderChannel) -> [[String]] {
    secretSlots(providerID: channel.providerID).flatMap { slot in
      ProviderRole.allCases.filter(channel.supportedRoles.contains).map { role in
        channelSecretCandidates(slot: slot, channel: channel, role: role).filter(accounts.contains)
      }
    }.filter { !$0.isEmpty }
  }

  /// 只有确知没存过才答否:都标成了没有,或本进程刚读过、确实没有。这样删没填过密钥的渠道不碰钥匙串。
  private func mayStoreSecret(in accounts: Set<String>, of channel: ProviderChannel) -> Bool {
    guard unavailableAccounts.isDisjoint(with: accounts) else { return true }
    return removedCandidates(accounts, of: channel).contains { candidates in
      !removedAccounts.isSuperset(of: candidates) && digestCache[candidates] != .missing
    }
  }

  /// 删除确认框用:删这个渠道会不会删掉一把存着的密钥。密钥在别的渠道也用的旧账户里时不会。
  package func secretRemoved(with channel: ProviderChannel) -> StoredSecretSummary {
    let summaries = removedCandidates(secretAccountsRemoved(with: channel), of: channel).map(summary(accounts:))
    if let saved = summaries.first(where: { $0.suffix != nil }) { return saved }
    return summaries.first { $0 != .missing } ?? .missing
  }

  /// 哪些选择正在引用这个渠道(会中快/慢两路分开列出;慢路跟随快路时两处都算)。
  public func channelReferences(id: String) -> [ProviderSelectionSlot] {
    configuration.selectionsBySlot.filter { $0.selection.channelID == id }.map(\.slot)
  }

  public func channelsSupporting(role: ProviderRole) -> [ProviderChannel] {
    configuration.channels.filter { $0.supportedRoles.contains(role) }
  }

  public func selection(for role: ProviderRole) -> RoleChannelSelection? {
    configuration.selection(for: role)
  }

  /// 按用途读取当前有效选择;慢路未单独保存时跟随快路。纯读取,不回写。
  public func selection(for lane: LLMLane) -> RoleChannelSelection? {
    configuration.selection(for: lane)
  }

  /// 角色选择渠道:能力不匹配直接报错,绝不静默换成默认渠道。
  /// ChatGPT 的旧模型不在目录时保持未选,等待用户明确选择;API 渠道保留首项回退。
  /// 仅大小写不同时纠正为声明值;API 渠道空列表不约束当前值。
  public func selectChannel(channelID: String, for role: ProviderRole) throws {
    try selectChannel(channelID: channelID, in: ProviderSelectionSlot(role: role))
  }

  public func selectChannel(channelID: String, for lane: LLMLane) throws {
    try selectChannel(channelID: channelID, in: ProviderSelectionSlot(lane: lane))
  }

  private func selectChannel(channelID: String, in slot: ProviderSelectionSlot) throws {
    guard ownsConfiguration else { throw PostMeetingSettingsChanged() }
    guard channelID != pendingChannelID else { throw CancellationError() }
    let role = slot.role
    allowPersist = true
    guard let channel = configuration.channel(id: channelID) else {
      throw ProviderChannelError.notFound(channelID: channelID)
    }
    guard channel.supportedRoles.contains(role) else {
      throw ProviderChannelError.capabilityMismatch(channelName: channel.name, role: role)
    }
    var selection =
      currentSelection(slot)
      ?? RoleChannelSelection(role: role, channelID: channelID, model: "")
    selection.channelID = channelID
    if channel.providerID == ChatGPTPlanContract.providerID {
      selection.model =
        Self.declaredModel(matching: selection.model, in: channel.availableModels) ?? ""
    } else if !channel.availableModels.isEmpty {
      selection.model =
        Self.declaredModel(matching: selection.model, in: channel.availableModels)
        ?? channel.availableModels[0]
    }
    // 显式选渠道 = 退出自动路由(与旧 UI selectProvider 的语义一致);
    // 不清掉的话,会中速记选了具体引擎也会被自动路由拽回 Qwen。
    if role == .liveTranscriber {
      selection.automaticLanguageRouting = false
    }
    storeSelection(selection, in: slot)
    persist()
  }

  public var speakerDiarizationEnabled: Bool {
    configuration.speakerDiarizationEnabled ?? false
  }

  public func setSpeakerDiarization(_ enabled: Bool) {
    allowPersist = true
    configuration.speakerDiarizationEnabled = enabled ? true : nil
    persist()
  }

  /// 会中速记的 Pro 模式开关(PR-08)。记的是用户的选择;本场是否真走 Pro 看开会时的 `LiveProPlan`。
  public var liveProModeEnabled: Bool {
    configuration.liveProModeEnabled ?? false
  }

  /// 打开或关掉 Pro 模式,算一次显式保存;关掉写回 nil。
  public func setLiveProMode(_ enabled: Bool) {
    allowPersist = true
    configuration.liveProModeEnabled = enabled ? true : nil
    persist()
  }

  /// 角色选择模型:渠道声明了模型列表时,不支持的组合不能选(匹配大小写不敏感,
  /// 仅大小写不同时落盘值取列表声明的那条——渠道声明的才是它承诺可发的)。
  public func selectModel(_ model: String, for role: ProviderRole) throws {
    try selectModel(model, in: ProviderSelectionSlot(role: role))
  }

  public func selectModel(_ model: String, for lane: LLMLane) throws {
    try selectModel(model, in: ProviderSelectionSlot(lane: lane))
  }

  private func selectModel(_ model: String, in slot: ProviderSelectionSlot) throws {
    let role = slot.role
    allowPersist = true
    guard let selection = currentSelection(slot) else {
      throw ProviderRuntimeConfigurationError.missingRoleSelection(role)
    }
    guard selection.channelID != pendingChannelID else { throw CancellationError() }
    guard let channel = configuration.channel(id: selection.channelID) else {
      throw ProviderRuntimeConfigurationError.unknownChannel(
        role,
        channelID: selection.channelID
      )
    }
    var resolved = model.trimmingCharacters(in: .whitespacesAndNewlines)
    if !channel.availableModels.isEmpty {
      guard
        let declared = Self.declaredModel(matching: resolved, in: channel.availableModels)
      else {
        throw ProviderChannelError.modelNotDeclared(
          channelName: channel.name,
          model: model,
          slots: []
        )
      }
      resolved = declared
    }
    var updated = selection
    updated.model = resolved
    storeSelection(updated, in: slot)
    persist()
  }

  /// 白名单匹配大小写不敏感:返回**列表里声明的那条**(渠道声明的才是它承诺可发的)。
  /// 精确命中优先;否则取第一条大小写不敏感相等的声明;完全不匹配返回 nil。
  private static func declaredModel(
    matching model: String,
    in availableModels: [String]
  ) -> String? {
    if availableModels.contains(model) {
      return model
    }
    let folded = model.lowercased()
    return availableModels.first { $0.lowercased() == folded }
  }

  // MARK: - Keychain 密钥（多槽位）

  /// 存入前必须去掉首尾空白:凭证几乎总是从控制台复制粘贴来的,尾随空格或换行看不见,
  /// 却会让签名头变成畸形。2026-08-07 实测:R2 对 Access Key ID 长度硬校验,
  /// 多一个空格就是「length 33, should be 32」并返回 HTTP 400
  /// ——而格式正确、仅签名错时它返回的是 401。两者含义完全不同,不能让空格伪装成凭证错误。
  ///
  /// 密钥本身不含首尾空白(各家控制台生成的都是 base64/hex),因此 trim 不会损坏合法值。
  package func saveSecret(
    _ value: String,
    slot: ProviderSecretSlot,
    for binding: RoleProviderBinding
  ) throws {
    allowPersist = true
    let account = try boundDestination(slot, binding)
    try saveSecret(value, account: account)
    if binding.role == .batchASR {
      scheduleStorageHealthCheck()
    }
  }

  // SwiftUI 同一帧会多次询问同一组候选。只保留末四位和状态，按实际账户隔离。
  private var digestRevision = 0
  private var digestCache: [[String]: StoredSecretSummary] = [:]

  package func summary(slot: ProviderSecretSlot, for binding: RoleProviderBinding) -> StoredSecretSummary {
    guard (try? boundDestination(slot, binding)) != nil else { return .unconfirmed }
    return switch secretDestination(slot: slot, for: binding) {
    case .channel(let channel):
      summary(accounts: channelSecretCandidates(slot: slot, channel: channel, role: binding.role))
    case .storage(let storage):
      summary(accounts: [Self.secretAccount(slot: slot, forStorage: storage)])
    case .legacy(let account):
      summary(accounts: [account])
    }
  }

  package func summary(slot: ProviderSecretSlot, forChannel channel: ProviderChannel) -> StoredSecretSummary {
    // 旧对象或别的实例已改写的目标不显示末四位，避免把新钥摘要贴到旧地址上。
    guard (try? requireCurrent(channel)) != nil else { return .unconfirmed }
    return summary(accounts: channelSecretCandidates(slot: slot, channel: channel,
      role: channel.supportedRoles.first ?? .batchASR))
  }

  private func summary(accounts: [String]) -> StoredSecretSummary {
    guard policyValid, unavailableAccounts.isDisjoint(with: accounts) else { return .unconfirmed }
    if let cached = digestCache[accounts] { return cached }
    let revision = digestRevision
    digestCache[accounts] = .loading
    let store = secretStore
    Task { [weak self] in
      let result = await Task.detached(priority: .userInitiated) { () -> StoredSecretSummary in
        do {
          guard let value = try Self.firstAvailableSecret(accounts, load: store.load(account:)) else {
            return .missing
          }
          return .saved(String(value.suffix(4)))
        } catch { return .unconfirmed }
      }.value
      guard let self, revision == digestRevision else { return }
      objectWillChange.send()
      digestCache[accounts] = result
    }
    return .loading
  }

  public func hasSecret(slot: ProviderSecretSlot, for binding: RoleProviderBinding) -> Bool {
    switch secretDestination(slot: slot, for: binding) {
    case .channel(let channel):
      return channelSecretCandidates(slot: slot, channel: channel, role: binding.role)
        .contains { secretStore.contains(account: $0) }
    case .storage(let storage):
      return secretStore.contains(
        account: Self.secretAccount(slot: slot, forStorage: storage)
      )
    case .legacy(let account):
      return secretStore.contains(account: account)
    }
  }

  /// 运行时按需读取密钥。调用方只应把返回值放进短生命周期的请求配置，
  /// 不得写入文件、UserDefaults 或日志。读路径不回写:命中旧账户也不复制。
  public func loadSecret(
    slot: ProviderSecretSlot,
    for binding: RoleProviderBinding
  ) throws -> String? {
    switch secretDestination(slot: slot, for: binding) {
    case .channel(let channel):
      return try firstAvailableSecret(
        channelSecretCandidates(slot: slot, channel: channel, role: binding.role)
      )
    case .storage(let storage):
      return try secretStore.load(account: Self.secretAccount(slot: slot, forStorage: storage))
    case .legacy(let account):
      return try secretStore.load(account: account)
    }
  }

  /// 已保存密钥的末四位，供设置页显示「✓ 已保存 ····末四位」；不保存/不可读时返回 nil。
  public func secretSuffix(slot: ProviderSecretSlot, for binding: RoleProviderBinding) -> String? {
    guard let value = try? loadSecret(slot: slot, for: binding), !value.isEmpty else {
      return nil
    }
    return String(value.suffix(4))
  }

  /// 便捷封装：绝大多数角色只有一个密钥槽位（LLM 的 API key、通用型 ASR 的 API key）。
  package func saveAPIKey(_ key: String, for binding: RoleProviderBinding) throws {
    try saveSecret(key, slot: .apiKey, for: binding)
  }

  public func hasAPIKey(for binding: RoleProviderBinding) -> Bool {
    hasSecret(slot: .apiKey, for: binding)
  }

  // MARK: - 渠道上下文的凭证与探针(设置页渠道管理专用)

  /// 渠道凭证直接落渠道账户:同地址的两个渠道各存各的钥匙,不经绑定坐标推导。
  /// 与绑定入口同样先 trim——凭证几乎总是粘贴来的,尾随空白会让签名头畸形。
  package func saveSecret(
    _ value: String,
    slot: ProviderSecretSlot,
    forChannel channel: ProviderChannel
  ) throws {
    allowPersist = true
    try requireCurrent(channel)
    try saveSecret(value, account: Self.secretAccount(slot: slot, for: channel))
  }

  private func destinationAccount(
    _ slot: ProviderSecretSlot, _ binding: RoleProviderBinding
  ) -> String {
    switch secretDestination(slot: slot, for: binding) {
    case .channel(let channel): Self.secretAccount(slot: slot, for: channel)
    case .storage(let storage): Self.secretAccount(slot: slot, forStorage: storage)
    case .legacy(let account): account
    }
  }

  /// 同步与异步写入共用：按展示时的原绑定核对渠道和存储代次，再算落点账户。
  private func boundDestination(_ slot: ProviderSecretSlot, _ binding: RoleProviderBinding) throws -> String {
    let destination = secretDestination(slot: slot, for: binding)
    if case .storage = destination {
      let current = configuration.storage
      try requireBound(binding, storage: true)
      guard current.selectedKind == binding.selectedStorageProviderKind,
        current.r2AccountID == binding.r2AccountID, current.r2Bucket == binding.r2Bucket,
        current.tosBucket == binding.tosBucket, current.tosRegion == binding.tosRegion,
        current.azureContainerURL == binding.azureContainerURL else { throw PostMeetingSettingsChanged() }
    } else {
      // 只写原绑定所指渠道。改过坐标的绑定不能借同坐标的其他渠道或旧派生账户落盘。
      try requireBound(binding, storage: false)
      guard case .channel(let channel) = destination, channel.id == binding.credentialOrigin.channelID
      else { throw PostMeetingSettingsChanged() }
    }
    return destinationAccount(slot, binding)
  }

  package func saveSecretDraft(
    _ value: String, slot: ProviderSecretSlot, for binding: RoleProviderBinding
  ) async throws {
    try await saveSecretDraft(value, account: boundDestination(slot, binding))
    if binding.role == .batchASR { scheduleStorageHealthCheck() }
  }

  /// 成功后返回本次发布的渠道。调用方改持它，旧对象此后按过期处理。
  @discardableResult
  package func saveSecretDraft(
    _ value: String, slot: ProviderSecretSlot, forChannel channel: ProviderChannel
  ) async throws -> ProviderChannel {
    try requireCurrent(channel)
    try await saveSecretDraft(value, account: Self.secretAccount(slot: slot, for: channel))
    return configuration.channel(id: channel.id) ?? channel
  }

  private func saveSecretDraft(_ value: String, account: String) async throws {
    allowPersist = true
    let changes: [String: String?] = [account: value.trimmingCharacters(in: .whitespacesAndNewlines)]
    try await writeCredentials(changes, candidates: [account], single: true) {
      try publishSecret(changes)
    }
  }

  private func saveSecret(_ value: String, account: String) throws {
    let changes: [String: String?] = [account: value.trimmingCharacters(in: .whitespacesAndNewlines)]
    try writeSynchronously(changes, candidates: [account], single: true) {
      try publishSecret(changes)
    }
  }

  private func publishSecret(_ changes: [String: String?]) throws {
    try confirmRemoval(changes)
    try clearIsolation(changes)
    for account in changes.keys {
      noteCredentialChange(account)
      invalidateDigests(savedAccount: account)
    }
    noteCredentialTargets(Set(changes.keys))
    secretRevision += 1
    refreshCloudTranscriptionReadiness()
  }

  private func invalidateDigests(savedAccount: String?) {
    // 旧读取可能已被拒、尚未回到主线程。用独立的摘要版本拦住这次回填。
    digestRevision += 1
    digestCache = digestCache.filter { accounts, summary in
      if let savedAccount, accounts.contains(savedAccount) { return false }
      return summary != .unconfirmed && summary != .loading
    }
  }

  /// 「这把 key 存了吗」:任一候选账户(渠道账户 → 迁移来源旧账户 → 坐标派生旧账户)命中即算。
  public func hasSecret(slot: ProviderSecretSlot, forChannel channel: ProviderChannel) -> Bool {
    channelSecretCandidates(
      slot: slot,
      channel: channel,
      role: channel.supportedRoles.first ?? .batchASR
    )
    .contains { secretStore.contains(account: $0) }
  }

  /// 已存渠道密钥的末四位;没存或读不到时返回 nil。读路径不回写。
  public func secretSuffix(slot: ProviderSecretSlot, forChannel channel: ProviderChannel) -> String?
  {
    guard
      let value = try? firstAvailableSecret(
        channelSecretCandidates(
          slot: slot,
          channel: channel,
          role: channel.supportedRoles.first ?? .batchASR
        )
      ),
      !value.isEmpty
    else {
      return nil
    }
    return String(value.suffix(4))
  }

  /// 渠道上下文的 LLM 客户端:连接测试与模型拉取不经过角色选择——
  /// 渠道可能还没被任何角色引用(新建中),也必须能测、能拉。
  /// 探针是「答不答话」级别的问候，请求 `.off`；自定义渠道仍按响应识别关闭写法。
  /// `apiKey` 是编辑器里还没保存的密钥草稿(保存前测试连接,ui-polish D-13):只进这次请求,
  /// 不写钥匙串、不进日志;空或 nil 时照旧读渠道账户。
  package func channelProbeClient(
    forChannel channel: ProviderChannel, model: String, apiKey draft: String,
    editing: ProbeVersion? = nil, creating: Bool = false,
    transport: any HTTPTransport = URLSessionHTTPTransport()
  ) async throws -> any LLMClient {
    try Task.checkCancellation()
    let version: ProbeVersion?
    if let editing {
      try validateProbe(editing)
      guard editing.stamp.channelID == channel.id else { throw PostMeetingSettingsChanged() }
      version = editing
    } else if configuration.channel(id: channel.id) == nil && creating && !retiredIDs.contains(channel.id)
      && unavailableAccounts.isDisjoint(with: candidateAccounts(for: channel))
      && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      // 写后未证实的新建 ID 已隔离：禁止探测，只能由原表单整组重存。
      version = nil
    } else {
      try requireCurrent(channel)
      guard let current = probeVersion(channel: channel) else { throw PostMeetingSettingsChanged() }
      version = current
    }
    let make = try prepareChannelProbe(
      channel, model: model, apiKey: draft, transport: checkedTransport(transport, version: version))
    return try await resolveSettingsProbe(version, make)
  }

  public func makeLLMClient(
    forChannel channel: ProviderChannel,
    model: String,
    apiKey draftAPIKey: String? = nil,
    transport: any HTTPTransport = URLSessionHTTPTransport()
  ) throws -> any LLMClient {
    try requireCurrent(channel)
    guard let version = probeVersion(channel: channel) else { throw PostMeetingSettingsChanged() }
    let make = try prepareChannelProbe(
      channel, model: model, apiKey: draftAPIKey,
      transport: checkedTransport(transport, version: version))
    return try synchronousClient(channel, model: model, version: version, build: make)
  }

  // 旧同步入口只在写入期间需要延迟解析。未获凭证前仅暴露非密配置，实际调用等待后台工厂。
  private func synchronousClient(
    _ channel: ProviderChannel, model: String, version: ProbeVersion,
    build: @escaping @Sendable () throws -> any LLMClient
  ) throws -> any LLMClient {
    guard publication.writing, let keychain = secretStore as? KeychainStore,
      let url = URL(string: channel.baseURL),
      !keychain.hasSnapshot(for: version.stamp.accounts.keys)
    else { return try build() }
    let pending = Task.detached(priority: .userInitiated, operation: build)
    return PendingClient(configuration: .init(providerID: channel.providerID, baseURL: url, apiKey: "",
      model: model, lane: version.slot?.lane)) { [self] in
        let result = await pending.result
        try Task.checkCancellation()
        try await validateProbe(version)
        return try result.get()
      }
  }

  private struct PendingClient: LLMClient {
    let configuration: LLMClientConfiguration
    let resolve: @Sendable () async throws -> any LLMClient

    func complete(_ request: LLMRequest) async throws -> LLMResponse {
      try await resolve().complete(request)
    }

    func complete(_ request: LLMRequest, options: LLMCallOptions) async throws -> LLMResponse {
      try await resolve().complete(request, options: options)
    }

    func availableModels() async -> [String]? {
      try? await resolve().availableModels()
    }
  }

  private func prepareChannelProbe(
    _ channel: ProviderChannel, model: String, apiKey draftAPIKey: String?,
    transport: any HTTPTransport
  ) throws -> @Sendable () throws -> any LLMClient {
    let name = channel.name
    if channel.providerID == ChatGPTPlanContract.providerID {
      // 渠道测试同样是一次真实推理(用户主动触发、计入用量),按该模型支持的最低档发。
      let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmedModel.isEmpty else {
        throw ProviderChannelError.missingChannelModel(channelName: name)
      }
      let client = try makeChatGPTClient(
        channel: channel,
        selection: RoleChannelSelection(
          role: .minutesLLM, channelID: channel.id, model: trimmedModel),
        slot: .minutes, transport: transport, reasoningOverride: .off,
        usesPostMeetingTimeouts: true, diagnosticPurpose: "connectionProbe",
        diagnosticOrigin: "channel")
      return { client }
    }
    let baseURLText = channel.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !baseURLText.isEmpty else {
      throw ProviderChannelError.missingChannelBaseURL(channelName: name)
    }
    guard let baseURL = URL(string: baseURLText) else {
      throw ProviderChannelError.invalidBaseURL(baseURLText)
    }
    guard LLMEndpointPolicy(providerID: channel.providerID).allows(baseURL) else {
      throw ProviderChannelError.insecureChannelBaseURL(
        channelName: name, providerID: channel.providerID)
    }
    let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedModel.isEmpty else {
      throw ProviderChannelError.missingChannelModel(channelName: name)
    }
    let trimmedDraftKey = draftAPIKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let secretCandidates = channelSecretCandidates(
      slot: .apiKey,
      channel: channel,
      role: channel.supportedRoles.first ?? .minutesLLM
    )
    if trimmedDraftKey.isEmpty {
      guard let current = configuration.channel(id: channel.id),
        current.secretTarget == channel.secretTarget, current.secretReference == channel.secretReference
      else { throw PostMeetingSettingsChanged() }
      _ = try captureCredentialRead(channelID: channel.id, accounts: secretCandidates)
    }
    let fallback = channel.providerID == "custom-openai-compatible"
      && configuration.channel(id: channel.id) == channel
      ? reasoningFallbackContext(channelID: channel.id, model: trimmedModel) : nil
    return { [secretStore] in
      let storedKey = trimmedDraftKey.isEmpty ? try Self.firstAvailableSecret(secretCandidates, load: secretStore.load(account:)) : nil
      guard let apiKey = trimmedDraftKey.isEmpty ? storedKey : trimmedDraftKey, !apiKey.isEmpty
      else {
        throw ProviderChannelError.missingChannelSecret(channelName: name, slot: .apiKey)
      }
      let clientConfiguration = LLMClientConfiguration(
        providerID: channel.providerID,
        baseURL: baseURL,
        apiKey: apiKey,
        model: trimmedModel,
        reasoningEffort: .off,
        diagnosticRole: channel.supportedRoles.first?.rawValue,
        diagnosticPurpose: "connectionProbe",
        diagnosticOrigin: "channel",
        recoveryChannelID: channel.id
      )
      // 渠道探针(连接测试/模型拉取)是设置页的即时反馈,自己卡 30 秒空闲上限;
      // 外层 ConnectionProbe 另有同额超时兜底,两个时钟取先响的。
      // 不设首帧超时:探针的总时长本来就被外层墙钟卡死,再加一层只会多一种失败说法。
      if channel.providerID == AnthropicMessagesContract.providerID {
        return AnthropicMessagesLLMClient(
          configuration: clientConfiguration, transport: transport, idleTimeout: 30)
      }
      var client = OpenAICompatibleLLMClient(
        configuration: clientConfiguration,
        transport: transport,
        idleTimeout: 30
      )
      client.reasoningFallback = fallback
      return client
    }
  }

  /// 旧 API(绑定坐标)写入的落点:存储槽位永远落独立存储配置;
  /// 角色凭证优先落坐标一致的渠道,找不到匹配渠道才回落旧派生账户——
  /// 保证 save/load 对任意绑定对称(验证里刻意用未保存的绑定)。
  private enum SecretDestination {
    case channel(ProviderChannel)
    case storage(StorageConfiguration)
    case legacy(account: String)
  }

  private func secretDestination(
    slot: ProviderSecretSlot,
    for binding: RoleProviderBinding
  ) -> SecretDestination {
    switch slot {
    case .tosAccessKey, .tosSecretKey, .azureSAS, .azureManagementSAS, .azureReadOnlySAS,
      .azureAccountKey, .r2AccessKey, .r2SecretKey:
      return .storage(configuration.storage)
    case .apiKey, .accessToken:
      break
    }
    if let selection = configuration.selection(for: binding.role),
      let channel = configuration.channel(id: selection.channelID),
      channel.providerID == binding.providerID,
      Self.normalizedEndpoint(channel.baseURL) == Self.normalizedEndpoint(binding.baseURL)
    {
      return .channel(channel)
    }
    if let channel = configuration.channels.first(where: {
      $0.providerID == binding.providerID
        && Self.normalizedEndpoint($0.baseURL) == Self.normalizedEndpoint(binding.baseURL)
        && $0.supportedRoles.contains(binding.role)
    }) {
      return .channel(channel)
    }
    return .legacy(account: Self.secretAccount(slot: slot, for: binding))
  }

  /// 渠道秘密的候选账户,按优先级:① 新渠道账户;② 迁移来源的旧账户基址;
  /// ③ 按渠道坐标算出的旧派生账户(旧版本 App 为同一供应商+地址保存的密钥)。
  /// 三个候选都只读;显式保存永远写 ①。
  private func channelSecretCandidates(
    slot: ProviderSecretSlot,
    channel: ProviderChannel,
    role: ProviderRole
  ) -> [String] {
    var accounts = [Self.secretAccount(slot: slot, for: channel)]
    if channel.readsOwnSecretsOnly { return accounts }
    if let legacyBase = channel.legacySecretAccountBase {
      accounts.append("\(legacyBase).\(slot.rawValue)")
    }
    accounts.append(
      Self.secretAccount(
        slot: slot,
        for: RoleProviderBinding(
          role: role,
          providerID: channel.providerID,
          baseURL: channel.baseURL,
          model: ""
        )
      )
    )
    var seen = Set<String>()
    return accounts.filter { seen.insert($0).inserted }
  }

  private func firstAvailableSecret(_ candidates: [String]) throws -> String? {
    try Self.firstAvailableSecret(candidates, load: secretStore.load(account:))
  }

  private nonisolated static func firstAvailableSecret(
    _ candidates: [String], load: (String) throws -> String?
  ) throws -> String? {
    for account in candidates {
      if let value = try load(account) {
        return value
      }
    }
    return nil
  }

  // MARK: - 运行时解析(角色 → 选择 → 渠道)

  /// 解析链的统一入口:渠道必须存在、声明支持该角色;错误带角色与渠道可见名称,
  /// 绝不静默回落默认渠道。
  private func resolveChannel(
    for role: ProviderRole
  ) throws -> (channel: ProviderChannel, selection: RoleChannelSelection) {
    try resolveChannel(in: ProviderSelectionSlot(role: role))
  }

  private func resolveChannel(
    in slot: ProviderSelectionSlot
  ) throws -> (channel: ProviderChannel, selection: RoleChannelSelection) {
    let role = slot.role
    guard let selection = currentSelection(slot) else {
      throw ProviderRuntimeConfigurationError.missingRoleSelection(role)
    }
    guard let channel = configuration.channel(id: selection.channelID) else {
      throw ProviderRuntimeConfigurationError.unknownChannel(
        role,
        channelID: selection.channelID
      )
    }
    guard channel.supportedRoles.contains(role) else {
      throw ProviderRuntimeConfigurationError.channelDoesNotSupportRole(
        role,
        channelName: channel.name
      )
    }
    return (channel, selection)
  }

  /// 本路当前选择在发起调用前就能确定的失效原因(渠道已删、渠道不再支持该角色、
  /// 未选模型),供设置页提示;不读凭证、不联网。没有问题返回 nil。
  public func selectionIssue(for lane: LLMLane) -> String? {
    guard let selection = configuration.selection(for: lane) else {
      return "\(lane.displayName)还没有选择渠道，请选择渠道。"
    }
    guard let channel = configuration.channel(id: selection.channelID) else {
      return "\(lane.displayName)原先选择的渠道已删除，本路调用会失败；请重新选择渠道。"
    }
    guard channel.supportedRoles.contains(lane.role) else {
      return "渠道「\(channel.name)」已不支持\(lane.role.displayName)，本路调用会失败；请更换渠道。"
    }
    guard !selection.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      return "\(lane.displayName)还没有填写模型。"
    }
    if channel.providerID == ChatGPTPlanContract.providerID {
      return chatGPTSelectionIssue(channel: channel, selection: selection)
    }
    return nil
  }

  /// ChatGPT 账户渠道在发出前就能确定的问题:账户状态、模型是否在目录、档位是否受支持。
  private func chatGPTSelectionIssue(channel: ProviderChannel, selection: RoleChannelSelection)
    -> String?
  {
    if let state = chatGPTPlan?.snapshots[channel.id]?.state {
      switch state {
      case .ready: break
      case .signedOut: return ChatGPTPlanUnavailable.notSignedIn.errorDescription
      case .signedInWithoutPlan: return ChatGPTPlanUnavailable.planUsageNotGranted.errorDescription
      case .reauthRequired: return ChatGPTPlanUnavailable.reauthorizationRequired.errorDescription
      case .cleanupPending: return "本机 ChatGPT 授权尚未清除，请在渠道管理里重试退出。"
      }
    }
    do {
      _ = try chatGPTReasoningLevel(channel: channel, selection: selection, override: nil)
      return nil
    } catch {
      return error.localizedDescription
    }
  }

  /// 本次请求要发的档位。模型须在账户目录内且档位已确认受支持;`override` 非 nil 时
  /// (连接测试、认名)取该模型支持的最低档——有 none 就是关。
  private func chatGPTReasoningLevel(
    channel: ProviderChannel, selection: RoleChannelSelection, override: ReasoningEffortLevel?
  ) throws -> ReasoningEffortLevel {
    let model = selection.model.trimmingCharacters(in: .whitespacesAndNewlines)
    guard channel.availableModels.contains(model) else {
      throw ChatGPTPlanUnavailable.modelNotInCatalog(model: model)
    }
    guard let levels = channel.modelReasoningLevels?[model], let lowest = levels.min() else {
      throw ChatGPTPlanUnavailable.reasoningCapabilityUnknown(model: model)
    }
    if override != nil { return lowest }
    let requested = selection.effectiveReasoningEffort
    guard levels.contains(requested) else {
      throw ChatGPTPlanUnavailable.reasoningLevelUnsupported(model: model, level: requested)
    }
    return requested
  }

  /// 这一路当前是否选的 ChatGPT 计划用量渠道(界面据此调整计费措辞)。
  public func usesChatGPTPlan(for lane: LLMLane) -> Bool {
    configuration.selection(for: lane)
      .flatMap { configuration.channel(id: $0.channelID) }?.providerID
      == ChatGPTPlanContract.providerID
  }

  /// 写回当前账户的模型目录(slug、显示名、模型级档位)。不经 updateChannel 的引用校验:
  /// 目录变化导致某路选择失效时,由 selectionIssue 提示,不替用户改选择。
  public func applyChatGPTCatalog(_ catalog: ChatGPTModelCatalog, channelID: String) throws {
    allowPersist = true
    guard let index = configuration.channels.firstIndex(where: { $0.id == channelID }),
      configuration.channels[index].providerID == ChatGPTPlanContract.providerID
    else { throw ProviderChannelError.notFound(channelID: channelID) }
    var channel = configuration.channels[index]
    channel.availableModels = catalog.entries.map(\.slug)
    channel.modelDisplayNames = Dictionary(
      uniqueKeysWithValues: catalog.entries.map { ($0.slug, $0.displayName) })
    channel.modelReasoningLevels = Dictionary(
      uniqueKeysWithValues: catalog.entries.compactMap { entry in
        entry.reasoningLevels.map { (entry.slug, $0) }
      })
    configuration.channels[index] = channel
    persist()
  }

  /// 旧入口:会中总结代表快路。
  public func makeLLMClient(
    for role: ProviderRole,
    transport: any HTTPTransport = URLSessionHTTPTransport()
  ) throws -> any LLMClient {
    try makeLLMClient(
      in: ProviderSelectionSlot(role: role),
      transport: transport,
      reasoningOverride: nil,
      diagnosticPurpose: role.rawValue,
      diagnosticOrigin: "production"
    )
  }

  /// 按用途构造生产客户端。配置快照带 lane,调用开始后改设置不重标本次调用。
  public func makeLLMClient(
    for lane: LLMLane,
    transport: any HTTPTransport = URLSessionHTTPTransport()
  ) throws -> any LLMClient {
    try makeLLMClient(
      in: ProviderSelectionSlot(lane: lane),
      transport: transport,
      reasoningOverride: nil,
      diagnosticPurpose: lane.role.rawValue,
      diagnosticOrigin: "production"
    )
  }

  /// 「测试连接」探针用(08-13 D3):与正式链路同一渠道/模型/密钥解析——测的就是
  /// 该角色此刻真正生效的配置。API Key 渠道请求「关闭」，ChatGPT 使用该模型最低支持档。
  /// 探针测连通性不测质量,
  /// 高档思考在外层 30 秒硬超时下只会制造假超时;与渠道上下文探针
  /// (`makeLLMClient(forChannel:model:)` 固定 `.off`)同一口径。
  private func resolveSettingsProbe<T: Sendable>(
    _ version: ProbeVersion?,
    _ resolve: @escaping @Sendable () throws -> T
  ) async throws -> T {
    try Task.checkCancellation()
    let result = await Task.detached(priority: .userInitiated, operation: resolve).result
    try Task.checkCancellation()
    if let version {
      do { try validateProbe(version) } catch { throw CancellationError() }
    }
    return try result.get()
  }

  package func roleProbeClient(
    for slot: ProviderSelectionSlot, transport: any HTTPTransport = URLSessionHTTPTransport()
  ) async throws -> any LLMClient {
    let version = try roleVersion(slot, probe: true)
    let make = try prepareLLMClient(
      in: slot, transport: checkedTransport(transport, version: version), reasoningOverride: .off,
      diagnosticPurpose: "connectionProbe", diagnosticOrigin: "connectionProbe")
    return try await resolveSettingsProbe(version, make.build)
  }

  public func makeConnectionTestLLMClient(
    for role: ProviderRole,
    transport: any HTTPTransport = URLSessionHTTPTransport()
  ) throws -> any LLMClient {
    try makeLLMClient(
      in: ProviderSelectionSlot(role: role),
      transport: transport,
      reasoningOverride: .off,
      diagnosticPurpose: "connectionProbe",
      diagnosticOrigin: "connectionProbe"
    )
  }

  public func makeConnectionTestLLMClient(
    for lane: LLMLane,
    transport: any HTTPTransport = URLSessionHTTPTransport()
  ) throws -> any LLMClient {
    try makeLLMClient(
      in: ProviderSelectionSlot(lane: lane),
      transport: transport,
      reasoningOverride: .off,
      diagnosticPurpose: "connectionProbe",
      diagnosticOrigin: "connectionProbe"
    )
  }

  /// 认名前置提取(08-20 naming-first)专用客户端:复用**会中快总结**的渠道/模型/密钥
  /// (flash 档,不动纪要大模型),但超时口径按会后语义放宽——提取输入是整场转写,
  /// prefill 远长于会中总结,45 秒首帧会制造假超时;会后无节奏可赶,宁可等。
  /// API Key 渠道请求「关」；ChatGPT 使用模型最低支持档，与连接探针同口径。
  public func makeSpeakerNamingLLMClient(
    transport: any HTTPTransport = URLSessionHTTPTransport()
  ) throws -> any LLMClient {
    try makeLLMClient(
      in: .fastSummary,
      transport: transport,
      reasoningOverride: .off,
      usesPostMeetingTimeouts: true,
      diagnosticPurpose: CloudUsageRecord.speakerNamingPurpose,
      diagnosticOrigin: "postMeeting"
    )
  }

  private func makeLLMClient(
    in slot: ProviderSelectionSlot,
    transport: any HTTPTransport,
    reasoningOverride: ReasoningEffortLevel?,
    usesPostMeetingTimeouts: Bool = false,
    diagnosticPurpose: String,
    diagnosticOrigin: String
  ) throws -> any LLMClient {
    let version = try roleVersion(slot, probe: diagnosticPurpose == "connectionProbe")
    let make = try prepareLLMClient(
      in: slot, transport: checkedTransport(transport, version: version), reasoningOverride: reasoningOverride,
      usesPostMeetingTimeouts: usesPostMeetingTimeouts, diagnosticPurpose: diagnosticPurpose,
      diagnosticOrigin: diagnosticOrigin).build
    let (channel, selection) = try resolveChannel(in: slot)
    return try synchronousClient(channel, model: selection.model, version: version, build: make)
  }

  /// 主线程冻结渠道和回写上下文。返回的工厂不再访问设置实例。
  private func prepareLLMClient(
    in slot: ProviderSelectionSlot,
    transport: any HTTPTransport,
    reasoningOverride: ReasoningEffortLevel?,
    usesPostMeetingTimeouts: Bool = false,
    diagnosticPurpose: String,
    diagnosticOrigin: String
  ) throws -> (channel: ProviderChannel, accounts: [String], build: @Sendable () throws -> any LLMClient) {
    let role = slot.role
    guard role.isLLMRole else {
      throw ProviderRuntimeConfigurationError.unsupportedRole
    }
    let (channel, selection) = try resolveChannel(in: slot)
    if channel.providerID == ChatGPTPlanContract.providerID {
      let client = try makeChatGPTClient(
        channel: channel, selection: selection, slot: slot, transport: transport,
        reasoningOverride: reasoningOverride, usesPostMeetingTimeouts: usesPostMeetingTimeouts,
        diagnosticPurpose: diagnosticPurpose, diagnosticOrigin: diagnosticOrigin)
      return (channel, [], { client })
    }
    let baseURLText = channel.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !baseURLText.isEmpty else {
      throw ProviderRuntimeConfigurationError.missingBaseURL(role)
    }
    guard let baseURL = URL(string: baseURLText) else {
      throw ProviderRuntimeConfigurationError.invalidBaseURL(role)
    }
    guard LLMEndpointPolicy(providerID: channel.providerID).allows(baseURL) else {
      throw ProviderRuntimeConfigurationError.insecureBaseURL(role, providerID: channel.providerID)
    }
    let model = selection.model.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !model.isEmpty else {
      throw ProviderRuntimeConfigurationError.missingModel(role)
    }
    let secretCandidates = channelSecretCandidates(slot: .apiKey, channel: channel, role: role)
    // 声明能力协商在配置层做完；自定义渠道的响应识别与同次调用兜底由客户端处理。
    // 探针 override 跳过协商直接取「关闭」:每家能力集必含 .off
    // (BatchPipelineVerification 有正断言),不存在发不出去的组合。
    let requestedLevel = reasoningOverride ?? selection.effectiveReasoningEffort
    let resolution =
      reasoningOverride.map {
        ReasoningEffortPolicy.Resolution(level: $0, downgradeNotice: nil)
      } ?? reasoningResolution(in: slot)
    if let notice = resolution.downgradeNotice {
      logger.notice("\(notice, privacy: .public)")
    }
    let levels = channel.providerID == AnthropicMessagesContract.providerID
      ? Set(supportedReasoningLevels(in: slot)) : []
    let fallback = channel.providerID == "custom-openai-compatible"
      ? reasoningFallbackContext(channelID: channel.id, model: model) : nil
    return (channel, secretCandidates, { [secretStore] in
      guard
        let apiKey = try Self.firstAvailableSecret(secretCandidates, load: secretStore.load(account:)),
        !apiKey.isEmpty
      else {
        throw ProviderRuntimeConfigurationError.missingSecret(
          role,
          .apiKey,
          key: secretCandidates.joined(separator: " 或 ")
        )
      }
      let clientConfiguration = LLMClientConfiguration(
        providerID: channel.providerID,
        baseURL: baseURL,
        apiKey: apiKey,
        model: model,
        reasoningEffort: resolution.level,
        requestedReasoningEffort: requestedLevel,
        diagnosticRole: role.rawValue,
        diagnosticPurpose: diagnosticPurpose,
        diagnosticOrigin: diagnosticOrigin,
        recoveryChannelID: channel.id,
        lane: slot.lane
      )
      // 会后纪要走 SSE 流式,但 URLRequest.timeoutInterval 是**空闲**超时:推理档开着时,
      // 模型可能思考数分钟才吐第一个 token,长会议尤甚。2026-08-07 实测:91 分钟会议的
      // 英文版纪要在 300 秒上超时,而中文版已成功——转写与中文纪要都在盘上,整场却被标失败。
      // `usesPostMeetingTimeouts`(08-20 naming-first):认名提取借 liveSummary 渠道
      // 但按会后口径取超时——它的输入是整场转写,会中档超时对它就是假超时制造机。
      let idleTimeout =
        role == .liveSummaryLLM && !usesPostMeetingTimeouts
        ? OpenAICompatibleLLMClient.liveSummaryIdleTimeout : 600
      // 首帧超时只给会中总结(快、慢两路):它要跟上会议节奏,等不到首帧就该早点认输交给下一轮。
      // 会后纪要**必须保持 nil**——同上那次事故里首 token 就来在 300 秒之后,
      // 给它设首帧超时等于当场复刻。
      let firstFrameTimeout: TimeInterval? =
        role == .liveSummaryLLM && !usesPostMeetingTimeouts
        ? OpenAICompatibleLLMClient.liveSummaryFirstFrameTimeout : nil
      if channel.providerID == AnthropicMessagesContract.providerID {
        return AnthropicMessagesLLMClient(
          configuration: clientConfiguration, transport: transport, idleTimeout: idleTimeout,
          firstFrameTimeout: firstFrameTimeout,
          supportedReasoningLevels: levels)
      }
      var client = OpenAICompatibleLLMClient(
        configuration: clientConfiguration,
        transport: transport,
        idleTimeout: idleTimeout,
        firstFrameTimeout: firstFrameTimeout
      )
      client.reasoningFallback = fallback
      return client
    })
  }

  /// ChatGPT 计划用量客户端:身份在构造时冻结。账户状态问题(未登录、授权失效等)推迟到
  /// 发出前由令牌来源报出,不让纪要渠道的登录状态拖垮整条会后管线(精转照常)。
  private func makeChatGPTClient(
    channel: ProviderChannel, selection: RoleChannelSelection, slot: ProviderSelectionSlot,
    transport: any HTTPTransport, reasoningOverride: ReasoningEffortLevel?,
    usesPostMeetingTimeouts: Bool, diagnosticPurpose: String, diagnosticOrigin: String
  ) throws -> any LLMClient {
    let role = slot.role
    let model = selection.model.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !model.isEmpty else { throw ProviderRuntimeConfigurationError.missingModel(role) }
    let onUsageLimit = chatGPTPlan?.usageLimitReporter(account: channel.id)
    let identity: Result<ChatGPTCallIdentity, Error> =
      chatGPTPlan.map { service in Result { try service.callIdentity(account: channel.id) } }
      ?? .failure(ChatGPTPlanUnavailable.notSignedIn)
    let level: ReasoningEffortLevel
    let tokenSource: @Sendable () async throws -> String
    switch identity {
    case .success(let identity):
      level = try chatGPTReasoningLevel(
        channel: channel, selection: selection, override: reasoningOverride)
      tokenSource = chatGPTPlan!.tokenSource(identity: identity)
    case .failure(let error):
      // 账户不可用是根因:不再拿(此时也取不到的)目录去校验模型,免得报成「模型不在目录」。
      level = reasoningOverride ?? selection.effectiveReasoningEffort
      tokenSource = { throw error }
    }
    let live = role == .liveSummaryLLM && !usesPostMeetingTimeouts
    return ChatGPTResponsesLLMClient(
      configuration: LLMClientConfiguration(
        providerID: ChatGPTPlanContract.providerID,
        baseURL: ChatGPTPlanContract.apiBaseURL,
        apiKey: "",
        model: model,
        reasoningEffort: level,
        requestedReasoningEffort: reasoningOverride == nil
          ? selection.effectiveReasoningEffort : level,
        diagnosticRole: role.rawValue,
        diagnosticPurpose: diagnosticPurpose,
        diagnosticOrigin: diagnosticOrigin,
        recoveryChannelID: channel.id,
        lane: slot.lane,
        billingSource: ChatGPTPlanContract.billingSource
      ),
      tokenSource: tokenSource,
      onUsageLimit: onUsageLimit,
      transport: transport,
      idleTimeout: live ? OpenAICompatibleLLMClient.liveSummaryIdleTimeout : 600,
      firstFrameTimeout: live ? OpenAICompatibleLLMClient.liveSummaryFirstFrameTimeout : nil,
      // 会后调用(纪要、认名)请求推理摘要保活;会中快慢路要跟上会议节奏,不改。
      requestsReasoningSummary: !live,
      supportedReasoningLevels: channel.modelReasoningLevels?[model]
    )
  }

  public func postMeetingNamingClient(transport: any HTTPTransport) async -> (any LLMClient)? {
    try? await postMeetingClient(.fastSummary, transport: transport)
  }

  private func postMeetingClient(
    _ slot: ProviderSelectionSlot, transport: any HTTPTransport
  ) async throws -> any LLMClient {
    let version = postMeetingVersion(slot.role)
    let naming = slot == .fastSummary
    let original = try roleVersion(slot, probe: true)
    let build = try prepareLLMClient(
      in: slot, transport: checkedTransport(transport, version: original), reasoningOverride: naming ? .off : nil,
      usesPostMeetingTimeouts: naming,
      diagnosticPurpose: naming ? CloudUsageRecord.speakerNamingPurpose : slot.role.rawValue,
      diagnosticOrigin: naming ? "postMeeting" : "production").build
    let client = await Task.detached(priority: .userInitiated, operation: build).result
    try Task.checkCancellation()
    guard version == postMeetingVersion(slot.role) else { throw PostMeetingSettingsChanged() }
    try validateProbe(original)
    return try client.get()
  }

  /// 已有权威转写的纯文本纪要入口；不要求配置 ASR、上传存储或认名渠道。
  public func makeMinutesOnlyPipeline(
    transport: any HTTPTransport = URLSessionHTTPTransport(),
    meetingStore: MeetingStore = MeetingStore(),
    configuration: PostMeetingPipelineConfiguration = PostMeetingPipelineConfiguration(),
    dictionaryStore: DictionaryStore = DictionaryStore()
  ) async throws -> PostMeetingPipeline {
    PostMeetingPipeline(
      minutesClient: try await postMeetingClient(.minutes, transport: transport),
      meetingStore: meetingStore,
      configuration: configuration,
      dictionaryStore: dictionaryStore
    )
  }

  public func makeDefaultPostMeetingPipeline(
    transport: any HTTPTransport = URLSessionHTTPTransport(),
    meetingStore: MeetingStore = MeetingStore(),
    configuration: PostMeetingPipelineConfiguration = PostMeetingPipelineConfiguration(),
    dictionaryStore: DictionaryStore = DictionaryStore()
  ) async throws -> PostMeetingPipeline {
    let minutesVersion = postMeetingVersion(.minutesLLM)
    return try await makeCloudTranscriptionPipeline(
      transport: transport,
      meetingStore: meetingStore,
      configuration: configuration,
      dictionaryStore: dictionaryStore
    ).resolvingMinutesWith { [self] in
      guard minutesVersion == postMeetingVersion(.minutesLLM) else { throw PostMeetingSettingsChanged() }
      return try await postMeetingClient(.minutes, transport: transport)
    }
  }

  /// 普通散会和手动重转只用转写管线。认名继续用可选的会中快路。
  public func makeCloudTranscriptionPipeline(
    transport: any HTTPTransport = URLSessionHTTPTransport(),
    meetingStore: MeetingStore = MeetingStore(),
    configuration: PostMeetingPipelineConfiguration = PostMeetingPipelineConfiguration(),
    dictionaryStore: DictionaryStore = DictionaryStore()
  ) async throws -> PostMeetingPipeline {
    let version = postMeetingVersion(.batchASR)
    let namingVersion = postMeetingVersion(.liveSummaryLLM)
    let prepared = Result { try makeVolcengineBatchRequirements() }
    let accounts = (try? prepared.map { $0.apiKeyAccounts + $0.accessTokenAccounts }.get()) ?? []
    guard storageTargetRevision == publication.storageTarget else { throw PostMeetingSettingsChanged() }
    let stamp = try captureCredentialRead(channelID: self.configuration.selection(for: .batchASR)?.channelID, accounts: storageAccounts + accounts)
    // 同一云端任务的上传、提交、续查和清理共用首次准入，不中断已发出的任务。
    var admitted = false
    let cloudTransport = transport.checkingAdmission { [self] in
      guard !admitted else { return }
      try Task.checkCancellation()
      guard version == postMeetingVersion(.batchASR) else { throw PostMeetingSettingsChanged() }
      try validateCredentialRead(stamp)
      admitted = true
    }
    let providers = await Task.detached(priority: .userInitiated) { [secretStore, storage = self.configuration.storage] in
      let provider = try Self.makeConfiguredStorageProvider(
        storage: storage, secretStore: secretStore, transport: cloudTransport)
      let requirements = try prepared.get()
      let authentication = try requirements.authentication {
        try Self.firstAvailableSecret($0, load: secretStore.load(account:))
      }
      let transcriber = VolcengineBatchTranscriptionProvider(
        configuration: .init(authentication: authentication, resourceID: requirements.resourceID),
        transport: cloudTransport, dictionaryStore: dictionaryStore)
      return (provider, transcriber)
    }.result
    try Task.checkCancellation()
    guard version == postMeetingVersion(.batchASR) else { throw PostMeetingSettingsChanged() }
    let (storage, batch) = try providers.get()
    let naming = namingVersion == postMeetingVersion(.liveSummaryLLM)
      ? await postMeetingNamingClient(transport: transport) : nil
    try Task.checkCancellation()
    guard version == postMeetingVersion(.batchASR) else { throw PostMeetingSettingsChanged() }
    return PostMeetingPipeline(
      storage: storage, batchTranscriber: batch, namingClient: naming,
      meetingStore: meetingStore, configuration: configuration, dictionaryStore: dictionaryStore)
  }

  public func makeConfiguredBatchTranscriptionProvider(
    transport: any HTTPTransport = URLSessionHTTPTransport(),
    dictionaryStore: DictionaryStore = DictionaryStore()
  ) throws -> any BatchTranscriptionProvider {
    let version = try roleVersion(.batchASR, probe: false)
    return try makeVolcengineBatchTranscriptionProvider(
      transport: checkedTransport(transport, version: version), dictionaryStore: dictionaryStore)
  }

  /// 会后精转角色的「测试连接」(2026-12-08):与正式精转同一渠道、资源与鉴权解析,
  /// 只发一次查询(`VolcengineBatchTranscriptionProvider.verifyCredentials`),不建任务、不计费。
  /// 走 `healthCheckTransport`,与对象存储自检同一注入口。配置不全时抛配置错误。
  public func testBatchASRConnection() async throws {
    let requirements = try makeVolcengineBatchRequirements()
    let version = try roleVersion(.batchASR, probe: true)
    let authentication = try await resolveSettingsProbe(version) { [secretStore] in
      try requirements.authentication {
        try Self.firstAvailableSecret($0, load: secretStore.load(account:))
      }
    }
    try await VolcengineBatchTranscriptionProvider(
      configuration: .init(authentication: authentication, resourceID: requirements.resourceID),
      transport: checkedTransport(healthCheckTransport, version: version), dictionaryStore: DictionaryStore()
    ).verifyCredentials()
  }

  private func makeVolcengineBatchTranscriptionProvider(
    transport: any HTTPTransport,
    dictionaryStore: DictionaryStore
  ) throws -> VolcengineBatchTranscriptionProvider {
    let requirements = try makeVolcengineBatchRequirements()
    return VolcengineBatchTranscriptionProvider(
      configuration: VolcengineBatchTranscriptionConfiguration(
        authentication: try requirements.authentication(firstSecret: firstAvailableSecret),
        resourceID: requirements.resourceID
      ),
      transport: transport,
      dictionaryStore: dictionaryStore
    )
  }

  private func makeVolcengineBatchRequirements() throws -> VolcengineBatchRequirements {
    let (channel, selection) = try resolveChannel(for: .batchASR)
    guard channel.providerID == "volcengine-doubao-asr" else {
      throw ProviderRuntimeConfigurationError.unsupportedBatchProvider(channel.providerID)
    }
    return VolcengineBatchRequirements(
      appID: channel.appID.trimmingCharacters(in: .whitespacesAndNewlines),
      resourceID: selection.selectedASRResourceID,
      apiKeyAccounts: channelSecretCandidates(slot: .apiKey, channel: channel, role: .batchASR),
      accessTokenAccounts: channelSecretCandidates(slot: .accessToken, channel: channel, role: .batchASR)
    )
  }

  /// 捕获本次操作的存储和版本。读锁、旧账户回退和凭证解析都在协调者的后台任务中。
  public func remoteCleanupStorageRequest(
    transport: any HTTPTransport = URLSessionHTTPTransport()
  ) -> RemoteCleanupStorageRequest {
    let storage = configuration.storage
    let stamp = try? captureCredentialRead(channelID: nil, accounts: storageAccounts)
    return RemoteCleanupStorageRequest(
      resolve: { [secretStore] in
        let requirements = try CloudStorageRequirements(storage)
        let load = (secretStore as? KeychainStore)?.cleanupReader() ?? secretStore.load(account:)
        return try requirements.resolve(load: load).makeProvider(transport: transport)
      },
      isCurrent: { [weak self, storageTargetRevision] in
        guard let self, let stamp, self.storageTargetRevision == storageTargetRevision,
          self.publication.storageTarget == storageTargetRevision else { return false }
        return (try? self.validateCredentialRead(stamp)) != nil
      })
  }

  /// 对象存储独立解析:只读 `StorageConfiguration`,与 ASR 渠道解耦——
  /// 切换/重建 AI 渠道不影响存储账户;Azure/TOS/R2 永不进入渠道列表。
  /// 无生产调用方，仅供验证和真云端工具。凭证在后台解析，主线程不等服务锁，结果和错误不变。
  package func makeConfiguredStorageProvider(
    transport: any HTTPTransport = URLSessionHTTPTransport()
  ) async throws -> any StorageProvider {
    let storage = configuration.storage
    let checked = try storageTransport(transport)
    return try await Task.detached(priority: .userInitiated) { [secretStore] in
      try Self.makeConfiguredStorageProvider(storage: storage, secretStore: secretStore, transport: checked)
    }.value
  }

  private nonisolated static func makeConfiguredStorageProvider(
    storage: StorageConfiguration,
    secretStore: any ProviderSecretStore,
    transport: any HTTPTransport
  ) throws -> any StorageProvider {
    try CloudStorageRequirements(storage)
      .resolve(load: secretStore.load(account:))
      .makeProvider(transport: transport)
  }

  /// 一次对象存储检查自己的结果。
  package enum StorageHealthResult: Equatable, Sendable {
    case passed(String)
    case failed(String)
  }

  /// 启动、设置保存和“测试连接”共用同一条轻量 HEAD 探测。
  /// 自动探测在配置未填完整时保持安静；用户主动测试时则返回可读的缺项提示。
  /// 返回的是这一次自己的结果：被后来的检查顶掉时不再写共享状态，但照样返回。中途取消返回 nil。
  @discardableResult
  package func refreshStorageHealth(showConfigurationErrors: Bool = false) async -> StorageHealthResult? {
    // 手动测试顶替排着的自动检查，否则它随后插进来多查一次。
    if showConfigurationErrors { storageHealthTask?.cancel() }
    return await refreshStorageHealth(
      showConfigurationErrors: showConfigurationErrors, announcesSuccess: true)
  }

  @discardableResult
  private func refreshStorageHealth(
    showConfigurationErrors: Bool, announcesSuccess: Bool
  ) async -> StorageHealthResult? {
    storageHealthGeneration &+= 1
    let expectedGeneration = storageHealthGeneration
    // 共享状态只由最新的一次写。
    var isLatest: Bool { expectedGeneration == storageHealthGeneration }
    let storageConfiguration = configuration.storage
    let secretStore = secretStore
    let storage: any StorageProvider
    do {
      let transport = try storageTransport(healthCheckTransport)
      storage = try await Task.detached(priority: .utility) {
        try Self.makeConfiguredStorageProvider(
          storage: storageConfiguration,
          secretStore: secretStore,
          transport: transport
        )
      }.value
      // 没人等结果的自动检查，被顶掉就不必再发请求。
      guard !Task.isCancelled, isLatest || showConfigurationErrors else { return nil }
    } catch {
      guard !Task.isCancelled else { return nil }
      let message = showConfigurationErrors ? error.localizedDescription : nil
      if isLatest {
        storageHealthMessage = message
        storageHealthFailureMessage = message
      }
      return message.map(StorageHealthResult.failed)
    }

    // 换装后，启动的非交互探测可能先于存储工厂里弹出的授权框。
    // 普通读取成功后重查共享状态，不等网络，也不把存储凭证可读当成精转已就绪。
    if cloudTranscriptionReadiness == .credentialsUnconfirmed {
      refreshCloudTranscriptionReadiness()
    }
    if isLatest { storageHealthMessage = "正在检查对象存储连接…" }
    do {
      let result = try await storage.healthCheck()
      guard !Task.isCancelled else { return nil }
      if isLatest {
        storageHealthMessage = result.message
        storageHealthFailureMessage = nil
        if announcesSuccess {
          storageConnectionVerified.send()
        }
      }
      return .passed(result.message)
    } catch is CancellationError {
      return nil
    } catch {
      guard !Task.isCancelled else { return nil }
      if isLatest {
        storageHealthMessage = error.localizedDescription
        storageHealthFailureMessage = error.localizedDescription
      }
      return .failed(error.localizedDescription)
    }
  }

  /// App 启动时网络栈或代理可能尚未就绪；首次失败后短暂重试两次，任一次成功即静默。
  /// 设置页的手动“测试连接”仍直接调用 `refreshStorageHealth`，保持单次请求。
  public func refreshStorageHealthForStartup(
    retryDelays: [TimeInterval] = [2, 5],
    sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { seconds in
      try await Task.sleep(for: .seconds(seconds))
    }
  ) async {
    await refreshStorageHealth(showConfigurationErrors: false, announcesSuccess: false)
    for delay in retryDelays {
      let generation = storageHealthGeneration
      guard storageHealthFailureMessage != nil, !Task.isCancelled else { return }
      do {
        try await sleep(max(0, delay))
      } catch {
        return
      }
      guard generation == storageHealthGeneration else { return }
      await refreshStorageHealth(showConfigurationErrors: false, announcesSuccess: false)
    }
  }

  public func makePostMeetingPipeline(
    storage: any StorageProvider,
    batchTranscriber: any BatchTranscriptionProvider,
    transport: any HTTPTransport = URLSessionHTTPTransport(),
    meetingStore: MeetingStore = MeetingStore(),
    configuration: PostMeetingPipelineConfiguration = PostMeetingPipelineConfiguration(),
    dictionaryStore: DictionaryStore = DictionaryStore()
  ) throws -> PostMeetingPipeline {
    PostMeetingPipeline(
      storage: storage,
      batchTranscriber: batchTranscriber,
      minutesClient: try makeLLMClient(
        for: LLMLane.minutes,
        transport: transport
      ),
      // 认名提取是可选增益:会中快总结未配置/配置坏了 → nil,提取整步静默跳过,
      // 绝不让它拖垮精转+纪要主链路的管线构造。
      namingClient: try? makeSpeakerNamingLLMClient(transport: transport),
      meetingStore: meetingStore,
      configuration: configuration,
      dictionaryStore: dictionaryStore
    )
  }

  // MARK: - 钥匙串账户派生

  public static func secretAccount(
    slot: ProviderSecretSlot,
    for binding: RoleProviderBinding
  ) -> String {
    let endpointSource =
      switch slot {
      case .azureSAS, .azureManagementSAS, .azureReadOnlySAS, .azureAccountKey:
        binding.azureContainerURL ?? ""
      case .r2AccessKey, .r2SecretKey:
        // 用 accountID 做钥匙串分区,避免不同 R2 账户的密钥互相覆盖。
        binding.r2AccountID ?? ""
      default:
        binding.baseURL
      }
    return
      "\(binding.role.rawValue).\(binding.providerID).\(endpointScope(for: endpointSource)).\(slot.rawValue)"
  }

  /// 渠道秘密账户:以创建时冻结的凭证引用为基址,渠道 ID 稳定不可复用,
  /// 账户天然继承这两条性质。
  public static func secretAccount(
    slot: ProviderSecretSlot,
    for channel: ProviderChannel
  ) -> String {
    "\(channel.secretReference).\(slot.rawValue)"
  }

  /// 独立存储的秘密账户:基址在创建/迁移时冻结;endpoint 规则与旧方案逐槽位一致
  /// (Azure 槽位按容器 URL、R2 槽位按 accountID、TOS 槽位按冻结的来源),
  /// 迁移/全新安装的账户字符串与旧版逐字节相同,旧 Keychain 条目继续可读。
  public nonisolated static func secretAccount(
    slot: ProviderSecretSlot,
    forStorage storage: StorageConfiguration
  ) -> String {
    let endpointSource =
      switch slot {
      case .azureSAS, .azureManagementSAS, .azureReadOnlySAS, .azureAccountKey:
        storage.azureContainerURL ?? ""
      case .r2AccessKey, .r2SecretKey:
        storage.r2AccountID ?? ""
      default:
        storage.tosSecretEndpointSource
      }
    return
      "\(storage.secretAccountBase).\(endpointScope(for: endpointSource)).\(slot.rawValue)"
  }

  /// 旧方案的账户基址(`角色.供应商.endpoint 指纹`),迁移时冻结进渠道/存储配置。
  static func legacySecretAccountBase(
    role: ProviderRole,
    providerID: String,
    baseURL: String
  ) -> String {
    "\(role.rawValue).\(providerID).\(endpointScope(for: baseURL))"
  }

  nonisolated static func normalizedEndpoint(_ source: String) -> String {
    source
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
      .lowercased()
  }

  nonisolated static func endpointScope(for source: String) -> String {
    let endpoint = normalizedEndpoint(source)
    guard !endpoint.isEmpty else {
      return "vendor"
    }
    return
      SHA256.hash(data: Data(endpoint.utf8))
      .prefix(8)
      .map { String(format: "%02x", $0) }
      .joined()
  }

  /// 启动时清洗**盘上**已保存的 Azure 容器地址（票 09，owner 2026-12-05 定「要，启动时自动清洗」）。
  ///
  /// 只改 `azureContainerURL` 这一个字段，别的一律原样保留；值相等时返回的配置与传入的相等，
  /// 调用方据此决定不写盘。两种配置格式都覆盖：当前格式改 `storage.azureContainerURL`，
  /// 旧格式改 `legacyBindings[].azureContainerURL`（仍旧格式往返，不趁机升级成新格式）。
  ///
  /// 这条路径不经过 `update(_:)`，因此不会触发「有待清理录音时不让改存储目标」的拦截或确认条。
  /// 清理账本判断「是不是同一个存储目标」只看账本条目的 `objectURL` 与当前存储算出的地址
  /// （`RemoteObjectCleanupService.sameStorageHost`：scheme、host、port），这里改的是容器地址
  /// 本身的写法（去掉查询串、片段和用户信息），主机与桶都不变，账本与清理范围因此不变。
  static func sanitizingStoredAzureContainerURLs(
    in configuration: ProviderConfiguration
  ) -> ProviderConfiguration {
    if configuration.legacyBindings != nil {
      var bindings = configuration.bindings
      var changed = false
      for index in bindings.indices {
        guard let raw = bindings[index].azureContainerURL else { continue }
        let sanitized = sanitizedAzureContainerURL(raw)
        guard sanitized != raw else { continue }
        bindings[index].azureContainerURL = sanitized.isEmpty ? nil : sanitized
        changed = true
      }
      guard changed else { return configuration }
      return ProviderConfiguration(bindings: bindings)
    }
    var updated = configuration
    guard let raw = updated.storage.azureContainerURL else { return configuration }
    let sanitized = sanitizedAzureContainerURL(raw)
    guard sanitized != raw else { return configuration }
    updated.storage.azureContainerURL = sanitized.isEmpty ? nil : sanitized
    return updated
  }

  /// 凭证写入期间正处在配置赋值的自动通知回调里。此时写偏好会用发布前的旧配置覆盖。
  private var insidePublishCallback: Bool { publication.writing && configurationSetDepth > 0 }

  private func persist() {
    // 凭证写入期间只由发布本身落盘配置；通知回调里的重入写不落盘。
    guard ownsConfiguration, !insidePublishCallback else { return }
    guard allowPersist else {
      logger.notice("供应商配置损坏且尚未显式保存:跳过写入,保留原始数据")
      return
    }
    guard let data = try? JSONEncoder().encode(configuration) else {
      return
    }
    defaults.set(data, forKey: defaultsKey)
    refreshCloudTranscriptionReadiness()
  }

  private func scheduleStorageHealthCheck() {
    storageHealthTask?.cancel()
    storageHealthTask = Task { @MainActor [weak self] in
      do {
        try await Task.sleep(nanoseconds: 800_000_000)
      } catch {
        return
      }
      guard !Task.isCancelled else { return }
      await self?.refreshStorageHealth()
    }
  }

  /// 保存 Azure 容器地址前的处理：去首尾空白、查询串（SAS 令牌）、片段和用户信息。
  /// 设置页比较容器地址草稿与已保存值时用同一套规则，否则粘贴 SAS 地址后两者永远不等。
  ///
  /// 旧实现的保存值会留下凭证的几种情况（票 09，PR #288 评审在 main 上实测前两类）：
  /// - (a) `?`/`#` 前紧跟空白、且那一段 `URLComponents` 解析不了时（评审实测
  ///   `https://user:pw@<容器>.blob.core.windows.net ?sig=STUB`），旧实现切完就不再 trim，
  ///   保存值留着 `用户:密码@` 和结尾空白，且不幂等；
  /// - (b) 全角 `？`/`＃` 不是查询串/片段起点，后面的 SAS 串转义后进了配置；
  /// - (c) 旧保存值的 authority 里还留着 `@`（用户信息）。这一类比票面初稿写的宽：不只是
  ///   「`scheme://` 后紧跟空白再跟 `@`」，凡 `URLComponents` 解析不了、authority 里还带
  ///   用户信息的地址都算（端口不是数字、主机里有空格、`[::1 ]` 等，见票 09 的样本）。
  ///   这类地址 App 本来就拒用（Azure 容器地址必须 `https` + 主机），去掉凭证对用户无影响。
  ///
  /// **真正的不变量**：只有旧保存值里还留着标记、首尾空白、转义后的全角标记，或 authority
  /// 里的 `@` 时才走修复路径，修复只去掉这些残留；旧保存值本身干净的输入，结果与旧实现逐字
  /// 相同。修复路径幂等。票 09 的随机比对按这个口径分类（不是「三类之外一定不变」——
  /// 第三类实际覆盖「解析不了 + authority 里还有 `@`」的一整类）。
  public static func sanitizedAzureContainerURL(_ raw: String) -> String {
    let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !value.isEmpty else { return value }
    let legacy = legacySanitizedAzureContainerURL(value)
    guard needsRepair(legacy) else { return legacy }
    return repairedAzureContainerURL(value)
  }

  /// 改写前的旧实现。旧保存值本身干净（没有标记、首尾空白、全角残留、authority 里的 `@`）的
  /// 输入，结果必须与它逐字相同，所以按原样保留。
  private static func legacySanitizedAzureContainerURL(_ value: String) -> String {
    var value = value
    value = String(value.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)[0])
    value = String(value.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)[0])
    if let parsed = removingUserInfo(value) { return parsed }
    return value
  }

  /// 旧结果里还有没有凭证或标记：有就说明落在票 09 的三类里，要走修复路径。
  private static func needsRepair(_ value: String) -> Bool {
    if value != value.trimmingCharacters(in: .whitespacesAndNewlines) { return true }
    if value.unicodeScalars.contains(where: { isQueryOrFragmentMarker($0) }) { return true }
    if value.contains("%EF%BC%9F") || value.contains("%EF%BC%83") { return true }
    return hasUserInfo(value)
  }

  private static func isQueryOrFragmentMarker(_ scalar: Unicode.Scalar) -> Bool {
    scalar == "?" || scalar == "#" || scalar == "\u{FF1F}" || scalar == "\u{FF03}"
  }

  /// authority（`scheme://` 或协议相对 `//` 之后、第一个 `/`/`?`/`#` 之前）里还有 `@`。
  private static func hasUserInfo(_ value: String) -> Bool {
    guard let range = authorityRange(of: value) else {
      return URLComponents(string: value).map { $0.user != nil || $0.password != nil } ?? false
    }
    return value[range].contains("@")
  }

  private static func authorityRange(of value: String) -> Range<String.Index>? {
    let start: String.Index
    if let scheme = value.range(of: "://") {
      start = scheme.upperBound
    } else if value.hasPrefix("//") {
      start = value.index(value.startIndex, offsetBy: 2)
    } else {
      return nil
    }
    let rest = value[start...]
    let end = rest.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) ?? value.endIndex
    return start..<end
  }

  /// 修复路径：切掉第一个查询串/片段标记（半角全角都算）后去空白，再去掉用户信息；
  /// `URLComponents` 解析不出来时按文本去掉 authority 里最后一个 `@` 之前的内容。
  /// 这一步本身幂等：结果里不再有标记、首尾空白和 `@`。
  static func repairedAzureContainerURL(_ raw: String) -> String {
    let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !value.isEmpty else { return value }
    let head = cuttingAtFirstQueryOrFragmentMarker(value)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !head.isEmpty else { return head }
    if let parsed = removingUserInfo(head) { return parsed }
    return removingTextualUserInfo(head)
  }

  private static func cuttingAtFirstQueryOrFragmentMarker(_ value: String) -> String {
    let scalars = value.unicodeScalars
    guard let marker = scalars.firstIndex(where: { isQueryOrFragmentMarker($0) }) else {
      return value
    }
    return String(scalars[scalars.startIndex..<marker])
  }

  private static func removingUserInfo(_ value: String) -> String? {
    guard var components = URLComponents(string: value) else { return nil }
    components.user = nil
    components.password = nil
    return components.string ?? value
  }

  /// `URLComponents` 解析不出来时，按文本去掉 authority 里 `用户:密码@`（取最后一个 `@`）。
  /// 同时认 `scheme://` 与协议相对写法（`//user:pw@host/c`）。
  private static func removingTextualUserInfo(_ value: String) -> String {
    guard let range = authorityRange(of: value) else { return value }
    let authority = value[range]
    guard let at = authority.lastIndex(of: "@") else { return value }
    let host = authority[authority.index(after: at)...]
    return String(value[value.startIndex..<range.lowerBound]) + host
      + String(value[range.upperBound...])
  }

  private static func sanitizingAzureContainerURL(
    in binding: RoleProviderBinding
  ) -> RoleProviderBinding {
    guard
      let raw = binding.azureContainerURL,
      !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else {
      return binding
    }
    let value = sanitizedAzureContainerURL(raw)
    var sanitized = binding
    sanitized.azureContainerURL = value
    return sanitized
  }
}

extension ProviderSettingsStore {
  package struct PreparedLiveClient: Sendable {
    package let supportsWebSearch: Bool
    private let build: @Sendable () throws -> any LLMClient
    package let validate: @MainActor @Sendable () throws -> Void

    package init(
      supportsWebSearch: Bool, build: @escaping @Sendable () throws -> any LLMClient,
      validate: @escaping @MainActor @Sendable () throws -> Void
    ) {
      self.supportsWebSearch = supportsWebSearch
      self.build = build
      self.validate = validate
    }

    @MainActor package func resolve() async throws -> any LLMClient {
      try Task.checkCancellation()
      let result = await Task.detached(priority: .userInitiated, operation: build).result
      try Task.checkCancellation()
      try validate()
      return LiveCallClient(base: try result.get(), validate: validate)
    }
  }

  package func prepareLiveClient(
    for lane: LLMLane, transport: any HTTPTransport = URLSessionHTTPTransport()
  ) throws -> PreparedLiveClient {
    let target = try prepareLLMClient(
      in: ProviderSelectionSlot(lane: lane), transport: transport, reasoningOverride: nil,
      diagnosticPurpose: lane.role.rawValue, diagnosticOrigin: "production")
    let stamp = try captureCredentialRead(channelID: target.channel.id, accounts: target.accounts)
    return PreparedLiveClient(
      supportsWebSearch: OpenAICompatibleLLMClient.productionWebSearch(providerID: target.channel.providerID),
      build: target.build, validate: { try self.validateCredentialRead(stamp) })
  }

  /// 这一路现在缺什么,发请求前就能查出的那几种;nil = 能用,或暂时判断不了(当能用,真失败时发送处会说)。
  /// 不发请求、不弹钥匙串框。和发送走同一套准备步骤,提示和真失败不会说两样。
  package func missingSetup(
    for lane: LLMLane, feature: LLMFailureContext.Feature
  ) async -> LLMRecoveryAdvice? {
    let context = failureContext(feature: feature, lane: lane)
    do {
      let target = try prepareLLMClient(
        in: ProviderSelectionSlot(lane: lane), transport: URLSessionHTTPTransport(), reasoningOverride: nil,
        diagnosticPurpose: lane.role.rawValue, diagnosticOrigin: "production")
      if target.channel.providerID == ChatGPTPlanContract.providerID {
        guard let chatGPTPlan else { throw ChatGPTPlanUnavailable.notSignedIn }
        _ = try chatGPTPlan.callIdentity(account: target.channel.id)
      } else if let keychain = secretStore as? KeychainStore {
        // 非交互查询撞在一起会互相报忙:排在在途的就绪探测和上一次检查后面。
        let accounts = target.accounts
        let probe = Task.detached(priority: .userInitiated) { [readinessTask, setupProbe] in
          await readinessTask?.value
          _ = await setupProbe?.result
          return try Self.firstAvailableSecret(accounts, load: keychain.nonInteractiveReader())?.isEmpty == false
        }
        setupProbe = probe
        if try await probe.value == false {
          throw ProviderRuntimeConfigurationError.missingSecret(
            lane.role, .apiKey, key: accounts.joined(separator: " 或 "))
        }
      }
      return nil
    } catch {
      let advice = LLMRecoveryAdvice.project(error, context: context)
      switch advice?.cause {
      case .missingKey, .missingModel, .configuration, .insecureEndpoint, .httpsRequired, .chatGPTSignIn:
        return advice
      default:
        return nil
      }
    }
  }

  public func liveClient(
    for lane: LLMLane, transport: any HTTPTransport
  ) async throws -> any LLMClient {
    try await prepareLiveClient(for: lane, transport: transport).resolve()
  }
}

/// 在真正调用模型的任务中逐次准入，包括问答组装材料后的首发与去工具重发。
struct LiveCallClient: LLMClient {
  let base: any LLMClient
  let validate: @MainActor @Sendable () throws -> Void
  var configuration: LLMClientConfiguration { base.configuration }
  var supportsWebSearch: Bool { base.supportsWebSearch }
  var streamsProgress: Bool { base.streamsProgress }

  func complete(_ request: LLMRequest) async throws -> LLMResponse {
    try await complete(request, options: LLMCallOptions())
  }

  @MainActor static func admit(_ client: any LLMClient) throws -> any LLMClient {
    try Task.checkCancellation()
    guard let live = client as? LiveCallClient else { return client }
    try live.validate()
    try Task.checkCancellation()
    return live.base
  }

  @MainActor func complete(_ request: LLMRequest, options: LLMCallOptions) async throws -> LLMResponse {
    try await Self.admit(self).complete(request, options: options)
  }
}

/// 一次调用只发布一个绝对期限。未获准时发送任务抛错，任务组取消仍在等信号的计时任务。
struct LiveCallDeadline: Sendable {
  private let signal = AsyncStream<ContinuousClock.Instant>.makeStream()

  @MainActor func start(_ client: any LLMClient, timeout: Duration) throws
    -> (any LLMClient, ContinuousClock.Instant)
  {
    let base = try LiveCallClient.admit(client)
    let deadline = ContinuousClock.now + timeout
    signal.continuation.yield(deadline)
    signal.continuation.finish()
    return (base, deadline)
  }

  func value() async throws -> ContinuousClock.Instant {
    var iterator = signal.stream.makeAsyncIterator()
    guard let deadline = await iterator.next() else { throw CancellationError() }
    return deadline
  }
}
