import Foundation
import Synchronization

/// 一轮云端任务的归属（转写方式票 22）：开工时在会议库锁内记一份基准，以后只随本轮自己写成功的内容更新。
/// 同步软件会直接换掉会议目录里的文件，每次收费登记和受理以后的写回都先拿它和盘上比。
/// 只在这一轮里有效，不落盘。只查原号的续查也用它，本机转写有自己的核对，不用它。
final class PostMeetingRunClaim: Sendable {
  enum Scope {
    /// 等结果时各路分开，只核自己那一路。
    case job(AudioSource)
    case run
    /// 正文和来源也还是开工时，或本轮发布的那一份。
    case publication
    /// 删本轮传上去的录音以后记账。本轮途中被用户定稿的照旧记。
    case remoteObjects
  }

  /// 收费登记要比的任务原始字段。时间存盘只到秒，按存盘以后的样子比。
  fileprivate struct Task: Codable, Equatable {
    private let meetingID: UUID
    private let generation: Int?
    private let admissionID: UUID?
    private let microphoneID: String?
    private let systemID: String?
    private let completed: Bool
    private let finalized: Bool
    let pending: [PostMeetingPendingSubmission]
    private let submittedAt: Date?
    /// 受理以后才会写的阶段，和这个版本不认识的。
    private let stages: [PostMeetingStageEvent]
    private let failures: [PostMeetingFailureAttempt]

    init(_ metadata: MeetingMetadata) throws {
      self = try PostMeetingRunClaim.stored(Self(raw: metadata))
    }

    private init(raw metadata: MeetingMetadata) {
      meetingID = metadata.id
      generation = metadata.postMeetingRunGeneration
      admissionID = metadata.cloudRerunAdmitted?.id
      microphoneID = metadata.postMeetingMicrophoneRequestID
      systemID = metadata.postMeetingSystemRequestID
      completed = metadata.status == .completed
      finalized = metadata.finalized
      pending = metadata.postMeetingPendingSubmissions ?? []
      submittedAt = metadata.postMeetingSubmittedAt
      stages = metadata.postMeetingStagesAfterSubmit
      failures = metadata.postMeetingFailureAttempts ?? []
    }
  }

  fileprivate enum Transcript: Equatable {
    case missing
    case hash(String)
    case unusable(ConfinedFile.Shape?)
  }

  /// 批准文件。异版和认不出的只记外形，不留内容。
  fileprivate enum Approval: Equatable {
    case missing
    case own(Data)
    case other(ConfinedFile.Shape)
  }

  fileprivate struct State {
    var owner: PostMeetingRunOwner
    var task: Task
    var copies: SyncConflict.Copies?
    var transcript: Transcript
    var source: TranscriptSource?
    var approval: Approval
    /// 只查原号，不收费。
    let queryOnly: Bool
    /// 本轮写入之前盘上已有外来的变化。写入不能把它认成自己的，以后都不能再收费。
    var mixed = false
    var published = false
    /// 已经受理的任务。同步可能带走盘上的用量，收尾时补记。
    var usage: [(record: CloudUsageRecord, passes: Int)] = []
  }

  /// 存盘再读回来的样子。
  private static func stored<T: Codable>(_ value: T) throws -> T {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try decoder.decode(T.self, from: encoder.encode(value))
  }

  /// 正在会议库锁内替哪一轮写盘。批准只认这一轮的那份，写成功的任务字段记进它的基准。
  @TaskLocal static var writing: PostMeetingRunClaim?

  private let state = Mutex<State?>(nil)
  fileprivate var current: State? { state.withLock { $0 } }
  fileprivate func replace(_ next: State) { state.withLock { $0 = next } }
  fileprivate func update(_ change: (inout State) -> Void) {
    state.withLock { if $0 != nil { change(&$0!) } }
  }

  var owner: PostMeetingRunOwner? { current?.owner }

  /// 提交已被受理。从这里起，不管盘上换没换单，这笔用量都要记上。
  func accepted(_ usage: CloudUsageRecord, passes: Int) {
    update { $0.usage.append((usage, passes)) }
  }

  func didStopComposition(_ metadata: MeetingMetadata) {
    update { $0.owner = PostMeetingRunOwner(metadata) }
  }

  func wrote(_ metadata: MeetingMetadata) {
    guard let task = try? Task(metadata) else { return }
    update { $0.task = task }
  }

