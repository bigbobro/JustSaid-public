import AppKit
import Foundation
import JustSaidCore
import SwiftUI

// 2026-08-20 批3 拆分:自 MeetingLibraryModel.swift 按 MARK 边界机械迁出,零行为变更;
// 存储属性依 Swift 约束全部留在主文件(恰好锁死零行为)。
extension MeetingLibraryModel {
  // MARK: - Transcript review context (ephemeral, fingerprint bound)

  public func beginTranscriptBatch(of item: MeetingLibraryItem) {
    guard canEditTranscript(for: item) else {
      exclusionError = "正在更新会议内容，请读取完成后再选段"
      return
    }
    transcriptSelection = nil
    transcriptBatchIntentID = UUID()
    transcriptBatchItem = item
    exclusionError = nil
    HangSentinel.shared.note("transcript:batch-start")
  }

  public func cancelTranscriptBatch() {
    transcriptSelection = nil
    transcriptBatchIntentID = nil
    transcriptBatchItem = nil
  }

  public func applyTranscriptBatch(
    from first: TranscriptSpeechLine, to last: TranscriptSpeechLine,
    of captured: MeetingLibraryItem, intentID: UUID
  ) {
    guard transcriptBatchIntentID == intentID,
      let active = transcriptBatchItem, active.id == captured.id,
      active.transcriptFingerprint == captured.transcriptFingerprint
    else { return }
    let keys = Set(
      transcriptRows(for: captured).compactMap { row -> String? in
        guard case .speech(let line) = row else { return nil }
        return line.overrideKey
      })
    guard selectedID == captured.id, keys.contains(first.overrideKey),
      keys.contains(last.overrideKey)
    else {
      cancelTranscriptBatch()
      exclusionError = "内容已更新，请重新选段"
      return
    }
    excludeTranscriptRange(from: first, to: last, of: captured)
  }

  /// 正文点名字定位编辑；右栏主动展开编辑时保留阅读位置。
  public func beginSpeakerReview(
    _ label: String, at line: TranscriptSpeechLine? = nil, of item: MeetingLibraryItem, editingOnly: Bool = false
  ) {
    guard label != TranscriptSpeakerNaming.selfSpeakerLabel,
      speakerLabels(for: item).contains(label), item.transcriptFingerprint != nil
    else { return }
    cancelTranscriptBatch()
    if line == nil, speakerReviewLabel != label {
      speakerReviewLineKey = transcriptViewportLineKey
    }
    if speakerReviewLabel != label, speakerNameError == Self.textAdoptionFailure { speakerNameError = nil }
    speakerReviewItem = item
    speakerReviewLabel = label
    if let line { speakerReviewLineKey = line.overrideKey }
    speakerReviewFocusRequest = editingOnly ? nil : UUID()
    if line == nil && !editingOnly { showSpeakerReviewContext(of: item) }
  }

  public func showSpeakerReviewContext(of item: MeetingLibraryItem) {
    guard let label = speakerReviewLabel, speakerReviewItem?.id == item.id,
      speakerReviewItem?.transcriptFingerprint == item.transcriptFingerprint
    else { return }
    cancelTranscriptBatch()
    speakerHighlight = item.speakerNames[label].flatMap { $0.isEmpty ? nil : $0 } ?? label
    speakerFilters = []
    alignSpeakerHighlight(of: item, jump: true)
  }

  public func showOnlyReviewedSpeaker(of item: MeetingLibraryItem) {
    guard let label = speakerReviewLabel, speakerReviewItem?.id == item.id,
      speakerReviewItem?.transcriptFingerprint == item.transcriptFingerprint
    else { return }
    cancelTranscriptBatch()
    let name = item.speakerNames[label].flatMap { $0.isEmpty ? nil : $0 } ?? label
    speakerFilters = [name]
    clearSpeakerHighlight()
    restoreReviewAnchor(of: item)
  }

  func clearSpeakerReview() {
    transcriptContextRevision &+= 1
    speakerReviewLabel = nil
    speakerReviewItem = nil
    speakerReviewLineKey = nil
    speakerReviewFocusRequest = nil
    speakerReviewDrafts = [:]
    suspendedTranscriptReview = nil
  }

  /// UI callbacks retain their rendering context; Store edits remain independently versioned.
  func isCurrentTranscriptUIContext(for item: MeetingLibraryItem, revision: Int) -> Bool {
    selectedID == item.id && tab == .transcript && transcriptContextRevision == revision
  }

  func suspendTranscriptReviewForReload() {
    cancelTranscriptBatch()
    guard suspendedTranscriptReview == nil, let item = selectedItem,
      item.transcriptFingerprint != nil, tab == .transcript
    else { return }
    let lines = highlightedLines(for: item)
    let key =
      speakerReviewLineKey
      ?? (lines.indices.contains(speakerHighlightIndex)
        ? lines[speakerHighlightIndex].overrideKey : nil)
    suspendedTranscriptReview = SuspendedTranscriptReview(
      item: item, highlight: speakerHighlight, filters: speakerFilters,
      lineKey: key, seconds: transcriptViewportSeconds)
  }

  func restoreTranscriptReviewAfterReload(for itemID: String) {
    guard let suspended = suspendedTranscriptReview, suspended.item.id == itemID else { return }
    suspendedTranscriptReview = nil
    guard selectedID == itemID, tab == .transcript, let item = selectedItem,
      item.transcriptFingerprint == suspended.item.transcriptFingerprint
    else {
      clearSpeakerReview()
      speakerNameError = Self.staleSpeakerNotice
      return
    }
    speakerReviewItem = speakerReviewLabel == nil ? nil : item
    // 只在同稿重读且正在编辑的昵称有草稿时归还光标。单纯选人不聚焦。
    if let label = speakerReviewLabel, speakerReviewDrafts[label] != nil {
      speakerReviewFocusRequest = UUID()
    }
    speakerReviewLineKey = suspended.lineKey
    transcriptViewportSeconds = suspended.seconds
    speakerHighlight = suspended.highlight
    speakerFilters = suspended.filters
    // 正文自己回到读到的那句，这里不再跳转。
    alignSpeakerHighlight(of: item, jump: false)
  }

  /// Called only with an actual viewport anchor; it does not switch the naming target.
  func recordTranscriptViewport(_ line: TranscriptSpeechLine?) {
    transcriptViewportSeconds = line.flatMap { TranscriptAnchor(timecode: $0.timestamp).seconds }
    transcriptViewportLineKey = line?.overrideKey
  }

