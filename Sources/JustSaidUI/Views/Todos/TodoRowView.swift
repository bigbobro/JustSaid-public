import JustSaidCore
import SwiftUI

struct TodoRowView: View {
  @ObservedObject var model: TodoPageModel
  let item: TodoItem
  var narrow: Bool = false
  /// 四象限的格子已经说明了重要与否，格里的行不写优先级（ui-polish C-13）。
  var showsPriority = true
  var popoverTrailingOffset: CGFloat = 0
  var onOpenSource: (URL, TimeInterval?) -> Void
  @State private var hovering = false
  @FocusState private var rowFocused: Bool
  @State private var rowWidth = Tokens.V1.Size.sideWidth
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var selected: Bool { model.selectedID == item.id }
  /// 回收箱里的行只读：没有快速编辑，单击直接看详情（PR #514 评审）。
  private var removed: Bool { item.removedAt != nil }
  private var placeholder: Bool { model.activeDraggingID == item.id }
  private var confirming: Bool { model.move?.itemID == item.id }
  private var due: (primary: String, secondary: String?, emphasized: Bool) {
    TodoText.due(of: item, now: model.now)
  }

  var body: some View {
    HStack(alignment: .top, spacing: Tokens.V1.Space.sm) {
      completeButton.padding(.top, Tokens.V1.Space.s2xs)
      VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
        HStack(alignment: .top, spacing: Tokens.V1.Space.xs) {
          TodoHighlightedText(text: model.displayTitle(item), query: model.query)
            .font(Tokens.V1.Text.body.font)
            .foregroundStyle(item.status == .done ? Tokens.V1.Color.ink3 : Tokens.V1.Color.ink)
            .strikethrough(item.status == .done)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .focusable()
            .focused($rowFocused)
            .onKeyPress(.return) {
              model.showDetail(item.id)
              return .handled
            }
            .onKeyPress(.space) {
              guard !removed else { return .ignored }
              model.showPopover(item.id)
              return .handled
            }
            .accessibilityElement()
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(model.displayTitle(item))
            .accessibilityAction { select() }
            .accessibilityActions {
              if !removed {
                Button("快速编辑") { model.showPopover(item.id) }
              }
              Button("展开详情") { model.showDetail(item.id) }
            }
            .runtimeAccessibilityIdentifier("todos.row.\(item.id.uuidString)")
          actions
        }
        metadata.runtimeAccessibilityIdentifier("todos.row.metadata.\(item.id.uuidString)")
        // 来源会名命中直接高亮在第二行的会名上，只有备注命中才多一行摘录（ui-polish C-04）。
        if model.searchMatch(for: item)?.fields.contains(.note) == true {
          TodoHighlightedText(text: item.note, query: model.query)
            .font(Tokens.V1.Text.meta.font).foregroundStyle(Tokens.V1.Color.ink3)
            .fixedSize(horizontal: false, vertical: true)
            .runtimeAccessibilityIdentifier("todos.match.note.\(item.id.uuidString)")
        }
      }
    }
    .padding(.vertical, Tokens.V1.Space.sm)
    .padding(.horizontal, Tokens.V1.Space.xs)
    .background(
      selected ? Tokens.V1.Color.paper3 : (hovering ? Tokens.V1.Color.paper2 : .clear),
      in: RoundedRectangle(cornerRadius: Tokens.V1.Radius.sm)
    )
    .overlay(alignment: .bottom) {
      Rectangle().fill(Tokens.V1.Color.rule).frame(height: Tokens.V1.Size.controlRuleWidth)
    }
    .opacity(placeholder ? 0 : (confirming ? Tokens.V1.Feedback.disabledOpacity : 1))
    .overlay {
      if placeholder {
        RoundedRectangle(cornerRadius: Tokens.V1.Radius.sm)
          .strokeBorder(
            Tokens.V1.Color.controlRule,
            style: StrokeStyle(
              lineWidth: Tokens.V1.Size.controlRuleWidth,
              dash: [Tokens.V1.Space.xs, Tokens.V1.Space.xs])
          )
          .allowsHitTesting(false)
          .runtimeAccessibilityIdentifier("todos.drag.placeholder.\(item.id.uuidString)")
      } else if confirming {
        Color.clear.allowsHitTesting(false)
          .runtimeAccessibilityIdentifier("todos.move.source-dim.\(item.id.uuidString)")
      }
    }
    .onGeometryChange(for: CGFloat.self) {
      $0.size.width
    } action: {
      rowWidth = $0
    }
    .animation(.easeOut(duration: Tokens.V1.Motion.fast), value: placeholder)
    .animation(
      .easeOut(duration: reduceMotion ? Tokens.V1.Motion.fast : Tokens.V1.Motion.base),
      value: confirming
    )
    .contentShape(Rectangle())
    .onTapGesture(count: 2) { model.showDetail(item.id) }
    .onTapGesture { select() }
    .onHover { hovering = $0 }
    .modifier(
      TodoNativeDragSource(model: model, item: item, width: rowWidth)
    )
    .contextMenu {
      if item.removedAt == nil { TodoRowMenu(model: model, item: item, onOpenSource: onOpenSource) }
    }
    .modifier(TodoMovePopoverAnchor(model: model, anchor: .row(item.id)))
    // The reserved trailing gutter keeps the native arrow beside the row without covering text.
    .popover(
      isPresented: Binding(
        get: { model.popoverID == item.id },
        set: { if !$0 && model.popoverID == item.id { model.closePopover() } }),
      attachmentAnchor: .rect(
        .rect(
          CGRect(
            x: rowWidth + popoverTrailingOffset, y: Tokens.V1.Space.sm,
            width: Tokens.V1.Size.controlRuleWidth, height: Tokens.V1.Size.controlSm))),
      arrowEdge: .trailing
    ) {
      TodoEditorView(model: model, onOpenSource: onOpenSource)
        .frame(width: Tokens.V1.Size.todoPopoverWidth, height: Tokens.V1.Size.settingsForm)
        .background(Tokens.V1.Color.raised)
        .onExitCommand { model.closePopover() }
        .runtimeAccessibilityIdentifier("todos.row-popover")
    }
  }

  private func select() {
    if removed { model.showDetail(item.id) } else { model.selectItem(item.id) }
    rowFocused = true
  }

  private var completeButton: some View {
    Button {
      model.toggleComplete(item.id)
    } label: {
      Image(systemName: item.status == .done ? "checkmark.circle.fill" : "circle")
        .font(.system(size: Tokens.V1.Size.checkBox))
        .foregroundStyle(item.status == .done ? Tokens.V1.Color.ink3 : Tokens.V1.Color.controlRule)
        .frame(width: Tokens.V1.Size.checkBox, height: Tokens.V1.Size.checkBox)
    }
    .buttonStyle(.plain)
    .disabled(!model.canMutate || item.removedAt != nil)
    .help(item.status == .done ? "标为未完成" : "标记为完成")
    .accessibilityLabel(item.status == .done ? "标为未完成：\(model.displayTitle(item))" : "标记为完成：\(model.displayTitle(item))")
    .runtimeAccessibilityIdentifier("todos.check.\(item.id.uuidString)")
  }

  private var metadata: some View {
    let source = TodoRowSource.displayed(of: item, query: model.query)
    return TodoRowMetadata(
      item: item, now: model.now, assignee: model.displayAssignee(item), query: model.query,
      source: source, showsPriority: showsPriority
    ) { title in
      if let source { sourceLink(source, title: title) }
    }
  }

  @ViewBuilder
  private func sourceLink(_ source: TodoSource, title: TodoHighlightedText) -> some View {
    switch model.location(of: source) {
    case .present, .ambiguous:
      Button { model.openSource(source, navigate: onOpenSource) } label: { title }
        .buttonStyle(.plain).foregroundStyle(Tokens.V1.Color.accent)
        .help(TodoRowSource.help(source))
        .runtimeAccessibilityIdentifier("todos.source.\(source.id.uuidString)")
    case .deleted:
      HStack(spacing: 0) { title; Text(" · \(TodoText.deleted)") }.foregroundStyle(Tokens.V1.Color.ink3)
        .help(TodoRowSource.help(source))
        .runtimeAccessibilityIdentifier("todos.source.deleted.\(source.id.uuidString)")
    case .unavailable:
      HStack(spacing: 0) { title; Text(" · \(TodoText.unavailable)") }.foregroundStyle(Tokens.V1.Color.ink3)
        .help(TodoRowSource.help(source))
        .runtimeAccessibilityIdentifier("todos.source.unavailable.\(source.id.uuidString)")
    }
  }

  @ViewBuilder private var actions: some View {
    if item.removedAt != nil {
      // 回收箱里同一种行，行尾只有「恢复」（ui-polish C-18）。
      Button("恢复") { model.restore(item.id) }
        .buttonStyle(.v1Outline.height(Tokens.V1.Size.controlSm))
        .runtimeAccessibilityIdentifier("todos.restore.\(item.id.uuidString)")
    } else {
      openActions
    }
  }

  private var openActions: some View {
    HStack(spacing: Tokens.V1.Space.s2xs) {
      if selected {
        Button {
          model.showPopover(item.id)
        } label: {
          Image(systemName: "info.circle")
        }
        .buttonStyle(.v1Icon.height(Tokens.V1.Size.controlSm))
        .help("快速编辑（空格）").accessibilityLabel("快速编辑")
        .runtimeAccessibilityIdentifier("todos.info.\(item.id.uuidString)")

      }
      // 详情已经开着这一条时不再画「补全」（ui-polish C-08）。
      if model.scope == .pending && !model.isSearching
        && !(model.inspectorVisible && model.editor?.itemID == item.id)
      {
        Button("补全") { model.beginCompletion(item.id) }
          .buttonStyle(.v1Outline.height(Tokens.V1.Size.controlSm))
          .runtimeAccessibilityIdentifier("todos.complete-fields.\(item.id.uuidString)")
      }
      if item.status == .open, item.pinnedAt != nil || hovering || selected {
        Button {
          model.togglePin(item.id)
        } label: {
          Image(systemName: item.pinnedAt == nil ? "pin" : "pin.fill")
            .foregroundStyle(item.pinnedAt == nil ? Tokens.V1.Color.ink3 : Tokens.V1.Color.accent)
        }
        .buttonStyle(.v1Icon.height(Tokens.V1.Size.controlSm))
        .help(item.pinnedAt == nil ? "钉住待办" : "取消钉住")
        .accessibilityLabel(item.pinnedAt == nil ? "钉住待办" : "取消钉住")
        .runtimeAccessibilityIdentifier("todos.pin.\(item.id.uuidString)")
      }
      Menu {
        TodoRowMenu(model: model, item: item, onOpenSource: onOpenSource)
      } label: {
        Image(systemName: "ellipsis").foregroundStyle(Tokens.V1.Color.ink3)
      }
      .menuStyle(.borderlessButton)
      .menuIndicator(.hidden)
      .frame(width: Tokens.V1.Size.controlSm, height: Tokens.V1.Size.controlSm)
      .disabled(!model.canMutate)
      .accessibilityLabel("待办操作")
      .runtimeAccessibilityIdentifier("todos.menu.\(item.id.uuidString)")
    }
    .font(Tokens.V1.Text.body.font)
  }
}

