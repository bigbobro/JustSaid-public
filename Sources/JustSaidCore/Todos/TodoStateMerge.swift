import Foundation

/// 两份待办文件合成一份。规则表在 `docs/specs/core/todo-store-contract.md` 第 8 节，改这里先改那张表。
///
/// 结果只看输入，和谁是现用的那份、在哪台电脑上、什么时候合都无关，
/// 所以同样的两份在两台电脑上合出同样的字节。少数情形要再合一轮才稳定，见契约。
enum TodoStateMerge {
  static func join(_ states: [TodoState]) throws -> TodoState {
    precondition(!states.isEmpty)
    let ranked = try states.map { state -> (state: TodoState, bytes: Data) in
      var state = state
      state.schemaVersion = TodoSchema.current
      return (state, try TodoStore.encode(state))
    }.sorted { lhs, rhs in
      lhs.state.revision != rhs.state.revision
        ? lhs.state.revision > rhs.state.revision
        : rhs.bytes.lexicographicallyPrecedes(lhs.bytes)
    }.map(\.state)
    let top = ranked[0].revision
    var merged = ranked.dropFirst().reduce(ranked[0], content)
    merged.revision = top
    // 修订号最高的那份已经包含全部内容：原样用它。否则是新内容，修订号要比两边都高。
    if !ranked.contains(merged) { merged.revision = top + 1 }
    return merged
  }

  /// `base` 是修订号高的那份。同一条分不出先后时一律听它的。
  private static func content(_ base: TodoState, _ other: TodoState) -> TodoState {
    var result = base
    result.tombstones = base.tombstones.union(other.tombstones)
    var renamed: [String: [UUID: UUID]] = [:]
    for (meeting, ledger) in other.meetings {
      guard let mine = base.meetings[meeting] else {
        result.meetings[meeting] = ledger
        continue
      }
      let joined = self.ledger(mine, ledger, tombstones: result.tombstones)
      result.meetings[meeting] = joined.ledger
      renamed[meeting] = joined.renamed
    }

    func follow(_ todo: TodoItem) -> TodoItem {
      var todo = todo
      for index in todo.sources.indices {
        if let id = todo.sources[index].candidateID {
          todo.sources[index].candidateID = renamed[todo.sources[index].meetingID.uuidString]?[id] ?? id
        }
      }
      return todo
    }
    let theirs = Dictionary(
      other.todos.map { ($0.id, follow($0)) }, uniquingKeysWith: { first, _ in first })
    var todos = base.todos.map { mine in
      let mine = follow(mine)
      guard let their = theirs[mine.id] else { return mine }
      var kept = their.updatedAt > mine.updatedAt ? their : mine
      // 批量改名不动 `updatedAt`：客户和项目听改名晚的那份，不跟着整条走。
      let (myRename, theirRename) = (mine.tagsRenamedAt ?? .distantPast, their.tagsRenamedAt ?? .distantPast)
      if myRename != theirRename {
        let renamed = theirRename > myRename ? their : mine
        (kept.client, kept.project, kept.tagsRenamedAt) = (renamed.client, renamed.project, renamed.tagsRenamedAt)
      }
      // 负责人听换得晚的那份：一台在名册里改了名，另一台之后只改过标题，不能把旧名带回来。
      let (myChange, theirChange) = (mine.assigneeChangedAt ?? .distantPast, their.assigneeChangedAt ?? .distantPast)
      if myChange != theirChange {
        let changed = theirChange > myChange ? their : mine
        (kept.assignee, kept.assigneeChangedAt) = (changed.assignee, changed.assigneeChangedAt)
      }
      kept.sources = sources(mine.sources, their.sources)
      return kept
    }
    let known = Set(base.todos.map(\.id))
    todos += other.todos.filter { !known.contains($0.id) }.map(follow)
    todos.removeAll { result.tombstones.contains($0.id) }
    result.todos = limitPins(todos)
    return result
  }

  /// 来源只增不改：两边的都留，按加入时间排。同一候选只留先加入的那条。
  private static func sources(_ mine: [TodoSource], _ theirs: [TodoSource]) -> [TodoSource] {
    guard mine != theirs else { return mine }
    let known = Set(mine.map(\.id))
    var seen: Set<[UUID]> = []
    return (mine + theirs.filter { !known.contains($0.id) })
      .sorted { ($0.addedAt, $0.id.uuidString) < ($1.addedAt, $1.id.uuidString) }
      .filter { source in
        source.candidateID.map { seen.insert([source.meetingID, $0]).inserted } ?? true
      }
  }

  /// 未完成的钉住最多 3 条，留钉得晚的。
  private static func limitPins(_ todos: [TodoItem]) -> [TodoItem] {
    let pinned = todos.filter { $0.status == .open && $0.removedAt == nil && $0.pinnedAt != nil }
      .sorted { ($0.pinnedAt!, $0.id.uuidString) > ($1.pinnedAt!, $1.id.uuidString) }
    let extra = Set(pinned.dropFirst(3).map(\.id))
    return todos.map { todo in
      guard extra.contains(todo.id) else { return todo }
      var todo = todo
      todo.pinnedAt = nil
      return todo
    }
  }

