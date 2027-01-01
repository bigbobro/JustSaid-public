import Foundation

/// 命令找会议的条件。
package struct MeetingQuery: Sendable {
  /// 每个词都要在同一场里出现，带空格的按整句。
  package var terms: [String]
  /// 含开头，不含结尾。
  package var since: Date?
  package var before: Date?
  package var client: String?
  package var project: String?
  package var untaggedOnly: Bool

  package init(
    terms: [String] = [], since: Date? = nil, before: Date? = nil, client: String? = nil, project: String? = nil,
    untaggedOnly: Bool = false
  ) {
    self.terms = terms
    self.since = since
    self.before = before
    self.client = client
    self.project = project
    self.untaggedOnly = untaggedOnly
  }
}

package struct MeetingSearchReport: Sendable {
  package struct Match: Sendable {
    package let reading: MeetingReading
    /// 命中的一小段，带时间和发言人，最多 80 个字。只在会名、客户、项目里对上时是 nil。
    package let snippet: String?
  }

  package var matches: [Match] = []
  /// 按客户缩小时，没填客户、但内容里提到这个客户的会。
  package var untaggedMentions: [Match] = []
  /// 会议信息读不出的场数。
  package var unreadable = 0
  /// 有词要搜，但正文暂时读不了、或分不清属于哪场会，只比了会名、客户和项目的场数。
  package var bodiesNotSearched = 0
  /// 纪要可能含排除的内容，没有搜它的场数。
  package var minutesNotSearched = 0
  package var localNamesUnavailable = false
  /// 库里所有会的编号，给短编号查重。
  package var allIDs: [UUID] = []
}

