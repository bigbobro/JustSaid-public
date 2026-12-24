import Foundation
import JustSaidCore

/// 只保留本次新增的落盘值。候选 ID 能复用，不能单靠它决定删除哪个待办。
struct CandidateUndoTarget: Equatable {
  let step: MeetingCandidateUndo
  let meetingID: UUID
  let addition: TodoStore.Addition
  var todo: TodoItem { addition.todo }

  enum Status { case original, protected, retired(TodoStore.Retirement), undone, unknown }

  func status(in state: TodoState, store: TodoStore) -> Status {
    if let proof = store.retirement(for: addition) {
      return proof.matches(state) ? .retired(proof) : .unknown
    }
    let prior = addition.prior
    let tombstones = prior.disposition.todoIDs
    let priorLegacyID = prior.legacyID
    guard todo.sources.count == 1, let source = todo.sources.first, source.meetingID == meetingID,
      let ledger = state.ledger(for: meetingID), !state.tombstones.contains(todo.id),
      tombstones.allSatisfy(state.tombstones.contains)
    else { return .unknown }
    if let current = state.todos.first(where: { $0.id == todo.id }) {
      guard addition.verifiesSources(of: current, in: state) else { return .unknown }
      if current.sources.count > 1 { return .protected }
      if store.isProtected(addition) { return .protected }
      guard current.completedAt == nil, current.removedAt == nil, current.pinnedAt == nil else {
        return .protected
      }
      return current == todo ? .original : .protected
    }
    if let key = source.legacyKey {
      if let priorLegacyID, !state.tombstones.contains(priorLegacyID) { return .unknown }
      guard ledger.legacyImported[key] == priorLegacyID else { return .unknown }
    }
    switch step {
    case .candidate(let id):
      guard source.candidateID == id, let record = ledger.candidates.first(where: { $0.id == id })
      else { return .unknown }
      guard record.disposition == prior.disposition, record.decidedAt == prior.decidedAt else {
        return .unknown
      }
    case .legacyOnly(let id, let key, _):
      guard id == todo.id, source.candidateID == nil, source.legacyKey == key else {
        return .unknown
      }
    }
    return state.todos.flatMap(\.sources).contains(where: { $0.id == source.id }) ? .unknown : .undone
  }
}

public struct CandidateUndoBinding: Equatable {
  let epoch: UUID
  let meetingID: UUID
  let candidateID: UUID
  let todos: [TodoItem]

  /// 只解释拒绝原因，不签发撤销权。冷开没有加入原值，仍可从当前台账双向核对来源。
  fileprivate func verifiedSources(in state: TodoState, store: TodoStore) -> [TodoItem]? {
    var verified: [TodoItem] = []
    for bound in todos {
      guard let current = state.todos.first(where: { $0.id == bound.id }),
        bound.sources.contains(where: { $0.meetingID == meetingID && $0.candidateID == candidateID }),
        bound.sources.allSatisfy(current.sources.contains) else { return nil }
      if let addition = store.addition(for: bound.id) {
        guard addition.verifiesSources(of: current, in: state) else { return nil }
      } else {
        guard Self.linksMatch(current, in: state) else { return nil }
      }
      verified.append(current)
    }
    return verified
  }

  private static func linksMatch(_ todo: TodoItem, in state: TodoState) -> Bool {
    let sources = state.todos.flatMap(\.sources)
    for source in todo.sources {
      guard sources.filter({ $0.id == source.id }).count == 1,
        let ledger = state.ledger(for: source.meetingID),
        source.candidateID != nil || source.legacyKey != nil else { return false }
      if let id = source.candidateID {
        guard let owner = ledger.candidates.first(where: { $0.id == id }),
          owner.todoIDs.filter({ $0 == todo.id }).count == 1 else { return false }
      }
      if let key = source.legacyKey, ledger.legacyImported[key] != todo.id { return false }
    }
    for (meeting, ledger) in state.meetings {
      let linked = todo.sources.filter { $0.meetingID.uuidString == meeting }
      for owner in ledger.candidates where owner.todoIDs.contains(todo.id) {
        guard linked.filter({ $0.candidateID == owner.id }).count == 1 else { return false }
      }
      for (key, id) in ledger.legacyImported where id == todo.id {
        guard linked.filter({ $0.legacyKey == key }).count == 1 else { return false }
      }
    }
    return true
  }
}

public struct CandidateReceiptBinding: Equatable {
  let epoch: UUID
  let receipt: MeetingCandidateReceipt
}

extension TodoPageModel {
  private static let protectedUndoReason = "这条待办已经改过或还有别的来源，不会连带回滚"

