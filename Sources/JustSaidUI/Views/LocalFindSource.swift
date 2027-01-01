import Foundation
import JustSaidCore

enum LocalFindSection: CaseIterable, Hashable, Sendable {
  case meetings, quotes, todos
}

struct LocalFindMeeting: Equatable, Sendable {
  let directory: URL
  let id: UUID
  let title: String
  let startedAt: Date
  let duration: TimeInterval?
  let client: String?
}

struct LocalFindQuote: Equatable, Sendable {
  let hit: LibrarySearchHit
  let total: Int
  let fingerprint: String
}

struct LocalFindTodoMatch: Equatable, Sendable {
  let fields: Set<TodoSearchField>
  let sourceMeetingTitles: [String]
}

enum LocalFindHit: Identifiable, Equatable, Sendable {
  case meeting(LocalFindMeeting)
  case quote(LocalFindMeeting, LocalFindQuote)
  case todo(TodoItem, LocalFindTodoMatch)

  enum ID: Hashable, Sendable {
    case meeting(URL, UUID)
    case quote(URL, UUID, String, Int)
    case todo(UUID)
  }

  var id: ID {
    switch self {
    case .meeting(let meeting): .meeting(meeting.directory, meeting.id)
    case .quote(let meeting, let quote):
      .quote(meeting.directory, meeting.id, quote.fingerprint, quote.hit.lineIndex)
    case .todo(let item, _): .todo(item.id)
    }
  }
}

/// 同一轮查找只在扫描结束后允许重试。记住已列出的会议，包括原话没有命中的和待单独重试的。
struct LocalFindListing: Sendable {
  fileprivate let root: URL
  fileprivate let term: String
  fileprivate let recordingPath: String?
  fileprivate var identities = Set<LocalFindHit.ID>()

  func canReuse(_ previous: Self?) -> Bool {
    guard let previous else { return false }
    return root == previous.root && term == previous.term && recordingPath == previous.recordingPath
  }

  func contains(_ meeting: LocalFindMeeting) -> Bool {
    identities.contains(.meeting(meeting.directory, meeting.id))
  }
}

/// 会议和待办给本次列表，原话只给新增的场次，每场含最早一条和整场命中数。
struct LocalFindBatch: Sendable {
  let section: LocalFindSection
  var hits: [LocalFindHit] = []
  var isIncomplete = false
  var failedMeetings: [LocalFindMeeting] = []
  /// 会议库整体不可读时没有快照，此时保留上次的可用结果。
  var listing: LocalFindListing?

  @MainActor fileprivate func deliver(to emit: LocalFindEmitter) {
    // 排到主线程时，上一轮可能已经被换词或关窗取消了。
    if !Task.isCancelled { emit(self) }
  }
}

enum LocalFindRetry: Sendable {
  case all, todos
  case meetings(LocalFindListing?)
  case quotes([LocalFindMeeting])
}

enum LocalFindDestination: Sendable {
  case meeting(directory: URL, hit: LibrarySearchHit?)
  case todo(id: UUID, snapshot: TodoSnapshot)
  case missing, changed, unavailable
}

typealias LocalFindEmitter = @MainActor @Sendable (LocalFindBatch) -> Void

/// 每轮只读，查询任务由界面持有和取消。两个库分别返回，慢盘不挡住另一组。
struct LocalFindSource: Sendable {
  let store: MeetingStore
  let todos: TodoStore

  func search(
    query: String, currentMeetingDirectory: URL? = nil, retry: LocalFindRetry = .all,
    emit: @escaping LocalFindEmitter
  ) async {
    let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !term.isEmpty, !Task.isCancelled else { return }
    switch retry {
    case .all:
      async let tasks: Void = searchTodos(term, emit: emit)
      await searchMeetings(term, skipping: currentMeetingDirectory, emit: emit)
      await tasks
    case .meetings(let previous):
      await searchMeetings(term, skipping: currentMeetingDirectory, previous: previous, emit: emit)
    case .todos:
      await searchTodos(term, emit: emit)
    case .quotes(let meetings):
      let current = meetings.filter { !Task.isCancelled && belongsToLibrary($0) }
      await searchQuotes(current, query: term, skipping: currentMeetingDirectory, emit: emit)
    }
  }

