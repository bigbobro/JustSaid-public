import Foundation

package enum PersonMergeFailure: Error, Equatable {
  case listen, unavailable, mismatch, changed, offline
}

extension Roster.Person {
  package func mergeConsent(with other: Self) -> RosterMergeConsent {
    RosterMergeConsent((name, aliases, helpsSpelling), (other.name, other.aliases, other.helpsSpelling))
  }

  package func mergedAliases(with other: Self, name: String) -> [String] {
    var seen: Set<String> = [name]
    return (allNames + other.allNames).filter { seen.insert($0).inserted }
  }
}

extension Roster {
  package func duplicates(of person: Person) -> [Person] {
    guard people.contains(person) else { return [] }
    let names = Set(person.allNames)
    return people.filter {
      $0.id != person.id && !names.isDisjoint(with: $0.allNames)
        && person.identities.isDisjoint(with: $0.dismissedIDs)
        && $0.identities.isDisjoint(with: person.dismissedIDs)
    }
  }

  package mutating func dismissDuplicate(_ other: Person, of person: Person) throws {
    guard duplicates(of: person).contains(other), let index = people.firstIndex(of: person)
    else { throw PersonMergeFailure.changed }
    people[index].dismissedIDs.append(other.id)
  }

  func rejects(_ ids: Set<UUID>, candidate: UUID) -> Bool {
    ids.contains(candidate) || (!ids.isEmpty && person(candidate)?.identities.isDisjoint(with: ids) == false)
  }
}

/// 只由页面上的撤销回执持有。档案代次继续递增，防止旧的识别任务趁撤销重新写入。
package struct PersonMergeReceipt: Sendable, Identifiable {
  package let id = UUID()
  package let person: Roster.Person
  fileprivate let before: Roster
  fileprivate let terms: TermReceipt?
  fileprivate let voices: VoiceprintSnapshot
  fileprivate let generation: Int
}

extension VoiceprintStore {
  package func forgetForMerge(_ id: UUID, generation: Int, meeting: MeetingStore) throws -> VoiceprintSnapshot {
    guard try snapshot().generation == generation else { throw PersonMergeFailure.changed }
    guard meeting.isStorageReachable() else { throw PersonMergeFailure.offline }
    try forget(id, meeting: meeting)
    return try snapshot()
  }

  package func mergePeople(
    _ first: Roster.Person, _ second: Roster.Person, name: String, client: String?,
    generation: Int, heard: Set<UUID>, sendNames: Bool? = nil,
    confirmed: RosterMergeConsent? = nil, dictionary: DictionaryStore? = nil,
    checkpoint: @Sendable (MergeStep) throws -> Void = { _ in }
  ) throws -> PersonMergeReceipt {
    let state = try snapshot()
    let clients = [first.client, second.client].compactMap { $0 }
    guard state.generation == generation, [first.name, second.name].contains(name),
      clients.isEmpty ? client == nil : clients.contains(where: { $0 == client })
    else { throw PersonMergeFailure.changed }
    var person = first
    person.name = name
    person.aliases = first.mergedAliases(with: second, name: name)
    person.client = client
    person.lastPicked = [first.lastPicked, second.lastPicked].compactMap { $0 }.max()
    person.previousIDs += [second.id] + second.previousIDs
    person.dismissedIDs += second.dismissedIDs
    person.terms += second.terms
    // 有开关的条目由发送确认入口决定，不能把原来没发的叫法带出去。
    guard person.terms.isEmpty || dictionary != nil else { throw PersonMergeFailure.changed }
    person.helpsSpelling = (first.helpsSpelling || second.helpsSpelling) && sendNames != false

    let targets = state.profiles.filter { $0.id == first.id || $0.id == second.id }
    guard targets.allSatisfy({ !$0.isSelf && !$0.deletionPending }) else { throw PersonMergeFailure.changed }
    var merged = targets.first { $0.id == first.id } ?? targets.first
    if targets.count == 2 {
      guard targets.allSatisfy({ $0.compatible && $0.meetings.contains { $0.track != .reading } })
      else { throw PersonMergeFailure.unavailable }
      guard heard.isSuperset(of: [first.id, second.id]) else { throw PersonMergeFailure.listen }
      let samples = targets.flatMap(\.meetings)
      do {
        try VoiceprintQuality.uncalibratedV1.checkConsistency(samples.map(\.vector))
      } catch { throw PersonMergeFailure.mismatch }
      // 和「加到某某」一样，同场只算一次，追加的一边替换原来的那场。
      let incoming = targets.first { $0.id == second.id }?.meetings ?? []
      let incomingIDs = Set(incoming.map(\.meetingID))
      let saved = merged?.meetings.filter { !incomingIDs.contains($0.meetingID) } ?? []
      merged?.meetings = saved + incoming
      try merged?.recompute()
      if targets.contains(where: \.manuallyPaused) { merged?.pauseForMerge() }
    }
    merged?.id = first.id
    merged?.nickname = name
    merged?.previousIDs = person.previousIDs
    var next = state
    next.profiles.removeAll { $0.id == first.id || $0.id == second.id }
    if let merged { next.profiles.append(merged) }
    let (before, terms) = try commitPeople(first.id, ids: [first.id, second.id], from: state, to: next,
      dictionary: person.terms.isEmpty ? nil : dictionary, checkpoint: checkpoint) { list in
      guard let left = list.person(first.id), let right = list.person(second.id) else { throw PersonMergeFailure.changed }
      let current = left.mergeConsent(with: right)
      if let confirmed { try current.validate(confirmed: confirmed) }
      guard current.additionalNames.isEmpty || (confirmed != nil && sendNames != nil) else {
        throw RosterMergeConsent.Changed()
      }
      guard list.duplicates(of: first).contains(second), let index = list.people.firstIndex(of: first)
      else { throw PersonMergeFailure.changed }
      list.people[index] = person
      list.people.removeAll { $0.id == second.id }
    }
    return PersonMergeReceipt(person: terms?.after.person(first.id) ?? person, before: before, terms: terms, voices: state,
      generation: generation + (state.profiles == next.profiles ? 0 : 1))
  }

