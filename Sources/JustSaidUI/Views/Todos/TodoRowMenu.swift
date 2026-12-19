import JustSaidCore
import SwiftUI

/// The row ellipsis and the contextual menu use exactly the same native menu content.
struct TodoRowMenu: View {
  @ObservedObject var model: TodoPageModel
  let item: TodoItem
  var onOpenSource: (URL, TimeInterval?) -> Void

  var body: some View {
    // 行上最常用的三个动作也放进菜单最前面，字样同行上的悬停提示（ui-polish C-16）。
    Button(item.status == .done ? "标为未完成" : "标记为完成") { model.toggleComplete(item.id) }
      .disabled(item.removedAt != nil)
      .runtimeAccessibilityIdentifier("todos.menu.complete")
    if item.status == .open {
      Button(item.pinnedAt == nil ? "钉住待办" : "取消钉住") { model.togglePin(item.id) }
        .runtimeAccessibilityIdentifier("todos.menu.pin")
    }
    // 和行上出处显示的是同一场：搜索命中第二个来源时，打开的也是那一场。
    if let source = TodoRowSource.displayed(of: item, query: model.query) {
      Button("打开来源会议") { model.openSource(source, navigate: onOpenSource) }
        .disabled(!canOpen(source))
        .runtimeAccessibilityIdentifier("todos.menu.source")
    }
    Divider()
    // 与双击、无障碍动作同名（ui-polish C-17）。
    Button("展开详情") { model.beginEdit(item.id) }
      .runtimeAccessibilityIdentifier("todos.menu.edit")
    // 和「设优先级」一样给当前值打勾；日期不是这三个快捷日时都不勾（ui-polish C-17）。
    Menu("设截止") {
      dueShortcut("今天", offset: 0)
      dueShortcut("明天", offset: 1)
      Button {
        if let day = nextWeek {
          model.setDue(item.id, due: .date(TodoDay(day: day, timeZoneIdentifier: zone.identifier)))
        }
      } label: {
        // 周日时下周一就是明天，只勾「明天」（PR #514 评审）。
        option("下周", selected: isDue(on: nextWeek) && nextWeek != day(offset: 1))
      }
      Button { model.setDue(item.id, due: .none) } label: {
        option("无期限", selected: item.due == .none)
      }
      Button { model.setDue(item.id, due: .pending) } label: {
        option("截止待确认", selected: item.due == .pending)
      }
      Divider()
      Button("选择日期…") {
        model.beginEdit(item.id)
        model.requestEditorFocus(.due)
      }
    }
    .runtimeAccessibilityIdentifier("todos.menu.due")
    Menu("设优先级") {
      ForEach([TodoPriority.high, .normal, .low], id: \.rawValue) { priority in
        Button {
          model.setPriority(item.id, priority: priority)
        } label: {
          option(TodoText.priority(priority), selected: item.priority == priority)
        }
      }
    }
    .runtimeAccessibilityIdentifier("todos.menu.priority")
    // 子菜单标题不带省略号；子项都会先弹移动确认，所以带（ui-polish C-17）。
    Menu("移到象限") {
      ForEach(
        [
          TodoQuadrant.importantUrgent, .importantNotUrgent, .urgentNotImportant, .neither,
          .duePending,
        ], id: \.rawValue
      ) { target in
        Button("\(TodoText.quadrantTitle(target))…") { model.beginQuadrantMove(item.id, to: target) }
          .disabled(
            item.status != .open || TodoOrdering.quadrant(of: item, now: model.now) == target
          )
          .runtimeAccessibilityIdentifier("todos.menu.move.\(target.rawValue)")
      }
    }
    .disabled(item.status != .open)
    Divider()
    // 颜色交给系统菜单的 destructive 角色，自己给文字上色原生菜单不认（ui-polish C-17）。
    Button("移除", role: .destructive) { model.remove(item.id) }
    .runtimeAccessibilityIdentifier("todos.menu.remove")
  }

  private func canOpen(_ source: TodoSource) -> Bool {
    switch model.location(of: source) {
    case .present, .ambiguous: true
    case .deleted, .unavailable: false
    }
  }

  private var zone: TimeZone { TodoClock.zone(of: item) }
  private var nextWeek: String? { TodoDeadlineShortcuts.nextWeek(now: model.now, zone: zone) }

  private func isDue(on day: String?) -> Bool {
    guard let day, case .date(let due) = item.due else { return false }
    return due.day == day
  }

  @ViewBuilder
  private func option(_ title: String, selected: Bool) -> some View {
    if selected { Label(title, systemImage: "checkmark") } else { Text(title) }
  }

  private func day(offset: Int) -> String? {
    TodoDeadlineShortcuts.day(now: model.now, zone: zone, offset: offset)
  }

  private func dueShortcut(_ title: String, offset: Int) -> some View {
    let day = day(offset: offset)
    return Button {
      if let day {
        model.setDue(item.id, due: .date(TodoDay(day: day, timeZoneIdentifier: zone.identifier)))
      }
    } label: {
      option(title, selected: isDue(on: day))
    }
  }
}
