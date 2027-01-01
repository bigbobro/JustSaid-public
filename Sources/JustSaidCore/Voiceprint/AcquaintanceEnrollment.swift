import Foundation

extension VoiceprintExtractor {
  package static func installed() throws -> VoiceprintExtractor {
    try VoiceprintExtractor(modelsRoot: LocalModelAssetManager.defaultModelsRoot(),
      catalog: LocalModelAssetCatalogLoader.loadFromBundle(.main).get())
  }

  /// 只看文件在不在，不校验也不加载。
  static func isInstalled() -> Bool {
    let assets = (try? LocalModelAssetCatalogLoader.loadFromBundle(.main).get())?
      .assets(forCapabilityID: LocalModelKnownIDs.voiceprint) ?? []
    let root = LocalModelAssetManager.defaultModelsRoot()
    return !assets.isEmpty && assets.flatMap(\.installedFiles).allSatisfy {
      FileManager.default.fileExists(atPath: root.appendingPathComponent($0.path).path)
    }
  }
}

/// 用户勾选后冻结本次试听的来源。只允许从核对过的本机编号登记。
package struct AcquaintanceEnrollment: Sendable {
  package let paths: MeetingPaths
  package let meetingID: UUID
  package let fingerprint: String
  package let label: String
  /// 这个编号来自哪一路。试听、挑段和登记都到这一路取声音。
  let track: AudioSource
  package var file: URL { paths.audio(of: track) }
  var reference: URL? { ForwardAudio.reference(for: track, in: paths.audio) }
  /// 挑段之前是候选，按先听哪段排好；挑段之后就是给用户听、也真拿来登记的那几段。
  package private(set) var ranges: [Range<Double>]
  package let date: Date
  let timelineURL: URL
  let inputs: LocalTranscriptInputs.Fingerprint
  let generation: Int
  let audio: LocalOfflineAudio
  let scope: EnrollmentScope?
  let lineIndices: [Range<Double>: Int]
  /// 取样时避开的混句。多一句或少一句，这一份就作废。
  let mixed: Set<String>

  /// 为什么记不住这个声音。
  package enum Refusal: Error, Sendable {
    /// 没有一段话够长。
    case noLongSpeech
    /// 每一段都和电脑里的声音重叠。
    case referenceOverlap
    /// 有够长的，但不清楚，或一段里前后不像同一个人。听了几段。
    case unclear(heard: Int)
    /// 过了质检的几段代表不了这个编号，别处听着像另外的人。听了几段，其中几段能用。
    case mixed(heard: Int, usable: Int)
  }

  @concurrent package static func prepare(
    paths: MeetingPaths, meetingID: UUID, fingerprint: String, label: String,
    meetings: MeetingStore, snapshot: VoiceprintSnapshot
  ) async throws -> Self {
    try await prepare(paths: paths, meetingID: meetingID, fingerprint: fingerprint, label: label,
      meetings: meetings, snapshot: snapshot, selecting: false)
  }

  @concurrent static func prepare(
    paths: MeetingPaths, meetingID: UUID, fingerprint: String, label: String,
    meetings: MeetingStore, snapshot: VoiceprintSnapshot, selecting: Bool
  ) async throws -> Self {
    try Task.checkCancellation()
    let lease = try meetings.acquireAudioReadLease(at: paths)
    defer { lease.release() }
    let transcript = try meetings.readTranscriptSnapshot(at: paths)
    guard transcript.metadata.id == meetingID, transcript.transcriptFingerprint == fingerprint,
      transcript.verifiedSource == .liveTranscript || transcript.verifiedSource == .localOffline
    else { throw VoiceprintStore.Error.stale }
    let live = transcript.verifiedSource == .liveTranscript
    guard !live || transcript.metadata.importedRecording != true else { throw VoiceprintStore.Error.stale }
    let inputs = try LocalTranscriptInputs.load(paths, metadata: transcript.metadata)
    let prepared = try LiveTranscriptRoute.prepare(inputs)
    guard prepared.speakerFallback == nil, prepared.publication.content == transcript.transcript,
      let track = prepared.publication.segments.first(where: { $0.speaker == label })?.source,
      let number = prepared.speakers?.timeline(of: track)?.numbers.first(where: { "发言人 \($0.number)" == label })?.number
    else { throw VoiceprintStore.Error.stale }
    let names = try meetings.readLocalNames(
      at: paths, expectedMeetingID: meetingID, expectedFingerprint: fingerprint)
    guard let timeline = prepared.timeline(of: track, leavingOut: names.mixedLines) else { throw Refusal.noLongSpeech }
    let scope = try selecting ? EnrollmentScope(raw: transcript, names: names, label: label,
      reference: track == .me ? LocalOfflineAudio(paths, .others) : nil) : nil
    let rules = VoiceprintQuality.uncalibratedV1
    // 先找 6 秒的。一段都没有，才用够质检最短要求的。
    let windows = [rules.clipSeconds, rules.minimumSeconds].lazy.map { length -> [Range<Double>] in
      if let scope {
        return scope.windows(prepared.publication.segments, track: track, timeline: timeline, length: length)
      }
      return timeline.voiceprintWindows(edge: rules.edgeSeconds, length: length, from: 0)
        .filter { $0.number == number }.map(\.seconds)
    }.first { !$0.isEmpty } ?? []
    // 排除掉的那几分钟不拿来登记。全被排除时照旧交给下面的编号状态拒绝。
    let excluded = ExclusionPolicy(metadata: transcript.metadata).normalizedRanges
    let open = windows.filter { window in
      !excluded.contains { $0.lowerBound < window.upperBound && $0.upperBound >= window.lowerBound }
    }
    let ranges = Array(VoiceprintSampling.spread(open.isEmpty ? windows : open).prefix(VoiceprintSampling.limit))
    guard !ranges.isEmpty else { throw Refusal.noLongSpeech }
    guard let audio = await LocalOfflineAudio.probe(at: paths, source: track) else { throw VoiceprintFailure.unavailable }
    var lineIndices = [Range<Double>: Int]()
    if let scope {
      let segments = prepared.publication.segments
      var index = 0
      for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
        while index < segments.count && segments[index].t1 <= range.lowerBound { index += 1 }
        guard index < segments.count, scope.rows[index] != nil, segments[index].t0 <= range.lowerBound,
          segments[index].t1 >= range.upperBound else { throw VoiceprintStore.Error.stale }
        lineIndices[range] = index
      }
    }
    return Self(paths: paths, meetingID: meetingID, fingerprint: fingerprint, label: label, track: track,
      ranges: ranges, date: transcript.metadata.startedAt,
      timelineURL: live ? paths.liveSpeakers : paths.localSpeakers, inputs: inputs.fingerprint,
      generation: snapshot.generation, audio: audio, scope: scope, lineIndices: lineIndices,
      mixed: names.mixedLines)
  }

  /// 试听可选，用户确认是同一人后才调用。nil 明确表示新建，绝不按昵称自动追加。
  @concurrent package func confirm(
    nickname: String, addingTo id: UUID?, person: UUID? = nil, meetings: MeetingStore,
    store: VoiceprintStore, engine: VoiceprintExtractor
  ) async throws -> UUID {
    let lease = try meetings.acquireAudioReadLease(at: paths)
    defer { lease.release() }
    let current = try await store.snapshot()
    guard current.generation == generation else { throw VoiceprintStore.Error.stale }
    try validateEnrollment(meetings: meetings, addingTo: id ?? person, in: current)
    let meeting = try await VoiceprintEnrollment.confirmedMeeting(meetingID: meetingID,
      date: date, track: track == .me ? .microphone : .system, ranges: ranges, file: file,
      reference: reference, engine: engine)
    return try await store.saveAcquaintance(meeting, nickname: nickname, addingTo: id, person: person,
      source: self, meetings: meetings)
  }
}

