import CryptoKit
import Foundation

public enum ProviderRole: String, Codable, CaseIterable, Hashable, Identifiable, Sendable {
  case liveTranscriber
  case batchASR
  case liveSummaryLLM
  case minutesLLM

  public var id: String { rawValue }

  public var displayName: String {
    switch self {
    case .liveTranscriber:
      return "会中速记"
    case .batchASR:
      return "会后精转"
    case .liveSummaryLLM:
      return "会中总结"
    case .minutesLLM:
      return "会后纪要"
    }
  }

  public var isLLMRole: Bool {
    self == .liveSummaryLLM || self == .minutesLLM
  }
}

/// 三路 LLM 调用用途(2026-10-01 三路独立配置)。**只在内存中使用**,不持久化为
/// `ProviderRole`:快、慢两路的 wire 角色仍是 `liveSummaryLLM`,纪要仍是 `minutesLLM`,
/// 旧版本读 meeting.json / 配置时不会遇到不认识的角色值。
public enum LLMLane: String, CaseIterable, Hashable, Identifiable, Sendable {
  case fastSummary
  case slowSummary
  case minutes
  /// 会中问答(10-09 实验性):wire 角色仍是 `liveSummaryLLM`;未单独保存时跟随慢路。
  case meetingQA

  public var id: String { rawValue }

  /// 持久化与能力判定沿用的旧角色。
  public var role: ProviderRole {
    self == .minutes ? .minutesLLM : .liveSummaryLLM
  }

  public var displayName: String {
    switch self {
    case .fastSummary:
      return "会中快总结"
    case .slowSummary:
      return "会中慢总结"
    case .minutes:
      return "会后纪要"
    case .meetingQA:
      return "会中问答"
    }
  }

  /// 用量记录 `CloudUsageRecord.lane` 的取值;纪要按 role 已可区分,不写此键。
  public var usageLane: String? {
    switch self {
    case .fastSummary:
      return "fast"
    case .slowSummary:
      return "slow"
    case .minutes:
      return nil
    case .meetingQA:
      return "qa"
    }
  }

  /// 旧角色在三路里的默认对应:会中总结的旧入口代表快路。
  public init?(role: ProviderRole) {
    switch role {
    case .liveSummaryLLM:
      self = .fastSummary
    case .minutesLLM:
      self = .minutes
    case .liveTranscriber, .batchASR:
      return nil
    }
  }
}

/// 一处正在引用渠道的选择,按界面顺序排列。会中总结拆成快、慢两路后,同一个
/// `ProviderRole` 可能对应两处选择;引用完整性检查与报错按这个粒度列出,
/// 用户才知道该去哪张卡解锁。
public enum ProviderSelectionSlot: String, CaseIterable, Hashable, Sendable {
  case liveTranscriber
  case fastSummary
  case slowSummary
  case batchASR
  case minutes
  case meetingQA

  public init(role: ProviderRole) {
    switch role {
    case .liveTranscriber:
      self = .liveTranscriber
    case .liveSummaryLLM:
      self = .fastSummary
    case .batchASR:
      self = .batchASR
    case .minutesLLM:
      self = .minutes
    }
  }

  public init(lane: LLMLane) {
    switch lane {
    case .fastSummary:
      self = .fastSummary
    case .slowSummary:
      self = .slowSummary
    case .minutes:
      self = .minutes
    case .meetingQA:
      self = .meetingQA
    }
  }

  public var role: ProviderRole {
    switch self {
    case .liveTranscriber:
      return .liveTranscriber
    case .fastSummary, .slowSummary, .meetingQA:
      return .liveSummaryLLM
    case .batchASR:
      return .batchASR
    case .minutes:
      return .minutesLLM
    }
  }

  public var lane: LLMLane? {
    switch self {
    case .fastSummary:
      return .fastSummary
    case .slowSummary:
      return .slowSummary
    case .minutes:
      return .minutes
    case .meetingQA:
      return .meetingQA
    case .liveTranscriber, .batchASR:
      return nil
    }
  }

  public var displayName: String {
    lane?.displayName ?? role.displayName
  }
}

public enum MeetingLanguage: String, Codable, CaseIterable, Identifiable, Sendable {
  /// 自动识别(08-09 R4,工具栏默认):把自动语种意图原样交给当前会中引擎。
  /// 08-11 纯 Qwen 体验分支下,actual stream 不设置 `language` option；显式手选
  /// SenseVoice 时仍对应 `lang_auto`。会后精转语言由 `MeetingLanguageDetector`
  /// 检测决定。已存的 "en"/"zh" 手动选择不受影响。
  ///
  /// 选 `.chinese`/`.english` 则把会中识别器**钉死**在该语种。各引擎翻译参数:
  /// Qwen 使用 `Chinese`/`English` stream option；SenseVoice 使用 `zh`/`en` token。
  case auto = "auto"
  case chinese = "zh"
  case english = "en"

  public var id: String { rawValue }

  /// 界面上的名字，说话语言的选项都用它。
  public var displayName: String {
    switch self {
    case .auto:
      return "自动"
    case .english:
      return "英文"
    case .chinese:
      return "中文"
    }
  }

  /// **只给 Apple SpeechAnalyzer 用**。Qwen 走 actual stream language option；
  /// SenseVoice 走 `SenseVoiceTranscriberEngine.languageToken(for:)`——它只认裸语言码,
  /// 喂 BCP-47 会让配置校验失败并 fatalError。
  public var transcriptionLocaleIdentifier: String {
    switch self {
    case .auto:
      // Apple 引擎没有「自动」档,必须给一个具体 locale;它是设置页手选项,
      // 选了即自行承担语言责任。这里回落中文的行为自 08-09 未变。
      return "zh-CN"
    case .english:
      return "en-IN"
    case .chinese:
      return "zh-CN"
    }
  }
}

public enum BatchLanguageDecision: String, Codable, Equatable, Sendable {
  case english = "en-US"
  case chinese = "zh-CN"
  /// 中英混说:不传 language,火山默认模型认中文、英文与方言。
  case auto
  /// 中英以外的语言(日语、韩语等):不传 language,开 `enable_auto_lang`,由火山在它支持的
  /// 25 个语种里自己判(owner 2026-11-29 定)。不传 language 的默认模型不认日语,传 zh-CN 更错。
  case autoLang = "auto_lang"

  public var apiLanguage: String? {
    switch self {
    case .english, .chinese:
      return rawValue
    case .auto, .autoLang:
      return nil
    }
  }

  public var enablesProviderLanguageDetection: Bool {
    self == .autoLang
  }
}

