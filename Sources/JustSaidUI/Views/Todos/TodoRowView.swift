import JustSaidCore
import SwiftUI

struct TodoRowView: View {
  @ObservedObject var model: TodoPageModel
  let item: TodoItem
  /// 四象限的窄格：操作放在事项右边会让事项不足 200，选中时改到事项下面靠右；事项最多三行，
  /// 操作才留在矮格子里。
  var narrow = false
  var inMatrix = false
  /// 四象限的格子已经说明了重要与否，格里的行不写优先级（ui-polish C-13）。
  var showsPriority = true
  /// 四象限底带的标题就是「截止待确认」，带里的行不再写。
  var showsPendingDue = true
  var popoverTrailingOffset: CGFloat = 0
  var onOpenSource: (URL, TimeInterval?) -> Void
  @State private var hovering = false
  @FocusState private var focus: Part?
  @State private var rowWidth = Tokens.V1.Size.sideWidth
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private enum Part: Hashable { case row, info, pin, menu }

  /// 窄行没选中时右边没有操作，行高仍和别的行一样。
  private static let contentMinHeight =
    Tokens.V1.Text.title.lineHeight + Tokens.V1.Space.s2xs + Tokens.V1.Text.meta.lineHeight

  static func isNarrow(_ width: CGFloat) -> Bool {
    // 快速编辑、图钉、「⋯」。
    let actions = Tokens.V1.Size.control * 2 + Tokens.V1.Size.controlSm + Tokens.V1.Space.s2xs * 2
    let marginsAndGaps = Tokens.V1.Space.sm * 4
    return width - marginsAndGaps - Tokens.V1.Size.controlSm - actions < 200
  }

  private var selected: Bool { model.selectedID == item.id }
  /// 回收箱里的行只读：没有快速编辑，单击直接看详情（PR #514 评审）。
  private var removed: Bool { item.removedAt != nil }
  private var placeholder: Bool { model.activeDraggingID == item.id }
  private var confirming: Bool { model.move?.itemID == item.id }
  /// 次要操作平时透明但占位。窄行的操作要另占一行，只跟选中和键盘走，指着时不撑高这一行。
  private var showsActions: Bool { selected || focus != nil || (hovering && !narrow) }
  private var actionsBelow: Bool { narrow && showsActions }

