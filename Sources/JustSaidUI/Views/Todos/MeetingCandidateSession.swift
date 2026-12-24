import Foundation
import JustSaidCore

public enum MeetingCandidateFold: String, Equatable, CaseIterable {
  case added
  case ignored
  case legacy
}

public enum MeetingCandidateSurface: Equatable {
  case meeting
  case clean
  case reconcile
}

public struct MeetingCandidateNotice: Equatable, Identifiable {
  public var id: String
  public var text: String

  public init(id: String, text: String) {
    self.id = id
    self.text = text
  }
}

public struct MeetingCandidateContext: Equatable {
  public var meetingID: UUID
  public var title: String
  public var startedAt: Date
  public var client: String?
  public var project: String?
  public var directoryHint: String?
  public var fingerprint: String
  public var transcriptFingerprint: String? = nil
  public var referenceDay: String
  public var timeZoneIdentifier: String
  public var completedActionItems: [String]
}

/// 一条候选里还要你处理、主按钮因此不可点的一处（ui-polish C-21）。
public struct MeetingCandidateConfirmation: Equatable {
  public enum Kind: Equatable { case title, assignee, due }
  public var lineID: UUID
  public var kind: Kind
}

/// 右栏表单要滚到的候选；serial 让同一条连点两次也能再滚一次。
public struct MeetingCandidateScrollRequest: Equatable {
  public var candidateID: UUID
  public var serial: Int
}

public struct MeetingCandidateCleanLine: Equatable, Identifiable {
  public var id: UUID
  public var candidateID: UUID?
  public var legacyKey: String?
  public var draft: TodoEditorDraft
  public var sourceText: String
  public var ownerText: String?
  public var deadlineText: String?
  public var anchor: String?
  public var resolution: TodoDueResolution
  public var chosenDay: String?
  public var markCompleted: Bool
  public var missingContext: Bool
  public var removed = false
  public internal(set) var submitted = false
  public var confirmedAssignee: TodoAssignee?
  public var isReadding = false
  // Keep the source version even if the meeting refreshes while the form is open.
  var sourceTranscriptFingerprint: String?
  public var binding: MeetingCandidateBinding?
}

/// 候选会话读这场会纪要的结果（R2）。只有会议目录可访问、且读文件明确报「不存在」才算无稿；
/// 父目录不可访问、权限不足、读出错或状态不明都算读失败。
public enum MeetingMinutesRead: Equatable {
  case absent
  case data(Data)
  case failed

  public static func read(_ url: URL) -> MeetingMinutesRead {
    do {
      return .data(try Data(contentsOf: url))
    } catch {
      let directory = url.deletingLastPathComponent().path
      var isDirectory: ObjCBool = false
      // 读文件会跟随符号链接；只有目录项本身也不存在才是无稿。
      var entry = stat()
      guard FileManager.default.fileExists(atPath: directory, isDirectory: &isDirectory),
        isDirectory.boolValue, access(directory, X_OK) == 0, isNoSuchFile(error),
        lstat(url.path, &entry) == -1, errno == ENOENT
      else { return .failed }
      return .absent
    }
  }

  private static func isNoSuchFile(_ error: Error) -> Bool {
    let error = error as NSError
    if error.domain == NSPOSIXErrorDomain { return error.code == Int(ENOENT) }
    guard error.domain == NSCocoaErrorDomain, error.code == NSFileReadNoSuchFileError else {
      return false
    }
    guard let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError else { return true }
    return underlying.domain == NSPOSIXErrorDomain && underlying.code == Int(ENOENT)
  }
}

/// 候选会话对这场会纪要的认识（R2）。
public enum MeetingCandidateMinutesState: Equatable {
  /// 刚换到这场会，还没读过。
  case unread
  /// 读到、解码、比对、写台账都成功。
  case withMinutes
  /// 首读起一直确认没有纪要：只有仍存在且零命中的旧键可带入。
  case confirmedAbsent
  /// 本场会里有过读失败，或有稿后纪要消失：所有候选写入停用，直到再一次完整成功。
  case invalid
}

/// 入口打开时记下的「这一行指的是什么」。保存前按最新快照核对，对不上就拒写，不按新位置去猜。
public struct MeetingCandidateBinding: Equatable {
  public var meetingID: UUID
  public var candidateID: UUID?
  /// 候选在纪要里的位置与那一处行动的 ID、严格签名；候选已不在本版时为 nil。
  public var index: Int?
  public var actionID: UUID?
  public var signature: String?
  /// 旧勾选带入时的旧键，与打开时它命中当前行动的条数（0 或 1；多命中本就不能带入）。
  public var legacyKey: String?
  public var legacyMatchCount: Int?
  /// 打开时的读取代次（R3）。
  public var generation: Int = 0
}

public enum MeetingCandidateUndo: Equatable {
  case candidate(UUID)
  case legacyOnly(todoID: UUID, key: String, previousTodoID: UUID?)
}

public struct MeetingCandidateReceipt: Equatable {
  public let id = UUID()
  public let deadline = ContinuousClock.now.advanced(by: .seconds(Tokens.V1.Motion.receipt))
  public var message: String
  public var steps: [MeetingCandidateUndo]
  public var canUndo: Bool
  var targets: [CandidateUndoTarget] = []
}

public struct MeetingCandidateLineVM: Equatable, Identifiable {
  public var id: UUID
  public var title: String
  public var owner: String
  public var deadline: String
  public var anchor: TranscriptAnchor?
  public var primaryTitle: String
  public var primaryIdentifier: String
  public var note: String?
  public var permanentlyDeleted = false
  /// 信息齐全、可以不开表单直接加入的候选（#146）。
  public var quickAdd = false
  /// false：对应行动会上已撤回，只能忽略，不给加入、编辑、核对和勾选。
  public var addable = true
  var selectable = true
  var selectionBinding: MeetingCandidateBinding?
  var fromCurrentMinutes = false
}

public struct MeetingLegacyLineVM: Equatable, Identifiable {
  public var id: Int
  public var title: String
  public var detail: String
  public var canImport: Bool
  public var permanentlyDeleted = false
}

public struct MeetingCandidateBoard: Equatable {
  public var notices: [MeetingCandidateNotice] = []
  public var pending: [MeetingCandidateLineVM] = []
  public var added: [MeetingCandidateLineVM] = []
  public var ignored: [MeetingCandidateLineVM] = []
  public var legacy: [MeetingLegacyLineVM] = []
  public var questions: [(id: UUID, text: String, anchor: TranscriptAnchor?)] = []
  public var selection: Set<UUID> = []
  public var expanded: Set<MeetingCandidateFold> = []
  public var error: String?
  /// 候选会话可写；失效时右栏所有处理按钮停用。
  public var writable = true

  func renderingSpeakerReferences(_ names: [String: String]) -> Self {
    func line(_ value: MeetingCandidateLineVM) -> MeetingCandidateLineVM {
      var copy = value
      // Unmatched historical variants have no verified transcript for the current names.
      func render(_ text: String) -> String {
        MeetingTranscriptSnapshot.renderSpeakerReferences(text, names: value.fromCurrentMinutes ? names : [:])
      }
      copy.title = render(value.title)
      copy.owner = render(value.owner)
      copy.deadline = render(value.deadline)
      return copy
    }
    var board = self
    board.pending = pending.map(line)
    board.added = added.map(line)
    board.ignored = ignored.map(line)
    board.questions = questions.map { ($0.id, MeetingTranscriptSnapshot.renderSpeakerReferences($0.text, names: names), $0.anchor) }
    return board
  }

  public static func == (lhs: MeetingCandidateBoard, rhs: MeetingCandidateBoard) -> Bool {
    lhs.notices == rhs.notices && lhs.pending == rhs.pending && lhs.added == rhs.added
      && lhs.ignored == rhs.ignored && lhs.legacy == rhs.legacy && lhs.selection == rhs.selection
      && lhs.expanded == rhs.expanded && lhs.error == rhs.error && lhs.writable == rhs.writable
      && lhs.questions.map(\.id) == rhs.questions.map(\.id)
      && lhs.questions.map(\.text) == rhs.questions.map(\.text)
  }
}

extension TodoPageModel {
  public func selectCleanClient(_ value: String, lineID: UUID) {
    guard let line = cleanLines.first(where: { $0.id == lineID }) else { return }
    let pair = tagDirectory.selectingClient(value, project: line.draft.project)
    updateCleanLine(lineID) {
      $0.draft.client = pair.client
      $0.draft.project = pair.project
    }
    tagDirectory.remember(client: pair.client, project: pair.project)
  }

