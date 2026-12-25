import JustSaidCore

/// 会后加工流水线的统一投影(2026-08-20 批3-B):转写→纪要两步 + 下一步动作。
/// (原来第三步是完备度;2026-12-09 capture-source-exit 票 04 第二轮起缺口不露在外层,这一步去掉。)
///
/// **不是第三套事实源**:精/纪四态仍由 `MeetingLibraryModel.transcriptionProgress/minutesProgress`
/// 派生(协调者实时快照压过磁盘事实、英文附加产物只贡献进行中不贡献失败——08-07 契约)。
/// 本类型只做纯聚合,验证矩阵直接驱动。
///
/// `nextAction` 决定详情头主按钮槽由谁坐(批3-D):它只排序既有动作,不新造动作、
/// 不代替思考(动作的弹窗/确认/禁用原因全部沿用既有链路)。
public struct MeetingPipelineState: Equatable {
  public enum NextAction: String, Equatable {
    /// 精转失败或还没有权威转写(含导入待精转):下一步是(重新)精转。
    case retryTranscription
    /// 有权威转写、还没有正式纪要:下一步是生成纪要。
    case generateMinutes
    /// 纪要生成失败:下一步是重试同一入口。
    case regenerateMinutes
    /// 在跑或无可用音频:不推任何主动作(按钮禁用态由既有链路决定)。
    case none
  }

  public let transcription: MeetingArtifactProgress
  public let minutes: MeetingArtifactProgress

  /// 三步之外的输入:无可用音频(两路都空)的会议连「重新精转」都无从谈起。
  public let hasUsableAudioChannel: Bool
  /// 盘上是否已有正式纪要(欠账 lane 需要它区分「失败但盘上还有旧纪要」与「真欠着」)。
  public let hasFormalMinutes: Bool
  /// 这一场还在录。
  public let isRecording: Bool
  /// 本机转写还在排队或等会议结束，没有真的开始。
  public let isQueued: Bool
  /// 没有转写，也没有录音，速记和原云端任务都用不上：没有转写可做。
  public let cannotTranscribe: Bool

  public init(
    transcription: MeetingArtifactProgress,
    minutes: MeetingArtifactProgress,
    hasUsableAudioChannel: Bool,
    hasFormalMinutes: Bool = false,
    isRecording: Bool = false,
    isQueued: Bool = false,
    cannotTranscribe: Bool = false
  ) {
    self.transcription = transcription
    self.minutes = minutes
    self.hasUsableAudioChannel = hasUsableAudioChannel
    self.hasFormalMinutes = hasFormalMinutes
    self.isRecording = isRecording
    self.isQueued = isQueued
    self.cannotTranscribe = cannotTranscribe
  }

  public var nextAction: NextAction {
    if transcription == .inProgress || minutes == .inProgress {
      return .none
    }
    switch transcription {
    case .failed, .notStarted:
      return hasUsableAudioChannel ? .retryTranscription : .none
    case .inProgress:
      return .none
    case .completed:
      switch minutes {
      case .notStarted:
        return .generateMinutes
      case .failed:
        return .regenerateMinutes
      case .completed:
        return .none
      case .inProgress:
        return .none
      }
    }
  }
}

extension MeetingLibraryModel {
  /// 单一入口:行内 compact(精/纪记号+完备度徽章)与详情 expanded(stepper/next-action)
  /// 共用同一份派生,消灭「同一语义多套推导」。
  package func pipelineState(for item: MeetingLibraryItem) -> MeetingPipelineState {
    MeetingPipelineState(
      transcription: transcriptionProgress(for: item),
      minutes: minutesProgress(for: item),
      hasUsableAudioChannel: item.hasUsableAudioChannel,
      hasFormalMinutes: item.hasFormalMinutes,
      isRecording: item.status == .recording,
      isQueued: isLocalOfflineQueued(item),
      cannotTranscribe: cannotTranscribe(item)
    )
  }

  private func cannotTranscribe(_ item: MeetingLibraryItem) -> Bool {
    // 速记能不能用还没读完时先不下结论。
    guard !item.hasUsableAudioChannel, !item.hasAuthoritativeTranscript, item.status != .recording,
      liveTranscriptAvailability(for: item) != nil
    else { return false }
    let actions = transcriptionActions(for: item)
    return ((actions.primary.map { [$0] } ?? []) + actions.menu)
      .allSatisfy { $0.action.uploadsRecording || $0.action.isLocalOffline }
  }
}

// MARK: - 转写这一步能走哪条路(post-meeting-transcription-modes 票 07)

