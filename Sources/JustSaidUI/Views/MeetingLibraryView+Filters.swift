import JustSaidCore
import SwiftUI

extension MeetingLibraryView {
  /// 标题行钉在窗口顶带里，下面的条件自己滚动。
  var libraryFilterPanel: some View {
    VStack(spacing: 0) {
      V1SecondaryPanelHeader(title: "筛选") {
        if hasPanelFilters {
          // 栏宽 216，带内边距的按钮会把「筛选」挤成两行。
          Button("清除筛选") { clearLibraryFilters() }
            .buttonStyle(.textAction)
            .font(Tokens.V1.Text.label.font)
            .foregroundStyle(Tokens.V1.Color.ink2)
            .fixedSize()
            .runtimeAccessibilityIdentifier("library.filters.clear")
        }
        Button {
          showsFilterPanel = false
        } label: {
          Image(systemName: "sidebar.left")
        }
        .buttonStyle(.v1Icon.height(Tokens.V1.Size.controlSm))
        .help("收起筛选").accessibilityLabel("收起筛选")
        .runtimeAccessibilityIdentifier("library.filters.collapse")
      }
      .padding(.horizontal, Tokens.V1.Space.sm)
      if model.meetings.isEmpty { Spacer(minLength: 0) } else { libraryFilterSections }
    }
    .modifier(V1SecondaryPanelSurface())
    .runtimeAccessibilityIdentifier("library.filters.panel")
  }

  /// 收起后的入口，在首行最右端。图标加名字，免得和轨底同样图形的侧栏开关混淆。
  var libraryFilterButton: some View {
    Button { showsFilterPanel = true } label: { Label("筛选", systemImage: "sidebar.left") }
      .buttonStyle(.v1Quiet)
      .fixedSize()
      // 没有框，让出自带的内距，字的右缘和列表对齐。
      .padding(.trailing, -Tokens.V1.Space.sm)
      .help("展开筛选")
      .runtimeAccessibilityIdentifier("library.toolbar.filter")
  }