  public func candidateUndoBinding(_ id: UUID) -> CandidateUndoBinding? {
    guard candidateWritable, candidateMinutesState == .withMinutes,
      let meetingID = candidateContext?.meetingID, let state = snapshot?.state,
      let record = state.ledger(for: meetingID)?.candidates.first(where: { $0.id == id })
    else { return nil }
    let ids = record.todoIDs.filter { !state.tombstones.contains($0) }
    let todos = ids.compactMap { id in state.todos.first { $0.id == id } }
    guard !ids.isEmpty, ids.count == todos.count else { return nil }
    return CandidateUndoBinding(epoch: candidateUndoEpoch, meetingID: meetingID, candidateID: id, todos: todos)
  }

  public func undoAddedCandidate(_ binding: CandidateUndoBinding) {
    guard candidateUndoBinding(binding.candidateID) == binding else { return }
    guard let addition = binding.todos.compactMap({ store.addition(for: $0.id) }).first(where: {
      $0.todo.sources.first?.candidateID == binding.candidateID &&
        $0.todo.sources.first?.meetingID == binding.meetingID
    }) else {
      guard let current = try? store.load(), current.state.revision >= store.minimumRevision,
        let verified = binding.verifiedSources(in: current.state, store: store) else {
        invalidateCandidates(TodoText.readFailureBanner)
        return
      }
      if verified.contains(where: { $0.sources.count > 1 }) {
        candidateActionError = TodoText.saveFailure(Self.protectedUndoReason)
        return
      }
      candidateActionError = "无法确认加入时的状态，请到「我的待办」处理。"
      return
    }
    undoTargets([CandidateUndoTarget(
      step: .candidate(binding.candidateID), meetingID: binding.meetingID, addition: addition)])
  }

  public var candidateReceiptBinding: CandidateReceiptBinding? {
    guard candidateWritable, let receipt = candidateReceipt, receipt.canUndo else { return nil }
    return CandidateReceiptBinding(epoch: candidateUndoEpoch, receipt: receipt)
  }

  public func undoCandidateReceipt() {
    undoCandidateReceipt(candidateReceiptBinding)
  }

  public func undoCandidateReceipt(_ expected: CandidateReceiptBinding?) {
    guard let expected, expected == candidateReceiptBinding,
      ContinuousClock.now < expected.receipt.deadline else { return }
    undoTargets(expected.receipt.targets, deadline: expected.receipt.deadline)
  }

  private func undoTargets(_ targets: [CandidateUndoTarget], deadline: ContinuousClock.Instant? = nil) {
    guard let meetingID = candidateContext?.meetingID else { return }
    var remaining = targets
    // 每一步独立提交。首错即停，不能把之前已成功的步骤当成未执行。
    while let target = remaining.last {
      if let deadline, ContinuousClock.now >= deadline { return }
      let before = max(revision, target.addition.revision)
      do {
        let current = try store.load()
        guard current.state.revision == before, revision == before, before >= store.minimumRevision else {
          throw TodoStoreError.conflict(current: current)
        }
        guard target.meetingID == meetingID, case .original = target.status(in: current.state, store: store) else {
          throw TodoStoreError.needsConfirmation(Self.protectedUndoReason)
        }
        let saved = try store.undoAdd(target.addition, expectedRevision: before)
        guard case .undone = target.status(in: saved.state, store: store) else {
          throw TodoStoreError.conflict(current: saved)
        }
        apply(saved)
        refreshRowsFromSnapshot()
        unlockUndoneLine(target)
        remaining.removeLast()
        removeReceiptTarget(target)
      } catch {
        let current: TodoSnapshot?
        if case TodoStoreError.conflict(let fresh) = error { current = fresh }
        else { current = try? store.load() }
        guard settleCandidateUndo(remaining, minimumRevision: before, current: current) else { return }
        let message = TodoText.saveFailure(TodoText.reason(of: error))
        if candidateSurface == .clean { cleanError = message } else { candidateActionError = message }
        return
      }
    }
    cleanError = nil
    candidateActionError = nil
  }

  private func unlockUndoneLine(_ target: CandidateUndoTarget) {
    guard target.meetingID == candidateContext?.meetingID, case .candidate(let id) = target.step,
      let index = cleanLines.firstIndex(where: { $0.submitted && $0.candidateID == id }) else { return }
    cleanLines[index].submitted = false
  }

