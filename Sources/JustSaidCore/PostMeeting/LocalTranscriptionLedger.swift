import Foundation

/// 一场排着、跑着或换到一半的本机转写。
package struct LocalTranscriptionTask: Codable, Equatable, Sendable {
  /// 归档以后、动 meeting.json 以前记下。启动时凭它判断换到了哪一步，见 `LocalOfflineRoute.recover`。
  package struct Publishing: Codable, Equatable, Sendable {
    /// `transcript-history` 里本轮归档的目录名。新旧两稿一字不差时没有归档。
    let archive: String?
    /// meeting.json 整份字节的指纹，写之前和预期写之后。
    let metadataBefore: String
    let metadataAfter: String
    let transcript: String
  }

  package enum Phase: Codable, Equatable, Sendable {
    case queued, running, publishing(Publishing)
  }

  package let id: UUID
  let meetingID: UUID
  let order: Int64
  /// 用户的回答。nil 是导入的录音，没有麦克风。
  var microphone: MicrophoneSpeakers?
  /// 准入时旧稿的指纹。没有旧稿是 nil。
  let replacing: String?
  var confirmed: String?
  package var phase = Phase.queued
  package var interruptions = 0
}

/// 最后一次的结果。会议页据此说话，重开 App 还在。取消不算结果。
package struct LocalTranscriptionResult: Codable, Equatable, Sendable {
  package enum Outcome: String, Codable, Sendable { case published, noWords, failed, gaveUp }
  package let outcome: Outcome
  package var reason: String?
}

