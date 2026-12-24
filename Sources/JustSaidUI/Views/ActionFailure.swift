import Foundation
import JustSaidCore
import os

/// 没存上、没导出时写给人看的原因。系统的报错跟着系统语言走，还自带句号，不直接给人看，错误码记进系统日志。
enum FailureReason {
  /// `noPermission`、`unreadable`、`other` 由动作自己说清是哪个文件；`what` 只进日志。
  /// `unreadable` 给既读又写的动作用：读不出来时不说成写不进去。
  static func text(
    of error: Error, what: String, noPermission: String = "没有写入权限", unreadable: String? = nil, other: String,
    logger: Logger = logger
  ) -> String {
    // 这一种只是把系统报错包了一层。
    let error = (error as? NotesIdentityError)?.underlying ?? error
    // App 自己抛的原因本来就是中文短句。系统的报错（含解码失败）没有 `errorDescription`。
    if let reason = (error as? LocalizedError)?.errorDescription { return reason }
    let system = error as NSError
    logger.error("\(what, privacy: .public)失败 \(system.domain, privacy: .public) \(system.code)")
    switch (system.domain, system.code) {
    case (NSCocoaErrorDomain, NSFileWriteNoPermissionError), (NSCocoaErrorDomain, NSFileWriteVolumeReadOnlyError):
      return noPermission
    case (NSCocoaErrorDomain, NSFileWriteOutOfSpaceError): return "磁盘空间不足"
    // Cocoa 的 256 到 511 都是读文件的错，后两个是解码失败。
    case (NSCocoaErrorDomain, NSFileReadUnknownError..<NSFileWriteUnknownError),
      (NSCocoaErrorDomain, NSCoderReadCorruptError), (NSCocoaErrorDomain, NSCoderValueNotFoundError):
      return unreadable ?? other
    default: return other
    }
  }

  /// 只动这场会 `meeting.json` 的动作共用：排除、撤销、勾行动。
  static func meetingInfo(_ error: Error, what: String) -> String {
    text(of: error, what: what, other: "无法写入会议信息")
  }

  /// 昵称、单段更正和拒绝建议都存在本机昵称库里，不在会议目录。
  static func speakerNames(_ error: Error) -> String {
    text(of: error, what: "存发言人昵称", other: "无法写入本机昵称库")
  }

  private static let logger = Logger(subsystem: "com.justsaid.app", category: "library-actions")
}

/// 删除没成的原因。
struct MeetingDeletionFailure: Equatable {
  let text: String
  /// 文件夹里混了两场会时是那个文件夹：条上给「在 Finder 中显示」。
  var mixedFolder: URL?

  init(text: String) { self.text = text }

  init(_ error: Error, of item: MeetingLibraryItem) {
    if case .mixedMeetings? = error as? MeetingStoreError {
      text = "没有删除「\(item.title)」：它的文件夹里混进了另一场会，删了会一起没。请先在 Finder 里分开。"
      mixedFolder = item.paths.directory
    } else {
      text = "删除失败：" + FailureReason.text(of: error, what: "删除会议", other: "无法删除会议文件")
    }
  }
}

/// 对某一场会做的事没成。会议页上只说结果；列表和首页上要带会议名，名字取动手时那一场，不是眼下选中的那一行。
struct MeetingActionFailure: Equatable {
  let meetingTitle: String
  let text: String
  /// 会议名和 `text` 之间的字。
  let joiner: String

  static func tags(_ error: Error, of title: String) -> Self {
    let reason = FailureReason.text(of: error, what: "改归类", other: "无法写入会议信息")
    return Self(meetingTitle: title, text: "客户和项目没能保存：\(reason)", joiner: "的")
  }

  static func package(_ error: Error, of title: String) -> Self {
    let reason = FailureReason.text(of: error, what: "导出会议包", unreadable: "无法读取会议文件", other: "无法写入所选文件夹")
    return Self(meetingTitle: title, text: "导出失败：\(reason)", joiner: "")
  }

  static func diagnostics(_ error: Error, of title: String) -> Self {
    var (cause, stage) = (error, "")
    if case .stagingFailed(let underlying)? = error as? MeetingDiagnosticsExportError {
      (cause, stage) = (underlying, MeetingDiagnosticsExportError.stagingPrefix)
    }
    let reason = stage + FailureReason.text(
      of: cause, what: "导出诊断包", unreadable: "无法读取会议文件", other: "无法写入所选文件夹")
    return Self(meetingTitle: title, text: "本场诊断包导出失败：\(reason)", joiner: "的")
  }

  var listText: String { "「\(Self.shortened(meetingTitle))」\(joiner)\(text)" }

  /// 名字太长就截短，把一行里的地方留给后面的原因。汉字算 2 格、字母数字算 1 格，最多 32 格。
  static func shortened(_ title: String) -> String {
    let limit = 32
    func width(_ character: Character) -> Int { character.unicodeScalars.contains { $0.value >= 0x2E80 } ? 2 : 1 }
    guard title.reduce(0, { $0 + width($1) }) > limit else { return title }
    var used = 2
    return title.prefix { used += width($0); return used <= limit } + "…"
  }
}