/// 「生成纪要」这一次要出几份。F5:出几份不再由精转时记下的
/// `BatchLanguageDecision` 替用户决定,而是点按钮时当场拍板。
///
/// **语言列表与文案刻意绑在这一个类型里**:分开放会出现"文案说一次计费、
/// 实际跑两次"这种撒谎形态,验证专门断言 `billedCallCount == languages.count`。
public enum MinutesGenerationScope: String, CaseIterable, Equatable, Sendable {
  /// 只出中文主产物。日常默认,一次 LLM 调用。
  case chineseOnly
  /// 中英各出一份,两次 LLM 调用、两份钱。
  case bilingual

  public var languages: [MeetingLanguage] {
    switch self {
    case .chineseOnly:
      return [.chinese]
    case .bilingual:
      return [.chinese, .english]
    }
  }

  /// 会真正发生的 minutesLLM 调用次数 —— 一种语言一次。
  public var billedCallCount: Int { languages.count }

  /// 选项文案。计费次数由 `billedCallCount` 渲染进去,不手写数字,
  /// 避免改了行为忘了改文案。
  public var actionTitle: String {
    actionTitle(usesChatGPTPlan: false)
  }

  /// 纪要走 ChatGPT 计划用量时不按次计费,文案改说调用次数与用量来源(10-01)。
  public func actionTitle(usesChatGPTPlan: Bool) -> String {
    let cost =
      usesChatGPTPlan
      ? "\(billedCallCount) 次调用，用 ChatGPT 计划用量" : "\(billedCallCount) 次计费"
    switch self {
    case .chineseOnly:
      return "只生成中文(\(cost))"
    case .bilingual:
      return "中英都生成(\(cost))"
    }
  }
}

/// ASR 实际用量记录里的模型名。已知供应商资源 ID 换成人话；未知值原样保留，
/// 让后续换模型或供应商时无需先升级 App 也能在会议详情里留痕。
public enum ASRModelNaming {
  public static func displayName(for model: String) -> String {
    switch model {
    case "volc.seedasr.auc":
      return "录音文件识别 2.0"
    case "volc.bigasr.auc":
      return "录音文件识别 1.0"
    default:
      return model
    }
  }

  /// 火山会后精转角色选择里的模型名(进 meeting.json 的 providers 快照)。与出厂默认
  /// 「录音文件识别 1.0（volc.bigasr.auc）」同一写法,按当前模型版本取;未知资源 ID 返回 nil,保留原值。
  /// 2026-12-08:切到 2.0 后快照仍写 1.0 的名字,因为这个名字只在建渠道时写过一次。
  public static func selectionModelName(forVolcengineResource resourceID: String) -> String? {
    let name = displayName(for: resourceID)
    return name == resourceID ? nil : "\(name)（\(resourceID)）"
  }
}

/// 会后精转 ASR 的两种 adapter 形状（design.md T8，2026-07-28 深夜修正）：
/// 火山型需要 APP ID + Access Token 并联动对象存储(TOS)上传配置；
/// 通用型只需 OpenAI 格式的 base URL + API key。非 ASR 角色的 provider 不使用该字段。
public enum ASRVendorKind: String, Codable, Sendable {
  case volcengine
  case generic
}

public enum StorageProviderKind: String, Codable, CaseIterable, Identifiable, Sendable {
  case volcengineTOS
  case azureBlob
  case cloudflareR2

  public var id: String { rawValue }

  public var displayName: String {
    switch self {
    case .volcengineTOS:
      return "火山 TOS"
    case .azureBlob:
      return "Azure Blob"
    case .cloudflareR2:
      return "Cloudflare R2"
    }
  }

  /// 设置页旁注:三者取舍(免费额度 / 实名认证 / 跨境速度)。
  public var selectionHint: String {
    switch self {
    case .cloudflareR2:
      return "推荐新用户:额度永久免费、本场景几乎零成本;无实名;跨境速度待你实测"
    case .azureBlob:
      return "免费额度 12 个月后过期;无实名;跨境大文件偶发超时"
    case .volcengineTOS:
      return "国内最快(与火山同云);需实名认证与预充值"
    }
  }
}

/// 中性推理档位。序只表达相对强弱(供"就近降级"比较用),**不对应任何供应商的词面**：
/// 各家形态本就不可通约(OpenAI 兼容是档位字符串、Claude 是思考预算 token 数),
/// 把某一家的词存进配置等于把它固化进用户数据。词面只允许出现在客户端翻译处。
///
/// String 枚举会被整体序列化进 UserDefaults：**加新 case 会让旧版本解码整份
/// ProviderConfiguration 失败**。选择与渠道覆盖用宽松新键 + 旧键兼容投影，不能直接
/// 把新增 case 写进旧键；旧 max 在读取时迁为 xhigh，不产生落盘副作用。
public enum ReasoningEffortLevel: String, Codable, CaseIterable, Comparable, Sendable {
  case off
  case low
  case medium
  case high
  case xhigh
  case max

  public var displayName: String {
    switch self {
    case .off:
      return "关"
    case .low:
      return "低"
    case .medium:
      return "中"
    case .high:
      return "高"
    case .xhigh:
      return "超高"
    case .max:
      return "最高"
    }
  }

  private var rank: Int {
    switch self {
    case .off:
      return 0
    case .low:
      return 1
    case .medium:
      return 2
    case .high:
      return 3
    case .xhigh:
      return 4
    case .max:
      return 5
    }
  }

  /// 1.4.2 只认识旧五档；它将 max 发为 xhigh。
  fileprivate var legacyStorageValue: String { self == .xhigh ? "max" : rawValue }

  fileprivate static func fromLegacyStorage(_ raw: String) -> Self? {
    raw == "max" ? .xhigh : Self(rawValue: raw)
  }

  public static func < (lhs: ReasoningEffortLevel, rhs: ReasoningEffortLevel) -> Bool {
    lhs.rank < rhs.rank
  }
}

/// 能力协商:用户档位超出当前供应商声明的能力时按**就近可用档**降级。
/// 降级是正常路径,**绝不让请求失败**,也不得静默按最低档发。
public enum ReasoningEffortPolicy {
  public struct Resolution: Equatable, Sendable {
    /// 本次真正发出去的档位。
    public let level: ReasoningEffortLevel
    /// 发生降级时的 notice 日志文案;没降级为 nil。
    public let downgradeNotice: String?
  }

