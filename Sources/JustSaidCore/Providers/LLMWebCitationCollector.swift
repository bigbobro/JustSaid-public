import Foundation

/// 各家接口给的网页引用位置，统一换算成 `LLMWebCitation.insertionPoints`（prd §3.4「正文行内角标」）。
///
/// 插入点一律按 `LLMResponse.text` 的 Unicode 标量（码位）计，不用 UTF-16 偏移，也不用字形簇。
/// 客户端边收边加，最后用 `finish(text:)` 和去掉首尾空白后的正文对齐。同一网址合并成一条，
/// 插入点取并集，顺序按接口第一次给出的先后；网址协议不在这里筛，由解析器只认 HTTP(S)。
///
/// 位置形状：
/// - `url_citation`（Responses、DeepSeek）：`addURLCitation`，插入点是 `end_index`，加上所在那段的起点。
/// - 带 `citations` 的文本块（Anthropic）：`addTextBlockCitation`，插入点是这一块在拼好的正文里的结束处。
/// - 正文里的 `ref_n` 对得上 `refer`（智谱）：`addReferencedResult`，插入点是标记开头。
/// - 没有位置（火山方舟）：`add`。
public struct LLMWebCitationCollector: Equatable, Sendable {
  public private(set) var citations: [LLMWebCitation] = []

  public init() {}

  /// 码位长度。客户端算段起点、块末尾都用它，不用 `String.count` 或 `utf16.count`。
  public static func length(_ text: String) -> Int { text.unicodeScalars.count }

  /// 没有位置的引用；其他形状换算出插入点后也落到这里。
  public mutating func add(url: URL, title: String?, siteName: String? = nil, at point: Int? = nil) {
    let cleanTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
    let cleanSite = siteName?.trimmingCharacters(in: .whitespacesAndNewlines)
    let points = point.map { $0 >= 0 ? [$0] : [] } ?? []
    guard let index = citations.firstIndex(where: { $0.url == url }) else {
      citations.append(
        LLMWebCitation(
          title: cleanTitle.flatMap { $0.isEmpty ? nil : $0 } ?? Self.fallbackTitle(url),
          url: url, siteName: cleanSite.flatMap { $0.isEmpty ? nil : $0 }, insertionPoints: points))
      return
    }
    let existing = citations[index]
    let title = existing.title == Self.fallbackTitle(url) && cleanTitle?.isEmpty == false
      ? cleanTitle! : existing.title
    let site = existing.siteName ?? cleanSite.flatMap { $0.isEmpty ? nil : $0 }
    let merged = existing.insertionPoints + points.filter { !existing.insertionPoints.contains($0) }
    citations[index] = LLMWebCitation(title: title, url: url, siteName: site, insertionPoints: merged)
  }

  /// `url_citation`：插入点取 `end_index`。`segmentStart` 是这条位置所相对的那段文字在正文里的起点
  /// （Responses 是所在那段 `output_text`，DeepSeek 是 0）；不知道是哪一段时传 nil，当作没有位置。
  public mutating func addURLCitation(
    url: URL, title: String?, siteName: String? = nil, endIndex: Int?, segmentStart: Int? = 0
  ) {
    let point: Int?
    if let endIndex, let segmentStart, endIndex >= 0, segmentStart >= 0,
      endIndex <= Int.max - segmentStart
    {
      point = segmentStart + endIndex
    } else {
      point = nil
    }
    add(url: url, title: title, siteName: siteName, at: point)
  }

  /// Anthropic 带 `citations` 的文本块：每条引用的插入点都是这一块的结束处（`blockEnd`，码位）。
  /// `cited_text` 是网页原文，不在答案里，不用来定位。
  public mutating func addTextBlockCitation(url: URL, title: String?, blockEnd: Int) {
    add(url: url, title: title, at: blockEnd)
  }

