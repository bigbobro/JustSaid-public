import JustSaidCore
import SwiftUI

/// 一场会的「存为补充记录」：哪些存过、存上没有。存没存过只看 `notes.md`，不另记。
@MainActor
final class SavedNotes: ObservableObject {
  enum Status: Equatable {
    case unsaved, saving, saved
    case failed(String)
  }

  @Published private var lines: [String] = []
  @Published private var attempts: [SavedNote: Status] = [:]
  private let controller: NotesController
  private let store: MeetingStore
  let paths: MeetingPaths
  let meetingID: UUID
  /// 存上以后。会议页据此重读补充记录、出回执。
  var onSaved: () -> Void = {}
  var onEdited: () -> Void = {}
  var hasMinutes: () -> Bool = { false }
  let deletion = NoteDeletion()
  private var revision = 0

  init(controller: NotesController, store: MeetingStore, paths: MeetingPaths, meetingID: UUID) {
    self.controller = controller
    self.store = store
    self.paths = paths
    self.meetingID = meetingID
  }

  func status(of note: SavedNote) -> Status {
    lines.contains(where: note.matches) ? .saved : attempts[note] ?? .unsaved
  }

  /// 返回 `notes.md` 有没有因为合并另一台电脑存下的而变。
  @discardableResult
  func load() async -> Bool {
    let merged = await controller.mergeConflictCopies(paths, meetingID: meetingID, store: store)
    await refresh()
    return merged
  }

  func save(_ note: SavedNote) {
    switch status(of: note) {
    case .saving, .saved: return
    case .unsaved, .failed: attempts[note] = .saving
    }
    Task {
      do {
        let receipt = controller.liveSavedNotes === self ? controller.deletion : deletion
        try await receipt.whileSaving(note) {
          try await controller.save(note, to: paths, meetingID: meetingID, store: store)
        }
        await refresh()
        attempts[note] = nil
        onSaved()
      } catch {
        attempts[note] = .failed(NotesController.savingReason(error))
      }
    }
  }

  func refresh() async {
    revision += 1
    let request = revision
    let result = await readLines()
    if revision == request { lines = result }
  }

  func delete(_ entry: MeetingNoteEntry) {
    guard !entry.isPending else { return }
    guard case .text(let record) = entry.source else {
      if case .image(let image) = entry.source { deleteImage(image) }
      return
    }
    deletion.remove(id: entry.id, text: record.raw, hasMinutes: hasMinutes) { [self] in
      try await edit(record, restore: false)
      return { [weak self] in
        guard let self else { throw NoteChanged() }
        try await self.edit(record, restore: true)
      }
    }
  }

  private func deleteImage(_ image: NoteImage) {
    guard image.meetingID == meetingID else { return }
    let paths = paths
    let store = store
    deletion.remove(id: image.id, text: "", hasMinutes: hasMinutes) { [self] in
      guard controller.owner != .meeting(meetingID) else { throw NoteChanged() }
      await controller.flushPendingWrites(for: .meeting(meetingID))
      let removed = try await Task.detached(priority: .userInitiated) {
        try store.noteImage(image, at: paths, removing: true)
      }.value
      onEdited()
      return { [weak self] in
        guard let self, self.controller.owner != .meeting(image.meetingID) else { throw NoteChanged() }
        try await Task.detached(priority: .userInitiated) { try store.saveNoteImage(removed, at: paths) }.value
        self.onEdited()
      }
    }
  }

  private func edit(_ record: NoteRecord, restore: Bool) async throws {
    do {
      try await controller.edit(record, restore: restore, paths: paths, meetingID: meetingID, store: store)
    } catch let error as NoteChanged {
      await refresh()
      onEdited()
      throw error
    }
    await refresh()
    onEdited()
  }

  private func readLines() async -> [String] {
    let paths = paths
    return await Task.detached(priority: .userInitiated) { SavedNoteFile.lines(paths) }.value
  }
}

private struct SavedNotesKey: EnvironmentKey {
  static let defaultValue: SavedNotes? = nil
}