  func restoreReviewAnchor(of item: MeetingLibraryItem) {
    let rows = TranscriptDocumentView.filtering(
      transcriptRows(for: item), to: speakerFilters, matching: "")
    let lines = rows.compactMap { row -> TranscriptSpeechLine? in
      guard case .speech(let line) = row else { return nil }
      return line
    }
    let line =
      lines.first { $0.overrideKey == speakerReviewLineKey }
      ?? nearestReviewLine(in: lines)
    if let line { jumpToReviewLine(line) }
  }

  private func nearestReviewLine(in lines: [TranscriptSpeechLine]) -> TranscriptSpeechLine? {
    if let key = speakerReviewLineKey, let index = Int(key.split(separator: "#").last ?? "") {
      return lines.min { abs($0.index - index) < abs($1.index - index) }
    }
    if let seconds = transcriptViewportSeconds {
      return lines.min {
        abs((TranscriptAnchor(timecode: $0.timestamp).seconds ?? 0) - seconds)
          < abs((TranscriptAnchor(timecode: $1.timestamp).seconds ?? 0) - seconds)
      }
    }
    return lines.first
  }

  private func jumpToReviewLine(_ line: TranscriptSpeechLine) {
    guard let seconds = TranscriptAnchor(timecode: line.timestamp).seconds else { return }
    speakerReviewLineKey = line.overrideKey
    transcriptJumpRequest = TranscriptJumpRequest(seconds: seconds, lineKey: line.overrideKey)
  }

  func alignSpeakerHighlight(of item: MeetingLibraryItem, jump: Bool) {
    let lines = highlightedLines(for: item)
    guard
      let line = lines.first(where: { $0.overrideKey == speakerReviewLineKey })
        ?? nearestReviewLine(in: lines),
      let index = lines.firstIndex(where: { $0.overrideKey == line.overrideKey })
    else {
      speakerHighlightIndex = 0
      return
    }
    speakerHighlightIndex = index
    speakerReviewLineKey = line.overrideKey
    if jump { jumpToReviewLine(line) }
  }

  private func highlightedLines(for item: MeetingLibraryItem) -> [TranscriptSpeechLine] {
    guard let speakerHighlight else { return [] }
    return transcriptRows(for: item).compactMap { row in
      guard case .speech(let line) = row, line.isSpoken(by: speakerHighlight) else { return nil }
      return line
    }
  }

  // MARK: - Follow the effective display-name bucket; storage still uses the original label.

  public func toggleSpeakerHighlight(_ speaker: String) {
    cancelTranscriptBatch()
    if speakerHighlight == speaker {
      clearSpeakerHighlight()
      return
    }
    speakerHighlight = speaker
    speakerFilters = []
    guard let selectedItem else { return }
    tab = .transcript
    alignSpeakerHighlight(of: selectedItem, jump: true)
  }

  public func clearSpeakerHighlight() {
    speakerHighlight = nil
    speakerHighlightIndex = 0
  }

  public func stepSpeakerHighlight(by delta: Int, of item: MeetingLibraryItem) {
    let lines = highlightedLines(for: item)
    guard !lines.isEmpty else { return }
    speakerHighlightIndex = (speakerHighlightIndex + delta + lines.count) % lines.count
    jumpToReviewLine(lines[speakerHighlightIndex])
  }

  func speakerHighlightProgress(for item: MeetingLibraryItem) -> (index: Int, count: Int)? {
    let lines = highlightedLines(for: item)
    guard !lines.isEmpty else { return nil }
    return (min(speakerHighlightIndex, lines.count - 1), lines.count)
  }

  /// 单段更正(N2)。`name` 为空即撤销这一段的覆盖,回到全局映射结算的结果。
  /// 只写本机昵称库，`transcript.md` 一个字节都不碰。
  public func setSpeakerOverride(
    _ name: String?,
    for line: TranscriptSpeechLine,
    of item: MeetingLibraryItem,
    selectedLabel: Bool = false
  ) {
    saveSpeakerOverride(name, person: nil, for: line, of: item, selectedLabel: selectedLabel)
  }

  /// 这一段是谁说的，从名册选。
  func setSpeakerOverride(_ person: Roster.Person, for line: TranscriptSpeechLine, of item: MeetingLibraryItem) {
    saveSpeakerOverride(person.name, person: person.id, for: line, of: item, selectedLabel: false)
  }

  /// 菜单里这个编号写的名字。
  private func speakerTitle(_ label: String, for line: TranscriptSpeechLine, of item: MeetingLibraryItem) -> String {
    SpeakerLineChoices.choices(for: line, in: transcriptRows(for: item)).first { $0.label == label }?.title ?? label
  }

  private func saveSpeakerOverride(
    _ name: String?, person: UUID?, for line: TranscriptSpeechLine, of item: MeetingLibraryItem, selectedLabel: Bool
  ) {
    guard let index = meetings.firstIndex(where: { $0.id == item.id }) else { return }
    let shown = name.map { selectedLabel ? speakerTitle($0, for: line, of: item) : $0 } ?? line.speakerWithoutOverride
    do {
      let fingerprint = try requireTranscriptEditContext(for: item)
      let metadata = try meetingStore.setSpeakerOverride(
        name,
        forSegment: line.overrideKey,
        selectedLabel: selectedLabel,
        at: item.paths,
        expectedTranscriptFingerprint: fingerprint,
        person: person
      )
      if let person { RosterPeople.shared.note(person) }
      applyLineNaming(metadata, at: index, of: item)
      announceSpeakerChange("已改成「\(shown)」")
      // 刻意不让筛选跟着改后的人跑:典型动作是「只看张三 → 挑出不是他的那几段改掉」,
      // 每改一段就把视图甩到另一个人身上,等于每次都把人从复核队列里踢出去。
    } catch {
      speakerNameError = "没能改成「\(shown)」：\(FailureReason.speakerNames(error))"
    }
  }

  /// 改了一句或几个字以后的界面同步。
  func applyLineNaming(_ metadata: MeetingMetadata, at index: Int, of item: MeetingLibraryItem) {
    meetings[index].speakerOverrides = metadata.speakerOverrides ?? [:]
    updateTranscriptMetadata(metadata, for: item, namingChanged: true)
    invalidateTranscriptPresentation(forMeetingID: item.id)
    speakerNameError = nil
    alignSpeakerHighlight(of: detailItem(for: item), jump: false)
    if !speakerFilters.isEmpty { restoreReviewAnchor(of: detailItem(for: item)) }
    pendingSpeakerOverride = nil
  }

