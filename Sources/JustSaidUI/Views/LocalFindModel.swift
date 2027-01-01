import Foundation
import JustSaidCore
import Observation

/// 一个主窗一份，只有本次运行的词和返回结果所需的位置。搜索和打开都不写偏好。
@MainActor @Observable
final class LocalFindModel {
  enum Choice: Hashable {
    case hit(LocalFindHit.ID)
    case expandMeetings, allQuotes, allTodos
    case retry(LocalFindSection)
  }

  private(set) var query = ""
  private(set) var meetings: [LocalFindHit] = []
  private(set) var quotes: [LocalFindHit] = []
  private(set) var todos: [LocalFindHit] = []
  private(set) var quoteCount = 0
  private(set) var failedQuotes: [LocalFindMeeting] = []
  private(set) var meetingsFailed = false
  private(set) var todosFailed = false
  private(set) var scanning = false
  private(set) var opening = false
  private var retryingTodos = false
  private(set) var expanded = false
  private(set) var selection: Choice?
  private(set) var issue: (choice: Choice, text: String)?
  private(set) var recording: URL?
  private var listing: LocalFindListing?
  private var lockedQuotes: [LocalFindHit]?
  private var moved = false
  @ObservationIgnored var offset: CGFloat = 0
  @ObservationIgnored var returning = false
  @ObservationIgnored private var visitingResult = false
  @ObservationIgnored private var work: Task<Void, Never>?
  @ObservationIgnored private var validation: Task<Void, Never>?

  var searchingQuotes: Bool { scanning && !retryingTodos }
  var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
  var hasFailures: Bool { !failedQuotes.isEmpty || todosFailed || meetingsFailed }
  var empty: Bool { meetings.isEmpty && quotes.isEmpty && todos.isEmpty }
  var visibleMeetings: [LocalFindHit] { expanded ? meetings : Array(meetings.prefix(3)) }
  var visibleQuotes: [LocalFindHit] { lockedQuotes ?? Array(quotes.prefix(5)) }
  var showsQuoteLinkInHeader: Bool { quoteCount > 0 && visibleQuotes.isEmpty }
  var visibleTodos: [LocalFindHit] { Array(todos.prefix(3)) }
  var moreMeetings: Int { expanded ? 0 : max(0, meetings.count - 3) }

  var choices: [Choice] {
    var list = visibleMeetings.map { Choice.hit($0.id) }
    if moreMeetings > 0 { list.append(.expandMeetings) }
    if meetingsFailed { list.append(.retry(.meetings)) }
    if showsQuoteLinkInHeader { list.append(.allQuotes) }
    if !failedQuotes.isEmpty { list.append(.retry(.quotes)) }
    list += visibleQuotes.map { .hit($0.id) }
    if quoteCount > 0 && !showsQuoteLinkInHeader { list.append(.allQuotes) }
    list += visibleTodos.map { .hit($0.id) }
    if todos.count > visibleTodos.count { list.append(.allTodos) }
    if todosFailed { list.append(.retry(.todos)) }
    return list
  }

  func present(_ source: LocalFindSource, recording: URL?) {
    defer { returning = false }
    visitingResult = false
    if returning, self.recording == recording { return }
    search(query, in: source, recording: recording)
  }

  func dismissPanel() {
    // 看详情时保留查找上下文，补完剩余场次。按 Esc 关面板才结束这轮。
    if !visitingResult { close() }
  }

  func close() {
    visitingResult = false
    work?.cancel()
    work = nil
    scanning = false
    validation?.cancel()
    validation = nil
    opening = false
  }

  func search(_ text: String, in source: LocalFindSource, recording: URL?) {
    close()
    query = text
    self.recording = recording
    issue = nil
    selection = nil
    expanded = false
    moved = false
    offset = 0
    lockedQuotes = nil
    listing = nil
    meetings = []
    quotes = []
    quoteCount = 0
    todos = []
    failedQuotes = []
    meetingsFailed = false
    todosFailed = false
    scanning = !term.isEmpty
    if scanning { run(.all, in: source) }
  }

  private func run(_ retry: LocalFindRetry, in source: LocalFindSource) {
    scanning = true
    if case .todos = retry { retryingTodos = true } else { retryingTodos = false }
    work = Task { [weak self, term, recording] in
      if case .all = retry {
        try? await Task.sleep(for: .milliseconds(160))
        guard !Task.isCancelled else { return }
      }
      await source.search(query: term, currentMeetingDirectory: recording, retry: retry) { [weak self] batch in
        guard !Task.isCancelled else { return }
        self?.accept(batch, retry: retry)
      }
      guard let self, !Task.isCancelled else { return }
      self.scanning = false
      self.work = nil
      self.reconcileSelection()
    }
  }

