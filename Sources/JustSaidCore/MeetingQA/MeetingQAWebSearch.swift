import Foundation

public enum MeetingQAWebOutcome: String, Codable, Sendable {
  case searched, notSearched, unknown, unsupported, rejected, timedOut, off
}

public enum MeetingQAWebSearch: Equatable, Sendable {
  case ordinary
  case attached
  case fallback(MeetingQAWebOutcome)

  // 与 meeting-qa-web-search/prd.md §3.1 同步，只匹配当前的问题。
  private static let keywords = [
    "搜一下", "搜搜", "搜下", "搜索", "查一下", "查查", "查下", "上网", "联网", "网上", "百度", "谷歌",
  ]
  private static let englishKeywords = [
    "search", "google", "look up",
  ]
  // 和中文混写也认词边界，research、googleable 等英文单词内部不命中。
  private static let englishPattern = try! NSRegularExpression(
    pattern: "(?<![a-z0-9_])(?:\(englishKeywords.joined(separator: "|")))(?![a-z0-9_])")

  public init(question: String, enabled: Bool, client: any LLMClient) {
    self.init(question: question, enabled: enabled, supportsWebSearch: client.supportsWebSearch)
  }

  package init(question: String, enabled: Bool, supportsWebSearch: Bool) {
    let text = question.lowercased()
    guard Self.keywords.contains(where: { text.contains($0) })
      || Self.englishPattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    else {
      self = .ordinary
      return
    }
    if !enabled {
      self = .fallback(.off)
    } else if !supportsWebSearch {
      self = .fallback(.unsupported)
    } else {
      self = .attached
    }
  }
}

/// 本轮问答的联网记录。查询词和链接只写进会议目录，不进入诊断事件。
public struct MeetingQAWebLog: Codable, Equatable, Sendable {
  struct Citation: Codable, Equatable, Sendable {
    let title: String
    let url: URL
  }

  let outcome: MeetingQAWebOutcome
  let searchCalls: Int?
  let queries: [String]?
  let citations: [Citation]
  let pageActions: Int?
  let openedURLs: [URL]?

  init(
    outcome: MeetingQAWebOutcome, searchCalls: Int? = nil, queries: [String]? = nil,
    citations: [Citation] = [], pageActions: Int? = nil, openedURLs: [URL]? = nil
  ) {
    self.outcome = outcome
    self.searchCalls = searchCalls
    self.queries = queries
    self.citations = citations
    self.pageActions = pageActions
    self.openedURLs = openedURLs
  }

  enum CodingKeys: String, CodingKey {
    case outcome, searchCalls, queries, citations, pageActions, openedURLs
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(outcome, forKey: .outcome)
    try container.encode(searchCalls, forKey: .searchCalls)
    try container.encodeIfPresent(queries, forKey: .queries)
    try container.encode(citations, forKey: .citations)
    try container.encodeIfPresent(pageActions, forKey: .pageActions)
    try container.encodeIfPresent(openedURLs, forKey: .openedURLs)
  }
}