  /// A delayed context-menu action must retain the item from the menu that created it.
  @discardableResult
  public func requestSpeakerOverride(for line: TranscriptSpeechLine, of item: MeetingLibraryItem) -> Bool {
    do {
      _ = try requireTranscriptEditContext(for: item)
      pendingSpeakerOverride = PendingSpeakerOverride(line: line, item: item)
      speakerNameError = nil
      return true
    } catch {
      speakerNameError = error.localizedDescription
      return false
    }
  }

  public func commitPendingSpeakerOverride(_ name: String) {
    guard let pending = pendingSpeakerOverride else { return }
    setSpeakerOverride(name, for: pending.line, of: pending.item)
  }

  /// 失焦即存。只写本机昵称库，不碰 `transcript.md`(F2 红线:权威转写保持产物纯净)。
  public func setSpeakerName(_ name: String, for label: String, of item: MeetingLibraryItem) {
    setSpeaker(.typed(name.trimmingCharacters(in: .whitespacesAndNewlines)), for: label, of: item)
  }

  /// 昵称框里回车或离开时：正好是名册里唯一一个人的名字，就算选了他。
  func fillSpeakerName(_ text: String, for label: String, of item: MeetingLibraryItem) {
    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let choice = RosterPeople.shared.roster?.choice(for: text, offersMe: canMarkSelf(label, of: item))
    setSpeaker(choice ?? .typed(text), for: label, of: item)
  }

  /// 选「我」和点「这是我」都走这里。
  func setSpeaker(_ choice: SpeakerChoice, for label: String, of item: MeetingLibraryItem) {
    saveSpeaker(label, of: item) {
      guard speakerLabels(for: item).contains(label) else { return nil }
      if case .typed(let text) = choice, text == detailItem(for: item).speakerNames[label] ?? "" {
        speakerNameError = nil
        speakerReviewDrafts.removeValue(forKey: label)
        return nil
      }
      return try meetingStore.setSpeaker(
        choice, for: label, at: item.paths, meetingID: item.meetingID, expectedTranscriptFingerprint: $0)
    }
    if case .person(let person) = choice, speakerNameError == nil { RosterPeople.shared.note(person.id) }
  }

  /// 「加到名册」。没加上时打的字照样存成昵称。
  func addToRoster(_ name: String, for label: String, of item: MeetingLibraryItem) async {
    do {
      setSpeaker(.person(try await RosterPeople.shared.add(name)), for: label, of: item)
    } catch {
      setSpeakerName(name, for: label, of: item)
      if speakerNameError == nil { speakerNameError = RosterPeople.addFailure(nicknameSaved: true) }
    }
  }

  func addToRoster(_ name: String, for line: TranscriptSpeechLine, of item: MeetingLibraryItem) async {
    do {
      setSpeakerOverride(try await RosterPeople.shared.add(name), for: line, of: item)
    } catch {
      setSpeakerOverride(name, for: line, of: item)
      if speakerNameError == nil { speakerNameError = RosterPeople.addFailure(nicknameSaved: true) }
    }
  }

  private func saveSpeaker(
    _ label: String, of item: MeetingLibraryItem, _ write: (_ fingerprint: String) throws -> MeetingMetadata?
  ) {
    guard let index = meetings.firstIndex(where: { $0.id == item.id }) else { return }
    do {
      let fingerprint = try requireTranscriptEditContext(for: item)
      func shown(_ names: [String: String]) -> String {
        names[label].flatMap { $0.isEmpty ? nil : $0 } ?? label
      }
      // Follow the renamed display bucket without changing the transcript version.
      let before = shown(detailItem(for: item).speakerNames)
      guard let metadata = try write(fingerprint) else { return }
      applySpeakerNaming(metadata, at: index, of: item, label: label,
        from: before, to: shown(metadata.speakerNames ?? [:]))
    } catch {
      speakerNameError = "这个名字没能保存：\(FailureReason.speakerNames(error))"
    }
  }

  /// 从名册选的那个人，名单里已经没有他了就没有。
  func pickedPerson(_ label: String, of item: MeetingLibraryItem) -> Roster.Person? {
    artifactCache[item.id]?.transcript.pickedLabels[label].flatMap { RosterPeople.shared.roster?.person($0) }
  }

  /// 单句改人的菜单里列谁：这场已经有编号写着他的，选那个编号就行，不再列。
  func rosterChoices(for item: MeetingLibraryItem) -> [RosterCandidate] {
    guard let transcript = artifactCache[item.id]?.transcript else { return [] }
    let named = Set(transcript.pickedLabels.values).union(
      transcript.recognizedSpeakers.values.joined().filter { $0.line == nil }.map(\.profileID))
    return RosterPeople.shared.roster?.candidates(offersMe: false).filter { !named.contains($0.id) } ?? []
  }

  /// 「这是我」「不是我」和昵称框里的「我」给不给，和写入时同一个判断。
  func canMarkSelf(_ label: String, of item: MeetingLibraryItem) -> Bool {
    artifactCache[item.id]?.transcript.canMarkSelf(label) == true
  }

  func isMarkedSelf(_ label: String, of item: MeetingLibraryItem) -> Bool {
    artifactCache[item.id]?.transcript.selfLabels.contains(label) == true
  }

  /// 整个编号以前自动写成了「我」，用户还没认。
  func isAutomaticSelf(_ label: String, of item: MeetingLibraryItem) -> Bool {
    canMarkSelf(label, of: item) && recognizedSpeakers(label, for: item).contains {
      $0.line == nil && $0.name == TranscriptSpeakerNaming.selfSpeakerLabel
    }
  }

  /// 声音像你，用户还没回答。整个排除以后不问，恢复了再问。
  func asksIfMe(_ label: String, of item: MeetingLibraryItem) -> Bool {
    canMarkSelf(label, of: item) && !item.excludedSpeakers.contains(label)
      && artifactCache[item.id]?.transcript.selfQuestion == label
  }

  func setSpeakerIsMe(_ isMe: Bool, for label: String, of item: MeetingLibraryItem) {
    guard !isMe else { return setSpeaker(.me, for: label, of: item) }
    saveSpeaker(label, of: item) {
      try meetingStore.setSpeakerIsMe(
        false, for: label, at: item.paths, meetingID: item.meetingID, expectedTranscriptFingerprint: $0)
    }
  }

