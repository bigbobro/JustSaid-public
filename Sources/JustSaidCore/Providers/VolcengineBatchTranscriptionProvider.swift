import Foundation
import OSLog

public enum VolcengineSpeechAuthentication: Equatable, Sendable {
  case apiKey(String)
  case legacy(appID: String, accessToken: String)
}

public enum VolcengineHotwordContextEncoding: Equatable, Sendable {
  /// 历史版官方示例：`context` 的值是内嵌 JSON 字符串。
  case jsonString
  /// 新版字段表同时把 `context` 描述为对象；留给真实凭证切换验证。
  case object
}

public struct VolcengineBatchTranscriptionConfiguration: Equatable, Sendable {
  public let authentication: VolcengineSpeechAuthentication
  public let resourceID: String
  public let endpoint: URL
  public let hotwordContextEncoding: VolcengineHotwordContextEncoding

  public init(
    authentication: VolcengineSpeechAuthentication,
    resourceID: String = "volc.bigasr.auc",
    endpoint: URL = URL(string: "https://openspeech.bytedance.com")!,
    hotwordContextEncoding: VolcengineHotwordContextEncoding = .jsonString
  ) {
    self.authentication = authentication
    self.resourceID = resourceID
    self.endpoint = endpoint
    self.hotwordContextEncoding = hotwordContextEncoding
  }
}

public enum VolcengineBatchTranscriptionError: LocalizedError, Sendable {
  case exactlyOneAudioURLRequired
  case missingTaskID
  case malformedResponse
  case serviceFailed(code: String, message: String, logID: String)
  case insecureEndpoint
  case insecureAudioURL

  public var errorDescription: String? {
    switch self {
    case .exactlyOneAudioURLRequired:
      return "火山录音文件识别每个任务只接受一个音频 URL"
    case .missingTaskID:
      return "火山录音文件识别没有返回 task_id"
    case .malformedResponse:
      return "火山录音文件识别返回格式无法解析"
    case .serviceFailed(let code, let message, let logID):
      return "火山状态码 \(code)(\(message)),logid=\(logID)"
    case .insecureEndpoint:
      return "火山录音文件识别端点必须使用 HTTPS"
    case .insecureAudioURL:
      return "交给火山录音文件识别的音频 URL 必须使用 HTTPS"
    }
  }
}

public struct VolcengineBatchTranscriptionProvider: BatchTranscriptionProvider {
  /// D4 `volc-batch`:提交/查询的 HTTP 层证据。request_id 是客户端随机 UUID,可 public;
  /// 供应商 message 是自由文本走 private;签名 URL 与凭证绝不进日志。
  private static let logger = Logger(
    subsystem: "com.justsaid.app",
    category: "volc-batch"
  )

  /// 每个任务上一次观察到的 vendorState(排队/处理中):只在状态变化时打一条 notice,
  /// 30s 轮询的重复态不刷日志。进程内存,不落盘。
  private final class VendorStateTracker: @unchecked Sendable {
    static let shared = VendorStateTracker()
    private let lock = NSLock()
    private var lastStates: [String: String] = [:]

    /// 返回 true = 状态相对上次有变化(或首次观察),值得打一条日志。
    func observe(_ state: String, for jobID: String) -> Bool {
      lock.lock()
      defer { lock.unlock() }
      guard lastStates[jobID] != state else { return false }
      lastStates[jobID] = state
      return true
    }

    func forget(_ jobID: String) {
      lock.lock()
      lastStates.removeValue(forKey: jobID)
      lock.unlock()
    }
  }

  /// 日语、韩语会议的组合任务里,先转完的那几笔在等主稿期间不再重复下载结果。
  /// 进程内存,组合任务整体到终态就清掉;重启后照常重新查询。
  // Safety invariant: lock-protected state(`statuses` 只在 `lock` 内读写)。
  private final class CompletedPartCache: @unchecked Sendable {
    static let shared = CompletedPartCache()
    private let lock = NSLock()
    private var statuses: [String: BatchTranscriptionStatus] = [:]

    func status(for requestID: String) -> BatchTranscriptionStatus? {
      lock.lock()
      defer { lock.unlock() }
      return statuses[requestID]
    }