  package func undoMerge(_ receipt: PersonMergeReceipt, dictionary: DictionaryStore? = nil, checkpoint: @Sendable (MergeStep) throws -> Void = { _ in }) throws {
    let state = try snapshot()
    guard state.generation == receipt.generation else { throw PersonMergeFailure.changed }
    let person = receipt.person
    let original = receipt.before.people.enumerated().filter { person.identities.contains($0.element.id) }
    guard receipt.terms == nil || dictionary != nil else { throw PersonMergeFailure.changed }
    _ = try commitPeople(person.id, ids: Set(original.map { $0.element.id }), from: state, to: receipt.voices,
      dictionary: receipt.terms == nil ? nil : dictionary, undo: receipt.terms, checkpoint: checkpoint) { list in
      guard list.people.contains(person) else { throw PersonMergeFailure.changed }
      list.people.removeAll { $0.id == person.id }
      for (index, prior) in original { list.people.insert(prior, at: min(index, list.people.count)) }
    }
  }

  package enum MergeStep: String, Sendable, CaseIterable { case staged, voices, finishing }

  /// 持有名单写锁，先校验最终名单。暂存后只以档案里的事务号决定重开时取哪一边。
  private func commitPeople(
    _ owner: UUID, ids: Set<UUID>, from state: VoiceprintSnapshot, to next: VoiceprintSnapshot,
    dictionary: DictionaryStore?, undo: TermReceipt? = nil,
    checkpoint: (MergeStep) throws -> Void, change: (inout Roster) throws -> Void
  ) throws -> (Roster, TermReceipt?) {
    func saveVoices(
      _ before: Roster, _ final: Roster, writeTerms: () throws -> Void, committed: inout Bool
    ) throws {
      guard next.profiles != state.profiles else { return try writeTerms() }
      let rows = final.people.enumerated().compactMap { index, person in
        ids.contains(person.id) ? Roster.PendingMerge.Row(index: index, person: person) : nil
      }
      let pending = Roster.PendingMerge(id: UUID(), affected: ids, replacements: rows)
      try roster.stage(pending, in: before)
      try checkpoint(.staged)
      try writeTerms()
      try update(source: #fileID, line: #line, prepared: state) { value in
        value.mergeCommit = pending.id
        value.profiles = next.profiles
      }
      committed = true
      try checkpoint(.voices)
      try Task.checkCancellation()
      try checkpoint(.finishing)
    }
    if let dictionary {
      // 词典的撤销事务先核对原回执的名单和词典字节，再整份还原。
      do {
        let names = OutboundNames(dictionary: dictionary, roster: roster)
        let terms = try names.setSpelling(for: .person(owner), undo: undo, beforeReplace: saveVoices, change: change)
        return (terms.before, terms)
      } catch TermFailure.stale { throw PersonMergeFailure.changed }
    }
    var before = Roster()
    try roster.edit({ list in
      before = list
      try change(&list)
    }, check: { final in
      var committed = false
      try saveVoices(before, final, writeTerms: {}, committed: &committed)
    })
    return (before, nil)
  }
}
