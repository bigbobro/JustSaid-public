import Foundation

public final class DictionaryStore: @unchecked Sendable {
  private let fileURL: URL
  package var dictionaryFileURL: URL { fileURL }

  /// 词典页拿它给同目录的忽略列表用。
  public let conflicts: SyncConflictCopies?

  private let fileManager: FileManager
  private let lock = NSLock()

  public init(
    fileURL: URL = DictionaryStore.defaultFileURL(),
    fileManager: FileManager = .default,
    conflicts: SyncConflictCopies? = nil
  ) {
    self.fileURL = fileURL
    self.fileManager = fileManager
    self.conflicts = conflicts
  }

  public static func defaultFileURL(
    fileManager: FileManager = .default
  ) -> URL {
    fileManager.homeDirectoryForCurrentUser
      .appendingPathComponent("JustSaid", isDirectory: true)
      .appendingPathComponent("词典.txt")
  }

  /// 解析为主体条目(主体=称呼 语法;纯词行=术语/无别称主体)。
  package func loadEntries() throws -> [DictionaryEntry] {
    DictionaryEntry.parseAll(try load())
  }

  /// 原始行仅供名册事务、词典界面及验证使用。外发统一走 OutboundNames。
  package var rawDictionaryLines: [String] {
    get throws { try load() }
  }

  private func load() throws -> [String] {
    try synchronized { try loadAssumingLock() }
  }

  public func save(_ words: [String]) throws {
    try synchronized { try saveAssumingLock(words) }
  }

  /// 改盘上当前的词典，不用调用方手里的旧表：停在词典页时同步可能已经换进新词。
  package func updateDictionaryLines(_ change: ([String]) -> [String]) throws {
    try synchronized {
      let words = try loadAssumingLock()
      let changed = change(words)
      if changed != words { try saveAssumingLock(changed) }
    }
  }

  /// 把一行改成新内容，只套用这一次的改动。那一行已被另一台电脑加过称呼时，按主体找到它，
  /// 保留它多出来的称呼；主体也没了就当新词加在最前。
  public static func replacing(_ original: String, with new: String, in lines: [String]) -> [String] {
    if lines.contains(original) { return lines.map { $0 == original ? new : $0 } }
    guard let old = DictionaryEntry.parse(original), let edited = DictionaryEntry.parse(new),
      let index = lines.firstIndex(where: { DictionaryEntry.parse($0)?.canonical == old.canonical }),
      let current = DictionaryEntry.parse(lines[index])
    else { return [new] + lines }
    let removed = Set(old.appellations).subtracting(edited.appellations)
    let kept = current.appellations.filter { !removed.contains($0) }
    let added = edited.appellations.filter { !old.appellations.contains($0) && !kept.contains($0) }
    var lines = lines
    lines[index] = line(edited.canonical, kept + added)
    return lines
  }

