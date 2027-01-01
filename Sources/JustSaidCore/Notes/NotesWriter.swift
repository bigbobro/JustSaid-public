import Foundation

public enum NotesWriterError: LocalizedError, Sendable {
  case emptyText
  case unknownMarkPlaceholder

  public var errorDescription: String? {
    switch self {
    case .emptyText:
      return "笔记内容不能为空"
    case .unknownMarkPlaceholder:
      return "找不到待更新的标记占位行"
    }
  }
}

/// 会议目录里 `meeting.json` 的身份核对不成(缺失、读失败、解码失败、没有有效 id、id 不是预期那一场)。
/// 说明沿用底层错误的系统说明,不新增界面文字(票 02「一场会的身份」)。
public struct NotesIdentityError: LocalizedError, Sendable {
  public let underlying: any Error

  public var errorDescription: String? { underlying.localizedDescription }
}

/// 一场会的身份核对:读会议目录里 `meeting.json` 的 `id`,必须等于建会时 record 的 id。
/// 只解出 `id` 一个字段,不依赖元数据其余字段的格式。读不出、解不开、没有 id 或 id 不同都算核对不成。
public enum MeetingIdentity {
  private struct IdentityOnly: Decodable {
    let id: UUID
  }

  /// 能确认目录里已是另一场会。读不出、解不开时不算,那种情况不知道发生了什么。
  package static func isReplaced(directory: URL, expected: UUID) -> Bool {
    guard let data = try? Data(contentsOf: MeetingPaths(directory: directory).metadata),
      let found = try? JSONDecoder().decode(IdentityOnly.self, from: data).id
    else { return false }
    return found != expected
  }

  public static func verify(directory: URL, expected: UUID) throws {
    let metadataURL = MeetingPaths(directory: directory).metadata
    let data: Data
    do {
      data = try Data(contentsOf: metadataURL)
    } catch {
      throw NotesIdentityError(underlying: error)
    }
    let found: UUID
    do {
      found = try JSONDecoder().decode(IdentityOnly.self, from: data).id
    } catch {
      throw NotesIdentityError(
        underlying: CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: metadataURL.path]))
    }
    guard found == expected else {
      throw NotesIdentityError(
        underlying: CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: metadataURL.path]))
    }
  }
}

public struct NotesMarkToken: Hashable, Sendable {
  fileprivate let id: UUID

  fileprivate init(id: UUID = UUID()) {
    self.id = id
  }
}

