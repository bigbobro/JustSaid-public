import Foundation

public enum MeetingStatus: String, Codable, Sendable {
  case recording
  case processing
  case completed
  case failed
  /// 上次未正常结束:状态写下 `recording`/`processing` 之后进程就没了(退出、崩溃、强杀),
  /// 收尾那一步从没跑到。启动时由 `MeetingStore.reconcileInterruptedMeetings` 修正——
  /// 否则会议库会一直显示「录制中」,而实际上什么都没在录(2026-07-29 用户实测发现)。
  case interrupted
}

public struct CloudUsageRecord: Codable, Equatable, Identifiable, Sendable {
  /// `outcome` 的失败取值(08-20 传输韧性单 R3)。固定字符串,不做枚举——
  /// String 枚举加值会让旧版本解码整份 meeting.json 失败。
  public static let failedOutcome = "failed"

  /// `purpose` 的认名提取取值(08-20 naming-first)。同上,固定字符串不做枚举。
  public static let speakerNamingPurpose = "speakerNaming"
  /// 导入录音首次本机发布后，复用快路模型为默认标题命名。
  public static let meetingTitlePurpose = "meetingTitle"

  /// `purpose` 的会中标记提炼取值(10-01 三路配置):标记借用快总结的渠道与模型,
  /// role 照记 `liveSummaryLLM`,靠本字段与快总结本务区分。
  public static let markDistillPurpose = "markDistill"

  /// `purpose` 的会中问答取值(10-09 实验性):role 照记 `liveSummaryLLM`,`lane` 记 `qa`。
  public static let meetingQAPurpose = "meetingQA"

  public let id: UUID
  public let role: ProviderRole
  public let provider: String
  public let model: String
  public let timestamp: Date
  public let inputTokens: Int?
  public let outputTokens: Int?
  public let cacheHitTokens: Int?
  public let cacheMissTokens: Int?
  public let reasoningTokens: Int?
  /// nil = 没挂工具或未返回次数；0 = 挂了但模型没搜。
  public let webSearchCalls: Int?
  public let audioDurationSeconds: Double?
  /// 这次调用的结局(08-20 传输韧性单 R3)。nil = 成功(既有档案语义不变,
  /// 成功路径不写此键);`failedOutcome` = 请求已发出但没有完成——钱可能已花,
  /// token 数拿不到就保持 nil,绝不用 0 兜底(「没拿到」≠「没花钱」)。
  public let outcome: String?
  /// 这笔调用的用途细分(08-20 naming-first design 决策 4 定案)。nil = 该角色的本务
  /// (既有档案语义不变,成功路径不写此键);`speakerNamingPurpose` = 会后认名提取——
  /// 它借用会中总结的渠道与模型(flash 档),role 照记 `liveSummaryLLM`,靠本字段区分。
  /// **不给 `ProviderRole` 添新 case**:role 是严格 String 枚举,加值会让旧版本解码
  /// 整份 meeting.json 失败(实测钉在 MeetingStoreVerification;本仓库 MeetingStatus/
  /// PartialArtifactFailure/PostMeetingStageEvent/outcome 四处同判例)。
  public let purpose: String?
  /// 会中总结的快/慢细分(10-01 三路配置):`fast` / `slow`;会中问答记 `qa`(10-09);其余 nil。
  /// 同 purpose,固定字符串不做枚举,旧版本解码忽略此键。
  public let lane: String?
  /// 计费来源(10-01):nil = 按量 API(既有档案语义);`chatgptPlan` = ChatGPT 计划用量。
  /// 计划用量的 token 不换算成金额或剩余额度。可选键,旧版本忽略。
  public let billingSource: String?
  /// 精转用量对应的火山 request_id(票 27;组合身份原样记)。nil = 旧档或不是精转。
  /// 提交结果不明后又确认受理时据此去重,不给同一个任务记两笔;事后对账也靠它。可选键,旧版本忽略。
  public var requestID: String?

  public init(
    id: UUID = UUID(),
    role: ProviderRole,
    provider: String,
    model: String,
    timestamp: Date = Date(),
    inputTokens: Int? = nil,
    outputTokens: Int? = nil,
    cacheHitTokens: Int? = nil,
    cacheMissTokens: Int? = nil,
    reasoningTokens: Int? = nil,
    audioDurationSeconds: Double? = nil,
    outcome: String? = nil,
    purpose: String? = nil,
    lane: String? = nil,
    billingSource: String? = nil,
    webSearchCalls: Int? = nil
  ) {
    self.id = id
    self.role = role
    self.provider = provider
    self.model = model
    self.timestamp = timestamp
    self.inputTokens = inputTokens
    self.outputTokens = outputTokens
    self.cacheHitTokens = cacheHitTokens
    self.cacheMissTokens = cacheMissTokens
    self.reasoningTokens = reasoningTokens
    self.webSearchCalls = webSearchCalls
    self.audioDurationSeconds = audioDurationSeconds
    self.outcome = outcome
    self.purpose = purpose
    self.lane = lane
    self.billingSource = billingSource
  }
}

public struct PostMeetingFailureAttempt: Codable, Equatable, Sendable {
  public let source: AudioSource
  public let requestID: String
  public let detail: String
  public let logID: String?
  public let failedAt: Date

  public init(
    source: AudioSource,
    requestID: String,
    detail: String,
    logID: String?,
    failedAt: Date = Date()
  ) {
    self.source = source
    self.requestID = requestID
    self.detail = detail
    self.logID = logID
    self.failedAt = failedAt
  }
}

/// 纪要 LLM 单跳调用失败的留痕(08-20 传输韧性单 R2)。与 `PostMeetingFailureAttempt`
/// (ASR 续查终态账本,source/requestID 形状)语义不同,刻意不复用——硬塞是造假字段。
/// 只追加不清理:失败痕与失败账一样是长期对账凭据。
public struct MinutesFailureAttempt: Codable, Equatable, Sendable {
  /// 纪要输出语种(`MeetingLanguage.rawValue`:"zh"/"en")。
  public let language: String
  /// 第几跳(1 = 原始调用,2 = 自动重试)。
  public let attempt: Int
  /// 分类器给出的稳定分类:"transport"(可重试传输族)/ "terminal"。
  public let kind: String
  /// 人话失败原因(底层错误描述)。
  public let detail: String
  public let failedAt: Date
  /// 与诊断账本同口径的分类(`DiagnosticSanitizer.category(for:)`,10-06);旧记录为 nil。
  public let category: String?
  /// 本跳从发出到失败的耗时(毫秒);旧记录为 nil。
  public let elapsedMs: Int?
  /// 本跳实际发出的推理档(`ReasoningEffortLevel.rawValue`),第二跳可能已降档;旧记录为 nil。
  public let reasoning: String?

  public init(
    language: String,
    attempt: Int,
    kind: String,
    detail: String,
    failedAt: Date = Date(),
    category: String? = nil,
    elapsedMs: Int? = nil,
    reasoning: String? = nil
  ) {
    self.language = language
    self.attempt = attempt
    self.kind = kind
    self.detail = detail
    self.failedAt = failedAt
    self.category = category
    self.elapsedMs = elapsedMs
    self.reasoning = reasoning
  }
}

/// 精转流水线的一次阶段迁移(08-13 可观测单 R2)。落盘在 `postMeetingStageHistory`,
/// 事后可还原整条时间线;相邻同名事件由写入方去重(轮询期只在 vendorState 变化时追加)。
/// `stage` 用固定字符串而非枚举:String 枚举加值会让旧版本解码整份 meeting.json 失败。
public struct PostMeetingStageEvent: Codable, Equatable, Sendable {
  public let stage: String
  public let at: Date
  public let detail: String?

