import AVFAudio
import Combine
import Foundation
import OSLog

public enum RecordingSessionPhase: String, Equatable, Sendable {
  case idle
  case starting
  case recording
  case stopping
  case completed
  case failed

  public var isBusy: Bool {
    self == .starting || self == .recording || self == .stopping
  }
}

public struct RecordingSessionIssue: Identifiable {
  /// 问题的归属，只决定会中那条细带的前缀，不参与别的判断。
  ///
  /// 2026-10-20 owner 截图：麦克风静音被写成「**速记引擎**异常」，用户第一反应是
  /// 认出问题、查识别设置，方向完全错了。归属由产生 issue 的那条路径自己说，
  /// UI 不再从 `phase` 猜。
  public enum Cause: Equatable, Sendable {
    /// 速记/转写引擎本身。
    case transcriber
    /// 音频采集：麦克风、系统声、设备切换。
    case capture
    /// 写盘、改名、暂停区间落盘这类会话账务。
    case session
  }

  public let id = UUID()
  public let title: String
  public let message: String
  public let settingsDestination: RecordingSettingsDestination?
  public let cause: Cause

  public init(
    title: String,
    message: String,
    settingsDestination: RecordingSettingsDestination?,
    cause: Cause = .transcriber
  ) {
    self.title = title
    self.message = message
    self.settingsDestination = settingsDestination
    self.cause = cause
  }

  /// 会中细带的前缀。`capture` 说采集，`session` 说保存，其余才是速记。
  public var noticePrefix: String {
    switch cause {
    case .transcriber: return "速记引擎异常"
    case .capture: return "麦克风与录音异常"
    case .session: return "会议保存异常"
    }
  }
}

/// 系统电源转换,由 App 层(`SystemPowerHook` → `AppCoordinator`)转入 `RecordingSession.noteSystemPowerTransition`。
public enum SystemPowerTransition: String, Sendable {
  case willSleep
  case didWake
}

/// 录音中的整场暂停(运行时状态):电脑睡眠或用户主动暂停,同一个状态、两种原因
/// (`docs/features/sleep-pause/prd.md`、`docs/features/manual-pause/prd.md`)。相位仍是 `recording`。
public struct SleepPauseState: Equatable, Sendable {
  /// 对应 meeting.json `sleepPauses` 里那条未闭合记录。
  public let id: UUID
  /// 暂停那一刻(墙钟)。
  public let sleptAt: Date
  /// 暂停时刻在会议时间轴上的秒数(= 母带位置)。
  public let meetingTime: TimeInterval
  /// 收尾(两路收采集源、已接收样本写进母带)是否做完。
  public var isSettled: Bool
  /// 暂停原因。暂停中合盖不改原因:主动暂停仍是主动。
  public let cause: SleepPause.Cause
}

/// 主动暂停与继续的入口,写进 `recording.manualPause`/`manualResume` 的 origin。
/// 暂停只从前三处来;继续还可以来自胶囊、提示条、悬浮小窗。
public enum PauseControlOrigin: String, Sendable {
  case toolbar
  case appMenu
  case statusItem
  case capsule
  case banner
  case overlay
}

/// 暂停提问(会议提醒胶囊「录音已在 10:42 暂停」)为什么出现,写进 `recording.pausePrompt` 的 origin
/// (`docs/features/manual-pause/prd.md`「诊断账本」)。
public enum PausePromptOrigin: String, Sendable {
  /// 主动暂停满 15 分钟。
  case elapsed
  /// 被跟踪的通话在暂停中结束。
  case callEnded
  /// 暂停中合盖、醒来。
  case wake
}

/// 暂停中结束的来源,写进 `recording.sleepEnd`(合盖)或 `recording.manualPauseEnd`(主动)的 origin。
public enum SleepPauseEndOrigin: String, Sendable {
  /// 暂停提问(胶囊或提示条)上的「结束记录」。
  case prompt
  /// 顶栏「结束会议」→ 结束选择,以及其余经 `stop()` 的结束。
  case endChoice
  /// 暂停中开了新会议。
  case newMeeting
}

/// 放行睡眠时的收尾结果,写进 `recording.sleepPause` 的 outcome。
public enum SleepPauseReleaseOutcome: String, Sendable {
  /// 收尾做完。
  case ready
  /// 等满上限还没做完;没做完的收尾醒来后接着做。
  case capped
  /// 当前没有睡眠暂停(不在录制相位,或已经结束)。
  case notPaused
}

/// 采集路标识(会中健康监测的运行时键,不入 meeting.json;
/// 持久化的路级失败仍走 `CaptureLegFailure.Leg`)。
public enum CaptureLeg: String, CaseIterable, Sendable, Hashable {
  case microphone
  case systemAudio

  /// 会中单路健康提示用的路名。散会后的黄条、悬停、完整性卡与纪要已改用「麦克风」「系统声音」
  /// (capture-source-exit 已批文字稿);会中这几句不在那份稿里,仍是旧说法,留给以后。
  public var displayName: String {
    switch self {
    case .microphone: return "你的麦克风声音"
    case .systemAudio: return "系统播放声音"
    }
  }

}

/// 单路采集健康状态机(08-05 自愈单 design 定案):
/// healthy → stalled(重试中,attempts 递增) → recovered(缺口已补静音) / givenUp(停止重试)。
public enum CaptureLegHealthCause: Equatable, Sendable {
  case noFrameProgress
  case runtimeError
}

public enum CaptureLegHealth: Equatable, Sendable {
  case healthy
  case stalled(since: Date, attempts: Int, cause: CaptureLegHealthCause = .noFrameProgress)
  case recovered(gapSeconds: Double, cause: CaptureLegHealthCause = .noFrameProgress)
  case givenUp(lastGoodSecondsIntoMeeting: Double, cause: CaptureLegHealthCause = .noFrameProgress)
}

/// 看门狗参数(design 定案:5s 采样、≥10s 无增长判停、重试 立即/15s/30s 共 3 次)。
/// 验证注入缩短时标以避免固定墙钟长等;产品代码一律用默认值。
public struct CaptureHealthPolicy: Sendable {
  /// 麦克风启动必须有界；蓝牙 HFP 协商卡住时不能无限阻塞会话启动。
  /// 阈值取 20s:DJI Wireless Mic Rx(USB)冷启动 `mic.startRunning` 实测
  /// 12.58/12.69/13.33s 完成(start-failures-20260821),10s 会把迟到的成功掐成失败。
  public var microphoneStartTimeout: TimeInterval
  public var sampleInterval: TimeInterval
  public var stallThreshold: TimeInterval
  /// 判定「这一路跟得上会议时钟」的最低出帧速率(帧/秒)。
  ///
  /// 只问「有没有多出帧」分不出健康与涓流:2026-09-04 事故里 systemAudio 全程平均
  /// 约 103 帧/秒(48 kHz 额定的 0.2%),每个采样周期都有增量,于是整场停在
  /// `.healthy`、一条 `audioLeg.*` 都没有。取值刻意远低于任何真实采样率
  /// (16 kHz 麦克风也有 16 倍余量),只用来把「几乎不出帧」和「正常出帧」分开。
  public var minimumProgressFramesPerSecond: Double
  /// 第 N 次重试距「判停/上一次尝试」的等待;个数即重试上限。
  public var retryDelays: [TimeInterval]
  /// 单次重建的上界。
  ///
  /// 重建把活派到采集队列再等 continuation;队列被楔住时它永远不返回,而重建是在
  /// 唯一那条采样循环里被 await 的——2026-09-04 事故里三次重建各等了 67/78/78 分钟,
  /// 设计的 0/15/30 秒节奏因此失效,同一场的 systemAudio 也整段没被采样过。
  /// 取 20s 与 `microphoneStartTimeout` 同源:重建走的就是一次完整的停+起,
  /// DJI 无线麦冷启动实测 12.58/12.69/13.33s,再小会把慢成功掐成超时。
  public var rebuildTimeout: TimeInterval
  /// recovered 横幅短暂显示后转回 healthy(消失)的时长。
  public var recoveredNoticeDuration: TimeInterval
  /// 启动看门狗阈值(08-20 失败可自证单,G4):`start()` 超过该时长仍未到终态,
  /// 先行 flush 启动轨迹(stuck)。裸 await 卡死不抛异常、HangSentinel 也不触发
  /// (actor suspension 不是主线程卡死),没有它这类失败在磁盘上零痕迹;
  /// 同一个看门狗也让「慢成功」留下对照样本。
  public var startupStuckThreshold: TimeInterval
  /// 按 App 录制时读家族进程、检查扩集的间隔。要比 `sampleInterval` 密：新 helper 出声到 tap 带上它
  /// 之间的这段声音是录不到的，间隔就是最坏的漏录时长。
  public var scopeSampleInterval: TimeInterval
  /// tap 里连续全零（而该 App 在输出）多久后提示改录全部系统声音，见 `SystemAudioScopePlanner`。
  public var scopeSilentTapSeconds: TimeInterval
  /// 麦克风连续纯零多久算「数字静音」并触发一次自愈(2026-10-20)。
  ///
  /// 30 秒是产品取值:通话软件在没人说话时也会输出全零帧,太短会在安静的会里误报;
  /// 而 2026-10-20 那场 177 秒纯零说明等待的代价是整段「我」侧母带。
  /// 验证注入缩短它,产品代码一律用默认值。
  public var microphoneSilentSeconds: TimeInterval

  public init(
    microphoneStartTimeout: TimeInterval = 20,
    sampleInterval: TimeInterval = 5,
    stallThreshold: TimeInterval = 10,
    minimumProgressFramesPerSecond: Double = 1_000,
    retryDelays: [TimeInterval] = [0, 15, 30],
    rebuildTimeout: TimeInterval = 20,
    recoveredNoticeDuration: TimeInterval = 15,
    startupStuckThreshold: TimeInterval = 30,
    scopeSampleInterval: TimeInterval = 1,
    scopeSilentTapSeconds: TimeInterval = 30,
    microphoneSilentSeconds: TimeInterval = 30
  ) {
    self.microphoneStartTimeout = microphoneStartTimeout
    self.sampleInterval = sampleInterval
    self.stallThreshold = stallThreshold
    self.minimumProgressFramesPerSecond = minimumProgressFramesPerSecond
    self.retryDelays = retryDelays
    self.rebuildTimeout = rebuildTimeout
    self.recoveredNoticeDuration = recoveredNoticeDuration
    self.startupStuckThreshold = startupStuckThreshold
    self.scopeSampleInterval = scopeSampleInterval
    self.scopeSilentTapSeconds = scopeSilentTapSeconds
    self.microphoneSilentSeconds = microphoneSilentSeconds
  }

  public var maximumAttempts: Int { retryDelays.count }
}

private struct MicrophoneStartTimedOut: Error {}

private enum MicrophoneStartOutcome: @unchecked Sendable {
  case completed(Result<Void, Error>)
  case timedOut
  case cancelled
}

/// 单次采集重建的结局。`timedOut` 不代表重建失败,只代表**采样循环不再等它**:
/// 在飞的重建继续在采集队列上跑,循环回去按节奏采样另一路、排下一次尝试。
///
/// Safety invariant: single-owner 的一次性传值——由 `rebuildCapture` 里那个重建 Task
/// 构造一次、经 `AsyncStream` 交给唯一在等的采样循环消费一次,之后不再被任何人读写,
/// 内部也没有可变状态。`@unchecked` 只是因为 `Result<Void, Error>` 里的 `Error`
/// 不是 `Sendable`(与同文件 `MicrophoneStartOutcome` 同因),不是在放宽真实共享。
private enum CaptureRebuildOutcome: @unchecked Sendable {
  case completed(Result<Void, Error>)
  case timedOut
  case cancelled
}

@MainActor
public final class RecordingSession: ObservableObject {
  @Published public private(set) var phase: RecordingSessionPhase = .idle {
    didSet {
      reconcileMicrophoneInput()
      guard VoiceprintMode.current.includesAcquaintances else { return }
      LiveVoiceprintReview.shared.recordingChanged(phase.isBusy)
      if phase == .stopping || phase == .failed || phase == .idle {
        voiceprintSession?.finish()
        voiceprintSession = nil
        liveVoiceprintNames = [:]
      }
    }
  }
  @Published public private(set) var microphoneInputPreference: MicrophoneInputPreference =
    .automatic
  @Published public private(set) var microphoneInputDevices: [MicrophoneInputDevice] = []
  @Published public private(set) var microphoneInputDirectoryIsKnown = false
  @Published public private(set) var microphoneInputStatus: MicrophoneInputStatus = .unready(
    reason: "正在读取麦克风设备"
  )
  @Published public private(set) var currentMeetingDirectory: URL?
  /// 当前这一场的身份:建会成功那一刻 record 里 `meeting.json` 的 id,单独保存。目录路径会被同日同名的下一场复用,
  /// 认「是不是同一场」用它(票 02「一场会的身份」)。只在真正换场(下一场建会成功)、清会、开会失败时重置;
  /// 改名、切语言、暂停区间落盘、stop 刷新 record 都会用磁盘上的元数据重建 `currentRecord`,不改它
  /// ——磁盘上的 id 被换掉时,重建出来的是别人的身份。在目录发布之前就位,目录变化时已经可读。
  public private(set) var currentMeetingID: UUID?
  @Published public private(set) var currentTitle: String?
  /// 本场开录语言。成功开录后偏好会回到 auto，会中标签和横幅读这里，不读偏好。
  @Published public private(set) var currentLanguage: MeetingLanguage?
  /// 本场速记引擎能否会中换语种(`LiveLanguageSwitching`)。不能时会中只读,改选只管下一场。
  @Published public private(set) var canSwitchLanguageLive = false
  @Published public private(set) var issue: RecordingSessionIssue? {
    didSet {
      isIssueAcknowledged = false
      isIssueClosed = false
    }
  }
  /// 系统框的「知道了」点过了。只管那个框不再弹；`issue` 和红条留到下一次开始。
  @Published public private(set) var isIssueAcknowledged = false
  /// 失败红条的 × 点过了，各页一起收起。只管显示，不影响补写和会议状态；下一次失败换了 `issue` 再出现。
  @Published public private(set) var isIssueClosed = false
  @Published public private(set) var liveSegments: [TranscriptSegment] = []
  /// 系统声行的说话人标注，按行身份另存，不改 `liveSegments` 和 jsonl。没有的行显示「对方」。
  /// 只在本场有说话人时间线时才有值（local-speaker-diarization 票 03）。
  @Published public private(set) var liveSpeakerLabels: [LiveTranscriptRowID: LiveSpeakerLabel] = [:]

  /// 会中每次解码的非持久观察(引擎支持时)。结果任务收到观察、经幻听过滤后立即在主线程同步送出,
  /// 带 segment 的观察先于该 segment 的写盘等待与 `liveSegments` 更新发出:订阅方(点名提醒)按收到时刻
  /// 判定资格,写盘耗时不改变资格。幻听过滤会跳过的观察不发。收到顺序不变,无重放;
  /// `stop()` 返回前最后一条已送出。不支持观察的引擎不产生任何观察。
  public var liveDecodeObservations: AnyPublisher<LiveDecodeObservation, Never> {
    liveDecodeObservationSubject.eraseToAnyPublisher()
  }
  private let liveDecodeObservationSubject = PassthroughSubject<LiveDecodeObservation, Never>()
  /// 麦克风采集电平(0~1,-50dBFS~0dBFS 线性映射),≤10Hz 节流发布;仅录制中有值。
  @Published public private(set) var microphoneLevel: Float = 0
  /// 只暂停麦克风内容；系统声、录制时钟与母带写入均继续。
  @Published public private(set) var isMicrophonePaused = false
  /// **仅供截图装置**摆出「正在录制」那一屏。真实录制链路一律走 `start()`——
  /// 这里只改三个 `@Published` 的呈现值,不开音频、不落盘、不动 meeting.json。
  ///
  /// 2026-09-21 加:闲聊与暂停麦克风从控制轨搬到顶栏之后,这两颗按钮只在录制中显示,
  /// 而截图装置拍到的是 `.idle` 的舱 —— 我看不见自己刚改的东西。
  /// 拍不到 = 看不见,所以宁可留这个窄口子(与 `LocalModelAssetManager.makePreviewReady` 同类)。
  public func applyPreviewRecordingState(
    startedAt: Date = Date(timeIntervalSinceNow: -1_862),
    title: String = "TE 周会：网关交期与监控窗口",
    isMicrophonePaused: Bool = false
  ) {
    self.startedAt = startedAt
    currentTitle = title
    self.isMicrophonePaused = isMicrophonePaused
    transition(to: .recording, reason: .previewFixture)
  }

  /// 本场录音的权威起点(= meeting.json 的 startedAt)。
  ///
  /// 界面层原先各自记一个"点开始的那一刻",于是**从菜单栏开录时根本没人记**——
  /// 笔记时间戳全成 00:00,「标记」取到的又是 [0,0] 空窗口,一按必报「提炼失败」
  /// (2026-07-29 实测,连挂 7 次)。起点只能由这里发布,两条开录路径才不会分叉。
  @Published public private(set) var startedAt: Date?
  /// 由会议检测提醒启动时被确认的会议 App（身份与通话开始时刻）；手动开始为 nil。
  @Published public private(set) var sourceApp: MeetingCallInfo?
  /// 系统声录制范围的会中提示（回退成全局、tap 里全零）。运行时状态，不入 meeting.json。
  @Published public private(set) var systemAudioScopeNotice: SystemAudioScopeNotice?
  /// Pro 模式的那一句中性提示(PR-08;界面在 PR-10 画):开录时 Pro 模型需要修复,或会中改用了标准识别。
  /// 同一场最多一句,下一场开始与散会时清空。运行时状态,不入 meeting.json(那里记 `liveTranscriber`)。
  @Published public private(set) var liveEngineNotice: LiveEngineNotice?
  /// 单路失败的非模态横幅文案(08-05 事故:单路失败不再拖垮整场,不弹模态对话框)。
  /// 非 nil 即"部分完成":整场仍是 completed,会后流水线照常;文案含缺失起点与保住了什么。
  @Published public private(set) var partialCaptureNotice: String?
  /// 会中路级健康(08-05 自愈单):统计推进看门狗驱动,UI 据此出非模态横幅。
  /// 运行时状态,不入 meeting.json;与既有「30 秒纯零静音」看门狗是两套信号
  /// (那边帧在流但纯零,这边帧停摆),不合并。
  @Published public private(set) var legHealth: [CaptureLeg: CaptureLegHealth] = [:]
  /// 录音中电脑睡眠的整场暂停;nil = 没有暂停。相位仍是 `recording`。
  @Published public private(set) var sleepPause: SleepPauseState?
  /// 本场录音从某处起没存上(写入器停写)。只用来提醒,不改采集、不触发重建;写入器不会恢复,
  /// 所以出现后一直留到下一场开始。
  @Published public private(set) var saveFailure: RecordingSaveFailure?

  private let store: MeetingStore
  private let systemAudioCapture: any SystemAudioCapturing
  private let microphoneCapture: any MicrophoneAudioCapturing
  private let inputDeviceMonitor: AudioInputDeviceMonitor
  private let microphoneInputSettings: MicrophoneInputSettings
  private let verificationMicrophoneWaiter: (@Sendable () async -> Void)?
  private var inputDirectorySubscription: AnyCancellable?
  private var desiredMicrophoneTarget: MicrophoneInputTarget?
  private var lastResolvedMicrophoneDevice: MicrophoneInputDevice?
  private var microphoneRouteRevision: UInt64 = 0
  private var consumedMicrophoneRouteRevision: UInt64?
  private var confirmedMicrophoneBinding: MicrophoneInputBinding?
  private var microphoneRouteFailure: String?
  private var microphoneDirectoryFailure: String?
  private var microphoneOperationOrdinal: UInt64 = 0
  private var microphoneOperation: MicrophoneOperation?

  private struct MicrophoneOperation: Equatable {
    let epoch: UInt64
    let ordinal: UInt64
    let target: MicrophoneInputTarget
  }
  private let transcriberFactory: @Sendable (String) throws -> any TranscriberEngine
  /// 本场走 Pro 时建会中引擎(PR-08),第二个参数是 1.7B 模型文件。默认交 `TranscriberEngineFactory`;
  /// 只在 `LiveProPlan.pro` 且绑定是 Qwen3-ASR 时用,其余一律走 `transcriberFactory`。
  private let proTranscriberFactory: @Sendable (String, URL) throws -> any TranscriberEngine
  private let healthPolicy: CaptureHealthPolicy
  private let configuration: RecordingSessionConfiguration
  /// 启动失败证据的落点(诊断包整目录收集该目录,证据自动进包)。
  /// 验证一律注入临时目录,绝不写用户真目录。
  private let diagnosticsRoot: URL
  /// 完备度落盘执行体(默认真 scanner;验证注入慢实现,把 discard 竞态时序钉成确定性)。
  private let completenessScan: @Sendable (MeetingPaths) -> Void
  private let logger = Logger(
    subsystem: "com.justsaid.app",
    category: "RecordingSession"
  )

  private var currentRecord: MeetingRecord?
  private var transcriberEngine: (any TranscriberEngine)?
  private var liveEchoCancellationStage: LiveEchoCancellationStage?
  private var finalLiveEchoCancellationStatistics: LiveEchoCancellationStatistics?
  private var transcriptionDelivery: RecordingTranscriptionDelivery?
  private var transcriberResultsTask: Task<Error?, Never>?
  /// 消费引擎的 `engineEvents`(Pro 回退);引擎 stop 结束事件流后随之结束。
  private var liveEngineEventsTask: Task<Void, Never>?
  /// 本场开会时定的 Pro 计划、会中速记的 providerID,以及引擎 stop 返回时的报告与记录(散会写盘与账本用)。
  private var liveProPlan: LiveProPlan = .off
  private var liveTranscriberProviderID: String?
  private var finalLiveEngineReport: TranscriberLiveEngineReport?
  private var finalLiveTranscriberRecord: LiveTranscriberRecord?
  private var liveEngineDrainedAt: Date?
  private var liveTranscriptWriter: LiveTranscriptWriter?
  private var speakerSlot: SpeakerStageSlot?
  // 采集入口可以先换成新队列。进度和标注仍交给正在收尾的那一段。
  private var voiceprintSession: LiveVoiceprintSession?
  @Published package private(set) var liveVoiceprintNames: [Int: String] = [:]

  package func canRejectVoiceprint(_ number: Int) -> Bool { voiceprintSession?.canReject(number) == true }

  package func liveVoiceprintPerson(_ number: Int) -> UUID? { voiceprintSession?.person(number) }

  package func correctLiveVoiceprint(number: Int, nickname: String?, person: UUID? = nil) async throws {
    guard let voiceprintSession else { throw VoiceprintStore.Error.stale }
    try await voiceprintSession.correct(number: number, nickname: nickname, person: person)
  }

  private var speakerStage: SpeakerDiarizationStage?
  private var speakerReleaseTask: Task<SpeakerPause?, Never>?
  private var speakerReloadTask: Task<Void, Never>?
  private var speakerProgressTask: Task<Void, Never>?
  private var speakerTimeline: SpeakerTimeline?
  private var speakerLabeler = LiveSpeakerLabeler()
  /// 下面两项与 `liveEngineReport` 都按整场累计:暂停中释放的引擎停下时并入,散会时再并入最后一个,
  /// 与不暂停的会同一口径(manual-pause 票 01)。
  private var transcriberASRAnchorGapFrames: [AudioSource: UInt64] = [:]
  private var transcriberLiveEmissionStats: [AudioSource: LiveEmissionStats] = [:]
  private var liveEngineReport: TranscriberLiveEngineReport?
  /// 两路回调送音频去的引擎。只有开录时引擎起来了才有;暂停中释放后空着,继续时换成新建的。
  private var liveEngineSlot: LiveTranscriberSlot?
  /// 已停的引擎的结果任务里第一个写盘错误,散会时与最后一个引擎的一起报。
  private var retiredLiveEngineError: Error?
  /// 暂停中释放引擎、继续时重新加载(两件事互相等,不会同时在飞)。
  private var liveEngineReleaseTask: Task<Void, Never>?
  private var liveEngineReloadTask: Task<Bool, Never>?
  /// 本次整场暂停开始的时刻(`systemUptime`,睡眠时不走),算「暂停后多久释放」。
  private var pauseBeganUptime: TimeInterval?
  private var healthMonitorTask: Task<Void, Never>?
  /// 录音期间最近一次收到「即将睡眠」的时刻;唤醒时用来算睡了多久,不跨场。
  private var systemSleepStartedAt: Date?
  /// 采集时钟(`mach_absolute_time`,睡眠时不走)。验证注入桩时钟,产品代码一律默认值。
  private let hostClock: @Sendable () -> UInt64
  /// 诊断事件账本。验证注入临时目录,产品代码一律 `.shared`。
  private let diagnosticLedger: DiagnosticEventLedger
  /// 每场会 `stop()` 收尾完成后调一次(成功或失败都调),传会议 ID 与本场条件。App 用它排「散会 5 分钟」
  /// 的内存采样(`ProcessMemorySampler`,长会议性能票 07);不影响结束流程。
  package var onMeetingEnded: (@MainActor (UUID, MeetingMemoryContext) -> Void)?
  /// 本场全部睡眠暂停记录(含未闭合的那条),整表落 meeting.json。
  /// 界面只读:实时转写区按闭合的那几条画接缝分隔行。
  @Published public private(set) var sleepPauses: [SleepPause] = []
  /// 当前暂停的关门时刻(host time)。
  private var sleepCutoffHostTime: UInt64?
  /// 历次睡眠暂停从会议时间轴上剪掉的 host time 总长。会议时间轴 epoch = 会话 epoch + 这个数。
  /// `sessionEpochHostTime` 本身不动:它还是本场麦克风操作的身份。
  private var excisedHostTicks: UInt64 = 0
  /// 上一次查暂停不变量时的快照,给「只增不减」比较用。
  private var lastPauseInvariantSnapshot: PauseStateSnapshot?
  /// 睡前收尾(两路收采集源)。「继续」和结束都先等它收敛。
  private var sleepSuspendTask: Task<Void, Never>?
  /// 每路各自的收源任务。暂停中结束时每路 stop 只等本路收源,一路卡在 HAL 不拖住另一路收尾。
  private var sleepLegSuspendTasks: [CaptureLeg: Task<Void, Never>] = [:]
  private var sleepPauseRequestedUptime: TimeInterval?
  /// 进行中的「继续记录」。在飞时又收到「即将睡眠」,这次继续作废(见 `beginPause`)。
  private var sleepResumeTask: Task<Bool, Never>?
  /// 「继续记录」进行中又收到「即将睡眠」:继续不开门,把已起的采集源再收掉,沿用同一条暂停。
  private var sleepRequestedDuringResume = false
  /// 按 App 录制的本场状态：范围记录（写进 meeting.json）、家族来源与规划器。nil = 本场尚未开录。
  private struct SystemScopeState {
    var record: SystemAudioScopeRecord
    var appKey: String?
    var source: (any AppFamilyProcessSource)?
    var planner: SystemAudioScopePlanner?
    var outputSample: (value: SystemAudioSourceOutput, at: Date)?
    var hasShownQuietNotice = false
    var hadPossibleOutput = false
    var outputIdleSince: Date?
    var reportedIdle = false
    var continueGloballyAfterPause = false
    var suppressGlobalSwitchNotice = false

