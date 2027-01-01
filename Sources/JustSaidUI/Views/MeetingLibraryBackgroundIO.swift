import Foundation
import Synchronization
import JustSaidCore

/// A Sendable seam around the expensive meeting-library disk scan.  Production uses `live`;
/// verification can wrap it with deterministic suspension without teaching the UI about files.
public struct MeetingLibrarySnapshotLoader: Sendable {
  typealias Snapshot = (items: [MeetingLibraryItem], complete: Bool)
  private let operation: @Sendable (MeetingStore) async -> Snapshot

  private init(snapshot: @escaping @Sendable (MeetingStore) async -> Snapshot) {
    operation = snapshot
  }

  public init(
    operation: @escaping @Sendable (MeetingStore) async -> [MeetingLibraryItem]
  ) {
    self.operation = { (await operation($0), false) }
  }

  public func load(from store: MeetingStore) async -> [MeetingLibraryItem] {
    await operation(store).items
  }

  func loadSnapshot(from store: MeetingStore) async -> Snapshot {
    await operation(store)
  }

  /// 驾驶舱的重试只投影点下时的那一场，不切换会议库选中行。
  @concurrent
  static func item(at paths: MeetingPaths, from store: MeetingStore) async -> MeetingLibraryItem? {
    guard let metadata = try? store.read(from: paths) else { return nil }
    let record = MeetingRecord(paths: paths, metadata: metadata)
    return MeetingLibraryDiskSnapshot.makeItems(from: store, records: [record], complete: true).items.first
  }

  public static let live = MeetingLibrarySnapshotLoader(snapshot: { store in
    let worker = Task.detached(priority: .userInitiated) {
      MeetingLibraryDiskSnapshot.makeItems(from: store)
    }
    return await withTaskCancellationHandler {
      await worker.value
    } onCancel: {
      worker.cancel()
    }
  })
}

/// The full detail payload is deliberately independent from the list snapshot.  A large transcript
/// should not delay the first useful library frame.
public struct MeetingArtifactSnapshotLoader: Sendable {
  private let operation: @Sendable (MeetingStore, MeetingPaths) async -> MeetingDetailSnapshot?

  public init(
    operation: @escaping @Sendable (MeetingStore, MeetingPaths) async -> MeetingDetailSnapshot?
  ) {
    self.operation = operation
  }

  public func load(from paths: MeetingPaths, using store: MeetingStore) async
    -> MeetingDetailSnapshot?
  {
    await operation(store, paths)
  }

  public static let live = MeetingArtifactSnapshotLoader { store, paths in
    let worker = Task.detached(priority: .userInitiated) {
      try? store.readDetailSnapshot(at: paths)
    }
    return await withTaskCancellationHandler {
      await worker.value
    } onCancel: {
      worker.cancel()
    }
  }
}

private enum MeetingLibraryDiskSnapshot {
  /// 处理信息「转写模型」:按已验证的本地来源取本场模型，其余取最近一笔 batchASR 用量。
  /// 来源记录说是本地转写的会议才读正文核指纹,其余会议不为这一行多读盘。
  private static func transcriptModelDisplayName(
    _ record: MeetingRecord, snapshot: MeetingTranscriptSnapshot?
  ) -> String? {
    if record.metadata.transcriptSource?.kind == TranscriptSource.liveTranscript,
      let snapshot, snapshot.verifiedSource == .liveTranscript
    {
      return (["会中速记", snapshot.metadata.liveTranscriberDisplayName] as [String?])
        .compactMap { $0 }.joined(separator: " · ")
    }
    if let snapshot, snapshot.verifiedSource == .localOffline {
      // I16:「本机 · 〈本场模型汇总〉」，格式照 M22。
      return (["本机", snapshot.metadata.transcriptSource?.model] as [String?])
        .compactMap { $0 }.joined(separator: " · ")
    }
    return record.metadata.latestBatchASRModelDisplayName
  }

  static func makeItems(from store: MeetingStore) -> MeetingLibrarySnapshotLoader.Snapshot {
    let listing = store.meetingListing()
    return makeItems(from: store, records: listing.records, complete: listing.complete)
  }