  var body: some View {
    HStack(alignment: .top, spacing: Tokens.V1.Space.sm) {
      completeButton
      VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
        let arrangement = actionsBelow
          ? AnyLayout(VStackLayout(alignment: .trailing, spacing: Tokens.V1.Space.s2xs))
          : AnyLayout(HStackLayout(alignment: .top, spacing: Tokens.V1.Space.sm))
        arrangement {
          title
          actions
        }
        metadata.runtimeAccessibilityIdentifier("todos.row.metadata.\(item.id.uuidString)")
        // 来源会名命中直接高亮在会名上，只有备注命中才多一行摘录（ui-polish C-04）。
        if model.searchMatch(for: item)?.fields.contains(.note) == true {
          TodoHighlightedText(text: item.note, query: model.query)
            .readingText(Tokens.V1.Text.meta).foregroundStyle(Tokens.V1.Color.quietInk)
            .fixedSize(horizontal: false, vertical: true)
            .runtimeAccessibilityIdentifier("todos.match.note.\(item.id.uuidString)")
        }
      }
      .frame(minHeight: Self.contentMinHeight, alignment: .top)
    }
    .padding(Tokens.V1.Space.sm)
    .background {
      // 选中与换栏可能发生在同一帧。选中范围立刻跟随行布局，悬停只过渡透明度。
      if selected {
        (inMatrix ? Tokens.V1.Color.accentSoft : Tokens.V1.Color.fieldTint)
          .overlay(alignment: .leading) {
            Rectangle().fill(Tokens.V1.Color.accent)
              .frame(width: Tokens.V1.Size.selectionEdge)
          }
          .allowsHitTesting(false)
      } else {
        Tokens.V1.Color.rowHover
          .animation(reduceMotion ? nil : .easeOut(duration: Tokens.V1.Motion.fast)) {
            $0.opacity(hovering ? 1 : 0)
          }
          .allowsHitTesting(false)
      }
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
    .animation(reduceMotion ? nil : .easeOut(duration: Tokens.V1.Motion.fast), value: placeholder)
    .animation(reduceMotion ? nil : .easeOut(duration: Tokens.V1.Motion.base), value: confirming)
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
      TodoEditorView(model: model, inPopover: true, onOpenSource: onOpenSource)
        .frame(width: Tokens.V1.Size.todoPopoverWidth, height: Tokens.V1.Size.todoPopoverHeight)
        .background(Tokens.V1.Color.raised)
        .opensWithoutEditing()
        .onExitCommand { model.closePopover() }
        .runtimeAccessibilityIdentifier("todos.row-popover")
    }
  }

  private func select() {
    if removed { model.showDetail(item.id) } else { model.selectItem(item.id) }
    focus = .row
  }

  private var title: some View {
    TodoHighlightedText(text: model.displayTitle(item), query: model.query)
      .todoTitle(selected: selected, completed: item.status == .done, inMatrix: inMatrix)
      .strikethrough(item.status == .done)
      .multilineTextAlignment(.leading)
      .lineLimit(narrow ? 3 : nil)
      .fixedSize(horizontal: false, vertical: true)
      .help(narrow ? model.displayTitle(item) : "")
      .frame(maxWidth: .infinity, minHeight: Tokens.V1.Size.controlSm, alignment: .leading)
      .focusable()
      .focused($focus, equals: .row)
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
        // 窄行没选中时不画图钉和「⋯」，读屏从事项上也要做得到。
        if !removed {
          if item.status == .open {
            Button(item.pinnedAt == nil ? "钉住待办" : "取消钉住") { model.togglePin(item.id) }
          }
          Button("移除") { model.remove(item.id) }
        }
      }
      .runtimeAccessibilityIdentifier("todos.row.\(item.id.uuidString)")
  }

  private var displayedSource: TodoSource? { TodoRowSource.displayed(of: item, query: model.query) }

  private var completeButton: some View {
    Button {
      model.toggleComplete(item.id)
    } label: {
      Image(systemName: item.status == .done ? "checkmark.circle.fill" : "circle")
        .font(.system(size: Tokens.V1.Text.title.size))
        .foregroundStyle(.control(item.status == .done ? Tokens.V1.Color.ink3 : Tokens.V1.Color.controlRule))
        .frame(width: Tokens.V1.Size.controlSm, height: Tokens.V1.Size.controlSm)
        .contentShape(Rectangle())
    }
    .buttonStyle(V1PlainButtonStyle())
    .disabled(!model.canMutate || item.removedAt != nil)
    .help(item.status == .done ? "标为未完成" : "标记为完成")
    .accessibilityLabel(item.status == .done ? "标为未完成：\(model.displayTitle(item))" : "标记为完成：\(model.displayTitle(item))")
    .runtimeAccessibilityIdentifier("todos.check.\(item.id.uuidString)")
  }

  private var metadata: some View {
    let source = displayedSource
    return TodoRowMetadata(
      item: item, now: model.now, assignee: model.displayAssignee(item), query: model.query,
      source: source, showsPriority: showsPriority, showsPendingDue: showsPendingDue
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
      HStack(spacing: 0) { title; Text(" · \(TodoText.deleted)").fixedSize() }.foregroundStyle(Tokens.V1.Color.ink3)
        .help(TodoRowSource.help(source))
        .runtimeAccessibilityIdentifier("todos.source.deleted.\(source.id.uuidString)")
    case .unavailable:
      HStack(spacing: 0) { title; Text(" · \(TodoText.unavailable)").fixedSize() }.foregroundStyle(Tokens.V1.Color.ink3)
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

  /// 平时看不见的操作只把字形画成透明：占位不变，键盘和读屏照样走得到。
  private var openActions: some View {
    HStack(spacing: Tokens.V1.Space.s2xs) {
      if showsActions || !narrow {
        Button {
          model.showPopover(item.id)
        } label: {
          Image(systemName: "info.circle")
            .foregroundStyle(selected ? Tokens.V1.Color.ink2 : .clear)
        }
        .buttonStyle(.v1Icon.height(Tokens.V1.Size.controlSm))
        .focused($focus, equals: .info)
        .disabled(!selected)
        .help("快速编辑（空格）").accessibilityLabel("快速编辑")
        .accessibilityHidden(!selected)
        .runtimeAccessibilityIdentifier("todos.info.\(item.id.uuidString)")
      }
      // 详情已经开着这一条时不再画「补全」（ui-polish C-08）。
      if model.scope == .pending && !model.isSearching
        && !(model.inspectorVisible && model.editor?.itemID == item.id)
      {
        Button("补全") { model.beginCompletion(item.id) }
          .buttonStyle(.v1Outline.height(Tokens.V1.Size.controlSm))
          .fixedSize()
          .runtimeAccessibilityIdentifier("todos.complete-fields.\(item.id.uuidString)")
      }
      if item.status == .open, item.pinnedAt != nil || showsActions || !narrow {
        Button {
          model.togglePin(item.id)
        } label: {
          Image(systemName: item.pinnedAt == nil ? "pin" : "pin.fill")
            .foregroundStyle(
              item.pinnedAt != nil
                ? Tokens.V1.Color.accent : (showsActions ? Tokens.V1.Color.ink3 : .clear))
        }
        .buttonStyle(.v1Icon.height(Tokens.V1.Size.controlSm))
        .focused($focus, equals: .pin)
        .help(item.pinnedAt == nil ? "钉住待办" : "取消钉住")
        .accessibilityLabel(item.pinnedAt == nil ? "钉住待办" : "取消钉住")
        .runtimeAccessibilityIdentifier("todos.pin.\(item.id.uuidString)")
      }
      if showsActions || !narrow {
        Menu {
          TodoRowMenu(model: model, item: item, onOpenSource: onOpenSource)
        } label: {
          Image(systemName: "ellipsis")
            .foregroundStyle(showsActions ? AnyShapeStyle(.control(Tokens.V1.Color.ink3)) : AnyShapeStyle(.clear))
            .frame(width: Tokens.V1.Size.controlSm, height: Tokens.V1.Size.controlSm)
            .contentShape(Rectangle())
        }
        // 无边框菜单样式不认透明色，藏不住字形。
        .menuStyle(.button).buttonStyle(V1PlainButtonStyle())
        .menuIndicator(.hidden)
        .focused($focus, equals: .menu)
        .frame(width: Tokens.V1.Size.controlSm, height: Tokens.V1.Size.controlSm)
        .disabled(!model.canMutate)
        .accessibilityLabel("待办操作")
        .runtimeAccessibilityIdentifier("todos.menu.\(item.id.uuidString)")
      }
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
  var showsPendingDue = true
  @ViewBuilder var sourceView: (TodoHighlightedText) -> SourceView

  var body: some View {
    let due = TodoText.due(of: item, now: now)
    V1FlowLayout(spacing: Tokens.V1.Space.md, lineSpacing: Tokens.V1.Space.s2xs) {
      if due.emphasized {
        Text(due.secondary.map { "\(due.primary) · \($0)" } ?? due.primary)
          .fontWeight(.medium).foregroundStyle(Tokens.V1.Color.warn)
      }
      if item.assignee == .pending {
        TodoHighlightedText(text: "负责人待确认", query: query)
          .fontWeight(.medium).foregroundStyle(Tokens.V1.Color.warn)
      }
      if item.due == .pending, showsPendingDue {
        Text(due.primary).fontWeight(.medium).foregroundStyle(Tokens.V1.Color.warn)
      }
      if item.assignee != .pending {
        TodoHighlightedText(text: assignee, query: query).foregroundStyle(Tokens.V1.Color.quietInk)
      }
      if !due.emphasized, item.due != .pending, !Self.deadlineIsCompletionDay(item) {
        Text(due.primary).foregroundStyle(Tokens.V1.Color.quietInk)
      }
      if showsPriority, item.priority != .normal {
        Text(TodoText.priorityPhrase(item.priority))
          .fontWeight(
            item.priority == .high ? Tokens.V1.Text.strong.weight : Tokens.V1.Text.body.weight
          )
          .foregroundStyle(item.priority == .high ? Tokens.V1.Color.readInk : Tokens.V1.Color.quietInk)
      }
      if let project = TodoText.clientProject(item) {
        Text(project).foregroundStyle(Tokens.V1.Color.quietInk)
      }
      if item.status == .done {
        Text(
          item.completedAt.map { "完成于 \(ChineseDateText.dayWithWeekday($0))" } ?? "完成时间未知"
        )
        .foregroundStyle(Tokens.V1.Color.quietInk)
      }
      if let source {
        sourceView(TodoHighlightedText(text: TodoRowSource.title(source), query: query))
          .lineLimit(1).truncationMode(.tail)
      }
    }
    .readingText(Tokens.V1.Text.meta)
    .frame(maxWidth: .infinity, alignment: .leading)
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
