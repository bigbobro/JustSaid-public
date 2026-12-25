import Foundation
import JustSaidCore

/// 存下的一份文件：开头几行说明，一道横线，然后是正文。
/// 又取同一场时靠开头认出是哪场会、哪一样、含不含排除的内容，再比正文和开头的说明。
struct SavedDocument {
  let heading: String
  let kind: ContentKind
  let meetingID: UUID?
  let includingExcluded: Bool
  /// 给人看的说明，按顺序写。
  var facts: [(name: String, value: String)]
  /// 只用来说明再取时变的是哪一样。
  var versions: [(name: String, fingerprint: String)]
  /// 上面几个都没变而正文变了，变的就是它。
  let otherwiseChanged: String
  let body: String
  let fileName: String

  enum Outcome {
    case unchanged(URL)
    /// `changes` 是和目录里原来那份比变了什么；nil 就是第一次存。
    case saved(URL, changes: (from: URL, what: String, inBody: Bool)?)
  }

  private static let separator = "\n---\n\n"
  private static let excludedField = "含排除的内容"
  /// 变了也不用另存的几行。标题里也有会名。
  private static let looseLines = ["# ", "- 会名：", "- 日期：", "- 时长："]

  /// 开头三行，认文件只靠它们。
  private var identity: [String] {
    [
      "- 会议编号：\(meetingID?.uuidString ?? "无")", "- 内容：\(kind.rawValue)",
      "- \(Self.excludedField)：\(includingExcluded ? "是" : "否")",
    ]
  }

  private var versionLines: [String] { versions.map { "- \($0.name)：\($0.fingerprint.prefix(8))" } }

  private var head: String {
    (["# \(heading)", ""] + identity + facts.map { "- \($0.name)：\($0.value)" } + versionLines).joined(separator: "\n")
      + "\n"
  }

  private var text: String { head + Self.separator + body }

  private static func compared(_ head: String) -> [String] {
    head.components(separatedBy: "\n").filter { line in
      !line.isEmpty && !looseLines.contains(where: line.hasPrefix)
    }
  }

  /// 目录里已经有一样的就用那一份；不一样就另存一份，原来的不动。
  func save(in directory: URL, named name: String?) throws -> Outcome {
    let manager = FileManager.default
    try manager.createDirectory(at: directory, withIntermediateDirectories: true)
    let earlier = earlierCopies(in: directory)
    let compared = Self.compared(head)
    if let same = earlier.first(where: { $0.body == body && Self.compared($0.head) == compared }) {
      return .unchanged(same.url)
    }
    let url = try writeNew(in: directory, named: name ?? fileName)
    return .saved(url, changes: earlier.first.map { old in
      (old.url, whatChanged(since: old.head, inBody: old.body != body), old.body != body)
    })
  }

  /// 新的在前。只看这一个目录，不往下找。
  private func earlierCopies(in directory: URL) -> [(url: URL, head: String, body: String)] {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
    let start = Data((identity.joined(separator: "\n") + "\n").utf8)
    return names.compactMap { name -> (url: URL, head: String, body: String, modified: Date)? in
      let url = directory.appendingPathComponent(name)
      var info = stat()
      // 只看普通文件：管道会卡住，链接会跟到别处去读。
      guard !name.hasPrefix("."), ["md", "txt"].contains(url.pathExtension.lowercased()),
        lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
        let handle = try? FileHandle(forReadingFrom: url),
        // 编号那几行紧跟在标题后面，先看开头，免得把目录里别的文件整份读进来。
        let opening = try? handle.read(upToCount: 4_096), opening.range(of: start) != nil,
        let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8),
        let line = text.range(of: Self.separator)
      else { return nil }
      let head = String(text[..<line.lowerBound])
      guard head.contains(identity.joined(separator: "\n")) else { return nil }
      let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
      return (url, head, String(text[line.upperBound...]), modified ?? .distantPast)
    }
    .sorted { $0.modified > $1.modified }
    .map { ($0.url, $0.head, $0.body) }
  }

  private func whatChanged(since head: String, inBody: Bool) -> String {
    let lines = Set(head.components(separatedBy: "\n"))
    let changed = zip(versions, versionLines).filter { !lines.contains($1) }.map(\.0.name)
      .map { $0.replacingOccurrences(of: "版本", with: "") }
    guard changed.isEmpty else { return changed.joined(separator: "、") }
    return inBody ? otherwiseChanged : "说明"
  }

  /// 先写临时文件，再改成正式名字。改名时名字被占就换下一个，所以两个命令同时存也不会互相盖掉。
  private func writeNew(in directory: URL, named name: String) throws -> URL {
    let temporary = directory.appendingPathComponent(".justsaid-\(UUID().uuidString).tmp")
    defer { try? FileManager.default.removeItem(at: temporary) }
    try Data(text.utf8).write(to: temporary, options: .withoutOverwriting)
    let base = (name as NSString).deletingPathExtension
    let suffix = (name as NSString).pathExtension
    var number = 1
    while true {
      let candidate = directory.appendingPathComponent(number == 1 ? name : "\(base) \(number).\(suffix)")
      if renamex_np(temporary.path, candidate.path, UInt32(RENAME_EXCL)) == 0 { return candidate }
      guard errno == EEXIST else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
      number += 1
    }
  }

  /// 会名当文件名用：去掉路径里不能有的字，太长就截短（文件名最多 255 字节）。
  static func fileName(day: String?, title: String?, kind: ContentKind, includingExcluded: Bool) -> String {
    var title = title.map { title in
      String(DisplayFormat.oneLine(title).map { "/:\\\0".contains($0) ? "-" : $0 })
    }
    while let long = title, long.utf8.count > 150 { title = String(long.dropLast()) }
    let label = kind.fileLabel + (includingExcluded ? "（含排除的内容）" : "")
    return [day, title, label].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: " ") + ".md"
  }
}
