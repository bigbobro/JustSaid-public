import Foundation

package enum TermOwner: Hashable, Sendable {
  case person(UUID)
  case tag(MeetingTag)
}

package enum TermKind: String, CaseIterable, Sendable {
  case person = "人", client = "客户", project = "项目", term = "术语"
}

/// 预览用两边当时的名字、叫法和开关构造，保留这个值直到用户选择。
/// 合成两个人或术语并入名册时，在写入事务里用当前两边重建，再调用 validate。
package struct RosterMergeConsent: Equatable, Sendable {
  package typealias Side = (name: String, aliases: [String], enabled: Bool)
  package let additionalNames: [String]

  package init(_ first: Side, _ second: Side) {
    guard first.enabled != second.enabled else {
      additionalNames = []
      return
    }
    let (on, off) = first.enabled ? (first, second) : (second, first)
    var seen = Set([on.name] + on.aliases)
    additionalNames = ([off.name] + off.aliases).filter { !$0.isEmpty && seen.insert($0).inserted }
  }

  package struct Changed: LocalizedError {
    package var errorDescription: String? { "刚才有变化，请关掉重新打开。" }
  }

  package func validate(confirmed: RosterMergeConsent) throws {
    guard self == confirmed else { throw Changed() }
  }
}

package struct TermDecision: Equatable, Sendable {
  package let useDictionaryName: Bool
  package let enabled: Bool

  package let consent: RosterMergeConsent

  package init(useDictionaryName: Bool, enabled: Bool, consent: RosterMergeConsent) {
    self.consent = consent
    self.useDictionaryName = useDictionaryName
    self.enabled = enabled
  }
}

package struct TermMove: Equatable, Sendable {
  package let line: String
  package let kind: TermKind
  package var owner: TermOwner?
  package var decision: TermDecision?

  package init(line: String, kind: TermKind, owner: TermOwner? = nil, decision: TermDecision? = nil) {
    self.line = line
    self.kind = kind
    self.owner = owner
    self.decision = decision
  }

  package func mergeConsent(in roster: Roster) -> RosterMergeConsent? {
    guard let owner, let record = roster.details(owner), let entry = DictionaryEntry.parse(line) else { return nil }
    return RosterMergeConsent((entry.canonical, entry.appellations, true), record)
  }

  package func needsConfirmation(in roster: Roster) -> Bool {
    guard let owner, let record = roster.details(owner), let entry = DictionaryEntry.parse(line) else { return false }
    return !record.enabled || record.name != entry.canonical || !Set(record.aliases).isSubset(of: entry.allSpokenForms)
  }
}

enum TermFailure: LocalizedError {
  case stale, missingName, confirmation, different, duplicate

  var errorDescription: String? {
    switch self {
    case .stale: "名册或词典有变化，请重新打开再试。"
    case .missingName: "请先在「我」里填好名字。"
    case .confirmation: "请先确认合成以后要发哪些名字。"
    case .different: "要发的名字或顺序有变化，这次没有移走。"
    case .duplicate: "这个名字已经有了，请选择要并入的那一条。"
    }
  }
}

extension Roster {
  package var owners: [TermOwner] {
    ([me] + people).map { .person($0.id) } + clients.map { .tag($0.tag) } + projects.map { .tag($0.tag) }
  }

  func record(_ owner: TermOwner) -> (any SpelledEntry)? {
    switch owner {
    case .person(let id): person(id)
    case .tag(let tag) where tag.isClient: clients.first { $0.tag == tag }
    case .tag(let tag): projects.first { $0.tag == tag }
    }
  }

  package func details(_ owner: TermOwner) -> (name: String, aliases: [String], enabled: Bool)? {
    if let record = record(owner) { return (record.name, record.aliases, record.helpsSpelling) }
    if case .tag(let tag) = owner { return (tag.name, [], false) }
    return nil
  }

  mutating func updateRecord(_ owner: TermOwner, _ change: (inout any SpelledEntry) throws -> Void) throws {
    func update<T: SpelledEntry>(_ value: inout T) throws {
      var record: any SpelledEntry = value
      try change(&record)
      guard let result = record as? T else { throw RosterStore.Failure.invalid }
      value = result
    }
    switch owner {
    case .person(let id) where id == me.id:
      guard !me.name.isEmpty else { throw TermFailure.missingName }
      try update(&me)
    case .person(let id):
      guard let index = people.firstIndex(where: { $0.id == id }) else { throw TermFailure.stale }
      try update(&people[index])
    case .tag(let tag):
      add(tag)
      if tag.isClient, let index = clients.firstIndex(where: { $0.tag == tag }) {
        try update(&clients[index])
      } else if let index = projects.firstIndex(where: { $0.tag == tag }) {
        try update(&projects[index])
      }
    }
  }

