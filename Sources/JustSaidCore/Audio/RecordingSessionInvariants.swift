import Foundation
import OSLog

/// 录音会话的不变量名。写进诊断账本 `invariant.violated` 的 `operation`,账本里只有这个名字
/// (agent-reliability 票 13;口径见 `docs/specs/core/justsaidcore-architecture.md`「录音会话的转移表与暂停不变量」)。
public enum RecordingSessionInvariant: String, CaseIterable, Sendable {
  /// 相位转移不在 `RecordingPhaseTransitions` 的表里。
  case phaseTransitionAllowed
  /// `sleepPauses` 里未闭合(`resumedAt == nil`)的记录最多一条,且是最后一条。
  case singleOpenPauseIsLast
  /// `sleepPause != nil` 时,它就是 `sleepPauses` 最后那条未闭合记录。
  case activePauseMatchesOpenRecord
  /// `sleepPause != nil` 时相位是 `recording`,或暂停中结束正在收尾的 `stopping`。
  case activePauseRequiresLivePhase
  /// 同一场录音里 `excisedHostTicks`(历次暂停剪掉的 host time 总长)只增不减。
  case excisedHostTicksNeverDecrease
  /// `AppCoordinator.pauseResumesInFlight` 不小于 0。
  case pauseResumesInFlightNonNegative
}

/// `RecordingSession.phase` 每处赋值的原因。一个原因对应源码里的一处赋值。
public enum RecordingPhaseTransitionReason: String, CaseIterable, Sendable {
  /// `applyPreviewRecordingState`:截图装置摆「正在录制」那一屏。
  case previewFixture
  /// `start()` 过了入口检查,开工。
  case startRequested
  /// `start()` 两路采集与速记都起来了。
  case startSucceeded
  /// `start()` 外层 catch。
  case startFailed
  /// `discardCurrentMeeting()` 在 `stop()` 返回后同步回空闲(票 25:先于等完备度落盘,
  /// 所以前置只可能是 `stop()` 的终态;`starting`/`recording` → `idle` 是真违反)。
  case discarded
  /// `stop()` 过了入口检查。
  case stopRequested
  /// `stop()` 两路都失败或元数据写入失败。
  case stopFailed
  /// `stop()` 正常收尾(含单路失败的部分完成)。
  case stopCompleted
}

/// 合法转移表。按 2026-12-08 源码里 8 处赋值各自的前置状态写:每个原因只有一个目标相位,
/// 前置相位集合是那处赋值在现有代码里能遇到的相位。
public enum RecordingPhaseTransitions {
  public struct Rule: Equatable, Sendable {
    /// `nil` = 任意前置相位(只给截图旁路)。
    public let from: Set<RecordingSessionPhase>?
    public let to: RecordingSessionPhase
  }

  public static func rule(for reason: RecordingPhaseTransitionReason) -> Rule {
    switch reason {
    // 截图旁路:不开音频、不落盘,从任意相位摆成 `recording`。只有这个原因能这样跳。
    case .previewFixture: return Rule(from: nil, to: .recording)
    // `start()` 入口 guard:`idle`/`completed`/`failed` 才往下走,与开工之间没有挂起点。
    case .startRequested: return Rule(from: [.idle, .completed, .failed], to: .starting)
    // `starting` 期间 start/stop/discard 的入口 guard 都挡着,只有截图旁路能改相位。
    case .startSucceeded: return Rule(from: [.starting], to: .recording)
    // 外层 do 从开工之后才开始,`recording` 之后没有会抛错的调用。
    case .startFailed: return Rule(from: [.starting], to: .failed)
    // `stop()` 入口 guard 是 `recording`,与这次赋值之间没有挂起点。
    case .stopRequested: return Rule(from: [.recording], to: .stopping)
    // `stopping` 期间所有入口都挡着。
    case .stopFailed, .stopCompleted:
      return Rule(from: [.stopping], to: reason == .stopFailed ? .failed : .completed)
    // 入口 guard 是 `recording`,之后先走完 `stop()`,收尾落在 `completed` 或 `failed`;
    // `stop()` 终态转移之后、废弃这次赋值之前都没有挂起点,`start()` 插不进来(票 25)。
    case .discarded: return Rule(from: [.completed, .failed], to: .idle)
    }
  }

  public static func isAllowed(
    from: RecordingSessionPhase, to: RecordingSessionPhase, reason: RecordingPhaseTransitionReason
  ) -> Bool {
    let rule = rule(for: reason)
    guard rule.to == to else { return false }
    return rule.from?.contains(from) ?? true
  }
}

