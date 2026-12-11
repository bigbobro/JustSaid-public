import Foundation

/// Shared Responses wire format. Authentication, request policy and error projection stay with the adapter.
enum OpenAIResponses {
  static func complete(
    _ urlRequest: URLRequest, transport: any HTTPTransport, firstFrameTimeout: TimeInterval?,
    progressTimeout: TimeInterval?, onStreamProgress: (@Sendable (LLMStreamProgress) throws -> Void)?,
    timeline: ResponsesStreamTimeline, allowsWebSearch: Bool, reasoningExecution: LLMReasoningExecution,
    gatewayOrigin: URL? = nil
  ) async throws -> LLMResponse {
    let accumulated = try await LLMStreamLiveness.run(
      firstFrameTimeout: firstFrameTimeout, progressTimeout: progressTimeout,
      open: { try await openStream(urlRequest, transport: transport, gatewayOrigin: gatewayOrigin) },
      consume: { opened, hooks in
        try await consume(
          opened.lines, hooks: hooks, onStreamProgress: onStreamProgress, timeline: timeline,
          allowsWebSearch: allowsWebSearch,
          unframedResponse: gatewayOrigin != nil && opened.response.statusCode == 200
            ? opened.response : nil)
      })
    return try response(
      from: accumulated, reasoningExecution: reasoningExecution, allowsWebSearch: allowsWebSearch)
  }

  static func makeRequest(
    _ request: LLMRequest, endpoint: URL, model: String, bearer: String,
    reasoningEffort: String?, includeSummary: Bool = false, idleTimeout: TimeInterval
  ) throws -> URLRequest {
    var urlRequest = URLRequest(
      url: endpoint,
      cachePolicy: .reloadIgnoringLocalAndRemoteCacheData,
      timeoutInterval: idleTimeout)
    urlRequest.httpMethod = "POST"
    urlRequest.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
    urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
    urlRequest.setValue("text/event-stream", forHTTPHeaderField: "Accept")
    // JSON mode validates input messages, not instructions, for an explicit JSON request.
    let input =
      request.expectsJSON
      ? "Respond with JSON matching the requested structure.\n\n" + request.userPrompt
      : request.userPrompt
    var body: [String: Any] = [
      "model": model,
      // 每次请求自带所需上下文;system 角色消息会被拒,系统提示放 instructions。
      "input": [["role": "user", "content": input]],
      "store": false,
      "stream": true,
    ]
    if let reasoningEffort {
      var reasoning = ["effort": reasoningEffort]
      if includeSummary { reasoning["summary"] = "auto" }
      body["reasoning"] = reasoning
    }
    let instructions = request.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
    if !instructions.isEmpty { body["instructions"] = request.systemPrompt }
    if request.expectsJSON { body["text"] = ["format": ["type": "json_object"]] }
    if request.allowsWebSearch { body["tools"] = [["type": "web_search"]] }
    urlRequest.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    return urlRequest
  }

  /// 开流;非 2xx 读有界错误体并映射成带状态、机器码与请求 ID 的错误(不保留正文)。
  private static func openStream(
    _ request: URLRequest, transport: any HTTPTransport, gatewayOrigin: URL?
  ) async throws -> (lines: AsyncThrowingStream<String, Error>, response: HTTPURLResponse) {
    let stream: AsyncThrowingStream<String, Error>
    let response: HTTPURLResponse
    if let gatewayOrigin, let sessionTransport = transport as? URLSessionHTTPTransport {
      (stream, response) = try await sessionTransport.lines(
        for: request, delegate: SameOriginRedirect(origin: gatewayOrigin))
    } else {
      (stream, response) = try await transport.lines(for: request)
    }
    guard (200..<300).contains(response.statusCode) else {
      var body = ""
      for try await line in stream {
        body += line + "\n"
        if body.utf8.count >= OpenAIResponsesHTTPFailure.bodyLimit { break }
      }
      throw OpenAIResponsesHTTPFailure(
        status: response.statusCode, body: Data(body.utf8), requestID: response.requestID)
    }
    return (stream, response)
  }