extension VoiceprintStore {
  func saveAcquaintance(
    _ meeting: VoiceprintMeeting, nickname: String, addingTo id: UUID?, person: UUID? = nil,
    source: AcquaintanceEnrollment, meetings: MeetingStore, validateSelection: @Sendable () throws -> Void = {}
  ) throws -> UUID {
    let current = try namedSnapshot()
    guard current.generation == source.generation else { throw Error.stale }
    if let scope = source.scope {
      guard scope.person != nil || nickname == scope.nickname, meeting.ranges == source.ranges,
        scope.person == nil || scope.person == (id ?? person) else { throw Error.stale }
      if scope.person == nil, id == nil, silentPerson(named: nickname) != person { throw Error.stale }
      if let person {
        let list = try roster.load()
        guard list.people.contains(where: { $0.id == person && $0.name == nickname }) else { throw Error.stale }
      }
    }
    if let id {
      guard let target = current.profiles.first(where: { $0.id == id }),
        !target.isSelf, target.nickname == nickname, target.compatible, !target.deletionPending
      else { throw Error.invalid }
      try VoiceprintQuality.uncalibratedV1.checkConsistency(
        target.meetings.map(\.vector) + [meeting.vector])
    }
    return try meetings.synchronized {
      try source.validateEnrollment(meetings: meetings, addingTo: id ?? person, in: current)
      try validateSelection()
      return try register([meeting], nickname: nickname, isSelf: false, replacing: id, person: person,
        append: id != nil, generation: source.generation)
    }
  }
}

