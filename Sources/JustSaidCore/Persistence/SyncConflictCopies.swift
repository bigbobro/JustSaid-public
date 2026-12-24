import CryptoKit
import Foundation

/// 两台电脑靠 Syncthing 同步时，两边都改过的文件只留一份，另一份改名成
/// `<名字>.sync-conflict-<日期>-<时间>-<设备>.<扩展名>`。这里把那一份合回现用的文件
/// （规则：`docs/specs/core/todo-store-contract.md` 第 8 节，`docs/features/meeting-directory-identity/prd.md`「两台电脑」）。
///
/// 只管一件事的安全：先把两边原样备份到本机不同步的位置，再写合好的，最后拿走副本。停在哪一步都能重来，
/// 因为合好的再和同一份副本合，不丢内容，最多再合一轮就稳定。怎么合由各个存储决定。
///
/// 存储默认不带它。只有 App 入口（`JustSaidApp`）带上，验证程序用默认路径建的存储不会动真实文件。
public final class SyncConflictCopies: @unchecked Sendable {
  public let backupRoot: URL

  private let diagnostics: DiagnosticEventLedger
  private let fileManager: FileManager
  // Safety invariant: `reported` 只在 `lock` 内读写。同一份读不懂的副本进一次页面查一次，只记一次。
  private let lock = NSLock()
  private var reported: Set<String> = []

  public init(
    backupRoot: URL = SyncConflictCopies.defaultBackupRoot(),
    diagnostics: DiagnosticEventLedger = .shared,
    fileManager: FileManager = .default
  ) {
    self.backupRoot = backupRoot
    self.diagnostics = diagnostics
    self.fileManager = fileManager
  }

  /// 不放在 `~/JustSaid` 下：那里会被同步。
  public static func defaultBackupRoot() -> URL {
    URL.applicationSupportDirectory.appendingPathComponent("JustSaid/SyncConflictBackups", isDirectory: true)
  }

  /// 按名字排好，两台电脑拿到同样的顺序。
  func copies(of fileURL: URL) -> [URL] {
    let suffix = fileURL.pathExtension.isEmpty ? "" : ".\(fileURL.pathExtension)"
    let prefix = fileURL.deletingPathExtension().lastPathComponent + ".sync-conflict-"
    let directory = fileURL.deletingLastPathComponent()
    let names = (try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? []
    return names.filter { name in
      guard name.hasPrefix(prefix), name.hasSuffix(suffix) else { return false }
      let stamp = name.dropFirst(prefix.count).dropLast(suffix.count)
      return stamp.wholeMatch(of: /\d{8}-\d{6}(-[A-Z0-9]{7})?/) != nil
    }
    .sorted()
    .map { directory.appendingPathComponent($0) }
    .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
  }

  /// 返回合好并已落盘的值。nil 表示现用的那份没动：没有副本、副本里没有新东西，或这次没合成。
  /// 现用的那份不在或读不懂时什么都不动：文件可能还没同步到。读不懂的副本留在原处。
  func merge<Value: Equatable>(
    into fileURL: URL,
    kind: String,
    decode: (Data) throws -> Value,
    encode: (Value) throws -> Data,
    join: (_ current: Value, _ copies: [Value]) throws -> Value
  ) -> Value? {
    guard !copies(of: fileURL).isEmpty else { return nil }
    do {
      // 同步可能正好在读和写之间换进新文件。换了就用新的重算，不盖掉它。
      for _ in 0..<3 {
        let copies = copies(of: fileURL)
        guard !copies.isEmpty else { return nil }
        guard fileManager.fileExists(atPath: fileURL.path) else { return nil }
        let currentData = try Data(contentsOf: fileURL)
        guard let current = try? decode(currentData) else {
          report("skipped", kind: kind, reason: "currentUnreadable", key: fileURL.lastPathComponent)
          return nil
        }
        var usable: [(url: URL, data: Data, value: Value)] = []
        for url in copies {
          guard let data = try? Data(contentsOf: url), let value = try? decode(data) else {
            report("skipped", kind: kind, reason: "copyUnreadable", key: url.lastPathComponent)
            continue
          }
          usable.append((url, data, value))
        }
        guard !usable.isEmpty else { return nil }
        let joined = try join(current, usable.map(\.value))
        let changed = joined != current
        let output = changed ? try encode(joined) : currentData

        try backUp(currentData, of: fileURL, kind: kind)
        for copy in usable { try backUp(copy.data, of: copy.url, kind: kind) }

        guard try Data(contentsOf: fileURL) == currentData else { continue }
        if changed { try output.write(to: fileURL, options: .atomic) }
        // 拿不走就留着：下次再合一遍，结果不变。
        var kept = 0
        for copy in usable where (try? Data(contentsOf: copy.url)) == copy.data {
          do { try fileManager.removeItem(at: copy.url) } catch { kept += 1 }
        }
        report(
          "merged", kind: kind, reason: kept > 0 ? "copyKept" : changed ? nil : "nothingNew",
          key: nil, count: usable.count)
        return changed ? joined : nil
      }
      report("failed", kind: kind, reason: "keptChanging", key: nil)
    } catch {
      report("failed", kind: kind, reason: Self.category(error), key: nil)
    }
    return nil
  }

  /// 名字带内容的摘要：重来一次不会多出一份，也不会盖掉另一份。写完读回来核对。
  private func backUp(_ data: Data, of source: URL, kind: String) throws {
    let directory = backupRoot.appendingPathComponent(kind, isDirectory: true)
    let digest = SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined()
    let destination = directory.appendingPathComponent("\(digest)-\(source.lastPathComponent)")
    if (try? Data(contentsOf: destination)) != data {
      try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
      try data.write(to: destination, options: .atomic)
    }
    // 里面有待办原文，只给本人读写。上次写完没来得及改权限的也补上。
    try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
    guard try Data(contentsOf: destination) == data else { throw CocoaError(.fileWriteUnknown) }
  }

  private func report(_ outcome: String, kind: String, reason: String?, key: String?, count: Int? = nil) {
    if let key {
      let isNew = lock.withLock { reported.insert("\(kind)/\(outcome)/\(key)").inserted }
      guard isNew else { return }
    }
    var fields = DiagnosticEventFields()
    fields.family = "storage"
    fields.operation = "syncConflictMerge"
    fields.stage = kind
    fields.outcome = outcome
    fields.category = reason
    fields.segmentCount = count
    diagnostics.append(
      event: "storage.syncConflictMerge", severity: outcome == "merged" ? .notice : .error,
      source: "SyncConflictCopies", fields: fields)
  }

  /// 只留错误的域和编号，不带路径。
  private static func category(_ error: Error) -> String {
    let error = error as NSError
    return "\(error.domain)#\(error.code)"
  }
}