  private struct Accumulated: Sendable {
    var content = ""
    var refusal = ""
    var hasReasoningSummary = false
    var completed = false
    var inputTokens: Int?
    var outputTokens: Int?
    var cachedTokens: Int?
    var reasoningTokens: Int?
    var sawWebSearchCall = false
    var webCitations = LLMWebCitationCollector()
    var citationSpans: [URL: Set<Range<Int>>] = [:]
    /// 每段 `output_text`(消息 ID 加内容下标)在 `content` 里的起点,按码位计。
    /// `url_citation` 的位置相对所在那段,换算到整段正文要加上它。
    var textSegmentStarts: [String: Int] = [:]
    var webSearchCalls: Int?
    var webSearchQueries: [String] = []
    var webPageActions: Int?
    var webOpenedURLs: [URL] = []

    mutating func readWebOutput(
      _ output: [[String: Any]], streamedCalls: [[String: Any]], pendingCallIDs: Set<String>
    ) {
      let hasFinalMessage = output.contains { item in
        guard item["type"] as? String == "message" else { return false }
        return Self.messageTextParts(item).contains { ($0["text"] as? String)?.isEmpty == false }
      }
      var searchCalls = 0
      var pageActions = 0
      var seenCalls = Set<String>()
      var callsWithQueries = Set<String>()
      var seenPages = Set<URL>()
      var allCallIDs = pendingCallIDs
      var unidentifiedCall = false
      // done 事件含最终工具信息。完成快照补充缺项，同一个工具 ID 只计一次。
      for item in streamedCalls + output {
        if item["type"] as? String == "message" { readWebCitations(item) }
        guard item["type"] as? String == "web_search_call" else { continue }
        sawWebSearchCall = true
        guard let id = item["id"] as? String, !id.isEmpty else {
          unidentifiedCall = true
          continue
        }
        allCallIDs.insert(id)
        guard let action = item["action"] as? [String: Any], let type = action["type"] as? String
        else { continue }
        switch type {
        case "search":
          if seenCalls.insert(id).inserted { searchCalls += 1 }
          let queries = (action["queries"] as? [String]) ?? (action["query"] as? String).map { [$0] } ?? []
          if !queries.isEmpty, callsWithQueries.insert(id).inserted {
            webSearchQueries += queries
          }
        case "open_page", "find_in_page":
          if seenCalls.insert(id).inserted { pageActions += 1 }
          if let url = Self.webURL(action["url"]), seenPages.insert(url).inserted {
            webOpenedURLs.append(url)
          }
        default: break
        }
      }
      let hasCompleteInventory = hasFinalMessage && !unidentifiedCall && allCallIDs == seenCalls
      webSearchCalls = searchCalls > 0 || hasCompleteInventory ? searchCalls : nil
      webPageActions = pageActions > 0 || hasCompleteInventory ? pageActions : nil
    }

    mutating func readWebCitations(_ message: [String: Any]) {
      let itemID = message["id"] as? String
      for (index, part) in (message["content"] as? [[String: Any]] ?? []).enumerated()
      where part["type"] as? String == "output_text" {
        for annotation in part["annotations"] as? [[String: Any]] ?? [] {
          appendWebCitation(annotation, itemID: itemID, contentIndex: index)
        }
      }
    }

    static func segmentKey(itemID: String?, contentIndex: Int?) -> String {
      "\(itemID ?? "")#\(contentIndex ?? 0)"
    }

    /// 这条位置所在那段的起点;只有一段且接口没说是哪段时就是它,说了却没收到过这段的正文时不知道。
    func segmentStart(itemID: String?, contentIndex: Int?) -> Int? {
      if let start = textSegmentStarts[Self.segmentKey(itemID: itemID, contentIndex: contentIndex)] {
        return start
      }
      guard itemID == nil, textSegmentStarts.count <= 1 else { return nil }
      return textSegmentStarts.values.first ?? 0
    }

