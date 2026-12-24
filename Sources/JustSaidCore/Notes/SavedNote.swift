import Foundation

/// 用户点「存为补充记录」存下的一条模型回答或判断，在 `notes.md` 里占一行：
///
///     - [00:12:30] 问：报价含税吗？答：含税，按 6%。（来自问答：本场 12:28、通用知识）
///     - [00:31:05] 能不能落地：发言人 2 认为要先补接口。（来自视角：本场 30:40、31:05）
///
/// 行尾的来历是唯一的凭据：纪要、问答和缺口检查都靠它认出这不是会上的话，也不是用户写的。
/// 只写会内编号，不写昵称，也不写往期会议的名字，因为这份文件会发给模型。
package struct SavedNote: Hashable, Sendable {
  /// 会议计时（秒）：问答是提问时刻，视角是最后一句原话的时间。
  package let elapsed: TimeInterval
  package let text: String
  /// 「来自问答：本场 12:28」，没有依据时只写「来自问答」。
  package let suffix: String
  private let origin: String

  /// 正文为空的回答没有可存的。
  package init?(question: String, askedAt: TimeInterval, answer: MeetingQAAnswer, afterMeeting: Bool = false) {
    let body = Self.oneLine(MeetingTranscriptSnapshot.renderSpeakerReferences(answer.body, names: [:]))
    guard !body.isEmpty else { return nil }
    let question = Self.oneLine(question)
    let gap = question.last.map(Self.closing.contains) == true ? "" : "；"
    let firstQuote = answer.sources.lazy.compactMap { source -> TimeInterval? in
      if case .thisMeeting(let time) = source { return time }
      return nil
    }.first
    self.init(
      elapsed: afterMeeting ? (firstQuote ?? askedAt) : askedAt, text: "问：\(question)\(gap)答：\(body)",
      origin: afterMeeting ? "来自会后问答" : NotesWriter.answerSuffix, basis: Self.basis(answer.sources))
  }

  /// 视角里的一块。名字用用户当初写的问题，不用显示名：显示名可能是用户改成的带昵称的名字，从不发给模型。
  package init?(focus: MeetingFocus, block: SummaryBlock) {
    guard let time = block.latestSourceTime, let source = block.source else { return nil }
    let content =
      switch block.content {
      case .text(let text): text.plainText
      case .visualization(let chart): Self.plain(chart)
      }
    let body = Self.oneLine(MeetingTranscriptSnapshot.renderSpeakerReferences(content, names: [:]))
    guard !body.isEmpty else { return nil }
    self.init(
      elapsed: time, text: "\(Self.oneLine(focus.intent))：\(block.inferred ? "推断：" : "")\(body)",
      origin: NotesWriter.focusSuffix, basis: Self.basis(source.lines.map { .thisMeeting($0.timestamp) }))
  }

  private init(elapsed: TimeInterval, text: String, origin: String, basis: [String]) {
    self.elapsed = elapsed
    self.text = text
    self.origin = origin
    suffix = basis.isEmpty ? origin : "\(origin)：\(basis.joined(separator: "、"))"
  }

  package var line: String { NotesWriter.line(elapsed: elapsed, text: text, suffix: suffix) }

  /// 文件里的这一行是不是同一条。不比依据：往期会议删掉以后，同一条回答的依据会从日期变成「往期会议」。
  package func matches(_ line: String) -> Bool {
    let head = NotesWriter.line(elapsed: elapsed, text: text, suffix: nil) + "（\(origin)"
    return line.hasPrefix(head) && Self.isSaved(line)
  }

  /// 行尾带着问答或视角的来历。手写时自己写上也会当成存下的，和「来自标记」一样。
  package static func isSaved(_ line: String) -> Bool { split(line) != nil }

  /// 正文和行尾的来历分开，来历不带括号。不是存下的返回 nil。
  package static func split(_ line: String) -> (body: String, origin: String)? {
    guard let match = line.firstMatch(of: /（((?:来自问答|来自会后问答|来自视角)(?:：[^（）]*)?)）\s*$/) else { return nil }
    return (String(line[..<match.range.lowerBound]), String(match.1))
  }

  private static func basis(_ sources: [MeetingQASource]) -> [String] {
    var times: [String] = []
    var others: [String] = []
    for source in sources {
      let label: String
      switch source {
      case .thisMeeting(let seconds):
        let time = MeetingQATimeLabel.format(seconds)
        if !times.contains(time) { times.append(time) }
        continue
      case .pastMeeting(let meeting): label = "\(day.string(from: meeting.startedAt)) 的会"
      case .missingPastMeeting, .notes, .generalKnowledge: label = source.token
      case .web(let citation):
        label = citation?.url.host(percentEncoded: false).map { "\(source.token) \($0)" } ?? source.token
      }
      if !others.contains(label) { others.append(label) }
    }
    return (times.isEmpty ? [] : ["本场 " + times.joined(separator: "、")]) + others
  }

  private static let day: DateFormatter = {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "zh_CN")
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter
  }()

  private static let closing: Set<Character> = ["。", "！", "？", "；", "：", "，", ".", "!", "?", ";", ":", ","]

  /// 一条只占一行，不然会议页会拆成几条。上一行已有标点就直接接上。
  private static func oneLine(_ text: String) -> String {
    text.components(separatedBy: .newlines)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
      .reduce(into: "") { result, line in
        let line = line.hasPrefix("- ") ? String(line.dropFirst(2)) : line
        if let last = result.last, !closing.contains(last) { result += "；" }
        result += line
      }
  }

  /// 图和表用留痕的文字版，去掉 Markdown 记号。
  private static func plain(_ chart: SummaryVisualization) -> String {
    SummaryMarkdownRenderer.visualizationLines(chart).compactMap { raw -> String? in
      let line = raw.replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespaces)
      if line.hasPrefix("### ") { return line.dropFirst(4) + "：" }
      guard line.hasPrefix("|") else { return line }
      let cells = line.dropFirst().dropLast().components(separatedBy: " | ")
        .map { $0.trimmingCharacters(in: .whitespaces) }
      return cells.allSatisfy { $0 == "---" } ? nil : cells.joined(separator: " / ")
    }
    .joined(separator: "\n")
  }
}