  /// 命名写盘后的界面同步。手填、标「我」与「采纳声音参考」共用，显示桶跟着改名走。
  func applySpeakerNaming(
    _ metadata: MeetingMetadata, at index: Int, of item: MeetingLibraryItem, label: String,
    from oldDisplayName: String, to newDisplayName: String
  ) {
    meetings[index].speakerNames = metadata.speakerNames ?? [:]
    meetings[index].speakerOverrides = metadata.speakerOverrides ?? [:]
    updateTranscriptMetadata(metadata, for: item, namingChanged: true)
    invalidateTranscriptPresentation(forMeetingID: item.id)
    if speakerHighlight == oldDisplayName {
      speakerHighlight = newDisplayName
    }
    if speakerFilters.contains(oldDisplayName) {
      speakerFilters.remove(oldDisplayName)
      speakerFilters.insert(newDisplayName)
    }
    alignSpeakerHighlight(of: detailItem(for: item), jump: false)
    speakerReviewDrafts.removeValue(forKey: label)
    speakerNameError = nil
  }

  // MARK: - 排除时间段(08-14)

  /// 会后选段排除(postSelect):转写按原文行键精确匹配，时间范围仍供话题过滤使用;
  /// 已是最后一条时兜底 +30 秒(与会中 bullet 排除同一口径)。
  /// 只写 `meeting.json` 的排除记录,`transcript.md` 一个字节都不碰。
  public func excludeTranscriptLine(_ line: TranscriptSpeechLine, of item: MeetingLibraryItem) {
    excludeTranscriptLine(line, of: item) { "这段排除没能保存：\($0)" }
  }

  func excludeTranscriptLine(
    _ line: TranscriptSpeechLine, of item: MeetingLibraryItem, failure: (_ reason: String) -> String
  ) {
    guard
      let index = meetings.firstIndex(where: { $0.id == item.id }),
      let start = TranscriptAnchor(timecode: line.timestamp).seconds
    else { return }
    let nextSpeechStart = transcriptRows(for: item).compactMap { row -> TimeInterval? in
      guard case .speech(let other) = row, other.index > line.index else { return nil }
      return TranscriptAnchor(timecode: other.timestamp).seconds
    }.min()
    // Core 按闭区间 + 行首锚点判归属:end 恰等于下一行锚点会把下一行也吞掉。
    // 时间戳分辨率 1 秒,退 1 秒正好盖住本行到下一行之间的所有锚点;
    // 同秒时保留点时间范围，转写的精确归属由 transcriptLineKeys 决定。
    let end = nextSpeechStart.map { max(start, $0 - 1) } ?? start + 30
    do {
      let fingerprint = try requireTranscriptEditContext(for: item)
      let range = try meetingStore.addExcludedRange(
        start: start,
        end: end,
        origin: ExclusionUI.Origin.postSelect,
        at: item.paths,
        expectedTranscriptFingerprint: fingerprint,
        transcriptLineKeys: [line.overrideKey]
      )
      // add 只回区间不回整份 metadata;按 MeetingStore 的追加语义本地补齐,
      // 与 `setSpeakerOverride` 的局部更新同款,不整表 reload。
      meetings[index].excludedRanges.append(range)
      appendDetailExcludedRange(range, for: item)
      exclusionError = nil
    } catch {
      exclusionError = failure(FailureReason.meetingInfo(error, what: "排除"))
    }
  }

  /// 批量选段排除(08-14 exclusion-batch-select):把 [first, last] 闭区间(按行序,
  /// 乱序传入会先归一)写成**一条** postSelect 记录——撤销一次整段恢复,不用新机制。
  /// start = 首行锚点;end 遵守 exclusion-ranges-contract 的相邻行陷阱:取末行之后
  /// 第一条发言行锚点 − 1 秒。转写按选中行键匹配，不受同秒首尾邻行影响。
  /// 末行已是全文最后一条发言时兜底 +30 秒:
  /// `TranscriptSpeechLine` 没有 t1,段落真实结束时刻不可得,与 `excludeTranscriptLine`
  /// 的末条兜底保持同一口径。写成功后清选区——灰显由既有排除渲染自动接管;
  /// 写失败保留选区,原因走既有 exclusionError。
  /// public:探针直接驱动它断言一条 postSelect 区间的 end 口径与落盘。
  public func excludeTranscriptRange(
    from first: TranscriptSpeechLine,
    to last: TranscriptSpeechLine,
    of item: MeetingLibraryItem
  ) {
    let ordered = first.index <= last.index ? (first, last) : (last, first)
    guard
      let index = meetings.firstIndex(where: { $0.id == item.id }),
      let start = TranscriptAnchor(timecode: ordered.0.timestamp).seconds,
      let lastStart = TranscriptAnchor(timecode: ordered.1.timestamp).seconds
    else { return }
    let rows = transcriptRows(for: item)
    let selectedKeys = rows.compactMap { row -> String? in
      guard case .speech(let line) = row,
        (ordered.0.index...ordered.1.index).contains(line.index)
      else { return nil }
      return line.overrideKey
    }
    let nextSpeechStart = rows.compactMap { row -> TimeInterval? in
      guard case .speech(let other) = row, other.index > ordered.1.index else { return nil }
      return TranscriptAnchor(timecode: other.timestamp).seconds
    }.min()
    let end = nextSpeechStart.map { max(lastStart, $0 - 1) } ?? lastStart + 30
    do {
      let fingerprint = try requireTranscriptEditContext(for: item)
      let range = try meetingStore.addExcludedRange(
        start: start,
        end: end,
        origin: ExclusionUI.Origin.postSelect,
        at: item.paths,
        expectedTranscriptFingerprint: fingerprint,
        transcriptLineKeys: selectedKeys
      )
      // 与 excludeTranscriptLine 同款:按 MeetingStore 追加语义本地补齐,不整表 reload。
      meetings[index].excludedRanges.append(range)
      appendDetailExcludedRange(range, for: item)
      exclusionError = nil
      cancelTranscriptBatch()
    } catch {
      if case MeetingStoreError.transcriptChanged = error {
        cancelTranscriptBatch()
        clearSpeakerReview()
      }
      exclusionError = "这段排除没能保存：\(FailureReason.meetingInfo(error, what: "排除"))"
    }
  }

  /// Esc / 动作条 ✕ / 切会议 / 切页签共用的清选区入口。public:探针驱动。
  public func clearTranscriptSelection() {
    cancelTranscriptBatch()
  }

