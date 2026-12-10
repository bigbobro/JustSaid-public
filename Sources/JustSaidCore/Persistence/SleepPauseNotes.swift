import Foundation

/// 继续记录过的整场暂停在转写与纪要里的那一句(`docs/features/sleep-pause/prd.md`「转写与纪要」、
/// `docs/features/manual-pause/prd.md`「时间轴、时长、转写和纪要」)。
///
/// 只写闭合的暂停(有 `resumedAt`):在暂停中结束的会议,会就结束在暂停那一刻,后面没有内容。
/// 句子按原因写:合盖暂停带「电脑睡眠，」,主动暂停不写原因;纪要注意行只给合盖暂停。
/// 这些句子只在呈现层和带给模型的那一份里插入,`transcript.md`、实时转写文件一字不动。
extension SleepPause {
  /// 暂停了多久(墙钟,含重新起采集源的那几秒);未闭合为 nil。
  public var pausedSeconds: TimeInterval? {
    resumedAt.map { max(0, $0.timeIntervalSince(sleptAt)) }
  }

  /// 暂停时长的写法:不到 1 分钟写「不到 1 分钟」;其余四舍五入到分钟,
  /// 「35 分钟」「1 小时」「1 小时 20 分钟」。
  public static func durationLabel(seconds: TimeInterval) -> String {
    guard seconds.isFinite, seconds >= 60 else { return "不到 1 分钟" }
    let minutes = Int((seconds / 60).rounded())
    let hours = minutes / 60
    let remainder = minutes % 60
    if hours == 0 { return "\(minutes) 分钟" }
    if remainder == 0 { return "\(hours) 小时" }
    return "\(hours) 小时 \(remainder) 分钟"
  }

  /// 「暂停了」后面接时长:数字前空一格(「暂停了 35 分钟」),「不到 1 分钟」直接接(「暂停了不到 1 分钟」)。
  private static func pausedPhrase(seconds: TimeInterval) -> String {
    let label = durationLabel(seconds: seconds)
    return "暂停了" + (label.first?.isNumber == true ? " " : "") + label
  }

  /// 实时转写区与「完整转写」页接缝处的分隔行:合盖「电脑睡眠，录音暂停了 35 分钟」,
  /// 主动「录音暂停了 35 分钟」。
  public var seamText: String? {
    pausedSeconds.map { seconds in
      let paused = "录音\(Self.pausedPhrase(seconds: seconds))"
      switch cause {
      case .sleep: return "电脑睡眠，" + paused
      case .manual: return paused
      }
    }
  }

  /// 带给模型的转写在接缝处插的一行:「[电脑睡眠，录音暂停了 35 分钟]」/「[录音暂停了 35 分钟]」。
  public var modelSeamLine: String? {
    seamText.map { "[\($0)]" }
  }

  /// 速记纪要引言块、正式纪要开头的注意行,只给合盖暂停:主动暂停是用户自己决定的休息,
  /// 读纪要的人不需要知道。会议时刻写法与「部分录音」相同(mm:ss,超一小时 h:mm:ss),
  /// 但先向下取整到秒,和转写时间戳(`[HH:MM:SS]` 向下取整)、整秒比较的接缝位置一致:
  /// 接缝在 1181.6 秒时写 19:41,分隔就在 [00:19:41] 那行前面。「部分录音」那边仍四舍五入,不动。
  public var minutesNoticeLine: String? {
    guard cause == .sleep, let pausedSeconds,
      let timecode = CaptureLegFailure.timecode(secondsIntoMeeting: meetingTime.rounded(.down))
    else { return nil }
    return "> 注意：录音中电脑睡眠，从会议进行到 \(timecode) 起"
      + "\(Self.pausedPhrase(seconds: pausedSeconds))，这段没有内容。"
  }

  /// 要写接缝句的暂停:只取闭合的,按会议时刻排好。
  public static func resumed(_ pauses: [SleepPause]?) -> [SleepPause] {
    (pauses ?? []).filter { $0.resumedAt != nil }.sorted { $0.meetingTime < $1.meetingTime }
  }

