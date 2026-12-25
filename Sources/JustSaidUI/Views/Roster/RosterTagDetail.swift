import JustSaidCore
import SwiftUI

/// 一个客户或项目的详情。叫法改了就存；改名、合并、删除会动会议和待办，先问，见 `MeetingTagRenameSession`。
struct RosterTagDetail: View {
  @Bindable var model: RosterPageModel
  let row: RosterTagRow

  private var tag: MeetingTag { row.tag }

  var body: some View {
    RosterDetailPanel(
      name: tag.name, canRename: model.canChangeTags, onRename: { model.tagRename?.beginRename(tag) },
      onClose: { model.selectTag(nil) }
    ) {
      duplicates
      VStack(alignment: .leading, spacing: Tokens.V1.Space.lg) {
        RosterAliasEditor(
          model: model, aliases: row.aliases, onAdd: { await model.addAlias($0, to: row) },
          onRemove: { await model.removeAlias($0, from: row) }, onLeave: { model.selectTag(nil) })
        if !tag.isClient { owner }
      }
      .disabled(!model.canEdit)
      RosterDetailRule()
      RosterSpellingSection(model: model, owner: .tag(tag))
      RosterDetailRule()
      if row.isCounted {
        usage
        RosterDetailRule()
      }
      actions.disabled(!model.canChangeTags)
    }
  }

  // MARK: 可能重复

  @ViewBuilder private var duplicates: some View {
    let others = model.duplicates(of: tag)
    if !others.isEmpty {
      VStack(alignment: .leading, spacing: Tokens.V1.Space.md) {
        ForEach(others, id: \.self) { other in
          RosterDuplicatePrompt(
            question: question(other), identifier: other.name,
            canMerge: model.canChangeTags, canDismiss: model.canEdit,
            merge: { model.tagRename?.beginPairing(tag, with: other) },
            dismiss: { Task { await model.dismissDuplicate(other, of: tag) } })
        }
        RosterFailure(model: model, field: .duplicate)
      }
    }
  }

  private func question(_ other: MeetingTag) -> String {
    let aliases = model.roster.aliases(of: other).map { "「\($0)」" }.joined()
    return "还有一个「\(other.name)」\(aliases.isEmpty ? "" : "，别的叫法是\(aliases)")。是同一个\(tag.isClient ? "客户" : "项目")吗？"
  }

  // MARK: 属于哪个客户

  /// 会议和待办上写着的照它们的来，只有还没用过的能在这里填。
  private var owner: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      RosterDetailLabel(text: "客户")
      if row.isCounted, !row.isUsed, row.trashedTodos == 0 {
        V1ComboBox(
          label: "客户", value: tag.owner ?? "", suggestions: model.todos.tagDirectory.clients,
          aliases: model.todos.tagDirectory.clientAliases, identifier: "roster.client"
        ) { value in Task { await model.setOwner(value, of: row) } }
        RosterFailure(model: model, field: .client)
      } else {
        Text(MeetingTagRenameText.owner(tag))
          .font(Tokens.V1.Text.label.font.weight(.regular))
          .foregroundStyle(tag.owner == nil ? Tokens.V1.Color.ink3 : Tokens.V1.Color.ink)
          .fixedSize(horizontal: false, vertical: true)
          .runtimeAccessibilityIdentifier("roster.project.owner", probeLabel: MeetingTagRenameText.owner(tag))
        RosterDetailLabel(text: "跟着会议和待办上填的走。")
      }
    }
  }

  // MARK: 用在

  private var usage: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      Text("用在").font(Tokens.V1.Text.label.font).foregroundStyle(Tokens.V1.Color.ink)
      HStack(alignment: .firstTextBaseline, spacing: Tokens.V1.Space.xs) {
        Text(row.usageText)
          .runtimeAccessibilityIdentifier("roster.usage", probeLabel: row.usageText)
        if row.meetings > 0 {
          Button("在会议库里看 ›") { model.showMeetings(tag) }
            .buttonStyle(.textAction).foregroundStyle(Tokens.V1.Color.accent).fixedSize()
            .runtimeAccessibilityIdentifier("roster.show-meetings")
        }
      }
      if !row.projects.isEmpty {
        Text("项目：" + row.projects.joined(separator: "、"))
          .runtimeAccessibilityIdentifier("roster.client.projects", probeLabel: row.projects.joined(separator: "、"))
      }
    }
    .font(Tokens.V1.Text.meta.font)
    .foregroundStyle(Tokens.V1.Color.ink2)
    .fixedSize(horizontal: false, vertical: true)
  }

  // MARK: 合并、删除

  private var actions: some View {
    let targets = model.mergeTargets(of: tag)
    return VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      HStack(spacing: Tokens.V1.Space.xs) {
        if !targets.isEmpty {
          Button("合并到…") { model.mergingTag = tag }
            .buttonStyle(.v1Outline)
            .runtimeAccessibilityIdentifier("roster.merge")
            .popover(
              isPresented: Binding(get: { model.mergingTag == tag }, set: { if !$0 { model.mergingTag = nil } }), arrowEdge: .bottom
            ) {
              V1ComboOptions(
                label: tag.isClient ? "客户" : "项目", value: "", suggestions: targets,
                aliases: Dictionary(uniqueKeysWithValues: targets.map { ($0, model.roster.aliases(of: tag.renamed(to: $0))) }),
                onlyExisting: true, identifier: "roster.merge"
              ) { name in
                model.mergingTag = nil
                model.tagRename?.beginMerge(tag, into: name)
              }
            }
        }
        Button("从名册删除…") { model.tagRename?.beginRemoval(tag) }
          .buttonStyle(.v1DestructiveText)
          // 没有框的字和上面各块左缘对齐。
          .padding(.leading, targets.isEmpty ? -Tokens.V1.Space.sm : 0)
          .runtimeAccessibilityIdentifier("roster.delete")
      }
      RosterFailure(model: model, field: .person)
    }
  }
}

/// 「客户」「项目」两页的框：改名和合并就是会议库那两个，删除另有一个。
struct RosterTagDialogs: ViewModifier {
  let model: RosterPageModel

  func body(content: Content) -> some View {
    if let session = model.tagRename {
      content
        .modifier(MeetingTagRenameDialogs(session: session))
        .modifier(MeetingTagPairingDialog(session: session))
        .modifier(
          MeetingTagRemovalDialog(
            session: session, owned: model.owned,
            canMerge: { !model.mergeTargets(of: $0).isEmpty },
            // 确认框收起以后再弹列表，两个不能叠着。
            onMerge: { tag in focusNextTurn { model.mergingTag = tag } }))
    } else {
      content
    }
  }
}