  public func selectCleanProject(_ value: String, lineID: UUID) {
    guard let line = cleanLines.first(where: { $0.id == lineID }) else { return }
    let pair = tagDirectory.selectingProject(value, client: line.draft.client)
    updateCleanLine(lineID) {
      $0.draft.client = pair.client
      $0.draft.project = pair.project
    }
    tagDirectory.remember(client: pair.client, project: pair.project)
  }

  /// 验证进程不得读写用户家里的待办文件。临时路径和正式 App 照常落盘。
  var persistsCandidateLedger: Bool {
    let standard = TodoStore.defaultFileURL().standardizedFileURL.resolvingSymlinksInPath().path
    let mine = store.fileURL.standardizedFileURL.resolvingSymlinksInPath().path
    if mine != standard { return true }
    return ProcessInfo.processInfo.processName == "JustSaid"
  }

  private var writableLines: [MeetingCandidateCleanLine] {
    cleanLines.filter { !$0.removed && !$0.submitted && writeBlockReason($0) == nil }
  }

  public func cleanLineNotice(_ line: MeetingCandidateCleanLine) -> String? {
    if line.submitted { return "已提交" }
    guard candidateWritable, let reason = writeBlockReason(line) else { return nil }
    return cleanLines.contains(where: \.submitted) ? "已跳过：\(reason)" : reason
  }

  public var cleanSaveEnabled: Bool {
    guard candidateWritable else { return false }
    let active = writableLines
    return !active.isEmpty && active.allSatisfy(lineCanSave)
  }

  public var cleanSaveTitle: String {
    if cleanRetry { return "重新保存" }
    let count = writableLines.count
    return count > 1 ? "加入 \(count) 条" : "加入待办"
  }

  public var candidateBoard: MeetingCandidateBoard {
    var board = MeetingCandidateBoard()
    board.notices = roundNotices
    board.selection = candidateSelection
    board.expanded = expandedFolds
    board.error = candidateActionError
    board.writable = candidateWritable
    let legacyIDs = Set(legacyHits.flatMap { $0.matches.compactMap(\.candidateID) })
    let representatives = candidateRepresentatives
    for row in candidateRows {
      guard let line = lineVM(row) else { continue }
      switch row.disposition {
      case .pending:
        guard let index = row.snapshotIndex else { continue }
        // 完全重复组的其余候选不单独出现，免得同一项加两次。
        if let key = candidateGroupKey(index), representatives[key] != row.id { continue }
        if legacyIDs.contains(row.id) { continue }
        board.pending.append(line)
      case .added:
        board.added.append(line)
      case .ignored:
        board.ignored.append(line)
      }
    }
    board.legacy = legacyHits.enumerated().map { index, hit in
      MeetingLegacyLineVM(
        id: index,
        title: legacyTitle(hit),
        detail: legacyDetail(hit),
        canImport: canImport(hit),
        permanentlyDeleted: hit.importedTodoID.map {
          snapshot?.state.tombstones.contains($0) == true
        } ?? false
      )
    }
    board.questions = candidateQuestions.map { ($0.id, $0.content.text, $0.content.anchor) }
    return board
  }

  /// 调用方已确认「有字节或确实没有文件」时的便捷入口；真实页面经 `syncCandidates` 传读取结果。
  public func reconcileOpenedMeeting(
    meetingID: UUID,
    title: String,
    startedAt: Date,
    client: String?,
    project: String?,
    directoryHint: String?,
    minutesData: Data?,
    transcriptFingerprint: String? = nil,
    completedActionItems: [String]
  ) {
    reconcileOpenedMeeting(
      meetingID: meetingID, title: title, startedAt: startedAt, client: client, project: project,
      directoryHint: directoryHint, minutes: minutesData.map(MeetingMinutesRead.data) ?? .absent,
      transcriptFingerprint: transcriptFingerprint, completedActionItems: completedActionItems)
  }

  public func reconcileOpenedMeeting(
    meetingID: UUID,
    title: String,
    startedAt: Date,
    client: String?,
    project: String?,
    directoryHint: String?,
    minutes readMinutes: @autoclosure () -> MeetingMinutesRead,
    transcriptFingerprint: String? = nil,
    completedActionItems: [String]
  ) {
    candidateReadCount += 1
    let keptZone =
      candidateContext?.meetingID == meetingID
      ? candidateContext?.timeZoneIdentifier
      : nil
    let zoneID = keptZone ?? SystemTimeZone.current.identifier
    let zone = TimeZone(identifier: zoneID) ?? SystemTimeZone.current
    let referenceDay = TodoCalendar.dayString(of: startedAt, timeZone: zone) ?? ""
    // 换会：先记下目标会议，清掉旧表单、勾选、回执、核对绑定和旧会的候选，这次读取（含失败）就是首读。
    if candidateReadMeetingID != meetingID {
      candidateUndoEpoch = UUID()
      candidateReadMeetingID = meetingID
      candidateWritable = false
      candidateActionError = nil
      selectedCandidates = [:]
      expandedFolds = []
      candidateSurface = .meeting
      cleanLines = []
      candidateReceipt = nil
      reconcileID = nil
      reconcileBinding = nil
      cleanError = nil
      cleanRetry = false
      candidateItems = []
      candidateRows = []
      candidateQuestions = []
      legacyHits = []
      roundNotices = []
      candidateWithdrawnActionIDs = []
      candidateConflictingActionIDs = []
      candidateLastIndexed = [:]
      candidateOrigins = [:]
      candidateContext = nil
      candidateMinutesState = .unread
    }
    let minutes = readMinutes()
    guard persistsCandidateLedger else {
      candidateWritable = false
      let minutesData: Data?
      if case .data(let data) = minutes { minutesData = data } else { minutesData = nil }
      installEphemeral(
        meetingID: meetingID, title: title, startedAt: startedAt, client: client, project: project,
        directoryHint: directoryHint, minutesData: minutesData,
        completedActionItems: completedActionItems,
        referenceDay: referenceDay, zoneID: zone.identifier
      )
      return
    }
    // 台账比对之前先核库，不能让缺档的 r0 或倒退版本被刷新写成新基线。
    guard let fresh = try? store.load(), fresh.state.revision >= store.minimumRevision else {
      invalidateCandidates(TodoText.readFailureBanner)
      return
    }
    adoptRollback(fresh.state)
    guard recoveryRetirements.allSatisfy({ $0.matches(fresh.state) }) else {
      invalidateCandidates(TodoText.readFailureBanner)
      return
    }
    if let pending = pendingCandidateUndo {
      guard settleCandidateUndo(pending.targets, minimumRevision: pending.revision, current: fresh) else { return }
    } else {
      apply(fresh)
    }
    let minutesData: Data
    switch minutes {
    case .failed:
      invalidateCandidates("纪要还没读出来，这次没有改待办")
      return
    case .absent:
      // 只有首读起一直确认无稿才算无稿；有稿后消失、失效后缺稿都按失效。
      guard candidateMinutesState == .unread || candidateMinutesState == .confirmedAbsent else {
        invalidateCandidates("纪要还没读出来，这次没有改待办")
        return
      }
      recoveryRetirements.removeAll()
      candidateWritable = true
      candidateMinutesState = .confirmedAbsent
      candidateItems = []
      candidateWithdrawnActionIDs = []
      candidateConflictingActionIDs = []
      candidateQuestions = []
      candidateRows = []
      roundNotices = []
      let ledger = snapshot?.state.ledger(for: meetingID) ?? MeetingCandidateLedger()
      legacyHits = TodoLegacyBridge.hits(
        completedActionItems: completedActionItems, items: [], ledger: ledger)
      candidateContext = MeetingCandidateContext(
        meetingID: meetingID, title: title, startedAt: startedAt, client: client, project: project,
        directoryHint: directoryHint, fingerprint: ledger.lastFingerprint ?? "",
        referenceDay: referenceDay, timeZoneIdentifier: zone.identifier,
        completedActionItems: completedActionItems
      )
      candidateActionError = nil
      return
    case .data(let data):
      minutesData = data
    }
    let document: MeetingMinutesDocument
    var reconciliation: TodoReconciliation
    do {
      document = try StructuredArtifactCodec.decode(MeetingMinutesDocument.self, from: minutesData)
      let ledger = snapshot?.state.ledger(for: meetingID) ?? MeetingCandidateLedger()
      reconciliation = try TodoCandidateReconciler.reconcile(
        ledger: ledger, minutesData: minutesData)
    } catch {
      // R2：快照失效，已开着的表单、核对都停写，草稿留着，等下一次完整成功。
      invalidateCandidates("纪要还没读出来，这次没有改待办")
      return
    }
    let previousLedger = snapshot?.state.ledger(for: meetingID)
    let previousFingerprint = previousLedger?.lastFingerprint
    do {
      let saved = try acceptReconciliation(
        meetingID: meetingID, reconciliation: &reconciliation, minutesData: minutesData)
      apply(saved)
    } catch {
      invalidateCandidates(TodoText.reason(of: error))
      return
    }
    let fingerprint =
      reconciliation.ledger.lastFingerprint ?? MinutesFingerprint.hex(of: minutesData)
    // 正文晚到、别的任务结束都会让同一份纪要重读一遍：刚才那次操作没写成的原因要留着，等用户再做一次。
    // 上次没读出来留下的原因、纪要已经换了的，到这里就过时了。
    if !candidateWritable || previousFingerprint != fingerprint { candidateActionError = nil }
    recoveryRetirements.removeAll()
    candidateWritable = true
    candidateMinutesState = .withMinutes
    candidateGeneration += 1
    for row in reconciliation.rows where row.snapshotIndex != nil {
      candidateLastIndexed[row.id] = candidateGeneration
    }
    candidateRows = reconciliation.rows
    candidateItems = document.actionItems
    (candidateWithdrawnActionIDs, candidateConflictingActionIDs) = Self.recapFlags(document)
    candidateQuestions = document.openQuestions
    let ledger = snapshot?.state.ledger(for: meetingID) ?? reconciliation.ledger
    rememberCandidateOrigins(ledger, previous: previousLedger, data: minutesData, directoryHint: directoryHint)
    legacyHits = TodoLegacyBridge.hits(
      completedActionItems: completedActionItems, items: document.actionItems, ledger: ledger)
    if let previousFingerprint, previousFingerprint != fingerprint {
      roundNotices = Self.roundNotices(from: reconciliation.rows)
    } else if previousFingerprint == nil {
      roundNotices = []
    }
    candidateContext = MeetingCandidateContext(
      meetingID: meetingID, title: title, startedAt: startedAt, client: client, project: project,
      directoryHint: directoryHint, fingerprint: fingerprint, transcriptFingerprint: transcriptFingerprint,
      referenceDay: referenceDay,
      timeZoneIdentifier: zone.identifier, completedActionItems: completedActionItems
    )
    reconcileSelection()
  }

