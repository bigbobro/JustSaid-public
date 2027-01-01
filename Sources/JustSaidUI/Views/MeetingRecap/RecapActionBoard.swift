import Foundation
import JustSaidCore

/// 一个未处理候选在清单里能做什么。
public struct RecapPendingCandidate: Equatable {
  public var id: UUID
  /// 疑似和已有的是同一条：只能核对，不能直接加入。
  public var needsReview: Bool
  /// 信息齐全、没有要你选的，可一键加入；否则打开右栏表单。
  public var quickAdd: Bool
  /// false：对应行动会上已撤回，只能忽略。
  public var addable: Bool
  /// 要先看到的提示：疑似重复、编号冲突、已撤回。
  public var note: String?
}

/// 一项会议行动在你这边的候选处理状态。会议行动、待办候选、已加入的个人待办是三份东西：
/// 这里只读候选台账，不改会议行动，也不表示事情做完。
public enum RecapCandidateState: Equatable {
  /// 没有可对应的候选：没有候选会话、候选还停在别的会议或别的纪要版本。只看行动，不能处理。
  case readOnly
  case pending(RecapPendingCandidate)
  case added(candidateID: UUID, permanentlyDeleted: Bool)
  case ignored(candidateID: UUID)
  /// 此前在会议里直接勾过（`completedActionItems`），可手动带入；带入前候选仍算未处理。
  case legacy(index: Int, canImport: Bool, permanentlyDeleted: Bool)
}

public struct RecapActionEntry: Identifiable, Equatable {
  /// 行内身份。行动 ID 唯一时就是它；旧纪要里同一 ID 对应几项不同内容时带上序号，各自成行。
  public var id: String
  /// 原始纪要里的这一项；负责人、时限缺就是缺，界面写待确认，不补猜。
  public var item: SummaryActionItem
  /// 投影给出的议题下标（原 topicTrail 下标）。空表示没归到议题。
  public var topicIDs: [Int]
  public var state: RecapCandidateState
  /// 同一行动 ID 在纪要里出现了不止一次且内容不同：分不清议题引用和候选指的是哪一条，
  /// 这一行只读、放进未归题，候选留在「其他候选」里按候选自己的身份处理。
  public var ambiguous: Bool

  /// 这一行写着「待核」。
  var isToVerify: Bool { ambiguous || item.evidence == .toVerify }
}

/// 候选会话在某一刻的只读快照。从 `TodoPageModel` 取，也可在验证里直接构造。
public struct RecapCandidateSnapshot: Equatable {
  public var meetingID: UUID?
  /// 候选会话读到的那份纪要的行动，顺序即 `TodoCandidateRow.snapshotIndex`。
  public var items: [SummaryActionItem]
  public var rows: [TodoCandidateRow]
  public var board: MeetingCandidateBoard
  public var legacyHits: [TodoLegacyHit]
  public var writable: Bool
  /// 右栏正开着加入、补全或核对表单（单条或批量）。这时清单里的处理按钮全部停用，免得换掉表单里的草稿。
  public var formOpen: Bool
  /// 候选会话算好的完全重复组代表（组键 = 第一次出现的位置 → 候选 ID）。清单不另算。
  public var representatives: [Int: UUID]

  public init(
    meetingID: UUID?, items: [SummaryActionItem], rows: [TodoCandidateRow],
    board: MeetingCandidateBoard, legacyHits: [TodoLegacyHit], writable: Bool, formOpen: Bool = false,
    representatives: [Int: UUID] = [:]
  ) {
    self.meetingID = meetingID
    self.items = items
    self.rows = rows
    self.board = board
    self.legacyHits = legacyHits
    self.writable = writable
    self.formOpen = formOpen
    self.representatives = representatives
  }
}

extension TodoPageModel {
  public var recapCandidateSnapshot: RecapCandidateSnapshot {
    RecapCandidateSnapshot(
      meetingID: candidateContext?.meetingID, items: candidateItems, rows: candidateRows,
      board: candidateBoard, legacyHits: legacyHits, writable: candidateWritable,
      formOpen: candidateSurface != .meeting, representatives: candidateRepresentatives)
  }
}

