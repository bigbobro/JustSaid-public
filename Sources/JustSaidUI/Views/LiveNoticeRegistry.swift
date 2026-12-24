import Foundation
import JustSaidCore

/// 会中系统提示的**唯一判定处**。
///
/// 为什么需要它:README 第 78 行要求仲裁——闲聊中与麦克风已暂停永远显示、不折叠,
/// 其余按警示 → 信息 → 中性只露第一条,其他收进「还有 N 条提示」。
/// 但今天 `MainWorkspaceView+Banners.swift` 的九个横幅各自在组件内部判显隐
/// (红线 6「显隐判断收在组件内部,调用点不加门」),**调用点根本不知道哪几条在场**,
/// 无从仲裁。要仲裁就得先把「哪些提示成立」变成一份数据。
///
/// 这对红线 6 是加强不是违反:今天显隐逻辑散在九个组件里,集中之后**仍然只有一个地方
/// 决定显隐**,而且可以脱离视图树单测——这正是红线 6 想要的「不在调用点重复判断」。
///
/// **本文件只做判定,不做渲染。** 条件逐条对照原组件搬来,不重写:漏一条就是
/// 「本该出现的提示不出现」,在录音路径上这比多显示一条严重得多。
public enum LiveNoticeLevel: Int, Comparable, Sendable {
  /// 整宽压在顶栏之下、舞台之上。全 app 只有两条:录音失败(同时弹一次系统提示),
  /// 录音中两路都没存上(不弹)。
  case interrupt = 0
  /// 会丢内容或要你处理的事。
  case warn = 1
  /// 正在发生、不需要你做什么的事。
  case info = 2
  /// 只是建议,不自动改任何东西。不用警示色。
  case hint = 3

  public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// 一条成立的提示。`id` 稳定,用于探针与折叠状态。
public struct LiveNotice: Identifiable, Equatable, Sendable {
  public let id: String
  public let level: LiveNoticeLevel
  /// 永不折叠。闲聊中与麦克风已暂停两条——忘封口会真丢内容,暂停是隐私工具;
  /// 外加会后处理进行中,理由见 `notices(for:)` 里那一条的注释。
  public let isPinned: Bool
  /// 同一级内部的先后。**Swift 的 `sorted` 不保证稳定**,不给显式次序的话
  /// 同级几条的上下顺序会飘,而「哪条露在外面」正是仲裁的全部意义。
  /// 排序依据:会丢多少东西。
  public let rank: Int

  public init(id: String, level: LiveNoticeLevel, isPinned: Bool = false, rank: Int) {
    self.id = id
    self.level = level
    self.isPinned = isPinned
    self.rank = rank
  }
}

/// 判定所需的全部输入。刻意用平铺的值而不是整个 session 对象,
/// 这样验证程序能直接驱动矩阵,不用搭起半个 app。
public struct LiveNoticeInputs: Equatable, Sendable {
  public var isRecording: Bool
  public var isFailed: Bool
  /// stopping 或 completed,会后横幅的那道 phase 门。
  public var isAfterMeeting: Bool
  public var hasIssue: Bool
  /// 本场录音从某处起没存上(`RecordingSession.saveFailure`)。
  public var saveFailure: RecordingSaveFailure?
  public var microphoneRouteNotice: String?
  public var hasLegHealthNotice: Bool
  public var openChatRangeStart: TimeInterval?
  public var isMicrophonePaused: Bool
  public var exclusionError: String?
  /// 本场会后处理这一轮还挂着:进行中、完成后进度条收起前(约 5 秒)、失败到失败提示消失为止。
  /// 取未去重的 `summaryFeed.postMeetingStage != .none`——本场详情已有进度卡时
  /// `postMeetingStage` 会被置成 `.none` 去重,那不算会后处理结束。
  public var hasPostMeetingProcess: Bool
  public var postMeetingStage: PostMeetingStage
  public var hasLanguageMismatch: Bool
  public var isShowingLowRecognition: Bool
  public var systemScopeNotice: SystemAudioScopeNotice?
  /// Pro 模式那一句(PR-10):开录时模型需要修复,或会中改用标准识别。同一场最多一句。
  public var liveEngineNotice: LiveEngineNotice?
  /// 醒来提问在场时是暂停那一刻(录音中电脑睡眠,`AppCoordinator.pausePrompt`),否则 nil。
  public var sleepPausedAt: Date?
  /// 录音相位内主动暂停着(整个暂停期间,不只是暂停提问在场时)。
  public var isRecordingPaused: Bool

