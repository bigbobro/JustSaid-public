import CryptoKit
import Foundation

/// Request-time identity for presentation only. Never contains credentials or response text.
public struct LLMFailureContext: Hashable, Sendable {
  public enum Feature: String, Sendable {
    case connectionTest, liveSummary, minutes, englishMinutes
    /// 会中问答(10-09 实验性)。
    case meetingQA
    public var title: String {
      switch self {
      case .connectionTest: return "连接测试未通过"
      case .liveSummary: return "会中总结未更新"
      case .minutes: return "纪要未生成"
      case .englishMinutes: return "英文版纪要未生成"
      case .meetingQA: return "会中问答没有答完"
      }
    }
  }
  public let feature: Feature
  public let role: ProviderRole?
  /// 三路配置下失败所属的用途;nil 时按 role 的旧对应理解(会中总结 = 快路)。
  public let lane: LLMLane?
  public let channelID: String?
  public let providerID: String?
  public let providerFingerprint: String?
  public let model: String?
  public let modelFingerprint: String?
  public let endpointFingerprint: String?
  public let occurredAt: Date?

  public init(
    feature: Feature, role: ProviderRole? = nil, lane: LLMLane? = nil, channelID: String? = nil,
    providerID: String? = nil, model: String? = nil, baseURL: String? = nil,
    occurredAt: Date? = Date()
  ) {
    self.feature = feature
    self.role = role ?? lane?.role
    self.lane = lane
    self.channelID = channelID
    self.providerID = providerID.map { DiagnosticSanitizer.token($0, fallback: "unknown") }
    self.providerFingerprint = providerID.map(Self.fingerprint)
    self.model = model.map { DiagnosticSanitizer.token($0, fallback: "unknown") }
    self.modelFingerprint = model.map(Self.fingerprint)
    self.endpointFingerprint = baseURL.map(Self.fingerprint)
    self.occurredAt = occurredAt
  }

  public init(feature: Feature, configuration: LLMClientConfiguration, occurredAt: Date? = Date()) {
    self.init(
      feature: feature, role: configuration.diagnosticRole.flatMap(ProviderRole.init(rawValue:)),
      lane: configuration.lane,
      channelID: configuration.recoveryChannelID, providerID: configuration.providerID,
      model: configuration.model, baseURL: configuration.baseURL.absoluteString,
      occurredAt: occurredAt)
  }

  private init(feature: Feature, copying context: Self) {
    self.feature = feature
    self.role = context.role
    self.lane = context.lane
    self.channelID = context.channelID
    self.providerID = context.providerID
    self.providerFingerprint = context.providerFingerprint
    self.model = context.model
    self.modelFingerprint = context.modelFingerprint
    self.endpointFingerprint = context.endpointFingerprint
    self.occurredAt = context.occurredAt
  }

  /// 从会议目录里的记录还原。没有记下渠道的按历史失败处理，不指向任何一路设置。
  init(_ failure: MinutesFailure) {
    let known = failure.providerID != nil
    self.feature = .minutes
    self.role = known ? .minutesLLM : nil
    self.lane = known ? .minutes : nil
    self.channelID = failure.channelID
    self.providerID = failure.providerID
    self.providerFingerprint = failure.providerFingerprint
    self.model = failure.model
    self.modelFingerprint = failure.modelFingerprint
    self.endpointFingerprint = failure.endpointFingerprint
    self.occurredAt = failure.failedAt
  }

  public func withFeature(_ feature: Feature) -> Self { Self(feature: feature, copying: self) }

  /// 失败所属的用途:显式 lane 优先,否则按旧角色对应(会中总结 = 快路)。
  public var effectiveLane: LLMLane? { lane ?? role.flatMap(LLMLane.init(role:)) }

  public static func fingerprint(_ value: String) -> String {
    String(
      SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined().prefix(12))
  }
}