  /// 快照失效：所有候选写入停用，表单、草稿、原绑定留着，等下一次完整成功（R2）。
  func invalidateCandidates(_ reason: String) {
    candidateUndoEpoch = UUID()
    selectedCandidates = [:]
    candidateWritable = false
    candidateMinutesState = .invalid
    candidateActionError = reason
  }

  /// 刷新纪要只落候选台账。不在这里新增、改写或删除待办，也不自动关联疑似项。
  func acceptReconciliation(
    meetingID: UUID,
    reconciliation: inout TodoReconciliation,
    minutesData: Data
  ) throws -> TodoSnapshot {
    do {
      return try store.applyReconciliation(
        meetingID: meetingID, reconciliation: reconciliation, expectedRevision: revision)
    } catch let error as TodoStoreError {
      guard case .conflict(let current) = error, current.state.revision >= store.minimumRevision,
        current.state.revision > revision,
        recoveryRetirements.allSatisfy({ $0.matches(current.state) }) else { throw error }
      reconciliation = try TodoCandidateReconciler.reconcile(
        ledger: current.state.ledger(for: meetingID) ?? MeetingCandidateLedger(), minutesData: minutesData)
      apply(current)
      return try store.applyReconciliation(
        meetingID: meetingID, reconciliation: reconciliation,
        expectedRevision: current.state.revision)
    }
  }

  private func checkCandidateWriteFailure(_ error: Error) {
    guard let failure = error as? TodoStoreError else { return }
    switch failure {
    case .unreadable:
      invalidateCandidates(TodoText.readFailureBanner)
    case .conflict(let current) where current.state.revision < store.minimumRevision:
      invalidateCandidates(TodoText.readFailureBanner)
    default: break
    }
  }

  private func selectionBinding(_ id: UUID) -> MeetingCandidateBinding? {
    guard candidateWritable, let row = row(id), row.snapshotIndex != nil,
      row.disposition == .pending, row.relation != .suspect, !candidateConflicting(id),
      candidateBlockReason(id) == nil,
      !legacyHits.contains(where: { $0.matches.contains { $0.candidateID == id } })
    else { return nil }
    return makeBinding(candidateID: id, legacyKey: nil)
  }

  private func reconcileSelection() {
    guard !selectedCandidates.isEmpty else { return }
    selectedCandidates = selectedCandidates.filter { id, binding in
      selectionBinding(id) != nil && bindingHolds(binding)
    }
  }

  public func toggleCandidateSelection(_ id: UUID, expected: MeetingCandidateBinding? = nil) {
    guard candidateSurface == .meeting, let current = selectionBinding(id),
      expected == nil || expected == current else { return }
    if selectedCandidates.removeValue(forKey: id) == nil { selectedCandidates[id] = current }
  }

  public func beginSelectedCandidates(_ expected: [UUID: MeetingCandidateBinding]) {
    reconcileSelection()
    guard candidateSurface == .meeting, expected.count >= 2, expected == selectedCandidates else { return }
    beginCandidateClean(candidateRows.compactMap { expected[$0.id] == nil ? nil : $0.id })
  }

  public func toggleCandidateFold(_ fold: MeetingCandidateFold) {
    if expandedFolds.contains(fold) {
      expandedFolds.remove(fold)
    } else {
      expandedFolds.insert(fold)
    }
  }

  public func beginCandidateClean(_ ids: [UUID]) {
    guard candidateWritable else { return }
    let ids = ids.filter { candidateBlockReason($0) == nil }
    let suspects = ids.filter { row($0)?.relation == .suspect }
    let plain = ids.filter { id in
      guard let row = row(id), row.disposition == .pending, row.snapshotIndex != nil else {
        return false
      }
      return row.relation != .suspect
    }
    if plain.isEmpty {
      if let first = suspects.first { beginReconcile(first) }
      return
    }
    candidateActionError = suspects.isEmpty ? nil : "疑似同一条的不进批量，请单独核对"
    cleanLines = plain.compactMap { makeCleanLine(candidateID: $0) }
    openClean()
  }

  /// 一键加入（#146）：负责人和截止都已确定、没有要你选的，才不开表单。
  /// 判断复用表单自己的规则：能存、不缺负责人、日期是明确的一天且不早于会议当天、
  /// 负责人和会议原话没有冲突。缺任何一样都走「补全后加入」。
  func quickAddEligible(_ row: TodoCandidateRow) -> Bool {
    guard candidateWritable, row.disposition == .pending, row.snapshotIndex != nil,
      row.relation != .suspect, candidateBlockReason(row.id) == nil, !candidateConflicting(row.id), snapshot?.state.isPermanentlyDeleted(row.disposition) != true,
      let line = makeCleanLine(candidateID: row.id),
      case .day(let day) = line.resolution,
      line.draft.assigneeKind != .pending, lineCanSave(line)
    else { return false }
    let reference = candidateContext?.startedAt ?? now
    return !TodoDueInterpreter.isBeforeReference(
      day, reference: reference,
      timeZone: TimeZone(identifier: day.timeZoneIdentifier) ?? .current)
  }

  public func quickAddCandidate(_ id: UUID) {
    guard let row = row(id), quickAddEligible(row), let line = makeCleanLine(candidateID: id)
    else {
      beginCandidateClean([id])
      return
    }
    cleanLines = [line]
    cleanError = nil
    cleanRetry = false
    reconcileID = nil
    candidateActionError = nil
    // 失败时落进表单：输入和原因都在那里，主按钮是「重新保存」。
    if !saveClean() { candidateSurface = .clean }
  }

  /// 候选行尾主按钮：疑似项进核对，信息齐全的一键加入，其余打开补全表单。右栏和行动清单共用。
  public func beginCandidatePrimary(_ id: UUID) {
    guard candidateSurface == .meeting, candidateBlockReason(id) == nil else { return }
    guard let row = row(id) else { return beginCandidateClean([id]) }
    if row.relation == .suspect {
      beginReconcile(id)
    } else if quickAddEligible(row) {
      quickAddCandidate(id)
    } else {
      beginCandidateClean([id])
    }
  }

