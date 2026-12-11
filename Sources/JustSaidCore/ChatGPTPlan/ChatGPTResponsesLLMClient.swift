import Foundation
import Synchronization

/// ChatGPT 计划用量的 Responses 适配器:固定 `POST https://api.openai.com/v1/responses`,
/// Bearer 取自调用开始时绑定账户的令牌来源;`store:false`、`stream:true`、`input` 数组。
///
/// 成功只有一种:收到 `response.completed` 且正文非空、不是拒绝。`response.failed`、
/// `response.incomplete`、`error` 事件与未完成就断流各自报错,半截不交。期限语义由
/// `LLMStreamLiveness` 统一执行;本类型只解析事件并报告首帧与解码进展。
///
/// 会后调用(`requestsReasoningSummary`)额外请求 `reasoning.summary: "auto"`:长时间推理期间
/// 有摘要增量就有字节,空闲超时与代理掐空闲连接都少一些(10-06 现场:max 档纪要连续 600s 无字节)。
/// 只有开流前的非 2xx 拒绝(流从未打开、服务端没开始推理)才去掉它重发一次;流打开后的任何失败
/// 都原样交给管线分类与双账,流内明确点名 `reasoning.summary` 时只记住此后不带。
public struct ChatGPTResponsesLLMClient: LLMClient {
  public private(set) var configuration: LLMClientConfiguration
  public let idleTimeout: TimeInterval
  public let firstFrameTimeout: TimeInterval?
  public let requestsReasoningSummary: Bool
  /// 账户目录声明的该模型档位;nil 表示未知,此时不降档。
  public let supportedReasoningLevels: [ReasoningEffortLevel]?
  private let transport: any HTTPTransport
  private let tokenSource: @Sendable () async throws -> String
  private let onUsageLimit: (@Sendable () async -> Void)?
  private let diagnosticsLedger: DiagnosticEventLedger

  public init(
    configuration: LLMClientConfiguration,
    tokenSource: @escaping @Sendable () async throws -> String,
    onUsageLimit: (@Sendable () async -> Void)? = nil,
    transport: any HTTPTransport = URLSessionHTTPTransport(),
    idleTimeout: TimeInterval = 600,
    firstFrameTimeout: TimeInterval? = nil,
    requestsReasoningSummary: Bool = false,
    supportedReasoningLevels: [ReasoningEffortLevel]? = nil,
    diagnosticsLedger: DiagnosticEventLedger = .shared
  ) {
    self.configuration = configuration
    self.requestsReasoningSummary = requestsReasoningSummary
    self.supportedReasoningLevels = supportedReasoningLevels
    self.tokenSource = tokenSource
    self.onUsageLimit = onUsageLimit
    self.transport = transport
    self.idleTimeout = idleTimeout
    self.firstFrameTimeout = firstFrameTimeout
    self.diagnosticsLedger = diagnosticsLedger
  }

  public var streamsProgress: Bool { true }
  // 票 04 真实计划用量验收通过后开放。
  public var supportsWebSearch: Bool { false }

  /// 降一档:取低于当前、不低于 medium、且目录声明支持的最高一档(max→xhigh→high→medium)。
  /// medium 及以下、或目录档位未知时不降。
  public func reasoningDowngradedForRetry() -> (any LLMClient)? {
    let current = configuration.reasoningEffort
    guard current > .medium,
      let lower = supportedReasoningLevels?.filter({ $0 < current && $0 >= .medium }).max()
    else { return nil }
    var copy = self
    let base = configuration
    copy.configuration = LLMClientConfiguration(
      providerID: base.providerID, baseURL: base.baseURL, apiKey: base.apiKey, model: base.model,
      reasoningEffort: lower, requestedReasoningEffort: base.requestedReasoningEffort,
      diagnosticRole: base.diagnosticRole, diagnosticPurpose: base.diagnosticPurpose,
      diagnosticOrigin: base.diagnosticOrigin, diagnosticMeetingHash: base.diagnosticMeetingHash,
      recoveryChannelID: base.recoveryChannelID, lane: base.lane,
      billingSource: base.billingSource)
    return copy
  }

  public func complete(_ request: LLMRequest) async throws -> LLMResponse {
    try await complete(request, options: LLMCallOptions())
  }