/// A closed, display-only projection. It must never decide retries, billing or task outcomes.
public struct LLMRecoveryAdvice: Hashable, Sendable {
  public enum Cause: String, Sendable {
    case missingKey, missingModel, configuration, authentication, permission, quota, concurrency,
      rateLimit
    case unsupported, unavailable, offline, connection, unknown, history
    case insecureEndpoint, httpsRequired
    /// ChatGPT 计划用量(10-01):额度用尽;需要重新登录或开启计划用量授权。
    case chatGPTUsageLimit, chatGPTSignIn
    /// 纪要重试耗尽(10-06):有一跳长时间运行后被截断/超时/断开;其余传输类中断。
    case reasoningTooLong, connectionInterrupted
    /// Anthropic(10-08):模型拒答;输出达到长度上限(思考也计入上限)。
    case contentRefused, outputTooLong
    /// 出站闸门拒发(local-voiceprint-naming 票 01):请求里有本机昵称,没有发出。
    case speakerNameBlocked
    case settingsChanged
  }
  public enum Action: String, Sendable {
    case retry, steps, editKey, editModel, editConfiguration, chooseChannel, exportDiagnostics
    /// 打开 ChatGPT 用量设置(外部网页,不发请求)。
    case manageChatGPTUsage
    /// 打开该渠道的账户区,由用户重新登录。
    case signInChatGPT
  }
  public let cause: Cause
  public let context: LLMFailureContext
  public let httpStatus: Int?
  public let providerCode: String?
  public let eventID: String?

