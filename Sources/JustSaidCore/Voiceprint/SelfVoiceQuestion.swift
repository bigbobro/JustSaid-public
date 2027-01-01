import Foundation

/// 问「发言人 7 是你吗？」：把每个编号独自说话的声音平均起来，看哪个最像登记过的你。只问，从不自己写「我」。
///
/// 做法和数字照 2026-12-24 实验看分前定稿的那一份，不调。单独一个版本：
/// VoiceprintQuality 的版本随档案保存，改了大家登记过的声音会全部失效。
struct SelfVoiceQuestion: Sendable {
  static let v1 = SelfVoiceQuestion()
  let version = "ask-self-v1"
  var minimumPieceSeconds = 3.0
  let maximumPieceSeconds = 6.0
  let edgeSeconds = 0.25
  /// 同一个人停顿不到这么久、中间没有别人出声，算连着说。
  let pauseSeconds = 0.6
  /// 一段里的人声不满这么多秒，这一段不算。
  let minimumPieceSpeech = 1.5
  let minimumLikeness = 0.40
  let minimumLead = 0.15
  let minimumSpeech = 10.0

  struct Piece: Hashable, Sendable {
    let slot: Int
    let seconds: Range<Double>
  }

  /// 一段的声音，和里面有多少秒人声。不管前后像不像、清不清楚。
  struct Sound: Sendable {
    let vector: [Float]
    let speech: Double
  }

  /// 分出来的一个人，和登记的你比一次的结果。只在内存里，不写盘、不进日志。
  struct Candidate: Sendable {
    let slot: Int
    let likeness: Double
    let speech: Double
  }

  /// 一个人独自说话的各段，按时间排好。`others` 是同一刻也在响的另一路，那边有人说话时不算独自。
  /// 每 10 毫秒看一格，和实验一样。没分到人的那几段不知道是谁，当作有别人。
  func pieces(of timeline: SpeakerTimeline, besides others: [SpeakerTimeline] = []) -> [Piece] {
    let nobody = -1, several = -2
    var frames = [Int](repeating: nobody, count: Int(max(0, timeline.coveredUntil) * 100) + 1)
    func mark(_ start: Double, _ end: Double, _ who: Int) {
      let first = max(0, Int(start * 100)), last = min(frames.count, Int(end * 100))
      guard first < last else { return }
      for index in first..<last where frames[index] != who { frames[index] = frames[index] == nobody ? who : several }
    }
    for interval in timeline.intervals { mark(interval.t0, interval.t1, interval.slot) }
    for other in others { for interval in other.intervals { mark(interval.t0, interval.t1, several) } }
    for gap in timeline.uncovered + others.flatMap(\.uncovered) { mark(gap.t0, gap.t1, several) }

    var result: [Piece] = []
    var run: (slot: Int, start: Int, end: Int)?
    func cut() {
      guard let done = run else { return }
      run = nil
      var start = Double(done.start) / 100 + edgeSeconds
      let end = Double(done.end) / 100 - edgeSeconds
      while end - start >= minimumPieceSeconds {
        let stop = min(end, start + maximumPieceSeconds)
        result.append(Piece(slot: done.slot, seconds: start..<stop))
        start = stop
      }
    }
    var index = 0
    while index < frames.count {
      let who = frames[index]
      let end = frames[index...].firstIndex { $0 != who } ?? frames.count
      if who >= 0 {
        if let open = run, open.slot == who, Double(index - open.end) < pauseSeconds * 100 {
          run = (who, open.start, end)
        } else {
          cut()
          run = (who, index, end)
        }
      } else if who == several {
        cut()
      }
      index = end
    }
    cut()
    return result
  }

  /// 各段按人声时长加权平均，再和登记的声音比一次。
  func candidate(_ slot: Int, _ sounds: [Sound], me: [Float]) -> Candidate? {
    var sum = [Double](repeating: 0, count: me.count)
    for sound in sounds where sound.vector.count == me.count {
      for index in sum.indices { sum[index] += Double(sound.vector[index]) * sound.speech }
    }
    let own = me.map(Double.init)
    func dot(_ a: [Double], _ b: [Double]) -> Double { zip(a, b).reduce(0) { $0 + $1.0 * $1.1 } }
    let scale = (dot(sum, sum) * dot(own, own)).squareRoot()
    guard scale > 0 else { return nil }
    return Candidate(slot: slot, likeness: dot(sum, own) / scale, speech: sounds.reduce(0) { $0 + $1.speech })
  }

  /// 该问哪一个。要够像、比第二像的高出一截、自己说得够久；只有一个人时不看领先。一场最多一个。
  func pick(_ candidates: [Candidate]) -> Int? {
    let ranked = candidates.sorted { $0.likeness > $1.likeness }
    guard let first = ranked.first, first.likeness >= minimumLikeness, first.speech >= minimumSpeech,
      ranked.count == 1 || first.likeness - ranked[1].likeness >= minimumLead
    else { return nil }
    return first.slot
  }
}

extension VoiceprintRecognition {
  /// 这份本机稿里听着像本人的编号，没有就是 nil。导入的录音只有一路；自己录的只在麦克风里找，
  /// 电脑里的声音像你多半是回声。选了「只有我」的麦克风本来就是「我」，不用问。
  static func labelLikeMe(
    _ me: VoiceprintProfile, inputs: ImportInputs, paths: MeetingPaths, fingerprint: String,
    microphone: MicrophoneSpeakers?, mixed: Set<String> = [], engine: any VoiceprintListening
  ) async throws -> String? {
    guard microphone != .onlyMe else { return nil }
    let (prepared, _) = try republished(
      inputs: inputs, paths: paths, fingerprint: fingerprint, microphone: microphone)
    let source: AudioSource = microphone == nil ? .others : .me
    let tracks = prepared.speakers?.tracks ?? []
    guard let timeline = prepared.timeline(of: source, leavingOut: mixed) else { return nil }
    let rules = SelfVoiceQuestion.v1
    let others = tracks.filter { $0.source != source }.map(\.timeline)
    let heard = try await hear(rules.pieces(of: timeline, besides: others), in: paths.audio(of: source), engine: engine)
    let candidates = Dictionary(grouping: heard, by: \.piece.slot).compactMap {
      rules.candidate($0.key, $0.value.map(\.sound), me: me.fused)
    }
    guard let slot = rules.pick(candidates), let number = timeline.numbers.first(where: { $0.slot == slot })?.number
    else { return nil }
    return SentenceSpeaker.number(number).label
  }

  /// 顺着录音把各段听一遍。人声太短的那几段不要。
  static func hear(
    _ pieces: [SelfVoiceQuestion.Piece], in file: URL, engine: any VoiceprintListening
  ) async throws -> [(piece: SelfVoiceQuestion.Piece, sound: SelfVoiceQuestion.Sound)] {
    var audio = ForwardAudio(file: file)
    var heard: [(piece: SelfVoiceQuestion.Piece, sound: SelfVoiceQuestion.Sound)] = []
    for piece in pieces {
      try Task.checkCancellation()
      let range = Int(piece.seconds.lowerBound * 16_000)..<Int(piece.seconds.upperBound * 16_000)
      guard let samples = try audio.read(range), let sound = try await engine.sound(mono16k: samples) else { continue }
      heard.append((piece, sound))
    }
    return heard
  }
}