    func store(_ status: BatchTranscriptionStatus, for requestID: String) {
      lock.lock()
      statuses[requestID] = status
      lock.unlock()
    }

    func forget(_ requestIDs: [String]) {
      lock.lock()
      for requestID in requestIDs { statuses.removeValue(forKey: requestID) }
      lock.unlock()
    }
  }

  public let providerID = "volcengine-doubao-asr"
  public let model: String

  private let configuration: VolcengineBatchTranscriptionConfiguration
  private let transport: any HTTPTransport
  private let requestID: @Sendable () -> UUID
  private let dictionaryStore: DictionaryStore

  public init(
    configuration: VolcengineBatchTranscriptionConfiguration,
    transport: any HTTPTransport = URLSessionHTTPTransport(),
    requestID: @escaping @Sendable () -> UUID = { UUID() },
    dictionaryStore: DictionaryStore = DictionaryStore()
  ) {
    self.configuration = configuration
    self.transport = transport
    self.requestID = requestID
    self.dictionaryStore = dictionaryStore
    model = configuration.resourceID
  }

  public func submit(
    audioFiles: [URL],
    language: BatchLanguageDecision,
    enableChannelSplit: Bool,
    audioFormat: String
  ) async throws -> BatchTranscriptionJob {
    try await submit(
      audioFiles: audioFiles,
      language: language,
      enableChannelSplit: enableChannelSplit,
      audioFormat: audioFormat,
      requestID: nil
    )
  }

  /// `requestID` 非 nil 时复用管线预生成并已落盘的任务身份(08-13 可观测单 R2);
  /// nil 时自生成,行为与旧签名逐字节等同。
  public func submit(
    audioFiles: [URL],
    language: BatchLanguageDecision,
    enableChannelSplit: Bool,
    audioFormat: String,
    requestID injectedRequestID: String?
  ) async throws -> BatchTranscriptionJob {
    try await submit(
      audioFiles: audioFiles,
      language: language,
      enableChannelSplit: enableChannelSplit,
      audioFormat: audioFormat,
      requestID: injectedRequestID,
      detectionChunks: []
    )
  }

  /// `.autoLang`(日语、韩语)整场不传 language 转一遍作主稿(用注入的 request_id),
  /// 再开 `enable_auto_lang` 逐段各转一遍(没有分段时整场一笔)。返回的任务身份是
  /// `段1@起点秒+段2@起点秒+…+主稿`,管线照常落盘,跨重启续查拿回同一串即可全查。
  /// 主稿放最后:界面、阶段记录与诊断包都取任务身份的后 8 位,显示的就是主稿的。
  /// 查询时全部到终态才合并(`MixedLanguageTranscriptMerger`)。自动判语种那几笔提交失败时
  /// 只用主稿,不让已计费的主稿白跑。
  public func submit(
    audioFiles: [URL],
    language: BatchLanguageDecision,
    enableChannelSplit: Bool,
    audioFormat: String,
    requestID injectedRequestID: String?,
    detectionChunks: [BatchDetectionChunk]
  ) async throws -> BatchTranscriptionJob {
    guard language == .autoLang else {
      return try await submitSingle(
        audioFiles: audioFiles,
        language: language,
        enableChannelSplit: enableChannelSplit,
        audioFormat: audioFormat,
        requestID: injectedRequestID
      )
    }
    let primary = try await submitSingle(
      audioFiles: audioFiles,
      language: .auto,
      enableChannelSplit: enableChannelSplit,
      audioFormat: audioFormat,
      requestID: injectedRequestID
    )
    let chunks =
      detectionChunks.isEmpty
      ? audioFiles.first.map { [BatchDetectionChunk(url: $0, offset: 0)] } ?? []
      : detectionChunks
    var parts: [String] = []
    do {
      for chunk in chunks {
        let detected = try await submitSingle(
          audioFiles: [chunk.url],
          language: .autoLang,
          enableChannelSplit: enableChannelSplit,
          audioFormat: detectionChunks.isEmpty ? audioFormat : "m4a",
          requestID: nil
        )
        parts.append(
          detected.submissionRequestID + Self.offsetSeparator
            + String(format: "%.3f", chunk.offset)
        )
      }
    } catch {
      // 已提交的分段照样查;一段都没交上就只用主稿。
      Self.logger.error(
        "自动判语种分段提交失败 request_id=\(primary.submissionRequestID, privacy: .public) submitted=\(parts.count, privacy: .public)/\(chunks.count, privacy: .public) error=\(Self.summarize(error), privacy: .private)"
      )
      if parts.isEmpty { return primary }
      // 没交上的段留占位,查询时按失败段处理:那段用主稿;主稿也失败时整体失败,
      // 不拿已交的几段冒充整场。
      for chunk in chunks.dropFirst(parts.count) {
        parts.append(
          Self.unsubmittedChunkID + Self.offsetSeparator
            + String(format: "%.3f", chunk.offset)
        )
      }
    }
    let compositeID = (parts + [primary.submissionRequestID])
      .joined(separator: Self.compositeSeparator)
    return BatchTranscriptionJob(
      id: compositeID,
      submissionRequestID: compositeID,
      billedAudioPasses: 2
    )
  }