    mutating func observeOutput(_ family: [AudioProcessSample]) {
      let activity = SystemAudioSourceOutput(family: family)
      let now = Date()
      outputSample = (activity, now)
      outputIdleSince = activity == .idle ? (outputIdleSince ?? now) : nil
      if activity != .idle { hadPossibleOutput = true }
    }
  }
  private var systemScope: SystemScopeState?
  private var scopeMonitorTask: Task<Void, Never>?
  /// 每开一场加一：停止后不再等待的范围任务醒来时，据此认出自己属于上一场。
  private var recordingGeneration: UInt64 = 0
  /// 系统声路在飞重建的所有权凭证：健康看门狗与范围路径都会派重建，完成时只清自己登记的那一个。
  private var legRebuildTokens: [CaptureLeg: UUID] = [:]
  private let tapPeakProbe = SystemTapPeakProbe()
  private var legWatchStates: [CaptureLeg: LegWatchState] = [:]
  /// 在飞的物理重建,每路至多一个。`rebuildTimeout` 只解除**采样循环**的等待,
  /// 重建本身的所有权仍留在会话:同一路不再派第二个,`stop()` 也必须等它收敛后
  /// 才去拆采集。系统声的 `rebuild()` 是非隔离 async、直接读写 tap/聚合设备/IO 句柄
  /// (没有麦克风那条串行 captureQueue),两个重建重叠或重建与 teardown 重叠会互相
  /// 销毁对方刚建好的资源(review 5120025793 §1)。
  private var legRebuildTasks: [CaptureLeg: Task<Void, Never>] = [:]
  /// 麦克风纯零看门狗的会话级引用。自愈后要用它判断「声音有没有真的回来」——
  /// 只看 `microphoneLevel` 不够:`levelThrottle` 是 10Hz 节流,重建后第一帧还没
  /// 发布时读到的仍是旧值。
  private var silenceWatchdog: SilenceWatchdogBox?
  /// 在飞自愈与已发提示各有自己的身份。共享 issue 可能已被改名等其他错误替换。
  private var silenceEpisode: UUID?
  private var silentMicrophoneIssueID: UUID?
  private var sessionEpochHostTime: UInt64?
  private var microphonePauseIntervals: [MicrophonePauseInterval] = []
  /// 自动重建额度耗尽后确认过的中断。每路同一时刻至多一个未闭合区间；
  /// 只在 stop 的 meeting.json 原子提交中落盘，不在会中增加写盘系统。
  private var captureInterruptions: [CaptureInterruption] = []
  /// 本场会中出过的问题(本地速记、麦克风静音、系统声音),散会时写进 meeting.json。
  private var inMeetingFailures = InMeetingFailureLog()
  /// stop 尾部派发的完备度落盘任务(utility 级 detached,stop 不等它,异步性保留)。
  /// 废弃路径删目录前必须收敛它:重载下该任务可被推迟进删除窗口,atomic 写
  /// completeness.json 与 removeItem 互撞 → 废弃失败(08-20 高负载 3/30 实证)。
  private var pendingCompletenessScan: Task<Void, Never>?
  /// 盘不在或盘满时结束的会议,终态等能写时补写(`saveEndingWhenPossible`)。
  /// 键是会议 id:废弃一场只停它自己的,不动前一场还没补上的。
  private var pendingEndingSaves: [UUID: (directory: URL, task: Task<Void, Never>)] = [:]
  /// 终态还在等补写的会议目录。中断修复要跳过它们:补写会盖掉别人在这期间写的状态。
  public var directoriesAwaitingEndingSave: [URL] { pendingEndingSaves.values.map(\.directory) }
  /// 终态补写成功的会议目录。会议库据此重读,不用离开再进。
  public let endingSaved = PassthroughSubject<URL, Never>()
  /// 建会到两路开始采集隔了几秒。录音文件从采集开始算,会议计时从建会算。
  private var captureLeadSeconds: TimeInterval = 0

  /// 看门狗单路记账(仅监测任务读写,MainActor 串行)。
  private struct LegWatchState {
    /// 上一次**采样**读到的帧数与时刻——速率窗口的起点,每轮都前移。
    var lastFrames: UInt64
    var lastSampledAt: Date
    /// 上一次**合格推进**的时刻——停摆阈值的起点,只在达标时才前移。
    var lastProgressAt: Date
    var hasObservedFrames: Bool
    var stalledSince: Date?
    var cause: CaptureLegHealthCause = .noFrameProgress
    var runtimeErrorAt: Date?
    var consumedRuntimeGeneration: UInt?
    var attempts = 0
    var nextRetryAt: Date?
    var recoveredAt: Date?
    /// 重试额度一旦耗尽，本场不再补充；即使迟到帧回来也不重新发物理 rebuild。
    var retryBudgetExhausted = false
    /// 当前是否处于一个尚未恢复的 given-up 中断；迟到帧可将它关闭。
    var isGivenUp = false
    /// 这一路最后一次真正出帧的会议时刻，跨暂停保留（capture-source-exit 票 02）。暂停时写：
    /// 暂停前在正常出帧取暂停那一刻，已在停摆取停摆起点；已经有值（上次继续后还没重新出帧）不覆盖。
    /// 继续后重新合格出帧就清掉。继续后起不来、最后放弃时，中断起点取它，不取继续那一刻的接缝
    /// （每次继续都把 `lastProgressAt` 重置为接缝，多次继续都失败时接缝会一路往后挪）。
    var lastGoodSecondsAcrossPause: Double?
    var sourceIdleSince: Date?
    var systemSwitchFailedAt: Date?
  }

  public init(
    store: MeetingStore = MeetingStore(),
    systemAudioCapture: any SystemAudioCapturing = SystemAudioCapture(),
    microphoneCapture: any MicrophoneAudioCapturing = MicrophoneCapture(),
    inputDeviceMonitor: AudioInputDeviceMonitor? = nil,
    microphoneInputSettings: MicrophoneInputSettings? = nil,
    verificationMicrophoneWaiter: (@Sendable () async -> Void)? = nil,
    transcriberFactory: @escaping @Sendable (String) throws -> any TranscriberEngine = {
      try TranscriberEngineFactory().make(providerID: $0)
    },
    proTranscriberFactory: @escaping @Sendable (String, URL) throws -> any TranscriberEngine = {
      try TranscriberEngineFactory().make(
        providerID: $0, pro: ProRecognizerConfiguration(proModelURL: $1))
    },
    healthPolicy: CaptureHealthPolicy = CaptureHealthPolicy(),
    configuration: RecordingSessionConfiguration = RecordingSessionConfiguration(),
    completenessScan: @escaping @Sendable (MeetingPaths) -> Void = {
      CompletenessScanner().scan(paths: $0)
    },
    diagnosticsRoot: URL = FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("JustSaid", isDirectory: true)
      .appendingPathComponent("diagnostics", isDirectory: true),
    hostClock: @escaping @Sendable () -> UInt64 = { AudioCaptureClock.nowHostTime() },
    diagnosticLedger: DiagnosticEventLedger = .shared
  ) {
    self.hostClock = hostClock
    self.diagnosticLedger = diagnosticLedger
    self.store = store
    self.systemAudioCapture = systemAudioCapture
    self.microphoneCapture = microphoneCapture
    self.inputDeviceMonitor = inputDeviceMonitor ?? AudioInputDeviceMonitor()
    self.microphoneInputSettings = microphoneInputSettings ?? MicrophoneInputSettings()
    self.verificationMicrophoneWaiter = verificationMicrophoneWaiter
    self.transcriberFactory = transcriberFactory
    self.proTranscriberFactory = proTranscriberFactory
    self.healthPolicy = healthPolicy
    self.configuration = configuration
    self.completenessScan = completenessScan
    self.diagnosticsRoot = diagnosticsRoot
    microphoneInputPreference = self.microphoneInputSettings.load()
    inputDirectorySubscription = self.inputDeviceMonitor.$snapshot.sink { [weak self] snapshot in
      self?.receiveMicrophoneDirectory(snapshot)
    }
    self.inputDeviceMonitor.start()
  }

  /// Only an explicit user action changes persisted intent. Temporary routing never calls save.
  ///
  /// 录制中重选**同一个**设备是一次明确的「再试一次」(2026-10-20 owner 实测:
  /// 切换失败后再点同一项毫无反应,用户以为菜单坏了)。意图没变就不重写偏好文件,
  /// 只把这一次重选当成新的路由机会;不在录制中时才按「没有变化」早退。
  @discardableResult
  public func selectMicrophoneInput(_ preference: MicrophoneInputPreference) -> Bool {
    guard phase != .stopping else { return false }
    if case .device(let uid, _) = preference, uid.rawValue.isEmpty { return false }
    let isSameIntent = preference == microphoneInputPreference
    if isSameIntent {
      guard phase == .recording else { return false }
      // **已经确认在用同一个设备 = 没有变化**:不拿一次拆建去折腾正在工作的采集。
      if let binding = confirmedMicrophoneBinding, let target = desiredMicrophoneTarget,
        binding.device.isSameEndpoint(as: target.device)
      {
        return false
      }
      // 否则这是一次明确的「再试一次」:作废已消耗的路由版本,重算目标(偏好仍是这一项,
      // 可能已回落),让 reconcile 再给一次机会。
      microphoneRouteRevision &+= 1
      microphoneRouteFailure = nil
      receiveMicrophoneDirectory(inputDeviceMonitor.snapshot)
      return true
    }
    microphoneInputPreference = preference
    microphoneInputSettings.save(preference)
    receiveMicrophoneDirectory(inputDeviceMonitor.snapshot)
    return true
  }

  /// 一台麦克风都没有时的未就绪原因。会中提示条按它补上影响和出路(ui-polish A-02),
  /// 开录失败的对话框只说这一句,不承诺「接上后自动用」。
  public nonisolated static let noMicrophoneReason = "没找到麦克风"

  private func receiveMicrophoneDirectory(_ snapshot: MicrophoneInputDirectorySnapshot) {
    microphoneInputDirectoryIsKnown = snapshot.queryFailure == nil
    microphoneInputDevices = snapshot.devices
    if let failure = snapshot.queryFailure {
      // Query jitter is unknown, not a positively observed availability edge.
      desiredMicrophoneTarget = nil
      microphoneDirectoryFailure = failure
      reconcileMicrophoneInput()
      return
    }
    let device: MicrophoneInputDevice?
    var fallback: String?
    switch microphoneInputPreference {
    case .automatic:
      device = snapshot.devices.first { $0.uid == snapshot.defaultInputUID }
    case .device(let uid, let name):
      if let preferred = snapshot.devices.first(where: { $0.uid == uid }) {
        device = preferred
      } else {
        device = snapshot.devices.first { $0.uid == snapshot.defaultInputUID }
        fallback = "首选\(name ?? "麦克风")未连接，已临时回落至\(device?.name ?? "系统输入")"
      }
    }
    guard let device else {
      desiredMicrophoneTarget = nil
      lastResolvedMicrophoneDevice = nil
      microphoneDirectoryFailure = Self.noMicrophoneReason
      reconcileMicrophoneInput()
      return
    }
    guard device.captureID != nil else {
      // An unresolved join is not an attempted endpoint or proof of a disconnect.
      desiredMicrophoneTarget = nil
      microphoneDirectoryFailure = "无法核对所选麦克风与采集设备的对应关系"
      reconcileMicrophoneInput()
      return
    }
    if lastResolvedMicrophoneDevice?.isSameEndpoint(as: device) != true {
      microphoneRouteRevision &+= 1
      microphoneRouteFailure = nil
    }
    lastResolvedMicrophoneDevice = device
    desiredMicrophoneTarget = MicrophoneInputTarget(
      device: device, revision: microphoneRouteRevision, fallbackReason: fallback
    )
    microphoneDirectoryFailure = nil
    reconcileMicrophoneInput()
  }

  /// One latest target and one spent opportunity. Runtime accounting remains sampler-owned.
  private func reconcileMicrophoneInput() {
    guard let target = desiredMicrophoneTarget else {
      microphoneInputStatus = .unready(reason: microphoneDirectoryFailure ?? "麦克风输入待确认")
      return
    }
    guard phase == .starting || phase == .recording || phase == .stopping else {
      microphoneInputStatus = .idle(target: target)
      return
    }
    if microphoneOperation != nil || phase == .starting {
      microphoneInputStatus = .pending(target: target)
      return
    }
    if let binding = confirmedMicrophoneBinding,
      binding.device.isSameEndpoint(as: target.device)
    {
      if case .unready = microphoneInputStatus, silentMicrophoneIssueID != nil {
        // 目录查询恢复但未重建时，重新等一块可归属的信号。
        silenceWatchdog?.beginInput(waitingForSignal: true)
      }
      consumedMicrophoneRouteRevision = target.revision
      microphoneInputStatus = .active(binding: binding, fallbackReason: target.fallbackReason)
      return
    }
    guard phase == .recording else { return }
    // 睡眠暂停中不派重建:采集源已收,「继续」会按最新目标重新起麦克风。
    guard sleepPause == nil else { return }
    guard consumedMicrophoneRouteRevision != target.revision else {
      microphoneInputStatus = .unready(reason: microphoneRouteFailure ?? "麦克风实际输入尚未确认")
      return
    }
    guard legRebuildTasks[.microphone] == nil, let epoch = sessionEpochHostTime else { return }
    // 换麦接管后，旧输入自愈的采样等待不能给新输入发布告警。
    silenceEpisode = nil
    let operation = reserveMicrophoneOperation(target: target, epoch: epoch)
    let capture = microphoneCapture
    legRebuildTasks[.microphone] = Task { @MainActor [weak self] in
      let result: Result<MicrophoneInputBinding, Error>
      do { result = .success(try await capture.rebuild(target: target)) } catch {
        result = .failure(error)
      }
      self?.finishMicrophoneOperation(operation, result: result)
    }
  }

  private func reserveMicrophoneOperation(
    target: MicrophoneInputTarget, epoch: UInt64
  ) -> MicrophoneOperation {
    precondition(microphoneOperation == nil && legRebuildTasks[.microphone] == nil)
    microphoneOperationOrdinal &+= 1
    let operation = MicrophoneOperation(
      epoch: epoch, ordinal: microphoneOperationOrdinal, target: target)
    microphoneOperation = operation
    consumedMicrophoneRouteRevision = target.revision
    confirmedMicrophoneBinding = nil
    microphoneInputStatus = .pending(target: desiredMicrophoneTarget ?? target)
    return operation
  }

  /// The sole mic finish path. Neither a timed-out waiter nor an old task tail may clear a new slot.
  private func finishMicrophoneOperation(
    _ operation: MicrophoneOperation, result: Result<MicrophoneInputBinding, Error>
  ) {
    guard microphoneOperation == operation else { return }
    microphoneOperation = nil
    legRebuildTasks[.microphone] = nil
    guard sessionEpochHostTime == operation.epoch else { return }
    // 旧输入已排空。作废仍在等主线程的旧事件，绑定本身不算恢复。
    silenceWatchdog?.beginInput(
      waitingForSignal: silentMicrophoneIssueID != nil || silenceEpisode != nil)
    switch result {
    case .success(let binding):
      liveEchoCancellationStage?.setBypassed(binding.route == .vpio)
      if binding.device.isSameEndpoint(as: operation.target.device) {
        confirmedMicrophoneBinding = binding
        microphoneRouteFailure = nil
      } else {
        confirmedMicrophoneBinding = nil
        microphoneRouteFailure = "麦克风返回的实际设备与本次目标不一致"
      }
    case .failure(let error):
      confirmedMicrophoneBinding = nil
      microphoneRouteFailure = "麦克风未就绪：\(error.localizedDescription)"
    }
    reconcileMicrophoneInput()
  }

  @_spi(Verification) public var microphoneRoutingSnapshot:
    (operation: UInt64?, target: MicrophoneDeviceUID?, exhausted: Bool)
  {
    (
      microphoneOperation?.ordinal, microphoneOperation?.target.device.uid,
      legWatchStates[.microphone]?.retryBudgetExhausted ?? false
    )
  }

  /// 麦克风转为数字静音后的**有界自愈**(2026-10-20,owner 实录取证:本场 177 秒纯零
  /// 只弹了一句建议,整段「我」侧母带真丢了)。
  ///
  /// 次序是「先救,救不回来再说」:同设备重建一次 → 给采集一个采样周期确认声音回来
  /// → 回来了就只记诊断、不出横幅;没回来才发 `issue`,并且文案说清**已经试过重建**。
  /// 物理重建走既有的 `rebuildCapture(for:timeout:)`(唯一所有权 + `rebuildTimeout` 上界),
  /// 不新造采集路径。
  private func recoverSilentMicrophone(triggeredAt: TimeInterval) async {
    let episode = UUID()
    silenceEpisode = episode
    defer { if silenceEpisode == episode { silenceEpisode = nil } }
    inMeetingFailures.note(.microphoneSilent)
    appendCaptureDiagnostic(
      event: "audioLeg.silence", leg: .microphone, outcome: "detected",
      category: "digitalSilence"
    )
    guard silentMicrophoneIssueID == nil else { return }
    let rebuilt = await rebuildCapture(
      for: .microphone, timeout: healthPolicy.rebuildTimeout, trigger: .watchdog)
    guard phase == .recording, sleepPause == nil, silenceEpisode == episode else { return }
    if case .completed(.success) = rebuilt {
      // 重建返回不等于有声音:AVCaptureSession 起来也可能是全零帧。给一个采样周期
      // 让第一批 buffer 落地,再看信号有没有真的回来。
      try? await Task.sleep(
        nanoseconds: UInt64(max(0.5, healthPolicy.sampleInterval) * 1_000_000_000))
      guard phase == .recording, sleepPause == nil, silenceEpisode == episode else { return }
    }
    let heardSignal = silenceWatchdog?.hasSignal(since: triggeredAt) == true
    if heardSignal {
      appendCaptureDiagnostic(
        event: "audioLeg.silence", leg: .microphone, outcome: "recovered",
        category: "digitalSilence"
      )
      logger.notice("麦克风数字静音后自行恢复，未打断本场录音")
      return
    }
    logger.error("麦克风数字静音重建后仍未恢复，转为提示")
    let notice = Self.silentMicrophoneIssue()
    silentMicrophoneIssueID = notice.id
    issue = notice
  }

  /// 数字静音的用户文案。只在**已经重建过仍没有声音**时出现——这正是 2026-10-20
  /// 那 177 秒:当时只给了一句「建议在通话应用里换个麦克风」,既没说已经试过自动恢复,
  /// 也没告诉用户左侧那一格可以当场换输入。
  private static func silentMicrophoneIssue() -> RecordingSessionIssue {
    RecordingSessionIssue(
      title: "录不到你的声音",
      message: "麦克风已经连续一段没有收到任何声音，自动重建也试过了，仍未恢复；"
        + "很可能是被通话应用(微信/腾讯会议等)独占了，或者系统把这个麦克风切成了别的输入。"
        + "录音仍在继续，对方声音不受影响；左侧麦克风一格可以换一个输入设备，"
        + "换好后会立刻生效，不必结束本场。",
      settingsDestination: nil,
      cause: .capture
    )
  }

  /// 开一场会议。返回值说的是**这次调用**有没有把会议开到 `recording`:被相位门挡回(别的入口
  /// 已经开了一场)、开工失败都返回 false。调用方据此决定开成之后的事(写标签、清草稿、重置语言偏好)
  /// 归不归自己,不能只看调用返回时的相位(agent-reliability 票 29)。
  @discardableResult
  public func start(
    title: String = "会议",
    language: MeetingLanguage,
    providers: [RoleProviderBinding],
    systemAudioProcessIDs: [pid_t]? = nil,
    sourceApp: MeetingCallInfo? = nil,
    systemAudioFamily: (any AppFamilyProcessSource)? = nil,
    livePro: LiveProPlan = .off
  ) async -> Bool {
    var claimedGeneration: UInt64?
    await performStart(
      title: title, language: language, providers: providers,
      systemAudioProcessIDs: systemAudioProcessIDs, sourceApp: sourceApp,
      systemAudioFamily: systemAudioFamily, livePro: livePro,
      claimedGeneration: &claimedGeneration)
    return claimedGeneration != nil && claimedGeneration == recordingGeneration
      && phase == .recording
  }

