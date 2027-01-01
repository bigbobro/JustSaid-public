import Foundation

public enum MeetingStoreError: LocalizedError, Sendable {
  case finalized
  case emptyTitle
  case unsafeTranscriptPublicationPath
  case transcriptPublicationRecoveryFailed
  case transcriptChanged
  case audioDeleted
  case mixedMeetings

  public var errorDescription: String? {
    switch self {
    case .finalized:
      return "会议纪要已定稿"
    case .emptyTitle:
      return "会议名称不能为空"
    case .unsafeTranscriptPublicationPath:
      return "转写发布路径不是普通文件或目录，已停止写入"
    case .transcriptPublicationRecoveryFailed:
      return "转写发布失败且未能安全恢复原件；旧版本已保存在 transcript-history，请保留会议目录"
    case .transcriptChanged:
      return "转写已更新，请重新选择发言后再操作"
    case .audioDeleted:
      return "没有录音"
    case .mixedMeetings:
      return "这场会的文件夹里混进了另一场会。分开之前不能重新转写、生成纪要或删除，免得动到另一场。"
    }
  }
}

public enum PostMeetingRecoveryError: LocalizedError, Equatable, Sendable {
  /// 启动时看到的 request_id 已被用户手动重转产生的新任务替换，或会议已经完成/定稿。
  /// 这是正常竞态，不应把新任务改成失败态，也不应向用户弹一条旧错误。
  case superseded

  public var errorDescription: String? {
    "这次自动续查已被更新的精转任务取代"
  }
}

public struct PostMeetingRecoveryCandidate: Sendable {
  public let paths: MeetingPaths
  public let jobs: [PostMeetingRecoveryJob]
  public let binding: PostMeetingRecoveryBinding?
  let run: PostMeetingRecoveryRun?

  public init(paths: MeetingPaths, jobs: [PostMeetingRecoveryJob]) {
    self.paths = paths
    self.jobs = jobs
    self.binding = nil
    self.run = nil
  }

  init(paths: MeetingPaths, binding: PostMeetingRecoveryBinding) {
    self.paths = paths
    self.jobs = binding.jobs
    self.binding = binding
    self.run = binding.run
  }

  /// Call with the metadata returned by a guarded admission or confirmation write.
  init(paths: MeetingPaths, admitted metadata: MeetingMetadata) {
    self.paths = paths
    self.jobs = metadata.postMeetingRecoveryJobs
    self.binding = nil
    self.run = PostMeetingRecoveryRun(metadata)
  }
}

public struct PostMeetingRecoveryRun: Equatable, Sendable {
  let meetingID: UUID
  private let generation: Int?

  public init(_ metadata: MeetingMetadata) {
    meetingID = metadata.id
    generation = metadata.postMeetingRunGeneration
  }
}

/// 一轮会后任务的归属。两台电脑可能各自加到同一个代次，所以还要比手动准入和任务号。
struct PostMeetingRunOwner: Equatable, Sendable {
  let run: PostMeetingRecoveryRun
  private var jobs: [AudioSource: String]
  private let admission: UUID?
  private let status: MeetingStatus
  private let finalized: Bool

  init(_ metadata: MeetingMetadata) {
    run = PostMeetingRecoveryRun(metadata)
    jobs = Self.jobs(metadata)
    admission = metadata.cloudRerunAdmitted?.id
    status = metadata.status
    finalized = metadata.finalized
  }

  /// 本轮登记了自己的任务号。
  mutating func claim(_ requestID: String, source: AudioSource) { jobs[source] = Self.primary(requestID) }

  /// 写失败前核对。状态在本轮里会变，只有别处已经做完才算换了单。
  /// `source`：等结果时只核自己那一路，另一路由它自己核。
  func stillOwns(_ metadata: MeetingMetadata, only source: AudioSource? = nil) -> Bool {
    isSameTask(metadata, only: source) && (metadata.status != .completed || status == .completed)
  }

  func isSameTask(_ metadata: MeetingMetadata, only source: AudioSource? = nil) -> Bool {
    let current = Self.jobs(metadata)
    return run == PostMeetingRecoveryRun(metadata) && admission == metadata.cloudRerunAdmitted?.id
      && (source.map { jobs[$0] == current[$0] } ?? (jobs == current))
  }

  /// 日语、韩语会议比主稿那一段。
  private static func primary(_ id: String) -> String { BatchCompositeJobID.parse(id)?.primary ?? id }
  private static func jobs(_ metadata: MeetingMetadata) -> [AudioSource: String] {
    Dictionary(metadata.postMeetingRecoveryJobs.map { ($0.source, primary($0.requestID)) }, uniquingKeysWith: { first, _ in first })
  }
}

/// Snapshot carried by a recovery action from display to admission.
public struct PostMeetingRecoveryBinding: Equatable, Sendable {
  public enum Action: Equatable, Sendable {
    case query
    case resubmit
    case verifySubmission
  }

  public let action: Action
  public let jobs: [PostMeetingRecoveryJob]
  let run: PostMeetingRecoveryRun
  private let cloudRerunAdmissionID: UUID?
  /// 确认到开工之间，同一个号可能在别处又交过一次，所以模型和时间也要比。
  private let pending: [PostMeetingPendingSubmission]?

  public init?(metadata: MeetingMetadata) {
    guard !metadata.finalized, metadata.status != .recording else { return nil }
    run = PostMeetingRecoveryRun(metadata)
    cloudRerunAdmissionID = metadata.cloudRerunAdmitted?.id
    pending = metadata.postMeetingPendingSubmissions
    if cloudRerunAdmissionID != nil {
      // Any request IDs still on disk belong to the preceding run.
      jobs = []
      action = .resubmit
      return
    }
    guard !metadata.startedFromLocalTranscript,
      metadata.status != .completed || metadata.hasCloudRunAwaitingFirstRequest,
      !metadata.hasTerminalFailureForCurrentPostMeetingJobs
    else { return nil }
    jobs = metadata.postMeetingRecoveryJobs
    action = if metadata.hasUncertainPostMeetingSubmission {
      .verifySubmission
    } else if metadata.hasNeverSubmittedPostMeetingJob {
      .resubmit
    } else {
      .query
    }
    // A failure event alone is diagnostic, with no interrupted cloud work to resume.
    guard !jobs.isEmpty || (action == .resubmit
      && metadata.postMeetingStageHistory?.contains { $0.stage != "failed" } == true)
    else { return nil }
  }
}

public struct MeetingPaths: Sendable {
  public let directory: URL

  public var metadata: URL { directory.appendingPathComponent("meeting.json") }
  /// 这一路的录音。两路都从会议 0 秒开始，同一句话要到它来的那一路去取。
  package func audio(of source: AudioSource) -> URL { source == .me ? microphoneAudio : systemAudio }
  public var systemAudio: URL { directory.appendingPathComponent("system.m4a") }
  public var microphoneAudio: URL { directory.appendingPathComponent("mic.m4a") }
  public var liveSpeakers: URL { directory.appendingPathComponent("speakers-live.json") }
  public var liveTranscript: URL { directory.appendingPathComponent("transcript-live.jsonl") }
  public var transcript: URL { directory.appendingPathComponent("transcript.md") }
  public var completeness: URL { directory.appendingPathComponent("completeness.json") }
  public var notes: URL { directory.appendingPathComponent("notes.md") }
  public var summaryHistory: URL {
    directory.appendingPathComponent("summary-history", isDirectory: true)
  }
  /// 纪要版本历史目录,形状同 `summary-history/`:`NNN-HHmmss.md` + 同名 `.json`。
  public var minutesHistory: URL {
    directory.appendingPathComponent("minutes-history", isDirectory: true)
  }
  public var minutes: URL { directory.appendingPathComponent("minutes.md") }
  public var minutesFull: URL { directory.appendingPathComponent("minutes-full.md") }
  public var minutesEnglish: URL { directory.appendingPathComponent("minutes-en.md") }
  /// 诊断目录(08-13 会中总结断流单):响应正文可能含会议内容,属用户本地数据,
  /// 与 m4a 同级,不上传;会议包导出按名单挑文件,天然不带它。
  public var diagnostics: URL {
    directory.appendingPathComponent("diagnostics", isDirectory: true)
  }
  /// 会中总结解析失败留证(JSONL,一行一条 `{ts, lane, category, error, responsePrefix}`)。
  public var liveSummaryFailureDiagnostics: URL {
    diagnostics.appendingPathComponent("live-summary-failures.jsonl")
  }

  public init(directory: URL) {
    self.directory = directory
  }
}

public struct MeetingRecord: Sendable {
  public let paths: MeetingPaths
  public var metadata: MeetingMetadata

  public init(paths: MeetingPaths, metadata: MeetingMetadata) {
    self.paths = paths
    self.metadata = metadata
  }
}

/// 正文、人物关联与来源记录在发布锁内一起读取。指纹直接取盘上正文原字节。
public struct MeetingTranscriptSnapshot: Sendable {
  package var localSuggestions: SpeakerSuggestionsSidecar?
  package var localNamesUnavailable = false
  /// 发给模型时每句话算谁说的，和它的摘要。
  package var modelAttribution: ModelAttribution
  /// 昵称库里的原始记录，出站时拿来核对上面那份。
  var speakerRecords = SpeakerRecords()
  /// 会中写下的原编号对应的昵称。纪要和会后问答用 `speakerNames`。
  package var referenceNames: [String: String] = [:]
  /// 用户点过「这是我」的编号。自动写上的「我」不在里面。
  package var selfLabels: Set<String> = []
  /// 要问「是你吗」的编号，用户还没回答。
  package var selfQuestion: String?
  /// 编号到从名册选的人。
  package var pickedLabels: [String: UUID] = [:]
  /// 本稿有过逐句手改的原编号。含撤销记录，不含自动署名和别号指入。
  package var correctedSpeakerLabels: Set<String> = []
  package var recognizedSpeakers: [String: [RecognizedSpeaker]] = [:]
  /// 手改过的句子各段归谁，键是原行键。没有的整句跟随原编号。各出口都从这里读，不从排好的文字反推。
  package var speakerAttributions: [String: LineAttribution] = [:]
  /// 存着局部更正、但对不上原话的句子。这些句子按整句归属显示，记录留在库里不动。
  package var unusableSpanLines: Set<String> = []
  /// 其中整句都找不到的，一共几处。
  package var unmatchedSpanCount = 0
  /// 换过别的稿又换回来，还没告诉过用户。
  package var needsSpanReview = false
  /// 打开编辑时留着，写入时原样交回去核对。
  package var handEdits: SpeakerHandEdits?
  /// 目录里有本机转写或会中分人的文件。来源记录丢了时，说不清正文是不是云端稿。
  fileprivate var hasLocalTraces = false
  public var metadata: MeetingMetadata
  public let transcript: String?
  public let transcriptFingerprint: String?

  public init(metadata: MeetingMetadata, transcript: String?, transcriptFingerprint: String?) {
    self.metadata = metadata
    self.transcript = transcript
    self.transcriptFingerprint = transcriptFingerprint
    modelAttribution = .init(fingerprint: transcriptFingerprint)
  }

  public var verifiedSource: VerifiedTranscriptSource {
    guard transcript != nil else {
      return metadata.transcriptSource == nil && transcriptFingerprint == nil ? .noTranscript : .uncertain
    }
    guard let source = metadata.transcriptSource, let transcriptFingerprint,
      source.transcriptFingerprint == transcriptFingerprint
    else { return .uncertain }
    switch source.kind {
    case TranscriptSource.liveTranscript: return .liveTranscript
    case TranscriptSource.localOffline: return .localOffline
    case TranscriptSource.cloudBatch: return .cloudBatch
    default: return .uncertain
    }
  }

  /// 「这是我」能不能标在这个编号上，界面和写入都问这里。本机稿和云端稿的「发言人 N」可以，会中速记稿不行。
  package func canMarkSelf(_ label: String) -> Bool {
    guard TranscriptSpeakerNaming.isNumbered(label) else { return false }
    switch verifiedSource {
    case .localOffline, .cloudBatch: return true
    case .uncertain: return isOldCloudNumber(label)
    case .noTranscript, .liveTranscript: return false
    }
  }

  /// 从来没有来源记录的旧会。1.2.1 以前两路录音里同号的两个人会并成一个编号，标了就把别人的话算成「我」，
  /// 所以还要这个编号只来自一路。没记来自哪一路的，判断不了，不给标。
  private func isOldCloudNumber(_ label: String) -> Bool {
    guard transcript != nil, metadata.transcriptSource == nil, !hasLocalTraces,
      metadata.cloudUsage.contains(where: { $0.role == .batchASR }),
      let share = metadata.speakerChannelStats?[label]?.microphoneShare
    else { return false }
    return share == 0 || share == 1
  }

  /// A matching fingerprint alone cannot establish which ASR run produced it.
  package var hasPublishedCurrentCloudRun: Bool {
    guard verifiedSource == .cloudBatch,
      let jobIDs = metadata.transcriptSource?.jobIDs, !jobIDs.isEmpty
    else { return false }
    return jobIDs.sorted() == metadata.postMeetingRecoveryJobs.map(\.requestID).sorted()
  }

  var hasPublishedCloudRunWithFailedMinutes: Bool {
    metadata.status == .failed && metadata.hasAttemptedAutomaticMinutes && hasPublishedCurrentCloudRun
  }

  public var hasUnfinishedCloudTranscription: Bool {
    metadata.mayHaveUnfinishedCloudTranscription && !metadata.legacyRunFailedAfterTranscript
      && (metadata.hasCloudRunAwaitingFirstRequest || !hasPublishedCurrentCloudRun)
  }

  var cloudRerunIntent: String? {
    transcript == nil ? nil : MeetingMetadata.transcriptOnlyRunIntent
  }
}

/// 各份纪要产物是否依据当前正文(M25),与正文同一把锁里读出。
public struct MinutesFreshnessSnapshot: Equatable, Sendable {
  /// 界面实际展示的那份中文(有 `minutes-full.md` 时是它)。
  public var displayedChinese: MinutesInputFreshness
  public var english: MinutesInputFreshness
  /// 一页纸跟随它所依据的那份中文产物。
  public var onePager: MinutesInputFreshness
  /// 会议包导出实际取的那份中文(已有 `minutes-full.md` 时优先取它)。
  public var exportedChinese: MinutesInputFreshness

  public init(
    displayedChinese: MinutesInputFreshness = .unmarked,
    english: MinutesInputFreshness = .unmarked,
    onePager: MinutesInputFreshness = .unmarked,
    exportedChinese: MinutesInputFreshness = .unmarked
  ) {
    self.displayedChinese = displayedChinese
    self.english = english
    self.onePager = onePager
    self.exportedChinese = exportedChinese
  }
}

extension MinutesInputFreshness {
  /// M25。nil = 不标。
  public var notice: String? {
    switch self {
    case .stale: return "这份纪要依据旧版转写。"
    case .possiblyStale: return "这份纪要可能依据旧版转写。"
    case .speakersChanged: return "有些话改了发言人，这份纪要没跟着变。"
    case .current, .unmarked: return nil
    }
  }
}

/// 各份纪要生成时用的是哪几句（排除的，或当「我」发的）。nil = 不判断：没有记录、纪要被改过，或转写已经换了。
/// 和 `MinutesFreshnessSnapshot` 分开放：那边一有提示，昵称和会议包就按旧稿处理，改排除、改「我」不该连带它们。
package struct MinutesLinesSnapshot: Equatable, Sendable {
  package let displayedChinese: String?
  package let english: String?
  package let onePager: String?

  fileprivate var isEmpty: Bool { displayedChinese == nil && english == nil && onePager == nil }
}

/// 各份纪要的发言人怎么判断。没有纪要、转写换过的是 nil。
package struct MinutesSpeakersSnapshot: Sendable {
  package let displayedChinese: MinutesSpeakers?
  package let english: MinutesSpeakers?
  package let onePager: MinutesSpeakers?
  let exportedChinese: MinutesSpeakers?
}

public struct MeetingDetailSnapshot: Sendable {
  package var noteImages: [NoteImage] = []
  public private(set) var artifacts: MeetingArtifacts
  public var transcript: MeetingTranscriptSnapshot {
    didSet {
      let (old, new) = (oldValue.metadata, transcript.metadata)
      if old.excludedRanges != new.excludedRanges || old.excludedSpeakers != new.excludedSpeakers
        || oldValue.transcriptFingerprint != transcript.transcriptFingerprint
        || oldValue.modelAttribution != transcript.modelAttribution
      {
        excludedLines = currentExcludedLines()
        selfLines = currentSelfLines()
      }
      if oldValue.modelAttribution != transcript.modelAttribution { followSpeakers() }
    }
  }
  public var minutesFreshness: MinutesFreshnessSnapshot
  private let minutesExclusions: MinutesLinesSnapshot
  private let minutesSelfLines: MinutesLinesSnapshot
  private let minutesSpeakers: MinutesSpeakersSnapshot
  /// 现在排除的是哪几句。没有一份纪要要比时不算。
  private var excludedLines: String?
  /// 现在当「我」发的是哪几句，同上。
  private var selfLines: String?
  /// 最近一次换稿时，旧稿里排除了几个人。
  private let speakersExcludedBefore: Int