  public static func resolve(
    requested: ReasoningEffortLevel,
    supported: Set<ReasoningEffortLevel>,
    role: ProviderRole,
    providerID: String
  ) -> Resolution {
    guard supported.contains(requested) else {
      let available = supported.sorted()
      // 取不超过用户档位的最大可用档;没有更低档才退到最低可用档。
      let level = available.last { $0 < requested } ?? available.first ?? .off
      let notice =
        "推理档位就近降级:\(role.displayName)"
        + "想要「\(requested.displayName)」,"
        + "供应商 \(providerID) 只支持 "
        + available.map(\.displayName).joined(separator: "/")
        + ",实发「\(level.displayName)」"
      return Resolution(level: level, downgradeNotice: notice)
    }
    return Resolution(level: requested, downgradeNotice: nil)
  }
}

/// 渠道怎样认证。渠道管理只呈现需要维护连接/认证的供应商(10-01 起不再只看 `requiresAPIKey`)。
public enum ProviderAuthentication: String, Hashable, Sendable {
  /// 本地引擎,无连接配置。
  case none
  case apiKey
  /// Sign in with ChatGPT 账户授权(计划用量);令牌由 `ChatGPTPlanService` 持有。
  case chatGPTAccount
}

public struct ProviderDescriptor: Identifiable, Hashable, Sendable {
  public let id: String
  public let displayName: String
  public let supportedRoles: Set<ProviderRole>
  public let defaultBaseURL: String
  public let defaultModel: String
  public let requiresAPIKey: Bool
  public let authentication: ProviderAuthentication
  public let asrVendorKind: ASRVendorKind?
  /// 这家声明支持的推理档位。界面只列声明内的档，等效档通过执行档表提示;
  /// 不支持推理的供应商声明 `[.off]`。API Key 渠道保留并入 `.off` 的兼容规则;
  /// ChatGPT 计划按账户目录与模型契约提供能力，不给未支持 `none` 的模型添加「关闭」。
  public let supportedReasoningLevels: Set<ReasoningEffortLevel>

  /// 已验证的最高档，默认路径只用它，不随文档支持的新档自动升高。
  public let highestVerifiedReasoningLevel: ReasoningEffortLevel
  /// 官方声明的等效执行档，只供界面提示，绝不改写请求词面。
  public let reasoningExecutionLevels: [ReasoningEffortLevel: ReasoningEffortLevel]

  /// 该供应商可选的最高档；不等于已验证的默认档。
  public var highestReasoningLevel: ReasoningEffortLevel {
    supportedReasoningLevels.max() ?? .off
  }

  public init(
    id: String,
    displayName: String,
    supportedRoles: Set<ProviderRole>,
    defaultBaseURL: String = "",
    defaultModel: String,
    requiresAPIKey: Bool,
    asrVendorKind: ASRVendorKind? = nil,
    authentication: ProviderAuthentication? = nil,
    supportedReasoningLevels: Set<ReasoningEffortLevel> = [.off],
    highestVerifiedReasoningLevel: ReasoningEffortLevel? = nil,
    reasoningExecutionLevels: [ReasoningEffortLevel: ReasoningEffortLevel] = [:]
  ) {
    self.id = id
    self.displayName = displayName
    self.supportedRoles = supportedRoles
    self.defaultBaseURL = defaultBaseURL
    self.defaultModel = defaultModel
    self.requiresAPIKey = requiresAPIKey
    self.authentication = authentication ?? (requiresAPIKey ? .apiKey : .none)
    self.asrVendorKind = asrVendorKind
    // ChatGPT 账户渠道的档位是**模型级**的(来自账户目录),不在供应商层面并入「关」:
    // 有的模型(如 Sol)不支持 none,伪造关闭能力会让请求发出后才被拒。
    self.supportedReasoningLevels =
      self.authentication == .chatGPTAccount
      ? supportedReasoningLevels : supportedReasoningLevels.union([.off])
    self.highestVerifiedReasoningLevel =
      highestVerifiedReasoningLevel
      ?? supportedReasoningLevels.max() ?? .off
    self.reasoningExecutionLevels = reasoningExecutionLevels
  }
}

// 仅用于识别已经展示的值。运行时代次不落盘，也不参与配置内容比较。
struct CredentialOrigin: Equatable, Sendable {
  var version: UInt64 = 0
  // 绑定展示时所指渠道及其代次。凭证改动也递增该代次，提交时不能重新取当前值。
  var channelID: String?
  var target: UInt64 = 0
  static func == (_: Self, _: Self) -> Bool { true }
}

public struct RoleProviderBinding: Equatable, Identifiable, Sendable {
  var credentialOrigin = CredentialOrigin()
  public var role: ProviderRole
  public var providerID: String
  public var baseURL: String
  public var model: String
  /// 推理强度的旧形态（布尔开关）。**保留字段不删**：删了旧 UserDefaults 会掉字段，
  /// 且降级回旧版本仍要靠它。新界面选档后同步回写 `thinkingEnabled = (level != .off)`。
  public var thinkingEnabled: Bool
  /// 内存中的中性推理档位。Codable 以 reasoningLevel 新键优先、旧键迁移读取；
  /// 两者缺席时由 effectiveReasoningEffort 从 thinkingEnabled 推导。
  public var reasoningEffort: ReasoningEffortLevel?
  /// 会后精转·火山型的非密钥标识字段；通用型不使用。密钥类字段（Access Token、
  /// TOS AK/SK、R2 AK/SK）一律只进 Keychain，不进这个会被整体序列化进 UserDefaults 的结构体。
  public var appID: String
  public var tosBucket: String
  public var tosRegion: String
  /// 旧配置没有这两个字段，因此保持 Optional，让 Codable 能无迁移读取已有 UserDefaults。
  /// `nil` 等价于主选 Azure；Azure 容器地址不含 SAS，凭证仍只进 Keychain。
  public var storageProviderKind: StorageProviderKind?
  public var azureContainerURL: String?
  /// Cloudflare R2 非密字段。凭证(Access Key / Secret Key)只进钥匙串,绝不可进 meeting.json。
  public var r2AccountID: String?
  public var r2Bucket: String?
  /// 火山录音文件识别模型版本(2026-07-30 新控制台迁移):nil 等价产品默认 1.0(volc.bigasr.auc),
  /// 见 `selectedASRResourceID`;2.0 是 volc.seedasr.auc。
  public var asrResourceID: String?
  /// 会中速记默认按会议语言选本地引擎；用户在设置里点选具体引擎后改为 false。
  /// 旧配置没有该字段，nil 按自动路由迁移。
  public var automaticLanguageRouting: Bool?

  public var id: ProviderRole { role }

  public var usesAutomaticLanguageRouting: Bool {
    role == .liveTranscriber && automaticLanguageRouting != false
  }

