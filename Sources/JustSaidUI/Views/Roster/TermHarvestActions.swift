import JustSaidCore
import SwiftUI

private struct DictionaryHeightKey: EnvironmentKey {
  static let defaultValue: CGFloat = .zero
}

extension EnvironmentValues {
  var dictionaryHeight: CGFloat {
    get { self[DictionaryHeightKey.self] }
    set { self[DictionaryHeightKey.self] = newValue }
  }
}

struct TermHarvestActions: View {
  @Environment(\.dictionaryHeight) private var height
  @State private var opensBelow = true
  @ObservedObject var model: DictionaryPaneModel
  let item: HarvestBoxItem
  let adopted: String
  @State private var merging = false

  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: Tokens.V1.Space.xs) {
        kinds.fixedSize()
        otherActions
      }
      VStack(alignment: .leading, spacing: .zero) {
        kinds
        otherActions
      }
    }
    .onGeometryChange(for: Bool.self) { [height] geometry in
      let available = height - geometry.frame(in: .named("dictionary.columns")).maxY
      let controls = Tokens.V1.Size.control + Tokens.V1.Space.xs + Tokens.V1.Space.sm * 2
      return available >= Tokens.V1.Size.sideWidth + controls + Tokens.V1.Space.xl
    } action: { opensBelow = $0 }
    .popover(isPresented: $merging, arrowEdge: opensBelow ? .bottom : .leading) {
      TermMergeOptions(roster: model.roster, owners: model.owners, lines: model.words) { target in
        merging = false
        model.harvestAcceptAll([adopted], as: target.kind, into: target.owner, term: target.line)
      }
    }
    .buttonStyle(.plain)
    .font(Tokens.V1.Text.meta.font.weight(.medium))
    .foregroundStyle(Tokens.V1.Color.accent)
    .lineLimit(1)
  }

  private var kinds: some View {
    HStack(spacing: Tokens.V1.Space.s2xs) {
      Text("收成").foregroundStyle(Tokens.V1.Color.quietInk)
      ForEach(TermKind.allCases, id: \.self) { kind in
        let id = kind == .term ? "new" : kind.rawValue
        Button {
          model.harvestAcceptAll([adopted], as: kind)
        } label: {
          Text(kind.rawValue)
            .frame(minWidth: Tokens.V1.Size.control, minHeight: Tokens.V1.Size.controlSm)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("把「\(adopted)」收成\(kind.rawValue)")
        .runtimeAccessibilityIdentifier("settings.dictionary.harvest.\(id).\(item.text)")
      }
    }
  }

  private var otherActions: some View {
    HStack(spacing: Tokens.V1.Space.xs) {
      Button {
        merging = true
      } label: {
        Text("并入已有…").frame(minHeight: Tokens.V1.Size.controlSm).contentShape(Rectangle())
      }
      .fixedSize()
      .disabled(model.words.isEmpty && !model.owners.contains {
        model.roster.details($0)?.name.isEmpty == false
      })
      .accessibilityLabel("把「\(adopted)」并入已有名字或术语")
      .runtimeAccessibilityIdentifier("settings.dictionary.harvest.merge.\(item.text)")
      Spacer(minLength: .zero)
      Button {
        model.harvestIgnore(item.forms)
      } label: {
        Text("忽略").frame(minHeight: Tokens.V1.Size.controlSm).contentShape(Rectangle())
      }
      .fixedSize()
      .foregroundStyle(Tokens.V1.Color.quietInk)
      .help("忽略")
      .accessibilityLabel("忽略「\(adopted)」")
      .runtimeAccessibilityIdentifier("settings.dictionary.harvest.ignore.\(item.text)")
    }
  }
}

/// V1ComboOptions 用显示文字认选项。同名的要分清归属，不能用名字反查第一个人。
private struct TermMergeOptions: View {
  struct Target {
    let kind: TermKind
    let owner: TermOwner?
    let line: String?
    let name: String
    let aliases: [String]
  }

  let roster: Roster
  let owners: [TermOwner]
  let lines: [String]
  let choose: (Target) -> Void

  private var targets: [Target] {
    let records = owners.compactMap { owner -> Target? in
      guard let details = roster.details(owner), !details.name.isEmpty else { return nil }
      return Target(
        kind: owner.termPage, owner: owner, line: nil, name: details.name, aliases: details.aliases)
    }
    return records + lines.compactMap { line in
      guard let entry = DictionaryEntry.parse(line) else { return nil }
      return Target(kind: .term, owner: nil, line: line, name: entry.canonical, aliases: entry.appellations)
    }
  }

  private func options() -> (labels: [String], byLabel: [String: Target]) {
    let all = targets
    let groups = Dictionary(grouping: all, by: \.name)
    var labels: [String] = []
    var byLabel: [String: Target] = [:]
    for target in all {
      var title = target.name
      if (groups[target.name]?.count ?? 0) > 1 {
        let qualifier = target.owner?.qualifier(in: roster) ?? target.aliases.joined(separator: "、")
        title += " · " + (qualifier.isEmpty ? target.kind.rawValue : qualifier)
      }
      var label = title
      var index = 1
      while byLabel[label] != nil {
        index += 1
        label = "\(title)（\(index)）"
      }
      labels.append(label)
      byLabel[label] = target
    }
    return (labels, byLabel)
  }

  var body: some View {
    let choices = options()
    V1ComboOptions(
      label: "名字或叫法", value: "", suggestions: choices.labels,
      details: choices.byLabel.mapValues { $0.kind.rawValue },
      aliases: choices.byLabel.mapValues { [$0.name] + $0.aliases },
      onlyExisting: true, identifier: "settings.dictionary.harvest.target"
    ) { label in
      if let target = choices.byLabel[label] { choose(target) }
    }
  }
}