  public init(stage: String, at: Date = Date(), detail: String? = nil) {
    self.stage = stage
    self.at = at
    self.detail = detail
  }
}

struct CloudRerunAdmission: Codable, Equatable, Sendable {
  let id: UUID
  let intent: String?
}

/// 账本里的一个会后临时音频。`objectURL` 是上传时存储给出的完整地址(主机加桶或容器,不含凭证),
/// 认出它在哪个存储上;凭证仍只从钥匙串按当前存储配置取。
public struct PostMeetingRemoteObject: Codable, Equatable, Hashable, Sendable {
  public enum CleanupState: String, Codable, Sendable {
    case pending
    case deleted
  }

  /// 最近一次没删掉的原因类别,给会议页提示与自动重试用。
  public enum CleanupFailure: String, Codable, Sendable {
    /// 网络或服务出错,再试可能成功。
    case transient
    /// 原地址拒绝(401/403),且地址和当前存储一样:密钥失效或权限不够。
    case credentials
    /// 在之前用的存储里,当前凭证删不到:别的账号(没发请求),或同一账号换了桶、原桶拒绝。
    case unreachableTarget
  }

  public let storageProviderID: String
  public let identifier: String
  public let objectURL: URL
  public var state: CleanupState
  public var lastFailure: CleanupFailure?
  /// 所属精转轮次(remote-audio-cleanup-timing 票 02):每轮 `beginPostMeetingProcessing` 递增;
  /// nil 表示升级前写入的旧记录,不能推定已被后续重转取代。
  public var runGeneration: Int?
  /// 登记时间(remote-audio-cleanup-timing 票 06):上传登记时写入,签名完成后、提交之前再写一次,
  /// 向上取整到整秒,只增不减。火山拿到的签名地址都签在它之前,所以过了
  /// `registeredAt + signedURLLifetime` 火山必然读不到,可以不等任务终态直接删。
  /// nil 表示升级前写入的旧记录,没有证据证明已过期,不按时间删。
  public var registeredAt: Date?

  private enum CodingKeys: String, CodingKey {
    case storageProviderID, identifier, objectURL, state, lastFailure, runGeneration, registeredAt
  }

  /// 编码沿用合成实现(nil 不写键)。解码时 `registeredAt` 解析不了(非 ISO 字符串、空串、数字、布尔、对象)
  /// 就当 nil、不按时间删(票 06 评审 F1):这个字段只服务清理,不能让整场会议读不出来、从会议库消失。
  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    storageProviderID = try container.decode(String.self, forKey: .storageProviderID)
    identifier = try container.decode(String.self, forKey: .identifier)
    objectURL = try container.decode(URL.self, forKey: .objectURL)
    state = try container.decode(CleanupState.self, forKey: .state)
    lastFailure = try container.decodeIfPresent(CleanupFailure.self, forKey: .lastFailure)
    runGeneration = try container.decodeIfPresent(Int.self, forKey: .runGeneration)
    registeredAt = try? container.decodeIfPresent(Date.self, forKey: .registeredAt)
  }

  public init(
    storageProviderID: String,
    identifier: String,
    objectURL: URL,
    state: CleanupState = .pending,
    lastFailure: CleanupFailure? = nil,
    runGeneration: Int? = nil,
    registeredAt: Date? = nil
  ) {
    self.storageProviderID = storageProviderID
    self.identifier = identifier
    self.objectURL = objectURL
    self.state = state
    self.lastFailure = lastFailure
    self.runGeneration = runGeneration
    self.registeredAt = registeredAt
  }

  /// 签名地址已经失效:仍待清理、有登记时间且已过 `signedURLLifetime`。
  public func isExpired(signedURLLifetime: TimeInterval, now: Date) -> Bool {
    guard state == .pending, let registeredAt else { return false }
    return now >= registeredAt.addingTimeInterval(signedURLLifetime)
  }

  public func refers(to object: StoredObject) -> Bool {
    identifier == object.identifier && objectURL == object.objectURL
  }

  /// 桶名或容器名,给会议页提示说「还在哪个存储里」。R2、Azure 的桶在路径第一段;
  /// 火山 TOS 的桶在主机名第一段(此时路径就是对象名)。
  public var storageLocationName: String {
    let path = objectURL.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    let name = identifier.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    if path == name {
      return objectURL.host?.split(separator: ".").first.map(String.init) ?? ""
    }
    return path.split(separator: "/").first.map(String.init) ?? ""
  }
}

/// 一次云端临时录音清理要核对的对象与所属轮次:发删除前与写回结果时都要比对账本里的 `runGeneration`,
/// 防止上一轮的延迟删除或回执误伤新一轮向同地址重传的录音。
public struct PostMeetingRemoteCleanupTarget: Equatable, Sendable {
  public let object: StoredObject
  public let runGeneration: Int?
  /// 非 nil 时(票 06 过期删除),发删除前与写回结果时还要求账本条目的 `registeredAt` 与它相同:
  /// 同一代次重新登记(签名)后,旧目标不得再删。nil = 不核对登记时间(其它清理路径)。
  public let requiredRegisteredAt: Date?

  public init(object: StoredObject, runGeneration: Int?, requiredRegisteredAt: Date? = nil) {
    self.object = object
    self.runGeneration = runGeneration
    self.requiredRegisteredAt = requiredRegisteredAt
  }

  public init(entry: PostMeetingRemoteObject, requiringRegisteredAt: Bool = false) {
    self.object = StoredObject(identifier: entry.identifier, objectURL: entry.objectURL)
    self.runGeneration = entry.runGeneration
    self.requiredRegisteredAt = requiringRegisteredAt ? entry.registeredAt : nil
  }

  /// 账本条目仍是发删时的那一条:同址、同代次,要求时登记时间也相同。
  public func matches(_ entry: PostMeetingRemoteObject) -> Bool {
    entry.refers(to: object) && entry.runGeneration == runGeneration
      && (requiredRegisteredAt == nil || entry.registeredAt == requiredRegisteredAt)
  }
}

/// 一笔已经发出、还没确认火山受没受理的精转提交(票 27)。提交请求发出**之前**写入,
/// 拿到受理响应(或事后查到任务)才删;进程死在提交中、提交超时或断线时留在盘上。
/// 有它的会议启动时先按原 request_id 查,不直接判「从未提交」整场重跑。
/// 旧版本 App 解码忽略这个键(见 `postMeetingPendingSubmissions`)。
public struct PostMeetingPendingSubmission: Codable, Equatable, Sendable {
  public let source: AudioSource
  /// 提交用的任务身份;日语、韩语会议是第一笔提交前就落盘的整串组合身份。
  public let requestID: String
  /// 提交请求发出的墙上时间。宽限从这里算:火山侧时间在电脑睡眠时照样走。
  public let sentAt: Date
  /// 提交时用的模型(火山资源 ID)。用户之后切了模型,仍按它去查原任务。
  public let model: String

  public init(source: AudioSource, requestID: String, sentAt: Date, model: String) {
    self.source = source
    self.requestID = requestID
    self.sentAt = sentAt
    self.model = model
  }
}

/// 已提交精转任务的稳定身份。F 单后的正常形态只有一条 system job（单文件立体声）；
/// 历史双单声道兜底会同时留下 microphone/system 两条。恢复逻辑只消费这份统一投影，
/// 不假设一场会议固定有几单。
public struct PostMeetingRecoveryJob: Equatable, Hashable, Sendable {
  public let source: AudioSource
  public let requestID: String

