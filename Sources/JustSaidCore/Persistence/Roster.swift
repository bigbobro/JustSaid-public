import Foundation

/// 名册：「我」、认识的人，和名册自己给客户、项目加上的东西。只存在本机，不同步。
/// 进请求的只有打开「帮它写对这个名字」的名字和叫法，由 `OutboundNames` 算。
/// 字段和归属见 docs/features/product-skeleton/tickets/11-roster.md「数据归谁管」。
package struct Roster: Codable, Equatable, Sendable {
  /// 2 加了 `helpsSpelling`、`terms` 和 `removedTerms`。版本 1 照读，缺的取默认值；没有改动就不重写文件。
  static let currentVersion = 2

  /// 归某个人、客户或项目的一行词典。`词典.txt` 里那一行还留着，发送时由归它的那条顶替，见 `OutboundNames`。
  package struct ClaimedTerm: Codable, Equatable, Sendable {
    /// 那一行的原文。
    package let line: String
    /// 已经处理过的叫法。
    package var seen: [String]

    package init(line: String, seen: [String]) {
      self.line = line
      self.seen = seen
    }

    /// 那一行的主体名。归属按它逐字对。
    package var canonical: String? { DictionaryEntry.parse(line)?.canonical }
  }

  package struct Person: Codable, Equatable, Sendable, Identifiable {
    /// 就是声纹档案的编号。没有声音的人先占着，以后记住声音时用它。
    package let id: UUID
    package var name: String
    package var aliases: [String]
    /// 「我」没有。
    package var client: String?
    package let created: Date
    /// 上次在昵称框、负责人里选他的时候，只用来排先后。
    package var lastPicked: Date?
    package var previousIDs: [UUID] = []
    package var dismissedIDs: [UUID] = []
    package var identities: Set<UUID> { Set(previousIDs).union([id]) }
    /// 「帮它写对这个名字」。开着才把名字和叫法发出去。
    package var helpsSpelling: Bool
    package var terms: [ClaimedTerm]

    package init(
      id: UUID = UUID(), name: String, aliases: [String] = [], client: String? = nil, created: Date = Date(),
      helpsSpelling: Bool = false, terms: [ClaimedTerm] = []
    ) {
      self.id = id
      self.name = name
      self.aliases = aliases
      self.client = client
      self.created = created
      self.helpsSpelling = helpsSpelling
      self.terms = terms
    }

    package init(from decoder: any Decoder) throws {
      let values = try decoder.container(keyedBy: CodingKeys.self)
      id = try values.decode(UUID.self, forKey: .id)
      name = try values.decode(String.self, forKey: .name)
      aliases = try values.decode([String].self, forKey: .aliases)
      client = try values.decodeIfPresent(String.self, forKey: .client)
      created = try values.decode(Date.self, forKey: .created)
      previousIDs = try values.decodeIfPresent([UUID].self, forKey: .previousIDs) ?? []
      dismissedIDs = try values.decodeIfPresent([UUID].self, forKey: .dismissedIDs) ?? []
      lastPicked = try values.decodeIfPresent(Date.self, forKey: .lastPicked)
      helpsSpelling = try values.decodeIfPresent(Bool.self, forKey: .helpsSpelling) ?? false
      terms = try values.decodeIfPresent([ClaimedTerm].self, forKey: .terms) ?? []
    }

    package var allNames: [String] { (name.isEmpty ? [] : [name]) + aliases }
  }

  /// 会议和待办上写着的客户不在这里，只有加了叫法或手动新建的才有。项目相同。
  package struct Client: Codable, Equatable, Sendable {
    package var name: String
    package var aliases: [String]
    package var helpsSpelling: Bool
    package var terms: [ClaimedTerm]

    package init(name: String, aliases: [String] = [], helpsSpelling: Bool = false, terms: [ClaimedTerm] = []) {
      self.name = name
      self.aliases = aliases
      self.helpsSpelling = helpsSpelling
      self.terms = terms
    }

    package init(from decoder: any Decoder) throws {
      let values = try decoder.container(keyedBy: CodingKeys.self)
      name = try values.decode(String.self, forKey: .name)
      aliases = try values.decode([String].self, forKey: .aliases)
      helpsSpelling = try values.decodeIfPresent(Bool.self, forKey: .helpsSpelling) ?? false
      terms = try values.decodeIfPresent([ClaimedTerm].self, forKey: .terms) ?? []
    }
  }

  package struct Project: Codable, Equatable, Sendable {
    package var name: String
    package var client: String?
    package var aliases: [String]
    package var helpsSpelling: Bool
    package var terms: [ClaimedTerm]

    package init(
      name: String, client: String? = nil, aliases: [String] = [], helpsSpelling: Bool = false,
      terms: [ClaimedTerm] = []
    ) {
      self.name = name
      self.client = client
      self.aliases = aliases
      self.helpsSpelling = helpsSpelling
      self.terms = terms
    }

    package init(from decoder: any Decoder) throws {
      let values = try decoder.container(keyedBy: CodingKeys.self)
      name = try values.decode(String.self, forKey: .name)
      client = try values.decodeIfPresent(String.self, forKey: .client)
      aliases = try values.decode([String].self, forKey: .aliases)
      helpsSpelling = try values.decodeIfPresent(Bool.self, forKey: .helpsSpelling) ?? false
      terms = try values.decodeIfPresent([ClaimedTerm].self, forKey: .terms) ?? []
    }
  }

  /// 读到旧版本的文件，内存里就是当前版本。
  private(set) var version = currentVersion
  /// 只有一个，名字可以空着。
  package var me = Person(name: "")
  package var people: [Person] = []
  var pendingMerge: PendingMerge?
  package func awaitingMerge(_ id: UUID) -> Bool { pendingMerge?.affected.contains(id) == true }

  struct PendingMerge: Codable, Equatable, Sendable {
    struct Row: Codable, Equatable, Sendable {
      let index: Int
      let person: Person
    }
    let id: UUID
    let affected: Set<UUID>
    let replacements: [Row]
  }
  package var clients: [Client] = []
  package var projects: [Project] = []
  /// 从词典来、已经从名册删掉的主体名。另一台电脑把那一行同步回来时，靠它先挡住不发。
  package var removedTerms: [String] = []
  /// 点过「不是同一个」的客户、项目。
  package internal(set) var distinctTags: [DistinctTags] = []

  package init() {}

  package init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    me = try values.decode(Person.self, forKey: .me)
    people = try values.decode([Person].self, forKey: .people)
    pendingMerge = try values.decodeIfPresent(PendingMerge.self, forKey: .pendingMerge)
    clients = try values.decode([Client].self, forKey: .clients)
    projects = try values.decode([Project].self, forKey: .projects)
    removedTerms = try values.decodeIfPresent([String].self, forKey: .removedTerms) ?? []
    distinctTags = try values.decodeIfPresent([DistinctTags].self, forKey: .distinctTags) ?? []
  }

  /// 「我」也算。
  package func person(_ id: UUID) -> Person? {
    me.id == id ? me : people.first { $0.id == id || $0.previousIDs.contains(id) }
  }

  fileprivate var isValid: Bool {
    let ids = people.flatMap { [$0.id] + $0.previousIDs } + [me.id]
    return version == Self.currentVersion
      && me.previousIDs.isEmpty && Set(ids).count == ids.count
      && people.allSatisfy { !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
      && claimsAreClear
  }

  /// 一个主体名只能归一条，不然说不清听谁的开关。
  private var claimsAreClear: Bool {
    let owners = ([me] + people).map(\.terms) + clients.map(\.terms) + projects.map(\.terms)
    let names = owners.map { Set($0.map(\.canonical)) }
    return names.allSatisfy { !$0.contains(nil) }
      && names.reduce(into: Set()) { $0.formUnion($1) }.count == names.reduce(0) { $0 + $1.count }
  }
}