  /// `claimedGeneration`:这次调用转到 `starting` 时拿到的场次号;被相位门挡回时保持 nil。
  private func performStart(
    title: String,
    language: MeetingLanguage,
    providers: [RoleProviderBinding],
    systemAudioProcessIDs: [pid_t]?,
    sourceApp: MeetingCallInfo?,
    systemAudioFamily: (any AppFamilyProcessSource)?,
    livePro: LiveProPlan,
    claimedGeneration: inout UInt64?
  ) async {
    // 暂停中开新会议:先按「结束记录」收掉暂停的那场(结束时间取睡前),再开新的一场。
    if phase == .recording, sleepPause != nil {
      await stop(sleepEndOrigin: .newMeeting)
    }
    guard phase == .idle || phase == .completed || phase == .failed else {
      return
    }
    // A previous timed-out physical start still owns the microphone until it returns.
    if let pending = legRebuildTasks[.microphone] { await pending.value }
    guard phase == .idle || phase == .completed || phase == .failed else { return }
    let speakerPlan = configuration.speakerDiarization()
    let startupStartedAt = Date()
    diagnosticLedger.append(
      event: "recording.start",
      source: "RecordingSession",
      fields: DiagnosticEventFields(
        family: "audio",
        operation: "recordingStart",
        purpose: "recording",
        origin: "app",
        outcome: "started"
      )
    )
    // 设备信息在**开工前**采一次留着,不到失败时才去查(2026-08-20 评审):
    // 摘要查询是同步 CoreAudio HAL 调用。如果启动超时的根因正是 HAL 被楔住
    // (无线麦场景完全可能),在失败分支里再查它,就会把「告诉用户出了什么事」
    // 这条路自己也挂住——诊断手段死在它要诊断的那个故障上。
    let inputDeviceSummary = desiredMicrophoneTarget?.device.summary ?? AudioInputDeviceSummary()
    let inputDeviceLabelAtStart = inputDeviceSummary.name
    // 本次启动的轨迹:面包屑进内存,失败/卡死/慢成功时落盘 start-failures-*.log
    // (诊断包整目录收集,证据自动进包)。notice 级让面包屑同时进持久 log store
    // (G1:info 级默认不落盘,`log show` 不加 --info 一条都看不见)。
    let trace = RecordingStartupTrace(
      startedAt: startupStartedAt,
      device: inputDeviceSummary,
      diagnosticsRoot: diagnosticsRoot
    )
    func logStartupStage(_ stage: String) {
      let elapsed = String(format: "%.1fs", Date().timeIntervalSince(startupStartedAt))
      logger.notice(
        "开会启动 stage=\(stage, privacy: .public) elapsed=\(elapsed, privacy: .public)"
      )
      trace.complete(stage: stage)
    }

    confirmedMicrophoneBinding = nil
    consumedMicrophoneRouteRevision = nil
    microphoneRouteFailure = nil
    silenceEpisode = nil
    silentMicrophoneIssueID = nil
    transition(to: .starting, reason: .startRequested)
    recordingGeneration &+= 1
    claimedGeneration = recordingGeneration
    // 会议检测提醒启动的记录带着被确认的会议 App；手动开始为 nil。只在内存里，P2 按它决定录哪些进程。
    self.sourceApp = sourceApp
    systemAudioScopeNotice = nil
    liveEngineNotice = nil
    liveProPlan = livePro
    liveTranscriberProviderID = nil
    finalLiveEngineReport = nil
    finalLiveTranscriberRecord = nil
    liveEngineDrainedAt = nil
    systemScope = nil
    _ = tapPeakProbe.drain()
    issue = nil
    inMeetingFailures.reset()
    partialCaptureNotice = nil
    saveFailure = nil
    currentRecord = nil
    currentMeetingID = nil
    currentMeetingDirectory = nil
    currentTitle = nil
    currentLanguage = nil
    canSwitchLanguageLive = false
    liveSegments = []
    speakerTimeline = nil
    speakerLabeler = LiveSpeakerLabeler()
    liveSpeakerLabels = [:]
    startedAt = nil
    transcriberASRAnchorGapFrames = [:]
    transcriberLiveEmissionStats = [:]
    liveEngineReport = nil
    liveEngineSlot = nil
    retiredLiveEngineError = nil
    liveEngineReleaseTask = nil
    liveEngineReloadTask = nil
    pauseBeganUptime = nil
    transcriptionDelivery = nil
    finalLiveEchoCancellationStatistics = nil
    microphoneLevel = 0
    isMicrophonePaused = false
    sessionEpochHostTime = nil
    microphonePauseIntervals = []
    captureInterruptions = []
    legHealth = [:]
    sleepPause = nil
    sleepPauses = []
    sleepCutoffHostTime = nil
    excisedHostTicks = 0
    checkPauseInvariants()
    sleepSuspendTask = nil
    sleepLegSuspendTasks = [:]
    sleepPauseRequestedUptime = nil
    sleepResumeTask = nil
    sleepRequestedDuringResume = false

    // 启动看门狗(G4):裸 await(requestPermission / systemAudioCapture.start)卡死
    // 不抛异常,HangSentinel 也不触发——超阈值先行 flush 轨迹(stuck),
    // 终态到达再由 markSuccess/flushFailure 追加终态行。detached:
    // 即使 MainActor 被饿死,落盘也不依赖它还活着。
    let startupWatchdog = Task.detached(priority: .utility) {
      [trace, threshold = healthPolicy.startupStuckThreshold] in
      let nanoseconds = UInt64(max(0.01, threshold) * 1_000_000_000)
      try? await Task.sleep(nanoseconds: nanoseconds)
      guard !Task.isCancelled else { return }
      trace.flushStuck()
    }

    do {
      trace.begin(stage: "storage")
      guard store.isStorageReachable() else { throw MeetingStorageUnavailable() }
      logStartupStage("storage")
      guard desiredMicrophoneTarget != nil else {
        throw AudioCaptureError.microphoneUnavailable(microphoneDirectoryFailure ?? "没有可用的麦克风输入")
      }
      trace.begin(stage: "permission")
      try await microphoneCapture.requestPermission()
      logStartupStage("permission")

      trace.begin(stage: "createMeeting")
      let record = try store.createMeeting(
        title: title,
        language: language,
        providers: providers
      )
      logStartupStage("createMeeting")
      currentRecord = record
      currentMeetingID = record.metadata.id
      currentMeetingDirectory = record.paths.directory
      currentTitle = record.metadata.title
      currentLanguage = record.metadata.language
      startedAt = record.metadata.startedAt

      trace.begin(stage: "transcriber")
      await startTranscription(
        language: language,
        providers: providers,
        record: record
      )
      logStartupStage("transcriber")
      canSwitchLanguageLive = transcriberEngine is any LiveLanguageSwitching

      let activeTranscriber = transcriberEngine
      let delivery = RecordingTranscriptionDelivery()
      transcriptionDelivery = delivery
      let baseMicrophoneHandler = Self.makeTranscriptionHandler(
        slot: liveEngineSlot,
        source: .me,
        logger: logger,
        delivery: delivery
      )
      let stage: LiveEchoCancellationStage?
      if configuration.liveEchoCancellationEnabled, activeTranscriber?.usesCaptureTime == true,
        let baseMicrophoneHandler
      {
        stage = LiveEchoCancellationStage(
          output: baseMicrophoneHandler, makeCanceller: configuration.makeEchoCanceller)
      } else {
        stage = nil
      }
      liveEchoCancellationStage = stage
      let baseSystemHandler = Self.makeTranscriptionHandler(
        slot: liveEngineSlot, source: .others, logger: logger, delivery: delivery)
      let systemAudioHandler: AudioPCMBufferHandler?
      if let baseSystemHandler {
        let speakers = activeTranscriber?.usesCaptureTime == true
          ? speakerPlan.map {
            SpeakerDiarizationStage(
              plan: $0, paths: record.paths, meetingID: record.metadata.id, ledger: diagnosticLedger,
              meetingHash: MeetingDiagnosticsPackageExporter.meetingHash(for: record.metadata.id))
          } : nil
        let slot = speakers.map { SpeakerStageSlot($0) }
        speakerSlot = slot
        if let speakers { installSpeakerStage(speakers) }
        systemAudioHandler = { buffer, captureTime in
          stage?.pushReference(buffer, at: captureTime)
          delivery.admit(buffer, source: .others)
          baseSystemHandler(buffer, captureTime)
          slot?.current?.push(buffer, at: captureTime)
        }
      } else {
        systemAudioHandler = nil
      }
      // 按 App 录制才需要 tap 峰值（零声提示）；全局录制不加这层计算。
      // 包在完整的系统声回调外面，参考信号、送入计数与引擎喂入都保持不变。
      let wantsScope =
        sourceApp != nil && systemAudioFamily != nil && (systemAudioProcessIDs ?? []).isEmpty
      let systemHandler: AudioPCMBufferHandler? =
        wantsScope
        ? { @Sendable [probe = tapPeakProbe] buffer, captureTime in
          probe.record(rms: Self.bufferRMS(buffer))
          systemAudioHandler?(buffer, captureTime)
        } : systemAudioHandler
      let silenceWatchdog = SilenceWatchdogBox(
        thresholdSeconds: healthPolicy.microphoneSilentSeconds)
      self.silenceWatchdog = silenceWatchdog
      let levelThrottle = LevelPublishThrottleBox()
      let microphoneHandler: AudioPCMBufferHandler? = {
        [weak self, weak microphoneCapture] buffer, captureTime in
        if let baseMicrophoneHandler {
          delivery.admit(buffer, source: .me)
          if let stage {
            // Published by the capture attempt before any confirmed frame. This
            // also handles VPIO fallback and first frames before start/rebuild returns.
            if let route = microphoneCapture?.activeCaptureRouteDescription {
              stage.setBypassed(route == MicrophoneCaptureRoutePlanner.Route.vpio.rawValue)
            }
            // Teardown publishes nil before old accepted callbacks finish. Keep
            // their confirmed route; nil does not mean AVCaptureSession fallback.
            stage.pushMicrophone(buffer, at: captureTime)
          } else {
            baseMicrophoneHandler(buffer, captureTime)
          }
        }
        let seconds = Double(buffer.frameLength) / max(1, buffer.format.sampleRate)
        let rms = Self.bufferRMS(buffer)
        if levelThrottle.shouldPublish() {
          let level = Self.normalizedLevel(rms: rms)
          Task { @MainActor [weak self] in
            // 启动期首批 buffer 也要发布;停止后拦截,防陈旧任务复活电平。
            guard
              let self,
              self.phase == .recording || self.phase == .starting,
              !self.isMicrophonePaused,
              // 关门前收下的 buffer 晚到时不把暂停中的电平条重新点亮。
              self.sleepPause == nil
            else {
              return
            }
            self.microphoneLevel = level
          }
        }
        // 只在跨过静音阈值和恢复的第一块派发，不依赖 10 Hz 电平抽样。
        if let event = silenceWatchdog.observe(rms: rms, seconds: seconds, at: captureTime) {
          Task { @MainActor [weak self] in
            guard let self, self.phase == .recording, self.sleepPause == nil,
              !self.isMicrophonePaused, self.silenceWatchdog === silenceWatchdog,
              self.microphoneOperation == nil, silenceWatchdog.isCurrent(event)
            else { return }
            if event.silent {
              await self.recoverSilentMicrophone(triggeredAt: event.uptime)
            } else if let id = self.silentMicrophoneIssueID,
              case .active = self.microphoneInputStatus
            {
              self.silentMicrophoneIssueID = nil
              if self.issue?.id == id { self.issue = nil }
            }
          }
        }
      }

      let sessionEpochHostTime = hostClock()
      self.sessionEpochHostTime = sessionEpochHostTime
      captureLeadSeconds = meetingElapsed(at: Date())
      // mic 子阶段并入同一条轨迹;回调在 captureQueue 上同步触发,
      // 失败 flush 之后的同世代迟到上报由 trace 记为 late 行。
      let microphoneStageObserver: MicrophoneStartStageObserver = {
        [trace] stage, detail in
        trace.complete(stage: stage.rawValue, detail: detail)
      }
      do {
        // 顺序承重:麦克风必须先于系统声 tap 启动。tap 在跑时,AVCaptureSession
        // 的 CMIOGraph 启动会被 tap 占住的 Core Audio 资源堵死(2026-08-22 实证:
        // Starting CMIOGraph 后 21.4s 无动静,超时清理停掉 tap 后 150ms 内
        // setPlayState Started 立刻放行;六次失败全部同签名,与超时取值无关)。
        // 两路时间戳都对 sessionEpochHostTime 对齐,对调不影响时间轴。
        trace.begin(stage: "micStart")
        try await startMicrophoneWithTimeout(
          outputURL: record.paths.microphoneAudio,
          sessionEpochHostTime: sessionEpochHostTime,
          bufferHandler: microphoneHandler,
          onStartStage: microphoneStageObserver
        )
        logStartupStage("micStart")
        trace.begin(stage: "systemStart")
        let startSystem: ([pid_t]?) async throws -> Void = { [systemAudioCapture] pids in
          try await systemAudioCapture.start(
            outputURL: record.paths.systemAudio,
            sessionEpochHostTime: sessionEpochHostTime,
            processIDs: pids,
            bufferHandler: systemHandler
          )
        }
        if wantsScope, let sourceApp, let systemAudioFamily {
          var scope = SystemScopeState(
            record: SystemAudioScopeRecord(
              mode: .perApp, appName: sourceApp.app.displayName, bundleID: sourceApp.app.bundleID),
            appKey: sourceApp.app.key, source: systemAudioFamily, planner: nil)
          // 枚举进程是同步 Core Audio 调用，与范围采样一样挪出主线程。
          let appKey = sourceApp.app.key
          let family = await Task.detached { systemAudioFamily.familyProcesses(appKey: appKey) }
            .value
          scope.observeOutput(family)
          let pids = Set(family.map(\.pid)).sorted()
          var fallback: SystemAudioScopeFallbackReason?
          if pids.isEmpty {
            fallback = .noProcesses
          } else {
            do {
              try await startSystem(pids)
              scope.planner = SystemAudioScopePlanner(
                appliedPIDs: Set(pids), zeroOfferSeconds: healthPolicy.scopeSilentTapSeconds)
            } catch {
              // 第一原则是不丢对方的声音：按进程建 tap 失败就改录全部系统声音，不让整场开录失败。
              logger.error(
                "按 App 录制系统声失败，改为全局：\(error.localizedDescription, privacy: .public)")
              fallback = .tapFailed
            }
          }
          if let fallback {
            try await startSystem(nil)
            scope.record.mode = .global
            scope.record.fallbackReason = fallback.rawValue
            systemAudioScopeNotice = .fellBackToGlobal
          }
          systemScope = scope
        } else {
          try await startSystem(systemAudioProcessIDs)
          systemScope = SystemScopeState(
            record: SystemAudioScopeRecord(
              mode: (systemAudioProcessIDs ?? []).isEmpty ? .global : .perApp))
        }
        logStartupStage("systemStart")
      } catch {
        // 落盘顺序是承重的(design §1.1):进 catch 第一件事就是这次同步写盘,
        // 后面的 cleanUpCaptures / stopTranscription 全是 await——若根因是
        // HAL 楔住,它们可能自己挂住,诊断不能死在它要诊断的故障上。
        // 设备信息用开工时采好的快照,这里不再查 HAL。
        let flushDescription: String
        if error is MicrophoneStartTimedOut {
          flushDescription =
            "麦克风采集启动超时(\(healthPolicy.microphoneStartTimeout)s 未开始收音)"
        } else {
          flushDescription = error.localizedDescription
        }
        trace.flushFailure(errorDescription: flushDescription)

        let surfacedError: Error
        if error is MicrophoneStartTimedOut {
          // 旧世代已同步失效;排空已接纳的本地处理,不等待可能仍卡在
          // startRunning 的 HAL/captureQueue。之后 stage 才能安全 flush。
          await microphoneCapture.drainCancelledStartAudio()
          await cleanUpCaptures(waitForMicrophone: false)
          // 2026-08-20 用户实测改判:这条文案原先**无条件**归因到蓝牙,并建议改用内置麦克风。
          // 两处都错:
          // ① 归因错——超时路径拿不到任何证据说明是蓝牙。用户设备是 DJI 无线麦的 **USB**
          //    接收器(Transport: USB),被这句话指去排查一个根本不存在的蓝牙故障。
          //    代码里虽有 `isDefaultInputBluetoothHFP()`,但它查的是真实硬件,写进错误构造
          //    会让文案随机器而变、验证也钉不住,所以这里改成**不猜原因**。
          // ② 处置错——"换成内置麦克风"是在说用户的设备不该用。同一支麦在其他会议软件里
          //    工作正常,让用户换设备既解决不了问题,也把缺陷说成了用法问题。
          // 现在只说**事实**(哪支麦、多久没出声),再给两条不预设设备类别的自查方向。
          let deviceLabel = inputDeviceLabelAtStart.map { "「\($0)」" } ?? ""
          surfacedError = AudioCaptureError.microphoneUnavailable(
            "麦克风\(deviceLabel)在 \(Int(healthPolicy.microphoneStartTimeout)) 秒内没有开始收音。"
              + "若用的是无线麦(接收器 + 独立发射器),请确认发射器已开机、已配对且在接收范围内;"
              + "也可能是其他 App 正占用这支麦克风。"
          )
        } else {
          await cleanUpCaptures()
          surfacedError = error
        }
        speakerProgressTask?.cancel()
        speakerProgressTask = nil
        speakerStage?.cancel()
        speakerStage = nil
        speakerSlot?.current = nil
        speakerSlot = nil
        speakerTimeline = nil
        _ = await stopTranscription()
        self.sessionEpochHostTime = nil
        markFailed(record: record)
        throw surfacedError
      }

      transition(to: .recording, reason: .startSucceeded)
      persistSystemAudioScope()
      startHealthMonitoring()
      startScopeMonitoring()
      logStartupStage("total")
      // 快成功不落盘;看门狗已 flush 过(慢成功)则追加终态行留下对照样本。
      startupWatchdog.cancel()
      trace.markSuccess()
      diagnosticLedger.append(
        event: "recording.finish",
        source: "RecordingSession",
        fields: DiagnosticEventFields(
          family: "audio",
          operation: "recordingStart",
          purpose: "recording",
          origin: "app",
          meetingHash: MeetingDiagnosticsPackageExporter.meetingHash(for: record.metadata.id),
          stage: "total",
          outcome: "success",
          category: "success",
          latencyMs: Int(Date().timeIntervalSince(startupStartedAt) * 1_000)
        )
      )
      logger.info(
        "双路录音开始：\(record.paths.directory.path, privacy: .public)"
      )
    } catch {
      // 内层 catch 已 flush 过则无操作;permission/createMeeting 这类只经外层的
      // 失败在此落盘——同样先写盘再做其余收尾。
      trace.flushFailure(errorDescription: error.localizedDescription)
      diagnosticLedger.append(
        event: "recording.finish",
        severity: .error,
        source: "RecordingSession",
        fields: DiagnosticEventFields(
          family: "audio",
          operation: "recordingStart",
          purpose: "recording",
          origin: "app",
          meetingHash: currentRecord.map {
            MeetingDiagnosticsPackageExporter.meetingHash(for: $0.metadata.id)
          },
          stage: "startup",
          outcome: "failure",
          category: DiagnosticSanitizer.category(for: error),
          errorSummary: DiagnosticSanitizer.summary(error.localizedDescription)
        )
      )
      startupWatchdog.cancel()
      sessionEpochHostTime = nil
      // 开会失败:这一场的身份复位(目录保留给失败诊断,补充记录按相位为空)。
      currentMeetingID = nil
      transition(to: .failed, reason: .startFailed)
      let issue = Self.makeIssue(error, action: "开始录音")
      self.issue = issue
      logger.error("开始录音失败：\(issue.message, privacy: .public)")
    }
  }

  /// 收敛在飞的完备度落盘:cancel 是让路信号,await value 才是保证——取消不中断
  /// 已在跑的任务体,等它自然结束。spec「完备度落盘收敛契约」:任何删除会议目录的
  /// 路径,删除前必须先经这里;正常 stop 路径不调用,落盘异步性保留。
  public func settlePendingCompletenessScan() async {
    if let pending = pendingCompletenessScan {
      pendingCompletenessScan = nil
      pending.cancel()
      await pending.value
    }
  }

  /// 废弃当前会议(拍板 T15):停采集 → 删掉本场目录 → 回到空闲态。
  ///
  /// **不可逆**,录音、速记、笔记一并消失,所以只允许由界面上带确认的动作触发。
  /// 先走完整的 `stop()` 再删,是为了让两路 writer 正常收尾——直接删目录会留下
  /// 还持着文件句柄的 writer。会后云端管线不由这里触发(调用方先让总结引擎放弃本场),
  /// 因此废弃路径上不产生任何一次云端计费调用。
  /// 只允许在 `.recording` 下废弃:`stop()` 自身也只处理 `.recording`,
  /// 若放宽到 `.starting`/`.stopping`,`stop()` 会直接空转返回,接着就在
  /// 两路 writer 还活着的时候删目录——正是上面那句注释要避免的事。
  @discardableResult
  public func discardCurrentMeeting() async -> Bool {
    guard phase == .recording else {
      return false
    }
    let directory = currentRecord?.paths.directory ?? currentMeetingDirectory
    let meetingID = currentMeetingID
    await stop()
    // 文件夹已是另一场，删不了：停在失败态说明没有废弃，不回空闲。终态照常等原来那场放回后补写。
    if phase == .failed, let directory, let meetingID,
      MeetingIdentity.isReplaced(directory: directory, expected: meetingID)
    {
      issue = RecordingSaveFailure.notDiscardedIssue(missing: !isInLibrary(meetingID))
      logger.error("没有废弃：会议目录已是另一场")
      return false
    }
    if let meetingID { pendingEndingSaves.removeValue(forKey: meetingID)?.task.cancel() }
    // 票 25:会话状态必须在 stop() 返回后、下一个 await 之前清完。stop() 在终态转移之后
    // 没有挂起点,所以从 completed/failed 到 idle 在同一段同步代码里完成,`start()` 插不进来。
    // 下面等落盘期间相位已经是 idle,用户可以开新的一场;等完以后这里只删本场捕获的
    // `directory`,不再碰任何会话状态——那时的状态可能已经属于新的一场。
    currentRecord = nil
    currentMeetingID = nil
    currentMeetingDirectory = nil
    currentTitle = nil
    currentLanguage = nil
    canSwitchLanguageLive = false
    startedAt = nil
    liveSegments = []
    speakerTimeline = nil
    speakerLabeler = LiveSpeakerLabeler()
    liveSpeakerLabels = [:]
    issue = nil
    saveFailure = nil
    transition(to: .idle, reason: .discarded)
    // 竞态收敛(08-20 高负载实证「废弃动作返回失败」,da39ab6 引入):stop 尾部
    // 派发的完备度落盘必须彻底退出,删目录才不会与它的 atomic 写互撞。
    // 句柄在这次调用开始时(同步)就取走了,新的一场后来 stop() 派发的落盘不会被这里等到。
    await settlePendingCompletenessScan()
    guard let directory, let meetingID else { return false }
    do {
      try store.deleteMeeting(at: MeetingPaths(directory: directory), expectedID: meetingID)
      logger.info("已废弃并删除会议：\(directory.path, privacy: .public)")
      return true
    } catch {
      logger.error(
        "废弃会议时删除目录失败：\(error.localizedDescription, privacy: .public)"
      )
      return false
    }
  }

