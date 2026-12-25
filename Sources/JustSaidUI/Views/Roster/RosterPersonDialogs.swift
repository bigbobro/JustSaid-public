import JustSaidCore
import SwiftUI

/// 「人」页的框，和三页共用的新增：新增、改名、删除、忘记声音、清空坏掉的声音档案。
struct RosterPersonDialogs: ViewModifier {
  @Bindable var model: RosterPageModel

  func body(content: Content) -> some View {
    content
      .sheet(item: $model.merging) { pair in PersonMergeDialog(model: model, pair: pair) }
      .onDisappear { model.mergeReceipt = nil }
      .sheet(isPresented: $model.isAdding) { RosterNameForm(model: model, rename: nil) { model.isAdding = false } }
      .sheet(item: $model.rename) { rename in RosterNameForm(model: model, rename: rename) { model.rename = nil } }
      .modifier(RosterConfirmation(model: model, item: $model.deletion, kind: .delete))
      .modifier(RosterConfirmation(model: model, item: $model.forgetting, kind: .forget))
      .modifier(
        RosterConfirmation(
          model: model,
          item: Binding(get: { model.isClearingVoices ? () : nil }, set: { model.isClearingVoices = $0 != nil }),
          kind: .clear))
  }
}

/// 一次确认。文字见 docs/features/product-skeleton/roster-ui.md「文字」。
struct RosterConfirmation<Item>: ViewModifier {
  enum Kind { case delete, forget, clear }

  let model: RosterPageModel
  @Binding var item: Item?
  let kind: Kind
  var onForget: ((RosterRow) -> Void)? = nil

  private var isPresented: Binding<Bool> { Binding(get: { item != nil }, set: { if !$0 { item = nil } }) }
  private var row: RosterRow? { item as? RosterRow }

  func body(content: Content) -> some View {
    content
      .confirmationDialog(title, isPresented: isPresented, titleVisibility: .visible) {
        Button(kind == .delete ? "删除" : "忘记", role: .destructive, action: confirm)
        // 默认是「取消」：回车不会删东西。
        Button("取消", role: .cancel) { item = nil }.keyboardShortcut(.defaultAction)
      } message: {
        Text(message)
      }
      .escapeDismissesDialog(isPresented)
  }

  private func confirm() {
    switch kind {
    case .delete: if let row { model.delete(row) }
    case .forget: if let row { (onForget ?? model.forgetVoice)(row) }
    case .clear: model.clearVoices()
    }
    item = nil
  }

  private var title: String {
    let name = row?.name ?? ""
    return switch kind {
    case .delete: "从名册删除「\(name)」？"
    case .forget: row?.isMe == true ? "忘记你的声音？" : "忘记\(name)的声音？"
    case .clear: VoiceprintClearText.damagedTitle
    }
  }

  private var message: String {
    switch kind {
    case .delete:
      row?.voice == RosterRow.Voice.none
        ? "名字和别的叫法会删除，不能恢复。你填的昵称、待办负责人和已写好的纪要不变。"
        : "名字、别的叫法和记住的声音会一起删除，不能恢复。\n自动认出来的名字会改回「发言人 1」这样的编号。你填的昵称、待办负责人和已写好的纪要不变。"
    case .forget:
      "记住的声音会删除，不能恢复。\n自动认出来的名字会改回「发言人 1」这样的编号，你填的昵称不变。"
        + (row?.isMe == true ? "" : "这个人还在名册里。")
    case .clear: VoiceprintClearText.damagedMessage
    }
  }
}

/// 新增（人、客户、项目）和给人改名共用的框，画法同会议库的改名框。`rename` 是 nil 就是新增。
private struct RosterNameForm: View {
  let model: RosterPageModel
  let rename: RosterPageModel.Rename?
  let onDone: () -> Void
  @State private var name: String
  /// 新增项目时选的客户，可以不填。
  @State private var client = ""
  @State private var includesTodos: Bool
  @State private var reach = RosterPageModel.Reach.counting
  @State private var failure: String?
  @State private var isSaving = false

  init(model: RosterPageModel, rename: RosterPageModel.Rename?, onDone: @escaping () -> Void) {
    self.model = model
    self.rename = rename
    self.onDone = onDone
    _name = State(initialValue: rename?.person.name ?? "")
    _includesTodos = State(initialValue: rename?.sharesName == false)
  }

  private var oldName: String { rename?.person.name ?? "" }
  private var isPerson: Bool { model.tab == .people }
  /// 不能用的写原因：「我」留给自己，「未标注」表示没有填。
  private var reserved: String? {
    if !isPerson { return RosterPageModel.reservedTagName(name) }
    return VoiceprintPanelName.isReserved(name) ? "「我」留给你自己，换个名字。" : nil
  }
  private var newTag: MeetingTag? { isPerson ? nil : model.newTag(name, client: client) }
  private var accepted: String? {
    guard let newTag else { return isPerson ? RosterPageModel.acceptable(name) : nil }
    return reserved == nil && !model.isTaken(newTag) ? newTag.name : nil
  }