  public var channelIssue: Bool {
    [.authentication, .permission, .quota, .concurrency, .rateLimit, .unsupported, .unavailable]
      .contains(cause)
  }
  public var action: Action {
    switch cause {
    case .settingsChanged: return .retry
    case .chatGPTUsageLimit: return .manageChatGPTUsage
    case .chatGPTSignIn: return .signInChatGPT
    case .missingKey: return .editKey
    case .missingModel: return .editModel
    case .configuration, .insecureEndpoint, .httpsRequired: return .editConfiguration
    // 推理档位在这一路的设置里;有角色时导航到该路(不是渠道编辑器)。
    case .reasoningTooLong, .outputTooLong: return .editModel
    case .unsupported where context.role != nil, .contentRefused where context.role != nil:
      return .chooseChannel
    case .connection, .unknown, .history, .speakerNameBlocked: return .exportDiagnostics
    default: return .steps
    }
  }
  public var message: String {
    switch cause {
    case .settingsChanged: return PostMeetingSettingsChanged.message
    case .chatGPTUsageLimit:
      return "ChatGPT 计划用量已达上限，可能是整个计划或本应用的额度"
    case .chatGPTSignIn: return "ChatGPT 授权不可用，需要重新登录或开启计划用量"
    case .missingKey: return "这个渠道还没保存 API Key"
    case .missingModel: return "还没选择模型"
    case .configuration: return "渠道或模型配置不完整，请检查本次使用的配置"
    case .insecureEndpoint: return LLMEndpointPolicy.openAICompatible.rejectionMessage
    case .httpsRequired: return LLMEndpointPolicy.httpsOnly.rejectionMessage
    case .authentication: return "渠道未通过身份验证，请到渠道后台检查密钥有效性"
    case .permission: return "渠道拒绝了这次请求，请检查使用权限"
    case .quota: return "渠道可用额度不足，请检查余额或额度设置"
    case .concurrency: return "渠道提示并发已达上限，请检查上游并发限制"
    case .rateLimit: return "渠道提示请求过多，请检查上游并发限制"
    case .unsupported: return "渠道不支持这次请求，请联系渠道服务商，或更换渠道"
    case .unavailable: return "渠道无法处理当前请求，请检查渠道状态或联系渠道服务商"
    case .offline: return "当前未连接网络，请连接网络后再试"
    case .connection: return "连接未完成，原因尚不明确；请导出诊断包交给 JustSaid 开发者排查"
    case .reasoningTooLong: return "模型思考时间过长，结果出来前连接被中断"
    case .connectionInterrupted: return "连接中途断开，常见于网络或代理不稳定"
    case .contentRefused: return "模型拒绝处理这次内容，已生成的部分未采用"
    case .outputTooLong: return "模型输出达到长度上限，内容不完整，未采用"
    case .unknown: return "暂时无法判断失败原因，请导出诊断包交给 JustSaid 开发者排查"
    case .history: return "没有记下失败原因，请导出诊断包交给 JustSaid 开发者排查"
    case .speakerNameBlocked: return OutboundNameGuardError.message
    }
  }
  /// 会中总结隔一会儿自己再跑一轮，网络断一下不用人管。只在还会再跑时用；会后的更新记录写 `message`。
  public var selfRetryMessage: String? {
    cause == .connectionInterrupted ? "网络连接断开，会自动重试" : nil
  }
  /// 原因不明、又能重试时条上写的话；原因明确要先处理的是 nil。
  public var retryMessage: String? {
    let next = "可以重试；仍失败，在详情里导出诊断包。"
    switch cause {
    case .history: return "没有记下失败原因，" + next
    case .connection: return "连接未完成，原因尚不明确；" + next
    case .unknown: return "暂时无法判断失败原因，" + next
    default: return nil
    }
  }
  public var actionTitle: String {
    switch cause {
    case .settingsChanged: return "重试…"
    case .chatGPTUsageLimit: return "管理用量"
    case .chatGPTSignIn: return "重新登录 ChatGPT"
    case .missingKey: return "填写密钥"
    case .missingModel: return "选择模型"
    case .configuration: return "检查配置"
    case .insecureEndpoint, .httpsRequired: return "修改渠道地址"
    case .authentication: return "检查密钥"
    case .permission: return "检查渠道权限"
    case .quota: return "检查额度"
    case .concurrency, .rateLimit: return "检查上游并发限制"
    case .unsupported: return context.role == nil ? "查看渠道排查步骤" : "更换渠道"
    case .unavailable: return "查看渠道排查步骤"
    case .offline, .connectionInterrupted: return "查看网络检查步骤"
    case .reasoningTooLong, .outputTooLong: return "调低推理档位"
    case .contentRefused: return context.role == nil ? "查看处理步骤" : "更换渠道或模型"
    case .connection, .unknown, .history, .speakerNameBlocked: return "导出诊断包"
    }
  }
  public var steps: [String] {
    switch cause {
    case .settingsChanged: return []
    case .chatGPTUsageLimit:
      return [
        "在 ChatGPT 设置 → 用量里查看计划与本应用的额度，必要时调整本应用的上限。",
        "JustSaid 不会自动改用按量付费渠道；也可手动为这一路换一个渠道。",
      ]
    case .chatGPTSignIn:
      return ["在渠道管理里打开这个 ChatGPT 渠道，重新登录并允许使用计划用量。", "退出或在 ChatGPT 设置里断开过授权时，都需要重新登录。"]
    case .authentication:
      return [
        "到渠道后台确认这个密钥还有效、属于当前账号。",
        "要换密钥，点「修改渠道设置」。",
        "还是不行，把排查信息发给渠道服务商。",
      ]
    case .permission:
      if context.providerID == ChatGPTPlanContract.providerID {
        return [
          "检查当前 ChatGPT 账户、计划用量授权和应用注册配置。",
          "保留渠道排查信息联系 JustSaid 开发者；仅凭这次响应不能确认授权已撤销。",
        ]
      }
      return ["到渠道后台核对模型权限与账号限制；有分组时再核对当前分组。", "仅凭这次响应不能确定是哪项权限；可复制渠道排查信息联系服务商。"]
    case .quota:
      return ["到渠道后台检查余额、项目或账号的额度设置。", "尚不能确定余额为零；以渠道后台提示为准。"]
    case .concurrency, .rateLimit:
      return ["到渠道后台检查同时允许的请求数及调用频率限制。", "具体原因未确认时，同时核对额度提示；必要时联系渠道服务商。", "可减少同时运行的任务或稍后手动重试。"]
    case .unsupported, .unavailable:
      return ["到渠道后台检查当前状态及出错时刻的日志。", "复制渠道排查信息交给渠道服务商；也可手动更换渠道。"]
    case .offline:
      return ["检查本机网络是否已连接，再按原入口重试。", "若网络恢复后仍失败，可导出诊断包。"]
    case .reasoningTooLong:
      return [
        "在这一路的设置里把推理档位调低一档，再重试。",
        "长会议在高推理档位下的思考时间可能超过连接能维持的时长。",
      ]
    case .connectionInterrupted:
      return ["检查网络或代理后重试。", "反复在相近时长断开时，导出诊断包交给 JustSaid 开发者。"]
    case .contentRefused:
      return ["拒答随内容与模型而定，原样重试通常仍会被拒。", "可在这一路换一个模型或渠道后重试。"]
    case .outputTooLong:
      return ["在这一路的设置里把推理档位调低一档，再重试。", "思考内容也计入输出上限，长会议在高推理档位下更容易触发。"]
    case .insecureEndpoint, .httpsRequired:
      return ["在渠道设置中修改地址并保存，再重试。"]
    case .missingKey, .missingModel, .configuration:
      if context.providerID == ChatGPTPlanContract.providerID {
        return [
          "检查本次失败使用的 ChatGPT 渠道、模型和推理档位。",
          "若提示应用注册配置无效，请保留渠道排查信息联系 JustSaid 开发者。",
        ]
      }
      return ["检查这里用的渠道、模型和已保存的密钥。", "配置修改需要明确保存，查看本提示不会发起请求。"]
    default:
      return ["直接导出诊断包，无需先测试渠道。", "请将诊断包发送给 JustSaid 开发者；应用不会自动上传。"]
    }
  }

