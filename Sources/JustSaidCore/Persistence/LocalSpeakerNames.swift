import Foundation
import os
import Synchronization

/// Never encode a presentation snapshot back into a meeting or pass it to a provider.
package struct LocalSpeakerNames: Codable, Sendable {
  package enum Correction: Codable, Equatable, Sendable {
    case label(String), text(String), profile(UUID), cleared
  }

  package struct Automatic: Codable, Equatable, Sendable {
    package let profileID: UUID
    package let source: String
    package let generation: Int
    package let modelVersion: String

    package init(profileID: UUID, source: String, generation: Int, modelVersion: String) {
      self.profileID = profileID
      self.source = source
      self.generation = generation
      self.modelVersion = modelVersion
    }
  }

  /// 自动署名的来源：会中写上的。散会后核对时默认留着。
  static let duringMeeting = "during-meeting"

  // Empty values suppress legacy names and future automatic assignments.
  package private(set) var names: [String: String] = [:]
  package private(set) var corrections: [String: Correction] = [:]
  package var dismissed: [String] = []
  var suggestions: SpeakerSuggestionsSidecar?
  // 以前采纳声音建议时，本人连着档案编号存在这里。算用户标的，下次改到时转过去；键留着，旧版 App 没有它读不了文件。
  private var selfBindings: [String: UUID] = [:]
  package var automaticLabels: [String: Automatic] = [:]
  package var automaticLines: [String: Automatic] = [:]

  // Optional backing keeps files written before voice recognition readable.
  private var labelRejections: [String: Set<UUID>]?
  private var lineRejections: [String: Set<UUID>]?
  private var markedSelf: Set<String>?
  private var markedNotSelf: Set<String>?
  /// 声音像你、还没问出结果的编号。只记编号，没有分数。要不要问出来看 `canAskIfMe`。
  package internal(set) var selfQuestion: String?
  package var rejectedLabels: [String: Set<UUID>] {
    get { labelRejections ?? [:] }
    set { labelRejections = newValue.isEmpty ? nil : newValue }
  }
  package var rejectedLines: [String: Set<UUID>] {
    get { lineRejections ?? [:] }
    set { lineRejections = newValue.isEmpty ? nil : newValue }
  }

  // 从名册选的。字照旧写进 `names` 和 `corrections`，旧版读得到；这里只记是哪个人，改名时跟着变。
  private var labelPeople: [String: UUID]?
  private var linePeople: [String: UUID]?
  package private(set) var pickedLabels: [String: UUID] {
    get { labelPeople ?? [:] }
    set { labelPeople = newValue.isEmpty ? nil : newValue }
  }
  package private(set) var pickedLines: [String: UUID] {
    get { linePeople ?? [:] }
    set { linePeople = newValue.isEmpty ? nil : newValue }
  }

  /// 昵称只从这里改。没有 `person` 就是手打的，原来跟着谁一并断开。
  package mutating func setName(_ name: String?, for label: String, person: UUID? = nil) {
    names[label] = name
    pickedLabels[label] = name?.isEmpty == false ? person : nil
  }

  /// 单句更正只从这里改。只有写成字的才能跟着人。
  package mutating func setCorrection(_ correction: Correction?, for line: String, person: UUID? = nil) {
    corrections[line] = correction
    if case .text = correction { pickedLines[line] = person } else { pickedLines[line] = nil }
  }

  /// 选过他的都改成手打的 `name`。
  fileprivate mutating func keepPicked(of id: UUID, as name: String) -> Bool {
    let labels = pickedLabels.filter { $0.value == id }.keys, lines = pickedLines.filter { $0.value == id }.keys
    for label in labels { setName(name, for: label) }
    for line in lines { setCorrection(.text(name), for: line) }
    return !labels.isEmpty || !lines.isEmpty
  }

  /// 用户点过「这是我」的编号。和登记过的声音无关，忘记声音时留着。
  package private(set) var selfLabels: Set<String> {
    get { (markedSelf ?? []).union(selfBindings.keys) }
    set {
      selfBindings = [:]
      markedSelf = newValue.isEmpty ? nil : newValue
    }
  }
  /// 用户点过「不是我」的编号，不再问，也不再自动写「我」。
  package private(set) var notSelfLabels: Set<String> {
    get { markedNotSelf ?? [] }
    set { markedNotSelf = newValue.isEmpty ? nil : newValue }
  }

  mutating func markSelf(_ label: String) {
    selfLabels.insert(label)
    notSelfLabels.remove(label)
    setName(nil, for: label)
    if selfQuestion == label { selfQuestion = nil }
  }

  mutating func unmarkSelf(_ label: String) {
    if isMe(label) { selfLabels.remove(label) }
  }

  /// `lines` 是这个编号的各句。自动写上的名字一起撤掉，不然改回编号后又冒出来。
  mutating func markNotSelf(_ label: String, lines: [String]) {
    unmarkSelf(label)
    notSelfLabels.insert(label)
    if selfQuestion == label { selfQuestion = nil }
    automaticLabels[label] = nil
    for line in lines { automaticLines[line] = nil }
  }

  package func isMe(_ label: String) -> Bool {
    markedSelf?.contains(label) == true || selfBindings[label] != nil
  }

  /// 现在还能不能问「是你吗」。标过「我」、说过不是、给它填过昵称或整个排除的，都不问。
  func canAskIfMe(_ label: String, metadata: MeetingMetadata) -> Bool {
    selfLabels.isEmpty && !notSelfLabels.contains(label) && names[label] == nil
      && metadata.speakerNames?[label] == nil && !ExclusionPolicy(metadata: metadata).isExcluded(speakerLabel: label)
  }

  /// 这句是不是「我」，只在这里判断。只有两种来源：标过的编号，和在单句菜单里选了「我」的句子。
  /// 手填的「我」字只是昵称，自动写上的「我」只管显示，都不算。稿子里本来就写着「我」的不用判断。
  func isMe(_ line: TranscriptSpeechLine, correction: Correction?) -> Bool {
    switch correction {
    case .label(let target): target == TranscriptSpeakerNaming.selfSpeakerLabel || isMe(target)
    case .text, .profile: false
    case .cleared, nil: isMe(line.originalSpeaker)
    }
  }

  /// 这句的更正。以前写在 `meeting.json` 里的，和稿子里某个标签一样才算选了那个人。
  private func correction(
    for line: TranscriptSpeechLine, legacy: [String: String], labels: Set<String>
  ) -> Correction? {
    if let correction = corrections[line.overrideKey] { return correction }
    return legacy[line.overrideKey].map { labels.contains($0) ? .label($0) : .text($0) }
  }

  /// 发给模型时说话人写「我」的句子，和它们在库里的依据。
  func linesOfMe(in transcript: String, legacy: [String: String]) -> (mine: Set<String>, recorded: Set<String>) {
    guard !selfLabels.isEmpty || !corrections.isEmpty || !legacy.isEmpty else { return ([], []) }
    let lines = TranscriptSpeakerNaming.rows(in: transcript).compactMap { row -> TranscriptSpeechLine? in
      if case .speech(let line) = row { return line }
      return nil
    }
    let labels = Set(lines.map(\.originalSpeaker))
    var mine: Set<String> = [], recorded: Set<String> = []
    for line in lines {
      let correction = correction(for: line, legacy: legacy, labels: labels)
      if isMe(line, correction: correction) { mine.insert(line.overrideKey) }
      if recordsMe(line, correction: correction) { recorded.insert(line.overrideKey) }
    }
    return (mine, recorded)
  }

  /// 出站前另核一遍，故意不经过 `isMe`：直接在库里找用户标的编号，或选了「我」的单句。
  /// 说过「不是我」的编号不算，两边都记着就是库坏了。
  /// 不独立的一段：这句的更正和 `isMe` 一样来自 `correction(for:legacy:labels:)`。旧的单句更正要是在那里被错认成
  /// 选中的标签，两边会一起错，这一遍拦不住。
  private func recordsMe(_ line: TranscriptSpeechLine, correction: Correction?) -> Bool {
    let speaker: String
    switch correction {
    case .text, .profile: return false
    case .label(let target): speaker = target
    case .cleared, nil: speaker = line.originalSpeaker
    }
    return speaker == TranscriptSpeakerNaming.selfSpeakerLabel
      || (selfLabels.contains(speaker) && !notSelfLabels.contains(speaker))
  }

  private var allProfileIDs: Set<UUID> {
    var result = Set(automaticLabels.values.map(\.profileID))
    result.formUnion(automaticLines.values.map(\.profileID))
    for case .profile(let id) in corrections.values { result.insert(id) }
    for ids in rejectedLabels.values { result.formUnion(ids) }
    for ids in rejectedLines.values { result.formUnion(ids) }
    return result
  }

  /// 名字会跟着这个人变。「不是某某」的记录不算。
  func follows(_ id: UUID) -> Bool {
    automaticLabels.values.contains { $0.profileID == id } || automaticLines.values.contains { $0.profileID == id }
      || corrections.values.contains(.profile(id)) || pickedLabels.values.contains(id) || pickedLines.values.contains(id)
  }

  fileprivate mutating func forget(_ selection: Set<UUID>?) -> Bool {
    // 旧的本人绑定先转成用户标的，再忘记：「我」是用户认的，不跟着声音走。
    let converted = !selfBindings.isEmpty
    if converted { selfLabels = selfLabels }
    // 档案库损坏时无法枚举 ID，明确全清以署名库自身记录为准。
    let ids = selection ?? allProfileIDs
    let before = self
    automaticLabels = automaticLabels.filter { !ids.contains($0.value.profileID) }
    automaticLines = automaticLines.filter { !ids.contains($0.value.profileID) }
    for (key, correction) in corrections {
      if case .profile(let id) = correction, ids.contains(id) { setCorrection(.cleared, for: key) }
    }
    rejectedLabels = rejectedLabels.mapValues { $0.subtracting(ids) }.filter { !$0.value.isEmpty }
    rejectedLines = rejectedLines.mapValues { $0.subtracting(ids) }.filter { !$0.value.isEmpty }
    return converted || before.automaticLabels != automaticLabels
      || before.automaticLines != automaticLines || before.corrections != corrections
      || before.rejectedLabels != rejectedLabels || before.rejectedLines != rejectedLines
  }

  private enum Identity: Equatable {
    case me, label(String), profile(UUID), unknown
  }

  func presentation(_ metadata: MeetingMetadata, transcript: String,
    profileName: (UUID) -> String? = MeetingPaths.profileName
  ) -> (metadata: MeetingMetadata, references: [String: String]) {
    var result = metadata
    var display = metadata.speakerNames ?? [:]
    var overrides: [String: String] = [:]
    var dismissedNames = metadata.dismissedSpeakerSuggestions ?? []
    for value in dismissed where !dismissedNames.contains(value) { dismissedNames.append(value) }
    result.dismissedSpeakerSuggestions = dismissedNames.isEmpty ? nil : dismissedNames
    for (label, assignment) in automaticLabels {
      if let value = profileName(assignment.profileID) { display[label] = value }
    }
    // 从名册选的用他现在的名字，查不到就用存着的字。
    for (label, value) in names {
      display[label] = value.isEmpty ? nil : pickedLabels[label].flatMap(profileName) ?? value
    }
    for label in selfLabels { display[label] = TranscriptSpeakerNaming.selfSpeakerLabel }
    result.speakerNames = display.isEmpty ? nil : display
    let legacy = metadata.speakerOverrides ?? [:]
    guard !legacy.isEmpty || !corrections.isEmpty || !automaticLines.isEmpty else { return (result, display) }
    var identities = [String: Identity]()
    var pickedNames = [UUID: String]()
    func record(_ identity: Identity, for label: String) {
      if let prior = identities[label], prior != identity { identities[label] = .unknown }
      else { identities[label] = identity }
    }
    let rows = TranscriptSpeakerNaming.rows(in: transcript)
    let labels = Set(rows.compactMap { row -> String? in
      if case .speech(let line) = row { return line.originalSpeaker }
      return nil
    })
    for case .speech(let line) in rows {
      let key = line.overrideKey
      let label = line.originalSpeaker
      let correction = correction(for: line, legacy: legacy, labels: labels)
      let isMe = isMe(line, correction: correction)
      let identity: Identity
      switch correction {
      case .label where isMe:
        overrides[key] = TranscriptSpeakerNaming.selfSpeakerLabel
        identity = .me
      case .label(let target):
        overrides[key] = display[target] ?? target
        identity = .label(target)
        // A reference may already use the selected number. Never follow a second correction.
        record(identity, for: target)
      case .text(let text):
        if let id = pickedLines[key] {
          let name = profileName(id) ?? text
          overrides[key] = name
          pickedNames[id] = name
          identity = .profile(id)
        } else {
          overrides[key] = text
          identity = .unknown
        }
      case .profile(let id):
        overrides[key] = profileName(id) ?? label
        identity = .profile(id)
      case .cleared, nil:
        if isMe {
          identity = .me
        } else if names[label] == nil, let assignment = automaticLines[key] ?? automaticLabels[label] {
          if automaticLines[key] != nil { overrides[key] = profileName(assignment.profileID) ?? label }
          identity = .profile(assignment.profileID)
        } else { identity = .label(label) }
      }
      // Same text does not imply same identity. A free-form correction is never a reference.
      record(identity, for: label)
    }
    result.speakerOverrides = overrides.isEmpty ? nil : overrides
    let references: [String: String] = identities.compactMapValues {
      switch $0 {
      case .me: return TranscriptSpeakerNaming.selfSpeakerLabel
      case .label(let label): return display[label]
      case .profile(let id): return pickedNames[id] ?? profileName(id)
      case .unknown: return nil
      }
    }
    return (result, references)
  }
}