  static func makeItems(
    from store: MeetingStore, records: [MeetingRecord], complete: Bool
  ) -> MeetingLibrarySnapshotLoader.Snapshot {
    var items: [MeetingLibraryItem] = []
    let localResults = LocalTranscriptionLedger().results()
    for var record in records {
      guard !Task.isCancelled else { return ([], false) }
      record.metadata = record.metadata.reflecting(localResults[record.metadata.id.uuidString])
      let paths = record.paths
      let microphoneOK = isNonEmptyFile(paths.microphoneAudio)
      let systemOK = isNonEmptyFile(paths.systemAudio)
      let completenessReport = CompletenessReport.load(from: paths)
      // 判定在 Core(`CompletenessReport.shortCoveredSeconds`),与导出会议包的文件头共用。
      // 同一份已读出的报告里顺手取,行视图不为这个数字再碰一次盘。
      let shortCoveredSeconds = completenessReport?.shortCoveredSeconds
      let hasChineseMinutes = paths.hasChineseMinutes
      let hasEnglishMinutes = isNonEmptyFile(paths.minutesEnglish)
      let hasTranscript = isNonEmptyFile(paths.transcript)
      let recovery = PostMeetingRecoveryBinding(metadata: record.metadata)
      let sourceKind = record.metadata.transcriptSource?.kind
      // 只有来源记录说是本地转写、或有待恢复任务的会议才读正文核指纹,其余不为这一步多读盘。
      let local = sourceKind == TranscriptSource.liveTranscript || sourceKind == TranscriptSource.localOffline
      let snapshot = local || recovery != nil
        ? try? store.readTranscriptSnapshot(at: paths) : nil
      let transcriptSource: VerifiedTranscriptSource =
        if !hasTranscript { record.metadata.transcriptSource == nil ? .noTranscript : .uncertain }
        else if local { snapshot?.verifiedSource ?? .uncertain }
        else if sourceKind == TranscriptSource.cloudBatch { .cloudBatch }
        else { .uncertain }
      let hasImages = !store.noteImages(at: paths, meetingID: record.metadata.id).isEmpty
      var item =
        MeetingLibraryItem(
          id: paths.directory.standardizedFileURL.path,
          meetingID: record.metadata.id,
          paths: paths,
          title: record.metadata.title,
          startedAt: record.metadata.startedAt,
          endedAt: record.metadata.endedAt,
          status: record.metadata.statusForLibrary,
          finalized: record.metadata.finalized,
          language: record.metadata.language,
          hasAudio: microphoneOK || systemOK,
          hasAuthoritativeTranscript: hasTranscript,
          hasUnfinishedCloudTranscription: record.metadata.mayHaveUnfinishedCloudTranscription
            && (try? store.readTranscriptSnapshot(at: paths).hasUnfinishedCloudTranscription) != false,
          hasChineseMinutes: hasChineseMinutes,
          hasFormalMinutes: hasChineseMinutes || hasEnglishMinutes,
          hasEnglishMinutes: hasEnglishMinutes,
          hasSummaryHistory: containsNonEmptyMarkdown(in: paths.summaryHistory),
          hasNotes: isNonEmptyFile(paths.notes) || hasImages, hasNoteImages: hasImages,
          hasUsableAudioChannel: microphoneOK || systemOK,
          liveTranscriberDisplayName: record.metadata.liveTranscriberDisplayName,
          transcriptModelDisplayName: transcriptModelDisplayName(record, snapshot: snapshot),
          minutesLLMModelName: record.metadata.latestMinutesLLMModelName,
          postMeetingFailureReason: record.metadata.postMeetingFailureReason,
          postMeetingFailureLogID: record.metadata.postMeetingFailureLogID,
          inMeetingFailures: record.metadata.inMeetingFailures ?? [],
          postMeetingFailureCause: record.metadata.postMeetingFailureCause,
          postMeetingRequestIDSuffix: (record.metadata.postMeetingSystemRequestID
            ?? record.metadata.postMeetingMicrophoneRequestID)
            .map { String($0.suffix(8)) },
          hasSubmittedPostMeetingJob: !record.metadata.postMeetingRecoveryJobs.isEmpty
            && !record.metadata.hasNeverSubmittedPostMeetingJob,
          captureLegFailures: record.metadata.captureLegFailures ?? [],
          captureInterruptions: record.metadata.captureInterruptions ?? [],
          sleepPauses: record.metadata.sleepPauses ?? [],
          sourceGoneNote: record.metadata.systemAudioScope?.sourceGoneNote(
            systemAudioMissing: record.metadata.captureGapSummary.missingGap(for: .systemAudio) != nil),
          partialArtifactFailures: record.metadata.partialArtifactFailures ?? [],
          isImportedRecording: record.metadata.importedRecording == true,
          speakerNames: record.metadata.speakerNames ?? [:],
          speakerOverrides: record.metadata.speakerOverrides ?? [:],
          dismissedSpeakerSuggestions: record.metadata.dismissedSpeakerSuggestions ?? [],
          excludedRanges: record.metadata.excludedRanges ?? [],
          excludedSpeakers: record.metadata.excludedSpeakers ?? [],
          channelStats: record.metadata.speakerChannelStats,
          client: record.metadata.client,
          project: record.metadata.project,
          completedActionItems: record.metadata.completedActionItems ?? [],
          transcriptGapNotes: TranscriptGapNote.notes(
            summary: record.metadata.captureGapSummary, report: completenessReport),
          shortCoveredSeconds: shortCoveredSeconds,
          remoteAudioCleanupNotice: store.remoteAudioCleanupNotice(for: record)
        )
      item.hasMeetingQA = MeetingQALog.hasContent(paths)
      item.liveTranscriptMetadataAvailability = LiveTranscriptRoute.metadataAvailability(record.metadata)
      item.transcriptSource = transcriptSource
      item.pendingRecovery = recovery
      // 升级前纪要失败的会议:本轮转写已写出,和「本轮新稿已发布、只差纪要」同样处理(不出 M27、不挡纪要)。
      item.hasPublishedCurrentCloudRun = (snapshot?.hasPublishedCurrentCloudRun ?? false)
        || record.metadata.legacyRunFailedAfterTranscript
      item.lastRunWasLiveTranscript = record.metadata.startedFromLiveTranscript
      item.lastRunWasLocalOffline = record.metadata.postMeetingStageHistory?.first.map {
        $0.stage == "processingStarted" && $0.detail == TranscriptSource.localOffline
      } == true
      item.localOfflineNeedsManualRetry = record.metadata.localOfflineNeedsManualRetry
      item.isUntouchedImport = record.metadata.isUntouchedImport
      item.localOfflineNoWords = record.metadata.localOfflineNoWords == true
      // 纪要不经 App 放回目录里时记录还在，有纪要可看就不再说。
      item.minutesFailure = item.hasFormalMinutes ? nil : record.metadata.minutesFailure
      items.append(item)
    }
    return (items, complete)
  }