  public func supportText(version: String) -> String {
    var lines = [
      "JustSaid \(version)", "功能：\(context.feature.title)",
      "时间：\(context.occurredAt.map { ISO8601DateFormatter().string(from: $0) } ?? "历史发生时间未取得")",
      "原因：\(cause.rawValue)",
      message,
    ]
    if let role = context.role { lines.append("角色：\(role.rawValue)") }
    if let provider = context.providerID { lines.append("供应商标识：\(provider)") }
    if let model = context.model { lines.append("模型：\(model)") }
    if let fingerprint = context.modelFingerprint { lines.append("模型指纹：\(fingerprint)") }
    if let endpoint = context.endpointFingerprint { lines.append("端点指纹：\(endpoint)") }
    if let httpStatus { lines.append("HTTP：\(httpStatus)") }
    if let providerCode { lines.append("渠道短码：\(providerCode)") }
    if let eventID {
      lines.append("本机事件编号：\(eventID)")
    } else {
      lines.append("本机事件编号：未取得；服务商请求编号：未取得")
    }
    return lines.joined(separator: "\n")
  }

  public static func history(feature: LLMFailureContext.Feature, occurredAt: Date? = nil) -> Self {
    Self(
      cause: .history, context: .init(feature: feature, occurredAt: occurredAt), httpStatus: nil,
      providerCode: nil,
      eventID: nil)
  }

  /// 纪要传输类重试耗尽时按整组归因(10-06,PR #179 评审 F4 修订):
  /// 1. 最后一跳投影出的明确原因(如 offline)永远优先,它说的是用户此刻能做什么;
  /// 2. 否则看整组:某一跳是截断、空闲超时或连接断开,运行到 `longRunThreshold` 以上,
  ///    实际开着推理,且失败前还没开始写正文 → 思考过久;其余 → 连接中途断开。
  /// 长耗时只是线索:推理关闭或已经在写正文时,调低推理档位解决不了问题。
  public static func minutesTransportExhausted(
    attempts: [MinutesTransportAttempt], context: LLMFailureContext,
    longRunThreshold: TimeInterval = 300
  ) -> Self {
    if let last = attempts.last, let projected = project(last.error, context: context),
      ![.connection, .unknown].contains(projected.cause)
    {
      return projected
    }
    let longCut = attempts.contains { attempt in
      guard attempt.elapsed >= longRunThreshold, attempt.reasoning != .off, !attempt.wroteOutput
      else { return false }
      if case .streamTruncated? = attempt.error as? LLMClientError { return true }
      if let url = attempt.error as? URLError {
        return url.code == .timedOut || url.code == .networkConnectionLost
      }
      return false
    }
    return Self(
      cause: longCut ? .reasoningTooLong : .connectionInterrupted, context: context,
      httpStatus: nil, providerCode: nil, eventID: nil)
  }