  func published(_ fingerprint: String, _ source: TranscriptSource?) {
    let source = source.flatMap { try? Self.stored($0) }
    update {
      $0.transcript = .hash(fingerprint)
      $0.source = source
      $0.published = true
    }
  }

  /// `data` 是这次写下的批准，没写成时为 nil。
  func approved(_ data: Data?, at paths: MeetingPaths) {
    let approval = Approval(saved: data, at: paths)
    update { $0.approval = approval }
  }

  /// 不在某一轮的写入里，只看归属。在的话还要是这一轮那份字节。
  static func ownsApproval(_ data: Data) -> Bool {
    guard let state = writing?.current else { return true }
    return state.approval == .own(data)
  }
}

extension PostMeetingRunClaim.Approval {
  /// 没写成时盘上还有东西，也不是本轮的。
  fileprivate init(saved data: Data?, at paths: MeetingPaths) {
    if let data {
      self = .own(data)
    } else if let shape = ConfinedFile.Shape(paths.cloudConfirmation) {
      self = .other(shape)
    } else {
      self = .missing
    }
  }

  fileprivate func isUnchanged(at paths: MeetingPaths) -> Bool {
    switch self {
    case .missing: ConfinedFile.Shape(paths.cloudConfirmation) == nil
    case .own(let data): CloudConfirmation.read(at: paths) == .data(data)
    case .other(let shape): ConfinedFile.Shape(paths.cloudConfirmation) == shape
    }
  }
}

extension MeetingStore {
  private func transcript(at paths: MeetingPaths) -> PostMeetingRunClaim.Transcript {
    switch ConfinedFile.read(paths.transcript, limit: .max) {
    case .missing: .missing
    case .data(let data): .hash(MinutesFingerprint.hex(of: data))
    case .unusable: .unusable(ConfinedFile.Shape(paths.transcript))
    }
  }

  /// 开工。`saved` 是本轮刚写下的批准，`copies` 是开工前判断用的那份目录结果。
  /// 先查过原单的，没写下批准时接着用查询开始那份基准，不按现在盘上的重新取。
  func beginRun(
    _ claim: PostMeetingRunClaim, _ started: MeetingMetadata, approval saved: Data?, copies: SyncConflict.Copies?,
    since probe: PostMeetingRunClaim?, at paths: MeetingPaths
  ) throws {
    try synchronized {
      var approval = PostMeetingRunClaim.Approval(saved: saved, at: paths)
      if saved == nil, let before = probe?.current?.approval {
        // 本单的没换成就已经移除了。
        if case .own = before { approval = .missing } else { approval = before }
      }
      claim.replace(.init(
        owner: PostMeetingRunOwner(started), task: try .init(started), copies: copies,
        transcript: transcript(at: paths), source: started.transcriptSource, approval: approval, queryOnly: false))
    }
  }

  /// 只查原号的起点。盘上那份批准可认的，记下它的字节。
  func beginQuery(_ claim: PostMeetingRunClaim, at paths: MeetingPaths) throws {
    try synchronized {
      let metadata = try read(from: paths)
      var approval: Data?
      if case .own(_, let data) = CloudConfirmation.file(for: metadata, at: paths) { approval = data }
      claim.replace(.init(
        owner: PostMeetingRunOwner(metadata), task: try .init(metadata), copies: SyncConflict.copies(at: paths),
        transcript: transcript(at: paths), source: metadata.transcriptSource,
        approval: .init(saved: approval, at: paths), queryOnly: true))
    }
  }

  /// 收费登记之前的复核。要接着写盘的，和写入放进同一次 `synchronized`。
  /// 任务字段变了什么都不写。任务还是本轮的，只把「处理中」改成「已中断」，让继续的入口露出来。
  func requireChargeable(_ claim: PostMeetingRunClaim, at paths: MeetingPaths) throws {
    try synchronized {
      guard let state = claim.current else { return }
      let metadata = try read(from: paths)
      guard !metadata.finalized else { throw MeetingStoreError.finalized }
      guard isOwnTask(state, metadata) else { throw PostMeetingRecoveryError.superseded }
      guard !hasSameFiles(state, at: paths) || !hasSameText(state, metadata, at: paths) else { return }
      try stopProcessing(metadata, at: paths)
      throw PostMeetingRecoveryError.superseded
    }
  }

