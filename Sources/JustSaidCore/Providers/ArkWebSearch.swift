import Foundation

/// 方舟 Chat API 的豆包搜索 Custom 版。仅在本问挂了搜索时读取扩展字段。
struct ArkWebSearch {
  static let providerID = "volcengine-ark"

  /// 空对象即启用，不能和 tools 同传。
  struct Options: Encodable {}

  private(set) var sources = LLMWebCitationCollector()
  private(set) var searchCalls: Int?

  mutating func consume(_ data: Data) {
    guard let chunk = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
    // 工具用量是整次请求的次数，可随末块或独立用量块返回。缺字段不等于零。
    if let usage = chunk["usage"] as? [String: Any],
      let tools = usage["tool_usage"] as? [String: Any],
      let value = tools["web_search"] as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
      let count = value as? Int, count >= 0
    {
      searchCalls = count
    }

    // 文档给出 message.annotations；流式也接收 delta 上的注解。两者都没有可信位置。
    guard let choice = (chunk["choices"] as? [Any])?.first as? [String: Any] else { return }
    for key in ["delta", "message"] {
      guard let message = choice[key] as? [String: Any],
        let annotations = message["annotations"] as? [Any]
      else { continue }
      for case let annotation as [String: Any] in annotations {
        guard annotation["type"] as? String == "url_citation",
          let citation = annotation["url_citation"] as? [String: Any],
          let rawURL = citation["url"] as? String, let url = URL(string: rawURL)
        else { continue }
        sources.add(url: url, title: citation["title"] as? String)
      }
    }
  }

  /// 只认本渠道实际发送的参数。错误码或类型另有所指时不重发，不从 message 猜测。
  static func rejectsOptions(_ failure: HTTPTransportError) -> Bool {
    guard case .unsuccessfulStatus(_, let body) = failure,
      failure.providerErrorParam == "web_search_options",
      let object = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any]
    else { return false }
    let error = object["error"] as? [String: Any] ?? [:]
    let parameterCodes = ["InvalidParameter", "invalid_value", "unsupported_value", "unknown_parameter", "unsupported_parameter"]
    for fields in [object, error] {
      if let code = fields["code"], !(code is NSNull), !parameterCodes.contains(code as? String ?? "") {
        return false
      }
      if let type = fields["type"], !(type is NSNull),
        !["BadRequest", "invalid_request_error"].contains(type as? String ?? "")
      {
        return false
      }
    }
    return true
  }
}