extension MeetingPaths {
  // Verification programs bind a private location at startup, before creating any tasks.
  // The ordinary app never interprets verification environment variables.
  private struct Binding: Sendable {
    var directory: @Sendable () -> URL
    var transcription: @Sendable () -> URL
    var roster: @Sendable () -> URL
    var didWrite: (@Sendable (UUID, String, String) -> Void)?
  }

  private static let binding = Mutex(Binding(directory: {
    URL.applicationSupportDirectory.appendingPathComponent("JustSaid/LocalNames")
  }, transcription: {
    URL.applicationSupportDirectory.appendingPathComponent("JustSaid/LocalTranscription")
  }, roster: {
    URL.applicationSupportDirectory.appendingPathComponent("JustSaid/Roster/roster.json")
  }))

  /// 本机转写的账本和暂存、名册一起隔离，放在这个目录里面。
  package static func isolateLocalNames(
    directory: @escaping @Sendable () -> URL,
    didWrite: (@Sendable (UUID, String, String) -> Void)? = nil
  ) {
    binding.withLock {
      $0 = Binding(
        directory: directory, transcription: { directory().appendingPathComponent("LocalTranscription") },
        roster: { directory().appendingPathComponent("Roster/roster.json") }, didWrite: didWrite)
    }
  }

  private static let resolver = Mutex<@Sendable (UUID) -> String?>({ _ in nil })

