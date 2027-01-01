import JustSaidCore
import SwiftUI

/// 从会议来的事项在纪要里的原样，方便对着填。手工新增没有来源。
struct TodoComposeSource {
  /// 纪要整理出的原句。
  var text: String
  /// 会上原来的负责人和时限。缺负责人时写「负责人待确认」，没有时限就省去。
  var owner: String?
  var deadline: String?
  var topicTitle: String? = nil
  var anchor: String?
  var isWithdrawn = false
  /// 旧勾选带入时，负责人、截止和位置都恢复不了。
  var missingContext: Bool
  var identifier: String
}

/// 两处沿用各自原有的无障碍标识，验证场景按标识找控件。
struct TodoComposeIdentifiers {
  var title: String
  var assignee: String
  var due: String
  var priority: String
  var client: String
  var project: String
  var note: String

  static func meeting(_ id: UUID) -> Self {
    let suffix = id.uuidString
    return Self(
      title: "meeting.clean.title.\(suffix)", assignee: "meeting.clean.assignee.\(suffix)",
      due: "meeting.clean.due.\(suffix)", priority: "meeting.clean.priority.\(suffix)",
      client: "meeting.clean.client.\(suffix)", project: "meeting.clean.project.\(suffix)",
      note: "meeting.clean.note.\(suffix)")
  }

  static let newTodo = Self(
    title: "todos.editor.title", assignee: "todos.editor.assignee", due: "todos.editor.due",
    priority: "todos.editor.priority", client: "todos.editor.client",
    project: "todos.editor.project", note: "todos.editor.note")
}

/// 「加入待办表单」（docs/features/todos/prd.md › 加入待办表单）。
/// 会议右栏「加入待办」与我的待办「新增待办」共用；容器管顶栏、底色、滚动和确认条。
/// 会议独有的部分（歧义日期、负责人冲突、旧勾选的完成状态）由调用方从插槽传入。
struct TodoComposeForm<Followup: View, Trailing: View>: View {
  @Binding var draft: TodoEditorDraft
  @Binding var due: TodoDue
  var source: TodoComposeSource?
  var identifiers: TodoComposeIdentifiers
  var assigneeSuggestions: [String]
  var clients: [String]
  var projects: [String]
  var clientAliases: [String: [String]] = [:]
  var projectAliases: [String: [String]] = [:]
  var onSelectClient: (String) -> Void
  var onSelectProject: (String) -> Void
  var referenceTime: () -> Date
  var dueHint: String?
  var dueBasis: TodoDeadlineBasis?
  var focusTitle = false
  /// 会议里说的负责人：在负责人列表里标「会议里说的」。
  var spokenAssignee: String?
  /// 在负责人框里亲手选了或新建了名字之后调用（会议里据此视为已确认，不再追问冲突）。
  var onAssigneeChosen: () -> Void = {}
  @ViewBuilder var followup: () -> Followup
  @ViewBuilder var trailing: () -> Trailing

