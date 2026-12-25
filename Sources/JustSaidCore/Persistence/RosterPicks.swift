import Foundation

/// 昵称框里填的是谁。「我」和点「这是我」是同一件事，不是一个名字。
package enum SpeakerChoice: Equatable, Sendable {
  case me
  case person(Roster.Person)
  /// 手打的字，不跟着谁变。空的就是清空。
  case typed(String)
}

/// 列表里的一行：「我」或认识的人。按编号认，同名的各是各的。
package struct RosterCandidate: Identifiable, Equatable, Sendable {
  package let person: Roster.Person
  package let isMe: Bool
  /// 同名、又没有客户和叫法可分，要写加入日期。
  package let needsDate: Bool
  /// 同一天加进来的还有一个，日期后面再写几点。
  package let needsTime: Bool
  package var id: UUID { person.id }
  package var choice: SpeakerChoice { isMe ? .me : .person(person) }
}

extension Roster {
  /// 能选的人：「我」在最前，最近选过的在前，其余按名字。`offersMe` 只在能标「这是我」的地方为真。
  /// 名字和叫法都搜得到。
  package func candidates(matching query: String = "", offersMe: Bool) -> [RosterCandidate] {
    let query = Self.trimmed(query)
    let sorted = pickable.sorted {
      if $0.lastPicked != $1.lastPicked { return ($0.lastPicked ?? .distantPast) > ($1.lastPicked ?? .distantPast) }
      let order = $0.name.compare($1.name, options: [.numeric, .caseInsensitive], locale: Self.pinyin)
      return order == .orderedSame ? $0.created < $1.created : order == .orderedAscending
    }
    let listed = (offersMe ? [me] : []) + sorted
    let undated = listed.filter { person in
      person.client == nil && person.aliases.isEmpty && listed.contains { $0.id != person.id && $0.name == person.name }
    }
    return listed.filter { person in
      query.isEmpty || person.allNames.contains { $0.localizedStandardContains(query) }
        || (person.id == me.id && query == TranscriptSpeakerNaming.selfSpeakerLabel)
    }.map { person in
      RosterCandidate(
        person: person, isMe: person.id == me.id, needsDate: undated.contains { $0.id == person.id },
        needsTime: undated.contains {
          $0.id != person.id && $0.name == person.name && Calendar.current.isDate($0.created, inSameDayAs: person.created)
        })
    }
  }

  /// 打完字算谁：正好和唯一一个人的名字相同才算选了他。两个同名的不替用户选，只打「我」这个字也不算。
  package func choice(for text: String, offersMe: Bool) -> SpeakerChoice {
    let text = Self.trimmed(text)
    guard !text.isEmpty, text != TranscriptSpeakerNaming.selfSpeakerLabel else { return .typed(text) }
    let same = ([me] + pickable).filter { $0.name == text }
    guard same.count == 1, let person = same.first else { return .typed(text) }
    guard person.id == me.id else { return .person(person) }
    return offersMe ? .me : .typed(text)
  }

  /// 打的字要不要给「加到名册」。
  package enum Newcomer: Equatable, Sendable {
    /// 已经有人叫这个名字，或者它本来就不是人名。
    case known
    case new
    /// 有人用它当叫法，先问是不是他。
    case alias(of: [RosterCandidate])
  }

  package func newcomer(_ text: String, offersMe: Bool) -> Newcomer {
    let text = Self.trimmed(text)
    guard !text.isEmpty, !TranscriptSpeakerNaming.isBareSpeakerLabel(text),
      !([me] + people).contains(where: { $0.name == text })
    else { return .known }
    let owners = ([me] + pickable).filter { $0.aliases.contains(text) }
    guard !owners.isEmpty else { return .new }
    return .alias(of: owners.map { RosterCandidate(person: $0, isMe: $0.id == me.id, needsDate: false, needsTime: false) })
  }

  /// 旧版里昵称就叫「我」的熟人不列，免得被读成本人。
  private var pickable: [Person] { people.filter { $0.name != TranscriptSpeakerNaming.selfSpeakerLabel } }

  private static let pinyin = Locale(identifier: "zh_CN@collation=pinyin")

  private static func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}

extension RosterStore {
  /// 新建一个没有声音的人。同名的也建，是不是同一个由调用方先问。
  package func addPerson(named name: String) throws -> Roster.Person {
    let person = Roster.Person(name: name.trimmingCharacters(in: .whitespacesAndNewlines))
    guard !TranscriptSpeakerNaming.isBareSpeakerLabel(person.name) else { throw Failure.invalid }
    try edit { $0.people.append(person) }
    return person
  }
}

extension MeetingStore {
  /// 昵称框、列表和「加到名册」都从这里存。选「我」就是点「这是我」，只有它支持的稿子能选。
  @discardableResult
  package func setSpeaker(
    _ choice: SpeakerChoice, for label: String, at paths: MeetingPaths, meetingID: UUID,
    expectedTranscriptFingerprint: String
  ) throws -> MeetingMetadata {
    switch choice {
    case .me:
      try setSpeakerIsMe(
        true, for: label, at: paths, meetingID: meetingID, expectedTranscriptFingerprint: expectedTranscriptFingerprint)
    case .person(let person):
      try setSpeakerName(
        person.name, for: label, at: paths, expectedTranscriptFingerprint: expectedTranscriptFingerprint,
        person: person.id)
    case .typed(let text):
      try setSpeakerName(text, for: label, at: paths, expectedTranscriptFingerprint: expectedTranscriptFingerprint)
    }
  }
}
