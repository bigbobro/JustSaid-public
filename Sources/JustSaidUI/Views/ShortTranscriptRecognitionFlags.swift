import Foundation
import JustSaidCore

enum ShortTranscriptRecognitionFlags {
  private struct LineTime: Hashable {
    let speaker: String
    let second: TimeInterval
  }

  static func indexes(
    in rows: [TranscriptDisplayRow], metadata: MeetingMetadata, source: VerifiedTranscriptSource
  ) -> Set<Int> {
    // A rerun can write its language decision before replacing the old transcript.
    // 会中速记稿不标:语言判定与声学观测都是云端转写留下的,对这份正文不成立(post-meeting-transcription-modes
    // 票 06)。只排除已验证会中速记;来源不确定的旧会议照旧可标。
    guard source != .liveTranscript, metadata.status == .completed,
      metadata.batchLanguageDecision == .chinese || metadata.batchLanguageDecision == .english,
      let observations = metadata.speakerAcousticObservations
    else { return [] }

    var linesByTime: [LineTime: [TranscriptSpeechLine]] = [:]
    for case .speech(let line) in rows {
      guard let seconds = TranscriptAnchor(timecode: line.timestamp).seconds else { continue }
      let time = LineTime(speaker: line.originalSpeaker, second: seconds)
      linesByTime[time, default: []].append(line)
    }

    var flagged: Set<Int> = []
    for (speaker, segments) in observations {
      let segmentsBySecond = Dictionary(grouping: segments, by: { floor($0.t0) })
      for (second, matches) in segmentsBySecond where matches.count == 1 {
        let segment = matches[0]
        // The vendor reports millisecond boundaries. Rounding the difference keeps a nominal
        // 1,000 ms utterance out even when subtracting its endpoints rounds down by a few bits.
        let milliseconds = ((segment.t1 - segment.t0) * 1_000).rounded()
        guard segment.t1 >= segment.t0, milliseconds < 1_000,
          let lines = linesByTime[LineTime(speaker: speaker, second: second)], lines.count == 1,
          isOnlyKanaOrHangul(lines[0].text)
        else { continue }
        flagged.insert(lines[0].index)
      }
    }
    return flagged
  }

  private static func isOnlyKanaOrHangul(_ text: String) -> Bool {
    let letters = text.unicodeScalars.filter {
      !CharacterSet.whitespacesAndNewlines.contains($0) && !CharacterSet.punctuationCharacters.contains($0)
    }
    let normalized = String(String.UnicodeScalarView(letters)).precomposedStringWithCompatibilityMapping
    // Foundation's ICU kana properties also match prolonged-sound and combining voicing marks.
    // A run made up solely of those marks can match. Punctuation alone is stripped above.
    let pattern = #"\A(?:(?=.*[\p{Hiragana}\p{Katakana}])[ー\u3099\u309A\p{Hiragana}\p{Katakana}]+|\p{Hangul}+)\z"#
    return normalized.range(of: pattern, options: .regularExpression) != nil
  }
}
