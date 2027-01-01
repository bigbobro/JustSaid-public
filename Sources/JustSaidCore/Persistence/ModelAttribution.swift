import Foundation

/// 发给模型时每句话算谁说的，只在内存里算。发送、归属摘要和把编号换回名字都从这一份取，三处对得上。
/// 出站前的核对不用它，另从库里的记录算一遍（`OutboundSpeakerCheck`）。
package struct ModelAttribution: Equatable, Sendable {
  package struct Segment: Equatable, Sendable {
    /// 原句正文的 UTF-8 字节。
    package let range: Range<Int>
    package let label: String
  }

  /// 说话人和原文不同，或要分成几段发的句子。键是原行键。
  package internal(set) var segments: [String: [Segment]] = [:]
  /// 照这份归属生成的内容里，编号对应的本机名字。同一个编号对得上几个人的没有。
  package private(set) var names: [String: String] = [:]
  /// 归属摘要，只有指纹：正文、改过的每一段到哪为止、是哪个人、用哪个编号。换了人而编号没变也会不同，
  /// 只改名册里的名字、自动认出谁、标「我」和排除都不变，后两样另有指纹。
  package private(set) var digest: String
  /// 现在有没有哪几个字不跟随原编号。
  package private(set) var hasCorrections = false
  /// 只改过一句里的几个字，或者改过又恢复了，都算。
  private var hasPartialEdits = false
  /// 现在有没有人用临时编号。
  private var hasTemporaryNumbers = false

  /// 没有更正的稿子。
  init(fingerprint: String?, names: [String: String] = [:]) {
    digest = Self.digest([[fingerprint ?? ""]])
    self.names = names
  }

  /// 这是哪个人。只用来区分，不写盘、不发送。
  private enum Identity: Hashable {
    case me, label(String), person(UUID)
    case typed(String, name: String)

    var token: [String] {
      switch self {
      case .me: ["me"]
      case .label(let label): ["label", label]
      case .person(let id): ["person", id.uuidString]
      case .typed(let key, let name): ["typed", key, name]
      }
    }
  }

  init(
    _ entry: LocalSpeakerNames, presentation: LocalSpeakerNames.Presentation, transcript: String, fingerprint: String,
    profileName: (UUID) -> String? = MeetingPaths.profileName
  ) {
    self.init(fingerprint: fingerprint, names: presentation.references)
    hasPartialEdits = !entry.spans.isEmpty
    guard !presentation.attributions.isEmpty || !entry.selfLabels.isEmpty else { return }
    let lines = TranscriptSpeakerNaming.rows(in: transcript).compactMap { row -> TranscriptSpeechLine? in
      if case .speech(let line) = row { return line }
      return nil
    }
    let labels = Set(lines.map(\.originalSpeaker))
    let display = presentation.metadata.speakerNames ?? [:]
    let me = TranscriptSpeakerNaming.selfSpeakerLabel
    func isMe(_ label: String) -> Bool { label == me || entry.isMe(label) }
    // 用户亲手绑的才算，自动认出来的不算；绑了几个编号的不从里面挑。
    let bound = Dictionary(grouping: entry.pickedLabels.filter { labels.contains($0.key) && !isMe($0.key) }, by: \.value)
      .compactMapValues { $0.count == 1 ? $0[0].key : nil }
    var numbers = AnonymousNumbers(labels)
    var assigned: [Identity: String] = [:]
    var found: [String: (who: Identity, name: String?)] = [:]
    var ambiguous: Set<String> = []
    var fields = [[fingerprint]]

    func number(_ who: Identity) -> String {
      switch who {
      case .me: return me
      case .label(let label): return label
      case .person(let id) where bound[id] != nil: return bound[id]!
      case .person, .typed:
        if let number = assigned[who] { return number }
        let number = numbers.next()
        assigned[who] = number
        return number
      }
    }
    func record(_ who: Identity, _ name: String?, for number: String) {
      if let prior = found[number], prior.who != who { ambiguous.insert(number) } else { found[number] = (who, name) }
    }

    for line in lines {
      let key = line.overrideKey, original = line.originalSpeaker
      let parts = presentation.attributions[key]?.parts
        ?? [.init(range: 0..<line.text.utf8.count, target: .original, source: .original, name: "")]
      var owners: [(who: Identity, end: Int)] = []
      var sent: [Segment] = []
      for part in parts {
        let who: Identity =
          switch part.target {
          case .original: .label(original)
          case .label(let label) where labels.contains(label) || isMe(label): .label(label)
          case .text(let name) where name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty: .label(original)
          case .person(let id, _), .profile(let id): .person(id)
          case .label(let name), .text(let name):
            if case .span(let edit) = part.source { .typed(edit.uuidString, name: name) } else { .typed(key, name: name) }
          }
        let number = number(who)
        if case .label(let label) = who {
          // 原编号自己的字，本机显示谁就是谁；明确选了编号的，跟这个编号的名字，不跟按句认出的。
          if isMe(label) {
            record(.me, me, for: label)
          } else if entry.names[label] == nil,
            let hit = (part.target == .original ? entry.automaticLines[key] : nil) ?? entry.automaticLabels[label] {
            record(.person(hit.profileID), profileName(hit.profileID), for: label)
          } else {
            record(entry.pickedLabels[label].map(Identity.person) ?? who, display[label], for: label)
          }
        } else {
          // 手填的「我」「发言人 2」写进纪要会被当成本人或原来的 2 号，留着临时编号。
          record(who, TranscriptSpeakerNaming.isBareSpeakerLabel(part.name) ? nil : part.name, for: number)
        }
        if owners.last?.who == who { owners[owners.count - 1].end = part.range.upperBound }
        else { owners.append((who, part.range.upperBound)) }
        let label = if case .label(let label) = who, isMe(label) { me } else { number }
        if let last = sent.last, last.label == label {
          sent[sent.count - 1] = .init(range: last.range.lowerBound..<part.range.upperBound, label: label)
        } else {
          sent.append(.init(range: part.range, label: label))
        }
      }
      if sent.count > 1 || sent.first.map({ $0.label != original }) == true { segments[key] = sent }
      if owners.contains(where: { $0.who != .label(original) }) {
        hasCorrections = true
        fields.append([key] + owners.flatMap { ["\($0.end)", number($0.who)] + $0.who.token })
      }
    }
    hasTemporaryNumbers = !assigned.isEmpty
    guard hasCorrections else { return }
    digest = Self.digest(fields)
    names = found.filter { !ambiguous.contains($0.key) }.compactMapValues(\.name)
  }

  /// 生成时记下的摘要和现在对不对得上。以前没记的，不知道写在整句更正之前还是之后，不说它变了；
  /// 只改几个字是记摘要以后才有的，改过就算变了。
  package func matches(_ recorded: String?) -> Bool { recorded.map { $0 == digest } ?? !hasPartialEdits }

  /// 旧问答能不能带进追问。没记摘要的，旧回答里的临时编号可能是另一个人，这场现在也用到就不带。
  package func continues(_ recorded: String?) -> Bool {
    matches(recorded) && (recorded != nil || !hasTemporaryNumbers)
  }

  private static func digest(_ fields: [[String]]) -> String {
    // 用长度隔开，名字里有什么字都不会和别的字段混在一起。
    let text = fields.map { $0.map { "\($0.utf8.count):\($0)" }.joined(separator: ",") }.joined(separator: "\n")
    return MinutesFingerprint.hex(of: Data(text.utf8))
  }
}

