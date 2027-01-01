import Foundation

/// 一句里有几个字改给了别人，这句的声音就不止一个人，登记、声音参考和自动认人都不取。
extension LiveTranscriptRoute.Prepared {
  /// 这一路的分人结果，混句占的时间当作没分到人，取样的一段不会跨进去。
  /// 混句的起止不可靠时说不清该避开哪里，整路不用。
  func timeline(of source: AudioSource, leavingOut mixed: Set<String>) -> SpeakerTimeline? {
    guard var timeline = speakers?.timeline(of: source) else { return nil }
    guard !mixed.isEmpty else { return timeline }
    for (index, segment) in publication.segments.enumerated()
    where segment.source == source && mixed.contains(segment.overrideKey(at: index)) {
      guard segment.t0 >= 0, segment.t1 > segment.t0 else { return nil }
      timeline.uncovered.append(.init(t0: segment.t0, t1: segment.t1))
    }
    return timeline
  }

  /// 同一路里时间互相压着的句子。听到的可能是另一句的人。
  var overlappingKeys: [String: Set<String>] {
    var result: [String: Set<String>] = [:]
    var open: [AudioSource: [(key: String, end: Double)]] = [:]
    for (index, segment) in publication.segments.enumerated().sorted(by: { $0.element.t0 < $1.element.t0 }) {
      let key = segment.overrideKey(at: index)
      var earlier = open[segment.source, default: []].filter { $0.end > segment.t0 }
      for other in earlier {
        result[key, default: []].insert(other.key)
        result[other.key, default: []].insert(key)
      }
      earlier.append((key, segment.t1))
      open[segment.source] = earlier
    }
    return result
  }
}

extension NormalizedTranscriptSegment {
  /// 发布后在稿子里的行键。`index` 是它在发布的各句里排第几。
  func overrideKey(at index: Int) -> String {
    TranscriptSpeakerNaming.overrideKey(timestamp: TranscriptPublisher.elapsedLabel(t0), index: index)
  }
}

extension VoiceprintRecognition {
  /// 听完以后又改了的，存的时候也按这里去掉：混句不算，和混句压着的当作没听到。
  static func leavingOut(_ mixed: Set<String>, from evidence: [Evidence]) -> [Evidence] {
    guard !mixed.isEmpty else { return evidence }
    return evidence.filter { !mixed.contains($0.key) }.map { row in
      row.overlapping.isDisjoint(with: mixed) ? row
        : .init(label: row.label, key: row.key, vector: nil, overlapping: row.overlapping)
    }
  }
}