    mutating func appendWebCitation(
      _ annotation: [String: Any], itemID: String? = nil, contentIndex: Int? = nil
    ) {
      guard annotation["type"] as? String == "url_citation",
        let url = Self.webURL(annotation["url"])
      else { return }
      webCitations.addURLCitation(
        url: url, title: annotation["title"] as? String,
        endIndex: (annotation["end_index"] as? NSNumber)?.intValue,
        segmentStart: segmentStart(itemID: itemID, contentIndex: contentIndex))
      if let segment = segmentStart(itemID: itemID, contentIndex: contentIndex),
        let start = (annotation["start_index"] as? NSNumber)?.intValue,
        let end = (annotation["end_index"] as? NSNumber)?.intValue,
        start >= 0, end > start, end <= Int.max - segment
      {
        citationSpans[url, default: []].insert((segment + start)..<(segment + end))
      }
    }

    private static func messageTextParts(_ item: [String: Any]) -> [[String: Any]] {
      (item["content"] as? [[String: Any]] ?? []).filter { $0["type"] as? String == "output_text" }
    }

    private static func webURL(_ value: Any?) -> URL? {
      guard let raw = value as? String, let url = URL(string: raw),
        let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
        url.host()?.isEmpty == false
      else { return nil }
      return url
    }
  }

  // Some Responses answers append a Markdown link of their own alongside the structured citation.
  // Only remove a recognized link at an annotation for that URL, including a wrapper around just the link.
  private static let citationMarkdown = try! NSRegularExpression(
    pattern: #"(?<![!\\])\[(?:\\[^\r\n]|[^\[\]\\\r\n])+\]\((https?://(?:[^\s()<>]|\([^()\s<>]*\))+)\)"#,
    options: .caseInsensitive)

  private static func citationLinkRemovals(in accumulated: Accumulated) -> [Range<Int>] {
    guard !accumulated.webCitations.citations.isEmpty else { return [] }
    let text = accumulated.content
    let matches = citationMarkdown.matches(in: text, range: NSRange(text.startIndex..., in: text))
    guard !matches.isEmpty else { return [] }
    let scalars = Array(text.unicodeScalars)
    let pointsByURL = Dictionary(uniqueKeysWithValues: accumulated.webCitations.citations.map {
      ($0.url, $0.insertionPoints)
    })
    return matches.compactMap { match in
      guard let href = Range(match.range(at: 1), in: text),
        let url = URL(string: String(text[href])), let points = pointsByURL[url], !points.isEmpty,
        let link = Range(match.range, in: text)
      else { return nil }
      let start = text.unicodeScalars.distance(from: text.startIndex, to: link.lowerBound)
      let end = text.unicodeScalars.distance(from: text.startIndex, to: link.upperBound)
      var markup = start..<end
      if start > 0, end < scalars.count,
        (scalars[start - 1] == "(" && scalars[end] == ")"
          || scalars[start - 1] == "（" && scalars[end] == "）")
      {
        markup = (start - 1)..<(end + 1)
      }

      var before = markup.lowerBound
      while before > 0, CharacterSet.whitespaces.contains(scalars[before - 1]) { before -= 1 }
      var after = markup.upperBound
      while after < scalars.count, CharacterSet.whitespaces.contains(scalars[after]) { after += 1 }

      // Accept both inclusive and exclusive ends for a span exactly covering the link.
      let coversLink = accumulated.citationSpans[url]?.contains { span in
        [start..<end, markup].contains { linkRange in
          span.lowerBound == linkRange.lowerBound
            && (span.upperBound == linkRange.upperBound || span.upperBound == linkRange.upperBound - 1)
        }
      } ?? false
      let trimAfter = after == scalars.count || CharacterSet.newlines.contains(scalars[after])
        || "，。；：、！？,.!?:;".unicodeScalars.contains(scalars[after])
      // From the left, an unwrapped link leading into prose may be part of the sentence.
      let allowsLeftPoint = markup.lowerBound < start || trimAfter
      let touchesLink = points.contains {
        (allowsLeftPoint && (before...markup.lowerBound).contains($0)) || (end...after).contains($0)
      }
      guard coversLink || touchesLink else { return nil }

      // Keep a word separator when the copyable text continues directly after the citation.
      let lower = trimAfter || after > markup.upperBound ? before : markup.lowerBound
      return lower..<(trimAfter ? after : markup.upperBound)
    }
  }