  package static func setProfileNameResolver(_ resolve: @escaping @Sendable (UUID) -> String?) {
    resolver.withLock { $0 = resolve }
  }

  static var profileName: @Sendable (UUID) -> String? { resolver.withLock { $0 } }

  fileprivate static var namesDirectory: URL { binding.withLock { $0.directory }() }

  static var localTranscriptionDirectory: URL { binding.withLock { $0.transcription }() }

  static var rosterFile: URL { binding.withLock { $0.roster }() }

  package static func localNamesFile(meetingID: UUID) -> URL {
    let key = MinutesFingerprint.hex(of: Data(meetingID.uuidString.utf8))
    return namesDirectory.appendingPathComponent(key + ".json")
  }

  fileprivate static func recordWrite(id: UUID, fingerprint: String, bytes: Data) {
    if let notify = binding.withLock({ $0.didWrite }) {
      notify(id, fingerprint, MinutesFingerprint.hex(of: bytes))
    }
  }

  package static func verifyLocalNamesWrite(id: UUID, fingerprint: String, directory: URL) throws -> String {
    let url = localNamesFile(meetingID: id)
    guard url.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path,
      try LocalNamingLibrary.read(url).meetings[id.uuidString]?[fingerprint] != nil
    else { throw LocalNamingLibrary.Failure.unavailable }
    return url.lastPathComponent
  }
}