  private static let compositeSeparator = "+"
  private static let offsetSeparator = "@"
  private static let unsubmittedChunkID = "unsubmitted"

  private func submitSingle(
    audioFiles: [URL],
    language: BatchLanguageDecision,
    enableChannelSplit: Bool,
    audioFormat: String,
    requestID injectedRequestID: String?
  ) async throws -> BatchTranscriptionJob {
    guard audioFiles.count == 1, let audioURL = audioFiles.first else {
      throw VolcengineBatchTranscriptionError.exactlyOneAudioURLRequired
    }
    guard configuration.endpoint.scheme?.lowercased() == "https" else {
      throw VolcengineBatchTranscriptionError.insecureEndpoint
    }
    guard audioURL.scheme?.lowercased() == "https" else {
      throw VolcengineBatchTranscriptionError.insecureAudioURL
    }
    var request = URLRequest(
      url: configuration.endpoint
        .appendingPathComponent("api/v3/auc/bigmodel/submit")
    )
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    addAuthenticationHeaders(to: &request)
    request.setValue(configuration.resourceID, forHTTPHeaderField: "X-Api-Resource-Id")
    // SeedASR 以客户端生成的 X-Api-Request-Id 作为任务标识:提交与轮询必须复用同一值,
    // 服务端不在响应体返回 task_id(2026-07-29 真实接口实测确认)。
    let submissionRequestID = injectedRequestID ?? requestID().uuidString
    request.setValue(submissionRequestID, forHTTPHeaderField: "X-Api-Request-Id")
    request.setValue("-1", forHTTPHeaderField: "X-Api-Sequence")
    // 主体与称呼都进热词:它们都是会被说出口的真词(人物主体模型,2026-07-30)。
    let hotwords = try dictionaryStore.loadEntries().flatMap(\.allSpokenForms)
    // 导入源可能是 mp3/wav 等;空串回落 m4a,既有本机录制行为不变。
    let trimmed = audioFormat.trimmingCharacters(in: .whitespacesAndNewlines)
    let resolvedFormat = trimmed.isEmpty ? "m4a" : trimmed
    request.httpBody = try JSONEncoder().encode(
      SubmitRequest(
        audio: AudioRequest(
          url: audioURL.absoluteString,
          format: resolvedFormat,
          language: language.apiLanguage,
          channelCount: enableChannelSplit ? 2 : 1
        ),
        request: RecognitionRequest(
          modelName: "bigmodel",
          showUtterances: true,
          showVolume: true,
          enablePunctuation: true,
          enableSpeakerInfo: true,
          enableGenderDetection: true,
          enableChannelSplit: enableChannelSplit,
          vadSegment: true,
          enableITN: true,
          enableDDC: false,
          // 只在 .autoLang 时出现;其余语种的提交体与改动前逐字节相同。
          enableAutoLanguage: language.enablesProviderLanguageDetection ? true : nil,
          corpus: Corpus.make(
            hotwords: hotwords,
            encoding: configuration.hotwordContextEncoding
          )
        )
      )
    )
    let data: Data
    let response: HTTPURLResponse
    do {
      (data, response) = try await transport.validatedData(for: request)
    } catch {
      // HTTP 层失败留痕(R4):状态码/错误摘要;正文与凭证不进日志。
      Self.logger.error(
        "submit 传输失败 request_id=\(submissionRequestID, privacy: .public) error=\(Self.summarize(error), privacy: .private)"
      )
      throw error
    }
    do {
      try requireSuccessStatus(from: response)
    } catch let error as VolcengineBatchTranscriptionError {
      if case .serviceFailed(let code, let message, let logID) = error {
        Self.logger.error(
          "submit 被拒 request_id=\(submissionRequestID, privacy: .public) code=\(code, privacy: .public) logid=\(logID, privacy: .public) message=\(String(message.prefix(500)), privacy: .private)"
        )
      }
      throw error
    }
    guard let response = try? JSONDecoder().decode(SubmitResponse.self, from: data) else {
      Self.logger.error(
        "submit 响应无法解析 request_id=\(submissionRequestID, privacy: .public)"
      )
      throw VolcengineBatchTranscriptionError.malformedResponse
    }
    let serverTaskID = response.taskID ?? response.result?.taskID
    let taskID = (serverTaskID?.isEmpty == false) ? serverTaskID! : submissionRequestID
    Self.logger.notice(
      "submit 成功 request_id=\(submissionRequestID, privacy: .public) task_id=\(taskID, privacy: .public) resource=\(configuration.resourceID, privacy: .public)"
    )
    return BatchTranscriptionJob(
      id: taskID,
      submissionRequestID: submissionRequestID
    )
  }