  public var selectedASRResourceID: String {
    let trimmed = (asrResourceID ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    // 产品默认 1.0(wayfinder 03 票 Resolution,2026-08-08 用户拍板:不双跑直接定 1.0;
    // 同素材对照几乎逐字相同,1.0 额度 120h 远大于 2.0)。显式选择永远优先。
    return trimmed.isEmpty ? "volc.bigasr.auc" : trimmed
  }

  /// 用户配置里的有效档位（尚未做供应商能力协商）。迁移表（不可回退）：
  /// 新字段非 nil 取其值；nil + `thinkingEnabled=true` → `.medium`（等价改动前硬编码的
  /// medium）；nil + false → `.off`（等价改动前不发该字段）。**读路径纯净，不回写配置。**
  public var effectiveReasoningEffort: ReasoningEffortLevel {
    if let reasoningEffort {
      return reasoningEffort
    }
    return thinkingEnabled ? .medium : .off
  }

  public var selectedStorageProviderKind: StorageProviderKind {
    if let storageProviderKind {
      return storageProviderKind
    }
    let hasLegacyTOSConfiguration =
      !tosBucket.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      || !tosRegion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    return hasLegacyTOSConfiguration ? .volcengineTOS : .azureBlob
  }

  public init(
    role: ProviderRole,
    providerID: String,
    baseURL: String,
    model: String,
    thinkingEnabled: Bool = false,
    reasoningEffort: ReasoningEffortLevel? = nil,
    appID: String = "",
    tosBucket: String = "",
    tosRegion: String = "",
    storageProviderKind: StorageProviderKind? = nil,
    azureContainerURL: String? = nil,
    r2AccountID: String? = nil,
    r2Bucket: String? = nil,
    asrResourceID: String? = nil,
    automaticLanguageRouting: Bool? = nil
  ) {
    self.role = role
    self.providerID = providerID
    self.baseURL = baseURL
    self.model = model
    self.thinkingEnabled = thinkingEnabled
    self.reasoningEffort = reasoningEffort
    self.appID = appID
    self.tosBucket = tosBucket
    self.tosRegion = tosRegion
    self.storageProviderKind = storageProviderKind
    self.azureContainerURL = azureContainerURL
    self.r2AccountID = r2AccountID
    self.r2Bucket = r2Bucket
    self.asrResourceID = asrResourceID
    self.automaticLanguageRouting = automaticLanguageRouting
  }
}

// 自定义 Codable:storageProviderKind 以 String 容错解码——未知取值(旧版本不认识的
// 新 case,或未来再加的后端)落 nil,再由 selectedStorageProviderKind 回退到默认,
// **避免整份 ProviderConfiguration / meeting.json providers 解码失败**。
extension RoleProviderBinding: Codable {
  private enum CodingKeys: String, CodingKey {
    case role
    case providerID
    case baseURL
    case model
    case thinkingEnabled
    case reasoningEffort
    case reasoningLevel
    case appID
    case tosBucket
    case tosRegion
    case storageProviderKind
    case azureContainerURL
    case r2AccountID
    case r2Bucket
    case asrResourceID
    case automaticLanguageRouting
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    role = try container.decode(ProviderRole.self, forKey: .role)
    providerID = try container.decode(String.self, forKey: .providerID)
    baseURL = try container.decode(String.self, forKey: .baseURL)
    model = try container.decode(String.self, forKey: .model)
    thinkingEnabled = try container.decodeIfPresent(Bool.self, forKey: .thinkingEnabled) ?? false
    reasoningEffort = try container.decodeReasoningLevel(
      currentKey: .reasoningLevel, legacyKey: .reasoningEffort)
    appID = try container.decodeIfPresent(String.self, forKey: .appID) ?? ""
    tosBucket = try container.decodeIfPresent(String.self, forKey: .tosBucket) ?? ""
    tosRegion = try container.decodeIfPresent(String.self, forKey: .tosRegion) ?? ""
    if let raw = try container.decodeIfPresent(String.self, forKey: .storageProviderKind) {
      // 未知 raw → nil → selectedStorageProviderKind 走 TOS 遗留字段 / Azure 默认。
      storageProviderKind = StorageProviderKind(rawValue: raw)
    } else {
      storageProviderKind = nil
    }
    azureContainerURL = try container.decodeIfPresent(String.self, forKey: .azureContainerURL)
    r2AccountID = try container.decodeIfPresent(String.self, forKey: .r2AccountID)
    r2Bucket = try container.decodeIfPresent(String.self, forKey: .r2Bucket)
    asrResourceID = try container.decodeIfPresent(String.self, forKey: .asrResourceID)
    automaticLanguageRouting = try container.decodeIfPresent(
      Bool.self,
      forKey: .automaticLanguageRouting
    )
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(role, forKey: .role)
    try container.encode(providerID, forKey: .providerID)
    try container.encode(baseURL, forKey: .baseURL)
    try container.encode(model, forKey: .model)
    try container.encode(
      reasoningEffort.map { $0 != .off } ?? thinkingEnabled, forKey: .thinkingEnabled)
    try container.encodeIfPresent(reasoningEffort?.rawValue, forKey: .reasoningLevel)
    try container.encodeIfPresent(reasoningEffort?.legacyStorageValue, forKey: .reasoningEffort)
    try container.encode(appID, forKey: .appID)
    try container.encode(tosBucket, forKey: .tosBucket)
    try container.encode(tosRegion, forKey: .tosRegion)
    try container.encodeIfPresent(storageProviderKind, forKey: .storageProviderKind)
    try container.encodeIfPresent(azureContainerURL, forKey: .azureContainerURL)
    try container.encodeIfPresent(r2AccountID, forKey: .r2AccountID)
    try container.encodeIfPresent(r2Bucket, forKey: .r2Bucket)
    try container.encodeIfPresent(asrResourceID, forKey: .asrResourceID)
    try container.encodeIfPresent(automaticLanguageRouting, forKey: .automaticLanguageRouting)
  }
}

/// 统一渠道实体(08-10 单):会中速记/会中总结/会后精转 ASR/会后纪要四类 AI 服务
/// 共用一份连接配置——地址与凭证只在这里维护,角色侧只做选择。
///
/// 凭证值绝不进本结构体(它会整体序列化进 UserDefaults):只保存 `secretReference`
/// 这个 Keychain 账户基址,实际账户为 `\(secretReference).\(slot)`。
public struct ProviderChannel: Codable, Equatable, Identifiable, Sendable {
  var credentialOrigin = CredentialOrigin()
  /// 稳定、不可复用的 UUID 字符串;编辑渠道不得改变它。
  public var id: String
  /// 用户可见名称,用于错误诊断与渠道列表。
  public var name: String
  /// 供应商/协议类型,继续引用 `ProviderDescriptor.id`;不得把 provider 专属能力抹平。
  public var providerID: String
  /// 非秘密连接地址;本地引擎渠道为空。
  public var baseURL: String
  /// 火山旧控制台的非密钥身份字段(新版 API Key 鉴权不需要);其他供应商为空。
  public var appID: String
  /// Keychain 账户基址(凭证引用),创建时定为 `channel.\(id)` 后不再改变。
  public var secretReference: String
  /// 迁移来源的旧钥匙串账户基址:新账户缺失时回落读取旧账户。
  /// 读路径不回写、不删除旧账户;只有显式保存才把凭证写进新账户。
  public var legacySecretAccountBase: String?
  /// 渠道声明支持的角色;不支持的组合不能被会中/会后选择。
  public var supportedRoles: Set<ProviderRole>
  /// 渠道声明可用的模型;空数组 = 不约束(自定义网关的模型随服务端变化)。
  public var availableModels: [String]
  /// nil = 跟随供应商声明；新键 reasoningLevels 与旧键兼容投影由 Codable 管理。
  public var supportedReasoningLevels: Set<ReasoningEffortLevel>?
  /// ChatGPT 账户渠道的目录显示名(slug → display_name);其余渠道为 nil。可选键,旧版本忽略。
  public var modelDisplayNames: [String: String]?
  /// ChatGPT 账户渠道的模型级推理档位(slug → 档位);缺某个 slug 表示该模型档位未知。
  public var modelReasoningLevels: [String: [ReasoningEffortLevel]]?
  /// 只读本渠道账户,不回落迁移来源账户、也不回落按角色/服务商/地址派生的旧账户。
  /// 新建渠道和改目标(换服务商或换源)并重填密钥时置真(ui-polish D-13),渠道只用自己这次填的鉴权。
  /// 可选键,旧版本忽略;存量渠道没改过目标的保持兼容读取。
  public var readsOwnSecretsOnly = false