  public func beginCandidateReadd(_ id: UUID) {
    guard candidateWritable, candidateBlockReason(id) == nil, let row = row(id),
      snapshot?.state.isPermanentlyDeleted(row.disposition) == true,
      var line = makeCleanLine(candidateID: id)
    else { return }
    line.isReadding = true
    cleanLines = [line]
    openClean()
  }

  /// 另建沿用核对打开时的绑定（R1）：没打开过核对、绑定失配，都不开表单。
  public func beginSeparateClean(_ id: UUID) {
    guard let binding = reconcileBinding, writeBlockReason(binding: binding, candidateID: id) == nil,
      var line = makeCleanLine(candidateID: id)
    else { return }
    line.binding = binding
    cleanLines = [line]
    openClean()
  }

  public func beginLegacyImport(_ index: Int) {
    guard candidateWritable, legacyHits.indices.contains(index) else { return }
    let hit = legacyHits[index]
    guard canImport(hit) else { return }
    var line = makeLegacyLine(hit)
    line.isReadding =
      hit.importedTodoID.map { snapshot?.state.tombstones.contains($0) == true } ?? false
    cleanLines = [line]
    openClean()
  }

  public func beginReconcile(_ id: UUID) {
    guard candidateWritable, candidateBlockReason(id) == nil, row(id)?.relation == .suspect else { return }
    reconcileID = id
    reconcileBinding = makeBinding(candidateID: id, legacyKey: nil)
    cleanError = nil
    cleanRetry = false
    candidateSurface = .reconcile
  }

  public func returnToCandidates() {
    candidateSurface = .meeting
    cleanError = nil
    cleanRetry = false
    reconcileID = nil
  }

  public func updateCleanLine(_ id: UUID, _ body: (inout MeetingCandidateCleanLine) -> Void) {
    guard let index = cleanLines.firstIndex(where: { $0.id == id && !$0.submitted }) else { return }
    var line = cleanLines[index]
    let previousAssignee = assignee(from: line.draft)
    body(&line)
    if assignee(from: line.draft) != previousAssignee { line.confirmedAssignee = nil }
    cleanLines[index] = line
    cleanError = nil
  }

  public func cleanNeedsAssigneeConfirmation(_ line: MeetingCandidateCleanLine) -> Bool {
    let selected = assignee(from: line.draft)
    return TodoAssigneeConflict.requiresConfirmation(
      sourceOwnerText: line.ownerText, assignee: selected)
      && line.confirmedAssignee != selected
  }

  public var cleanReviewedCount: Int {
    cleanLines.filter { !$0.removed && lineCanSave($0) }.count
  }

  /// 主按钮置灰的原因，按表单从上到下的顺序：每条可写的候选里没填的事项、没确认的负责人、
  /// 没选的日期各算一处（C-21）。
  public var cleanConfirmations: [MeetingCandidateConfirmation] {
    guard candidateWritable else { return [] }
    return writableLines.flatMap { line -> [MeetingCandidateConfirmation] in
      var kinds: [MeetingCandidateConfirmation.Kind] = []
      if line.draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { kinds.append(.title) }
      if (line.draft.assigneeKind == .named && line.draft.assigneeName.nilIfBlank == nil)
        || cleanNeedsAssigneeConfirmation(line)
      {
        kinds.append(.assignee)
      }
      if case .choose = line.resolution, line.draft.dueKind == .date, line.chosenDay == nil {
        kinds.append(.due)
      }
      return kinds.map { MeetingCandidateConfirmation(lineID: line.id, kind: $0) }
    }
  }

  /// 批量表单框头写的这一条状态：已核对，或还要确认负责人（C-20）。其余没填完的不写。
  public func cleanLineReviewed(_ line: MeetingCandidateCleanLine) -> Bool {
    !line.removed && lineCanSave(line)
  }

  /// 右栏表单里正在处理的候选，左边行动清单据此标出对应的行（C-22）。
  public var candidateEditorIDs: Set<UUID> {
    switch candidateSurface {
    case .meeting: return []
    case .clean: return Set(cleanLines.filter { !$0.removed }.compactMap(\.candidateID))
    case .reconcile: return reconcileID.map { [$0] } ?? []
    }
  }

  public func revealInCandidateEditor(_ candidateID: UUID) {
    candidateEditorScrollRequest = MeetingCandidateScrollRequest(
      candidateID: candidateID, serial: (candidateEditorScrollRequest?.serial ?? 0) + 1)
  }

  public func confirmCleanAssignee(_ id: UUID, useOriginal: Bool) {
    guard let index = cleanLines.firstIndex(where: { $0.id == id && !$0.submitted }) else { return }
    if useOriginal, let original = cleanLines[index].ownerText?.nilIfBlank {
      cleanLines[index].draft.assigneeKind = original == "我" || original == "本人" ? .me : .named
      cleanLines[index].draft.assigneeName = original
    }
    cleanLines[index].confirmedAssignee = assignee(from: cleanLines[index].draft)
    cleanError = nil
  }

  public func setCandidateTimeZone(_ identifier: String) {
    guard var context = candidateContext, TimeZone(identifier: identifier) != nil else { return }
    context.timeZoneIdentifier = identifier
    context.referenceDay =
      TodoCalendar.dayString(of: context.startedAt, timeZone: TimeZone(identifier: identifier)!)
      ?? context.referenceDay
    candidateContext = context
    for index in cleanLines.indices where !cleanLines[index].submitted {
      let deadline = cleanLines[index].deadlineText
      let resolution = interpret(deadline)
      cleanLines[index].resolution = resolution
      cleanLines[index].chosenDay = nil
      applyResolution(resolution, to: &cleanLines[index])
    }
  }

  public func removeCleanLine(_ id: UUID) {
    updateCleanLine(id) { $0.removed = true }
  }

  @discardableResult
  public func saveClean() -> Bool {
    guard candidateWritable, let context = candidateContext else { return false }
    let active = writableLines
    guard !active.isEmpty else {
      if !cleanLines.contains(where: \.submitted), let blocked = cleanLines.first(where: { !$0.removed }),
        let reason = writeBlockReason(blocked)
      {
        cleanError = TodoText.saveFailure(reason)
      }
      return false
    }
    guard active.allSatisfy(lineCanSave) else { return false }
    let partial = active.count < cleanLines.filter { !$0.removed && !$0.submitted }.count
    guard let before = snapshot?.state else { return false }
    let existing = Set(before.todos.map(\.id))
    let drafts = active.map { draft(from: $0, context: context) }
    do {
      let result: TodoAddResult
      if active.count == 1, active[0].isReadding {
        result = try store.readd(drafts[0], expectedRevision: revision, now: now)
      } else {
        result = try store.add(drafts, expectedRevision: revision, now: now)
      }
      apply(result.snapshot)
      refreshRowsFromSnapshot()
      // 回执与撤销只含这一次新增的；重复提交被幂等返回的旧待办不进回执。
      var steps: [MeetingCandidateUndo] = []
      var targets: [CandidateUndoTarget] = []
      for (line, todoID) in zip(active, result.todoIDs) where !existing.contains(todoID) {
        guard let addition = store.addition(for: todoID), addition.revision == result.snapshot.state.revision,
          !targets.contains(where: { $0.todo.id == todoID }) else { continue }
        let step: MeetingCandidateUndo
        if let candidateID = line.candidateID {
          step = .candidate(candidateID)
        } else if let key = line.legacyKey {
          step = .legacyOnly(todoID: todoID, key: key, previousTodoID: addition.prior.legacyID)
        } else {
          continue
        }
        steps.append(step)
        targets.append(CandidateUndoTarget(
          step: step, meetingID: context.meetingID, addition: addition))
      }
      let count = result.todoIDs.filter { !existing.contains($0) }.count
      // 没有新增时不出新回执，也不清掉、不盖掉当下那张。
      if count > 0 {
        candidateReceipt = MeetingCandidateReceipt(
          message: count == 1 ? "已加入 1 条" : "已加入 \(count) 条",
          steps: steps,
          canUndo: !steps.isEmpty, targets: targets
        )
      }
      if partial {
        // 一次提交成功后才锁住这些行。跳过的行保留原绑定，刷新后还可重判。
        let submitted = Set(active.map(\.id))
        for index in cleanLines.indices where submitted.contains(cleanLines[index].id) {
          cleanLines[index].submitted = true
        }
        candidateSurface = .clean
      } else {
        candidateSurface = .meeting
      }
      cleanError = nil
      cleanRetry = false
      candidateActionError = nil
      return true
    } catch {
      checkCandidateWriteFailure(error)
      cleanError = TodoText.saveFailure(TodoText.reason(of: error))
      cleanRetry = true
      return false
    }
  }

