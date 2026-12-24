import Foundation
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
  package var names: [String: String] = [:]
  package var corrections: [String: Correction] = [:]
  package var dismissed: [String] = []
  var suggestions: SpeakerSuggestionsSidecar?
  package var selfBindings: [String: UUID] = [:]
  package var automaticLabels: [String: Automatic] = [:]
  package var automaticLines: [String: Automatic] = [:]

  // Optional backing keeps files written before voice recognition readable.
  private var labelRejections: [String: Set<UUID>]?
  private var lineRejections: [String: Set<UUID>]?
  package var rejectedLabels: [String: Set<UUID>] {
    get { labelRejections ?? [:] }
    set { labelRejections = newValue.isEmpty ? nil : newValue }
  }
  package var rejectedLines: [String: Set<UUID>] {
    get { lineRejections ?? [:] }
    set { lineRejections = newValue.isEmpty ? nil : newValue }
  }

  private var allProfileIDs: Set<UUID> {
    var result = Set(selfBindings.values)
    result.formUnion(automaticLabels.values.map(\.profileID))
    result.formUnion(automaticLines.values.map(\.profileID))
    for case .profile(let id) in corrections.values { result.insert(id) }
    for ids in rejectedLabels.values { result.formUnion(ids) }
    for ids in rejectedLines.values { result.formUnion(ids) }
    return result
  }

  fileprivate mutating func forget(_ selection: Set<UUID>?) -> Bool {
    // 档案库损坏时无法枚举 ID，明确全清以署名库自身记录为准。
    let ids = selection ?? allProfileIDs
    let before = self
    selfBindings = selfBindings.filter { !ids.contains($0.value) }
    automaticLabels = automaticLabels.filter { !ids.contains($0.value.profileID) }
    automaticLines = automaticLines.filter { !ids.contains($0.value.profileID) }
    for (key, correction) in corrections {
      if case .profile(let id) = correction, ids.contains(id) { corrections[key] = .cleared }
    }
    rejectedLabels = rejectedLabels.mapValues { $0.subtracting(ids) }.filter { !$0.value.isEmpty }
    rejectedLines = rejectedLines.mapValues { $0.subtracting(ids) }.filter { !$0.value.isEmpty }
    return before.selfBindings != selfBindings || before.automaticLabels != automaticLabels
      || before.automaticLines != automaticLines || before.corrections != corrections
      || before.rejectedLabels != rejectedLabels || before.rejectedLines != rejectedLines
  }

  private enum Identity: Equatable {
    case label(String), profile(UUID), unknown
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
    for (label, _) in selfBindings { display[label] = TranscriptSpeakerNaming.selfSpeakerLabel }
    for (label, value) in names { display[label] = value.isEmpty ? nil : value }
    result.speakerNames = display.isEmpty ? nil : display
    let legacy = metadata.speakerOverrides ?? [:]
    guard !legacy.isEmpty || !corrections.isEmpty || !automaticLines.isEmpty else { return (result, display) }
    var identities = [String: Identity]()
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
      var correction = corrections[key]
      if correction == nil, let old = legacy[key] {
        correction = labels.contains(old) ? .label(old) : .text(old)
      }
      let identity: Identity
      switch correction {
      case .label(let target):
        overrides[key] = display[target] ?? target
        identity = .label(target)
        // A reference may already use the selected number. Never follow a second correction.
        record(identity, for: target)
      case .text(let text):
        overrides[key] = text
        identity = .unknown
      case .profile(let id):
        overrides[key] = profileName(id) ?? label
        identity = .profile(id)
      case .cleared, nil:
        if names[label] == nil, selfBindings[label] == nil,
          let assignment = automaticLines[key] ?? automaticLabels[label] {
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
      case .label(let label): return display[label]
      case .profile(let id): return profileName(id)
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
    var didWrite: (@Sendable (UUID, String, String) -> Void)?
  }

  private static let binding = Mutex(Binding(directory: {
    URL.applicationSupportDirectory.appendingPathComponent("JustSaid/LocalNames")
  }))

  package static func isolateLocalNames(
    directory: @escaping @Sendable () -> URL,
    didWrite: (@Sendable (UUID, String, String) -> Void)? = nil
  ) {
    binding.withLock { $0 = Binding(directory: directory, didWrite: didWrite) }
  }

  private static let resolver = Mutex<@Sendable (UUID) -> String?>({ _ in nil })

  package static func setProfileNameResolver(_ resolve: @escaping @Sendable (UUID) -> String?) {
    resolver.withLock { $0 = resolve }
  }

  fileprivate static var profileName: @Sendable (UUID) -> String? { resolver.withLock { $0 } }

  fileprivate static var namesDirectory: URL { binding.withLock { $0.directory }() }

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
    for (label, name) in pending.names where entry.names[label] == nil && entry.selfBindings[label] == nil {
      entry.names[label] = name
      entry.automaticLabels[label] = nil
    }
    for (label, ids) in pending.rejectedLabels {
      entry.rejectedLabels[label, default: []].formUnion(ids)
      if let hit = entry.automaticLabels[label], ids.contains(hit.profileID) { entry.automaticLabels[label] = nil }
    }
    // 会中写上的名字跟着到这份稿子，核对之前就看得到。人工的和已经核对过的优先。
    for (label, assignment) in pending.automaticLabels
    where entry.automaticLabels[label] == nil && entry.names[label] == nil && entry.selfBindings[label] == nil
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

  static func save(_ value: some Encodable, _ url: URL) throws -> Data {
    let directory = url.deletingLastPathComponent()
    let manager = FileManager.default
    let temp = directory.appendingPathComponent(UUID().uuidString)
    defer { try? manager.removeItem(at: temp) }
    let bytes = try JSONEncoder().encode(value)
    try bytes.write(to: temp, options: .withoutOverwriting)
    try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temp.path)
    guard rename(temp.path, url.path) == 0 else { throw POSIXError(.EIO) }
    return bytes
  }
}

