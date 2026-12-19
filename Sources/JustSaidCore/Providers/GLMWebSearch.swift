import Foundation

/// 智谱 Chat Completions 的服务端工具。结果条数不是搜索次数，文档未给计数字段。
enum GLMWebSearch {
  struct Options: Encodable {
    let enable = true
    let searchEngine = "search_pro"
    let searchResult = true

    enum CodingKeys: String, CodingKey {
      case enable
      case searchEngine = "search_engine"
      case searchResult = "search_result"
    }
  }

  struct Chunk: Decodable {
    let results: [Result]

    enum CodingKeys: String, CodingKey {
      case results = "web_search"
    }
  }

  struct Result: Decodable {
    let url: URL?
    let title: String?
    let media: String?
    let refer: String?

    enum CodingKeys: String, CodingKey {
      case link, title, media, refer
    }

    // 个别结果或可选字段损坏时仍保留同帧的其他网址。
    init(from decoder: any Decoder) throws {
      let values = try? decoder.container(keyedBy: CodingKeys.self)
      let link = try? values?.decode(String.self, forKey: .link)
      url = link.flatMap { URL(string: $0) }
      title = try? values?.decode(String.self, forKey: .title)
      media = try? values?.decode(String.self, forKey: .media)
      refer = try? values?.decode(String.self, forKey: .refer)
    }
  }

  // 来源可能先于正文，标记也可能跨帧。收齐原文后再定位，沿用票 10 的去重和偏移换算。
  static func citations(_ results: [Result], in text: String) -> [LLMWebCitation] {
    var collector = LLMWebCitationCollector()
    for result in results {
      guard let url = result.url else { continue }
      collector.addReferencedResult(
        url: url, title: result.title, siteName: result.media, refer: result.refer, in: text)
    }
    return collector.finish(text: text).citations
  }
}
