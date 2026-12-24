import Foundation

/// 会中问答的开关(含个人视角)。
///
/// 开关键缺失 = 没碰过 = 开。存着 `false` 只可能是用户自己关的,一直按关处理。
/// 关着时界面上没有任何入口,也不发任何请求;开着但什么都没点时,同样不发请求、不写文件。
public enum MeetingQASettings {
  public static let defaultsKey = "justsaid.meetingQA.enabled"
  /// 没碰过开关时的答案。各处 `@AppStorage` 都用它,不另写字面量。
  public static let enabledByDefault = true
  public static let webSearchDefaultsKey = "justsaid.meetingQA.webSearchEnabled"
  /// 右栏上次停留的页签(「记录」/「问答」);缺失 = 「记录」。
  public static let sidebarTabDefaultsKey = "justsaid.meetingQA.sidebarTab"

  public static func isEnabled(in defaults: UserDefaults = .standard) -> Bool {
    guard defaults.object(forKey: defaultsKey) != nil else {
      return enabledByDefault
    }
    return defaults.bool(forKey: defaultsKey)
  }

  public static func setEnabled(_ enabled: Bool, in defaults: UserDefaults = .standard) {
    defaults.set(enabled, forKey: defaultsKey)
  }

  public static func allowsWebSearch(in defaults: UserDefaults = .standard) -> Bool {
    defaults.object(forKey: webSearchDefaultsKey) == nil || defaults.bool(forKey: webSearchDefaultsKey)
  }
}