  init(
    artifacts: MeetingArtifacts, transcript: MeetingTranscriptSnapshot,
    minutesFreshness: MinutesFreshnessSnapshot, minutesExclusions: MinutesLinesSnapshot,
    minutesSelfLines: MinutesLinesSnapshot, minutesSpeakers: MinutesSpeakersSnapshot,
    speakersExcludedBefore: Int
  ) {
    self.artifacts = artifacts
    self.transcript = transcript
    self.minutesFreshness = minutesFreshness
    self.minutesExclusions = minutesExclusions
    self.minutesSelfLines = minutesSelfLines
    self.minutesSpeakers = minutesSpeakers
    self.speakersExcludedBefore = speakersExcludedBefore
    excludedLines = currentExcludedLines()
    selfLines = currentSelfLines()
  }

  /// 换稿清掉了几个人的排除，还要重新排除。已经重新排除过一个，或者照这份新稿出过纪要，就不再提。
  package var speakersToExcludeAgain: Int {
    let metadata = transcript.metadata
    guard let current = transcript.transcriptFingerprint, (metadata.excludedSpeakers ?? []).isEmpty,
      !(metadata.minutesInputFingerprints ?? [:]).values.contains(where: { $0.transcript == current })
    else { return 0 }
    return speakersExcludedBefore
  }

  /// 会后存进一条补充记录时只换这一样，别的都不重读。
  package mutating func replaceNotes(_ notes: String?) { artifacts.notes = notes }

  /// 这份纪要里编号对应的本机名字。要提示的那些由调用方留着编号。
  package func speakerNames(in minutes: KeyPath<MinutesSpeakersSnapshot, MinutesSpeakers?>) -> [String: String] {
    transcript.speakerNames(attribution: minutesSpeakers[keyPath: minutes]?.recorded)
  }

  /// 这份纪要写好以后，排除的句子变了。
  package func exclusionsChanged(since minutes: KeyPath<MinutesLinesSnapshot, String?>) -> Bool {
    guard let used = minutesExclusions[keyPath: minutes], let excludedLines else { return false }
    return used != excludedLines
  }

  /// 这份纪要写好以后，当「我」的句子变了。排除也会让它变，先看 `exclusionsChanged`。
  package func selfChanged(since minutes: KeyPath<MinutesLinesSnapshot, String?>) -> Bool {
    guard let used = minutesSelfLines[keyPath: minutes], let selfLines else { return false }
    return used != selfLines
  }

  /// 几个人用一个麦克风的本机稿，还没有一句算「我」。以前自动写上的不算，它不会发给模型。
  package var needsSelfMarked: Bool {
    transcript.metadata.distrustsLiveOwnership && transcript.verifiedSource == .localOffline
      && !transcript.localNamesUnavailable && ExclusionPolicy.none.selfLines(in: transcript).isEmpty
  }

  /// 页面开着时改了发言人，各份纪要还跟不跟得上。
  private mutating func followSpeakers() {
    func follow(
      _ freshness: WritableKeyPath<MinutesFreshnessSnapshot, MinutesInputFreshness>,
      _ speakers: KeyPath<MinutesSpeakersSnapshot, MinutesSpeakers?>
    ) {
      if let speakers = minutesSpeakers[keyPath: speakers] {
        minutesFreshness[keyPath: freshness] = speakers.freshness(in: transcript)
      }
    }
    follow(\.displayedChinese, \.displayedChinese)
    follow(\.english, \.english)
    follow(\.onePager, \.onePager)
    follow(\.exportedChinese, \.exportedChinese)
  }

  private func currentSelfLines() -> String? {
    guard !minutesSelfLines.isEmpty, transcript.transcript != nil, !transcript.localNamesUnavailable else { return nil }
    return ExclusionPolicy(metadata: transcript.metadata).selfLinesFingerprint(in: transcript)
  }

  private func currentExcludedLines() -> String? {
    guard !minutesExclusions.isEmpty, let text = transcript.transcript else { return nil }
    return ExclusionPolicy(metadata: transcript.metadata).excludedLinesFingerprint(in: text)
  }
}

/// `MeetingStore` keeps synchronous file APIs because a large part of the persistence surface is
/// called from non-async code. Multiple store instances may nevertheless point at the same root
/// (previews, diagnostics and legacy convenience initializers do this), so an instance-owned lock
/// is not a sufficient transaction boundary. This registry gives every standardized meeting root
/// one recursive metadata lock without forcing audio/file append paths through an actor hop.
// Safety invariant: all access to audioReaders holds metadataLock.
private final class MeetingStoreRootState: @unchecked Sendable {
  let metadataLock = NSRecursiveLock()
  // Each reader releases its own token.
  var audioReaders: [UUID: Set<UUID>] = [:]
  let imageReads = NoteVision.Reads()
  let summaries = SummaryFlights()
}

package final class MeetingAudioReadLease: Sendable {
  private let relinquish: @Sendable () -> Void

  init(relinquish: @escaping @Sendable () -> Void) {
    self.relinquish = relinquish
  }

  package func release() { relinquish() }
  deinit { release() }
}

private final class MeetingStoreMetadataLockRegistry: @unchecked Sendable {
  static let shared = MeetingStoreMetadataLockRegistry()

  // Root state is looked up under registryLock. Each root has its own metadata lock.
  private let registryLock = NSLock()
  private var roots: [String: MeetingStoreRootState] = [:]

  func state(for rootDirectory: URL) -> MeetingStoreRootState {
    let key = rootDirectory.path
    registryLock.lock()
    defer { registryLock.unlock() }
    if let existing = roots[key] { return existing }
    let created = MeetingStoreRootState()
    roots[key] = created
    return created
  }
}

public final class MeetingStore: @unchecked Sendable {
  public let rootDirectory: URL
  var summaryFlights: SummaryFlights { rootState.summaries }
  var imageReads: NoteVision.Reads { rootState.imageReads }

  private let fileManager: FileManager
  private let rootState: MeetingStoreRootState
  /// 外接盘的挂载目录。只有验证程序换成临时目录。
  private let volumesDirectory: URL
  /// 新会议的编号。只有验证程序换掉它，用来造出「删掉一场、下一场又是同一路径」。
  private let makeMeetingID: @Sendable () -> UUID

  #if DEBUG
    var metadataLockID: ObjectIdentifier { ObjectIdentifier(rootState.metadataLock) }
  #endif

  public init(
    rootDirectory: URL = MeetingStore.defaultRootDirectory(),
    fileManager: FileManager = .default,
    volumesDirectory: URL = URL(fileURLWithPath: "/Volumes", isDirectory: true),
    makeMeetingID: @escaping @Sendable () -> UUID = { UUID() }
  ) {
    self.volumesDirectory = volumesDirectory
    self.makeMeetingID = makeMeetingID
    let root = Self.resolveDirectory(rootDirectory, linksRemaining: Int(MAXSYMLINKS))
    self.rootDirectory = root.directory
    self.fileManager = fileManager
    self.rootState = MeetingStoreMetadataLockRegistry.shared.state(for: root.lockKey)
  }

  /// 会议身份是目录路径的逐字写法(会议库行 id、会后任务协调者、聚焦都按它比较)。
  /// `createMeeting` 与 `allocateMeetingDirectory` 由根目录拼出路径,`listMeetings` 用
  /// `contentsOfDirectory` 列出的是解析软链接后的物理路径;根目录写法不同,同一场会议就有两个身份
  /// (票 meeting-directory-identity/01)。
  /// 取物理写法时对最深一段已存在的祖先取 `realpath(3)`,再接上还不存在的几段:`init` 里先解析一次,
  /// 建会(`uniqueMeetingDirectory`,此时 `createDirectory` 已确保根目录存在)与列目录(`listMeetings`)
  /// 前再解析一次,这样启动时软链接悬空(外接卷未挂载)、之后目标出现也能拿到物理写法。
  /// 不用 `resolvingSymlinksInPath()`:它会去掉 `/private`,和列出的写法对不上;末端不存在时它整条都不解析。
  static func physicalDirectory(_ url: URL) -> URL {
    resolveDirectory(url, linksRemaining: 0).directory
  }

  /// 会议目录此刻能不能到达(`docs/features/recording-disk-safety/prd.md`「开始前」)。只读,不建目录。
  /// 不能到达有两种:路径里有链接指向空处(外接盘没挂上);目录在 `/Volumes` 下,但那里没有真的挂着盘,
  /// 最深一段已存在的目录与 `/Volumes` 在同一个设备上(写下去就进了系统盘)。
  /// 目录还没建过不算不能到达。
  public func isStorageReachable() -> Bool {
    let root = Self.resolveDirectory(rootDirectory, linksRemaining: Int(MAXSYMLINKS))
    guard root.directory.path == root.lockKey.path else { return false }
    let volumes = Self.physicalDirectory(volumesDirectory).path
    guard root.directory.path.hasPrefix(volumes + "/") else { return true }
    var existing = root.directory
    var info = stat()
    while stat(existing.path, &info) != 0, existing.path != "/" {
      existing.deleteLastPathComponent()
    }
    var volumesInfo = stat()
    return stat(volumes, &volumesInfo) == 0 && info.st_dev != volumesInfo.st_dev
  }

  // realpath 无法穿过悬空链接，但链接本身可读。仅在初始化锁键时沿目标继续，
  // 目录身份仍用已存在的物理祖先；循环链接按系统上限停止。解析在登记表锁外完成。
  private static func resolveDirectory(
    _ url: URL, linksRemaining: Int
  ) -> (directory: URL, lockKey: URL) {
    var existing = url.standardizedFileURL
    var missing: [String] = []
    while true {
      if let resolved = realpath(existing.path, nil) {
        defer { free(resolved) }
        let ancestor = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
        var directory = ancestor
        for component in missing.reversed() {
          directory.appendPathComponent(component, isDirectory: true)
        }
        guard linksRemaining > 0, let first = missing.last,
          let destination = try? FileManager.default.destinationOfSymbolicLink(
            atPath: ancestor.appendingPathComponent(first, isDirectory: true).path)
        else { return (directory, directory) }

        var target = URL(fileURLWithPath: destination, isDirectory: true, relativeTo: ancestor).absoluteURL
        for component in missing.dropLast().reversed() {
          target.appendPathComponent(component, isDirectory: true)
        }
        return (directory, resolveDirectory(target, linksRemaining: linksRemaining - 1).lockKey)
      }
      let parent = existing.deletingLastPathComponent()
      guard parent.path != existing.path else { return (url.standardizedFileURL, url.standardizedFileURL) }
      missing.append(existing.lastPathComponent)
      existing = parent
    }
  }

  public static func defaultRootDirectory(
    fileManager: FileManager = .default
  ) -> URL {
    fileManager.homeDirectoryForCurrentUser
      .appendingPathComponent("JustSaid", isDirectory: true)
      .appendingPathComponent("meetings", isDirectory: true)
  }

  @discardableResult
  public func createMeeting(
    title: String,
    language: MeetingLanguage,
    providers: [RoleProviderBinding],
    startedAt: Date = Date()
  ) throws -> MeetingRecord {
    try fileManager.createDirectory(
      at: rootDirectory,
      withIntermediateDirectories: true
    )

    let id = makeMeetingID()
    let directory = uniqueMeetingDirectory(title: title, date: startedAt, id: id)
    let paths = MeetingPaths(directory: directory)
    try fileManager.createDirectory(
      at: paths.summaryHistory,
      withIntermediateDirectories: true
    )

    let metadata = MeetingMetadata(
      id: id,
      title: title,
      startedAt: startedAt,
      language: language,
      providers: providers
    )
    try write(metadata, to: paths)
    return MeetingRecord(paths: paths, metadata: metadata)
  }

  /// 会议目录里什么都没有，或还没建过。给界面在首次扫描前判断是不是空库，在主线程上调用，
  /// 所以不看外接盘：盘睡着时会卡住，当作还不知道，等后台读完。
  package var isVacant: Bool {
    let volumes = Self.physicalDirectory(volumesDirectory).path
    guard !rootDirectory.path.hasPrefix(volumes + "/") else { return false }
    return storageEntries()?.isEmpty == true
  }

  /// 会议目录到得了、也列得出来（还没建过也算）。读完一场都没有时，靠它分清是空库还是没读出来。会读盘，在后台调用。
  package var canListMeetings: Bool { storageEntries() != nil }