  public func complete(_ request: LLMRequest, options: LLMCallOptions) async throws -> LLMResponse {
    let context = options.context
    let callID = UUID().uuidString.lowercased()
    let startedAt = Date()
    let wire = ChatGPTModelCatalogParser.wire(configuration.reasoningEffort)
    func fields(
      stage: String? = nil, outcome: String? = nil, category: String? = nil, status: Int? = nil,
      code: String? = nil, param: String? = nil, response: LLMResponse? = nil,
      timeline: ResponsesStreamTimeline.Snapshot? = nil, charged: String? = nil,
      summary: Bool? = nil, error: Error? = nil
    ) -> DiagnosticEventFields {
      DiagnosticEventFields(
        family: "llm", operation: "complete",
        role: context?.role ?? configuration.diagnosticRole,
        purpose: context?.purpose ?? configuration.diagnosticPurpose,
        origin: context?.origin ?? configuration.diagnosticOrigin,
        meetingHash: context?.meetingHash ?? configuration.diagnosticMeetingHash,
        providerID: configuration.providerID, model: configuration.model,
        endpointFingerprint: LLMFailureContext.fingerprint(
          ChatGPTPlanContract.responsesURL.absoluteString),
        requestedReasoning: configuration.requestedReasoningEffort.rawValue,
        effectiveReasoning: configuration.reasoningEffort.rawValue, wireReasoning: wire,
        stream: true, expectsJSON: request.expectsJSON,
        timeoutProfile: stage == nil
          ? "idle=\(Int(idleTimeout))s;first=\(firstFrameTimeout.map { Int($0) } ?? 0)s"
            + (options.progressTimeout.map { ";progress=decodedIdle:\($0)s" } ?? "") : nil,
        attempt: context?.attempt, retryGroup: context?.retryGroup, stage: stage,
        outcome: outcome, category: category, httpStatus: status, providerErrorCode: code,
        outputSize: response?.text.utf8.count, inputTokens: response?.inputTokens,
        outputTokens: response?.outputTokens, cacheHitTokens: response?.cacheHitTokens,
        cacheMissTokens: response?.cacheMissTokens, reasoningTokens: response?.reasoningTokens,
        latencyMs: stage == nil ? nil : Int(Date().timeIntervalSince(startedAt) * 1_000),
        firstFrameMs: timeline?.firstFrameMs, responseBytes: timeline?.responseBytes,
        charged: charged,
        reasoningSummaryRequested: summary,
        firstReasoningMs: timeline?.firstReasoningMs, firstOutputMs: timeline?.firstOutputMs,
        reasoningSummaryEvents: timeline?.reasoningSummaryEvents,
        outputDeltaEvents: timeline?.outputDeltaEvents, keepaliveLines: timeline?.keepaliveLines,
        maxGapMs: timeline?.maxGapMs, lastByteAgoMs: timeline?.lastByteAgoMs,
        lastEventType: timeline?.lastEventType,
        providerErrorParam: param.map { OpenAIResponses.namesWebSearchTool($0) ? "tools" : $0 },
        safeErrorSummary: error.map(DiagnosticSanitizer.summary(for:)))
    }
    var includeSummary =
      requestsReasoningSummary && wire != "none"
      && !ReasoningSummaryRejections.shared.contains(configuration.model)
    diagnosticsLedger.append(
      event: "modelCall.start", source: "ChatGPTResponsesLLMClient", correlationID: callID,
      fields: fields(summary: includeSummary))
    // 兼容探测(无参数名的拒绝)去掉摘要重发时为真:只有重发成功才确认是摘要的问题。
    var probingSummary = false

    let token: String
    do {
      token = try await tokenSource()
      try Task.checkCancellation()
    } catch {
      diagnosticsLedger.append(
        event: "modelCall.finish", severity: .error, source: "ChatGPTResponsesLLMClient",
        correlationID: callID,
        fields: fields(
          stage: "auth", outcome: error is CancellationError ? "cancelled" : "failure",
          category: DiagnosticSanitizer.category(for: error), charged: "notSent", error: error))
      throw error
    }
    while true {
      let timeline = ResponsesStreamTimeline(startedAt: startedAt)
      do {
        let urlRequest = try OpenAIResponses.makeRequest(
          request, endpoint: ChatGPTPlanContract.responsesURL, model: configuration.model,
          bearer: token, reasoningEffort: wire, includeSummary: includeSummary,
          idleTimeout: idleTimeout)
        let response = try await OpenAIResponses.complete(
          urlRequest, transport: transport, firstFrameTimeout: firstFrameTimeout,
          progressTimeout: options.progressTimeout, onStreamProgress: options.onStreamProgress,
          timeline: timeline, allowsWebSearch: request.allowsWebSearch,
          reasoningExecution: LLMReasoningExecution(
            requestedLevel: configuration.requestedReasoningEffort,
            effectiveLevel: configuration.reasoningEffort, offStyle: nil, offIgnored: false))
        if probingSummary { ReasoningSummaryRejections.shared.insert(configuration.model) }
        diagnosticsLedger.append(
          event: "modelCall.finish", source: "ChatGPTResponsesLLMClient", correlationID: callID,
          fields: fields(
            stage: "complete", outcome: "success", category: "success", response: response,
            timeline: timeline.snapshot(), charged: "completed", summary: includeSummary))
        return response
      } catch {
        let error = ChatGPTResponsesErrorMapper.map(error)
        let service = error as? ChatGPTPlanServiceError
        // 10-06 评审 F1:流一旦打开,服务端可能已经开始推理(还没正文也不能证明没开始),
        // 重发就是暗中重放、绕过管线的失败痕与失败账。只认开流前的非 2xx。
        if includeSummary, let service, service.httpStatus != nil, !timeline.streamOpened,
          let rejection = Self.summaryRejection(service)
        {
          // 10-06 评审 F2:点名 summary 才当场记住;无参数名的拒绝只是探测,
          // 重发仍失败说明问题不在摘要,不能让本进程此后都不带摘要。
          if rejection == .confirmed {
            ReasoningSummaryRejections.shared.insert(configuration.model)
          }
          probingSummary = rejection == .probe
          diagnosticsLedger.append(
            event: "modelCall.summaryFallback", source: "ChatGPTResponsesLLMClient",
            correlationID: callID,
            fields: fields(
              stage: "response",
              outcome: rejection == .confirmed ? "summaryRejected" : "summaryProbe",
              category: DiagnosticSanitizer.category(for: error), status: service.httpStatus,
              code: service.code, param: service.param, timeline: timeline.snapshot(),
              charged: "possiblySent", summary: true, error: error))
          includeSummary = false
          continue
        }
        if includeSummary, timeline.streamOpened, let service,
          Self.mayConcernReasoningSummary(service), let param = service.param,
          Self.namesReasoningSummary(param)
        {
          // 流内明确点名 summary:不重发,错误照常上抛;只让此后的调用不再携带。
          ReasoningSummaryRejections.shared.insert(configuration.model)
        }
        if service?.kind == .usageLimitExceeded { await onUsageLimit?() }
        diagnosticsLedger.append(
          event: "modelCall.finish", severity: .error, source: "ChatGPTResponsesLLMClient",
          correlationID: callID,
          fields: fields(
            stage: service == nil ? "stream" : "response",
            outcome: error is CancellationError ? "cancelled" : "failure",
            category: DiagnosticSanitizer.category(for: error), status: service?.httpStatus,
            code: service?.code, param: service?.param, timeline: timeline.snapshot(),
            charged: error is CancellationError ? "unknown" : "possiblySent",
            summary: includeSummary, error: error))
        throw error
      }
    }
  }

