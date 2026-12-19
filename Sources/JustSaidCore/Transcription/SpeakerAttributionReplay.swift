import Foundation

/// 验证用：只拿句子的 `t0`、`t1` 和槽位区间，按分离器每批提交的节奏回放会中标注，
/// 走产品同一个 `LiveSpeakerLabeler`。不碰正文、音频和模型。
@_spi(Verification) public enum SpeakerAttributionReplay {
  public struct Interval: Sendable {
    public let slot: Int
    public let t0: TimeInterval
    public let t1: TimeInterval

    public init(slot: Int, t0: TimeInterval, t1: TimeInterval) {
      self.slot = slot
      self.t0 = t0
      self.t1 = t1
    }
  }

  public struct Sentence: Sendable {
    public let t0: TimeInterval
    public let t1: TimeInterval
    /// 第一次显示的灰色暂定编号。
    public var provisional: Int?
    /// `label`、`pending`，或不标的原因 `silent`、`brief`、`mixed`、`unnumbered`。
    public var final = "pending"
    public var number: Int?
    /// 用散会时的整张编号表重判（票 05 发布口径）。
    public var withFinalTable = "pending"
  }

  public struct Report: Sendable {
    public var sentences: [Sentence]
    /// 按编号顺序：槽位、编号、领号时的会议秒数。
    public var numbers: [(slot: Int, number: Int, at: TimeInterval)]
  }

  /// 系统声句子按时间排序、互不重叠。每 `batch` 秒提交一次覆盖到当时的时间线，
  /// 句子在 `t1` 之前是灰字（文字到当前时刻），之后定稿。时间线最多覆盖到 `span`。
  public static func run(
    sentences input: [(TimeInterval, TimeInterval)], intervals: [Interval], span: TimeInterval,
    batch: TimeInterval = 2.56
  ) -> Report {
    var labeler = LiveSpeakerLabeler()
    var sentences = input.map { Sentence(t0: $0.0, t1: $0.1) }
    var numbers: [(slot: Int, number: Int, at: TimeInterval)] = []
    var timeline = SpeakerTimeline(model: .init(assetRevision: "replay"))
    var step = 1
    var done = false
    while !done {
      let now = Double(step) * batch
      let covered = min(now, span)
      done = now >= span && sentences.allSatisfy { $0.t1 <= now }
      timeline.coveredUntil = covered
      timeline.intervals = intervals.compactMap {
        $0.t0 < covered ? .init(slot: $0.slot, t0: $0.t0, t1: min($0.t1, covered)) : nil
      }
      let segments = sentences.compactMap { sentence -> TranscriptSegment? in
        guard sentence.t0 < now else { return nil }
        let final = sentence.t1 <= now
        return TranscriptSegment(
          t0: sentence.t0, t1: final ? sentence.t1 : now, text: "", isFinal: final, source: .others)
      }
      let before = labeler.numbering.numbers
      _ = labeler.refresh(segments: segments, timeline: timeline)
      for (slot, number) in labeler.numbering.numbers where before[slot] == nil {
        numbers.append((slot, number, covered))
      }
      for index in sentences.indices {
        let row = LiveTranscriptRowID(source: .others, t0: sentences[index].t0, occurrence: 0)
        if sentences[index].provisional == nil, let label = labeler.labels[row], label.isProvisional {
          sentences[index].provisional = label.number
        }
      }
      step += 1
    }
    for index in sentences.indices {
      let row = LiveTranscriptRowID(source: .others, t0: sentences[index].t0, occurrence: 0)
      (sentences[index].final, sentences[index].number) = describe(labeler.decided[row] ?? .pending)
      sentences[index].withFinalTable = describe(
        timeline.attribute(
          from: sentences[index].t0, to: sentences[index].t1, numbers: labeler.numbering.numbers)
      ).0
    }
    return Report(sentences: sentences, numbers: numbers.sorted { $0.number < $1.number })
  }

  private static func describe(_ attribution: SpeakerAttribution) -> (String, Int?) {
    switch attribution {
    case .pending: ("pending", nil)
    case .unlabeled(let skip): (skip.rawValue, nil)
    case .speaker(let number): ("label", number)
    }
  }
}
