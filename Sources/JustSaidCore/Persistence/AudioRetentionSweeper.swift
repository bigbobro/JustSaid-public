import Foundation
import os

public struct AudioRetentionSweepResult: Sendable, Equatable {
  public var deletedFiles: [String]
  public var skippedMeetings: [String]

  public init(deletedFiles: [String] = [], skippedMeetings: [String] = []) {
    self.deletedFiles = deletedFiles
    self.skippedMeetings = skippedMeetings
  }
}

public struct AudioRetentionChange: Sendable {
  public let policy: AudioRetentionPolicy
  public let cutoff: Date?
  fileprivate let previous: AudioRetentionPolicy
  fileprivate let generation: UUID
}

extension AudioRetentionPolicy {
  fileprivate func cutoff(at now: Date, calendar: Calendar) -> Date? {
    guard let dayCount,
      let date = calendar.date(byAdding: .day, value: -dayCount, to: now)
    else { return nil }
    return calendar.startOfDay(for: date)
  }
}

/// 按用户档位删除超期且有完整转写会议的顶层 m4a,以及 1.2.1 生成的回声副本录音(功能已下线,
/// 旧会议里的副本只剩这里会清)。
/// 不删文本或副本报告,不递归清理用户文件,不碰会议库外目录。
public struct AudioRetentionSweeper {
  public var fileManager: FileManager
  public var calendar: Calendar
  /// The outer critical section for this meeting's deletion decision has been released.
  @_spi(Verification) public var afterDecisionUnlock: ((MeetingPaths) -> Void)?

  public init(fileManager: FileManager = .default, calendar: Calendar = .current) {
    self.fileManager = fileManager
    self.calendar = calendar
  }

  @discardableResult
  public func sweep(
    meetingsRoot: URL,
    diagnosticsRoot: URL,
    policy: AudioRetentionPolicy,
    now: Date = Date()
  ) throws -> AudioRetentionSweepResult {
    try scan(store: MeetingStore(rootDirectory: meetingsRoot, fileManager: fileManager),
      diagnosticsRoot: diagnosticsRoot, policy: policy, now: now)
  }