  public func status(
    for job: BatchTranscriptionJob
  ) async throws -> BatchTranscriptionStatus {
    let parts = job.id.components(separatedBy: Self.compositeSeparator)
    guard parts.count >= 2, parts.allSatisfy({ !$0.isEmpty }) else {
      return try await singleStatus(for: job)
    }
    let requestIDs = parts.map { $0.components(separatedBy: Self.offsetSeparator)[0] }
    func partStatus(_ requestID: String) async throws -> BatchTranscriptionStatus {
      if requestID == Self.unsubmittedChunkID { return .failed("分段未提交") }
      if let cached = CompletedPartCache.shared.status(for: requestID) { return cached }
      let status = try await singleStatus(for: BatchTranscriptionJob(id: requestID))
      switch status {
      case .completed, .failed: CompletedPartCache.shared.store(status, for: requestID)
      case .pending, .processing: break
      }
      return status
    }
    let primary = try await partStatus(requestIDs[requestIDs.count - 1])
    var detected: [(status: BatchTranscriptionStatus, offset: TimeInterval)] = []
    for part in parts.dropLast() {
      let pieces = part.components(separatedBy: Self.offsetSeparator)
      let offset = pieces.count == 2 ? TimeInterval(pieces[1]) ?? 0 : 0
      detected.append((try await partStatus(pieces[0]), offset))
    }
    let statuses = [primary] + detected.map(\.status)
    let terminal = statuses.filter {
      switch $0 {
      case .completed, .failed: return true
      case .pending, .processing: return false
      }
    }
    guard terminal.count == statuses.count else {
      return statuses.allSatisfy({ $0 == .pending }) ? .pending : .processing
    }
    CompletedPartCache.shared.forget(requestIDs)
    var detectedSegments: [BatchTranscriptSegment] = []
    var failedChunks = 0
    for (index, (status, offset)) in detected.enumerated() {
      guard case .completed(let segments) = status else {
        failedChunks += 1
        continue
      }
      // 各段各自做说话人分离,段 1 的「1」和段 2 的「1」不是同一个人:编号加段号前缀,
      // 合并时再按重叠对到主稿编号。
      detectedSegments += segments.map {
        BatchTranscriptSegment(
          t0: $0.t0 + offset,
          t1: $0.t1 + offset,
          // 火山没给说话人的句子保持空,下游按「我/其他人」处理,不编出一个人。
          speaker: $0.speaker.isEmpty ? "" : "\(index + 1)#\($0.speaker)",
          text: $0.text,
          source: $0.source,
          volumeDB: $0.volumeDB,
          gender: $0.gender
        )
      }
    }
    if failedChunks > 0 {
      Self.logger.error(
        "自动判语种分段失败 \(failedChunks, privacy: .public)/\(detected.count, privacy: .public),失败段只用主稿 request_id=\(job.id, privacy: .public)"
      )
    }
    switch primary {
    case .completed(let primarySegments):
      let merged = MixedLanguageTranscriptMerger.merge(
        primary: primarySegments,
        detected: detectedSegments
      )
      Self.logger.notice(
        "主稿与自动判语种合并 request_id=\(job.id, privacy: .public) primary=\(primarySegments.count, privacy: .public) detected=\(detectedSegments.count, privacy: .public) merged=\(merged.count, privacy: .public)"
      )
      return .completed(merged)
    case .failed(let detail):
      guard failedChunks == 0, !detectedSegments.isEmpty else {
        return .failed(detail)
      }
      Self.logger.error(
        "主稿任务失败,只用自动判语种结果 request_id=\(job.id, privacy: .public)"
      )
      return .completed(
        MixedLanguageTranscriptMerger.renumberingSpeakers(
          detectedSegments.sorted { $0.t0 < $1.t0 }
        )
      )
    case .pending, .processing:
      return .processing
    }
  }