  public init(
    isRecording: Bool = false,
    isFailed: Bool = false,
    isAfterMeeting: Bool = false,
    hasIssue: Bool = false,
    saveFailure: RecordingSaveFailure? = nil,
    microphoneRouteNotice: String? = nil,
    hasLegHealthNotice: Bool = false,
    openChatRangeStart: TimeInterval? = nil,
    isMicrophonePaused: Bool = false,
    exclusionError: String? = nil,
    hasPostMeetingProcess: Bool = false,
    postMeetingStage: PostMeetingStage = .none,
    hasLanguageMismatch: Bool = false,
    isShowingLowRecognition: Bool = false,
    systemScopeNotice: SystemAudioScopeNotice? = nil,
    liveEngineNotice: LiveEngineNotice? = nil,
    sleepPausedAt: Date? = nil,
    isRecordingPaused: Bool = false
  ) {
    self.isRecording = isRecording
    self.isFailed = isFailed
    self.isAfterMeeting = isAfterMeeting
    self.hasIssue = hasIssue
    self.saveFailure = saveFailure
    self.microphoneRouteNotice = microphoneRouteNotice
    self.hasLegHealthNotice = hasLegHealthNotice
    self.openChatRangeStart = openChatRangeStart
    self.isMicrophonePaused = isMicrophonePaused
    self.exclusionError = exclusionError
    self.hasPostMeetingProcess = hasPostMeetingProcess
    self.postMeetingStage = postMeetingStage
    self.hasLanguageMismatch = hasLanguageMismatch
    self.isShowingLowRecognition = isShowingLowRecognition
    self.systemScopeNotice = systemScopeNotice
    self.liveEngineNotice = liveEngineNotice
    self.sleepPausedAt = sleepPausedAt
    self.isRecordingPaused = isRecordingPaused
  }
}

public enum LiveNoticeRegistry {
  /// 所有可能出现的提示 id。定点验证用它逐条核对 registry 有没有漏。
  public static let allIdentifiers = [
    "recording-failure", "save-failure", "engine-issue", "microphone-route", "leg-health",
    "chat-open", "microphone-paused", "exclusion-error",
    "post-meeting", "language-mismatch", "low-recognition",
    "system-scope-fallback", "system-scope-silent", "system-scope-idle", "system-scope-failed",
    "pro-standard-needs-repair", "pro-fell-back", "sleep-paused", "recording-paused",
  ]

