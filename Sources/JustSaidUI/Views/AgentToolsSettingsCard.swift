import JustSaidCore
import SwiftUI

/// 装没装直接看链接在不在；装和移除都只启动包里的 `justsaid setup`，这里不另写一套。
@MainActor
package final class AgentToolsModel: ObservableObject {
  package enum Stage { case notInApplications, notInstalled, installed, incomplete, removalFailed }

  @Published package private(set) var stage: Stage = .notInstalled
  /// 没放成或没移掉的几处，各一句，写明原因。
  @Published package private(set) var problems: [String] = []
  @Published package private(set) var isBusy = false
  /// 至少有一处装着。
  private var hasLinks = false
  private var links: AgentToolLinks?

  package init() {}

  /// 主按钮这次是移除。移除没做完时仍是移除，免得再点一次把移掉的又装回来。
  package var removes: Bool { stage == .installed || stage == .removalFailed }
  /// 没装全、但有装着的，旁边另给一颗移除。
  package var offersRemoval: Bool { stage == .incomplete && hasLinks }

  package func refresh(_ links: AgentToolLinks) {
    self.links = links
    guard !isBusy else { return }
    let states = links.places.map { ($0, links.state(of: $0)) }
    hasLinks = states.contains { $0.1 == .linked }
    guard links.isInApplications else { return show(.notInApplications) }
    guard hasLinks else { return show(.notInstalled) }
    let missing = states.compactMap { place, state in
      switch state {
      case .linked: nil as String?
      case .absent: "没装上：\(place.name)。点「重试」补上。"
      case .taken(let reason): "没装上：\(place.name)，\(reason)。把它移走或改名，再重试。"
      case .unreadable(let reason): "没装上：\(place.name)，\(reason)。"
      }
    }
    show(missing.isEmpty ? .installed : .incomplete, missing)
  }

  package func setUp(removing: Bool) {
    guard !isBusy, let links else { return }
    isBusy = true
    Task {
      let failures = await Self.run(
        links.app.appendingPathComponent("Contents/Helpers/justsaid"), removing: removing)
      isBusy = false
      refresh(links)
      guard !failures.isEmpty else { return }
      if removing {
        show(.removalFailed, failures)
      } else {
        // 一处都没装成时，链接看不出试过，要留在「重试」上。
        show(stage == .notInstalled ? .incomplete : stage, failures)
      }
    }
  }

  private func show(_ stage: Stage, _ problems: [String] = []) {
    self.stage = stage
    self.problems = problems
  }

  /// 命令把没成的写在标准错误，一行一处。
  private nonisolated static func run(_ command: URL, removing: Bool) async -> [String] {
    await withCheckedContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async {
        let process = Process()
        let errors = Pipe()
        process.executableURL = command
        process.arguments = ["setup"] + (removing ? ["--remove"] : [])
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        var failure: String?
        var lines: [String] = []
        do {
          try process.run()
          let text = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
          process.waitUntilExit()
          if process.terminationReason != .exit || ![0, 1].contains(process.terminationStatus) {
            failure = "exit#\(process.terminationStatus)"
          } else if process.terminationStatus == 1 {
            lines = text.split(whereSeparator: \.isNewline).map(String.init)
          }
        } catch {
          failure = "\((error as NSError).domain)#\((error as NSError).code)"
        }
        if let failure {
          DiagnosticEventLedger.shared.append(
            event: "agentTools.setupNotRun", severity: .error, source: "settings",
            fields: DiagnosticEventFields(
              family: "agent-tools", operation: removing ? "remove" : "install", outcome: "failed",
              errorSummary: failure))
          lines = ["\(removing ? "没移除" : "没装上")：安装程序打不开。重新安装 JustSaid 后再试。"]
        }
        continuation.resume(returning: lines)
      }
    }
  }
}

private struct AgentToolLinksKey: EnvironmentKey {
  static let defaultValue = AgentToolLinks(app: Bundle.main.bundleURL)
}

extension EnvironmentValues {
  /// 截图和检查换成临时家目录里的 App。
  var agentToolLinks: AgentToolLinks {
    get { self[AgentToolLinksKey.self] }
    set { self[AgentToolLinksKey.self] = newValue }
  }
}

struct AgentToolsSettingsCard: View {
  @Environment(\.agentToolLinks) private var links
  @StateObject private var model = AgentToolsModel()

  var body: some View {
    SettingsFormGroup("Claude Code、Codex", hint: "让 agent 获取原始会议记录文件，补会议的客户和项目。") {
      SettingsFormRow("命令和 skill", isFirst: true) {
        // 两样并排时按各自宽度摆，否则按钮会被压成「…」。
        HStack(spacing: Tokens.V1.Space.sm) {
          if model.stage == .installed {
            Text("已安装")
              .font(Tokens.V1.Text.meta.font)
              .foregroundStyle(Tokens.V1.Color.ink3)
              .runtimeAccessibilityIdentifier("settings.agent-tools.installed")
          }
          if model.offersRemoval {
            Button("移除") { model.setUp(removing: true) }
              .buttonStyle(.v1Quiet)
              .disabled(model.isBusy)
              .runtimeAccessibilityIdentifier("settings.agent-tools.remove")
          }
          Button(model.removes ? "移除" : model.stage == .incomplete ? "重试" : "安装") {
            model.setUp(removing: model.removes)
          }
          .buttonStyle(.v1Outline)
          .disabled(model.isBusy || model.stage == .notInApplications)
          .runtimeAccessibilityIdentifier("settings.agent-tools.action")
        }
        .fixedSize()
      }
      if model.stage == .notInApplications {
        SettingsFormNote("先把 JustSaid 移到「应用程序」，重新打开后再安装。")
          .runtimeAccessibilityIdentifier("settings.agent-tools.move-first")
      }
      ForEach(model.problems, id: \.self) { problem in
        SettingsFormNote(problem, tone: .warn)
          .runtimeAccessibilityIdentifier("settings.agent-tools.problem")
      }
    }
    .onAppear { model.refresh(links) }
    .runtimeAccessibilityIdentifier("settings.agent-tools")
  }
}
