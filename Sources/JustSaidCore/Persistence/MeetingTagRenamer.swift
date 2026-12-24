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

  /// 写着这个名字：去掉首尾空白后逐字相等，分大小写。项目还要客户相同。
  public func matches(client: String?, project: String?) -> Bool {
    switch self {
    case .client(let name): Self.clean(client) == name
    case .project(let name, let owner): Self.clean(project) == name && Self.clean(client) == owner
    }
  }

  public static func clean(_ value: String?) -> String? {
    guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
    return value
  }

  fileprivate func value(client: String?, project: String?) -> String? {
    if case .client = self { client } else { project }
  }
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

  public func usage(of tag: MeetingTag) -> Usage {
    let matched = todos.filter { tag.matches(client: $0.client, project: $0.project) }
    return Usage(
      meetings: meetings.count { tag.matches(client: $0.client, project: $0.project) },
      todos: matched.count, trashedTodos: matched.count { $0.removedAt != nil })
  }

  /// 已经有人在用的名字：改成它就是合并。只在回收箱里出现的不算。
  public func isInUse(_ tag: MeetingTag) -> Bool {
    let usage = usage(of: tag)
    return usage.meetings > 0 || usage.todos > usage.trashedTodos
  }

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
    MeetingTagBatch(
      tag: tag, newName: name, mergesIntoExisting: isInUse(tag.renamed(to: name)),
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
  public let newName: String
  /// 改之前就有别的会议或待办写着新名字。
  public let mergesIntoExisting: Bool
  public private(set) var isUndoing = false
  public fileprivate(set) var pendingMeetings: [Meeting]
  public fileprivate(set) var pendingTodos: [Todo]
  public fileprivate(set) var changedMeetings: [Meeting] = []
  public fileprivate(set) var changedTodos: [Todo] = []
  /// 轮到它时已经不是要换掉的那个名字，别处刚改过，没有动。
  public fileprivate(set) var skippedMeetings = 0
  public fileprivate(set) var skippedTodos = 0
  /// 这一趟没改完的第一个原因。
  public var failure: (any Error)?

  init(
    tag: MeetingTag, newName: String, mergesIntoExisting: Bool, pendingMeetings: [Meeting], pendingTodos: [Todo]
  ) {
    self.tag = tag
    self.newName = newName
    self.mergesIntoExisting = mergesIntoExisting
    self.pendingMeetings = pendingMeetings
    self.pendingTodos = pendingTodos
  }

  public var isFinished: Bool { pendingMeetings.isEmpty && pendingTodos.isEmpty }
  public var canUndo: Bool { !isUndoing && !(changedMeetings.isEmpty && changedTodos.isEmpty) }
  public var storageUnavailable: Bool { failure as? MeetingTagRenameError == .storageUnavailable }

  /// 这一趟要换掉的名字，和换成的名字。
  public var from: MeetingTag { isUndoing ? tag.renamed(to: newName) : tag }
  public var to: MeetingTag { isUndoing ? tag : tag.renamed(to: newName) }

  public func value(for original: String) -> String { isUndoing ? original : newName }

  /// 只还原这一批动过的，各回各的原值。没改成的本来就是原样。
  public mutating func beginUndo() {
    guard canUndo else { return }
    isUndoing = true
    (pendingMeetings, changedMeetings) = (changedMeetings, [])
    (pendingTodos, changedTodos) = (changedTodos, [])
    (skippedMeetings, skippedTodos) = (0, 0)
    failure = nil
  }
}

/// 客户、项目的批量改名。会议一场场写，待办最后一次提交；断在哪里都能照剩下的清单再来。
/// 都会读写盘：`survey` 和 `writeMeetings` 在后台调用。
public struct MeetingTagRenamer: Sendable {
  private let store: MeetingStore
  private let todos: TodoStore

  public init(store: MeetingStore, todos: TodoStore) {
    self.store = store
    self.todos = todos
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
      todos: try todos.load().state.todos, unreadableMeetings: listing.unreadable)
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
          batch.from, with: batch.value(for: meeting.original), meetingID: meeting.id,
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
    let from = batch.from
    let present = current.state.todos.filter { pending[$0.id] != nil }
    let matched = Set(present.filter { from.matches(client: $0.client, project: $0.project) }.map(\.id))
    var saved = current
    if !matched.isEmpty {
      saved = try commit(expectedRevision: current.state.revision) { [batch] state in
        for index in state.todos.indices where matched.contains(state.todos[index].id) {
          guard let entry = pending[state.todos[index].id] else { continue }
          if case .client = from {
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
    _ tag: MeetingTag, with value: String, meetingID: UUID, at paths: MeetingPaths
  ) throws -> MeetingTagWrite {
    try synchronized {
      guard FileManager.default.fileExists(atPath: paths.metadata.path) else { return .missing }
      let data = try Data(contentsOf: paths.metadata)
      let before = try Self.decodeMetadata(data)
      guard before.id == meetingID else { return .missing }
      guard tag.matches(client: before.client, project: before.project) else { return .changedElsewhere }

      var expected = before
      let key: String
      if case .client = tag { (key, expected.client) = ("client", value) } else { (key, expected.project) = ("project", value) }
      guard let after = TopLevelJSONString.replacing(key, with: value, in: data),
        try Self.decodeMetadata(after) == expected
      else { throw CocoaError(.fileWriteUnknown) }

      try after.write(to: paths.metadata, options: .atomic)
      return .written
    }
  }

  private static func decodeMetadata(_ data: Data) throws -> MeetingMetadata {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try decoder.decode(MeetingMetadata.self, from: data)
  }
}

/// 换掉 JSON 顶层对象里一个字符串值，别的字节原样留着。只用在已经能解码的 JSON 上。
enum TopLevelJSONString {
  static func replacing(_ key: String, with value: String, in data: Data) -> Data? {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .withoutEscapingSlashes
    guard let encoded = try? encoder.encode(value), let range = valueRange(of: key, in: [UInt8](data)) else { return nil }
    var result = Data(data)
    result.replaceSubrange(result.startIndex + range.lowerBound..<result.startIndex + range.upperBound, with: encoded)
    return result
  }

  private static func valueRange(of key: String, in bytes: [UInt8]) -> Range<Int>? {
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
      while index < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[index]) { index += 1 }
    }
    while index < bytes.count {
      switch bytes[index] {
      case quote:
        guard let token = string() else { return nil }
        guard depth == 1, bytes[token].elementsEqual(wanted) else { continue }
        skipBlanks()
        // 后面不是冒号，它是值不是键。
        guard index < bytes.count, bytes[index] == UInt8(ascii: ":") else { continue }
        index += 1
        skipBlanks()
        // 同一个键写了两遍，说不清哪个算数。
        guard found == nil, index < bytes.count, bytes[index] == quote, let value = string() else { return nil }
        found = value
      case UInt8(ascii: "{"), UInt8(ascii: "["):
        depth += 1
        index += 1
      case UInt8(ascii: "}"), UInt8(ascii: "]"):
        depth -= 1
        index += 1
      default: index += 1
      }
    }
    return found
  }
}
