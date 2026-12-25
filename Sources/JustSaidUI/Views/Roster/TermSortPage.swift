import JustSaidCore
import SwiftUI

/// 同一份名单用于显示、同名判断和最终提交。确认期间名单有变化，由 Core 拒绝旧选择。
struct TermSortDraft {
  let lines: [String]
  let roster: Roster
  let owners: [TermOwner]
  let focus: String?
  var moves: [String: TermMove] = [:]
  var confirming: TermMove?
  var unresolved: Set<String> = []

  var canSubmit: Bool { !moves.isEmpty && unresolved.isEmpty }

  func matches(_ line: String, kind: TermKind) -> [TermOwner] {
    guard let entry = DictionaryEntry.parse(line) else { return [] }
    let forms = Set(entry.allSpokenForms)
    return owners.filter { owner in
      guard owner.termPage == kind, let details = roster.details(owner), !details.name.isEmpty else { return false }
      return forms.contains(details.name) || !forms.isDisjoint(with: details.aliases)
    }
  }

  mutating func choose(_ kind: TermKind, for line: String) {
    guard moves[line]?.kind != kind else { return }
    unresolved.remove(line)
    guard kind != .term else {
      moves[line] = nil
      return
    }
    let owners = matches(line, kind: kind)
    if owners.count > 1 { unresolved.insert(line) }
    moves[line] = TermMove(line: line, kind: kind, owner: owners.count == 1 ? owners.first : nil)
  }

  mutating func select(_ owner: TermOwner?, for move: TermMove) {
    unresolved.remove(move.line)
    moves[move.line] = TermMove(line: move.line, kind: move.kind, owner: owner)
  }
}

extension TermOwner {
  var termPage: TermKind {
    switch self {
    case .person: .person
    case .tag(.client): .client
    case .tag(.project): .project
    }
  }

  /// 同名的人用客户、叫法和加入时间区分。同名项目要知道属于哪个客户。
  func qualifier(in roster: Roster) -> String {
    switch self {
    case .person(let id):
      guard let person = roster.person(id) else { return "" }
      if id == roster.me.id { return "我" }
      let details = [person.client].compactMap { $0 } + person.aliases
      return details.isEmpty
        ? RosterRow.joined(person, among: roster.people.filter { $0.name == person.name })
        : details.joined(separator: "、")
    case .tag(.project(_, let client)): return client ?? "未标注客户"
    case .tag(.client): return ""
    }
  }
}

struct TermSortPage: View {
  @ObservedObject var model: DictionaryPaneModel
  let draft: TermSortDraft
  @State private var discarding = false

  var body: some View {
    VStack(alignment: .leading, spacing: .zero) {
      WorkspaceFirstRow {
        Button(action: back) { Image(systemName: "chevron.left") }
          .buttonStyle(.plain)
          .accessibilityLabel("返回术语")
          .runtimeAccessibilityIdentifier("settings.dictionary.sort.back")
        Text("逐条分").font(Tokens.V1.Text.title.font)
        V1CountText("\(draft.lines.count) 个词")
      } trailing: {
        if !draft.unresolved.isEmpty {
          Text("还有 \(draft.unresolved.count) 个没选和哪一条合成。")
            .font(Tokens.V1.Text.meta.font)
            .foregroundStyle(Tokens.V1.Color.ink3)
        }
        Button("取消", action: back)
          .buttonStyle(.v1Outline)
          .runtimeAccessibilityIdentifier("settings.dictionary.sort.cancel")
        Button("移走 \(draft.moves.count) 个", action: model.submitMoves)
          .buttonStyle(.v1Primary)
          .disabled(!draft.canSubmit || !model.canEdit)
          .runtimeAccessibilityIdentifier("settings.dictionary.sort.submit")
      }
      Text("是人名、公司名或项目名的，选一下分到哪里。没选的留在术语，不影响使用。移走以后，照样帮它写对。")
        .font(Tokens.V1.Text.meta.font)
        .foregroundStyle(Tokens.V1.Color.ink3)
        .padding(.horizontal, Tokens.V1.Size.pagePad)
        .padding(.top, Tokens.V1.Space.xs)
        .padding(.bottom, Tokens.V1.Space.md)
      if let error = model.readErrorMessage ?? model.writeErrorMessage {
        NoticeShell(level: .warn, systemImage: "exclamationmark.triangle.fill", text: error) {
          Button("返回术语", action: back).buttonStyle(.v1Quiet)
        }.padding(.horizontal, Tokens.V1.Size.pagePad)
      }
      ScrollViewReader { reader in
        ScrollView {
          LazyVStack(spacing: .zero) {
            ForEach(draft.lines, id: \.self) { line in
              row(line).id(line)
            }
          }
          .padding(.horizontal, Tokens.V1.Size.pagePad)
        }
        .onAppear {
          if let focus = draft.focus { reader.scrollTo(focus, anchor: .center) }
        }
      }
      .disabled(!model.canEdit)
    }
    .foregroundStyle(Tokens.V1.Color.ink)
    .runtimeAccessibilityIdentifier("settings.dictionary.sort.page")
    .runtimeAccessibilityIdentifier(
      discarding ? "settings.dictionary.sort.discard.pending" : "settings.dictionary.sort.discard.closed")
    .exitsPage(perform: back)
    .confirmationDialog("放弃这次分类？", isPresented: $discarding, titleVisibility: .visible) {
      Button("放弃分类", role: .destructive) { model.discardSort() }
      Button("继续分", role: .cancel) {}
        .keyboardShortcut(.defaultAction)
    } message: {
      Text("返回后，选过的 \(draft.moves.count) 个词仍留在术语。")
    }
    .escapeDismissesDialog($discarding)
    .modifier(TermMergeDialogs(model: model))
  }