  /// 撤销一段排除(按 id)。判定「哪条区间覆盖这行」在视图侧(`ExclusionUI.coveringRange`)。
  /// public:探针驱动「批量选段一次撤销整段」断言。
  public func removeExclusion(id: UUID, of item: MeetingLibraryItem) {
    guard let index = meetings.firstIndex(where: { $0.id == item.id }) else { return }
    do {
      let fingerprint = try requireTranscriptEditContext(for: item)
      let metadata = try meetingStore.removeExcludedRange(
        id: id, at: item.paths, expectedTranscriptFingerprint: fingerprint)
      meetings[index].excludedRanges = metadata.excludedRanges ?? []
      updateExclusionMetadata(metadata, for: item)
      exclusionError = nil
    } catch {
      exclusionError = "撤销排除没能保存：\(FailureReason.meetingInfo(error, what: "撤销排除"))"
    }
  }

  /// 发言人整体排除/恢复。`label` 是转写原始标签,不是改名后的显示名(契约红线)。
  public func setSpeakerExcluded(_ label: String, excluded: Bool, of item: MeetingLibraryItem) {
    guard let index = meetings.firstIndex(where: { $0.id == item.id }) else { return }
    do {
      let fingerprint = try requireTranscriptEditContext(for: item)
      let metadata = try meetingStore.setSpeakerExcluded(
        label,
        excluded: excluded,
        at: item.paths,
        expectedTranscriptFingerprint: fingerprint
      )
      meetings[index].excludedSpeakers = metadata.excludedSpeakers ?? []
      updateExclusionMetadata(metadata, for: item)
      exclusionError = nil
    } catch {
      exclusionError = "发言人排除状态没能保存：\(FailureReason.meetingInfo(error, what: "排除发言人"))"
    }
  }

  private func updateExclusionMetadata(_ metadata: MeetingMetadata, for item: MeetingLibraryItem) {
    guard var current = artifactCache[item.id]?.transcript.metadata else { return }
    current.excludedSpeakers = metadata.excludedSpeakers
    current.excludedRanges = metadata.excludedRanges
    updateTranscriptMetadata(current, for: item)
  }

  private func appendDetailExcludedRange(_ range: ExcludedRange, for item: MeetingLibraryItem) {
    guard var metadata = artifactCache[item.id]?.transcript.metadata else { return }
    metadata.excludedRanges = (metadata.excludedRanges ?? []) + [range]
    updateTranscriptMetadata(metadata, for: item)
  }

  public func textForCopy(for item: MeetingLibraryItem, tab: MeetingDetailTab) -> String? {
    guard tab == .transcript else { return document(for: item, tab: tab).body }
    _ = artifacts(for: item)
    return artifactCache[item.id]?.transcript.transcriptText(includingExcluded: false)
  }

  func document(
    for item: MeetingLibraryItem, tab: MeetingDetailTab, showsTranscriptionAction: Bool = false
  ) -> MeetingDocument {
    let artifacts = artifacts(for: item)
    switch tab {
    case .onePage:
      return MeetingDocument(
        body: onePager(for: item).map {
          OnePagerMarkdownRenderer.render(
            title: item.title,
            startedAt: item.startedAt,
            endedAt: item.endedAt,
            sleepPauses: item.sleepPauses,
            participants: TranscriptSpeakerNaming.displaySpeakers(in: artifacts.transcript ?? ""),
            shortCoveredSeconds: item.shortCoveredSeconds,
            document: $0
          )
        },
        emptyHint: "中文版纪要生成后，这里会显示图表或要点。"
      )
    case .minutes:
      let snapshot = artifactCache[item.id]?.transcript
      let references = minutesRevisionID == nil && minutesFreshnessNotice(for: item) == nil
        ? artifactCache[item.id]?.speakerNames(in: minutesVariant == .english ? \.english : \.displayedChinese) ?? [:] : [:]
      func render(_ text: String) -> String {
        snapshot?.renderMinutes(text, names: references)
          ?? MeetingTranscriptSnapshot.renderSpeakerReferences(text, names: references)
      }
      // AC13:正在生成的那一版直接铺实时正文,让用户看见"在生成什么"。
      // 排版投影由 `MinutesDocumentPane` 做;这里保留 body = 缓冲区原文,
      // 供「复制当前页全文」等读 body 的路径拿到与盘上 partial 同一份的内容。
      if let draft = activeLiveMinutesDraft(for: item) {
        return MeetingDocument(
          body: draft.content.isEmpty ? nil : draft.content,
          emptyHint: "正在生成\(minutesVariant == .chinese ? "中文" : "英文")版纪要，正文马上开始写出…"
        )
      }
      // 中英两版彻底对称:选哪一版就只看哪一版的文件、只说哪一版的话。
      // 刻意不做「英文版没有就悄悄回落中文版」——那会让点了 EN 的人对着中文发愣;
      // 明说这一版还没有,比给他一版他没要的东西诚实。
      switch minutesVariant {
      case .chinese:
        // 选了历史版本就只给那一版;那一版读不到时给缺稿态,不回落最新正文(票 02 规则表 1)。
        if let minutesRevisionID,
          !artifacts.minutesRevisions.contains(where: { $0.id == minutesRevisionID })
        {
          return MeetingDocument(
            body: nil,
            emptyHint: "无法读取这一版纪要。")
        }
        let body: String? = {
          if let minutesRevisionID,
            let revision = artifacts.minutesRevisions.first(where: { $0.id == minutesRevisionID })
          {
            return revision.content
          }
          return artifacts.minutes
        }()
        let structuredMinutes: MeetingMinutesDocument?
        let onJumpToTranscript: ((TimeInterval) -> Void)?
        if minutesRevisionID == nil {
          structuredMinutes = artifacts.structuredMinutes?.renderingSpeakerReferences(references)
          onJumpToTranscript = { [weak self] seconds in
            self?.jumpToTranscript(seconds)
          }
        } else {
          structuredMinutes = nil
          onJumpToTranscript = nil
        }
        return MeetingDocument(
          body: body.map(render),
          emptyHint: chineseMinutesEmptyHint(for: item),
          // 历史版本自己的结构由 `historyReading` 交给同页阅读；这里不拿最新结构画旧版，核对工作台也不出。
          structuredMinutes: structuredMinutes,
          onJumpToTranscript: onJumpToTranscript
        )
      case .english:
        return MeetingDocument(
          body: artifacts.minutesEnglish.map(render),
          emptyHint: englishMinutesEmptyHint(for: item)
        )
      }
    case .transcript:
      return MeetingDocument(
        // 呈现层套真名;落盘的 transcript.md 一个字都没动。
        body: artifacts.transcript.flatMap { _ in
          artifactCache[item.id]?.transcript.transcriptText(includingExcluded: true)
        },
        emptyHint: transcriptEmptyHint(for: item, showsAction: showsTranscriptionAction)
      )
    case .inMeeting:
      let selectedSnapshot =
        artifacts.summarySnapshots.first { $0.id == snapshotID }
        ?? artifacts.summarySnapshots.last
      var parts: [String] = []
      // 和页面一样去掉闲聊（Shaobo 2026-12-23 定）。
      let exclusions = exclusions(for: item)
      if let history = selectedSnapshot.map({ SummaryMarkdownRenderer.content(of: $0, excluding: exclusions) }),
        !history.isEmpty
      {
        parts.append(
          MeetingTranscriptSnapshot.renderSpeakerReferences(history, names: liveTopicReferences(for: item)))
      }
      if let notes = NoteImage.text(artifacts.notes.map({ exclusions.filterNotes($0, forModel: false) }),
        images: images(for: item)), !notes.isEmpty {
        parts.append(notes)
      }
      return MeetingDocument(
        body: parts.isEmpty ? nil : parts.joined(separator: "\n\n"),
        emptyHint: item.hasMeetingQA ? "没有可复制的内容，复制不带问答。" : "这场会议没有会中记录。"
      )
    }
  }