  public init(
    id: String,
    name: String,
    providerID: String,
    baseURL: String,
    appID: String = "",
    secretReference: String,
    legacySecretAccountBase: String? = nil,
    supportedRoles: Set<ProviderRole>,
    availableModels: [String] = [],
    supportedReasoningLevels: Set<ReasoningEffortLevel>? = nil
  ) {
    self.id = id
    self.name = name
    self.providerID = providerID
    self.baseURL = baseURL
    self.appID = appID
    self.secretReference = secretReference
    self.legacySecretAccountBase = legacySecretAccountBase
    self.supportedRoles = supportedRoles
    self.availableModels = availableModels
    self.supportedReasoningLevels = supportedReasoningLevels
  }

  /// 迁移与出厂默认渠道的确定性 ID:同一去重键恒得同一 UUID。
  /// 读路径在内存里重建迁移结果不产生新身份,首次显式保存后 ID 冻结。
  /// 格式取 UUID version-5 的位布局,纯 SHA-256 派生,不引入随机性。
  public static func deterministicID(seed: String) -> String {
    var bytes = Array(SHA256.hash(data: Data(seed.utf8)).prefix(16))
    bytes[6] = (bytes[6] & 0x0F) | 0x50
    bytes[8] = (bytes[8] & 0x3F) | 0x80
    let hex = bytes.map { String(format: "%02x", $0) }.joined()
    let part1 = hex.prefix(8)
    let part2 = hex.dropFirst(8).prefix(4)
    let part3 = hex.dropFirst(12).prefix(4)
    let part4 = hex.dropFirst(16).prefix(4)
    let part5 = hex.dropFirst(20).prefix(12)
    return "\(part1)-\(part2)-\(part3)-\(part4)-\(part5)"
  }
}

extension ProviderChannel {
  private enum CodingKeys: String, CodingKey {
    case id, name, providerID, baseURL, appID, secretReference, legacySecretAccountBase
    case supportedRoles, availableModels, supportedReasoningLevels, reasoningLevels
    case modelDisplayNames, modelReasoningLevels, readsOwnSecretsOnly
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    id = try container.decode(String.self, forKey: .id)
    name = try container.decode(String.self, forKey: .name)
    providerID = try container.decode(String.self, forKey: .providerID)
    baseURL = try container.decode(String.self, forKey: .baseURL)
    appID = try container.decode(String.self, forKey: .appID)
    secretReference = try container.decode(String.self, forKey: .secretReference)
    legacySecretAccountBase = try container.decodeIfPresent(
      String.self, forKey: .legacySecretAccountBase)
    supportedRoles = try container.decode(Set<ProviderRole>.self, forKey: .supportedRoles)
    availableModels = try container.decode([String].self, forKey: .availableModels)
    // 未知新值当作缺席，整组回退旧键；不把未知档过滤成一份更窄的能力表。
    let rawLevels = try container.decodeIfPresent([String].self, forKey: .reasoningLevels)
    if let rawLevels, rawLevels.allSatisfy({ ReasoningEffortLevel(rawValue: $0) != nil }) {
      supportedReasoningLevels = Set(rawLevels.compactMap(ReasoningEffortLevel.init(rawValue:)))
    } else {
      supportedReasoningLevels = try container.decodeIfPresent(
        [String].self, forKey: .supportedReasoningLevels
      )
      .map { Set($0.compactMap(ReasoningEffortLevel.fromLegacyStorage)) }
    }
    modelDisplayNames = try container.decodeIfPresent(
      [String: String].self, forKey: .modelDisplayNames)
    // 未知档位词面只丢该档,不让整份配置解码失败。
    modelReasoningLevels = try container.decodeIfPresent(
      [String: [String]].self, forKey: .modelReasoningLevels
    )?.mapValues { $0.compactMap(ReasoningEffortLevel.init(rawValue:)).sorted() }
    readsOwnSecretsOnly =
      try container.decodeIfPresent(Bool.self, forKey: .readsOwnSecretsOnly) ?? false
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(id, forKey: .id)
    try container.encode(name, forKey: .name)
    try container.encode(providerID, forKey: .providerID)
    try container.encode(baseURL, forKey: .baseURL)
    try container.encode(appID, forKey: .appID)
    try container.encode(secretReference, forKey: .secretReference)
    try container.encodeIfPresent(legacySecretAccountBase, forKey: .legacySecretAccountBase)
    try container.encode(supportedRoles, forKey: .supportedRoles)
    try container.encode(availableModels, forKey: .availableModels)
    try container.encodeIfPresent(
      supportedReasoningLevels.map { $0.sorted().map(\.rawValue) }, forKey: .reasoningLevels)
    try container.encodeIfPresent(
      supportedReasoningLevels.map { Set($0.map(\.legacyStorageValue)).sorted() },
      forKey: .supportedReasoningLevels)
    try container.encodeIfPresent(modelDisplayNames, forKey: .modelDisplayNames)
    try container.encodeIfPresent(
      modelReasoningLevels?.mapValues { $0.sorted().map(\.rawValue) },
      forKey: .modelReasoningLevels)
    if readsOwnSecretsOnly {
      try container.encode(true, forKey: .readsOwnSecretsOnly)
    }
  }
}

/// 渠道凭证对准的目标:服务商加接口地址的源(协议、主机、端口;默认端口与写明的默认端口等价,
/// 同 `SameOriginRedirect.allows`)。同一主机只改路径不算换目标;地址解析不出主机时按原文比较。
/// 换目标后旧密钥不能再发往新目标(ui-polish D-13)。
public struct ChannelSecretTarget: Equatable, Sendable {
  public let providerID: String
  public let origin: String

