import AVFoundation
import Foundation

/// 录音中途写不进盘(`docs/features/recording-disk-safety/prd.md`):哪一路从会议第几秒起没存上、为什么。
/// 会中提示条、胶囊、结束和开录失败的对话框都从这里取字,这个功能的界面文字只在本文件(Iris 2026-12-23 定稿)。
public struct RecordingSaveFailure: Equatable, Sendable {
  public enum Reason: Equatable, Sendable {
    case diskFull
    case diskDisconnected
    case other
  }

  /// 两路起点相差不到这么多秒时算同时。盘满时两路各自写到缓冲用完才报错,会差几秒。
  static let sameStartTolerance: TimeInterval = 10

  public let reason: Reason
  /// 没存上的路 → 起点(录音文件里的整秒,只会偏早)。至少一项。
  public let starts: [CaptureLeg: TimeInterval]

  public init(reason: Reason, starts: [CaptureLeg: TimeInterval]) {
    self.reason = reason
    self.starts = starts
  }

  /// 两路都没存上。界面用红色;只坏一路用黄色。
  public var losesBothLegs: Bool { starts.count == CaptureLeg.allCases.count }

  /// 两路都没存上时，录音停在会议第几秒（和提示里写的同一刻）；还有一路在录时为 nil。
  /// 显示「在录」的各处（会中首行、轨上录制块、小窗、把手、菜单栏图标）都只读它。
  public var stoppedAt: TimeInterval? {
    losesBothLegs ? starts.values.min() : nil
  }

  private var time: String {
    CaptureLegFailure.timecode(secondsIntoMeeting: starts.values.min()) ?? "00:00"
  }

  /// 两路几乎同时停:这一刻之前两路都在,之后都没有。否则先坏的一路之后另一路还录了一段。
  private var stoppedTogether: Bool {
    guard losesBothLegs, let first = starts.values.min(), let last = starts.values.max() else {
      return false
    }
    return last - first < Self.sameStartTolerance
  }

  /// 两路都坏时是红条标题,只坏一路时是整条黄条。
  public var noticeText: String {
    guard !losesBothLegs, let leg = starts.keys.first else {
      return "从 \(time) 起录音\(stoppedTogether ? "没存上" : "没存全")"
    }
    let (lost, kept) =
      leg == .microphone ? ("麦克风", "系统声音") : ("系统声音", "麦克风")
    return "从 \(time) 起\(lost)没存上，\(kept)照录。结束这场再开一场才能恢复。"
  }

  /// 红条正文。
  public var noticeDetail: String {
    switch reason {
    case .diskDisconnected:
      return "存放会议的磁盘断开了，之前的录音还在。接回磁盘后，结束这场再开一场才能继续录。"
    case .diskFull:
      return "磁盘空间不足，之前的录音还在。清理出空间后，结束这场再开一场才能继续录。"
    case .other:
      return "之前的录音还在。结束这场再开一场才能继续录。"
    }
  }

  public var capsuleText: String {
    let lost =
      switch (losesBothLegs, starts.keys.first) {
      case (true, _): "录音\(stoppedTogether ? "没存上" : "没存全")"
      case (false, .microphone): "麦克风没存上"
      case (false, _): "系统声音没存上"
      }
    return "从 \(time) 起\(lost)，结束后再开一场"
  }

  /// 这场的文件夹被换成了另一场，会议库里也找不到这场。录音在哪不知道，不猜。
  private static let missingMessage = "这场会的文件夹被换成了另一场，会议库里找不到这场。请找到原来的文件夹，放回原处。"

  /// 结束时两路都没存全。
  func endedIssue(missing: Bool) -> RecordingSessionIssue {
    let message =
      switch reason {
      case _ where missing: Self.missingMessage
      case .diskDisconnected: "存放会议的磁盘断开了。接回后，存下的录音在会议库里，可以转写。"
      case .diskFull: "磁盘空间不足。存下的录音在会议库里，清理出空间后可以转写。"
      case .other: "存下的录音在会议库里。"
      }
    return RecordingSessionIssue(
      title: stoppedTogether ? "录音只存到 \(time)" : "录音从 \(time) 起没存全",
      message: message, settingsDestination: nil, cause: .session)
  }

  /// 录音写完了,只是会议信息没写进去。
  static func endingNotSavedIssue(missing: Bool) -> RecordingSessionIssue {
    RecordingSessionIssue(
      title: "会议信息没存完整", message: "录音已经结束，" + (missing ? missingMessage : "存下的录音在会议库里。"),
      settingsDestination: nil, cause: .session)
  }

  /// 点了废弃，文件夹却已是另一场：什么都没删。
  static func notDiscardedIssue(missing: Bool) -> RecordingSessionIssue {
    RecordingSessionIssue(
      title: "这场会没有废弃",
      message: "录音已经结束，但这场会的文件夹被换成了另一场，JustSaid 没有删除任何文件。"
        + (missing
          ? "要废弃，请在 Finder 里找到原来的文件夹再删除。"
          : "这场还在会议库里，重新打开 JustSaid 后可以在会议库里删除。"),
      settingsDestination: nil, cause: .session)
  }

  static let storageUnavailableMessage = "存放会议的磁盘没有连接。\n\n接上磁盘后再开始。"
  static let readOnlyVolumeMessage = "存放会议的磁盘现在不能写入。\n\n恢复写入后再开始。"

  static func isOutOfDiskSpace(_ error: Error) -> Bool {
    hasCode(
      [
        (NSCocoaErrorDomain, NSFileWriteOutOfSpaceError), (NSPOSIXErrorDomain, Int(ENOSPC)),
        (AVFoundationErrorDomain, AVError.Code.diskFull.rawValue),
      ], in: error)
  }

  static func isReadOnlyVolume(_ error: Error) -> Bool {
    hasCode(
      [
        (NSCocoaErrorDomain, NSFileWriteVolumeReadOnlyError), (NSPOSIXErrorDomain, Int(EROFS)),
      ], in: error)
  }

  /// 只认系统给出的错误码,沿 underlying 链往下找;不解析错误文字。
  private static func hasCode(_ codes: [(domain: String, code: Int)], in error: Error) -> Bool {
    var current: NSError? = error as NSError
    var depth = 0
    while let nsError = current, depth < 4 {
      if codes.contains(where: { $0.domain == nsError.domain && $0.code == nsError.code }) {
        return true
      }
      current = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
      depth += 1
    }
    return false
  }
}

/// 开录前查到会议目录到不了。描述只进日志和诊断。
struct MeetingStorageUnavailable: LocalizedError {
  var errorDescription: String? { "会议目录到不了" }
}