/// 名单文件的唯一写入者。读写都是同步的，别在主线程上改。
package final class RosterStore: Sendable {
  package enum Failure: Error, Equatable {
    /// 坏了。文件留着，不覆盖。
    case unreadable
    /// 文件在，但读不到，例如没权限。处理完可以再读。
    case inaccessible(CocoaError.Code)
    /// 更新的版本写的，不动它。
    case newerVersion
    case invalid
    /// 写好的临时文件读回来少了东西，没有换上去。
    case incomplete
  }

  package static let didChange = Notification.Name("JustSaid.rosterDidChange")
  package static let shared = RosterStore(file: { MeetingPaths.rosterFile })

  private let file: @Sendable () -> URL

  /// 给「在 Finder 中显示」用。读写只走 `load`、`edit`。
  package var location: URL { file() }

  package convenience init(file: URL) { self.init(file: { file }) }
  private init(file: @escaping @Sendable () -> URL) { self.file = file }

  package struct RecoveryRequired: LocalizedError {
    package init() {}
    package var errorDescription: String? { "上次合成两个人没存完，现在还不能做这一步。" }
  }

  // 只有名单本身不可读时才需要这条旁证。空文件没有名字、路径或声音。
  private func marker(_ url: URL) -> URL {
    let directory = url.deletingLastPathComponent()
    return directory.deletingLastPathComponent().appendingPathComponent(".\(directory.lastPathComponent).\(url.lastPathComponent).pending")
  }

  private func checkedRead(_ url: URL) throws -> Roster? {
    let list: Roster?
    do { list = try read(url) }
    catch {
      if FileManager.default.fileExists(atPath: marker(url).path) { throw RecoveryRequired() }
      throw error
    }
    if list == nil, FileManager.default.fileExists(atPath: marker(url).path) { throw RecoveryRequired() }
    return list
  }

  /// 还没有文件时是空名单，里面「我」的编号每次都不同；要用它的编号，先 edit 一次存下来。
  package func load() throws -> Roster { try recoveredRoster() ?? Roster() }

  /// 名册页在恢复失败时仍可列出原来的人，不能用这份名单署名或取词。
  package func stagedList() throws -> Roster {
    guard let list = try checkedRead(file()), list.pendingMerge != nil else { throw RecoveryRequired() }
    return list
  }

  /// 在 edit 的写锁内、最终名单替换前调用。
  func stage(_ pending: Roster.PendingMerge, in original: Roster) throws {
    let url = file()
    var prepared = original
    prepared.pendingMerge = pending
    let expected = prepared
    try Data().write(to: marker(url), options: .atomic)
    do {
      _ = try LocalStateFile.save(expected, url) { _ = try Self.verify($0, expected) }
    } catch {
      _ = unlink(marker(url).path)
      throw error
    }
  }

  func recoveredRoster(voices: URL? = nil) throws -> Roster? {
    let url = file()
    let current = try checkedRead(url)
    guard current?.pendingMerge != nil || FileManager.default.fileExists(atPath: marker(url).path) else { return current }
    do {
      let result = try LocalStateFile.withWriteLock(url.deletingLastPathComponent()) {
        try finish(checkedRead(url), at: url, voices: voices)
      }
      if current?.pendingMerge != nil { NotificationCenter.default.post(name: Self.didChange, object: nil) }
      return result
    } catch { throw RecoveryRequired() }
  }

  /// 名单锁内重读档案，不能拿等锁前的事务号判定提交方向。同步取词与命令行也走同一条路径。
  private func finish(_ stored: Roster?, at url: URL, voices: URL? = nil) throws -> Roster? {
    guard var list = stored, let pending = list.pendingMerge else {
      if stored != nil { _ = unlink(marker(url).path) }
      return stored
    }
    let profiles = voices ?? url.deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Voiceprints/profiles.json")
    if try VoiceprintStore.readArchive(profiles).mergeCommit == pending.id {
      list.people.removeAll { pending.affected.contains($0.id) }
      for row in pending.replacements {
        guard (0...list.people.count).contains(row.index) else { throw Failure.invalid }
        list.people.insert(row.person, at: row.index)
      }
    }
    list.pendingMerge = nil
    guard list.isValid else { throw Failure.invalid }
    _ = try LocalStateFile.save(list, url) { _ = try Self.verify($0, list) }
    _ = unlink(marker(url).path)
    return list
  }

  /// 没有变化就不写，文件一个字节不动。读不出或版本更高时抛错，也不写。
  @discardableResult
  package func edit(_ change: (inout Roster) throws -> Void) throws -> Roster {
    try edit(change, check: { _ in })
  }

  /// 记下刚选过他。只动先后，不发通知：名字没变，界面不用整个重读。
  package func notePick(_ id: UUID, at date: Date = Date()) throws {
    try edit({ next in
      if let index = next.people.firstIndex(where: { $0.id == id }) { next.people[index].lastPicked = date }
    }, check: { _ in }, notifies: false)
  }

  /// `check` 拿到的是临时文件读回来的样子，抛错就不换文件。
  @discardableResult
  func edit(
    _ change: (inout Roster) throws -> Void, check: (Roster) throws -> Void, notifies: Bool = true
  ) throws -> Roster {
    let url = file()
    // 目录本身不可读时，取得写锁就会失败，先区分是否正在收尾。
    if FileManager.default.fileExists(atPath: marker(url).path) { _ = try checkedRead(url) }
    let (next, changed) = try LocalStateFile.withWriteLock(url.deletingLastPathComponent()) { () -> (Roster, Bool) in
      var stored = try checkedRead(url)
      if stored?.pendingMerge != nil {
        do { stored = try finish(stored, at: url) }
        catch { /* 下方只允许与暂存无关的编辑。 */ }
      }
      var next = stored ?? Roster()
      try change(&next)
      if let original = stored, let pending = original.pendingMerge {
        // 原人员顺序决定恢复时的插入位置。改其他人或追加新人不影响暂存。
        guard next.pendingMerge == pending, next.people.map(\.id).starts(with: original.people.map(\.id)),
          next.people.filter({ pending.affected.contains($0.id) }) == original.people.filter({ pending.affected.contains($0.id) })
        else { throw RecoveryRequired() }
      }
      guard next != stored else { return (next, false) }
      guard next.isValid else { throw Failure.invalid }
      _ = try LocalStateFile.save(next, url) { [next] temp in
        let written = try Self.verify(temp, next)
        try check(written)
      }
      if next.pendingMerge == nil { _ = unlink(marker(url).path) }
      return (next, true)
    }
    if changed, notifies { NotificationCenter.default.post(name: Self.didChange, object: nil) }
    return next
  }

  private static func verify(_ temp: URL, _ expected: Roster) throws -> Roster {
    try flush(temp)
    let written = try JSONDecoder().decode(Roster.self, from: Data(contentsOf: temp))
    guard written == expected else { throw Failure.incomplete }
    return written
  }

  /// 换文件前先落到盘上，断电时不会换上一份空的。有的磁盘不支持彻底落盘，退回普通的。
  private static func flush(_ url: URL) throws {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    guard fcntl(handle.fileDescriptor, F_FULLFSYNC) == 0 || fsync(handle.fileDescriptor) == 0
    else { throw POSIXError(.EIO) }
  }

  private func read(_ url: URL) throws -> Roster? {
    struct Version: Decodable { let version: Int }
    do {
      guard try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true
      else { throw Failure.unreadable }
      let bytes = try Data(contentsOf: url)
      guard try JSONDecoder().decode(Version.self, from: bytes).version <= Roster.currentVersion
      else { throw Failure.newerVersion }
      let roster = try JSONDecoder().decode(Roster.self, from: bytes)
      guard roster.isValid else { throw Failure.unreadable }
      return roster
    } catch CocoaError.fileReadNoSuchFile {
      return nil
    } catch let failure as Failure {
      throw failure
    } catch let error as CocoaError where error.isFileError {
      throw Failure.inaccessible(error.code)
    } catch {
      throw Failure.unreadable
    }
  }
}