  var claimed: Set<String> { Set(spelledEntries.flatMap { $0.terms.compactMap(\.canonical) }) }

  // 只补另一台新写的叫法。见过但用户删掉的，不能靠下一次同步再补回来。
  mutating func absorb(_ lines: [String]) {
    let entries = Dictionary(uniqueKeysWithValues: DictionaryEntry.parseAll(lines).map { ($0.canonical, $0) })
    func merge<T: SpelledEntry>(_ value: inout T) {
      for index in value.terms.indices {
        guard let name = value.terms[index].canonical, let entry = entries[name] else { continue }
        for alias in entry.appellations where !value.terms[index].seen.contains(alias) {
          value.terms[index].seen.append(alias)
          if value.name != alias && !value.aliases.contains(alias) { value.aliases.append(alias) }
        }
      }
    }
    merge(&me)
    for index in people.indices { merge(&people[index]) }
    for index in clients.indices { merge(&clients[index]) }
    for index in projects.indices { merge(&projects[index]) }
  }
}

extension OutboundNames {
  package func snapshot() throws -> (roster: Roster, terms: [String], returned: [String]) {
    let lines = try dictionary.rawDictionaryLines
    let current = try roster.load()
    var list = current
    list.absorb(lines)
    if list != current || !FileManager.default.fileExists(atPath: roster.location.path) {
      list = try roster.edit { $0.absorb(lines) }
    }
    let taken = list.claimed, removed = Set(list.removedTerms)
    let visible = lines.filter { line in
      guard let name = DictionaryEntry.parse(line)?.canonical else { return true }
      return !taken.contains(name)
    }
    func returned(_ line: String) -> Bool {
      DictionaryEntry.parse(line).map { removed.contains($0.canonical) } ?? false
    }
    return (list, visible.filter { !returned($0) }, visible.filter(returned))
  }

  package func undo(_ receipt: TermReceipt) throws {
    try dictionary.transact(roster: roster, undo: receipt) { _, _, _ in }
  }

  package func resolve(_ line: String, keep: Bool) throws {
    try dictionary.transact(roster: roster) { list, lines, _ in
      guard let name = DictionaryEntry.parse(line)?.canonical, list.removedTerms.contains(name),
        lines.contains(line), !list.claimed.contains(name) else { throw TermFailure.stale }
      if keep { list.removedTerms.removeAll { $0 == name } }
      else { lines.removeAll { DictionaryEntry.parse($0)?.canonical == name } }
    }
  }

  package func editTerms(adding: [String], _ edit: ([String]) -> [String]) throws {
    try dictionary.transact(roster: roster) { list, lines, _ in
      let added = Set(DictionaryEntry.parseAll(adding).map(\.canonical))
      let taken = list.claimed
      guard taken.isDisjoint(with: added) else { throw TermFailure.duplicate }
      let changed = edit(lines)
      let protected = taken.union(list.removedTerms).subtracting(added)
      func hidden(_ line: String) -> Bool {
        DictionaryEntry.parse(line).map { protected.contains($0.canonical) } ?? false
      }
      guard changed.filter(hidden) == lines.filter(hidden) else { throw TermFailure.stale }
      lines = changed
      list.removedTerms.removeAll { added.contains($0) }
    }
  }

  package func setSpelling(_ enabled: Bool, for owner: TermOwner) throws {
    _ = try setSpelling(for: owner) { list in
      try list.updateRecord(owner) { $0.helpsSpelling = enabled }
    }
  }

  /// 详情开关和合成人都在名单写锁内决定外发。词典原文仅在这里读取和调整。
  func setSpelling(
    for owner: TermOwner, undo: TermReceipt? = nil,
    beforeReplace: DictionaryStore.BeforeReplace = { _, _, write, _ in try write() },
    change: (inout Roster) throws -> Void
  ) throws -> TermReceipt {
    try dictionary.transact(roster: roster, undo: undo, beforeReplace: beforeReplace) { list, lines, _ in
      try change(&list)
      try list.updateRecord(owner) { record in
        Self.reconcile(&record.terms, enabled: record.helpsSpelling, lines: &lines)
      }
    }
  }

