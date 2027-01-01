import JustSaidCore
import SwiftUI

struct TodoListView: View {
  @ObservedObject var model: TodoPageModel
  var onOpenSource: (URL, TimeInterval?) -> Void

  var body: some View {
    ScrollViewReader { proxy in
      list.onAppear {
        guard let id = model.findScrollTarget else { return }
        focusNextTurn {
          guard model.findScrollTarget == id else { return }
          model.findScrollTarget = nil
          proxy.scrollTo(id, anchor: .center)
        }
      }
    }
    .id(model.findListGeneration)
  }

  private var list: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Tokens.V1.Space.md) {
        if model.isSearching {
          let open = model.openSections.flatMap(\.items)
          let completed = model.completed
          let done = completed.known + completed.unknownTime
          group("未完成", items: open, identifier: "todos.group.search-open")
          if !open.isEmpty && !done.isEmpty { TodoListRows.rule }
          group("已完成", items: done, identifier: "todos.group.search-done")
        } else if model.scope == .done {
          let completed = model.completed
          group("已完成", items: completed.known, identifier: "todos.group.done")
          if !completed.known.isEmpty && !completed.unknownTime.isEmpty { TodoListRows.rule }
          group("完成时间未知", items: completed.unknownTime, identifier: "todos.group.done-unknown")
        } else if model.scope == .pending {
          TodoListRows(model: model, items: model.visibleItems, onOpenSource: onOpenSource)
        } else {
          let sections = model.openSections
          ForEach(sections, id: \.group) { section in
            if section.group != sections.first?.group { TodoListRows.rule }
            group(
              TodoText.groupTitle(section.group), items: section.items,
              pinned: section.group == .pinned, warning: section.group == .overdue,
              identifier: "todos.group.\(section.group.rawValue)")
          }
        }
      }
      .padding(.horizontal, Tokens.V1.Size.pagePad)
      .padding(.top, Tokens.V1.Space.md)
      .padding(.bottom, V1ReceiptMetrics.listBottomRoom)
    }
    .rememberedScrollOffset(Binding(get: { model.scrollOffset }, set: { model.scrollOffset = $0 }))
    .runtimeAccessibilityIdentifier("todos.list")
  }

  @ViewBuilder
  private func group(
    _ title: String, items: [TodoItem], pinned: Bool = false, warning: Bool = false,
    identifier: String
  ) -> some View {
    if !items.isEmpty {
      VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
        // 钉住组头写本组行数，不写已钉数／上限（ui-polish Q5）。
        HStack(spacing: Tokens.V1.Space.xs) {
          if pinned { Image(systemName: "pin.fill").foregroundStyle(Tokens.V1.Color.accent) }
          Text(title).font(Tokens.V1.Text.strong.font)
          Text("\(items.count)").monospacedDigit()
        }
        .font(Tokens.V1.Text.meta.font)
        .foregroundStyle(warning ? Tokens.V1.Color.warn : Tokens.V1.Color.quietInk)
        .frame(minHeight: Tokens.V1.Text.strong.lineHeight)
        .runtimeAccessibilityIdentifier(identifier)
        TodoListRows(model: model, items: items, onOpenSource: onOpenSource)
      }
    }
  }
}

/// 组内的线贴着行，组间的线两侧留白。回收箱沿用组内排法。
struct TodoListRows: View {
  let model: TodoPageModel
  let items: [TodoItem]
  let onOpenSource: (URL, TimeInterval?) -> Void

  var body: some View {
    VStack(spacing: 0) {
      ForEach(items) { item in
        if item.id != items.first?.id { Self.rule }
        TodoRowView(model: model, item: item, onOpenSource: onOpenSource)
          .id(item.id)
      }
    }
  }

  fileprivate static var rule: some View {
    Rectangle().fill(Tokens.V1.Color.matrix)
      .frame(height: Tokens.V1.Size.controlRuleWidth)
      .allowsHitTesting(false)
  }
}