  public init(source: AudioSource, requestID: String) {
    self.source = source
    self.requestID = requestID
  }
}

/// 主产物已成功、但某份附加产物没生成出来。
/// 整场 status 仍为 `completed`;失败只挂可重试的局部记录,不推翻会议状态。
/// 刻意不给 `MeetingStatus` 加新 case——String 枚举加值会让旧版本解码整份 meeting.json 失败。
/// `artifact` 用固定字符串取值(短期不扩张),避免嵌套 String 枚举加值带来的解码风险。
public struct PartialArtifactFailure: Codable, Equatable, Sendable {
  /// 英文版纪要(`minutes-en.md`)。当前唯一附加产物取值。
  public static let englishMinutes = "englishMinutes"

  /// 哪份产物没生成出来。当前固定取值见 `englishMinutes`。
  public let artifact: String
  /// 人话失败原因(可展示在纪要页提示条)。
  public let detail: String
  public let failedAt: Date

  public init(
    artifact: String,
    detail: String,
    failedAt: Date = Date()
  ) {
    self.artifact = artifact
    self.detail = detail
    self.failedAt = failedAt
  }

  /// 纪要页提示条共用同一句用户话术。
  public var displayDescription: String {
    switch artifact {
    case Self.englishMinutes:
      return "英文版纪要未生成：\(detail)"
    default:
      return "附加产物未生成：\(detail)"
    }
  }
}

/// 单路采集失败的定性记录(08-05 事故:system 路死、mic 路完好,整场却被标 failed,
/// 会后流水线不跑)。存在本字段即"部分完成":整场 status 仍为 `completed`,
/// 会后流水线照常放行;两路全失败才是 `failed`,此时不写本字段。
/// 刻意不给 `MeetingStatus` 加新 case——String 枚举加值会让旧版本解码整份 meeting.json 失败。
public struct CaptureLegFailure: Codable, Equatable, Sendable {
  public enum Leg: String, Codable, Sendable {
    case microphone
    case systemAudio
  }

  public let leg: Leg
  /// 会议开始后第几秒首次失败;nil = 无法确定(如错误到 stop 阶段才暴露)。
  public let firstFailureSecondsIntoMeeting: Double?
  public let message: String

  public init(
    leg: Leg,
    firstFailureSecondsIntoMeeting: Double?,
    message: String
  ) {
    self.leg = leg
    self.firstFailureSecondsIntoMeeting = firstFailureSecondsIntoMeeting
    self.message = message
  }

  /// 缺失一路的用户话术;黄条、会议库与速记纪要共用同一套词,不各说各话
  /// (capture-source-exit 已批文字稿:路名统一「麦克风」「系统声音」)。
  public var legDisplayName: String { CaptureGapSummary.shortLegName(leg) }

  /// 缺失起点的 mm:ss(超一小时为 h:mm:ss);无法确定起点时为 nil。
  public var firstFailureTimecode: String? {
    Self.timecode(secondsIntoMeeting: firstFailureSecondsIntoMeeting)
  }

  /// 会议内秒数 → mm:ss(超一小时 h:mm:ss)。partial 结算横幅与会中 legHealth
  /// 横幅共用同一换算(文案口径一致红线);无效输入为 nil,不编造时刻。
  public static func timecode(secondsIntoMeeting seconds: Double?) -> String? {
    guard
      let seconds,
      seconds.isFinite,
      seconds >= 0
    else {
      return nil
    }
    let total = Int(seconds.rounded())
    let hours = total / 3_600
    let minutes = (total % 3_600) / 60
    let remainder = total % 60
    if hours > 0 {
      return String(format: "%d:%02d:%02d", hours, minutes, remainder)
    }
    return String(format: "%02d:%02d", minutes, remainder)
  }

  /// "哪路自何时起没录到"的一句话(已批 L2,与没恢复的中断同一句);起点未知时不编造时刻,
  /// 只说有一段没录到(第二轮批)。
  public var missingDescription: String {
    if let timecode = firstFailureTimecode {
      return "\(legDisplayName)从会议进行到 \(timecode) 起没录到"
    }
    return "\(legDisplayName)有一段没录到"
  }
}

/// 自动重建额度耗尽后的一段采集中断。它与 `CaptureLegFailure` 分开：
/// failure 表示 stop 阶段暴露的路级错误；interruption 表示看门狗曾确认该路停摆，
/// 即使稍后恢复也要留下可审计记录。旧档案缺字段即 nil，无迁移。
public struct CaptureInterruption: Codable, Equatable, Sendable {
  public static let rebuildExhaustedReason = "rebuildExhausted"

  public let leg: CaptureLegFailure.Leg
  /// 看门狗最后一次确认该路正常推进的会议内秒数。
  public let lastGoodSecondsIntoMeeting: Double
  /// 重新观察到合格帧的会议内秒数；nil = 停止前未观测到恢复。
  public var recoveredSecondsIntoMeeting: Double?
  /// The source stopped outputting while capture was interrupted. Bounds the missing interval.
  public var sourceIdleAtSeconds: Double?
  var isOpen: Bool { recoveredSecondsIntoMeeting == nil && sourceIdleAtSeconds == nil }
  /// 使用稳定字符串而非封闭枚举，后续新增原因不会让旧版本整份解码失败。
  public let reason: String

  public init(
    leg: CaptureLegFailure.Leg,
    lastGoodSecondsIntoMeeting: Double,
    recoveredSecondsIntoMeeting: Double? = nil,
    reason: String = Self.rebuildExhaustedReason
  ) {
    self.leg = leg
    self.lastGoodSecondsIntoMeeting = lastGoodSecondsIntoMeeting
    self.recoveredSecondsIntoMeeting = recoveredSecondsIntoMeeting
    self.reason = reason
  }

  public var legDisplayName: String { CaptureGapSummary.shortLegName(leg) }

  public var lastGoodTimecode: String? {
    CaptureLegFailure.timecode(secondsIntoMeeting: lastGoodSecondsIntoMeeting)
  }

  public var recoveredTimecode: String? {
    CaptureLegFailure.timecode(secondsIntoMeeting: recoveredSecondsIntoMeeting)
  }

  /// 会议库悬停与速记纪要共用同一句(已批 L2),不把已恢复的缺口说成永久丢失。
  public var displayDescription: String {
    if let recoveredSecondsIntoMeeting {
      let start = lastGoodTimecode ?? "未知时刻"
      let end =
        CaptureLegFailure.timecode(
          secondsIntoMeeting: max(lastGoodSecondsIntoMeeting, recoveredSecondsIntoMeeting)
        ) ?? "未知时刻"
      return "\(legDisplayName)在会议进行到 \(start)–\(end) 时断过，已恢复"
    }
    guard let start = lastGoodTimecode else { return "\(legDisplayName)有一段没录到" }
    return "\(legDisplayName)从会议进行到 \(start) 起没录到"
  }
}

public struct MeetingCaptureLossStats: Codable, Equatable, Sendable {
  public let microphone: CaptureLossStats
  public let systemAudio: CaptureLossStats

  public init(
    microphone: CaptureLossStats,
    systemAudio: CaptureLossStats
  ) {
    self.microphone = microphone
    self.systemAudio = systemAudio
  }
}

/// 一次麦克风单路暂停在会议音频时间轴上的区间。
/// `end == nil` 表示录制仍在暂停；母带在此区间写等长静音。
public struct MicrophonePauseInterval: Codable, Equatable, Identifiable, Sendable {
  public let id: UUID
  public let start: TimeInterval
  public var end: TimeInterval?

