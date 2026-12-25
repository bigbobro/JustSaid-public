import Foundation

/// 要改的那个名字。项目只在同一个客户下面改，`client == nil` 是没填客户的那一组。
public enum MeetingTag: Hashable, Sendable {
  case client(String)
  case project(String, client: String?)

  public var name: String {
    switch self {
    case .client(let name), .project(let name, _): name
    }
  }

  public func renamed(to name: String) -> MeetingTag {
    switch self {
    case .client: .client(name)
    case .project(_, let client): .project(name, client: client)
    }
  }

  /// 项目属于哪个客户。客户没有。
  public var owner: String? { if case .project(_, let client) = self { client } else { nil } }

  /// 写着这个名字：去掉首尾空白后逐字相等，分大小写。项目还要客户相同。
  public func matches(client: String?, project: String?) -> Bool { holds(name, client: client, project: project) }

  /// 同一格里现在写的是 `value`，nil 是没填。
  func holds(_ value: String?, client: String?, project: String?) -> Bool {
    switch self {
    case .client: Self.clean(client) == value
    case .project(_, let owner): Self.clean(project) == value && Self.clean(client) == owner
    }
  }

  public static func clean(_ value: String?) -> String? {
    guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
    return value
  }

  package func value(client: String?, project: String?) -> String? { isClient ? client : project }

  package var isClient: Bool { if case .client = self { true } else { false } }
}

public enum MeetingTagRenameError: LocalizedError, Equatable, Sendable {
  case storageUnavailable

  public var errorDescription: String? { "存放会议的磁盘没有连接，接上后再改。" }
}

/// 动手前读到的全部客户、项目。只读，不写任何文件。
public struct MeetingTagSurvey: Sendable {
  struct Meeting: Sendable {
    let id: UUID
    let directory: URL
    let client: String?
    let project: String?
  }

  public struct Usage: Equatable, Sendable {
    public var meetings = 0
    /// 含回收箱里的。
    public var todos = 0
    public var trashedTodos = 0
  }

  let meetings: [Meeting]
  let todos: [TodoItem]
  /// 有 `meeting.json` 却读不出来的会，改不到。
  public let unreadableMeetings: Int
  /// 名册里记着的。没给名册或读不出时是 nil，那一半就不动。
  let roster: Roster?
  package var hasRoster: Bool { roster != nil }
  /// 会议和待办上写着的每个名字，去掉首尾空白，含只在回收箱里的。
  package let usages: [MeetingTag: Usage]

  init(meetings: [Meeting], todos: [TodoItem], unreadableMeetings: Int, roster: Roster?) {
    self.meetings = meetings
    self.todos = todos
    self.unreadableMeetings = unreadableMeetings
    self.roster = roster
    var usages: [MeetingTag: Usage] = [:]
    func count(_ client: String?, _ project: String?, _ add: (inout Usage) -> Void) {
      let client = MeetingTag.clean(client)
      if let client { add(&usages[.client(client), default: Usage()]) }
      if let project = MeetingTag.clean(project) { add(&usages[.project(project, client: client), default: Usage()]) }
    }
    for meeting in meetings { count(meeting.client, meeting.project) { $0.meetings += 1 } }
    for todo in todos {
      count(todo.client, todo.project) {
        $0.todos += 1
        if todo.removedAt != nil { $0.trashedTodos += 1 }
      }
    }
    self.usages = usages
  }

  public func usage(of tag: MeetingTag) -> Usage { usages[tag] ?? Usage() }

  /// 会议和没进回收箱的待办上写着的，和左栏、候选名单同一个范围。
  package var listed: [MeetingTag: Usage] { usages.filter { $0.value.meetings > 0 || $0.value.todos > $0.value.trashedTodos } }

  /// 改名也会写回收箱里的待办，目标名只在那里出现时同样要确认合并。
  public func isInUse(_ tag: MeetingTag) -> Bool { usages[tag] != nil }