  private func removeReceiptTarget(_ target: CandidateUndoTarget) {
    guard var next = candidateReceipt, let index = next.targets.firstIndex(of: target) else { return }
    next.targets.remove(at: index)
    next.steps.remove(at: index)
    guard !next.targets.isEmpty, ContinuousClock.now < next.deadline else {
      candidateReceipt = nil
      return
    }
    next.message = "已加入 \(next.targets.count) 条"
    if next != candidateReceipt { candidateReceipt = next }
  }

  /// 清空不是候选刷新。只消费本次退役的目标，不借机结算其他未决或恢复写入。
  func settleClearedTargets(_ state: TodoState) {
    let pending = pendingCandidateUndo
    let targets = (pending?.targets ?? []) + (candidateReceipt?.targets ?? [])
    var remaining = pending?.targets ?? []
    var retired: [TodoStore.Retirement] = []
    var seen = Set<UUID>()
    for target in targets where state.tombstones.contains(target.todo.id) && seen.insert(target.todo.id).inserted {
      guard state.revision >= store.minimumRevision,
        case .retired(let proof) = target.status(in: state, store: store),
        proof.revision == state.revision, proof.revision > (pending?.revision ?? 0) else {
        if !remaining.contains(target) { remaining.append(target) }
        continue
      }
      retired.append(proof)
      remaining.removeAll { $0 == target }
      removeReceiptTarget(target)
    }
    if remaining.isEmpty {
      pendingCandidateUndo = nil
    } else {
      pendingCandidateUndo = (remaining, pending?.revision ?? state.revision - 1)
      if candidateWritable { invalidateCandidates(TodoText.readFailureBanner) }
    }
    if !candidateWritable { recoveryRetirements += retired }
  }

  /// 重新读到一份修订号更低的文件：同步换进了另一台电脑的内容，以它为准，不再等那笔没对上的撤销。
  /// 不推定撤没撤成：盘上没有那条待办，表单那一行才放开重存；更高版本上签发的撤销一律作废。
  func adoptRollback(_ state: TodoState) {
    // 文件不见时读到的是空表，下限没跟着放低，不算倒退。
    guard state.revision >= store.minimumRevision else { return }
    let pending = pendingCandidateUndo
    func issuedLater(_ target: CandidateUndoTarget) -> Bool {
      max(target.addition.revision, store.retirement(for: target.addition)?.revision ?? 0) > state.revision
    }
    if (pending?.revision ?? 0) > state.revision || (pending?.targets ?? []).contains(where: issuedLater)
      || recoveryRetirements.contains(where: { $0.revision > state.revision })
    {
      for target in pending?.targets ?? [] {
        if !state.todos.contains(where: { $0.id == target.todo.id }) { unlockUndoneLine(target) }
        removeReceiptTarget(target)
      }
      pendingCandidateUndo = nil
      recoveryRetirements = []
      cleanError = nil
    }
    for target in candidateReceipt?.targets ?? [] where issuedLater(target) { removeReceiptTarget(target) }
  }

  /// 未知结果必须先读盘核对，不能让常规的台账刷新把缺档空表写成「已恢复」。
  func settleCandidateUndo(
    _ targets: [CandidateUndoTarget], minimumRevision: Int, current: TodoSnapshot?
  ) -> Bool {
    var unresolved: [CandidateUndoTarget] = []
    var retired: [TodoStore.Retirement] = []
    for target in targets {
      guard let state = current?.state, state.revision >= minimumRevision,
        state.revision >= store.minimumRevision else {
        unresolved.append(target)
        continue
      }
      switch target.status(in: state, store: store) {
      case .original: break
      case .protected: removeReceiptTarget(target)
      case .retired(let proof):
        retired.append(proof)
        removeReceiptTarget(target)
      case .undone where state.revision > minimumRevision:
        unlockUndoneLine(target)
        removeReceiptTarget(target)
      case .undone, .unknown: unresolved.append(target)
      }
    }
    if !candidateWritable || !unresolved.isEmpty { recoveryRetirements += retired }
    guard unresolved.isEmpty, let current else {
      pendingCandidateUndo = (unresolved, minimumRevision)
      invalidateCandidates("无法读取待办。原文件已保留，重新读取前暂停更改")
      if candidateSurface == .clean { cleanError = candidateActionError }
      return false
    }
    if pendingCandidateUndo != nil { cleanError = nil }
    pendingCandidateUndo = nil
    apply(current)
    if let context = candidateContext,
      (current.state.ledger(for: context.meetingID)?.lastFingerprint ?? "") != context.fingerprint {
      invalidateCandidates(Self.staleReason)
      return true
    }
    refreshRowsFromSnapshot()
    return true
  }
}