  enum SummaryRejection: Equatable {
    /// 参数名点名 `reasoning.summary`:确证,去掉重发并当场记住。
    case confirmed
    /// 没给参数名的 400 或订阅通道「不支持的能力」:去掉重发一次,成功才记住。
    case probe
  }

  /// 开流前非 2xx 是否与 `reasoning.summary` 有关。先过 `mayConcernReasoningSummary`,
  /// 再看参数名:点名 summary 为确证;参数名指向别处(`reasoning.effort`、`text.format` 等)不回退;
  /// 没有参数名的 400 或「不支持的能力」为探测。
  static func summaryRejection(_ error: ChatGPTPlanServiceError) -> SummaryRejection? {
    guard mayConcernReasoningSummary(error) else { return nil }
    if let param = error.param { return namesReasoningSummary(param) ? .confirmed : nil }
    return error.httpStatus == 400 || error.kind == .unsupportedCapability ? .probe : nil
  }

  /// 这条错误是否可能与摘要有关。5xx 与明确的额度、用量、账户、权限、准入类错误一律无关,
  /// 即使参数名点名了 summary(PR #179 第二轮评审 F5)。开流前回退与流内「只记住」共用。
  static func mayConcernReasoningSummary(_ error: ChatGPTPlanServiceError) -> Bool {
    if let status = error.httpStatus, status >= 500 { return false }
    switch error.kind {
    case .usageLimitExceeded, .usageUnavailable, .userUnavailable, .notAuthorized, .invalidUser,
      .notEligible, .routeNotSupported, .admissionRejected:
      return false
    case .unsupportedCapability, .responseFailed, .responseIncomplete, .refused, .other:
      return true
    }
  }