  public func linkExisting(candidateID: UUID, todoID: UUID) {
    guard candidateWritable, let context = candidateContext, let item = actionItem(candidateID)
    else { return }
    if let reason = writeBlockReason(binding: reconcileBinding, candidateID: candidateID) {
      cleanError = TodoText.saveFailure(reason)
      cleanRetry = true
      return
    }
    let before = self.item(todoID)
    let variant = TodoCandidateSignature.variant(
      from: item, fingerprint: context.fingerprint, id: UUID())
    let source = sourceSnapshot(
      for: item, candidateID: candidateID, legacyKey: nil, context: context)
    do {
      let saved = try store.linkCandidate(
        meetingID: context.meetingID, candidateID: candidateID, todoID: todoID, variant: variant,
        source: source, expectedRevision: revision, expectedMinutesFingerprint: context.fingerprint,
        now: now)
      let changed = saved.state.revision != revision
      apply(saved)
      refreshRowsFromSnapshot()
      candidateActionError = nil
      if let before, let after = self.item(todoID) {
        let same =
          before.title == after.title && before.assignee == after.assignee
          && before.due == after.due && before.status == after.status
          && before.priority == after.priority
        if !same {
          candidateActionError = "关联改动了待办内容"
        }
      }
      // R4：只有这次真的追加了来源才出回执；重复回调、幂等返回不出，也不盖掉当下那张。
      if changed {
        candidateReceipt = MeetingCandidateReceipt(
          message: "已关联到现有待办，事项没有改动", steps: [], canUndo: false)
      }
      candidateSurface = .meeting
      cleanError = nil
    } catch {
      checkCandidateWriteFailure(error)
      cleanError = TodoText.saveFailure(TodoText.reason(of: error))
      cleanRetry = true
    }
  }

  public func ignoreCandidate(_ id: UUID) {
    guard candidateWritable, candidateMinutesState == .withMinutes,
      let meetingID = candidateContext?.meetingID else { return }
    do {
      let saved = try store.ignoreCandidate(
        meetingID: meetingID, candidateID: id, expectedRevision: revision, now: now)
      apply(saved)
      refreshRowsFromSnapshot()
      if candidateSurface == .reconcile { candidateSurface = .meeting }
      candidateActionError = nil
    } catch {
      checkCandidateWriteFailure(error)
      candidateActionError = TodoText.reason(of: error)
    }
  }

  public func restoreIgnored(_ id: UUID) {
    guard candidateWritable, candidateMinutesState == .withMinutes,
      let meetingID = candidateContext?.meetingID else { return }
    do {
      let saved = try store.unignoreCandidate(
        meetingID: meetingID, candidateID: id, expectedRevision: revision)
      apply(saved)
      refreshRowsFromSnapshot()
      candidateActionError = nil
    } catch {
      checkCandidateWriteFailure(error)
      candidateActionError = TodoText.reason(of: error)
    }
  }

  public func deferReconcile() {
    candidateSurface = .meeting
    reconcileID = nil
  }

  public func reconcileComparison() -> MeetingReconcileComparison? {
    guard let id = reconcileID, let row = row(id), let item = actionItem(id),
      let context = candidateContext, let ledger = snapshot?.state.ledger(for: context.meetingID)
    else { return nil }
    let current = TodoCandidateSignature.variant(
      from: item, fingerprint: context.fingerprint, id: item.id)
    let cards = row.suspects.compactMap { suspect -> MeetingReconcileCard? in
      guard let record = ledger.candidates.first(where: { $0.id == suspect.candidateID }),
        let old = record.variants.last
      else { return nil }
      let todos = record.disposition.todoIDs.compactMap { self.item($0) }
      return MeetingReconcileCard(
        suspectID: suspect.candidateID,
        disposition: suspect.disposition,
        reason: suspect.reason,
        old: old,
        todos: todos
      )
    }
    return MeetingReconcileComparison(
      candidateID: id, meetingTitle: context.title, referenceDay: context.referenceDay,
      current: current, cards: cards)
  }

  /// 打开、返回、失败都不动回执（R4）：回执只被成功新增替换，或到时、撤销、换会时清掉。
  private func openClean() {
    cleanError = nil
    cleanRetry = false
    reconcileID = nil
    candidateSurface = .clean
  }

  private func installEphemeral(
    meetingID: UUID,
    title: String,
    startedAt: Date,
    client: String?,
    project: String?,
    directoryHint: String?,
    minutesData: Data?,
    completedActionItems: [String],
    referenceDay: String,
    zoneID: String
  ) {
    let document = minutesData.flatMap {
      try? StructuredArtifactCodec.decode(MeetingMinutesDocument.self, from: $0)
    }
    let items = document?.actionItems ?? []
    candidateItems = items
    (candidateWithdrawnActionIDs, candidateConflictingActionIDs) =
      document.map(Self.recapFlags) ?? ([], [])
    candidateQuestions = document?.openQuestions ?? []
    candidateRows = items.enumerated().map { index, item in
      TodoCandidateRow(
        id: item.id, snapshotIndex: index, disposition: .pending, relation: .newItem,
        newlyIntroduced: false, suspects: [], hiddenSuspectCount: 0)
    }
    let ledger = MeetingCandidateLedger()
    legacyHits = TodoLegacyBridge.hits(
      completedActionItems: completedActionItems, items: items, ledger: ledger)
    roundNotices = []
    candidateContext = MeetingCandidateContext(
      meetingID: meetingID, title: title, startedAt: startedAt, client: client, project: project,
      directoryHint: directoryHint, fingerprint: "", referenceDay: referenceDay,
      timeZoneIdentifier: zoneID, completedActionItems: completedActionItems
    )
    candidateActionError = nil
  }

  func refreshRowsFromSnapshot() {
    guard let meetingID = candidateContext?.meetingID,
      let ledger = snapshot?.state.ledger(for: meetingID)
    else { return }
    candidateRows = candidateRows.map { row in
      guard let record = ledger.candidates.first(where: { $0.id == row.id }) else { return row }
      return TodoCandidateRow(
        id: row.id, snapshotIndex: record.snapshotIndex, disposition: record.disposition,
        relation: row.relation, newlyIntroduced: row.newlyIntroduced, suspects: row.suspects,
        hiddenSuspectCount: row.hiddenSuspectCount
      )
    }
    legacyHits = TodoLegacyBridge.hits(
      completedActionItems: candidateContext?.completedActionItems,
      items: candidateItems,
      ledger: ledger
    )
    reconcileSelection()
  }

  private func lineVM(_ row: TodoCandidateRow) -> MeetingCandidateLineVM? {
    let item = row.snapshotIndex.flatMap {
      candidateItems.indices.contains($0) ? candidateItems[$0] : nil
    }
    let variant = record(row.id)?.variants.last
    let title = item?.text ?? variant?.text ?? ""
    guard !title.isEmpty else { return nil }
    let owner = displayOwner(
      item?.owner ?? variant?.owner, ownership: item?.ownership ?? variant?.ownership ?? .unknown)
    let deadline = item?.deadline ?? variant?.deadline
    let anchor =
      item?.recordedAt
      ?? variant?.anchor.flatMap { value in
        value == "无" ? nil : TranscriptAnchor(timecode: value)
      }
    let quick = quickAddEligible(row)
    let primary = row.relation == .suspect ? "核对" : (quick ? "加入待办" : "补全后加入")
    let primaryID =
      row.relation == .suspect
      ? "meeting.candidates.review.\(row.id.uuidString)"
      : "meeting.candidates.add.\(row.id.uuidString)"
    var note: String?
    if row.snapshotIndex == nil, case .added = row.disposition {
      note = "原纪要已更新，本条未再出现"
    }
    if row.relation == .suspect {
      note = suspectPhrase(row)
    }
    let permanentlyDeleted = snapshot?.state.isPermanentlyDeleted(row.disposition) == true
    if permanentlyDeleted { note = "待办已永久删除" }
    let blocked = row.disposition == .pending || permanentlyDeleted ? candidateBlockReason(row.id) : nil
    if row.disposition == .pending, blocked == nil, candidateConflicting(row.id) {
      note = Self.conflictReason
    }
    if let blocked { note = blocked }
    let binding = selectionBinding(row.id)
    return MeetingCandidateLineVM(
      id: row.id, title: title, owner: owner,
      deadline: deadline.map { "原截止：\($0)" } ?? "原截止：待确认",
      anchor: anchor, primaryTitle: primary, primaryIdentifier: primaryID, note: note,
      permanentlyDeleted: permanentlyDeleted, quickAdd: quick, addable: blocked == nil,
      selectable: binding != nil, selectionBinding: binding,
      fromCurrentMinutes: item != nil
    )
  }