/// 单场转写动作。首页、会议详情头、会议库状态浮层共用 `MeetingPipelineState.transcriptionActions`
/// 这一份投影;点击时协调者按同一规则复核,这里只作提示。
public enum TranscriptionAction: String, Equatable, Sendable, CaseIterable {
  /// 用会中速记(M5/M9):不弹确认,不上传录音、不花识别费。
  case useLiveTranscript = "use-live-transcript"
  /// 没有转写时的云端精转(现状的「精转」)。
  case cloudTranscribe = "cloud-transcribe"
  /// 来源是会中速记时升级(M6),确认框 M7。
  case cloudUpgrade = "cloud-upgrade"
  /// 来源是云端或不确定时的重新精转(现状)。
  case cloudRerun = "cloud-rerun"
  /// 已受理、可续查(M28):不重新提交识别。
  case continueQuery = "continue-query"
  /// 从未提交成功(D3,M28):重新上传并提交。
  case continueCloud = "continue-cloud"
  /// 提交结果不明(M28):先按原编号查。
  case verifyCloudTask = "verify-cloud-task"
  /// 首次本机转写。自己录的会先确认麦克风里有谁。
  case localTranscribe = "local-transcribe"
  /// 已有本机稿时重跑(I9),确认框 I13。
  case localRerun = "local-rerun"

  /// 主按钮上的名字。
  public var primaryTitle: String {
    switch self {
    case .useLiveTranscript: return "用会中速记"
    case .cloudTranscribe, .cloudUpgrade: return "云端精转"
    case .cloudRerun: return "重新精转"
    case .continueQuery: return "查看转写进度"
    case .continueCloud: return "继续云端精转"
    case .verifyCloudTask: return "核实云端任务"
    case .localTranscribe: return "本机转写"
    case .localRerun: return "重新本机转写"
    }
  }

  /// ⋯ 菜单里的名字(M6、M9;来源是云端时沿用现状)。
  public var menuTitle: String {
    switch self {
    case .useLiveTranscript: return "用会中速记"
    case .cloudTranscribe, .cloudUpgrade: return "云端精转…"
    case .cloudRerun: return "重新精转…（按全长计费）"
    case .continueQuery, .continueCloud, .verifyCloudTask, .localTranscribe: return primaryTitle
    case .localRerun: return "重新本机转写…"
    }
  }

  /// 会上传录音的动作:录音已删除时置灰。
  var uploadsRecording: Bool {
    switch self {
    case .cloudTranscribe, .cloudUpgrade, .cloudRerun, .continueCloud: return true
    case .useLiveTranscript, .continueQuery, .verifyCloudTask: return false
    case .localTranscribe, .localRerun: return false
    }
  }

  /// 本机转写两项。
  public var isLocalOffline: Bool { self == .localTranscribe || self == .localRerun }

  var isCloud: Bool { self != .useLiveTranscript && !isLocalOffline }
}

/// 置灰原因(M8)。不统称「未配置」。
public enum TranscriptionActionBlock: Equatable, Sendable {
  case missing(String)
  case credentialsUnconfirmed
  case audioDeleted
  case proRequired, proMissing
  case finalized

  public var text: String {
    switch self {
    case .missing(let items): return "还需配置\(items)"
    case .credentialsUnconfirmed: return "暂时无法确认凭证"
    case .proRequired: return "需要打开 Pro 模式"
    case .proMissing: return "Pro 模型还没装好"
    case .audioDeleted: return "没有录音"
    case .finalized: return "已定稿"
    }
  }

  /// 附带的出口:缺项去设置,凭证读不出重新检查。
  public enum Exit: Equatable, Sendable { case openSettings, recheck }
  public var exit: Exit? {
    switch self {
    case .missing, .proRequired, .proMissing: return .openSettings
    case .credentialsUnconfirmed: return .recheck
    case .audioDeleted, .finalized: return nil
    }
  }

  /// 探针后缀。
  var probeKey: String {
    switch self {
    case .missing: return "missing"
    case .credentialsUnconfirmed: return "credentials-unconfirmed"
    case .proRequired: return "pro-required"
    case .proMissing: return "pro-missing"
    case .audioDeleted: return "audio-deleted"
    case .finalized: return "finalized"
    }
  }
}

public struct TranscriptionActionOption: Equatable, Sendable {
  public let action: TranscriptionAction
  public let block: TranscriptionActionBlock?
  /// 计费确认:会上传或可能重传的动作弹;核实云端任务只在录音还在(查无会重传)时弹。
  public let needsBillingConfirmation: Bool

  var replacingLive = false
  var menuTitle: String { replacingLive ? "本机转写…" : action.menuTitle }
  public var isEnabled: Bool { block == nil }

  /// 探针:`<动作>.on` 或 `<动作>.off.<原因>`。
  public var probeKey: String {
    action.rawValue + (block.map { ".off.\($0.probeKey)" } ?? ".on")
  }
}