  public init(providerID: String, baseURL: String) {
    self.providerID = providerID
    let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
    if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
      let host = url.host()?.lowercased(), !host.isEmpty
    {
      let port = url.port ?? (scheme == "https" ? 443 : scheme == "http" ? 80 : -1)
      origin = "\(scheme)://\(host):\(port)"
    } else {
      origin = trimmed
    }
  }
}

extension ProviderChannel {
  public var secretTarget: ChannelSecretTarget {
    ChannelSecretTarget(providerID: providerID, baseURL: baseURL)
  }
}

/// 运行角色对渠道的选择:只含渠道、模型、推理档位与角色专属运行时字段。
/// 角色专属字段(火山 ASR resource、会中语言路由)留在选择里,**不得塞入通用渠道**;
/// 对象存储不属于这里,由独立 `StorageConfiguration` 管理。
public struct RoleChannelSelection: Codable, Equatable, Identifiable, Sendable {
  public var role: ProviderRole
  public var channelID: String
  public var model: String
  /// 内存中性档位；持久化新键 reasoningLevel 优先，旧键 max 读成 xhigh，nil 从旧布尔推导。
  public var reasoningEffort: ReasoningEffortLevel?
  /// 旧形态布尔开关,保留不删:用户选档后回写,降级回旧版本仍可用;读路径不回写。
  public var thinkingEnabled: Bool
  /// 会后精转·火山型模型版本(角色专属,不进渠道);nil 等价产品默认 1.0。
  public var asrResourceID: String?
  /// 会中速记语言路由(角色专属);nil 按自动路由。
  public var automaticLanguageRouting: Bool?

  public var id: ProviderRole { role }

  /// 与 `RoleProviderBinding.effectiveReasoningEffort` 同一张迁移表(不可回退):
  /// 新字段优先;nil + true → .medium;nil + false → .off。
  public var effectiveReasoningEffort: ReasoningEffortLevel {
    if let reasoningEffort {
      return reasoningEffort
    }
    return thinkingEnabled ? .medium : .off
  }

  public var selectedASRResourceID: String {
    let trimmed = (asrResourceID ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? "volc.bigasr.auc" : trimmed
  }

  public init(
    role: ProviderRole,
    channelID: String,
    model: String,
    reasoningEffort: ReasoningEffortLevel? = nil,
    thinkingEnabled: Bool = false,
    asrResourceID: String? = nil,
    automaticLanguageRouting: Bool? = nil
  ) {
    self.role = role
    self.channelID = channelID
    self.model = model
    self.reasoningEffort = reasoningEffort
    self.thinkingEnabled = thinkingEnabled
    self.asrResourceID = asrResourceID
    self.automaticLanguageRouting = automaticLanguageRouting
  }
}

extension RoleChannelSelection {
  private enum CodingKeys: String, CodingKey {
    case role, channelID, model, reasoningEffort, reasoningLevel, thinkingEnabled
    case asrResourceID, automaticLanguageRouting
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    role = try container.decode(ProviderRole.self, forKey: .role)
    channelID = try container.decode(String.self, forKey: .channelID)
    model = try container.decode(String.self, forKey: .model)
    reasoningEffort = try container.decodeReasoningLevel(
      currentKey: .reasoningLevel, legacyKey: .reasoningEffort)
    thinkingEnabled = try container.decode(Bool.self, forKey: .thinkingEnabled)
    asrResourceID = try container.decodeIfPresent(String.self, forKey: .asrResourceID)
    automaticLanguageRouting = try container.decodeIfPresent(
      Bool.self, forKey: .automaticLanguageRouting)
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(role, forKey: .role)
    try container.encode(channelID, forKey: .channelID)
    try container.encode(model, forKey: .model)
    try container.encodeIfPresent(reasoningEffort?.rawValue, forKey: .reasoningLevel)
    try container.encodeIfPresent(reasoningEffort?.legacyStorageValue, forKey: .reasoningEffort)
    try container.encode(
      reasoningEffort.map { $0 != .off } ?? thinkingEnabled, forKey: .thinkingEnabled)
    try container.encodeIfPresent(asrResourceID, forKey: .asrResourceID)
    try container.encodeIfPresent(automaticLanguageRouting, forKey: .automaticLanguageRouting)
  }
}

extension KeyedDecodingContainer {
  fileprivate func decodeReasoningLevel(currentKey: Key, legacyKey: Key) throws
    -> ReasoningEffortLevel?
  {
    if let raw = try decodeIfPresent(String.self, forKey: currentKey),
      let level = ReasoningEffortLevel(rawValue: raw)
    {
      return level
    }
    return try decodeIfPresent(String.self, forKey: legacyKey)
      .flatMap(ReasoningEffortLevel.fromLegacyStorage)
  }
}

/// 会后精转 ASR 的独立对象存储配置(08-10 单 R4):
/// Azure Blob / 火山 TOS / Cloudflare R2 **不是 AI 渠道**,不参与模型选择器。
/// 凭证只进 Keychain;账户基址在创建/迁移时冻结,之后切换 ASR 渠道不再让存储密钥"搬家"。
public struct StorageConfiguration: Equatable, Sendable {
  /// nil 走 `selectedKind` 的旧回退规则(有 TOS 遗留字段按 TOS,否则 Azure)。
  public var kind: StorageProviderKind?
  public var tosBucket: String
  public var tosRegion: String
  public var azureContainerURL: String?
  public var r2AccountID: String?
  public var r2Bucket: String?
  /// Keychain 账户基址:旧方案为 `batchASR.<providerID>`(迁移时冻结自旧绑定);
  /// 冻结后切换/重建 ASR 渠道不影响存储密钥账户。
  public var secretAccountBase: String
  /// TOS 槽位的 endpoint 来源(旧方案取 batchASR 绑定的 baseURL);迁移时冻结。
  public var tosSecretEndpointSource: String