/// 不属于任何原编号的人用的编号：从原稿最大的编号往后数，跳过已有的。
struct AnonymousNumbers {
  private let taken: Set<Int>
  private var last: Int

  init(_ labels: Set<String>) {
    taken = Set(labels.compactMap(TranscriptSpeakerNaming.speakerNumber))
    last = taken.max() ?? 0
  }

  mutating func next() -> String {
    repeat {
      // 原始标签已到 Int.max 时从 1 找空号，不加溢出。
      last = last == Int.max ? 1 : last + 1
    } while taken.contains(last)
    return "发言人 \(last)"
  }
}

/// 库里的更正照抄一份，给出站核对用。不认名字，不分配编号，也不经过显示和发送用的归属。
struct SpeakerRecords: Sendable {
  enum Speaker: Hashable, Sendable {
    case label(String), person(UUID), once(String)
  }

  struct Part: Sendable {
    let end: Int
    let speaker: Speaker
  }

  /// 有更正的句子依次到哪个字节为止、记的是谁。
  var lines: [String: [Part]] = [:]
  /// 用户标成「我」的编号。说过「不是我」的不算，两边都记着就是库坏了。
  var mine: Set<String> = []
  /// 用户亲手绑到名册的编号。
  var bound: [String: UUID] = [:]
}

extension MeetingTranscriptSnapshot {
  /// 照 `recorded` 这份归属写的内容里，编号对应的本机名字。以前没记的，那时更正过的句子用的是另一套编号，
  /// 只按原编号认，认不准的留着编号。
  package func speakerNames(attribution recorded: String?) -> [String: String] {
    recorded == nil ? referenceNames : modelAttribution.names
  }
}