  public init(
    id: UUID = UUID(),
    start: TimeInterval,
    end: TimeInterval? = nil
  ) {
    self.id = id
    self.start = start
    self.end = end
  }
}

/// 录音中的整场暂停:电脑睡眠(合盖)或用户主动暂停(`docs/features/sleep-pause/prd.md`「数据」、
/// `docs/features/manual-pause/prd.md`「一个暂停，两种原因」)。
/// `meetingTime` 是暂停发生时的会议时间轴秒数(= 母带位置,暂停段不进母带);
/// `sleptAt`/`resumedAt` 是墙钟(主动暂停的 `sleptAt` 就是暂停那一刻,键名沿用)。缺 `resumedAt`:
/// 录制中 = 正在暂停;已结束 = 在暂停中结束(`endedAt == sleptAt`)。落盘只归 `RecordingSession`,界面只读。
public struct SleepPause: Codable, Equatable, Identifiable, Sendable {
  /// 暂停原因。meeting.json 只给主动暂停写 `"cause": "manual"`;缺省 = 合盖,
  /// 合盖暂停的记录与旧档字节不变。仍用 `sleepPauses` 这个键:合盖暂停合入以后的旧版本
  /// 读到主动暂停时照样把它从时长、会中时刻里扣掉。
  public enum Cause: String, Sendable {
    case sleep
    case manual
  }

  public let id: UUID
  public let meetingTime: TimeInterval
  public let sleptAt: Date
  public var resumedAt: Date?
  public let cause: Cause

  public init(
    id: UUID = UUID(),
    meetingTime: TimeInterval,
    sleptAt: Date,
    resumedAt: Date? = nil,
    cause: Cause = .sleep
  ) {
    self.id = id
    self.meetingTime = meetingTime
    self.sleptAt = sleptAt
    self.resumedAt = resumedAt
    self.cause = cause
  }

  private enum CodingKeys: String, CodingKey {
    case id, meetingTime, sleptAt, resumedAt, cause
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    id = try container.decode(UUID.self, forKey: .id)
    meetingTime = try container.decode(TimeInterval.self, forKey: .meetingTime)
    sleptAt = try container.decode(Date.self, forKey: .sleptAt)
    resumedAt = try container.decodeIfPresent(Date.self, forKey: .resumedAt)
    // 认不出的原因按合盖读:多写一行注意行,不让整份 meeting.json 解码失败。
    cause =
      try container.decodeIfPresent(String.self, forKey: .cause).flatMap(Cause.init(rawValue:))
      ?? .sleep
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(id, forKey: .id)
    try container.encode(meetingTime, forKey: .meetingTime)
    try container.encode(sleptAt, forKey: .sleptAt)
    try container.encodeIfPresent(resumedAt, forKey: .resumedAt)
    if cause != .sleep { try container.encode(cause.rawValue, forKey: .cause) }
  }

  /// 「会议进行到」的秒数:墙钟经过时间减去落在 `startedAt...date` 里的全部暂停。
  /// 未闭合的暂停算到 `date` 为止,所以暂停中这个数停在暂停那一刻。
  public static func meetingElapsed(
    at date: Date, startedAt: Date, pauses: [SleepPause]
  ) -> TimeInterval {
    let wall = date.timeIntervalSince(startedAt)
    return max(0, wall - pausedDuration(from: startedAt, to: date, pauses: pauses))
  }

  /// 落在 `start...end` 里的暂停秒数;未闭合的暂停算到 `end` 为止。没有暂停时是 0,
  /// 调用方「墙钟差减去它」与改前的墙钟差逐位相同。
  public static func pausedDuration(
    from start: Date, to end: Date, pauses: [SleepPause]
  ) -> TimeInterval {
    pauses.reduce(0.0) { total, pause in
      let pauseStart = max(pause.sleptAt, start)
      let pauseEnd = min(pause.resumedAt ?? end, end)
      return total + max(0, pauseEnd.timeIntervalSince(pauseStart))
    }
  }
}

/// 一个权威转写说话人标签在两条录音来源上的有效发言时长。
/// 来源只作提示，不代表真人身份；UI 自行决定「本侧为主 / 远端为主 / 混合」阈值。
public struct SpeakerChannelStats: Codable, Equatable, Sendable {
  public let microphoneDurationSeconds: TimeInterval
  public let systemAudioDurationSeconds: TimeInterval

  public init(
    microphoneDurationSeconds: TimeInterval,
    systemAudioDurationSeconds: TimeInterval
  ) {
    self.microphoneDurationSeconds = microphoneDurationSeconds
    self.systemAudioDurationSeconds = systemAudioDurationSeconds
  }

  public var totalDurationSeconds: TimeInterval {
    microphoneDurationSeconds + systemAudioDurationSeconds
  }

  public var microphoneShare: Double? {
    guard totalDurationSeconds > 0 else { return nil }
    return microphoneDurationSeconds / totalDurationSeconds
  }
}

/// 去回声后的权威句级声学观测。按原始说话人标签分组写入 meeting.json，
/// 只供后续候选与呈现消费，不改变 transcript.md。
public struct SpeakerAcousticObservation: Codable, Equatable, Sendable {
  public let t0: TimeInterval
  public let t1: TimeInterval
  public let source: AudioSource
  public let volumeDB: Int?
  public let gender: SpeakerGender?

  public init(
    t0: TimeInterval,
    t1: TimeInterval,
    source: AudioSource,
    volumeDB: Int? = nil,
    gender: SpeakerGender? = nil
  ) {
    self.t0 = t0
    self.t1 = t1
    self.source = source
    self.volumeDB = volumeDB
    self.gender = gender
  }
}

public struct MeetingMetadata: Codable, Equatable, Identifiable, Sendable {
  public let id: UUID
  public var title: String
  public var startedAt: Date
  public var endedAt: Date?
  public var language: MeetingLanguage
  public var status: MeetingStatus
  public var providers: [RoleProviderBinding]
  public var cloudUsage: [CloudUsageRecord]
  public var finalized: Bool
  public var postMeetingFailureReason: String?
  public var postMeetingFailureLogID: String?
  /// 失败原因的闭合分类(B2,2026-10-08),只给会议页的处理建议用;旧档没有,按历史失败展示。
  public var postMeetingFailureCause: PostMeetingFailureCause?
  public var postMeetingFailedAt: Date?
  public var postMeetingMicrophoneRequestID: String?
  public var postMeetingSystemRequestID: String?
  public var postMeetingFailureAttempts: [PostMeetingFailureAttempt]?
  /// 本轮精转任务提交成功的时刻(08-13 可观测单 R2/R3)。nil 的语义按新旧档区分:
  /// `postMeetingStageHistory` 非空 = 新档,nil 即「request_id 已落盘但从未提交成功」,
  /// 启动恢复可安全重走上传+提交;`postMeetingStageHistory` 为 nil = 旧档
  /// (request_id 落盘晚于 submit 的年代),必须当作已提交,只许 query。
  public var postMeetingSubmittedAt: Date?
  /// 精转阶段迁移史(08-13 可观测单 R2):事后可还原整条时间线,成功后长期保留。
  /// 旧档案缺字段解码为 nil。
  public var postMeetingStageHistory: [PostMeetingStageEvent]?
  /// 会后上传到对象存储的临时音频账本(2026-12-03 #257)。上传前记一笔「待清理」,原存储确认删掉
  /// (删除成功或不存在)才改「已删除」;重新精转不清。清理只凭它:不靠本地录音时长,也不靠当前存储配置。
  /// nil = 旧档(升级前上传)或从没上传过。
  public var postMeetingRemoteObjects: [PostMeetingRemoteObject]?
  /// 本场最近一次发起会后精转的代次(remote-audio-cleanup-timing 票 02),单调递增、重转不清。
  /// nil = 升级前旧档或尚未发起带代次的精转。
  public var postMeetingRunGeneration: Int?
  public var postMeetingRunIntent: String? = nil
  /// A full rerun accepted before its new generation is written. The previous run still owns its metadata.
  var cloudRerunAdmitted: CloudRerunAdmission? = nil
  var minutesInputFingerprints: [String: MinutesInputFingerprint]? = nil