  func validate(hit: LocalFindHit) async -> LocalFindDestination {
    guard !Task.isCancelled else { return .unavailable }
    switch hit {
    case .meeting(let meeting): return validateMeeting(meeting, quote: nil)
    case .quote(let meeting, let quote): return validateMeeting(meeting, quote: quote)
    case .todo(let item, _): return validateTodo(item)
    }
  }
}

private extension LocalFindSource {
  func searchTodos(_ term: String, emit: LocalFindEmitter) async {
    guard !Task.isCancelled else { return }
    guard let state = try? todos.peek() else {
      await LocalFindBatch(section: .todos, isIncomplete: true).deliver(to: emit)
      return
    }
    var matches: [(item: TodoItem, match: TodoSearchMatch)] = []
    for item in state.todos {
      guard !Task.isCancelled else { return }
      if let match = TodoSearch.match(item, query: term) { matches.append((item, match)) }
    }
    matches.sort { left, right in
      if left.item.status != right.item.status { return left.item.status == .open }
      let title = left.match.fields.contains(.title)
      if title != right.match.fields.contains(.title) { return title }
      // 期限是 yyyy-MM-dd 日历日，与待办页一样不做时区换算。同级保留原顺序。
      switch (left.item.due, right.item.due) {
      case (.date(let a), .date(let b)): return a.day < b.day
      case (.date, _): return true
      default: return false
      }
    }
    let hits = matches.map { item, match in
      LocalFindHit.todo(
        item, LocalFindTodoMatch(fields: match.fields, sourceMeetingTitles: match.sourceMeetingTitles))
    }
    await LocalFindBatch(section: .todos, hits: hits).deliver(to: emit)
  }

  func searchMeetings(
    _ term: String, skipping current: URL?, previous: LocalFindListing? = nil, emit: LocalFindEmitter
  ) async {
    guard !Task.isCancelled else { return }
    guard store.isStorageReachable() else {
      await LocalFindBatch(section: .meetings, isIncomplete: true).deliver(to: emit)
      return
    }
    var pending: [LocalFindMeeting] = []
    var batch = LocalFindBatch(section: .meetings)
    do {
      let listing = store.meetingListing()
      // 从未建库和整库断开时都可能没有一条可列。坏档只影响那一场。
      if !listing.complete && listing.records.isEmpty && !store.canListMeetings {
        await LocalFindBatch(section: .meetings, isIncomplete: true).deliver(to: emit)
        return
      }
      batch.isIncomplete = listing.unreadable > 0
      var snapshot = LocalFindListing(
        root: store.rootDirectory, term: term, recordingPath: current?.standardizedFileURL.path)
      let prior = snapshot.canReuse(previous) ? previous : nil
      snapshot.identities.reserveCapacity(listing.records.count)
      for record in listing.records {
        guard !Task.isCancelled else { return }
        let info = record.metadata
        let matched = info.title.range(of: term, options: .caseInsensitive) != nil
        var duration = info.recordedDuration
        if matched, duration != nil,
          let covered = CompletenessReport.load(from: record.paths)?.shortCoveredSeconds
        {
          duration = TimeInterval(covered)
        }
        let meeting = LocalFindMeeting(
          directory: record.paths.directory.standardizedFileURL, id: info.id,
          title: info.title, startedAt: info.startedAt, duration: duration, client: info.client)
        snapshot.identities.insert(.meeting(meeting.directory, meeting.id))
        if prior?.contains(meeting) != true { pending.append(meeting) }
        if matched { batch.hits.append(.meeting(meeting)) }
      }
      batch.listing = snapshot
    }
    await batch.deliver(to: emit)
    await searchQuotes(pending, query: term, skipping: current, emit: emit)
  }

