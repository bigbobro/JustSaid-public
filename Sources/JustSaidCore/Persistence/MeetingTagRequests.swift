import Darwin
import Foundation

/// 一场会的客户和项目。空的格是 nil，写进文件时不出现这个键。
package struct MeetingTags: Codable, Equatable, Sendable {
  package var client: String?
  package var project: String?

  package init(client: String?, project: String?) {
    self.client = client
    self.project = project
  }

  /// 去掉首尾空白，空的归 nil。比较都用它。
  package var cleaned: MeetingTags {
    MeetingTags(client: MeetingTag.clean(client), project: MeetingTag.clean(project))
  }
}

/// 请 App 补一场会的客户、项目。`from` 是递请求时的样子，`to` 是要写成的样子，两格都写全。
package struct MeetingTagRequest: Codable, Equatable, Sendable {
  package let meetingID: UUID
  package let from: MeetingTags
  package let to: MeetingTags

  package init(meetingID: UUID, from: MeetingTags, to: MeetingTags) {
    self.meetingID = meetingID
    self.from = from
    self.to = to
  }
}

/// App 处理完一份请求的结果，只给正在等的命令看。
package struct MeetingTagReceipt: Codable, Equatable, Sendable {
  package enum Outcome: String, Codable, Sendable {
    case written, alreadySame
    /// 下面都没写。现在的值不是递请求时的样子，或者请求想改掉已有的值。
    case refused
    /// 会议不在了。
    case missing
    /// 同一个编号有两个文件夹。
    case duplicated
    /// 文件夹里混了另一场会。
    case mixed
    /// 会议信息读不出。写不进去的不算，请求留着。
    case failed
  }

  package let meetingID: UUID
  package let outcome: Outcome
  /// 处理完以后会议上的值。没读到会议时没有。
  package let current: MeetingTags?

  package init(meetingID: UUID, outcome: Outcome, current: MeetingTags?) {
    self.meetingID = meetingID
    self.outcome = outcome
    self.current = current
  }
}

package enum MeetingTagMailboxError: LocalizedError {
  case notAFolder, busy

  package var errorDescription: String? {
    switch self {
    case .notAFolder: "这个位置是链接或文件，不是真的文件夹"
    case .busy: "别的命令一直占着它"
    }
  }
}