  private func storageEntries() -> [URL]? {
    guard isStorageReachable() else { return nil }
    do {
      return try fileManager.contentsOfDirectory(
        at: Self.physicalDirectory(rootDirectory), includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
    } catch CocoaError.fileReadNoSuchFile {
      return []
    } catch {
      return nil
    }
  }

  /// 会议库列表:按开始时间倒序(最近的在最前)。
  /// `meeting.json` 缺失或损坏的目录直接跳过——一场坏会议不该挡住整个列表;
  /// 目录名也不参与排序:后面的短码取自会议编号,没有先后。
  public func listMeetings() -> [MeetingRecord] {
    meetingListing().records
  }

  // Keep usable rows even when this scan cannot prove that a copy is the last one.
  // `unreadable` counts directories whose meeting.json exists but does not load.
  package func meetingListing() -> (records: [MeetingRecord], complete: Bool, unreadable: Int) {
    let root = Self.physicalDirectory(rootDirectory)
    guard
      let entries = try? fileManager.contentsOfDirectory(
        at: root,
        includingPropertiesForKeys: [.isDirectoryKey],
        options: [.skipsHiddenFiles]
      )
    else {
      return ([], false, 0)
    }
    var complete = true
    var unreadable = 0
    let records = entries.compactMap { directory -> MeetingRecord? in
      do {
        guard try directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { return nil }
        let paths = MeetingPaths(directory: directory)
        return MeetingRecord(paths: paths, metadata: try read(from: paths))
      } catch {
        complete = false
        if fileManager.fileExists(atPath: MeetingPaths(directory: directory).metadata.path) { unreadable += 1 }
        return nil
      }
    }
    return (records.sorted { $0.metadata.startedAt > $1.metadata.startedAt }, complete, unreadable)
  }

  /// 启动恢复扫描：只挑「已有 request_id、尚未完成、未定稿、且供应商没有返回终态失败」
  /// 的会议。F 单正常只有 system job；历史双单声道兜底可有两条，调用方逐条续查即可。
  public func pendingPostMeetingRecoveries() -> [PostMeetingRecoveryCandidate] {
    listMeetings().compactMap { pendingPostMeetingRecovery(for: $0) }
  }

  /// 散会和手动重转只查当前目录。沿用启动扫描的范围：库根下直接可见的会议目录。
  func pendingPostMeetingRecovery(at paths: MeetingPaths) -> PostMeetingRecoveryCandidate? {
    let directory = paths.directory.standardizedFileURL
    let root = Self.physicalDirectory(rootDirectory).standardizedFileURL
    guard directory.deletingLastPathComponent().path == root.path,
      let values = try? directory.resourceValues(forKeys: [.isDirectoryKey, .isHiddenKey, .nameKey]),
      values.isDirectory == true, values.isHidden != true, values.name == directory.lastPathComponent
    else { return nil }
    return synchronized {
      guard let metadata = try? read(from: paths) else { return nil }
      return pendingPostMeetingRecovery(for: MeetingRecord(paths: paths, metadata: metadata))
    }
  }

  private func pendingPostMeetingRecovery(for record: MeetingRecord) -> PostMeetingRecoveryCandidate? {
    if let binding = PostMeetingRecoveryBinding(metadata: record.metadata), !binding.jobs.isEmpty {
      if record.metadata.status == .failed, record.metadata.hasAttemptedAutomaticMinutes,
        let snapshot = try? readTranscriptSnapshot(at: record.paths),
        snapshot.hasPublishedCloudRunWithFailedMinutes
      {
        return nil // An earlier version published the transcript, then its automatic minutes failed. Minutes stay manual.
      }
      return PostMeetingRecoveryCandidate(paths: record.paths, binding: binding)
    }
    return nil
  }

  package func acquireAudioReadLease(
    at paths: MeetingPaths, expecting binding: PostMeetingRecoveryBinding? = nil
  ) throws -> MeetingAudioReadLease {
    try synchronized {
      let metadata = try read(from: paths)
      try Self.requireRecoveryBinding(binding, in: metadata)
      guard [paths.microphoneAudio, paths.systemAudio].contains(where: {
        (try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) ?? 0 > 0
      }) else { throw MeetingStoreError.audioDeleted }
      let id = metadata.id
      let token = UUID()
      rootState.audioReaders[id, default: []].insert(token)
      return MeetingAudioReadLease { [self] in
        synchronized {
          rootState.audioReaders[id]?.remove(token)
          if rootState.audioReaders[id]?.isEmpty == true { rootState.audioReaders[id] = nil }
        }
      }
    }
  }

  package func hasAudioReadLease(for meetingID: UUID) -> Bool {
    synchronized { rootState.audioReaders[meetingID]?.isEmpty == false }
  }

  /// 云端临时录音还有要删的「待清理」的会议(#257 第 4 条;票 06 扩到最终失败的会议与已过期条目)。
  /// 启动时与存储设置连通后由会后任务协调者逐场再删一次。保留含已点「知道了」的会议，确保切回原存储
  /// 仍能自动删。传入 `signedURLLifetime` 时,还挑出任何状态下签名地址已失效(`registeredAt` 已过期)
  /// 的会议。
  public func meetingsWithPendingRemoteAudioCleanup(
    signedURLLifetime: TimeInterval? = nil,
    now: Date = Date()
  ) -> [MeetingPaths] {
    pendingCleanupRecords(signedURLLifetime: signedURLLifetime, now: now).map(\.paths)
  }

  func pendingCleanupRecords(signedURLLifetime: TimeInterval?, now: Date) -> [MeetingRecord] {
    listMeetings().filter { record in
      !settledRemoteAudioCleanupEntries(at: record.paths, metadata: record.metadata).isEmpty
        || signedURLLifetime.map {
          !record.metadata.expiredRemoteAudioEntries(signedURLLifetime: $0, now: now).isEmpty
        } == true
    }
  }

  /// Meetings from earlier versions: a failed automatic minutes run can leave deletions behind even though ASR is settled.
  /// Recheck the current transcript before treating its unexpired audio as safe to delete.
  func settledRemoteAudioCleanupEntries(at paths: MeetingPaths, metadata: MeetingMetadata)
    -> [PostMeetingRemoteObject]
  {
    guard metadata.status == .failed, metadata.hasAttemptedAutomaticMinutes else {
      return metadata.remoteAudioCleanupEntries
    }
    // Missing job IDs cannot prove ASR completion for a failed minutes run.
    guard metadata.postMeetingRemoteObjects?.contains(where: { $0.state == .pending }) == true,
      let snapshot = try? readTranscriptSnapshot(at: paths),
      snapshot.hasPublishedCloudRunWithFailedMinutes
    else { return [] }
    return RemoteObjectLedger.completionEntries(
      in: snapshot.metadata.postMeetingRemoteObjects ?? [],
      currentRunGeneration: snapshot.metadata.postMeetingRunGeneration)
  }

  package func remoteAudioCleanupNotice(
    at paths: MeetingPaths,
    now: Date = Date(),
    signedURLLifetime: TimeInterval = PostMeetingPipelineConfiguration().signedURLLifetime
  ) -> RemoteAudioCleanupNotice? {
    guard let metadata = try? read(from: paths) else { return nil }
    return remoteAudioCleanupNotice(
      for: MeetingRecord(paths: paths, metadata: metadata), at: now,
      signedURLLifetime: signedURLLifetime)
  }

  /// 会议页与设置页共用清理执行器的终态判据。仍待续查时只提示删失败的过期条目。
  package func remoteAudioCleanupNotice(
    for record: MeetingRecord,
    at now: Date = Date(),
    signedURLLifetime: TimeInterval = PostMeetingPipelineConfiguration().signedURLLifetime
  ) -> RemoteAudioCleanupNotice? {
    let metadata = record.metadata
    guard metadata.remoteAudioCleanupNoticeDismissed != true else { return nil }
    let settled = settledRemoteAudioCleanupEntries(at: record.paths, metadata: metadata)
    // Legacy terminal states keep their existing entry selection even when the list is empty.
    if !settled.isEmpty || metadata.status == .completed
      || (metadata.hasFinalPostMeetingFailure && !metadata.hasAttemptedAutomaticMinutes)
    {
      return RemoteAudioCleanupNotice(pending: settled)
    }
    let expired = metadata.expiredRemoteAudioEntries(signedURLLifetime: signedURLLifetime, now: now)
    return RemoteAudioCleanupNotice(pending: expired.filter { $0.lastFailure != nil })
  }

  /// 至少有一条签名已失效的待清理条目的会议(票 06 运行期过期检查)。正在录音的会议不挑。
  /// 传 `runtimeRetryableOn` 时只算运行期可重试的条目(当前存储够得着、上次失败不是密钥或权限类)。
  /// 会读全部 `meeting.json`,调用方应放在后台执行。
  public func meetingsWithExpiredRemoteAudio(
    signedURLLifetime: TimeInterval,
    now: Date,
    runtimeRetryableOn storage: (any StorageProvider)? = nil
  ) -> [MeetingPaths] {
    expiredCleanupRecords(signedURLLifetime: signedURLLifetime, now: now, storage: storage).map(\.paths)
  }

  func expiredCleanupRecords(
    signedURLLifetime: TimeInterval, now: Date, storage: (any StorageProvider)?
  ) -> [MeetingRecord] {
    listMeetings().filter { record in
      guard record.metadata.status != .recording else { return false }
      let expired = record.metadata.expiredRemoteAudioEntries(
        signedURLLifetime: signedURLLifetime, now: now)
      guard let storage else { return !expired.isEmpty }
      return !RemoteObjectLedger.runtimeRetryableEntries(expired, storage: storage).isEmpty
    }
  }

  /// 设置页待清理总览与切换存储前提醒的统计口径：每场按会议页同一条提示计数，包括最终失败和未完成但已有过期清理失败的会议。
  public func pendingRemoteAudioCleanupSummary(
    at now: Date = Date(),
    signedURLLifetime: TimeInterval = PostMeetingPipelineConfiguration().signedURLLifetime
  ) -> PendingRemoteAudioCleanupSummary {
    let notices = listMeetings().compactMap {
      remoteAudioCleanupNotice(for: $0, at: now, signedURLLifetime: signedURLLifetime)
    }
    return PendingRemoteAudioCleanupSummary(notices: notices)
  }

  /// 会议页点「知道了」：持久化收起本场云端临时录音清理提示，不改动账本待清理记录。
  @discardableResult
  public func dismissRemoteAudioCleanupNotice(at paths: MeetingPaths) throws -> MeetingMetadata {
    try synchronized {
      var metadata = try read(from: paths)
      guard metadata.remoteAudioCleanupNoticeDismissed != true else { return metadata }
      metadata.remoteAudioCleanupNoticeDismissed = true
      try write(metadata, to: paths)
      return metadata
    }
  }

  /// 把「上次没正常结束」的会议改成 `interrupted`,并补一个尽力而为的 `endedAt`。
  ///
  /// `recording` / `processing` 都是**过程态**,只有本进程正在处理的那一场才可能是真的;
  /// 其余必然是上一次运行留下的孤儿(退出/崩溃/强杀时收尾没跑到)。不修的话会议库会
  /// 一直显示「录制中」——界面在说谎(2026-07-29 用户实测发现)。
  ///
  /// - Parameter activeDirectory: 当前会话正在录制或正在做会后处理的那一场,跳过不动。
  /// - Returns: 被修正的场次数。
  @discardableResult
  public func reconcileInterruptedMeetings(excluding activeDirectory: URL? = nil) -> Int {
    let active = activeDirectory.map { Set([$0.standardizedFileURL]) } ?? []
    return reconcileInterruptedMeetings(excludingAnyOf: active)
  }

  /// 启动时可能同时续查多场精转；这些目录仍有真实任务在跑，不能被孤儿修复误标 interrupted。
  /// 录制中电脑睡着后断电、崩溃或强退,meeting.json 里留着未闭合的整场暂停:结束时间取暂停那一刻
  /// (`sleptAt`),不取录音文件的最后修改时间,并记一条 `recording.sleepEnd`(合盖)或
  /// `recording.manualPauseEnd`(主动),origin=launchRepair。
  /// 写不进盘的(盘满、只读)不算修好,逐场报给 `onUnsaved`。
  @discardableResult
  public func reconcileInterruptedMeetings(
    excludingAnyOf activeDirectories: Set<URL>,
    diagnosticLedger: DiagnosticEventLedger = .shared,
    onUnsaved: () -> Void = {}
  ) -> Int {
    let active = Set(activeDirectories.map(\.standardizedFileURL))
    var repaired = 0
    for record in listMeetings() {
      guard record.metadata.status == .recording || record.metadata.status == .processing else {
        continue
      }
      guard !active.contains(record.paths.directory.standardizedFileURL) else { continue }
      let openSleepPause = record.metadata.sleepPauses?.last(where: { $0.resumedAt == nil })
      let fallbackEnd = openSleepPause?.sleptAt ?? lastWriteDate(in: record.paths)
      let saved = try? mutateMetadata(at: record.paths) {
        $0.status = .interrupted
        if $0.endedAt == nil {
          $0.endedAt = fallbackEnd
        }
      }
      guard saved != nil else {
        onUnsaved()
        continue
      }
      if let openSleepPause {
        let operation = openSleepPause.cause == .manual ? "manualPauseEnd" : "sleepEnd"
        diagnosticLedger.append(
          event: "recording.\(operation)",
          source: "MeetingStore",
          fields: DiagnosticEventFields(
            family: "audio", operation: operation, purpose: "recording",
            origin: "launchRepair",
            meetingHash: MeetingDiagnosticsPackageExporter.meetingHash(for: record.metadata.id),
            outcome: "ended"
          )
        )
      }
      repaired += 1
    }
    return repaired
  }

  /// 录音文件的最后写入时间,当作被打断那一刻的近似结束时间——比留空好,
  /// 至少会议库能显示一个大致时长。
  private func lastWriteDate(in paths: MeetingPaths) -> Date? {
    [paths.microphoneAudio, paths.systemAudio, paths.liveTranscript]
      .compactMap {
        try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
      }
      .max()
  }

  private enum DeletionError: Error { case identityChanged }

  /// 整场删除(拍板 T6「支持整会删除」;T15 的废弃动作用它收尾)。
  /// **不可逆**:调用方必须先向用户确认。
  /// 已知目标传 expectedID，只有核对相符且实际移除才正常返回。最后副本只决定附属清理。
  public func deleteMeeting(at paths: MeetingPaths, expectedID: UUID? = nil, lastKnownCopyOf id: UUID? = nil) throws {
    try synchronized {
      guard fileManager.fileExists(atPath: paths.directory.path) else {
        if expectedID != nil || id != nil { throw CocoaError(.fileNoSuchFile) }
        return
      }
      try requireSingleMeeting(at: paths)
      let confirmedID: UUID?
      if let expected = expectedID ?? id {
        let actual: UUID?
        do {
          actual = try read(from: paths).id
        } catch is DecodingError where expectedID == nil {
          // 旧清理入口允许移除坏元数据目录。能单读出另一场的编号时仍要挡住。
          struct Owner: Decodable { let id: UUID }
          let data = try Data(contentsOf: paths.metadata)
          if let owner = try? JSONDecoder().decode(Owner.self, from: data), owner.id != expected {
            throw DeletionError.identityChanged
          }
          actual = nil
        }
        if let actual, actual != expected { throw DeletionError.identityChanged }
        confirmedID = actual == id ? actual : nil
      } else {
        confirmedID = nil
      }
      imageReads.invalidate(paths)
      try fileManager.removeItem(at: paths.directory)
      if let confirmedID {
        try? removeLocalNames(for: confirmedID)
        if voiceprintReviews()[confirmedID.uuidString] != nil {
          try? editVoiceprintReviews { $0[confirmedID.uuidString] = nil }
        }
        try? LocalTranscriptionLedger().forget(confirmedID)
      }
    }
  }

  /// 预分配会议目录路径(尚未创建、尚未写 meeting.json)。导入流程先拷音频再写元数据用。
  /// `id` 是这场会的编号,之后写进 meeting.json 的必须是同一个。
  public func allocateMeetingDirectory(title: String, date: Date, id: UUID) -> URL {
    try? fileManager.createDirectory(
      at: rootDirectory,
      withIntermediateDirectories: true
    )
    return uniqueMeetingDirectory(title: title, date: date, id: id)
  }

  /// 两台电脑共用一个被同步的会议目录时,旧版起的同名文件夹会被同步软件并成一个:meeting.json 是一场的,
  /// 录音和转写可能是另一场的(`docs/features/meeting-directory-identity/prd.md`「两台电脑」)。
  /// 会往里写、会删、会花钱的动作先过这里。录音和转写自己不带编号,只能看文件夹里别的带编号的文件:
  /// Syncthing 留下的另一份 meeting.json、focus.json、transcript-history 里归档的 meeting.json。
  /// 有一个和 meeting.json 不同就是混了;读不出编号的不算。被挡时记下对不上的是哪个文件,不记会名和路径。
  package func requireSingleMeeting(at paths: MeetingPaths, ledger: DiagnosticEventLedger = .shared) throws {
    guard let found = fileOfAnotherMeeting(at: paths) else { return }
    ledger.append(
      event: "meeting.mixedFolder", source: "MeetingStore",
      fields: DiagnosticEventFields(
        family: "persistence", operation: "requireSingleMeeting",
        meetingHash: MeetingDiagnosticsPackageExporter.meetingHash(for: found.meetingID),
        outcome: "refused", category: DiagnosticSanitizer.token(found.file, fallback: "unknown")))
    throw MeetingStoreError.mixedMeetings
  }

  /// 文件夹里第一个编号对不上的文件(相对会议文件夹),和 meeting.json 的编号。没有就是没混。
  package func fileOfAnotherMeeting(at paths: MeetingPaths) -> (file: String, meetingID: UUID)? {
    struct Owner: Decodable {
      let id: UUID?
      let meetingID: UUID?
    }
    guard let meetingID = try? read(from: paths).id else { return nil }
    let conflicts = ((try? fileManager.contentsOfDirectory(atPath: paths.directory.path)) ?? [])
      .filter { $0.hasPrefix("meeting.sync-conflict-") }
      .map { paths.directory.appendingPathComponent($0) }
    let archived = ((try? fileManager.contentsOfDirectory(atPath: paths.transcriptHistory.path)) ?? [])
      .map { MeetingPaths(directory: paths.transcriptHistory.appendingPathComponent($0)).metadata }
    for file in conflicts + archived + [MeetingFocusArchive.file(paths)] {
      guard let data = try? Data(contentsOf: file),
        let owner = try? JSONDecoder().decode(Owner.self, from: data),
        let other = owner.id ?? owner.meetingID
      else { continue }
      guard other == meetingID else {
        return (String(file.path.dropFirst(paths.directory.path.count + 1)), meetingID)
      }
    }
    return nil
  }

  public func write(_ metadata: MeetingMetadata, to paths: MeetingPaths) throws {
    try synchronized {
      let data = try Self.encode(metadata)
      // 内容没变就不写：修改时间变新，同步时会盖掉另一台电脑真正改过的那份。
      guard (try? Data(contentsOf: paths.metadata)) != data else {
        PostMeetingRunClaim.writing?.wrote(metadata)
        return
      }
      if imageReads.hasReaders, let old = try? read(from: paths),
        old.id != metadata.id || old.finalized != metadata.finalized
          || old.transcriptSource != metadata.transcriptSource {
        imageReads.invalidate(paths)
      }
      try data.write(to: paths.metadata, options: .atomic)
      PostMeetingRunClaim.writing?.wrote(metadata)
    }
  }

  private static func encode(_ metadata: MeetingMetadata) throws -> Data {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    return try encoder.encode(metadata)
  }

  public func read(from paths: MeetingPaths) throws -> MeetingMetadata {
    try synchronized {
      let data = try Data(contentsOf: paths.metadata)
      let decoder = JSONDecoder()
      decoder.dateDecodingStrategy = .iso8601
      return try decoder.decode(MeetingMetadata.self, from: data)
    }
  }

  /// 搜索等只需要转写的消费者不必读取纪要与全部历史。调用方应在后台执行文件 IO。
  public func readTranscriptSnapshot(at paths: MeetingPaths) throws -> MeetingTranscriptSnapshot {
    try synchronized {
      try transcriptSnapshot(at: paths, metadata: read(from: paths))
    }
  }

  /// Call with the metadata lock held and the metadata already read under that lock.
  func transcriptSnapshot(at paths: MeetingPaths, metadata: MeetingMetadata) throws
    -> MeetingTranscriptSnapshot
  {
    let data = fileManager.fileExists(atPath: paths.transcript.path)
      ? try Data(contentsOf: paths.transcript) : nil
    let text = data.flatMap { String(data: $0, encoding: .utf8) }
    var snapshot = MeetingTranscriptSnapshot(
      metadata: metadata,
      transcript: text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? text : nil,
      transcriptFingerprint: data.map(MinutesFingerprint.hex)
    )
    if metadata.transcriptSource == nil {
      snapshot.hasLocalTraces = [paths.localTranscript, paths.localSpeakers, paths.liveSpeakers]
        .contains { fileManager.fileExists(atPath: $0.path) }
    }
    return snapshot
  }

  public func verifiedTranscriptSource(at paths: MeetingPaths) throws -> VerifiedTranscriptSource {
    try readTranscriptSnapshot(at: paths).verifiedSource
  }

  public func minutesInputFreshness(for artifact: MinutesArtifact, at paths: MeetingPaths) throws
    -> MinutesInputFreshness
  {
    try synchronized { try minutesInput(for: artifact, transcript: readNamedTranscript(at: paths), at: paths).freshness }
  }

  /// 一份纪要和现在的稿子对得上哪些。哪些话被排除、哪些是「我」，只在它依据的就是当前转写时给出。
  struct MinutesInput {
    var freshness = MinutesInputFreshness.unmarked
    var excludedLines: String?
    var selfLines: String?
    var speakers: MinutesSpeakers?
  }

  func minutesInput(
    for artifact: MinutesArtifact, transcript: MeetingTranscriptSnapshot, at paths: MeetingPaths
  ) -> MinutesInput {
    guard let data = try? Data(contentsOf: paths.transcript), !data.isEmpty,
      transcript.transcriptFingerprint == MinutesFingerprint.hex(of: data)
    else { return .init() }
    let minutes: (url: URL, data: Data)?
    switch artifact {
    case .chinese: minutes = formalMinutes(paths.minutes, at: paths)
    case .chineseFull: minutes = formalMinutes(paths.minutesFull, at: paths)
    case .english: minutes = formalMinutes(paths.minutesEnglish, at: paths)
    case .displayedChinese:
      minutes = formalMinutes(paths.minutesFull, at: paths) ?? formalMinutes(paths.minutes, at: paths)
    case .exportedChinese:
      minutes = MeetingPackageExporter.activeChineseMinutes(at: paths, fileManager: fileManager)
    case .onePager:
      if let data = try? Data(contentsOf: paths.minutesStructured),
        (try? StructuredArtifactCodec.decode(MeetingMinutesDocument.self, from: data)) != nil
      {
        minutes = (paths.minutesStructured, data)
      } else {
        minutes = formalMinutes(paths.minutesFull, at: paths) ?? formalMinutes(paths.minutes, at: paths)
      }
    }
    guard let minutes else { return .init() }
    return minutesInput(of: minutes, transcript: transcript, at: paths)
  }

  /// 一份正式纪要。空的、会中速记拼的占位稿都不算。
  func formalMinutes(_ url: URL, at paths: MeetingPaths) -> (url: URL, data: Data)? {
    guard let data = try? Data(contentsOf: url),
      let text = String(data: data, encoding: .utf8),
      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      url != paths.minutes || !MinutesHistoryWriter.isQuickDraftPlaceholder(text)
    else { return nil }
    return (url, data)
  }

  /// 核对的就是传进来的这份内容，不再另开文件。
  func minutesInput(
    of minutes: (url: URL, data: Data), transcript: MeetingTranscriptSnapshot, at paths: MeetingPaths
  ) -> MinutesInput {
    guard let current = transcript.transcriptFingerprint else { return .init() }
    if let input = transcript.metadata.minutesInputFingerprints?[minutes.url.lastPathComponent],
      input.artifact == MinutesFingerprint.hex(of: minutes.data)
    {
      guard input.transcript == current else { return .init(freshness: .stale) }
      let speakers = MinutesSpeakers(otherwise: .current, recorded: input.attribution)
      return .init(
        freshness: speakers.freshness(in: transcript),
        excludedLines: input.excludedLines, selfLines: input.selfLines, speakers: speakers)
    }
    if TranscriptHistoryWriter.hasReplacedTranscript(
      at: paths, transcriptFingerprint: current, requirePreviousTranscript: true)
    {
      return .init(freshness: .possiblyStale)
    }
    let speakers = MinutesSpeakers(otherwise: .unmarked)
    return .init(freshness: speakers.freshness(in: transcript), speakers: speakers)
  }

  /// 会中问答可引用的往期纪要(local-voiceprint-naming 票 01):`minutes.md` 带「未注入署名」标记,
  /// 且盘上字节与标记记下的一致才返回正文。票 01 之前生成的、改过的、速记占位的都返回 nil。
  public func minutesWithheldSpeakerNames(at paths: MeetingPaths) -> String? {
    withheldSpeakerNamesArtifact(paths.minutes, at: paths).flatMap { String(data: $0, encoding: .utf8) }
  }

  /// 同一判据的字节版:纪要产物(`minutes.md`、`minutes.json` 等)带「未注入署名」标记且盘上字节一致时返回字节。
  public func withheldSpeakerNamesArtifact(_ url: URL, at paths: MeetingPaths) -> Data? {
    try? synchronized {
      let metadata = try read(from: paths)
      let data = try Data(contentsOf: url)
      guard let mark = metadata.minutesInputFingerprints?[url.lastPathComponent],
        mark.speakerNamesWithheld == true, mark.artifact == MinutesFingerprint.hex(of: data)
      else { return nil }
      return data
    }
  }

  /// 与 publishTranscript 同锁，不能把较早列表元数据配到较晚正文上。
  public func readDetailSnapshot(at paths: MeetingPaths) throws -> MeetingDetailSnapshot {
    try synchronized {
      let transcript = try readNamedTranscript(at: paths)
      func input(_ artifact: MinutesArtifact) -> MinutesInput {
        minutesInput(for: artifact, transcript: transcript, at: paths)
      }
      let (chinese, english, onePager) = (input(.displayedChinese), input(.english), input(.onePager))
      let exported = input(.exportedChinese)
      var detail = MeetingDetailSnapshot(
        artifacts: MeetingArtifacts.read(from: paths, fileManager: fileManager),
        transcript: transcript,
        minutesFreshness: MinutesFreshnessSnapshot(
          displayedChinese: chinese.freshness, english: english.freshness,
          onePager: onePager.freshness, exportedChinese: exported.freshness),
        minutesExclusions: MinutesLinesSnapshot(
          displayedChinese: chinese.excludedLines, english: english.excludedLines,
          onePager: onePager.excludedLines),
        minutesSelfLines: MinutesLinesSnapshot(
          displayedChinese: chinese.selfLines, english: english.selfLines, onePager: onePager.selfLines),
        minutesSpeakers: MinutesSpeakersSnapshot(
          displayedChinese: chinese.speakers, english: english.speakers,
          onePager: onePager.speakers, exportedChinese: exported.speakers),
        speakersExcludedBefore: transcript.transcriptFingerprint.map {
          TranscriptHistoryWriter.speakersExcludedBeforeReplacement(at: paths, current: $0)
        } ?? 0)
      detail.noteImages = noteImages(at: paths, meetingID: transcript.metadata.id)
      return detail
    }
  }

  private func requireTranscriptFingerprint(_ expected: String?, at paths: MeetingPaths) throws {
    guard let expected else { return }
    guard let data = try? Data(contentsOf: paths.transcript),
      MinutesFingerprint.hex(of: data) == expected
    else { throw MeetingStoreError.transcriptChanged }
  }

  /// 改会议名只更新 `meeting.json`。目录名是会议的稳定身份,录音、转写、笔记与纪要
  /// 都可能正被其他任务持有,所以这里绝不移动目录或重写任何产物文件。自动命名的资格判断
  /// 与写入共用同一把锁，避免后台建议覆盖同时发生的用户改名。
  @discardableResult
  public func renameMeeting(
    to title: String,
    at paths: MeetingPaths,
    applyingSuggestion: Bool = false,
    ifCurrentRecovery expected: PostMeetingRecoveryCandidate? = nil
  ) throws -> MeetingMetadata {
    let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedTitle.isEmpty else {
      throw MeetingStoreError.emptyTitle
    }
    return try synchronized {
      var metadata = try read(from: paths)
      try Self.requireCurrentRecovery(expected, in: metadata)
      if applyingSuggestion && !metadata.acceptsSuggestedTitle { return metadata }
      guard metadata.title != trimmedTitle || (applyingSuggestion && metadata.importedRecording == true)
      else { return metadata }
      if metadata.importedRecording == true {
        metadata.importTitleSource = applyingSuggestion ? .suggested : .manual
      }
      metadata.title = trimmedTitle
      try write(metadata, to: paths)
      return metadata
    }
  }

  public func appendUsage(
    _ usage: CloudUsageRecord,
    to paths: MeetingPaths,
    ifCurrentRecovery expected: PostMeetingRecoveryCandidate? = nil,
    ifCurrentRun run: PostMeetingRecoveryRun? = nil
  ) throws -> MeetingMetadata {
    try mutateMetadata(at: paths) {
      try Self.requireCurrentRecovery(expected, in: $0)
      try Self.requireCurrentRun(run, in: $0)
      $0.cloudUsage.append(usage)
    }
  }

  @discardableResult
  public func recordBatchLanguageDecision(
    _ decision: BatchLanguageDecision,
    at paths: MeetingPaths
  ) throws -> MeetingMetadata {
    try mutateMetadata(at: paths) {
      guard !$0.finalized else {
        throw MeetingStoreError.finalized
      }
      $0.batchLanguageDecision = decision
    }
  }

  @discardableResult
  public func setSpeakerName(
    _ name: String?,
    for speakerLabel: String,
    at paths: MeetingPaths,
    expectedTranscriptFingerprint: String? = nil,
    person: UUID? = nil
  ) throws -> MeetingMetadata {
    try updateLocalNames(at: paths, expected: expectedTranscriptFingerprint) {
      let label = speakerLabel.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !label.isEmpty else { return }
      $0.setName(name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "", for: label, person: person)
      // 标过「我」以后又手填或清空，就是改主意，标记一并撤掉。
      $0.unmarkSelf(label)
    }
  }

  /// 「这是我」和「不是我」。能标哪些见 `canMarkSelf`，只存在这份稿子的本机昵称里，不碰登记过的声音。
  @discardableResult
  package func setSpeakerIsMe(
    _ isMe: Bool, for label: String, at paths: MeetingPaths, meetingID: UUID, expectedTranscriptFingerprint: String
  ) throws -> MeetingMetadata {
    try synchronized {
      let raw = try readTranscriptSnapshot(at: paths)
      guard raw.metadata.id == meetingID, raw.transcriptFingerprint == expectedTranscriptFingerprint,
        raw.canMarkSelf(label)
      else { throw MeetingStoreError.transcriptChanged }
      let lines = TranscriptSpeakerNaming.rows(in: raw.transcript ?? "").compactMap { row -> String? in
        if case .speech(let line) = row, line.originalSpeaker == label { return line.overrideKey }
        return nil
      }
      guard !lines.isEmpty else { throw MeetingStoreError.transcriptChanged }
      return try updateLocalNames(at: paths, expected: expectedTranscriptFingerprint, meetingID: meetingID) {
        if isMe {
          $0.markSelf(label)
        } else {
          guard $0.isMe(label) || $0.selfQuestion == label else { throw MeetingStoreError.transcriptChanged }
          $0.markNotSelf(label, lines: lines)
        }
      }
    }
  }

  /// 客户/项目标签(08-17 R-b 数据层):`nil` = 不动该字段;非 nil 则 trim 后写入,
  /// 修剪后为空即清除(字段回 nil,不写空值键)。只写 `meeting.json`,走既有元数据
  /// 通道(原子写),不迁移、不重命名任何目录与文件。
  @discardableResult
  public func updateTags(
    client: String? = nil,
    project: String? = nil,
    at paths: MeetingPaths
  ) throws -> MeetingMetadata {
    try mutateMetadata(at: paths) {
      if let client {
        let trimmed = client.trimmingCharacters(in: .whitespacesAndNewlines)
        $0.client = trimmed.isEmpty ? nil : trimmed
      }
      if let project {
        let trimmed = project.trimmingCharacters(in: .whitespacesAndNewlines)
        $0.project = trimmed.isEmpty ? nil : trimmed
      }
    }
  }

  /// 拒绝一条认名建议(08-17 #7):记 `"<label>|<name>"`,该建议本场不再预填。
  /// 本机记录拒绝，旧值只读，重复拒绝幂等。
  @discardableResult
  public func dismissSpeakerSuggestion(
    label: String,
    name: String,
    at paths: MeetingPaths,
    expectedTranscriptFingerprint: String? = nil
  ) throws -> MeetingMetadata {
    try updateLocalNames(at: paths, expected: expectedTranscriptFingerprint) {
      let label = label.trimmingCharacters(in: .whitespacesAndNewlines)
      let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !label.isEmpty, !name.isEmpty else { return }
      let key = "\(label)|\(name)"
      if !$0.dismissed.contains(key) { $0.dismissed.append(key) }
    }
  }

  /// 勾掉或恢复会议页右栏的一条待办(owner 2026-09-22)。只写 `meeting.json`;
  /// 全部取消写回 nil(旧档无迁移),重复勾或重复取消都幂等。
  @discardableResult
  public func setActionItemCompleted(
    _ key: String,
    completed: Bool,
    at paths: MeetingPaths
  ) throws -> MeetingMetadata {
    try mutateMetadata(at: paths) {
      let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else { return }
      var keys = $0.completedActionItems ?? []
      if completed {
        guard !keys.contains(trimmed) else { return }
        keys.append(trimmed)
      } else {
        keys.removeAll { $0 == trimmed }
      }
      $0.completedActionItems = keys.isEmpty ? nil : keys
    }
  }

  /// 单段说话人更正(N2)。`name` 为空即撤销这一段的覆盖,回落到全局映射。
  /// 与全局改名一样只写本机署名库,`transcript.md` 一个字节都不碰。
  public func setSpeakerOverride(
    _ name: String?,
    forSegment key: String,
    selectedLabel: Bool = false,
    at paths: MeetingPaths,
    expectedTranscriptFingerprint: String? = nil,
    person: UUID? = nil
  ) throws -> MeetingMetadata {
    try updateLocalNames(at: paths, expected: expectedTranscriptFingerprint) {
      let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !key.isEmpty else { return }
      let value = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      var correction: LocalSpeakerNames.Correction =
        value.isEmpty ? .cleared : (selectedLabel ? .label(value) : .text(value))
      if $0.mixedLines.contains(key) || (selectedLabel && !value.isEmpty) {
        let raw = try readTranscriptSnapshot(at: paths)
        let lines = TranscriptSpeakerNaming.rows(in: raw.transcript ?? "").compactMap { row -> TranscriptSpeechLine? in
          if case .speech(let line) = row { return line }
          return nil
        }
        if let line = lines.first(where: { $0.overrideKey == key }) {
          $0.dropUnusableSpans(of: line)
          if correction == .label(line.originalSpeaker) {
            let now = $0.correction(
              for: line, legacy: raw.metadata.speakerOverrides ?? [:], labels: Set(lines.map(\.originalSpeaker)))
            correction = $0.correctionToOriginal(of: line, from: now)
          }
        }
      }
      $0.setCorrection(correction, for: key, person: person)
    }
  }

  /// 精转提交权威转写时整表刷新来源统计；空结果会清掉上一轮统计。
  @discardableResult
  func recordSpeakerChannelStats(
    _ stats: [String: SpeakerChannelStats],
    at paths: MeetingPaths,
    ifCurrentRecovery expected: PostMeetingRecoveryCandidate? = nil
  ) throws -> MeetingMetadata {
    try mutateMetadata(at: paths) {
      try Self.requireCurrentRecovery(expected, in: $0)
      guard !$0.finalized else {
        throw MeetingStoreError.finalized
      }
      $0.speakerChannelStats = stats.isEmpty ? nil : stats
    }
  }

  /// 精转提交权威转写时整表刷新句级声学观测；空结果清掉上一轮观测。
  @discardableResult
  func recordSpeakerAcousticObservations(
    _ observations: [String: [SpeakerAcousticObservation]],
    at paths: MeetingPaths,
    ifCurrentRecovery expected: PostMeetingRecoveryCandidate? = nil
  ) throws -> MeetingMetadata {
    try mutateMetadata(at: paths) {
      try Self.requireCurrentRecovery(expected, in: $0)
      guard !$0.finalized else {
        throw MeetingStoreError.finalized
      }
      $0.speakerAcousticObservations = observations.isEmpty ? nil : observations
    }
  }

  /// 录制中整表刷新麦克风暂停区间；空数组恢复为旧档兼容的 nil。
  @discardableResult
  public func recordMicrophonePauseIntervals(
    _ intervals: [MicrophonePauseInterval],
    at paths: MeetingPaths
  ) throws -> MeetingMetadata {
    try mutateMetadata(at: paths) {
      $0.microphonePauseIntervals = intervals.isEmpty ? nil : intervals
    }
  }

  /// 录制中整表刷新睡眠暂停记录；空数组恢复为旧档兼容的 nil。
  @discardableResult
  public func recordSleepPauses(
    _ pauses: [SleepPause],
    at paths: MeetingPaths
  ) throws -> MeetingMetadata {
    try mutateMetadata(at: paths) {
      $0.sleepPauses = pauses.isEmpty ? nil : pauses
    }
  }

  /// 录制中刷新系统声录制范围（开录、扩集、回退时）；只写 `meeting.json`。
  @discardableResult
  public func recordSystemAudioScope(
    _ scope: SystemAudioScopeRecord,
    at paths: MeetingPaths
  ) throws -> MeetingMetadata {
    try mutateMetadata(at: paths) { $0.systemAudioScope = scope }
  }

  /// 新增一段纪要排除区间；只写 `meeting.json`，不触碰权威转写或母带。
  @discardableResult
  public func addExcludedRange(
    start: TimeInterval,
    end: TimeInterval? = nil,
    reason: String? = nil,
    origin: String,
    at paths: MeetingPaths,
    expectedTranscriptFingerprint: String? = nil,
    transcriptLineKeys: [String]? = nil
  ) throws -> ExcludedRange {
    try append(
      ExcludedRange(
        start: start, end: end, reason: reason, origin: origin, transcriptLineKeys: transcriptLineKeys),
      at: paths, expectedTranscriptFingerprint: expectedTranscriptFingerprint)
  }

  /// 会中右键排除一个话题或一条要点，记成一条，撤销时一起回来。
  /// 首尾给不认识 `topic` 的旧版 App：终点是最后一个该拿掉的整秒，旧版两头都算，也碰不到下一句。
  /// 原话都和别的内容共用时没有时间段可记，首尾写在会前，照约定不排除任何原话。
  @discardableResult
  public func addExcludedTopic(_ topic: ExcludedTopic, at paths: MeetingPaths) throws -> ExcludedRange {
    let last = topic.chat.map { max($0.start, $0.wholeSeconds.upperBound + 0.999) }.max()
    return try append(
      ExcludedRange(start: topic.chat.first?.start ?? -1, end: last ?? -1, origin: "bulletMark", topic: topic),
      at: paths, expectedTranscriptFingerprint: nil)
  }

  private func append(
    _ excludedRange: ExcludedRange, at paths: MeetingPaths, expectedTranscriptFingerprint: String?
  ) throws -> ExcludedRange {
    var receipt = excludedRange
    _ = try mutateMetadata(at: paths) {
      try requireTranscriptFingerprint(expectedTranscriptFingerprint, at: paths)
      var ranges = $0.excludedRanges ?? []
      if let item = excludedRange.topic?.itemID, let existing = ranges.first(where: { $0.topic?.itemID == item }) {
        receipt = existing
        return
      }
      ranges.append(excludedRange)
      $0.excludedRanges = ranges
    }
    return receipt
  }

  /// 给会中尚未封口的排除区间补上结束时刻；找不到 id 时保持原样。
  @discardableResult
  public func closeExcludedRange(
    id: UUID,
    end: TimeInterval,
    at paths: MeetingPaths
  ) throws -> MeetingMetadata {
    try mutateMetadata(at: paths) {
      guard
        var ranges = $0.excludedRanges,
        let index = ranges.firstIndex(where: { $0.id == id })
      else {
        return
      }
      ranges[index].end = end
      $0.excludedRanges = ranges
    }
  }

  @discardableResult
  public func removeExcludedRange(
    id: UUID,
    at paths: MeetingPaths,
    expectedTranscriptFingerprint: String? = nil
  ) throws -> MeetingMetadata {
    try mutateMetadata(at: paths) {
      try requireTranscriptFingerprint(expectedTranscriptFingerprint, at: paths)
      guard var ranges = $0.excludedRanges else { return }
      // 旧会议可能为同一要点写过多条记录。
      if let item = ranges.first(where: { $0.id == id })?.topic?.itemID {
        ranges.removeAll { $0.topic?.itemID == item }
      } else {
        ranges.removeAll { $0.id == id }
      }
      $0.excludedRanges = ranges.isEmpty ? nil : ranges
    }
  }

  /// `label` 必须是权威转写里的原始说话人标签；为空时不写入。
  @discardableResult
  public func setSpeakerExcluded(
    _ label: String,
    excluded: Bool,
    at paths: MeetingPaths,
    expectedTranscriptFingerprint: String? = nil
  ) throws -> MeetingMetadata {
    try mutateMetadata(at: paths) {
      try requireTranscriptFingerprint(expectedTranscriptFingerprint, at: paths)
      let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else { return }
      var speakers = $0.excludedSpeakers ?? []
      if excluded {
        if !speakers.contains(trimmed) {
          speakers.append(trimmed)
        }
      } else {
        speakers.removeAll { $0 == trimmed }
      }
      $0.excludedSpeakers = speakers.isEmpty ? nil : speakers
    }
  }

  @discardableResult
  public func clearPostMeetingDiagnostics(
    at paths: MeetingPaths, expecting run: PostMeetingRecoveryRun? = nil
  ) throws -> MeetingMetadata {
    try mutateMetadata(at: paths) {
      if let run, PostMeetingRecoveryRun($0) != run { throw PostMeetingRecoveryError.superseded }
      try Self.requireCompositionRestartAllowed($0, admission: nil)
      guard !$0.hasCloudRunAwaitingFirstRequest,
        PostMeetingRecoveryBinding(metadata: $0)?.action != .resubmit
      else { return }
      $0.clearPostMeetingDiagnostics()
    }
  }

  /// 散会清诊断和延后开工都要在锁内检查。旧的收费确认不能代替本次手动准入。
  private static func requireCompositionRestartAllowed(_ metadata: MeetingMetadata, admission: UUID?) throws {
    guard metadata.postMeetingStageHistory?.contains(where: { $0.stage == "compositionStopped" }) == true
    else { return }
    guard let admission, metadata.cloudRerunAdmitted?.id == admission
    else { throw PostMeetingRecoveryError.superseded }
  }

  /// Persist the new admission while the preceding run still owns its metadata and output files.
  func admitCloudRerun(
    at paths: MeetingPaths, expecting binding: PostMeetingRecoveryBinding? = nil, intent: String? = nil,
    approval: CloudTranscriptionApproval? = nil
  ) throws -> UUID? {
    try synchronized {
      var metadata = try read(from: paths)
      try approval?.requireOriginal(in: metadata)
      try Self.requireRecoveryBinding(binding, in: metadata)
      guard !metadata.finalized else { throw MeetingStoreError.finalized }
      // 导入链式重转不能替已经终止的合成领新准入。无编号继续仍须在开工锁内复核。
      if approval == nil && binding == nil {
        try Self.requireCompositionRestartAllowed(metadata, admission: nil)
      }
      // D3 already has durable protection. This attempt does not own that protection.
      guard !metadata.hasCloudRunAwaitingFirstRequest,
        PostMeetingRecoveryBinding(metadata: metadata)?.action != .resubmit
      else { return nil }
      let admission = CloudRerunAdmission(id: UUID(), intent: intent)
      metadata.cloudRerunAdmitted = admission
      try write(metadata, to: paths)
      return admission.id
    }
  }

  /// After the new generation begins, the pipeline owns settlement.
  ///
  /// Returns false when the claim is no longer on disk.
  @discardableResult
  func settleCloudRerunAdmission(
    _ claim: UUID, at paths: MeetingPaths,
    failure: (reason: String, cause: PostMeetingFailureCause?)? = nil
  ) throws -> Bool {
    try synchronized {
      var metadata = try read(from: paths)
      guard metadata.cloudRerunAdmitted?.id == claim else { return false }
      metadata.cloudRerunAdmitted = nil
      // A preceding run with recorded jobs still owns the persisted result and diagnostics.
      if let failure, metadata.postMeetingRecoveryJobs.isEmpty {
        Self.markPostMeetingFailed(&metadata, reason: failure.reason, cause: failure.cause, at: Date())
      }
      try write(metadata, to: paths)
      return true
    }
  }

  @discardableResult
  public func beginPostMeetingProcessing(
    at paths: MeetingPaths, startingCloudTranscription: Bool = false,
    runIntent: String? = nil, language: BatchLanguageDecision? = nil,
    replacingRecovery binding: PostMeetingRecoveryBinding? = nil, cloudRerunAdmission: UUID? = nil,
    keepingRequestIDs: [AudioSource: String] = [:]
  ) throws -> MeetingMetadata {
    try beginPostMeetingProcessing(
      at: paths, startingCloudTranscription: startingCloudTranscription, runIntent: runIntent, language: language,
      replacingRecovery: binding, cloudRerunAdmission: cloudRerunAdmission,
      keepingRequestIDs: keepingRequestIDs, approval: nil)
  }

  func beginPostMeetingProcessing(
    at paths: MeetingPaths, startingCloudTranscription: Bool,
    runIntent: String?, language: BatchLanguageDecision?,
    replacingRecovery binding: PostMeetingRecoveryBinding?, cloudRerunAdmission: UUID?,
    keepingRequestIDs: [AudioSource: String], approval: CloudTranscriptionApproval?,
    confirmationSource: CloudConfirmation.Source? = nil, requiresNoCloudJob: Bool = false,
    service: String? = nil, claim: PostMeetingRunClaim? = nil, probe: PostMeetingRunClaim? = nil
  ) throws -> MeetingMetadata {
    try synchronized {
      var file = CloudConfirmation.File.undecidable
      var kept: [PostMeetingPendingSubmission] = []
      var submittedService: String?
      var origin = approval == nil ? confirmationSource : .manual
      var decision = language
      // 开工前只列这一次目录：判断能不能开工和本轮的基准用同一份，判完才到的副本不会被收进基准。
      let copies = SyncConflict.copies(at: paths)
      let started = try rewrite(at: paths) {
        guard !$0.finalized else {
          throw MeetingStoreError.finalized
        }
        try Self.requireRecoveryBinding(binding, in: $0)
        // 散会新任务碰到同步来的原单，不能清掉它另建一单。
        if requiresNoCloudJob, !isFirstStop($0, at: paths) { throw PostMeetingRecoveryError.superseded }
        // 散会新单也是自动的：六类冲突副本有任意一份，或目录列不出来，都不收费。
        if requiresNoCloudJob, copies?.isEmpty != true { throw PostMeetingRecoveryError.superseded }
        if let cloudRerunAdmission, $0.cloudRerunAdmitted?.id != cloudRerunAdmission {
          throw PostMeetingRecoveryError.superseded
        }
        let admitted = $0.cloudRerunAdmitted
        let current = $0
        // 批准算谁的按写盘前的任务判，只扣除本次自己的准入。
        var previous = $0
        if cloudRerunAdmission != nil { previous.cloudRerunAdmitted = nil }
        file = CloudConfirmation.file(for: previous, at: paths)
        // 第 4 行优先于批准和本次确认（转写方式票 22）。别处已准入的是另一单，留下的旧记录不作数。
        if let binding, admitted == nil,
          hasDisputedRecord($0, copies: copies, at: paths) || $0.hasPendingSubmissionWithReceipt
            || (approval == nil && $0.hasUnknownPostMeetingStage)
            || probe.map({ !isUnchanged(since: $0, current, copies: copies, at: paths) }) == true
        {
          awaitConfirmation(at: paths, for: binding)
          throw CloudConfirmationRequired()
        }
        var continuingAdmission = false
        let recorded = CloudConfirmation.current(for: $0, copies: copies, at: paths)
        submittedService = recorded?.service
        if let approval {
          // 在清旧代次之前，以提交要用的语种和锁内的原单核对。
          try approval.requireOriginal(in: previous)
          guard let language else { throw PostMeetingRecoveryError.superseded }
          try approval.requireUpload(language: language)
          if binding == nil {
            let source = try transcriptSnapshot(at: paths, metadata: previous).verifiedSource
            guard approval.action == .forSource(source) else { throw PostMeetingRecoveryError.superseded }
          } else if case let .recovery(confirmed) = approval.action {
            // 交接前退出留下的准入仍属原绑定。只认本次确认，不把旧准入当成新申请。
            continuingAdmission = cloudRerunAdmission == nil && admitted != nil
              && confirmed == binding && confirmed.action == .resubmit && confirmed.jobs.isEmpty
              && $0.postMeetingMicrophoneRequestID == nil && $0.postMeetingSystemRequestID == nil
          }
        } else if let binding, confirmationSource != nil {
          // 解析配置、查原单期间可能有同步。用开始这次提交的同一份元数据再验，不能拿新速记改写原决定。
          guard let language, let record = recorded, record.allows(language),
            // 「查无」只对提交时那个服务和应用算数。证明不了是同一个，就不补交。
            !$0.hasUncertainPostMeetingSubmission || (service != nil && record.service == service)
          else {
            awaitConfirmation(at: paths, for: binding)
            throw CloudConfirmationRequired()
          }
          origin = record.source
          decision = record.decision
        }
        if startingCloudTranscription && !continuingAdmission {
          try Self.requireCompositionRestartAllowed($0, admission: approval == nil ? nil : cloudRerunAdmission)
        }
        kept = ($0.postMeetingPendingSubmissions ?? []).filter { keepingRequestIDs[$0.source] == $0.requestID }
        $0.clearPostMeetingDiagnostics()
        // 待核带着原模型和日语会议各段的号，留到新的提交登记。停在上传途中再重启，还要按它先查。
        $0.postMeetingPendingSubmissions = kept.isEmpty ? nil : kept
        // 沿用的任务号和清理同一笔写回：停在合成、上传之前退出也不丢，下次仍用它。
        $0.postMeetingMicrophoneRequestID = keepingRequestIDs[.me]
        $0.postMeetingSystemRequestID = keepingRequestIDs[.others]
        let highestGeneration = max(
          $0.postMeetingRunGeneration ?? 0,
          ($0.postMeetingRemoteObjects ?? []).compactMap(\.runGeneration).max() ?? 0
        )
        $0.cloudRerunAdmitted = nil
        $0.postMeetingRunGeneration = highestGeneration + 1
        $0.postMeetingRunIntent = admitted == nil ? runIntent : admitted?.intent
        if let decision { $0.batchLanguageDecision = decision }
        $0.status = .processing
        // 云端管线用首条阶段接替准入标记，与新代次一起落盘。
        if startingCloudTranscription { $0.appendPostMeetingStage("processingStarted") }
      }
      let record = origin.flatMap { origin in
        decision.flatMap {
          CloudConfirmation(
            started, at: paths, source: origin, decision: $0, service: kept.isEmpty ? nil : submittedService)
        }
      }
      let saved = CloudConfirmation.replace(file, with: record, at: paths)
      if let claim { try beginRun(claim, started, approval: saved, copies: copies, since: probe, at: paths) }
      return started
    }
  }

  /// Starts the local run atomically, while preserving the preceding cloud evidence.
  func beginPostMeetingProcessing(at paths: MeetingPaths, liveTranscript expected: PostMeetingRecoveryRun)
    throws -> MeetingMetadata
  {
    try mutateMetadata(at: paths) {
      try Self.requireCurrentRun(expected, in: $0)
      $0.clearPostMeetingFailureBanner()
      $0.postMeetingStageHistory = nil
      $0.postMeetingRunIntent = nil
      $0.status = .processing
      $0.appendPostMeetingStage("processingStarted", detail: TranscriptSource.liveTranscript)
    }
  }

  /// 续查开始只清失败横幅并恢复 processing；绝不能调用 `clearPostMeetingDiagnostics()`，
  /// 因为 request_id 正是跨重启继续查询的唯一任务身份。
  ///
  /// `automatic`：App 启动时自己发起的只核对、不写盘，盘上留着上次的失败，等真有进展再写。
  /// 不然没配存储、断着网时每次打开都重写一遍，同步时显得比另一台电脑的新。中途退出不影响下次接着查。
  @discardableResult
  public func beginPostMeetingRecovery(
    _ candidate: PostMeetingRecoveryCandidate, automatic: Bool = false
  ) throws -> MeetingMetadata {
    try synchronized {
      var metadata = try read(from: candidate.paths)
      try Self.requireCurrentRecovery(candidate, in: metadata)
      try Self.requireRecoveryBinding(candidate.binding, in: metadata)
      metadata.postMeetingFailureReason = nil
      metadata.postMeetingFailureLogID = nil
      metadata.postMeetingFailureCause = nil
      metadata.postMeetingFailedAt = nil
      metadata.status = .processing
      if !automatic { try write(metadata, to: candidate.paths) }
      return metadata
    }
  }

  /// 云端返回后、任何产物写盘前都重新读 meeting.json 做同一份快照校验。
  @discardableResult
  public func requireCurrentPostMeetingRecovery(
    _ candidate: PostMeetingRecoveryCandidate
  ) throws -> MeetingMetadata {
    try synchronized {
      let metadata = try read(from: candidate.paths)
      try Self.requireCurrentRecovery(candidate, in: metadata)
      return metadata
    }
  }

  @discardableResult
  public func recordPostMeetingRequestID(
    _ requestID: String,
    source: AudioSource,
    at paths: MeetingPaths,
    ifCurrentRun run: PostMeetingRecoveryRun? = nil,
    replacing current: String? = nil
  ) throws -> MeetingMetadata {
    try updateCloudJob(at: paths) {
      guard !$0.finalized else {
        throw MeetingStoreError.finalized
      }
      try Self.requireCurrentJob(current, source: source, run: run, in: $0)
      // 换成新号以后，旧号的待核已经不说明这一路。
      if !$0.isCurrentJob(requestID, source: source) { Self.removePendingSubmission(for: source, in: &$0) }
      switch source {
      case .me:
        $0.postMeetingMicrophoneRequestID = requestID
      case .others:
        $0.postMeetingSystemRequestID = requestID
      }
    }
  }

  /// 提交成功的证据一次落盘(08-13 可观测单 R2):实际任务身份(provider 可能忽略注入
  /// 或返回服务端 task_id,以返回值为准覆盖)、提交时刻与「submitted」阶段事件同一笔写入,
  /// 避免两次写盘之间进程死亡留下「已提交却无凭据」的半状态。
  @discardableResult
  public func recordPostMeetingSubmission(
    requestID: String,
    source: AudioSource,
    submittedAt: Date = Date(),
    at paths: MeetingPaths,
    ifCurrentRun run: PostMeetingRecoveryRun? = nil,
    replacing current: String? = nil
  ) throws -> MeetingMetadata {
    try updateCloudJob(at: paths) {
      guard !$0.finalized else {
        throw MeetingStoreError.finalized
      }
      try Self.requireCurrentJob(current, source: source, run: run, in: $0)
      switch source {
      case .me:
        $0.postMeetingMicrophoneRequestID = requestID
      case .others:
        $0.postMeetingSystemRequestID = requestID
      }
      $0.postMeetingSubmittedAt = submittedAt
      Self.removePendingSubmission(for: source, in: &$0)
      $0.appendPostMeetingStage(
        "submitted",
        at: submittedAt,
        detail: "request_id 后 8 位:\(String(requestID.suffix(8)))"
      )
    }
  }

  /// 票 27:提交请求发出**之前**一笔写入任务身份、「未确认提交」记录与 `submitting` 阶段。
  /// 写不进去就不提交(调用方按提交前失败处理)。此后进程死掉、超时或断线,启动时都按原 ID 去查。
  /// `service`：这次提交用的服务和应用，记进批准。证明不了时为 nil。
  @discardableResult
  public func recordPostMeetingSubmissionAttempt(
    _ attempt: PostMeetingPendingSubmission,
    at paths: MeetingPaths,
    ifCurrentRun run: PostMeetingRecoveryRun? = nil,
    service: String? = nil
  ) throws -> MeetingMetadata {
    try updateCloudJob(at: paths, service: .some(service)) {
      guard !$0.finalized else {
        throw MeetingStoreError.finalized
      }
      try Self.requireCurrentJob(attempt.requestID, source: attempt.source, run: run, in: $0)
      switch attempt.source {
      case .me:
        $0.postMeetingMicrophoneRequestID = attempt.requestID
      case .others:
        $0.postMeetingSystemRequestID = attempt.requestID
      }
      Self.removePendingSubmission(for: attempt.source, in: &$0)
      $0.postMeetingPendingSubmissions = ($0.postMeetingPendingSubmissions ?? []) + [attempt]
      $0.appendPostMeetingStage("submitting", at: attempt.sentAt)
    }
  }

  /// 火山明确拒绝了这笔提交(或确认没受理、本轮不再重交):删掉「未确认提交」记录。
  @discardableResult
  public func clearPostMeetingSubmissionAttempt(
    source: AudioSource,
    detail: String,
    at paths: MeetingPaths,
    ifCurrentRun run: PostMeetingRecoveryRun? = nil,
    requestID: String? = nil
  ) throws -> MeetingMetadata {
    try updateCloudJob(at: paths) {
      try Self.requireCurrentJob(requestID, source: source, run: run, in: $0)
      Self.removePendingSubmission(for: source, in: &$0)
      $0.appendPostMeetingStage("submitRejected", detail: detail)
    }
  }

  /// 提交结果不明,本轮暂时查不清(查询失败):记一条阶段,「未确认提交」记录原样留着。
  @discardableResult
  public func recordPostMeetingSubmissionUnresolved(
    detail: String,
    at paths: MeetingPaths,
    ifCurrentRecovery expected: PostMeetingRecoveryCandidate? = nil
  ) throws -> MeetingMetadata {
    try synchronized {
      var metadata = try read(from: paths)
      try Self.requireCurrentRecovery(expected, in: metadata)
      // 上次也是查不清、失败，中间没有别的进展：不再添一条一样的。
      let last = metadata.postMeetingStageHistory?.last { $0.stage != "failed" }
      if last?.stage == "submitUncertain", last?.detail == detail { return metadata }
      guard metadata.appendPostMeetingStage("submitUncertain", detail: detail) else {
        return metadata
      }
      try write(metadata, to: paths)
      return metadata
    }
  }

  /// 启动恢复按原 ID 查到了任务(票 27):每个来源换成确认后的任务身份(日语会议没交上的分段写成
  /// 占位)、删「未确认提交」记录、补提交时刻,和「submitConfirmed」阶段一笔写入。
  /// 仍要求续查快照没被取代(用户没在这期间手动重转)。
  @discardableResult
  public func confirmPostMeetingSubmissions(
    _ confirmed: [(source: AudioSource, requestID: String, sentAt: Date)],
    at paths: MeetingPaths,
    ifCurrentRecovery expected: PostMeetingRecoveryCandidate
  ) throws -> MeetingMetadata {
    try updateCloudJob(at: paths) {
      try Self.requireCurrentRecovery(expected, in: $0)
      for item in confirmed {
        switch item.source {
        case .me:
          $0.postMeetingMicrophoneRequestID = item.requestID
        case .others:
          $0.postMeetingSystemRequestID = item.requestID
        }
        Self.removePendingSubmission(for: item.source, in: &$0)
        $0.postMeetingSubmittedAt = $0.postMeetingSubmittedAt ?? item.sentAt
        $0.appendPostMeetingStage(
          "submitConfirmed",
          detail: "request_id 后 8 位:\(String(item.requestID.suffix(8)))")
      }
    }
  }

  /// 精转用量按 request_id 只记一次(票 27):提交结果不明后又确认受理、或重交撞上 45000001 再查到
  /// 原任务时,不给同一个任务记第二笔。`passes` 是这个任务计费的音频遍数(日语会议 2)。
  @discardableResult
  public func appendBatchUsageIfAbsent(
    _ usage: CloudUsageRecord,
    passes: Int,
    to paths: MeetingPaths,
    ifCurrentRecovery expected: PostMeetingRecoveryCandidate? = nil
  ) throws -> MeetingMetadata {
    try mutateMetadata(at: paths) {
      try Self.requireCurrentRecovery(expected, in: $0)
      $0.appendBatchUsageIfAbsent(usage, passes: passes)
    }
  }

  private static func removePendingSubmission(
    for source: AudioSource, in metadata: inout MeetingMetadata
  ) {
    guard var pending = metadata.postMeetingPendingSubmissions else { return }
    pending.removeAll { $0.source == source }
    metadata.postMeetingPendingSubmissions = pending.isEmpty ? nil : pending
  }

  /// 追加一条精转阶段事件(08-13 可观测单 R2)。相邻同名去重且**去重时不写盘**——
  /// 轮询期每 30s 调一次,只有 vendorState 真变化才落一笔。
  @discardableResult
  public func appendPostMeetingStageEvent(
    _ stage: String,
    detail: String? = nil,
    timestamp: Date = Date(),
    at paths: MeetingPaths,
    ifCurrentRecovery expected: PostMeetingRecoveryCandidate? = nil
  ) throws -> MeetingMetadata {
    try synchronized {
      var metadata = try read(from: paths)
      try Self.requireCurrentRecovery(expected, in: metadata)
      guard metadata.appendPostMeetingStage(stage, at: timestamp, detail: detail) else {
        return metadata
      }
      try write(metadata, to: paths)
      return metadata
    }
  }

  /// 上传前记一笔「待清理」。同一存储上的同名同址对象(重新精转)重置为待清理并更新代次与登记时间,
  /// 不重复记;换桶或换账号时 `objectURL` 不同,分别记账。旧代次不得覆盖已有更高代次。
  @discardableResult
  public func recordPostMeetingRemoteUpload(
    _ object: StoredObject,
    storageProviderID: String,
    runGeneration: Int? = nil,
    registeredAt: Date = Date(),
    at paths: MeetingPaths
  ) throws -> MeetingMetadata {
    try mutateMetadata(at: paths) {
      let resolvedGeneration = runGeneration ?? $0.postMeetingRunGeneration
      var objects = $0.postMeetingRemoteObjects ?? []
      let existing = objects.first(where: { $0.refers(to: object) })
      if let existing,
        let existingGeneration = existing.runGeneration,
        let incomingGeneration = resolvedGeneration,
        incomingGeneration < existingGeneration
      {
        return
      }
      let registered = PostMeetingRemoteObject(
        storageProviderID: storageProviderID,
        identifier: object.identifier,
        objectURL: object.objectURL,
        runGeneration: resolvedGeneration,
        registeredAt: Self.ledgerTimestamp(registeredAt))
      if let existing {
        RemoteObjectLedger.checkReplacement(of: existing, with: registered)
      }
      objects.removeAll { $0.refers(to: object) }
      objects.append(registered)
      $0.postMeetingRemoteObjects = objects
      $0.remoteAudioCleanupNoticeDismissed = nil
    }
  }

  /// 签名完成后、提交之前再登记一次时间(票 06):火山拿到的签名地址都签在这次写入之前,
  /// 保留期上界从这里算。只更新同址、同代次的待清理条目,时间只增不减。写盘失败由调用方按提交前失败处理。
  @discardableResult
  public func recordPostMeetingRemoteSigning(
    _ objects: [StoredObject],
    runGeneration: Int?,
    signedAt: Date = Date(),
    at paths: MeetingPaths,
    ifCurrentRun run: PostMeetingRecoveryRun? = nil,
    job: PostMeetingRecoveryJob? = nil
  ) throws -> MeetingMetadata {
    let stamp = Self.ledgerTimestamp(signedAt)
    return try mutateMetadata(at: paths) {
      if let job { try Self.requireCurrentJob(job.requestID, source: job.source, run: run, in: $0) }
      guard var ledger = $0.postMeetingRemoteObjects else { return }
      for index in ledger.indices {
        let entry = ledger[index]
        guard entry.state == .pending, entry.runGeneration == runGeneration,
          objects.contains(where: { entry.refers(to: $0) })
        else { continue }
        ledger[index].registeredAt = max(entry.registeredAt ?? stamp, stamp)
        RemoteObjectLedger.checkReplacement(of: entry, with: ledger[index])
      }
      $0.postMeetingRemoteObjects = ledger
    }
  }

  /// `meeting.json` 的日期是 ISO8601 秒精度,写盘会截掉小数秒。登记时间向上取整到整秒,
  /// 保证落盘值不早于真实时刻(否则过期判断可能早于签名地址失效最多 1 秒)。
  static func ledgerTimestamp(_ date: Date) -> Date {
    Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.up))
  }

  /// 发删除请求前复核账本与续查快照:同址条目仍为待清理且代次未变(续查时任务号未被替换)才允许发删。
  public func canDeleteRemoteObject(
    _ target: PostMeetingRemoteCleanupTarget,
    at paths: MeetingPaths,
    ifCurrentRecovery expected: PostMeetingRecoveryCandidate? = nil
  ) -> Bool {
    (try? synchronized {
      let metadata = try read(from: paths)
      try Self.requireCurrentRecovery(expected, in: metadata)
      guard let objects = metadata.postMeetingRemoteObjects else { return false }
      return objects.contains { target.matches($0) && $0.state == .pending }
    }) ?? false
  }

  /// 升级前无账本旧会议按名删除前的复核:续查仍未被抢占且账本里没有同址新上传条目才允许发删。
  public func canDeleteUnrecordedRemoteObject(
    _ object: StoredObject,
    at paths: MeetingPaths,
    ifCurrentRecovery expected: PostMeetingRecoveryCandidate? = nil
  ) -> Bool {
    (try? synchronized {
      let metadata = try read(from: paths)
      try Self.requireCurrentRecovery(expected, in: metadata)
      guard let objects = metadata.postMeetingRemoteObjects else { return true }
      return !objects.contains { $0.refers(to: object) }
    }) ?? false
  }

  /// 记一轮清理结果并核对代次:只有账本里同址条目的 `runGeneration` 仍与发删时的代次一致才更新
  /// (过期删除的目标还核对登记时间,票 06),
  /// 防止上一轮延迟回执把新一轮同名覆盖的条目标成已删除或写入旧失败原因。
  /// 失败回执只写到仍待清理的条目上(可靠性票 26):双声道续查两路各删同一批对象时,一路删成并记已删除后,
  /// 另一路整批写回的旧失败不得把它改回待清理。只有确认删除成功(含 404)才记已删除,同代次之后的失败已无意义。
  @discardableResult
  public func recordPostMeetingRemoteCleanup(
    deleted: [PostMeetingRemoteCleanupTarget],
    failed: [(PostMeetingRemoteCleanupTarget, PostMeetingRemoteObject.CleanupFailure)],
    at paths: MeetingPaths,
    ifCurrentRecovery expected: PostMeetingRecoveryCandidate? = nil
  ) throws -> MeetingMetadata {
    try synchronized {
      var metadata = try read(from: paths)
      try Self.requireCurrentRecovery(expected, in: metadata)
      guard var objects = metadata.postMeetingRemoteObjects,
        !deleted.isEmpty || !failed.isEmpty
      else {
        return metadata
      }
      for index in objects.indices {
        let entry = objects[index]
        if deleted.contains(where: { $0.matches(entry) }) {
          objects[index].state = .deleted
          objects[index].lastFailure = nil
        } else if entry.state == .pending,
          let failure = failed.first(where: { $0.0.matches(entry) })
        {
          objects[index].state = .pending
          objects[index].lastFailure = failure.1
        }
        RemoteObjectLedger.checkReplacement(of: entry, with: objects[index])
      }
      let clearedDismissal =
        !objects.contains(where: { $0.state == .pending })
        && metadata.remoteAudioCleanupNoticeDismissed != nil
      // 自动重试每次启动都会跑,删不到的原因没变时不重写 meeting.json。
      guard objects != metadata.postMeetingRemoteObjects || clearedDismissal else {
        return metadata
      }
      metadata.postMeetingRemoteObjects = objects
      if clearedDismissal {
        metadata.remoteAudioCleanupNoticeDismissed = nil
      }
      try write(metadata, to: paths)
      return metadata
    }
  }

  @discardableResult
  public func appendPostMeetingFailureAttempt(
    source: AudioSource,
    requestID: String,
    detail: String,
    failedAt: Date = Date(),
    at paths: MeetingPaths,
    ifCurrentRecovery expected: PostMeetingRecoveryCandidate? = nil
  ) throws -> MeetingMetadata {
    try mutateMetadata(at: paths) {
      try Self.requireCurrentRecovery(expected, in: $0)
      guard !$0.finalized else {
        throw MeetingStoreError.finalized
      }
      var attempts = $0.postMeetingFailureAttempts ?? []
      attempts.append(
        PostMeetingFailureAttempt(
          source: source,
          requestID: requestID,
          detail: detail,
          logID: Self.logID(in: detail),
          failedAt: failedAt
        )
      )
      $0.postMeetingFailureAttempts = attempts
    }
  }

  /// 恢复续查拿到供应商终态失败时，把对账尝试与既有失败横幅一次落盘。
  /// 避免两次写盘之间再次退出后留下“已有终态失败、却仍是 processing”的半状态。
  @discardableResult
  public func failPostMeetingRecoveryJob(
    source: AudioSource,
    requestID: String,
    detail: String,
    reason: String,
    failedAt: Date = Date(),
    at paths: MeetingPaths,
    ifCurrentRecovery expected: PostMeetingRecoveryCandidate
  ) throws -> MeetingMetadata {
    try mutateMetadata(at: paths) {
      try Self.requireCurrentRecovery(expected, in: $0)
      guard !$0.finalized else {
        throw MeetingStoreError.finalized
      }
      var attempts = $0.postMeetingFailureAttempts ?? []
      attempts.append(
        PostMeetingFailureAttempt(
          source: source,
          requestID: requestID,
          detail: detail,
          logID: Self.logID(in: detail),
          failedAt: failedAt
        )
      )
      $0.postMeetingFailureAttempts = attempts
      $0.status = .failed
      $0.postMeetingFailureCause = PostMeetingFailureAdvice.volcengine(
        code: PostMeetingFailureAdvice.volcengineCode(in: detail))
      $0.postMeetingFailureReason = reason
      $0.postMeetingFailureLogID = Self.logID(in: reason)
      $0.postMeetingFailedAt = failedAt
      if expected.run != nil { $0.postMeetingRunIntent = nil }
      if $0.postMeetingStageHistory != nil {
        $0.appendPostMeetingStage("failed", at: failedAt, detail: reason)
      }
    }
  }

  /// 成功收尾**不再清任务身份**(08-13 可观测单 R2):request_id、submittedAt 与阶段史
  /// 长期保留在 meeting.json 作对账凭据;只清失败横幅与局部缺失提示,并原子补一条
  /// 「done」阶段事件。已 completed 的会议不会再被启动扫描当 pending(状态守卫在先)。
  @discardableResult
  public func finishPostMeetingProcessing(
    at paths: MeetingPaths,
    ifCurrentRecovery expected: PostMeetingRecoveryCandidate? = nil,
    ifCurrentRun run: PostMeetingRecoveryRun? = nil,
    manualEnglishFailure: PartialArtifactFailure? = nil
  ) throws -> MeetingMetadata {
    try mutateMetadata(at: paths) {
      try Self.requireCurrentRecovery(expected, in: $0)
      try Self.requireCurrentRun(run, in: $0)
      $0.clearPostMeetingFailureBanner()
      if run != nil || expected?.run != nil { $0.postMeetingRunIntent = nil }
      if let manualEnglishFailure {
        $0.partialArtifactFailures = [manualEnglishFailure]
      }
      if !$0.finalized {
        $0.status = .completed
      }
      if $0.postMeetingStageHistory != nil {
        $0.appendPostMeetingStage("done")
      }
    }
  }

  /// 主产物已成功、附加产物失败时落盘局部缺失记录。
  ///
  /// **红线**:只写 `partialArtifactFailures`,绝不触碰 `postMeetingFailureAttempts`——
  /// attempts 是续查终态失败账本;往这里塞会让启动自动续查把会议当「已终态失败」跳过。
  @discardableResult
  public func recordPartialArtifactFailures(
    _ failures: [PartialArtifactFailure],
    at paths: MeetingPaths,
    ifCurrentRecovery expected: PostMeetingRecoveryCandidate? = nil,
    ifCurrentRun run: PostMeetingRecoveryRun? = nil
  ) throws -> MeetingMetadata {
    try mutateMetadata(at: paths) {
      try Self.requireCurrentRecovery(expected, in: $0)
      try Self.requireCurrentRun(run, in: $0)
      guard !$0.finalized else {
        throw MeetingStoreError.finalized
      }
      guard !failures.isEmpty else {
        $0.partialArtifactFailures = nil
        return
      }
      $0.partialArtifactFailures = failures
    }
  }

  /// 附加产物重试成功后清掉对应局部失败条目。
  @discardableResult
  public func clearPartialArtifactFailure(
    artifact: String,
    at paths: MeetingPaths
  ) throws -> MeetingMetadata {
    try mutateMetadata(at: paths) {
      $0.clearPartialArtifactFailure(artifact: artifact)
    }
  }

  /// 纪要 LLM 调用失败留痕(08-20 传输韧性单 R2):每一跳失败追加一条,只追加不清理。
  ///
  /// **红线**:与 `recordPartialArtifactFailures` 同款——绝不触碰
  /// `postMeetingFailureAttempts`,那是 ASR 续查终态账本,写错会让启动自动续查
  /// 把会议当「已终态失败」跳过。
  @discardableResult
  public func appendMinutesFailure(
    _ failure: MinutesFailureAttempt,
    at paths: MeetingPaths,
    ifCurrentRecovery expected: PostMeetingRecoveryCandidate? = nil
  ) throws -> MeetingMetadata {
    try mutateMetadata(at: paths) {
      try Self.requireCurrentRecovery(expected, in: $0)
      var attempts = $0.minutesFailureAttempts ?? []
      attempts.append(failure)
      $0.minutesFailureAttempts = attempts
    }
  }

  /// 单独生成纪要失败时记下原因，重开后还说得出来。已有纪要可看的不记：旧纪要还能用，当次提示就够了。
  func recordMinutesFailure(_ failure: MinutesFailure, meetingID: UUID?, at paths: MeetingPaths) throws {
    try synchronized {
      var metadata = try read(from: paths)
      guard !metadata.finalized, meetingID == nil || metadata.id == meetingID, !paths.hasFormalMinutes
      else { return }
      metadata.minutesFailure = failure
      try write(metadata, to: paths)
    }
  }

  /// 散会时把会中出过的问题并进 meeting.json(按类别加原因合并,次数相加)。
  /// 已定稿的会议也照写:这是事实留痕,不改纪要。
  @discardableResult
  public func recordInMeetingFailures(
    _ records: [InMeetingFailureRecord],
    at paths: MeetingPaths
  ) throws -> MeetingMetadata {
    guard !records.isEmpty else { return try read(from: paths) }
    return try mutateMetadata(at: paths) {
      $0.inMeetingFailures = InMeetingFailureRecord.merging($0.inMeetingFailures ?? [], with: records)
    }
  }

  /// 预写号只属于本次合成。单清编号仍会成为「待首次提交」，故同笔记录本地终止。
  func stopUnsubmittedComposition(
    at paths: MeetingPaths, claim: PostMeetingRunClaim, requestID: String, failure: any Error
  ) throws {
    try synchronized {
      try requireRun(claim, at: paths)
      let stopped = try writeRun(claim, at: paths) {
        try mutateMetadata(at: paths) {
          guard claim.owner?.stillOwns($0) == true, !$0.finalized, $0.status == .processing,
            $0.cloudRerunAdmitted == nil, $0.postMeetingPendingSubmissions?.isEmpty != false,
            $0.postMeetingSystemRequestID == requestID, $0.postMeetingMicrophoneRequestID == nil,
            $0.hasNeverSubmittedPostMeetingJob
          else { throw PostMeetingRecoveryError.superseded }
          $0.postMeetingSystemRequestID = nil
          $0.postMeetingRunIntent = nil
          $0.appendPostMeetingStage("compositionStopped")
          Self.markPostMeetingFailed(
            &$0, reason: failure.localizedDescription,
            cause: PostMeetingFailureAdvice.classify(failure, step: nil), at: Date())
        }
      }
      // 外层失败处理仍要核对归属。清掉本次预写号也要同步更新本轮自己的身份。
      claim.didStopComposition(stopped)
    }
  }

  /// `cause` 跟着它被记下时的那句 `reason` 走:管线带着失败步骤先写一次精确原因,
  /// 协调者随后用同一句 reason 兜底再写时不得把它覆盖成不分步骤的结果。
  @discardableResult
  public func failPostMeetingProcessing(
    reason: String,
    cause: PostMeetingFailureCause? = nil,
    failedAt: Date = Date(),
    at paths: MeetingPaths,
    ifCurrentRecovery expected: PostMeetingRecoveryCandidate? = nil,
    ifCurrentRun run: PostMeetingRecoveryRun? = nil
  ) throws -> MeetingMetadata {
    try mutateMetadata(at: paths) {
      try Self.requireCurrentRecovery(expected, in: $0)
      try Self.requireCurrentRun(run, in: $0)
      guard !$0.finalized else { return }
      let recorded = $0
      Self.markPostMeetingFailed(&$0, reason: reason, cause: cause, at: failedAt)
      if (run != nil || expected?.run != nil),
        $0.hasTerminalFailureForCurrentPostMeetingJobs
          || ($0.postMeetingRecoveryJobs.isEmpty && !$0.hasCloudRunAwaitingFirstRequest)
      {
        $0.postMeetingRunIntent = nil
      }
      // 和盘上记着的是同一次失败，只差时间：没有进展，留着原来那份。
      var repeated = $0
      repeated.postMeetingFailedAt = recorded.postMeetingFailedAt
      if repeated == recorded, recorded.postMeetingFailedAt != nil { $0 = recorded }
    }
  }

  private static func markPostMeetingFailed(
    _ metadata: inout MeetingMetadata, reason: String, cause: PostMeetingFailureCause?, at failedAt: Date
  ) {
    guard !metadata.finalized else { return }
    let keepsRecordedCause =
      metadata.postMeetingFailureReason == reason && metadata.postMeetingFailureCause != nil
    if !keepsRecordedCause { metadata.postMeetingFailureCause = cause }
    metadata.status = .failed
    // 混了两场会这句不落盘：分开以后没有东西会来改它。
    metadata.postMeetingFailureReason =
      reason == MeetingStoreError.mixedMeetings.localizedDescription ? nil : reason
    metadata.postMeetingFailureLogID = Self.logID(in: reason)
    metadata.postMeetingFailedAt = failedAt
    if metadata.postMeetingStageHistory != nil {
      metadata.appendPostMeetingStage("failed", at: failedAt, detail: reason)
    }
  }

  /// 录制和收尾按开录时的目录写。目录可能已被移走、换成另一场，核对编号和写入在同一把锁里，不符就抛错不写。
  package func writeIfSameMeeting<T>(_ id: UUID, at paths: MeetingPaths, _ body: () throws -> T) throws -> T {
    try synchronized {
      try MeetingIdentity.verify(directory: paths.directory, expected: id)
      return try body()
    }
  }

  @discardableResult
  public func mutateMetadata(
    at paths: MeetingPaths,
    _ mutation: (inout MeetingMetadata) throws -> Void
  ) throws -> MeetingMetadata {
    try synchronized {
      var previous: MeetingMetadata?
      let metadata = try rewrite(at: paths) {
        previous = $0
        try mutation(&$0)
      }
      if let previous,
        PostMeetingRecoveryRun(previous) != PostMeetingRecoveryRun(metadata)
          || (PostMeetingRecoveryBinding(metadata: previous) != nil && PostMeetingRecoveryBinding(metadata: metadata) == nil)
      {
        endCloudConfirmation(of: previous, at: paths)
      }
      return metadata
    }
  }

  private func rewrite(
    at paths: MeetingPaths, _ mutation: (inout MeetingMetadata) throws -> Void
  ) throws -> MeetingMetadata {
    try synchronized {
      var metadata = try read(from: paths)
      try mutation(&metadata)
      try write(metadata, to: paths)
      return metadata
    }
  }

  @discardableResult
  public func setFinalized(
    _ finalized: Bool,
    at paths: MeetingPaths
  ) throws -> MeetingMetadata {
    try mutateMetadata(at: paths) {
      $0.finalized = finalized
    }
  }

  /// 英文流式临时文件:`minutes-en.md.partial`。不进版本历史(既有产品决策)。
  public func englishMinutesStreamingPartialURL(at paths: MeetingPaths) -> URL {
    paths.minutesEnglish.appendingPathExtension(MinutesHistoryWriter.streamingPartialSuffix)
  }

  /// 英文触发生成即建临时文件;定稿只写 `minutes-en.md`,绝不碰 `minutes.md`。
  public func beginStreamingEnglishMinutes(
    at paths: MeetingPaths,
    ifCurrentRecovery expected: PostMeetingRecoveryCandidate? = nil
  ) throws -> URL {
    try synchronized {
      let metadata = try read(from: paths)
      try Self.requireCurrentRecovery(expected, in: metadata)
      guard !metadata.finalized else {
        throw MeetingStoreError.finalized
      }
      let partial = englishMinutesStreamingPartialURL(at: paths)
      try fileManager.createDirectory(
        at: partial.deletingLastPathComponent(),
        withIntermediateDirectories: true
      )
      try Data().write(to: partial, options: .atomic)
      return partial
    }
  }

  public func writeStreamingEnglishMinutes(
    _ content: String,
    partialURL: URL
  ) throws {
    try Data(content.utf8).write(to: partialURL, options: .atomic)
  }

  public func finalizeStreamingEnglishMinutes(
    _ content: String,
    partialURL: URL,
    inputTranscriptFingerprint: String? = nil,
    inputExcludedLines: String? = nil,
    inputExclusionRules: String? = nil,
    inputSelfLines: String? = nil,
    inputAttribution: String? = nil,
    at paths: MeetingPaths,
    ifCurrentRecovery expected: PostMeetingRecoveryCandidate? = nil
  ) throws {
    try synchronized {
      let metadata = try read(from: paths)
      try Self.requireCurrentRecovery(expected, in: metadata)
      guard !metadata.finalized else {
        throw MeetingStoreError.finalized
      }
      try Data(content.utf8).write(to: paths.minutesEnglish, options: .atomic)
      try recordMinutesInputs(
        content: content, target: paths.minutesEnglish,
        transcriptFingerprint: inputTranscriptFingerprint, excludedLines: inputExcludedLines,
        exclusionRules: inputExclusionRules, selfLines: inputSelfLines, attribution: inputAttribution,
        metadata: metadata, at: paths)
      try? fileManager.removeItem(at: partialURL)
    }
  }

  /// 分步「生成纪要」的中文落盘:覆盖 `minutes.md` + 写 `minutes.json` + 入版本历史。
  /// 不再写 `minutes-full.md`。生成前若 `minutes.md` 与历史最新版不一致,先归档为
  /// `userEdited`(速记占位与空历史下的速记不入版本)。
  public func commitGeneratedChineseMinutes(
    _ content: String,
    structuredSidecar: Data?,
    document: MeetingMinutesDocument?,
    inputTranscriptFingerprint: String? = nil,
    inputExcludedLines: String? = nil,
    inputExclusionRules: String? = nil,
    inputSelfLines: String? = nil,
    inputAttribution: String? = nil,
    at paths: MeetingPaths,
    ifCurrentRecovery expected: PostMeetingRecoveryCandidate? = nil,
    now: Date = Date()
  ) throws {
    try synchronized {
      let metadata = try read(from: paths)
      try Self.requireCurrentRecovery(expected, in: metadata)
      guard !metadata.finalized else {
        throw MeetingStoreError.finalized
      }

      let writer = MinutesHistoryWriter(
        directory: paths.minutesHistory,
        fileManager: fileManager
      )
      try archiveUserEditedMinutesIfNeeded(
        writer: writer,
        paths: paths,
        now: now
      )

      try writer.write(
        content: content,
        source: .generated,
        document: document,
        date: now
      )
      try Data(content.utf8).write(to: paths.minutes, options: .atomic)
      if let structuredSidecar {
        try structuredSidecar.write(to: paths.minutesStructured, options: .atomic)
      }
      try recordMinutesInputs(
        content: content, target: paths.minutes, structuredSidecar: structuredSidecar,
        transcriptFingerprint: inputTranscriptFingerprint, excludedLines: inputExcludedLines,
        exclusionRules: inputExclusionRules, selfLines: inputSelfLines, attribution: inputAttribution,
        metadata: metadata, at: paths)
    }
  }

  /// 中文流式:先归档可能的用户编辑,再建 `NNN-HHMMSS.md.partial`。
  public func beginStreamingChineseMinutes(
    at paths: MeetingPaths,
    ifCurrentRecovery expected: PostMeetingRecoveryCandidate? = nil,
    now: Date = Date()
  ) throws -> StreamingChineseMinutesSession {
    try synchronized {
      let metadata = try read(from: paths)
      try Self.requireCurrentRecovery(expected, in: metadata)
      guard !metadata.finalized else {
        throw MeetingStoreError.finalized
      }
      let writer = MinutesHistoryWriter(
        directory: paths.minutesHistory,
        fileManager: fileManager
      )
      try archiveUserEditedMinutesIfNeeded(
        writer: writer,
        paths: paths,
        now: now
      )
      return try writer.beginStreamingPartial(date: now)
    }
  }

  public func writeStreamingChineseMinutes(
    _ content: String,
    session: StreamingChineseMinutesSession
  ) throws {
    let writer = MinutesHistoryWriter(
      directory: session.partialURL.deletingLastPathComponent(),
      fileManager: fileManager
    )
    try writer.writeStreamingContent(content, session: session)
  }

  /// 定稿中文流式:sidecar → 正式历史 md → 删 partial → 覆盖 minutes.md (+ 可选 structured)。
  public func finalizeStreamingChineseMinutes(
    session: StreamingChineseMinutesSession,
    content: String,
    structuredSidecar: Data?,
    document: MeetingMinutesDocument?,
    inputTranscriptFingerprint: String? = nil,
    inputExcludedLines: String? = nil,
    inputExclusionRules: String? = nil,
    inputSelfLines: String? = nil,
    inputAttribution: String? = nil,
    at paths: MeetingPaths,
    ifCurrentRecovery expected: PostMeetingRecoveryCandidate? = nil
  ) throws {
    try synchronized {
      let metadata = try read(from: paths)
      try Self.requireCurrentRecovery(expected, in: metadata)
      guard !metadata.finalized else {
        throw MeetingStoreError.finalized
      }
      let writer = MinutesHistoryWriter(
        directory: paths.minutesHistory,
        fileManager: fileManager
      )
      try writer.finalizeStreaming(
        session: session,
        content: content,
        source: .generated,
        document: document
      )
      try Data(content.utf8).write(to: paths.minutes, options: .atomic)
      if let structuredSidecar {
        try structuredSidecar.write(to: paths.minutesStructured, options: .atomic)
      }
      try recordMinutesInputs(
        content: content, target: paths.minutes, structuredSidecar: structuredSidecar,
        transcriptFingerprint: inputTranscriptFingerprint, excludedLines: inputExcludedLines,
        exclusionRules: inputExclusionRules, selfLines: inputSelfLines, attribution: inputAttribution,
        metadata: metadata, at: paths)
    }
  }

  private func recordMinutesInputs(
    content: String, target: URL, structuredSidecar: Data? = nil,
    transcriptFingerprint: String?, excludedLines: String?, exclusionRules: String?, selfLines: String?,
    attribution: String?, metadata: MeetingMetadata, at paths: MeetingPaths
  ) throws {
    var updated = metadata
    // 写纪要的路径都经过这里：有纪要可看了，上次为什么没成就不再说。
    updated.minutesFailure = nil
    var inputs = metadata.minutesInputFingerprints ?? [:]
    func record(_ data: Data, for url: URL) {
      // 纪要只由 `PostMeetingPipeline.generateMinutes` 产出,它的请求经出站闸门、不带称呼,所以一律记标记。
      inputs[url.lastPathComponent] = transcriptFingerprint.map {
        MinutesInputFingerprint(
          transcript: $0, artifact: MinutesFingerprint.hex(of: data), speakerNamesWithheld: true,
          excludedLines: excludedLines, exclusionRules: exclusionRules, selfLines: selfLines,
          attribution: attribution)
      }
    }
    record(Data(content.utf8), for: target)
    if let structuredSidecar { record(structuredSidecar, for: paths.minutesStructured) }
    updated.minutesInputFingerprints = inputs.isEmpty ? nil : inputs
    if updated != metadata {
      try write(updated, to: paths)
    }
  }

  private func archiveUserEditedMinutesIfNeeded(
    writer: MinutesHistoryWriter,
    paths: MeetingPaths,
    now: Date
  ) throws {
    let currentMinutes =
      (try? String(contentsOf: paths.minutes, encoding: .utf8)) ?? ""
    let latestHistory = writer.latestContent()
    let normalizedCurrent = MinutesHistoryWriter.normalizeForComparison(currentMinutes)

    if let latestHistory {
      let normalizedLatest = MinutesHistoryWriter.normalizeForComparison(latestHistory)
      if !normalizedCurrent.isEmpty, normalizedCurrent != normalizedLatest {
        try writer.write(
          content: currentMinutes,
          source: .userEdited,
          document: nil,
          date: now
        )
      }
    } else if !normalizedCurrent.isEmpty,
      !MinutesHistoryWriter.isQuickDraftPlaceholder(currentMinutes)
    {
      // 老会议首次生成:盘上已有完整/编辑过的纪要但无历史,先归档再写新版。
      try writer.write(
        content: currentMinutes,
        source: .userEdited,
        document: nil,
        date: now.addingTimeInterval(-1)
      )
    }
  }

  public func commitQuickDraftIfAbsent(
    _ content: String,
    at paths: MeetingPaths,
    ifCurrentRecovery expected: PostMeetingRecoveryCandidate? = nil
  ) throws {
    try synchronized {
      let metadata = try read(from: paths)
      try Self.requireCurrentRecovery(expected, in: metadata)
      guard !metadata.finalized else {
        throw MeetingStoreError.finalized
      }
      guard !fileManager.fileExists(atPath: paths.minutes.path) else {
        return
      }
      try Data(content.utf8).write(to: paths.minutes, options: .atomic)
    }
  }

  /// 权威转写已落盘后，把仍存在的速记占位切到“可生成正式版”。
  /// 只替换已知占位行，用户在速记正文里的编辑原样保留；正式纪要完全不碰。
  public func markQuickDraftTranscriptReady(
    at paths: MeetingPaths,
    ifCurrentRecovery expected: PostMeetingRecoveryCandidate? = nil
  ) throws {
    try synchronized {
      let metadata = try read(from: paths)
      try Self.requireCurrentRecovery(expected, in: metadata)
      guard !metadata.finalized else {
        throw MeetingStoreError.finalized
      }
      guard metadata.postMeetingRunIntent != MeetingMetadata.transcriptOnlyRunIntent else { return }
      guard fileManager.fileExists(atPath: paths.minutes.path) else {
        return
      }
      let current = try String(contentsOf: paths.minutes, encoding: .utf8)
      guard
        let updated = MinutesHistoryWriter.updatingQuickDraftForTranscriptReady(current),
        updated != current
      else { return }
      try Data(updated.utf8).write(to: paths.minutes, options: .atomic)
    }
  }

  func readCompletenessScanSnapshot(at paths: MeetingPaths) -> (
    inputs: CompletenessScanInputs, report: CompletenessScanInputs.FileStamp?
  ) {
    synchronized {
      (CompletenessScanInputs(paths: paths, metadata: try? read(from: paths)),
       CompletenessScanInputs.FileStamp(paths.completeness))
    }
  }

  /// 完整性报告写盘与发布正文用同一把锁。输入或扫描开始时的磁盘报告已更新就不写。
  func writeCompletenessReport(
    _ data: Data, at paths: MeetingPaths, ifInputsUnchanged isCurrent: () -> Bool
  ) throws -> Bool {
    try synchronized {
      guard isCurrent() else { return false }
      try data.write(to: paths.completeness, options: .atomic)
      return true
    }
  }

  /// 先归档原字节，再写新来源并清旧人物关联，最后替换正文。
  /// 中途退出时旧正文和新来源的指纹不符，原标注在历史中。
  public func publishTranscript(
    _ content: String,
    source: TranscriptSource? = nil,
    at paths: MeetingPaths,
    ifCurrentRecovery expected: PostMeetingRecoveryCandidate? = nil
  ) throws {
    try publishTranscript(content, source: source, at: paths, ifCurrentRecovery: expected, local: nil)
  }

  /// 本机换稿多做的两件事。启动时要能认出停在哪一步，所以一律先归档，meeting.json 只写一次。
  struct LocalReplacement {
    /// 归档以后、写 meeting.json 以前，把账本要记的四样交出来。抛错就不换。
    let willReplace: (LocalTranscriptionTask.Publishing) throws -> Void
    /// 和新来源同一次写进 meeting.json。
    let finish: (inout MeetingMetadata) -> Void
  }

  func publishTranscript(
    _ content: String,
    source: TranscriptSource?,
    at paths: MeetingPaths,
    ifCurrentRecovery expected: PostMeetingRecoveryCandidate? = nil,
    local: LocalReplacement?
  ) throws {
    try synchronized {
      var metadata = try read(from: paths)
      try Self.requireCurrentRecovery(expected, in: metadata)
      guard !metadata.finalized else { throw MeetingStoreError.finalized }
      try requireSingleMeeting(at: paths)
      let history = TranscriptHistoryWriter(paths: paths, fileManager: fileManager)
      try history.requireDirectory(paths.directory)
      let oldMetadata = try history.readRegularIfPresent(paths.metadata)
      guard let oldMetadata else { throw CocoaError(.fileReadNoSuchFile) }
      let previous = try history.readRegularIfPresent(paths.transcript)
      let replacement = Data(content.utf8)
      if previous != replacement { imageReads.invalidate(paths) }
      var publication = source
      publication?.transcriptFingerprint = MinutesFingerprint.hex(of: replacement)
      // 与新稿或新来源一起写入。相同作业重放仍零写入，由本机任务完成时清除。
      metadata.localOfflineNoWords = nil
      func bindCorrections() {
        guard publication?.kind == TranscriptSource.liveTranscript, metadata.importedRecording != true,
          let fingerprint = publication?.transcriptFingerprint else { return }
        // 本机昵称库故障不能阻止正文发布。读取时合并待处理值，下次编辑时完成交接。
        try? bindLiveCorrections(meetingID: metadata.id, fingerprint: fingerprint)
      }
      func finish() {
        PostMeetingRunClaim.writing?.published(MinutesFingerprint.hex(of: replacement), metadata.transcriptSource)
        bindCorrections()
      }
      if previous == replacement {
        let replayed = publication?.isReplay(of: metadata.transcriptSource) == true
        guard let publication, !replayed || local != nil else {
          finish()
          return
        }
        guard try history.readRegularIfPresent(paths.metadata) == oldMetadata,
          try history.readRegularIfPresent(paths.transcript) == previous
        else { throw MeetingStoreError.unsafeTranscriptPublicationPath }
        if !replayed { metadata.transcriptSource = publication }
        if let local {
          local.finish(&metadata)
          try local.willReplace(.init(
            archive: nil, metadataBefore: MinutesFingerprint.hex(of: oldMetadata),
            metadataAfter: MinutesFingerprint.hex(of: Self.encode(metadata)),
            transcript: MinutesFingerprint.hex(of: replacement)))
        }
        try write(metadata, to: paths)
        finish()
        return
      }
      let suggestions = try history.readRegularIfPresent(paths.speakerSuggestionsSidecar)
      let hasOldAssociations =
        !(metadata.speakerNames ?? [:]).isEmpty
        || !(metadata.speakerOverrides ?? [:]).isEmpty
        || !(metadata.excludedSpeakers ?? []).isEmpty
        || !(metadata.dismissedSpeakerSuggestions ?? []).isEmpty
        || !(metadata.speakerChannelStats ?? [:]).isEmpty
        || !(metadata.speakerAcousticObservations ?? [:]).isEmpty
        || (metadata.excludedRanges ?? []).contains { $0.transcriptLineKeys != nil }
      var archive: String?
      let replaces = previous != nil || hasOldAssociations || suggestions != nil
      if replaces || local != nil {
        archive = try history.archive(
          transcript: previous, metadata: oldMetadata, suggestions: suggestions, replaces: replaces)
      }
      metadata.transcriptSource = publication
      metadata.speakerNames = nil
      metadata.speakerOverrides = nil
      metadata.excludedSpeakers = nil
      metadata.dismissedSpeakerSuggestions = nil
      metadata.speakerChannelStats = nil
      metadata.speakerAcousticObservations = nil
      // 新正文不复用旧行序；保留排除意图，降级为原有时间范围。
      metadata.excludedRanges = metadata.excludedRanges?.map { range in
        var preserved = range
        preserved.transcriptLineKeys = nil
        return preserved
      }
      local?.finish(&metadata)
      let updatedMetadata = try Self.encode(metadata)
      try local?.willReplace(.init(
        archive: archive, metadataBefore: MinutesFingerprint.hex(of: oldMetadata),
        metadataAfter: MinutesFingerprint.hex(of: updatedMetadata),
        transcript: MinutesFingerprint.hex(of: replacement)))
      noteReturnedEdits(meetingID: metadata.id, fingerprint: MinutesFingerprint.hex(of: replacement))
      do {
        // Recheck before each replacement. Never follow an output symlink or overwrite a
        // concurrent external edit observed after the archive was prepared.
        guard try history.readRegularIfPresent(paths.metadata) == oldMetadata,
          try history.readRegularIfPresent(paths.transcript) == previous
        else { throw MeetingStoreError.unsafeTranscriptPublicationPath }
        try updatedMetadata.write(to: paths.metadata, options: .atomic)
        guard try history.readRegularIfPresent(paths.transcript) == previous else {
          throw MeetingStoreError.unsafeTranscriptPublicationPath
        }
        try replacement.write(to: paths.transcript, options: .atomic)
      } catch {
        let publicationError = error
        do {
          let currentTranscript = try history.readRegularIfPresent(paths.transcript)
          if currentTranscript != previous {
            guard currentTranscript == replacement else {
              throw MeetingStoreError.transcriptPublicationRecoveryFailed
            }
            if let previous {
              try previous.write(to: paths.transcript, options: .atomic)
            } else {
              try fileManager.removeItem(at: paths.transcript)
            }
          }
          // Restore associations only after old text is confirmed/restored. An unknown external
          // edit is never overwritten, and the complete archive remains available on failure.
          guard try history.readRegularIfPresent(paths.transcript) == previous else {
            throw MeetingStoreError.transcriptPublicationRecoveryFailed
          }
          let currentMetadata = try history.readRegularIfPresent(paths.metadata)
          if currentMetadata != oldMetadata {
            guard currentMetadata == updatedMetadata else {
              throw MeetingStoreError.transcriptPublicationRecoveryFailed
            }
            try oldMetadata.write(to: paths.metadata, options: .atomic)
          }
        } catch {
          throw MeetingStoreError.transcriptPublicationRecoveryFailed
        }
        throw publicationError
      }
      finish()
    }
  }

  /// request_id 校验与发布共用 metadataLock；旧恢复结果不得覆盖手动重转的新任务。
  public func commitRecoveredTranscript(
    _ content: String,
    source: TranscriptSource? = nil,
    for candidate: PostMeetingRecoveryCandidate
  ) throws {
    try publishTranscript(content, source: source, at: candidate.paths, ifCurrentRecovery: candidate)
  }

  /// 停录时盘上可能已同步来原单（转写方式票 22）。它的状态不改；盘上还写着「录制中」、靠任务号还能接续的，
  /// 写成已中断才接得上。其余照正常停录写，没有任务号的写成已中断会被误说成上次没提交成功。
  private static func endingStatus(_ status: MeetingStatus, for metadata: MeetingMetadata) -> MeetingStatus {
    guard metadata.hasPostMeetingTrace else { return status }
    guard metadata.status == .recording else { return metadata.status }
    var stopped = metadata
    stopped.status = .interrupted
    return PostMeetingRecoveryBinding(metadata: stopped)?.jobs.isEmpty == false ? .interrupted : status
  }

  @discardableResult
  public func updateStatus(
    _ status: MeetingStatus,
    endedAt: Date?,
    captureLossStats: MeetingCaptureLossStats? = nil,
    liveEchoCancellation: LiveEchoCancellationStatistics? = nil,
    captureLegFailures: [CaptureLegFailure]? = nil,
    captureInterruptions: [CaptureInterruption]? = nil,
    liveTranscriber: LiveTranscriberRecord? = nil,
    speakerDiarization: SpeakerDiarizationSummary? = nil,
    keepingOriginalTask: Bool = false,
    for record: MeetingRecord
  ) throws -> MeetingRecord {
    let metadata = try mutateMetadata(at: record.paths) {
      $0.status = keepingOriginalTask ? Self.endingStatus(status, for: $0) : status
      $0.endedAt = endedAt
      if let captureLossStats {
        $0.captureLossStats = captureLossStats
      }
      if let liveEchoCancellation {
        $0.liveEchoCancellation = liveEchoCancellation
      }
      if let captureLegFailures {
        $0.captureLegFailures = captureLegFailures
      }
      if let captureInterruptions {
        $0.captureInterruptions = captureInterruptions
      }
      if let liveTranscriber {
        $0.liveTranscriber = liveTranscriber
      }
      if let speakerDiarization {
        $0.speakerDiarization = speakerDiarization
      }
    }
    return MeetingRecord(paths: record.paths, metadata: metadata)
  }

  /// 「日期-会名-短码」,短码是会议编号的前 8 位:两台没同步的电脑看不见对方的文件夹,光靠本机查重名
  /// 会起出同一个名字。已有的文件夹不改名,没有代码从名字里解析东西。
  private func uniqueMeetingDirectory(title: String, date: Date, id: UUID) -> URL {
    let dateFormatter = DateFormatter()
    dateFormatter.calendar = Calendar(identifier: .gregorian)
    dateFormatter.locale = Locale(identifier: "en_US_POSIX")
    dateFormatter.dateFormat = "yyyy-MM-dd"

    let code = id.uuidString.prefix(8).lowercased()
    let baseName = "\(dateFormatter.string(from: date))-\(slug(from: title))-\(code)"
    let root = Self.physicalDirectory(rootDirectory)
    var candidate = root.appendingPathComponent(baseName, isDirectory: true)
    var suffix = 2
    while fileManager.fileExists(atPath: candidate.path) {
      candidate = root.appendingPathComponent(
        "\(baseName)-\(suffix)",
        isDirectory: true
      )
      suffix += 1
    }
    return candidate
  }

  private func slug(from title: String) -> String {
    let collapsed =
      title
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased()
      .replacingOccurrences(
        of: "[^\\p{L}\\p{N}]+",
        with: "-",
        options: .regularExpression
      )
      .trimmingCharacters(in: CharacterSet(charactersIn: "-"))

    return String(collapsed.prefix(60)).isEmpty
      ? "meeting"
      : String(collapsed.prefix(60))
  }

  /// 从失败详情里提取火山 logid(`logid=xxx` 形态)。internal 供管线日志复用(D4)。
  static func logID(in detail: String) -> String? {
    guard
      let marker = detail.range(
        of: "logid=",
        options: [.caseInsensitive, .backwards]
      )
    else {
      return nil
    }
    let suffix = detail[marker.upperBound...]
    let value = suffix.prefix {
      !$0.isWhitespace && $0 != "；" && $0 != ";"
    }
    let logID = String(value).trimmingCharacters(in: .whitespacesAndNewlines)
    return logID.isEmpty || logID == "无" ? nil : logID
  }

  private static func requireCurrentRecovery(
    _ expected: PostMeetingRecoveryCandidate?,
    in metadata: MeetingMetadata
  ) throws {
    guard let expected else { return }
    guard
      !metadata.finalized,
      metadata.status != .completed,
      metadata.cloudRerunAdmitted == nil,
      metadata.postMeetingRecoveryJobs == expected.jobs,
      expected.run.map({ $0 == PostMeetingRecoveryRun(metadata) }) != false
    else {
      throw PostMeetingRecoveryError.superseded
    }
  }

  private static func requireCurrentRun(
    _ expected: PostMeetingRecoveryRun?, in metadata: MeetingMetadata
  ) throws {
    if let expected, PostMeetingRecoveryRun(metadata) != expected {
      throw PostMeetingRecoveryError.superseded
    }
  }

  /// 新一轮云端任务每次写任务身份前，在同一把锁内核对盘上仍是这一单。
  /// 两台电脑可能各自加到同一个代次，所以还要比任务号。日语、韩语会议比主稿那一段。
  private static func requireCurrentJob(
    _ requestID: String?, source: AudioSource, run: PostMeetingRecoveryRun?, in metadata: MeetingMetadata
  ) throws {
    guard let run else { return }
    guard metadata.status != .completed, metadata.cloudRerunAdmitted == nil,
      run == PostMeetingRecoveryRun(metadata), metadata.isCurrentJob(requestID, source: source)
    else { throw PostMeetingRecoveryError.superseded }
  }

  private static func requireRecoveryBinding(
    _ expected: PostMeetingRecoveryBinding?, in metadata: MeetingMetadata
  ) throws {
    if let expected, PostMeetingRecoveryBinding(metadata: metadata) != expected {
      throw PostMeetingRecoveryError.superseded
    }
  }

  func synchronized<T>(afterUnlock: (() -> Void)? = nil, _ work: () throws -> T) rethrows -> T {
    rootState.metadataLock.lock()
    defer {
      rootState.metadataLock.unlock()
      afterUnlock?()
    }
    return try work()
  }
}
