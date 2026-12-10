import Darwin
import Foundation

/// 本进程的一次内存读数,单位字节。
///
/// `footprint` 取 `task_vm_info.phys_footprint`:内核 phys_footprint 账目,与活动监视器「内存」列、
/// 长会议性能票 03 用的 `proc_pid_rusage` 的 `ri_phys_footprint` 是同一个数(同一账目的两个读口)。
/// `peakFootprint` 取 `ri_lifetime_max_phys_footprint`,与 `procsample` 的 `lifetime_max_mb` 一致。
public struct ProcessMemoryReading: Equatable, Sendable {
  public var footprintBytes: UInt64
  public var peakFootprintBytes: UInt64?

  public init(footprintBytes: UInt64, peakFootprintBytes: UInt64?) {
    self.footprintBytes = footprintBytes
    self.peakFootprintBytes = peakFootprintBytes
  }

  /// 读不到 `task_vm_info` 时返回 nil(调用方不写事件,不写 0)。
  public static func current() -> ProcessMemoryReading? {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(
      MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) { pointer in
      pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
      }
    }
    guard result == KERN_SUCCESS, info.phys_footprint > 0 else { return nil }
    var usage = rusage_info_v6()
    let peak: UInt64? = withUnsafeMutablePointer(to: &usage) { pointer in
      pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
        proc_pid_rusage(getpid(), RUSAGE_INFO_V6, $0) == 0
      }
    } ? usage.ri_lifetime_max_phys_footprint : nil
    return ProcessMemoryReading(footprintBytes: info.phys_footprint, peakFootprintBytes: peak)
  }
}

/// 两种时刻的本进程内存,只进诊断账本(`memory.sample`),不出现在界面上(长会议性能票 07)。
///
/// - 刚打开:`start()` 后 `launchDelay`(默认 60 s)记一次,`stage=launch`。
/// - 散会后:每场会结束后 `postMeetingDelay`(默认 300 s)记一次,`stage=postMeeting`,带该场
///   `meetingHash`,以及那一刻是否有会后任务在跑、是否已在开下一场会。
///
/// 待记的时刻只在内存里:App 在到点前退出就不记,下次启动也不补。
@MainActor
public final class ProcessMemorySampler {
  public static let eventName = "memory.sample"

  /// 延时执行。生产用墙钟(合盖睡眠的时间也算),验证注入假时钟。
  public typealias Scheduler = (_ delay: TimeInterval, _ action: @escaping @MainActor () -> Void) ->
    Void

  private let ledger: DiagnosticEventLedger
  private let readMemory: () -> ProcessMemoryReading?
  private let schedule: Scheduler
  private let isPostMeetingActive: @MainActor () -> Bool
  private let isMeetingActive: @MainActor () -> Bool
  private let launchDelay: TimeInterval
  private let postMeetingDelay: TimeInterval
  private var started = false

  public init(
    ledger: DiagnosticEventLedger = .shared,
    readMemory: @escaping () -> ProcessMemoryReading? = ProcessMemoryReading.current,
    schedule: @escaping Scheduler = ProcessMemorySampler.wallClockScheduler,
    launchDelay: TimeInterval = 60,
    postMeetingDelay: TimeInterval = 300,
    isPostMeetingActive: @escaping @MainActor () -> Bool,
    isMeetingActive: @escaping @MainActor () -> Bool
  ) {
    self.ledger = ledger
    self.readMemory = readMemory
    self.schedule = schedule
    self.launchDelay = launchDelay
    self.postMeetingDelay = postMeetingDelay
    self.isPostMeetingActive = isPostMeetingActive
    self.isMeetingActive = isMeetingActive
  }

  /// App 的接线:建采样器、接 `recordingSession.onMeetingEnded`、`start()`。状态位取会后任务协调者
  /// 有没有任务在跑、录制会话是不是 starting/recording/stopping。采样器由散会回调持有,随会话存活。
  /// 验证用同一个入口注入账本、读数与假时钟,App 一律默认值。
  @discardableResult
  public static func install(
    recordingSession: RecordingSession,
    postMeetingTasks: PostMeetingTaskCoordinator,
    ledger: DiagnosticEventLedger = .shared,
    readMemory: @escaping () -> ProcessMemoryReading? = ProcessMemoryReading.current,
    schedule: @escaping Scheduler = ProcessMemorySampler.wallClockScheduler
  ) -> ProcessMemorySampler {
    let sampler = ProcessMemorySampler(
      ledger: ledger,
      readMemory: readMemory,
      schedule: schedule,
      isPostMeetingActive: { [weak postMeetingTasks] in postMeetingTasks?.hasActiveTasks ?? false },
      isMeetingActive: { [weak recordingSession] in recordingSession?.phase.isBusy ?? false }
    )
    recordingSession.onMeetingEnded = { sampler.meetingEnded(meetingID: $0) }
    sampler.start()
    return sampler
  }

  /// App 启动时调一次;重复调用不重复记。
  public func start() {
    guard !started else { return }
    started = true
    schedule(launchDelay) { [weak self] in
      self?.record(stage: "launch", meetingHash: nil)
    }
  }

  /// 一场会结束(`RecordingSession.stop` 收尾完成)时调。只留哈希,不留会议 ID。
  public func meetingEnded(meetingID: UUID) {
    let meetingHash = MeetingDiagnosticsPackageExporter.meetingHash(for: meetingID)
    // 弱引用:采样器没了(进程退出)就不记;到点时才读状态位,读的是采样那一刻。
    schedule(postMeetingDelay) { [weak self] in
      self?.record(stage: "postMeeting", meetingHash: meetingHash)
    }
  }

  private func record(stage: String, meetingHash: String?) {
    guard let reading = readMemory() else { return }
    ledger.append(
      event: Self.eventName,
      source: "ProcessMemorySampler",
      fields: DiagnosticEventFields(
        family: "memory",
        meetingHash: meetingHash,
        stage: stage,
        footprintMB: Self.megabytes(reading.footprintBytes),
        peakFootprintMB: reading.peakFootprintBytes.map(Self.megabytes),
        postMeetingActive: isPostMeetingActive(),
        meetingActive: isMeetingActive()
      )
    )
  }

  /// 与 `procsample` 同一除数(1,048,576),取整到最近的 MB。
  private static func megabytes(_ bytes: UInt64) -> Int {
    Int((Double(bytes) / 1_048_576).rounded())
  }

  public nonisolated static func wallClockScheduler(
    _ delay: TimeInterval, _ action: @escaping @MainActor () -> Void
  ) {
    DispatchQueue.main.asyncAfter(wallDeadline: .now() + delay) {
      // Safety invariant: DispatchQueue.main.asyncAfter executes on the main queue (MainActor).
      MainActor.assumeIsolated { action() }
    }
  }
}