  private func suspectPhrase(_ row: TodoCandidateRow) -> String {
    let dispositions = row.suspects.map(\.disposition)
    if dispositions.contains(where: {
      if case .added = $0 { return true }
      return false
    }) {
      return "可能已加入"
    }
    if dispositions.contains(where: {
      if case .ignored = $0 { return true }
      return false
    }) {
      return "可能曾忽略"
    }
    return "原话有更新"
  }

  private func legacyTitle(_ hit: TodoLegacyHit) -> String {
    if let item = hit.matches.first?.item { return item.text }
    return hit.key
  }

  private func legacyDetail(_ hit: TodoLegacyHit) -> String {
    if !hit.ambiguous, let id = hit.matches.first?.candidateID, candidateWithdrawn(id) {
      return Self.withdrawnReason
    }
    if let id = hit.importedTodoID {
      return snapshot?.state.tombstones.contains(id) == true ? "待办已永久删除" : "此前在会议中勾选过 · 已带入"
    }
    if hit.ambiguous { return "此前在会议中勾选过 · 无法区分是哪一条" }
    if hit.missingFromCurrent { return "此前在会议中勾选过 · 原负责人、截止和位置无法恢复" }
    return "此前在会议中勾选过"
  }

  private func canImport(_ hit: TodoLegacyHit) -> Bool {
    if hit.ambiguous { return false }
    if let id = hit.matches.first?.candidateID, candidateBlockReason(id) != nil { return false }
    if let id = hit.importedTodoID {
      return candidateWritable && snapshot?.state.tombstones.contains(id) == true
    }
    if let id = hit.matches.first?.candidateID, let row = row(id), row.disposition != .pending {
      return false
    }
    return candidateWritable
  }

  private func makeCleanLine(candidateID: UUID) -> MeetingCandidateCleanLine? {
    let item: SummaryActionItem
    let current = actionItem(candidateID)
    if let current {
      item = current
    } else if let variant = record(candidateID)?.variants.last {
      item = SummaryActionItem(
        text: variant.text, owner: variant.owner, deadline: variant.deadline,
        ownership: variant.ownership,
        recordedAt: variant.anchor.flatMap { $0 == "无" ? nil : TranscriptAnchor(timecode: $0) })
    } else {
      return nil
    }
    var line = fill(item, candidateID: candidateID, legacyKey: nil, missing: false)
    if current == nil { line.sourceTranscriptFingerprint = nil }
    return line
  }

  private func makeLegacyLine(_ hit: TodoLegacyHit) -> MeetingCandidateCleanLine {
    if let match = hit.matches.first, !hit.ambiguous {
      var line = fill(
        match.item, candidateID: match.candidateID, legacyKey: hit.key, missing: false)
      line.markCompleted = true
      line.id = match.candidateID ?? UUID()
      return line
    }
    var draft = TodoEditorDraft()
    draft.title = hit.key
    draft.assigneeKind = .pending
    draft.dueKind = .pending
    draft.client = candidateContext?.client ?? ""
    draft.project = candidateContext?.project ?? ""
    draft.timeZoneIdentifier =
      candidateContext?.timeZoneIdentifier ?? SystemTimeZone.current.identifier
    var line = MeetingCandidateCleanLine(
      id: UUID(), candidateID: nil, legacyKey: hit.key, draft: draft, sourceText: hit.key,
      ownerText: nil, deadlineText: nil, anchor: nil, resolution: .unresolved, chosenDay: nil,
      markCompleted: true, missingContext: true
    )
    line.binding = makeBinding(candidateID: nil, legacyKey: hit.key)
    return line
  }

  private func fill(
    _ item: SummaryActionItem,
    candidateID: UUID?,
    legacyKey: String?,
    missing: Bool
  ) -> MeetingCandidateCleanLine {
    var draft = TodoEditorDraft()
    draft.title = item.text
    switch item.ownership {
    case .me:
      draft.assigneeKind = .me
    case .other:
      if let owner = item.owner, !owner.isEmpty {
        draft.assigneeKind = .named
        draft.assigneeName = owner
      } else {
        draft.assigneeKind = .pending
      }
    case .unknown:
      draft.assigneeKind = .pending
    }
    draft.client = candidateContext?.client ?? ""
    draft.project = candidateContext?.project ?? ""
    draft.timeZoneIdentifier =
      candidateContext?.timeZoneIdentifier ?? SystemTimeZone.current.identifier
    let resolution = interpret(item.deadline)
    var line = MeetingCandidateCleanLine(
      id: candidateID ?? UUID(), candidateID: candidateID, legacyKey: legacyKey, draft: draft,
      sourceText: item.text, ownerText: item.owner, deadlineText: item.deadline,
      anchor: item.recordedAt?.timecode, resolution: resolution, chosenDay: nil,
      markCompleted: false, missingContext: missing, sourceTranscriptFingerprint: candidateContext?.transcriptFingerprint
    )
    applyResolution(resolution, to: &line)
    line.binding = makeBinding(candidateID: candidateID, legacyKey: legacyKey)
    return line
  }

  private func applyResolution(
    _ resolution: TodoDueResolution, to line: inout MeetingCandidateCleanLine
  ) {
    switch resolution {
    case .day(let day):
      line.draft.dueKind = .date
      line.draft.dueDate = TodoClock.pickerDate(day: day.day)
      line.draft.timeZoneIdentifier = day.timeZoneIdentifier
      line.chosenDay = day.day
    case .choose(let days, _):
      line.draft.dueKind = .date
      if let show = days.last {
        line.draft.dueDate = TodoClock.pickerDate(day: show.day)
        line.draft.timeZoneIdentifier = show.timeZoneIdentifier
      }
      line.chosenDay = nil
    case .unresolved:
      line.draft.dueKind = .pending
      line.chosenDay = nil
    }
  }

