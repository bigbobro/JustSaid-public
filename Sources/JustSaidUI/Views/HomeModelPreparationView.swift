import JustSaidCore
import SwiftUI

/// 首页起会卡动作列里的大按钮：「开始记录」「返回会议」「下载并安装」「重新下载并修复」。
struct HomeEntryButton: View {
  let title: String
  @Environment(\.workspaceTopHeight) private var topHeight
  var systemImage: String?
  let action: () -> Void

  var body: some View {
    let short = topHeight == Tokens.V1.Size.barHeight
    let height = short ? Tokens.V1.Size.homeEntryTightHeight : Tokens.V1.Size.homeEntryButton
    let font = short ? Tokens.V1.Text.topic.font : Tokens.V1.Text.hero.font
    Button(action: action) {
      HStack(spacing: Tokens.V1.Space.xs) {
        if let systemImage {
          Image(systemName: systemImage)
            .font(.system(size: Tokens.V1.Size.railCompactIcon, weight: .semibold))
            .frame(width: Tokens.V1.Size.railIcon)
            .accessibilityHidden(true)
        }
        Text(title)
      }
      .frame(maxWidth: .infinity)
    }
    .buttonStyle(V1ButtonStyle.v1Primary.height(height).labelFont(font))
  }
}

/// Compact projection of the existing preparation state machine, without a second task owner.
public struct HomeModelPreparationView: View {
  @ObservedObject var manager: LocalModelAssetManager
  let capabilityID: String?
  let onStart: () -> Void
  /// 不可重试的失败时右端「打开设置」,跳到模型与服务里的本机模型(ui-polish D-18)。
  let onOpenSettings: (() -> Void)?

  private var snapshot: LocalModelCapabilitySnapshot? {
    capabilityID.flatMap { manager.snapshot(forCapabilityID: $0) }
  }

  public init(
    manager: LocalModelAssetManager, capabilityID: String?, onStart: @escaping () -> Void,
    onOpenSettings: (() -> Void)? = nil
  ) {
    self.manager = manager
    self.capabilityID = capabilityID
    self.onStart = onStart
    self.onOpenSettings = onOpenSettings
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      if let error = manager.configurationError {
        Text(error).foregroundStyle(Tokens.V1.Color.warn)
      } else {
        switch manager.preparation {
        case .running(_, let phase):
          HStack(spacing: Tokens.V1.Space.s2xs) {
            Text("正在准备本机模型").lineLimit(1)
            Spacer(minLength: 0)
            // 行尾写已下 / 总量,和设置里的大小同一种写法(ui-polish D-18)。
            if case .downloading(_, let received, let total) = phase, let total, total > 0 {
              Text(
                "\(LocalModelByteDisplay.size(received)) / \(LocalModelByteDisplay.size(total))"
              )
              .monospacedDigit()
              .foregroundStyle(Tokens.V1.Color.ink3)
              .lineLimit(1)
              .runtimeAccessibilityIdentifier("home.models.bytes")
            }
          }
          HStack(spacing: Tokens.V1.Space.s2xs) {
            if case .downloading(_, let received, let total) = phase, let total, total > 0 {
              SettingsProgressBar(fraction: Double(received) / Double(total))
                .runtimeAccessibilityIdentifier("home.models.progress")
            } else {
              ProgressView().controlSize(.small)
                .runtimeAccessibilityIdentifier("home.models.progress")
              Spacer(minLength: 0)
            }
            Button("取消") { manager.cancelActivePreparation() }
              .buttonStyle(.v1Quiet)
              // 字的右缘和下面按钮的右缘对齐。
              .padding(.trailing, -Tokens.V1.Space.sm)
              .runtimeAccessibilityIdentifier("home.models.cancel")
          }
        case .failed(_, _, let reason, let retryable):
          Text(reason).foregroundStyle(Tokens.V1.Color.warn).lineLimit(2).help(reason)
            .fixedSize(horizontal: false, vertical: true)
          if retryable {
            secondaryButton("重试", action: prepare)
              .runtimeAccessibilityIdentifier("home.models.retry")
          } else if let onOpenSettings {
            secondaryButton("打开设置", action: onOpenSettings)
              .runtimeAccessibilityIdentifier("home.models.open-settings")
          }
        case .idle:
          if snapshot?.isReady == true {
            HomeEntryButton(title: "开始记录", systemImage: "mic.fill", action: onStart)
              .help("开始记录  ⌘R")
              .runtimeAccessibilityIdentifier("home.start-recording")
          } else if snapshot == nil || snapshot?.status == .checking {
            HStack(spacing: Tokens.V1.Space.xs) {
              ProgressView().controlSize(.small)
              Text("正在检查本机模型")
            }
            .frame(height: Tokens.V1.Size.homeEntryButton)
          } else {
            // 第一次装时先说装的是什么、多大(取清单里的实际下载量,不写死)(ui-polish D-18)。
            if !repairNeeded, let bytes = snapshot?.missingDownloadBytes, bytes > 0 {
              // 不换行空格：数字和单位不拆到两行。
              let size = LocalModelByteDisplay.size(bytes).replacingOccurrences(of: " ", with: "\u{a0}")
              Text("先下载识别模型（\(size)）")
                .foregroundStyle(Tokens.V1.Color.ink3)
                .fixedSize(horizontal: false, vertical: true)
                .runtimeAccessibilityIdentifier("home.models.download-note")
            }
            HomeEntryButton(title: repairNeeded ? "重新下载并修复" : "下载并安装", action: prepare)
              .runtimeAccessibilityIdentifier("home.models.download")
          }
        }
      }
    }
    .font(Tokens.V1.Text.meta.font)
    .frame(maxWidth: .infinity, alignment: .leading)
    .runtimeAccessibilityIdentifier("home.models")
  }

  private func secondaryButton(_ title: String, action: @escaping () -> Void) -> some View {
    Button(action: action) { Text(title).frame(maxWidth: .infinity) }
      .buttonStyle(V1ButtonStyle.v1Outline.height(Tokens.V1.Size.homeField))
  }

  private var repairNeeded: Bool {
    switch snapshot?.status {
    case .damaged, .updateRequired: return true
    default: return false
    }
  }

  private func prepare() {
    guard let capabilityID else { return }
    HangSentinel.shared.note("home:models:prepare")
    Task { await manager.prepare(capabilityID: capabilityID) }
  }
}
