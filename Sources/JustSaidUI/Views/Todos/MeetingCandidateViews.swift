import JustSaidCore
import SwiftUI

/// 右栏和工具栏使用同一个判断，待办编辑占用章节栏时恢复工具栏的目录入口。
struct MeetingCandidateRailSwitch<Editor: View, Normal: View>: View {
  @ObservedObject var page: TodoPageModel
  var meetingID: UUID
  @ViewBuilder var editor: () -> Editor
  @ViewBuilder var normal: () -> Normal

  var body: some View {
    if page.candidateSurface != .meeting, page.candidateContext?.meetingID == meetingID {
      editor()
    } else {
      normal()
    }
  }
}

extension View {
  /// 加入后的就地回执，浮在阅读列右下角、贴着右栏左沿，不换页。
  /// `trailingInset` 是平时右栏的宽，`editorWidth` 是加入待办表单开着时的宽。
  @ViewBuilder
  func meetingCandidateReceipt(
    page: TodoPageModel?, meetingID: UUID, trailingInset: CGFloat,
    editorWidth: CGFloat = Tokens.V1.Size.meetingEditorWidth,
    onShowTodos: @escaping () -> Void
  ) -> some View {
    if let page {
      receiptCorner {
        MeetingCandidateReceiptToast(
          page: page, meetingID: meetingID, trailingInset: trailingInset, editorWidth: editorWidth,
          onShowTodos: onShowTodos)
      }
    } else {
      self
    }
  }
}

private struct MeetingCandidateReceiptToast: View {
  @ObservedObject var page: TodoPageModel
  var meetingID: UUID
  var trailingInset: CGFloat
  var editorWidth: CGFloat
  var onShowTodos: () -> Void

  var body: some View {
    if page.candidateSurface == .meeting
      || (page.candidateSurface == .clean && page.cleanLines.contains(where: \.submitted)),
      page.candidateContext?.meetingID == meetingID,
      let receipt = page.candidateReceipt
    {
      V1Receipt(message: receipt.message) {
        if receipt.canUndo {
          let binding = page.candidateReceiptBinding
          Button("撤销") { page.undoCandidateReceipt(binding) }
            .disabled(!page.candidateWritable)
            .runtimeAccessibilityIdentifier("meeting.candidates.receipt.undo")
        }
        Button("查看待办", action: onShowTodos)
          .runtimeAccessibilityIdentifier("meeting.candidates.receipt.view-todos")
      }
      .runtimeAccessibilityIdentifier("meeting.candidates.receipt")
      .padding(.trailing, page.candidateSurface == .clean ? editorWidth : trailingInset)
    }
  }
}