  /// 两个客户下面都有的项目，合并后会变成同一个。
  public func sharedProjects(_ first: String, _ second: String) -> [String] {
    func projects(_ client: String) -> Set<String> {
      let tag = MeetingTag.client(client)
      let used = meetings.filter { tag.matches(client: $0.client, project: $0.project) }.map(\.project)
        + todos.filter { $0.removedAt == nil && tag.matches(client: $0.client, project: $0.project) }.map(\.project)
      return Set(used.compactMap(MeetingTag.clean))
    }
    return projects(first).intersection(projects(second)).sorted()
  }

  public func batch(renaming tag: MeetingTag, to name: String) -> MeetingTagBatch {
    let target = tag.renamed(to: name)
    return batch(tag, to: name, mergesIntoExisting: isInUse(target) || roster?.lists(target) == true)
  }

  /// 从会议和待办上去掉，再从名册删掉。值写成 `null`，不删键。
  public func batch(removing tag: MeetingTag) -> MeetingTagBatch { batch(tag, to: nil, mergesIntoExisting: false) }

  private func batch(_ tag: MeetingTag, to name: String?, mergesIntoExisting: Bool) -> MeetingTagBatch {
    var next = roster
    next?.moveTag(tag, to: name, keepsAlias: mergesIntoExisting)
    var batch = MeetingTagBatch(
      tag: tag, newName: name, mergesIntoExisting: mergesIntoExisting, pendingRoster: next != roster,
      pendingMeetings: meetings.compactMap { meeting in
        guard tag.matches(client: meeting.client, project: meeting.project),
          let original = tag.value(client: meeting.client, project: meeting.project)
        else { return nil }
        return .init(id: meeting.id, directory: meeting.directory, original: original)
      },
      pendingTodos: todos.compactMap { todo in
        guard tag.matches(client: todo.client, project: todo.project),
          let original = tag.value(client: todo.client, project: todo.project)
        else { return nil }
        return .init(id: todo.id, original: original)
      })
    if mergesIntoExisting, let name, let roster {
      batch.additionalNames = roster.additionalNames(merging: tag, into: name)
    }
    return batch
  }
}

/// 一次改名动了哪些、还剩哪些。接着改、撤销都只认这份清单，不重新扫：
/// 合并以后，光看盘上分不清哪几场原来就叫新名字。只留在内存里。
public struct MeetingTagBatch: Sendable {
  public struct Meeting: Equatable, Sendable {
    public let id: UUID
    public let directory: URL
    /// 盘上原来那几个字，含首尾空白。
    public let original: String
  }

  public struct Todo: Equatable, Sendable {
    public let id: UUID
    public let original: String
  }

  public let tag: MeetingTag
  /// nil 是去掉。
  public let newName: String?
  /// 改之前就有别的会议、待办或名册记录叫新名字。
  public let mergesIntoExisting: Bool
  package fileprivate(set) var additionalNames: [String] = []
  package var sendMerged: Bool?
  public private(set) var isUndoing = false
  public fileprivate(set) var pendingMeetings: [Meeting]
  public fileprivate(set) var pendingTodos: [Todo]
  public fileprivate(set) var changedMeetings: [Meeting] = []
  public fileprivate(set) var changedTodos: [Todo] = []
  /// 轮到它时已经不是要换掉的那个名字，别处刚改过，没有动。
  public fileprivate(set) var skippedMeetings = 0
  public fileprivate(set) var skippedTodos = 0
  /// 名册那一半还没跟上。会议和待办全部写好才轮到它。
  public fileprivate(set) var pendingRoster: Bool
  /// 名册这一半改了什么，撤销时照它还原。
  fileprivate(set) var rosterChange: RosterTagChange?
  /// 这一趟没改完的第一个原因。
  public var failure: (any Error)?

  init(
    tag: MeetingTag, newName: String?, mergesIntoExisting: Bool, pendingRoster: Bool = false, pendingMeetings: [Meeting],
    pendingTodos: [Todo]
  ) {
    self.tag = tag
    self.newName = newName
    self.mergesIntoExisting = mergesIntoExisting
    self.pendingRoster = pendingRoster
    self.pendingMeetings = pendingMeetings
    self.pendingTodos = pendingTodos
  }