extension AcquaintanceEnrollment {
  // 试听、提取、提交核对同一版输入。正文相同也不代表时间戳和分人文件相同。
  func validateEnrollment(meetings: MeetingStore, addingTo id: UUID? = nil, in snapshot: VoiceprintSnapshot? = nil) throws {
    let state = try reviewState(meetings)
    guard !state.excluded, !state.boundToSelf else { throw VoiceprintStore.Error.stale }
    if let id {
      let previous = snapshot?.profiles.first { $0.id == id }?.previousIDs ?? []
      guard !state.rejected.contains(id), state.rejected.isDisjoint(with: previous) else { throw VoiceprintStore.Error.stale }
    }
  }

  fileprivate struct ReviewState {
    var excluded: Bool
    let boundToSelf: Bool
    var manual: Bool
    var rejected: Set<UUID>

  var blocked: VoiceprintReference.Status? {
    if excluded { return .excluded }
    if boundToSelf || manual { return .manual }
    return rejected.isEmpty ? nil : .rejected
  }
  }

  /// 查询、试听、登记与（试用）采纳共用。`names` 由调用方在写锁内传入时用它，免得读到旧值。
  fileprivate func reviewState(_ meetings: MeetingStore, names locked: LocalSpeakerNames? = nil)
    throws -> ReviewState
  {
    try Task.checkCancellation()
    return try meetings.synchronized {
      let raw = try meetings.readTranscriptSnapshot(at: paths)
      let live = timelineURL == paths.liveSpeakers
      guard raw.metadata.id == meetingID, raw.transcriptFingerprint == fingerprint,
        raw.verifiedSource == (live ? .liveTranscript : .localOffline),
        !live || raw.metadata.importedRecording != true, let text = raw.transcript,
        audio.matches(paths),
        try LocalTranscriptInputs.load(paths, metadata: raw.metadata).fingerprint == inputs
      else { throw VoiceprintStore.Error.stale }
      let names = try locked ?? meetings.readLocalNames(at: paths, expectedMeetingID: meetingID,
        expectedFingerprint: fingerprint)
      guard names.mixedLines == mixed else { throw VoiceprintStore.Error.stale }
      if let scope {
        guard raw.metadata.startedAt == date,
          (try? EnrollmentScope(raw: raw, names: names, label: label,
            reference: track == .me ? LocalOfflineAudio(paths, .others) : nil)) == scope
        else { throw VoiceprintStore.Error.stale }
        return ReviewState(excluded: false, boundToSelf: false, manual: true, rejected: scope.rejected)
      }
      return Self.labelState(raw: raw, text: text, names: names, label: label, windows: ranges)
    }
  }

  /// 编号这一层的状态：排除（含试听窗跨过的排除区间）、本人绑定、手填与单段更正、任一拒绝。
  fileprivate static func labelState(
    raw: MeetingTranscriptSnapshot, text: String, names: LocalSpeakerNames, label: String,
    windows: [Range<Double>]
  ) -> ReviewState {
    let policy = ExclusionPolicy(metadata: raw.metadata)
    let visible = Set(policy.filterTranscriptWithLineIndices(text).originalLineIndices.compactMap { $0 })
    // 试听窗按声学时间线选取，可能跨过未命中任何转写行起点的排除区间。
    let overlapsExclusion = windows.contains { range in
      policy.normalizedRanges.contains { $0.lowerBound < range.upperBound && $0.upperBound >= range.lowerBound }
    }
    var state = ReviewState(excluded: overlapsExclusion || policy.isExcluded(speakerLabel: label),
      boundToSelf: names.isMe(label),
      manual: names.names[label] != nil || raw.metadata.speakerNames?[label] != nil,
      rejected: names.rejectedLabels[label] ?? [])
    var found = false
    for case .speech(let line) in TranscriptSpeakerNaming.rows(in: text) where line.originalSpeaker == label {
      found = true
      if !visible.contains(line.index) { state.excluded = true }
      let key = line.overrideKey
      if names.corrections[key] != nil || names.spans[key] != nil || raw.metadata.speakerOverrides?[key] != nil { state.manual = true }
      state.rejected.formUnion(names.rejectedLines[key] ?? [])
    }
    // 编号已不在这份正文里，当作已排除，什么都不写。
    if !found { state.excluded = true }
    return state
  }
}

