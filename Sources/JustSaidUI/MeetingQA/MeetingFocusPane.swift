import JustSaidCore
import SwiftUI

struct FocusEditorRequest: Identifiable {
  let id = UUID()
  var draft = ""
  var editing: MeetingFocus?
}

struct MeetingFocusPane: View {
  @Environment(\.textScale) private var textScale
  @ObservedObject var controller: MeetingFocusController
  /// 问答那一路缺什么。缺着时不能添加,已有的照样能读。
  let missingSetup: LLMRecoveryAdvice?
  let paths: MeetingPaths?
  let onJump: (TimeInterval) -> Void
  let edit: (FocusEditorRequest) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      if let missingSetup {
        LLMRecoveryNotice(advice: missingSetup, paths: paths, affectedArea: "还不能整理")
      }
      // 更新失败的原因上面已经说了,不再说一遍;没存上、没读出是另一回事,照样写。
      if let message = controller.message, missingSetup == nil || message != MeetingFocusController.updateFailed {
        HStack {
          Text(message).font(Tokens.V1.Text.meta.font).foregroundStyle(Tokens.V1.Color.warn)
            .runtimeAccessibilityIdentifier("focus.message", probeLabel: message)
          if controller.current != nil {
            Button("重试") { controller.retry() }.buttonStyle(.v1Quiet)
          }
        }
      }
      if let item = controller.selected {
        HStack {
          Menu {
            ForEach(controller.items) { option in
              Button {
                controller.selectedID = option.id
              } label: {
                let status = option.pausedAt != nil ? " · 已暂停"
                  : controller.unseen.contains(option.id) ? " · 有进展" : ""
                Text(option.title + status)
              }
            }
          } label: {
            HStack(spacing: Tokens.V1.Space.s2xs) {
              Text(item.title).font(Tokens.V1.Text.heading.font).lineLimit(1)
              Image(systemName: "chevron.down").font(Tokens.V1.Text.micro.font)
            }
          }
          .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
          .accessibilityLabel("切换视角")
          RecapTypeTag(label: "实验")
          Spacer(minLength: 0)
          Button { edit(FocusEditorRequest()) } label: { Image(systemName: "plus") }
            .buttonStyle(.v1Icon).disabled(missingSetup != nil)
            .help("添加视角").accessibilityLabel("添加视角")
        }
        .frame(minHeight: Tokens.V1.Size.controlLg)
        FocusReadingSession(
          controller: controller, item: item,
          stalled: missingSetup != nil || controller.message == MeetingFocusController.updateFailed,
          onJump: onJump).id(item.id)
        HStack(spacing: Tokens.V1.Space.s2xs) {
          // 窄栏一行放不下就换行，右边两颗按钮保持原样。
          let note = "只有存为补充记录的会随会议包导出"
          Text(note)
            .font(Tokens.V1.Text.micro.font).foregroundStyle(Tokens.V1.Color.ink3)
            .fixedSize(horizontal: false, vertical: true)
            .runtimeAccessibilityIdentifier("focus.export-note", probeLabel: note)
          Spacer(minLength: 0)
          Button(item.pausedAt == nil ? "暂停整理" : "继续整理") { controller.toggle(item.id) }
            .buttonStyle(.v1Quiet.height(Tokens.V1.Size.controlSm))
            .disabled(controller.current == nil)
            .fixedSize()
            .runtimeAccessibilityIdentifier("focus.pause")
          Button { edit(FocusEditorRequest(draft: item.title, editing: item)) } label: {
            Image(systemName: "ellipsis")
          }
          .buttonStyle(.v1Icon).help("管理视角").accessibilityLabel("管理视角")
          .runtimeAccessibilityIdentifier("focus.manage")
        }
        .frame(minHeight: Tokens.V1.Size.stripHeight)
        .overlay(alignment: .top) {
          // 底行贴栏底，线通到两边。
          Rectangle().fill(Tokens.V1.Color.rule).frame(height: Tokens.V1.Size.controlRuleWidth)
            .padding(.horizontal, -Tokens.V1.Space.md)
        }
      } else {
        ScrollView {
          VStack(alignment: .leading, spacing: Tokens.V1.Space.sm) {
            HStack(spacing: Tokens.V1.Space.xs) {
              Text("你想从什么角度看这场会？").font(Tokens.V1.Text.heading.font)
              RecapTypeTag(label: "实验")
            }
            Text("从会议开始回看，后续有新内容时继续整理。")
              .readingText(size: textScale.size(Tokens.V1.Text.body.size)).foregroundStyle(Tokens.V1.Color.ink2)
            Button("添加视角") { edit(FocusEditorRequest()) }
              .buttonStyle(.v1Outline)
              .disabled(missingSetup != nil)
              .runtimeAccessibilityIdentifier("focus.add")
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.vertical, Tokens.V1.Space.sm)
        }
      }
    }
    .padding(.horizontal, Tokens.V1.Space.md)
    .padding(.top, Tokens.V1.Space.xs)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    // 视角栏用实色图底和窄栏排法。
    .environment(\.isOnPanel, true)
    .environment(\.liveFigure, true)
    .runtimeAccessibilityIdentifier("focus.pane")
  }
}