  public var isFinished: Bool { pendingMeetings.isEmpty && pendingTodos.isEmpty && !pendingRoster }
  public var canUndo: Bool {
    !isUndoing && !(changedMeetings.isEmpty && changedTodos.isEmpty && rosterChange == nil)
  }
  /// 名册这一趟真的变过。
  package var touchedRoster: Bool { rosterChange != nil }
  public var storageUnavailable: Bool { failure as? MeetingTagRenameError == .storageUnavailable }

  /// 这一趟要换掉的名字，和换成的名字；nil 是没填。
  public var from: String? { isUndoing ? newName : tag.name }
  public var to: String? { isUndoing ? tag.name : newName }

  public func value(for original: String) -> String? { isUndoing ? original : newName }

  /// 只还原这一批动过的，各回各的原值。没改成的本来就是原样。
  public mutating func beginUndo() {
    guard canUndo else { return }
    isUndoing = true
    (pendingMeetings, changedMeetings) = (changedMeetings, [])
    (pendingTodos, changedTodos) = (changedTodos, [])
    (skippedMeetings, skippedTodos) = (0, 0)
    pendingRoster = rosterChange != nil
    failure = nil
  }
}

/// 客户、项目的批量改名、合并和去掉。会议一场场写，待办一次提交，名册最后；断在哪里都能照剩下的清单再来。
/// 都会读写盘：`survey`、`writeMeetings` 和 `writeRoster` 在后台调用。
public struct MeetingTagRenamer: Sendable {
  private let store: MeetingStore
  private let todos: TodoStore
  private let roster: RosterStore?
  private let dictionary: DictionaryStore?

  /// 不给名册就只动会议和待办。
  package init(store: MeetingStore, todos: TodoStore, roster: RosterStore? = nil, dictionary: DictionaryStore? = nil) {
    self.store = store
    self.todos = todos
    self.dictionary = dictionary
    self.roster = roster
  }

  /// 先看盘再读待办：盘没接上时待办文件也不在，会读成一条都没有。
  public func survey() throws -> MeetingTagSurvey {
    guard store.canListMeetings else { throw MeetingTagRenameError.storageUnavailable }
    let listing = store.meetingListing()
    guard listing.complete || store.canListMeetings else { throw MeetingTagRenameError.storageUnavailable }
    return MeetingTagSurvey(
      meetings: listing.records.map {
        .init(
          id: $0.metadata.id, directory: $0.paths.directory, client: $0.metadata.client, project: $0.metadata.project)
      },
      todos: try todos.load().state.todos, unreadableMeetings: listing.unreadable, roster: try? roster?.load())
  }

  /// 一场没写成就记下原因接着写下一场；盘断了整个停下，剩下的都算没改。锁一场一放，不挡正在录的会。
  public func writeMeetings(_ batch: inout MeetingTagBatch) {
    batch.failure = nil
    guard store.canListMeetings else {
      batch.failure = MeetingTagRenameError.storageUnavailable
      return
    }
    let queue = batch.pendingMeetings
    batch.pendingMeetings = []
    for (index, meeting) in queue.enumerated() {
      do {
        switch try store.replaceTag(
          batch.tag, from: batch.from, with: batch.value(for: meeting.original), meetingID: meeting.id,
          at: MeetingPaths(directory: meeting.directory))
        {
        case .written: batch.changedMeetings.append(meeting)
        case .changedElsewhere: batch.skippedMeetings += 1
        // 盘断了，文件也是「不在」。
        case .missing: if !store.canListMeetings { throw MeetingTagRenameError.storageUnavailable }
        }
      } catch {
        batch.pendingMeetings.append(meeting)
        if !store.canListMeetings {
          batch.failure = MeetingTagRenameError.storageUnavailable
          batch.pendingMeetings += queue[(index + 1)...]
          return
        }
        if batch.failure == nil { batch.failure = error }
      }
    }
    // 待办文件和会议在同一块盘上，写它之前再看一次。
    if !store.canListMeetings { batch.failure = MeetingTagRenameError.storageUnavailable }
  }