  private static func response(
    from accumulated: Accumulated, reasoningExecution: LLMReasoningExecution, allowsWebSearch: Bool
  ) throws -> LLMResponse {
    let (text, citations) = accumulated.webCitations.finish(
      text: accumulated.content, removing: citationLinkRemovals(in: accumulated))
    guard accumulated.refusal.isEmpty else { throw OpenAIResponsesStreamFailure(kind: .refused) }
    guard !text.isEmpty else {
      throw LLMClientError.emptyResponse
    }
    let cacheMiss: Int? =
      if let input = accumulated.inputTokens, let cached = accumulated.cachedTokens,
        input >= cached
      { input - cached } else { nil }
    var response = LLMResponse(
      text: text,
      inputTokens: accumulated.inputTokens,
      outputTokens: accumulated.outputTokens,
      cacheHitTokens: accumulated.cachedTokens,
      cacheMissTokens: cacheMiss,
      reasoningTokens: accumulated.reasoningTokens,
      reasoningExecution: reasoningExecution,
      webCitations: citations, webSearchCalls: accumulated.webSearchCalls,
      webSearchQueries: accumulated.webSearchQueries.isEmpty ? nil : accumulated.webSearchQueries,
      webPageActions: accumulated.webPageActions,
      webOpenedURLs: accumulated.webOpenedURLs.isEmpty ? nil : accumulated.webOpenedURLs)
    if allowsWebSearch { response.allowsUnverifiedWebSource = accumulated.sawWebSearchCall }
    return response
  }

