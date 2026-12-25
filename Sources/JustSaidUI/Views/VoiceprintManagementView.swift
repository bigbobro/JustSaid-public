import JustSaidCore
import SwiftUI

private struct VoiceprintSessionKey: EnvironmentKey {
  static let defaultValue: RecordingSession? = nil
}

private struct LiveReferenceNamesKey: EnvironmentKey {
  static let defaultValue: [String: String] = [:]
}

extension EnvironmentValues {
  var liveReferenceNames: [String: String] {
    get { self[LiveReferenceNamesKey.self] }
    set { self[LiveReferenceNamesKey.self] = newValue }
  }


  var voiceprintSession: RecordingSession? {
    get { self[VoiceprintSessionKey.self] }
    set { self[VoiceprintSessionKey.self] = newValue }
  }
}

extension RecordingSession {
  /// 仅给本机渲染器使用。原文、自由问题以及客户端请求永远不用这张表。
  var voiceprintReferences: [String: String] {
    Dictionary(uniqueKeysWithValues: liveVoiceprintNames.map { ("发言人 \($0.key)", $0.value) })
  }
}

extension Notification.Name {
  static let voiceprintDisplayChanged = Notification.Name("JustSaid.voiceprintDisplayChanged")
}

@MainActor
func observeVoiceprintNames() async {
  guard VoiceprintMode.current.includesSelf else { return }
  let changes = VoiceprintStore.nameChanges()
  func refresh() async {
    let names = (try? await VoiceprintStore.shared.displayNames()) ?? [:]
    guard !Task.isCancelled else { return }
    MeetingPaths.setProfileNameResolver { names[$0] }
    NotificationCenter.default.post(name: .voiceprintDisplayChanged, object: nil)
  }
  await refresh()
  for await _ in changes { await refresh() }
}

struct VoiceprintManagementView: View {
  var store: VoiceprintStore = .shared
  #if DEBUG
    // 屏外验证使用隔离会议库并内联同一组按钮，避免原生确认框将宿主窗口移上屏。
    var verificationMeetings: MeetingStore?
  #endif
  @State private var profiles = [VoiceprintProfile]()
  @State private var displayNames: [UUID: String] = [:]
  @State private var removal: VoiceprintProfile?
  @State private var clear = false
  @State private var pending = false
  @State private var retrying = false
  @State private var retryFailed = false
  @State private var damaged = false
  @State private var notice: String?
  @State private var busy = false

  var body: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.sm) {
      if pending {
        MergeRecoveryNotice(identifier: "voiceprint.pending", retrying: retrying, failed: retryFailed) {
          retrying = true
          Task {
            await refresh()
            retryFailed = pending
            retrying = false
          }
        }
      } else if damaged {
        VoiceprintRepairPrompt { clear = true }
      } else if !profiles.isEmpty {
        HStack {
          Text("已记住的声音").font(Tokens.V1.Text.strong.font)
          Spacer()
          Button("全部清空") { clear = true }.buttonStyle(.v1Quiet)
        }
      }
      ForEach(profiles) { profile in
        VoiceProfileRow(profile: profile, displayName: displayNames[profile.id] ?? profile.nickname, edit: { change in
          perform { try await store.edit(profile.id, change) }
        }, rename: { name in
          perform { try await store.rename(profile.id, to: name) }
        }, forget: { removal = profile })
      }
      #if DEBUG
        if verificationMeetings != nil, clear || removal != nil {
          Text(removalTitle)
          Text(removalMessage)
          HStack { removalButtons }
        }
      #endif
      if let notice { Text(notice).font(Tokens.V1.Text.meta.font) }
    }
    .disabled(busy)
    .task {
      let changes = VoiceprintStore.nameChanges()
      await refresh()
      for await _ in changes { await refresh() }
    }
    .confirmationDialog(removalTitle,
      isPresented: Binding(get: { showDialog }, set: { if !$0 { dismissRemoval() } }),
      titleVisibility: .visible
    ) {
      removalButtons
    } message: { Text(removalMessage) }
  }

  private var showDialog: Bool {
    #if DEBUG
      if verificationMeetings != nil { return false }
    #endif
    return clear || removal != nil
  }

  private var removalTitle: String {
    removal.map { "忘记\(displayNames[$0.id] ?? $0.nickname)的声音？" } ?? "忘记全部声音？"
  }
  private var removalMessage: String { "自动识别的名字会改回编号，你填的名字不变。" }

  private func dismissRemoval() {
    clear = false
    removal = nil
  }

  @ViewBuilder private var removalButtons: some View {
    Button("忘记", role: .destructive) {
      let id = removal?.id
      guard id != nil || clear else { return }
      #if DEBUG
        let meetings = verificationMeetings ?? MeetingStore()
      #else
        let meetings = MeetingStore()
      #endif
      perform(deleting: true) { try await store.forget(id, meeting: meetings) }
      dismissRemoval()
    }.runtimeAccessibilityIdentifier("voiceprint.confirm")
    Button("取消", role: .cancel) { dismissRemoval() }
      .runtimeAccessibilityIdentifier("voiceprint.cancel")
  }

  private func refresh() async {
    do {
      let snapshot = try await store.namedSnapshot()
      displayNames = try await store.displayNames()
      profiles = snapshot.profiles.sorted {
        $0.isSelf == $1.isSelf ? $0.registered > $1.registered : $0.isSelf
      }
      damaged = false
      pending = false
      retryFailed = false
    } catch is RosterStore.RecoveryRequired {
      pending = true
      profiles = []
      damaged = false
    } catch {
      pending = false
      profiles = []
      damaged = true
    }
  }

  private func perform(deleting: Bool = false, _ action: @escaping @MainActor () async throws -> Void) {
    guard !busy else { return }
    busy = true
    Task {
      defer { busy = false }
      notice = nil
      do { try await action() }
      catch is RosterStore.RecoveryRequired { pending = true }
      catch VoiceprintStore.Error.insufficient { notice = "请先补录声音。" }
      catch { notice = deleting ? "删除未完成，重试" : "操作未完成，请重试。" }
      await refresh()
    }
  }
}