/// 首轮直接展示。已有内容时保持快照，用户决定何时读取下一版。
private struct FocusReadingSession: View {
  @State private var figures = FigureReading()
  @State private var position = ScrollPosition()
  @State private var scrolling = false
  @Environment(\.meetingClockUsesHours) private var usesHours
  @ObservedObject var controller: MeetingFocusController
  let item: MeetingFocus
  /// 没配好，或上一轮没更新成。
  let stalled: Bool
  let onJump: (TimeInterval) -> Void
  @State private var reading: MeetingFocus?
  @State private var held: UUID?

  var body: some View {
    let visible = reading?.visible(under: controller.policy) ?? item
    let pending = controller.unseen.contains(item.id)
    let awaitingJudgment = item.pausedAt == nil && visible.revisions.isEmpty
      && (visible.blocks ?? []).isEmpty && controller.running.contains(item.id)
    ScrollViewReader { proxy in
      VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
        if item.pausedAt != nil || pending || held != nil || awaitingJudgment {
          HStack {
            if let time = item.pausedAt {
              Text("已暂停于 " + MeetingClock.label(seconds: time, usesHours: usesHours))
            } else if awaitingJudgment {
              Text("正在整理…")
            } else if pending {
              Text("有新进展")
            } else if held != nil {
              Text("正在回看")
            }
            Spacer(minLength: 0)
            if pending || held != nil {
              Button(pending ? "查看更新" : "回到最新") {
                held = nil
                reading = item
                controller.read(item.id)
                proxy.scrollTo(item.id, anchor: .top)
              }
              .buttonStyle(.plain).foregroundStyle(Tokens.V1.Color.accent)
              .runtimeAccessibilityIdentifier("focus.latest")
            }
          }
          .frame(height: Tokens.V1.Size.controlSm)
          .font(Tokens.V1.Text.meta.font).foregroundStyle(Tokens.V1.Color.ink3)
        }
        ScrollView {
          MeetingFocusReader(
            item: visible, archived: false, onJump: onJump, held: $held,
            awaitingJudgment: awaitingJudgment || (stalled && controller.neverOrganized(item.id)))
            .id(item.id)
            .environment(\.figureReading, $figures)
            .preserveReading(position: $position, enabled: !scrolling)
            // 滚动区通到栏边，块尾的图标画在这条边距里。
            .padding(.trailing, Tokens.V1.Space.md)
        }
        .scrollPosition($position)
        .onScrollPhaseChange { _, phase in scrolling = phase.isScrolling }
        .onChange(of: visible.blocks, initial: true) { _, blocks in
          let charts = (blocks ?? []).filter { $0.visualization != nil }
          figures.update(Array(charts.reversed()), current: Set(charts.map(\.id)), reading: false)
        }
        // 滚动条留在正文右缘原来的位置，不压住图标。
        .contentMargins(.trailing, Tokens.V1.Space.md, for: .scrollIndicators)
        .padding(.trailing, -Tokens.V1.Space.md)
        .onChange(of: held) { _, _ in proxy.scrollTo(item.id, anchor: .top) }
      }
    }
    .onChange(of: controller.policy) { _, _ in
      if !pending { reading = item }
      if let held, !visible.revisions.contains(where: { $0.id == held }) { self.held = nil }
    }
    .onChange(of: item, initial: true) { _, new in
      let empty = reading.map {
        $0.events.isEmpty && $0.revisions.isEmpty && $0.details.isEmpty && ($0.blocks ?? []).isEmpty
      } ?? true
      let removed = visible.events.count > new.events.count || visible.revisions.count > new.revisions.count
        || visible.details.count > new.details.count
      if empty || removed {
        reading = new
        held = nil
        controller.read(item.id)
      }
    }
  }
}

