import Foundation

/// 名册「人」页会动到别处文件的动作。各动哪些文件见 docs/features/product-skeleton/tickets/11-roster.md。
extension VoiceprintStore {
  /// 名册里叫这个名字、还没有声音的那个人。给他记住声音时用他的编号，不多建一个。同名的不止一个就不替用户选。
  package func silentPerson(named name: String) -> UUID? {
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let list = try? roster.load(), let voices = try? snapshot().profiles else { return nil }
    let same = ([list.me] + list.people).filter { $0.name == name }
    guard same.count == 1, let person = same.first, person.id != list.me.id, !voices.contains(where: { $0.id == person.id })
    else { return nil }
    return person.id
  }

  /// 从名册删掉一个人，连同声音和自动写上的名字；从名册选他的昵称留着现在的名字。断在哪一步，人都还在名单里，再删一次就干净。
  /// 「我」不能删。
  package func removePerson(_ id: UUID, meetings: MeetingStore, dictionary: DictionaryStore? = nil) throws {
    let list = try roster.load()
    guard list.me.id != id else { throw RosterStore.Failure.invalid }
    // 趁还查得到名字，先把选过他的写成字。
    if let person = list.person(id) {
      guard person.id == id else { throw Error.stale }
      for identity in person.identities { try meetings.keepPickedNames(of: identity, as: person.name) }
    }
    try forget(id, meeting: meetings)
    // 名单放最后：先拿掉的话，断在中间页面上就没有他了，声音却还在。
    if let dictionary {
      try OutboundNames(dictionary: dictionary, roster: roster).removePerson(id)
    } else {
      try roster.edit { list in
        guard list.person(id)?.terms.isEmpty != false else { throw RosterStore.Failure.invalid }
        list.people.removeAll { $0.id == id }
      }
    }
  }
}

extension MeetingStore {
  /// 有几场会里的名字跟着这个人变：自动认出来的，和单句改成他的。读不出的抛错，不当成 0。
  package func meetingCount(naming id: UUID, previousIDs: [UUID] = []) throws -> Int {
    let identities = [id] + previousIDs
    return try localNamesEntries().count { entries in
      entries.contains { entry in identities.contains(where: entry.follows) }
    }
  }
}

extension TodoStore {
  /// 负责人写着这个名字的待办，含已完成的和回收箱里的。
  package static func assigned(to name: String, in state: TodoState) -> [TodoItem] {
    state.todos.filter { $0.assignee == .named(name) }
  }

  /// 重读、整批提交一次。只换负责人并记下时间，不动 `updatedAt`：候选按它排先后。没有写着旧名的就不写。
  package func renameAssignee(from old: String, to new: String, now: Date = Date()) throws -> TodoSnapshot {
    let current = try load()
    guard current.state.revision >= minimumRevision else {
      throw TodoStoreError.unreadable(url: fileURL, reason: "无法读取待办文件")
    }
    let matched = Set(Self.assigned(to: old, in: current.state).map(\.id))
    guard !matched.isEmpty, old != new else { return current }
    return try commit(expectedRevision: current.state.revision) { state in
      for index in state.todos.indices where matched.contains(state.todos[index].id) {
        state.todos[index].assignee = .named(new)
        state.todos[index].assigneeChangedAt = now
      }
    }
  }
}