  // MARK: - 会议台账

  /// 返回合好的台账，和另一边被并掉的候选编号对应到哪个编号。
  private static func ledger(
    _ base: MeetingCandidateLedger, _ other: MeetingCandidateLedger, tombstones: Set<UUID>
  ) -> (ledger: MeetingCandidateLedger, renamed: [UUID: UUID]) {
    // 只有一边读过这场的纪要：以读过的为准。
    if base.lastFingerprint == nil, other.lastFingerprint != nil {
      return ledger(other, base, tombstones: tombstones)
    }
    let renamed = pair(base, other)
    var result = base
    var indexes = Dictionary(
      base.candidates.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
    var positions = Set(base.candidates.compactMap(\.snapshotIndex))
    for var record in other.candidates {
      record.id = renamed[record.id] ?? record.id
      record.suspectedCandidateIDs = record.suspectedCandidateIDs.map { renamed[$0] ?? $0 }
      if let index = indexes[record.id] {
        result.candidates[index] = self.record(result.candidates[index], record)
        continue
      }
      // 位置只对同一份纪要有意义，而且一个位置只能有一条。
      if let position = record.snapshotIndex,
        base.lastFingerprint != other.lastFingerprint || !positions.insert(position).inserted
      {
        record.snapshotIndex = nil
      }
      indexes[record.id] = result.candidates.count
      result.candidates.append(record)
    }
    for (key, theirs) in other.legacyImported {
      guard let mine = result.legacyImported[key], mine != theirs else {
        result.legacyImported[key] = theirs
        continue
      }
      let alive = [mine, theirs].filter { !tombstones.contains($0) }
      result.legacyImported[key] = (alive.isEmpty ? [mine, theirs] : alive)
        .min { $0.uuidString < $1.uuidString }
    }
    return (result, renamed)
  }

  /// 候选编号是各台电脑随机起的，同一条行动两边编号不同。同一份纪要按位置认，别的按严格签名认；
  /// 签名对得上不止一条就不认，两条都留。
  private static func pair(
    _ base: MeetingCandidateLedger, _ other: MeetingCandidateLedger
  ) -> [UUID: UUID] {
    typealias Entry = (id: UUID, position: Int?, signatures: Set<String>)
    func entries(_ ledger: MeetingCandidateLedger, without known: MeetingCandidateLedger) -> [Entry] {
      let ids = Set(known.candidates.map(\.id))
      return ledger.candidates.filter { !ids.contains($0.id) }.map {
        ($0.id, $0.snapshotIndex, Set($0.variants.map { TodoCandidateSignature.strict($0) }))
      }
    }
    var mine = entries(base, without: other)
    var theirs = entries(other, without: base)
    var renamed: [UUID: UUID] = [:]
    if base.lastFingerprint == other.lastFingerprint {
      for entry in theirs {
        guard let position = entry.position,
          let match = mine.first(where: {
            $0.position == position && !$0.signatures.isDisjoint(with: entry.signatures)
          })
        else { continue }
        renamed[entry.id] = match.id
      }
      let taken = Set(renamed.values)
      mine.removeAll { taken.contains($0.id) }
      theirs.removeAll { renamed[$0.id] != nil }
    }
    for entry in theirs {
      let matches = mine.filter { !$0.signatures.isDisjoint(with: entry.signatures) }
      guard matches.count == 1, let match = matches.first,
        theirs.filter({ !$0.signatures.isDisjoint(with: match.signatures) }).count == 1
      else { continue }
      renamed[entry.id] = match.id
    }
    return renamed
  }

  /// 处理状态：已加入 > 已忽略 > 未处理。都已加入时待办编号取并集，决定时间取早的。
  private static func record(_ mine: CandidateRecord, _ theirs: CandidateRecord) -> CandidateRecord {
    var result = mine
    var signatures = Set(mine.variants.map { TodoCandidateSignature.strict($0) })
    result.variants += theirs.variants.filter { signatures.insert(TodoCandidateSignature.strict($0)).inserted }
    func rank(_ disposition: CandidateDisposition) -> Int {
      switch disposition {
      case .pending: 0
      case .ignored: 1
      case .added: 2
      }
    }
    let ranks = (rank(mine.disposition), rank(theirs.disposition))
    if ranks.0 < ranks.1 {
      result.disposition = theirs.disposition
      result.decidedAt = theirs.decidedAt
    } else if ranks.0 == ranks.1 {
      if case .added(let ids) = mine.disposition {
        result.disposition = .added(todoIDs: ids + theirs.todoIDs.filter { !ids.contains($0) })
      }
      result.decidedAt = [mine.decidedAt, theirs.decidedAt].compactMap { $0 }.min()
    }
    return result
  }
}