struct MeetingFocusEditor: View {
  let request: FocusEditorRequest
  let topics: [SummaryTopic]
  @ObservedObject var controller: MeetingFocusController
  let show: () -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var draft = ""
  @State private var removing = false
  @FocusState private var focused: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.md) {
      Text(request.editing == nil ? "添加视角" : "管理视角").font(Tokens.V1.Text.title.font)
      Text(request.editing == nil ? "这场会，你想持续关注什么？" : "显示名称")
        .font(Tokens.V1.Text.strong.font)
      TextField("输入问题、主题或关键词", text: $draft, axis: .vertical)
        .textFieldStyle(.plain).font(Tokens.V1.Text.body.font)
        .lineLimit(2...4).focused($focused).padding(Tokens.V1.Space.sm)
        .modifier(V1FormSurface(focused: focused))
        .runtimeAccessibilityIdentifier("focus.input")
      if let item = request.editing {
        Text(item.intent).lineLimit(3)
      } else {
        Text("从头回看并持续整理。问题、本场转写、已有判断和要点会分批发送给会中问答模型，可能产生费用。")
          .fixedSize(horizontal: false, vertical: true)
        if !topics.isEmpty {
          Text("本场话题").font(Tokens.V1.Text.strong.font)
          ForEach(topics.suffix(3)) { topic in
            // 点了会填进输入框，写普通编号，不带昵称。
            let title = MeetingTranscriptSnapshot.renderSpeakerReferences(topic.title, names: [:])
            Button {
              draft = title
            } label: {
              HStack {
                Text(title).lineLimit(1)
                Spacer()
                Image(systemName: "plus")
              }.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
          }
        }
      }
      HStack {
        if let item = request.editing {
          Button("移除视角") { removing = true }.buttonStyle(.v1DestructiveText)
            .alert("移除这个视角？", isPresented: $removing) {
              Button("取消", role: .cancel) {}
              Button("移除", role: .destructive) {
                controller.remove(item.id)
                dismiss()
              }
            } message: { Text("此视角的判断和相关记录也会移除。") }
        }
        Spacer()
        Button("取消") { dismiss() }.buttonStyle(.v1Quiet).keyboardShortcut(.cancelAction)
        Button(request.editing == nil ? "添加" : "完成") {
          if let item = request.editing {
            controller.rename(item.id, to: draft)
          } else {
            controller.add(draft)
            show()
          }
          dismiss()
        }
        .buttonStyle(.v1Primary)
        .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || controller.current == nil)
        .runtimeAccessibilityIdentifier("focus.confirm")
      }
    }
    .foregroundStyle(Tokens.V1.Color.ink2)
    .font(Tokens.V1.Text.meta.font)
    .padding(Tokens.V1.Space.lg)
    .frame(width: Tokens.V1.Size.meetingEditorWidth)
    .onAppear { draft = request.draft }
    .focusedOnAppear($focused)
  }
}