/// 清单行第二行，依次是提醒、内容、出处（docs/features/todos/prd.md「清单行」，ui-polish C-01）。
/// 清单行和拖影共用这一份，拖影才能保持条目内容与颜色。
struct TodoRowMetadata<SourceView: View>: View {
  let item: TodoItem
  let now: Date
  let assignee: String
  var query: String = ""
  var source: TodoSource?
  var showsPriority = true
  @ViewBuilder var sourceView: (TodoHighlightedText) -> SourceView

  var body: some View {
    let due = TodoText.due(of: item, now: now)
    TodoMetadataFlow {
      if due.emphasized {
        Text(due.secondary.map { "\(due.primary) · \($0)" } ?? due.primary)
          .foregroundStyle(Tokens.V1.Color.warn)
      }
      if item.assignee == .pending {
        TodoHighlightedText(text: "负责人待确认", query: query)
          .foregroundStyle(Tokens.V1.Color.warn)
      }
      if item.due == .pending {
        Text(due.primary).foregroundStyle(Tokens.V1.Color.warn)
      }
      if item.assignee != .pending {
        TodoHighlightedText(text: assignee, query: query).foregroundStyle(Tokens.V1.Color.ink3)
      }
      if !due.emphasized, item.due != .pending, !Self.deadlineIsCompletionDay(item) {
        Text(due.primary).foregroundStyle(Tokens.V1.Color.ink3)
      }
      if showsPriority, item.priority != .normal {
        Text(TodoText.priorityPhrase(item.priority))
          .fontWeight(
            item.priority == .high ? Tokens.V1.Text.strong.weight : Tokens.V1.Text.body.weight
          )
          .foregroundStyle(item.priority == .high ? Tokens.V1.Color.ink : Tokens.V1.Color.ink3)
      }
      if let project = TodoText.clientProject(item) {
        Text(project).foregroundStyle(Tokens.V1.Color.ink3)
      }
      if item.status == .done {
        Text(
          item.completedAt.map { "完成于 \(ChineseDateText.dayWithWeekday($0))" } ?? "完成时间未知"
        )
        .foregroundStyle(Tokens.V1.Color.ink3)
      }
      if let source {
        sourceView(TodoHighlightedText(text: TodoRowSource.title(source), query: query))
        .lineLimit(1).truncationMode(.tail)
      }
    }
    .font(Tokens.V1.Text.meta.font)
  }

  /// 已完成行的原截止和完成是同一天时只写「完成于」（ui-polish C-05）。按「完成于」显示用的
  /// 系统时区比，看到的两个日期相同才省掉。
  private static func deadlineIsCompletionDay(_ item: TodoItem) -> Bool {
    guard item.status == .done, case .date(let day) = item.due, let completedAt = item.completedAt
    else { return false }
    return TodoCalendar.dayString(of: completedAt, timeZone: SystemTimeZone.current) == day.day
  }
}

enum TodoRowSource {
  /// 搜索按来源会名命中时，出处写命中的那一场，好把命中标在会名上（ui-polish C-04）。
  static func displayed(of item: TodoItem, query: String) -> TodoSource? {
    item.sources.first { TodoSearch.contains($0.meetingTitle ?? "", query: query) }
      ?? item.sources.first
  }

  static func title(_ source: TodoSource) -> String {
    source.meetingTitle?.nilIfBlank ?? "来源会议"
  }

  /// 清单行只写会名，悬停给全名和原话的时间。
  static func help(_ source: TodoSource) -> String {
    let title = title(source)
    guard let anchor = source.anchor?.nilIfBlank else { return title }
    return "\(title) · \(TodoClock.sourceTime(anchor))"
  }
}