  /// 结束录音的判定矩阵(08-05 事故:system 路旧错把整场标 failed,mic 完好 17 分钟
  /// 却不跑会后流水线):
  /// - 两路都好 -> completed(现状不变);
  /// - 单路失败 -> 整场仍 completed + `captureLegFailures` 写盘 + 非模态横幅,不弹对话框,
  ///   会后流水线(只认 phase == .completed)天然放行;
  /// - 两路全失败 / 元数据写入失败 -> failed + 模态对话框(现状不变)。
  public func stop(sleepEndOrigin: SleepPauseEndOrigin = .endChoice) async {
    guard phase == .recording, let record = currentRecord else {
      return
    }
    // 暂停中结束:会议结束在暂停那一刻,暂停后没有任何新内容;只收尾 writer。
    let endingSleepPause = sleepPause
    let idleSystemTail = legWatchStates[.systemAudio]?.sourceIdleSince
    let confirmedIdleTail = endingSleepPause != nil || currentSourceOutput(at: Date()) == .idle
    if systemScope?.reportedIdle == true {
      appendScopeDiagnostic("sourceIdleEnded", category: "stop", sourceOutput: currentSourceOutput(at: Date()))
    }

    // 进入 stopping 就会清空声纹会话。开关取本场已接入的旁路，引擎报告则等排空后取。
    let diarizationEnabled = speakerSlot != nil
    let voiceprintEnabled = voiceprintSession != nil
    transition(to: .stopping, reason: .stopRequested)
    let stopRequestedAt = Date()
    microphoneLevel = 0
    issue = nil
    partialCaptureNotice = nil
    liveEngineNotice = nil

    diagnosticLedger.append(
      event: "recording.stopRequested",
      source: "RecordingSession",
      fields: DiagnosticEventFields(
        family: "audio", operation: "recordingStop", purpose: "recording", origin: "app",
        meetingHash: MeetingDiagnosticsPackageExporter.meetingHash(for: record.metadata.id),
        outcome: "started"
      )
    )
    // Stop scheduling first, then let each leg drain only its own physical work.
    // A held mic rebuild must not prevent an otherwise safe system stop from starting.
    await stopHealthMonitoring()
    // 暂停中结束:睡前没做完的收源由 `stopCaptureLeg` 按路等(每路只等本路),再收尾 writer。
    systemAudioScopeNotice = nil
    async let microphoneStop = stopCaptureLeg(.microphone)
    async let systemAudioStop = stopCaptureLeg(.systemAudio)
    let (microphoneError, systemAudioError) = await (microphoneStop, systemAudioStop)
    let captureStoppedAt = Date()
    updateSaveFailure(
      stopErrors: [.microphone: microphoneError, .systemAudio: systemAudioError],
      stoppedAt: endingSleepPause?.sleptAt ?? stopRequestedAt)
    if confirmedIdleTail, systemAudioError == nil, var scope = systemScope,
      scope.record.mode == .perApp
    {
      if !scope.hadPossibleOutput, capturedFrames(for: .systemAudio) == 0 {
        scope.record.idleTailStartedAt = 0
      } else if let idleSystemTail {
        scope.record.idleTailStartedAt = meetingElapsed(at: idleSystemTail)
      }
      if scope.record.idleTailStartedAt != nil {
        systemScope = scope
        persistSystemAudioScope()
      }
    }

    // 两路采集已经排空。先封口让分离任务独立冲刷，速记不用等它。
    // 暂停中结束复用已排空的结果。若正在收尾，不能和暂停争同一份最后标注。
    speakerStage?.cancelPendingLoadAtStop()
    await speakerReloadTask?.value
    _ = await speakerReleaseTask?.value
    speakerReloadTask = nil
    speakerReleaseTask = nil
    let speakers = speakerStage
    async let speakerResult = speakers?.drain()
    let transcriptionError = await stopTranscription()
    sessionEpochHostTime = nil
    if let transcriptionError {
      logger.error(
        "本地速记收尾失败：\(transcriptionError.localizedDescription, privacy: .public)"
      )
    }

    let endedAt = endingSleepPause?.sleptAt ?? Date()
    let memoryContext = MeetingMemoryContext(
      durationSeconds: Int(meetingElapsed(at: endingSleepPause?.sleptAt ?? stopRequestedAt)),
      transcriber: finalLiveTranscriberRecord,
      proTookOver: finalLiveEngineReport?.proReadyAfterSeconds != nil,
      diarizationEnabled: diarizationEnabled, voiceprintEnabled: voiceprintEnabled)
    let finalTimeline = await speakerResult
    await speakerProgressTask?.value
    speakerProgressTask = nil
    // 主线程此时已经拿到最后的定稿句和全部区间。最终编号在这里交还旁路，再写会议终态。
    // 重载失败仍返回前段时间线供写盘，不能拿它恢复已经撤下的暂定编号。
    if speakerTimeline != nil {
      speakerTimeline = finalTimeline
      refreshSpeakerLabels()
    }
    let speakerSummary = await speakers?.close(
      numbers: speakerLabeler.numbering.table, finalLabels: speakerLabeler.finalLabels)
    speakerSlot?.current = nil
    speakerSlot = nil
    speakerStage = nil
    let bothLegsFailed = microphoneError != nil && systemAudioError != nil
    let legFailures =
      bothLegsFailed
      ? []
      : makeLegFailures(
        microphoneError: microphoneError,
        systemAudioError: systemAudioError
      )
    var fatalError: Error? = bothLegsFailed ? (microphoneError ?? systemAudioError) : nil
    let finalStatus: MeetingStatus = bothLegsFailed ? .failed : .completed

    let saveEnding = {
      [
        store, captureLossStats, finalLiveEchoCancellationStatistics, captureInterruptions,
        finalLiveTranscriberRecord
      ] in
      try store.writeIfSameMeeting(record.metadata.id, at: record.paths) {
        try store.updateStatus(
          finalStatus,
          endedAt: endedAt,
          captureLossStats: captureLossStats,
          liveEchoCancellation: finalLiveEchoCancellationStatistics,
          captureLegFailures: legFailures.isEmpty ? nil : legFailures,
          captureInterruptions: captureInterruptions.isEmpty ? nil : captureInterruptions,
          liveTranscriber: finalLiveTranscriberRecord,
          speakerDiarization: speakerSummary,
          keepingOriginalTask: true,
          for: record
        )
      }
    }
    do {
      currentRecord = try saveEnding()
    } catch {
      fatalError = fatalError ?? error
      saveEndingWhenPossible(saveEnding, of: record)
    }
    if let endingSleepPause {
      sleepPause = nil
      sleepSuspendTask = nil
      sleepLegSuspendTasks = [:]
      let operation = endingSleepPause.cause == .manual ? "manualPauseEnd" : "sleepEnd"
      diagnosticLedger.append(
        event: "recording.\(operation)",
        source: "RecordingSession",
        fields: DiagnosticEventFields(
          family: "audio", operation: operation, purpose: "recording",
          origin: sleepEndOrigin.rawValue,
          meetingHash: MeetingDiagnosticsPackageExporter.meetingHash(for: record.metadata.id),
          outcome: fatalError == nil ? "ended" : "failure"
        )
      )
      logger.notice(
        "整场暂停中结束会议：结束时间取暂停那一刻，原因=\(endingSleepPause.cause.rawValue, privacy: .public)，会议进行到 \(endingSleepPause.meetingTime, privacy: .public) 秒，origin=\(sleepEndOrigin.rawValue, privacy: .public)"
      )
    }
    recordLiveEngineLedger(
      meetingID: record.metadata.id,
      stopRequestedAt: stopRequestedAt,
      captureStoppedAt: captureStoppedAt,
      persistedAt: fatalError == nil ? Date() : nil
    )

    if let fatalError {
      transition(to: .failed, reason: .stopFailed)
      let missing =
        MeetingIdentity.isReplaced(directory: record.paths.directory, expected: record.metadata.id)
        && !isInLibrary(record.metadata.id)
      let issue =
        if !bothLegsFailed {
          RecordingSaveFailure.endingNotSavedIssue(missing: missing)
        } else {
          saveFailure?.endedIssue(missing: missing) ?? Self.makeIssue(fatalError, action: "结束录音")
        }
      self.issue = issue
      logger.error("结束录音失败：\(fatalError.localizedDescription, privacy: .public)")
    } else {
      transition(to: .completed, reason: .stopCompleted)
      // 黄条与会议库标记取同一份口径 `CaptureGapSummary`(2026-12-07):只写单路缺失和
      // 停止前没恢复的中断;只有已恢复中断时不出黄条。有过中断(哪怕已恢复)就不说另一路「完整」。
      let gaps = CaptureGapSummary(
        captureLegFailures: legFailures,
        captureInterruptions: captureInterruptions,
        meetingDurationSeconds: nil
      )
      // 句子见 `CaptureGapSummary.bannerText`(capture-source-exit 已批 B1–B3)。
      if let notice = gaps.bannerText(otherLegComplete: captureInterruptions.isEmpty) {
        partialCaptureNotice = notice
        if captureInterruptions.isEmpty {
          logger.error(
            "单路采集失败，整场降级为部分完成：\(notice, privacy: .public)"
          )
        } else {
          logger.error(
            "采集曾中断，整场按可用内容完成：\(notice, privacy: .public)"
          )
        }
      }
      if let transcriptionError {
        inMeetingFailures.note(.liveTranscriber)
        issue = RecordingSessionIssue(
          title: "速记保存失败",
          message: "\(transcriptionError.localizedDescription)\n\n双路录音已经保存。",
          settingsDestination: nil
        )
      }
      // 留痕不挡结束流程。
      _ = try? store.writeIfSameMeeting(record.metadata.id, at: record.paths) {
        try store.recordInMeetingFailures(inMeetingFailures.records, at: record.paths)
      }
      inMeetingFailures.reset()
      logger.info(
        "双路录音完成：\(record.paths.directory.path, privacy: .public)"
      )
    }
    let scannedPaths = record.paths
    let scannedID = record.metadata.id
    let scan = completenessScan
    // 句柄留给废弃路径收敛;stop 自身不等它(异步性保留,落盘时机语义不变)。
    // 下一场 stop 覆盖旧句柄是安全的:被覆盖的旧任务只写上一场的目录,与后续
    // 废弃的删除目标无交集(路径复用仅在旧目录先被库列表删除时可能,那要求
    // utility 任务横跨整段用户操作仍未调度,远超本单毫秒级竞态窗口,不设防)。
    pendingCompletenessScan = Task.detached(priority: .utility) {
      guard (try? MeetingIdentity.verify(directory: scannedPaths.directory, expected: scannedID)) != nil
      else { return }
      scan(scannedPaths)
    }
    onMeetingEnded?(record.metadata.id, memoryContext)
  }

  /// 按编号找，改了名也算在。只在目录已是另一场时才问，要读整个会议库。
  private func isInLibrary(_ id: UUID) -> Bool {
    store.meetingListing().records.contains { $0.metadata.id == id }
  }

  /// 终态没写进 meeting.json(盘不在、盘满或只读)时再试,直到写成:先隔 1 秒,每次加倍,最多隔 30 秒。
  /// 不补写的话会议库一直当这场还在录,盘接回后也不能转写,要等下次启动的中断修复。
  /// 目录换成了另一场时也写不进,原来那场放回原处后补上。
  private func saveEndingWhenPossible(
    _ save: @escaping () throws -> MeetingRecord, of record: MeetingRecord
  ) {
    let id = record.metadata.id
    let task = Task { [weak self, logger] in
      var delay = 1
      while (try? await Task.sleep(for: .seconds(delay))) != nil {
        guard (try? save()) != nil else {
          delay = min(delay * 2, 30)
          logger.notice("会议终态还写不进去，\(delay, privacy: .public) 秒后再试：\(record.paths.directory.path, privacy: .public)")
          continue
        }
        logger.notice("会议终态已补写")
        self?.pendingEndingSaves[id] = nil
        self?.endingSaved.send(record.paths.directory)
        return
      }
    }
    pendingEndingSaves[id] = (record.paths.directory, task)
  }

  /// 诊断账本每场一行(引擎、Pro 接手与改用、三个完成点),落在 `diagnosticsRoot`。留痕不挡散会。
  private func recordLiveEngineLedger(
    meetingID: UUID,
    stopRequestedAt: Date,
    captureStoppedAt: Date,
    persistedAt: Date?
  ) {
    guard let record = finalLiveTranscriberRecord else { return }
    func seconds(_ date: Date?) -> Double? {
      date.map { $0.timeIntervalSince(stopRequestedAt) }
    }
    let entry = LiveASREngineLedgerEntry(
      recordedAt: Date(),
      meetingHash: MeetingDiagnosticsPackageExporter.meetingHash(for: meetingID),
      record: record,
      proPlan: liveProPlan,
      report: finalLiveEngineReport,
      captureStoppedAfterSeconds: seconds(captureStoppedAt),
      asrDrainedAfterSeconds: seconds(liveEngineDrainedAt),
      persistedAfterSeconds: seconds(persistedAt)
    )
    do {
      try LiveASREngineLedger(diagnosticsRoot: diagnosticsRoot).append(entry)
    } catch {
      logger.error("会中速记账本写入失败：\(error.localizedDescription, privacy: .public)")
    }
  }

  /// 收起系统框，不清 `issue`：红条还要说明录音存到哪里。
  public func dismissIssue() {
    isIssueAcknowledged = true
  }

  public func closeIssue() {
    isIssueClosed = true
  }

  /// 只暂停麦克风内容。采集路继续推进并写等长静音，系统声完全不受影响。
  /// 返回 false 表示当前不在录制，或已经处于暂停态。
  @discardableResult
  public func pauseMicrophone() -> Bool {
    guard
      phase == .recording,
      sleepPause == nil,
      !isMicrophonePaused,
      let captureTime = currentCaptureTime()
    else {
      return false
    }

    microphonePauseIntervals.append(
      MicrophonePauseInterval(start: captureTime)
    )
    // 隐私动作先于诊断落盘生效；即使 meeting.json 暂时写失败，也不继续收音。
    microphoneCapture.setPaused(true, at: captureTime)
    isMicrophonePaused = true
    microphoneLevel = 0
    persistMicrophonePauseIntervals()
    appendMicrophonePauseDiagnostic(paused: true)
    logger.notice(
      "麦克风已暂停：会议第 \(captureTime, privacy: .public) 秒起写等长静音，系统声继续"
    )
    return true
  }

  /// 恢复麦克风采集与实时 ASR。返回 false 表示当前不在录制，或并未暂停。
  @discardableResult
  public func resumeMicrophone() -> Bool {
    guard
      phase == .recording,
      sleepPause == nil,
      isMicrophonePaused,
      let captureTime = currentCaptureTime()
    else {
      return false
    }

    closeActiveMicrophonePause(at: captureTime)
    // 开门前作废暂停中未被认领的静音触发。已送入速记的旧块可能稍后才到看门狗，
    // 只按采集时间隔离它们，不影响已接收音频的写入和转写。
    silenceWatchdog?.beginInput(
      waitingForSignal: silentMicrophoneIssueID != nil || silenceEpisode != nil,
      resumedAt: captureTime)
    microphoneCapture.setPaused(false, at: captureTime)
    isMicrophonePaused = false
    persistMicrophonePauseIntervals()
    appendMicrophonePauseDiagnostic(paused: false)
    logger.notice(
      "麦克风已恢复：会议第 \(captureTime, privacy: .public) 秒起恢复母带与实时转写"
    )
    return true
  }

  /// 暂停麦克风、恢复记账本(capture-source-exit 票 02)。只在调用生效时记;不带内容。
  private func appendMicrophonePauseDiagnostic(paused: Bool) {
    let operation = paused ? "microphonePause" : "microphoneResume"
    diagnosticLedger.append(
      event: "recording.\(operation)",
      source: "RecordingSession",
      fields: DiagnosticEventFields(
        family: "audio", operation: operation, purpose: "recording",
        meetingHash: currentRecord.map {
          MeetingDiagnosticsPackageExporter.meetingHash(for: $0.metadata.id)
        },
        outcome: paused ? "paused" : "resumed"
      )
    )
  }

  /// 录制中改名也只提交 `meeting.json`:不停止采集、不重建 writer、不移动会议目录。
  /// 返回 `false` 时保留原名称并发布可呈现的错误,当前录音状态不受影响。
  @discardableResult
  public func renameCurrentMeeting(to title: String) -> Bool {
    guard let record = currentRecord else {
      return false
    }

    do {
      let metadata = try store.writeIfSameMeeting(record.metadata.id, at: record.paths) {
        try store.renameMeeting(to: title, at: record.paths)
      }
      currentRecord = MeetingRecord(paths: record.paths, metadata: metadata)
      currentTitle = metadata.title
      return true
    } catch {
      issue = RecordingSessionIssue(
        title: "会议改名失败",
        message: error.localizedDescription,
        settingsDestination: nil,
        cause: .session
      )
      return false
    }
  }

  /// 此刻在会议时间轴(= 母带)上的秒数。睡眠暂停中停在暂停那一刻。
  private func currentCaptureTime() -> TimeInterval? {
    guard let sessionEpochHostTime else { return nil }
    if let sleepPause { return sleepPause.meetingTime }
    let captureTime = AudioCaptureClock.secondsSinceEpoch(
      hostTime: hostClock(),
      epochHostTime: sessionEpochHostTime &+ excisedHostTicks
    )
    guard captureTime.isFinite else { return nil }
    return max(0, captureTime)
  }

  private func closeActiveMicrophonePause(at captureTime: TimeInterval) {
    guard
      let index = microphonePauseIntervals.lastIndex(where: { $0.end == nil })
    else {
      return
    }
    microphonePauseIntervals[index].end = max(
      microphonePauseIntervals[index].start,
      captureTime
    )
  }

  /// 会中切换识别语种(owner 2026-10-16 定)。只换速记引擎下一段解码的语种,
  /// 音频链路和已出的片段都不动。返回 false 表示不在录制、语种没变或引擎不支持。
  /// meeting.json 的 language 跟着改成本场最后用的语种;会后精转语种仍按速记文本检测。
  @discardableResult
  public func switchLanguage(to language: MeetingLanguage) -> Bool {
    guard
      phase == .recording,
      let previous = currentLanguage,
      previous != language,
      canSwitchLanguageLive
    else {
      return false
    }
    // 暂停中引擎已释放时只记下语种:继续时按本场当前语种重新建引擎。
    (transcriberEngine as? any LiveLanguageSwitching)?.switchLanguage(to: language)
    currentLanguage = language
    let captureTime = currentCaptureTime() ?? 0
    logger.notice(
      "会中切换识别语种：\(previous.rawValue, privacy: .public) → \(language.rawValue, privacy: .public)，会议第 \(captureTime, privacy: .public) 秒起的新片段生效"
    )
    diagnosticLedger.append(
      event: "recording.languageSwitch",
      source: "RecordingSession",
      fields: DiagnosticEventFields(
        family: "transcription",
        operation: "languageSwitch",
        purpose: "recording",
        origin: "user",
        stage: "\(previous.rawValue)->\(language.rawValue)",
        outcome: "switched"
      )
    )
    if let record = currentRecord {
      do {
        let metadata = try store.writeIfSameMeeting(record.metadata.id, at: record.paths) {
          try store.mutateMetadata(at: record.paths) { $0.language = language }
        }
        currentRecord = MeetingRecord(paths: record.paths, metadata: metadata)
      } catch {
        // 引擎已经切换;只是 meeting.json 留着开录语种,不影响本场识别。
        logger.error(
          "会中切换语种写入 meeting.json 失败：\(error.localizedDescription, privacy: .public)"
        )
      }
    }
    return true
  }

  private func persistMicrophonePauseIntervals() {
    guard let record = currentRecord else { return }
    do {
      let metadata = try store.writeIfSameMeeting(record.metadata.id, at: record.paths) {
        try store.recordMicrophonePauseIntervals(microphonePauseIntervals, at: record.paths)
      }
      currentRecord = MeetingRecord(paths: record.paths, metadata: metadata)
    } catch {
      issue = RecordingSessionIssue(
        // 会中细带只读 title 和 message 第一段(ui-polish T1):不把文件名写给用户。
        title: "麦克风暂停记录没存上",
        message: "暂停已生效，但这段时间点没存下来。\n\n"
          + error.localizedDescription,
        settingsDestination: nil,
        cause: .session
      )
      logger.error(
        "麦克风暂停区间写入 meeting.json 失败：\(error.localizedDescription, privacy: .public)"
      )
    }
  }

  // MARK: - 系统睡眠与唤醒(2026-12-07「麦克风断了 17 分钟才发现」)

  /// 录音期间的系统睡眠/唤醒写进诊断账本,不改任何用户可见行为。
  ///
  /// 看门狗靠 `Task.sleep` 计时,电脑睡眠时它不走、`Date()` 照走:醒来后的第一次采样
  /// 一次性看到十几分钟没推进,账本上就是「停摆晚报了 17 分钟」。没有这两条事件,
  /// 诊断包分不清是电脑睡了还是检测慢了。事件带 `meetingHash`,随本场诊断包导出。
  /// 由 App 层把 IOKit 的即将睡眠与 `NSWorkspace` 的唤醒转进来(Core 不依赖 AppKit)。
  public func noteSystemPowerTransition(_ transition: SystemPowerTransition, at now: Date = Date()) {
    guard phase.isBusy, let record = currentRecord else {
      systemSleepStartedAt = nil
      return
    }
    let meetingHash = MeetingDiagnosticsPackageExporter.meetingHash(for: record.metadata.id)
    let event: String
    var sleptMs: Int?
    switch transition {
    case .willSleep:
      event = "system.sleep"
      systemSleepStartedAt = now
    case .didWake:
      event = "system.wake"
      sleptMs = systemSleepStartedAt.map { Int(max(0, now.timeIntervalSince($0)) * 1_000) }
      systemSleepStartedAt = nil
    }
    diagnosticLedger.append(
      event: event,
      source: "RecordingSession",
      ts: now,
      fields: DiagnosticEventFields(
        family: "system",
        operation: "power",
        purpose: "recording",
        origin: "systemPower",
        meetingHash: meetingHash,
        stage: phase.rawValue,
        outcome: transition.rawValue,
        latencyMs: sleptMs
      )
    )
    let seconds = startedAt.map { _ in Int(meetingElapsed(at: now)) } ?? -1
    logger.notice(
      "\(event, privacy: .public) phase=\(self.phase.rawValue, privacy: .public) secondsIntoMeeting=\(seconds, privacy: .public) sleptMs=\(sleptMs ?? -1, privacy: .public)"
    )
    // 合盖暂停不在睡前 5 秒里停引擎:醒来后仍在暂停就停(manual-pause prd「暂停时的资源占用」)。
    if transition == .didWake, phase == .recording, sleepPause != nil {
      releaseLiveEngineWhilePaused()
      releaseSpeakersWhilePaused()
    }
  }

  // MARK: - 录音中电脑睡眠:暂停整场(docs/features/sleep-pause/prd.md)

  /// 「会议进行到」的秒数:墙钟经过时间减去全部睡眠暂停;暂停中停在暂停那一刻。
  /// 会话内部的中断时间码、路级失败起点都用它,界面不再各自拿 `Date()` 减 `startedAt`。
  public func meetingElapsed(at date: Date = Date()) -> TimeInterval {
    guard let startedAt else { return 0 }
    return SleepPause.meetingElapsed(at: date, startedAt: startedAt, pauses: sleepPauses)
  }

  /// 两个墙钟时刻之间落在睡眠暂停里的秒数(未闭合的算到 `end`)。界面上「从某一刻起过了多久」
  /// 的计时(如麦克风已暂停多久)用墙钟差减去它,与会议时间轴同轴;没有暂停时是 0。
  public func sleepPausedDuration(from start: Date, to end: Date) -> TimeInterval {
    SleepPause.pausedDuration(from: start, to: end, pauses: sleepPauses)
  }

  /// 本场某一路的会中路级健康横幅文案。
  public func legHealthNotice(for leg: CaptureLeg) -> String? {
    guard let startedAt, let health = legHealth[leg] else { return nil }
    return Self.makeLegHealthNotice(leg: leg, health: health, startedAt: startedAt)
  }

  /// 整场暂停:关门并开始收尾。只在 `recording` 相位生效(`starting`/`stopping`/空闲返回 nil)。
  ///
  /// - 合盖(`.sleep`):App 收到「即将睡眠」时调,随后 `waitForSleepPauseToSettle` 等收尾、放行睡眠。
  ///   已在暂停中(醒来没答又睡,或主动暂停中合盖)沿用同一条记录、原因不变,返回同一个收尾任务。
  /// - 主动(`.manual`):用户点暂停时调,不经 IOKit、没有放行上限,收尾做完记 `recording.manualPause`
  ///   (`origin` 是点的哪个入口)。已在暂停中或「继续」进行中不可进入,返回 nil。
  ///
  /// 同步部分(主线程,不做 I/O):两路关门(采集时刻不早于此刻的样本不再接收)、停路级与范围看门狗。
  /// 返回的任务依次:写一条未闭合的 `sleepPauses` 记录 → 每路先等本路在飞的重建收敛,再收采集源
  /// (writer、处理队列、丢帧统计、麦克风暂停门不动)。
  @discardableResult
  public func beginPause(
    cause: SleepPause.Cause, origin: PauseControlOrigin? = nil, at sleptAt: Date = Date()
  ) -> Task<Void, Never>? {
    guard phase == .recording, let record = currentRecord, let sessionEpochHostTime else {
      return nil
    }
    defer { checkPauseInvariants() }
    // 「继续」进行中也挡在这里:`sleepPause` 要到开门那一刻才置 nil。
    if cause == .manual, sleepPause != nil { return nil }
    if let current = sleepPause {
      sleepPauseRequestedUptime = ProcessInfo.processInfo.systemUptime
      // 「继续记录」进行中(两路正在重新起采集源)又要睡:门还没开,这次继续作废。
      // 沿用同一条暂停记录(睡前那一刻不变),继续把已起的采集源再收掉;放行睡眠等的是这次收尾。
      if let resume = sleepResumeTask, !sleepRequestedDuringResume {
        sleepRequestedDuringResume = true
        sleepPause?.isSettled = false
        logger.notice("继续记录进行中电脑又要睡眠：这次继续作废，沿用同一条暂停")
        let task = Task { @MainActor [weak self] in
          _ = await resume.value
          guard let self else { return }
          if self.sleepPause?.id == current.id { self.sleepPause?.isSettled = true }
        }
        sleepSuspendTask = task
        return task
      }
      return sleepSuspendTask
    }
    let cutoff = hostClock()
    let meetingTime = max(
      0,
      AudioCaptureClock.secondsSinceEpoch(
        hostTime: cutoff, epochHostTime: sessionEpochHostTime &+ excisedHostTicks))
    microphoneCapture.closeForSleep(atHostTime: cutoff)
    systemAudioCapture.closeForSleep(atHostTime: cutoff)
    // 每路记下最后真正出帧的会议时刻(跨暂停保留,见 `LegWatchState.lastGoodSecondsAcrossPause`)。
    let pausedAtSeconds = meetingElapsed(at: sleptAt)
    for leg in CaptureLeg.allCases {
      guard var state = legWatchStates[leg], !state.isGivenUp,
        state.lastGoodSecondsAcrossPause == nil
      else { continue }
      state.lastGoodSecondsAcrossPause =
        state.stalledSince.map { meetingElapsed(at: $0) } ?? pausedAtSeconds
      legWatchStates[leg] = state
    }
    // 看门狗停下:只取消、不等(采样循环可能正 await 一次重建,物理重建由收尾按路等)。
    healthMonitorTask?.cancel()
    healthMonitorTask = nil
    scopeMonitorTask?.cancel()
    scopeMonitorTask = nil
    if systemScope?.record.mode == .perApp, currentSourceOutput(at: sleptAt) != .idle {
      legWatchStates[.systemAudio]?.sourceIdleSince = nil
      systemScope?.hadPossibleOutput = true
    }
    if systemScope?.reportedIdle == true {
      appendScopeDiagnostic("sourceIdleEnded", category: "pause", sourceOutput: currentSourceOutput(at: sleptAt))
      systemScope?.reportedIdle = false
    }
    systemScope?.outputSample = nil
    systemScope?.outputIdleSince = nil
    clearSystemAudioQuietNotice()
    sleepCutoffHostTime = cutoff
    let requestedUptime = ProcessInfo.processInfo.systemUptime
    sleepPauseRequestedUptime = requestedUptime
    pauseBeganUptime = requestedUptime
    let pause = SleepPause(meetingTime: meetingTime, sleptAt: sleptAt, cause: cause)
    sleepPauses.append(pause)
    silenceEpisode = nil
    sleepPause = SleepPauseState(
      id: pause.id, sleptAt: sleptAt, meetingTime: meetingTime, isSettled: false, cause: cause)
    microphoneLevel = 0
    logger.notice(
      "整场暂停（原因=\(cause.rawValue, privacy: .public)）：会议进行到 \(meetingTime, privacy: .public) 秒，两路已关门"
    )
    // 暂停记录先于收采集源落盘:收尾万一被卡住、等满上限就睡了,下次启动仍能把结束时间修成睡前。
    let persisted = Task { @MainActor [weak self] in
      self?.persistSleepPauses(record: record)
    }
    // 两路各收各的:暂停中结束时每路 stop 只等本路(见 `stopCaptureLeg`)。
    var legTasks: [CaptureLeg: Task<Void, Never>] = [:]
    for leg in CaptureLeg.allCases {
      legTasks[leg] = Task { @MainActor [weak self] in
        await persisted.value
        await self?.suspendLegForSleep(leg)
      }
    }
    sleepLegSuspendTasks = legTasks
    let task = Task { @MainActor [weak self] in
      for leg in CaptureLeg.allCases { await legTasks[leg]?.value }
      guard let self, self.sleepPause?.id == pause.id else { return }
      self.sleepPause?.isSettled = true
      guard cause == .manual else { return }
      // 主动暂停没有睡前上限要守:收尾做完立刻停掉并释放速记引擎(manual-pause 票 01)。
      self.releaseLiveEngineWhilePaused()
      self.releaseSpeakersWhilePaused(afterManualSuspend: true)
      self.diagnosticLedger.append(
        event: "recording.manualPause",
        source: "RecordingSession",
        fields: DiagnosticEventFields(
          family: "audio", operation: "manualPause", purpose: "recording",
          origin: origin?.rawValue,
          meetingHash: MeetingDiagnosticsPackageExporter.meetingHash(for: record.metadata.id),
          latencyMs: Int(max(0, ProcessInfo.processInfo.systemUptime - requestedUptime) * 1_000)
        )
      )
    }
    sleepSuspendTask = task
    return task
  }