  static func isNonEmptyFile(_ url: URL) -> Bool {
    guard
      let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
      size > 0
    else {
      return false
    }
    return true
  }

  static func containsNonEmptyMarkdown(in directory: URL) -> Bool {
    guard
      let entries = try? FileManager.default.contentsOfDirectory(
        at: directory,
        includingPropertiesForKeys: [.fileSizeKey],
        options: [.skipsHiddenFiles]
      )
    else {
      return false
    }
    return entries.contains { entry in
      entry.pathExtension.lowercased() == "md" && isNonEmptyFile(entry)
    }
  }
}

extension MeetingArtifacts {
  static let emptyLibrarySnapshot = MeetingArtifacts(
    minutes: nil,
    minutesIsSeparateFullVersion: false,
    minutesEnglish: nil,
    structuredMinutes: nil,
    speakerNamingSuggestions: [],
    transcript: nil,
    notes: nil,
    summarySnapshots: [],
    minutesRevisions: [],
    hasMicrophoneAudio: false,
    hasSystemAudio: false
  )
}

enum MeetingArtifactProjection {
  static func onePager(
    from artifacts: MeetingArtifacts, exclusions: ExclusionPolicy = .none
  ) -> MeetingMinutesDocument? {
    if let structured = artifacts.structuredMinutes {
      return structured
    }
    guard let stored = artifacts.minutes else { return nil }
    let minutes = PostMeetingPipeline.quickDraft(
      stored, excluding: exclusions, snapshots: artifacts.summarySnapshots)
    let points = legacyOutline(from: minutes).map { AnchoredText(text: $0) }
    guard !points.isEmpty else { return nil }
    return MeetingMinutesDocument(
      coreConclusions: [],
      keyDiscussions: points,
      decisions: [],
      actionItems: [],
      openQuestions: [],
      skeleton: nil
    )
  }

