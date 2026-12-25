/// 能取的几样。
enum ContentKind: String, CaseIterable {
  case transcript = "完整转写"
  case live = "会中转写"
  case minutes = "纪要"
  case notes = "补充记录"
  case dictionary = "词典"

  var flag: String {
    switch self {
    case .transcript: "--transcript"
    case .live: "--live"
    case .minutes: "--minutes"
    case .notes: "--notes"
    case .dictionary: "--dictionary"
    }
  }

  /// 文件名里的叫法。
  var fileLabel: String { self == .transcript ? "原稿" : rawValue }
}