  /// 智谱：接口搜索结果的 `refer`（「角标序号」，如 `ref_1`）在正文 `text` 里每出现一次就是一个插入点，
  /// 落在标记开头，标记本身由解析器去掉。对不上的结果没有插入点。
  public mutating func addReferencedResult(
    url: URL, title: String?, siteName: String? = nil, refer: String?, in text: String
  ) {
    let number = refer.flatMap(Self.referNumber)
    let points = number.map { Self.referenceOffsets(of: $0, in: text) } ?? []
    if points.isEmpty { add(url: url, title: title, siteName: siteName) }
    for point in points { add(url: url, title: title, siteName: siteName, at: point) }
  }

  /// 去掉首尾空白后的正文和跟着移过的引用。插入点落在被去掉的开头空白里的移到 0，
  /// 落在末尾空白里的移到正文末尾；比原文还长的留给解析器当越界丢掉。
  public func finish(text raw: String) -> (text: String, citations: [LLMWebCitation]) {
    finish(text: raw, removing: [])
  }

  /// Responses can remove annotated Markdown first. Ranges are sorted, disjoint scalar offsets in the raw text.
  func finish(text raw: String, removing ranges: [Range<Int>]) -> (text: String, citations: [LLMWebCitation]) {
    var body = raw
    for range in ranges.reversed() {
      let lower = body.unicodeScalars.index(body.startIndex, offsetBy: range.lowerBound)
      let upper = body.unicodeScalars.index(lower, offsetBy: range.count)
      body.unicodeScalars.removeSubrange(lower..<upper)
    }
    let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
    let rawLength = Self.length(body)
    let length = Self.length(text)
    let leading = body.unicodeScalars.prefix { CharacterSet.whitespacesAndNewlines.contains($0) }.count
    let moved = citations.map { citation in
      var points: [Int] = []
      for original in citation.insertionPoints {
        let removed = ranges.reduce(0) { $0 + min(max(original - $1.lowerBound, 0), $1.count) }
        let point = original - removed
        let shifted = point > rawLength ? point - leading : min(max(point - leading, 0), length)
        if !points.contains(shifted) { points.append(shifted) }
      }
      return LLMWebCitation(
        title: citation.title, url: citation.url, siteName: citation.siteName, insertionPoints: points)
    }
    return (text, moved)
  }

  /// 接口没给标题时写域名（去掉开头的 `www.`，和网页胶囊的域名同一写法，prd §3.9 W2、W2c）。
  static func fallbackTitle(_ url: URL) -> String {
    guard let host = url.host(percentEncoded: false), !host.isEmpty else { return url.absoluteString }
    return host.lowercased().hasPrefix("www.") ? String(host.dropFirst(4)) : host
  }

  /// `ref_3`、`[ref_3]`、`3` 都按 3 认；别的写法对不上。
  static func referNumber(_ refer: String) -> Int? {
    var value = refer.trimmingCharacters(in: .whitespaces)
    if value.hasPrefix("["), value.hasSuffix("]") { value = String(value.dropFirst().dropLast()) }
    if value.hasPrefix("ref_") { value = String(value.dropFirst(4)) }
    guard !value.isEmpty, value.allSatisfy(\.isASCII), let number = Int(value), number >= 0 else {
      return nil
    }
    return number
  }

  /// 和解析器去角标同一个边界：不从 ASCII 标识符中间截，`pref_2`、`ref_2a` 不算。
  static let referenceMarker = try! NSRegularExpression(
    pattern: #"(?<![A-Za-z_])ref_([0-9]+)(?![A-Za-z0-9_])"#)

  static func referenceOffsets(of number: Int, in text: String) -> [Int] {
    referenceMarker.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
      match in
      guard let digits = Range(match.range(at: 1), in: text), Int(text[digits]) == number,
        let whole = Range(match.range, in: text)
      else { return nil }
      return text.unicodeScalars.distance(from: text.startIndex, to: whole.lowerBound)
    }
  }
}