  static let transcriptOnlyRunIntent = "transcriptOnly"
  /// 已发出、还没确认受理的精转提交(票 27)。nil = 没有(旧档、从没提交或都已确认)。
  /// 旧版本 App 读到时忽略这个键:同一场会议的阶段史末尾是 `submitting`、没有 submittedAt,
  /// 旧版本照它自己的规则判「从未提交」整场重跑(多花一笔,和改动前一样),不会崩、不丢会议。
  public var postMeetingPendingSubmissions: [PostMeetingPendingSubmission]? = nil
  /// 用户在会议页点过「知道了」，本场不再显示云端临时录音清理提示（2026-12-04 票 03）。
  /// 账本 `postMeetingRemoteObjects` 里的待清理记录保留，以后切回原存储仍能自动删。
  /// 旧档案缺字段解码为 nil；未点过保持 nil，不往旧 meeting.json 里写新键；旧版本 App 解码忽略未知键。
  public var remoteAudioCleanupNoticeDismissed: Bool?
  public var speakerNames: [String: String]?
  /// 单段说话人更正(N2):键 = `TranscriptSpeakerNaming.overrideKey`(时间戳 + 行序),
  /// 值 = 这一段真正的说话人。全局改名覆盖不了「分错人」的段落,用户实测约 40% 的
  /// 更正工作卡在这里。旧配置没有这个字段,故保持 Optional 以便无迁移读取。
  public var speakerOverrides: [String: String]?
  /// 被用户点「不是」拒绝的认名建议(08-17 #7),元素 = `"<label>|<name>"`。
  /// 拒绝只作用于本场会议(不同会议证据独立,跨场同名建议照出)。
  /// 旧档案缺字段解码为 nil;空集不写出(nil),无迁移。
  public var dismissedSpeakerSuggestions: [String]?
  /// 权威转写标签在麦克风/系统声上的发言时长；重新精转时整表覆盖。
  /// nil = 旧会议或本轮没有可统计的有效段落。
  public var speakerChannelStats: [String: SpeakerChannelStats]?
  /// 去回声后的句级音量/性别观测；键与 transcript.md 的原始说话人标签同源。
  /// nil = 旧会议或供应商未返回可用观测。
  public var speakerAcousticObservations: [String: [SpeakerAcousticObservation]]?
  /// 不进入总结与纪要的会议时间段。nil = 没有排除；旧档案无需迁移。
  public var excludedRanges: [ExcludedRange]?
  /// 整人排除使用权威转写里的原始说话人标签，不使用呈现层改名。
  public var excludedSpeakers: [String]?
  public var batchLanguageDecision: BatchLanguageDecision?
  /// 麦克风单路暂停区间；nil = 旧会议或本场从未暂停。
  public var microphonePauseIntervals: [MicrophonePauseInterval]?
  /// 录音中电脑睡眠的整场暂停；nil = 旧会议或本场没有睡眠暂停。旧版本解码忽略这个键。
  public var sleepPauses: [SleepPause]?
  public var captureLossStats: MeetingCaptureLossStats?
  public var liveEchoCancellation: LiveEchoCancellationStatistics?
  /// 单路采集失败清单(部分完成语义)。旧档案缺字段解码为 nil = 无路级失败。
  public var captureLegFailures: [CaptureLegFailure]?
  /// 会中出过的问题(会中总结、本地速记、麦克风静音、系统声音),散会时按类别加原因合并写入。
  public var inMeetingFailures: [InMeetingFailureRecord]?
  /// 自动重建额度耗尽后确认过的中断区间；恢复后仍保留历史。nil = 无此类中断。
  public var captureInterruptions: [CaptureInterruption]?
  /// 本场系统声的录制范围（全局，或只录某个 App 家族）。nil = 旧档案或导入的录音，无迁移。
  public var systemAudioScope: SystemAudioScopeRecord?
  /// 主产物已成功、但某份附加产物没生成出来。nil = 没有局部缺失。
  /// 旧档案缺字段解码为 nil,与「没有局部缺失」语义一致,无需迁移。
  public var partialArtifactFailures: [PartialArtifactFailure]?
  /// 纪要 LLM 调用失败留痕(08-20 传输韧性单 R2):每跳一条、只追加不清理。
  /// nil = 旧档或从未失败;旧档案缺字段解码为 nil,零迁移。
  public var minutesFailureAttempts: [MinutesFailureAttempt]?
  /// 还没有纪要可看时，最近一次单独生成纪要失败的原因。有纪要写盘、重新精转或换了新转写就清掉。
  /// 不改整场状态。旧档案缺字段解码为 nil，nil 不写出，无迁移。
  public internal(set) var minutesFailure: MinutesFailure? = nil
  /// 外部导入的录音。true = 导入;nil/false = 本机录制。
  /// Optional,不得用 MeetingStatus 新 case(String 枚举加值会让旧版本整份解码失败)。
  public var importedRecording: Bool?
  /// 导入标题的来源。未记录来源的旧会议仍按默认标题判断。
  enum ImportTitleSource: String, Codable, Sendable {
    case filename, blank, manual, suggested

    // 新版本可能增加来源。仍要能读到这场会议，且不能自动覆盖不明来源的标题。
    init(from decoder: Decoder) throws {
      let value = try decoder.singleValueContainer()
      self = (try? value.decode(String.self)).flatMap(Self.init(rawValue:)) ?? .manual
    }
  }
  var importTitleSource: ImportTitleSource?
  var acceptsSuggestedTitle: Bool {
    switch importTitleSource {
    case .filename, .blank: true
    case .manual, .suggested: false
    case nil: title.trimmingCharacters(in: .whitespacesAndNewlines) == "会议"
    }
  }

  package var localOfflinePending: LocalOfflinePending? = nil
  public internal(set) var localOfflineInterruptions: Int? = nil
  /// 本机导入上次跑完未识别出字。成功发布或换稿时清除，旧文件没有此键。
  public internal(set) var localOfflineNoWords: Bool? = nil
  public var localOfflineNeedsManualRetry: Bool {
    localOfflinePending == nil && (localOfflineInterruptions ?? 0) >= 2
      && (transcriptSource == nil || transcriptSource?.kind == TranscriptSource.localOffline || transcriptSource?.kind == TranscriptSource.liveTranscript)
  }
  /// 导入源真实容器/格式(火山 `audio.format` 透传用)。nil = 按 m4a 处理(本机录制)。
  public var importedAudioFormat: String?
  /// 客户标签(08-17 R-b 数据层):用户手填的自由字符串,同名即同组,不做词表。
  /// 模式抄 `speakerNames`:可选、trim 与空归 nil 收在 `MeetingStore.updateTags`、
  /// nil 不写出——旧 meeting.json round-trip 不长出新键,旧档案缺字段解码为 nil。
  public var client: String?
  /// 项目标签,规格同 `client`。
  public var project: String?
  /// 会议页右栏「我要做什么」里勾掉的待办(owner 2026-09-22)。元素是 `SummaryActionItem.completionKey`:
  /// 纪要重新生成后同一句话仍是勾掉的,措辞变了就回到没勾。nil = 没勾过;全部取消写回 nil,
  /// 旧档案缺字段解码为 nil,无迁移。只存在 meeting.json,纪要文件一个字节都不碰。
  public var completedActionItems: [String]?
  /// 本场会中速记实际用的引擎(Pro 模式 PR-08),散会时与终态一起写入。nil = 旧会议、导入录音或没开会中速记;
  /// 旧档案缺字段解码为 nil,无迁移。不放进 `cloudUsage`(那会算进用量与费用)。
  public var liveTranscriber: LiveTranscriberRecord?
  /// 只有成功写入说话人时间线才有摘要。区间和编号以旁路文件为准。
  public var speakerDiarization: SpeakerDiarizationSummary?
  /// Publication evidence for the current transcript. Older archives omit this key.
  public var transcriptSource: TranscriptSource? = nil

