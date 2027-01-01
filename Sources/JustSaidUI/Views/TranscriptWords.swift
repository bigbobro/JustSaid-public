import AppKit
import JustSaidCore

/// 一段原话里选中的字。只有整段落在这段正文里、两头都是完整的字才有，不取整，也不按文字去找。
struct TranscriptWords: Equatable {
  let line: TranscriptSpeechLine
  /// 在 `line.text` 里的 UTF-8 字节。
  let range: Range<Int>
  /// 菜单和输入条里引的字。分了行的那一行，行首的标点已经显示到上一行。
  private let quoted: Range<Int>

  /// `selection` 从这段正文的第一个字算起，按 UTF-16。带到的时间、名字和段末的换行不算。
  init?(line: TranscriptSpeechLine, selection: NSRange) {
    let text = line.text, count = text.utf16.count
    let start = max(0, selection.location), end = min(count, NSMaxRange(selection))
    guard start < end else { return nil }
    let bounds = [start, end].map { text.utf16.index(text.startIndex, offsetBy: $0) }
    // 先确认是完整的字，再换成字节：切在半个字里时字节数是错的。
    guard bounds.allSatisfy({ String.Index($0, within: text) != nil }) else { return nil }
    let range = text.utf8.distance(from: text.startIndex, to: bounds[0])..<text.utf8.distance(from: text.startIndex, to: bounds[1])
    guard SpeakerSpan.fits(start: range.lowerBound, end: range.upperBound, in: text),
      !text[bounds[0]..<bounds[1]].allSatisfy(\.isWhitespace)
    else { return nil }
    self.init(line: line, range: range, quoted: range)
  }

  /// 分行以后的一行。
  init(_ turn: TranscriptTurn, of line: TranscriptSpeechLine) {
    self.init(line: line, range: turn.covered, quoted: turn.shown)
  }

  fileprivate init(line: TranscriptSpeechLine, range: Range<Int>, quoted: Range<Int>) {
    self.line = line
    self.range = range
    self.quoted = quoted
  }

  static func whole(_ line: TranscriptSpeechLine) -> Self {
    let all = 0..<line.text.utf8.count
    return .init(line: line, range: all, quoted: all)
  }

  var isWholeLine: Bool { range == 0..<line.text.utf8.count }

  /// 超过 10 个字时取前 8 个。
  var quote: String {
    let words = line.text.utf8Slice(quoted)
    return "「" + (words.count > 10 ? words.prefix(8) + "…" : words) + "」"
  }

  /// 菜单第一行和输入条里问的那句。
  var question: String { quote + "是谁说的" }
  static let wholeQuestion = "这段是谁说的"
}

extension String {
  fileprivate func utf8Slice(_ range: Range<Int>) -> Substring {
    self[utf8.index(startIndex, offsetBy: range.lowerBound)..<utf8.index(startIndex, offsetBy: range.upperBound)]
  }
}

/// 一段里有几个人时，正文按人分行。这是其中一行。只管显示，归属和原话不变。
struct TranscriptTurn: Equatable, Sendable {
  let person: LineAttribution.Person
  let name: String
  /// 选的是哪个编号，手填的和名册的人没有。
  let label: String?
  /// 他说的字，UTF-8 字节。
  private var own: Range<Int>
  /// 显示在这一行的字。各行相接，拼起来就是原话。
  private(set) var shown: Range<Int>
  /// 同一段里还有别人也叫这个名字。
  private(set) var isNameShared = false

  /// 改这一行时改哪些字：他说的，加上显示在这一行的。
  var covered: Range<Int> { min(own.lowerBound, shown.lowerBound)..<max(own.upperBound, shown.upperBound) }

  /// 悬停和读屏写的名字。
  var title: String {
    guard isNameShared, let label, label != name else { return name }
    return "\(name)（\(label)）"
  }

  /// 不用分行的是空的。行首的标点和空格显示在上一行末尾，只有标点的部分不单独成行。
  static func turns(of line: TranscriptSpeechLine) -> [TranscriptTurn] {
    guard let runs = line.attribution?.runs, runs.count > 1 else { return [] }
    var turns: [TranscriptTurn] = []
    for run in runs {
      let words = line.text.utf8Slice(run.range)
      let isBare = words.allSatisfy { $0.isWhitespace || $0.isPunctuation }
      guard let last = turns.indices.last else {
        guard !isBare else { continue }
        turns.append(.init(run, shown: 0..<run.range.upperBound))
        continue
      }
      let end = run.range.upperBound
      if isBare || (turns[last].person == run.person && turns[last].name == run.name) {
        turns[last].own = turns[last].own.lowerBound..<end
        turns[last].shown = turns[last].shown.lowerBound..<end
      } else {
        let start = run.range.lowerBound + words.prefix { endsLine($0) }.utf8.count
        turns[last].shown = turns[last].shown.lowerBound..<start
        turns.append(.init(run, shown: start..<end))
      }
    }
    guard turns.count > 1 else { return [] }
    let people = Dictionary(grouping: turns, by: \.name).mapValues { Set($0.map(\.person)).count }
    for index in turns.indices { turns[index].isNameShared = people[turns[index].name, default: 0] > 1 }
    return turns
  }

  private init(_ run: LineAttribution.Run, shown: Range<Int>) {
    person = run.person
    name = run.name
    label = run.label
    own = run.range
    self.shown = shown
  }