  /// 冲突副本按词合：现用的那份顺序在前，副本里多出来的词接在后面，同一主体的称呼合到一行。
  /// 词典没有记时间，在一台删掉的词会因为合并回来。
  public func mergeConflictCopies() {
    guard let conflicts else { return }
    synchronized {
      _ = conflicts.merge(
        into: fileURL, kind: "dictionary",
        decode: { data in
          guard let text = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadInapplicableStringEncoding)
          }
          return Self.normalized(text.components(separatedBy: .newlines))
        },
        encode: Self.encode,
        join: { current, copies in copies.reduce(current, Self.merging) })
    }
  }

  static func merging(_ lines: [String], _ others: [String]) -> [String] {
    var result = lines
    for other in others where !result.contains(other) {
      guard let entry = DictionaryEntry.parse(other),
        let index = result.firstIndex(where: { DictionaryEntry.parse($0)?.canonical == entry.canonical }),
        let current = DictionaryEntry.parse(result[index])
      else {
        result.append(other)
        continue
      }
      let known = Set(result.compactMap(DictionaryEntry.parse).filter { $0.canonical == entry.canonical }
        .flatMap(\.appellations))
      let added = entry.appellations.filter { !known.contains($0) }
      if !added.isEmpty { result[index] = line(current.canonical, current.appellations + added) }
    }
    return normalized(result)
  }

  static func line(_ canonical: String, _ appellations: [String]) -> String {
    appellations.isEmpty ? canonical : "\(canonical)=\(appellations.joined(separator: ","))"
  }

  private func loadAssumingLock() throws -> [String] {
    guard fileManager.fileExists(atPath: fileURL.path) else {
      return []
    }
    return Self.normalized(
      try String(contentsOf: fileURL, encoding: .utf8)
        .components(separatedBy: .newlines)
    )
  }

  private func saveAssumingLock(_ words: [String]) throws {
    let data = Self.encode(Self.normalized(words))
    guard (try? Data(contentsOf: fileURL)) != data else { return }
    try fileManager.createDirectory(
      at: fileURL.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    try data.write(to: fileURL, options: .atomic)
  }

  private static func encode(_ lines: [String]) -> Data {
    Data((lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n").utf8)
  }

  private static func normalized(_ words: [String]) -> [String] {
    var seen: Set<String> = []
    return words.flatMap { $0.components(separatedBy: .newlines) }.compactMap { word in
      let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty, seen.insert(trimmed).inserted else {
        return nil
      }
      return trimmed
    }
  }

  private func synchronized<T>(_ work: () throws -> T) rethrows -> T {
    lock.lock()
    defer { lock.unlock() }
    return try work()
  }
}

package struct TermReceipt: Sendable {
  let before: Roster
  let after: Roster
  let original: Data?
  let written: Data?
  package let skipped: [String]
}

extension DictionaryStore {
  typealias BeforeReplace = (Roster, Roster, () throws -> Void, inout Bool) throws -> Void

  // 名单先写临时文件并读回，确认词典仍是刚才那份后再写词典，最后换上名单。
  // 如果最后一次改名失败，只回滚自己写出的那份，不能覆盖刚同步的内容。
  @discardableResult
  func transact(
    roster: RosterStore, undo: TermReceipt? = nil,
    beforeReplace: BeforeReplace = { _, _, write, _ in try write() },
    _ change: (inout Roster, inout [String], inout [String]) throws -> Void
  ) throws -> TermReceipt {
    try synchronized {
      func bytes() throws -> Data? {
        do { return try Data(contentsOf: fileURL) } catch CocoaError.fileReadNoSuchFile { return nil }
      }
      func write(_ data: Data?) throws {
        if let data {
          try fileManager.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
          try data.write(to: fileURL, options: .atomic)
        } else {
          try fileManager.removeItem(at: fileURL)
        }
      }
      let original = try bytes()
      let lines = try loadAssumingLock()
      var next = lines, skipped: [String] = []
      var before = Roster(), written = original, voicesCommitted = false
      func commit() throws {
        guard try bytes() == original else { throw TermFailure.stale }
        let target: Data?
        if let undo { target = undo.original } else {
          target = next == lines ? original : Self.encode(Self.normalized(next))
        }
        if target != original {
          try write(target)
          written = target
        }
      }
      do {
        let after = try roster.edit({ list in
          before = list
          if let undo {
            guard list == undo.after, original == undo.written else { throw TermFailure.stale }
            list = undo.before
          } else {
            list.absorb(lines)
            try change(&list, &next, &skipped)
          }
          // 名单没有变化时 RosterStore 不写临时文件。
          if list == before { try commit() }
        }, check: { saved in
          if before != saved {
            try beforeReplace(before, saved, commit, &voicesCommitted)
          }
        })
        return TermReceipt(before: before, after: after, original: original, written: written, skipped: skipped)
      } catch {
        // 声音已提交时，重开将补完名单，词典也要保留新值。
        if !voicesCommitted, written != original, try bytes() == written { try write(original) }
        throw error
      }
    }
  }
}