public struct TranscriptionActions: Equatable, Sendable {
  /// 转写这一步还有下一步时的主按钮;nil = 转写这一步不占主按钮(已有转写、已定稿、速记还在读)。
  public let primary: TranscriptionActionOption?
  public let menu: [TranscriptionActionOption]
}

/// 投影的全部输入。都是这场会此刻的事实与当前设置,不读盘。
public struct TranscriptionActionInputs: Equatable, Sendable {
  public var mode: PostMeetingTranscriptionMode
  /// nil = 候选会议的速记文件还在后台读。
  public var liveTranscript: LiveTranscriptAvailability?
  public var cloud: CloudTranscriptionReadiness
  public var source: VerifiedTranscriptSource
  public var pendingRecovery: PostMeetingRecoveryBinding.Action?
  /// 本轮云端新稿已发布(jobIDs 等于当前任务号且指纹匹配):转写这一步已完成。
  public var publishedCurrentRun: Bool
  public var finalized: Bool
  public var hasAudio: Bool
  /// 上次是本地路线、没发布就停了(阶段史):按上次路线给「用会中速记」。
  public var lastRunWasLiveTranscript: Bool
  /// 导入录音的本机路线(import-local-transcription 第 5 节);nil = 不是导入的会议，不出本机动作。
  public var localOffline: LocalOfflineInputs?

  public init(
    mode: PostMeetingTranscriptionMode,
    liveTranscript: LiveTranscriptAvailability?,
    cloud: CloudTranscriptionReadiness,
    source: VerifiedTranscriptSource,
    pendingRecovery: PostMeetingRecoveryBinding.Action?,
    publishedCurrentRun: Bool,
    finalized: Bool,
    hasAudio: Bool,
    lastRunWasLiveTranscript: Bool = false,
    localOffline: LocalOfflineInputs? = nil
  ) {
    self.mode = mode
    self.liveTranscript = liveTranscript
    self.cloud = cloud
    self.source = source
    self.pendingRecovery = pendingRecovery
    self.publishedCurrentRun = publishedCurrentRun
    self.finalized = finalized
    self.hasAudio = hasAudio
    self.lastRunWasLiveTranscript = lastRunWasLiveTranscript
    self.localOffline = localOffline
  }
}

/// 导入的会议在单场表里多出来的几项事实。都不读盘:轨道探测由会议库后台做。
public struct LocalOfflineInputs: Equatable, Sendable {
  public enum Audio: Equatable, Sendable {
    /// 后台还在读轨道。
    case checking
    case readable
    /// 本机读不了这个文件:不给本机动作。
    case unreadable
  }

  enum RecordedPro: Sendable { case off, missing, ready }
  var recordedPro: RecordedPro?
  public var audio: Audio
  /// 本机任务排队、等开会结束或在跑:转写这一步只出进度和「取消」。
  public var inProgress: Bool
  /// 上次是本机路线、没发布就停了(取消、失败、连续两次没跑完):没有转写时主按钮仍给本机。
  public var lastRunWasLocal: Bool

  public init(audio: Audio, inProgress: Bool = false, lastRunWasLocal: Bool = false) {
    self.audio = audio
    self.inProgress = inProgress
    self.lastRunWasLocal = lastRunWasLocal
  }
}