  public static func project(_ error: Error, context: LLMFailureContext) -> Self? {
    if error is CancellationError || (error as? URLError)?.code == .cancelled { return nil }
    if let exhausted = error as? MinutesTransportExhaustedError,
      let advice = exhausted.recoveryAdvice
    {
      return advice
    }
    var cause: Cause = .unknown
    var status: Int?
    if error is OutboundNameGuardError {
      return Self(cause: .speakerNameBlocked, context: context, httpStatus: nil, providerCode: nil, eventID: nil)
    }
    var code: String?
    if error is PostMeetingSettingsChanged {
      cause = .settingsChanged
    } else if let configuration = error as? ProviderRuntimeConfigurationError {
      switch configuration {
      case .missingSecret: cause = .missingKey
      case .missingModel: cause = .missingModel
      case .insecureBaseURL(_, let providerID): cause = endpointCause(providerID: providerID)
      default: cause = .configuration
      }
    } else if let configuration = error as? ProviderChannelError {
      switch configuration {
      case .missingChannelSecret: cause = .missingKey
      case .missingChannelModel: cause = .missingModel
      case .insecureChannelBaseURL(_, let providerID): cause = endpointCause(providerID: providerID)
      default: cause = .configuration
      }
    } else if let unavailable = error as? ChatGPTPlanUnavailable {
      switch unavailable {
      case .notSignedIn, .planUsageNotGranted, .reauthorizationRequired: cause = .chatGPTSignIn
      case .usageLimitPaused: cause = .chatGPTUsageLimit
      case .credentialsUnavailable, .accountChanged: cause = .unavailable
      case .refreshNetworkFailed: cause = .connectionInterrupted
      case .clientConfigurationInvalid, .modelNotInCatalog, .reasoningCapabilityUnknown,
        .reasoningLevelUnsupported:
        cause = .configuration
      }
    } else if let service = error as? ChatGPTPlanServiceError {
      status = service.httpStatus
      code = service.code
      switch service.kind {
      case .usageLimitExceeded: cause = .chatGPTUsageLimit
      case .invalidUser, .notAuthorized: cause = .permission
      case .usageUnavailable, .userUnavailable: cause = .unavailable
      case .notEligible, .routeNotSupported: cause = .permission
      case .unsupportedCapability: cause = .unsupported
      case .admissionRejected:
        cause = service.httpStatus == 503 ? .unavailable : .permission
      case .responseFailed, .responseIncomplete, .refused, .other: cause = .unknown
      }
    } else if let anthropic = error as? AnthropicMessagesError {
      code = anthropic.category
      switch anthropic.kind {
      case .refused: cause = .contentRefused
      case .outputLimitReached: cause = .outputTooLong
      }
    } else if let url = error as? URLError {
      cause = url.code == .notConnectedToInternet ? .offline : .connection
    } else if let http = error as? HTTPTransportError,
      case .unsuccessfulStatus(let value, let body) = http
    {
      status = value
      // Bounded JSON, closed code allowlist, and status-compatible refinement only.
      let refinements = recognizedCodes(body: body, status: value)
      if Set(refinements.map(\.1)).count == 1, let first = refinements.first {
        code = first.0
        cause = first.1
      } else {
        switch value {
        case 401: cause = .authentication
        case 403: cause = .permission
        case 429: cause = .rateLimit
        case 501: cause = .unsupported
        // 529:Anthropic 的 overloaded_error。
        case 500, 502, 503, 504, 529: cause = .unavailable
        // 2026-10-19 事故后修订（PR #231 三轮评审）：**不再**把 400/422 无条件归为配置类。
        // 内容审核拒绝与输入超上下文窗口同样回 400，把它们说成「渠道或模型配置不完整」
        // 会让用户去改一个没坏的东西。
        //
        // 判定顺序有意如此：
        //   ① 已知审核码优先 —— `content_filter` 往往同时带 `param`，若先看参数就会被
        //      误判成配置问题（复审实测）。
        //   ② 只有**配置/能力类**参数被拒才算配置问题。不能拿诊断的隐私白名单当判据：
        //      它含 `messages` / `input` / `instructions`，这些名字不足以确证是配置错误
        //      —— 也可能是内容超长、被审核，或请求格式/接口能力不接受该字段。
        //      （复审实测 `context_length_exceeded` + `param:"messages"` 曾被误判成
        //      configuration。）
        //   ③ 都不成立保持 `unknown`，让诊断包说话，不替供应商猜语义。
        case 400, 422:
          if let refused = Self.refusalCode(body: body) {
            code = refused
            cause = .contentRefused
          } else if Self.rejectsConfigurationParameter(http) {
            cause = .configuration
          } else {
            cause = .unknown
          }
        default: cause = .unknown
        }
      }
    } else if let client = error as? LLMClientError {
      switch client {
      case .invalidEndpoint: cause = .configuration
      case .insecureEndpoint: cause = endpointCause(providerID: context.providerID)
      // 流内错误只认闭合的类型短码(Anthropic 的 error.type,等同开流前的 529/500/429);
      // 其余供应商放进来的自由文本不解析。
      case .streamFailed("overloaded_error"), .streamFailed("api_error"): cause = .unavailable
      case .streamFailed("rate_limit_error"): cause = .rateLimit
      default: cause = .unknown
      }
    }
    return Self(
      cause: cause, context: context, httpStatus: status, providerCode: code, eventID: nil)
  }