  /// 该留在上一行末尾的。开头的引号、括号，和「@」「#」这类跟着后面的字走。
  private static func endsLine(_ character: Character) -> Bool {
    character.isWhitespace || "。，、！？；：…—～·》」』）】〉”’.,!?;:)]}".contains(character)
  }
}

extension TranscriptSpeechLine {
  /// 右栏正在看 `speaker`，他在这段里说的几处字。整段都是他说的是空的。
  func places(of speaker: String) -> [TranscriptWords] {
    guard let runs = attribution?.runs, runs.count > 1 else { return [] }
    let turns = TranscriptTurn.turns(of: self)
    if turns.isEmpty, speakerNow(in: nil)?.name == speaker { return [] }
    let shown = turns.filter { $0.name == speaker }.map { TranscriptWords($0, of: self) }
    // 只有标点归他的，正文里没有单独一行。
    return shown.isEmpty
      ? runs.filter { $0.name == speaker }.map { .init(line: self, range: $0.range, quoted: $0.range) } : shown
  }

  /// 这些字现在是谁说的，没给范围就是整段。几个人说的没有，标点和空格不算。编号和名册的人认得准，其余只有名字。
  func speakerNow(in range: Range<Int>?) -> SpeakerLineChoices.Now? {
    if let attribution {
      let touched = attribution.runs.filter { range?.overlaps($0.range) != false }
      let spoken = touched.filter { run in
        !text.utf8Slice(range.map { run.range.clamped(to: $0) } ?? run.range).allSatisfy { $0.isWhitespace || $0.isPunctuation }
      }
      let people = spoken.isEmpty ? touched : spoken
      guard let run = people.first, Set(people.map(\.person)).count == 1 else { return nil }
      if case .known(let id) = run.person { return (run.name, nil, id) }
      // 整句的名字是按句自动写上的，不算选了原来的编号。
      return (run.name, run.target == .original && hasOverride ? nil : run.label, nil)
    }
    return switch correctedTo {
    case .label(let label): (speaker, label, nil)
    case .person(let id, _), .profile(let id): (speaker, nil, id)
    case .text: (speaker, nil, nil)
    case .original, nil: (speaker, hasOverride ? nil : originalSpeaker, nil)
    }
  }
}

/// 改给谁，和菜单里写的名字。
struct SpeakerWordsTarget: Equatable {
  let target: SpeakerSpan.Target
  let name: String
}

/// 打开菜单那一刻的能力。动作里带着那时的手改底稿，晚到的点按不会盖掉别处刚存的。
struct TranscriptWordsEditing {
  /// 稿子只读、正在登记声音时不能改，选着字右键只有「复制」。
  let isEnabled: Bool
  let onAssign: (TranscriptWords, SpeakerWordsTarget) -> Void
  let onRequestName: (TranscriptWords) -> Void
  let onClearUnusable: (TranscriptSpeechLine) -> Void
}

extension NSColor {
  /// 不进纪要的字。
  static let excludedTranscript = NSColor(Tokens.V1.Color.ink2).withAlphaComponent(0.45)
}

/// 发言人记录坏了的那段下面的一行提示。画出来的，不在正文里。按列宽折行，量过的留着。
final class TranscriptUnusableNote {
  static let message = "这段改过发言人，但记录坏了。请重新选字改。"
  private static let clear = "清除"
  private let storage = NSTextStorage()
  private let manager = NSLayoutManager()
  private let container = NSTextContainer(size: .zero)
  private let clearRange: NSRange
  private var height: CGFloat = 0

  init(scale: CGFloat) {
    let style = NSMutableParagraphStyle()
    let meta = Tokens.V1.Text.meta
    style.minimumLineHeight = (meta.lineHeight * scale).rounded()
    func text(_ string: String, _ color: NSColor) -> NSAttributedString {
      NSAttributedString(
        string: string,
        attributes: [.font: NSFont.systemFont(ofSize: meta.size * scale), .foregroundColor: color, .paragraphStyle: style])
    }
    storage.append(text(Self.message + "\u{3000}", NSColor(Tokens.V1.Color.warn)))
    clearRange = NSRange(location: storage.length, length: Self.clear.utf16.count)
    storage.append(text(Self.clear, NSColor(Tokens.V1.Color.accent)))
    container.lineFragmentPadding = 0
    manager.addTextContainer(container)
    storage.addLayoutManager(manager)
  }

  func height(in width: CGFloat) -> CGFloat {
    guard width > 0 else { return 0 }
    if container.size.width != width || height == 0 {
      container.size = CGSize(width: width, height: .greatestFiniteMagnitude)
      manager.ensureLayout(for: container)
      height = manager.usedRect(for: container).height.rounded(.up)
    }
    return height
  }

  func draw(in rect: NSRect) {
    _ = height(in: rect.width)
    manager.drawGlyphs(forGlyphRange: manager.glyphRange(for: container), at: rect.origin)
  }

  /// 「清除」在哪，四周放宽一点好点中。
  func clearRect(in rect: NSRect) -> NSRect {
    _ = height(in: rect.width)
    let glyphs = manager.glyphRange(forCharacterRange: clearRange, actualCharacterRange: nil)
    return manager.boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: rect.minX, dy: rect.minY)
      .insetBy(dx: -Tokens.V1.Space.s2xs, dy: -Tokens.V1.Space.s2xs)
  }
}