  // 同一主体可能有多行，关闭时全部留下原文；打开时保留同步过来的叫法。
  static func reconcile(_ terms: inout [Roster.ClaimedTerm], enabled: Bool, lines: inout [String]) {
    guard !terms.isEmpty else { return }
    let names = Set(terms.compactMap(\.canonical))
    if enabled {
      let present = Set(DictionaryEntry.parseAll(lines).map(\.canonical))
      let restore = terms.filter { !present.contains($0.canonical ?? "") }.map(\.line)
      lines += restore
      lines = DictionaryStore.merging(lines, terms.map(\.line))
      return
    }
    let saved = terms
    var found = Set<String>()
    for line in lines {
      guard let entry = DictionaryEntry.parse(line), names.contains(entry.canonical) else { continue }
      if found.insert(entry.canonical).inserted { terms.removeAll { $0.canonical == entry.canonical } }
      let seen = saved.first { $0.canonical == entry.canonical }?.seen ?? []
      terms.append(.init(line: line, seen: seen))
    }
    lines.removeAll { names.contains(DictionaryEntry.parse($0)?.canonical ?? "") }
  }

  func removePerson(_ id: UUID) throws {
    try dictionary.transact(roster: roster) { list, lines, _ in
      guard let index = list.people.firstIndex(where: { $0.id == id }) else { return }
      var terms = list.people.remove(at: index).terms
      Self.reconcile(&terms, enabled: false, lines: &lines)
      list.markRemoved(terms)
    }
  }
}

extension Roster {
  mutating func markRemoved(_ terms: [ClaimedTerm]) {
    for name in terms.compactMap(\.canonical) where !removedTerms.contains(name) { removedTerms.append(name) }
  }
}

extension OutboundNames {
  package func move(_ choices: [TermMove], expected: Roster) throws -> TermReceipt {
    try dictionary.transact(roster: roster) { list, lines, skipped in
      guard list == expected else {
        if choices.contains(where: { $0.decision != nil }) { throw RosterMergeConsent.Changed() }
        throw TermFailure.stale
      }
      let before = Self.entries(lines, roster: list)
      let excluded = list.claimed.union(list.removedTerms)
      var approved: [TermMove] = []
      for choice in choices where choice.kind != .term {
        guard let entry = DictionaryEntry.parse(choice.line), lines.contains(choice.line),
          !excluded.contains(entry.canonical),
          lines.filter({ DictionaryEntry.parse($0)?.canonical == entry.canonical }).count == 1
        else {
          skipped.append(choice.line)
          continue
        }
        if choice.decision != nil || choice.needsConfirmation(in: expected) {
          approved.append(choice)
        } else {
          try list.claim(choice, entry: entry, lines: &lines)
        }
      }
      guard Self.entries(lines, roster: list) == before else { throw TermFailure.different }
      var confirmed = Set<TermOwner>()
      for choice in approved {
        guard let owner = choice.owner, confirmed.insert(owner).inserted,
          let entry = DictionaryEntry.parse(choice.line) else { throw TermFailure.duplicate }
        guard let decision = choice.decision else { throw TermFailure.confirmation }
        guard let current = choice.mergeConsent(in: list) else { throw RosterMergeConsent.Changed() }
        try current.validate(confirmed: decision.consent)
        let old = Self.entries(lines, roster: list)
        let affected = Set([entry.canonical, expected.details(owner)?.name ?? ""])
        try list.claim(choice, entry: entry, lines: &lines)
        guard old.filter({ !affected.contains($0.canonical) }) ==
          Self.entries(lines, roster: list).filter({ !affected.contains($0.canonical) })
        else { throw TermFailure.different }
      }
    }
  }

