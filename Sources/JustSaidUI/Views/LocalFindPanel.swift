import JustSaidCore
import SwiftUI

/// 录音中断和点名提示属于原来的页面。只取它们的下沿，查找不复制提示或抢走按钮。
private struct FindNoticeAreas: PreferenceKey {
  static let defaultValue: [Anchor<CGRect>] = []
  static func reduce(value: inout [Anchor<CGRect>], nextValue: () -> [Anchor<CGRect>]) {
    value.append(contentsOf: nextValue())
  }
}

extension View {
  func excludesHiddenFindNotices(_ hidden: Bool) -> some View {
    transformPreference(FindNoticeAreas.self) { if hidden { $0 = [] } }
  }

  func aboveLocalFind() -> some View {
    anchorPreference(key: FindNoticeAreas.self, value: .bounds) { [$0] }
  }
}

struct LocalFindOverlay: ViewModifier {
  @ObservedObject var coordinator: AppCoordinator
  let recording: URL?

  func body(content: Content) -> some View {
    let showing = coordinator.isLocalFindPresented
    content
      .transformEnvironment(\.isCoveredByRail) { if showing { $0 = true } }
      .accessibilityHidden(showing)
      .overlayPreferenceValue(FindNoticeAreas.self) { notices in
        if showing {
          GeometryReader { proxy in
            let edge = notices.map { proxy[$0] }.filter { $0.height > 0 && $0.minY >= 0 }
              .map(\.maxY).max() ?? 0
            LocalFindPanel(
              coordinator: coordinator, recording: recording,
              available: proxy.size, noticeBottom: edge)
          }
        }
      }
  }
}