  @discardableResult
  fileprivate func scan(
    store: MeetingStore, diagnosticsRoot: URL, policy: AudioRetentionPolicy, now: Date,
    limit: Date? = nil, policyLock: NSLock? = nil, isCurrent: () -> Bool = { true }
  ) throws -> AudioRetentionSweepResult {
    let listing = store.meetingListing()
    // 目录离线或全部不可读时，连诊断目录也不能创建。空库可以正常完成。
    if !listing.complete && listing.records.isEmpty && policyLock != nil {
      throw CocoaError(.fileReadUnknown)
    }
    let ledger = DiagnosticEventLedger(rootDirectory: diagnosticsRoot)
    ledger.append(
      event: "retention.start",
      source: "AudioRetentionSweeper",
      fields: DiagnosticEventFields(
        family: "persistence",
        operation: "audioRetention",
        purpose: "retention",
        origin: "scheduler",
        outcome: "started"
      )
    )
    guard let rolling = policy.cutoff(at: now, calendar: calendar) else {
      ledger.append(
        event: "retention.finish",
        source: "AudioRetentionSweeper",
        fields: DiagnosticEventFields(
          family: "persistence",
          operation: "audioRetention",
          purpose: "retention",
          origin: "scheduler",
          outcome: "skipped",
          category: "policyNever"
        )
      )
      return AudioRetentionSweepResult()
    }

    let cutoff = min(rolling, limit ?? rolling)
    var result = AudioRetentionSweepResult()
    var superseded = false
    for record in listing.records {
      if superseded { break }
      // 每场一个池:循环跑在一个 GCD work item 里,不包池的话 Foundation 临时对象要等整轮扫完才释放
      // (票 long-meeting-perf/05:99 场超期会议攒到 1.2 GB 峰值)。
      try autoreleasepool {
        let paths = record.paths
        let name = paths.directory.lastPathComponent
        var deleted: [String] = []
        let decision = Result<String?, Error> {
          try store.synchronized(afterUnlock: { afterDecisionUnlock?(paths) }) {
            guard let metadata = try? store.read(from: paths) else { return "会议资料不可读" }
            guard metadata.startedAt < cutoff else { return "未超期" }
            guard (try? store.requireSingleMeeting(at: paths, ledger: ledger)) != nil else { return "混了两场会" }
            if metadata.status == .recording || metadata.status == .processing {
              return metadata.status.rawValue
            }
            if store.hasAudioReadLease(for: metadata.id) { return "读录音租约" }
            // 重启后自动重排尚未取得进程内租约时，同样保护待处理的导入母带。
            if metadata.localOfflinePending != nil || LocalTranscriptionLedger().task(for: metadata.id) != nil {
              return "localOffline"
            }
            let transcript = try? store.transcriptSnapshot(at: paths, metadata: metadata)
            // 本轮已发布且仅纪要失败时，旧任务号仍在账本中，已经无需母带。
            if let recovery = PostMeetingRecoveryBinding(metadata: metadata),
              metadata.hasCloudRunAwaitingFirstRequest
                || (!recovery.jobs.isEmpty && transcript?.hasPublishedCloudRunWithFailedMinutes != true)
            {
              return "待恢复云端任务"
            }
            guard let snapshot = transcript, snapshot.transcript != nil
            else { return "未精转豁免" }
            if let source = metadata.transcriptSource,
              source.transcriptFingerprint != snapshot.transcriptFingerprint
            {
              return "替换未完成"
            }

            let audioFiles = try topLevelM4AFiles(in: paths.directory)
              + echoReductionAudioFiles(in: MeetingRecord(paths: paths, metadata: metadata))
            policyLock?.lock()
            defer { policyLock?.unlock() }
            guard isCurrent() else {
              superseded = true
              return "保留期已变化"
            }
            for file in audioFiles {
              try fileManager.removeItem(at: file)
              let relativePath = String(file.path.dropFirst(paths.directory.path.count + 1))
              deleted.append("\(name)/\(relativePath)")
            }
            return nil
          }
        }
        for line in deleted {
          result.deletedFiles.append(line)
          try appendLog(
            to: diagnosticsRoot,
            now: now,
            line:
              "\(isoFormatter.string(from: now)) policy=\(policy.rawValue) deleted \(line)"
          )
        }
        if let reason = try decision.get() {
          let line = "\(name):\(reason)"
          result.skippedMeetings.append(line)
          try appendLog(
            to: diagnosticsRoot, now: now,
            line: "\(isoFormatter.string(from: now)) policy=\(policy.rawValue) skipped \(line)")
        }
      }
    }
    DiagnosticLogRetention.prune(
      prefix: "retention-", in: diagnosticsRoot, now: now, fileManager: fileManager)
    ledger.append(
      event: "retention.finish",
      source: "AudioRetentionSweeper",
      fields: DiagnosticEventFields(
        family: "persistence",
        operation: "audioRetention",
        purpose: "retention",
        origin: "scheduler",
        outcome: "success",
        category: "success",
        outputSize: result.deletedFiles.count
      )
    )
    return result
  }