  private func singleStatus(
    for job: BatchTranscriptionJob
  ) async throws -> BatchTranscriptionStatus {
    guard configuration.endpoint.scheme?.lowercased() == "https" else {
      throw VolcengineBatchTranscriptionError.insecureEndpoint
    }
    var request = URLRequest(
      url: configuration.endpoint
        .appendingPathComponent("api/v3/auc/bigmodel/query")
    )
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    addAuthenticationHeaders(to: &request)
    request.setValue(configuration.resourceID, forHTTPHeaderField: "X-Api-Resource-Id")
    request.setValue(job.id, forHTTPHeaderField: "X-Api-Request-Id")
    request.httpBody = Data("{}".utf8)

    let data: Data
    let response: HTTPURLResponse
    do {
      (data, response) = try await transport.validatedData(for: request)
    } catch {
      Self.logger.error(
        "query 传输失败 request_id=\(job.id, privacy: .public) error=\(Self.summarize(error), privacy: .private)"
      )
      throw error
    }
    guard
      let statusCode = response.value(forHTTPHeaderField: "X-Api-Status-Code")
    else {
      Self.logger.error(
        "query 响应缺 X-Api-Status-Code request_id=\(job.id, privacy: .public)"
      )
      throw VolcengineBatchTranscriptionError.malformedResponse
    }
    switch statusCode {
    case "20000001":
      logVendorStateChange("processing", jobID: job.id)
      return .processing
    case "20000002":
      logVendorStateChange("queued", jobID: job.id)
      return .pending
    case "20000003":
      Self.logger.notice(
        "query 完成(静音空结果) request_id=\(job.id, privacy: .public)"
      )
      VendorStateTracker.shared.forget(job.id)
      return .completed([])
    case "20000000":
      guard
        let result = try? JSONDecoder().decode(QueryResponse.self, from: data),
        let utterances = result.result?.utterances
      else {
        Self.logger.error(
          "query 完成但结果无法解析 request_id=\(job.id, privacy: .public)"
        )
        throw VolcengineBatchTranscriptionError.malformedResponse
      }
      let segments =
        utterances.map {
          BatchTranscriptSegment(
            t0: $0.startTime / 1_000,
            t1: $0.endTime / 1_000,
            speaker: $0.additions?.speaker?.stringValue ?? "",
            text: $0.text,
            source: Self.source(for: $0.additions?.channelID?.stringValue),
            volumeDB: Self.volumeDB(for: $0.additions?.volume?.stringValue),
            gender: Self.gender(for: $0.additions?.gender?.stringValue)
          )
        }
      Self.logger.notice(
        "query 完成 request_id=\(job.id, privacy: .public) utterances=\(segments.count, privacy: .public)"
      )
      VendorStateTracker.shared.forget(job.id)
      return .completed(segments)
    case "55000031":
      let message = headerValue("X-Api-Message", from: response)
      let logID = headerValue("X-Tt-Logid", from: response)
      Self.logger.error(
        "query 服务繁忙 request_id=\(job.id, privacy: .public) code=\(statusCode, privacy: .public) logid=\(logID, privacy: .public) message=\(String(message.prefix(500)), privacy: .private)"
      )
      throw VolcengineBatchTranscriptionError.serviceFailed(
        code: statusCode,
        message: message,
        logID: logID
      )
    default:
      let detail = failureDetail(statusCode: statusCode, response: response)
      Self.logger.error(
        "query 终态失败 request_id=\(job.id, privacy: .public) code=\(statusCode, privacy: .public) logid=\(headerValue("X-Tt-Logid", from: response), privacy: .public) message=\(String(headerValue("X-Api-Message", from: response).prefix(500)), privacy: .private)"
      )
      VendorStateTracker.shared.forget(job.id)
      return .failed(detail)
    }
  }