  /// 名册跟着变。合并要等会议和待办全部写好才把旧名字记成叫法；撤销不等，先还原名册不会让名字对不上。
  package func writeRoster(_ batch: inout MeetingTagBatch) {
    guard batch.pendingRoster, let roster, !batch.storageUnavailable,
      batch.isUndoing || batch.pendingMeetings.isEmpty && batch.pendingTodos.isEmpty
    else { return }
    do {
      var change: RosterTagChange?
      let update = { [batch] (list: inout Roster) throws in
        if let done = batch.rosterChange { return list.revert(done) }
        let before = RosterTagChange.Part(list)
        if batch.mergesIntoExisting, let name = batch.newName {
          let additions = list.additionalNames(merging: batch.tag, into: name)
          guard additions == batch.additionalNames else { throw TermFailure.stale }
          if !additions.isEmpty && batch.sendMerged == nil { throw TermFailure.confirmation }
        }
        list.moveTag(batch.tag, to: batch.newName, keepsAlias: batch.mergesIntoExisting, sendMerged: batch.sendMerged)
        change = RosterTagChange(before: before, after: .init(list))
      }
      if let dictionary {
        try dictionary.transact(roster: roster) { list, lines, _ in
          let original = list
          try update(&list)
          list.reconcileTags(from: original, lines: &lines)
        }
      } else {
        try roster.edit { list in
          let claimed = list.claimed
          try update(&list)
          guard claimed == list.claimed else { throw TermFailure.stale }
        }
      }
      (batch.rosterChange, batch.pendingRoster) = (change, false)
    } catch {
      batch.failure = batch.failure ?? error
    }
  }
}

extension TodoStore {
  /// 重读、整批提交一次。只换客户或项目并记下改名时间，不动 `updatedAt`：候选按它排先后。来源快照只读，不跟着改。
  public func replaceTags(_ batch: inout MeetingTagBatch, now: Date = Date()) throws -> TodoSnapshot {
    let current = try load()
    guard !batch.pendingTodos.isEmpty else { return current }
    // 文件不见了会读成空表，不能当成「都删掉了」。
    guard current.state.revision >= minimumRevision else {
      throw TodoStoreError.unreadable(url: fileURL, reason: "无法读取待办文件")
    }
    let pending = Dictionary(batch.pendingTodos.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    let (tag, from) = (batch.tag, batch.from)
    let present = current.state.todos.filter { pending[$0.id] != nil }
    let matched = Set(present.filter { tag.holds(from, client: $0.client, project: $0.project) }.map(\.id))
    var saved = current
    if !matched.isEmpty {
      saved = try commit(expectedRevision: current.state.revision) { [batch] state in
        for index in state.todos.indices where matched.contains(state.todos[index].id) {
          guard let entry = pending[state.todos[index].id] else { continue }
          if case .client = tag {
            state.todos[index].client = batch.value(for: entry.original)
          } else {
            state.todos[index].project = batch.value(for: entry.original)
          }
          state.todos[index].tagsRenamedAt = now
        }
      }
    }
    batch.changedTodos += batch.pendingTodos.filter { matched.contains($0.id) }
    batch.skippedTodos += present.count - matched.count
    batch.pendingTodos = []
    return saved
  }
}

enum MeetingTagWrite: Equatable, Sendable {
  case written
  /// 现在写的已经不是要换掉的那个名字。
  case changedElsewhere
  /// 会不在了，或者这个目录换成了另一场会。
  case missing
}

extension MeetingStore {
  /// 在现有的锁里只换 `meeting.json` 的这一个值。不解码再整份编码：那样会丢掉本版本不认识的字段。
  /// 修改时间照普通写入更新：新旧名字节数相同时，Syncthing 只能靠它看出改过。
  func replaceTag(
    _ tag: MeetingTag, from: String?, with value: String?, meetingID: UUID, at paths: MeetingPaths
  ) throws -> MeetingTagWrite {
    try synchronized {
      guard FileManager.default.fileExists(atPath: paths.metadata.path) else { return .missing }
      let data = try Data(contentsOf: paths.metadata)
      let before = try Self.decodeMetadata(data)
      guard before.id == meetingID else { return .missing }
      guard tag.holds(from, client: before.client, project: before.project) else { return .changedElsewhere }

      var expected = before
      let key: String
      if case .client = tag { (key, expected.client) = ("client", value) } else { (key, expected.project) = ("project", value) }
      // 去掉以后别处整份重写过这个文件，空的键就不在了，撤销时要加回来。
      guard let after = from == nil
        ? TopLevelJSONString.setting(key, to: value, in: data) : TopLevelJSONString.replacing(key, with: value, in: data),
        try Self.decodeMetadata(after) == expected
      else { throw CocoaError(.fileWriteUnknown) }

      try after.write(to: paths.metadata, options: .atomic)
      return .written
    }
  }