  func searchQuotes(
    _ meetings: [LocalFindMeeting], query: String, skipping current: URL?, emit: LocalFindEmitter
  ) async {
    let currentPath = current?.standardizedFileURL.path
    let canPrefilter = query.unicodeScalars.allSatisfy { (0x4E00...0x9FFF).contains($0.value) }
    let clock = ContinuousClock()
    var nextUpdate = clock.now
    var batch = LocalFindBatch(section: .quotes)
    for meeting in meetings where meeting.directory.path != currentPath {
      guard !Task.isCancelled else { return }
      do {
        if let quote = try findQuote(in: meeting, term: query, canPrefilter: canPrefilter) {
          batch.hits.append(.quote(meeting, quote))
        }
      } catch {
        batch.failedMeetings.append(meeting)
        batch.isIncomplete = true
      }
      // 与会议库一样首场立即显示，其余按时间合批。只保留每场的首句，不跨场积累整稿。
      if !batch.hits.isEmpty, clock.now >= nextUpdate {
        await batch.deliver(to: emit)
        batch = LocalFindBatch(section: .quotes)
        nextUpdate = clock.now.advanced(by: .milliseconds(50))
      }
    }
    if !batch.hits.isEmpty || batch.isIncomplete { await batch.deliver(to: emit) }
  }

  func findQuote(in meeting: LocalFindMeeting, term: String, canPrefilter: Bool) throws -> LocalFindQuote? {
    let paths = MeetingPaths(directory: meeting.directory)
    let snapshot = try store.readNamedTranscript(at: paths)
    guard snapshot.metadata.id == meeting.id, !Task.isCancelled else { return nil }
    guard let fingerprint = snapshot.transcriptFingerprint else { return nil }
    guard let text = snapshot.transcript else {
      // 没有转写或只有空白都不是读取失败。Core 对非法 UTF-8 也给空正文，单独辨别。
      if String(data: try Data(contentsOf: paths.transcript), encoding: .utf8) == nil {
        throw CocoaError(.fileReadInapplicableStringEncoding)
      }
      return nil
    }
    if let declared = snapshot.metadata.transcriptSource?.transcriptFingerprint, declared != fingerprint {
      throw MeetingStoreError.transcriptChanged
    }
    // 复用全库原话的规范化预筛和逐行匹配。整稿能排除，不能证明命中的是发言正文。
    if canPrefilter, text.precomposedStringWithCanonicalMapping.range(of: term, options: .literal) == nil {
      return nil
    }
    let matches = LibrarySearchScanner.matches(rows: snapshot.displayRows, query: term)
    // 旧稿时码即使无法解析，也要展示真实首句。打开时由转写页决定是否能定位。
    guard !Task.isCancelled, let hit = matches.first else { return nil }
    guard store.fileOfAnotherMeeting(at: paths) == nil else { throw MeetingStoreError.mixedMeetings }
    return LocalFindQuote(hit: hit, total: matches.count, fingerprint: fingerprint)
  }

  func validateTodo(_ item: TodoItem) -> LocalFindDestination {
    guard let state = try? todos.peek() else { return .unavailable }
    guard state.todos.contains(where: { $0.id == item.id && $0.removedAt == nil }) else { return .missing }
    return .todo(id: item.id, snapshot: TodoSnapshot(state: state, fileURL: todos.fileURL))
  }

  // 列库和建会用物理路径。若启动时链接还悬空，以挂载后重新列出的目录为准。
  func belongsToLibrary(_ meeting: LocalFindMeeting) -> Bool {
    if meeting.directory.deletingLastPathComponent().path == store.rootDirectory.path { return true }
    return store.meetingListing().records.contains {
      $0.paths.directory.standardizedFileURL.path == meeting.directory.path && $0.metadata.id == meeting.id
    }
  }

  func validateMeeting(_ meeting: LocalFindMeeting, quote: LocalFindQuote?) -> LocalFindDestination {
    guard store.isStorageReachable() else { return .unavailable }
    guard belongsToLibrary(meeting) else { return .missing }
    let directory = meeting.directory
    let paths = MeetingPaths(directory: directory)
    do {
      if let quote {
        let snapshot = try store.readTranscriptSnapshot(at: paths)
        guard snapshot.metadata.id == meeting.id else { return .missing }
        let declared = snapshot.metadata.transcriptSource?.transcriptFingerprint
        guard snapshot.transcriptFingerprint == quote.fingerprint,
          declared == nil || declared == quote.fingerprint
        else { return .changed }
        guard store.fileOfAnotherMeeting(at: paths) == nil else { return .unavailable }
      } else {
        guard try store.read(from: paths).id == meeting.id else { return .missing }
      }
      return .meeting(directory: directory, hit: quote?.hit)
    } catch CocoaError.fileReadNoSuchFile {
      return .missing
    } catch {
      return .unavailable
    }
  }
}