  private var canSave: Bool {
    guard !isSaving, let accepted, accepted != oldName else { return false }
    if rename == nil { return true }
    if case .counted = reach { return true }
    return false
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.md) {
      Text(title)
        .font(Tokens.V1.Text.title.font).foregroundStyle(Tokens.V1.Color.ink)
        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
      VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
        V1TextField(
          placeholder: rename == nil ? "名字" : oldName.isEmpty ? "你的名字" : "新名字", text: $name,
          focusRequested: true, identifier: "roster.name.field"
        )
        .onSubmit(save)
        if let reserved { note(reserved, warns: true) }
        if let newTag, model.isTaken(newTag) {
          note(RosterPageModel.takenText(newTag)).runtimeAccessibilityIdentifier("roster.name.taken")
        } else if let newTag, let other = model.tagAlsoCalled(newTag) {
          note("「\(other.name)」也叫「\(newTag.name)」。是另一个\(model.tab.noun)就继续新增。")
            .runtimeAccessibilityIdentifier("roster.name.alias")
        }
        if isPerson, rename == nil, let accepted, model.isTaken(accepted) {
          note("名册里已经有「\(accepted)」了。是另一个人就继续新增。").runtimeAccessibilityIdentifier("roster.name.taken")
        }
        if let failure {
          note("没存上：\(failure)", warns: true).runtimeAccessibilityIdentifier("roster.name.failure")
        }
        if !oldName.isEmpty { effects }
      }
      if model.tab == .projects {
        VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
          RosterDetailLabel(text: "客户")
          V1ComboBox(
            label: "客户", value: client, suggestions: model.todos.tagDirectory.clients,
            aliases: model.todos.tagDirectory.clientAliases, identifier: "roster.name.client"
          ) { client = $0 }
        }
      }
      HStack(spacing: Tokens.V1.Space.xs) {
        Spacer()
        Button("取消", action: onDone)
          .buttonStyle(.v1Outline)
          .keyboardShortcut(.cancelAction)
          .runtimeAccessibilityIdentifier("roster.name.cancel")
        Button(verb, action: save)
          .buttonStyle(.v1Primary)
          .keyboardShortcut(.defaultAction)
          .disabled(!canSave)
          .runtimeAccessibilityIdentifier(canSave ? "roster.name.confirm" : "roster.name.confirm.disabled")
      }
    }
    .padding(Tokens.V1.Space.lg)
    .frame(width: Tokens.V1.Size.meetingEditorWidth)
    .background(Tokens.V1.Color.raised)
    .task {
      if let rename { reach = await model.reach(of: rename) }
    }
  }

  private var title: String { rename == nil ? "新增\(model.tab.noun)" : oldName.isEmpty ? "填你的名字" : "给「\(oldName)」改名" }
  private var verb: String { rename == nil ? "新增" : oldName.isEmpty ? "填好" : "改名" }

  @ViewBuilder private var effects: some View {
    switch reach {
    case .counting: note("正在数会动多少…")
    case .refused(let reason): note(reason, warns: true).runtimeAccessibilityIdentifier("roster.name.refused")
    case .counted(let meetings, let todos, let trashed):
      if meetings != 0 {
        note("\(meetings.map { "\($0) 场会里" } ?? "")自动认出来的、从名册选的会跟着变，手打的不变。")
          .runtimeAccessibilityIdentifier("roster.name.meetings.\(meetings ?? -1)")
      }
      if todos > 0 {
        Button { includesTodos.toggle() } label: {
          HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
            V1CheckboxMark(isOn: includesTodos).alignmentGuide(.firstTextBaseline) { $0[.bottom] - Tokens.V1.Space.s3xs }
            Text("\(todos) 条待办\(trashed > 0 ? "（其中 \(trashed) 条在回收箱）" : "")的负责人写着「\(oldName)」，\(rename?.sharesName == true ? "可能是另一个人的，" : "")一起改")
              .font(Tokens.V1.Text.meta.font).foregroundStyle(Tokens.V1.Color.ink)
              .fixedSize(horizontal: false, vertical: true)
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(includesTodos ? .isSelected : [])
        .runtimeAccessibilityIdentifier("roster.name.todos.\(todos).\(includesTodos ? "on" : "off")")
      }
      note("已写好的纪要不变。")
    }
  }

  private func note(_ text: String, warns: Bool = false) -> some View {
    Text(text)
      .font(Tokens.V1.Text.meta.font).foregroundStyle(warns ? Tokens.V1.Color.warn : Tokens.V1.Color.ink3)
      .fixedSize(horizontal: false, vertical: true)
  }

  private func save() {
    guard canSave else { return }
    isSaving = true
    let name = name, todos: Bool = if case .counted(_, let count, _) = reach { includesTodos && count > 0 } else { false }
    Task {
      failure =
        if let rename { await model.submit(rename, name: name, includingTodos: todos) } else if isPerson {
          await model.add(name)
        } else if let newTag {
          await model.addTag(newTag)
        } else { nil }
      isSaving = false
      if failure == nil { onDone() }
    }
  }
}
