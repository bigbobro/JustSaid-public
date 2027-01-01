import AppKit
import JustSaidCore
import SwiftUI

// 2026-08-21 批0 拆分:自 MainWorkspaceView.swift 按 MARK 边界机械迁出,零行为变更.
extension MainWorkspaceView {

  // MARK: - 排除时间段(08-14)

  func currentMeetingPaths() -> MeetingPaths? {
    recordingSession.currentMeetingDirectory.map { MeetingPaths(directory: $0) }
  }

  /// 会中写排除都经这里:目录可能已换成另一场,核对编号和写入在同一把锁里,不符就不写。
  private func writeExclusion<T>(_ write: (MeetingStore, MeetingPaths) throws -> T) throws -> T? {
    guard let paths = currentMeetingPaths(), let id = recordingSession.currentMeetingID else { return nil }
    let store = appCoordinator.meetingStore
    return try store.writeIfSameMeeting(id, at: paths) { try write(store, paths) }
  }

  private var isMeetingReplaced: Bool {
    guard let paths = currentMeetingPaths(), let id = recordingSession.currentMeetingID else { return false }
    return MeetingIdentity.isReplaced(directory: paths.directory, expected: id)
  }

  private func exclusionFailure(_ error: any Error, what: String) -> String {
    isMeetingReplaced
      ? "这场会的文件夹被换成了另一场。录音没有停，把原来的文件夹放回原处后再试。"
      : FailureReason.meetingInfo(error, what: what)
  }

  /// 当前会议时刻(会议时间轴秒)。以 `RecordingSession.startedAt` 为权威起点、扣掉睡眠暂停,
  /// 与母带、转写 `[HH:MM:SS]` 同轴;计时器同一基准。
  private func meetingElapsed() -> TimeInterval? {
    recordingSession.startedAt.map { _ in recordingSession.meetingElapsed(at: Date()) }
  }

  /// 「闲聊中」= 当前会议存在任何 end==nil 的区间(不限 origin)。
  var openChatRange: ExcludedRange? {
    ExclusionUI.openRange(in: exclusionRanges)
  }

  /// 追标与撤销可发生在静默或暂停中，立即同步小结的依据，不能等下一句话。
  func reloadExclusionState() {
    // 盘上已是另一场时留着本场最后读到的,不把那一场的排除当成本场的。
    guard !isMeetingReplaced else { return }
    guard
      let paths = currentMeetingPaths(),
      let metadata = try? appCoordinator.meetingStore.read(from: paths)
    else {
      exclusionRanges = []
      appCoordinator.isChatExclusionOpen = false
      return
    }
    let ranges = metadata.excludedRanges ?? []
    if exclusionRanges != ranges {
      exclusionRanges = ranges
      summaryFeed.ingest(recordingSession.liveSegments, speakerLabels: recordingSession.liveSpeakerLabels)
    }
    appCoordinator.isChatExclusionOpen = openChatRange != nil
  }

  /// 顶栏、菜单栏、App 菜单的「结束会议」:先弹结束选择,不立刻结束。录音照常进行。
  /// 有未封口闲聊时封口的选择并在同一个框里(见 `applyWorkspaceSheets`)。
  func requestEndMeeting() {
    guard recordingSession.phase == .recording else { return }
    isChoosingEndMeeting = true
  }

  /// 会议提醒胶囊「结束记录」:直接结束,未封口闲聊先问一次封口。
  func endMeetingClosingChatIfNeeded() {
    if openChatRange != nil {
      isConfirmingChatClose = true
    } else {
      endMeeting()
    }
  }

  func toggleChatExclusion() {
    if openChatRange != nil {
      closeChatExclusion()
    } else {
      guard let elapsed = meetingElapsed() else { return }
      addChatExclusion(start: elapsed, origin: ExclusionUI.Origin.liveToggle)
    }
  }

  /// 追溯标记(liveRetro):起点取该段 t0,不封口——由「闲聊中」开关/细带一键封。
  func markChatExcluded(from start: TimeInterval) {
    addChatExclusion(start: start, origin: ExclusionUI.Origin.liveRetro)
  }

  private func addChatExclusion(start: TimeInterval, origin: String) {
    do {
      _ = try writeExclusion { try $0.addExcludedRange(start: start, end: nil, origin: origin, at: $1) }
      exclusionError = nil
    } catch {
      exclusionError = "闲聊范围没存上：\(exclusionFailure(error, what: "标闲聊"))"
    }
    reloadExclusionState()
  }

  func closeChatExclusion() {
    guard
      let range = openChatRange,
      let elapsed = meetingElapsed()
    else { return }
    do {
      _ = try writeExclusion { try $0.closeExcludedRange(id: range.id, end: elapsed, at: $1) }
      exclusionError = nil
    } catch {
      exclusionError = "闲聊封口没能保存：\(exclusionFailure(error, what: "闲聊封口"))"
    }
    reloadExclusionState()
  }

  func removeExclusion(id: UUID) {
    do {
      _ = try writeExclusion { try $0.removeExcludedRange(id: id, at: $1) }
      exclusionError = nil
    } catch {
      exclusionError = "撤销排除没能保存：\(exclusionFailure(error, what: "撤销排除"))"
    }
    reloadExclusionState()
  }

  /// 那条记录还在才显示：在转写里撤掉了，或换了一场，回执跟着收。
  var exclusionReceiptView: ChatExclusionReceipt? {
    guard let id = exclusionReceipt, let range = exclusionRanges.first(where: { $0.id == id }) else { return nil }
    return ChatExclusionReceipt(
      rangeID: id, isOneItem: range.topic?.itemID != nil,
      onUndo: {
        exclusionReceipt = nil
        removeExclusion(id: $0)
      },
      onExpire: { exclusionReceipt = nil })
  }

  /// 右键排除一条要点(bulletMark):只少这一条,和别的条目、话题共用的原话留着。
  func excludeBullet(_ id: UUID) {
    exclude(
      ExcludedTopic(item: id, in: summaryFeed.topics, segments: recordingSession.liveSegments),
      failure: { "这段排除没能保存：\(exclusionFailure($0, what: "排除"))" })
  }

  /// 话题块整体排除(bulletMark):只少这一个话题,和别的话题共用的原话留着。
  func excludeTopic(_ topic: SummaryTopic) {
    exclude(
      ExcludedTopic(
        topic, others: summaryFeed.topics.filter { $0.id != topic.id }, segments: recordingSession.liveSegments,
        organizedThrough: summaryFeed.organizedThrough, current: ExclusionPolicy(excludedRanges: exclusionRanges)),
      failure: { "这个话题的排除没能保存：\(exclusionFailure($0, what: "排除话题"))" })
  }

  private func exclude(_ excluded: ExcludedTopic?, failure: (any Error) -> String) {
    guard let excluded else { return }
    exclusionReceipt = nil
    do {
      exclusionReceipt = try writeExclusion { try $0.addExcludedTopic(excluded, at: $1).id }
      exclusionError = nil
    } catch {
      exclusionError = failure(error)
    }
    reloadExclusionState()
  }
}
