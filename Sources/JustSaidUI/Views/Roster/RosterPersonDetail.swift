import JustSaidCore
import SwiftUI

/// 名册右边的详情，三页共用的外框：贴边通高，画法同待办的详情。第一行是名字、改名和关闭。
struct RosterDetailPanel<Content: View>: View {
  @Environment(\.workspaceTopHeight) private var topHeight
  let name: String
  var isMe = false
  let canRename: Bool
  var canClose = true
  let onRename: () -> Void
  let onClose: () -> Void
  @ViewBuilder let content: () -> Content

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: topHeight < Tokens.V1.Size.topRegularHeight
        ? Tokens.V1.Space.md : Tokens.V1.Space.lg) {
        header
        content()
      }
      .padding([.horizontal, .bottom], Tokens.V1.Space.lg)
      .padding(.top, (topHeight - Tokens.V1.Size.controlSm) / 2)
      .frame(maxWidth: .infinity, alignment: .leading)
      .blocksWindowDrag()
    }
    .frame(width: Tokens.V1.Size.detailPanelWidth)
    .surfaceBackground(Tokens.V1.Color.warmPaper)
    .overlay(alignment: .leading) {
      Rectangle().fill(Tokens.V1.Color.rule).frame(width: Tokens.V1.Size.controlRuleWidth).allowsHitTesting(false)
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(name.isEmpty ? "我" : name)
    .runtimeAccessibilityIdentifier("roster.detail")
  }

  private var header: some View {
    HStack(alignment: .top, spacing: Tokens.V1.Space.xs) {
      HStack(spacing: Tokens.V1.Space.xs) {
        Text(name.isEmpty ? "还没填你的名字" : name)
          .font(Tokens.V1.Text.chapter.font)
          .foregroundStyle(name.isEmpty ? Tokens.V1.Color.quietInk : Tokens.V1.Color.accent)
          .lineLimit(2).truncationMode(.tail).help(name)
          .accessibilityAddTraits(.isHeader)
        if isMe { RecapTypeTag(label: "我") }
      }
      .frame(minHeight: Tokens.V1.Size.controlSm)
      Button(name.isEmpty ? "填名字" : "改名…", action: onRename)
        .buttonStyle(.v1Quiet.height(Tokens.V1.Size.controlSm).tint(Tokens.V1.Color.accent))
        .fixedSize()
        .disabled(!canRename)
        .runtimeAccessibilityIdentifier("roster.rename")
      Spacer(minLength: 0)
      Button(action: onClose) { Image(systemName: "xmark") }
        .buttonStyle(.v1Icon.height(Tokens.V1.Size.controlSm))
        .disabled(!canClose)
        .help("关闭").accessibilityLabel("关闭")
        .runtimeAccessibilityIdentifier("roster.detail.close")
    }
  }
}

/// 详情里分块的细线、块名和小字。
struct RosterDetailRule: View {
  var body: some View {
    Rectangle().fill(Tokens.V1.Color.matrix).frame(height: Tokens.V1.Size.controlRuleWidth)
  }
}

struct RosterDetailLabel: View {
  let text: String
  var heading = false

  var body: some View {
    Text(text)
      .readingText(heading ? Tokens.V1.Text.strong : Tokens.V1.Text.meta)
      .foregroundStyle(heading ? Tokens.V1.Color.ink : Tokens.V1.Color.quietInk)
      .fixedSize(horizontal: false, vertical: true)
  }
}

/// 一个人的详情。除了改名、忘记和删除，改了就存。
struct RosterPersonDetail: View {
  @Bindable var model: RosterPageModel
  let manager: LocalModelAssetManager
  let isRecording: Bool
  let row: RosterRow

  var body: some View {
    RosterDetailPanel(
      name: row.name, isMe: row.isMe, canRename: model.canEdit, canClose: !model.isReading,
      onRename: { model.beginRename(row) }, onClose: { model.select(nil) }
    ) {
      RosterFailure(model: model, field: .rename)
      if !row.isMe, let person = model.roster.person(row.id) {
        RosterDuplicates(model: model, person: person)
      }
      // 换人时各写各的，忙和读不出时整块停用；声音那块自己管，正在登记的录音不能被它打断。
      VStack(alignment: .leading, spacing: Tokens.V1.Space.lg) {
        aliases
        if !row.isMe { client }
      }
      .disabled(!model.canEdit)
      RosterDetailRule()
      RosterVoiceSection(model: model, manager: manager, isRecording: isRecording, row: row)
        .disabled(model.phase != .ready)
      if !row.isMe {
        RosterDetailRule()
        deletion.disabled(!model.canEdit)
      }
    }
  }