  private static func endpointCause(providerID: String?) -> Cause {
    guard let providerID, LLMEndpointPolicy(providerID: providerID) == .openAICompatible else {
      return .httpsRequired
    }
    return .insecureEndpoint
  }

  /// 响应是否点名了一个**配置/能力类**的参数。
  ///
  /// 这是 400 归为配置类的唯一可确证证据：服务端明确说某个**我们配置的东西**不被接受，
  /// 用户才有理由去设置里改。
  ///
  /// **不能复用 `DiagnosticEventFields.knownErrorParams`**（PR #231 复审 F1）：那是诊断的
  /// 隐私白名单，决定"什么名字可以原样写进账本"，不是"什么名字代表配置错误"。它含
  /// `messages` / `input` / `instructions`——这些名字被拒不足以确证是配置错误：可能是
  /// 内容超长或被审核，也可能是请求格式/接口能力不接受该字段。拿它当判据会把
  /// `context_length_exceeded` 说成配置不完整。两套集合语义不同，分开维护。
  private static func rejectsConfigurationParameter(_ error: HTTPTransportError) -> Bool {
    guard let param = error.providerErrorParam else { return false }
    return configurationParameters.contains(param)
  }

  /// 被拒后确实指向"我们配置错了"的参数：档位、思考开关、输出格式、模型名。
  /// 刻意**不含** `messages` / `input` / `instructions` / `max_tokens`(内容长度) / `stream`。
  static let configurationParameters: Set<String> = [
    "reasoning_effort", "enable_thinking", "thinking", "thinking.type", "thinking_budget",
    "reasoning.effort", "reasoning.summary",
    "response_format", "text.format",
    "temperature", "top_p",
    "model",
  ]

  /// 已知的"模型拒绝处理这次内容"错误码，取自各家公开的固定码表，不做自由文本解析。
  /// 与 `recognizedCodes` 同口径：`code` 与 `error.type` 都看，因为各家把同一个语义
  /// 放在不同层（Azure 放 `code`，Anthropic 放 `error.type`）。
  ///
  /// **不含 Anthropic 的 `refusal`**（PR #231 复审 F3）：那是 HTTP 200 响应的
  /// `stop_reason`，不是 400 的错误码；把 400 的 `refusal` 认成拒答是把两套协议混为一谈。
  private static func refusalCode(body: String) -> String? {
    guard body.utf8.count <= 16_384, let data = body.data(using: .utf8),
      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { return nil }
    let nested = object["error"] as? [String: Any]
    let candidates = [object["code"], nested?["code"], nested?["type"]]
      .compactMap { $0 as? String }
    let refusals: Set<String> = [
      // Azure / OpenAI 内容过滤的固定码。
      "content_filter", "content_policy_violation",
    ]
    return candidates.first { refusals.contains($0) }
  }