  public init(
    id: UUID = UUID(),
    title: String,
    startedAt: Date = Date(),
    endedAt: Date? = nil,
    language: MeetingLanguage,
    status: MeetingStatus = .recording,
    providers: [RoleProviderBinding],
    cloudUsage: [CloudUsageRecord] = [],
    finalized: Bool = false,
    postMeetingFailureReason: String? = nil,
    postMeetingFailureLogID: String? = nil,
    postMeetingFailureCause: PostMeetingFailureCause? = nil,
    postMeetingFailedAt: Date? = nil,
    postMeetingMicrophoneRequestID: String? = nil,
    postMeetingSystemRequestID: String? = nil,
    postMeetingFailureAttempts: [PostMeetingFailureAttempt]? = nil,
    postMeetingSubmittedAt: Date? = nil,
    postMeetingStageHistory: [PostMeetingStageEvent]? = nil,
    postMeetingRunGeneration: Int? = nil,
    remoteAudioCleanupNoticeDismissed: Bool? = nil,
    speakerNames: [String: String]? = nil,
    speakerOverrides: [String: String]? = nil,
    dismissedSpeakerSuggestions: [String]? = nil,
    speakerChannelStats: [String: SpeakerChannelStats]? = nil,
    speakerAcousticObservations: [String: [SpeakerAcousticObservation]]? = nil,
    excludedRanges: [ExcludedRange]? = nil,
    excludedSpeakers: [String]? = nil,
    batchLanguageDecision: BatchLanguageDecision? = nil,
    microphonePauseIntervals: [MicrophonePauseInterval]? = nil,
    sleepPauses: [SleepPause]? = nil,
    captureLossStats: MeetingCaptureLossStats? = nil,
    captureLegFailures: [CaptureLegFailure]? = nil,
    inMeetingFailures: [InMeetingFailureRecord]? = nil,
    captureInterruptions: [CaptureInterruption]? = nil,
    systemAudioScope: SystemAudioScopeRecord? = nil,
    partialArtifactFailures: [PartialArtifactFailure]? = nil,
    minutesFailureAttempts: [MinutesFailureAttempt]? = nil,
    importedRecording: Bool? = nil,
    importedAudioFormat: String? = nil,
    client: String? = nil,
    project: String? = nil,
    completedActionItems: [String]? = nil,
    liveTranscriber: LiveTranscriberRecord? = nil
  ) {
    self.id = id
    self.title = title
    self.startedAt = startedAt
    self.endedAt = endedAt
    self.language = language
    self.status = status
    self.providers = providers
    self.cloudUsage = cloudUsage
    self.finalized = finalized
    self.postMeetingFailureReason = postMeetingFailureReason
    self.postMeetingFailureLogID = postMeetingFailureLogID
    self.postMeetingFailureCause = postMeetingFailureCause
    self.postMeetingFailedAt = postMeetingFailedAt
    self.postMeetingMicrophoneRequestID = postMeetingMicrophoneRequestID
    self.postMeetingSystemRequestID = postMeetingSystemRequestID
    self.postMeetingFailureAttempts = postMeetingFailureAttempts
    self.postMeetingSubmittedAt = postMeetingSubmittedAt
    self.postMeetingStageHistory = postMeetingStageHistory
    self.postMeetingRunGeneration = postMeetingRunGeneration
    self.remoteAudioCleanupNoticeDismissed = remoteAudioCleanupNoticeDismissed
    self.speakerNames = speakerNames
    self.speakerOverrides = speakerOverrides
    self.dismissedSpeakerSuggestions = dismissedSpeakerSuggestions
    self.speakerChannelStats = speakerChannelStats
    self.speakerAcousticObservations = speakerAcousticObservations
    self.excludedRanges = excludedRanges
    self.excludedSpeakers = excludedSpeakers
    self.batchLanguageDecision = batchLanguageDecision
    self.microphonePauseIntervals = microphonePauseIntervals
    self.sleepPauses = sleepPauses
    self.captureLossStats = captureLossStats
    self.captureLegFailures = captureLegFailures
    self.inMeetingFailures = inMeetingFailures
    self.captureInterruptions = captureInterruptions
    self.systemAudioScope = systemAudioScope
    self.partialArtifactFailures = partialArtifactFailures
    self.minutesFailureAttempts = minutesFailureAttempts
    self.importedRecording = importedRecording
    self.importedAudioFormat = importedAudioFormat
    self.client = client
    self.project = project
    self.completedActionItems = completedActionItems
    self.liveTranscriber = liveTranscriber
  }

  /// 录音时长:`endedAt - startedAt - 全部睡眠暂停`,与母带、转写、计费同轴。未结束为 nil。
  public var recordedDuration: TimeInterval? {
    guard let endedAt else { return nil }
    return SleepPause.meetingElapsed(at: endedAt, startedAt: startedAt, pauses: sleepPauses ?? [])
  }

  /// 「处理信息」里「会中速记」一行:只读本场记录,不用当前设置补;nil 时界面写「暂无用量记录」。
  public var liveTranscriberDisplayName: String? {
    liveTranscriber?.displayName
  }

  /// 本场最后一次实际提交的精转模型。设置快照只代表开会时的配置，不能替代用量事实；
  /// 重新精转追加新记录后，这个投影会自然指向新模型。
  public var latestBatchASRModelDisplayName: String? {
    cloudUsage
      .filter { $0.role == .batchASR }
      .max { $0.timestamp < $1.timestamp }
      .map { ASRModelNaming.displayName(for: $0.model) }
  }

  /// 本场最后一次实际生成纪要所用的 LLM 模型。只认用量事实，不读设置快照；
  /// LLM 模型名本身可读，原样展示，不做供应商相关映射。
  public var latestMinutesLLMModelName: String? {
    cloudUsage
      .filter { $0.role == .minutesLLM && $0.purpose != NoteVision.Purpose.summary.rawValue }
      .max { $0.timestamp < $1.timestamp }?
      .model
  }

  /// 把 F 单单任务与历史双任务统一成有序 jobs；空白 ID 不参与恢复。
  public var postMeetingRecoveryJobs: [PostMeetingRecoveryJob] {
    var jobs: [PostMeetingRecoveryJob] = []
    if let requestID = Self.nonEmptyRequestID(postMeetingMicrophoneRequestID) {
      jobs.append(PostMeetingRecoveryJob(source: .me, requestID: requestID))
    }
    if let requestID = Self.nonEmptyRequestID(postMeetingSystemRequestID) {
      jobs.append(PostMeetingRecoveryJob(source: .others, requestID: requestID))
    }
    return jobs
  }