  var body: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.sm) {
      if let source, !source.missingContext {
        TodoComposeField("纪要事项") {
          Text(source.text)
            .font(Tokens.V1.Text.body.font)
            .foregroundStyle(Tokens.V1.Color.ink)
            .fixedSize(horizontal: false, vertical: true)
            .runtimeAccessibilityIdentifier(source.identifier)
        }
      }
      TodoComposeField("事项") {
        V1TextField(
          placeholder: "写下要跟进的事", text: $draft.title, multiline: true, minimumLines: 2,
          focusRequested: focusTitle, identifier: identifiers.title)
        if let source { TodoComposeSourceLine(source: source) }
      }
      HStack(alignment: .top, spacing: Tokens.V1.Space.sm) {
        TodoComposeField("负责人") {
          TodoAssigneeComboBox(
            draft: $draft, suggestions: assigneeSuggestions,
            spoken: spokenAssignee,
            identifier: identifiers.assignee, onCommit: onAssigneeChosen)
        }
        TodoComposeField("截止") {
          TodoDeadlinePicker(
            due: $due, referenceTime: referenceTime, timeZoneIdentifier: draft.timeZoneIdentifier,
            identifier: identifiers.due, basis: dueBasis)
          if let dueHint {
            Text(dueHint)
              .font(Tokens.V1.Text.meta.font)
              .foregroundStyle(Tokens.V1.Color.ink3)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
      }
      followup()
      TodoComposeField("优先级") {
        V1SegmentedPicker(
          "优先级", selection: $draft.priority,
          options: [TodoPriority.high, .normal, .low].map { .init($0, TodoText.priority($0)) },
          fills: true,
          optionIdentifier: { "\(identifiers.priority).\($0.rawValue)" }
        )
        .runtimeAccessibilityIdentifier(identifiers.priority)
      }
      HStack(alignment: .top, spacing: Tokens.V1.Space.sm) {
        TodoComposeField("客户") {
          V1ComboBox(
            label: "客户", value: draft.client, suggestions: clients, aliases: clientAliases,
            identifier: identifiers.client, onSelect: onSelectClient)
        }
        TodoComposeField("项目") {
          V1ComboBox(
            label: "项目", value: draft.project, suggestions: projects, aliases: projectAliases,
            identifier: identifiers.project, onSelect: onSelectProject)
        }
      }
      TodoComposeField("备注") {
        V1TextField(
          placeholder: "添加备注", text: $draft.note, multiline: true, minimumLines: 3,
          identifier: identifiers.note)
      }
      trailing()
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

extension TodoComposeForm where Followup == EmptyView, Trailing == EmptyView {
  init(
    draft: Binding<TodoEditorDraft>, due: Binding<TodoDue>, identifiers: TodoComposeIdentifiers,
    assigneeSuggestions: [String], clients: [String], projects: [String],
    clientAliases: [String: [String]], projectAliases: [String: [String]], onSelectClient: @escaping (String) -> Void, onSelectProject: @escaping (String) -> Void, referenceTime: @escaping () -> Date, focusTitle: Bool
  ) {
    self.init(
      draft: draft, due: due, source: nil, identifiers: identifiers,
      assigneeSuggestions: assigneeSuggestions, clients: clients, projects: projects,
      clientAliases: clientAliases, projectAliases: projectAliases, onSelectClient: onSelectClient, onSelectProject: onSelectProject,
      referenceTime: referenceTime, dueHint: nil,
      dueBasis: nil, focusTitle: focusTitle, spokenAssignee: nil, onAssigneeChosen: {},
      followup: { EmptyView() }, trailing: { EmptyView() })
  }
}

/// 事项框下面一行「负责人 · 时限 · 题名 · 原话」，放不下就折行。「原话」是句旁弹窗，表单不动。
private struct TodoComposeSourceLine: View {
  let source: TodoComposeSource
  @Environment(\.originalQuoteContext) private var quoteContext

  private var facts: [(text: String, color: Color)] {
    var facts = [
      source.owner.map { ($0, Tokens.V1.Color.ink2) } ?? ("负责人待确认", Tokens.V1.Color.warn),
    ]
    if let deadline = source.deadline, !deadline.isEmpty { facts.append((deadline, Tokens.V1.Color.ink2)) }
    if let topic = source.topicTitle { facts.append((topic, Tokens.V1.Color.ink2)) }
    return facts
  }

  var body: some View {
    Group {
      if source.missingContext {
        Text("原负责人、截止和位置无法恢复")
          .foregroundStyle(Tokens.V1.Color.ink2)
          .fixedSize(horizontal: false, vertical: true)
      } else {
        let quoted = quoteContext != nil && source.anchor != nil
        let facts = facts
        DottedFlow {
          ForEach(facts.indices, id: \.self) { index in
            if index > 0 { dot }
            Text(facts[index].text).foregroundStyle(facts[index].color)
          }
          if quoted {
            dot
            OriginalQuoteButton(
              anchor: source.anchor.map(TranscriptAnchor.init(timecode:)), isWithdrawn: source.isWithdrawn
            )
            .environment(\.originalQuoteInlineReveal, true)
            // 右栏不在正文的环境里，时码写法自己跟会长走，和正文一致。
            .environment(\.meetingClockUsesHours, (quoteContext?.recordedDuration ?? 0) >= 3_600)
            .runtimeAccessibilityIdentifier("\(source.identifier).quote")
          }
        }
      }
    }
    .font(Tokens.V1.Text.meta.font)
  }

  private var dot: some View {
    Text("·").foregroundStyle(Tokens.V1.Color.ink3).accessibilityHidden(true)
  }
}

/// 标签在框上：meta 字 ink-2，与框距 4；框下的说明也距框 4。两列并排时各占一半，框顶框底对齐。
struct TodoComposeField<Content: View>: View {
  let label: String
  @ViewBuilder var content: () -> Content

  init(_ label: String, @ViewBuilder content: @escaping () -> Content) {
    self.label = label
    self.content = content
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
      Text(label)
        .font(Tokens.V1.Text.meta.font)
        .foregroundStyle(Tokens.V1.Color.ink2)
      content()
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// 「表单里的待确认行」：走 `NoticeShell` 细带一档（ui-polish E-05），左边字形加一句话，
/// 右边贴右的 24 高小按钮（README「表单里的待确认行」：不留空角）。
/// 负责人冲突用警示（warn-soft 底、感叹号），「N 天内」用中性（paper-2 底、问号）。
struct TodoComposeNotice<Actions: View>: View {
  enum Level { case warn, neutral }

  let level: Level
  let text: String
  /// 按钮标签本身带要点（如两个日期）、一行放不下时，问句一行、按钮另起一行等分撑满。
  /// `NoticeShell` 没有两行的形状，这一种仍按细带的同一套尺寸自己排。
  var stacked = false
  var identifier: String
  @ViewBuilder var actions: () -> Actions

  var body: some View {
    Group {
      if stacked {
        below { HStack(spacing: Tokens.V1.Space.xs) { actions() } }
      } else {
        // 名字很长时按钮先挪到下一行，再放不下就各占一行、中间省略，不把表单撑宽。
        ViewThatFits(in: .horizontal) {
          NoticeShell(
            level: noticeLevel, systemImage: systemImage, text: text,
            density: .compact
          ) {
            HStack(spacing: Tokens.V1.Space.xs) {
              Spacer(minLength: 0)
              HStack(spacing: Tokens.V1.Space.xs) { actions() }.fixedSize()
            }
          }
          below {
            HStack(spacing: Tokens.V1.Space.xs) {
              Spacer(minLength: 0)
              HStack(spacing: Tokens.V1.Space.xs) { actions() }.fixedSize()
            }
          }
          below {
            VStack(alignment: .trailing, spacing: Tokens.V1.Space.xs) { actions() }
              .truncationMode(.middle)
              .frame(maxWidth: .infinity, alignment: .trailing)
          }
        }
      }
    }
    .runtimeAccessibilityIdentifier(identifier)
  }

  private func below(@ViewBuilder _ buttons: () -> some View) -> some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
        Image(systemName: systemImage)
          .foregroundStyle(noticeLevel.iconColor)
          .accessibilityHidden(true)
        Text(text)
          .foregroundStyle(noticeLevel.textColor)
          .fixedSize(horizontal: false, vertical: true)
      }
      buttons()
    }
    .font(Tokens.V1.Text.meta.font)
    .padding(.horizontal, Tokens.V1.Space.xs)
    .padding(.vertical, Tokens.V1.Space.xs)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(noticeLevel.background, in: RoundedRectangle(cornerRadius: Tokens.V1.Radius.sm))
  }

  /// 两种画法同取 `NoticeLevel` 的底色、图标色和字色，不另写颜色。
  private var noticeLevel: NoticeLevel { level == .warn ? .warn : .hint }

  private var systemImage: String {
    level == .warn ? StatusGlyph.State.attention.systemImage : "questionmark.circle"
  }
}

/// 负责人只有一个框：「我」「待确认」、会议里说的、用过的名字，下面是名册里的人。存的是名字，打字回车就用这个字。
/// 列表里已有「待确认」，不另画「清除」。
struct TodoAssigneeComboBox: View {
  @Binding var draft: TodoEditorDraft
  let suggestions: [String]
  var spoken: String?
  var size: V1FormSize = .regular
  var identifier: String
  var focusRequested = false
  var focusRequest = 0
  /// 详情里负责人缺值时框里的「待确认」用警示色，框下不另写一行（ui-polish C-08 第二轮）。
  var warnsPending = false
  var onCommit: () -> Void = {}

  var body: some View {
    V1ComboBox(
      label: "负责人", value: draft.assigneeComboValue, suggestions: suggestions,
      size: size, identifier: identifier, focusRequested: focusRequested,
      focusRequest: focusRequest, listsEmptyChoice: true,
      valueWarns: warnsPending && draft.assigneeKind == .pending,
      options: { select in
        AnyView(TodoAssigneeOptions(
          value: draft.assigneeComboValue, suggestions: suggestions, spoken: spoken, identifier: identifier,
          onSelect: select))
      }
    ) { value in
      draft.setAssignee(fromComboValue: value)
      onCommit()
    }
    .help("选人或输入名字")
  }
}

struct TodoAssigneeOptions: View {
  let value: String
  /// 「我」「待确认」在前，再是会议里说的人和待办里用过的名字。
  let suggestions: [String]
  let spoken: String?
  let identifier: String
  let onSelect: (String) -> Void
  @State private var query = ""
  @State private var highlighted: String?
  @State private var listHeight: CGFloat = 0
  @State private var failed = false
  /// 正在问「是不是这个人」的那个叫法。
  @State private var asked: String?
  @Environment(\.dismiss) private var dismiss

  private struct Row: Identifiable {
    let id: String
    let title: String
    var isMe = false
    var aliases: [String] = []
    var detail: String?
    /// 选中后存下的名字。
    let value: String
    /// 只有一个人叫这个名字时才知道选的是谁。
    var person: UUID?
  }

  private static let create = "create", createInRoster = "create.roster"

  private var people: RosterPeople { .shared }
  private var name: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var isNew: Bool {
    !name.isEmpty && !suggestions.contains(name) && people.roster?.newcomer(name, offersMe: true) != .known
  }

  /// 上半段：「我」、待确认、会议里说的、待办里用过的。用过的名册里也有时，只在下半段出。
  private var upper: [Row] {
    let me = people.roster?.candidates(matching: name, offersMe: true).first(where: \.isMe)
    let listed = Set(people.roster.map { [$0.me.name] + $0.people.map(\.name) } ?? [])
    return suggestions.compactMap { option in
      if option == TodoEditorDraft.assigneeMe, people.roster != nil {
        return me.map { Row(id: "option.\(option)", title: $0.title, isMe: true, value: option) }
      }
      guard name.isEmpty || option.localizedStandardContains(name), option == spoken || !listed.contains(option)
      else { return nil }
      let detail: String? = switch option {
      case TodoEditorDraft.assigneeMe, TodoEditorDraft.assigneePending: nil
      case spoken: "会议里说的"
      default: "待办里用过"
      }
      return Row(id: "option.\(option)", title: option, detail: detail, value: option)
    }
  }

  /// 下半段：名册里的人。待办只存名字，同名的合成一行。
  private var lower: [Row] {
    guard let roster = people.roster else { return [] }
    var seen = Set([spoken].compactMap { $0 })
    return roster.candidates(matching: name, offersMe: false).compactMap { candidate in
      guard seen.insert(candidate.title).inserted else { return nil }
      let count = roster.people.count { $0.name == candidate.title }
      return Row(
        id: "option.\(candidate.id.uuidString)", title: candidate.title, aliases: count > 1 ? [] : candidate.person.aliases,
        detail: count > 1 ? "名册里有 \(count) 个" : candidate.detail, value: candidate.title,
        person: count > 1 ? nil : candidate.id)
    }
  }

  /// 新名字默认停在「用「…」」上，回车就是它。
  private var current: String? { highlighted ?? (isNew ? Self.create : nil) }

  /// 光标在框里时，SwiftUI 一直用刚聚焦那次的 `onSubmit`，所以这里都现取，不能用画那一次算好的。
  private func submit() {
    if let row = (upper + lower).first(where: { $0.id == current }) {
      choose(row)
    } else if current == Self.createInRoster {
      addToRoster()
    } else if !name.isEmpty {
      use(name)
    }
  }

  var body: some View {
    let upper = upper, lower = lower, isNew = isNew, current = current
    // 看到的先后。
    let visible = (upper + lower).map(\.id) + (isNew ? [Self.create] + (people.roster == nil ? [] : [Self.createInRoster]) : [])
    VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      V1TextField(
        placeholder: "搜索或输入负责人", text: $query, focusRequested: true, identifier: "\(identifier).search")
        .onSubmit { submit() }
        .onVerticalArrows { highlighted = RosterCandidateList.move(current, by: $0, in: visible) }
        .onChange(of: query) {
          highlighted = nil
          failed = false
          asked = nil
        }
      ScrollViewReader { proxy in
        ScrollView {
          VStack(alignment: .leading, spacing: .zero) {
            ForEach(upper) { row($0, current: current) }
            if !upper.isEmpty, !lower.isEmpty { Divider().padding(.vertical, Tokens.V1.Space.s2xs) }
            ForEach(lower) { row($0, current: current) }
            if upper.isEmpty && lower.isEmpty {
              Text("名册里没有匹配的人").font(Tokens.V1.Text.meta.font)
                .foregroundStyle(Tokens.V1.Color.ink3)
                .padding(.horizontal, Tokens.V1.Space.xs)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
          }
          .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: min(listHeight, Tokens.V1.Size.sideWidth))
        .onChange(of: highlighted) { _, id in if let id { proxy.scrollTo(id) } }
      }
      if isNew { newName(current) }
    }
    .padding(Tokens.V1.Space.sm)
    .frame(width: Tokens.V1.Size.sideWidth)
    .background(Tokens.V1.Color.raised)
    .onExitCommand { dismiss() }
    .runtimeAccessibilityIdentifier("\(identifier).options")
  }

  private func row(_ row: Row, current: String?) -> some View {
    RosterPickRow(
      title: row.title, isMe: row.isMe, aliases: row.aliases, detail: row.detail, isHighlighted: row.id == current,
      isCurrent: row.value == value, identifier: "\(identifier).\(row.id)"
    ) { choose(row) }
    .id(row.id)
  }

  @ViewBuilder private func newName(_ current: String?) -> some View {
    Divider()
    VStack(alignment: .leading, spacing: .zero) {
      RosterPickRow(
        title: "用「\(name)」", isHighlighted: current == Self.create, identifier: "\(identifier).\(Self.create)"
      ) { onSelect(name) }
      if people.roster != nil {
        if asked == name, case .alias(let owners) = people.roster?.newcomer(name, offersMe: true) {
          AliasQuestion(
            name: name, owners: owners, offersMe: true, identifier: identifier,
            onChoose: { $0.isMe ? onSelect(TodoEditorDraft.assigneeMe) : choose($0.person) }, onAdd: add)
            .padding(Tokens.V1.Space.xs)
        } else {
          RosterPickRow(
            title: "用「\(name)」，并加到名册", isHighlighted: current == Self.createInRoster,
            identifier: "\(identifier).\(Self.createInRoster)", onChoose: addToRoster)
        }
      }
      if failed {
        Text(RosterPeople.addFailure(nicknameSaved: false))
          .font(Tokens.V1.Text.meta.font).foregroundStyle(Tokens.V1.Color.warn)
          .padding(.horizontal, Tokens.V1.Space.xs)
      }
    }
  }

  /// 打的字正好是自己的名字，就是「我」；其余存的都是这个字。
  private func use(_ name: String) {
    switch people.roster?.choice(for: name, offersMe: true) {
    case .me: onSelect(TodoEditorDraft.assigneeMe)
    case .person(let person): choose(person)
    case .typed, nil: onSelect(name)
    }
  }

  private func choose(_ row: Row) {
    if let person = row.person { people.note(person) }
    onSelect(row.value)
  }

  private func choose(_ person: Roster.Person) {
    people.note(person.id)
    onSelect(person.name)
  }

  /// 有人用它当叫法的，先问是不是他。
  private func addToRoster() {
    if case .alias = people.roster?.newcomer(name, offersMe: true) { asked = name } else { add() }
  }

  private func add() {
    let name = name
    Task {
      do { choose(try await people.add(name)) } catch { failed = true }
    }
  }
}

extension TodoEditorDraft {
  static let assigneeMe = "我"
  static let assigneePending = "待确认"

  var assigneeComboValue: String {
    switch assigneeKind {
    case .me: Self.assigneeMe
    case .pending: Self.assigneePending
    case .named: assigneeName.trimmingCharacters(in: .whitespacesAndNewlines)
    }
  }

  mutating func setAssignee(fromComboValue value: String) {
    let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
    switch name {
    case "", Self.assigneePending: assigneeKind = .pending
    case Self.assigneeMe: assigneeKind = .me
    default:
      assigneeKind = .named
      assigneeName = name
    }
  }
}

/// 表单确认条：钉在栏底，不带底色，跟所在的栏一样；错误原因紧贴按钮上方；按钮上不写快捷键字样，提示放悬停。
struct TodoComposeFooter: View {
  var error: String?
  var errorIdentifier: String
  var saveTitle: String
  var saveEnabled: Bool
  var cancelIdentifier: String
  var saveIdentifier: String
  var disabledSaveIdentifier: String?
  /// 主按钮置灰时按钮左侧那一句（「还有 N 处要确认」），点了滚到第一处（ui-polish C-21）。
  var pendingNote: String? = nil
  var onPendingNote: () -> Void = {}
  var onCancel: () -> Void
  var onSave: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if let error {
        Text(error)
          .font(Tokens.V1.Text.body.font)
          .foregroundStyle(Tokens.V1.Color.ink)
          .fixedSize(horizontal: false, vertical: true)
          .padding(.top, Tokens.V1.Space.sm)
          .runtimeAccessibilityIdentifier(errorIdentifier)
      }
      HStack(spacing: Tokens.V1.Space.sm) {
        if let pendingNote, !saveEnabled {
          Button(pendingNote, action: onPendingNote)
            .buttonStyle(.textAction)
            .font(Tokens.V1.Text.meta.font)
            .foregroundStyle(Tokens.V1.Color.warn)
            .runtimeAccessibilityIdentifier("\(saveIdentifier).pending")
        }
        Spacer()
        HStack(spacing: Tokens.V1.Space.xs) {
          Button("取消", action: onCancel)
            .buttonStyle(.v1Outline)
            .keyboardShortcut(.cancelAction)
            .help("Esc")
            .runtimeAccessibilityIdentifier(cancelIdentifier)
          Button(saveTitle, action: onSave)
            .buttonStyle(.v1Primary)
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(!saveEnabled)
            .help("⌘↩")
            .runtimeAccessibilityIdentifier(
              saveEnabled ? saveIdentifier : (disabledSaveIdentifier ?? saveIdentifier))
        }
      }
      .frame(height: Tokens.V1.Size.barHeight)
    }
    .padding(.horizontal, Tokens.V1.Space.md)
    .frame(maxWidth: .infinity, alignment: .leading)
    .overlay(alignment: .top) {
      Rectangle().fill(Tokens.V1.Color.rule).frame(height: Tokens.V1.Size.controlRuleWidth)
    }
  }
}