  private static func recognizedCodes(body: String, status: Int) -> [(String, Cause)] {
    guard body.utf8.count <= 16_384, let data = body.data(using: .utf8),
      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { return [] }
    let nested = object["error"] as? [String: Any]
    let candidates = [object["code"], nested?["code"], nested?["type"]].compactMap { $0 as? String }
    let quota: Set<String> = [
      "insufficient_quota", "quota_exceeded", "insufficient_balance", "balance_not_enough",
      // Anthropic 402 的 error.type。
      "billing_error",
    ]
    let concurrency: Set<String> = ["concurrency_limit_exceeded", "too_many_concurrent_requests"]
    let rate: Set<String> = ["rate_limit_exceeded", "rate_limit_error", "too_many_requests"]
    return candidates.compactMap { code in
      if [402, 429].contains(status), quota.contains(code) { return (code, .quota) }
      if status == 429, concurrency.contains(code) { return (code, .concurrency) }
      if status == 429, rate.contains(code) { return (code, .rateLimit) }
      return nil
    }
  }
}

/// 还没有纪要可看时，最近一次生成纪要为什么没成（`meeting.json` 的 `minutesFailure`）。
/// 只存闭合的原因短码、HTTP 状态和渠道身份，地址只存指纹；不存密钥、服务商返回的文字和会议内容，
/// 所以也不带 `providerCode`：有的渠道那里放的是服务商原文。
/// 原因存成字符串、解码从不抛错：以后版本新加的原因或坏掉的记录按历史失败显示，不能让整场会读不出来。
public struct MinutesFailure: Codable, Equatable, Sendable {
  let cause: String
  let failedAt: Date?
  let httpStatus: Int?
  let channelID: String?
  let providerID: String?
  let model: String?
  let providerFingerprint: String?
  let modelFingerprint: String?
  let endpointFingerprint: String?

  init(_ advice: LLMRecoveryAdvice, failedAt: Date) {
    cause = advice.cause.rawValue
    self.failedAt = failedAt
    httpStatus = advice.httpStatus
    channelID = advice.context.channelID
    providerID = advice.context.providerID
    model = advice.context.model
    providerFingerprint = advice.context.providerFingerprint
    modelFingerprint = advice.context.modelFingerprint
    endpointFingerprint = advice.context.endpointFingerprint
  }

  public init(from decoder: Decoder) throws {
    let container = try? decoder.container(keyedBy: CodingKeys.self)
    func value<T: Decodable>(_ key: CodingKeys) -> T? { try? container?.decodeIfPresent(T.self, forKey: key) }
    cause = value(.cause) ?? LLMRecoveryAdvice.Cause.history.rawValue
    failedAt = value(.failedAt)
    httpStatus = value(.httpStatus)
    channelID = value(.channelID)
    providerID = value(.providerID)
    model = value(.model)
    providerFingerprint = value(.providerFingerprint)
    modelFingerprint = value(.modelFingerprint)
    endpointFingerprint = value(.endpointFingerprint)
  }

  public var advice: LLMRecoveryAdvice {
    LLMRecoveryAdvice(
      cause: LLMRecoveryAdvice.Cause(rawValue: cause) ?? .history, context: LLMFailureContext(self),
      httpStatus: httpStatus, providerCode: nil, eventID: nil)
  }
}

extension ProviderSettingsStore {
  /// Read before beginning an async operation; does not read secrets.
  public func failureContext(feature: LLMFailureContext.Feature, role: ProviderRole)
    -> LLMFailureContext
  {
    let selection = configuration.selection(for: role)
    let channel = selection.flatMap { configuration.channel(id: $0.channelID) }
    return LLMFailureContext(
      feature: feature, role: role, channelID: selection?.channelID,
      providerID: channel?.providerID, model: selection?.model, baseURL: channel?.baseURL)
  }

  /// 按用途读取失败上下文:慢路失败对照慢路选择,不拿快路的渠道/模型去比。
  public func failureContext(feature: LLMFailureContext.Feature, lane: LLMLane)
    -> LLMFailureContext
  {
    let selection = configuration.selection(for: lane)
    let channel = selection.flatMap { configuration.channel(id: $0.channelID) }
    return LLMFailureContext(
      feature: feature, role: lane.role, lane: lane, channelID: selection?.channelID,
      providerID: channel?.providerID, model: selection?.model, baseURL: channel?.baseURL)
  }
}
