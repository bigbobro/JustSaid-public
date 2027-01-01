import AppKit
import JustSaidCore
import SwiftUI

/// 改选中的几个字，连同打开菜单那一刻的会议、稿子和手改底稿。
struct SpeakerWordsEdit {
  let words: TranscriptWords
  let item: MeetingLibraryItem
  var edits: SpeakerHandEdits
}

/// 改给不进纪要的人，这段照样会进：改之前问一句。
struct SpeakerWordsConfirmation {
  let edit: SpeakerWordsEdit
  let target: SpeakerWordsTarget

  var title: String { "「\(target.name)」不进纪要，但这些话仍会进" }
}

/// 正文上方那一条：换回了旧稿，或者有更正坏了。一次只出一条。
struct SpeakerSpanNotice: Equatable {
  enum Kind: String { case returned, unusable, unmatched }
  let kind: Kind
  let count: Int
  /// 按原文顺序，「看下一处」依次去的段。
  let lines: [TranscriptSpeechLine]

  var text: String {
    switch kind {
    case .returned: "换回了以前的转写，你改过的 \(count) 处发言人也恢复了。"
    case .unusable: "有 \(count) 段改过发言人，但记录坏了，现在显示的是原来的人。"
    case .unmatched: "有 \(count) 处改过发言人，但记录坏了，现在显示的是原来的人。"
    }
  }
}

enum AccessibilityAnnouncement {
  @MainActor static func post(_ text: String) {
    guard let window = NSApp?.keyWindow ?? NSApp?.mainWindow else { return }
    NSAccessibility.post(
      element: window, notification: .announcementRequested,
      userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
  }
}

extension MeetingLibraryModel {
  func resetSpeakerWords() {
    speakerWordsConfirmation = nil
    speakerSpanStep = nil
  }

  func requestSpeakerWordsName(_ edit: SpeakerWordsEdit) {
    guard requestSpeakerOverride(for: edit.words.line, of: edit.item) else { return }
    pendingSpeakerOverride?.words = edit
  }

  func assignSpeakerWords(_ edit: SpeakerWordsEdit, to target: SpeakerWordsTarget) {
    guard isExcluded(target.target, of: edit.item),
      !exclusions(for: detailItem(for: edit.item)).isExcluded(line: edit.words.line)
    else { return saveSpeakerWords(edit, to: target) }
    speakerWordsConfirmation = .init(edit: edit, target: target)
  }

  func confirmSpeakerWords(_ confirmation: SpeakerWordsConfirmation, excludingLine: Bool = false) {
    speakerWordsConfirmation = nil
    let edit = confirmation.edit
    saveSpeakerWords(edit, to: confirmation.target)
    guard excludingLine, speakerNameError == nil else { return }
    excludeTranscriptLine(edit.words.line, of: edit.item) { "发言人改好了，但这段没能设为不进纪要：\($0)" }
  }

  /// 手填的条里确定。正好是名册里唯一一个人的名字，就是选了他。
  func fillSpeakerWords(_ edit: SpeakerWordsEdit, with choice: SpeakerChoice) {
    switch choice {
    case .person(let person):
      assignSpeakerWords(edit, to: .init(target: .person(person.id, name: person.name), name: person.name))
    case .typed(let name): assignSpeakerWords(edit, to: .init(target: .text(name), name: name))
    case .me: break  // 这里不列「我」。
    }
  }

  func addToRoster(_ name: String, for edit: SpeakerWordsEdit) async {
    do {
      fillSpeakerWords(edit, with: .person(try await RosterPeople.shared.add(name)))
    } catch {
      fillSpeakerWords(edit, with: .typed(name))
      if speakerNameError == nil {
        speakerNameError = RosterPeople.addFailure(nicknameSaved: speakerWordsConfirmation == nil)
      }
    }
  }

  func clearUnusableSpans(_ edit: SpeakerWordsEdit) {
    if writeSpeakerWords(.restore, edit, failure: { "没能清除：\($0)" }) {
      announceSpeakerChange("已清除")
    }
  }