/// 暂停不变量要看的那部分会话状态,只读快照。`RecordingSession.pauseInvariantSnapshot()` 取当前值;
/// 交错穷举(路线图第三阶段 4.1)可以自己拼快照直接调 `PauseInvariants.violations`。
public struct PauseStateSnapshot: Equatable, Sendable {
  public var phase: RecordingSessionPhase
  /// `sleepPause?.id`。
  public var activePauseID: UUID?
  /// `sleepPauses`,含未闭合的那条。
  public var pauses: [SleepPause]
  public var excisedHostTicks: UInt64
  /// 每次 `start()` 加一;`excisedHostTicks` 只在同一代里比较。
  public var recordingGeneration: UInt64
  /// 只有协调层一侧填(`AppCoordinator.pauseResumesInFlight`);会话一侧为 nil、不查。
  public var pauseResumesInFlight: Int?

  public init(
    phase: RecordingSessionPhase,
    activePauseID: UUID?,
    pauses: [SleepPause],
    excisedHostTicks: UInt64,
    recordingGeneration: UInt64,
    pauseResumesInFlight: Int? = nil
  ) {
    self.phase = phase
    self.activePauseID = activePauseID
    self.pauses = pauses
    self.excisedHostTicks = excisedHostTicks
    self.recordingGeneration = recordingGeneration
    self.pauseResumesInFlight = pauseResumesInFlight
  }
}

/// 暂停不变量。纯函数:只看快照,不读会话、不写任何东西。
public enum PauseInvariants {
  /// 返回被违反的不变量,按声明顺序;空 = 全部成立。`previous` 是上一次检查时的快照,
  /// 只用于「只增不减」这类要跟上一刻比的条目。
  public static func violations(
    in snapshot: PauseStateSnapshot, previous: PauseStateSnapshot? = nil
  ) -> [RecordingSessionInvariant] {
    var result: [RecordingSessionInvariant] = []
    let openIndices = snapshot.pauses.indices.filter { snapshot.pauses[$0].resumedAt == nil }
    if openIndices.count > 1
      || (openIndices.first.map { $0 != snapshot.pauses.count - 1 } ?? false)
    {
      result.append(.singleOpenPauseIsLast)
    }
    if let activeID = snapshot.activePauseID {
      let last = snapshot.pauses.last
      if last?.id != activeID || last?.resumedAt != nil {
        result.append(.activePauseMatchesOpenRecord)
      }
      if snapshot.phase != .recording, snapshot.phase != .stopping {
        result.append(.activePauseRequiresLivePhase)
      }
    }
    if let previous, previous.recordingGeneration == snapshot.recordingGeneration,
      snapshot.excisedHostTicks < previous.excisedHostTicks
    {
      result.append(.excisedHostTicksNeverDecrease)
    }
    if let inFlight = snapshot.pauseResumesInFlight, inFlight < 0 {
      result.append(.pauseResumesInFlightNonNegative)
    }
    return result
  }
}

/// 不变量被违反时的唯一出口。DEBUG(检查程序都是 debug 构建)当场 `assertionFailure` 停在命名的不变量上;
/// release 只记 `logger.fault` 和诊断账本 `invariant.violated`(`operation` = 不变量名,别的字段都不带),
/// 不崩、不改控制流:录音中途崩掉会丢会议,所以不用 `precondition`。
public enum InvariantViolationReporter {
  private static let logger = Logger(subsystem: "com.justsaid.app", category: "Invariants")

  /// `detail` 只进系统日志,只放相位、原因这类枚举值,不放会议内容、路径或文本。
  public static func report(
    _ invariant: RecordingSessionInvariant,
    source: String,
    detail: String = "",
    ledger: DiagnosticEventLedger
  ) {
    report(name: invariant.rawValue, source: source, detail: detail, ledger: ledger)
  }

  /// 云端临时对象账本的不变量(票 14),同一个出口。
  static func report(
    _ invariant: RemoteObjectLedgerInvariant,
    source: String,
    detail: String = "",
    ledger: DiagnosticEventLedger
  ) {
    report(name: invariant.rawValue, source: source, detail: detail, ledger: ledger)
  }

  private static func report(
    name: String, source: String, detail: String, ledger: DiagnosticEventLedger
  ) {
    logger.fault(
      "invariant.violated name=\(name, privacy: .public) source=\(source, privacy: .public) \(detail, privacy: .public)"
    )
    ledger.append(
      event: "invariant.violated",
      severity: .fault,
      source: source,
      fields: DiagnosticEventFields(operation: name)
    )
    assertionFailure("不变量被违反：\(name) \(detail)")
  }
}