  /// 中英文纪要落盘时各自检查定稿状态，缺少正文的原因也分版本说明。
  private func chineseMinutesEmptyHint(for item: MeetingLibraryItem) -> String {
    if item.finalized {
      return "已定稿，没有中文版"
    }
    if item.status == .failed {
      return failedMinutesHint(for: item)
    }
    let hasTranscript = artifacts(for: item).transcript != nil
    if hasTranscript {
      return minutesBlockedReason(for: item) ?? "转写已就绪。可先确认发言人，再生成纪要。"
    }
    return "有转写后即可生成纪要。"
  }

  /// M17b、M17c:会后处理失败时按剩余工作分四种说法,中英文同一套。
  private func failedMinutesHint(for item: MeetingLibraryItem) -> String {
    guard item.hasAuthoritativeTranscript else { return "有转写后即可生成纪要。" }
    if item.hasPublishedCurrentCloudRun { return "转写已更新，可以生成纪要。" }
    if let blocked = minutesBlockedReason(for: item) { return blocked }
    return "可用原转写生成纪要。"
  }

  /// 当前应铺到纪要页签上的生成中缓冲区(单一事实源):
  /// 只在语种对得上时铺——英文正文铺到中文版下面比不铺更糟;
  /// 也只在「最新」视角下铺:用户翻到某个历史版本时,不该被生成中的内容顶掉。
  ///
  /// 失败后草稿留作取证;但这一语言已有成功的一版时,失败草稿不顶掉它
  /// (「失败保留成功稿」,meeting-recap 票 02 首轮评审:出字后失败会遮住成功稿、旁边还挂着旧行动)。
  func activeLiveMinutesDraft(for item: MeetingLibraryItem) -> PostMeetingLiveMinutesDraft? {
    guard
      let draft = postMeetingTasks.liveMinutesDraft(for: item.paths.directory),
      MinutesVariant(minutesLanguage: draft.language) == minutesVariant,
      minutesRevisionID == nil
    else {
      return nil
    }
    var stages = [minutesGenerationStage(for: item)]
    if minutesVariant == .english { stages.append(englishMinutesRetryStage(for: item)) }
    let failed = stages.contains { if case .failed = $0 { true } else { false } }
    if failed, hasPublishedMinutes(for: item, variant: minutesVariant) {
      return nil
    }
    return draft
  }

  private func hasPublishedMinutes(for item: MeetingLibraryItem, variant: MinutesVariant) -> Bool {
    let artifacts = artifacts(for: item)
    switch variant {
    case .chinese:
      return artifacts.minutes.map { !MinutesHistoryWriter.isQuickDraftPlaceholder($0) } ?? false
    case .english:
      return artifacts.minutesEnglish != nil
    }
  }

  func inMeetingNotesEmptyHint() -> String {
    let hidesAll = selectedItem.map { item in
      noteEntries(for: item).isEmpty
        && artifacts(for: item).notes?.contains(where: { !$0.isWhitespace }) == true
    } ?? false
    return hidesAll ? "补充记录都来自不进纪要的内容，没有显示。" : "这场会议没有补充记录。"
  }

  func inMeetingHistoryEmptyHint() -> String {
    hidesAllHistoryTopics ? "会中总结都来自不进纪要的内容，没有显示。" : "这场会议没有留下会中总结。"
  }

  /// 核对入口门:有规范化 minutes.json 且结构化视图真能构造。与 MinutesDocumentPane 同一口径。
  func canOpenCheckWorkbench(for item: MeetingLibraryItem) -> Bool {
    let document = document(for: item, tab: .minutes)
    guard
      let structuredMinutes = document.structuredMinutes,
      let body = document.body
    else {
      return false
    }
    return MinutesStructuredView.canRender(
      document: structuredMinutes,
      minutesMarkdown: body
    )
  }

  /// 「⋯」里出不出「核对」：内部开关开着、不在生成中、结构化视图能构造。
  func offersCheckWorkbench(for item: MeetingLibraryItem) -> Bool {
    verifyWorkbenchEnabled
      && activeLiveMinutesDraft(for: item) == nil
      && canOpenCheckWorkbench(for: item)
  }