  private func topLevelM4AFiles(in directory: URL) throws -> [URL] {
    let entries = try fileManager.contentsOfDirectory(
      at: directory,
      includingPropertiesForKeys: [.isRegularFileKey],
      options: [.skipsHiddenFiles]
    )
    return entries.filter { url in
      url.pathExtension.lowercased() == "m4a"
        && (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    }
  }

  /// 1.2.1 回声副本的布局:`echo-reduction/<UUID>/report.json` + `microphone.wav`。生成它的服务已删除,
  /// 这里只认与报告对得上的那份录音。
  /// Only the service-owned layout and matching report identify a derived audio file.
  /// Reject links and unknown folders; the existing retention policy is not a recursive delete.
  private func echoReductionAudioFiles(in record: MeetingRecord) throws -> [URL] {
    func hasType(_ url: URL, _ type: FileAttributeType) -> Bool {
      (try? fileManager.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == type
    }
    let root = record.paths.directory.appendingPathComponent("echo-reduction", isDirectory: true)
    guard hasType(record.paths.directory, .typeDirectory), hasType(root, .typeDirectory) else {
      return []
    }
    return try fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
      .compactMap { directory in
        guard let id = UUID(uuidString: directory.lastPathComponent),
          hasType(directory, .typeDirectory)
        else { return nil }
        let report = directory.appendingPathComponent("report.json")
        let audio = directory.appendingPathComponent("microphone.wav")
        guard hasType(report, .typeRegular), hasType(audio, .typeRegular),
          let size = try? report.resourceValues(forKeys: [.fileSizeKey]).fileSize,
          size < 65_536,
          let data = try? Data(contentsOf: report),
          let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          value["schemaVersion"] as? Int == 1,
          let generationID = value["id"] as? String, UUID(uuidString: generationID) == id,
          let meetingID = value["meetingID"] as? String,
          UUID(uuidString: meetingID) == record.metadata.id
        else { return nil }
        return audio
      }
  }

  private func appendLog(to diagnosticsRoot: URL, now: Date, line: String) throws {
    try fileManager.createDirectory(at: diagnosticsRoot, withIntermediateDirectories: true)
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "yyyyMMdd"
    let url = diagnosticsRoot.appendingPathComponent(
      "retention-\(formatter.string(from: now)).log"
    )
    let data = Data((line + "\n").utf8)
    if fileManager.fileExists(atPath: url.path) {
      let handle = try FileHandle(forWritingTo: url)
      defer { try? handle.close() }
      try handle.seekToEnd()
      try handle.write(contentsOf: data)
    } else {
      try data.write(to: url, options: .withoutOverwriting)
    }
  }

  private var isoFormatter: ISO8601DateFormatter {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    return formatter
  }
}

/// 启动扫一次,之后每小时检查是否已过 24h。档位为「不删除」时什么都不做。
public final class AudioRetentionScheduler: @unchecked Sendable {
  public static let shared = AudioRetentionScheduler()
  public static let lastSweepDefaultsKey = "justsaid.audioRetention.lastSweepAt"

  /// Roots and defaults captured by one `start` call. `configurationLock` guards the scheduler's
  /// own copies (their lifetime and replacement) so the queued sweeps capture only `self`; it does
  /// not claim ownership of the shared `UserDefaults` object, whose thread-safety is relied upon
  /// as before.
  private struct Configuration {
    var meetingsRoot: URL
    var diagnosticsRoot: URL
    var defaults: UserDefaults
  }

  /// One accepted unit of sweep work: the configuration it was bound to when it was accepted
  /// (a `start` call or a timer fire) and whether it is the forced first sweep of a `start`.
  private struct PendingSweep {
    var configuration: Configuration
    var force: Bool
    var generation: UUID
  }

  private let queue = DispatchQueue(label: "com.justsaid.audio-retention", qos: .utility)
  private let configurationLock = NSLock()
  /// Accepted sweeps in acceptance order, each bound to its own configuration under the lock, so
  /// a rapid restart still sweeps each `start` exactly once and a timer fire keeps the
  /// configuration of the timer that fired.
  private var pendingSweeps: [PendingSweep] = []
  /// Each `start` gets a generation; the timer it installs resolves its configuration through
  /// this map, so an old timer that fires before the main-thread replacement still means its own
  /// `start`, exactly like the closure capture it replaces. Entries are retired on replacement.
  private var timerConfigurations: [UInt64: Configuration] = [:]
  private var nextTimerGeneration: UInt64 = 0
  private var timer: Timer?
  private var installedTimerGeneration: UInt64?

  // 策略属于应用，离线时也能换档。只在逐场删除前短暂持锁，不持锁读库。
  private var policyGeneration = UUID()
  var generation: UUID { configurationLock.withLock { policyGeneration } }

  public func change(to policy: AudioRetentionPolicy, now: Date = Date()) -> AudioRetentionChange {
    configurationLock.withLock {
      AudioRetentionChange(policy: policy, cutoff: policy.cutoff(at: now, calendar: .current),
        previous: .current(), generation: policyGeneration)
    }
  }

  public func apply(_ change: AudioRetentionChange, meetingsRoot: URL, diagnosticsRoot: URL) {
    configurationLock.withLock {
      guard change.generation == policyGeneration, change.previous == AudioRetentionPolicy.current(),
        change.previous != change.policy else { return }
      let generation = UUID()
      policyGeneration = generation
      AudioRetentionPolicy.save(change.policy)
      UserDefaults.standard.removeObject(forKey: Self.lastSweepDefaultsKey)
      guard let cutoff = change.cutoff else { return }
      queue.async {
        self.run(store: MeetingStore(rootDirectory: meetingsRoot), diagnosticsRoot: diagnosticsRoot,
          defaults: .standard, policy: change.policy, generation: generation, limit: cutoff)
      }
    }
  }

  #if DEBUG
  func waitForPendingSweeps() async {
    await withCheckedContinuation { continuation in queue.async { continuation.resume() } }
  }
  #endif

  public func start(
    meetingsRoot: URL = MeetingStore.defaultRootDirectory(),
    diagnosticsRoot: URL = FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("JustSaid", isDirectory: true)
      .appendingPathComponent("diagnostics", isDirectory: true),
    defaults: UserDefaults = .standard
  ) {
    let configuration = Configuration(
      meetingsRoot: meetingsRoot,
      diagnosticsRoot: diagnosticsRoot,
      defaults: defaults
    )
    // Bind and enqueue while holding the lock so accepted sweeps run in acceptance order.
    configurationLock.lock()
    nextTimerGeneration += 1
    let generation = nextTimerGeneration
    timerConfigurations[generation] = configuration
    pendingSweeps.append(PendingSweep(configuration: configuration, force: true, generation: policyGeneration))
    queue.async {
      self.sweepNextPending()
    }
    configurationLock.unlock()
    DispatchQueue.main.async {
      self.timer?.invalidate()
      if let retired = self.installedTimerGeneration {
        self.retireTimerConfiguration(retired)
      }
      self.installedTimerGeneration = generation
      self.timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
        guard let self else { return }
        self.enqueueTimerSweep(generation: generation)
      }
    }
  }

  /// Binds a timer fire to the configuration of the `start` that installed that timer and
  /// enqueues it; a newer `start` whose timer replacement has not run yet cannot rebind it.
  private func enqueueTimerSweep(generation: UInt64) {
    configurationLock.lock()
    if let configuration = timerConfigurations[generation] {
      pendingSweeps.append(PendingSweep(configuration: configuration, force: false, generation: policyGeneration))
      queue.async {
        self.sweepNextPending()
      }
    }
    configurationLock.unlock()
  }

  /// Drops the configuration of a timer that has just been invalidated on the main thread.
  private func retireTimerConfiguration(_ generation: UInt64) {
    configurationLock.lock()
    timerConfigurations[generation] = nil
    configurationLock.unlock()
  }

  /// Runs the oldest accepted sweep with the configuration it was bound to.
  private func sweepNextPending() {
    configurationLock.lock()
    let pending = pendingSweeps.isEmpty ? nil : pendingSweeps.removeFirst()
    configurationLock.unlock()
    guard let pending else {
      return
    }
    sweepIfNeeded(
      meetingsRoot: pending.configuration.meetingsRoot,
      diagnosticsRoot: pending.configuration.diagnosticsRoot,
      defaults: pending.configuration.defaults,
      force: pending.force, acceptedGeneration: pending.generation
    )
  }

  public func sweepIfNeeded(
    meetingsRoot: URL,
    diagnosticsRoot: URL,
    defaults: UserDefaults,
    force: Bool,
    now: Date = Date(), acceptedGeneration: UUID? = nil
  ) {
    let (policy, generation) = configurationLock.withLock {
      (AudioRetentionPolicy.current(in: defaults), policyGeneration)
    }
    if let acceptedGeneration, acceptedGeneration != generation { return }
    guard policy != .never else { return }
    if !force, let last = defaults.object(forKey: Self.lastSweepDefaultsKey) as? Date,
      now.timeIntervalSince(last) < 24 * 60 * 60
    {
      return
    }
    run(store: MeetingStore(rootDirectory: meetingsRoot), diagnosticsRoot: diagnosticsRoot, defaults: defaults,
      policy: policy, generation: generation, now: now)
  }

  func run(
    store: MeetingStore, diagnosticsRoot: URL, defaults: UserDefaults,
    policy: AudioRetentionPolicy, generation: UUID, limit: Date? = nil,
    now: Date = Date(), sweeper: AudioRetentionSweeper = AudioRetentionSweeper()
  ) {
    func isCurrent() -> Bool {
      policyGeneration == generation && AudioRetentionPolicy.current(in: defaults) == policy
    }
    do {
      try sweeper.scan(store: store, diagnosticsRoot: diagnosticsRoot,
        policy: policy, now: now, limit: limit, policyLock: configurationLock, isCurrent: isCurrent)
      configurationLock.withLock {
        if isCurrent() { defaults.set(now, forKey: Self.lastSweepDefaultsKey) }
      }
    } catch {
      Logger(subsystem: "com.justsaid.app", category: "AudioRetention")
        .error("音频保留期扫描失败: \(error.localizedDescription, privacy: .public)")
    }
  }
}