  /// 与 `RoleProviderBinding.selectedStorageProviderKind` 同一套回退规则。
  public var selectedKind: StorageProviderKind {
    if let kind {
      return kind
    }
    let hasLegacyTOSConfiguration =
      !tosBucket.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      || !tosRegion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    return hasLegacyTOSConfiguration ? .volcengineTOS : .azureBlob
  }

  /// 与旧默认 batchASR 绑定(火山 ASR、空 baseURL)逐字节一致的账户基址:
  /// 全新安装的存储密钥账户与改动前完全相同。
  public static var `default`: StorageConfiguration {
    StorageConfiguration(
      kind: nil,
      tosBucket: "",
      tosRegion: "",
      azureContainerURL: nil,
      r2AccountID: nil,
      r2Bucket: nil,
      secretAccountBase: "batchASR.volcengine-doubao-asr",
      tosSecretEndpointSource: ""
    )
  }

  public init(
    kind: StorageProviderKind?,
    tosBucket: String = "",
    tosRegion: String = "",
    azureContainerURL: String? = nil,
    r2AccountID: String? = nil,
    r2Bucket: String? = nil,
    secretAccountBase: String,
    tosSecretEndpointSource: String = ""
  ) {
    self.kind = kind
    self.tosBucket = tosBucket
    self.tosRegion = tosRegion
    self.azureContainerURL = azureContainerURL
    self.r2AccountID = r2AccountID
    self.r2Bucket = r2Bucket
    self.secretAccountBase = secretAccountBase
    self.tosSecretEndpointSource = tosSecretEndpointSource
  }
}

// 自定义 Codable:kind 以 String 容错解码——未知取值落 nil 走回退,与
// RoleProviderBinding.storageProviderKind 的既有红线同源,避免整份配置解码失败。
extension StorageConfiguration: Codable {
  private enum CodingKeys: String, CodingKey {
    case kind
    case tosBucket
    case tosRegion
    case azureContainerURL
    case r2AccountID
    case r2Bucket
    case secretAccountBase
    case tosSecretEndpointSource
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    if let raw = try container.decodeIfPresent(String.self, forKey: .kind) {
      kind = StorageProviderKind(rawValue: raw)
    } else {
      kind = nil
    }
    tosBucket = try container.decodeIfPresent(String.self, forKey: .tosBucket) ?? ""
    tosRegion = try container.decodeIfPresent(String.self, forKey: .tosRegion) ?? ""
    azureContainerURL = try container.decodeIfPresent(String.self, forKey: .azureContainerURL)
    r2AccountID = try container.decodeIfPresent(String.self, forKey: .r2AccountID)
    r2Bucket = try container.decodeIfPresent(String.self, forKey: .r2Bucket)
    secretAccountBase =
      try container.decodeIfPresent(String.self, forKey: .secretAccountBase)
      ?? StorageConfiguration.default.secretAccountBase
    tosSecretEndpointSource =
      try container.decodeIfPresent(String.self, forKey: .tosSecretEndpointSource) ?? ""
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encodeIfPresent(kind, forKey: .kind)
    try container.encode(tosBucket, forKey: .tosBucket)
    try container.encode(tosRegion, forKey: .tosRegion)
    try container.encodeIfPresent(azureContainerURL, forKey: .azureContainerURL)
    try container.encodeIfPresent(r2AccountID, forKey: .r2AccountID)
    try container.encodeIfPresent(r2Bucket, forKey: .r2Bucket)
    try container.encode(secretAccountBase, forKey: .secretAccountBase)
    try container.encode(tosSecretEndpointSource, forKey: .tosSecretEndpointSource)
  }
}

/// 版本化配置(v2):`channels` + `roleSelections` + 独立 `storage`。
/// 旧 `bindings` 字段只作兼容解码入口(`legacyBindings`),**新写入只写新格式**;
/// `bindings` 计算属性把新结构投影回 `RoleProviderBinding`,让历史快照(meeting.json
/// providers)与运行时共享同一种字节形态——快照稳定,不反向引用当前渠道。
public struct ProviderConfiguration: Codable, Equatable, Sendable {
  public static let currentVersion = 2

  public var version: Int
  public var channels: [ProviderChannel]
  public var roleSelections: [RoleChannelSelection]
  public var storage: StorageConfiguration
  /// 会中慢总结的独立选择(10-01 三路配置)。nil = 慢路跟随会中总结旧选择(即快路);
  /// 首次显式改动快、慢任一路时由 `ProviderSettingsStore` 物化。**不放进
  /// `roleSelections`**:那里按角色取第一条,同角色两条会让旧版本与 `selection(for:)` 取错。
  /// 旧版本忽略此键,把快路当作原会中配置;旧版本保存会丢掉它,慢路回到跟随快路。
  public var slowSummarySelection: RoleChannelSelection?
  /// 会中问答的独立选择(10-09 实验性)。nil = 跟随慢路的有效选择;只在用户显式改这一路时写入,
  /// 不物化。不进 `selectionsBySlot`:它是可整块撤回的实验项,不该因为它挡住删渠道、改渠道,
  /// 失效时由 `ProviderSettingsStore` 清回 nil(回到跟随慢路)。旧版本忽略此键。
  public var meetingQASelection: RoleChannelSelection?
  /// 会中速记的 Pro 模式开关(PR-08):记的是用户的选择,只对「自动」与 Qwen3-ASR 生效。
  /// nil = 关(旧配置与旧格式都解码为 nil);关掉写回 nil,旧版本忽略此键。
  public var liveProModeEnabled: Bool?
  /// 只保存用户的选择。旧配置和关闭时都没有这个键。
  public var speakerDiarizationEnabled: Bool?
  /// 旧格式解码保留(迁移输入)。非 nil 时本值是"旧表示":`bindings` 原样返回它,
  /// 编码也只写 `bindings` 键——验证夹具借此继续构造旧格式数据。
  public var legacyBindings: [RoleProviderBinding]?

  /// 新版构造。
  public init(
    version: Int = ProviderConfiguration.currentVersion,
    channels: [ProviderChannel],
    roleSelections: [RoleChannelSelection],
    storage: StorageConfiguration,
    slowSummarySelection: RoleChannelSelection? = nil,
    meetingQASelection: RoleChannelSelection? = nil,
    liveProModeEnabled: Bool? = nil
  ) {
    self.version = version
    self.channels = channels
    self.roleSelections = roleSelections
    self.storage = storage
    self.slowSummarySelection = slowSummarySelection
    self.meetingQASelection = meetingQASelection
    self.liveProModeEnabled = liveProModeEnabled
    self.legacyBindings = nil
  }