  /// 核对工作台上下文(08-17 R-a):队列/指纹/已存判定/转写行/台账上下文一次备齐。
  /// 队列从 minutes.json 纯派生;判定只写 check.json——纪要与转写产物零写入。
  /// nil = 没有规范化 sidecar(旧会议),入口整行缺席。public:探针断言有/无 sidecar 两态。
  public func checkContext(for item: MeetingLibraryItem) -> MinutesCheckContext? {
    // 队列与指纹必须出自**同一份字节**:拿缓存的结构化文档配新鲜指纹,纪要刚换代而
    // artifactCache 未失效的窗口里,判定会挂到不属于它的指纹上(静默错版,R3 大忌)。
    guard
      let sidecarBytes = try? Data(contentsOf: item.paths.minutesStructured),
      let structuredMinutes = try? StructuredArtifactCodec.decode(
        MeetingMinutesDocument.self,
        from: sidecarBytes
      )
    else {
      return nil
    }
    let store = meetingStore
    let paths = item.paths
    return MinutesCheckContext(
      meetingID: item.id,
      queue: CheckQueueBuilder.build(from: structuredMinutes),
      currentFingerprint: MinutesFingerprint.hex(of: sidecarBytes),
      storedRecord: store.loadCheckRecord(at: paths),
      transcriptRows: transcriptRows(for: item),
      ledgerContext: CheckLedgerContext(
        directoryName: paths.directory.lastPathComponent,
        title: item.title,
        startedAt: item.startedAt,
        endedAt: item.endedAt,
        // 台账口径:语言以耳朵为准;auto 在台账行留空由用户填,不 machine 猜。
        language: item.language,
        sleepPauses: item.sleepPauses
      ),
      save: { record in
        do {
          try store.saveCheckRecord(record, at: paths)
          return nil
        } catch {
          return "判定没能保存：\(FailureReason.meetingInfo(error, what: "存核对判定"))"
        }
      },
      reportCopy: { [weak self] notice in
        self?.reportCopySuccess(notice)
      }
    )
  }

  /// 有权威转写、未定稿、这场会没有任何会后任务在跑 → 可生成纪要。
  ///
  /// 「在不在跑」统一问协调者:分裂成三个本地字典时,同一个 model 实例内就能一边
  /// 流式写纪要一边启动全量重精转,remount 一次更是直接把守卫清空。
  package func canGenerateMinutes(for item: MeetingLibraryItem) -> Bool {
    minutesVersion(for: item) != nil
  }

  /// 列表本身没有指纹，打开确认框时就固定它。已经捕获的版本不能用新缓存替换。
  func requestMinutes(for item: MeetingLibraryItem) {
    guard canGenerateMinutes(for: item) else { return }
    pendingMinutesGeneration = detailItem(for: item)
  }

  private func minutesVersion(for item: MeetingLibraryItem) -> (meetingID: UUID, fingerprint: String)? {
    guard postMeetingTasks.hasPipelineResolver, !item.finalized,
      item.status != .recording, item.status != .processing, !item.hasUnfinishedCloudTranscription,
      !postMeetingTasks.isRunning(directory: item.paths.directory),
      artifacts(for: item).transcript != nil,
      !postMeetingTasks.pendingNoteMeetings.value.contains(item.meetingID),
      checkingNotes[item.meetingID] == nil,
      let snapshot = artifactCache[item.id]?.transcript, snapshot.metadata.id == item.meetingID,
      let fingerprint = snapshot.transcriptFingerprint,
      item.transcriptFingerprint == nil || item.transcriptFingerprint == fingerprint
    else { return nil }
    return (item.meetingID, fingerprint)
  }

  /// 纪要生成阶段:协调者快照优先(app 生命周期,关窗/remount 都还在),收掉或重开以后只兜底**失败**
  /// ——没有纪要可看的会，盘上记着上次为什么没成。进行中不兜底:重启后留着的 `.md.partial`
  /// 只说明"上一轮没跑完",把它读成"正在跑"是编造进行中状态。
  func minutesGenerationStage(for item: MeetingLibraryItem) -> PostMeetingStage {
    if let stage = postMeetingTasks.stage(for: item.paths.directory, kinds: [.minutes]) { return stage }
    // 正在重新转写时，说转写的进度；换了新稿，这条记录也就清了。
    guard let failure = item.minutesFailure, !postMeetingStage(for: item).isRunning else { return .none }
    return .failed(reason: failure.advice.message)
  }

  /// 纪要失败条说的原因。来源顺序同上。
  func minutesFailureAdvice(for item: MeetingLibraryItem) -> LLMRecoveryAdvice {
    postMeetingTasks.recoveryAdvice(for: item.paths.directory, feature: .minutes)
      ?? item.minutesFailure?.advice ?? .history(feature: .minutes)
  }

  /// 独立生成纪要:复用 `regenerateMinutes`,不上传、不 submit、不追加 batchASR。
  ///
  /// F5:出几份由调用方(确认弹窗)当场给定,不再读 `batchLanguageDecision` 替用户决定
  /// ——该字段为 nil 或 `auto` 时会判成"要英文",让中文会白花一份钱。
  func generateMinutes(
    for item: MeetingLibraryItem,
    scope: MinutesGenerationScope
  ) {
    guard let version = minutesVersion(for: item) else { return }
    // 中文必出(主产物);英文只在用户这一次明确要了才出。
    guard
      postMeetingTasks.startMinutes(
        at: item.paths,
        languages: scope.languages,
        kind: .minutes, expecting: version
      )
    else {
      return
    }
    // AC13:正文马上就要往外写了,把用户带到能看见它的地方——「这场会」的正式纪要看法。
    // 生成一律从中文起(中文是主产物),所以变体也复位到中文、版本回到「最新」;
    // 原始数据开关也复位——新一轮默认先看排版投影。
    // 导航留在这里(按钮按下的当场),协调者完成时不得改动用户当前选择的会议。
    land(on: .minutes)
    minutesVariant = .chinese
    minutesRevisionID = nil
    showsRawLiveMinutes = false
  }

  private func englishMinutesEmptyHint(for item: MeetingLibraryItem) -> String {
    if item.finalized {
      return "已定稿，没有英文版"
    }
    if item.englishMinutesPartialFailure != nil {
      return retriesEnglishInline(for: item) ? "单独重试英文版不会重新精转。" : ""
    }
    return item.status == .failed
      ? failedMinutesHint(for: item)
      : "英文版还没生成"
  }

  func englishMinutesRetryStage(for item: MeetingLibraryItem) -> PostMeetingStage {
    postMeetingTasks.stage(for: item.paths.directory, kinds: [.englishMinutes]) ?? .none
  }

  func offersEnglishRetry(for item: MeetingLibraryItem) -> Bool {
    item.canRetryEnglishMinutes && postMeetingTasks.hasPipelineResolver
      && !postMeetingTasks.isRunning(directory: item.paths.directory)
  }

  /// 这次运行里记下的原因；重开以后没有。
  func currentEnglishFailureAdvice(for item: MeetingLibraryItem) -> LLMRecoveryAdvice? {
    postMeetingTasks.recoveryAdvice(for: item.paths.directory, feature: .englishMinutes)
  }