  private func lineCanSave(_ line: MeetingCandidateCleanLine) -> Bool {
    guard !line.removed else { return true }
    guard !line.draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      return false
    }
    if line.draft.assigneeKind == .named, line.draft.assigneeName.nilIfBlank == nil { return false }
    if cleanNeedsAssigneeConfirmation(line) { return false }
    guard case .choose = line.resolution else { return true }
    switch line.draft.dueKind {
    case .pending, .none: return true
    case .date: return line.chosenDay != nil
    }
  }

  private func draft(from line: MeetingCandidateCleanLine, context: MeetingCandidateContext)
    -> TodoDraft
  {
    let item = line.candidateID.flatMap(actionItem)
    return TodoDraft(
      title: line.draft.title.trimmingCharacters(in: .whitespacesAndNewlines),
      note: line.draft.note,
      assignee: assignee(from: line.draft),
      due: due(of: line),
      priority: line.draft.priority,
      client: line.draft.client.nilIfBlank,
      project: line.draft.project.nilIfBlank,
      status: line.markCompleted ? .done : .open,
      completionTimeUnknown: line.markCompleted && line.legacyKey != nil,
      meetingID: context.meetingID,
      candidateID: line.candidateID,
      source: item.map {
        sourceSnapshot(
          for: $0, candidateID: line.candidateID, legacyKey: line.legacyKey, context: context)
      }
        ?? legacySource(line, context: context),
      expectedMinutesFingerprint: context.fingerprint.isEmpty ? nil : context.fingerprint,
      legacyKey: line.legacyKey
    )
  }

  private func due(of line: MeetingCandidateCleanLine) -> TodoDue {
    switch line.draft.dueKind {
    case .none: return .none
    case .pending: return .pending
    case .date:
      let day = line.chosenDay ?? TodoClock.dayString(from: line.draft.dueDate)
      let zone =
        line.draft.timeZoneIdentifier.isEmpty
        ? (candidateContext?.timeZoneIdentifier ?? SystemTimeZone.current.identifier)
        : line.draft.timeZoneIdentifier
      return .date(TodoDay(day: day, timeZoneIdentifier: zone))
    }
  }

  private func legacySource(_ line: MeetingCandidateCleanLine, context: MeetingCandidateContext)
    -> TodoSource
  {
    TodoSource(
      meetingID: context.meetingID, directoryHint: context.directoryHint,
      meetingTitle: context.title,
      meetingStartedAt: context.startedAt, client: context.client, project: context.project,
      candidateID: line.candidateID, candidateText: line.sourceText,
      ownerText: line.ownerText, deadlineText: line.deadlineText, anchor: line.anchor,
      dueBasis: TodoDueBasis(
        referenceDay: context.referenceDay, timeZoneIdentifier: context.timeZoneIdentifier),
      legacyKey: line.legacyKey,
      addedAt: now
    )
  }

  private func sourceSnapshot(
    for item: SummaryActionItem,
    candidateID: UUID?,
    legacyKey: String?,
    context: MeetingCandidateContext
  ) -> TodoSource {
    TodoSource(
      meetingID: context.meetingID, directoryHint: context.directoryHint,
      meetingTitle: context.title,
      meetingStartedAt: context.startedAt, client: context.client, project: context.project,
      candidateID: candidateID, candidateText: item.text, ownerText: item.owner,
      deadlineText: item.deadline,
      anchor: item.recordedAt?.timecode,
      transcriptFingerprint: context.transcriptFingerprint,
      minutesFingerprint: context.fingerprint.isEmpty ? nil : context.fingerprint,
      dueBasis: TodoDueBasis(
        referenceDay: context.referenceDay, timeZoneIdentifier: context.timeZoneIdentifier),
      legacyKey: legacyKey, addedAt: now
    )
  }

  private func interpret(_ deadline: String?) -> TodoDueResolution {
    guard let deadline, !deadline.isEmpty, let context = candidateContext,
      let zone = TimeZone(identifier: context.timeZoneIdentifier)
    else { return .unresolved }
    return TodoDueInterpreter.interpret(
      text: deadline, reference: context.startedAt, timeZone: zone)
  }

  private func actionItem(_ id: UUID) -> SummaryActionItem? {
    if let row = row(id), let index = row.snapshotIndex, candidateItems.indices.contains(index) {
      return candidateItems[index]
    }
    return nil
  }

  // 旧稿解码会给缺 ID 的行动临时生成 UUID，不能把它当成历史身份证据。
  private func rememberCandidateOrigins(
    _ ledger: MeetingCandidateLedger, previous: MeetingCandidateLedger?, data: Data, directoryHint: String?
  ) {
    let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    let raw = json?["actionItems"] as? [Any] ?? []
    var missing: [String: [CandidateRecord]] = [:]
    for record in ledger.candidates {
      if let index = record.snapshotIndex {
        candidateOrigins[record.id] = nil
        guard candidateItems.indices.contains(index), raw.indices.contains(index),
          let string = (raw[index] as? [String: Any])?["id"] as? String,
          UUID(uuidString: string) == candidateItems[index].id,
          record.lastSeenFingerprint == ledger.lastFingerprint else { continue }
        candidateOrigins[record.id] = candidateItems[index].id
      } else if candidateOrigins[record.id] == nil,
        snapshot?.state.isPermanentlyDeleted(record.disposition) == true {
        missing[record.lastSeenFingerprint, default: []].append(record)
      }
    }
    guard !missing.isEmpty, let directoryHint else { return }
    let directory = MeetingPaths(directory: URL(fileURLWithPath: directoryHint)).minutesHistory
    let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    for url in files ?? [] where url.pathExtension == "json" {
      guard let bytes = try? Data(contentsOf: url),
        let sidecar = try? StructuredArtifactCodec.decode(MinutesHistorySidecar.self, from: bytes),
        let original = sidecar.document, let encoded = try? StructuredArtifactCodec.encode(original)
      else { continue }
      let fingerprint = MinutesFingerprint.hex(of: encoded)
      guard let records = missing.removeValue(forKey: fingerprint) else { continue }
      for record in records {
        let signatures = Set(record.variants.map(TodoCandidateSignature.strict))
        let actions = original.actionItems
        if previous?.lastFingerprint == fingerprint,
          let index = previous?.candidates.first(where: { $0.id == record.id })?.snapshotIndex,
          actions.indices.contains(index), signatures.contains(TodoCandidateSignature.strict(actions[index])) {
          candidateOrigins[record.id] = actions[index].id
        } else {
          let matches = actions.filter { signatures.contains(TodoCandidateSignature.strict($0)) }
          if let first = matches.first, matches.allSatisfy({ $0 == first }) {
            candidateOrigins[record.id] = first.id
          }
        }
      }
      if missing.isEmpty { break }
    }
  }

  /// 候选对应的行动在这份纪要里明确撤回了。按候选自己的 snapshotIndex 找行动，不按编号或正文猜。
  func candidateWithdrawn(_ id: UUID) -> Bool {
    guard let index = row(id)?.snapshotIndex, candidateItems.indices.contains(index) else {
      return false
    }
    return candidateWithdrawnActionIDs.contains(candidateItems[index].id)
  }

  /// 撤回与冲突按投影读：撤回是明确撤回、且这个编号没对应几项不同内容的行动；编号冲突时撤回有歧义，不算撤回。
  static func recapFlags(_ document: MeetingMinutesDocument) -> (withdrawn: Set<UUID>, conflicting: Set<UUID>) {
    let recap = MeetingRecap(document: document)
    let conflicting = recap.conflictingActionIDs
    let withdrawn = Set(document.actionItems.map(\.id))
      .subtracting(recap.actions.map(\.id))
      .subtracting(conflicting)
    return (withdrawn, conflicting)
  }

  /// 候选对应的行动编号对应几项不同内容。
  func candidateConflicting(_ id: UUID) -> Bool {
    guard let index = row(id)?.snapshotIndex, candidateItems.indices.contains(index) else {
      return false
    }
    return candidateConflictingActionIDs.contains(candidateItems[index].id)
  }

  /// 完全重复组的键：同一 ID、内容完全相等的几处，取第一次出现的位置。
  func candidateGroupKey(_ index: Int) -> Int? {
    guard candidateItems.indices.contains(index) else { return nil }
    return candidateItems[..<index].firstIndex(of: candidateItems[index]) ?? index
  }

  /// 每个完全重复组对外的那个候选：已加入优先，其次已忽略、旧勾选，都没有取最早那处的未处理。
  /// 清单和右栏共用；组里其余候选不能加入、不在右栏单独出现。
  public var candidateRepresentatives: [Int: UUID] {
    let legacy = Set(legacyHits.flatMap { $0.matches.compactMap(\.candidateID) })
    var best: [Int: (rank: Int, index: Int, id: UUID)] = [:]
    for row in candidateRows {
      guard let index = row.snapshotIndex, let key = candidateGroupKey(index) else { continue }
      let rank: Int
      switch row.disposition {
      case .added: rank = 0
      case .ignored: rank = 1
      case .pending: rank = legacy.contains(row.id) ? 2 : 3
      }
      if let current = best[key], (current.rank, current.index) <= (rank, index) { continue }
      best[key] = (rank, index, row.id)
    }
    return best.mapValues(\.id)
  }

  static let withdrawnReason = "这项在会上已撤回"
  static var staleReason: String {
    TodoStoreError.staleSource(expectedFingerprint: "", actualFingerprint: nil).errorDescription ?? ""
  }
  static let conflictReason = "纪要里同一编号有几项不同内容，加入前先核对"

  /// 共用判定：这个候选现在能不能再写成待办（加入、批量、另建、关联、重加、带入都先问它）。
  /// 返回不能的原因；nil 表示不拦。只读快照，不改台账和既有待办。
  func candidateBlockReason(_ id: UUID) -> String? {
    if candidateWithdrawn(id) { return Self.withdrawnReason }
    if row(id)?.snapshotIndex == nil, let record = record(id) {
      if let origin = candidateOrigins[id] {
        if candidateWithdrawnActionIDs.contains(origin) { return Self.withdrawnReason }
        if candidateItems.contains(where: { $0.id == origin }) { return Self.staleReason }
      } else {
        // 冷开无原稿：签名只能证明有歧义，不能认领别的行动或把它标撤回。
        let signatures = Set(record.variants.map(TodoCandidateSignature.strict))
        if signatures.isEmpty || !candidateWithdrawnActionIDs.isEmpty
          || candidateRows.contains(where: {
            $0.snapshotIndex != nil && self.record($0.id)?.suspectedCandidateIDs.contains(id) == true
          })
          || candidateItems.contains(where: { signatures.contains(TodoCandidateSignature.strict($0)) })
        { return Self.staleReason }
      }
    }
    if let index = row(id)?.snapshotIndex, let key = candidateGroupKey(index),
      let representative = candidateRepresentatives[key], representative != id
    {
      return Self.staleReason
    }
    return nil
  }

  func makeBinding(candidateID: UUID?, legacyKey: String?) -> MeetingCandidateBinding? {
    guard let meetingID = candidateContext?.meetingID else { return nil }
    let index = candidateID.flatMap { row($0)?.snapshotIndex }
    let item = index.flatMap { candidateItems.indices.contains($0) ? candidateItems[$0] : nil }
    return MeetingCandidateBinding(
      meetingID: meetingID, candidateID: candidateID, index: index, actionID: item?.id,
      signature: item.map(TodoCandidateSignature.strict), legacyKey: legacyKey,
      legacyMatchCount: legacyKey.map { key in
        legacyHits.first { $0.key == key }?.matches.count ?? 0
      }, generation: candidateGeneration)
  }

  /// 绑定仍指向同一会议、同一候选、同一位置的同一行动（ID 与严格签名都同），旧键仍对着同一条。
  /// R1、R3：绑定只会变严。无位置的绑定只给显式历史重加（同会同候选、始终无位置、原关联仍全部永久删除）；
  /// 旧键打开时唯一命中的须仍唯一命中原项，零命中的须仍零命中。
  func bindingHolds(_ binding: MeetingCandidateBinding, historyReadd: Bool = false) -> Bool {
    guard candidateContext?.meetingID == binding.meetingID else { return false }
    if let candidateID = binding.candidateID {
      guard let row = row(candidateID), row.snapshotIndex == binding.index else { return false }
      if let index = binding.index {
        guard candidateItems.indices.contains(index), candidateItems[index].id == binding.actionID,
          TodoCandidateSignature.strict(candidateItems[index]) == binding.signature
        else { return false }
      } else {
        // 打开后任一代里这个候选有过位置，原绑定永久作废，再消失也不复活（R3）。
        guard historyReadd, snapshot?.state.isPermanentlyDeleted(row.disposition) == true,
          (candidateLastIndexed[candidateID] ?? Int.min) < binding.generation
        else {
          return false
        }
      }
    }
    if let key = binding.legacyKey {
      guard let hit = legacyHits.first(where: { $0.key == key }), !hit.ambiguous,
        hit.matches.count == binding.legacyMatchCount,
        hit.matches.first?.candidateID == binding.candidateID
      else { return false }
    }
    return true
  }

  /// 共享写入口的判定（R1–R3）：快照失效（读纪要、比对或写台账失败后，到下一次完整成功前）一律拒写；
  /// 没有打开时记下的绑定、或绑定对不上，拒写，不现记、不重绑；对得上再过共用判定（撤回等）。
  /// 加入、一键、批量、另建、重加、旧勾选带入经 `saveClean`，关联经 `linkExisting`，都只走这里。
  func writeBlockReason(
    binding: MeetingCandidateBinding?, candidateID: UUID?, historyReadd: Bool = false
  ) -> String? {
    guard candidateWritable else { return candidateActionError ?? Self.staleReason }
    guard let binding, binding.candidateID == candidateID,
      bindingHolds(binding, historyReadd: historyReadd)
    else { return Self.staleReason }
    // 确认无稿时只有只剩旧键、零命中的带入可写。
    if candidateMinutesState == .confirmedAbsent,
      candidateID != nil || binding.legacyKey == nil || binding.legacyMatchCount != 0
    {
      return Self.staleReason
    }
    if let candidateID { return candidateBlockReason(candidateID) }
    return nil
  }

  func writeBlockReason(_ line: MeetingCandidateCleanLine) -> String? {
    writeBlockReason(
      binding: line.binding, candidateID: line.candidateID,
      historyReadd: line.isReadding && line.legacyKey == nil)
  }

  private func row(_ id: UUID) -> TodoCandidateRow? {
    candidateRows.first { $0.id == id }
  }

  private func record(_ id: UUID) -> CandidateRecord? {
    guard let meetingID = candidateContext?.meetingID else { return nil }
    return snapshot?.state.ledger(for: meetingID)?.candidates.first { $0.id == id }
  }

  private func displayOwner(_ owner: String?, ownership: SummaryActionOwnership) -> String {
    if let owner, !owner.isEmpty { return owner }
    return ownership == .me ? "我" : "待确认"
  }

  private static func roundNotices(from rows: [TodoCandidateRow]) -> [MeetingCandidateNotice] {
    var notices: [MeetingCandidateNotice] = []
    if rows.contains(where: \.newlyIntroduced) {
      notices.append(MeetingCandidateNotice(id: "new", text: "新候选"))
    }
    let suspects = rows.filter { $0.relation == .suspect }
    if suspects.contains(where: {
      $0.suspects.contains {
        if case .added = $0.disposition { return true }
        return false
      }
    }) {
      notices.append(MeetingCandidateNotice(id: "maybe-added", text: "可能已加入"))
    }
    if suspects.contains(where: {
      $0.suspects.contains {
        if case .ignored = $0.disposition { return true }
        return false
      }
    }) {
      notices.append(MeetingCandidateNotice(id: "maybe-ignored", text: "可能曾忽略"))
    }
    if suspects.contains(where: { row in
      !row.suspects.contains {
        if case .added = $0.disposition { return true }
        return false
      }
        && !row.suspects.contains {
          if case .ignored = $0.disposition { return true }
          return false
        }
    }) {
      notices.append(MeetingCandidateNotice(id: "updated", text: "原话有更新"))
    }
    if rows.contains(where: { $0.relation == .absentPending }) {
      notices.append(MeetingCandidateNotice(id: "absent", text: "本轮未再出现"))
    }
    return notices
  }
}

