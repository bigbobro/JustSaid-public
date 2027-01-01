import Foundation

public struct MeetingQAAnswer: Equatable, Sendable {
  /// 去掉来源行之后的正文。
  package var image: QAImageReference?
  package var transcriptFingerprint: String?
  package var attributionFingerprint: String?
  package var referenceKey: String? {
    transcriptFingerprint.map { MeetingTranscriptSnapshot.referenceKey($0, attribution: attributionFingerprint) }
  }
  var pastVersions: Set<String>?
  public let body: String
  /// 校验通过的来源,按出现顺序去重。网页来源只放编号 1 到 3(胶囊最多 3 颗)。
  public let sources: [MeetingQASource]
  /// 按编号排的全部网页引用,编号是下标加 1;不带插入点。`qa.jsonl` 的 `web.citations` 照这个写。
  public let webCitations: [LLMWebCitation]
  /// 正文角标,按位置排;同一处同号只有一个。
  public let citationMarks: [MeetingQACitationMark]

  public init(
    body: String, sources: [MeetingQASource], webCitations: [LLMWebCitation] = [],
    citationMarks: [MeetingQACitationMark] = []
  ) {
    self.body = body
    self.sources = sources
    self.webCitations = webCitations
    self.citationMarks = citationMarks
  }

  // 来源栏会过滤非法标记，但不能因此把混合来源误判成纯本场。
  fileprivate(set) var hasUnresolvedSource = false

  /// 会后从 `qa.jsonl` 还原。
  init(body: String, sources: [MeetingQASource], hasUnresolvedSource: Bool) {
    self.init(body: body, sources: sources)
    self.hasUnresolvedSource = hasUnresolvedSource
  }

  /// 来源是整答级别。只有来源明确且全属本场才能把编号关联到本场人物。
  package func displayText(_ text: String, names: [String: String]) -> String {
    let current = !hasUnresolvedSource && webCitations.isEmpty && !sources.isEmpty && sources.allSatisfy {
      if case .thisMeeting = $0 { return true }
      return false
    }
    return MeetingTranscriptSnapshot.renderSpeakerReferences(text, names: current ? names : [:])
  }

  /// 网页引用的编号(胶囊和角标同号);不在编号里返回 nil。
  public func number(of citation: LLMWebCitation) -> Int? {
    webCitations.firstIndex { $0.url == citation.url }.map { $0 + 1 }
  }
}

/// 正文里的一个角标:插在 `body` 第 `offset` 个 Unicode 标量(码位)之前,画编号 `number`。
public struct MeetingQACitationMark: Hashable, Sendable {
  public let offset: Int
  public let number: Int

  public init(offset: Int, number: Int) {
    self.offset = offset
    self.number = number
  }
}

/// 把模型的回答拆成正文与来源。
///
/// 写之前列出的出错方式(实测时逐条留意):
/// 1. 没有来源行:正文照常显示,不画来源,不报错。
/// 2. 来源行后面还有空行:先去掉末尾空行再找最后一行。
/// 3. 正文里有方括号(「[本场 03:00] 说过……」):只解析最后一行,正文里的方括号原样保留。
/// 4. 时间越界(模型编了一个转写里没有的时刻):丢弃这一个,其余照用。
/// 5. 编号不存在([会议 M4] 而只给了 3 场):丢弃这一个。
/// 6. 流式中途截断:写作过程中半截的「来源…」行不显示,整段写完再解析一次。
/// 7. 写法漂移:半角冒号「来源:」、全角方括号【】、标记里没有空格「本场12:30」、
///    时间写成区间「12:30–13:10」(取开头)、同一标记重复(去重)。
/// 8. 「来源：无」:合法,表示没有依据。
public enum MeetingQAAnswerParser {
  /// 本场时间允许落在转写范围外的余量:转写行时间取整到秒,模型也可能指向句尾。
  static let timeTolerance: TimeInterval = 2