/// 保留原始快照和字节范围。显示时的排序、排除和提炼失败文案都不参与定位。
package struct NoteRecord: Sendable, Equatable {
  fileprivate let snapshot: Data
  fileprivate let range: Range<Int>
  package let timecode: String?
  package let text: String
  package var offset: Int { range.lowerBound }
  package var raw: String { String(decoding: snapshot[range], as: UTF8.self).trimmingCharacters(in: .newlines) }
  package var isPending: Bool { timecode != nil && text == "已标记，提炼中…" }

  package static func records(in content: String) -> [Self] {
    let bytes = Data(content.utf8)
    var records: [Self] = []
    var start = 0
    var end = 0
    var time: String?
    var bodyStart = 0
    func finish() {
      guard start < end else { return }
      let body = String(decoding: bytes[bodyStart..<end], as: UTF8.self)
        .trimmingCharacters(in: .whitespacesAndNewlines)
      records.append(Self(snapshot: bytes, range: start..<end, timecode: time, text: body))
    }
    var cursor = 0
    while cursor < bytes.count {
      let next = bytes[cursor...].firstIndex(of: 10).map { $0 + 1 } ?? bytes.count
      let line = String(decoding: bytes[cursor..<next], as: UTF8.self)
      defer { cursor = next }
      guard !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
      let head = line.prefixMatch(of: /[ \t]*[-*][ \t]+\[([0-9]{2,}:[0-9]{2}:[0-9]{2})\]/)
      if head != nil || time == nil {
        finish()
        start = cursor
        time = head.map { String($0.1) }
        bodyStart = cursor + (head?.0.utf8.count ?? 0)
      }
      end = next
    }
    finish()
    return records
  }
}

package struct NoteChanged: LocalizedError, Sendable {
  package init() {}
  package var errorDescription: String? { "这条记录已经变了" }
}