  package func accept(
    _ words: [String], as kind: TermKind, into owner: TermOwner? = nil, term: String? = nil, expected: Roster
  ) throws -> TermReceipt {
    try dictionary.transact(roster: roster) { list, lines, _ in
      guard list == expected else { throw TermFailure.stale }
      if let owner {
        try list.updateRecord(owner) { record in
          let additions = words.filter { $0 != record.name && !record.aliases.contains($0) }
          record.aliases += additions
          guard let first = record.terms.first, let name = first.canonical else { return }
          let index = lines.firstIndex { DictionaryEntry.parse($0)?.canonical == name }
          let original = index.map { lines[$0] } ?? first.line
          guard let entry = DictionaryEntry.parse(original) else { throw TermFailure.stale }
          let aliases = entry.appellations + additions.filter { !entry.appellations.contains($0) }
          let line = DictionaryStore.line(name, aliases)
          record.terms[0] = .init(line: line, seen: first.seen + additions)
          if record.helpsSpelling, let index { lines[index] = line }
        }
        return
      }
      if let term {
        guard let canonical = DictionaryEntry.parse(term)?.canonical,
          let index = lines.firstIndex(where: { DictionaryEntry.parse($0)?.canonical == canonical }),
          let entry = DictionaryEntry.parse(lines[index]),
          !list.claimed.contains(entry.canonical), !list.removedTerms.contains(entry.canonical)
        else { throw TermFailure.stale }
        lines[index] = DictionaryStore.line(entry.canonical, entry.appellations + words.filter { !entry.allSpokenForms.contains($0) })
        return
      }
      for word in words.reversed() {
        guard let entry = DictionaryEntry.parse(word), !list.claimed.contains(entry.canonical) else { throw TermFailure.duplicate }
        list.removedTerms.removeAll { $0 == entry.canonical }
        let existing = lines.first { DictionaryEntry.parse($0)?.canonical == entry.canonical }
        if existing == nil { lines.insert(word, at: 0) }
        if kind != .term {
          let line = existing ?? word
          try list.claim(.init(line: line, kind: kind), entry: DictionaryEntry.parse(line) ?? entry, lines: &lines)
        }
      }
    }
  }
}

extension Roster {
  private mutating func create(_ kind: TermKind, name: String) throws -> TermOwner {
    switch kind {
    case .person:
      let person = Person(name: name)
      people.append(person)
      return .person(person.id)
    case .client, .project:
      let tag = kind == .client ? MeetingTag.client(name) : .project(name, client: nil)
      guard record(.tag(tag)) == nil else { throw TermFailure.duplicate }
      add(tag)
      return .tag(tag)
    case .term: throw TermFailure.stale
    }
  }

  fileprivate mutating func claim(_ choice: TermMove, entry: DictionaryEntry, lines: inout [String]) throws {
    let owner = try choice.owner ?? create(choice.kind, name: entry.canonical)
    let decision = choice.decision
    try updateRecord(owner) { record in
      let old = record.name
      if decision?.useDictionaryName == true { record.name = entry.canonical }
      var seen: Set = [record.name]
      record.aliases = (entry.allSpokenForms + [old] + record.aliases).filter { seen.insert($0).inserted }
      record.terms.append(.init(line: choice.line, seen: entry.appellations))
      record.helpsSpelling = decision?.enabled ?? true
      if !record.helpsSpelling { OutboundNames.reconcile(&record.terms, enabled: false, lines: &lines) }
    }
  }
}

extension Roster {
  /// 标签改名、合并和撤销沿用原来的批次。只动这次消失、恢复或改变开关的词典行。
  mutating func reconcileTags(from old: Roster, lines: inout [String]) {
    let previous = old.clients.map { $0 as any SpelledEntry } + old.projects.map { $0 as any SpelledEntry }
    let current = clients.map { $0 as any SpelledEntry } + projects.map { $0 as any SpelledEntry }
    let owned = Set(current.flatMap { $0.terms.compactMap(\.canonical) })
    let enabled = Set(current.filter(\.helpsSpelling).flatMap { $0.terms.compactMap(\.canonical) })
    let wasEnabled = Set(previous.filter(\.helpsSpelling).flatMap { $0.terms.compactMap(\.canonical) })
    let all = previous.flatMap(\.terms)
    let lost = all.filter { !owned.contains($0.canonical ?? "") }
    markRemoved(lost)
    removedTerms.removeAll { owned.contains($0) }
    var off = lost + all.filter { wasEnabled.subtracting(enabled).contains($0.canonical ?? "") }
    var on = current.flatMap(\.terms).filter { enabled.subtracting(wasEnabled).contains($0.canonical ?? "") }
    OutboundNames.reconcile(&off, enabled: false, lines: &lines)
    OutboundNames.reconcile(&on, enabled: true, lines: &lines)
  }
}