private struct LocalFindPanel: View {
  typealias Choice = LocalFindModel.Choice
  @ObservedObject var coordinator: AppCoordinator
  let recording: URL?
  private var focus: LocalFindField.Focus { coordinator.localFindFocus }
  let available: CGSize
  let noticeBottom: CGFloat
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var appeared = false
  @State private var hoveringTodos = false
  @State private var listHeight: CGFloat = 0
  @State private var position = ScrollPosition()
  private var model: LocalFindModel { coordinator.localFind }
  private var source: LocalFindSource { .init(store: coordinator.meetingStore, todos: coordinator.todoStore) }
  private var short: Bool { available.height <= Tokens.V1.Size.shortWindowHeight }
  private var top: CGFloat { noticeBottom + (short ? Tokens.V1.Space.sm : Tokens.V1.Space.xl) }
  private var maxListHeight: CGFloat {
    let room = available.height - top - (short ? Tokens.V1.Space.sm : Tokens.V1.Space.lg)
    return max(0, (short ? room : min(room, Tokens.V1.Size.findPanelMaxHeight)) - Tokens.V1.Size.findInputHeight)
  }

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: Tokens.V1.Radius.lg)
    let shadow = Tokens.V1.Shadow.floating
    ZStack(alignment: .top) {
      // 命中范围和压暗范围一致。录制首行和提示条仍接收第一次点击。
      Button(action: dismiss) { Tokens.V1.Color.scrim }
        .buttonStyle(.plain)
        .focusable(false)
        .blocksWindowDrag()
        .background { LocalFindField.Region { focus.shade = $0 } }
        .accessibilityHidden(true)
        .padding(.top, noticeBottom)
      VStack(spacing: 0) {
        input
        if !model.term.isEmpty {
          results
        }
      }
      .frame(maxWidth: Tokens.V1.Size.findPanelWidth)
      .background(Tokens.V1.Color.raised)
      .clipShape(shape)
      .overlay { shape.strokeBorder(Tokens.V1.Color.rule, lineWidth: Tokens.V1.Size.controlRuleWidth).allowsHitTesting(false) }
      .shadow(color: shadow.color, radius: shadow.radius, y: shadow.y)
      .runtimeAccessibilityIdentifier("local-find.panel")
      .accessibilityElement(children: .contain)
      .accessibilityLabel("查找会议、原话和待办")
      .accessibilityAction(.escape) { dismiss() }
      .padding(.horizontal, Tokens.V1.Space.lg)
      .padding(.top, top)
    }
    .opacity(reduceMotion || appeared ? 1 : 0)
    .onAppear {
      model.present(source, recording: recording)
      withAnimation(reduceMotion ? nil : .easeOut(duration: Tokens.V1.Motion.fast)) { appeared = true }
    }
    .onChange(of: recording) { _, current in model.search(model.query, in: source, recording: current) }
    .onDisappear { model.dismissPanel() }
    .onExitCommand { dismiss() }
  }

  private func dismiss() {
    focus.dismiss(coordinator)
  }

  private func change(_ text: String) {
    model.search(text, in: source, recording: recording)
    position.scrollTo(edge: .top)
  }

  private func activate(_ choice: Choice) {
    model.activate(choice, source: source, coordinator: coordinator)
  }

  private var input: some View {
    HStack(spacing: Tokens.V1.Space.sm) {
      Image(systemName: "magnifyingglass").font(Tokens.V1.Text.title.font.weight(.regular))
        .accessibilityHidden(true)
      LocalFindField(
        focus: focus, text: model.query, selection: model.selectedLabel,
        change: change, step: { direction in
          model.move(direction)
          if let row = model.selection { position.scrollTo(id: row) }
        }, submit: {
          if let row = model.selection { activate(row) }
        }, dismiss: { coordinator.isLocalFindPresented = false })
      if !model.query.isEmpty {
        Button { change("") } label: { Image(systemName: "xmark.circle.fill") }
          .buttonStyle(.v1Icon.height(Tokens.V1.Size.controlSm))
          .accessibilityLabel("清空查找")
          .runtimeAccessibilityIdentifier("local-find.clear")
      }
      Text("本机").font(Tokens.V1.Text.meta.font).fixedSize()
    }
    .foregroundStyle(Tokens.V1.Color.quietInk)
    .padding(.horizontal, Tokens.V1.Space.md)
    .frame(height: Tokens.V1.Size.findInputHeight)
  }

  private var results: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        if model.empty && !model.scanning {
          VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
            Text(model.hasFailures ? "能读到的内容里没有「\(model.term)」" : "没有找到「\(model.term)」")
              .font(Tokens.V1.Text.heading.font).lineLimit(2)
            if !model.hasFailures { hint("会名、原话和待办里都没有。") }
          }
          .padding(Tokens.V1.Space.md)
          .runtimeAccessibilityIdentifier("local-find.empty")
        }
        meetings
        quotes
        todos
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, Tokens.V1.Space.xs)
      .padding(.bottom, Tokens.V1.Space.xs)
      .scrollTargetLayout()
      .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
    }
    .rememberedScrollOffset(
      Binding(get: { model.offset }, set: { model.offset = $0 }),
      position: $position, versionedDocument: true)
    .scrollBounceBehavior(.basedOnSize)
    .frame(height: min(maxListHeight, listHeight == 0 ? Tokens.V1.Size.findInputHeight : listHeight))
    .overlay(alignment: .top) {
      Rectangle().fill(Tokens.V1.Color.rule).frame(height: Tokens.V1.Size.controlRuleWidth)
        .allowsHitTesting(false)
    }
    .runtimeAccessibilityIdentifier("local-find.results")
  }

  @ViewBuilder private var meetings: some View {
    if !model.meetings.isEmpty {
      heading("会议", count: model.meetings.count)
      entries(model.visibleMeetings, group: "meeting")
      if model.moreMeetings > 0 {
        link("再显示 \(model.moreMeetings) 场", .expandMeetings, id: "more-meetings")
      }
    }
    if model.meetingsFailed {
      failure("无法读取会议，请确认存放会议的磁盘已连接。", section: .meetings)
    }
  }

  private var allQuotes: some View {
    link("在会议库查看全部 \(model.quoteCount) 条", .allQuotes, id: "all-quotes")
  }

  @ViewBuilder private var quotes: some View {
    let visible = !model.quotes.isEmpty || model.searchingQuotes || !model.failedQuotes.isEmpty
    // 扫描时已移到待办，首条原话还没来。就地替换进度，不再在目标上方插入一行。
    let inlineLink = model.showsQuoteLinkInHeader
    if visible || hoveringTodos {
      heading("原话", count: model.quoteCount, scanning: !inlineLink && model.searchingQuotes) {
        if inlineLink { allQuotes.fixedSize(horizontal: true, vertical: false) }
        if !model.failedQuotes.isEmpty {
          failure("\(model.failedQuotes.count) 场没读到", section: .quotes)
        }
      }
      .opacity(visible ? 1 : 0)
      .accessibilityHidden(!visible)
      entries(model.visibleQuotes, group: "quote")
      if model.quoteCount > 0 && !inlineLink { allQuotes }
    }
  }

  @ViewBuilder private var todos: some View {
    if !model.todos.isEmpty {
      VStack(alignment: .leading, spacing: 0) {
        heading("待办", count: model.todos.count)
        entries(model.visibleTodos, group: "todo")
        if model.todos.count > model.visibleTodos.count {
          link("在待办查看全部 \(model.todos.count) 条", .allTodos, id: "all-todos")
        }
      }
      .onHover { inside in
        if inside && model.searchingQuotes {
          hoveringTodos = true
          model.holdRows()
        } else if !inside {
          hoveringTodos = false
        }
      }
    }
    if model.todosFailed { failure("无法读取待办。", section: .todos) }
  }

  private func heading<Actions: View>(
    _ title: String, count: Int, scanning: Bool = false, @ViewBuilder actions: () -> Actions = { EmptyView() }
  ) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 0) {
      HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
        Text(title).font(Tokens.V1.Text.strong.font).foregroundStyle(Tokens.V1.Color.ink2)
        if count > 0 { hint(String(count)).monospacedDigit() }
        if scanning {
          hint("正在搜索原话…")
            .runtimeAccessibilityIdentifier("local-find.scanning")
        }
      }
      .fixedSize()
      .accessibilityElement(children: .combine)
      .accessibilityAddTraits(.isHeader)
      .padding(.horizontal, Tokens.V1.Space.md)
      .padding(.vertical, Tokens.V1.Space.xs)
      actions()
    }
    // 搜索提示换成同行操作时，字形的升部与降部略有不同，行高保持不变。
    .frame(minHeight: Tokens.V1.Size.controlLg)
  }

  private func hint(_ text: String) -> some View {
    Text(text).font(Tokens.V1.Text.meta.font).foregroundStyle(Tokens.V1.Color.quietInk)
  }

  private func entries(_ items: [LocalFindHit], group: String) -> some View {
    ForEach(Array(items.enumerated()), id: \.element.id) { index, hit in
      button(.hit(hit.id)) {
        LocalFindResult(hit: hit, term: model.term, recording: recording, selected: model.selection == .hit(hit.id))
      }
      .runtimeAccessibilityIdentifier("local-find.\(group).\(index)")
    }
  }

  private func link(_ title: String, _ choice: Choice, id: String) -> some View {
    button(choice) {
      Text(title).font(Tokens.V1.Text.label.font).foregroundStyle(Tokens.V1.Color.accent)
    }
    .runtimeAccessibilityIdentifier("local-find.\(id)")
  }

  private func failure(_ text: String, section: LocalFindSection) -> some View {
    button(.retry(section)) {
      HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
        Text(text).font(Tokens.V1.Text.meta.font).foregroundStyle(Tokens.V1.Color.warn)
          .lineLimit(section == .quotes ? 1 : nil)
          .help(text)
        Text("重试").font(Tokens.V1.Text.strong.font).foregroundStyle(Tokens.V1.Color.accent).fixedSize()
      }
    }
    .disabled(model.scanning)
    .runtimeAccessibilityIdentifier("local-find.retry.\(section)")
  }

  private func button<Content: View>(_ choice: Choice, @ViewBuilder content: () -> Content) -> some View {
    let selected = model.selection == choice
    let inHeader = choice == .retry(.quotes) || (choice == .allQuotes && model.showsQuoteLinkInHeader)
    return Button { activate(choice) } label: {
      HStack(spacing: inHeader ? Tokens.V1.Space.s2xs : Tokens.V1.Space.sm) {
        VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
          content()
          if let issue = model.issue, issue.choice == choice {
            Text(issue.text).font(Tokens.V1.Text.meta.font).foregroundStyle(Tokens.V1.Color.warn)
              .runtimeAccessibilityIdentifier("local-find.issue")
          }
        }.frame(maxWidth: .infinity, alignment: .leading)
        Image(systemName: "return").font(Tokens.V1.Text.meta.font)
          .foregroundStyle(Tokens.V1.Color.quietInk).opacity(selected ? 1 : 0)
          .accessibilityHidden(true)
      }
      .multilineTextAlignment(.leading)
      .padding(.horizontal, inHeader ? Tokens.V1.Space.s2xs : Tokens.V1.Space.md)
      .padding(.vertical, Tokens.V1.Space.xs)
      .contentShape(Rectangle())
    }
    .buttonStyle(FindRowStyle(selected: selected))
    .accessibilityAddTraits(selected ? .isSelected : [])
    .id(choice)
  }
}

private struct FindRowStyle: ButtonStyle {
  let selected: Bool
  @State private var hovered = false

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .background {
        RoundedRectangle(cornerRadius: Tokens.V1.Radius.sm)
          .fill(selected ? Tokens.V1.Color.fieldTint : hovered ? Tokens.V1.Color.rowHover : .clear)
      }
      .overlay(alignment: .leading) {
        if selected {
          Capsule().fill(Tokens.V1.Color.accent)
            .frame(width: Tokens.V1.Size.selectionEdge)
            .padding(.vertical, Tokens.V1.Space.xs)
        }
      }
      .onHover { hovered = $0 }
      .opacity(configuration.isPressed ? Tokens.V1.Feedback.pressedOpacity : 1)
  }
}