/// 会后往 `notes.md` 里存。正在录的那场不走这里：`NotesWriter` 手里有整份内容，绕开它会被盖掉。
package enum SavedNoteFile {
  private static let lock = NSLock()

  package static func lines(_ paths: MeetingPaths) -> [String] {
    (try? Data(contentsOf: paths.notes)).map(lines(in:)) ?? []
  }

  package static func delete(_ record: NoteRecord, from paths: MeetingPaths, meetingID: UUID) throws {
    try edit(paths, meetingID: meetingID) { current in
      guard !record.isPending, current == record.snapshot else { throw NoteChanged() }
      current.removeSubrange(record.range)
    }
  }

  package static func restore(_ record: NoteRecord, to paths: MeetingPaths, meetingID: UUID) throws {
    try edit(paths, meetingID: meetingID) { current in
      var remaining = record.snapshot
      remaining.removeSubrange(record.range)
      guard current.starts(with: remaining) else { throw NoteChanged() }
      let appended = current.dropFirst(remaining.count)
      // 同步可能已经把删掉的记录接了回来。末行没有换行时，还要辨别同前缀的长句。
      let deleted = record.snapshot[record.range]
      if appended.starts(with: deleted) {
        let next = appended.dropFirst(deleted.count).first
        if deleted.last == 10 || next == nil || next == 10 || next == 13 { return }
      }
      var restored = record.snapshot
      if !appended.isEmpty, restored.last != 10, appended.first != 10 { restored.append(10) }
      restored.append(contentsOf: appended)
      current = restored
    }
  }

  private static func edit(
    _ paths: MeetingPaths, meetingID: UUID, change: (inout Data) throws -> Void
  ) throws {
    lock.lock()
    defer { lock.unlock() }
    try MeetingIdentity.verify(directory: paths.directory, expected: meetingID)
    var current: Data
    do { current = try Data(contentsOf: paths.notes) }
    catch CocoaError.fileReadNoSuchFile { throw NoteChanged() }
    let before = current
    try change(&current)
    guard current != before else { return }
    guard FileManager.default.isWritableFile(atPath: paths.notes.path) else { throw CocoaError(.fileWriteNoPermission) }
    try current.write(to: paths.notes, options: .atomic)
  }

  /// 只在末尾加一行，前面一个字节不动。已经有这一条就不写。会议目录不在、换成了另一场会时抛错，不建目录。
  package static func append(_ note: SavedNote, to paths: MeetingPaths, meetingID: UUID) throws {
    lock.lock()
    defer { lock.unlock() }
    try MeetingIdentity.verify(directory: paths.directory, expected: meetingID)
    guard FileManager.default.fileExists(atPath: paths.notes.path) else {
      try Data((note.line + "\n").utf8).write(to: paths.notes, options: .withoutOverwriting)
      return
    }
    let current = try Data(contentsOf: paths.notes)
    guard !lines(in: current).contains(where: note.matches) else { return }
    let handle = try FileHandle(forWritingTo: paths.notes)
    defer { try? handle.close() }
    try handle.seekToEnd()
    let gap = current.isEmpty || current.last == 0x0A ? "" : "\n"
    try handle.write(contentsOf: Data((gap + note.line + "\n").utf8))
  }

  /// 两台电脑会后各存过，同步软件留下一份冲突副本：把副本里多出来的那几条接到现用的末尾。
  /// 本机可能删过手写记录。副本有新存的回答或判断时也接进来，允许删过的记录回来。
  /// 返回现用的那份有没有变。
  package static func mergeConflictCopies(
    _ paths: MeetingPaths, meetingID: UUID, using conflicts: SyncConflictCopies
  ) -> Bool {
    guard !conflicts.copies(of: paths.notes).isEmpty,
      (try? MeetingIdentity.verify(directory: paths.directory, expected: meetingID)) != nil
    else { return false }
    lock.lock()
    defer { lock.unlock() }
    let known = Set(lines(paths))
    return conflicts.merge(
      into: paths.notes, kind: "notes",
      decode: { data in
        guard let text = String(data: data, encoding: .utf8),
          lines(in: data).allSatisfy({ known.contains($0) || SavedNote.isSaved($0) })
            || lines(in: data).contains(where: { !known.contains($0) && SavedNote.isSaved($0) })
        else { throw CocoaError(.fileReadCorruptFile) }
        return text
      },
      encode: { Data($0.utf8) },
      join: { current, copies in
        var joined = current
        // 同一条的依据两台可能不同（往期会议在一台上删了），不比依据。
        func identity(_ line: String) -> String {
          SavedNote.split(line).map { "\($0.body)（\($0.origin.prefix(NotesWriter.answerSuffix.count))" } ?? line
        }
        var seen = Set(lines(in: Data(current.utf8)).map(identity))
        for line in copies.flatMap({ lines(in: Data($0.utf8)) }) where seen.insert(identity(line)).inserted {
          if !joined.isEmpty, !joined.hasSuffix("\n") { joined += "\n" }
          joined += line + "\n"
        }
        return joined
      }) != nil
  }

  private static func lines(in data: Data) -> [String] {
    String(decoding: data, as: UTF8.self).components(separatedBy: "\n")
      .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
  }
}