/// 跨会议找会。每次现读，不建索引，不存缓存。
/// 搜的正文就是取内容时给出去的那一份，所以闲聊里的词搜不到，搜到的词取出来一定在。
package enum MeetingSearch {
  package static func run(_ query: MeetingQuery, in store: MeetingStore) -> MeetingSearchReport {
    let listing = store.meetingListing()
    let records = listing.records.filter { record in
      let meeting = record.metadata
      return query.since.map { meeting.startedAt >= $0 } ?? true
        && query.before.map { meeting.startedAt < $0 } ?? true
        && query.project.map { sameTag(meeting.project, $0) } ?? true
        && query.client.map { isBlank(meeting.client) || sameTag(meeting.client, $0) } ?? true
        && (!query.untaggedOnly || isBlank(meeting.client) || isBlank(meeting.project))
    }
    let terms = query.terms.compactMap(Term.init)
    let client = query.client.flatMap(Term.init)

    let found = store.readings(of: records).concurrentMap { reading -> Found in
      let mentionsClient = query.client != nil && isBlank(reading.metadata.client)
      let wanted = terms + (mentionsClient ? [client].compactMap(\.self) : [])
      return Found(reading, terms: wanted, isMention: mentionsClient)
    }

    var report = MeetingSearchReport()
    report.unreadable = listing.unreadable
    report.allIDs = listing.records.map(\.metadata.id)
    report.localNamesUnavailable = found.contains { $0.reading.content?.transcript.localNamesUnavailable == true }
    for item in found where item.wasSearched {
      if item.reading.content == nil { report.bodiesNotSearched += 1 }
      if case .mayContainExcluded = item.reading.content?.minutes(includingExcluded: false) {
        report.minutesNotSearched += 1
      }
    }
    // 记录本来就是新的在前，同一档里保持这个顺序。
    let ranked = Tier.allCases.flatMap { tier in found.filter { $0.tier == tier } }
    report.matches = ranked.filter { !$0.isMention }.map { .init(reading: $0.reading, snippet: $0.snippet) }
    report.untaggedMentions = ranked.filter(\.isMention).map { .init(reading: $0.reading, snippet: $0.snippet) }
    return report
  }

  private static func isBlank(_ tag: String?) -> Bool {
    tag?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true
  }

  private static func sameTag(_ tag: String?, _ wanted: String) -> Bool {
    guard let tag, !isBlank(tag) else { return false }
    return fold(tag) == fold(wanted)
  }

  /// 不分大小写和全角半角。
  fileprivate static func fold(_ text: String) -> String {
    text.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
      .precomposedStringWithCanonicalMapping.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// 有一个词在哪一档对上，就排在哪一档，取最靠前的。
  private enum Tier: CaseIterable { case label, summary, transcript }

  private struct Found: Sendable {
    let reading: MeetingReading
    let isMention: Bool
    let wasSearched: Bool
    /// nil 就是没找到。
    let tier: Tier?
    let snippet: String?

    init(_ reading: MeetingReading, terms: [Term], isMention: Bool) {
      self.reading = reading
      self.isMention = isMention
      wasSearched = !terms.isEmpty
      let metadata = reading.metadata
      let label = Field([metadata.title, metadata.client ?? "", metadata.project ?? ""].map { ("", $0) })
      let fields = reading.content.map(Self.fields) ?? []
      let inLabel = terms.map { label.firstLine(with: $0) != nil }
      let hits = fields.map { field in terms.map { field.text.firstLine(with: $0) } }
      let isFound = terms.indices.allSatisfy { term in inLabel[term] || hits.contains { $0[term] != nil } }
      guard isFound else {
        tier = nil
        snippet = nil
        return
      }
      if terms.isEmpty || inLabel.contains(true) {
        tier = .label
      } else {
        tier = zip(fields, hits).contains { $0.tier == .summary && $1.contains { $0 != nil } } ? .summary : .transcript
      }
      // 挑对上词最多的那一行；一样多时先用转写，它有时间和发言人。
      var best: (count: Int, text: String)?
      for (field, lines) in zip(fields, hits) {
        for line in Set(lines.compactMap(\.self)).sorted() {
          let here = terms.filter { field.text.contains($0, inLine: line) }
          if here.count > best?.count ?? 0 {
            best = (here.count, field.text.snippet(ofLine: line, around: here[0]))
          }
        }
      }
      snippet = best?.text
    }

    private static func fields(of content: MeetingContent) -> [(tier: Tier, text: Field)] {
      var fields: [(Tier, Field)] = []
      if content.transcript.transcript != nil {
        // 只搜说的话，去掉闲聊。几个人说的一句按原句搜，词跨过两个人也对得上。
        let policy = ExclusionPolicy(metadata: content.transcript.metadata)
        fields.append((.transcript, Field(content.transcript.displayRows.compactMap { row in
          guard case .speech(let line) = row, !policy.isExcluded(line: line) else { return nil }
          return ("[\(line.timestamp)] ", "\(line.speakerTitle)：\(line.text)")
        })))
      }
      if case .given(let text, _) = content.notes(includingExcluded: false) {
        fields.append((.summary, Field(text.components(separatedBy: "\n").map { ("补充记录 ", $0) })))
      }
      if case .given(let minutes) = content.minutes(includingExcluded: false) {
        fields.append((.summary, Field(minutes.text.components(separatedBy: "\n").map { ("纪要 ", $0) })))
      }
      return fields
    }
  }

  /// 查的一个词。
  private struct Term: Sendable {
    let text: String
    let bytes: [UInt8]
    /// 不超过三个字符的英文词要整词对上，搜 AI 不会中 said。
    let isWholeWord: Bool

    init?(_ raw: String) {
      text = MeetingSearch.fold(raw)
      bytes = Array(text.utf8)
      guard !bytes.isEmpty else { return nil }
      isWholeWord = bytes.count <= 3 && bytes.allSatisfy { Self.isLetter($0) || Self.isDigit($0) }
        && bytes.contains(where: Self.isLetter)
    }

    /// 字母挨着字母、数字挨着数字才是同一个词，GPT4 里的 GPT 算整词。
    func isWord(at start: Int, in text: UnsafeRawBufferPointer) -> Bool {
      func joins(_ a: UInt8, _ b: UInt8) -> Bool {
        Self.isLetter(a) && Self.isLetter(b) || Self.isDigit(a) && Self.isDigit(b)
      }
      let end = start + bytes.count
      return !(start > 0 && joins(text[start - 1], bytes[0]))
        && !(end < text.count && joins(bytes[bytes.count - 1], text[end]))
    }

    private static func isLetter(_ byte: UInt8) -> Bool { (0x61...0x7A).contains(byte) }
    private static func isDigit(_ byte: UInt8) -> Bool { (0x30...0x39).contains(byte) }
  }

  /// 一样内容，按行。`mark` 是只给人看、不参与搜索的时间或出处。
  private struct Field: Sendable {
    private let lines: [(mark: String, text: String)]
    private let folded: [UInt8]
    /// 每一行在 `folded` 里从哪开始。
    private let starts: [Int]

    init(_ lines: [(mark: String, text: String)]) {
      self.lines = lines
      var folded: [UInt8] = []
      var starts: [Int] = []
      for line in lines {
        starts.append(folded.count)
        folded += Array(MeetingSearch.fold(line.text).utf8)
        folded.append(0x0A)
      }
      self.folded = folded
      self.starts = starts
    }

    func firstLine(with term: Term) -> Int? {
      firstOffset(of: term, in: 0..<folded.count).map { offset in
        starts.partitioningIndex { $0 > offset } - 1
      }
    }

    func contains(_ term: Term, inLine line: Int) -> Bool {
      firstOffset(of: term, in: starts[line]..<(line + 1 < starts.count ? starts[line + 1] : folded.count)) != nil
    }

    private func firstOffset(of term: Term, in range: Range<Int>) -> Int? {
      folded.withUnsafeBytes { all in
        guard let base = all.baseAddress else { return nil }
        var from = range.lowerBound
        while from < range.upperBound,
          let hit = memmem(base + from, range.upperBound - from, term.bytes, term.bytes.count)
        {
          let offset = UnsafeRawPointer(hit) - base
          if !term.isWholeWord || term.isWord(at: offset, in: all) { return offset }
          from = offset + 1
        }
        return nil
      }
    }

    func snippet(ofLine index: Int, around term: Term) -> String {
      let limit = 80
      let (mark, text) = lines[index]
      let line = text.trimmingCharacters(in: .whitespaces)
      guard mark.count + line.count > limit else { return mark + line }
      let characters = Array(line)
      let hit = line.range(of: term.text, options: [.caseInsensitive, .widthInsensitive])
        .map { line.distance(from: line.startIndex, to: $0.lowerBound) } ?? 0
      // 发言人留着，长句子从命中处前面一点截。
      let speaker = line.firstIndex(of: "：").map { line.distance(from: line.startIndex, to: $0) + 1 } ?? 0
      let head = mark.hasPrefix("[") ? String(characters.prefix(min(speaker, 20))) : ""
      let room = limit - mark.count - head.count - 2
      let start = max(head.count, min(hit - 15, characters.count - room))
      let end = min(characters.count, start + room)
      return mark + head + (start > head.count ? "…" : "") + String(characters[start..<end])
        + (end < characters.count ? "…" : "")
    }
  }
}

extension Array where Element == Int {
  /// 已排好序，找第一个满足的位置。
  fileprivate func partitioningIndex(where belongs: (Int) -> Bool) -> Int {
    var (low, high) = (0, count)
    while low < high {
      let middle = (low + high) / 2
      if belongs(self[middle]) { high = middle } else { low = middle + 1 }
    }
    return low
  }
}
