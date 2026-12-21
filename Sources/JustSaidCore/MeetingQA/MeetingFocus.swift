import Foundation

/// 只保留被引用的定稿片段。时间、正文均来自本地，不接受模型返回的时间或说话人。
package struct FocusQuote: Codable, Hashable, Sendable {
  package let time: TimeInterval
  package let text: String
}

package struct FocusEntry: Codable, Equatable, Identifiable, Sendable {
  package let id: UUID
  package let label: String
  package let text: String
  package let quotes: [FocusQuote]
  package var time: TimeInterval { quotes.last?.time ?? 0 }
}

package struct MeetingFocus: Codable, Equatable, Identifiable, Sendable {
  package let id: UUID
  package let intent: String
  package let startedAt: TimeInterval
  package var title: String
  package var pausedAt: TimeInterval?
  package var group = "关注要点"
  package var revisions: [FocusEntry] = []
  package var events: [FocusEntry] = []
  package var details: [FocusEntry] = []
  /// 按块组织的视角（live-native-blocks）。旧文件没有这个键，判断、记录和条件仍按原样读取。
  package var blocks: [SummaryBlock]?

  package init(intent: String, startedAt: TimeInterval) {
    id = UUID()
    self.intent = intent
    self.startedAt = startedAt
    title = intent
  }

  package func fields(at time: TimeInterval) -> [FocusEntry] {
    var names: [String] = []
    var latest: [String: FocusEntry] = [:]
    for item in details where item.time <= time {
      if latest[item.label] == nil { names.append(item.label) }
      latest[item.label] = item
    }
    return names.compactMap { latest[$0] }
  }

  package func visible(under policy: ExclusionPolicy) -> Self {
    var copy = self
    copy.exclude(policy)
    return copy
  }

  /// 闲聊范围可在添加视角后更改。旧判断连同整条依据一起隐藏，避免断章取义。
  package mutating func exclude(_ policy: ExclusionPolicy) {
    func excluded(_ entry: FocusEntry) -> Bool {
      entry.quotes.contains { policy.isExcluded(time: $0.time) }
    }
    revisions.removeAll(where: excluded)
    events.removeAll(where: excluded)
    details.removeAll(where: excluded)
    blocks?.removeAll { $0.cites(excludedBy: policy) }
  }

  /// 旧格式视角第一次按块整理时，当时的判断和条件变成初始块。记录留在文件里，不进块。
  package func seededBlocks(source: (FocusQuote) -> AudioSource) -> [SummaryBlock] {
    func block(_ entry: FocusEntry, text: String, group: String?, inferred: Bool) -> SummaryBlock {
      SummaryBlock(
        id: entry.id, group: group, content: .text(.plain(text)),
        source: .quoted(entry.quotes.map {
          SummaryQuotedLine(source: source($0), timestamp: $0.time, text: $0.text)
        }), inferred: inferred)
    }
    let judgment = revisions.last.map { [block($0, text: $0.label + "。" + $0.text, group: nil, inferred: true)] } ?? []
    return judgment + fields(at: .infinity).map {
      block($0, text: $0.label + "：" + $0.text, group: group, inferred: false)
    }
  }
}

/// 每场只有问答注册表持有的控制器写入。文件损坏或目录换场时拒绝覆盖。
package struct MeetingFocusArchive: Codable, Sendable {
  package let meetingID: UUID
  package var items: [MeetingFocus]

  package init(meetingID: UUID, items: [MeetingFocus]) {
    self.meetingID = meetingID
    self.items = items
  }

  private static func file(_ paths: MeetingPaths) -> URL {
    paths.directory.appendingPathComponent("focus.json")
  }

  package static func read(_ paths: MeetingPaths, meetingID: UUID) throws -> Self {
    let url = file(paths)
    guard FileManager.default.fileExists(atPath: url.path) else {
      return Self(meetingID: meetingID, items: [])
    }
    try MeetingIdentity.verify(directory: paths.directory, expected: meetingID)
    let archive = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    guard archive.meetingID == meetingID else { throw CocoaError(.fileReadCorruptFile) }
    return archive
  }

  package func save(_ paths: MeetingPaths) throws {
    let data = try JSONEncoder().encode(self)
    try MeetingIdentity.verify(directory: paths.directory, expected: meetingID)
    try data.write(to: Self.file(paths), options: .atomic)
  }
}
