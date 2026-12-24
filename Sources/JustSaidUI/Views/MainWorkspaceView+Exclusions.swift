import AppKit
import JustSaidCore
import SwiftUI

// 2026-08-21 批0 拆分:自 MainWorkspaceView.swift 按 MARK 边界机械迁出,零行为变更.
extension MainWorkspaceView {

  // MARK: - 排除时间段(08-14)

  func currentMeetingPaths() -> MeetingPaths? {
    recordingSession.currentMeetingDirectory.map { MeetingPaths(directory: $0) }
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
    guard let paths = currentMeetingPaths() else { return }
    do {
      _ = try appCoordinator.meetingStore.addExcludedRange(
        start: start,
        end: nil,
        origin: origin,
        at: paths
      )
      exclusionError = nil
    } catch {
      exclusionError = "闲聊范围没存上：\(FailureReason.meetingInfo(error, what: "标闲聊"))"
    }
    reloadExclusionState()
  }

  func closeChatExclusion() {
    guard
      let range = openChatRange,
      let paths = currentMeetingPaths(),
      let elapsed = meetingElapsed()
    else { return }
    do {
      _ = try appCoordinator.meetingStore.closeExcludedRange(
        id: range.id,
        end: elapsed,
        at: paths
      )
      exclusionError = nil
    } catch {
      exclusionError = "闲聊封口没能保存：\(FailureReason.meetingInfo(error, what: "闲聊封口"))"
    }
    reloadExclusionState()
  }

  func removeExclusion(id: UUID) {
    guard let paths = currentMeetingPaths() else { return }
    do {
      _ = try appCoordinator.meetingStore.removeExcludedRange(id: id, at: paths)
      exclusionError = nil
    } catch {
      exclusionError = "撤销排除没能保存：\(FailureReason.meetingInfo(error, what: "撤销排除"))"
    }
    reloadExclusionState()
  }

  /// 那条记录还在才显示：在转写里撤掉了，或换了一场，回执跟着收。
  var exclusionReceiptView: ChatExclusionReceipt? {
    guard let id = exclusionReceipt, exclusionRanges.contains(where: { $0.id == id }) else { return nil }
    return ChatExclusionReceipt(
      rangeID: id,
      onUndo: {
        exclusionReceipt = nil
        removeExclusion(id: $0)
      },
      onExpire: { exclusionReceipt = nil })
  }

  /// bullet 右键排除(bulletMark):锚点落进哪段实时转写就排哪段([t0, t1]);
  /// 段还没出来时兜底 [anchor, anchor+30]——宁可窄一点,也不误伤相邻内容。
  func excludeBulletAnchor(_ anchor: TimeInterval) {
    guard let paths = currentMeetingPaths() else { return }
    let segment = displaySegments.filter { $0.t0 <= anchor }.max { $0.t0 < $1.t0 }
    let start = segment?.t0 ?? anchor
    let end = segment.map { max($0.t1, $0.t0) } ?? anchor + 30
    exclusionReceipt = nil
    do {
      exclusionReceipt = try appCoordinator.meetingStore.addExcludedRange(
        start: start,
        end: end,
        origin: ExclusionUI.Origin.bulletMark,
        at: paths
      ).id
      exclusionError = nil
    } catch {
      exclusionError = "这段排除没能保存：\(FailureReason.meetingInfo(error, what: "排除"))"
    }
    reloadExclusionState()
  }

  /// 话题块整体排除(bulletMark):范围已由 `ExclusionUI.topicRangeSeconds` 解析好。
  func excludeTopicRange(_ range: ClosedRange<TimeInterval>) {
    guard let paths = currentMeetingPaths() else { return }
    exclusionReceipt = nil
    do {
      exclusionReceipt = try appCoordinator.meetingStore.addExcludedRange(
        start: range.lowerBound,
        end: range.upperBound,
        origin: ExclusionUI.Origin.bulletMark,
        at: paths
      ).id
      exclusionError = nil
    } catch {
      exclusionError = "这个话题的排除没能保存：\(FailureReason.meetingInfo(error, what: "排除话题"))"
    }
    reloadExclusionState()
  }
}
