import Foundation

extension MeetingPaths {
  /// 每次替换转写前保存的本地原件；不参与会议包导出。
  public var transcriptHistory: URL {
    directory.appendingPathComponent("transcript-history", isDirectory: true)
  }
}

/// 只供转写发布边界使用。唯一目录不覆盖；receipt 最后写，半份档案不会影响建议读取。
struct TranscriptHistoryWriter {
  let paths: MeetingPaths
  let fileManager: FileManager

  private struct Receipt: Codable {
    let version: Int
    let archivedAt: Date
    let transcriptFingerprint: String?
  }

  /// 返回这次归档的目录名。`replaces` 为假时换之前什么都没有，只留 meeting.json 供恢复，不写 receipt：
  /// 没有换掉过转写，不能挡住以后纪要里的认名建议。
  @discardableResult
  func archive(transcript: Data?, metadata: Data, suggestions: Data?, replaces: Bool = true) throws -> String {
    try requireDirectory(paths.directory)
    if fileManager.fileExists(atPath: paths.transcriptHistory.path) {
      try requireDirectory(paths.transcriptHistory)
    } else {
      // attributesOfItem also detects dangling symlinks that fileExists misses.
      try requireMissingOrRegular(paths.transcriptHistory)
      try fileManager.createDirectory(
        at: paths.transcriptHistory, withIntermediateDirectories: false)
    }
    let revision = paths.transcriptHistory.appendingPathComponent(
      UUID().uuidString, isDirectory: true)
    try fileManager.createDirectory(at: revision, withIntermediateDirectories: false)
    try requireDirectory(revision)
    try metadata.write(
      to: revision.appendingPathComponent("meeting.json"), options: .withoutOverwriting)
    if let suggestions {
      try suggestions.write(
        to: revision.appendingPathComponent("speaker-suggestions.json"),
        options: .withoutOverwriting)
    }
    if let transcript {
      try transcript.write(
        to: revision.appendingPathComponent("transcript.md"), options: .withoutOverwriting)
    }
    guard replaces else { return revision.lastPathComponent }
    let receipt = Receipt(
      version: 1, archivedAt: Date(), transcriptFingerprint: transcript.map(MinutesFingerprint.hex))
    try StructuredArtifactCodec.encode(receipt).write(
      to: revision.appendingPathComponent("receipt.json"), options: .withoutOverwriting)
    return revision.lastPathComponent
  }

  /// 某次归档里 meeting.json 的原字节。
  func archivedMetadata(_ name: String) throws -> Data? {
    try readRegularIfPresent(
      paths.transcriptHistory.appendingPathComponent(name).appendingPathComponent("meeting.json"))
  }

  /// 完整归档且当前正文已不同，才阻止无版本凭据的旧 minutes 建议。
  /// 准备归档后失败/回滚仍是旧正文，不会仅因目录存在改变旧会议行为。
  static func hasReplacedTranscript(
    at paths: MeetingPaths, transcriptFingerprint current: String, requirePreviousTranscript: Bool = false
  ) -> Bool {
    return Self(paths: paths, fileManager: .default).revisions().contains {
      (!requirePreviousTranscript || $0.receipt.transcriptFingerprint != nil)
        && $0.receipt.transcriptFingerprint != current
    }
  }

  /// 最近一次换稿时，旧稿里排除了几个人。最近那份备份就是现在这份正文（换稿失败、已经退回）时不算。
  static func speakersExcludedBeforeReplacement(at paths: MeetingPaths, current: String) -> Int {
    struct Archived: Decodable { let excludedSpeakers: [String]? }
    let writer = Self(paths: paths, fileManager: .default)
    guard let latest = writer.revisions().max(by: { $0.receipt.archivedAt < $1.receipt.archivedAt }),
      latest.receipt.transcriptFingerprint != current,
      let data = try? writer.readRegularIfPresent(latest.directory.appendingPathComponent("meeting.json")),
      let archived = try? JSONDecoder().decode(Archived.self, from: data)
    else { return 0 }
    return archived.excludedSpeakers?.count ?? 0
  }

  /// 存完整的备份，没有先后顺序。
  private func revisions() -> [(directory: URL, receipt: Receipt)] {
    guard (try? requireDirectory(paths.transcriptHistory)) != nil,
      let entries = try? fileManager.contentsOfDirectory(
        at: paths.transcriptHistory, includingPropertiesForKeys: nil)
    else { return [] }
    return entries.compactMap { entry in
      guard UUID(uuidString: entry.lastPathComponent) != nil, (try? requireDirectory(entry)) != nil,
        let data = try? readRegularIfPresent(entry.appendingPathComponent("receipt.json")),
        let receipt = try? StructuredArtifactCodec.decode(Receipt.self, from: data), receipt.version == 1
      else { return nil }
      return (entry, receipt)
    }
  }

  func readRegularIfPresent(_ url: URL) throws -> Data? {
    try requireMissingOrRegular(url) ? Data(contentsOf: url) : nil
  }

  @discardableResult
  func requireMissingOrRegular(_ url: URL) throws -> Bool {
    let attributes: [FileAttributeKey: Any]
    do {
      attributes = try fileManager.attributesOfItem(atPath: url.path)
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
      return false
    }
    guard attributes[.type] as? FileAttributeType == .typeRegular else {
      throw MeetingStoreError.unsafeTranscriptPublicationPath
    }
    return true
  }

  func requireDirectory(_ url: URL) throws {
    let attributes = try fileManager.attributesOfItem(atPath: url.path)
    guard attributes[.type] as? FileAttributeType == .typeDirectory else {
      throw MeetingStoreError.unsafeTranscriptPublicationPath
    }
  }
}
