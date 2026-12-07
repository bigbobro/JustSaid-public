import Foundation
import OSLog

/// 会中 sherpa-onnx recognizer(Qwen 0.6B、SenseVoice)的 provider 字符串。
///
/// App 随包带 `onnxruntime-session.config`,关掉 onnxruntime intra/inter-op 线程池自旋
/// (长会议性能 02 票:同一负载指令 −12%、CPU −9%,出字一致)。sherpa-onnx 1.13.8 的
/// `provider: "cpu:<配置文件>"` 读这个文件,打不开就 `SHERPA_ONNX_EXIT(-1)` 让整个 App 退出,
/// 而且按第一个 `:` 切分 provider;所以只有文件确实可读、路径里没有 `:` 时才拼进去,
/// 否则退回 `"cpu"`(与没有这个文件时完全相同)。
public enum OnnxRuntimeSessionConfig {
  /// App bundle `Contents/Resources/` 里的配置文件;`swift run` 与验证程序没有 bundle,返回 nil。
  public static var bundledFileURL: URL? {
    Bundle.main.url(forResource: "onnxruntime-session", withExtension: "config")
  }

  /// 每次构造 recognizer 调一次,记一条 notice 说明用了哪种 provider。
  static func provider(
    configFile: URL?,
    engine: String,
    fileManager: FileManager = .default
  ) -> String {
    let logger = Logger(subsystem: "com.justsaid.app", category: "OnnxRuntimeSessionConfig")
    guard let configFile else {
      logger.notice("\(engine, privacy: .public) onnxruntime provider=cpu(未配置会话配置文件)")
      return "cpu"
    }
    let path = configFile.path
    let reason: String?
    if path.contains(":") {
      reason = "路径含冒号"
    } else if !fileManager.isReadableFile(atPath: path) {
      reason = "不存在或不可读"
    } else {
      reason = nil
    }
    if let reason {
      logger.notice(
        "\(engine, privacy: .public) onnxruntime provider=cpu(会话配置文件\(reason, privacy: .public),退回默认) path=\(path, privacy: .public)"
      )
      return "cpu"
    }
    logger.notice(
      "\(engine, privacy: .public) onnxruntime provider=cpu+config path=\(path, privacy: .public)"
    )
    return "cpu:" + path
  }
}