/// 候选台账里有、但对不上清单中任何一行的条目：这一版已不再出现的已加入或已忽略、
/// 对应行动已撤回或编号冲突的未处理候选、对不上当前行动的旧勾选。原右栏能看到的，这里都不丢。
public struct RecapActionRecord: Identifiable, Equatable {
  public var id: String
  public var title: String
  /// 负责人与原截止，和右栏同一写法；同编号的几条靠它们和时间区分。
  public var owner: String?
  public var deadline: String?
  public var anchor: TranscriptAnchor?
  public var note: String?
  public var state: RecapCandidateState
  /// 仍在当前纪要里能定位的候选才套当前稿的昵称；只剩历史说法的保留编号。
  public var fromCurrentMinutes: Bool

  /// 显示用：按上面的规则结算姓名。
  public func rendered(_ references: [String: String]) -> RecapActionRecord {
    let names = fromCurrentMinutes ? references : [:]
    func render(_ text: String) -> String {
      MeetingTranscriptSnapshot.renderSpeakerReferences(text, names: names)
    }
    var copy = self
    copy.title = render(title)
    copy.owner = owner.map(render)
    copy.deadline = deadline.map(render)
    return copy
  }
}

/// 全场行动清单与题内行动共用的一份状态。同一行动无论出现在几个议题，都是同一条、同一个候选，
/// 全场只计一次。候选只在「候选会话读的就是这一版纪要」时对上：逐位置比对行动 ID 和严格签名，
/// 都一致才按台账已有的 `snapshotIndex` 映射，不按题名、时间、相似文字或不唯一的签名另配。
public struct RecapActionBoard: Equatable {
  public var entries: [RecapActionEntry]
  public var records: [RecapActionRecord]
  /// 候选台账这一轮的提示（新候选、疑似已加入等），沿用右栏原文。
  public var notices: [MeetingCandidateNotice]
  /// 对上了这一版的候选（看得到处理状态）。
  public var aligned: Bool
  /// 对上了且候选会话可写，才能处理。历史、英文、草稿和对不上的版本只读。
  public var interactive: Bool
  /// 右栏表单开着：能处理，但这会儿所有按钮停用。
  public var locked: Bool

  /// - Parameters:
  ///   - rows: 要列的有效行动（投影的 `outputActions`）：同一 ID 内容相同只一行，内容不同的各一行；
  ///     只有无歧义的撤回已移出。
  ///   - conflicting: 一个 ID 对应几项不同内容的那些 ID（投影的 `conflictingActionIDs`）。
  ///     这些行不归题、不配候选、不给处理按钮，候选留在「其他候选」里，看过提示、走表单才能加入。
  ///   - documentActions: 同一份原始纪要的全部 `actionItems`（姓名结算前），用来确认候选会话读的是同一版。
  ///   - topicIDs: 行动 ID → 议题下标，来自投影；没有的项算未归题。
  ///   - editable: 页面正在看最新中文版。历史、英文传 false，不碰最新候选。
  public init(
    meetingID: UUID,
    rows: [SummaryActionItem],
    conflicting: Set<UUID>,
    documentActions: [SummaryActionItem],
    topicIDs: [UUID: [Int]] = [:],
    candidates: RecapCandidateSnapshot?,
    editable: Bool
  ) {
    let snapshot = editable ? candidates.flatMap {
      Self.sameSnapshot($0, meetingID: meetingID, documentActions: documentActions) ? $0 : nil
    } : nil
    // 同一 ID 且内容完全相同的几处是同一项，代表由候选会话按共用判定选出；能不能加、提示都取候选会话的。
    let groups = snapshot.map(Self.groups) ?? [:]
    var firstIndex: [UUID: Int] = [:]
    for (index, item) in documentActions.enumerated() where firstIndex[item.id] == nil {
      firstIndex[item.id] = index
    }
    var ordinal: [UUID: Int] = [:]
    var seen = Set<UUID>()
    let built: [RecapActionEntry] = rows.compactMap { item in
      guard conflicting.contains(item.id) else {
        guard seen.insert(item.id).inserted else { return nil }
        var topics: [Int] = []
        for topic in topicIDs[item.id] ?? [] where !topics.contains(topic) { topics.append(topic) }
        return RecapActionEntry(
          id: item.id.uuidString, item: item, topicIDs: topics,
          state: firstIndex[item.id].flatMap { groups[$0]?.state } ?? .readOnly, ambiguous: false)
      }
      let count = ordinal[item.id, default: 0]
      ordinal[item.id] = count + 1
      return RecapActionEntry(
        id: "\(item.id.uuidString)#\(count)", item: item, topicIDs: [], state: .readOnly,
        ambiguous: true)
    }
    let shown = built.enumerated().sorted { lhs, rhs in
      let left = lhs.element.item.recordedAt?.seconds ?? .infinity
      let right = rhs.element.item.recordedAt?.seconds ?? .infinity
      return left == right ? lhs.offset < rhs.offset : left < right
    }.map(\.element)
    entries = shown
    if let snapshot {
      let listed = Set(shown.filter { !$0.ambiguous }.compactMap { firstIndex[$0.item.id] })
      records = Self.records(snapshot, groups: groups, listed: listed)
    } else {
      records = []
    }
    notices = snapshot?.board.notices ?? []
    aligned = snapshot != nil
    interactive = snapshot?.writable == true
    locked = snapshot?.formOpen == true
  }