  func englishFailureAdvice(for item: MeetingLibraryItem) -> LLMRecoveryAdvice {
    currentEnglishFailureAdvice(for: item)
      ?? .history(feature: .englishMinutes, occurredAt: item.englishMinutesPartialFailure?.failedAt)
  }

  /// 提示条上直接有「重试英文版」：现在能重试，又没有要先处理的明确原因。
  private func retriesEnglishInline(for item: MeetingLibraryItem) -> Bool {
    offersEnglishRetry(for: item) && canRetryEnglishMinutes(for: item)
      && englishFailureAdvice(for: item).retryMessage != nil
  }

  func canRetryEnglishMinutes(for item: MeetingLibraryItem) -> Bool {
    item.canRetryEnglishMinutes && canGenerateMinutes(for: item)
  }

  /// 只重试英文版纪要:走 `regenerateMinutes(languages: [.english])`,
  /// 不上传、不 submit、不追加 batchASR 用量。
  func retryEnglishMinutes(for item: MeetingLibraryItem) {
    guard item.canRetryEnglishMinutes, let version = minutesVersion(for: item) else { return }
    postMeetingTasks.startMinutes(
      at: item.paths,
      languages: [.english],
      kind: .englishMinutes,
      successNotice: "英文版纪要已重新生成", expecting: version
    )
  }

  func postMeetingStage(for item: MeetingLibraryItem) -> PostMeetingStage {
    if localOfflineProgressOverride[item.id] != nil { return .running }
    if let stage = postMeetingTasks.stage(
      for: item.paths.directory,
      kinds: [.fullPostMeeting, .recovery]
    ) {
      return stage
    }
    if item.status == .processing {
      return .running
    }
    guard item.status == .failed else {
      return .none
    }
    return .failed(
      reason: item.postMeetingFailureReason ?? "这场会议没有留下具体失败原因"
    )
  }

  /// 会后处理失败的原因。会议库详情不再挂顶部状态横幅(08-10 用户改判:状态属于某一场
  /// 会议,该跟着那一行走),所以失败诊断改挂在详情头、紧邻「重新精转」入口。
  /// 事实源与行内记号、驾驶舱横幅完全一致:协调者快照优先、磁盘兜底,不新增第三套。
  func postMeetingFailureReason(for item: MeetingLibraryItem) -> String? {
    guard case .failed(let reason) = postMeetingStage(for: item) else { return nil }
    return reason
  }

  /// 失败行的处理建议(B2)。原因同样协调者优先、磁盘兜底;磁盘值只在它对应的就是
  /// 眼前这句失败文字时才用,否则按历史失败展示,不拿别的失败的原因配这一句。
  func postMeetingFailureAdvice(for item: MeetingLibraryItem) -> PostMeetingFailureAdvice? {
    guard let reason = postMeetingFailureReason(for: item) else { return nil }
    let cause =
      postMeetingTasks.transcriptionFailureCause(for: item.paths.directory)
      ?? (item.postMeetingFailureReason == reason ? item.postMeetingFailureCause : nil)
    return PostMeetingFailureAdvice(cause: cause, reason: reason)
  }

  /// 「精」记号:进行中 → 失败 → 磁盘事实。失败优先于「盘上还有上一轮的转写」——
  /// 最近一次精转失败了这件事必须看得见,那正是用户要找的入口。
  func transcriptionProgress(for item: MeetingLibraryItem) -> MeetingArtifactProgress {
    let stage = postMeetingStage(for: item)
    if stage.isRunning {
      return .inProgress
    }
    if case .failed = stage {
      // M27 与「本轮新稿已发布、只差纪要」:转写这一步仍算完成,不投「转写失败」。
      return failureKeepsUsableTranscript(item) ? .completed : .failed
    }
    return item.hasAuthoritativeTranscript ? .completed : .notStarted
  }

  /// 「纪」记号。失败只认**主产物**那一路(`.minutes`)的快照:
  /// 英文版是附加产物,08-07 契约明写「只在纪要页提示,不惊动会议库列表与状态徽章」,
  /// 所以英文重试只贡献「进行中」,不贡献「失败」。
  ///
  /// 纪要类失败按 08-07 不写 `failed` 状态。快照随 ⌘L 的 `dismissSettledFeedback()` 收掉之后:
  /// 没有纪要可看的会照盘上的 `minutesFailure` 继续写「纪要失败」,直到重试成功;
  /// 已有纪要的不记,回到「完成」(2026-12-23 定:旧纪要还能用,不一直挂着失败)。
  func minutesProgress(for item: MeetingLibraryItem) -> MeetingArtifactProgress {
    let minutesStage = minutesGenerationStage(for: item)
    if minutesStage.isRunning || englishMinutesRetryStage(for: item).isRunning {
      return .inProgress
    }
    if case .failed = minutesStage {
      return .failed
    }
    return item.hasFormalMinutes ? .completed : .notStarted
  }

  /// 会议页「现在重试」:再删一次这场会议没删掉的云端临时录音,只发删除请求。
  func retryRemoteAudioCleanup(for item: MeetingLibraryItem) -> Task<RemoteAudioCleanupStart, Never> {
    postMeetingTasks.startRemoteAudioCleanup(at: item.paths)
  }

  func isCleaningRemoteAudio(for item: MeetingLibraryItem) -> Bool {
    postMeetingTasks.isCleaningRemoteAudio(directory: item.paths.directory)
  }

  /// 会议页点「知道了」:持久化收起本场清理提示,保留账本待清理记录。
  func dismissRemoteAudioCleanupNotice(for item: MeetingLibraryItem) {
    do {
      _ = try meetingStore.dismissRemoteAudioCleanupNotice(at: item.paths)
      if let index = meetings.firstIndex(where: { $0.id == item.id }) {
        meetings[index].remoteAudioCleanupNotice = nil
      }
      objectWillChange.send()
    } catch {
      // 写盘失败时保留提示,避免界面假装已收起。
    }
  }

  func canRetryRemoteAudioCleanup(for item: MeetingLibraryItem) -> Bool {
    postMeetingTasks.hasRemoteCleanupResolver
      && !postMeetingTasks.isRunning(directory: item.paths.directory)
      && !postMeetingTasks.isCleaningRemoteAudio(directory: item.paths.directory)
  }

  func artifacts(for item: MeetingLibraryItem) -> MeetingArtifacts {
    if let cached = artifactCache[item.id] {
      return cached.artifacts
    }
    scheduleArtifactLoad(for: item)
    return .emptyLibrarySnapshot
  }

}