  /// 主动暂停的暂停提问出现时记 `recording.pausePrompt`(合盖暂停的醒来提问不记,它有 `system.wake`)。
  public func notePausePromptShown(origin: PausePromptOrigin) {
    guard phase == .recording, let pause = sleepPause, pause.cause == .manual,
      let record = currentRecord
    else { return }
    diagnosticLedger.append(
      event: "recording.pausePrompt",
      source: "RecordingSession",
      fields: DiagnosticEventFields(
        family: "audio", operation: "pausePrompt", purpose: "recording",
        origin: origin.rawValue,
        meetingHash: MeetingDiagnosticsPackageExporter.meetingHash(for: record.metadata.id)
      )
    )
  }

  /// 放行睡眠前调用:等睡前收尾做完,最多等 `cap` 秒,并记 `recording.sleepPause`
  /// (latencyMs = 从收到「即将睡眠」到放行;outcome = ready / capped)。
  @discardableResult
  public func waitForSleepPauseToSettle(cap: TimeInterval) async -> SleepPauseReleaseOutcome {
    guard phase == .recording, let pause = sleepPause, let task = sleepSuspendTask else {
      return .notPaused
    }
    var settled = pause.isSettled
    if !settled {
      // 收尾任务不响应取消(拆源可能卡在 HAL),不能放进 TaskGroup:离开 group 仍会等它。
      // 与 `startMicrophoneWithTimeout` 同一形状:非结构化等待 + 流竞速。
      let (stream, signal) = AsyncStream<Bool>.makeStream()
      Task {
        await task.value
        signal.yield(true)
      }
      let timer = Task {
        try? await Task.sleep(nanoseconds: UInt64(max(0, cap) * 1_000_000_000))
        signal.yield(false)
      }
      for await value in stream {
        settled = value
        break
      }
      timer.cancel()
      signal.finish()
    }
    let outcome: SleepPauseReleaseOutcome = settled ? .ready : .capped
    let requested = sleepPauseRequestedUptime ?? ProcessInfo.processInfo.systemUptime
    diagnosticLedger.append(
      event: "recording.sleepPause",
      severity: settled ? .notice : .error,
      source: "RecordingSession",
      fields: DiagnosticEventFields(
        family: "audio", operation: "sleepPause", purpose: "recording", origin: "systemPower",
        meetingHash: currentRecord.map {
          MeetingDiagnosticsPackageExporter.meetingHash(for: $0.metadata.id)
        },
        outcome: outcome.rawValue,
        latencyMs: Int(max(0, ProcessInfo.processInfo.systemUptime - requested) * 1_000)
      )
    )
    return outcome
  }

  /// 「继续记录」(合盖、主动同一条路):等暂停时的收尾收敛 → 两路用既有重建原语重新起采集源(麦克风先、沿用启动上限,
  /// 重走路由决策)→ 两路都返回(或超时)后一次定新 epoch 开门,新样本与暂停点首尾相接
  /// → 闭合暂停记录 → 看门狗用新起点重开。一路起不来不在这里处理:看门狗照现有「判停 → 重建 → 放弃」
  /// 走,中断时间码是接缝处的会议时刻。返回 false = 当前没有可继续的暂停,或起采集期间
  /// 又收到「即将睡眠」、这次继续作废(仍暂停在同一条记录上,醒来再问)。
  ///
  /// `resumedAt` 取开门那一刻(与剪掉的 host time 同一个终点),不取点继续的时刻:起采集源的
  /// 那几秒同样没录,算进暂停段,`meetingElapsed`、`recordedDuration` 与中断时间码才与母带同轴。
  ///
  /// 诊断:合盖暂停记 `recording.sleepResume`(不变);主动暂停记 `recording.manualResume`,
  /// `origin` 是点的哪个入口。
  @discardableResult
  public func resumePause(origin: PauseControlOrigin? = nil) async -> Bool {
    // 上一次继续还在飞:等它。它成了就是已继续;它因为又睡了而作废,接着按这次点击重新继续。
    while let inFlight = sleepResumeTask {
      if await inFlight.value { return true }
    }
    guard phase == .recording, sleepPause != nil, currentRecord != nil else { return false }
    let task = Task { @MainActor [weak self] () -> Bool in
      guard let self else { return false }
      let resumed = await self.performResume(origin: origin)
      self.sleepResumeTask = nil
      self.sleepRequestedDuringResume = false
      return resumed
    }
    sleepResumeTask = task
    return await task.value
  }

  private func performResume(origin: PauseControlOrigin?) async -> Bool {
    guard phase == .recording, let pause = sleepPause, let record = currentRecord else {
      return false
    }
    defer { checkPauseInvariants() }
    await sleepSuspendTask?.value
    await liveEngineReleaseTask?.value
    guard phase == .recording, sleepPause?.id == pause.id else { return false }
    let resumeStarted = ProcessInfo.processInfo.systemUptime
    if !sleepRequestedDuringResume, let release = speakerReleaseTask, let slot = speakerSlot {
      // 开门前只换队列。前段可能还在首次加载，不能让它卡住速记和采集。
      speakerReleaseTask = nil
      let input = SpeakerInput()
      slot.current = input
      let plan = configuration.speakerDiarization()
      speakerReloadTask = Task { @MainActor [weak self] in
        guard let previous = await release.value, let self else {
          input.disable()
          return
        }
        let hash = MeetingDiagnosticsPackageExporter.meetingHash(for: record.metadata.id)
        guard self.phase == .recording, let plan else {
          // 资产不可用，或等待交接时已点结束。保留封口的前段，丢掉新队列。
          let queued = input.queuedSeconds
          input.disable()
          self.abandonSpeakerLabels()
          var fields = DiagnosticEventFields(
            family: "audio", operation: "speakerDiarization", purpose: "recording", origin: "app",
            meetingHash: hash, stage: "pauseReload",
            outcome: self.phase == .recording ? "unavailable" : "cancelled",
            latencyMs: Int((ProcessInfo.processInfo.systemUptime - resumeStarted) * 1000))
          fields.diarizationQueuedSeconds = queued
          self.diagnosticLedger.append(
            event: "recording.speakerDiarization", source: "RecordingSession", fields: fields)
          return
        }
        // 再暂停后旧段仍要排空分人。若又继续了，释放任务已移交，但采集槽已换段。
        let attachVoiceprint = self.speakerReleaseTask == nil && slot.current === input
        self.installSpeakerStage(SpeakerDiarizationStage(
          plan: plan, paths: record.paths, meetingID: record.metadata.id, ledger: self.diagnosticLedger,
          meetingHash: hash, resuming: previous, input: input), attachVoiceprint: attachVoiceprint)
      }
    }

    // 暂停中释放了速记引擎:与两路采集源同时重新起,两样都返回才开门(加载耗时落在暂停段里,不丢字)。
    // 上一次继续被睡眠作废时已加载好的引擎沿用,不再建。
    let reload: Task<Bool, Never>?
    if transcriberEngine == nil, liveEngineSlot != nil {
      reload = Task { @MainActor [weak self] in
        guard let self else { return false }
        let ready = await self.reloadLiveEngine()
        self.liveEngineReloadTask = nil
        return ready
      }
      liveEngineReloadTask = reload
    } else {
      reload = nil
    }

    var outcomes: [CaptureLeg: CaptureRebuildOutcome] = [:]
    // 顺序承重:麦克风先于系统声 tap 起(见 start)。
    for leg in [CaptureLeg.microphone, .systemAudio] {
      if sleepRequestedDuringResume { break }
      while let pending = legRebuildTasks[leg] { await pending.value }
      guard phase == .recording, sleepPause?.id == pause.id else { return false }
      let timeout =
        leg == .microphone ? healthPolicy.microphoneStartTimeout : healthPolicy.rebuildTimeout
      let trigger: SystemAudioRebuildTrigger =
        leg == .systemAudio && systemScope?.continueGloballyAfterPause == true
        ? .callEndedContinue : .resume
      outcomes[leg] = await rebuildCapture(for: leg, timeout: timeout, trigger: trigger)
    }
    _ = await reload?.value
    // 等起采集期间被结束(或开了新会议)就不开门:暂停后没有任何新内容。
    guard phase == .recording, sleepPause?.id == pause.id,
      let sessionEpochHostTime, let cutoff = sleepCutoffHostTime
    else { return false }
    // 起采集期间又收到「即将睡眠」:不开门,已起的路再收掉(每路先等本路在飞的重建),暂停照旧。
    // 收源任务登记到按路表里,这期间结束时 `stopCaptureLeg` 会先等它。
    if sleepRequestedDuringResume {
      var legTasks: [CaptureLeg: Task<Void, Never>] = [:]
      for leg in outcomes.keys {
        legTasks[leg] = Task { @MainActor [weak self] in await self?.suspendLegForSleep(leg) }
      }
      sleepLegSuspendTasks.merge(legTasks) { _, new in new }
      for task in legTasks.values { await task.value }
      logger.notice(
        "继续记录被睡眠打断：已起的采集源重新收掉，仍暂停在会议第 \(pause.meetingTime, privacy: .public) 秒"
      )
      return false
    }

    let openAt = hostClock()
    let resumedAt = Date()
    excisedHostTicks &+= openAt >= cutoff ? openAt - cutoff : 0
    let epoch = sessionEpochHostTime &+ excisedHostTicks
    microphoneCapture.reopenAfterSleep(sessionEpochHostTime: epoch, fromHostTime: openAt)
    systemAudioCapture.reopenAfterSleep(sessionEpochHostTime: epoch, fromHostTime: openAt)
    sleepCutoffHostTime = nil

    if let index = sleepPauses.lastIndex(where: { $0.id == pause.id }) {
      sleepPauses[index].resumedAt = resumedAt
    }
    persistSleepPauses(record: record)
    sleepPause = nil
    sleepSuspendTask = nil
    sleepLegSuspendTasks = [:]
    sleepPauseRequestedUptime = nil
    restartHealthMonitoringAfterSleep(at: resumedAt)
    startScopeMonitoring()
    reconcileMicrophoneInput()

    let failedLegs = CaptureLeg.allCases.filter { leg in
      if case .completed(.success) = outcomes[leg] { return false }
      return true
    }
    let manual = pause.cause == .manual
    diagnosticLedger.append(
      event: manual ? "recording.manualResume" : "recording.sleepResume",
      severity: failedLegs.isEmpty ? .notice : .error,
      source: "RecordingSession",
      fields: DiagnosticEventFields(
        family: "audio", operation: manual ? "manualResume" : "sleepResume", purpose: "recording",
        origin: manual ? origin?.rawValue : "user",
        meetingHash: MeetingDiagnosticsPackageExporter.meetingHash(for: record.metadata.id),
        outcome: failedLegs.isEmpty ? "resumed" : "legFailed",
        latencyMs: Int(max(0, ProcessInfo.processInfo.systemUptime - resumeStarted) * 1_000)
      )
    )
    logger.notice(
      "整场暂停后继续录音（原因=\(pause.cause.rawValue, privacy: .public)）：接在会议第 \(pause.meetingTime, privacy: .public) 秒，起不来的路=\(failedLegs.map(\.rawValue).joined(separator: ","), privacy: .public)"
    )
    return true
  }

  /// 收一路采集源。先等本路在飞的物理重建收敛(与 stop 同一套互斥),再拆源;失败只记日志:
  /// 「继续」的重建会先把残留拆净,结束由 `stop()` 收尾 writer。
  private func suspendLegForSleep(_ leg: CaptureLeg) async {
    while let pending = legRebuildTasks[leg] { await pending.value }
    do {
      switch leg {
      case .microphone: try await microphoneCapture.suspendForSleep()
      case .systemAudio: try await systemAudioCapture.suspendForSleep()
      }
    } catch {
      logger.error(
        "\(leg.displayName, privacy: .public)睡眠暂停时收采集源失败：\(error.localizedDescription, privacy: .public)"
      )
    }
  }

  // MARK: - 暂停中释放速记引擎(docs/features/manual-pause/prd.md「暂停时的资源占用」,票 01)

  private func installSpeakerStage(_ speakers: SpeakerDiarizationStage, attachVoiceprint: Bool = true) {
    speakerStage = speakers
    if VoiceprintMode.current.includesAcquaintances, let id = currentMeetingID, let paths = currentRecord?.paths {
      if voiceprintSession == nil {
        voiceprintSession = LiveVoiceprintSession(meetingID: id, meeting: store, paths: paths, store: .shared) { [weak self] names in
          guard let self, self.currentMeetingID == id else { return }
          self.liveVoiceprintNames = names
        }
      }
      if attachVoiceprint { voiceprintSession?.attach(speakers) }
    }
    speakerProgressTask = Task { @MainActor [weak self] in
      for await timeline in speakers.progress {
        guard let self, self.speakerStage === speakers else { return }
        self.speakerTimeline = timeline
        self.refreshSpeakerLabels()
        if let session = self.voiceprintSession {
          var snapshot = timeline
          snapshot.numbers = self.speakerLabeler.numbering.table
          session.timeline(snapshot)
        }
      }
      // 暂停时后台收尾要等本任务交完最后一批标注，失败也由释放任务处理。
      // 这里再等 speakers.failed（等后台返回）会互等。
      guard let self, self.speakerStage === speakers, self.speakerProgressTask != nil else { return }
      if await speakers.failed { await self.keepFinalSpeakerLabels(afterFailureOf: speakers) }
    }
  }

  // 连按暂停和继续时，继续还在等本次手动收源，必须先登记分离收尾。
  // 唤醒通知则不能在一次有效的继续已经起采集时再关掉它刚装上的分离器。
  private func releaseSpeakersWhilePaused(afterManualSuspend: Bool = false) {
    guard phase == .recording, sleepPause != nil, systemSleepStartedAt == nil,
      speakerSlot != nil, speakerReleaseTask == nil,
      afterManualSuspend || sleepResumeTask == nil || sleepRequestedDuringResume
    else { return }
    voiceprintSession?.pause()
    // 每一段只等前一段的交接。继续又被暂停时，先等已经换好的队列装上分离器。
    let reload = speakerReloadTask
    speakerReloadTask = nil
    let suspend = sleepSuspendTask
    let retire = liveEngineReleaseTask
    speakerReleaseTask = Task { @MainActor [weak self] in
      await reload?.value
      await suspend?.value
      guard let self, self.phase == .recording,
        let progress = self.speakerProgressTask, let speakers = self.speakerStage
      else { return nil }
      // 先接过进度流的收尾责任，避免与后台冲刷互等。
      self.speakerProgressTask = nil
      let snapshot = await speakers.pause(progress: progress) { [weak self] in
        await retire?.value
        await progress.value
        self?.refreshSpeakerLabels()
      }
      if snapshot == nil { await self.keepFinalSpeakerLabels(afterFailureOf: speakers) }
      return snapshot
    }
  }

  /// 整场暂停中停掉并释放会中速记引擎(本机模型几百 MB 到几 GB,Pro 的 GPU 保活每秒唤醒一百多次)。
  /// 先等暂停收尾与上一次作废的重新加载落定,再停:AEC 压着的音频先进引擎,停时把暂停前最后半句定稿,
  /// 结果收完写进实时转写。幂等;不在暂停中、没有引擎或已在释放时什么都不做。
  /// 合盖暂停在醒来时调,主动暂停在收尾做完后调。
  private func releaseLiveEngineWhilePaused() {
    guard phase == .recording, let pause = sleepPause, liveEngineReleaseTask == nil,
      transcriberEngine != nil || liveEngineReloadTask != nil
    else { return }
    // 一次没被作废的继续正在起采集源:它会接着用现有的引擎,不在它脚下释放。
    if sleepResumeTask != nil, !sleepRequestedDuringResume { return }
    liveEngineReleaseTask = Task { @MainActor [weak self] in
      guard let self else { return }
      await self.sleepSuspendTask?.value
      _ = await self.liveEngineReloadTask?.value
      if self.phase == .recording, self.sleepPause?.id == pause.id,
        let providerID = self.liveTranscriberProviderID, self.transcriberEngine != nil
      {
        let error = await self.retireLiveEngine()
        self.retiredLiveEngineError = self.retiredLiveEngineError ?? error
        let began = self.pauseBeganUptime ?? ProcessInfo.processInfo.systemUptime
        let latencyMs = Int(max(0, ProcessInfo.processInfo.systemUptime - began) * 1_000)
        self.diagnosticLedger.append(
          event: "recording.pauseRelease",
          source: "RecordingSession",
          fields: DiagnosticEventFields(
            family: "transcription", operation: "pauseRelease", purpose: "recording",
            origin: "app",
            meetingHash: self.currentRecord.map {
              MeetingDiagnosticsPackageExporter.meetingHash(for: $0.metadata.id)
            },
            stage: providerID, outcome: "released", latencyMs: latencyMs
          )
        )
        self.logger.notice(
          "整场暂停中释放会中速记引擎：\(providerID, privacy: .public)，暂停后 \(latencyMs, privacy: .public) ms"
        )
      }
      self.liveEngineReleaseTask = nil
    }
  }

  /// 继续时按本场的绑定、Pro 计划与当前语种(会中切换过的保留)重新建会中速记引擎并接上。
  /// 起不来走开录同一条「本地速记不可用」路径,录音照常。返回引擎是否就绪。
  private func reloadLiveEngine() async -> Bool {
    guard let providerID = liveTranscriberProviderID, let writer = liveTranscriptWriter,
      let language = currentLanguage
    else { return false }
    let started = ProcessInfo.processInfo.systemUptime
    var ready = false
    do {
      let (engine, observations) = try makeLiveEngine(providerID: providerID)
      try await engine.start(language: language)
      installLiveEngine(engine, observations: observations, writer: writer)
      // 加载期间界面上切过语种时 `switchLanguage` 只记下了当前语种(那时没有引擎):装上后对齐。
      if let current = currentLanguage, current != language {
        (engine as? any LiveLanguageSwitching)?.switchLanguage(to: current)
      }
      ready = true
    } catch {
      inMeetingFailures.note(.liveTranscriber)
      issue = RecordingSessionIssue(
        title: "本地速记不可用",
        message: "\(error.localizedDescription)\n\n双路录音仍会继续保存。",
        settingsDestination: nil
      )
      logger.error("暂停后继续时本地速记启动失败：\(error.localizedDescription, privacy: .public)")
    }
    let latencyMs = Int(max(0, ProcessInfo.processInfo.systemUptime - started) * 1_000)
    diagnosticLedger.append(
      event: "recording.pauseReload",
      severity: ready ? .notice : .error,
      source: "RecordingSession",
      fields: DiagnosticEventFields(
        family: "transcription", operation: "pauseReload", purpose: "recording", origin: "app",
        meetingHash: currentRecord.map {
          MeetingDiagnosticsPackageExporter.meetingHash(for: $0.metadata.id)
        },
        stage: providerID, outcome: ready ? "ready" : "failed", latencyMs: latencyMs
      )
    )
    logger.notice(
      "暂停后继续：会中速记引擎重新加载 \(ready ? "就绪" : "失败", privacy: .public)，用时 \(latencyMs, privacy: .public) ms"
    )
    return ready
  }

  private func persistSleepPauses(record: MeetingRecord) {
    do {
      _ = try store.writeIfSameMeeting(record.metadata.id, at: record.paths) {
        try store.recordSleepPauses(sleepPauses, at: record.paths)
      }
      // 只同步这个字段:读回的 startedAt 被编码精度截到整秒(同 persistSystemAudioScope)。
      if var current = currentRecord, current.paths.directory == record.paths.directory {
        current.metadata.sleepPauses = sleepPauses.isEmpty ? nil : sleepPauses
        currentRecord = current
      }
    } catch {
      logger.error("睡眠暂停记录写入 meeting.json 失败：\(error.localizedDescription, privacy: .public)")
    }
  }

  /// 继续后看门狗用新的起点重开:醒着等回答的时间、睡眠时间都不算进停摆窗口。
  /// 暂停前的停摆事件随采集源重起而作废(重试次数归零);已经耗尽的额度与未恢复的中断照旧保留。
  private func restartHealthMonitoringAfterSleep(at now: Date) {
    healthMonitorTask?.cancel()
    for leg in CaptureLeg.allCases {
      let frames = capturedFrames(for: leg)
      var state =
        legWatchStates[leg]
        ?? LegWatchState(
          lastFrames: frames, lastSampledAt: now, lastProgressAt: now,
          hasObservedFrames: frames > 0)
      state.lastFrames = frames
      state.lastSampledAt = now
      state.lastProgressAt = now
      state.recoveredAt = nil
      if !state.isGivenUp {
        state.stalledSince = nil
        state.attempts = 0
        state.nextRetryAt = nil
        legHealth[leg] = .healthy
      }
      legWatchStates[leg] = state
    }
    runHealthMonitorLoop()
  }

  // MARK: - 会中路级健康看门狗(08-05 自愈单)

  /// 统计推进看门狗:每 `sampleInterval` 采样两路 capturedFrames,连续
  /// `stallThreshold` 无增长判 stalled 并按 立即/15s/30s 驱动 rebuild,3 次后 givenUp。
  /// 不碰 IO 热路径——只读 lossStats 快照;该信号同时覆盖「回调停了」与
  /// 「回调仍触发但帧全被丢弃」两类死法(08-05 事故即后者)。
  private func startHealthMonitoring() {
    healthMonitorTask?.cancel()
    let now = Date()
    legWatchStates = Dictionary(
      uniqueKeysWithValues: CaptureLeg.allCases.map { leg in
        let frames = capturedFrames(for: leg)
        return (
          leg,
          LegWatchState(
            lastFrames: frames,
            lastSampledAt: now,
            lastProgressAt: now,
            hasObservedFrames: frames > 0
          )
        )
      }
    )
    legHealth = Dictionary(
      uniqueKeysWithValues: CaptureLeg.allCases.map { ($0, .healthy) }
    )
    runHealthMonitorLoop()
  }

  private func runHealthMonitorLoop() {
    let interval = healthPolicy.sampleInterval
    healthMonitorTask = Task { [weak self] in
      while !Task.isCancelled {
        do {
          try await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
        } catch {
          return
        }
        guard let self else { return }
        guard await self.sampleLegHealthOnce() else { return }
      }
    }
  }

  /// Cancel only the sampler's wait layer. Physical tasks retain their registrations
  /// until their own completion paths remove them; each stop branch awaits its own leg.
  private func stopHealthMonitoring() async {
    // 范围任务只取消、不等：它可能正等着一个系统声物理重建，等它会把麦克风的 stop 挡在重建后面
    // （架构契约：不能先 await 全部重建再派两路 stop）。物理重建登记在 `legRebuildTasks[.systemAudio]`，
    // 由 `stopCaptureLeg(.systemAudio)` 等；任务醒来后按本场标识自行退出。
    if let task = scopeMonitorTask {
      scopeMonitorTask = nil
      task.cancel()
    }
    if let task = healthMonitorTask {
      healthMonitorTask = nil
      task.cancel()
      await task.value
    }
  }

  // MARK: - 按 App 录制系统声（P2）

  private func persistSystemAudioScope() {
    guard let record = currentRecord, let scope = systemScope else { return }
    do {
      _ = try store.writeIfSameMeeting(record.metadata.id, at: record.paths) {
        try store.recordSystemAudioScope(scope.record, at: record.paths)
      }
      // 不用读回的元数据替换内存里的记录：读回的 startedAt 被编码精度截到整秒，
      // stop 用它换算「首次失败在会议第几秒」会偏差最多 1 秒。只同步这个字段。
      var metadata = record.metadata
      metadata.systemAudioScope = scope.record
      currentRecord = MeetingRecord(paths: record.paths, metadata: metadata)
    } catch {
      logger.error("系统声录制范围写入 meeting.json 失败：\(error.localizedDescription, privacy: .public)")
    }
  }

  private func appendScopeDiagnostic(
    _ outcome: String, category: String? = nil, sourceOutput: SystemAudioSourceOutput? = nil
  ) {
    diagnosticLedger.append(
      event: "audioScope.\(outcome)", source: "RecordingSession",
      fields: DiagnosticEventFields(
        family: "audio", operation: "systemAudioScope", role: CaptureLeg.systemAudio.rawValue,
        purpose: "recording", origin: "meetingPrompt",
        meetingHash: currentRecord.map {
          MeetingDiagnosticsPackageExporter.meetingHash(for: $0.metadata.id)
        },
        outcome: outcome, category: category, sourceOutput: sourceOutput,
        capturedFrames: sourceOutput.map { _ in capturedFrames(for: .systemAudio) }))
  }

  private func startScopeMonitoring() {
    scopeMonitorTask?.cancel()
    guard let scope = systemScope, scope.record.mode == .perApp, scope.planner != nil else {
      return
    }
    let interval = healthPolicy.scopeSampleInterval
    let generation = recordingGeneration
    scopeMonitorTask = Task { [weak self] in
      while !Task.isCancelled {
        do {
          try await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
        } catch {
          return
        }
        guard let self else { return }
        guard await self.scopeSampleOnce(generation: generation) else { return }
      }
    }
  }

