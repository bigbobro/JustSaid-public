import JustSaidCore
import SwiftUI

private struct OpenChannelKey: EnvironmentKey {
  static let defaultValue: (@MainActor (ProviderChannel) -> Void)? = nil
}

extension EnvironmentValues {
  var openSettingsChannel: (@MainActor (ProviderChannel) -> Void)? {
    get { self[OpenChannelKey.self] }
    set { self[OpenChannelKey.self] = newValue }
  }
}

extension ProviderSettingsStore {
  /// 同名、同一主机的多个连接也必须能区分。序号按配置顺序显示，不改用户命名。
  func connectionTitle(_ channel: ProviderChannel) -> String {
    let peers = configuration.channels.filter { $0.name == channel.name }
    guard peers.count > 1, let index = peers.firstIndex(where: { $0.id == channel.id }) else {
      return channel.name
    }
    return "\(channel.name)（\(index + 1)）"
  }

  /// 问答可跟随慢总结，不属于阻止删除的强引用。
  func displayedUses(of id: String, includingQA: Bool) -> [ProviderSelectionSlot] {
    let order: [ProviderSelectionSlot] = [
      .liveTranscriber, .fastSummary, .slowSummary, .meetingQA, .batchASR, .minutes,
    ]
    return order.filter {
      ($0 != .meetingQA || includingQA) && assignment($0)?.channelID == id
    }
  }

  func follows(_ slot: ProviderSelectionSlot) -> String? {
    if slot == .meetingQA && configuration.meetingQASelection == nil { return "跟随慢总结" }
    if slot == .slowSummary && configuration.slowSummarySelection == nil { return "跟随快总结" }
    return nil
  }

  func assignment(_ slot: ProviderSelectionSlot) -> RoleChannelSelection? {
    if let lane = slot.lane { return selection(for: lane) }
    return selection(for: slot.role)
  }

  func applyChoice(_ value: String, slot: ProviderSelectionSlot, channelID: String,
    resource: Bool) throws
  {
    guard assignment(slot)?.channelID == channelID,
      configuration.channel(id: channelID)?.supportedRoles.contains(slot.role) == true
    else { throw CancellationError() }
    if resource {
      var current = binding(for: .batchASR)
      current.asrResourceID = value
      update(current)
    } else if let lane = slot.lane {
      try selectModel(value, for: lane)
    } else {
      try selectModel(value, for: slot.role)
    }
  }
}

/// 表中直接生效，详情弹层只写草稿。版本号始终写在精转选择里。
struct ChannelAssignmentPicker: View {
  let channel: ProviderChannel
  let slot: ProviderSelectionSlot
  let registry: ProviderRegistry
  @ObservedObject var store: ProviderSettingsStore
  var draft: Binding<String?>?
  var onError: (String?) -> Void

  private var resource: Bool {
    slot == .batchASR && registry.provider(id: channel.providerID, for: slot.role)?.asrVendorKind == .volcengine
  }

  private var options: [String] {
    resource ? ["volc.seedasr.auc", "volc.bigasr.auc"] : channel.availableModels
  }

  private func label(_ value: String) -> String {
    if resource {
      switch value {
      case "volc.seedasr.auc": return "2.0 · 质量优先"
      case "volc.bigasr.auc": return "1.0 · 额度充裕"
      default: return value
      }
    }
    return channel.modelDisplayNames?[value] ?? value
  }

  private func select(_ value: String) {
    if let draft { draft.wrappedValue = value; return }
    do {
      try store.applyChoice(value, slot: slot, channelID: channel.id, resource: resource)
      onError(nil)
    } catch {
      onError(error.localizedDescription)
    }
  }