  private func saveSpeakerWords(_ edit: SpeakerWordsEdit, to target: SpeakerWordsTarget) {
    guard writeSpeakerWords(.assign(target.target), edit, failure: { "没能改成「\(target.name)」：\($0)" })
    else { return }
    if case .person(let id, _) = target.target { RosterPeople.shared.note(id) }
    announceSpeakerChange("已改成「\(target.name)」")
  }

  private func writeSpeakerWords(
    _ change: SpeakerSpanEdit, _ edit: SpeakerWordsEdit, failure: (_ reason: String) -> String
  ) -> Bool {
    let item = edit.item
    guard let index = meetings.firstIndex(where: { $0.id == item.id }) else { return false }
    do {
      let fingerprint = try requireTranscriptEditContext(for: item)
      let metadata = try meetingStore.editSpeakerSpan(
        change, line: edit.words.line.overrideKey, range: edit.words.range, at: item.paths, meetingID: item.meetingID,
        expectedTranscriptFingerprint: fingerprint, expectedEdits: edit.edits)
      applyLineNaming(metadata, at: index, of: item)
      return true
    } catch {
      speakerNameError = failure(FailureReason.speakerNames(error))
      if case .transcriptChanged? = error as? MeetingStoreError { refreshHandEdits(of: item) }
      return false
    }
  }

  /// 别处先改过了：换上最新的，让人看到以后再决定要不要还这么改。
  private func refreshHandEdits(of item: MeetingLibraryItem) {
    guard let latest = try? meetingStore.readNamedTranscript(at: item.paths), latest.metadata.id == item.meetingID,
      latest.transcriptFingerprint == item.transcriptFingerprint
    else { return }
    updateTranscriptMetadata(latest.metadata, for: item, namingChanged: true)
    invalidateTranscriptPresentation(forMeetingID: item.id)
    if let edits = latest.handEdits { pendingSpeakerOverride?.words?.edits = edits }
  }

  /// 这个人整个不进纪要。编号、名册里的人和手填的名字都认。
  private func isExcluded(_ target: SpeakerSpan.Target, of item: MeetingLibraryItem) -> Bool {
    let item = detailItem(for: item)
    guard !item.excludedSpeakers.isEmpty, let transcript = artifactCache[item.id]?.transcript else { return false }
    return item.excludedSpeakers.contains { label in
      switch target {
      case .label(let picked): picked == label
      case .person(let id, _):
        transcript.pickedLabels[label] == id
          || transcript.recognizedSpeakers[label]?.contains { $0.line == nil && $0.profileID == id } == true
      case .text(let name): name == label || name == item.speakerNames[label]
      }
    }
  }

  // MARK: - 正文上方的提示

  private func dismissKey(_ kind: SpeakerSpanNotice.Kind, _ item: MeetingLibraryItem) -> String {
    "\(kind):\(item.id):\(item.transcriptFingerprint ?? "")"
  }

  func speakerSpanNotice(for item: MeetingLibraryItem) -> SpeakerSpanNotice? {
    guard let transcript = artifactCache[item.id]?.transcript,
      transcript.needsSpanReview || !transcript.unusableSpanLines.isEmpty
    else { return nil }
    func isDismissed(_ kind: SpeakerSpanNotice.Kind) -> Bool { dismissedSpanNotices.contains(dismissKey(kind, item)) }
    let lines = transcriptRows(for: item).compactMap { row -> TranscriptSpeechLine? in
      if case .speech(let line) = row { return line }
      return nil
    }
    if transcript.needsSpanReview, !isDismissed(.returned) {
      let changed = lines.filter { $0.changedPlaces > 0 }
      if !changed.isEmpty {
        return .init(kind: .returned, count: changed.map { $0.changedPlaces }.reduce(0, +), lines: changed)
      }
    }
    let unusable = lines.filter { transcript.unusableSpanLines.contains($0.overrideKey) }
    if !unusable.isEmpty, !isDismissed(.unusable) { return .init(kind: .unusable, count: unusable.count, lines: unusable) }
    guard transcript.unmatchedSpanCount > 0, !isDismissed(.unmatched) else { return nil }
    return .init(kind: .unmatched, count: transcript.unmatchedSpanCount, lines: [])
  }

