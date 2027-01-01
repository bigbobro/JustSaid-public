import Foundation
import JustSaidCore

/// 提示的显隐和等级统一判定。会中首行和其他页面按各自位置分配可见项。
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
  /// 首行以外的提示条不折叠。闲聊中与麦克风已暂停两条——忘封口会真丢内容,暂停是隐私工具;
  /// 外加会后处理进行中,理由见 `notices(for:)` 里那一条的注释。
  public let isPinned: Bool
  /// 同级按风险排序。Swift 的稳定排序让相同级别、相同次序的提示保留登记顺序。
  public let rank: Int
  let leg: CaptureLeg?

  public init(
    id: String, level: LiveNoticeLevel, isPinned: Bool = false, rank: Int, leg: CaptureLeg? = nil
  ) {
    self.id = id
    self.level = level
    self.isPinned = isPinned
    self.rank = rank
    self.leg = leg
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
  public var legHealth: [CaptureLeg: CaptureLegHealth]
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
    legHealth: [CaptureLeg: CaptureLegHealth] = [:],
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
    self.legHealth = legHealth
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
    "summary-degraded", "leg-health-microphone", "leg-health-systemAudio",
  ]

  /// 当前成立的提示,已按「打断 → 警示 → 信息 → 中性」排好序。
  ///
  /// 每一条后面注明它搬自哪里。**改这里之前先回去看原处**——条件是逐字搬的。
  public static func notices(for inputs: LiveNoticeInputs) -> [LiveNotice] {
    notices(for: inputs, separateLegs: false)
  }

  private static func notices(for inputs: LiveNoticeInputs, separateLegs: Bool) -> [LiveNotice] {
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
    // 其他页面一条横幅画全两路。首行每路各占一项，先登记麦克风，同级时排在前面。
    let legs = inputs.isRecording ? CaptureLeg.allCases.filter {
      (inputs.legHealth[$0] ?? .healthy) != .healthy
    } : []
    if separateLegs {
      for leg in legs {
        let id = "leg-health-\(leg.rawValue)"
        switch inputs.legHealth[leg] {
        case .givenUp: result.append(.init(id: id, level: .warn, rank: 1, leg: leg))
        case .stalled: result.append(.init(id: id, level: .warn, rank: 2, leg: leg))
        case .recovered: result.append(.init(id: id, level: .info, rank: 1, leg: leg))
        case .healthy, nil: break
        }
      }
    } else if !legs.isEmpty {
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
        if !legs.contains(.systemAudio) {
          result.append(.init(id: "system-scope-failed", level: .warn, rank: 1))
        }
      }
    }

    return result.sorted {
      $0.level == $1.level ? $0.rank < $1.rank : $0.level < $1.level
    }
  }

  /// 录音组已经显示主动暂停，打断条仍在首行下面。单停麦克风时轨上的电平只变色，
  /// 必须优先显示文字或带完整说明的静音图标。其他提示保留原来的级别和次序。
  static func toolbar(for inputs: LiveNoticeInputs, summary: SummaryEngineStatus) -> [LiveNotice] {
    var items = notices(for: inputs, separateLegs: true).filter { $0.level != .interrupt && $0.id != "recording-paused" }
    if case .unavailable = summary {
      let index = items.firstIndex { $0.level > .warn } ?? items.endIndex
      items.insert(.init(id: "summary-degraded", level: .warn, rank: 7), at: index)
    }
    // 暂停时，转写标题行没有「结束闲聊」，单停麦克风的提示也已收起。
    let priority: String
    if inputs.isAfterMeeting {
      priority = "post-meeting"
    } else {
      priority = inputs.isRecordingPaused || inputs.sleepPausedAt != nil ? "chat-open" : "microphone-paused"
    }
    if let index = items.firstIndex(where: { $0.id == priority }), index > 0 {
      let notice = items.remove(at: index)
      items.insert(notice, at: 0)
    }
    return items
  }

  /// 其他页面的仲裁结果:永不折叠的全画,其余只露第一条,剩下的报个数(README 第 78 行)。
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