  private static func legacyOutline(from markdown: String) -> [String] {
    var seen: Set<String> = []
    var result: [String] = []
    for rawLine in markdown.components(separatedBy: .newlines) {
      var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
      if line.hasPrefix("- ") || line.hasPrefix("* ") {
        line = String(line.dropFirst(2))
      } else if line.hasPrefix("#") || line.hasPrefix("|") || line.hasPrefix(">") {
        continue
      }
      line =
        line
        .replacingOccurrences(of: #"^\d+\.\s+"#, with: "", options: .regularExpression)
        .trimmingCharacters(in: .whitespacesAndNewlines)
      guard
        !line.isEmpty,
        line != "---",
        !line.allSatisfy({ $0 == "-" || $0 == ":" || $0 == " " }),
        seen.insert(line).inserted
      else {
        continue
      }
      result.append(line)
      if result.count == 12 { break }
    }
    return result
  }
}

public struct MeetingPackageExportRequest: Sendable {
  let meetingID: UUID?
  let expectsImages: Bool?
  let title: String
  let startedAt: Date
  let endedAt: Date?
  let meetingStore: MeetingStore
  let transcriptionStatus: String
  let paths: MeetingPaths
  let destinationDirectory: URL

  public init(
    title: String,
    startedAt: Date,
    endedAt: Date?,
    meetingStore: MeetingStore,
    transcriptionStatus: String,
    paths: MeetingPaths,
    destinationDirectory: URL,
    meetingID: UUID? = nil, expectsImages: Bool? = nil
  ) {
    self.expectsImages = expectsImages
    self.meetingID = meetingID
    self.title = title
    self.startedAt = startedAt
    self.endedAt = endedAt
    self.meetingStore = meetingStore
    self.transcriptionStatus = transcriptionStatus
    self.paths = paths
    self.destinationDirectory = destinationDirectory
  }
}

public struct MeetingLibraryExportService: Sendable {
  private let packageOperation: @Sendable (MeetingPackageExportRequest) async throws -> URL
  private let diagnosticsOperation: @Sendable (MeetingPaths, URL) async throws -> URL

  public init(
    packageOperation: @escaping @Sendable (MeetingPackageExportRequest) async throws -> URL,
    diagnosticsOperation: @escaping @Sendable (MeetingPaths, URL) async throws -> URL
  ) {
    self.packageOperation = packageOperation
    self.diagnosticsOperation = diagnosticsOperation
  }

  public func exportPackage(_ request: MeetingPackageExportRequest) async throws -> URL {
    try await packageOperation(request)
  }

  public func exportDiagnostics(paths: MeetingPaths, to destination: URL) async throws -> URL {
    try await diagnosticsOperation(paths, destination)
  }

  public static let live = MeetingLibraryExportService(
    packageOperation: { try await MeetingLibraryExportWorker.exportPackage($0) },
    diagnosticsOperation: { paths, destination in
      try await MeetingLibraryExportWorker.exportDiagnostics(
        paths: paths,
        destinationDirectory: destination
      )
    }
  )
}

private enum MeetingLibraryExportWorker {
  static func exportPackage(_ request: MeetingPackageExportRequest) async throws -> URL {
    let worker = Task.detached(priority: .userInitiated) {
      try Task.checkCancellation()
      let snapshot = try request.meetingStore.readDetailSnapshot(at: request.paths)
      if let expected = request.meetingID, snapshot.transcript.metadata.id != expected { throw NoteChanged() }
      let artifacts = snapshot.artifacts
      guard let document = MeetingArtifactProjection.onePager(from: artifacts) else {
        throw MeetingPackageExportError.missingMinutes
      }
      let participants = TranscriptSpeakerNaming.displaySpeakers(in: artifacts.transcript ?? "")
      let output = try MeetingPackageExporter().export(
        title: request.title,
        startedAt: request.startedAt,
        endedAt: request.endedAt,
        sleepPauses: snapshot.transcript.metadata.sleepPauses ?? [],
        participants: participants,
        transcriptionStatus: request.transcriptionStatus,
        paths: request.paths,
        document: document,
        hasStructuredMinutes: artifacts.structuredMinutes != nil,
        to: request.destinationDirectory,
        expectedTranscriptFingerprint: snapshot.transcript.transcriptFingerprint,
        expectedMeetingID: snapshot.transcript.metadata.id, expectsImages: request.expectsImages,
        minutesFreshness: snapshot.minutesFreshness
      )
      if Task.isCancelled {
        try? FileManager.default.removeItem(at: output)
        throw CancellationError()
      }
      return output
    }
    return try await withTaskCancellationHandler {
      try await worker.value
    } onCancel: {
      worker.cancel()
    }
  }