  static func decodeMetadata(_ data: Data) throws -> MeetingMetadata {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try decoder.decode(MeetingMetadata.self, from: data)
  }
}

/// 换掉或加上 JSON 顶层对象里一个字符串值，nil 写成 `null`，别的字节原样留着。只用在已经能解码的 JSON 上。
enum TopLevelJSONString {
  private enum Slot { case value(Range<Int>), absent, unclear }

  static func replacing(_ key: String, with value: String?, in data: Data) -> Data? {
    guard case .value = slot(of: key, in: [UInt8](data)) else { return nil }
    return setting(key, to: value, in: data)
  }

  /// 没有这个键就加在最前面，空白照第一个键的样子。
  static func setting(_ key: String, to value: String?, in data: Data) -> Data? {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .withoutEscapingSlashes
    guard var encoded = try? encoder.encode(value) else { return nil }
    let bytes = [UInt8](data), range: Range<Int>
    switch slot(of: key, in: bytes) {
    case .value(let found): range = found
    case .unclear: return nil
    case .absent:
      guard let start = bytes.firstIndex(of: UInt8(ascii: "{")).map({ $0 + 1 }) else { return nil }
      let blanks = bytes[start...].prefix { isBlank($0) }
      encoded = Data(blanks) + Data("\"\(key)\"\(blanks.isEmpty ? ":" : " : ")".utf8) + encoded + Data(",".utf8)
      range = start..<start
    }
    var result = Data(data)
    result.replaceSubrange(result.startIndex + range.lowerBound..<result.startIndex + range.upperBound, with: encoded)
    return result
  }

  private static func isBlank(_ byte: UInt8) -> Bool { [0x20, 0x09, 0x0A, 0x0D].contains(byte) }

  private static func slot(of key: String, in bytes: [UInt8]) -> Slot {
    let quote = UInt8(ascii: "\""), wanted = Array("\"\(key)\"".utf8)
    var index = 0, depth = 0
    var found: Range<Int>?
    /// `index` 停在开引号上，走到闭引号后面。
    func string() -> Range<Int>? {
      let start = index
      index += 1
      while index < bytes.count, bytes[index] != quote { index += bytes[index] == UInt8(ascii: "\\") ? 2 : 1 }
      guard index < bytes.count else { return nil }
      index += 1
      return start..<index
    }
    func skipBlanks() {
      while index < bytes.count, isBlank(bytes[index]) { index += 1 }
    }
    while index < bytes.count {
      switch bytes[index] {
      case quote:
        guard let token = string() else { return .unclear }
        guard depth == 1, bytes[token].elementsEqual(wanted) else { continue }
        skipBlanks()
        // 后面不是冒号，它是值不是键。
        guard index < bytes.count, bytes[index] == UInt8(ascii: ":") else { continue }
        index += 1
        skipBlanks()
        // 同一个键写了两遍，说不清哪个算数。
        guard found == nil else { return .unclear }
        if bytes[index...].starts(with: "null".utf8) {
          found = index..<index + 4
          index += 4
        } else {
          guard index < bytes.count, bytes[index] == quote, let value = string() else { return .unclear }
          found = value
        }
      case UInt8(ascii: "{"), UInt8(ascii: "["):
        depth += 1
        index += 1
      case UInt8(ascii: "}"), UInt8(ascii: "]"):
        depth -= 1
        index += 1
      default: index += 1
      }
    }
    return found.map(Slot.value) ?? .absent
  }
}
