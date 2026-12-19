import Foundation

/// 会中转写的行身份。partial 的文字增长不改变身份；同一路同一秒的碰撞按原有顺序区分。
/// 说话人标注按它另存一张表，不往 `TranscriptSegment` 里加字段。
public struct LiveTranscriptRowID: Hashable, Sendable {
  public let source: AudioSource
  public let t0: TimeInterval
  public let occurrence: Int

  public static func rows(for segments: [TranscriptSegment]) -> [Self] {
    var occurrences: [AudioSource: [TimeInterval: Int]] = [:]
    return segments.map { segment in
      let occurrence = occurrences[segment.source, default: [:]][segment.t0, default: 0]
      occurrences[segment.source, default: [:]][segment.t0] = occurrence + 1
      return Self(source: segment.source, t0: segment.t0, occurrence: occurrence)
    }
  }

  public func resolved(in rows: [Self]) -> Self? {
    if rows.contains(self) { return self }
    let sameSource = rows.filter { $0.source == source }
    return (sameSource.isEmpty ? rows : sameSource).min { abs($0.t0 - t0) < abs($1.t0 - t0) }
  }
}

/// 会中一行的说话人标注。表里没有这一行就是「对方」。
public struct LiveSpeakerLabel: Equatable, Sendable {
  public let number: Int
  /// 灰字阶段的暂定编号，到定稿判定前一直是灰的。
  public let isProvisional: Bool

  public init(number: Int, isProvisional: Bool) {
    self.number = number
    self.isProvisional = isProvisional
  }
}

/// 在排除、截窗、排序之前按原行身份取号。完全相同的重复段无法在去重后区分，保留匿名。
struct LivePromptSpeakers: Sendable {
  private struct Key: Hashable {
    let start: TimeInterval
    let end: TimeInterval
    let text: String

    init(_ segment: TranscriptSegment) {
      start = segment.t0
      end = segment.t1
      text = segment.text
    }
  }

  private var numbers: [Key: Int] = [:]

  init(_ segments: [TranscriptSegment] = [], labels: [LiveTranscriptRowID: LiveSpeakerLabel] = [:]) {
    guard !labels.isEmpty else { return }
    var seen = Set<Key>()
    for (segment, id) in zip(segments, LiveTranscriptRowID.rows(for: segments))
      where segment.isFinal && segment.source == .others {
      let key = Key(segment)
      guard seen.insert(key).inserted else {
        numbers[key] = nil
        continue
      }
      guard let label = labels[id], !label.isProvisional, (1...8).contains(label.number) else { continue }
      numbers[key] = label.number
    }
  }

  func number(for segment: TranscriptSegment) -> Int? {
    guard segment.source == .others, segment.isFinal else { return nil }
    return numbers[Key(segment)]
  }

  func speaker(for segment: TranscriptSegment) -> String {
    if segment.source == .me { return "我" }
    return number(for: segment).map { "发言人 \($0)" } ?? "其他人"
  }
}

/// 会中标注的状态，归 `RecordingSession` 的主线程。只看系统声行的 `t0`、`t1` 和时间线，不读正文。
///
/// - 定稿句在时间线覆盖到 `t1` 时判一次，写进表后不再改。
/// - 灰字行已覆盖满 1.5 秒时按已覆盖部分判一次，过七成且已有编号就给暂定编号，之后不再重判。
///   暂定编号跟着这一行（或接替它的定稿行）一直显示到定稿判定，再换成定稿结果，中间不退回「对方」。
struct LiveSpeakerLabeler {
  static let provisionalCoverage = 1.5

  private struct Provisional {
    let number: Int
    var t0: TimeInterval
    var t1: TimeInterval
  }

  private(set) var numbering = SpeakerNumbering()
  /// 已判定的定稿行，不含待定。
  private(set) var decided: [LiveTranscriptRowID: SpeakerAttribution] = [:]
  private var provisional: [LiveTranscriptRowID: Provisional] = [:]
  private(set) var labels: [LiveTranscriptRowID: LiveSpeakerLabel] = [:]
  /// 定稿判给编号的行，按判定先后只追加。写进旁路文件，散会发布沿用。
  private(set) var finalLabels: [SpeakerTimeline.FinalLabel] = []

  /// 按当前行和时间线补判，返回标注表是否变了。时间线为 nil 时只维护暂定值的归属。
  mutating func refresh(segments: [TranscriptSegment], timeline: SpeakerTimeline?) -> Bool {
    let rows = zip(LiveTranscriptRowID.rows(for: segments), segments).filter {
      $0.1.source == .others
    }
    if let timeline {
      // 按时间顺序判定，编号按第一次当主讲的先后发。
      for (row, segment) in rows where segment.isFinal && decided[row] == nil {
        let decision = numbering.attributeFinal(from: segment.t0, to: segment.t1, in: timeline)
        if decision != .pending { decided[row] = decision }
        if case .speaker(let number) = decision {
          finalLabels.append(.init(t0: row.t0, occurrence: row.occurrence, number: number))
        }
      }
    }
    carryProvisional(rows)
    if let timeline {
      for (row, segment) in rows where !segment.isFinal && provisional[row] == nil {
        let covered = min(timeline.coveredUntil, segment.t1)
        guard covered - segment.t0 + SpeakerTimeline.tolerance >= Self.provisionalCoverage,
          case .speaker(let number) = timeline.attribute(
            from: segment.t0, to: covered, numbers: numbering.numbers)
        else { continue }
        provisional[row] = Provisional(number: number, t0: segment.t0, t1: segment.t1)
      }
    }
    return rebuildLabels()
  }

  /// 分离器失败或本场关掉分离：还没定稿判定的暂定编号全部退回「对方」，已经定稿的编号保留。
  /// 之后不会再有新时间线，调用方停止提供快照。
  mutating func abandonProvisional() -> Bool {
    provisional = [:]
    return rebuildLabels()
  }

  private mutating func rebuildLabels() -> Bool {
    var next: [LiveTranscriptRowID: LiveSpeakerLabel] = [:]
    for case (let row, .speaker(let number)) in decided {
      next[row] = LiveSpeakerLabel(number: number, isProvisional: false)
    }
    for (row, value) in provisional {
      next[row] = LiveSpeakerLabel(number: value.number, isProvisional: true)
    }
    guard next != labels else { return false }
    labels = next
    return true
  }

  /// 暂定值只活到定稿判定。灰字行被同一句的定稿行或新灰字行接替时（`t0` 变了才需要搬），
  /// 搬到与它重叠、还没判定也没有暂定值的那一行；找不到就丢掉。
  private mutating func carryProvisional(_ rows: [(LiveTranscriptRowID, TranscriptSegment)]) {
    let current = Dictionary(rows.map { ($0.0, $0.1) }, uniquingKeysWith: { first, _ in first })
    for (row, value) in provisional.sorted(by: { $0.key.t0 < $1.key.t0 }) {
      if decided[row] != nil {
        provisional[row] = nil
      } else if let segment = current[row] {
        provisional[row]?.t1 = max(value.t1, segment.t1)
      } else {
        provisional[row] = nil
        if let match = rows.first(where: { candidate, segment in
          decided[candidate] == nil && provisional[candidate] == nil
            && segment.t0 < value.t1 && value.t0 < segment.t1
        }) {
          provisional[match.0] = Provisional(number: value.number, t0: match.1.t0, t1: match.1.t1)
        }
      }
    }
  }
}