package struct VoiceprintReference: Sendable {
package enum Status: Sendable { case match, insufficient, conflict, manual, rejected, excluded, noProfiles, noSpeech }
package let status: Status
package let candidates: [(profileID: UUID, score: Float)]
package let usable: Int
package let total: Int
/// 只有各段一致指向同一档案时才有：采纳只认这个 ID，不按排名或昵称反查。
package var matched: UUID? = nil

// 排名仅供显示。判定仍逐段走原规则，绝不拿平均值做匹配。
static func rank(_ vectors: [[Float]], usable: Int? = nil, total: Int, profiles: [VoiceprintProfile]) throws -> Self {
  guard !vectors.isEmpty else { return Self(status: .noSpeech, candidates: [], usable: 0, total: total) }
  let verdict = VoiceprintRecognition.evaluate(vectors, profiles: profiles)
  let status: Status = switch verdict {
  case .match: .match
  case .conflict: .conflict
  case .insufficient: .insufficient
  }
  let matched: UUID? = if case .match(let id) = verdict { id } else { nil }
  var scores: [(profileID: UUID, score: Float)] = []
  for profile in profiles {
    try Task.checkCancellation()
    let values = try vectors.map { try VoiceprintFusion.cosine($0, profile.fused) }
    scores.append((profile.id, values.reduce(0, +) / Float(values.count)))
  }
  scores.sort { $0.score > $1.score }
  var shown = Array(scores.prefix(3))
  // 匹配的档案必须在列出的几位里，详情里看得到它的分数。
  if let matched, !shown.contains(where: { $0.profileID == matched }),
    let entry = scores.first(where: { $0.profileID == matched }) {
    shown[shown.count - 1] = entry
  }
  return Self(status: status, candidates: shown, usable: usable ?? vectors.count, total: total, matched: matched)
}
}

