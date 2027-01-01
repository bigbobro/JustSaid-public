import AppKit
import Combine
import JustSaidCore
import UniformTypeIdentifiers

/// One export owns one immutable failure snapshot. Collection and compression never run on the UI actor.
@MainActor
public final class RecoveryDiagnosticsModel: ObservableObject {
  public struct Result: Sendable {
    public let url: URL
    public let notes: [String]
    public init(url: URL, notes: [String]) {
      self.url = url
      self.notes = notes
    }
  }
  public typealias Export =
    @Sendable (URL, MeetingPaths?, String, LLMRecoveryAdvice?) async throws -> Result
  @Published public private(set) var isExporting = false
  @Published public private(set) var result: Result?
  @Published public private(set) var failure: String?
  @Published public private(set) var canExportGlobal = false
  private let exporter: Export

  public init(
    exporter: @escaping Export = { destination, paths, settings, advice in
      try await RecoveryDiagnosticsModel.collect(
        destination: destination, paths: paths, settings: settings, advice: advice)
    }
  ) {
    self.exporter = exporter
  }

  public func chooseDestination(paths: MeetingPaths?, settings: String, advice: LLMRecoveryAdvice?)
  {
    guard !isExporting else { return }
    // 选择保存位置时首行提示浮层会收起。面板保留这一次导出，取消后释放，确认后由 start 的任务接手。
    if paths != nil {
      let panel = NSOpenPanel()
      panel.canChooseFiles = false
      panel.canChooseDirectories = true
      panel.canCreateDirectories = true
      panel.prompt = "导出"
      panel.message = "选择本场诊断包的保存文件夹；不包含会议正文和密钥。"
      // NSSavePanel.h 没写完成回调在哪个线程：入口不隔离，再交给主 actor。
      panel.begin { @Sendable [self] response in
        MainActorDelivery.run {
          guard response == .OK, let url = panel.url else { return }
          self.start(to: url, paths: paths, settings: settings, advice: advice)
        }
      }
    } else {
      let panel = NSSavePanel()
      panel.allowedContentTypes = [.zip]
      panel.nameFieldStringValue = DiagnosticsPackageBuilder.defaultFileName()
      panel.canCreateDirectories = true
      panel.prompt = "导出"
      panel.message = "诊断包不含会议正文与密钥，由你手动发送给 JustSaid 开发者。"
      panel.begin { @Sendable [self] response in
        MainActorDelivery.run {
          guard response == .OK, let url = panel.url else { return }
          self.start(to: url, paths: nil, settings: settings, advice: advice)
        }
      }
    }
  }

  public func start(
    to destination: URL, paths: MeetingPaths?, settings: String, advice: LLMRecoveryAdvice?
  ) {
    guard !isExporting else { return }
    isExporting = true
    result = nil
    failure = nil
    canExportGlobal = false
    let exporter = exporter
    Task {
      defer { isExporting = false }
      do {
        result = try await exporter(destination, paths, settings, advice)
      } catch is CancellationError {
        // Choosing cancel is not another failure and never erases the business failure.
      } catch MeetingDiagnosticsExportError.metadataUnreadable {
        failure = "本场资料无法读取，可改导出全局诊断。"
        canExportGlobal = true
      } catch {
        failure = "诊断包未能导出，请重新选择保存位置。"
      }
    }
  }

  public func reveal() {
    guard let url = result?.url else { return }
    NSWorkspace.shared.activateFileViewerSelecting([url])
  }

  public nonisolated static func collect(
    destination: URL, paths: MeetingPaths?, settings: String, advice: LLMRecoveryAdvice?
  ) async throws -> Result {
    try await Task.detached(priority: .utility) {
      if let paths {
        let archive = try MeetingDiagnosticsPackageExporter().export(
          paths: paths, to: destination, recoveryAdvice: advice)
        // The per-meeting manifest records individual missing sources.
        return Result(url: archive, notes: [])
      }
      let report = try DiagnosticsPackageBuilder(
        settingsSnapshotText: settings, recoveryAdvice: advice
      )
      #if DEBUG
        .confinedForVerification(to: destination)
      #endif
      .export(to: destination)
      return Result(url: destination, notes: report.notes)
    }.value
  }
}

#if DEBUG
  import Synchronization

  /// 验证进程点真实导出入口前设一次：收集器默认会读日用 App 的系统日志和诊断目录，这里在收集前改它的来源、核对目标。
  /// 抛错就不收集。设了只能换、不能取消，免得退回默认来源。只拿得到收集器，不延长界面和模型的生命周期。
  extension RecoveryDiagnosticsModel {
    typealias Confinement = @Sendable (inout DiagnosticsPackageBuilder, URL) throws -> Void
    fileprivate nonisolated static let confinement = Mutex<Confinement?>(nil)

    nonisolated static func confineGlobalExports(_ confine: @escaping Confinement) {
      confinement.withLock { $0 = confine }
    }
  }

  extension DiagnosticsPackageBuilder {
    fileprivate func confinedForVerification(to destination: URL) throws -> Self {
      guard let confine = RecoveryDiagnosticsModel.confinement.withLock({ $0 }) else { return self }
      var builder = self
      try confine(&builder, destination)
      return builder
    }
  }
#endif