  var body: some View {
    let selection = store.assignment(slot)
    let value = draft?.wrappedValue ?? (resource ? selection?.selectedASRResourceID : selection?.model) ?? ""
    let missing = value.isEmpty || (!options.isEmpty && !options.contains(value))
    let title = value.isEmpty ? "未选择" : label(value) + (missing ? "（已不可用）" : "")
    let identifier = "settings.assignment.\(channel.id).\(slot.rawValue)"
    if !channel.supportedRoles.contains(slot.role) {
      Text("不支持此用途").foregroundStyle(Tokens.V1.Color.warn)
    } else if options.isEmpty {
      Text(verbatim: channel.providerID == ChatGPTPlanContract.providerID ? "暂无模型目录" : title)
        .lineLimit(1).truncationMode(.middle).help(title)
        .foregroundStyle(missing ? Tokens.V1.Color.warn : Tokens.V1.Color.ink2)
    } else if draft != nil {
      V1Dropdown(value: title, identifier: identifier) { choices(value) }
    } else {
      Menu {
        choices(value)
      } label: {
        HStack(spacing: Tokens.V1.Space.s2xs) {
          Text(verbatim: title)
            .lineLimit(1).truncationMode(.middle)
            .foregroundStyle(missing ? Tokens.V1.Color.warn : Tokens.V1.Color.ink)
          Image(systemName: "chevron.down").font(Tokens.V1.Text.micro.font)
            .foregroundStyle(Tokens.V1.Color.ink3)
        }
        .frame(minHeight: Tokens.V1.Size.control)
        .contentShape(Rectangle())
      }
      .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain)
      .hoverRowBackground(cornerRadius: Tokens.V1.Radius.sm)
      .help(title)
      .accessibilityLabel("\(slot.displayName)，\(title)")
      .runtimeAccessibilityIdentifier(identifier)
    }
  }

  @ViewBuilder private func choices(_ current: String) -> some View {
    ForEach(options, id: \.self) { value in
      Button { select(value) } label: {
        if value == current {
          Label(label(value), systemImage: "checkmark")
        } else {
          Text(verbatim: label(value))
        }
      }
    }
  }
}

struct ChannelManagementCard: View {
  let registry: ProviderRegistry
  @ObservedObject var settingsStore: ProviderSettingsStore
  let secretDigest: any StoredSecretDigest
  let onEdit: (ProviderChannel) -> Void
  let onCreate: () -> Void
  @AppStorage(MeetingQASettings.defaultsKey) private var qaEnabled = false
  @State private var selectionError: String?

  private var channels: [ProviderChannel] {
    ConnectionManagedProviderPresentation.channels(
      in: settingsStore.configuration.channels, registry: registry)
  }

  var body: some View {
    SettingsFormGroup("渠道") {
      if channels.isEmpty {
        V1EmptyState(inline: "还没有渠道，点「新建渠道」添加。")
      } else {
        HStack(spacing: Tokens.V1.Space.sm) {
          Text("渠道名称").frame(width: Tokens.V1.Size.settingsModelField, alignment: .leading)
          Text("当前用途").frame(width: Tokens.V1.Size.settingsLabel, alignment: .leading)
          Text("当前模型 / 版本")
          Spacer(minLength: .zero)
        }
        .font(Tokens.V1.Text.meta.font).foregroundStyle(Tokens.V1.Color.ink3)
        .padding(.horizontal, Tokens.V1.Space.sm)
        .frame(height: Tokens.V1.Size.control)
        .background(Tokens.V1.Color.paper2, in: RoundedRectangle(cornerRadius: Tokens.V1.Radius.sm))
        ForEach(channels) { channel in
          channelRow(channel)
          Rectangle().fill(Tokens.V1.Color.rule).frame(height: Tokens.V1.Size.controlRuleWidth)
        }
      }
      if let selectionError { SettingsFormNote(selectionError, tone: .warn) }
      if let migrationFailure = settingsStore.migrationFailureMessage {
        SettingsFormNote("旧配置迁移失败，已保留原始数据：\(migrationFailure)", tone: .warn)
      }
    } accessory: {
      Button(action: onCreate) { Label("新建渠道", systemImage: "plus") }
        .buttonStyle(.v1Outline)
        .runtimeAccessibilityIdentifier("settings.channel.create")
    }
    .runtimeAccessibilityIdentifier("settings.channels")
  }