// One file per meeting ID. Fingerprints select the exact published transcript.
private struct LocalNamingLibrary: Codable {
  // 与稿件指纹分开。保存会中的手填、拒绝，和自动写上的名字（只有档案编号）。
  static let liveKey = "live-pending-v1"
  var version = 1
  var meetings: [String: [String: LocalSpeakerNames]] = [:]

  enum Failure: LocalizedError {
    case unavailable
    var errorDescription: String? { "本机昵称库无法读取，暂时不能保存昵称或更正。" }
  }

  static func read(_ url: URL) throws -> Self {
    do {
      guard (try url.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink != true
      else { throw Failure.unavailable }
      let library = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
      guard library.version == 1 else { throw Failure.unavailable }
      return library
    } catch CocoaError.fileReadNoSuchFile {
      return Self()
    } catch {
      throw Failure.unavailable
    }
  }

  /// 读路径在副本上合并，写路径在同一次原子保存中消费。仅本场速记稿可接收。
  @discardableResult
  mutating func takeLiveCorrections(id: String, fingerprint: String) -> Bool {
    guard let pending = meetings[id]?.removeValue(forKey: LocalNamingLibrary.liveKey) else { return false }
    var entry = meetings[id]?[fingerprint] ?? LocalSpeakerNames()
    for (label, name) in pending.names where entry.names[label] == nil && !entry.isMe(label) {
      entry.setName(name, for: label, person: pending.pickedLabels[label])
      entry.automaticLabels[label] = nil
    }
    for (label, ids) in pending.rejectedLabels {
      entry.rejectedLabels[label, default: []].formUnion(ids)
      if let hit = entry.automaticLabels[label], ids.contains(hit.profileID) { entry.automaticLabels[label] = nil }
    }
    // 会中写上的名字跟着到这份稿子，核对之前就看得到。人工的和已经核对过的优先。
    for (label, assignment) in pending.automaticLabels
    where entry.automaticLabels[label] == nil && entry.names[label] == nil && !entry.isMe(label)
      && entry.rejectedLabels[label]?.contains(assignment.profileID) != true {
      entry.automaticLabels[label] = assignment
    }
    meetings[id]?[fingerprint] = entry
    return true
  }

  mutating func entry(for snapshot: MeetingTranscriptSnapshot, fingerprint: String) -> LocalSpeakerNames {
    let id = snapshot.metadata.id.uuidString
    if snapshot.verifiedSource == .liveTranscript, snapshot.metadata.importedRecording != true {
      takeLiveCorrections(id: id, fingerprint: fingerprint)
    }
    return meetings[id]?[fingerprint] ?? LocalSpeakerNames()
  }

  func save(_ url: URL) throws -> Data { try Self.save(self, url) }

  static func save(_ value: some Encodable, _ url: URL) throws -> Data { try LocalStateFile.save(value, url) }
}

/// 只在本机的小文件：跨进程的写锁，先写临时文件再改名，只给本人读写。
enum LocalStateFile {
  // A root lock alone cannot serialize two stores after a move. Lock the stable
  // directory across read/modify/rename, including other processes using the same library.
  static func withWriteLock<T>(_ directory: URL, _ body: () throws -> T) throws -> T {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { throw LocalNamingLibrary.Failure.unavailable }
    defer { close(fd) }
    guard flock(fd, LOCK_EX) == 0 else { throw LocalNamingLibrary.Failure.unavailable }
    defer { flock(fd, LOCK_UN) }
    return try body()
  }