  /// 按 SSE 规范切事件(空行为界,同一事件多行 data 拼接),按负载里的 `type` 处理。
  /// 每行与每个事件同步记进 `timeline`,失败路径因此也有完整的时间线。
  private static func consume(
    _ stream: AsyncThrowingStream<String, Error>,
    hooks: LLMStreamLiveness.Hooks,
    onStreamProgress: (@Sendable (LLMStreamProgress) throws -> Void)?,
    timeline: ResponsesStreamTimeline,
    allowsWebSearch: Bool,
    unframedResponse: HTTPURLResponse?
  ) async throws -> Accumulated {
    var accumulated = Accumulated()
    var dataLines: [String] = []
    var streamedWebCalls: [[String: Any]] = []
    var pendingWebCallIDs = Set<String>()
    var writingItemID: String?
    var sawFrame = false
    var emitter = LLMStreamProgressEmitter(onStreamProgress: onStreamProgress)
    timeline.opened()

    func flush() throws {
      defer { dataLines.removeAll(keepingCapacity: true) }
      guard !dataLines.isEmpty, !accumulated.completed else { return }
      if !sawFrame {
        sawFrame = true
        timeline.firstFrame()
        hooks.onFirstFrame()
      }
      let payload = dataLines.joined(separator: "\n")
      guard let data = payload.data(using: .utf8),
        let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let type = event["type"] as? String
      else { throw LLMClientError.malformedResponse }
      timeline.event(type)
      switch type {
      case "response.output_text.delta":
        let delta = event["delta"] as? String ?? ""
        guard !delta.isEmpty else { return }
        timeline.outputDelta()
        try hooks.onDecodedProgress()
        if allowsWebSearch {
          let itemID = event["item_id"] as? String
          if let itemID {
            if let writingItemID, writingItemID != itemID { accumulated.content += "\n\n" }
            writingItemID = itemID
          }
          let key = Accumulated.segmentKey(
            itemID: itemID, contentIndex: (event["content_index"] as? NSNumber)?.intValue)
          if accumulated.textSegmentStarts[key] == nil {
            accumulated.textSegmentStarts[key] = LLMWebCitationCollector.length(accumulated.content)
          }
        }
        accumulated.content += delta
        emitter.emit(content: accumulated.content, thinking: accumulated.hasReasoningSummary)
      case "response.reasoning_summary_text.delta":
        let delta = event["delta"] as? String ?? ""
        guard !delta.isEmpty else { return }
        timeline.reasoningDelta()
        try hooks.onDecodedProgress()
        accumulated.hasReasoningSummary = true
        emitter.emit(content: accumulated.content, thinking: true)
      case "response.refusal.delta":
        let delta = event["delta"] as? String ?? ""
        guard !delta.isEmpty else { return }
        try hooks.onDecodedProgress()
        accumulated.refusal += delta
      case "response.output_item.done":
        if allowsWebSearch, let item = event["item"] as? [String: Any],
          let kind = item["type"] as? String
        {
          if kind == "web_search_call" { streamedWebCalls.append(item) }
          if kind == "message" { accumulated.readWebCitations(item) }
        }
      case "response.output_item.added":
        if allowsWebSearch, let item = event["item"] as? [String: Any],
          item["type"] as? String == "web_search_call"
        {
          accumulated.sawWebSearchCall = true
          if let id = item["id"] as? String { pendingWebCallIDs.insert(id) }
        }
      case "response.web_search_call.in_progress", "response.web_search_call.searching",
        "response.web_search_call.completed":
        if allowsWebSearch {
          accumulated.sawWebSearchCall = true
          if let id = event["item_id"] as? String { pendingWebCallIDs.insert(id) }
        }
      case "response.output_text.annotation.added":
        if allowsWebSearch, let annotation = event["annotation"] as? [String: Any] {
          accumulated.appendWebCitation(
            annotation, itemID: event["item_id"] as? String,
            contentIndex: (event["content_index"] as? NSNumber)?.intValue)
        }
      case "response.completed":
        let response = event["response"] as? [String: Any]
        if allowsWebSearch {
          accumulated.readWebOutput(
            response?["output"] as? [[String: Any]] ?? [], streamedCalls: streamedWebCalls,
            pendingCallIDs: pendingWebCallIDs)
        }
        let usage = response?["usage"] as? [String: Any]
        accumulated.inputTokens = (usage?["input_tokens"] as? NSNumber)?.intValue
        accumulated.outputTokens = (usage?["output_tokens"] as? NSNumber)?.intValue
        accumulated.cachedTokens =
          ((usage?["input_tokens_details"] as? [String: Any])?["cached_tokens"] as? NSNumber)?
          .intValue
        accumulated.reasoningTokens =
          ((usage?["output_tokens_details"] as? [String: Any])?["reasoning_tokens"]
          as? NSNumber)?.intValue
        accumulated.completed = true
        emitter.emit(content: accumulated.content, thinking: false, force: true)
      case "response.failed":
        let error = (event["response"] as? [String: Any])?["error"] as? [String: Any]
        throw OpenAIResponsesStreamFailure(
          kind: .failed, code: error?["code"] as? String, param: error?["param"] as? String)
      case "response.incomplete":
        let details =
          (event["response"] as? [String: Any])?["incomplete_details"] as? [String: Any]
        throw OpenAIResponsesStreamFailure(kind: .incomplete, code: details?["reason"] as? String)
      case "error":
        let nested = event["error"] as? [String: Any]
        throw OpenAIResponsesStreamFailure(
          kind: .failed, code: (event["code"] as? String) ?? (nested?["code"] as? String),
          param: (event["param"] as? String) ?? (nested?["param"] as? String))
      default:
        // created / in_progress / output_item.* / content_part.* / *.done 等不携带新正文。
        break
      }
    }

    // A gateway may deliver ordinary JSON or HTML with HTTP 200. Keep a bounded sample
    // until there is SSE framing, so structured auth or quota errors can still be recognized.
    var unframedBody: Data? = unframedResponse.map { _ in Data() }
    var isFirstLine = true
    for try await rawLine in stream {
      timeline.line(bytes: rawLine.utf8.count + 1, isComment: rawLine.hasPrefix(":"))
      var line = rawLine
      if isFirstLine {
        isFirstLine = false
        if line.hasPrefix("\u{FEFF}") { line.removeFirst() }
      }
      if line.isEmpty {
        try flush()
        if accumulated.completed { return accumulated }
        continue
      }
      if let currentSize = unframedBody?.count {
        let field = line.prefix { $0 != ":" }
        if line.hasPrefix(":") || ["data", "event", "id", "retry"].contains(field) {
          unframedBody = nil
        } else if currentSize < OpenAIResponsesHTTPFailure.bodyLimit {
          let available = OpenAIResponsesHTTPFailure.bodyLimit - currentSize
          unframedBody?.append(contentsOf: line.utf8.prefix(available))
          unframedBody?.append(0x0A)
        }
      }
      guard line.hasPrefix("data:") else { continue }
      var value = String(line.dropFirst("data:".count))
      if value.hasPrefix(" ") { value.removeFirst() }
      dataLines.append(value)
    }
    try flush()
    guard accumulated.completed else {
      // 消费方被取消时异步序列会安静结束;那是取消,不是可重试的截断。
      try Task.checkCancellation()
      if let unframedResponse, let unframedBody, !unframedBody.isEmpty {
        throw OpenAIResponsesHTTPFailure(
          status: unframedResponse.statusCode, body: unframedBody, requestID: unframedResponse.requestID)
      }
      throw LLMClientError.streamTruncated
    }
    return accumulated
  }
  private static let webToolPath = try! NSRegularExpression(
    pattern: #"\Atools(?:\[[0-9]+\](?:\.[A-Za-z0-9_-]+)*|\.(?:web_search|type)(?:\.[A-Za-z0-9_-]+)*)?\z"#)

  static func namesWebSearchTool(_ value: String) -> Bool {
    value.utf8.count <= 80 && webToolPath.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil
  }

  static func parameter(_ value: String) -> String {
    if namesWebSearchTool(value) { return value }
    let sanitized = DiagnosticSanitizer.token(value, fallback: "unknown")
    // 净化不能把非法参数改成一个可触发重发的工具路径。
    return namesWebSearchTool(sanitized) ? "unknown" : sanitized
  }
}

/// Structured HTTP failure details. No provider prose is included in diagnostics or error descriptions.
struct OpenAIResponsesHTTPFailure: LocalizedError {
  static let bodyLimit = 16_384