  /// 结构化错误的参数名是否点名 `reasoning.summary`:精确字段,或 `.` / `[` 起头的子路径;
  /// `reasoning.summary_suffix` 这类同前缀的别的字段不算。
  static func namesReasoningSummary(_ param: String) -> Bool {
    param == "reasoning.summary" || param.hasPrefix("reasoning.summary.")
      || param.hasPrefix("reasoning.summary[")
  }
}

/// 写作/思考进度的发出侧节流(时间间隔与字符增量取先到者);回调抛错一律吞掉。
struct LLMStreamProgressEmitter {
  static let minimumInterval: TimeInterval = 0.2
  static let characterThreshold = 32

  let onStreamProgress: (@Sendable (LLMStreamProgress) throws -> Void)?
  private var lastEmit = Date.distantPast
  private var lastCount = -1
  private var lastWasWriting = false

  init(onStreamProgress: (@Sendable (LLMStreamProgress) throws -> Void)?) {
    self.onStreamProgress = onStreamProgress
  }

  mutating func emit(content: String, thinking: Bool, force: Bool = false) {
    guard let onStreamProgress else { return }
    let count = content.count
    let progress: LLMStreamProgress
    if count > 0 {
      progress = .writing(characters: count, accumulatedContent: content)
    } else if thinking {
      progress = .thinking
    } else {
      return
    }
    let now = Date()
    let writing = count > 0
    let due =
      force || (writing && !lastWasWriting) || lastEmit == .distantPast
      || now.timeIntervalSince(lastEmit) >= Self.minimumInterval
      || (writing && (lastCount < 0 || count - lastCount >= Self.characterThreshold))
    guard due else { return }
    do {
      try onStreamProgress(progress)
      lastEmit = now
      lastWasWriting = writing
      if writing { lastCount = count }
    } catch {
      // 进度是观测,不得成为完成路径的失败源。
    }
  }
}

/// Responses 错误的统一映射:只认已列出的机器码,未知码保留状态与码本身,不解析自由文本。
enum ChatGPTResponsesErrorMapper {
  static func kind(forCode code: String) -> ChatGPTPlanServiceError.Kind? {
    switch code {
    case "subscription_sharing_usage_limit_exceeded": return .usageLimitExceeded
    case "subscription_sharing_usage_unavailable": return .usageUnavailable
    case "subscription_sharing_user_not_eligible": return .notEligible
    case "subscription_sharing_unsupported_capability": return .unsupportedCapability
    case "subscription_sharing_route_not_supported": return .routeNotSupported
    case "subscription_sharing_invalid_user": return .invalidUser
    case "chatpass_v2_scope_not_authorized", "chatpass_v2_invalid_authorization_context":
      return .notAuthorized
    case "subscription_sharing_user_unavailable": return .userUnavailable
    default: return nil
    }
  }

  static func map(_ error: Error) -> Error {
    if let http = error as? OpenAIResponsesHTTPFailure { return serviceError(http) }
    guard let stream = error as? OpenAIResponsesStreamFailure else { return error }
    switch stream.kind {
    case .failed:
      return ChatGPTPlanServiceError(
        kind: stream.code.flatMap(kind(forCode:)) ?? .responseFailed,
        code: stream.code, param: stream.param)
    case .incomplete:
      return ChatGPTPlanServiceError(kind: .responseIncomplete, code: stream.code)
    case .refused:
      return ChatGPTPlanServiceError(kind: .refused)
    }
  }

  static func serviceError(status: Int, body: Data, requestID: String?) -> ChatGPTPlanServiceError {
    serviceError(OpenAIResponsesHTTPFailure(status: status, body: body, requestID: requestID))
  }

  private static func serviceError(_ error: OpenAIResponsesHTTPFailure) -> ChatGPTPlanServiceError {
    let kind: ChatGPTPlanServiceError.Kind =
      error.code.flatMap(kind(forCode:))
      ?? ([401, 403, 503].contains(error.status) ? .admissionRejected : .other)
    return ChatGPTPlanServiceError(
      kind: kind, httpStatus: error.status, code: error.code, param: error.param,
      requestID: error.requestID)
  }
}

/// 本进程内已被服务端拒绝 `reasoning.summary` 的模型。不落盘:下次启动重新探测一次,
/// 代价至多是一条开流前就被拒的请求。
final class ReasoningSummaryRejections: Sendable {
  static let shared = ReasoningSummaryRejections()

  private let models = Mutex<Set<String>>([])

  func contains(_ model: String) -> Bool { models.withLock { $0.contains(model) } }
  func insert(_ model: String) { _ = models.withLock { $0.insert(model) } }
}