  public static func parse(
    _ text: String, context: MeetingQAContext,
    allowsWebSearch: Bool = false, webCitations: [LLMWebCitation] = [],
    allowsUnverifiedWebSource: Bool = true
  ) -> MeetingQAAnswer {
    var lines = text.components(separatedBy: "\n")
    while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
      lines.removeLast()
    }
    var tokens: [String] = []
    // 来源行开头在原文里的码位;插入点落在它后面(来源行里或更后)当作没有位置。
    var sourceLineStart: Int?
    var completeSourceLine = false
    if let last = lines.last, let markers = sourceTokens(in: last) {
      tokens = markers.tokens
      completeSourceLine = markers.complete
      lines.removeLast()
      sourceLineStart = lines.isEmpty ? 0 : length(lines.joined(separator: "\n")) + 1
    }
    let rawBody = lines.joined(separator: "\n")
    let cleaned = clean(rawBody, allowsWebSearch: allowsWebSearch)
    let limit = sourceLineStart ?? length(text)
    let numbered = allowsWebSearch
      ? number(webCitations) { point in
        guard point >= 0, point <= limit else { return nil }
        return cleaned.map(min(point, length(rawBody)))
      }
      : []
    let marked = allowsWebSearch && allowsUnverifiedWebSource && tokens.contains("网上")
    let web = webSources(numbered.map(\.citation), marked: marked)
    var sources: [MeetingQASource] = []
    for token in tokens {
      if token == "网上" {
        for source in web where !sources.contains(source) { sources.append(source) }
        continue
      }
      guard let source = resolve(token, context: context), !sources.contains(source) else {
        continue
      }
      sources.append(source)
    }
    for source in web where !sources.contains(source) { sources.append(source) }
    var marks: [MeetingQACitationMark] = []
    for (index, entry) in numbered.enumerated() {
      for offset in entry.offsets { marks.append(.init(offset: offset, number: index + 1)) }
    }
    marks.sort { ($0.offset, $0.number) < ($1.offset, $1.number) }
    var answer = MeetingQAAnswer(
      body: cleaned.text, sources: sources, webCitations: numbered.map(\.citation),
      citationMarks: marks)
    answer.hasUnresolvedSource = !completeSourceLine || tokens.contains { token in
      token == "网上" ? web.isEmpty : resolve(token, context: context, strict: true) == nil
    }
    return answer
  }

  /// 写作过程中可以显示的正文:末尾那行若是(或可能正要写成)来源行,先不显示。
  /// 挂了工具时,末尾写到一半的角标(`[1`、`ref_`、`【2`)也先不显示。
  public static func streamingBody(_ partial: String, allowsWebSearch: Bool = false) -> String {
    var lines = partial.components(separatedBy: "\n")
    if let last = lines.last {
      let line = last.trimmingCharacters(in: .whitespaces)
      if !line.isEmpty, "来源：".hasPrefix(line) || "来源:".hasPrefix(line) || line.hasPrefix("来源") {
        lines.removeLast()
      }
    }
    var text = lines.joined(separator: "\n")
    if allowsWebSearch, let tail = partialCitation.firstMatch(
      in: text, range: NSRange(text.startIndex..., in: text)),
      let range = Range(tail.range, in: text)
    {
      text.removeSubrange(range)
    }
    // 流式阶段还没有完整来源，暂时只显示编号，半个引用留到下一次刷新。
    let body = clean(text, allowsWebSearch: allowsWebSearch).text
    let visible = body.replacing(/\x7B(?:\x7B(?:发|发言|发言人|发言人 (?:[1-9][0-9]*\x7D?)?)?)?\z/, with: "")
    return MeetingTranscriptSnapshot.renderSpeakerReferences(visible, names: [:])
  }

  /// 最后一行是来源行时返回其中的标记原文(可能为空);不是来源行返回 nil。
  private static func sourceTokens(in line: String) -> (tokens: [String], complete: Bool)? {
    let trimmedLine = line.trimmingCharacters(in: .whitespaces)
    guard let prefix = ["来源：", "来源:"].first(where: { trimmedLine.hasPrefix($0) }) else {
      return nil
    }
    let rest = String(trimmedLine.dropFirst(prefix.count))
    var tokens: [String] = []
    var current: String?
    var closing: Character?
    var complete = true
    for character in rest {
      switch character {
      case "[", "【":
        if current != nil { complete = false }
        closing = character == "[" ? "]" : "】"
        current = ""
      case "]", "】":
        if character != closing { complete = false }
        closing = nil
        if let token = current { tokens.append(token.trimmingCharacters(in: .whitespaces)) }
        current = nil
      default:
        if current == nil && !character.isWhitespace { complete = false }
        current?.append(character)
      }
    }
    return (tokens, complete && current == nil && !tokens.isEmpty)
  }

  static func resolve(_ rawToken: String, context: MeetingQAContext, strict: Bool = false) -> MeetingQASource? {
    let token = rawToken.trimmingCharacters(in: .whitespaces)
    if token == "通用知识" {
      return .generalKnowledge
    }
    // 这一问没带补充记录就不认。模型可能把时间也写进来(「补充记录 12:30」),照样认。
    if token.hasPrefix("补充记录") { return context.notesSection.isEmpty ? nil : .notes }
    if token.hasPrefix("本场") {
      var time = token.dropFirst("本场".count).trimmingCharacters(in: .whitespaces)
      if let end = time.firstIndex(where: { "–—-~～至".contains($0) }) {
        // 来源按钮沿用起点跳转，套名还要确认范围末端没有夹带未解析内容。
        if strict {
          let tail = String(time[time.index(after: end)...])
          guard let start = MeetingQATimeLabel.parse(String(time[..<end])),
            let finish = MeetingQATimeLabel.parse(tail), finish >= start,
            let range = context.transcriptRange, finish <= range.upperBound + timeTolerance
          else { return nil }
        }
        time = String(time[..<end]).trimmingCharacters(in: .whitespaces)
      }
      guard let seconds = MeetingQATimeLabel.parse(time), let range = context.transcriptRange,
        seconds >= range.lowerBound.rounded(.down) - timeTolerance,
        seconds <= range.upperBound + timeTolerance
      else { return nil }
      return .thisMeeting(seconds)
    }
    if token.hasPrefix("会议") {
      let number = token.dropFirst("会议".count).trimmingCharacters(in: .whitespaces)
      guard number.first == "M" || number.first == "m", let index = Int(number.dropFirst()),
        let meeting = context.pastMeetings.first(where: { $0.index == index })
      else { return nil }
      return .pastMeeting(meeting)
    }
    return nil
  }

  /// 会后从 `qa.jsonl` 还原的网页来源。文件可能被改过,和会中同一道检查:不是 HTTP(S)、没有主机的不能点,只写「网上」。
  static func storedWebSources(_ citations: [LLMWebCitation]) -> [MeetingQASource] {
    let pages = number(citations) { _ in nil }.map(\.citation)
    let hasRejected = citations.contains { citation in !pages.contains { $0.url == citation.url } }
    return pages.prefix(3).map { .web($0) } + (pages.isEmpty || hasRejected ? [.web(nil)] : [])
  }

  private static func webSources(_ numbered: [LLMWebCitation], marked: Bool) -> [MeetingQASource] {
    numbered.isEmpty ? (marked ? [.web(nil)] : []) : numbered.prefix(3).map { .web($0) }
  }

  /// 网页引用按网址去重(只认 HTTP(S)),按第一个插入点在正文里的先后编号;没有插入点的排在后面,
  /// 按接口顺序。`map` 把原文插入点换到正文上,换不了的(越界、在来源行里)返回 nil。
  private static func number(
    _ citations: [LLMWebCitation], map: (Int) -> Int?
  ) -> [(citation: LLMWebCitation, offsets: [Int])] {
    var merged: [(citation: LLMWebCitation, offsets: [Int])] = []
    for citation in citations {
      guard let scheme = citation.url.scheme?.lowercased(), scheme == "https" || scheme == "http",
        let host = citation.url.host(), !host.isEmpty
      else { continue }
      let offsets = citation.insertionPoints.compactMap(map)
      if let index = merged.firstIndex(where: { $0.citation.url == citation.url }) {
        for offset in offsets where !merged[index].offsets.contains(offset) {
          merged[index].offsets.append(offset)
        }
        continue
      }
      let bare = LLMWebCitation(title: citation.title, url: citation.url, siteName: citation.siteName)
      var unique: [Int] = []
      for offset in offsets where !unique.contains(offset) { unique.append(offset) }
      merged.append((bare, unique))
    }
    return merged.enumerated()
      .sorted { left, right in
        let l = left.element.offsets.min() ?? .max
        let r = right.element.offsets.min() ?? .max
        return l != r ? l < r : left.offset < right.offset
      }
      .map { ($0.element.citation, $0.element.offsets.sorted()) }
  }

  // 引用序号从 1 起，保留年份和紧贴 ASCII 标识符的下标。
  // ref_ 可紧跟汉字或版本号，不能从 ASCII 标识符中间截掉。
  // 智谱的 `[来源：ref_n]` 整个去掉，不留「[来源：]」。
  private static let inlineCitation: NSRegularExpression = {
    let indices = #"[1-9][0-9]{0,2}(?:\h*[,，]\h*[1-9][0-9]{0,2})*"#
    let refs = #"ref_[0-9]+(?:\h*[,，]\h*ref_[0-9]+)*"#
    let marker = #"\[(?:来源[：:]\h*)?\#(refs)\]|【(?:来源[：:]\h*)?\#(refs)】|(?<![A-Za-z_])ref_[0-9]+(?![A-Za-z0-9_])|(?<![A-Za-z0-9_\]])(?:\[\#(indices)\])+|【\#(indices)】"#
    return try! NSRegularExpression(
      pattern: #"\h*(?:\#(marker))(?:\h+(?=[，。；：、！？,.!?:;]))?"#)
  }()

  /// 流式末尾写到一半的角标(`[`、`【2`、`[来源：re`、`ref_` 以及汉字后面单独的 `r`、`re`)。
  /// 只在挂了工具时用;写完的由 `inlineCitation` 去掉,写到一半的这里先藏起来,下一段到了再判断。
  private static let partialCitation: NSRegularExpression = {
    let ref = #"r(?:e(?:f(?:_[0-9]*)?)?)?"#
    let refs = #"\#(ref)(?:\h*[,，]\h*(?:\#(ref))?)*"#
    let source = #"来(?:源(?:[：:]\h*)?)?"#
    let bracket = #"[\[【](?:\#(source))?(?:\#(refs))?"#
    let numbers = #"[\[【][0-9]{1,3}(?:\h*[,，]\h*[0-9]{0,3})*"#
    return try! NSRegularExpression(
      pattern: #"\h*(?:\#(bracket)|\#(numbers)|(?<![A-Za-z_])\#(ref))\z"#)
  }()

  static func length(_ text: String) -> Int { text.unicodeScalars.count }

  /// 去掉残留角标(挂了工具时)和首尾空白,同时给出原文插入点到结果的换算。
  private static func clean(_ text: String, allowsWebSearch: Bool) -> CleanedBody {
    var removed: [Range<Int>] = []
    var body = text
    if allowsWebSearch {
      let matches = inlineCitation.matches(in: text, range: NSRange(text.startIndex..., in: text))
      for match in matches {
        guard let range = Range(match.range, in: text), !range.isEmpty else { continue }
        let start = text.unicodeScalars.distance(from: text.startIndex, to: range.lowerBound)
        removed.append(start..<(start + text.unicodeScalars[range].count))
      }
      body = inlineCitation.stringByReplacingMatches(
        in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
    }
    let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
    let leading = body.unicodeScalars.prefix {
      CharacterSet.whitespacesAndNewlines.contains($0)
    }.count
    return CleanedBody(text: trimmed, removed: removed, leading: leading, length: length(trimmed))
  }

  private struct CleanedBody {
    let text: String
    let removed: [Range<Int>]
    let leading: Int
    let length: Int

    /// 去掉的标记之后的点往前挪;落在标记中间的挪到标记开头;再跟着首尾空白移。
    func map(_ point: Int) -> Int {
      var shift = 0
      for range in removed {
        if range.upperBound <= point {
          shift += range.count
        } else {
          if range.lowerBound < point { shift += point - range.lowerBound }
          break
        }
      }
      return min(max(point - shift - leading, 0), length)
    }
  }
}
