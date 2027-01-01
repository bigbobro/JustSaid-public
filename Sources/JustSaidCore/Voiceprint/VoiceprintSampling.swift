import Foundation

/// 从一个编号的许多段里挑出登记用的几段。单段质检和两段之间像不像的线都用 VoiceprintQuality 的，
/// 这里只管听多少段、挑出来的能不能代表这个编号。
///
/// 真实会议里一段过质检的机会可能只有一成，所以要多听。但听得越多，越容易在一个混了几个人的编号里
/// 凑出几段互相像、其实是别人的，所以挑出的这一组还要和听过的大多数对得上，没过质检的段也算在内。
struct VoiceprintSampling {
  typealias Clip = (range: Range<Double>, vector: [Float])
  /// 给用户听、拿去登记的段数。
  static let clips = 3
  /// 至少听这么多段（不够就全听）才下结论。两个人各说一半时，24 段里有 18 段以上碰巧是同一个人的机会约百分之二。
  static let sample = 24
  /// 最多听这么多段，每段约 0.1 秒。
  static let limit = 60
  /// 听过的段里，至少这么多像挑出来的这一组。
  static let share = 0.75

  private let rules = VoiceprintQuality.uncalibratedV1
  private var audible: [(clip: Clip, passed: Bool)] = []
  /// 过了质检、两两都对得上的最大一组。
  private var group: [Clip] = []
  private(set) var heard = 0

  /// 听够了，也凑齐了。只在这时下一次结论，不边听边反复试到通过为止。
  var settled: Bool { heard >= Self.sample && group.count >= Self.clips }

  mutating func add(_ range: Range<Double>, vector: [Float]?, passed: Bool) throws {
    heard += 1
    guard let vector else { return }
    audible.append(((range, vector), passed))
    guard passed else { return }
    // 每段都当一次起点，把和组里每一段都对得上的收进来，取最大的一组。
    let good = audible.filter(\.passed).map(\.clip)
    for seed in good {
      var found = [seed]
      for clip in good where clip.range != seed.range {
        if try found.allSatisfy({ try VoiceprintFusion.cosine($0.vector, clip.vector) >= rules.minimumConsistency }) {
          found.append(clip)
        }
      }
      if found.count > group.count { group = found }
    }
  }

  /// 挑这一组的头、中、尾，散在整场里。usable 是这一组有几段。
  func choose() throws -> (clips: [Clip], usable: Int) {
    guard !group.isEmpty else { throw AcquaintanceEnrollment.Refusal.unclear(heard: heard) }
    let center = try VoiceprintFusion.fuse(meetings: [group.map(\.vector)])
    let agreeing = try audible.count { try VoiceprintFusion.cosine($0.clip.vector, center) >= rules.minimumConsistency }
    guard Double(agreeing) >= Self.share * Double(audible.count) else {
      throw AcquaintanceEnrollment.Refusal.mixed(heard: heard, usable: group.count)
    }
    let ordered = group.sorted { $0.range.lowerBound < $1.range.lowerBound }
    let clips = ordered.count <= Self.clips ? ordered : [ordered[0], ordered[ordered.count / 2], ordered[ordered.count - 1]]
    // 用短的段时，合起来也不能少于原来的一段。
    guard clips.reduce(0, { $0 + $1.range.upperBound - $1.range.lowerBound }) >= rules.clipSeconds
    else { throw AcquaintanceEnrollment.Refusal.noLongSpeech }
    return (clips, group.count)
  }

  /// 选择页只排序，不替用户选择。沿用同一组的质检、代表性和总长门。
  func recommendations() throws -> [Clip] {
    _ = try choose()
    let center = try VoiceprintFusion.fuse(meetings: [group.map(\.vector)])
    let scores = try group.map { (clip: $0, score: try VoiceprintFusion.cosine($0.vector, center)) }
    return scores.sorted {
      $0.score == $1.score ? $0.clip.range.lowerBound < $1.clip.range.lowerBound : $0.score > $1.score
    }.map(\.clip)
  }

  /// 排出先听哪段：每次跨过约六成，听到第几段停下都散在整场里。
  static func spread<T>(_ items: [T]) -> [T] {
    func divisor(_ a: Int, _ b: Int) -> Int { b == 0 ? a : divisor(b, a % b) }
    var step = max(1, Int((Double(items.count) * 0.618).rounded()))
    while divisor(step, items.count) > 1 { step += 1 }
    return items.indices.map { items[$0 * step % items.count] }
  }
}