/// 会中笔记落盘：自由文本 + 自动会议时间戳（拍板 B6），格式与 design.md §3 一致：
/// `- [HH:MM:SS] 自由文本`。与 `LiveTranscriptWriter` 同构（actor + 原子写入 + 追加即持久化）。
public actor NotesWriter {
  /// 「标记重点」提炼按下之前这么多秒的话。
  package static let markWindow: TimeInterval = 75
  /// 标记重点提炼出来的那一条，行尾带这个。
  package static let markSuffix = "来自标记"
  /// 存下的问答回答和视角判断，后面接「：依据」。格式和认法都在 `SavedNote`。
  package static let answerSuffix = "来自问答"
  package static let focusSuffix = "来自视角"

  private let fileURL: URL
  /// 这个写入者属于哪一场(建会时 record 的 id)。nil 只给检查程序的旧用法:不核对身份。
  private let meetingID: UUID?
  private var original = Data()
  private var persisted = Data()
  private var lines: [String] = []
  private var itemIndexes: [UUID: Int] = [:]
  private var markLineIndexes: [UUID: Int] = [:]

  /// `meetingID` 给出时,建文件、读旧行和之后每次写盘之前都先核对目录里 `meeting.json` 的身份;
  /// 核对不成抛 `NotesIdentityError`,不建目录、不建空 notes.md、不读路径上已有的行。
  public init(fileURL: URL, meetingID: UUID? = nil) throws {
    self.fileURL = fileURL
    self.meetingID = meetingID
    if let meetingID {
      try MeetingIdentity.verify(directory: fileURL.deletingLastPathComponent(), expected: meetingID)
    }

    try FileManager.default.createDirectory(
      at: fileURL.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )

    do {
      let existing = try String(contentsOf: fileURL, encoding: .utf8)
      original = Data(existing.utf8)
      persisted = original
    } catch CocoaError.fileReadNoSuchFile {
      try Data().write(to: fileURL, options: .withoutOverwriting)
    }
  }

  /// 追加一条笔记；`elapsed` 为相对会议开始的秒数，`suffix` 为可选的来源标注（如“来自标记”）。
  @discardableResult
  public func append(
    elapsed: TimeInterval,
    text: String,
    suffix: String? = nil,
    itemID: UUID? = nil
  ) throws -> String {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      throw NotesWriterError.emptyText
    }

    let line = Self.line(elapsed: elapsed, text: trimmed, suffix: suffix)
    lines.append(line)
    do {
      try persist()
    } catch {
      // 被拒的写入不留在内存里,免得下一次整文件覆写把它夹带出去。
      lines.removeLast()
      throw error
    }
    if let itemID { itemIndexes[itemID] = lines.count - 1 }
    return line
  }

  /// 正在录的那场存一条回答或判断。已经有这一条就不写，返回 false。
  package func append(_ note: SavedNote, itemID: UUID) throws -> Bool {
    let existing = String(decoding: original, as: UTF8.self).components(separatedBy: "\n")
    guard !lines.contains(where: note.matches), !existing.contains(where: note.matches) else { return false }
    try append(elapsed: note.elapsed, text: note.text, suffix: note.suffix, itemID: itemID)
    return true
  }

  package static func line(elapsed: TimeInterval, text: String, suffix: String?) -> String {
    "- [\(formatTimestamp(elapsed))] \(text)" + (suffix.map { "（\($0)）" } ?? "")
  }

  /// 「标记」先落一个可见占位行；重试时复用原 token 原地替换，避免产生重复笔记。
  public func writeMarkPlaceholder(
    token: NotesMarkToken? = nil,
    itemID: UUID? = nil,
    elapsed: TimeInterval
  ) throws -> NotesMarkToken {
    let token = token ?? NotesMarkToken()
    let line = Self.pendingMarkLine(Self.formatTimestamp(elapsed))
    if let index = markLineIndexes[token.id], lines.indices.contains(index) {
      let previous = lines[index]
      lines[index] = line
      do {
        try persist()
      } catch {
        lines[index] = previous
        throw error
      }
    } else {
      markLineIndexes[token.id] = lines.count
      lines.append(line)
      do {
        try persist()
      } catch {
        lines.removeLast()
        markLineIndexes.removeValue(forKey: token.id)
        throw error
      }
    }
    if let itemID { itemIndexes[itemID] = markLineIndexes[token.id] }
    return token
  }

  public func resolveMark(
    token: NotesMarkToken,
    text: String
  ) throws {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      throw NotesWriterError.emptyText
    }
    guard
      let index = markLineIndexes[token.id],
      lines.indices.contains(index)
    else {
      throw NotesWriterError.unknownMarkPlaceholder
    }
    let timestamp = Self.timestamp(from: lines[index]) ?? "00:00:00"
    let previousLine = lines[index]
    lines[index] = "- [\(timestamp)] \(trimmed)（\(Self.markSuffix)）"
    do {
      try persist()
      markLineIndexes.removeValue(forKey: token.id)
    } catch {
      lines[index] = previousLine
      throw error
    }
  }

  public func failMark(token: NotesMarkToken) throws {
    guard
      let index = markLineIndexes[token.id],
      lines.indices.contains(index)
    else {
      throw NotesWriterError.unknownMarkPlaceholder
    }
    let timestamp = Self.timestamp(from: lines[index]) ?? "00:00:00"
    let previous = lines[index]
    lines[index] = Self.failedMarkLine(timestamp)
    do {
      try persist()
    } catch {
      lines[index] = previous
      throw error
    }
  }

  package struct Removal: Sendable {
    fileprivate let id: UUID
    fileprivate let index: Int
    fileprivate let line: String
    fileprivate let token: UUID?
  }

  /// 一行在内存里是一条完整记录（可以有续行）。先写盘，成功后再移动在途标记的下标。
  package func delete(id: UUID, elapsed: TimeInterval, text: String, suffix: String?, failed: Bool) throws -> Removal {
    let expected = failed ? Self.failedMarkLine(Self.formatTimestamp(elapsed))
      : Self.line(elapsed: elapsed, text: text.trimmingCharacters(in: .whitespacesAndNewlines), suffix: suffix)
    guard let index = itemIndexes[id], lines[index].utf8.elementsEqual(expected.utf8) else { throw NoteChanged() }
    let token = markLineIndexes.first { $0.value == index }?.key
    guard token == nil || failed else { throw NoteChanged() }
    let line = lines.remove(at: index)
    do { try persist(checkSnapshot: true) } catch {
      lines.insert(line, at: index)
      throw error
    }
    itemIndexes[id] = nil
    if let token { markLineIndexes[token] = nil }
    itemIndexes = itemIndexes.mapValues { $0 > index ? $0 - 1 : $0 }
    markLineIndexes = markLineIndexes.mapValues { $0 > index ? $0 - 1 : $0 }
    return Removal(id: id, index: index, line: line, token: token)
  }

  package func restore(_ removal: Removal) throws {
    let index = removal.index
    guard index <= lines.count, itemIndexes[removal.id] == nil else { throw NoteChanged() }
    lines.insert(removal.line, at: index)
    do { try persist(checkSnapshot: true) } catch {
      lines.remove(at: index)
      throw error
    }
    itemIndexes = itemIndexes.mapValues { $0 >= index ? $0 + 1 : $0 }
    markLineIndexes = markLineIndexes.mapValues { $0 >= index ? $0 + 1 : $0 }
    itemIndexes[removal.id] = index
    if let token = removal.token { markLineIndexes[token] = index }
  }

  private static func pendingMarkLine(_ timestamp: String) -> String {
    "- [\(timestamp)] 已标记，提炼中…"
  }

  static func failedMarkLine(_ timestamp: String) -> String {
    "- [\(timestamp)] 标记于 \(timestamp)（提炼失败，可重试）"
  }

  /// notes.md 不保存来源。手写整行与模板字节相同也会命中。
  static func unresolvedMarkTimestamp(in line: String) -> String? {
    guard line.hasPrefix("- ["), let time = timestamp(from: line),
      time.wholeMatch(of: /(?:[0-9]{2}|[1-9][0-9]{2,}):[0-5][0-9]:[0-5][0-9]/) != nil,
      line.utf8.elementsEqual(pendingMarkLine(time).utf8)
        || line.utf8.elementsEqual(failedMarkLine(time).utf8)
    else { return nil }
    return time
  }

  struct ResolvedMark {
    let timestamp: String
    let seconds: TimeInterval
    /// 整条，换过行的含续行。
    let text: String
  }

  /// 逐条过一遍标记重点提炼出来的，返回 nil 就去掉这一条。手写的和占位行原样留下。
  /// 盘上只有行尾这几个字能认出来，手写时自己写上也会当成标记重点。
  static func mapMarks(in content: String, _ transform: (ResolvedMark) -> String?) -> String {
    var output: [String] = []
    var entry: [String] = []
    func flush() {
      guard !entry.isEmpty else { return }
      defer { entry.removeAll() }
      // 末尾的空行不算在这一条里。
      let body = entry.lastIndex { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.map { entry[...$0] } ?? []
      let text = body.joined(separator: "\n")
      guard text.trimmingCharacters(in: .whitespaces).hasSuffix("（\(markSuffix)）"),
        let head = body.first?.wholeMatch(of: /\s*[-*]\s+\[([0-9]{2,}:[0-9]{2}:[0-9]{2})\].*/),
        let seconds = TranscriptAnchor(timecode: String(head.1)).seconds
      else {
        output += entry
        return
      }
      if let mapped = transform(.init(timestamp: String(head.1), seconds: seconds, text: text)) { output.append(mapped) }
      output += entry[body.endIndex...]
    }
    for line in content.components(separatedBy: "\n") {
      if line.prefixMatch(of: /\s*[-*]\s+\[[0-9]{2,}:[0-9]{2}:[0-9]{2}\]/) != nil { flush() }
      entry.append(line)
    }
    flush()
    return output.joined(separator: "\n")
  }

  private func persist(checkSnapshot: Bool = false) throws {
    if let meetingID {
      try MeetingIdentity.verify(directory: fileURL.deletingLastPathComponent(), expected: meetingID)
    }
    let content = lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
    var data = original
    if !data.isEmpty, data.last != 10, !content.isEmpty { data.append(10) }
    data.append(contentsOf: content.utf8)
    // 只有删除和撤销依赖上次写入的快照。外部存盘后仍接受本场的普通写入。
    if checkSnapshot {
      guard try Data(contentsOf: fileURL) == persisted else { throw NoteChanged() }
      guard FileManager.default.isWritableFile(atPath: fileURL.path) else { throw CocoaError(.fileWriteNoPermission) }
    }
    try data.write(to: fileURL, options: .atomic)
    persisted = data
  }

  static func formatTimestamp(_ seconds: TimeInterval) -> String {
    let totalSeconds = max(0, Int(seconds.rounded(.down)))
    let hours = totalSeconds / 3_600
    let minutes = (totalSeconds % 3_600) / 60
    let remainingSeconds = totalSeconds % 60
    return String(format: "%02d:%02d:%02d", hours, minutes, remainingSeconds)
  }

  private static func timestamp(from line: String) -> String? {
    guard
      let start = line.firstIndex(of: "["),
      let end = line[start...].firstIndex(of: "]")
    else {
      return nil
    }
    return String(line[line.index(after: start)..<end])
  }
}