extension MeetingPipelineState {
  /// prd「设置页与单场入口」单场表的唯一实现。纯函数,验证矩阵逐格驱动。
  public static func transcriptionActions(_ inputs: TranscriptionActionInputs) -> TranscriptionActions {
    let readinessBlock: TranscriptionActionBlock? =
      switch inputs.cloud {
      case .ready: nil
      case .missing: .missing(inputs.cloud.missingItemsText ?? "会后精转")
      case .credentialsUnconfirmed: .credentialsUnconfirmed
      }
    func option(_ action: TranscriptionAction) -> TranscriptionActionOption {
      var block: TranscriptionActionBlock?
      if inputs.finalized {
        block = .finalized
      } else if action.isCloud, let readinessBlock {
        block = readinessBlock
      } else if action.uploadsRecording || action.isLocalOffline, !inputs.hasAudio {
        block = .audioDeleted
      } else if action.isLocalOffline, let pro = inputs.localOffline?.recordedPro, pro != .ready {
        block = pro == .off ? .proRequired : .proMissing
      }
      let confirms: Bool =
        switch action {
        case .useLiveTranscript, .continueQuery, .localTranscribe: false
        case .verifyCloudTask: inputs.hasAudio
        case .cloudTranscribe, .cloudUpgrade, .cloudRerun, .continueCloud, .localRerun: true
        }
      return TranscriptionActionOption(
        action: action, block: block, needsBillingConfirmation: confirms,
        replacingLive: action == .localTranscribe && inputs.source == .liveTranscript)
    }
    let cloudForSource: TranscriptionAction =
      switch inputs.source {
      case .noTranscript: .cloudTranscribe
      case .liveTranscript, .localOffline: .cloudUpgrade
      case .cloudBatch, .uncertain: .cloudRerun
      }
    // 定稿:不出转写动作,⋯ 里置灰说明「已定稿」。
    if inputs.finalized {
      return TranscriptionActions(primary: nil, menu: [option(cloudForSource)])
    }
    // 待恢复任务:只出对应的云端入口,本地入口一律不出(本轮新稿已发布时转写这一步已完成)。
    if let pending = inputs.pendingRecovery, !inputs.publishedCurrentRun {
      let action: TranscriptionAction =
        switch pending {
        case .query: .continueQuery
        case .resubmit: .continueCloud
        case .verifySubmission: .verifyCloudTask
        }
      return TranscriptionActions(primary: option(action), menu: [])
    }
    if let local = inputs.localOffline, local.recordedPro == nil {
      return importedActions(inputs, local: local, cloud: option(cloudForSource), option: option)
    }
    if let local = inputs.localOffline {
      if local.inProgress { return TranscriptionActions(primary: nil, menu: []) }
      let cloud = option(cloudForSource)
      let offline = option(inputs.source == .localOffline ? .localRerun : .localTranscribe)
      switch inputs.source {
      case .noTranscript:
        if inputs.mode == .cloudBatch {
          let live = inputs.liveTranscript == .available ? [option(.useLiveTranscript)] : []
          return TranscriptionActions(primary: cloud, menu: live + [offline])
        }
        switch inputs.liveTranscript {
        case .available?: return TranscriptionActions(primary: option(.useLiveTranscript), menu: [offline, cloud])
        case nil: return TranscriptionActions(primary: nil, menu: [offline, cloud])
        default: return TranscriptionActions(primary: offline, menu: [offline, cloud])
        }
      case .liveTranscript, .localOffline: return TranscriptionActions(primary: nil, menu: [offline, cloud])
      case .cloudBatch, .uncertain: return TranscriptionActions(primary: nil, menu: [cloud])
      }
    }
    switch inputs.source {
    case .noTranscript:
      let prefersLive = inputs.mode == .liveTranscript || inputs.lastRunWasLiveTranscript
      switch inputs.liveTranscript {
      case .available?:
        return prefersLive
          ? TranscriptionActions(primary: option(.useLiveTranscript), menu: [option(.cloudTranscribe)])
          : TranscriptionActions(primary: option(.cloudTranscribe), menu: [option(.useLiveTranscript)])
      case nil where prefersLive:
        // 还在读速记:先不推主按钮,免得读完前误点成付费动作。
        return TranscriptionActions(primary: nil, menu: [option(.cloudTranscribe)])
      default:
        return TranscriptionActions(primary: option(.cloudTranscribe), menu: [option(.cloudTranscribe)])
      }
    case .liveTranscript, .localOffline, .cloudBatch, .uncertain:
      // 已有转写:主按钮按纪要一步走;已有云端稿或不确定的正文不给「用会中速记」。
      return TranscriptionActions(primary: nil, menu: [option(cloudForSource)])
    }
  }

  /// 导入的会议(import-local-transcription「会议页按钮」表)。定稿与待恢复云端任务已在上面先判。
  /// 录音已删时本机动作照样出、置灰说「没有录音」;录音在但本机读不了，不给本机动作。
  private static func importedActions(
    _ inputs: TranscriptionActionInputs, local: LocalOfflineInputs, cloud: TranscriptionActionOption,
    option: (TranscriptionAction) -> TranscriptionActionOption
  ) -> TranscriptionActions {
    if local.inProgress { return TranscriptionActions(primary: nil, menu: []) }
    let localUsable = !inputs.hasAudio || local.audio == .readable
    switch inputs.source {
    case .noTranscript:
      guard localUsable else {
        // 还在读轨道且默认走本机:先不推主按钮，免得读完前误点成付费动作。
        if local.audio == .checking, inputs.mode == .liveTranscript || local.lastRunWasLocal {
          return TranscriptionActions(primary: nil, menu: [cloud])
        }
        return TranscriptionActions(primary: cloud, menu: [cloud])
      }
      let localOption = option(.localTranscribe)
      return inputs.mode == .liveTranscript || local.lastRunWasLocal
        ? TranscriptionActions(primary: localOption, menu: [cloud])
        : TranscriptionActions(primary: cloud, menu: [localOption])
    case .localOffline:
      return TranscriptionActions(
        primary: nil, menu: localUsable ? [cloud, option(.localRerun)] : [cloud])
    case .liveTranscript, .cloudBatch, .uncertain:
      return TranscriptionActions(primary: nil, menu: [cloud])
    }
  }
}