  /// 读一次家族进程，按规划器决定扩集或提示。返回 false 表示不必再采样。
  /// 物理重建走 `legRebuildTasks[.systemAudio]`：与路级健康看门狗的重建互斥，
  /// 系统声的重建直接读写 tap/聚合设备句柄，两个重叠会互相销毁对方刚建好的资源。
  private func scopeSampleOnce(generation: UInt64) async -> Bool {
    guard isCurrentScopeRun(generation), let scope = systemScope, scope.record.mode == .perApp,
      let source = scope.source, let key = scope.appKey
    else { return false }
    guard legRebuildTasks[.systemAudio] == nil else { return true }
    // 读进程对象是同步 Core Audio 调用，不占主线程。
    let family = await Task.detached { source.familyProcesses(appKey: key) }.value
    guard isCurrentScopeRun(generation), var state = systemScope, state.record.mode == .perApp,
      var planner = state.planner
    else { return false }
    guard legRebuildTasks[.systemAudio] == nil else { return true }

    // 被录的 App 的进程全没了：改录全部系统声音。一次读到就改，不等第二次（多录比漏录好）；
    // 不改的话 tap 照常出帧、看门狗不判停，之后电脑上的声音一点都录不到（capture-source-exit 票 01）。
    if family.isEmpty {
      appendScopeDiagnostic("sourceGone", category: "scopeSample")
      logger.notice("按 App 录制：被录的 App 已没有任何进程，改录全部系统声音（范围采样）")
      _ = await recoverToGlobal(reason: .sourceGone, generation: generation)
      return false
    }

    state.observeOutput(family)
    let sourceOutput = state.outputSample?.value ?? .unknown
    let isIdle = sourceOutput == .idle
    if isIdle != state.reportedIdle {
      state.reportedIdle = isIdle
      appendScopeDiagnostic(isIdle ? "sourceIdle" : "sourceIdleEnded", sourceOutput: sourceOutput)
    }
    let peak = tapPeakProbe.drain()
    if case .sourceIdle = systemAudioScopeNotice, !isIdle {
      clearSystemAudioQuietNotice()
    } else if case .silentTap = systemAudioScopeNotice,
      sourceOutput == .unknown || peak.map({ $0 >= SystemAudioScopePlanner.silenceThreshold }) == true
    {
      clearSystemAudioQuietNotice()
    }
    let decision = planner.evaluate(family: family, tapPeak: peak, at: Date())
    state.planner = planner
    systemScope = state
    switch decision {
    case .none:
      return true
    case .offerGlobal:
      guard !state.hasShownQuietNotice, legHealth[.systemAudio] == .healthy else { return true }
      systemScope?.hasShownQuietNotice = true
      systemAudioScopeNotice = .silentTap(appName: state.record.appName)
      logger.notice("按 App 录制：目标有输出流，收到的帧持续为数字静音")
      appendScopeDiagnostic("silentTap")
      return true
    case .expand(let pids):
      guard
        let expanded = await applySystemAudioPIDs(
          pids, generation: generation, requiresPerApp: true),
        isCurrentScopeRun(generation)
      else { return false }
      if expanded {
        state = systemScope ?? state
        state.planner?.didApply(pids: pids)
        state.record.pidSetChanges += 1
        systemScope = state
        persistSystemAudioScope()
        appendScopeDiagnostic("expanded")
        return true
      }
      // 扩集失败：不重试按进程，直接改录全部系统声音，保证不漏对方的声音。
      appendScopeDiagnostic("expandFailed")
      _ = await recoverToGlobal(reason: .expandFailed, generation: generation)
      return false
    }
  }

  /// 范围任务每次从 await 醒来都要过这一关：还在录制，且仍是启动它的那一场。
  private func isCurrentScopeRun(_ generation: UInt64) -> Bool {
    !Task.isCancelled && phase == .recording && sleepPause == nil
      && generation == recordingGeneration
  }

  private func currentSourceOutput(at now: Date) -> SystemAudioSourceOutput {
    guard systemScope?.record.mode == .perApp, let sample = systemScope?.outputSample,
      now.timeIntervalSince(sample.at) <= healthPolicy.scopeSampleInterval + healthPolicy.sampleInterval
    else { return .unknown }
    return sample.value
  }

  private func clearSystemAudioQuietNotice() {
    switch systemAudioScopeNotice {
    case .sourceIdle, .silentTap: systemAudioScopeNotice = nil
    default: break
    }
  }

  private func markFellBackToGlobal(reason: SystemAudioScopeFallbackReason) {
    guard var state = systemScope else { return }
    state.record.mode = .global
    state.record.fallbackReason = reason.rawValue
    state.planner = nil
    state.continueGloballyAfterPause = false
    if state.reportedIdle {
      appendScopeDiagnostic("sourceIdleEnded", category: "scopeChanged", sourceOutput: .unknown)
      state.reportedIdle = false
    }
    systemScope = state
    systemAudioScopeNotice =
      reason == .userSwitched || state.suppressGlobalSwitchNotice ? nil : .fellBackToGlobal
    if reason == .callEndedContinue, var watch = legWatchStates[.systemAudio],
      watch.stalledSince == nil
    {
      // This global tap has yet to observe input. The previous app's frames cannot
      // establish that a global stream has gone from flowing to stalled.
      watch.hasObservedFrames = false
      watch.lastFrames = capturedFrames(for: .systemAudio)
      watch.lastProgressAt = Date()
      watch.sourceIdleSince = nil
      watch.lastGoodSecondsAcrossPause = nil
      legWatchStates[.systemAudio] = watch
    }
    persistSystemAudioScope()
  }

  /// 改录全局重建失败后，看门狗把系统声重建成功、重新出帧：此时录的就是全部系统声音，
  /// 「可能没有录上」不再成立，降回信息级的「已改为录制全部系统声音」。
  private func clearSystemAudioRebuildFailedNotice(after leg: CaptureLeg) {
    guard leg == .systemAudio, case .rebuildFailed = systemAudioScopeNotice else { return }
    systemAudioScopeNotice = systemScope?.suppressGlobalSwitchNotice == true ? nil : .fellBackToGlobal
  }

  /// 用户在零声提示上选「改录全部系统声音」。重建失败会有界重试，仍失败就提示（不静默）。
  public func switchSystemAudioToGlobal() async {
    guard phase == .recording, sleepPause == nil, systemScope?.record.mode == .perApp else {
      return
    }
    let generation = recordingGeneration
    if await recoverToGlobal(reason: .userSwitched, generation: generation) {
      appendScopeDiagnostic("userSwitched")
    }
  }

  /// Only the call-end prompt selects this scope. Ordinary pause/resume never does.
  public func continueAfterSourceCallEnded(appKey: String) async {
    let generation = recordingGeneration
    guard phase == .recording, systemScope?.record.mode == .perApp,
      systemScope?.appKey == appKey
    else { return }
    systemScope?.continueGloballyAfterPause = true
    while let pending = legRebuildTasks[.systemAudio] { await pending.value }
    guard isCurrentScopeRun(generation), systemScope?.record.mode == .perApp,
      systemScope?.continueGloballyAfterPause == true
    else { return }
    _ = await rebuildCapture(
      for: .systemAudio, timeout: healthPolicy.rebuildTimeout, trigger: .callEndedContinue)
  }

  /// 改录全局。失败时有界重试（最多 3 次，间隔一个范围采样周期）；仍失败则记为 global + `globalRebuildFailed`，
  /// 提示「没录上」，后续恢复交给路级健康看门狗（全局重建失败不回滚配置，它会按全局重建）。
  /// 返回是否成功；被新一场或停止打断时返回 false 且不改任何状态。
  private func recoverToGlobal(
    reason: SystemAudioScopeFallbackReason, generation: UInt64
  ) async -> Bool {
    await runGlobalFallback(reason: reason, generation: generation) {
      await applySystemAudioPIDs(nil, generation: generation, requiresPerApp: false)
    } ?? false
  }

  /// 改录全局的内层：有界重试与记账，**不碰重建登记**。`attempt` 做一次物理重建，返回是否成功，
  /// nil = 被放弃。范围路径经 `recoverToGlobal`（`applySystemAudioPIDs` 先等登记）调它；看门狗和继续记录
  /// 已在 `legRebuildTasks[.systemAudio]` 登记了自己，在登记里直接调它，不能再等登记（会等到自己）。
  /// 返回 nil = 被新一场或停止打断，不改任何状态。
  private func runGlobalFallback(
    reason: SystemAudioScopeFallbackReason, generation: UInt64,
    attempt rebuildOnce: () async -> Bool?
  ) async -> Bool? {
    let attemptLimit = 3
    for attempt in 1...attemptLimit {
      guard let succeeded = await rebuildOnce() else { return nil }
      if succeeded {
        markFellBackToGlobal(reason: reason)
        return true
      }
      appendScopeDiagnostic("globalRebuildFailed", category: "attempt\(attempt)")
      if attempt < attemptLimit {
        try? await Task.sleep(nanoseconds: UInt64(healthPolicy.scopeSampleInterval * 1_000_000_000))
        guard phase == .recording, generation == recordingGeneration else { return nil }
      }
    }
    guard phase == .recording, generation == recordingGeneration, var state = systemScope else {
      return nil
    }
    state.record.mode = .global
    state.record.fallbackReason = SystemAudioScopeFallbackReason.globalRebuildFailed.rawValue
    state.planner = nil
    state.continueGloballyAfterPause = false
    systemScope = state
    systemAudioScopeNotice = .rebuildFailed(appName: state.record.appName ?? state.appKey ?? "")
    if reason == .callEndedContinue {
      let failedAt = Date()
      legWatchStates[.systemAudio]?.systemSwitchFailedAt = failedAt
      legHealth[.systemAudio] = .stalled(since: failedAt, attempts: 0)
    }
    inMeetingFailures.note(.systemAudio)
    persistSystemAudioScope()
    logger.error("系统声改录全局连续 \(attemptLimit, privacy: .public) 次重建失败，交给路级健康看门狗恢复")
    return false
  }

  /// 系统声路物理重建是谁派的；按 App 录制时重新读家族记账本的 `category`（范围采样记 `scopeSample`）。
  private enum SystemAudioRebuildTrigger: String {
    case resume
    case watchdog
    case callEndedContinue
  }

  /// 继续记录或看门狗的一次系统声物理重建。调用方已在 `legRebuildTasks[.systemAudio]` 登记，这里
  /// **不再等登记**（会等到自己），改全局走不碰登记的 `runGlobalFallback`。
  ///
  /// 按 App 录制且有家族来源时先重新读家族（capture-source-exit 票 01）：家族为空 → 改录全部系统声音
  /// （`sourceGone`）；家族当前全集与生效集合不同 → 按新集合重建，成功后记一次范围变化（`reresolved`），
  /// 失败和扩集失败一样立刻改全局（`expandFailed`）；没变 → 照旧重建。手动开始、`--pid` 显式集合、已改全局的场次照旧 `rebuild()`。
  /// 读家族期间散会或开了新一场：不重建、不动范围记录，按失败返回。
  private func rebuildSystemAudioLeg(
    trigger: SystemAudioRebuildTrigger, generation: UInt64
  ) async throws {
    if trigger == .callEndedContinue {
      systemScope?.continueGloballyAfterPause = false
      systemScope?.suppressGlobalSwitchNotice = true
      try await fallBackToGlobalInRegistration(reason: .callEndedContinue, generation: generation)
      appendScopeDiagnostic("callEndedContinue", category: "stopPrompt")
      return
    }
    guard let scope = systemScope, scope.record.mode == .perApp, let source = scope.source,
      let key = scope.appKey, let applied = scope.planner?.appliedPIDs
    else {
      try await systemAudioCapture.rebuild()
      return
    }
    // 读进程对象是同步 Core Audio 调用，不占主线程。
    let family = await Task.detached { source.familyProcesses(appKey: key) }.value
    guard phase == .recording, generation == recordingGeneration else {
      throw CancellationError()
    }
    systemScope?.observeOutput(family)
    let pids = Set(family.map(\.pid)).sorted()
    if pids.isEmpty {
      appendScopeDiagnostic("sourceGone", category: trigger.rawValue)
      logger.notice(
        "按 App 录制：被录的 App 已没有任何进程，改录全部系统声音（\(trigger.rawValue, privacy: .public)）")
      try await fallBackToGlobalInRegistration(reason: .sourceGone, generation: generation)
      return
    }
    if Set(pids) == applied {
      try await systemAudioCapture.rebuild()
      return
    }
    do {
      try await systemAudioCapture.rebuild(processIDs: pids)
    } catch {
      // 和扩集失败同一口径：按家族新全集建不起来就立刻改录全部系统声音，不再按进程重试
      // （否则继续 legFailed、看门狗拿同一个集合试满三次后放弃，后半场漏录；PR #377 评审）。
      appendScopeDiagnostic("expandFailed", category: trigger.rawValue)
      logger.error(
        "按 App 录制：按家族当前进程重建失败，改录全部系统声音（\(trigger.rawValue, privacy: .public)）：\(error.localizedDescription, privacy: .public)")
      try await fallBackToGlobalInRegistration(reason: .expandFailed, generation: generation)
      return
    }
    guard phase == .recording, generation == recordingGeneration, var state = systemScope else {
      return
    }
    state.planner?.didApply(pids: pids)
    state.record.pidSetChanges += 1
    systemScope = state
    persistSystemAudioScope()
    appendScopeDiagnostic("reresolved", category: trigger.rawValue)
    logger.notice(
      "按 App 录制：被录的 App 换了进程，按家族当前 \(pids.count, privacy: .public) 个进程重建（\(trigger.rawValue, privacy: .public)）")
  }

  /// 在调用方已登记的系统声重建里改录全局（不等登记）：成功返回；仍失败抛最后一次的错误，
  /// 被散会或新一场打断抛 `CancellationError`（不改范围记录）。
  private func fallBackToGlobalInRegistration(
    reason: SystemAudioScopeFallbackReason, generation: UInt64
  ) async throws {
    let capture = systemAudioCapture
    var lastError: Error?
    let switched = await runGlobalFallback(reason: reason, generation: generation) {
      do {
        try await capture.rebuild(processIDs: nil)
      } catch {
        lastError = error
        return false
      }
      return phase == .recording && generation == recordingGeneration ? true : nil
    }
    if switched == true { return }
    throw lastError ?? CancellationError()
  }

  /// 一次重建的结果，Task 与调用方各自持有，不用会话级共享标志。
  @MainActor
  private final class RebuildResult {
    var succeeded = false
  }

  /// 带新 pid 集合重建系统声 tap，严格与系统声路上别的重建串行：
  /// 先等在飞的（健康看门狗或上一次范围重建）结束，醒来后重查本场标识与范围，再登记自己。
  /// 登记带凭证，完成时只清自己的。返回 nil = 被放弃（不再录制、换了一场、或要求按 App 但范围已改）。
  private func applySystemAudioPIDs(
    _ pids: [pid_t]?, generation: UInt64, requiresPerApp: Bool
  ) async -> Bool? {
    while let pending = legRebuildTasks[.systemAudio] { await pending.value }
    guard phase == .recording, sleepPause == nil, generation == recordingGeneration else {
      return nil
    }
    if requiresPerApp, systemScope?.record.mode != .perApp { return nil }
    let capture = systemAudioCapture
    let result = RebuildResult()
    let token = UUID()
    let task = Task { @MainActor [weak self] in
      do {
        try await capture.rebuild(processIDs: pids)
        result.succeeded = true
      } catch {
        self?.logger.error("系统声按新范围重建失败：\(error.localizedDescription, privacy: .public)")
      }
      self?.releaseRebuildRegistration(.systemAudio, token: token)
    }
    legRebuildTasks[.systemAudio] = task
    legRebuildTokens[.systemAudio] = token
    await task.value
    return result.succeeded
  }

  private func releaseRebuildRegistration(_ leg: CaptureLeg, token: UUID) {
    guard legRebuildTokens[leg] == token else { return }
    legRebuildTasks[leg] = nil
    legRebuildTokens[leg] = nil
  }

  /// A nonthrowing result keeps both structured branches owned even when one leg fails.
  private func stopCaptureLeg(_ leg: CaptureLeg) async -> Error? {
    // 暂停中结束:先等本路睡前收源收敛(不等另一路),再收尾本路 writer。
    if let suspend = sleepLegSuspendTasks[leg] { await suspend.value }
    if let pending = legRebuildTasks[leg] {
      appendCaptureDiagnostic(event: "audioLeg.stopWait", leg: leg, outcome: "waiting")
      await pending.value
    }

    let pauseEndAtStop = leg == .microphone && isMicrophonePaused ? currentCaptureTime() : nil
    if let pauseEndAtStop {
      closeActiveMicrophonePause(at: pauseEndAtStop)
      isMicrophonePaused = false
    }
    if leg == .microphone && !microphonePauseIntervals.isEmpty {
      // Retry any transient pause metadata failure with the complete in-memory snapshot.
      persistMicrophonePauseIntervals()
    }

    appendCaptureDiagnostic(event: "audioLeg.stopBegin", leg: leg, outcome: "started")
    var stopError: Error?
    do {
      switch leg {
      case .microphone: try await microphoneCapture.stop()
      case .systemAudio: try await systemAudioCapture.stop()
      }
    } catch {
      stopError = error
    }
    if let pauseEndAtStop {
      // Keep the capture gate fail-closed until the real microphone processor has drained.
      microphoneCapture.setPaused(false, at: pauseEndAtStop)
    }
    appendCaptureDiagnostic(
      event: "audioLeg.stopFinish", leg: leg,
      outcome: stopError == nil ? "success" : "failure", error: stopError
    )
    return stopError
  }

  /// 一轮采样;返回 false 表示录制已不在进行,监测应结束。
  private func sampleLegHealthOnce() async -> Bool {
    // 睡眠暂停把这个循环取消:醒来后的那次采样不得把暂停段当停摆。
    guard phase == .recording, sleepPause == nil, !Task.isCancelled else { return false }
    updateSaveFailure()
    for leg in CaptureLeg.allCases {
      await sampleLeg(leg)
      // rebuild 的 await 期间可能已开始 stop 或睡眠暂停;逐路复查再继续。
      guard phase == .recording, sleepPause == nil, !Task.isCancelled else { return false }
    }
    return true
  }

  /// 哪一路的写入器停写了、从会议第几秒起。看门狗每次采样读一次采集侧记下的错误,不碰音频回调;
  /// 查目录能不能到达只在新发现停写时做一次。结束时再补上收尾才暴露的(没有会中时刻,按结束那一刻算)。
  private func updateSaveFailure(
    stopErrors: [CaptureLeg: (any Error)?] = [:], stoppedAt: Date = Date()
  ) {
    var starts = saveFailure?.starts ?? [:]
    var reason = saveFailure?.reason
    for leg in CaptureLeg.allCases where starts[leg] == nil {
      let recorded =
        leg == .microphone
        ? microphoneCapture.recordingWriteFailure : systemAudioCapture.recordingWriteFailure
      var failure = recorded
      if failure == nil, let stopError = stopErrors[leg] ?? nil,
        case IncrementalM4AWriterError.assetWriter = stopError
      {
        failure = (stopError, stoppedAt)
      }
      guard let failure else { continue }
      // 往前取:按录音文件的时间算,再减去停写时正在写、进不了文件的那一段。宁可少说,不多说。
      starts[leg] = max(
        0,
        (meetingElapsed(at: failure.at) - captureLeadSeconds - IncrementalM4AWriter.fragmentSeconds)
          .rounded(.down))
      let found: RecordingSaveFailure.Reason =
        if RecordingSaveFailure.isOutOfDiskSpace(failure.error) {
          .diskFull
        } else if !store.isStorageReachable() {
          .diskDisconnected
        } else {
          .other
        }
      // 先发现的一路可能只看到笼统错误;后一路给出具体原因就换成它。
      if reason == nil || reason == .other { reason = found }
      appendCaptureDiagnostic(
        event: "audioLeg.writeFailed", leg: leg, outcome: "failure", error: failure.error)
      logger.error(
        "\(leg.displayName, privacy: .public)写入器停写：\(failure.error.localizedDescription, privacy: .public)"
      )
    }
    guard let reason, starts.count != saveFailure?.starts.count else { return }
    saveFailure = RecordingSaveFailure(reason: reason, starts: starts)
  }

