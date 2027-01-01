import Foundation

/// 只跟当前任务走。缺文件、冲突或校验失败都不代表用户同意了另一笔收费。
/// 单独存放，旧版本重写 meeting.json 时不会丢失。所有读写在 MeetingStore 的会议库锁内。
struct CloudConfirmation: Codable, Equatable, Sendable {
  enum Source: String, Codable {
    case onStop, importForm, manual
  }

  private struct Recording: Codable, Equatable {
    let microphone: Int?
    let system: Int?

    init?(_ paths: MeetingPaths) {
      func size(_ url: URL) throws -> Int? {
        do {
          let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey])
          guard values.isRegularFile == true, values.isSymbolicLink == false, let bytes = values.fileSize
          else { throw MeetingStoreError.audioDeleted }
          return bytes
        } catch CocoaError.fileReadNoSuchFile { return nil }
      }
      do {
        microphone = try size(paths.microphoneAudio)
        system = try size(paths.systemAudio)
      } catch { return nil }
      guard (microphone ?? 0) > 0 || (system ?? 0) > 0 else { return nil }
    }
  }

  private let version: Int
  let source: Source
  private let meetingID: UUID
  private let generation: Int?
  private let admissionID: UUID?
  private let imported: Bool
  private let recording: Recording
  private let storedLanguage: BatchLanguageDecision?
  // 接管尚未提交的任务时，用户这次确认的语种可以与原单不同。
  let decision: BatchLanguageDecision
  private let passes: Int
  private var microphoneID: String?
  private var systemID: String?
  private var pending: [PostMeetingPendingSubmission]?
  /// 登记提交时实际用的服务和应用，不含密钥。证明不了的不记，查无以后就不能自动补交。
  private(set) var service: String?

  init?(
    _ metadata: MeetingMetadata, at paths: MeetingPaths, source: Source, decision: BatchLanguageDecision,
    service: String? = nil
  ) {
    guard let recording = Recording(paths) else { return nil }
    version = 1
    self.source = source
    meetingID = metadata.id
    generation = metadata.postMeetingRunGeneration
    admissionID = metadata.cloudRerunAdmitted?.id
    imported = metadata.importedRecording == true
    self.recording = recording
    storedLanguage = metadata.batchLanguageDecision
    self.decision = decision
    passes = decision == .autoLang ? 2 : 1
    self.service = service
    bindJobs(metadata)
  }

  private mutating func bindJobs(_ metadata: MeetingMetadata) {
    microphoneID = metadata.postMeetingMicrophoneRequestID
    systemID = metadata.postMeetingSystemRequestID
    pending = metadata.postMeetingPendingSubmissions
  }

  func allows(_ language: BatchLanguageDecision) -> Bool {
    language != .autoLang || passes == 2
  }

  /// 盘上那份批准算谁的。认不出的不等于没有，不能写也不能删。
  enum File {
    case missing
    /// 是本单的，连同原样字节。语种、遍数或录音可能已经不符。
    case own(CloudConfirmation, Data)
    /// 合规，但不是本单的。
    case foreign
    /// 不合规、读不出或版本不认识。
    case undecidable
  }

  /// `metadata` 是写盘前的会议信息。手动重新精转的先扣除本次自己写下的准入。
  static func file(for metadata: MeetingMetadata, at paths: MeetingPaths) -> File {
    switch read(at: paths) {
    case .missing: return .missing
    case .unusable: return .undecidable
    case .data(let data):
      guard let record = try? decode(data),
        record.version == 1, record.passes == (record.decision == .autoLang ? 2 : 1)
      else { return .undecidable }
      guard record.meetingID == metadata.id, record.generation == metadata.postMeetingRunGeneration,
        record.admissionID == metadata.cloudRerunAdmitted?.id,
        record.microphoneID == metadata.postMeetingMicrophoneRequestID,
        record.systemID == metadata.postMeetingSystemRequestID,
        record.pending == metadata.postMeetingPendingSubmissions
      else { return .foreign }
      return .own(record, data)
    }
  }

  /// 锁定的文件可能仍可读，但改价确认时换不掉，也算不合规。
  static func read(at paths: MeetingPaths) -> ConfinedFile {
    .read(paths.cloudConfirmation, limit: 1_048_576, allowingLocked: false)
  }

  /// 能凭它自动续办的批准：是本单的，语种、来源和录音也都相符，没有相关的冲突副本。
  static func current(for metadata: MeetingMetadata, at paths: MeetingPaths) -> Self? {
    current(for: metadata, copies: SyncConflict.copies(at: paths), at: paths)
  }

  /// `copies` 是锁内已经列出的冲突副本。
  static func current(
    for metadata: MeetingMetadata, copies: SyncConflict.Copies?, at paths: MeetingPaths
  ) -> Self? {
    guard case .own(let record, _) = file(for: metadata, at: paths),
      record.storedLanguage == metadata.batchLanguageDecision,
      record.imported == (metadata.importedRecording == true),
      record.source == .manual || (record.source == .importForm) == record.imported,
      record.recording == Recording(paths),
      copies?.isEmpty == true
    else { return nil }
    return record
  }

  /// 只在本次管线登记任务号的地方跟随，不从任意写回或重启扫描推断新的批准。
  func following(_ metadata: MeetingMetadata, service: String??) -> Self? {
    guard metadata.id == meetingID, metadata.postMeetingRunGeneration == generation else { return nil }
    var next = self
    if let service { next.service = service }
    next.bindJobs(metadata)
    return next
  }

  private static func decode(_ data: Data) throws -> Self {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try decoder.decode(Self.self, from: data)
  }

  func encoded() throws -> Data {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.sortedKeys]
    return try encoder.encode(self)
  }

  /// 把本单那份换成 `record`，盘上没有就新写一份，返回写下的字节。异版和认不出的不碰。
  /// 本次已有明确许可，写不成只影响重启后的接续；这时移除本单的旧许可，不能留下一份过时的。
  static func replace(_ file: File, with record: Self?, at paths: MeetingPaths) -> Data? {
    let old: Data?
    switch file {
    case .missing: old = nil
    case .own(_, let data): old = data
    case .foreign, .undecidable: return nil
    }
    if let data = try? record?.encoded(), put(data, over: old, at: paths) { return data }
    if let old { remove(old, at: paths) }
    return nil
  }

  /// 同目录临时文件原子换上。换之前再判一次，盘上已不是 `old` 就不写。
  private static func put(_ data: Data, over old: Data?, at paths: MeetingPaths) -> Bool {
    let temporary = paths.directory.appendingPathComponent(".cloud-confirmation-\(UUID().uuidString).tmp")
    defer { unlink(temporary.path) }
    guard (try? data.write(to: temporary, options: .withoutOverwriting)) != nil,
      read(at: paths) == old.map(ConfinedFile.data) ?? .missing
    else { return false }
    // 原来没有的用不覆盖的换法，别处刚同步来的一份不会被盖掉。
    return renamex_np(temporary.path, paths.cloudConfirmation.path, old == nil ? UInt32(RENAME_EXCL) : 0) == 0
  }

  /// 只移除仍是这些字节的那一份，不跟随链接。
  static func remove(_ data: Data, at paths: MeetingPaths) {
    guard read(at: paths) == .data(data) else { return }
    _ = unlink(paths.cloudConfirmation.path)
  }
}