  private var aliases: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      RosterAliasEditor(
        model: model, aliases: row.aliases, onAdd: { await model.addAlias($0, to: row) },
        onRemove: { await model.removeAlias($0, from: row) }, onLeave: { model.select(nil) })
      if row.isMe {
        Button("去点名提醒 ›") { model.showSettings(.nameAlert) }
          .buttonStyle(.textAction).font(Tokens.V1.Text.meta.font.weight(.medium))
          .foregroundStyle(Tokens.V1.Color.accent).fixedSize()
          .runtimeAccessibilityIdentifier("roster.to-name-alerts")
      }
    }
  }

  // MARK: 客户、删除

  private var client: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      RosterDetailLabel(text: "客户", heading: true)
      V1ComboBox(
        label: "客户", value: row.client ?? "", suggestions: model.todos.tagDirectory.clients,
        aliases: model.todos.tagDirectory.clientAliases, identifier: "roster.client"
      ) { value in Task { await model.setClient(value, of: row) } }
      RosterFailure(model: model, field: .client)
    }
  }

  private var deletion: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      Button("从名册删除…") { model.deletion = row }
        .buttonStyle(.v1DestructiveText)
        .disabled(model.voicesDamaged)
        // 没有框的字和上面各块左缘对齐。
        .padding(.leading, -Tokens.V1.Space.sm)
        .runtimeAccessibilityIdentifier("roster.delete")
      if model.voicesDamaged {
        RosterDetailLabel(text: "声音档案坏了，现在删不了人。先点上面的「全部清空后重新登记」，清掉所有记住的声音，再回来删。")
      }
      RosterFailure(model: model, field: .person)
    }
  }
}

/// 「别的叫法」：带 × 的小块，加一个输入框，回车加一个。
struct RosterAliasEditor: View {
  let model: RosterPageModel
  let aliases: [String]
  /// 存上了返回 true，框才清空。
  let onAdd: (String) async -> Bool
  let onRemove: (String) async -> Void
  let onLeave: () -> Void
  @State private var draft = ""

  var body: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      RosterDetailLabel(text: "别的叫法", heading: true)
      if !aliases.isEmpty {
        RosterAliasFlow { ForEach(aliases, id: \.self, content: chip) }
      }
      V1TextField(placeholder: "加一个叫法", text: $draft, identifier: "roster.alias.field")
        .onSubmit {
          Task { if await onAdd(draft) { draft = "" } }
        }
        .onFieldEscape { if draft.isEmpty { onLeave() } else { draft = "" } }
      RosterFailure(model: model, field: .alias)
    }
  }

  private func chip(_ alias: String) -> some View {
    HStack(spacing: Tokens.V1.Space.s2xs) {
      Text(alias)
        .font(Tokens.V1.Text.label.font).foregroundStyle(Tokens.V1.Color.ink2)
        .lineLimit(1).truncationMode(.tail).help(alias)
      Button { Task { await onRemove(alias) } } label: {
        Image(systemName: "xmark").font(Tokens.V1.Text.micro.font)
      }
      .buttonStyle(.v1Icon.height(Tokens.V1.Size.controlSm))
      .help("去掉这个叫法").accessibilityLabel("去掉叫法「\(alias)」")
      .runtimeAccessibilityIdentifier("roster.alias.remove.\(alias)")
    }
    .padding(.leading, Tokens.V1.Space.sm)
    .padding(.trailing, Tokens.V1.Space.s2xs)
    .frame(height: Tokens.V1.Size.control)
    .background(Tokens.V1.Color.paper, in: RoundedRectangle(cornerRadius: Tokens.V1.Radius.sm))
    .overlay {
      RoundedRectangle(cornerRadius: Tokens.V1.Radius.sm)
        .strokeBorder(Tokens.V1.Color.matrix, lineWidth: Tokens.V1.Size.controlRuleWidth)
        .allowsHitTesting(false)
    }
    .runtimeAccessibilityIdentifier("roster.alias.\(alias)")
  }
}

/// 没存上的原因，写在动了的那一块下面。
struct RosterFailure: View {
  let model: RosterPageModel
  let field: RosterPageModel.Field

  var body: some View {
    if model.pendingRecovery, model.blockedField == field {
      MergeRecoveryNotice(identifier: "roster.action", retrying: model.retrying,
        failed: model.retryFailed, retry: model.retryRecovery)
    } else if let failure = model.failure, failure.field == field {
      Text(failure.text)
        .font(Tokens.V1.Text.meta.font).foregroundStyle(Tokens.V1.Color.warn)
        .fixedSize(horizontal: false, vertical: true)
        .runtimeAccessibilityIdentifier("roster.failure", probeLabel: failure.text)
    }
  }
}

/// 叫法按字宽换行，长的在一行里截断。
private struct RosterAliasFlow: Layout {
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    arrange(subviews, width: proposal.width ?? .infinity).size
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    for (subview, frame) in zip(subviews, arrange(subviews, width: bounds.width).frames) {
      subview.place(
        at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), anchor: .topLeading,
        proposal: ProposedViewSize(frame.size))
    }
  }

  private func arrange(_ subviews: Subviews, width: CGFloat) -> (size: CGSize, frames: [CGRect]) {
    let gap = Tokens.V1.Space.xs
    var origin = CGPoint.zero, rowHeight: CGFloat = 0, usedWidth: CGFloat = 0
    var frames: [CGRect] = []
    for subview in subviews {
      let ideal = subview.sizeThatFits(.unspecified)
      let size = subview.sizeThatFits(ProposedViewSize(width: min(width, ideal.width), height: ideal.height))
      if origin.x > 0, origin.x + size.width > width {
        origin = CGPoint(x: 0, y: origin.y + rowHeight + gap)
        rowHeight = 0
      }
      frames.append(CGRect(origin: origin, size: size))
      usedWidth = max(usedWidth, origin.x + size.width)
      rowHeight = max(rowHeight, size.height)
      origin.x += size.width + gap
    }
    return (CGSize(width: usedWidth, height: origin.y + rowHeight), frames)
  }
}
