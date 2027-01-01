import JustSaidCore
import SwiftUI

struct TodoEditorView: View {
  @Environment(\.workspaceTopHeight) private var topHeight
  @ObservedObject var model: TodoPageModel
  /// 行旁弹层里四边同距；右侧栏里第一行对齐窗口顶带的中线。
  var inPopover = false
  var onOpenSource: (URL, TimeInterval?) -> Void = { _, _ in }
  @FocusState private var focused: Field?
  @State private var hoveringTitle = false
  private enum Field: Hashable { case title, client, project, note }

  /// 右侧栏内容离窗口顶的距离：首行按钮与标题行居中。
  private var panelTopInset: CGFloat { (topHeight - Tokens.V1.Size.controlSm) / 2 }

  private var size: V1FormSize { model.isCreating ? .regular : .compact }

  var body: some View {
    Group {
      if model.isCreating { creating } else { editing }
    }
    .onAppear { applyRequestedFocus() }
    .onChange(of: model.editorFocus) { _, _ in applyRequestedFocus() }
    .onChange(of: model.editorFocusRequest) { _, _ in applyRequestedFocus() }
    .onChange(of: focused) { previous, _ in
      if previous != nil { model.saveExistingEditor() }
    }
    .onSubmit { model.saveExistingEditor() }
    .runtimeAccessibilityIdentifier("todos.editor")
  }