  private func channelRow(_ channel: ProviderChannel) -> some View {
    let uses = settingsStore.displayedUses(of: channel.id, includingQA: qaEnabled)
    let purposes = ProviderChannelPurpose.labels(for: channel.supportedRoles)
    let account = channel.providerID == ChatGPTPlanContract.providerID
    let title = settingsStore.connectionTitle(channel)
    return HStack(spacing: Tokens.V1.Space.sm) {
      HStack(spacing: Tokens.V1.Space.sm) {
        Image(systemName: account ? "bubble.left.and.bubble.right" :
          (purposes.first?.kind == .asr ? "waveform" : "square.3.layers.3d"))
          .font(Tokens.V1.Text.heading.font).foregroundStyle(Tokens.V1.Color.ink2)
          .frame(width: Tokens.V1.Size.controlLg, height: Tokens.V1.Size.controlLg)
          .background(Tokens.V1.Color.paper2, in: RoundedRectangle(cornerRadius: Tokens.V1.Radius.md))
        VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
          Text(verbatim: title).font(Tokens.V1.Text.strong.font)
            .foregroundStyle(Tokens.V1.Color.ink)
            .lineLimit(1).truncationMode(.middle).help(title)
          HStack(spacing: Tokens.V1.Space.s2xs) {
            ForEach(purposes) { purpose in
              Text(purpose.kind == .asr ? "语音识别" : "大模型")
                .runtimeAccessibilityIdentifier("settings.channel.purpose.\(channel.id).\(purpose.kind.rawValue)")
            }
            Text("·")
            credential(channel, account: account)
          }
        }
        .font(Tokens.V1.Text.meta.font).foregroundStyle(Tokens.V1.Color.ink3)
      }
      .frame(width: Tokens.V1.Size.settingsModelField, alignment: .leading)
      VStack(alignment: .leading, spacing: Tokens.V1.Space.s2xs) {
        if uses.isEmpty {
          Text("未分配").foregroundStyle(Tokens.V1.Color.ink3)
        }
        ForEach(uses, id: \.self) { slot in
          HStack(spacing: Tokens.V1.Space.sm) {
            VStack(alignment: .leading, spacing: Tokens.V1.Space.s3xs) {
              Text(slot.displayName).foregroundStyle(Tokens.V1.Color.ink2)
              if let source = settingsStore.follows(slot) {
                Text(source).font(Tokens.V1.Text.micro.font).foregroundStyle(Tokens.V1.Color.ink3)
              }
            }
            .frame(width: Tokens.V1.Size.settingsLabel, alignment: .leading)
            ChannelAssignmentPicker(channel: channel, slot: slot, registry: registry,
              store: settingsStore, onError: { selectionError = $0 })
          }
        }
      }
      .font(Tokens.V1.Text.label.font)
      .frame(maxWidth: .infinity, alignment: .leading)
      Button { onEdit(channel) } label: {
        HStack(spacing: Tokens.V1.Space.s2xs) {
          Text("详情")
          Image(systemName: "chevron.right").font(Tokens.V1.Text.micro.font)
        }
        .font(Tokens.V1.Text.strong.font).foregroundStyle(Tokens.V1.Color.accent)
        .frame(minHeight: Tokens.V1.Size.control)
      }
      .fixedSize().buttonStyle(.plain)
      .accessibilityLabel("\(title)详情")
      .runtimeAccessibilityIdentifier("settings.channel.edit.\(channel.id)")
    }
    .padding(Tokens.V1.Space.sm)
    .runtimeAccessibilityIdentifier("settings.channel.row.\(channel.id)")
  }

  @ViewBuilder private func credential(_ channel: ProviderChannel, account: Bool) -> some View {
    if account {
      if let service = settingsStore.chatGPTPlan {
        ChannelAccountState(service: service, id: channel.id)
      } else {
        Text("账户状态未知")
      }
    } else {
      let key = secretDigest.summary(slot: .apiKey, forChannel: channel)
      if key == .loading {
        Text("检查中…")
      } else if key == .unconfirmed {
        Text("凭证待确认").foregroundStyle(Tokens.V1.Color.warn)
      } else if let suffix = key.suffix {
        Text("已存密钥").help("末四位 \(suffix)")
      } else if !channel.appID.isEmpty {
        Text("旧版鉴权")
      } else {
        Text("未填密钥").foregroundStyle(Tokens.V1.Color.warn)
      }
    }
  }
}

private struct ChannelAccountState: View {
  @ObservedObject var service: ChatGPTPlanService
  let id: String

  var body: some View {
    switch service.snapshots[id]?.state {
    case .ready?: Text("已登录")
    case .signedInWithoutPlan?: Text("未开启用量")
    case .reauthRequired?: Text("需重新登录").foregroundStyle(Tokens.V1.Color.warn)
    case .cleanupPending?: Text("待清理授权").foregroundStyle(Tokens.V1.Color.warn)
    case .signedOut?: Text("未登录")
    case nil: Text("账户状态未知")
    }
  }
}