  private func sampleLeg(_ leg: CaptureLeg) async {
    guard var state = legWatchStates[leg] else { return }
    let recovery = leg == .microphone ? microphoneCapture.runtimeRecoverySnapshot : nil
    let now = Date()
    let frames = recovery?.capturedFrames ?? capturedFrames(for: leg)
    let sourceOutput = leg == .systemAudio ? currentSourceOutput(at: now) : nil
    let hasApplicationScope = leg == .systemAudio
      && systemScope?.source != nil && systemScope?.record.mode == .perApp
    let inputErrorAt = hasApplicationScope ? systemAudioCapture.pendingInputFailureAt : nil
    let systemErrorAt = inputErrorAt ?? state.systemSwitchFailedAt
    let runtimeRequest = recovery.flatMap {
      $0.request.generation == state.consumedRuntimeGeneration ? nil : $0.request
    }
    if let runtimeRequest {
      if state.runtimeErrorAt != runtimeRequest.observedAt {
        appendCaptureDiagnostic(
          event: "audioLeg.runtimeError", leg: leg, outcome: "observed",
          category: "runtimeError", attempt: state.attempts
        )
        logger.error("麦克风当前采集会话报告运行错误，按本场既有重建额度处理")
      }
      state.cause = .runtimeError
      state.runtimeErrorAt = runtimeRequest.observedAt
      // Preserve the episode's earlier stall anchor, attempts and deadline. The new
      // cause names the time the runtime error was actually observed, not that anchor.
      if state.stalledSince != nil {
        legHealth[leg] =
          state.isGivenUp
          ? .givenUp(
            lastGoodSecondsIntoMeeting: meetingElapsed(at: runtimeRequest.observedAt),
            cause: .runtimeError
          )
          : .stalled(
            since: runtimeRequest.observedAt, attempts: state.attempts, cause: .runtimeError)
      }
    }
    // 推进判据是**速率**,不是「有没有多出帧」。窗口只取**上一次采样到现在**,
    // 绝不是「上一次合格推进到现在」:后者会把此前一整段合法的无输入时段算进分母,
    // 于是系统声合法静默 2 小时后第一口满速输入(5s 得 240,000 帧)要去和
    // 1000×7205 帧的门槛比,满速反被判故障(review 5120025793 §2)。按采样窗口算,
    // 涓流照样追不上(每个窗口的速率恒定地低于门槛),满速则当场达标。
    // 窗口用实际间隔而不是固定的 sampleInterval:采样被负载推迟时分子分母同涨,
    // 替身也按同一个墙钟出帧,抖动两边抵消。
    let sampleWindow = max(0, now.timeIntervalSince(state.lastSampledAt))
    let framesDelta = frames >= state.lastFrames ? frames - state.lastFrames : 0
    var hasQualifyingProgress =
      framesDelta > 0
      && Double(framesDelta)
        >= healthPolicy.minimumProgressFramesPerSecond * sampleWindow
    if runtimeRequest != nil {
      if let rebuiltAt = recovery?.rebuiltAt, let framesAtRebuild = recovery?.framesAtRebuild {
        let newGenerationFrames = frames - min(frames, max(state.lastFrames, framesAtRebuild))
        let newGenerationWindow = max(0, now.timeIntervalSince(max(state.lastSampledAt, rebuiltAt)))
        hasQualifyingProgress =
          newGenerationFrames > 0
          && Double(newGenerationFrames) >= healthPolicy.minimumProgressFramesPerSecond
            * newGenerationWindow
      } else {
        hasQualifyingProgress = false
      }
    }
    // The sample that first observes an input fault may contain frames from before it.
    if let inputErrorAt, inputErrorAt >= state.lastSampledAt {
      hasQualifyingProgress = false
    }
    // 速率窗口每一轮都前移;停摆阈值那条锚点(lastProgressAt)只在合格推进时才动。
    state.lastFrames = frames
    state.lastSampledAt = now

    if sourceOutput == .idle, !hasQualifyingProgress, systemErrorAt == nil {
      let idleSince = state.sourceIdleSince ?? systemScope?.outputIdleSince ?? now
      if let stalledSince = state.stalledSince {
        let lastGood = state.lastGoodSecondsAcrossPause ?? meetingElapsed(at: stalledSince)
        let idleAt = meetingElapsed(at: idleSince)
        // An input fault that began during confirmed idle did not interrupt expected audio.
        if lastGood < idleAt { beginCaptureInterruption(for: leg, lastGoodSeconds: lastGood) }
        if let index = captureInterruptions.lastIndex(where: { $0.leg == .systemAudio && $0.isOpen }) {
          captureInterruptions[index].sourceIdleAtSeconds = max(lastGood, idleAt)
        }
        state.stalledSince = nil
        state.recoveredAt = nil
        state.isGivenUp = false
        state.attempts = 0
        state.nextRetryAt = nil
        legHealth[leg] = .healthy
        appendCaptureDiagnostic(event: "audioLeg.interruptionEnded", leg: leg, outcome: "sourceIdle")
      }
      state.sourceIdleSince = idleSince
      state.lastGoodSecondsAcrossPause = nil
      if now.timeIntervalSince(idleSince) >= healthPolicy.scopeSilentTapSeconds,
        systemScope?.hasShownQuietNotice == false
      {
        systemScope?.hasShownQuietNotice = true
        systemAudioScopeNotice = .sourceIdle(appName: systemScope?.record.appName)
      }
      legWatchStates[leg] = state
      return
    }
    if state.sourceIdleSince != nil {
      // Give the newly active source its own window for proving delivery. A stalled
      // tap must be detectable even if this is the first output of the meeting.
      state.sourceIdleSince = nil
      state.lastProgressAt = now
      clearSystemAudioQuietNotice()
    }
    let sinceLastProgress = max(0, now.timeIntervalSince(state.lastProgressAt))

    // The request is consumed only after the matching replacement's own rate qualifies.
    // Retaining that identity in this existing state prevents the old fault being replayed.
    if hasQualifyingProgress {
      state.lastGoodSecondsAcrossPause = nil
      state.systemSwitchFailedAt = nil
      if let inputErrorAt { systemAudioCapture.acknowledgeInputFailure(at: inputErrorAt) }
      if let runtimeRequest { state.consumedRuntimeGeneration = runtimeRequest.generation }
      state.lastProgressAt = now
      state.hasObservedFrames = true
      if state.isGivenUp, let stalledSince = state.stalledSince {
        // 重试额度耗尽只禁止新的物理 rebuild，不禁止继续观察真实帧。迟到成功
        // 一旦被速率判据确认，就关闭当前 interruption 并让用户看到 recovered。
        let gapSeconds = max(0, meetingElapsed(at: now) - meetingElapsed(at: stalledSince))
        closeCaptureInterruption(for: leg, recoveredAt: now)
        state.stalledSince = nil
        state.nextRetryAt = nil
        state.recoveredAt = now
        state.isGivenUp = false
        legHealth[leg] = .recovered(gapSeconds: gapSeconds, cause: state.cause)
        clearSystemAudioRebuildFailedNotice(after: leg)
        appendCaptureDiagnostic(
          event: "audioLeg.recovered",
          leg: leg,
          outcome: "lateRecovered",
          category: "rebuildBudgetExhausted",
          attempt: state.attempts,
          latencyMs: Int(gapSeconds * 1_000)
        )
        if state.cause == .runtimeError {
          logger.notice("\(leg.displayName, privacy: .public)运行错误后已恢复出帧；本场重建额度仍保持耗尽")
        } else {
          logger.notice(
            "\(leg.displayName, privacy: .public)在停止重试后重新出帧，中断约 \(Int(gapSeconds.rounded()), privacy: .public) 秒；本场重试额度仍保持耗尽"
          )
        }
      } else if let stalledSince = state.stalledSince {
        let gapSeconds = max(0, meetingElapsed(at: now) - meetingElapsed(at: stalledSince))
        state.stalledSince = nil
        state.attempts = 0
        state.nextRetryAt = nil
        state.recoveredAt = now
        legHealth[leg] = .recovered(gapSeconds: gapSeconds, cause: state.cause)
        clearSystemAudioRebuildFailedNotice(after: leg)
        appendCaptureDiagnostic(
          event: "audioLeg.recovered",
          leg: leg,
          outcome: "recovered",
          latencyMs: Int(gapSeconds * 1_000)
        )
        if state.cause == .runtimeError {
          logger.notice("\(leg.displayName, privacy: .public)运行错误后已恢复出帧")
        } else {
          logger.notice(
            "\(leg.displayName, privacy: .public)已恢复出帧，中断约 \(Int(gapSeconds.rounded()), privacy: .public) 秒（缺口按等长静音保留）"
          )
        }
      } else if let recoveredAt = state.recoveredAt,
        now.timeIntervalSince(recoveredAt) >= healthPolicy.recoveredNoticeDuration
      {
        state.recoveredAt = nil
        legHealth[leg] = .healthy
      }
      legWatchStates[leg] = state
      return
    }

    // 不合格但确实多出了帧,仍然算「这一路曾经出过帧」——否则一路从头到尾只涓流的
    // 系统声会永远卡在下面那条 hasObservedFrames 早退里,再也判不出停摆。
    // **首次**出帧同时把停摆锚点定在此刻:在这之前系统声没有输入是合法状态
    // (Mac 没在放声音),那段时间不能算进停摆窗口,否则第一口气不够满速就被判停
    // (review 5120025793 §2)。从这个锚点起,涓流照样会在 stallThreshold 后判停。
    if framesDelta > 0, !state.hasObservedFrames, runtimeRequest == nil {
      state.hasObservedFrames = true
      state.lastProgressAt = now
      legWatchStates[leg] = state
      return
    }

    if state.isGivenUp {
      legWatchStates[leg] = state
      return
    }

    // 全局录制可能从未有输入。按 App 采集只有确认空闲时才免除无帧检查。
    if leg == .systemAudio, !state.hasObservedFrames, systemErrorAt == nil, !hasApplicationScope {
      legWatchStates[leg] = state
      return
    }

    if state.stalledSince == nil {
      guard runtimeRequest != nil || systemErrorAt != nil
        || sinceLastProgress >= healthPolicy.stallThreshold
      else {
        legWatchStates[leg] = state
        return
      }
      let faultAt = runtimeRequest?.observedAt ?? systemErrorAt ?? state.lastProgressAt
      state.cause = runtimeRequest == nil && systemErrorAt == nil ? .noFrameProgress : .runtimeError
      state.runtimeErrorAt = runtimeRequest?.observedAt
      state.stalledSince = faultAt
      state.recoveredAt = nil
      if state.retryBudgetExhausted {
        // 迟到恢复不会补充重试额度。同一路再次停摆时直接开一段新的
        // interruption 并回到 givenUp，绝不派新的物理 rebuild。
        enterGivenUp(
          for: leg,
          state: &state,
          stalledSince: faultAt,
          isRepeatedInterruption: true
        )
        legWatchStates[leg] = state
        return
      }
      state.attempts = 0
      state.nextRetryAt = now
      legHealth[leg] = .stalled(since: faultAt, attempts: 0, cause: state.cause)
      if leg == .systemAudio { clearSystemAudioQuietNotice() }
      appendCaptureDiagnostic(
        event: "audioLeg.stalled",
        leg: leg,
        outcome: "stalled",
        category: state.cause == .runtimeError ? "runtimeError" : "noFrameProgress"
      )
      if state.cause == .runtimeError {
        logger.error("\(leg.displayName, privacy: .public)采集报告运行错误，准备自动重建")
      } else {
        logger.error(
          "\(leg.displayName, privacy: .public)采集停摆：capturedFrames 连续 \(Int(self.healthPolicy.stallThreshold), privacy: .public) 秒以上无增长，准备自动重建"
        )
      }
    }

    if let nextRetryAt = state.nextRetryAt,
      now >= nextRetryAt,
      state.attempts < healthPolicy.maximumAttempts,
      let stalledSince = state.stalledSince
    {
      // 上一次的物理重建还没回来:**不派第二个**(所有权与互斥不变,采样循环立刻
      // 返回,另一路照常被采样),但这一次尝试照常计入额度。
      //
      // 原先这里把额度也一起让出去,于是一次永不返回的重建会把该路永久钉在
      // `.stalled(attempts: 1)`,横幅一直说「第 1 次自动重建…」,永远走不到 givenUp
      // (#57 review 5120183969 记为已知限制)。物理重建卡死是**这一路已经没救了**的
      // 证据,不是「还没轮到重试」:额度照常推进,打完按既有事件进 givenUp,
      // 用户可见状态因此有界收敛。派不出去的这次不写成一次物理重建(独立 outcome)。
      if legRebuildTasks[leg] != nil {
        state.attempts += 1
        let skippedAttempt = state.attempts
        state.nextRetryAt =
          skippedAttempt < healthPolicy.maximumAttempts
          ? now.addingTimeInterval(healthPolicy.retryDelays[skippedAttempt])
          : nil
        legHealth[leg] = .stalled(
          since: state.runtimeErrorAt ?? stalledSince, attempts: skippedAttempt, cause: state.cause)
        legWatchStates[leg] = state
        appendCaptureDiagnostic(
          event: "audioLeg.rebuild",
          leg: leg,
          outcome: "stillInFlight",
          category: "rebuildStillInFlight",
          attempt: skippedAttempt, sourceOutput: sourceOutput, capturedFrames: frames
        )
        logger.error(
          "\(leg.displayName, privacy: .public)第 \(skippedAttempt, privacy: .public)/\(self.healthPolicy.maximumAttempts, privacy: .public) 次重建未派出：上一次重建仍未返回，本次按失败计入尝试额度"
        )
        return
      }
      state.attempts += 1
      let attempt = state.attempts
      // 下一次尝试锚在**本次尝试开始**,不是「重建返回」。重建返回可能被采集队列
      // 拖到任意久(事故里 67/78/78 分钟),拿它当锚点等于把节奏交给故障本身。
      let attemptStartedAt = now
      // Install the mic deadline before awaiting: a late waiter has no state-writing tail.
      state.nextRetryAt =
        leg == .microphone && attempt < healthPolicy.maximumAttempts
        ? attemptStartedAt.addingTimeInterval(healthPolicy.retryDelays[attempt]) : nil
      legHealth[leg] = .stalled(
        since: state.runtimeErrorAt ?? stalledSince, attempts: attempt, cause: state.cause)
      legWatchStates[leg] = state
      logger.notice(
        "\(leg.displayName, privacy: .public)第 \(attempt, privacy: .public)/\(self.healthPolicy.maximumAttempts, privacy: .public) 次自动重建采集管线…"
      )
      let rebuildOutcome = await rebuildCapture(
        for: leg,
        timeout: healthPolicy.rebuildTimeout,
        trigger: .watchdog
      )
      switch rebuildOutcome {
      case .completed(.success):
        appendCaptureDiagnostic(
          event: "audioLeg.rebuild",
          leg: leg,
          outcome: "requested",
          attempt: attempt, sourceOutput: sourceOutput, capturedFrames: frames
        )
        logger.notice(
          "\(leg.displayName, privacy: .public)第 \(attempt, privacy: .public) 次重建完成，等待帧恢复"
        )
      case .completed(.failure(let error)):
        appendCaptureDiagnostic(
          event: "audioLeg.rebuild",
          leg: leg,
          outcome: "failure",
          category: DiagnosticSanitizer.category(for: error),
          attempt: attempt,
          error: error, sourceOutput: sourceOutput, capturedFrames: frames
        )
        logger.error(
          "\(leg.displayName, privacy: .public)第 \(attempt, privacy: .public) 次重建失败：\(error.localizedDescription, privacy: .public)"
        )
      case .timedOut:
        appendCaptureDiagnostic(
          event: "audioLeg.rebuild",
          leg: leg,
          outcome: "timeout",
          category: "rebuildTimeout",
          attempt: attempt,
          latencyMs: Int(healthPolicy.rebuildTimeout * 1_000),
          sourceOutput: sourceOutput, capturedFrames: frames
        )
        logger.error(
          "\(leg.displayName, privacy: .public)第 \(attempt, privacy: .public) 次重建 \(Int(self.healthPolicy.rebuildTimeout), privacy: .public) 秒未返回，不再等它；监测继续按节奏推进"
        )
      case .cancelled:
        return
      }
      if leg == .microphone { return }
      // await 期间监测循环不重入(单任务串行),但状态可能被新一场 start 重建;重取。
      guard var latest = legWatchStates[leg], latest.stalledSince != nil,
        !latest.isGivenUp
      else {
        return
      }
      if attempt < healthPolicy.maximumAttempts {
        latest.nextRetryAt = attemptStartedAt.addingTimeInterval(
          healthPolicy.retryDelays[attempt]
        )
      }
      legWatchStates[leg] = latest
      return
    }

    // 3 次尝试打完、最后一轮观察窗(一个采样周期)仍无推进 → 放弃并保持提示。
    if state.attempts >= healthPolicy.maximumAttempts, state.nextRetryAt == nil,
      let stalledSince = state.stalledSince
    {
      enterGivenUp(
        for: leg,
        state: &state,
        stalledSince: stalledSince,
        isRepeatedInterruption: false
      )
      legWatchStates[leg] = state
      return
    }
    legWatchStates[leg] = state
  }

  private func enterGivenUp(
    for leg: CaptureLeg,
    state: inout LegWatchState,
    stalledSince: Date,
    isRepeatedInterruption: Bool
  ) {
    state.isGivenUp = true
    state.retryBudgetExhausted = true
    state.nextRetryAt = nil
    state.recoveredAt = nil
    // 会议时刻扣掉睡眠暂停。继续后一路起不来:中断起点取这一路暂停前最后出帧的会议时刻
    // (跨多次暂停保留),不取最后一次继续的接缝;没有暂停时照旧是停摆起点。
    let lastGoodSeconds = state.lastGoodSecondsAcrossPause ?? meetingElapsed(at: stalledSince)
    beginCaptureInterruption(for: leg, lastGoodSeconds: lastGoodSeconds)
    let noticeSeconds = state.runtimeErrorAt.map { meetingElapsed(at: $0) } ?? lastGoodSeconds
    legHealth[leg] = .givenUp(lastGoodSecondsIntoMeeting: noticeSeconds, cause: state.cause)
    appendCaptureDiagnostic(
      event: "audioLeg.givenUp",
      leg: leg,
      outcome: "givenUp",
      category: isRepeatedInterruption
        ? "rebuildBudgetAlreadyExhausted" : "rebuildExhausted",
      attempt: state.attempts
    )
    let timecode =
      CaptureLegFailure.timecode(secondsIntoMeeting: lastGoodSeconds) ?? "未知时刻"
    if state.cause == .runtimeError {
      logger.error("\(leg.displayName, privacy: .public)采集运行错误仍未确认恢复，本场自动重建额度已耗尽")
    } else if isRepeatedInterruption {
      logger.error(
        "\(leg.displayName, privacy: .public)自 \(timecode, privacy: .public) 起再次停摆；本场自动重建额度已耗尽，不再发起新的重建"
      )
    } else {
      logger.error(
        "\(leg.displayName, privacy: .public)自动重建 \(self.healthPolicy.maximumAttempts, privacy: .public) 次未成功，停止重试；已保留 \(timecode, privacy: .public) 前的内容，另一路不受影响"
      )
    }
  }

  private func beginCaptureInterruption(
    for leg: CaptureLeg,
    lastGoodSeconds: Double
  ) {
    let persistedLeg = Self.persistedLeg(for: leg)
    guard
      !captureInterruptions.contains(where: {
        $0.leg == persistedLeg && $0.isOpen
      })
    else {
      return
    }
    captureInterruptions.append(
      CaptureInterruption(
        leg: persistedLeg,
        lastGoodSecondsIntoMeeting: lastGoodSeconds
      )
    )
  }

  private func closeCaptureInterruption(for leg: CaptureLeg, recoveredAt: Date) {
    let persistedLeg = Self.persistedLeg(for: leg)
    guard
      let index = captureInterruptions.lastIndex(where: {
        $0.leg == persistedLeg && $0.isOpen
      })
    else {
      return
    }
    let recoveredSeconds = meetingElapsed(at: recoveredAt)
    captureInterruptions[index].recoveredSecondsIntoMeeting = max(
      captureInterruptions[index].lastGoodSecondsIntoMeeting,
      recoveredSeconds
    )
  }

  private nonisolated static func persistedLeg(
    for leg: CaptureLeg
  ) -> CaptureLegFailure.Leg {
    switch leg {
    case .microphone: return .microphone
    case .systemAudio: return .systemAudio
    }
  }

  private func capturedFrames(for leg: CaptureLeg) -> UInt64 {
    switch leg {
    case .microphone:
      return microphoneCapture.captureLossStats.capturedFrames
    case .systemAudio:
      return systemAudioCapture.captureLossStats.capturedFrames
    }
  }

  /// 有界重建。在飞的重建**不取消**——取消停不下已经进 HAL 的调用,只会让所有权
  /// 更模糊;超时只是让**采样循环**不再替它等着,回去按节奏采样另一路。
  /// 重建本身的所有权登记在 `legRebuildTasks`:同一路不会有第二个物理重建
  /// (调用点先查),`stop()` 也要等它收敛后才拆采集(`stopCaptureLeg`)。
  /// 形状与 `startMicrophoneWithTimeout` 同源(非结构化 Task + 流 vs 睡眠竞速)。
  /// `trigger` 只对系统声路有意义(按 App 录制时重新读家族的账本 `category`)。
  private func rebuildCapture(
    for leg: CaptureLeg,
    timeout: TimeInterval,
    trigger: SystemAudioRebuildTrigger
  ) async -> CaptureRebuildOutcome {
    let (stream, signal) = AsyncStream<CaptureRebuildOutcome>.makeStream()
    let microphoneCapture = self.microphoneCapture
    let systemAudioCapture = self.systemAudioCapture
    let operation: MicrophoneOperation?
    if leg == .microphone {
      guard let target = desiredMicrophoneTarget, let epoch = sessionEpochHostTime else {
        return .completed(.failure(AudioCaptureError.microphoneUnavailable("麦克风目标尚未就绪")))
      }
      operation = reserveMicrophoneOperation(target: target, epoch: epoch)
    } else {
      operation = nil
    }
    let token = UUID()
    let generation = recordingGeneration
    let pendingSystemInputFailureAt =
      leg == .systemAudio && trigger == .watchdog ? systemAudioCapture.pendingInputFailureAt : nil
    let rebuildTask = Task { @MainActor [weak self] in
      let outcome: CaptureRebuildOutcome
      do {
        if let operation {
          let binding = try await microphoneCapture.rebuild(target: operation.target)
          self?.finishMicrophoneOperation(operation, result: .success(binding))
        } else if let self {
          try await self.rebuildSystemAudioLeg(trigger: trigger, generation: generation)
          // A successful replacement may legitimately receive no frames until the app resumes output.
          if let pendingSystemInputFailureAt, generation == self.recordingGeneration,
            self.currentSourceOutput(at: Date()) == .idle
          {
            systemAudioCapture.acknowledgeInputFailure(at: pendingSystemInputFailureAt)
          }
        } else {
          try await systemAudioCapture.rebuild()
        }
        outcome = .completed(.success(()))
      } catch {
        if let operation { self?.finishMicrophoneOperation(operation, result: .failure(error)) }
        outcome = .completed(.failure(error))
      }
      if leg == .systemAudio { self?.releaseRebuildRegistration(leg, token: token) }
      signal.yield(outcome)
      signal.finish()
    }
    legRebuildTasks[leg] = rebuildTask
    if leg == .systemAudio { legRebuildTokens[leg] = token }
    defer {
      // 超时路径故意**不**取消 rebuildTask:见方法注释。这里只收口信号流。
      signal.finish()
    }

    let timeoutNanoseconds = UInt64(max(0, timeout) * 1_000_000_000)
    let outcome = await withTaskGroup(
      of: CaptureRebuildOutcome.self,
      returning: CaptureRebuildOutcome.self
    ) { group in
      group.addTask {
        for await outcome in stream {
          return outcome
        }
        return .cancelled
      }
      group.addTask {
        do {
          try await Task.sleep(nanoseconds: timeoutNanoseconds)
        } catch {
          return .cancelled
        }
        return .timedOut
      }
      let first = await group.next() ?? .cancelled
      group.cancelAll()
      return first
    }
    if leg == .microphone { await verificationMicrophoneWaiter?() }
    return outcome
  }

  private func appendCaptureDiagnostic(
    event: String,
    leg: CaptureLeg,
    outcome: String,
    category: String? = nil,
    attempt: Int? = nil,
    latencyMs: Int? = nil,
    error: Error? = nil,
    sourceOutput: SystemAudioSourceOutput? = nil,
    capturedFrames: UInt64? = nil
  ) {
    diagnosticLedger.append(
      event: event,
      // 派不出去的那次尝试同样是取证素材,落 error 级(info 不落盘)。
      severity: outcome == "failure" || outcome == "givenUp"
        || outcome == "stillInFlight" ? .error : .notice,
      source: "RecordingSession",
      fields: DiagnosticEventFields(
        family: "audio",
        operation: "captureLeg",
        role: leg.rawValue,
        purpose: "recording",
        origin: "audioHealth",
        meetingHash: currentRecord.map {
          MeetingDiagnosticsPackageExporter.meetingHash(for: $0.metadata.id)
        },
        attempt: attempt,
        outcome: outcome,
        category: category,
        latencyMs: latencyMs,
        errorSummary: error.map { DiagnosticSanitizer.summary($0.localizedDescription) },
        sourceOutput: sourceOutput,
        capturedFrames: capturedFrames
      )
    )
  }

  /// 会中只说这一路是否中断、正在恢复或已经恢复。具体缺口由会后结果给出。
  public nonisolated static func makeLegHealthNotice(
    leg: CaptureLeg,
    health: CaptureLegHealth,
    startedAt _: Date
  ) -> String? {
    let name = CaptureGapSummary.shortLegName(Self.persistedLeg(for: leg))
    switch health {
    case .healthy:
      return nil
    case .stalled:
      return "\(name)采集中断，正在恢复。"
    case .recovered:
      return "\(name)录制已恢复。"
    case .givenUp:
      return "\(name)录制未能恢复。"
    }
  }

  private func cleanUpCaptures(waitForMicrophone: Bool = true) async {
    if waitForMicrophone {
      do {
        try await microphoneCapture.stop()
      } catch {
        logger.warning("启动失败后的麦克风清理失败：\(error.localizedDescription, privacy: .public)")
      }
    }

    do {
      try await systemAudioCapture.stop()
    } catch {
      logger.warning("启动失败后的系统音频清理失败：\(error.localizedDescription, privacy: .public)")
    }
  }

  /// 真正的 start 放在独立任务；TaskGroup 只竞速可取消的结果信号与时钟。
  /// 若把 start 本身放进 group，离开 group 时仍会等待不响应取消的
  /// AVCaptureSession.startRunning，timeout 看似触发却依旧卡死。
  private func startMicrophoneWithTimeout(
    outputURL: URL,
    sessionEpochHostTime: UInt64,
    bufferHandler: AudioPCMBufferHandler?,
    onStartStage: MicrophoneStartStageObserver?
  ) async throws {
    let (stream, signal) = AsyncStream<MicrophoneStartOutcome>.makeStream()
    let microphoneCapture = self.microphoneCapture
    guard let target = desiredMicrophoneTarget else {
      throw AudioCaptureError.microphoneUnavailable("麦克风目标尚未就绪")
    }
    let operation = reserveMicrophoneOperation(target: target, epoch: sessionEpochHostTime)
    let startTask = Task { @MainActor [weak self] in
      do {
        let binding = try await microphoneCapture.start(
          target: target,
          outputURL: outputURL,
          sessionEpochHostTime: sessionEpochHostTime,
          bufferHandler: bufferHandler,
          onStartStage: onStartStage
        )
        self?.finishMicrophoneOperation(operation, result: .success(binding))
        signal.yield(.completed(.success(())))
      } catch {
        self?.finishMicrophoneOperation(operation, result: .failure(error))
        signal.yield(.completed(.failure(error)))
      }
      signal.finish()
    }
    legRebuildTasks[.microphone] = startTask
    defer { signal.finish() }

    let timeoutNanoseconds = UInt64(
      max(0, healthPolicy.microphoneStartTimeout) * 1_000_000_000
    )
    let outcome = await withTaskGroup(
      of: MicrophoneStartOutcome.self,
      returning: MicrophoneStartOutcome.self
    ) { group in
      group.addTask {
        for await outcome in stream {
          return outcome
        }
        return .cancelled
      }
      group.addTask {
        do {
          try await Task.sleep(nanoseconds: timeoutNanoseconds)
        } catch {
          return .cancelled
        }
        return .timedOut
      }
      let first = await group.next() ?? .cancelled
      group.cancelAll()
      return first
    }

    switch outcome {
    case .completed(.success):
      return
    case .completed(.failure(let error)):
      throw error
    case .timedOut:
      microphoneCapture.cancelPendingStart()
      throw MicrophoneStartTimedOut()
    case .cancelled:
      throw CancellationError()
    }
  }

  private func startTranscription(
    language: MeetingLanguage,
    providers: [RoleProviderBinding],
    record: MeetingRecord
  ) async {
    do {
      let writer = try LiveTranscriptWriter(
        fileURL: record.paths.liveTranscript, meetingID: record.metadata.id
      )
      liveTranscriptWriter = writer

      guard
        let binding = providers.first(where: {
          $0.role == .liveTranscriber
        })
      else {
        return
      }

      let isQwen = binding.providerID == LocalModelKnownIDs.qwenProvider
      let (engine, observations) = try makeLiveEngine(providerID: binding.providerID)
      try await engine.start(language: language)
      liveTranscriberProviderID = binding.providerID
      if liveProPlan == .standardNeedsRepair, isQwen {
        liveEngineNotice = .standardNeedsRepair
      }
      liveEngineSlot = LiveTranscriberSlot(engine)
      installLiveEngine(engine, observations: observations, writer: writer)
    } catch {
      inMeetingFailures.note(.liveTranscriber)
      issue = RecordingSessionIssue(
        title: "本地速记不可用",
        message: "\(error.localizedDescription)\n\n双路录音仍会继续保存。",
        settingsDestination: nil
      )
      logger.error("本地速记启动失败：\(error.localizedDescription, privacy: .public)")
    }
  }

  /// 按本场开会时定的 Pro 计划建会中引擎(开录与暂停后继续同一个绑定、同一种建法)。
  /// 观察流按需建立,必须在引擎开始解码前取得。
  private func makeLiveEngine(
    providerID: String
  ) throws -> (any TranscriberEngine, AsyncStream<LiveDecodeObservation>?) {
    let engine: any TranscriberEngine
    if case .pro(let modelURL) = liveProPlan, providerID == LocalModelKnownIDs.qwenProvider {
      engine = try proTranscriberFactory(providerID, modelURL)
    } else {
      engine = try transcriberFactory(providerID)
    }
    return (engine, (engine as? any LiveDecodeObservationProviding)?.decodeObservations)
  }