extension AcquaintanceEnrollment {
package func playbackLease(meetings: MeetingStore) throws -> MeetingAudioReadLease {
  let lease = try meetings.acquireAudioReadLease(at: paths)
  try validateEnrollment(meetings: meetings)
  return lease
}

/// 录音只顺着读一遍，取出全部候选。采样位置和保存时单独取那几段完全一样。
@concurrent func decoded(_ file: URL, padded: Bool = false) async throws -> [[Float]] {
  var audio = ForwardAudio(file: file)
  var result = [[Float]](repeating: [], count: ranges.count)
  for index in ranges.indices.sorted(by: { ranges[$0].lowerBound < ranges[$1].lowerBound }) {
    guard let start = Int(exactly: (ranges[index].lowerBound * 16_000).rounded()),
      let end = Int(exactly: (ranges[index].upperBound * 16_000).rounded())
    else { throw VoiceprintFailure.unavailable }
    guard let samples = try audio.read(start..<end, padded: padded), samples.count == end - start
    else { throw VoiceprintFailure.unavailable }
    result[index] = samples
  }
  return result
}

/// 从候选里挑出登记用的几段。登记和「查看声音参考」用同一套。
private func picked(_ engine: VoiceprintExtractor) async throws
  -> (source: Self, vectors: [[Float]], usable: Int, heard: Int)
{
  let sampling = try await audition(engine).sampling
  let choice = try sampling.choose()
  return (limited(to: choice.clips.map(\.range)), choice.clips.map(\.vector), choice.usable, sampling.heard)
}

func limited(to ranges: [Range<Double>]) -> Self {
  var copy = self
  copy.ranges = ranges
  return copy
}

@concurrent func audition(_ engine: any EnrollmentAudition) async throws
  -> (sampling: VoiceprintSampling, samples: [[Float]], others: [[Float]]?)
{
  let samples = try await decoded(file)
  let others = if let reference { try await decoded(reference, padded: true) } else { [[Float]]?.none }
  let sampling = try await screen(engine, samples: samples, others: ranges.indices.map { others?[$0] })
  return (sampling, samples, others)
}

@concurrent func screen(_ engine: any EnrollmentAudition, samples: [[Float]], others: [[Float]?]) async throws
  -> VoiceprintSampling
{
  guard samples.count == ranges.count, others.count == ranges.count else { throw VoiceprintStore.Error.stale }
  var sampling = VoiceprintSampling()
  var overlaps = 0
  for index in ranges.indices {
    try Task.checkCancellation()
    do {
      let (vector, passed) = try await engine.audition(mono16k: samples[index], reference: others[index])
      try sampling.add(ranges[index], vector: vector, passed: passed)
    } catch VoiceprintFailure.referenceOverlap {
      overlaps += 1
      try sampling.add(ranges[index], vector: nil, passed: false)
    }
    if sampling.settled { break }
  }
  if overlaps > 0 && overlaps == sampling.heard { throw Refusal.referenceOverlap }
  return sampling
}

@concurrent package func screened(
  meetings: MeetingStore, store: VoiceprintStore, engine: VoiceprintExtractor
) async throws -> Self {
  let lease = try playbackLease(meetings: meetings)
  defer { lease.release() }
  try await store.withCurrentGeneration(generation) {}
  let preview = try await picked(engine).source
  try await store.withCurrentGeneration(generation) {
    try validateEnrollment(meetings: meetings)
  }
  return preview
}

/// 连同真正比对过的那几段一起交回，采纳时按它们复核。
@concurrent package func reference(
  meetings: MeetingStore, store: VoiceprintStore, engine: VoiceprintExtractor
) async throws -> (VoiceprintReference, Self) {
  let lease = try meetings.acquireAudioReadLease(at: paths)
  defer { lease.release() }
  let library = try await store.snapshot()
  guard library.generation == generation else { throw VoiceprintStore.Error.stale }
  // 只比熟人。像不像你由「是你吗」单独问，两处一起说会打架。
  let profiles = library.acquaintances
  let state = try reviewState(meetings)
  if let reason = state.blocked ?? (profiles.isEmpty ? .noProfiles : nil) {
    return (VoiceprintReference(status: reason, candidates: [], usable: 0, total: ranges.count), self)
  }
  var source = self
  let result: VoiceprintReference
  do {
    let choice = try await picked(engine)
    source = choice.source
    result = try VoiceprintReference.rank(choice.vectors, usable: choice.usable, total: choice.heard, profiles: profiles)
  } catch Refusal.unclear(let heard) {
    result = VoiceprintReference(status: .noSpeech, candidates: [], usable: 0, total: heard)
  } catch Refusal.mixed(let heard, let usable) {
    result = VoiceprintReference(status: .conflict, candidates: [], usable: usable, total: heard)
  }
  return try await store.withCurrentGeneration(generation) { [source] in
    guard try source.reviewState(meetings).blocked == nil else { throw VoiceprintStore.Error.stale }
    return (result, source)
  }
}
}

extension VoiceprintStore {
/// 本机试用：用户在人物核对里采纳声音参考。在档案库 actor 内按 ID 复核代次与启用，
/// 再交给 `write` 在会议锁内复核并写入；档案改名、暂停或忘记插不进中间。
package func adoptReference(
  _ profileID: UUID, generation: Int,
  write: @Sendable (VoiceprintProfile) throws -> MeetingMetadata
) throws -> MeetingMetadata {
  let current = try namedSnapshot()
  guard current.generation == generation,
    let profile = current.active.first(where: { $0.id == profileID })
  else { throw Error.stale }
  return try write(profile)
}
}

extension LocalSpeakerNames {
/// 采纳写成明确命名：等于从名册选了他，以后改名跟着变。声音参考不比本人，本人的不能从这里写。
/// 昵称就是「我」的旧熟人不能写，免得被读成本人。
fileprivate mutating func adopt(_ profile: VoiceprintProfile, label: String) throws {
  let nickname = profile.nickname.trimmingCharacters(in: .whitespacesAndNewlines)
  guard !profile.isSelf, !nickname.isEmpty, nickname != TranscriptSpeakerNaming.selfSpeakerLabel
  else { throw VoiceprintStore.Error.invalid }
  setName(nickname, for: label, person: profile.id)
}
}