  let status: Int
  let code: String?
  let param: String?
  let type: String?
  let requestID: String?
  let rawParameter: String?
  let validationLocationFields: Set<String>

  init(status: Int, body: Data, requestID: String?) {
    self.status = status
    self.requestID = requestID
    let object: [String: Any]? = body.count <= Self.bodyLimit
      ? try? JSONSerialization.jsonObject(with: body) as? [String: Any] : nil
    let nested = object?["error"] as? [String: Any]
    let code = (nested?["code"] as? String) ?? (object?["code"] as? String)
    let param = (nested?["param"] as? String) ?? (object?["param"] as? String)
    let type = (nested?["type"] as? String) ?? (object?["type"] as? String)
    self.code = code.map { DiagnosticSanitizer.token($0, fallback: "unknown") }
    self.param = param.map(OpenAIResponses.parameter)
    self.type = type.map { DiagnosticSanitizer.token($0, fallback: "unknown") }
    rawParameter = param.flatMap { $0.utf8.count <= 80 ? $0 : nil }
    let validation = object?["detail"] as? [Any] ?? []
    let locations = validation.compactMap { ($0 as? [String: Any])?["loc"] as? [Any] }
    validationLocationFields = Set(locations.flatMap { $0.compactMap { $0 as? String } })
  }

  var errorDescription: String? { transportError.errorDescription }

  /// Keep the normal API-key HTTP failure advice without forwarding provider prose or response data.
  var transportError: HTTPTransportError {
    let fields = ["code": code, "type": type, "param": param].compactMapValues { $0 }
    let data = (try? JSONSerialization.data(withJSONObject: ["error": fields])) ?? Data()
    return .unsuccessfulStatus(code: status, body: String(decoding: data, as: UTF8.self))
  }
}

struct OpenAIResponsesStreamFailure: Error {
  enum Kind: String {
    case failed = "response.failed"
    case incomplete = "response.incomplete"
    case refused = "response.refusal"
  }

  let kind: Kind
  let code: String?
  let param: String?

  init(kind: Kind, code: String? = nil, param: String? = nil) {
    self.kind = kind
    self.code = code.map { DiagnosticSanitizer.token($0, fallback: "unknown") }
    self.param = param.map(OpenAIResponses.parameter)
  }
}