  /// `check` 拿到写好的临时文件，抛错就不换文件。
  static func save(_ value: some Encodable, _ url: URL, check: (URL) throws -> Void = { _ in }) throws -> Data {
    let directory = url.deletingLastPathComponent()
    let manager = FileManager.default
    let temp = directory.appendingPathComponent(UUID().uuidString)
    defer { try? manager.removeItem(at: temp) }
    let bytes = try JSONEncoder().encode(value)
    try bytes.write(to: temp, options: .withoutOverwriting)
    try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temp.path)
    try check(temp)
    guard rename(temp.path, url.path) == 0 else { throw POSIXError(.EIO) }
    return bytes
  }
}

extension MeetingStore {
  private func withNamingWriteLock<T>(_ directory: URL, _ body: () throws -> T) throws -> T {
    try LocalStateFile.withWriteLock(directory, body)
  }

  func removeLocalNames(for id: UUID) throws {
    let url = MeetingPaths.localNamesFile(meetingID: id)
    guard FileManager.default.fileExists(atPath: url.path) else { return }
    try withNamingWriteLock(url.deletingLastPathComponent()) {
      let library = try LocalNamingLibrary.read(url)
      guard library.meetings.count == 1, library.meetings[id.uuidString] != nil else { return }
      try FileManager.default.removeItem(at: url)
    }
  }

  /// 散会后还欠的声音核对，按会议编号记。昵称和声纹档案都只在本机，所以它也只在本机：
  /// 写进会同步的 meeting.json，几小时后再改会和另一台的手改撞成冲突副本。
  /// 不用 json 扩展名，清除档案绑定时会把这个目录里的 json 都当署名库读。读坏了当没有，丢的只是这次补核。
  package func voiceprintReviews() -> [String: VoiceprintReviewDebt] {
    guard let data = try? Data(contentsOf: Self.voiceprintReviewsFile) else { return [:] }
    return (try? JSONDecoder().decode([String: VoiceprintReviewDebt].self, from: data)) ?? [:]
  }