  /// 有没有做过会后处理的痕迹，只看原始字段。按当前任务号过滤的待核和失败，缺号或号不符时是空的，不能拿来判断。
  /// 散会只有一项都没有，才按默认方式建一单（转写方式票 22）。会中总结的用量和速记占位不算。
  var hasPostMeetingTrace: Bool {
    finalized || cloudRerunAdmitted != nil || transcriptSource != nil
      || postMeetingMicrophoneRequestID != nil || postMeetingSystemRequestID != nil
      || postMeetingRunGeneration != nil || postMeetingRunIntent != nil || postMeetingSubmittedAt != nil
      || postMeetingStageHistory?.isEmpty == false || postMeetingPendingSubmissions?.isEmpty == false
      || postMeetingFailureAttempts?.isEmpty == false || postMeetingRemoteObjects?.isEmpty == false
      || postMeetingFailureReason != nil || postMeetingFailedAt != nil
      || cloudUsage.contains { $0.role == .batchASR }
  }

  func isCurrentJob(_ requestID: String?, source: AudioSource) -> Bool {
    func primary(_ id: String?) -> String? { id.map { BatchCompositeJobID.parse($0)?.primary ?? $0 } }
    return primary(postMeetingRecoveryJobs.first { $0.source == source }?.requestID) == primary(requestID)
  }

  /// 提交以后才会写的阶段。
  private static let acceptedStages: Set<String> = [
    "submitted", "submitConfirmed", "vendorQueued", "vendorProcessing", "resultReceived", "writingTranscript",
    "cleaningRemote", "done", "automaticMinutesAttempted",
  ]

  /// 阶段里有本版本和旧版本都没写过的（转写方式票 22 第 4 行）。新版本写下的事实这里看不懂，不能凭旧批准补交。
  var hasUnknownPostMeetingStage: Bool {
    postMeetingStagesAfterSubmit.contains { !Self.acceptedStages.contains($0.stage) }
  }

  /// 受理以后才会写的阶段，和这个版本不认识的。
  var postMeetingStagesAfterSubmit: [PostMeetingStageEvent] {
    (postMeetingStageHistory ?? []).filter { $0.stage != "failed" && !Self.preSubmitStages.contains($0.stage) }
  }

  /// 说不清待核的是哪一单：同一路有两条，或和那一路的任务号对不上。只看原始字段。
  var hasAmbiguousPendingSubmission: Bool {
    let pending = postMeetingPendingSubmissions ?? []
    let jobs = Set(postMeetingRecoveryJobs)
    return Set(pending.map(\.source)).count != pending.count
      || pending.contains { !jobs.contains(.init(source: $0.source, requestID: $0.requestID)) }
  }

  /// 全都还待核，却有受理过的痕迹。一路已受理、一路待核是正常的双路。
  var hasPendingSubmissionWithReceipt: Bool {
    guard let pending = postMeetingPendingSubmissions, !pending.isEmpty, pending.count >= postMeetingRecoveryJobs.count
    else { return false }
    return postMeetingSubmittedAt != nil
      || postMeetingStageHistory?.contains { Self.acceptedStages.contains($0.stage) } == true
  }

  /// 精转用量按 request_id 只记一次。
  mutating func appendBatchUsageIfAbsent(_ usage: CloudUsageRecord, passes: Int) {
    if let requestID = usage.requestID,
      cloudUsage.contains(where: { $0.role == .batchASR && $0.requestID == requestID })
    {
      return
    }
    for _ in 0..<max(1, passes) {
      var record = CloudUsageRecord(
        role: usage.role, provider: usage.provider, model: usage.model,
        audioDurationSeconds: usage.audioDurationSeconds)
      record.requestID = usage.requestID
      cloudUsage.append(record)
    }
  }

  /// 本地启动标记与 processing 状态一起落盘，重启也不会被视为待提交的云端任务。
  package var startedFromLiveTranscript: Bool {
    postMeetingStageHistory?.first.map {
      $0.stage == "processingStarted" && $0.detail == TranscriptSource.liveTranscript
    } == true
  }

  var startedFromLocalTranscript: Bool {
    startedFromLiveTranscript || postMeetingStageHistory?.first.map {
      $0.stage == "processingStarted" && $0.detail == TranscriptSource.localOffline
    } == true
  }

  /// 已准入的云端重转，或已进入云端提交前阶段，仍可能需要从母带恢复。
  var hasCloudRunAwaitingFirstRequest: Bool {
    guard status != .recording else { return false }
    if cloudRerunAdmitted != nil { return true }
    guard postMeetingRecoveryJobs.isEmpty, hasNeverSubmittedPostMeetingJob else { return false }
    if postMeetingStageHistory?.first?.stage == "cloudRerunAdmitted" { return true }
    return status != .completed && postMeetingRunGeneration != nil
      && postMeetingStageHistory?.contains { $0.stage != "failed" } == true
  }

  /// 「从未提交成功」判定(08-13 可观测单 D3)。为 true 时启动恢复可安全重走上传+提交
  /// (火山侧从未计费);为 false 时只许 query 原任务。三层判据,逐层保守:
  /// - `postMeetingSubmittedAt` 非空 = 确证已提交 → false;
  /// - 阶段史为 nil = 旧档(request_id 落盘晚于 submit 的年代)→ 必须当已提交 → false;
  /// - 阶段史只含提交前阶段(processingStarted/systemAudioRestoration/composing/micEchoCancellation/
  ///   uploading/submitting,以及 1.2.1 本地回声副本留下的 echoReductionInputComposed/
  ///   echoReductionFallback,忽略 failed)才判从未提交。systemAudioRestoration 是精转前还原
  ///   系统声(写在上传之前);漏掉它,还原后、提交前中断的会议会被当成已提交。那两个阶段名现在不再写入,只为旧档判定保留:删掉它们,1.2.1 在合成窗口里
  ///   中断的会议会被当成已提交,只去续查一个火山从没收到过的任务。
  ///   **不能只看「有史 + 无 submittedAt」**:续查(resume)
  ///   会写入 vendorQueued/resultReceived 等阶段却从不写 submittedAt,那种史意味着
  ///   任务确实在火山侧存在过,误判成未提交会自动重新 submit——重复计费。
  public var hasNeverSubmittedPostMeetingJob: Bool {
    guard
      !hasUncertainPostMeetingSubmission,
      postMeetingSubmittedAt == nil,
      let history = postMeetingStageHistory,
      !startedFromLocalTranscript
    else {
      return false
    }
    return history.map(\.stage)
      .filter { $0 != "failed" }
      .allSatisfy { Self.preSubmitStages.contains($0) }
  }

  private static let preSubmitStages: Set<String> = [
    "cloudRerunAdmitted", "processingStarted", "systemAudioRestoration", "composing", "micEchoCancellation",
    "uploading", "submitting",
    // 票 27:提交结果不明(记录还在时先被 `hasUncertainPostMeetingSubmission` 拦下)、火山明确拒绝。
    "submitUncertain", "submitRejected",
    // 1.2.1 遗留:不再写入,只为旧档判定保留。
    "echoReductionInputComposed", "echoReductionFallback",
  ]

  /// 当前任务里还有已发出、没确认受理的提交(票 27)。启动恢复先按原 request_id 查,
  /// 查到才续查,宽限后连续查无此任务才整场重跑(沿用原 request_id)。
  public var uncertainPostMeetingSubmissions: [PostMeetingPendingSubmission] {
    let jobs = Set(postMeetingRecoveryJobs)
    return (postMeetingPendingSubmissions ?? []).filter {
      jobs.contains(PostMeetingRecoveryJob(source: $0.source, requestID: $0.requestID))
    }
  }