/// 同步软件留下的冲突副本。这六类说明别处动过同一单的任务、批准、正文或录音。
enum SyncConflict {
  /// 文件名和样子。
  typealias Copies = [String: ConfinedFile.Shape]

  private static let mark = ".sync-conflict-"
  private static let stems = ["cloud-confirmation", "meeting", "transcript", "transcript-live", "mic", "system"]

  static func isCopy(_ name: String, of stem: String) -> Bool { name.hasPrefix(stem + mark) }

  /// 目录列不出来时返回 nil，不能当成没有副本。
  static func copies(at paths: MeetingPaths) -> Copies? {
    guard let names = try? FileManager.default.contentsOfDirectory(atPath: paths.directory.path) else { return nil }
    return names.reduce(into: [:]) { found, name in
      guard stems.contains(where: { isCopy(name, of: $0) }) else { return }
      found[name] = ConfinedFile.Shape(paths.directory.appendingPathComponent(name))
    }
  }

  /// 这份副本让原单或正文说不清：会议信息里是另一个任务号、读不出来，或同一单待核记的是别的模型；或者是正文副本。
  static func disputes(_ name: String, _ metadata: MeetingMetadata, at paths: MeetingPaths) -> Bool {
    struct Copy: Decodable {
      struct Pending: Decodable {
        let source: AudioSource
        let requestID: String
        let model: String
      }
      let postMeetingMicrophoneRequestID: String?
      let postMeetingSystemRequestID: String?
      let postMeetingPendingSubmissions: [Pending]?
    }
    if isCopy(name, of: "transcript") { return true }
    guard isCopy(name, of: "meeting") else { return false }
    guard case .data(let data) = ConfinedFile.read(paths.directory.appendingPathComponent(name), limit: 16 << 20),
      let copy = try? JSONDecoder().decode(Copy.self, from: data)
    else { return true }
    return [(copy.postMeetingMicrophoneRequestID, AudioSource.me), (copy.postMeetingSystemRequestID, .others)]
      .contains { id, source in id?.isEmpty == false && !metadata.isCurrentJob(id, source: source) }
      || copy.postMeetingPendingSubmissions?.contains { other in
        metadata.postMeetingPendingSubmissions?.contains {
          $0.source == other.source && $0.requestID == other.requestID && $0.model != other.model
        } == true
      } == true
  }
}