  private func isOwnTask(_ state: PostMeetingRunClaim.State, _ metadata: MeetingMetadata) -> Bool {
    !state.mixed && (try? .init(metadata)) == state.task
  }

  /// 冲突副本和批准。列不出目录时说不清，按变了算。
  private func hasSameFiles(_ state: PostMeetingRunClaim.State, at paths: MeetingPaths) -> Bool {
    hasSameFiles(state, copies: SyncConflict.copies(at: paths), at: paths)
  }

  private func hasSameFiles(
    _ state: PostMeetingRunClaim.State, copies: SyncConflict.Copies?, at paths: MeetingPaths
  ) -> Bool {
    guard let copies else { return false }
    return copies == state.copies && state.approval.isUnchanged(at: paths)
  }

  private func hasSameText(
    _ state: PostMeetingRunClaim.State, _ metadata: MeetingMetadata, at paths: MeetingPaths
  ) -> Bool {
    state.transcript == transcript(at: paths) && state.source == metadata.transcriptSource
  }

  /// 开工以后新出现的副本让原单或正文说不清。
  private func hasNewDispute(
    _ state: PostMeetingRunClaim.State, _ metadata: MeetingMetadata, at paths: MeetingPaths
  ) -> Bool {
    guard let copies = SyncConflict.copies(at: paths) else { return true }
    return copies.contains { name, shape in
      state.copies?[name] != shape && SyncConflict.disputes(name, metadata, at: paths)
    }
  }

  private func stopProcessing(_ metadata: MeetingMetadata, at paths: MeetingPaths) throws {
    guard metadata.status == .processing else { return }
    var stopped = metadata
    stopped.status = .interrupted
    try write(stopped, to: paths)
  }

  /// 查原单期间正文、来源、副本或批准变过，查无以后就不能凭原来的核对补交，用户本次确认的也一样。
  func isUnchanged(
    since claim: PostMeetingRunClaim, _ metadata: MeetingMetadata, copies: SyncConflict.Copies?, at paths: MeetingPaths
  ) -> Bool {
    guard let state = claim.current else { return true }
    return hasSameFiles(state, copies: copies, at: paths) && hasSameText(state, metadata, at: paths)
  }

  /// 不是本轮就抛 `superseded`。要接着写盘的，和写入放进同一次 `synchronized`。没有开工的不核。
  func requireRun(
    _ claim: PostMeetingRunClaim, _ scope: PostMeetingRunClaim.Scope = .run, at paths: MeetingPaths
  ) throws {
    try synchronized {
      guard let state = claim.current else { return }
      let metadata = try read(from: paths)
      if metadata.finalized {
        guard case .remoteObjects = scope, state.owner.isSameTask(metadata) else { throw MeetingStoreError.finalized }
        return
      }
      var source: AudioSource?
      if case .job(let own) = scope { source = own }
      guard state.owner.stillOwns(metadata, only: source) else { throw PostMeetingRecoveryError.superseded }
      if case .remoteObjects = scope { return }
      // 只查原号时，同号又冒出或换了待核，说明别处又交过一次。
      if state.queryOnly, (try PostMeetingRunClaim.Task(metadata)).pending != state.task.pending {
        throw PostMeetingRecoveryError.superseded
      }
      if case .publication = scope {
        guard hasSameText(state, metadata, at: paths) else { throw PostMeetingRecoveryError.superseded }
        if hasNewDispute(state, metadata, at: paths) {
          try stopProcessing(metadata, at: paths)
          throw PostMeetingRecoveryError.superseded
        }
      }
    }
  }

  /// 发删除前核对同一地址的录音归谁。发布以前要确定只有本轮在用，说不清的留着。
  func mayDeleteAudio(_ claim: PostMeetingRunClaim, at paths: MeetingPaths) -> Bool {
    synchronized {
      guard let state = claim.current else { return true }
      guard (try? requireRun(claim, .remoteObjects, at: paths)) != nil,
        let metadata = try? read(from: paths)
      else { return false }
      if metadata.finalized { return true }
      if state.published || state.queryOnly { return !hasNewDispute(state, metadata, at: paths) }
      return isOwnTask(state, metadata) && hasSameFiles(state, at: paths)
    }
  }