  /// 只在 vendorState 变化时打一条(排队→处理中);30s 轮询的重复态不刷日志。
  private func logVendorStateChange(_ state: String, jobID: String) {
    guard VendorStateTracker.shared.observe(state, for: jobID) else { return }
    Self.logger.notice(
      "query 状态变化 request_id=\(jobID, privacy: .public) state=\(state, privacy: .public)"
    )
  }

  /// 错误摘要(≤500 字符):LocalizedError 文案或类型描述,不携带请求体。
  private static func summarize(_ error: Error) -> String {
    String(error.localizedDescription.prefix(500))
  }

  private func addAuthenticationHeaders(to request: inout URLRequest) {
    switch configuration.authentication {
    case .apiKey(let key):
      request.setValue(key, forHTTPHeaderField: "X-Api-Key")
    case .legacy(let appID, let accessToken):
      request.setValue(appID, forHTTPHeaderField: "X-Api-App-Key")
      request.setValue(accessToken, forHTTPHeaderField: "X-Api-Access-Key")
    }
  }

  private static func source(for channelID: String?) -> AudioSource? {
    switch channelID?.trimmingCharacters(in: .whitespacesAndNewlines) {
    case "1":
      return .me
    case "2":
      return .others
    default:
      return nil
    }
  }

  private static func volumeDB(for value: String?) -> Double? {
    guard
      let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
      let volume = Double(value),
      volume.isFinite
    else {
      return nil
    }
    return volume
  }

  private static func gender(for value: String?) -> SpeakerGender? {
    guard
      let value = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        .lowercased()
    else {
      return nil
    }
    return SpeakerGender(rawValue: value)
  }

  private func requireSuccessStatus(from response: HTTPURLResponse) throws {
    guard
      let statusCode = response.value(forHTTPHeaderField: "X-Api-Status-Code")
    else {
      throw VolcengineBatchTranscriptionError.malformedResponse
    }
    guard statusCode == "20000000" else {
      throw VolcengineBatchTranscriptionError.serviceFailed(
        code: statusCode,
        message: headerValue("X-Api-Message", from: response),
        logID: headerValue("X-Tt-Logid", from: response)
      )
    }
  }

  private func failureDetail(
    statusCode: String,
    response: HTTPURLResponse
  ) -> String {
    "火山状态码 \(statusCode)(\(headerValue("X-Api-Message", from: response))),"
      + "logid=\(headerValue("X-Tt-Logid", from: response))"
  }

  private func headerValue(
    _ name: String,
    from response: HTTPURLResponse
  ) -> String {
    guard
      let value = response.value(forHTTPHeaderField: name)?
        .trimmingCharacters(in: .whitespacesAndNewlines),
      !value.isEmpty
    else {
      return "无"
    }
    return value
  }
}

private struct SubmitRequest: Encodable {
  let audio: AudioRequest
  let request: RecognitionRequest
}

private struct AudioRequest: Encodable {
  let url: String
  let format: String
  let language: String?
  let channelCount: Int

  enum CodingKeys: String, CodingKey {
    case url
    case format
    case language
    case channelCount = "channel"
  }
}

private struct RecognitionRequest: Encodable {
  let modelName: String
  let showUtterances: Bool
  let showVolume: Bool
  let enablePunctuation: Bool
  let enableSpeakerInfo: Bool
  let enableGenderDetection: Bool
  let enableChannelSplit: Bool
  let vadSegment: Bool
  let enableITN: Bool
  let enableDDC: Bool
  let enableAutoLanguage: Bool?
  let corpus: Corpus?

