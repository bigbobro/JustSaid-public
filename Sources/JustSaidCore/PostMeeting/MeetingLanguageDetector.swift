import Foundation

public enum MeetingLanguageDetector {
  /// 拉丁字母占九成判英文;日文假名或韩文谚文占一成以上判 `.autoLang`,交给火山自动判语种;
  /// 拉丁字母不到一成判中文;其余是中英混说。假名谚文以前算进中文,日语会议因此按 zh-CN
  /// 精转(2026-11-29)。
  /// 只认假名谚文、不认其他文字:速记常把印度口音英语写成天城文,真实会议库里最高占两成,
  /// 算进来会把印度客户的英文会交给火山自判(它的清单里有同用天城文的尼泊尔语)。
  /// 中文会议偶尔冒出的假名谚文(Qwen 幻觉)在真实会议库里不到 1%,一成的门槛留足余量。
  public static func detect(
    _ segments: [TranscriptSegment]
  ) -> BatchLanguageDecision {
    var latinCount = 0
    var hanCount = 0
    var kanaHangulCount = 0

    for scalar in segments.filter(\.isFinal).flatMap(\.text.unicodeScalars) {
      if isLatin(scalar.value) {
        latinCount += 1
      } else if isHan(scalar.value) {
        hanCount += 1
      } else if isKanaOrHangul(scalar.value) {
        kanaHangulCount += 1
      }
    }

    let total = latinCount + hanCount + kanaHangulCount
    guard total > 0 else {
      return .auto
    }
    if Double(latinCount) / Double(total) >= 0.9 {
      return .english
    }
    if Double(kanaHangulCount) / Double(total) >= 0.1 {
      return .autoLang
    }
    // 与旧判据「汉字(含假名谚文)占九成」等价。
    if Double(latinCount) / Double(total) <= 0.1 {
      return .chinese
    }
    return .auto
  }

  private static func isLatin(_ value: UInt32) -> Bool {
    (0x0041...0x005A).contains(value)
      || (0x0061...0x007A).contains(value)
      || (0x00C0...0x024F).contains(value)
      || (0x1E00...0x1EFF).contains(value)
      || (0xFF21...0xFF3A).contains(value)
      || (0xFF41...0xFF5A).contains(value)
  }

  private static func isHan(_ value: UInt32) -> Bool {
    (0x2E80...0x2FDF).contains(value)
      || (0x3400...0x4DBF).contains(value)
      || (0x4E00...0x9FFF).contains(value)
      || (0xF900...0xFAFF).contains(value)
      || (0x20000...0x2FA1F).contains(value)
  }

  private static func isKanaOrHangul(_ value: UInt32) -> Bool {
    (0x1100...0x11FF).contains(value)
      || (0x3040...0x30FF).contains(value)
      || (0x3130...0x318F).contains(value)
      || (0x31F0...0x31FF).contains(value)
      || (0xA960...0xA97F).contains(value)
      || (0xAC00...0xD7AF).contains(value)
      || (0xD7B0...0xD7FF).contains(value)
  }
}
