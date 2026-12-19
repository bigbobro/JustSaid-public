import Foundation

extension MeetingRecap {
  /// Resolve identity before substituting speaker names. A legacy UUID can name
  /// several different rows, so it cannot safely identify a topic or withdrawal.
  public var conflictingActionIDs: Set<UUID> {
    var first: [UUID: SummaryActionItem] = [:]
    var conflicts = Set<UUID>()
    for row in document.actionItems {
      if let previous = first[row.id] {
        if previous != row { conflicts.insert(row.id) }
      } else {
        first[row.id] = row
      }
    }
    return conflicts
  }

  /// Keep the existing mine-first order without splitting an ambiguous group.
  var orderedOutputActions: [SummaryActionItem] {
    let rows = outputActions
    let conflicts = conflictingActionIDs
    func mine(_ row: SummaryActionItem) -> Bool {
      row.ownership == .me && !conflicts.contains(row.id)
    }
    return rows.filter(mine) + rows.filter { !mine($0) }
  }

  public var outputActions: [SummaryActionItem] {
    let conflicts = conflictingActionIDs
    guard !conflicts.isEmpty else { return actions }

    let active = Set(actions.map(\.id))
    var seen: [UUID: [SummaryActionItem]] = [:]
    return document.actionItems.compactMap { row in
      let conflict = conflicts.contains(row.id)
      guard conflict || active.contains(row.id),
        seen[row.id]?.contains(row) != true else { return nil }
      seen[row.id, default: []].append(row)
      guard conflict else { return row }
      return SummaryActionItem(
        id: row.id, text: row.text, owner: row.owner, deadline: row.deadline,
        topicTitle: row.topicTitle, kind: row.kind, ownership: row.ownership,
        recordedAt: row.recordedAt, updates: row.updates, evidence: .toVerify, origin: row.origin)
    }
  }
}