  /// 新增与会议「加入待办」是同一个表单（TodoComposeForm），这里只给顶栏和确认条。
  private var creating: some View {
    VStack(spacing: 0) {
      Text("新增待办")
        .font(Tokens.V1.Text.title.font)
        .foregroundStyle(Tokens.V1.Color.ink)
        .accessibilityAddTraits(.isHeader)
        .allowsHitTesting(false)
        .padding(.horizontal, Tokens.V1.Space.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(WorkspaceFirstRowSurface())
      .overlay(alignment: .bottom) {
        Rectangle().fill(Tokens.V1.Color.rule).frame(height: Tokens.V1.Size.controlRuleWidth)
      }
      ScrollView {
        TodoComposeForm(
          draft: draft, due: due, identifiers: .newTodo,
          assigneeSuggestions: model.assigneeSuggestions(), clients: model.tagDirectory.clients,
          projects: model.tagDirectory.projects(for: model.editor?.client ?? ""),
          clientAliases: model.tagDirectory.clientAliases,
          projectAliases: model.tagDirectory.projectAliases(for: model.editor?.client ?? ""),
          onSelectClient: model.selectEditorClient, onSelectProject: model.selectEditorProject,
          referenceTime: { model.now }, focusTitle: true
        )
        .padding(Tokens.V1.Space.md)
      }
      .frame(maxHeight: .infinity, alignment: .top)
      TodoComposeFooter(
        error: model.editor?.error, errorIdentifier: "todos.editor.error",
        saveTitle: model.editor?.isRetry == true ? "重新保存" : "加入待办",
        saveEnabled: model.editor?.title.trimmingCharacters(in: .whitespacesAndNewlines)
          .isEmpty == false,
        cancelIdentifier: "todos.new.cancel", saveIdentifier: "todos.new.add",
        disabledSaveIdentifier: nil, onCancel: model.cancelCreate,
        onSave: { _ = model.saveEditor() })
    }
    .onExitCommand { model.cancelCreate() }
  }

  /// 已有待办：自动保存、左标签右值。不套卡片，标题、属性、备注、原话之间靠留白分开。
  private var editing: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Tokens.V1.Space.lg) {
        // 来源只在最后的原话里说，标题下不再写「来源：」（ui-polish C-07）。
        titleHeader
        VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
          property("负责人") { assignee }
          property("截止") { deadline }
          property("优先级") { priority }
          property("客户") { client }
          property("项目") { project }
        }.runtimeAccessibilityIdentifier("todos.editor.properties")
        TodoComposeField("备注") { note }
          .runtimeAccessibilityIdentifier("todos.editor.property.备注")
        if let error = model.editor?.error {
          VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
            Text(error).font(Tokens.V1.Text.meta.font).foregroundStyle(Tokens.V1.Color.warn)
            Button("重试") { _ = model.saveEditor() }.buttonStyle(.v1Outline)
          }.runtimeAccessibilityIdentifier("todos.editor.error")
        }
        TodoSourceSection(
          model: model, sources: model.editor?.itemID.flatMap(model.item)?.sources ?? [],
          onOpenSource: onOpenSource)
      }
      .font(Tokens.V1.Text.body.font).foregroundStyle(Tokens.V1.Color.ink)
      .padding([.horizontal, .bottom], Tokens.V1.Space.md)
      .padding(.top, inPopover ? Tokens.V1.Space.md : panelTopInset)
      .blocksWindowDrag()
    }
  }

  private var priority: some View {
    V1Dropdown(
      value: TodoText.priorityPhrase(model.editor?.priority ?? .normal), size: size,
      identifier: "todos.editor.priority"
    ) {
      ForEach([TodoPriority.high, .normal, .low], id: \.self) { priority in
        MenuChoice(TodoText.priorityPhrase(priority), isCurrent: model.editor?.priority == priority) {
          model.updateEditor { $0.priority = priority }
          model.saveExistingEditor()
        }
      }
    }.accessibilityLabel("优先级")
  }

  private var client: some View {
    V1ComboBox(
      label: "客户", value: model.editor?.client ?? "", suggestions: model.tagDirectory.clients,
      aliases: model.tagDirectory.clientAliases, size: size, identifier: "todos.editor.client", onSelect: model.selectEditorClient)
  }

  private var project: some View {
    V1ComboBox(
      label: "项目", value: model.editor?.project ?? "",
      suggestions: model.tagDirectory.projects(for: model.editor?.client ?? ""),
      aliases: model.tagDirectory.projectAliases(for: model.editor?.client ?? ""), size: size, identifier: "todos.editor.project", onSelect: model.selectEditorProject)
  }

  private var note: some View {
    V1TextField(
      placeholder: "添加备注", text: text(\.note), size: size, multiline: true,
      minimumLines: 2, identifier: "todos.editor.note", onCommit: model.saveExistingEditor)
  }

  private var deadline: some View {
    TodoDeadlinePicker(
      due: due, referenceTime: { model.now },
      timeZoneIdentifier: model.editor?.timeZoneIdentifier ?? SystemTimeZone.current.identifier,
      identifier: "todos.editor.due", focusRequested: model.editorFocus == .due,
      focusRequest: model.editorFocusRequest, compact: !model.isCreating, namesPending: true)
  }

  private var titleHeader: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      titleActions
      TextField("写下要跟进的事", text: text(\.title), axis: .vertical)
        .textFieldStyle(.plain)
        .readingText().fontWeight(Tokens.V1.Text.strong.weight)
        .lineLimit(1...).focused($focused, equals: .title)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, minHeight: Tokens.V1.Text.body.lineHeight, alignment: .leading)
        .padding(.vertical, Tokens.V1.Space.s2xs)
        .background {
          let shape = RoundedRectangle(cornerRadius: Tokens.V1.Radius.sm)
          shape.fill(hoveringTitle && focused != .title ? Tokens.V1.Color.panelHover : Color.clear)
            .overlay {
              if focused == .title {
                shape.strokeBorder(Tokens.V1.Color.focus, lineWidth: Tokens.V1.Size.focusWidth)
              }
            }
            .padding(.horizontal, -Tokens.V1.Space.xs)
        }
        .onHover { hoveringTitle = $0 }
        .help("点击编辑事项标题")
        .accessibilityLabel("事项标题")
        .runtimeAccessibilityIdentifier("todos.editor.title")
    }
    .runtimeAccessibilityIdentifier("todos.editor.header")
  }

  private var titleActions: some View {
    HStack(spacing: Tokens.V1.Space.xs) {
      if let item = model.editor?.itemID.flatMap(model.item) {
        Button {
          model.toggleComplete(item.id)
        } label: {
          HStack(spacing: Tokens.V1.Space.xs) {
            Image(systemName: item.status == .done ? "checkmark.circle.fill" : "circle")
              .font(Tokens.V1.Text.title.font)
              .frame(width: Tokens.V1.Text.title.size)
              .foregroundStyle(item.status == .done ? Tokens.V1.Color.accent : Tokens.V1.Color.ink2)
            Text(item.status == .done ? "已完成" : "标记完成")
          }
        }
        .buttonStyle(.v1Quiet.height(Tokens.V1.Size.controlSm))
        .padding(.leading, -Tokens.V1.Space.sm)
        .accessibilityLabel(item.status == .done ? "标为未完成" : "标记为完成")
        .runtimeAccessibilityIdentifier("todos.editor.complete")
      }
      Spacer(minLength: 0)
      // 图钉在两种布局里都只表示钉住待办（ui-polish C-06）。
      if let item = model.editor?.itemID.flatMap(model.item), item.status == .open {
        Button {
          model.togglePin(item.id)
        } label: {
          Image(systemName: item.pinnedAt == nil ? "pin" : "pin.fill")
            .foregroundStyle(item.pinnedAt == nil ? Tokens.V1.Color.ink3 : Tokens.V1.Color.accent)
        }
        .buttonStyle(.v1Icon.height(Tokens.V1.Size.controlSm))
        .help(item.pinnedAt == nil ? "钉住待办" : "取消钉住")
        .accessibilityLabel(item.pinnedAt == nil ? "钉住待办" : "取消钉住")
        .runtimeAccessibilityIdentifier("todos.editor.pin")
      }
      Button {
        model.closeLayer()
      } label: {
        Image(systemName: "xmark")
      }
      .buttonStyle(.v1Icon.height(Tokens.V1.Size.controlSm))
      .help("关闭").accessibilityLabel("关闭")
      .runtimeAccessibilityIdentifier("todos.inspector.close")
    }
    .frame(height: Tokens.V1.Size.controlSm)
  }

  private var assignee: some View {
    TodoAssigneeComboBox(
      draft: draft, suggestions: model.assigneeSuggestions(), size: size,
      identifier: "todos.editor.assignee", focusRequested: model.editorFocus == .assignee,
      focusRequest: model.editorFocusRequest, warnsPending: true, onCommit: model.saveExistingEditor)
  }

  private var due: Binding<TodoDue> {
    Binding(
      get: {
        guard let draft = model.editor else { return .pending }
        switch draft.dueKind {
        case .none: return .none
        case .pending: return .pending
        case .date:
          return .date(
            TodoDay(
              day: TodoClock.dayString(from: draft.dueDate),
              timeZoneIdentifier: draft.timeZoneIdentifier))
        }
      },
      set: { value in
        model.updateEditor { draft in
          switch value {
          case .none: draft.dueKind = .none
          case .pending: draft.dueKind = .pending
          case .date(let day):
            draft.dueKind = .date
            draft.dueDate = TodoClock.pickerDate(day: day.day)
            draft.timeZoneIdentifier = day.timeZoneIdentifier
          }
        }
        model.saveExistingEditor()
      })
  }

  private func applyRequestedFocus() {
    switch model.editorFocus {
    case .title: if !model.isCreating { focusNextTurn { focused = .title } }
    case .assignee, .due, nil: break
    }
  }

  /// 缺值只说一次：负责人、截止框里的「待确认」「截止待确认」本身用警示色（ui-polish C-08 第二轮）。
  private func property<Content: View>(
    _ label: String, @ViewBuilder content: () -> Content
  ) -> some View {
    HStack(alignment: .top, spacing: Tokens.V1.Space.sm) {
      Text(label).font(Tokens.V1.Text.meta.font).foregroundStyle(Tokens.V1.Color.ink3)
        .frame(width: Tokens.V1.Size.todoPropertyLabelWidth, height: size.height, alignment: .leading)
      content().frame(maxWidth: .infinity, minHeight: size.height, alignment: .leading)
    }.runtimeAccessibilityIdentifier("todos.editor.property.\(label)")
  }

  private var draft: Binding<TodoEditorDraft> {
    Binding(
      get: { model.editor ?? TodoEditorDraft() },
      set: { value in model.updateEditor { $0 = value } })
  }

  private func text(_ keyPath: WritableKeyPath<TodoEditorDraft, String>) -> Binding<String> {
    Binding(
      get: { model.editor?[keyPath: keyPath] ?? "" },
      set: { value in model.updateEditor { $0[keyPath: keyPath] = value } })
  }
}