  public func entries(inTopic id: Int) -> [RecapActionEntry] {
    entries.filter { $0.topicIDs.contains(id) }
  }

  public var unassigned: [RecapActionEntry] { entries.filter(\.topicIDs.isEmpty) }

  public var counts: (pending: Int, added: Int, ignored: Int) {
    entries.reduce(into: (0, 0, 0)) { total, entry in
      switch entry.state {
      case .pending, .legacy: total.0 += 1
      case .added: total.1 += 1
      case .ignored: total.2 += 1
      case .readOnly: break
      }
    }
  }

  /// 标题下那一行计数；没有行动、候选对不上这一版时没有。
  var statText: String? {
    guard aligned, !entries.isEmpty else { return nil }
    let counts = counts
    let unavailable = entries.count - counts.pending - counts.added - counts.ignored
    let states = [("未处理", counts.pending), ("已加入", counts.added), ("已忽略", counts.ignored), ("不能直接加入", unavailable)]
    return states.filter { $0.1 > 0 }.map { "\($0.0) \($0.1)" }.joined(separator: " · ")
  }

  /// 没写负责人的条数。
  var unownedCount: Int { entries.count { Self.ownerText($0.item) == nil } }

  /// 全场序号，从 1 起。
  func number(of entry: RecapActionEntry) -> Int {
    (entries.firstIndex { $0.id == entry.id } ?? 0) + 1
  }

  /// 负责人原文；只有明确标成本人的才写「我」，其余缺省返回 nil（界面写待确认）。
  static func ownerText(_ item: SummaryActionItem) -> String? {
    if let owner = item.owner?.trimmingCharacters(in: .whitespacesAndNewlines), !owner.isEmpty {
      return owner
    }
    return item.ownership == .me ? "我" : nil
  }

  private struct Group {
    var state: RecapCandidateState
    var line: MeetingCandidateLineVM?
  }