/// 本机转写的运行状态，按会议编号记。只在本机：写进会同步的会议文件夹，另一台会当成自己没跑完的任务
/// 接着跑，还会和它的改动撞成冲突副本。读不出时当没有任务，丢的只是重跑。
package struct LocalTranscriptionLedger: Sendable {
  struct Contents: Codable, Equatable, Sendable {
    var tasks: [String: LocalTranscriptionTask] = [:]
    var results: [String: LocalTranscriptionResult] = [:]
  }

  package let directory: URL
  package init() { directory = MeetingPaths.localTranscriptionDirectory }
  private var file: URL { directory.appendingPathComponent("ledger.json") }

  func load() throws -> Contents {
    let data: Data
    do { data = try Data(contentsOf: file) }
    catch let error as CocoaError where error.code == .fileReadNoSuchFile { return Contents() }
    return try JSONDecoder().decode(Contents.self, from: data)
  }

  package func task(for meetingID: UUID) -> LocalTranscriptionTask? {
    (try? load())?.tasks[meetingID.uuidString]
  }

  /// 每场最后一次的结果，键是会议编号。
  package func results() -> [String: LocalTranscriptionResult] { (try? load())?.results ?? [:] }

  /// 半成品放在账本旁边，按任务编号分。
  package func staging(_ id: UUID) -> MeetingPaths {
    MeetingPaths(directory: directory.appendingPathComponent(id.uuidString))
  }

  private func edit(_ body: (inout Contents) throws -> Void) throws {
    try LocalStateFile.withWriteLock(directory) {
      let before: Contents
      do { before = try load() }
      catch is DecodingError {
        // 写坏的原件留着，另起一份。
        try FileManager.default.moveItem(
          at: file, to: directory.appendingPathComponent("ledger-unreadable-\(UUID().uuidString)"))
        before = Contents()
      }
      var after = before
      try body(&after)
      if after != before { _ = try LocalStateFile.save(after, file) }
    }
  }

  /// 账本解不开时改名留着，之后当没有任务。返回是否解不开。
  func setAsideUnreadable() throws -> Bool {
    do {
      _ = try load()
      return false
    } catch is DecodingError {
      try edit { _ in }
      return true
    }
  }

  /// 记下任务。同一场原来那条和它的暂存就此作废。
  func put(_ task: LocalTranscriptionTask) throws {
    var replaced: UUID?
    try edit {
      replaced = $0.tasks[task.meetingID.uuidString]?.id
      $0.tasks[task.meetingID.uuidString] = task
    }
    if let replaced, replaced != task.id { removeStaging(replaced) }
  }

  /// 任务还是这一条才改。已经被取消、删除或换掉时抛错。
  func move(_ task: LocalTranscriptionTask, to phase: LocalTranscriptionTask.Phase) throws {
    try edit {
      guard $0.tasks[task.meetingID.uuidString]?.id == task.id else { throw LiveTranscriptUnavailable.inputsChanged }
      $0.tasks[task.meetingID.uuidString]?.phase = phase
    }
  }

  /// 任务了结，暂存一并清掉。没有结果可记时(取消)，上一次的结果照旧。
  func settle(_ task: LocalTranscriptionTask, _ result: LocalTranscriptionResult? = nil) throws {
    try edit {
      guard $0.tasks[task.meetingID.uuidString]?.id == task.id else { return }
      $0.tasks[task.meetingID.uuidString] = nil
      if let result { $0.results[task.meetingID.uuidString] = result }
    }
    removeStaging(task.id)
  }

  func requeueInterrupted(_ task: LocalTranscriptionTask) throws -> LocalTranscriptionTask? {
    var next = task
    next.phase = .queued
    next.interruptions = min(task.interruptions, 1) + 1
    guard next.interruptions < 2 else {
      try settle(task, .init(outcome: .gaveUp))
      return nil
    }
    try edit {
      guard $0.tasks[task.meetingID.uuidString] == task else { throw LiveTranscriptUnavailable.inputsChanged }
      $0.tasks[task.meetingID.uuidString] = next
    }
    removeStaging(task.id)
    return next
  }

  /// 换了别的转写方式，上一次本机转写的结果不再说。
  func forgetResult(for meetingID: UUID) throws {
    guard results()[meetingID.uuidString] != nil else { return }
    try edit { $0.results[meetingID.uuidString] = nil }
  }

  /// 这场会删了。
  func forget(_ meetingID: UUID) throws {
    let id = meetingID.uuidString
    guard let contents = try? load(), contents.tasks[id] != nil || contents.results[id] != nil else { return }
    try edit {
      $0.tasks[id] = nil
      $0.results[id] = nil
    }
    if let task = contents.tasks[id] { removeStaging(task.id) }
  }

  func removeStaging(_ id: UUID) {
    try? FileManager.default.removeItem(at: staging(id).directory)
  }

  /// 账本里没有对应任务的暂存。先记账本才建目录，所以锁内核对不会误删刚开始的。
  func removeOrphanStaging() throws {
    guard FileManager.default.fileExists(atPath: directory.path) else { return }
    try LocalStateFile.withWriteLock(directory) {
      let kept = Set(try load().tasks.values.map(\.id))
      for name in try FileManager.default.contentsOfDirectory(atPath: directory.path) {
        guard let id = UUID(uuidString: name), name == id.uuidString, !kept.contains(id) else { continue }
        removeStaging(id)
      }
    }
  }
}

extension MeetingMetadata {
  /// 会议库和会议页看到的样子。上一次的结果只在账本里，叠上来和旧版写进 meeting.json 的一样，
  /// 只供显示，不写回。
  package func reflecting(_ last: LocalTranscriptionResult?) -> MeetingMetadata {
    // 另一台换上了云端稿，这台的旧结果不再作数。
    guard let last, last.outcome != .published, transcriptSource?.kind != TranscriptSource.cloudBatch
    else { return self }
    var shown = self
    shown.postMeetingFailureReason = last.reason
    shown.postMeetingFailureLogID = nil
    shown.postMeetingFailureCause = nil
    shown.postMeetingFailedAt = nil
    shown.localOfflineNoWords = last.outcome == .noWords ? true : nil
    shown.localOfflineInterruptions = last.outcome == .gaveUp ? 2 : nil
    shown.postMeetingStageHistory = nil
    shown.appendPostMeetingStage("processingStarted", detail: TranscriptSource.localOffline)
    if last.outcome == .failed {
      shown.status = .failed
    } else if status == .failed {
      shown.status = transcriptSource == nil ? .interrupted : .completed
    }
    return shown
  }
}
