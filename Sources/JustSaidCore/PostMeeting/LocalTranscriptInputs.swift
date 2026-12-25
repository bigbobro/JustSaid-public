import Foundation

/// 一句话是谁说的。来自哪一路另记，见 `NormalizedTranscriptSegment.source`。
package enum SentenceSpeaker: Equatable, Sendable {
  case me, number(Int), unknown

  var label: String {
    switch self {
    case .me: "我"
    case .number(let number): "发言人 \(number)"
    case .unknown: "其他人"
    }
  }
}

/// 几个人用一个麦克风，却没有麦克风这一路的分人结果。这时不出稿，不能猜是「我」。
struct MicrophoneSpeakersMissing: Error {}

/// 算出一份会中速记稿或本机稿要的全部输入。
/// 换稿、崩溃补齐、认声音、登记熟人和采纳建议都从这里取，才能算出和盘上逐字节相同的一份。
package struct LocalTranscriptInputs: Sendable {
  struct Fingerprint: Equatable, Sendable {
    let sentences: String
    let speakers: String?
    let microphone: MicrophoneSpeakers?
  }

  let sentences: Data
  let speakers: Data?
  /// nil 是导入的录音，没有麦克风。
  let microphone: MicrophoneSpeakers?

  var fingerprint: Fingerprint {
    Fingerprint(
      sentences: MinutesFingerprint.hex(of: sentences), speakers: speakers.map(MinutesFingerprint.hex),
      microphone: microphone)
  }

  /// 会中速记。开会时麦克风一路一直写「我」。
  package static func live(_ sentences: Data, speakers: Data? = nil) -> Self {
    Self(sentences: sentences, speakers: speakers, microphone: .onlyMe)
  }

  /// 旁路读不出时按没有算，由 `LiveTranscriptRoute.prepare` 决定能不能出稿。
  static func read(sentences: URL, speakers: URL, microphone: MicrophoneSpeakers?) throws -> Self {
    guard let bytes = try? Data(contentsOf: sentences) else { throw LiveTranscriptUnavailable.invalidData }
    return Self(sentences: bytes, speakers: try? Data(contentsOf: speakers), microphone: microphone)
  }

  /// 已经发布的稿子。`metadata` 要和拿来比的正文是同一次读到的。
  static func load(_ paths: MeetingPaths, metadata: MeetingMetadata) throws -> Self {
    let live = metadata.transcriptSource?.kind == TranscriptSource.liveTranscript
    return try read(
      sentences: live ? paths.liveTranscript : paths.localTranscript,
      speakers: live ? paths.liveSpeakers : paths.localSpeakers, microphone: metadata.microphoneSpeakers)
  }
}

extension MeetingMetadata {
  /// 重算本机稿时麦克风里有谁。旧版 App 写回时会丢掉回答，这时按不止我一个算：宁可对不上，也不写成「我」。
  var microphoneSpeakers: MicrophoneSpeakers? {
    if importedRecording == true { return nil }
    if transcriptSource?.kind == TranscriptSource.liveTranscript { return .onlyMe }
    return transcriptSource?.microphone ?? .several
  }

  /// 会中把麦克风里的话都算成「我」。这份本机稿是几个人用一个麦克风，会中「替你记」的归属就信不过。
  /// 有来源记录时不核对正文指纹：对不上时去掉归属只是少一点提示，留着会把别人的事写成「我的」。
  var distrustsLiveOwnership: Bool {
    transcriptSource?.kind == TranscriptSource.localOffline && microphoneSpeakers == .several
  }

  /// 旧会从来没有来源记录。只有自录会议留下了本机换稿旁路，才把缺失的来源视作丢失了回答。
  func distrustsLiveOwnership(at paths: MeetingPaths) -> Bool {
    guard transcriptSource == nil else { return distrustsLiveOwnership }
    guard importedRecording != true else { return false }
    return FileManager.default.fileExists(atPath: paths.localTranscript.path)
      || FileManager.default.fileExists(atPath: paths.localSpeakers.path)
  }
}

/// `speakers-local.json`。第 1 版整份就是电脑里的声音那一路的时间线，导入的录音一直写它。
/// 第 2 版两路都能有，编号全场连着排，可以超过 8。
struct LocalSpeakers: Codable, Sendable {
  struct Track: Codable, Sendable {
    let source: AudioSource
    let timeline: SpeakerTimeline
  }

  var version = 2
  let tracks: [Track]

  func encoded() throws -> Data {
    version == 1 ? try JSONEncoder().encode(tracks[0].timeline) : try JSONEncoder().encode(self)
  }