  enum CodingKeys: String, CodingKey {
    case modelName = "model_name"
    case showUtterances = "show_utterances"
    case showVolume = "show_volume"
    case enablePunctuation = "enable_punc"
    case enableSpeakerInfo = "enable_speaker_info"
    case enableGenderDetection = "enable_gender_detection"
    case enableChannelSplit = "enable_channel_split"
    case vadSegment = "vad_segment"
    case enableITN = "enable_itn"
    case enableDDC = "enable_ddc"
    case enableAutoLanguage = "enable_auto_lang"
    case corpus
  }
}

private struct Corpus: Encodable {
  let context: HotwordContext?

  enum CodingKeys: String, CodingKey {
    case context
  }

  /// 词典为空就整个不发 `corpus`——多发一个空字段等于把「没配热词」说成「配了空热词」,
  /// 供应商侧的行为没有保证。
  /// (供应商侧热词词表通道 N3 已被用户否决——供应商绑定,2026-07-30;词典别名机制是中立正解。)
  static func make(
    hotwords: [String],
    encoding: VolcengineHotwordContextEncoding
  ) -> Corpus? {
    guard !hotwords.isEmpty else { return nil }
    return Corpus(
      context: HotwordContext(words: hotwords, encoding: encoding)
    )
  }
}

private enum HotwordContext: Encodable {
  case jsonString(HotwordPayload)
  case object(HotwordPayload)

  init(
    words: [String],
    encoding: VolcengineHotwordContextEncoding
  ) {
    let payload = HotwordPayload(
      hotwords: words.map(Hotword.init(word:))
    )
    switch encoding {
    case .jsonString:
      self = .jsonString(payload)
    case .object:
      self = .object(payload)
    }
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    switch self {
    case .jsonString(let payload):
      let data = try JSONEncoder().encode(payload)
      guard let value = String(data: data, encoding: .utf8) else {
        throw EncodingError.invalidValue(
          payload,
          EncodingError.Context(
            codingPath: encoder.codingPath,
            debugDescription: "热词 context 无法编码为 UTF-8"
          )
        )
      }
      try container.encode(value)
    case .object(let payload):
      try container.encode(payload)
    }
  }
}

private struct HotwordPayload: Encodable {
  let hotwords: [Hotword]
}

private struct Hotword: Encodable {
  let word: String
}

private struct SubmitResponse: Decodable {
  struct Result: Decodable {
    let taskID: String?

    enum CodingKeys: String, CodingKey {
      case taskID = "task_id"
    }
  }

  let taskID: String?
  let result: Result?

  enum CodingKeys: String, CodingKey {
    case taskID = "task_id"
    case result
  }
}

private struct QueryResponse: Decodable {
  struct Result: Decodable {
    let utterances: [Utterance]?
  }

  struct Utterance: Decodable {
    struct Additions: Decodable {
      let speaker: FlexibleString?
      let channelID: FlexibleString?
      let volume: FlexibleString?
      let gender: FlexibleString?

      enum CodingKeys: String, CodingKey {
        case speaker
        case channelID = "channel_id"
        case volume
        case gender
      }

      init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        speaker = try? container.decode(FlexibleString.self, forKey: .speaker)
        channelID = try? container.decode(FlexibleString.self, forKey: .channelID)
        volume = try? container.decode(FlexibleString.self, forKey: .volume)
        gender = try? container.decode(FlexibleString.self, forKey: .gender)
      }
    }

    let startTime: Double
    let endTime: Double
    let text: String
    let additions: Additions?

    enum CodingKeys: String, CodingKey {
      case startTime = "start_time"
      case endTime = "end_time"
      case text
      case additions
    }
  }

  let result: Result?
}

private enum FlexibleString: Decodable {
  case string(String)
  case integer(Int)
  case double(Double)

  init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    if let value = try? container.decode(String.self) {
      self = .string(value)
    } else if let value = try? container.decode(Int.self) {
      self = .integer(value)
    } else {
      self = .double(try container.decode(Double.self))
    }
  }

  var stringValue: String {
    switch self {
    case .string(let value):
      return value
    case .integer(let value):
      return String(value)
    case .double(let value):
      return String(value)
    }
  }
}