/// 命令和 App 之间的两个本机文件夹。请求由命令放、App 删；回执只有 App 写和清，和请求同名。
package struct MeetingTagMailbox: Sendable {
  package let requests: URL
  package let receipts: URL
  private static let suffix = ".json"
  /// 等别的命令放好请求，最多等这么久。
  private static let lockPatience: TimeInterval = 2

  package static func defaultDirectory() -> URL {
    URL.applicationSupportDirectory.appendingPathComponent("JustSaid", isDirectory: true)
  }

  package init(directory: URL) {
    requests = directory.appendingPathComponent("TagRequests", isDirectory: true)
    receipts = directory.appendingPathComponent("TagReceipts", isDirectory: true)
  }

  package enum Submission: Sendable {
    /// 放好了，按 `name` 等回执。`isFirst`：前面没有别的请求在等。
    case submitted(name: String, isFirst: Bool)
    /// 这场会已有一份在等，没有再放。
    case alreadyWaiting(MeetingTagRequest)
  }

  /// 给命令用：这场会没有请求在等才放。查和放在命令之间排队做，不然两个命令会各放一份。
  /// App 收请求、删请求不用这把锁：它先存回执再删，这里看到的要么还在等，要么已经处理完。
  package func submitUnlessWaiting(_ request: MeetingTagRequest) throws -> Submission {
    let folder = try open(requests)
    // 关掉就放锁。
    defer { close(folder) }
    let deadline = Date().addingTimeInterval(Self.lockPatience)
    while flock(folder, LOCK_EX | LOCK_NB) != 0 {
      guard errno == EWOULDBLOCK || errno == EINTR else { throw Self.systemError() }
      guard Date() < deadline else { throw MeetingTagMailboxError.busy }
      usleep(20_000)
    }
    let waiting = pending()
    if let earlier = waiting.last(where: { $0.request.meetingID == request.meetingID }) {
      return .alreadyWaiting(earlier.request)
    }
    return .submitted(name: try submit(request), isFirst: waiting.isEmpty)
  }

  /// 放一份请求，返回它的名字，按它等回执。
  @discardableResult
  package func submit(_ request: MeetingTagRequest, at date: Date = Date()) throws -> String {
    // 时间打头，按名字排就是先后。
    let name = String(
      format: "%016lld-%08x", Int64(date.timeIntervalSince1970 * 1_000_000), UInt32.random(in: .min ... .max))
    try save(request, named: name, in: requests)
    return name
  }

  /// 还没处理的请求，先递的在前。读不懂的跳过，留在原处。
  package func pending() -> [(name: String, request: MeetingTagRequest)] {
    names(in: requests).compactMap { name in
      guard !hasReceipt(for: name), let request: MeetingTagRequest = read(name, in: requests) else { return nil }
      return (name, request)
    }
  }

  package func receipt(for name: String) -> MeetingTagReceipt? { read(name, in: receipts) }

  package func saveReceipt(_ receipt: MeetingTagReceipt, for name: String) throws {
    try save(receipt, named: name, in: receipts)
  }

  package func removeRequest(_ name: String) throws {
    try FileManager.default.removeItem(at: file(name, in: requests))
  }

  /// App 启动后先做一次。已有回执的请求先收掉，再清隔天的回执：反过来，请求会被当成新的再写一遍。
  package func tidy(now: Date = Date()) throws {
    for name in names(in: requests) where hasReceipt(for: name) { try removeRequest(name) }
    for name in names(in: receipts) {
      let url = file(name, in: receipts)
      let saved = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
      if let saved, now.timeIntervalSince(saved) > 86_400 { try FileManager.default.removeItem(at: url) }
    }
  }

  package func prepareRequests() throws { try prepare(requests) }

  private func hasReceipt(for name: String) -> Bool {
    FileManager.default.fileExists(atPath: file(name, in: receipts).path)
  }

  private func file(_ name: String, in folder: URL) -> URL { folder.appendingPathComponent(name + Self.suffix) }

  private func names(in folder: URL) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
      .filter { $0.hasSuffix(Self.suffix) && !$0.hasPrefix(".") }
      .map { String($0.dropLast(Self.suffix.count)) }.sorted()
  }

  private func read<Value: Decodable>(_ name: String, in folder: URL) -> Value? {
    (try? Data(contentsOf: file(name, in: folder))).flatMap { try? JSONDecoder().decode(Value.self, from: $0) }
  }

  private func prepare(_ folder: URL) throws { close(try open(folder)) }

  /// 没有就建好，权限只给本人，打开着返回，用完要关。文件夹本身是链接时不跟过去，链接那头什么都不改。
  private func open(_ folder: URL) throws -> Int32 {
    try FileManager.default.createDirectory(
      at: folder.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    guard mkdir(folder.path, 0o700) == 0 || errno == EEXIST else { throw Self.systemError() }
    let descriptor = Darwin.open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard descriptor >= 0 else {
      throw errno == ELOOP || errno == ENOTDIR ? MeetingTagMailboxError.notAFolder : Self.systemError()
    }
    guard fchmod(descriptor, 0o700) == 0 else {
      let error = Self.systemError()
      close(descriptor)
      throw error
    }
    return descriptor
  }

  private static func systemError() -> any Error { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

  /// 先写别的后缀再改名，另一头不会读到半份。
  private func save(_ value: some Encodable, named name: String, in folder: URL) throws {
    try prepare(folder)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    let draft = folder.appendingPathComponent(name + ".tmp")
    guard
      FileManager.default.createFile(
        atPath: draft.path, contents: try encoder.encode(value), attributes: [.posixPermissions: 0o600])
    else { throw CocoaError(.fileWriteUnknown) }
    do { try FileManager.default.moveItem(at: draft, to: file(name, in: folder)) } catch {
      try? FileManager.default.removeItem(at: draft)
      throw error
    }
  }
}

/// App 处理请求。`survey` 读盘找会，在后台调用；`settle` 写一场，调用方在同一步里换显示。
package struct MeetingTagRequestHandler: Sendable {
  package struct Task: Sendable {
    enum Place: Sendable { case folder(URL), refused(MeetingTagReceipt.Outcome) }

    package let name: String
    package let request: MeetingTagRequest
    let place: Place
  }

  package enum Settlement: Sendable {
    /// 写成了，`tags` 是盘上现在的值。
    case written(directory: URL, meetingID: UUID, tags: MeetingTags)
    /// 没有要换的显示。
    case unchanged
    /// 会议信息读不出，回执也记了。
    case failed(any Error)
    /// 会议信息读得出，写不进去：盘满、没有写入权限。请求留着，也没有回执。
    case unsaved(any Error)
    /// 盘没接上，请求留着。
    case deferred
  }

  private let store: MeetingStore
  package let mailbox: MeetingTagMailbox
  /// 刚才写不进去的会。它的请求都先放着：后递的接着先递的写，跳过前一份就对不上了。
  private var unsaved: Set<UUID> = []

  package init(store: MeetingStore, mailbox: MeetingTagMailbox) {
    self.store = store
    self.mailbox = mailbox
  }

  /// 写不进去的再试一次。收请求本身也会惊动目录监视，所以不跟着每次动静重试。
  package mutating func retryUnsaved() { unsaved = [] }

  /// 每份请求对应哪个文件夹。盘没接上时一份也不给。
  package func survey() -> [Task] {
    let pending = mailbox.pending().filter { !unsaved.contains($0.request.meetingID) }
    guard !pending.isEmpty, store.canListMeetings else { return [] }
    let folders = Dictionary(grouping: store.meetingListing().records, by: \.metadata.id)
    // 列到一半盘断了，会少列。
    guard store.canListMeetings else { return [] }
    return pending.map { name, request in
      let found = folders[request.meetingID] ?? []
      let place: Task.Place =
        switch found.count {
        case 0: .refused(.missing)
        case 1: store.fileOfAnotherMeeting(at: found[0].paths) == nil ? .folder(found[0].paths.directory) : .refused(.mixed)
        default: .refused(.duplicated)
        }
      return Task(name: name, request: request, place: place)
    }
  }

  /// 先写会议，再存回执，最后删请求。停在哪一步，下次再来结果一样。
  package mutating func settle(_ task: Task) throws -> Settlement {
    let request = task.request
    guard !unsaved.contains(request.meetingID) else { return .unchanged }
    var settlement = Settlement.unchanged
    var outcome: MeetingTagReceipt.Outcome
    var current: MeetingTags?
    switch task.place {
    case .refused(let reason): outcome = reason
    case .folder(let directory):
      do {
        switch try store.fillTags(
          from: request.from, to: request.to, meetingID: request.meetingID, at: MeetingPaths(directory: directory))
        {
        case .written(let tags):
          (outcome, current) = (.written, tags)
          settlement = .written(directory: directory, meetingID: request.meetingID, tags: tags)
        case .alreadySame(let tags): (outcome, current) = (.alreadySame, tags)
        case .refused(let tags): (outcome, current) = (.refused, tags)
        case .missing: outcome = .missing
        }
      } catch let error as MeetingTagsUnsaved {
        guard store.canListMeetings else { return .deferred }
        unsaved.insert(request.meetingID)
        return .unsaved(error.underlying)
      } catch {
        outcome = .failed
        settlement = .failed(error)
      }
      // 盘断了，文件也是「不在」。
      if outcome == .missing || outcome == .failed, !store.canListMeetings { return .deferred }
    }
    // 会议已经写进去了：回执没存成也要把显示换掉，请求留着，下次核对出「本来就是」。
    do {
      try mailbox.saveReceipt(.init(meetingID: request.meetingID, outcome: outcome, current: current), for: task.name)
      try mailbox.removeRequest(task.name)
    } catch {
      guard case .written = settlement else { throw error }
    }
    return settlement
  }
}

package enum MeetingTagsResult: Equatable, Sendable {
  /// 前三种带着盘上现在的值。
  case written(MeetingTags)
  case alreadySame(MeetingTags)
  case refused(MeetingTags)
  /// 会不在了，或者这个目录换成了另一场会。
  case missing
}

/// 会议信息读得出，写不进去。
struct MeetingTagsUnsaved: Error { let underlying: any Error }

extension MeetingStore {
  /// 在现有的锁里读、比、写一次：编号对、两格都还是原值，而且只填空着的，才写。其余情形不碰文件。
  /// 和 `replaceTag` 一样只动这两个键，不走 `mutateMetadata`：它会丢掉本版本不认识的字段。
  package func fillTags(
    from: MeetingTags, to: MeetingTags, meetingID: UUID, at paths: MeetingPaths
  ) throws -> MeetingTagsResult {
    let (from, to) = (from.cleaned, to.cleaned)
    return try synchronized {
      guard FileManager.default.fileExists(atPath: paths.metadata.path) else { return .missing }
      let data = try Data(contentsOf: paths.metadata)
      let metadata = try Self.decodeMetadata(data)
      guard metadata.id == meetingID else { return .missing }
      let stored = MeetingTags(client: metadata.client, project: metadata.project)
      let current = stored.cleaned
      if current == to { return .alreadySame(stored) }
      let onlyFills = (from.client ?? to.client) == to.client && (from.project ?? to.project) == to.project
      guard current == from, onlyFills else { return .refused(stored) }

      var expected = metadata
      var after: Data? = data
      if let project = to.project, from.project == nil {
        expected.project = project
        after = after.flatMap { TopLevelJSONString.setting("project", to: project, in: $0) }
      }
      if let client = to.client, from.client == nil {
        expected.client = client
        after = after.flatMap { TopLevelJSONString.setting("client", to: client, in: $0) }
      }
      guard let after, try Self.decodeMetadata(after) == expected else { throw CocoaError(.fileWriteUnknown) }
      do { try after.write(to: paths.metadata, options: .atomic) } catch { throw MeetingTagsUnsaved(underlying: error) }
      return .written(MeetingTags(client: expected.client, project: expected.project))
    }
  }
}