  /// 把接缝插进一串按会议时刻排好的条目:插在第一条时刻不早于 `meetingTime` 的条目之前;
  /// 接缝之后还没有条目时,放在最后一条有时刻的条目之后(末尾的空行等无时刻条目仍留在最后)。
  /// 没有闭合暂停时原样返回。`seamTime` 是拿来和条目时刻比的接缝时刻,默认精确的 `meetingTime`。
  public static func insertingSeams<Item>(
    into items: [Item],
    pauses: [SleepPause]?,
    time: (Item) -> TimeInterval?,
    seam: (SleepPause) -> Item?,
    seamTime: (SleepPause) -> TimeInterval = { $0.meetingTime }
  ) -> [Item] {
    let pending = resumed(pauses)
    guard !pending.isEmpty else { return items }
    var output: [Item] = []
    output.reserveCapacity(items.count + pending.count)
    var next = 0
    let lastTimedIndex = items.lastIndex { time($0) != nil }
    for (index, item) in items.enumerated() {
      if let seconds = time(item) {
        while next < pending.count, seamTime(pending[next]) <= seconds {
          if let line = seam(pending[next]) { output.append(line) }
          next += 1
        }
      }
      output.append(item)
      if index == lastTimedIndex {
        while next < pending.count {
          if let line = seam(pending[next]) { output.append(line) }
          next += 1
        }
      }
    }
    while next < pending.count {
      if let line = seam(pending[next]) { output.append(line) }
      next += 1
    }
    return output
  }

  /// 按整秒时间戳(`[HH:MM:SS]`,向下取整到秒)排的条目,接缝按 `floor(meetingTime)` 比:
  /// 醒后第一段多半紧贴接缝开口,起点和接缝常在同一秒,时间戳相同;按精确时刻比会把它排到接缝前面。
  /// 代价是睡前最后不到 1 秒才开口的那一行会排到接缝后面,这比醒后马上有人说话少得多。
  /// 实时转写区与会中问答用带小数的 `t0`,仍按精确 `meetingTime` 比。
  private static func wholeSecondSeamTime(_ pause: SleepPause) -> TimeInterval {
    pause.meetingTime.rounded(.down)
  }

  /// 详情页「完整转写」的结算行里插分隔行。行序(`TranscriptSpeechLine.index`)来自
  /// `transcript.md`,插入不改变它,单段更正的键与选段都不受影响。
  public static func insertingSeams(
    into rows: [TranscriptDisplayRow], pauses: [SleepPause]?
  ) -> [TranscriptDisplayRow] {
    insertingSeams(
      into: rows, pauses: pauses,
      time: { row in
        guard case .speech(let line) = row else { return nil }
        return TranscriptAnchor(timecode: line.timestamp).seconds
      },
      seam: { $0.seamText.map(TranscriptDisplayRow.sleepPauseSeam) },
      seamTime: wholeSecondSeamTime)
  }

  /// 带给模型的转写文本(`[HH:MM:SS] 说话人：正文` 逐行)里插接缝行。
  public static func insertingModelSeams(into transcript: String, pauses: [SleepPause]?) -> String {
    guard !resumed(pauses).isEmpty else { return transcript }
    let rows = TranscriptSpeakerNaming.rows(in: transcript)
    let lines = zip(transcript.components(separatedBy: "\n"), rows).map { line, row in
      (line, row)
    }
    return insertingSeams(
      into: lines, pauses: pauses,
      time: { _, row in
        guard case .speech(let line) = row else { return nil }
        return TranscriptAnchor(timecode: line.timestamp).seconds
      },
      seam: { pause in pause.modelSeamLine.map { ($0, TranscriptDisplayRow.plain($0)) } },
      seamTime: wholeSecondSeamTime
    )
    .map(\.0)
    .joined(separator: "\n")
  }
}