  func editVoiceprintReviews(_ edit: (inout [String: VoiceprintReviewDebt]) throws -> Void) throws {
    let url = Self.voiceprintReviewsFile
    try withNamingWriteLock(url.deletingLastPathComponent()) {
      let before = voiceprintReviews()
      var after = before
      try edit(&after)
      if after != before { _ = try LocalNamingLibrary.save(after, url) }
    }
  }

  private static var voiceprintReviewsFile: URL {
    MeetingPaths.namesDirectory.appendingPathComponent("pending-voiceprint-reviews")
  }

  func saveLiveCorrection(at paths: MeetingPaths, meetingID: UUID, label: String,
    nickname: String?, person: UUID? = nil, rejected: UUID?
  ) throws {
    try synchronized {
      let raw = try readTranscriptSnapshot(at: paths)
      guard raw.metadata.id == meetingID, raw.metadata.importedRecording != true,
        raw.verifiedSource == .noTranscript || raw.verifiedSource == .liveTranscript
      else { throw MeetingStoreError.transcriptChanged }
      let url = MeetingPaths.localNamesFile(meetingID: meetingID)
      let key = raw.transcriptFingerprint ?? LocalNamingLibrary.liveKey
      try withNamingWriteLock(url.deletingLastPathComponent()) {
        var library = try LocalNamingLibrary.read(url)
        var entry = library.meetings[meetingID.uuidString]?[key] ?? LocalSpeakerNames()
        if let nickname {
          entry.setName(nickname, for: label, person: person)
          entry.automaticLabels[label] = nil
        }
        if let rejected {
          entry.rejectedLabels[label, default: []].insert(rejected)
          if entry.automaticLabels[label]?.profileID == rejected { entry.automaticLabels[label] = nil }
        }
        for case .speech(let row) in TranscriptSpeakerNaming.rows(in: raw.transcript ?? "")
          where row.originalSpeaker == label {
          if nickname != nil || entry.automaticLines[row.overrideKey]?.profileID == rejected {
            entry.automaticLines[row.overrideKey] = nil
          }
        }
        library.meetings[meetingID.uuidString, default: [:]][key] = entry
        _ = try library.save(url)
      }
    }
  }

  /// 只在还没有转写时写，发布以后由散会后那次核对接手。
  func saveLiveNames(at paths: MeetingPaths, meetingID: UUID, labels: [String: LocalSpeakerNames.Automatic],
    roster: Roster? = nil) throws {
    try synchronized {
      let raw = try readTranscriptSnapshot(at: paths)
      guard raw.metadata.id == meetingID, raw.metadata.importedRecording != true, raw.verifiedSource == .noTranscript
      else { throw MeetingStoreError.transcriptChanged }
      let url = MeetingPaths.localNamesFile(meetingID: meetingID)
      try withNamingWriteLock(url.deletingLastPathComponent()) {
        var library = try LocalNamingLibrary.read(url)
        var entry = library.meetings[meetingID.uuidString]?[LocalNamingLibrary.liveKey] ?? LocalSpeakerNames()
        entry.automaticLabels = labels.filter {
          let rejected = entry.rejectedLabels[$0.key] ?? []
          let id = $0.value.profileID
          return entry.names[$0.key] == nil && !(roster?.rejects(rejected, candidate: id) ?? rejected.contains(id))
        }
        library.meetings[meetingID.uuidString, default: [:]][LocalNamingLibrary.liveKey] = entry
        _ = try library.save(url)
      }
    }
  }

  /// 调用方持有会议锁。只给同一场的速记稿接收一次，重放不覆盖发布后的手工编辑。
  func bindLiveCorrections(meetingID: UUID, fingerprint: String) throws {
    let url = MeetingPaths.localNamesFile(meetingID: meetingID)
    guard FileManager.default.fileExists(atPath: url.path) else { return }
    try withNamingWriteLock(url.deletingLastPathComponent()) {
      var library = try LocalNamingLibrary.read(url)
      let id = meetingID.uuidString
      guard library.takeLiveCorrections(id: id, fingerprint: fingerprint) else { return }
      let bytes = try library.save(url)
      MeetingPaths.recordWrite(id: meetingID, fingerprint: fingerprint, bytes: bytes)
    }
  }

  func manualEdits(in snapshot: MeetingTranscriptSnapshot) throws -> LocalSpeakerNames {
    var library = try LocalNamingLibrary.read(MeetingPaths.localNamesFile(meetingID: snapshot.metadata.id))
    return library.entry(for: snapshot, fingerprint: snapshot.transcriptFingerprint ?? LocalNamingLibrary.liveKey)
  }