extension MeetingPaths {
  var cloudConfirmation: URL { directory.appendingPathComponent("cloud-confirmation.json") }
}

/// 开工前需要重新确认。与上传之后换了任务的 superseded 分开，后者只让位。
struct CloudConfirmationRequired: Error {}

extension MeetingStore {
  func hasCloudConfirmation(for metadata: MeetingMetadata, at paths: MeetingPaths) -> Bool {
    synchronized { CloudConfirmation.current(for: metadata, at: paths) != nil }
  }

  /// 等待凭证期间也可能退出。主动接管原单时，这次批准立即取代本单的上一份；免费核实不动它。
  /// 盘上不是本单的或认不出的留着，本次许可只在当次有效。
  func confirmRecovery(
    at paths: MeetingPaths, approval: CloudTranscriptionApproval
  ) throws {
    guard let language = approval.language else { return }
    try synchronized {
      let current = try read(from: paths)
      try approval.requireOriginal(in: current)
      try approval.requireUpload(language: language)
      // 对不上的记录先查原单，不把本次确认写成它的批准。
      guard !hasDisputedRecord(current, at: paths), !current.hasPendingSubmissionWithReceipt else { return }
      _ = CloudConfirmation.replace(
        CloudConfirmation.file(for: current, at: paths),
        with: CloudConfirmation(
          current, at: paths, source: .manual, decision: language,
          service: CloudConfirmation.current(for: current, at: paths)?.service),
        at: paths)
    }
  }

  /// 启动扫描排除了有原单的会议。没有权限继续上传时只解除遗留的「处理中」，不清失败原因或单号。
  func awaitConfirmation(at paths: MeetingPaths, for binding: PostMeetingRecoveryBinding) {
    try? synchronized {
      var current = try read(from: paths)
      guard PostMeetingRecoveryBinding(metadata: current) == binding, current.status == .processing else { return }
      current.status = .interrupted
      try write(current, to: paths)
    }
  }