  public var hasUncertainPostMeetingSubmission: Bool {
    !uncertainPostMeetingSubmissions.isEmpty
  }

  /// 当前 request_id 已经拿到供应商终态失败；下次启动不能再把它当 pending 自动续查，
  /// 应保留失败横幅与用户主动「重新精转」入口。
  public var hasTerminalFailureForCurrentPostMeetingJobs: Bool {
    let failedJobs = Set(
      (postMeetingFailureAttempts ?? []).map {
        PostMeetingRecoveryJob(source: $0.source, requestID: $0.requestID)
      }
    )
    return postMeetingRecoveryJobs.contains { failedJobs.contains($0) }
  }

  package var hasRecoverablePostMeetingJobs: Bool {
    !startedFromLocalTranscript && !finalized && status != .recording && status != .completed
      && !postMeetingRecoveryJobs.isEmpty && !hasTerminalFailureForCurrentPostMeetingJobs
  }

  package var mayHaveUnfinishedCloudTranscription: Bool {
    (!finalized && hasCloudRunAwaitingFirstRequest) || hasRecoverablePostMeetingJobs
  }

  /// 升级前(≤1.8.1)的会议:没有来源记录,当前任务号的转写由 1.8.1 发布成功,之后才以失败结束
  /// (恢复时的纪要失败)。转写这一步已完成,不是「旧稿 + 云端未完」。三条都要成立,拿不准就不命中:
  /// - 没有来源记录。本版本发布成功就写来源;`writingTranscript`(发布成功后才记,PR #395)和
  ///   `cleaningRemote`(只在发布之后记)在本版本都意味着来源已写上。所以来源为空时,阶段史里的这两个
  ///   阶段都是 ≤1.8.1 写的。
  /// - 状态 `failed`。中途退出(`interrupted`)不放行。
  /// - 最后一个 `writingTranscript` 之后有 `cleaningRemote`。1.8.1 的 run 与 resume 都是先记
  ///   `writingTranscript`、再提交正文、提交成功后才走到删云端临时录音并记 `cleaningRemote`;提交失败或崩溃
  ///   时后面没有它。本版本续查不清阶段史,只会在后面接 `vendorQueued`、`resultReceived`、`failed` 这类阶段,
  ///   不会补出 `cleaningRemote`。阶段表与逐行检查见 PR #395 描述「旧会议判据逐行表」。
  /// 账本里没有要删的对象、因而没记 `cleaningRemote` 的旧会议不放行,保持原行为。不用正文修改时间判:
  /// 同步盘、备份恢复和手改正文都会把它改新。
  package var legacyRunFailedAfterTranscript: Bool {
    guard transcriptSource == nil, status == .failed, let history = postMeetingStageHistory,
      let written = history.lastIndex(where: { $0.stage == "writingTranscript" })
    else { return false }
    return history[history.index(after: written)...].contains { $0.stage == "cleaningRemote" }
  }

  /// 只读旧档，本版本不再写这个阶段：旧版续查会自动生成纪要并记下试过。转写已发布、那次纪要失败的旧会议
  /// 靠它不再续查、照常清云端录音，本地录音到期可删。
  var hasAttemptedAutomaticMinutes: Bool {
    postMeetingStageHistory?.contains { $0.stage == "automaticMinutesAttempted" } == true
  }

  /// 两路都没存全时，录音收尾也写 `failed`。一次会后处理都没跑过的，这个状态只说录音，不是转写失败；
  /// 会议库按「录完、还没转写」显示(recording-disk-safety 票 02)。
  public var statusForLibrary: MeetingStatus {
    status == .failed && neverProcessed ? .completed : status
  }

  private var neverProcessed: Bool {
    postMeetingFailureReason == nil && postMeetingFailedAt == nil && transcriptSource == nil
      && postMeetingStageHistory?.isEmpty != false && postMeetingFailureAttempts?.isEmpty != false
      && postMeetingRecoveryJobs.isEmpty
  }

  /// 导入后还没转写过。导入落盘时状态就是 `interrupted`，和真的中断过要分开说。
  package var isUntouchedImport: Bool {
    importedRecording == true && status == .interrupted && neverProcessed
      && postMeetingRunGeneration == nil && cloudRerunAdmitted == nil && localOfflineInterruptions == nil
  }

  /// 精转最终失败(票 06):会后处理失败,且 App 不会再自动续查——当前任务号已有供应商终态失败,
  /// 或本轮根本没有落盘的任务号(提交前就失败,火山不可能在读本轮对象)。有任务号、没有终态失败的
  /// 失败会议是「中断待续查」,不算(启动续查仍会去查它)。
  public var hasFinalPostMeetingFailure: Bool {
    status == .failed
      && (postMeetingRecoveryJobs.isEmpty || hasTerminalFailureForCurrentPostMeetingJobs)
  }

  /// 新一轮全量重跑的起点清理:任务身份、提交时刻与阶段史从零记。
  /// **不清 `postMeetingFailureAttempts`**(08-13 可观测单 R2):失败任务照样计费,
  /// attempts 是长期对账账本;重跑生成新 request_id 后旧 attempt 自然不再匹配当前 jobs,
  /// 不会挡住任何自动续查。
  public mutating func clearPostMeetingDiagnostics() {
    postMeetingFailureReason = nil
    postMeetingFailureLogID = nil
    postMeetingFailureCause = nil
    postMeetingFailedAt = nil
    postMeetingMicrophoneRequestID = nil
    postMeetingSystemRequestID = nil
    postMeetingSubmittedAt = nil
    postMeetingStageHistory = nil
    // 沿用原号补交的那几路由 `beginPostMeetingProcessing` 放回来，留到新的提交登记（转写方式票 22）。
    postMeetingPendingSubmissions = nil
    // 全量重跑会后处理时一并清掉局部缺失提示;附加产物重试成功只清对应条目。
    partialArtifactFailures = nil
    minutesFailure = nil
    remoteAudioCleanupNoticeDismissed = nil
  }

  /// 精转成功收尾时的清理(08-13 可观测单 R2):只清失败横幅与局部缺失提示,
  /// request_id、submittedAt、阶段史与失败 attempts 全部保留作对账凭据。
  public mutating func clearPostMeetingFailureBanner() {
    postMeetingFailureReason = nil
    postMeetingFailureLogID = nil
    postMeetingFailureCause = nil
    postMeetingFailedAt = nil
    partialArtifactFailures = nil
    minutesFailure = nil
  }

  /// 追加一条阶段事件;相邻同名去重(轮询期只在 vendorState 变化时追加,避免每 30s 写盘)。
  /// - Returns: 是否真的追加了(调用方据此决定要不要写盘)。
  @discardableResult
  public mutating func appendPostMeetingStage(
    _ stage: String,
    at date: Date = Date(),
    detail: String? = nil
  ) -> Bool {
    var history = postMeetingStageHistory ?? []
    guard history.last?.stage != stage else { return false }
    history.append(PostMeetingStageEvent(stage: stage, at: date, detail: detail))
    postMeetingStageHistory = history
    return true
  }

  /// 清掉指定附加产物的局部失败记录;全部清完后字段回到 nil。
  public mutating func clearPartialArtifactFailure(artifact: String) {
    guard var failures = partialArtifactFailures else { return }
    failures.removeAll { $0.artifact == artifact }
    partialArtifactFailures = failures.isEmpty ? nil : failures
  }

  private static func nonEmptyRequestID(_ value: String?) -> String? {
    guard
      let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
      !value.isEmpty
    else {
      return nil
    }
    return value
  }
}