  /// 本轮自己的写入。核对由调用方先做，放在同一次 `synchronized` 里。
  @discardableResult
  func writeRun<T>(_ claim: PostMeetingRunClaim, at paths: MeetingPaths, _ body: () throws -> T) throws -> T {
    try synchronized {
      guard let state = claim.current else { return try body() }
      if !isOwnTask(state, try read(from: paths)) { claim.update { $0.mixed = true } }
      return try PostMeetingRunClaim.$writing.withValue(claim, operation: body)
    }
  }

  /// 收费登记：写任务号，或请求发出前写待核。和最后一次复核同一把锁。
  @discardableResult
  func registerCharge(
    _ claim: PostMeetingRunClaim, _ requestID: String, source: AudioSource, at paths: MeetingPaths,
    _ body: () throws -> MeetingMetadata
  ) throws -> MeetingMetadata {
    try synchronized {
      try requireChargeable(claim, at: paths)
      return try writeJob(claim, requestID, source: source, at: paths, body)
    }
  }

  /// 请求有了结果：受理，或明确被拒要清待核。那条待核已不是本轮登记的就让位，原样留下。
  @discardableResult
  func settleCharge(
    _ claim: PostMeetingRunClaim, _ requestID: String, source: AudioSource, at paths: MeetingPaths,
    _ body: () throws -> MeetingMetadata
  ) throws -> MeetingMetadata {
    try synchronized {
      try requireOwnPending(claim, source: source, at: paths)
      return try writeJob(claim, requestID, source: source, at: paths, body)
    }
  }

  func requireOwnPending(_ claim: PostMeetingRunClaim, source: AudioSource, at paths: MeetingPaths) throws {
    try synchronized {
      try requireRun(claim, .job(source), at: paths)
      guard let state = claim.current else { return }
      let pending = try PostMeetingRunClaim.Task(read(from: paths)).pending
      guard pending.filter({ $0.source == source }) == state.task.pending.filter({ $0.source == source })
      else { throw PostMeetingRecoveryError.superseded }
    }
  }

  private func writeJob(
    _ claim: PostMeetingRunClaim, _ requestID: String, source: AudioSource, at paths: MeetingPaths,
    _ body: () throws -> MeetingMetadata
  ) throws -> MeetingMetadata {
    let updated = try writeRun(claim, at: paths, body)
    claim.update { $0.owner.claim(requestID, source: source) }
    return updated
  }

  /// 换单以后才回来的删除结果不写进新单的账。
  func recordPostMeetingRemoteCleanup(
    deleted: [PostMeetingRemoteCleanupTarget],
    failed: [(PostMeetingRemoteCleanupTarget, PostMeetingRemoteObject.CleanupFailure)],
    at paths: MeetingPaths, ifCurrentRecovery expected: PostMeetingRecoveryCandidate?, claim: PostMeetingRunClaim?
  ) throws -> MeetingMetadata {
    try synchronized {
      if let claim { try requireRun(claim, .remoteObjects, at: paths) }
      return try recordPostMeetingRemoteCleanup(deleted: deleted, failed: failed, at: paths, ifCurrentRecovery: expected)
    }
  }

  /// 归档、正文、来源和跟着正文走的记录一起写，写完以后以本轮这份为准。
  func publishRun<T>(_ claim: PostMeetingRunClaim, at paths: MeetingPaths, _ body: () throws -> T) throws -> T {
    try synchronized {
      try requireRun(claim, .publication, at: paths)
      return try writeRun(claim, at: paths, body)
    }
  }

  /// 同步来的会议信息里可能没有旧单用量。只在同一场会里按实际任务号补，已有就不加。
  func restoreUsage(_ claim: PostMeetingRunClaim, at paths: MeetingPaths) throws {
    try synchronized {
      guard let state = claim.current else { return }
      try recordAcceptedUsage(state.usage, meetingID: state.owner.run.meetingID, at: paths)
    }
  }

  /// 已经受理的用量不随任务换单作废，只认会议和任务号。
  func recordAcceptedUsage(
    _ usage: [(record: CloudUsageRecord, passes: Int)], meetingID: UUID, at paths: MeetingPaths
  ) throws {
    try synchronized {
      guard !usage.isEmpty else { return }
      var metadata = try read(from: paths)
      guard metadata.id == meetingID else { return }
      let before = metadata.cloudUsage.count
      for (record, passes) in usage { metadata.appendBatchUsageIfAbsent(record, passes: passes) }
      if metadata.cloudUsage.count != before { try write(metadata, to: paths) }
    }
  }
}