  package func readLocalNames(at paths: MeetingPaths, expectedMeetingID: UUID,
    expectedFingerprint: String
  ) throws -> LocalSpeakerNames {
    try synchronized {
      let snapshot = try readTranscriptSnapshot(at: paths)
      guard snapshot.metadata.id == expectedMeetingID, snapshot.transcriptFingerprint == expectedFingerprint
      else { throw MeetingStoreError.transcriptChanged }
      return try manualEdits(in: snapshot)
    }
  }

  package func editLocalNames(at paths: MeetingPaths, expectedMeetingID: UUID, expectedFingerprint: String,
    _ edit: (inout LocalSpeakerNames) throws -> Void
  ) throws {
    _ = try updateLocalNames(at: paths, expected: expectedFingerprint, meetingID: expectedMeetingID, edit)
  }

  package func removeProfileBindings(_ ids: Set<UUID>?) throws {
    guard ids?.isEmpty != true else { return }
    try Self.editEveryLocalName { $0.forget(ids) }
  }

  /// 删人的第一步：选过他的编号和单句改成手打的 `name`，断开和他的联系。跑几遍结果一样。
  package func keepPickedNames(of id: UUID, as name: String) throws {
    try Self.editEveryLocalName { $0.keepPicked(of: id, as: name) }
  }

  /// 忘记或重录本人的声音以后，没回答的都撤掉。看着的那场会跟着重读。
  static func withdrawSelfQuestions() throws {
    let changed = try editEveryLocalName(skippingUnreadable: true) {
      defer { $0.selfQuestion = nil }
      return $0.selfQuestion != nil
    }
    for id in changed { NotificationCenter.default.post(name: VoiceprintStore.assignmentsChanged, object: id) }
  }

  /// 每场会、每份稿子的昵称都过一遍，`edit` 说改了的才存。返回改过的会议。
  @discardableResult
  private static func editEveryLocalName(
    skippingUnreadable: Bool = false, _ edit: (inout LocalSpeakerNames) -> Bool
  ) throws -> [UUID] {
    let directory = MeetingPaths.namesDirectory
    var meetings: [UUID] = []
    try LocalStateFile.withWriteLock(directory) {
      for file in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        where file.pathExtension == "json" {
        var library: LocalNamingLibrary
        do {
          library = try LocalNamingLibrary.read(file)
        } catch {
          guard skippingUnreadable else { throw error }
          Logger(subsystem: "com.justsaid.app", category: "VoiceprintStore")
            .warning("withdrawSelfQuestions skipped unreadable names file")
          continue
        }
        var changed = false
        for (key, versions) in library.meetings {
          for (fingerprint, var entry) in versions where edit(&entry) {
            library.meetings[key]?[fingerprint] = entry
            changed = true
          }
        }
        guard changed else { continue }
        _ = try library.save(file)
        meetings += library.meetings.keys.compactMap(UUID.init)
      }
    }
    return meetings
  }

  /// 每场会在本机昵称库里的各份记录。只读。
  func localNamesEntries() throws -> [[LocalSpeakerNames]] {
    let directory = MeetingPaths.namesDirectory
    guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
    return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
      .filter { $0.pathExtension == "json" }
      .flatMap { try LocalNamingLibrary.read($0).meetings.values.map { Array($0.values) } }
  }

  func updateLocalNames(at paths: MeetingPaths, expected: String?, meetingID: UUID? = nil,
    _ edit: (inout LocalSpeakerNames) throws -> Void
  ) throws -> MeetingMetadata {
    try synchronized {
      let snapshot = try readTranscriptSnapshot(at: paths)
      guard meetingID == nil || meetingID == snapshot.metadata.id,
        let fingerprint = snapshot.transcriptFingerprint, expected == nil || expected == fingerprint
      else { throw MeetingStoreError.transcriptChanged }
      let id = snapshot.metadata.id.uuidString
      let url = MeetingPaths.localNamesFile(meetingID: snapshot.metadata.id)
      return try withNamingWriteLock(url.deletingLastPathComponent()) {
        var library = try LocalNamingLibrary.read(url)
        var entry = library.entry(for: snapshot, fingerprint: fingerprint)
        try edit(&entry)
        library.meetings[id, default: [:]][fingerprint] = entry
        let bytes = try library.save(url)
        MeetingPaths.recordWrite(id: snapshot.metadata.id, fingerprint: fingerprint, bytes: bytes)
        return entry.presentation(snapshot.metadata, transcript: snapshot.transcript ?? "").metadata
      }
    }
  }