  private func back() {
    guard !model.isLoading else { return }
    if draft.moves.isEmpty { model.discardSort() } else { discarding = true }
  }

  private func row(_ line: String) -> some View {
    let entry = DictionaryEntry.parse(line)
    let name = entry?.canonical ?? line
    let selection = Binding(
      get: { draft.moves[line]?.kind ?? .term },
      set: { model.choose($0, for: line) })
    return HStack(spacing: Tokens.V1.Space.sm) {
      VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
        HStack(spacing: Tokens.V1.Space.s2xs) {
          Text(name).font(Tokens.V1.Text.body.font.weight(.medium))
          if let aliases = entry?.appellations, !aliases.isEmpty {
            Text("= \(aliases.joined(separator: "、"))")
              .font(Tokens.V1.Text.meta.font)
              .foregroundStyle(Tokens.V1.Color.ink3)
              .layoutPriority(-1)
          }
        }
        .lineLimit(1)
        .help(line)
        if let move = draft.moves[line] {
          matchingOwners(move, name: name)
        }
      }
      Spacer(minLength: .zero)
      V1SegmentedPicker(
        "「\(name)」移到", selection: selection,
        options: [.init(.person, "人"), .init(.client, "客户"), .init(.project, "项目"), .init(.term, "留在术语")],
        optionIdentifier: { "settings.dictionary.sort.\(line).\($0.rawValue)" }
      )
      .fixedSize()
    }
    .padding(.horizontal, Tokens.V1.Space.sm)
    .padding(.vertical, Tokens.V1.Space.xs)
    .frame(minHeight: Tokens.V1.Size.barHeight)
    .overlay(alignment: .bottom) {
      Rectangle().fill(Tokens.V1.Color.rule).frame(height: Tokens.V1.Size.controlRuleWidth)
    }
  }

  @ViewBuilder
  private func matchingOwners(_ move: TermMove, name: String) -> some View {
    let owners = draft.matches(move.line, kind: move.kind)
    if !owners.isEmpty {
      HStack(spacing: Tokens.V1.Space.xs) {
        if let owner = move.owner, let details = draft.roster.details(owner) {
          Text("和名册里的「\(details.name)」合成一条")
          if owners.count > 1 { Text(owner.qualifier(in: draft.roster)) }
        } else if !draft.unresolved.contains(move.line) {
          Text("另建一条「\(name)」")
        }
        if owners.count > 1 {
          Menu(draft.unresolved.contains(move.line) ? "选和哪一条合成" : "改为合成") {
            ForEach(owners, id: \.self) { owner in
              let title = draft.roster.details(owner)?.name ?? name
              Button("\(title) · \(owner.qualifier(in: draft.roster))") {
                model.sortDraft?.select(owner, for: move)
              }
            }
          }
          .menuStyle(.borderlessButton)
          .fixedSize()
          .runtimeAccessibilityIdentifier("settings.dictionary.sort.pick.\(move.line)")
        } else if move.owner == nil {
          Button("改为合成") { model.sortDraft?.select(owners[0], for: move) }
            .foregroundStyle(Tokens.V1.Color.accent)
            .runtimeAccessibilityIdentifier("settings.dictionary.sort.merge.\(move.line)")
        }
        if move.owner != nil || draft.unresolved.contains(move.line) {
          Button("另建一条") { model.sortDraft?.select(nil, for: move) }
            .foregroundStyle(Tokens.V1.Color.accent)
            .runtimeAccessibilityIdentifier("settings.dictionary.sort.new.\(move.line)")
        }
      }
      .font(Tokens.V1.Text.meta.font)
      .foregroundStyle(Tokens.V1.Color.ink3)
      .buttonStyle(.plain)
    }
  }
}

/// 同名只需选发或不发。两边写法不同才需要一张选名字的表单。
private struct TermMergeDialogs: ViewModifier {
  @ObservedObject var model: DictionaryPaneModel

  private var prompt: TermMergePrompt? {
    guard let draft = model.sortDraft, let move = draft.confirming else { return nil }
    return TermMergePrompt(move: move, roster: draft.roster)
  }

  func body(content: Content) -> some View {
    content.sheet(isPresented: Binding(
      get: { prompt != nil },
      set: { if !$0, prompt != nil { model.decide(nil) } }
    )) {
      if let prompt {
        RosterMergeSheet(
          first: prompt.first, second: prompt.second, additionalNames: prompt.consent.additionalNames,
          identifier: "settings.dictionary.merge", cancel: { model.decide(nil) },
          merge: { useFirst, off in
            model.decide(TermDecision(useDictionaryName: useFirst, enabled: !off, consent: prompt.consent))
          }
        ) { EmptyView() }
        .id(prompt.first)
        .interactiveDismissDisabled()
      }
    }
  }
}

private struct TermMergePrompt {
  let first: String
  let second: String
  let consent: RosterMergeConsent

  init?(move: TermMove, roster: Roster) {
    guard let entry = DictionaryEntry.parse(move.line), let owner = move.owner,
      let details = roster.details(owner), let consent = move.mergeConsent(in: roster) else { return nil }
    first = entry.canonical
    second = details.name
    self.consent = consent
  }
}