  /// 每个完全重复组只取候选会话选出的代表；组里其余候选不在清单任何地方出现。
  private static func groups(_ snapshot: RecapCandidateSnapshot) -> [Int: Group] {
    var legacyIndex: [UUID: Int] = [:]
    for (index, hit) in snapshot.legacyHits.enumerated() {
      for id in hit.matches.compactMap(\.candidateID) where legacyIndex[id] == nil {
        legacyIndex[id] = index
      }
    }
    let lines = Dictionary(
      (snapshot.board.pending + snapshot.board.added + snapshot.board.ignored).map { ($0.id, $0) },
      uniquingKeysWith: { first, _ in first })
    let rows = Dictionary(snapshot.rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    var result: [Int: Group] = [:]
    for (key, id) in snapshot.representatives {
      guard let row = rows[id] else { continue }
      let line = lines[id]
      let state: RecapCandidateState
      switch row.disposition {
      case .pending:
        if let legacy = legacyIndex[id], snapshot.board.legacy.indices.contains(legacy) {
          let vm = snapshot.board.legacy[legacy]
          state = .legacy(index: legacy, canImport: vm.canImport, permanentlyDeleted: vm.permanentlyDeleted)
        } else if let line {
          state = .pending(
            RecapPendingCandidate(
              id: id, needsReview: row.relation == .suspect, quickAdd: line.quickAdd,
              addable: line.addable, note: line.note))
        } else {
          continue
        }
      case .added:
        state = .added(candidateID: id, permanentlyDeleted: line?.permanentlyDeleted ?? false)
      case .ignored:
        state = .ignored(candidateID: id)
      }
      result[key] = Group(state: state, line: line)
    }
    return result
  }

  private static func records(
    _ snapshot: RecapCandidateSnapshot, groups: [Int: Group], listed: Set<Int>
  ) -> [RecapActionRecord] {
    var shownLegacy = Set<Int>()
    var result: [RecapActionRecord] = []
    func record(_ line: MeetingCandidateLineVM, _ state: RecapCandidateState, note: String?)
      -> RecapActionRecord
    {
      RecapActionRecord(
        id: line.id.uuidString, title: line.title, owner: line.owner, deadline: line.deadline,
        anchor: line.anchor, note: note, state: state, fromCurrentMinutes: line.fromCurrentMinutes)
    }
    for key in groups.keys.sorted() {
      guard let group = groups[key] else { continue }
      if case .legacy(let index, _, _) = group.state {
        if listed.contains(key) { shownLegacy.insert(index) }
        continue
      }
      guard !listed.contains(key), let line = group.line else { continue }
      var note = line.note
      if case .pending(let pending) = group.state { note = pending.note }
      result.append(record(line, group.state, note: note))
    }
    // 本版已不再出现的已加入、已忽略（没有 snapshotIndex），照右栏的「原纪要已更新」写法列出。
    let absent = Set(snapshot.rows.filter { $0.snapshotIndex == nil }.map(\.id))
    for line in snapshot.board.added where absent.contains(line.id) {
      result.append(
        record(line, .added(candidateID: line.id, permanentlyDeleted: line.permanentlyDeleted), note: line.note))
    }
    for line in snapshot.board.ignored where absent.contains(line.id) {
      result.append(record(line, .ignored(candidateID: line.id), note: line.note))
    }
    for line in snapshot.board.legacy where !shownLegacy.contains(line.id) {
      result.append(
        RecapActionRecord(
          id: "legacy.\(line.id)", title: line.title, owner: nil, deadline: nil, anchor: nil,
          note: line.detail,
          state: .legacy(index: line.id, canImport: line.canImport, permanentlyDeleted: line.permanentlyDeleted),
          fromCurrentMinutes: false))
    }
    return result
  }

  /// 逐位置比对：会议相同、条数相同、每个位置的行动 ID 与严格签名都相同。只比签名会把同签名的两项
  /// 换序后错配；旧稿行动没存 ID 时每次读出的 ID 不同，宁可只读也不猜。
  private static func sameSnapshot(
    _ snapshot: RecapCandidateSnapshot, meetingID: UUID, documentActions: [SummaryActionItem]
  ) -> Bool {
    snapshot.meetingID == meetingID && snapshot.items.count == documentActions.count
      && zip(snapshot.items, documentActions).allSatisfy { lhs, rhs in
        lhs.id == rhs.id && TodoCandidateSignature.strict(lhs) == TodoCandidateSignature.strict(rhs)
      }
  }
}

extension RecapCandidateState {
  public var candidateID: UUID? {
    switch self {
    case .pending(let pending): pending.id
    case .added(let id, _), .ignored(let id): id
    case .legacy, .readOnly: nil
    }
  }
}