  /// 旧格式构造(迁移前的唯一形态);保留给既有夹具与调用点。
  public init(bindings: [RoleProviderBinding]) {
    self.version = 1
    self.channels = []
    self.roleSelections = []
    self.storage = .default
    self.slowSummarySelection = nil
    self.meetingQASelection = nil
    self.liveProModeEnabled = nil
    self.legacyBindings = bindings
  }

  /// 把当前配置投影成旧绑定表示:角色选择 + 渠道连接信息 + 独立存储字段。
  /// 旧表示直接返回旧绑定,投影不产生任何改写。
  public var bindings: [RoleProviderBinding] {
    if let legacyBindings {
      return legacyBindings
    }
    return roleSelections.map { selection in
      let channel = channels.first { $0.id == selection.channelID }
      var binding = RoleProviderBinding(
        role: selection.role,
        providerID: channel?.providerID ?? "",
        baseURL: channel?.baseURL ?? "",
        model: Self.batchModelName(for: selection, providerID: channel?.providerID),
        thinkingEnabled: selection.thinkingEnabled,
        reasoningEffort: selection.reasoningEffort,
        appID: channel?.appID ?? "",
        asrResourceID: selection.asrResourceID,
        automaticLanguageRouting: selection.automaticLanguageRouting
      )
      if selection.role == .batchASR {
        binding.storageProviderKind = storage.kind
        binding.tosBucket = storage.tosBucket
        binding.tosRegion = storage.tosRegion
        binding.azureContainerURL = storage.azureContainerURL
        binding.r2AccountID = storage.r2AccountID
        binding.r2Bucket = storage.r2Bucket
      }
      return binding
    }
  }

  /// 火山会后精转的模型名按当前模型版本给(`ASRModelNaming.selectionModelName`),
  /// 不用角色选择里存的旧名:那个名字只在建渠道时写过,切换版本不会改它。其余角色原样。
  static func batchModelName(for selection: RoleChannelSelection, providerID: String?) -> String {
    guard selection.role == .batchASR, providerID == "volcengine-doubao-asr",
      let name = ASRModelNaming.selectionModelName(
        forVolcengineResource: selection.selectedASRResourceID)
    else { return selection.model }
    return name
  }

  public func binding(for role: ProviderRole) -> RoleProviderBinding? {
    bindings.first { $0.role == role }
  }

  public func selection(for role: ProviderRole) -> RoleChannelSelection? {
    roleSelections.first { $0.role == role }
  }

  /// 按用途读取当前有效选择。慢路未物化时跟随快路,纯读取,不回写。
  public func selection(for lane: LLMLane) -> RoleChannelSelection? {
    switch lane {
    case .fastSummary:
      return selection(for: .liveSummaryLLM)
    case .slowSummary:
      return slowSummarySelection ?? selection(for: .liveSummaryLLM)
    case .minutes:
      return selection(for: .minutesLLM)
    case .meetingQA:
      return meetingQASelection ?? selection(for: .slowSummary)
    }
  }

  /// 每一处有效选择(含跟随快路的慢路),按界面顺序。引用完整性检查一律经由它,
  /// 不得只扫 `roleSelections` 漏掉慢路。会中问答不在内(见 `meetingQASelection`)。
  public var selectionsBySlot: [(slot: ProviderSelectionSlot, selection: RoleChannelSelection)] {
    ProviderSelectionSlot.allCases.filter { $0 != .meetingQA }.compactMap { slot in
      let selection = slot.lane.map { self.selection(for: $0) } ?? self.selection(for: slot.role)
      return selection.map { (slot, $0) }
    }
  }

  public func channel(id: String) -> ProviderChannel? {
    channels.first { $0.id == id }
  }

  private enum CodingKeys: String, CodingKey {
    case version
    case channels
    case roleSelections
    case storage
    case slowSummarySelection
    case meetingQASelection
    case liveProModeEnabled
    case speakerDiarizationEnabled
    case bindings
  }

  /// 读取顺序红线:先新版本(有 `channels` 即 v2);没有新配置才读旧 `bindings`。
  /// 两者都没有 = 数据已损坏,抛错由调用方决定回落——绝不静默猜一份配置。
  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    if let channels = try container.decodeIfPresent([ProviderChannel].self, forKey: .channels) {
      version = try container.decodeIfPresent(Int.self, forKey: .version) ?? Self.currentVersion
      self.channels = channels
      roleSelections =
        try container.decodeIfPresent([RoleChannelSelection].self, forKey: .roleSelections) ?? []
      storage =
        try container.decodeIfPresent(StorageConfiguration.self, forKey: .storage) ?? .default
      slowSummarySelection = try container.decodeIfPresent(
        RoleChannelSelection.self, forKey: .slowSummarySelection)
      meetingQASelection = try container.decodeIfPresent(
        RoleChannelSelection.self, forKey: .meetingQASelection)
      liveProModeEnabled = try container.decodeIfPresent(Bool.self, forKey: .liveProModeEnabled)
      speakerDiarizationEnabled = try container.decodeIfPresent(
        Bool.self, forKey: .speakerDiarizationEnabled)
      legacyBindings = nil
    } else if let legacy = try container.decodeIfPresent(
      [RoleProviderBinding].self,
      forKey: .bindings
    ) {
      version = 1
      channels = []
      roleSelections = []
      storage = .default
      slowSummarySelection = nil
      meetingQASelection = nil
      liveProModeEnabled = nil
      legacyBindings = legacy
    } else {
      throw DecodingError.dataCorruptedError(
        forKey: .channels,
        in: container,
        debugDescription: "配置既不是新版渠道格式也不是旧版 bindings 格式"
      )
    }
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    if let legacyBindings {
      // 旧表示原样往返:只写 bindings 键,供迁移验证夹具使用。
      try container.encode(legacyBindings, forKey: .bindings)
      return
    }
    try container.encode(version, forKey: .version)
    try container.encode(channels, forKey: .channels)
    try container.encode(roleSelections, forKey: .roleSelections)
    try container.encode(storage, forKey: .storage)
    try container.encodeIfPresent(slowSummarySelection, forKey: .slowSummarySelection)
    try container.encodeIfPresent(meetingQASelection, forKey: .meetingQASelection)
    try container.encodeIfPresent(liveProModeEnabled, forKey: .liveProModeEnabled)
    try container.encodeIfPresent(speakerDiarizationEnabled, forKey: .speakerDiarizationEnabled)
  }
}