  /// 说不清是哪一单、哪一稿：待核和任务号对不上，会议信息的冲突副本里是另一个号、读不出来，
  /// 或同号待核记的是别的模型，或正文有冲突副本。
  /// 这样的连原号都不查，取回来也会盖掉有争议的正文（转写方式票 22 第 4 行）。
  func hasDisputedRecord(_ metadata: MeetingMetadata, at paths: MeetingPaths) -> Bool {
    hasDisputedRecord(metadata, copies: SyncConflict.copies(at: paths), at: paths)
  }

  func hasDisputedRecord(_ metadata: MeetingMetadata, copies: SyncConflict.Copies?, at paths: MeetingPaths) -> Bool {
    guard !metadata.hasAmbiguousPendingSubmission, let copies else { return true }
    return copies.keys.contains { SyncConflict.disputes($0, metadata, at: paths) }
  }

  /// 这次录音还没做过会后处理，散会可以按默认方式建一单。批准或会议信息有残留、有冲突副本都不算。
  /// 混进另一场会的由各启动入口拒绝并说明原因，不在这里当成原单。
  func isFirstStop(_ metadata: MeetingMetadata, at paths: MeetingPaths) -> Bool {
    guard !metadata.hasPostMeetingTrace,
      (try? paths.cloudConfirmation.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != false,
      let names = try? FileManager.default.contentsOfDirectory(atPath: paths.directory.path)
    else { return false }
    return !names.contains {
      SyncConflict.isCopy($0, of: "meeting") || SyncConflict.isCopy($0, of: "cloud-confirmation")
    } || fileOfAnotherMeeting(at: paths) != nil
  }

  /// 散会时核对、清旧诊断、写占位和暂存在同一把锁内。不是首次散会就什么都不写，返回 false。
  func prepareFirstStop(
    at paths: MeetingPaths, expecting run: PostMeetingRecoveryRun, _ body: () throws -> Void
  ) throws -> Bool {
    try synchronized {
      let current = try read(from: paths)
      guard PostMeetingRecoveryRun(current) == run, isFirstStop(current, at: paths) else { return false }
      _ = try clearPostMeetingDiagnostics(at: paths)
      try body()
      return true
    }
  }

  /// 会后任务已经换单就抛 `superseded`，不把这一轮的失败写到别人的单上。
  func failPostMeetingProcessing(
    reason: String, cause: PostMeetingFailureCause?, at paths: MeetingPaths, ifOwner owner: PostMeetingRunOwner
  ) throws {
    try synchronized {
      guard owner.stillOwns(try read(from: paths)) else { throw PostMeetingRecoveryError.superseded }
      _ = try failPostMeetingProcessing(reason: reason, cause: cause, at: paths, ifCurrentRun: owner.run)
    }
  }

  /// 在写入请求号之前核对旧身份。两份文件之间中断只会让自动恢复停下来。
  func updateCloudJob(
    at paths: MeetingPaths, service: String?? = nil, _ change: (inout MeetingMetadata) throws -> Void
  ) throws -> MeetingMetadata {
    try synchronized {
      var current = try read(from: paths)
      let file = CloudConfirmation.file(for: current, at: paths)
      try change(&current)
      try write(current, to: paths)
      if case .own(let record, let data) = file, PostMeetingRunClaim.ownsApproval(data),
        let next = record.following(current, service: service)
      {
        let saved = CloudConfirmation.replace(file, with: next, at: paths)
        PostMeetingRunClaim.writing?.approved(saved, at: paths)
      }
      return current
    }
  }

  /// 任务结束、放弃或换代：只移除本单的批准。`metadata` 是写盘前的会议信息。
  func endCloudConfirmation(of metadata: MeetingMetadata, at paths: MeetingPaths) {
    guard case .own(_, let data) = CloudConfirmation.file(for: metadata, at: paths),
      PostMeetingRunClaim.ownsApproval(data)
    else { return }
    CloudConfirmation.remove(data, at: paths)
    PostMeetingRunClaim.writing?.approved(nil, at: paths)
  }
}