struct MeetingCandidateEditorRail: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @ObservedObject var model: TodoPageModel
  var transcriptFingerprint: String?
  var references: [String: String]
  /// 这条候选在纪要里属于哪个议题，写在原句下面。
  var topicTitle: (UUID) -> String? = { _ in nil }
  var width: CGFloat = Tokens.V1.Size.meetingEditorWidth

  /// 表单里能滚到的位置：一条候选，和它里面要确认负责人、要选日期的那一行。
  private enum ScrollTarget: Hashable {
    case line(UUID)
    case assignee(UUID)
    case due(UUID)
  }

  var body: some View {
    ScrollViewReader { proxy in
      VStack(alignment: .leading, spacing: 0) {
        header(proxy)
        ScrollView {
          switch model.candidateSurface {
          case .clean: cleanForm
          case .reconcile: reconcileForm
          case .meeting: EmptyView()
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        if model.candidateSurface == .clean { footer(proxy) }
      }
      .onChange(of: model.candidateEditorScrollRequest) { _, request in
        guard let request,
          let line = model.cleanLines.first(where: { $0.candidateID == request.candidateID && !$0.removed })
        else { return }
        scroll(proxy, to: .line(line.id))
      }
    }
    .frame(width: width)
    .frame(maxHeight: .infinity)
    .background(Tokens.V1.Color.panel)
    .overlay(alignment: .leading) {
      Rectangle().fill(Tokens.V1.Color.rule).frame(width: Tokens.V1.Size.controlRuleWidth)
    }
    // 表单里 Esc 回到候选列表（取消按钮的快捷键之外再兜一层，焦点在非按钮控件上也生效）。
    .onExitCommand { model.returnToCandidates() }
    .runtimeAccessibilityIdentifier("meeting.candidate-editor")
  }

  private func scroll(_ proxy: ScrollViewProxy, to target: ScrollTarget) {
    withAnimation(reduceMotion ? nil : .easeOut(duration: Tokens.V1.Motion.base)) {
      proxy.scrollTo(target, anchor: .top)
    }
  }

  /// 第一处还要你处理的地方：确认负责人、选日期的那一行；事项没填就到那一条的开头。
  private func scrollToFirstConfirmation(_ proxy: ScrollViewProxy) {
    guard let first = model.cleanConfirmations.first else { return }
    switch first.kind {
    case .assignee where model.cleanLines.first(where: { $0.id == first.lineID }).map(model.cleanNeedsAssigneeConfirmation) == true:
      scroll(proxy, to: .assignee(first.lineID))
    case .due: scroll(proxy, to: .due(first.lineID))
    default: scroll(proxy, to: .line(first.lineID))
    }
  }

  private func header(_ proxy: ScrollViewProxy) -> some View {
    HStack(spacing: Tokens.V1.Space.sm) {
      Text(title)
        .font(Tokens.V1.Text.barTitle.font)
        .foregroundStyle(Tokens.V1.Color.ink)
      Spacer()
      if model.candidateSurface == .clean,
        model.cleanLines.filter({ !$0.removed }).count > 1
      {
        let total = model.cleanLines.filter { !$0.removed }.count
        let reviewed = model.cleanReviewedCount
        // 可点：跳到第一条没核对的（C-20）。都核对过就只是一句状态。
        let label = "已核对 \(reviewed) / \(total)"
        Group {
          if let line = model.cleanLines.first(where: { !$0.removed && !model.cleanLineReviewed($0) }) {
            Button(label) { scroll(proxy, to: .line(line.id)) }
              .buttonStyle(.textAction)
          } else {
            Text(label)
          }
        }
        .font(Tokens.V1.Text.meta.font)
        .foregroundStyle(Tokens.V1.Color.ink2)
        .runtimeAccessibilityIdentifier("meeting.clean.reviewed")
      }
    }
    .padding(.horizontal, Tokens.V1.Space.md)
    .frame(height: Tokens.V1.Size.barHeight)
    .overlay(alignment: .bottom) {
      Rectangle().fill(Tokens.V1.Color.rule).frame(height: Tokens.V1.Size.controlRuleWidth)
    }
  }

  /// 确认钉在栏底，填完表单视线和鼠标都不用回到顶上。⌘↩ 提交，Esc 取消。
  private func footer(_ proxy: ScrollViewProxy) -> some View {
    let pending = model.cleanConfirmations.count
    return TodoComposeFooter(
      error: model.cleanError, errorIdentifier: "meeting.clean.error",
      saveTitle: model.cleanSaveTitle, saveEnabled: model.cleanSaveEnabled,
      cancelIdentifier: "meeting.clean.cancel", saveIdentifier: "meeting.clean.save",
      disabledSaveIdentifier: "meeting.clean.save.disabled",
      pendingNote: pending > 0 ? "还有 \(pending) 处要确认" : nil,
      onPendingNote: { scrollToFirstConfirmation(proxy) },
      onCancel: model.returnToCandidates, onSave: { model.saveClean() })
  }

  private var title: String {
    switch model.candidateSurface {
    case .reconcile: "核对候选"
    case .clean:
      model.cleanLines.contains(where: { $0.legacyKey != nil && !$0.removed }) ? "带入待办" : "加入待办"
    case .meeting: "待办候选"
    }
  }

  private var cleanForm: some View {
    let active = model.cleanLines.filter { !$0.removed }
    let batch = active.count > 1
    let firstEditable = active.first { !$0.submitted }?.id
    // 批量时每条之间一条细线，上下各留 space-lg；条头写第几条和这一条的状态。
    return VStack(alignment: .leading, spacing: 0) {
      ForEach(Array(active.enumerated()), id: \.element.id) { index, line in
        VStack(alignment: .leading, spacing: Tokens.V1.Space.sm) {
          if batch { lineHeader(line, index: index, total: active.count) }
          if let notice = model.cleanLineNotice(line) {
            Text(notice)
              .font(Tokens.V1.Text.meta.font)
              .foregroundStyle(line.submitted ? Tokens.V1.Color.ok : Tokens.V1.Color.warn)
              .fixedSize(horizontal: false, vertical: true)
              .runtimeAccessibilityIdentifier("meeting.clean.notice.\(line.id.uuidString)")
          }
          if line.submitted {
            Text(line.draft.title).font(Tokens.V1.Text.body.font)
          } else {
            cleanLine(line, focusTitle: line.id == firstEditable)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Tokens.V1.Space.md)
        .padding(.top, index == 0 ? Tokens.V1.Space.md : Tokens.V1.Space.lg)
        .padding(.bottom, index == active.count - 1 ? Tokens.V1.Space.md : Tokens.V1.Space.lg)
        .overlay(alignment: .top) {
          if index > 0 {
            Rectangle().fill(Tokens.V1.Color.rule).frame(height: Tokens.V1.Size.controlRuleWidth)
          }
        }
        .id(ScrollTarget.line(line.id))
        .runtimeAccessibilityIdentifier("meeting.clean.frame.\(line.id.uuidString)")
      }
    }
    .runtimeAccessibilityIdentifier(batch ? "meeting.clean.batch" : "meeting.clean.single")
  }

  /// 条头：「第 1 条，共 2 条」加这一条的状态（Q1 字样）。已提交、已跳过的照旧由下面那行说。
  private func lineHeader(_ line: MeetingCandidateCleanLine, index: Int, total: Int) -> some View {
    HStack(spacing: Tokens.V1.Space.sm) {
      Text("第 \(index + 1) 条，共 \(total) 条")
        .font(Tokens.V1.Text.strong.font)
        .foregroundStyle(Tokens.V1.Color.ink)
      if !line.submitted, model.cleanLineNotice(line) == nil {
        if model.cleanNeedsAssigneeConfirmation(line) {
          Text("待确认负责人")
            .foregroundStyle(Tokens.V1.Color.warn)
            .runtimeAccessibilityIdentifier("meeting.clean.frame.state.\(line.id.uuidString)")
        } else if model.cleanLineReviewed(line) {
          Text("已核对")
            .foregroundStyle(Tokens.V1.Color.ink3)
            .runtimeAccessibilityIdentifier("meeting.clean.frame.state.\(line.id.uuidString)")
        }
      }
      Spacer(minLength: 0)
      if !line.submitted {
        Button("取消加入这一条") { model.removeCleanLine(line.id) }
          .buttonStyle(.v1Quiet.height(Tokens.V1.Size.controlSm))
          // 安静按钮自带横内距；往外让出这一截，字的右沿和下面输入框的右沿对齐。
          .padding(.trailing, -Tokens.V1.Space.sm)
          .runtimeAccessibilityIdentifier("meeting.clean.remove.\(line.id.uuidString)")
      }
    }
    .font(Tokens.V1.Text.meta.font)
    .frame(minHeight: Tokens.V1.Size.controlSm)
  }

  private var basis: TodoDeadlineBasis? {
    guard let context = model.candidateContext else { return nil }
    return TodoDeadlineBasis(
      referenceDay: context.referenceDay, timeZoneIdentifier: context.timeZoneIdentifier,
      timeZones: Self.zones(current: context.timeZoneIdentifier),
      onSelectTimeZone: { model.setCandidateTimeZone($0) })
  }

  private static func zones(current: String) -> [String] {
    var values = ["Asia/Shanghai", "UTC", "America/Los_Angeles"]
    if !values.contains(current) { values.insert(current, at: 0) }
    return values
  }

  private func sourceText(_ text: String, for line: MeetingCandidateCleanLine) -> String {
    let current = transcriptFingerprint != nil && line.sourceTranscriptFingerprint == transcriptFingerprint
    return MeetingTranscriptSnapshot.renderSpeakerReferences(text, names: current ? references : [:])
  }

  /// 会上原来的负责人。纪要只标了是本人、没写名字时写「我」，和行动清单一致。
  private func sourceOwner(_ line: MeetingCandidateCleanLine) -> String? {
    if let owner = line.ownerText?.nilIfBlank { return sourceText(owner, for: line) }
    guard let meetingID = model.candidateContext?.meetingID, let id = line.candidateID else { return nil }
    let candidate = model.snapshot?.state.ledger(for: meetingID)?.candidates.first { $0.id == id }
    return candidate?.variants.last?.ownership == .me ? TodoEditorDraft.assigneeMe : nil
  }

  private func cleanLine(_ line: MeetingCandidateCleanLine, focusTitle: Bool) -> some View {
    TodoComposeForm(
      draft: Binding(
        get: { model.cleanLines.first { $0.id == line.id }?.draft ?? line.draft },
        // 失焦时输入框会把没变的值再写一遍；只在真有改动时更新，免得把保存失败的原因清掉。
        set: { value in
          guard model.cleanLines.first(where: { $0.id == line.id })?.draft != value else { return }
          model.updateCleanLine(line.id) { $0.draft = value }
        }),
      due: cleanDue(line.id),
      source: TodoComposeSource(
        text: sourceText(line.sourceText, for: line), owner: sourceOwner(line),
        deadline: line.deadlineText?.nilIfBlank.map { sourceText($0, for: line) },
        topicTitle: line.candidateID.flatMap(topicTitle), anchor: line.anchor,
        isWithdrawn: line.candidateID.map(model.candidateWithdrawn) ?? false,
        missingContext: line.missingContext, identifier: "meeting.clean.source.\(line.id.uuidString)"),
      identifiers: .meeting(line.id),
      assigneeSuggestions: model.assigneeSuggestions(including: line.ownerText),
      clients: model.tagDirectory.clients,
      projects: model.tagDirectory.projects(for: line.draft.client),
      clientAliases: model.tagDirectory.clientAliases,
      projectAliases: model.tagDirectory.projectAliases(for: line.draft.client),
      onSelectClient: { model.selectCleanClient($0, lineID: line.id) },
      onSelectProject: { model.selectCleanProject($0, lineID: line.id) },
      referenceTime: { model.candidateContext?.startedAt ?? model.now },
      dueHint: dueHint(line),
      dueBasis: basis,
      focusTitle: focusTitle,
      spokenAssignee: line.ownerText?.nilIfBlank,
      // 在负责人框里亲手选了或新建了名字，就算确认过，不再追问和会议原话的冲突。
      onAssigneeChosen: { model.confirmCleanAssignee(line.id, useOriginal: false) },
      followup: { followup(line) },
      trailing: {
        if line.legacyKey != nil {
          TodoComposeField("完成") {
            V1SegmentedPicker(
              "完成",
              selection: Binding(
                get: { line.markCompleted },
                set: { value in model.updateCleanLine(line.id) { $0.markCompleted = value } }
              ), options: [.init(true, "已完成"), .init(false, "未完成")]
            )
            .runtimeAccessibilityIdentifier("meeting.clean.completed.\(line.id.uuidString)")
          }
        }
      }
    )
    .runtimeAccessibilityIdentifier("meeting.clean.line.\(line.id.uuidString)")
  }

  /// 要你确认负责人、要你选日期时，用「表单里的待确认行」整行放在负责人｜截止下面，答了就消失。
  @ViewBuilder
  private func followup(_ line: MeetingCandidateCleanLine) -> some View {
    if model.cleanNeedsAssigneeConfirmation(line) {
      let spoken = sourceText(line.ownerText ?? "待确认", for: line)
      let selected = sourceText(TodoText.assignee(model.assignee(from: line.draft)), for: line)
      TodoComposeNotice(
        level: .warn, text: "会议里说负责人是\(spoken)",
        identifier: "meeting.clean.assignee-conflict.\(line.id.uuidString)"
      ) {
        // 名字太长会在中间省略，悬停看全。
        Button("改用\(spoken)") { model.confirmCleanAssignee(line.id, useOriginal: true) }
          .buttonStyle(.v1Outline.height(Tokens.V1.Size.controlSm))
          .help("改用\(spoken)")
          .runtimeAccessibilityIdentifier("meeting.clean.assignee-original.\(line.id.uuidString)")
        Button("就用\(selected)") { model.confirmCleanAssignee(line.id, useOriginal: false) }
          .buttonStyle(.v1Quiet.height(Tokens.V1.Size.controlSm))
          .help("就用\(selected)")
          .runtimeAccessibilityIdentifier("meeting.clean.assignee-selected.\(line.id.uuidString)")
      }
      .id(ScrollTarget.assignee(line.id))
    }
    if case .choose(let days, let reason) = line.resolution, line.chosenDay == nil {
      TodoComposeNotice(
        level: .neutral,
        text: MeetingCandidateCopy.choicePrompt(line.deadlineText, reason: reason),
        stacked: true,
        identifier: "meeting.clean.choices.\(line.id.uuidString)"
      ) {
        ForEach(days, id: \.day) { day in
          Button {
            model.updateCleanLine(line.id) {
              $0.chosenDay = day.day
              $0.draft.dueKind = .date
              $0.draft.dueDate = TodoClock.pickerDate(day: day.day)
              $0.draft.timeZoneIdentifier = day.timeZoneIdentifier
            }
          } label: {
            // 日期就是这两颗按钮的意义：等分撑满整行，标签不省略。
            Text(MeetingCandidateCopy.choiceLabel(day: day, reason: reason, options: days))
              .frame(maxWidth: .infinity)
          }
          .buttonStyle(.v1Outline.height(Tokens.V1.Size.controlSm))
          .runtimeAccessibilityIdentifier("meeting.clean.choice.\(line.id.uuidString).\(day.day)")
        }
      }
      .id(ScrollTarget.due(line.id))
    }
  }

  /// 截止框下一行：会议原话，日期早于会议当天时接一句「这个日期已经过去」。
  private func dueHint(_ line: MeetingCandidateCleanLine) -> String? {
    var parts: [String] = []
    // 原话和算好的日期写法一样（「9月24日」）时不重复一遍。
    if let spoken = MeetingCandidateCopy.spokenDeadline(line.deadlineText),
      cleanDue(line.id).wrappedValue.monthDayLabel != line.deadlineText?.nilIfBlank
    {
      parts.append(sourceText(spoken, for: line))
    }
    if case .day(let day) = line.resolution,
      TodoDueInterpreter.isBeforeReference(
        day, reference: model.candidateContext?.startedAt ?? model.now,
        timeZone: TimeZone(identifier: day.timeZoneIdentifier) ?? .current)
    {
      parts.append("这个日期已经过去")
    }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  private func cleanDue(_ id: UUID) -> Binding<TodoDue> {
    Binding(
      get: {
        guard let line = model.cleanLines.first(where: { $0.id == id }) else { return .pending }
        switch line.draft.dueKind {
        case .none: return .none
        case .pending: return .pending
        case .date:
          if case .choose = line.resolution, line.chosenDay == nil { return .pending }
          return .date(
            TodoDay(
              day: line.chosenDay ?? TodoClock.dayString(from: line.draft.dueDate),
              timeZoneIdentifier: line.draft.timeZoneIdentifier))
        }
      },
      set: { value in
        model.updateCleanLine(id) { edited in
          switch value {
          case .date(let day):
            edited.draft.dueKind = .date
            edited.draft.dueDate = TodoClock.pickerDate(day: day.day)
            edited.draft.timeZoneIdentifier = day.timeZoneIdentifier
            edited.chosenDay = day.day
          case .none:
            edited.draft.dueKind = .none
            edited.chosenDay = nil
          case .pending:
            edited.draft.dueKind = .pending
            edited.chosenDay = nil
          }
        }
      })
  }

  private var reconcileForm: some View {
    let comparison = model.reconcileComparison()
    return VStack(alignment: .leading, spacing: Tokens.V1.Space.lg) {
      if let comparison {
        ForEach(comparison.cards) { card in
          // 只列变了的字段，写法同待办页的移动确认：「截止　9月24日 → 下周三前」（C-24）。
          let changes = MeetingCandidateCopy.changedFields(from: card.old, to: comparison.current)
          if !changes.isEmpty {
            VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
              ForEach(changes, id: \.key) { change in
                changeRow(change)
              }
            }
          }
          if card.todos.isEmpty {
            Text("没有可关联的待办")
              .font(Tokens.V1.Text.meta.font)
              .foregroundStyle(Tokens.V1.Color.ink2)
          }
          ForEach(card.todos) { todo in
            VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
              Text("已有待办")
                .font(Tokens.V1.Text.body.font)
                .fontWeight(Tokens.V1.Text.strong.weight)
              Text(todo.title)
                .font(Tokens.V1.Text.body.font)
              Text(currentMeta(todo))
                .font(Tokens.V1.Text.meta.font)
                .foregroundStyle(Tokens.V1.Color.ink2)
                .runtimeAccessibilityIdentifier("meeting.reconcile.current.\(todo.id.uuidString)")
              choice(
                "关联已有", detail: "追加本次来源，保留已有待办的字段。",
                identifier: "meeting.reconcile.link.\(todo.id.uuidString)"
              ) {
                model.linkExisting(candidateID: comparison.candidateID, todoID: todo.id)
              }
            }
          }
        }
        choice("另建一条", detail: "先打开表单，确认后再加。", identifier: "meeting.reconcile.create") {
          model.beginSeparateClean(comparison.candidateID)
        }
        choice("忽略这个候选", detail: "保留这次忽略决定，可在已忽略中恢复。", identifier: "meeting.reconcile.ignore") {
          model.ignoreCandidate(comparison.candidateID)
        }
      }
      if let error = model.cleanError {
        Text(error)
          .font(Tokens.V1.Text.body.font)
          .foregroundStyle(Tokens.V1.Color.ink)
          .runtimeAccessibilityIdentifier("meeting.clean.error")
      }
      Button("暂不处理", action: model.deferReconcile)
        .buttonStyle(.v1Quiet)
        // 安静按钮自带横内距，往外让出，字的左沿和上面几行对齐。
        .padding(.leading, -Tokens.V1.Space.sm)
        .runtimeAccessibilityIdentifier("meeting.reconcile.defer")
    }
    .padding(Tokens.V1.Space.md)
    .frame(maxWidth: .infinity, alignment: .leading)
    .runtimeAccessibilityIdentifier("meeting.reconcile")
  }

  private func changeRow(_ change: MeetingCandidateCopy.FieldChange) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.sm) {
      Text(change.label).foregroundStyle(Tokens.V1.Color.ink3)
      Text(change.before).strikethrough().foregroundStyle(Tokens.V1.Color.ink3)
        .fixedSize(horizontal: false, vertical: true)
      Image(systemName: "arrow.right").foregroundStyle(Tokens.V1.Color.ink3)
        .accessibilityLabel("改为")
      Text(change.after).foregroundStyle(Tokens.V1.Color.ink)
        .fixedSize(horizontal: false, vertical: true)
        .runtimeAccessibilityIdentifier("meeting.reconcile.change.\(change.key)")
      Spacer(minLength: 0)
    }
    .font(Tokens.V1.Text.body.font)
  }

  /// 按钮本身就是选择；说明放在按钮下一行（C-24）。
  private func choice(
    _ title: String, detail: String, identifier: String, action: @escaping () -> Void
  ) -> some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
      Button(title, action: action)
        .buttonStyle(.v1Outline)
        .disabled(!model.candidateWritable)
        .runtimeAccessibilityIdentifier(identifier)
      Text(detail)
        .font(Tokens.V1.Text.meta.font)
        .foregroundStyle(Tokens.V1.Color.ink3)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  /// 元信息用空格分隔，同待办清单行（C-05）。
  private func currentMeta(_ todo: TodoItem) -> String {
    let status = todo.status == .done ? "已完成" : "未完成"
    return
      "\(TodoText.assignee(todo.assignee)) \(TodoText.duePhrase(todo.due, now: model.now, item: todo)) \(TodoText.priorityPhrase(todo.priority)) \(status)"
  }

}
