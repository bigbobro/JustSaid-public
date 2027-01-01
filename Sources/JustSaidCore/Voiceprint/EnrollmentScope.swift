import Foundation

/// 存的是能改变本次取样归属的输入。显示名相同不能代替编号或名册 ID。
struct EnrollmentScope: Equatable, Sendable {
  let label: String
  let person: UUID?
  let nickname: String
  let exclusions: ExclusionPolicy
  let corrections: [String: LocalSpeakerNames.Correction]
  let picked: [String: UUID]
  let mixed: [String: [SpeakerSpan]]
  let legacy: [String: String]
  let mine: Set<String>
  let automatic: [String: LocalSpeakerNames.Automatic]
  let automaticLabel: LocalSpeakerNames.Automatic?
  let rejected: Set<UUID>
  let reference: LocalOfflineAudio?
  let rows: [Int: String]

  init(raw: MeetingTranscriptSnapshot, names: LocalSpeakerNames, label: String,
    reference: LocalOfflineAudio?) throws {
    let policy = ExclusionPolicy(metadata: raw.metadata)
    guard let text = raw.transcript, TranscriptSpeakerNaming.isNumbered(label),
      !names.isMe(label), !policy.isExcluded(speakerLabel: label)
    else { throw VoiceprintStore.Error.stale }
    let assignment = Self.assignment(for: label, in: names)
    automaticLabel = assignment
    let person = Self.person(for: label, in: names)
    let name = names.names[label] ?? raw.metadata.speakerNames?[label] ?? ""
    guard person != nil || !name.isEmpty, name != TranscriptSpeakerNaming.selfSpeakerLabel else { throw EnrollmentSelection.Error.needsName }
    self.label = label
    self.person = person
    nickname = name
    exclusions = policy
    corrections = names.corrections
    picked = names.pickedLines
    mixed = names.spans.filter { !$0.value.isEmpty }
    legacy = raw.metadata.speakerOverrides ?? [:]
    mine = names.selfLabels
    automatic = names.automaticLines
    self.reference = reference
    var rows = [Int: String]()
    var rejected = names.rejectedLabels[label] ?? []
    for case .speech(let line) in TranscriptSpeakerNaming.rows(in: text) {
      let key = line.overrideKey
      if line.originalSpeaker == label { rejected.formUnion(names.rejectedLines[key] ?? []) }
      guard mixed[key] == nil, !policy.isExcluded(line: line), !names.isMe(line.originalSpeaker),
        TranscriptSpeakerNaming.isNumbered(line.originalSpeaker) else { continue }
      let belongs: Bool
      switch names.corrections[key] {
      case .label(let target): belongs = target == label
      case .profile(let id): belongs = person == id
      case .text: belongs = person != nil && names.pickedLines[key] == person
      case nil where legacy[key] != nil: belongs = legacy[key] == label
      case .cleared, nil:
        let effective = names.names[label] == nil ? names.automaticLines[key] ?? assignment : nil
        belongs = line.originalSpeaker == label && (effective == nil || effective?.profileID == person)
      }
      guard belongs else { continue }
      rows[line.index] = line.originalSpeaker
      rejected.formUnion(names.rejectedLines[key] ?? [])
      rejected.formUnion(names.rejectedLabels[line.originalSpeaker] ?? [])
    }
    self.rows = rows
    self.rejected = rejected
  }

  private static func assignment(for label: String, in names: LocalSpeakerNames) -> LocalSpeakerNames.Automatic? {
    names.names[label] == nil ? names.automaticLabels[label] : nil
  }

  /// 这个编号已绑定的人：手选的优先，其次是没被改名的自动认名。
  static func person(for label: String, in names: LocalSpeakerNames) -> UUID? {
    names.pickedLabels[label] ?? assignment(for: label, in: names)?.profileID
  }

  /// 精确句界来自发布时的输入。相邻句重叠时整句放弃，不能从显示的整秒推断换人点。
  func windows(_ segments: [NormalizedTranscriptSegment], track: AudioSource,
    timeline: SpeakerTimeline, length: Double) -> [Range<Double>] {
    guard timeline.uncovered.allSatisfy({ $0.t0 >= 0 && $0.t1 > $0.t0 }) else { return [] }
    var priorEnd = 0.0
    var eligible = [VoiceprintWindow]()
    for (index, segment) in segments.enumerated() {
      defer { priorEnd = max(priorEnd, segment.t1) }
      guard segment.source == track, rows[index] == segment.speaker,
        segment.t0 >= priorEnd, segment.t1 > segment.t0, segment.t1 <= timeline.coveredUntil,
        index + 1 == segments.count || segments[index + 1].t0 >= segment.t1,
        let number = timeline.numbers.first(where: { "发言人 \($0.number)" == segment.speaker })?.number
      else { continue }
      eligible.append(.init(number: number, seconds: segment.t0..<segment.t1))
    }
    return timeline.voiceprintWindows(edge: VoiceprintQuality.uncalibratedV1.edgeSeconds,
      length: length, from: 0, within: eligible).map(\.seconds).filter { window in
      !exclusions.normalizedRanges.contains { $0.lowerBound < window.upperBound && $0.upperBound >= window.lowerBound }
    }
  }
}