  private func accept(_ batch: LocalFindBatch, retry: LocalFindRetry) {
    switch batch.section {
    case .meetings:
      meetingsFailed = batch.isIncomplete
      // 外接盘整库暂时断开时，新目录尚未读到，已有结果仍可核对。重试成功后只保留同一场。
      guard let next = batch.listing else { break }
      let reuse = next.canReuse(listing)
      quotes.removeAll { hit in
        guard reuse, case .quote(let meeting, _) = hit else { return true }
        return !next.contains(meeting)
      }
      failedQuotes.removeAll { !reuse || !next.contains($0) }
      quoteCount = 0
      for case .quote(_, let quote) in quotes { quoteCount += quote.total }
      listing = next
      meetings = batch.hits
    case .todos:
      todos = batch.hits
      todosFailed = batch.isIncomplete
    case .quotes:
      failedQuotes += batch.failedMeetings
      quotes += batch.hits
      // 初次扫描依次读新到旧。重试只读先前失败的场次，不能把补回的新会议排到最末。
      switch retry {
      case .all, .todos: break
      case .meetings, .quotes:
        quotes.sort { left, right in
          guard case .quote(let a, _) = left, case .quote(let b, _) = right else { return false }
          return a.startedAt > b.startedAt
        }
      }
      for case .quote(_, let quote) in batch.hits { quoteCount += quote.total }
    }
    reconcileSelection()
  }

  private func reconcileSelection() {
    let list = choices
    if moved, let selection, list.contains(selection) { return }
    selection = list.first { if case .hit = $0 { true } else { false } } ?? list.first
  }

  /// 已开始操作时固定原话行，扫描仍会更新总数。防止待办在指针按下前移动。
  func holdRows() {
    guard searchingQuotes, lockedQuotes == nil else { return }
    moved = true
    lockedQuotes = visibleQuotes
  }

  func move(_ step: Int) {
    let list = choices
    guard !list.isEmpty else { return }
    holdRows()
    moved = true
    let old = selection.flatMap { list.firstIndex(of: $0) } ?? 0
    selection = list[min(max(old + step, 0), list.count - 1)]
  }

  func activate(_ choice: Choice, source: LocalFindSource, coordinator: AppCoordinator) {
    guard !opening, choices.contains(choice) else { return }
    moved = true
    selection = choice
    issue = nil
    switch choice {
    case .expandMeetings:
      expanded = true
      selection = .hit(meetings[3].id)
    case .allQuotes:
      show(coordinator.openLocalFindAllQuotes(query: term), for: choice)
    case .allTodos:
      show(coordinator.openLocalFindAllTodos(query: term), for: choice)
    case .retry(let section):
      guard !scanning else { return }
      switch section {
      case .meetings:
        lockedQuotes = nil
        run(.meetings(listing), in: source)
      case .todos: run(.todos, in: source)
      case .quotes:
        let failed = failedQuotes
        failedQuotes = []
        lockedQuotes = nil
        run(.quotes(failed), in: source)
      }
    case .hit(let id):
      guard let hit = (visibleMeetings + visibleQuotes + visibleTodos).first(where: { $0.id == id }) else { return }
      if case .meeting(let meeting) = hit, meeting.directory == recording {
        show(coordinator.openLocalFindRecording(), for: choice)
        return
      }
      holdRows()
      opening = true
      validation = Task { [weak self, weak coordinator] in
        let destination = await source.validate(hit: hit)
        guard !Task.isCancelled, let self, let coordinator, coordinator.isLocalFindPresented else { return }
        self.opening = false
        switch destination {
        case .missing:
          if case .todo = hit { self.show("这条待办已经不在了", for: choice) }
          else { self.show("这场会已经不在了", for: choice) }
        case .changed: self.show("转写已更新，请重新查找。", for: choice)
        case .unavailable: self.show("暂时无法读取，请稍后重试。", for: choice)
        case .meeting, .todo:
          let message = coordinator.openLocalFindResult(destination)
          self.visitingResult = message == nil
          self.show(message, for: choice)
        }
      }
    }
  }

  private func show(_ message: String?, for choice: Choice) {
    if let message { issue = (choice, message) }
  }
}