package struct VoiceprintRepairPrompt: View {
  let confirm: () -> Void
  package init(confirm: @escaping () -> Void) { self.confirm = confirm }

  package var body: some View {
    HStack {
      Text("声音档案需要修复。")
      Button("全部清空后重新登记", action: confirm)
        .buttonStyle(.v1Outline)
        .runtimeAccessibilityIdentifier("voiceprint.repair")
    }
  }
}

private struct VoiceProfileRow: View {
  let profile: VoiceprintProfile
  let displayName: String
  let edit: (VoiceprintStore.Edit) -> Void
  let rename: (String) -> Void
  let forget: () -> Void
  @State private var draft = ""

  var body: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      HStack {
        if profile.isSelf {
          Text("我")
        } else {
          if displayName != profile.nickname { Text(displayName).font(Tokens.V1.Text.meta.font) }
          TextField("昵称", text: $draft)
            .onChange(of: profile.nickname, initial: true) { _, value in draft = value }
            .onSubmit {
              let name = draft.trimmingCharacters(in: .whitespacesAndNewlines)
              if !name.isEmpty { rename(name) } else { draft = profile.nickname }
            }
        }
        Button(profile.enabled ? "暂停识别" : "恢复识别") { edit(.enabled(!profile.enabled)) }
          .buttonStyle(.v1Quiet).disabled(profile.deletionPending)
          #if DEBUG
          .runtimeAccessibilityIdentifier("voiceprint.enabled.\(profile.id)")
          #endif
        Button(profile.deletionPending ? "重试删除" : "忘记", action: forget).buttonStyle(.v1Quiet)
          #if DEBUG
          .runtimeAccessibilityIdentifier("voiceprint.forget.\(profile.id)")
          #endif
      }
      let source = profile.meetings.contains { $0.track == .reading } ? "朗读登记" : "\(profile.meetings.count) 场"
      Text("\(source) · 最后登记 \(profile.registered.formatted())")
        .font(Tokens.V1.Text.meta.font).foregroundStyle(Tokens.V1.Color.ink2)
      if profile.deletionPending { Text("删除未完成，重试") }
      else if !profile.sufficient { Text("请先补录声音。") }
      if !profile.meetings.isEmpty {
        Menu("移除来源") {
          ForEach(profile.meetings, id: \.meetingID) { meeting in
            Button(meeting.date.formatted()) { edit(.removeMeeting(meeting.meetingID)) }
          }
        }.disabled(profile.deletionPending)
      }
    }
  }
}
