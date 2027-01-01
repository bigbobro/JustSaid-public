import SwiftUI

struct TodoSidebarView: View {
  @ObservedObject var model: TodoPageModel
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      // 标题行钉在窗口顶带里，不跟着下面滚。
      V1SecondaryPanelHeader(title: "智能视图", titleIdentifier: "todos.sidebar.heading") {
        Button {
          model.sidebarVisible = false
        } label: {
          Image(systemName: "sidebar.left")
        }
        .buttonStyle(.v1Icon.height(Tokens.V1.Size.controlSm))
        .help("收起智能视图").accessibilityLabel("收起智能视图")
        .runtimeAccessibilityIdentifier("todos.sidebar.toggle")
      }
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          ForEach(TodoScope.allCases) { scope in
            navigation(
              scope.title, symbol: symbol(scope), count: model.count(in: scope),
              warnsCount: scope == .pending || scope == .overdue,
              selected: !model.isSearching && !model.isShowingRecycleBin && model.selectedClient == nil && model.scope == scope
            ) {
              model.chooseScope(scope)
            }
            .runtimeAccessibilityIdentifier("todos.scope.\(scope.rawValue)")
          }
          // 一个客户都没有时组名也不画：只剩一个标题等于一块空栏（README「第二面板」）。
          if !model.clients.isEmpty {
            HStack(spacing: Tokens.V1.Space.xs) {
              Text("客户").font(Tokens.V1.Text.strong.font).foregroundStyle(Tokens.V1.Color.quietInk)
              Spacer()
              if model.selectedClient != nil {
                Button("全部") { model.chooseClient(nil) }
                  .buttonStyle(.v1Quiet.height(Tokens.V1.Size.controlSm))
                  .runtimeAccessibilityIdentifier("todos.client.clear")
              }
            }
            .padding(.horizontal, Tokens.V1.Space.xs)
            .padding(.top, Tokens.V1.Space.lg)
            .padding(.bottom, Tokens.V1.Space.xs)
          }
          ForEach(model.clients, id: \.self) { client in
            VStack(alignment: .leading, spacing: 0) {
              HStack(spacing: 0) {
                let expanded = model.expandedClients.contains(client)
                Button {
                  V1Disclosure.change(expanding: !expanded, reduceMotion: reduceMotion) {
                    if !model.expandedClients.insert(client).inserted {
                      model.expandedClients.remove(client)
                    }
                  }
                } label: {
                  V1Disclosure.chevron(isExpanded: expanded)
                }
                .buttonStyle(.v1Icon.height(Tokens.V1.Size.controlSm))
                .accessibilityLabel("展开或收起\(client)")
                .runtimeAccessibilityIdentifier("todos.client.expand.\(client)")
                navigation(
                  client, symbol: nil, count: model.clientCount(client),
                  selected: !model.isSearching && model.selectedClient == client
                    && model.selectedProject == nil,
                  drawsSurface: false
                ) {
                  model.chooseClient(client)
                }
                .help(client)
                .runtimeAccessibilityIdentifier("todos.client.\(client)")
              }
              .modifier(
                V1SecondaryPanelRowSurface(
                  selected: !model.isSearching && model.selectedClient == client
                    && model.selectedProject == nil))
              if model.expandedClients.contains(client) {
                ForEach(model.projects(for: client), id: \.self) { project in
                  navigation(
                    project, symbol: nil, count: model.clientCount(client, project: project),
                    selected: !model.isSearching && model.selectedClient == client
                      && model.selectedProject == project
                  ) {
                    model.chooseClient(client, project: project)
                  }
                  .help(project)
                  .padding(.leading, Tokens.V1.Size.control)
                  .runtimeAccessibilityIdentifier("todos.project.\(client).\(project)")
                }
                .transition(V1Disclosure.transition)
              }
            }
          }
        }
      }
      if !model.removedItems.isEmpty {
        navigation(
          "回收箱", symbol: "trash", count: model.removedItems.count,
          selected: model.isShowingRecycleBin
        ) { model.showRemoved() }
        .padding(.top, Tokens.V1.Space.md)
        .runtimeAccessibilityIdentifier("todos.trash")
      }
    }
    .padding(.horizontal, Tokens.V1.Space.xs)
    .padding(.bottom, Tokens.V1.Space.md)
    .modifier(V1SecondaryPanelSurface())
    .runtimeAccessibilityIdentifier("todos.sidebar")
  }

  private func navigation(
    _ title: String, symbol: String?, count: Int, warnsCount: Bool = false, selected: Bool,
    drawsSurface: Bool = true,
    action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      HStack(spacing: Tokens.V1.Space.xs) {
        if let symbol { Image(systemName: symbol).frame(width: Tokens.V1.Size.railIcon) }
        Text(title).lineLimit(1)
        Spacer(minLength: Tokens.V1.Space.s2xs)
        // 计数为 0 不画；待补全、逾期有数时用提醒色（ui-polish C-19）。
        if count > 0 {
          Text("\(count)").monospacedDigit().font(Tokens.V1.Text.meta.font)
            .foregroundStyle(warnsCount ? AnyShapeStyle(Tokens.V1.Color.warn) : AnyShapeStyle(.foreground))
        }
      }
    }
    .buttonStyle(V1SecondaryPanelRowStyle(selected: selected, drawsSurface: drawsSurface))
    .accessibilityLabel("\(title)，\(count) 条")
    .accessibilityAddTraits(selected ? [.isSelected] : [])
  }

  private func symbol(_ scope: TodoScope) -> String {
    switch scope {
    case .open: "line.3.horizontal"
    case .pending: "questionmark.circle"
    case .today: "clock"
    case .overdue: "exclamationmark.circle"
    case .pinned: "pin"
    case .done: "checkmark.circle"
    }
  }
}