  private var libraryFilterSections: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        filterSectionTitle("状态")
        ForEach(LibraryQueueFilter.allCases.filter { $0 != .all }, id: \.rawValue) { lane in
          filterCheckRow(
            lane.title,
            count: model.queueCount(for: lane),
            isOn: Binding(
              get: { model.queueFilter == lane },
              set: { model.queueFilter = $0 ? lane : .all })
          )
          .runtimeAccessibilityIdentifier("library.queue.lane.\(lane.rawValue)")
        }
        // 客户与项目是两个维度(owner 2026-09-20),分成两组,不再挤在一个标题下。
        // 空库时两组没有任何行，组名也不画：只剩一个标题等于一块空栏。
        if !model.meetings.isEmpty { filterSectionTitle("客户") }
        ForEach(Array(Set(model.meetings.map { $0.client ?? "未标注" })).sorted(), id: \.self) { client in
          filterCheckRow(
            client,
            count: model.meetings.filter { ($0.client ?? "未标注") == client }.count,
            isOn: Binding(
              get: { model.filterSelection.clients.contains(client) },
              set: { selected in
                if selected { model.filterSelection.clients.insert(client) } else {
                  model.filterSelection.clients.remove(client)
                }
              })
          )
          .help(client)
          .runtimeAccessibilityIdentifier("library.filter.client.\(client)")
          .contextMenu { tagRowMenu(MeetingTag.clean(client).map { [.client($0)] } ?? []) }
        }
        if !model.meetings.isEmpty { filterSectionTitle("项目") }
        ForEach(Array(Set(model.meetings.map { $0.project ?? "未标注" })).sorted(), id: \.self) { project in
          filterCheckRow(
            project,
            count: model.meetings.filter { ($0.project ?? "未标注") == project }.count,
            isOn: Binding(
              get: { model.filterSelection.projects.contains(project) },
              set: { selected in
                if selected { model.filterSelection.projects.insert(project) } else {
                  model.filterSelection.projects.remove(project)
                }
              })
          )
          .help(project)
          .runtimeAccessibilityIdentifier("library.filter.project.\(project)")
          .contextMenu { tagRowMenu(projectTags(project)) }
        }
        filterSectionTitle("时间")
        // 设计稿这里是**四格分段**(今天 / 本周 / 本月 / 全部),不是下拉。
        // 下拉把四个选项藏起来,还得点开才知道有什么。
        V1SegmentedPicker(
          "时间", selection: $model.filterSelection.period,
          options: [.init("今天", "今天"), .init("本周", "本周"),
                    .init("本月", "本月"), .init("全部", "全部")],
          fills: true
        )
        .padding(.horizontal, Tokens.V1.Space.s2xs)
        .runtimeAccessibilityIdentifier("library.filters.period")
        filterSectionTitle("来源")
        filterCheckRow(
          "本机录制",
          count: model.meetings.filter { !$0.isImportedRecording }.count,
          isOn: Binding(
            get: { model.filterSelection.source == false },
            set: { model.filterSelection.source = $0 ? false : nil })
        )
        filterCheckRow(
          "导入录音",
          count: model.meetings.filter { $0.isImportedRecording }.count,
          isOn: Binding(
            get: { model.filterSelection.source == true },
            set: { model.filterSelection.source = $0 ? true : nil })
        )
      }
      .padding(.horizontal, Tokens.V1.Space.sm)
      .padding(.bottom, Tokens.V1.Space.md)
    }
  }

  /// 「未标注」一行没有名字可改，不给菜单。
  @ViewBuilder
  private func tagRowMenu(_ tags: [MeetingTag]) -> some View {
    if let tagRename, let name = tags.first?.name, name != MeetingTagRenameText.untagged {
      let directory = todoPage?.tagDirectory ?? model.tagDirectory
      MeetingTagRowMenu(session: tagRename, tags: tags) { tag in
        switch tag {
        case .client: directory.recordedClients().filter { $0 != tag.name }
        case .project(_, let client): directory.recordedProjects(client: client).filter { $0 != tag.name }
        }
      }
    }
  }

  /// 左栏这一行「项目」来自哪几个客户，没填客户的排最后。
  private func projectTags(_ project: String) -> [MeetingTag] {
    guard let name = MeetingTag.clean(project) else { return [] }
    let owners = Set(model.meetings.filter { $0.project == project }.map { MeetingTag.clean($0.client) })
    return owners.sorted { ($0 == nil ? 1 : 0, $0 ?? "") < ($1 == nil ? 1 : 0, $1 ?? "") }
      .map { .project(name, client: $0) }
  }

  /// 组名与数量用同一档辅助文字。
  private func filterSectionTitle(_ text: String) -> some View {
    Text(text)
      .font(Tokens.V1.Text.meta.font)
      .foregroundStyle(Tokens.V1.Color.ink3)
      .padding(.top, Tokens.V1.Space.md)
      .padding(.bottom, Tokens.V1.Space.s2xs)
      .padding(.horizontal, Tokens.V1.Space.xs)
      .frame(maxWidth: .infinity, alignment: .leading)
  }

  /// 筛选行,对应设计系统 `.fl` + `.check`:14 见方的方框,选中时填 accent 墨绿并出对勾,
  /// 计数右对齐等宽。系统的 `.checkbox` 样式用的是系统强调色(本机是蓝),与 V1 不符。
  private func filterCheckRow(_ title: String, count: Int, isOn: Binding<Bool>) -> some View {
    // 零计数的条件选了也没结果:灰掉并禁用,不让人白点一次(owner 2026-09-20)。
    // 不直接隐藏,因为「现在是 0」本身是有用的信息(比如「精转失败 0」= 没有失败的)。
    let isEmpty = count == 0 && !isOn.wrappedValue
    return Button {
      isOn.wrappedValue.toggle()
    } label: {
      HStack(spacing: Tokens.V1.Space.xs) {
        V1CheckboxMark(isOn: isOn.wrappedValue)
          .opacity(isEmpty ? Tokens.V1.Feedback.disabledOpacity : 1)
        Group {
          Text(title)
            .lineLimit(1)
          Spacer(minLength: Tokens.V1.Space.xs)
          Text("\(count)")
            .font(Tokens.V1.Text.meta.font)
            .monospacedDigit()
        }
        .modifier(DisabledInk())
      }
    }
    .buttonStyle(V1SecondaryPanelRowStyle(selected: isOn.wrappedValue))
    .disabled(isEmpty)
    .accessibilityAddTraits(isOn.wrappedValue ? [.isSelected] : [])
  }

  /// 面板里有没有生效的条件。「只看这场」不在面板里，它的胶囊在搜索的计数行。
  private var hasPanelFilters: Bool {
    model.filterSelection != LibraryFilterSelection() || model.queueFilter != .all
  }

  /// 面板收起后才出：面板开着时同一条件已经看得到。
  @ViewBuilder
  var libraryFilterChips: some View {
    if !showsFilterPanel, hasPanelFilters {
      HStack(spacing: Tokens.V1.Space.xs) {
        ScrollView(.horizontal) {
          HStack(spacing: Tokens.V1.Space.xs) {
            if model.effectiveQueueFilter != .all {
              filterChip(model.effectiveQueueFilter.title) { model.queueFilter = .all }
            }
            ForEach(model.filterSelection.clients.sorted(), id: \.self) { client in
              filterChip("客户：\(client)") { model.filterSelection.clients.remove(client) }
            }
            ForEach(model.filterSelection.projects.sorted(), id: \.self) { project in
              filterChip("项目：\(project)") { model.filterSelection.projects.remove(project) }
            }
            if model.filterSelection.period != "全部" {
              filterChip("时间：\(model.filterSelection.period)") {
                model.filterSelection.period = "全部"
              }
            }
            if let imported = model.filterSelection.source {
              filterChip(imported ? "导入录音" : "本机录制") { model.filterSelection.source = nil }
            }
          }
        }
        .scrollBounceBehavior(.basedOnSize)
        Button("清除筛选") { clearLibraryFilters() }
          .buttonStyle(.v1Quiet.height(Tokens.V1.Size.controlSm))
          .fixedSize()
          .padding(.trailing, -Tokens.V1.Space.sm)
          .runtimeAccessibilityIdentifier("library.filters.clear")
      }
      .padding(.horizontal, Tokens.V1.Size.pagePad)
      .frame(height: Tokens.V1.Size.chipsRowHeight)
      .runtimeAccessibilityIdentifier("library.filters.chips")
    }
  }

  /// 面板标题行、胶囊行、筛空和搜索结果区的「清除筛选」共用。
  func clearLibraryFilters() {
    model.filterSelection = .init()
    model.queueFilter = .all
    searchMeetingFilter = nil
  }

  func filterChip(_ title: String, clear: @escaping () -> Void) -> some View {
    Button(action: clear) {
      HStack(spacing: Tokens.V1.Space.s2xs) {
        Text(title).lineLimit(1)
        Image(systemName: "xmark")
      }
    }
    .buttonStyle(.v1Quiet.height(Tokens.V1.Size.controlSm))
    .background(Tokens.V1.Color.paper2, in: Capsule())
  }
}