extension MeetingStore {
  // A root lock alone cannot serialize two stores after a move. Lock the stable
  // directory across read/modify/rename, including other processes using the same library.
  private func withNamingWriteLock<T>(_ directory: URL, _ body: () throws -> T) throws -> T {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { throw LocalNamingLibrary.Failure.unavailable }
    defer { close(fd) }
    guard flock(fd, LOCK_EX) == 0 else { throw LocalNamingLibrary.Failure.unavailable }
    defer { flock(fd, LOCK_UN) }
    return try body()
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
    nickname: String?, rejected: UUID?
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
          entry.names[label] = nickname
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
  func saveLiveNames(at paths: MeetingPaths, meetingID: UUID, labels: [String: LocalSpeakerNames.Automatic]) throws {
    try synchronized {
      let raw = try readTranscriptSnapshot(at: paths)
      guard raw.metadata.id == meetingID, raw.metadata.importedRecording != true, raw.verifiedSource == .noTranscript
      else { throw MeetingStoreError.transcriptChanged }
      let url = MeetingPaths.localNamesFile(meetingID: meetingID)
      try withNamingWriteLock(url.deletingLastPathComponent()) {
        var library = try LocalNamingLibrary.read(url)
        var entry = library.meetings[meetingID.uuidString]?[LocalNamingLibrary.liveKey] ?? LocalSpeakerNames()
        entry.automaticLabels = labels.filter {
          entry.names[$0.key] == nil && entry.rejectedLabels[$0.key]?.contains($0.value.profileID) != true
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

  package func readLocalNames(at paths: MeetingPaths, expectedMeetingID: UUID,
    expectedFingerprint: String
  ) throws -> LocalSpeakerNames {
    try synchronized {
      let snapshot = try readTranscriptSnapshot(at: paths)
      guard snapshot.metadata.id == expectedMeetingID, snapshot.transcriptFingerprint == expectedFingerprint
      else { throw MeetingStoreError.transcriptChanged }
      var library = try LocalNamingLibrary.read(MeetingPaths.localNamesFile(meetingID: expectedMeetingID))
      return library.entry(for: snapshot, fingerprint: expectedFingerprint)
    }
  }

  package func editLocalNames(at paths: MeetingPaths, expectedMeetingID: UUID, expectedFingerprint: String,
    _ edit: (inout LocalSpeakerNames) throws -> Void
  ) throws {
    _ = try updateLocalNames(at: paths, expected: expectedFingerprint, meetingID: expectedMeetingID, edit)
  }

  package func removeProfileBindings(_ ids: Set<UUID>?) throws {
    guard ids?.isEmpty != true else { return }
    let directory = MeetingPaths.namesDirectory
    try withNamingWriteLock(directory) {
      for file in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        where file.pathExtension == "json" {
        var library = try LocalNamingLibrary.read(file)
        var changed = false
        for (key, versions) in library.meetings {
          for (fingerprint, var entry) in versions where entry.forget(ids) {
            library.meetings[key]?[fingerprint] = entry
            changed = true
          }
        }
        if changed { _ = try library.save(file) }
      }
    }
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
      snapshot.modelLabelsByLine = TranscriptSpeakerNaming.modelOverrideLabels(
        in: snapshot.transcript ?? "", overrides: snapshot.metadata.speakerOverrides ?? [:],
        corrections: entry.corrections)
      snapshot.referenceNames = presentation.references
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
