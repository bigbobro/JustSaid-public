import JustSaidCore

/// 首页和会议库一行里「现在就能做的下一步」，两处共用同一份判定。
enum HomeRowStep: Equatable {
  /// 现在就能做的下一步,按钮名。
  case action(String)
  /// 有下一步但现在做不了;原因有就写在会名下一行。
  case blocked(String?)
  /// 没有要做的(或要做的就是打开这场会):操作列留空,点行。
  case none
}

extension MeetingLibraryModel {
  /// 旧纪要仍可读。只有现在能做、且需要用户批准的恢复操作才另外占一行。
  func paidRecovery(
    for item: MeetingLibraryItem, state: MeetingPipelineState, option: TranscriptionActionOption?
  ) -> TranscriptionActionOption? {
    guard item.hasFormalMinutes, state.transcription != .inProgress, state.minutes != .inProgress,
      item.pendingRecovery != nil, let option, option.needsBillingConfirmation,
      option.action == .continueCloud || option.action == .verifyCloudTask,
      canStart(option, for: item)
    else { return nil }
    return option
  }

  /// 进行中、已有正式纪要时只是「看」,点行就到;转写这一步没完成时由单场投影给名字与可用态(票 07)。
  func nextStep(
    _ item: MeetingLibraryItem, state: MeetingPipelineState, transcription: TranscriptionActionOption?
  ) -> HomeRowStep {
    if isViewing(state) {
      guard let recovery = paidRecovery(for: item, state: state, option: transcription) else { return .none }
      return .action(recovery.action.primaryTitle)
    }
    // 状态那一列已经写着「没有录音」，会名下面不再说一遍。
    if state.transcription == .notStarted, state.cannotTranscribe { return .none }
    if let transcription {
      return canStart(transcription, for: item)
        ? .action(transcription.action.primaryTitle)
        : .blocked(transcription.block?.text ?? minutesBlockedReason(for: item))
    }
    switch state.nextAction {
    case .generateMinutes, .regenerateMinutes:
      return canGenerateMinutes(for: item)
        ? .action("生成纪要") : .blocked(minutesBlockedReason(for: item))
    case .retryTranscription, .none:
      return .none
    }
  }

  func isViewing(_ state: MeetingPipelineState) -> Bool {
    state.transcription == .inProgress || state.minutes == .inProgress || state.hasFormalMinutes
  }
}