extension EnvironmentValues {
  /// 眼前这场会能往哪里存。nil 的地方不出「存为补充记录」。
  var savedNotes: SavedNotes? {
    get { self[SavedNotesKey.self] }
    set { self[SavedNotesKey.self] = newValue }
  }
}

/// 一条回答下面的「存为补充记录」；存过写「已存」，没存上写原因，还能再点。
struct SaveAsNoteButton: View {
  let note: SavedNote
  @ObservedObject var notes: SavedNotes
  let identifier: String

  var body: some View {
    let status = notes.status(of: note)
    if status == .saved {
      SavedMark(identifier: identifier)
        .frame(minHeight: Tokens.V1.Size.controlSm)
    } else {
      Button {
        notes.save(note)
      } label: {
        Label("存为补充记录", systemImage: "note.text")
          .font(Tokens.V1.Text.meta.font)
          .foregroundStyle(Tokens.V1.Color.accent)
      }
      .buttonStyle(.plain)
      .disabled(status == .saving)
      .frame(minHeight: Tokens.V1.Size.controlSm)
      .runtimeAccessibilityIdentifier(identifier, probeLabel: "存为补充记录")
    }
  }
}

/// 「没存上：〈原因〉」，放在按钮下面一行。
struct SaveAsNoteFailure: View {
  let note: SavedNote
  @ObservedObject var notes: SavedNotes
  let identifier: String

  var body: some View {
    if case .failed(let reason) = notes.status(of: note) {
      let text = "没存上：\(reason)"
      Text(text)
        .font(Tokens.V1.Text.meta.font)
        .foregroundStyle(Tokens.V1.Color.warn)
        .fixedSize(horizontal: false, vertical: true)
        .runtimeAccessibilityIdentifier(identifier + ".failure", probeLabel: text)
    }
  }
}

private struct SavedMark: View {
  let identifier: String

  var body: some View {
    Text("已存")
      .font(Tokens.V1.Text.meta.font)
      .foregroundStyle(Tokens.V1.Color.ink3)
      .runtimeAccessibilityIdentifier(identifier, probeLabel: "已存")
  }
}

extension View {
  /// 视角里的一块能存：右键菜单一项，悬停时块尾一颗图标。图标画在右边的页边距里，不挤正文。
  @ViewBuilder
  func savableAsNote(_ note: SavedNote?, in notes: SavedNotes?, identifier: String) -> some View {
    if let note, let notes {
      modifier(SavableBlock(note: note, notes: notes, identifier: identifier))
    } else {
      self
    }
  }
}

private struct SavableBlock: ViewModifier {
  let note: SavedNote
  @ObservedObject var notes: SavedNotes
  let identifier: String
  @State private var hovering = false
  @FocusState private var focused: Bool

  func body(content: Content) -> some View {
    let status = notes.status(of: note)
    let margin = Tokens.V1.Space.md
    VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
      content
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottomTrailing) {
          if status != .saved {
            Button { notes.save(note) } label: {
              Image(systemName: "note.text")
                .font(Tokens.V1.Text.micro.font)
                .foregroundStyle(Tokens.V1.Color.accent)
                .frame(width: margin, height: Tokens.V1.Size.controlSm)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focused($focused)
            .disabled(status == .saving)
            .opacity(hovering || focused ? 1 : 0)
            .help("存为补充记录")
            .accessibilityLabel("存为补充记录")
            .runtimeAccessibilityIdentifier(identifier, probeLabel: "存为补充记录")
            .offset(x: margin)
          }
        }
      if status == .saved { SavedMark(identifier: identifier) }
      SaveAsNoteFailure(note: note, notes: notes, identifier: identifier)
    }
    .padding(.trailing, margin)
    .contentShape(Rectangle())
    .onHover { hovering = $0 }
    .contextMenu {
      Button(status == .saved ? "已存" : "存为补充记录") { notes.save(note) }
        .disabled(status == .saved || status == .saving)
    }
    .padding(.trailing, -margin)
  }
}
