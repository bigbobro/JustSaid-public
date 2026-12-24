import Foundation

/// 收割箱忽略表(08-17 #4):被用户点「忽略」的词面集合,不再进收割箱重复打扰。
///
/// 与词典文件同目录(`~/JustSaid/dictionary-harvest-ignored.json`),模式抄
/// `DictionaryStore`(NSLock + 缺文件视为空表);落盘走 `StructuredArtifactCodec`
/// 统一文本边界——词面来自模型提取,属不可信输入。
/// 忽略只影响收割箱聚合呈现,不回写任何会议的 minutes.json。
public final class HarvestIgnoreStore: @unchecked Sendable {
  public let fileURL: URL

  private let fileManager: FileManager
  private let conflicts: SyncConflictCopies?
  private let lock = NSLock()

  public init(
    fileURL: URL = HarvestIgnoreStore.defaultFileURL(),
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
    DictionaryStore.defaultFileURL(fileManager: fileManager)
      .deletingLastPathComponent()
      .appendingPathComponent("dictionary-harvest-ignored.json")
  }

  public func load() throws -> Set<String> {
    try synchronized {
      guard fileManager.fileExists(atPath: fileURL.path) else {
        return []
      }
      let data = try Data(contentsOf: fileURL)
      return Set(
        try StructuredArtifactCodec.decode([String].self, from: data)
          .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
          .filter { !$0.isEmpty }
      )
    }
  }

  /// 追加一个忽略词面;已在表中为幂等成功。
  public func ignore(_ word: String) throws {
    try ignoreAll([word])
  }

  /// One locked, atomic write for a confirmed batch; preserve all existing ignored words.
  public func ignoreAll(_ candidates: [String]) throws {
    let additions = Set(
      candidates.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty })
    guard !additions.isEmpty else { return }
    try synchronized {
      var words: Set<String> = []
      if fileManager.fileExists(atPath: fileURL.path) {
        let data = try Data(contentsOf: fileURL)
        words = Set(try StructuredArtifactCodec.decode([String].self, from: data))
      }
      guard !additions.isSubset(of: words) else { return }
      words.formUnion(additions)
      try fileManager.createDirectory(
        at: fileURL.deletingLastPathComponent(),
        withIntermediateDirectories: true
      )
      let encoded = try StructuredArtifactCodec.encode(words.sorted())
      try encoded.write(to: fileURL, options: .atomic)
    }
  }

  /// 删掉一批词面。和追加一样持锁、原子写入。按去空白、大小写折叠匹配，
  /// 所以恢复一个候选时，它的每一种写法都不会留在表里。表里没有这些词面也算成功。
  public func removeAll(_ candidates: [String]) throws {
    let removals = Set(candidates.map(normalizedFace).filter { !$0.isEmpty })
    guard !removals.isEmpty else { return }
    try synchronized {
      guard fileManager.fileExists(atPath: fileURL.path) else { return }
      let data = try Data(contentsOf: fileURL)
      let words = try StructuredArtifactCodec.decode([String].self, from: data)
      let remaining = words.filter { !removals.contains(normalizedFace($0)) }
      guard remaining.count != words.count else { return }
      try fileManager.createDirectory(
        at: fileURL.deletingLastPathComponent(),
        withIntermediateDirectories: true
      )
      let encoded = try StructuredArtifactCodec.encode(remaining.sorted())
      try encoded.write(to: fileURL, options: .atomic)
    }
  }

  /// 冲突副本：两边忽略过的词都留。在一台恢复过的词会因为合并又被忽略。
  public func mergeConflictCopies() {
    guard let conflicts else { return }
    synchronized {
      _ = conflicts.merge(
        into: fileURL, kind: "dictionary-ignored",
        decode: { Set(try StructuredArtifactCodec.decode([String].self, from: $0)) },
        encode: { try StructuredArtifactCodec.encode($0.sorted()) },
        join: { current, copies in copies.reduce(current) { $0.union($1) } })
    }
  }

  private func normalizedFace(_ value: String) -> String {
    value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
  }

  private func synchronized<T>(_ work: () throws -> T) rethrows -> T {
    lock.lock()
    defer { lock.unlock() }
    return try work()
  }
}