extension AcquaintanceEnrollment {
/// 用查询时冻结的同一份上下文（时间线、原始输入、音频、试听窗）复核后写入。
package func adopt(_ profileID: UUID, generation: Int, meetings: MeetingStore,
  store: VoiceprintStore
) async throws -> MeetingMetadata {
  try await store.adoptReference(profileID, generation: generation) { profile in
    try meetings.synchronized {
      _ = try reviewState(meetings)
      return try meetings.updateLocalNames(at: paths, expected: fingerprint, meetingID: meetingID) { entry in
        guard try reviewState(meetings, names: entry).blocked == nil
        else { throw VoiceprintStore.Error.stale }
        try entry.adopt(profile, label: label)
      }
    }
  }
}
}

extension MeetingStore {
/// 没有查询上下文时（验证注入的比对结果）用同一套编号层复核，来源配对同查询。
package func adoptVoiceprintProfile(
  _ profile: VoiceprintProfile, label: String, meetingID: UUID, fingerprint: String,
  paths: MeetingPaths
) throws -> MeetingMetadata {
  try synchronized {
    let raw = try readTranscriptSnapshot(at: paths)
    let local = raw.verifiedSource == .localOffline
    guard raw.metadata.id == meetingID, raw.transcriptFingerprint == fingerprint,
      local || (raw.verifiedSource == .liveTranscript && raw.metadata.importedRecording != true),
      let text = raw.transcript
    else { throw VoiceprintStore.Error.stale }
    return try updateLocalNames(at: paths, expected: fingerprint, meetingID: meetingID) { entry in
      guard AcquaintanceEnrollment.labelState(raw: raw, text: text, names: entry, label: label,
        windows: []).blocked == nil
      else { throw VoiceprintStore.Error.stale }
      try entry.adopt(profile, label: label)
    }
  }
}

/// 采纳文字认名建议：与手填同一字段。写锁内以当前保存的数据重判（票 06 表第 8、9、12、13、15 行）：
/// 编号仍在本稿、没有手填名或本人绑定、自身各行没有单段更正（本地或旧 meeting.json）；
/// 建议按原来源优先级与回落（同稿本机库 → 旧 speaker-suggestions.json → minutes.json）重新取，
/// 交给 `isCandidate` 用界面同一套候选规则判定这条是否仍可采。自动署名与别号指入不阻断。
package func adoptNamingSuggestion(
  _ name: String, label: String, meetingID: UUID, fingerprint: String, paths: MeetingPaths,
  isCandidate: (_ suggestions: [SpeakerNameSuggestion], _ speakerNames: [String: String],
    _ dismissed: [String], _ excludedSpeakers: [String]) -> Bool
) throws -> MeetingMetadata {
  let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
  return try synchronized {
    let raw = try readTranscriptSnapshot(at: paths)
    guard !trimmed.isEmpty, raw.metadata.id == meetingID, raw.transcriptFingerprint == fingerprint,
      let text = raw.transcript, raw.metadata.speakerNames?[label] == nil
    else { throw MeetingStoreError.transcriptChanged }
    guard TranscriptSpeakerNaming.rows(in: text).contains(where: { row in
      if case .speech(let line) = row { return line.originalSpeaker == label }
      return false
    }) else { throw MeetingStoreError.transcriptChanged }
    return try updateLocalNames(at: paths, expected: fingerprint, meetingID: meetingID) { entry in
      let presentation = entry.presentation(raw.metadata, transcript: text)
      guard entry.names[label] == nil, !entry.isMe(label), !presentation.correctedLabels.contains(label)
      else { throw MeetingStoreError.transcriptChanged }
      // 与界面取数同源：本机库的建议优先，其余照旧回落；只读文件，不再取别的锁。
      let display = presentation.metadata
      let suggestions = SpeakerSuggestionsSidecar.resolvedSuggestions(paths: paths, local: entry.suggestions)
      let excluded = raw.verifiedSource == .localOffline ? raw.metadata.excludedSpeakers ?? [] : []
      let visible = ExclusionPolicy(excludedRanges: raw.metadata.excludedRanges ?? [])
        .filterSuggestions(suggestions, transcript: text)
      guard isCandidate(visible, display.speakerNames ?? [:],
        display.dismissedSpeakerSuggestions ?? [], excluded)
      else { throw MeetingStoreError.transcriptChanged }
      entry.setName(trimmed, for: label)
    }
  }
}
}