  /// 去下一处，到末处以后回第一处。不播放。
  func showNextSpeakerSpan(_ notice: SpeakerSpanNotice) {
    let last = speakerSpanStep.flatMap { $0.notice == notice.kind ? $0.lineIndex : nil } ?? .min
    guard let line = notice.lines.first(where: { $0.index > last }) ?? notice.lines.first,
      let seconds = TranscriptAnchor(timecode: line.timestamp).seconds
    else { return }
    cancelTranscriptBatch()
    clearSpeakerHighlight()
    speakerFilters = []
    speakerSpanStep = (notice.kind, line.index)
    var request = TranscriptJumpRequest(seconds: seconds, lineKey: line.overrideKey)
    request.requiresExactLine = true
    transcriptJumpRequest = request
  }

  /// 点了「知道了」：这次打开 App 期间不再出现，记录不删。换回旧稿的还要存下来，没存上就下次再提醒，不报错。
  func dismissSpeakerSpanNotice(_ notice: SpeakerSpanNotice, of item: MeetingLibraryItem) {
    dismissedSpanNotices.insert(dismissKey(notice.kind, item))
    guard notice.kind == .returned else { return }
    do {
      let fingerprint = try requireTranscriptEditContext(for: item)
      try meetingStore.confirmReturnedSpans(
        at: item.paths, meetingID: item.meetingID, expectedTranscriptFingerprint: fingerprint)
      guard let metadata = artifactCache[item.id]?.transcript.metadata else { return }
      updateTranscriptMetadata(metadata, for: item, namingChanged: true)
    } catch {
      _ = FailureReason.speakerNames(error)  // 原因进系统日志。
    }
  }
}

struct SpeakerWordsDialog: ViewModifier {
  @ObservedObject var model: MeetingLibraryModel

  func body(content: Content) -> some View {
    content.confirmationDialog(
      model.speakerWordsConfirmation?.title ?? "",
      isPresented: Binding(
        get: { model.speakerWordsConfirmation != nil }, set: { if !$0 { model.speakerWordsConfirmation = nil } }),
      titleVisibility: .visible, presenting: model.speakerWordsConfirmation
    ) { confirmation in
      Button("只改发言人") { model.confirmSpeakerWords(confirmation) }
      Button("改发言人，整段不进纪要") { model.confirmSpeakerWords(confirmation, excludingLine: true) }
      Button("取消", role: .cancel) {}
    }
  }
}

extension MeetingLibraryView {
  @ViewBuilder
  func speakerSpanNotice(_ item: MeetingLibraryItem) -> some View {
    if let notice = model.speakerSpanNotice(for: item) {
      NoticeShell(
        level: notice.kind == .returned ? .info : .warn,
        systemImage: notice.kind == .returned ? "info.circle" : "exclamationmark.triangle", text: notice.text
      ) {
        if !notice.lines.isEmpty {
          Button("看下一处") {
            closeTranscriptSearch()
            model.showNextSpeakerSpan(notice)
          }
          .buttonStyle(.v1Quiet)
          .runtimeAccessibilityIdentifier("transcript.spans.next")
        }
        Button("知道了") { model.dismissSpeakerSpanNotice(notice, of: item) }
          .buttonStyle(.v1Quiet)
          .runtimeAccessibilityIdentifier("transcript.spans.dismiss")
      }
      .padding(.vertical, Tokens.V1.Space.xs)
      .leadingReadingColumn()
      .runtimeAccessibilityIdentifier("transcript.spans.notice", probeLabel: notice.text)
    }
  }
}