public struct MeetingReconcileCard: Equatable, Identifiable {
  public var suspectID: UUID
  public var disposition: CandidateDisposition
  public var reason: TodoSuspectReason
  public var old: CandidateVariant
  public var todos: [TodoItem]
  public var id: UUID { suspectID }
}

public struct MeetingReconcileComparison: Equatable {
  public var candidateID: UUID
  public var meetingTitle: String
  public var referenceDay: String
  public var current: CandidateVariant
  public var cards: [MeetingReconcileCard]
}

extension TodoDue {
  /// 日期框里显示的月日写法；不是具体日期时为 nil。
  var monthDayLabel: String? {
    if case .date(let day) = self { return TodoText.monthDay(day.day) }
    return nil
  }
}

enum MeetingCandidateCopy {
  /// 截止框下会议里说的时限（C-26：会议页叫「时限」，进了待办叫「截止」，这句交代两者的关系）；
  /// 原话本身就是「待确认」时不重复一遍。
  static func spokenDeadline(_ text: String?) -> String? {
    guard let text = text?.nilIfBlank, text != "待确认" else { return nil }
    return "会议里说的时限：\(text)"
  }

  /// 二选一的问题句。只剩「N 天内」含不含会议当天这一种。
  static func choicePrompt(_ text: String?, reason: TodoDueChoiceReason) -> String {
    switch reason {
    case .withinIncludesReferenceDay:
      let spoken = text?.nilIfBlank.map { "「\($0)」" } ?? "这个期限"
      return "\(spoken)算不算会议当天？"
    }
  }

  static func choiceLabel(day: TodoDay, reason: TodoDueChoiceReason, options: [TodoDay]) -> String {
    let date = TodoText.monthDay(day.day)
    switch reason {
    case .withinIncludesReferenceDay:
      let earliest = options.map(\.day).min()
      return day.day == earliest ? "算当天 · \(date)" : "不算当天 · \(date)"
    }
  }

  struct FieldChange: Equatable {
    var key: String
    var label: String
    var before: String
    var after: String
  }

  /// 核对候选只列变了的字段；来源时间对人没用，不比（C-24）。
  static func changedFields(from old: CandidateVariant, to new: CandidateVariant) -> [FieldChange] {
    let before = fieldRows(old)
    let after = Dictionary(uniqueKeysWithValues: fieldRows(new).map { ($0.key, $0.value) })
    return before.compactMap { row in
      guard let value = after[row.key], value != row.value else { return nil }
      return FieldChange(key: row.key, label: row.label, before: row.value, after: value)
    }
  }

  private static func fieldRows(_ variant: CandidateVariant) -> [(
    key: String, label: String, value: String
  )] {
    [
      ("text", "事项", variant.text),
      ("owner", "负责人", variant.owner?.nilIfBlank ?? (variant.ownership == .me ? "我" : "待确认")),
      ("deadline", "截止", variant.deadline?.nilIfBlank ?? "待确认"),
    ]
  }
}