  /// 接上一个已经 start 的引擎:两路回调改送它,结果与事件各起一个任务。
  private func installLiveEngine(
    _ engine: any TranscriberEngine,
    observations: AsyncStream<LiveDecodeObservation>?,
    writer: LiveTranscriptWriter
  ) {
    transcriberEngine = engine
    liveEngineSlot?.replace(with: engine)
    if let events = (engine as? any LiveEngineEventProviding)?.engineEvents {
      // 引擎 stop 结束事件流,任务随之结束;retireLiveEngine 等它收尾。
      liveEngineEventsTask = Task { [weak self] in
        for await event in events {
          self?.receive(event)
        }
      }
    }
    guard let observations else {
      transcriberResultsTask = Task { [weak self] in
        var firstError: Error?
        for await segment in engine.results {
          if Self.isLikelyNoiseHallucination(segment) {
            continue
          }
          do {
            try await writer.append(segment)
          } catch {
            firstError = firstError ?? error
          }
          self?.receive(segment)
        }
        return firstError
      }
      return
    }
    // 同一个结果任务改读观察流:segment 仍按「幻听过滤 → 写盘 → receive」处理。
    // 接收边界:观察过滤后立即发布,再等写盘;点名提醒的资格按这里收到的时刻判定,
    // 写盘挂起期间切换提醒开关不会让已收到的观察获得新资格。没有 segment 的观察只经同一过滤规则,
    // 不写盘也不进 liveSegments。
    transcriberResultsTask = Task { [weak self] in
      var firstError: Error?
      for await observation in observations {
        if let segment = observation.emittedSegment {
          if Self.isLikelyNoiseHallucination(segment) {
            continue
          }
          self?.liveDecodeObservationSubject.send(observation)
          do {
            try await writer.append(segment)
          } catch {
            firstError = firstError ?? error
          }
          self?.receive(segment)
        } else if !Self.isLikelyNoiseHallucination(Self.screeningSegment(for: observation)) {
          self?.liveDecodeObservationSubject.send(observation)
        }
      }
      return firstError
    }
  }

  /// 该路已接纳音频的末端,与观察的 `decodedRange` 同一时钟;作为重新开启检测的屏障。
  /// 麦克风包含 stage 中尚未送入引擎的音频;没有观察型引擎或尚未接纳音频时为 nil。
  public func liveDecodeInputAudioEnd(for source: AudioSource) -> TimeInterval? {
    guard let engine = transcriberEngine as? any LiveDecodeObservationProviding else { return nil }
    let fedEnd = engine.inputAudioEnd(for: source)
    guard source == .me, let admittedEnd = liveEchoCancellationStage?.microphoneInputAudioEnd else {
      return fedEnd
    }
    return max(fedEnd ?? admittedEnd, admittedEnd)
  }

  public func liveEchoCancellationStatistics() async -> LiveEchoCancellationStatistics? {
    if let stage = liveEchoCancellationStage { return await stage.statistics() }
    return finalLiveEchoCancellationStatistics
  }

  @_spi(Verification) public var liveCaptureLossStats: MeetingCaptureLossStats { captureLossStats }

  /// 会话或两路采集回调是否还持有会中速记引擎(暂停中释放后应为 false)。
  @_spi(Verification) public var liveEngineLoaded: Bool {
    transcriberEngine != nil || liveEngineSlot?.current != nil
  }

  /// 幻听过滤只看 isFinal、text 与 source;没有 segment 的观察按同一规则筛,不另立口径。
  private nonisolated static func screeningSegment(
    for observation: LiveDecodeObservation
  ) -> TranscriptSegment {
    TranscriptSegment(
      t0: observation.decodedRange.lowerBound,
      t1: observation.decodedRange.upperBound,
      text: observation.text,
      isFinal: observation.kind == .final,
      source: observation.source
    )
  }

  /// 散会收尾:AEC 排空并取统计,停当前引擎(暂停中已释放就没有引擎可停),把整场累计的引擎记录
  /// 与统计定下来,最后收尾实时转写文件。
  private func stopTranscription() async -> Error? {
    // 暂停中释放或继续时重新加载还在飞:先等它落定,引擎只由这里或它们之一停一次。
    await liveEngineReleaseTask?.value
    _ = await liveEngineReloadTask?.value
    // Every capture cleanup/stop path converges here. Producers have drained before
    // this barrier; keep the engine and result writer alive while held audio is fed.
    if let stage = liveEchoCancellationStage {
      await stage.flush()
      finalLiveEchoCancellationStatistics = await stage.statistics()
      liveEchoCancellationStage = nil
    }
    let writer = liveTranscriptWriter
    liveTranscriptWriter = nil
    var firstError = retiredLiveEngineError
    retiredLiveEngineError = nil
    let hadEngine = transcriberEngine != nil
    let retireError = await retireLiveEngine()
    firstError = firstError ?? retireError
    liveEngineSlot = nil
    if let providerID = liveTranscriberProviderID {
      // 引擎排空(stop 返回)的时刻在 retireLiveEngine 里取;散会写进 meeting.json 与诊断账本。
      // 暂停中已释放的,引擎早已排空,这一刻即排空。
      if !hadEngine { liveEngineDrainedAt = Date() }
      finalLiveEngineReport = liveEngineReport
      finalLiveTranscriberRecord = LiveTranscriberRecord(
        providerID: providerID, report: liveEngineReport)
    }
    do {
      try await writer?.finish()
    } catch {
      firstError = firstError ?? error
    }
    return firstError
  }

  /// 停当前引擎并把它并入整场:先让 AEC 里压着的麦克风音频进引擎,再停引擎(停时把最后半句定稿),
  /// 等事件与结果任务收完(结果写进实时转写),报告与统计按整场累计。实时转写文件不收尾。
  /// 返回结果任务里第一个写盘错误。没有引擎时什么都不做。
  private func retireLiveEngine() async -> Error? {
    if let stage = liveEchoCancellationStage { await stage.flush() }
    guard let engine = transcriberEngine else { return nil }
    let resultsTask = transcriberResultsTask
    let eventsTask = liveEngineEventsTask
    transcriberEngine = nil
    transcriberResultsTask = nil
    liveEngineEventsTask = nil
    liveEngineSlot?.replace(with: nil)

    await engine.stop()
    liveEngineDrainedAt = Date()
    await eventsTask?.value
    if let report = (engine as? any TranscriberLiveEngineReporting)?.liveEngineReport {
      liveEngineReport = Self.mergedLiveEngineReport(liveEngineReport, report)
    }
    if let statsProvider = engine as? any TranscriberASRAnchorGapFramesProviding {
      for source in AudioSource.allCases {
        transcriberASRAnchorGapFrames[source, default: 0] += statsProvider.asrAnchorGapFrames(
          for: source)
      }
    }
    if let statsProvider = engine as? any TranscriberLiveEmissionStatsProviding {
      for source in AudioSource.allCases {
        let stats = statsProvider.liveEmissionStats(for: source)
        var total = transcriberLiveEmissionStats[source] ?? LiveEmissionStats()
        total.partialsEmitted += stats.partialsEmitted
        total.partialsSkipped += stats.partialsSkipped
        total.finalsEmitted += stats.finalsEmitted
        transcriberLiveEmissionStats[source] = total
      }
    }
    return await resultsTask?.value
  }

  /// 整场的会中引擎报告:第一个引擎的为准(模型、设备、Pro 加载与接手用时都是「开录后」的口径),
  /// 它缺的项取后来的引擎;任何一个改用过标准识别,整场就算改用过。
  nonisolated static func mergedLiveEngineReport(
    _ earlier: TranscriberLiveEngineReport?, _ later: TranscriberLiveEngineReport
  ) -> TranscriberLiveEngineReport {
    guard let earlier else { return later }
    return TranscriberLiveEngineReport(
      modelAssetID: earlier.modelAssetID,
      fellBack: earlier.fellBack || later.fellBack,
      fallbackCallIndex: earlier.fallbackCallIndex ?? later.fallbackCallIndex,
      deviceName: earlier.deviceName ?? later.deviceName,
      deviceDescription: earlier.deviceDescription ?? later.deviceDescription,
      hasTensor: earlier.hasTensor ?? later.hasTensor,
      requestedThreads: earlier.requestedThreads ?? later.requestedThreads,
      proLoadSeconds: earlier.proLoadSeconds ?? later.proLoadSeconds,
      proWarmupSeconds: earlier.proWarmupSeconds ?? later.proWarmupSeconds,
      proReadyAfterSeconds: earlier.proReadyAfterSeconds ?? later.proReadyAfterSeconds
    )
  }

  /// 会中改用标准识别:提示只置一次;散会途中(引擎排空时)才到的不再亮出来,记录照样从报告里取。
  private func receive(_ event: LiveEngineEvent) {
    switch event {
    case .fellBackToStandard(let callIndex, _):
      logger.notice("会中速记已改用标准识别(第 \(callIndex, privacy: .public) 次 GPU 调用)")
      guard phase == .recording, liveEngineNotice == nil else { return }
      liveEngineNotice = .fellBackToStandard
    }
  }

  private func receive(_ segment: TranscriptSegment) {
    if segment.isFinal {
      liveSegments.removeAll {
        !$0.isFinal
          && $0.source == segment.source
          && Self.overlaps($0, segment)
      }
    } else {
      liveSegments.removeAll {
        !$0.isFinal && $0.source == segment.source
      }
    }

    liveSegments.append(segment)
    liveSegments.sort {
      if $0.t0 != $1.t0 {
        return $0.t0 < $1.t0
      }
      return $0.source.rawValue < $1.source.rawValue
    }
    refreshSpeakerLabels()
  }

  /// 验证用：会中让分离旁路按失败收场（取消后台任务），走和加载、推理、写盘失败同一条收尾路径。
  @_spi(Verification) public func failSpeakerDiarizationForVerification() {
    speakerStage?.cancel()
  }

  /// 失败前定稿的编号立即落盘，结束时 close 再照常写一次。
  private func keepFinalSpeakerLabels(afterFailureOf speakers: SpeakerDiarizationStage) async {
    abandonSpeakerLabels()
    await speakers.keep(numbers: speakerLabeler.numbering.table, finalLabels: speakerLabeler.finalLabels)
  }

  private func abandonSpeakerLabels() {
    voiceprintSession?.finish()
    voiceprintSession = nil
    liveVoiceprintNames = [:]
    speakerTimeline = nil
    if speakerLabeler.abandonProvisional() {
      liveSpeakerLabels = speakerLabeler.labels
    }
  }

  /// 新句子或新时间线到了就补判。新编号同步交给旁路，之后的限频写和最终文件都带上。
  private func refreshSpeakerLabels() {
    guard speakerStage != nil else { return }
    let numbers = speakerLabeler.numbering
    let recorded = speakerLabeler.finalLabels.count
    if speakerLabeler.refresh(segments: liveSegments, timeline: speakerTimeline) {
      liveSpeakerLabels = speakerLabeler.labels
    }
    if speakerLabeler.numbering != numbers {
      speakerStage?.record(numbers: speakerLabeler.numbering.table)
    }
    if speakerLabeler.finalLabels.count > recorded {
      speakerStage?.record(finalLabels: Array(speakerLabeler.finalLabels[recorded...]))
    }
  }

  private static func overlaps(
    _ lhs: TranscriptSegment,
    _ rhs: TranscriptSegment
  ) -> Bool {
    lhs.t0 <= rhs.t1 && rhs.t0 <= lhs.t1
  }

  /// VAD 后的幻听保险层(2026-07-31 两轮实测):①对方声道舒适噪声曾幻听孤字;
  /// ②「我」声道纯零母带曾在旧定长切片下每 10 秒幻听「我.」×132。
  /// VAD 是当前主防线,这里只拦已经漏到结果侧的已知退化形态。
  /// 「我」侧只拦**退化形态**(单独的「我」/同字重复)——「嗯」「对」这类真实短应答
  /// 在「我」侧是有效表态,不拦;对方侧维持完整停用词表。母带录音不受影响。
  public nonisolated static func isLikelyNoiseHallucination(
    _ segment: TranscriptSegment
  ) -> Bool {
    guard segment.isFinal else {
      return false
    }
    let normalized = segment.text
      .lowercased()
      .filter { $0.isLetter || $0.isNumber }
    guard normalized.count <= 2 else {
      return false
    }
    if normalized.isEmpty {
      return true
    }
    if segment.source == .me {
      // 只拦实测出现过的退化形态(纯零母带下的「我.」):「嗯」「对」是真实表态。
      return normalized == "我" || normalized == "我我"
    }
    let stoplist: Set<String> = [
      "我", "嗯", "啊", "哦", "呃", "哈", "诶", "是", "对",
      "uh", "um", "mm", "ah", "oh", "eh", "so", "the", "you",
    ]
    return stoplist.contains(normalized) || Set(normalized).count == 1
  }

  /// 麦克风持续静音看门狗的累计器。纯零(RMS < 5e-5)只有数字静音才会出现——
  /// 正常房间的底噪都高于它;连续 30 秒纯零≈麦克风被通话应用(微信/腾讯会议等)独占
  /// (微信实战:22 分钟零母带,用户散会才发现自己整场没被录进去)。
  ///
  /// 2026-10-20:跨过阈值不再直接弹提示,先交给会话层自愈一次(见
  /// `RecordingSession.recoverSilentMicrophone`)。**每段连续静音只报一次**:
  /// 有信号后 `hasFired` 复位,下一次被抢占仍能再报——一场会里换麦/被抢占可能多次,
  /// 原来的终身一次会让第二次静音彻底静默。
  public final class SilenceWatchdogBox: @unchecked Sendable {
    private let lock = NSLock()
    private let thresholdSeconds: TimeInterval
    private var silentSeconds: Double = 0
    private var hasFired = false
    /// 最近一次收到非零信号的心跳时刻;重建后据此判断「声音有没有回来」。
    private var lastSignalUptime: TimeInterval = 0

    public init(thresholdSeconds: TimeInterval = 30) {
      self.thresholdSeconds = thresholdSeconds
    }

    fileprivate struct Event: Sendable {
      let revision: UInt64
      let silent: Bool
      let uptime: TimeInterval
    }
    private var revision: UInt64 = 0

    // 同场换麦仍沿用会议时间轴，只有下一次单麦继续才更新下界。
    private var minimumCaptureTime: TimeInterval?

    fileprivate func beginInput(waitingForSignal: Bool, resumedAt: TimeInterval? = nil) {
      lock.withLock {
        if let resumedAt { minimumCaptureTime = resumedAt }
        revision &+= 1
        silentSeconds = 0
        lastSignalUptime = 0
        hasFired = waitingForSignal
      }
    }

    fileprivate func isCurrent(_ event: Event) -> Bool {
      lock.withLock { event.revision == revision }
    }

    fileprivate func observe(rms: Float, seconds: Double, at captureTime: TimeInterval) -> Event? {
      lock.lock()
      defer { lock.unlock() }
      if let minimumCaptureTime, captureTime < minimumCaptureTime { return nil }
      if rms >= 0.000_05 {
        silentSeconds = 0
        lastSignalUptime = ProcessInfo.processInfo.systemUptime
        guard hasFired else { return nil }
        hasFired = false
      } else {
        silentSeconds += seconds
        guard silentSeconds >= thresholdSeconds, !hasFired else { return nil }
        hasFired = true
      }
      revision &+= 1
      return Event(revision: revision, silent: hasFired, uptime: ProcessInfo.processInfo.systemUptime)
    }

    public func trackSilence(rms: Float, seconds: Double) -> Bool {
      observe(rms: rms, seconds: seconds, at: 0)?.silent == true
    }

    /// 旧名保留:语义与 `trackSilence` 相同。
    public func track(rms: Float, seconds: Double) -> Bool {
      trackSilence(rms: rms, seconds: seconds)
    }

    /// `since` 之后是否真的收到过非零信号。
    public func hasSignal(since uptime: TimeInterval) -> Bool {
      lock.lock()
      defer { lock.unlock() }
      return lastSignalUptime >= uptime
    }
  }

  /// RMS → 0~1 电平:-50dBFS 以下视为 0,0dBFS 为 1,线性映射。
  public nonisolated static func normalizedLevel(rms: Float) -> Float {
    guard rms > 0 else { return 0 }
    let decibels = 20 * log10(rms)
    return max(0, min(1, (decibels + 50) / 50))
  }

  /// 电平发布节流(≤10Hz):采集线程只做一次时间比较,不给音频路加负担。
  final class LevelPublishThrottleBox: @unchecked Sendable {
    private let lock = NSLock()
    private var lastPublishUptime: TimeInterval = 0

    func shouldPublish(minimumInterval: TimeInterval = 0.1) -> Bool {
      let now = ProcessInfo.processInfo.systemUptime
      lock.lock()
      defer { lock.unlock() }
      guard now - lastPublishUptime >= minimumInterval else {
        return false
      }
      lastPublishUptime = now
      return true
    }
  }

  public nonisolated static func bufferRMS(_ buffer: AVAudioPCMBuffer) -> Float {
    guard
      let channelData = buffer.floatChannelData,
      buffer.frameLength > 0
    else {
      return 0
    }
    let frames = Int(buffer.frameLength)
    let channels = Int(buffer.format.channelCount)
    var sum: Float = 0
    if buffer.format.isInterleaved {
      for index in 0..<(frames * channels) {
        let value = channelData[0][index]
        sum += value * value
      }
    } else {
      for channel in 0..<channels {
        let samples = channelData[channel]
        for index in 0..<frames {
          let value = samples[index]
          sum += value * value
        }
      }
    }
    let total = frames * channels
    return total > 0 ? (sum / Float(total)).squareRoot() : 0
  }

  private static func makeTranscriptionHandler(
    slot: LiveTranscriberSlot?,
    source: AudioSource,
    logger: Logger,
    delivery: RecordingTranscriptionDelivery
  ) -> AudioPCMBufferHandler? {
    guard let slot else {
      return nil
    }
    return { buffer, captureTime in
      // 暂停中引擎已释放(门关着,正常不会有音频到这里),或继续时重新加载失败:没被速记接收。
      guard let engine = slot.current else {
        delivery.rejected(buffer, source: source)
        return
      }
      do {
        try engine.feed(buffer, source: source, at: captureTime)
        delivery.fed(buffer, source: source)
      } catch {
        delivery.rejected(buffer, source: source)
        logger.error(
          "\(source.rawValue, privacy: .public) 速记输入失败：\(error.localizedDescription, privacy: .public)"
        )
      }
    }
  }

  private func markFailed(record: MeetingRecord) {
    do {
      currentRecord = try store.writeIfSameMeeting(record.metadata.id, at: record.paths) {
        try store.updateStatus(
          .failed,
          endedAt: Date(),
          captureLossStats: captureLossStats,
          liveEchoCancellation: finalLiveEchoCancellationStatistics,
          for: record
        )
      }
    } catch {
      logger.error("meeting.json 失败状态写入失败：\(error.localizedDescription, privacy: .public)")
    }
  }

  /// 把单路 stop 错误换算成 `CaptureLegFailure`:首错时刻来自 capture 的
  /// `firstCaptureFailure`(会中记账),经 `meetingElapsed` 得「会议第几秒」(扣掉睡眠暂停);
  /// 错误只在 stop 阶段才暴露(无会中时刻)时起点为 nil,不编造时刻。
  private func makeLegFailures(
    microphoneError: Error?,
    systemAudioError: Error?
  ) -> [CaptureLegFailure] {
    var failures: [CaptureLegFailure] = []
    if let microphoneError {
      failures.append(
        Self.makeLegFailure(
          leg: .microphone,
          error: microphoneError,
          firstFailureSeconds: microphoneCapture.firstCaptureFailure.map {
            meetingElapsed(at: $0.at)
          }
        )
      )
    }
    if let systemAudioError {
      failures.append(
        Self.makeLegFailure(
          leg: .systemAudio,
          error: systemAudioError,
          firstFailureSeconds: systemAudioCapture.firstCaptureFailure.map {
            meetingElapsed(at: $0.at)
          }
        )
      )
    }
    return failures
  }

  private static func makeLegFailure(
    leg: CaptureLegFailure.Leg,
    error: Error,
    firstFailureSeconds seconds: TimeInterval?
  ) -> CaptureLegFailure {
    let message =
      (error as? AudioCaptureError)?.errorDescription ?? error.localizedDescription
    return CaptureLegFailure(
      leg: leg,
      firstFailureSecondsIntoMeeting: seconds,
      message: message
    )
  }

  private var captureLossStats: MeetingCaptureLossStats {
    var microphone = microphoneCapture.captureLossStats
    var systemAudio = systemAudioCapture.captureLossStats
    if let delivery = transcriptionDelivery {
      let micDelivery = delivery.snapshot(.me)
      let systemDelivery = delivery.snapshot(.others)
      microphone.asrFedFrames = micDelivery.fed
      microphone.asrPendingFrames = micDelivery.pending
      microphone.asrRejectedFrames = micDelivery.rejected
      systemAudio.asrFedFrames = systemDelivery.fed
      systemAudio.asrPendingFrames = systemDelivery.pending
      systemAudio.asrRejectedFrames = systemDelivery.rejected
    }
    microphone.asrAnchorGapFrames = transcriberASRAnchorGapFrames[.me]
    systemAudio.asrAnchorGapFrames = transcriberASRAnchorGapFrames[.others]
    if let me = transcriberLiveEmissionStats[.me] {
      microphone.livePartialsEmitted = me.partialsEmitted
      microphone.livePartialsSkipped = me.partialsSkipped
      microphone.liveFinalsEmitted = me.finalsEmitted
    }
    if let others = transcriberLiveEmissionStats[.others] {
      systemAudio.livePartialsEmitted = others.partialsEmitted
      systemAudio.livePartialsSkipped = others.partialsSkipped
      systemAudio.liveFinalsEmitted = others.finalsEmitted
    }
    return MeetingCaptureLossStats(
      microphone: microphone,
      systemAudio: systemAudio
    )
  }

  private static func makeIssue(
    _ error: Error,
    action: String
  ) -> RecordingSessionIssue {
    if let captureError = error as? AudioCaptureError {
      let description = captureError.errorDescription ?? error.localizedDescription
      let message =
        if let recovery = captureError.recoverySuggestion {
          "\(description)\n\n\(recovery)"
        } else {
          description
        }
      return RecordingSessionIssue(
        title: "\(action)失败",
        message: message,
        settingsDestination: captureError.settingsDestination,
        cause: .capture
      )
    }

    // B2(2026-10-08):磁盘写满是能确认的原因,单独给办法。
    if RecordingSaveFailure.isOutOfDiskSpace(error) {
      return RecordingSessionIssue(
        title: "\(action)失败",
        message: "磁盘空间不足，录音写不进去了。\n\n清理出空间后重新开始录制；已写下的录音会保留在会议目录。",
        settingsDestination: nil,
        cause: .session
      )
    }

    if RecordingSaveFailure.isReadOnlyVolume(error) {
      return RecordingSessionIssue(
        title: "\(action)失败",
        message: RecordingSaveFailure.readOnlyVolumeMessage,
        settingsDestination: nil,
        cause: .session
      )
    }

    if error is MeetingStorageUnavailable {
      return RecordingSessionIssue(
        title: "\(action)失败",
        message: RecordingSaveFailure.storageUnavailableMessage,
        settingsDestination: nil,
        cause: .session
      )
    }

    return RecordingSessionIssue(
      title: "\(action)失败",
      message: "\(error.localizedDescription)\n\n已有可用录音片段会保留在会议目录。",
      settingsDestination: nil,
      cause: .capture
    )
  }
}

// MARK: - 相位转移与暂停不变量(agent-reliability 票 13)

extension RecordingSession {
  /// 相位只经这里改。转移不在 `RecordingPhaseTransitions` 表里时照样赋值(不改控制流),
  /// 只报 `phaseTransitionAllowed`;之后查一次暂停不变量。
  private func transition(to next: RecordingSessionPhase, reason: RecordingPhaseTransitionReason) {
    let previous = phase
    if !RecordingPhaseTransitions.isAllowed(from: previous, to: next, reason: reason) {
      InvariantViolationReporter.report(
        .phaseTransitionAllowed,
        source: "RecordingSession",
        detail:
          "from=\(previous.rawValue) to=\(next.rawValue) reason=\(reason.rawValue)",
        ledger: diagnosticLedger
      )
    }
    phase = next
    checkPauseInvariants()
  }

  /// 暂停不变量要看的当前状态。只读;协调层补上 `pauseResumesInFlight` 后用同一个纯函数查。
  public func pauseInvariantSnapshot() -> PauseStateSnapshot {
    PauseStateSnapshot(
      phase: phase,
      activePauseID: sleepPause?.id,
      pauses: sleepPauses,
      excisedHostTicks: excisedHostTicks,
      recordingGeneration: recordingGeneration
    )
  }

  /// 在相位转移点和暂停状态写入点调。违反时报告,不改任何状态。
  private func checkPauseInvariants() {
    let snapshot = pauseInvariantSnapshot()
    for invariant in PauseInvariants.violations(in: snapshot, previous: lastPauseInvariantSnapshot) {
      InvariantViolationReporter.report(
        invariant,
        source: "RecordingSession",
        detail: "phase=\(snapshot.phase.rawValue) pauses=\(snapshot.pauses.count)",
        ledger: diagnosticLedger
      )
    }
    lastPauseInvariantSnapshot = snapshot
  }
}