  package func readNamedTranscript(at paths: MeetingPaths) throws -> MeetingTranscriptSnapshot {
    try synchronized {
      var snapshot = try readTranscriptSnapshot(at: paths)
      guard let fingerprint = snapshot.transcriptFingerprint else { return snapshot }
      var library = try? LocalNamingLibrary.read(MeetingPaths.localNamesFile(meetingID: snapshot.metadata.id))
      let entry = library?.entry(for: snapshot, fingerprint: fingerprint) ?? LocalSpeakerNames()
      let presentation = entry.presentation(snapshot.metadata, transcript: snapshot.transcript ?? "")
      let legacy = snapshot.metadata.speakerOverrides ?? [:]
      let me = entry.linesOfMe(in: snapshot.transcript ?? "", legacy: legacy)
      snapshot.modelLabelsByLine = TranscriptSpeakerNaming.modelOverrideLabels(
        in: snapshot.transcript ?? "", overrides: legacy, corrections: entry.corrections, mine: me.mine)
      snapshot.recordedLinesOfMe = me.recorded
      snapshot.referenceNames = presentation.references
      snapshot.selfLabels = entry.selfLabels
      snapshot.selfQuestion = entry.selfQuestion.flatMap {
        entry.canAskIfMe($0, metadata: snapshot.metadata) ? $0 : nil
      }
      snapshot.pickedLabels = entry.pickedLabels
      snapshot.recognizedSpeakers = entry.recognizedSpeakers(
        transcript: snapshot.transcript ?? "", display: presentation.metadata)
      snapshot.metadata = presentation.metadata
      snapshot.localSuggestions = entry.suggestions
      snapshot.localNamesUnavailable = library == nil
      return snapshot
    }
  }
}

extension MeetingTranscriptSnapshot {
  package func renderSpeakerReferences(_ text: String) -> String {
    Self.renderSpeakerReferences(text, names: referenceNames)
  }

  package static func renderSpeakerReferences(_ text: String, names: [String: String]) -> String {
    renderSpeakerReferences([text], names: names)[0]
  }

  /// 同一句被样式切成几段时一起换，段数不变。
  /// 换成昵称后，两头都是中文时去掉夹在中间的空格；写编号的和两个标记之间的空格不动。
  package static func renderSpeakerReferences(_ parts: [String], names: [String: String]) -> [String] {
    guard parts.contains(where: { $0.contains("{{") }) else { return parts }
    let text = parts.joined()
    var edits: [(range: Range<String.Index>, replacement: String)] = []
    for match in text.matches(of: /\{\{(发言人 [1-9][0-9]*)\}\}/) {
      let label = String(match.1)
      guard let name = names[label] else {
        edits.append((match.range, label))
        continue
      }
      let before = text[..<match.range.lowerBound]
      let head = before.reversed().prefix { $0 == " " }.count
      if head > 0, isChinese(name.first), isChinese(before.dropLast(head).last) {
        edits.append((text.index(match.range.lowerBound, offsetBy: -head)..<match.range.lowerBound, ""))
      }
      edits.append((match.range, name))
      let after = text[match.range.upperBound...]
      let tail = after.prefix { $0 == " " }
      if !tail.isEmpty, isChinese(name.last), isChinese(after[tail.endIndex...].first) {
        edits.append((tail.startIndex..<tail.endIndex, ""))
      }
    }
    var next = edits[...]
    var start = text.startIndex
    return parts.map { part in
      let end = text.utf8.index(start, offsetBy: part.utf8.count)
      var result = ""
      while let edit = next.first, edit.range.lowerBound < end {
        if edit.range.lowerBound >= start {
          result += text[start..<edit.range.lowerBound] + edit.replacement
        }
        start = min(edit.range.upperBound, end)
        // 跨段的一处留给后面几段接着跳过。
        guard edit.range.upperBound <= end else { break }
        next.removeFirst()
      }
      result += text[start..<end]
      start = end
      return result
    }
  }

  /// 汉字或中文标点。破折号和间隔号常拿来分隔，两边的空格是有意留的，不算。
  private static func isChinese(_ character: Character?) -> Bool {
    guard let character, let scalar = character.unicodeScalars.first else { return false }
    return scalar.properties.isIdeographic || "々，。、；：？！…“”‘’「」『』（）《》〈〉【】〔〕".contains(character)
  }
}