  /// 两路按第一次够格的先后一起发号。`sentences` 的顺序就是写进 JSONL 的顺序。
  static func numbered(_ sentences: [TranscriptSegment], tracks: [Track]) -> Self {
    // JSONL 里只有定稿句，行号也只按定稿句数。
    let finals = sentences.filter(\.isFinal)
    let rows = zip(LiveTranscriptRowID.rows(for: finals), finals).enumerated()
      .sorted {
        let (a, b) = ($0.element.1, $1.element.1)
        return (a.t1, a.t0, $0.offset) < (b.t1, b.t0, $1.offset)
      }
    var numberings = tracks.map { _ in SpeakerNumbering() }
    var labels = tracks.map { _ in [SpeakerTimeline.FinalLabel]() }
    for (row, sentence) in rows.map(\.element) {
      guard let track = tracks.firstIndex(where: { $0.source == sentence.source }) else { continue }
      let next = numberings.reduce(1) { $0 + $1.numbers.count }
      let decision = numberings[track].attributeFinal(
        from: sentence.t0, to: sentence.t1, in: tracks[track].timeline, next: next)
      if case .speaker(let number) = decision {
        labels[track].append(.init(t0: row.t0, occurrence: row.occurrence, number: number))
      }
    }
    return Self(tracks: tracks.indices.map { index in
      var timeline = tracks[index].timeline
      timeline.numbers = numberings[index].table
      timeline.finalLabels = labels[index]
      return Track(source: tracks[index].source, timeline: timeline)
    })
  }

  func timeline(of source: AudioSource) -> SpeakerTimeline? {
    tracks.first { $0.source == source }?.timeline
  }

  var summary: SpeakerDiarizationSummary? {
    guard let model = tracks.first?.timeline.model else { return nil }
    return SpeakerDiarizationSummary(
      model: model.id, preset: model.preset, assetRevision: model.assetRevision,
      numberCount: tracks.reduce(0) { $0 + $1.timeline.numbers.count },
      coveredSeconds: tracks.map(\.timeline.coveredUntil).max() ?? 0)
  }
}

/// 核对过的分人结果。坏一处就整份不用，不让重复键触发字典构造异常。
struct SentenceSpeakers: Sendable {
  private struct Track {
    let timeline: SpeakerTimeline
    var numbers: [Int: Int] = [:]
    var finals: [LiveTranscriptRowID: Int] = [:]

    init?(_ track: LocalSpeakers.Track, maximum: Int) {
      let timeline = track.timeline
      guard timeline.version == 1, timeline.coveredUntil >= 0, timeline.frameSeconds > 0,
        timeline.intervals.allSatisfy({
          (0..<8).contains($0.slot) && $0.t0 >= 0 && $0.t1 > $0.t0
        })
      else { return nil }
      self.timeline = timeline
      for entry in timeline.numbers {
        guard (0..<8).contains(entry.slot), (1...maximum).contains(entry.number),
          numbers[entry.slot] == nil, !numbers.values.contains(entry.number)
        else { return nil }
        numbers[entry.slot] = entry.number
      }
      for label in timeline.finalLabels ?? [] {
        let row = LiveTranscriptRowID(source: track.source, t0: label.t0, occurrence: label.occurrence)
        guard label.t0 >= 0, label.occurrence >= 0, numbers.values.contains(label.number),
          finals[row] == nil
        else { return nil }
        finals[row] = label.number
      }
    }

    func number(for row: LiveTranscriptRowID, until end: TimeInterval) -> Int? {
      // 0.20 秒的区间可能在下一批才补回句尾，不能用最终时间线推翻会中的定稿。
      if let number = finals[row] { return number }
      guard case .speaker(let number) = timeline.attribute(from: row.t0, to: end, numbers: numbers)
      else { return nil }
      return number
    }
  }

  private var tracks: [AudioSource: Track] = [:]
  /// 核对通过才有。
  private(set) var file: LocalSpeakers?
  /// 为什么没用上这份旁路。
  private(set) var fallback: String?

  init(_ bytes: Data?) {
    guard let bytes else { fallback = "missing"; return }
    let decoder = JSONDecoder()
    let file: LocalSpeakers
    if let timeline = try? decoder.decode(SpeakerTimeline.self, from: bytes) {
      guard timeline.version == 1 else { fallback = "unknownVersion"; return }
      file = LocalSpeakers(version: 1, tracks: [.init(source: .others, timeline: timeline)])
    } else if let several = try? decoder.decode(LocalSpeakers.self, from: bytes) {
      guard several.version == 2 else { fallback = "unknownVersion"; return }
      file = several
    } else {
      fallback = "invalid"
      return
    }
    var tracks: [AudioSource: Track] = [:]
    var issued = Set<Int>()
    for entry in file.tracks {
      guard tracks[entry.source] == nil, let track = Track(entry, maximum: file.version == 1 ? 8 : .max),
        issued.isDisjoint(with: track.numbers.values)
      else { fallback = "invalid"; return }
      issued.formUnion(track.numbers.values)
      tracks[entry.source] = track
    }
    guard !tracks.isEmpty else { fallback = "invalid"; return }
    self.tracks = tracks
    self.file = file
  }

  /// 每句是谁，只在这里算。只有「只有我」加来自麦克风，才是「我」。
  func speaker(
    of row: LiveTranscriptRowID, until end: TimeInterval, microphone: MicrophoneSpeakers?
  ) throws -> SentenceSpeaker {
    if row.source == .me {
      if microphone == .onlyMe { return .me }
      guard tracks[.me] != nil else { throw MicrophoneSpeakersMissing() }
    }
    return tracks[row.source]?.number(for: row, until: end).map(SentenceSpeaker.number) ?? .unknown
  }
}
