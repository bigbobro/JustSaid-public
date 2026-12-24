import Foundation
import JustSaidCore

/// 每个页面只保留最后一次成功删除的逆操作。关页时允许在途写入完成，但不再展示它的回执。
@MainActor
final class NoteDeletion: ObservableObject {
  typealias Restore = @MainActor () async throws -> Void

  @Published private(set) var message: String?
  @Published private(set) var busy = false
  @Published private var error: (id: AnyHashable, text: String)?
  private var restore: Restore?
  private var deletedText: String?
  private var generation = 0
  private var timer: Task<Void, Never>?
  private var started: ContinuousClock.Instant?
  private var remaining: Duration = .zero
  private var hovering = false

  func failure(for id: AnyHashable) -> String? {
    error?.id == id ? error?.text : nil
  }

  func remove(
    id: AnyHashable, text: String, hasMinutes: @escaping () -> Bool = { false },
    operation: @escaping @MainActor () async throws -> Restore
  ) {
    guard !busy else { return }
    busy = true
    error = nil
    let page = generation
    pause()
    Task {
      defer { busy = false }
      do {
        let action = try await operation()
        guard page == generation else { return }
        timer?.cancel()
        restore = action
        deletedText = text
        message = "已删除这条补充记录。" + (hasMinutes() ? "现在的纪要不变。" : "")
        remaining = .seconds(Tokens.V1.Motion.noteUndo)
        resume()
      } catch {
        guard page == generation else { return }
        self.error = (id, "没删掉：\(NotesController.savingReason(error))")
        resume()
      }
    }
  }

  func undo() {
    guard !busy, let restore else { return }
    timer?.cancel()
    busy = true
    let page = generation
    Task {
      defer { busy = false }
      do {
        try await restore()
        dismiss()
      } catch {
        guard page == generation else { return }
        remaining = .zero
        message = "没能撤销：\(NotesController.savingReason(error))"
      }
    }
  }

  /// 同一条重存时先停用撤销，避免两笔写入各自加回一份。重存失败仍可撤销。
  func whileSaving(_ note: SavedNote, write: () async throws -> Void) async throws {
    guard let deletedText, note.matches(deletedText) else {
      try await write()
      return
    }
    guard !busy else { throw NoteChanged() }
    busy = true
    pause()
    defer {
      busy = false
      if message != nil { resume() }
    }
    try await write()
    saved(note)
  }

  func saved(_ note: SavedNote) {
    if let deletedText, note.matches(deletedText) { dismiss() }
  }

  func dismiss() {
    generation += 1
    timer?.cancel()
    started = nil
    hovering = false
    restore = nil
    deletedText = nil
    message = nil
    error = nil
  }

  func hover(_ inside: Bool) {
    guard inside != hovering else { return }
    hovering = inside
    if inside {
      pause()
    } else if message != nil, !busy {
      resume()
    }
  }

  private func pause() {
    timer?.cancel()
    if let started { remaining -= started.duration(to: .now) }
    started = nil
  }

  private func resume() {
    guard !hovering, remaining > .zero else { return }
    started = .now
    timer = Task { [weak self, remaining] in
      do { try await Task.sleep(for: remaining) } catch { return }
      if !Task.isCancelled { self?.dismiss() }
    }
  }
}
