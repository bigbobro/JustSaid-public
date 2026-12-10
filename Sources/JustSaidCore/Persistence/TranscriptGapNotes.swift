import Foundation

/// 完整转写里缺口发生处的那一行(capture-source-exit 票 04 第二轮,Shaobo 2026-12-09:缺口不露在外层,
/// 会议里唯一的提醒是「完整转写里缺口发生的位置插一行」,和暂停提示同一种样子)。
///
/// 只写知道发生时间的缺口:录音记录里知道起点的缺失(`CaptureGapSummary`),以及检测报告里会中有话、
/// 完整转写没有的空白和完整转写早结束(`completeness.json`)。不知道位置的(起点未知、只测得某一路短、
/// 整路缺失)、会中自己记过一笔的、还查不了的、已恢复的都不写。不说原因。
/// 只在呈现层插入,`transcript.md`、`completeness.json`、`meeting.json` 一字不动;纪要输入不带。
public struct TranscriptGapNote: Equatable, Sendable {
  public enum Placement: Equatable, Sendable {
    /// 插在时刻不早于它的第一句之前(按整秒比,同暂停接缝);之后没有话就放在最后一句之后。
    case at(TimeInterval)
    /// 最后一句之后。
    case afterLast
  }

  public let placement: Placement
  public let text: String

  public init(placement: Placement, text: String) {
    self.placement = placement
    self.text = text
  }

  /// 按会内时刻排好的缺口行。同一路既有记录又有检测结果时只按记录说(检测的短欠本来就没位置,不写)。
  public static func notes(
    summary: CaptureGapSummary, report: CompletenessReport?
  ) -> [TranscriptGapNote] {
    var notes: [TranscriptGapNote] = []
    for gap in summary.missing {
      guard let start = gap.startSeconds, start.isFinite else { continue }
      let name = CaptureGapSummary.shortLegName(gap.leg)
      let duration = gap.seconds.map { spaced(CaptureGapSummary.durationLabel(seconds: $0)) } ?? ""
      notes.append(.init(placement: .at(start), text: "这里起\(duration)没录到\(name)。"))
    }
    for gap in report?.gaps ?? [] {
      let duration = spaced(CaptureGapSummary.durationLabel(seconds: Double(gap.durationSeconds)))
      switch gap.kind {
      case "interruption", "uncorroborated":
        // 空白在两句之间:放在空白结束处,也就是空白之后的第一句前。
        notes.append(.init(placement: .at(Double(gap.endSeconds)), text: "这里有\(duration)没有完整转写。"))
      case "tail":
        notes.append(.init(placement: .afterLast, text: "这之后\(duration)没有完整转写。"))
      default:
        continue
      }
    }
    return notes.sorted { lhs, rhs in
      switch (lhs.placement, rhs.placement) {
      case (.at(let left), .at(let right)): return left < right
      case (.at, .afterLast): return true
      case (.afterLast, _): return false
      }
    }
  }

  /// 「6 分」前空一格(「这里起 6 分没录到」),「不到 1 分」直接接(「这里起不到 1 分没录到」)。
  private static func spaced(_ label: String) -> String {
    (label.first?.isNumber == true ? " " : "") + label
  }

  /// 详情页「完整转写」的行里插缺口分隔行,位置规则同 `SleepPause.insertingSeams(into:pauses:)`:
  /// 插在第一条整秒时间戳不早于 `floor(时刻)` 的发言之前;之后没有发言、或放在最后的,接在最后一条发言之后。
  /// 不带时刻的行(暂停接缝、空行)不参与比较,原样保留顺序。没有一句发言时不插。
  /// 这一步在视图 body 里跑,长会有几万行:按时间顺序二分找插入点,只解析几十个时间戳,
  /// 不逐行解析(逐行解析会拖慢主线程,让长会的文档构建来不及取消,压力检查抓到过)。
  public static func inserting(
    into rows: [TranscriptDisplayRow], notes: [TranscriptGapNote]
  ) -> [TranscriptDisplayRow] {
    guard !notes.isEmpty else { return rows }
    func seconds(at index: Int) -> TimeInterval? {
      guard case .speech(let line) = rows[index] else { return nil }
      return TranscriptAnchor(timecode: line.timestamp).seconds
    }
    guard let lastTimedIndex = rows.indices.last(where: { seconds(at: $0) != nil }) else { return rows }
    /// 第一条整秒时刻不早于 `time` 的发言下标;没有就放在最后一条发言之后。
    func insertionIndex(for time: TimeInterval) -> Int {
      var low = 0
      var high = lastTimedIndex + 1
      while low < high {
        let middle = (low + high) / 2
        var probe = middle
        while probe < high, seconds(at: probe) == nil { probe += 1 }
        guard probe < high, let value = seconds(at: probe) else {
          high = middle
          continue
        }
        if value >= time { high = middle } else { low = probe + 1 }
      }
      while low <= lastTimedIndex, seconds(at: low) == nil { low += 1 }
      return low
    }
    var cuts: [(index: Int, text: String)] = []
    for note in notes {
      switch note.placement {
      case .at(let time): cuts.append((insertionIndex(for: time.rounded(.down)), note.text))
      case .afterLast: cuts.append((lastTimedIndex + 1, note.text))
      }
    }
    // 同一处的几行保持 `notes` 的先后(按时刻排好,放最后的在最后)。
    let ordered = cuts.enumerated().sorted { lhs, rhs in
      lhs.element.index != rhs.element.index ? lhs.element.index < rhs.element.index : lhs.offset < rhs.offset
    }.map(\.element)
    var output: [TranscriptDisplayRow] = []
    output.reserveCapacity(rows.count + cuts.count)
    var cursor = 0
    for cut in ordered {
      output.append(contentsOf: rows[cursor..<cut.index])
      output.append(.captureGapSeam(cut.text))
      cursor = cut.index
    }
    output.append(contentsOf: rows[cursor...])
    return output
  }
}