  /// 当前成立的提示,已按「打断 → 警示 → 信息 → 中性」排好序。
  ///
  /// 每一条后面注明它搬自哪里。**改这里之前先回去看原处**——条件是逐字搬的。
  public static func notices(for inputs: LiveNoticeInputs) -> [LiveNotice] {
    var result: [LiveNotice] = []

    // 录音没存上(recording-disk-safety):录音结束前一直在,永不折叠。两路都坏是打断级,
    // 由 `saveFailureBanner` 单独画;只坏一路是警示级,排在所有警示最前。
    if inputs.isRecording, let failure = inputs.saveFailure {
      result.append(
        .init(
          id: "save-failure", level: failure.losesBothLegs ? .interrupt : .warn, isPinned: true,
          rank: -2))
    }
    // 醒来提问(设计系统「电脑睡眠暂停」):和会议提醒胶囊同时出现、同时收起。永不折叠,
    // 排在所有警示最前——这场会此刻唯一要你处理的事。
    if inputs.sleepPausedAt != nil {
      result.append(.init(id: "sleep-paused", level: .warn, isPinned: true, rank: -1))
    }
    // 主动暂停(设计系统「主动暂停」):整个暂停期间永不折叠、排在警示最前。与上一条原因互斥。
    if inputs.isRecordingPaused {
      result.append(.init(id: "recording-paused", level: .warn, isPinned: true, rank: -1))
    }

    // 录制失败的打断条单独呈现，不参与折叠。
    if inputs.isFailed, inputs.hasIssue {
      result.append(.init(id: "recording-failure", level: .interrupt, rank: 0))
    }
    // 录制仍在继续时，异常只由仲裁后的系统提示呈现。
    if inputs.isRecording, inputs.hasIssue {
      result.append(.init(id: "engine-issue", level: .warn, rank: 2))
    }
    // MicrophoneInputRouteBanner(同上 210):status.notice 非空才画。
    if inputs.microphoneRouteNotice != nil {
      result.append(.init(id: "microphone-route", level: .warn, rank: 4))
    }
    // legHealthBanner(同上 99):录制中 + 有 startedAt + notices 非空。
    if inputs.isRecording, inputs.hasLegHealthNotice {
      result.append(.init(id: "leg-health", level: .warn, rank: 1))
    }
    // ChatExclusionBanner(ExclusionSupport.swift:94):有未封口区间。
    // 永不折叠:忘封口 = 后半场不进纪要,会真丢内容。
    if inputs.openChatRangeStart != nil {
      result.append(.init(id: "chat-open", level: .warn, isPinned: true, rank: 0))
    }
    // MicrophonePauseBanner(MicrophonePauseBanner.swift:37)。永不折叠:它是隐私工具,
    // 与闲聊定位不同(暂停 = 本侧什么都不记;闲聊 = 照录但不进纪要),两者可同时在场。
    if inputs.isMicrophonePaused {
      result.append(.init(id: "microphone-paused", level: .warn, isPinned: true, rank: 1))
    }
    // exclusionError(Banners.swift:31)。
    if inputs.exclusionError != nil {
      result.append(.init(id: "exclusion-error", level: .warn, rank: 3))
    }
    // 散会后的部分录音黄条(原 partialCaptureNotice,B1–B3)2026-12-09 去掉:缺口不露在外层,只在
    // 完整转写里缺口发生处插一行(capture-source-exit 票 04 第二轮)。会中的路级提示不受影响。
    // PostMeetingStatusBanner(同上 81):同一道 phase 门;`.none` 时整条结构不存在。
    // 失败是警示,进行中与完成是信息(README 第 73–74 行)。
    if inputs.isAfterMeeting, inputs.postMeetingStage.hasPostMeetingBanner {
      let isFailure: Bool
      if case .failed = inputs.postMeetingStage { isFailure = true } else { isFailure = false }
      let isNeutral = inputs.postMeetingStage.unavailableBannerText != nil
      let level: LiveNoticeLevel = isFailure ? .warn : (isNeutral ? .hint : .info)
      // **会后处理进行中永不折叠。** Banners.swift:38–40 那段注释是承重的:
      // 2026-07-29 实测反馈「点击结束之后看不到后续的内容了」——会后状态只在 Core 里
      // 有字段、界面从不呈现,且没有进入本场产物的入口。如果让「部分录音」(警示)
      // 把它(信息)压进折叠,就是把那个 bug 原样放回去。散会后这条是唯一的去向指引。
      result.append(.init(id: "post-meeting", level: level, isPinned: true, rank: 6))
    }
    // languageMismatchBanner(同上 139):录制中 + 检测到错配。
    if inputs.isRecording, inputs.hasLanguageMismatch {
      result.append(.init(id: "language-mismatch", level: .hint, rank: 0))
    }
    // Pro 模式那一句(RecordingSession.liveEngineNotice,PR-10):录制中才在。中性级、排在语言错配之后:
    // 两条都在时只露语言错配(它有按钮),这条收进「还有 N 条提示」。不记进「会中出过问题」。
    if inputs.isRecording, let notice = inputs.liveEngineNotice {
      switch notice {
      case .standardNeedsRepair:
        result.append(.init(id: "pro-standard-needs-repair", level: .hint, rank: 1))
      case .fellBackToStandard:
        result.append(.init(id: "pro-fell-back", level: .hint, rank: 1))
      }
    }
    // lowRecognitionBanner(同上 160):录制中 + 低产出 + **错配不在场**(两者不叠加)。
    //
    // 这条留在警示级,不跟语言错配一起降中性。文案自己写着「可能选错了,
    // **或者麦克风没有进声**」——后半句是采集问题,而 legHealthBanner 只管帧停摆,
    // 静音但有帧的数据在它眼里是 healthy,所以低产出是「麦克风没进声」这个场景的
    // 唯一信号。一条横幅背着两种严重度,按最重的那种归级。
    // 真正的修是按电平把它拆成两条(电平近零 → 警示家族;电平正常但识别为空 → 中性),
    // 那要电平历史,是功能,不在本批。
    if inputs.isRecording, inputs.isShowingLowRecognition, !inputs.hasLanguageMismatch {
      result.append(.init(id: "low-recognition", level: .warn, rank: 6))
    }

    // 系统声录制范围（P2）：只在录制中。回退成全局没丢东西，信息级；tap 里全零是可能漏掉对方，
    // 警示级，带一个「改录全部系统声音」按钮。
    if inputs.isRecording, let notice = inputs.systemScopeNotice {
      switch notice {
      case .fellBackToGlobal:
        result.append(.init(id: "system-scope-fallback", level: .info, rank: 0))
      case .silentTap:
        result.append(.init(id: "system-scope-silent", level: .info, rank: 1))
      case .sourceIdle:
        result.append(.init(id: "system-scope-idle", level: .info, rank: 1))
      case .rebuildFailed:
        // 改录全局也失败：系统声音可能没在录，比「建议改录」更要紧，排在同级前面。
        result.append(.init(id: "system-scope-failed", level: .warn, rank: 1))
      }
    }

    return result.sorted {
      $0.level == $1.level ? $0.rank < $1.rank : $0.level < $1.level
    }
  }

  /// 仲裁结果:永不折叠的全画,其余只露第一条,剩下的报个数(README 第 78 行)。
  ///
  /// 打断级不参与折叠——它有自己的位置(顶栏之下、舞台之上),也从不与别的并列。
  public static func arbitrate(
    _ notices: [LiveNotice],
    isExpanded: Bool = false
  ) -> (interrupt: LiveNotice?, visible: [LiveNotice], collapsedCount: Int) {
    let interrupt = notices.first { $0.level == .interrupt }
    let rest = notices.filter { $0.level != .interrupt }
    let pinned = rest.filter(\.isPinned)
    let foldable = rest.filter { !$0.isPinned }
    if isExpanded {
      return (interrupt, pinned + foldable, 0)
    }
    // 已经按级排过序,第一条就是最高级的那条。
    let lead = foldable.first.map { [$0] } ?? []
    return (interrupt, pinned + lead, max(0, foldable.count - lead.count))
  }
}