  static func exportDiagnostics(
    paths: MeetingPaths,
    destinationDirectory: URL
  ) async throws -> URL {
    let worker = Task.detached(priority: .userInitiated) {
      try Task.checkCancellation()
      let output = try MeetingDiagnosticsPackageExporter().export(
        paths: paths,
        to: destinationDirectory
      )
      if Task.isCancelled {
        try? FileManager.default.removeItem(at: output)
        throw CancellationError()
      }
      return output
    }
    return try await withTaskCancellationHandler {
      try await worker.value
    } onCancel: {
      worker.cancel()
    }
  }
}

// MARK: - 会中速记可用性预载(票 07,F8)

/// 候选会议(没有转写、或来源是会中速记)的速记文件可用性。整份读、按与发布相同的规则判
/// (任何一行坏都不能用,末尾坏行也算),结果按文件大小与修改时间缓存;只缓存结论,不留正文。
public final class LiveTranscriptAvailabilityCache: Sendable {
  private struct Entry {
    let size: Int
    let modified: Date
    let usable: Bool
  }

  private let entries = Mutex<[String: Entry]>([:])
  private let readFile: @Sendable (URL) -> Data?

  public init(readFile: @escaping @Sendable (URL) -> Data? = { try? Data(contentsOf: $0) }) {
    self.readFile = readFile
  }

  public static let shared = LiveTranscriptAvailabilityCache()

  /// 读盘与解析都在调用方线程上做;会议库只从后台任务调用它。
  public func isUsable(_ url: URL) -> Bool {
    let key = url.standardizedFileURL.path
    guard
      let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
      let size = values.fileSize, let modified = values.contentModificationDate
    else {
      entries.withLock { $0[key] = nil }
      return false
    }
    if let cached = entries.withLock({ $0[key] }), cached.size == size, cached.modified == modified {
      return cached.usable
    }
    let usable = readFile(url).map(LiveTranscriptRoute.isUsable) ?? false
    entries.withLock { $0[key] = Entry(size: size, modified: modified, usable: usable) }
    return usable
  }
}

/// 一场候选会议要判的东西:速记文件在哪。元数据就能判的(导入、引擎不支持)不进这里。
public struct LiveTranscriptAvailabilityRequest: Sendable {
  public let id: String
  public let liveTranscript: URL
}

/// 预载的接缝:生产在后台任务里读,验证可以换成记录读了哪些文件、在哪个线程读。
public struct LiveTranscriptAvailabilityLoader: Sendable {
  private let operation: @Sendable ([LiveTranscriptAvailabilityRequest]) async -> [String: Bool]

  public init(
    operation: @escaping @Sendable ([LiveTranscriptAvailabilityRequest]) async -> [String: Bool]
  ) {
    self.operation = operation
  }

  public func load(_ requests: [LiveTranscriptAvailabilityRequest]) async -> [String: Bool] {
    await operation(requests)
  }

  public static func background(cache: LiveTranscriptAvailabilityCache) -> Self {
    Self { requests in
      let worker = Task.detached(priority: .utility) {
        var results: [String: Bool] = [:]
        for request in requests {
          guard !Task.isCancelled else { break }
          results[request.id] = cache.isUsable(request.liveTranscript)
        }
        return results
      }
      return await withTaskCancellationHandler {
        await worker.value
      } onCancel: {
        worker.cancel()
      }
    }
  }

  public static let live = background(cache: .shared)
}
