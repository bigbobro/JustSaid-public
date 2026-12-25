import Foundation
import JustSaidCore

/// 随 App 安装的命令。只读会议、本机昵称、名册、声纹档案和词典，只往 `--out` 写；补客户、项目时在本机放一份请求，由 App 写；`setup` 只放和删三个链接。
/// 不联网、不调用模型、不读钥匙串：这里不创建设置、账号和任何引擎。
@main
struct JustSaidCommand {
  enum ExitCode: Int32 {
    case done = 0
    /// 找到了会，但要的内容有给不了的，或客户、项目没有写；或者没装全。
    case notGiven = 1
    case usage = 2
    case notFound = 3
    case storageUnavailable = 4
  }

  static func main() async {
    let command: Arguments
    do {
      command = try Arguments(Array(CommandLine.arguments.dropFirst()))
    } catch {
      FileHandle.standardError.write(Data("\(error.localizedDescription)\n\n\(Arguments.usage)\n".utf8))
      exit(ExitCode.usage.rawValue)
    }
    if case .help = command {
      print(Arguments.usage)
      exit(ExitCode.done.rawValue)
    }

    // 装和移除不碰会议，盘没接上也能做。
    if case .setup(let removing) = command {
      let (done, failed) = SetupCommand.run(removing: removing)
      if !failed.isEmpty { FileHandle.standardError.write(Data((failed.joined(separator: "\n") + "\n").utf8)) }
      if done.isEmpty { exit(ExitCode.notGiven.rawValue) }
      finish(done, failed.isEmpty ? .done : .notGiven)
    }

    let store = MeetingStore()
    // 盘没接上时会议和词典都不在，不能说成没找到。
    guard store.isStorageReachable() else {
      finish(["存放会议的磁盘没有连接。"], .storageUnavailable)
    }
    guard store.canListMeetings else {
      finish(["会议目录读不出来：\(store.rootDirectory.path)"], .storageUnavailable)
    }
    let mailbox = MeetingTagMailbox(directory: MeetingTagMailbox.defaultDirectory())
    switch command {
    case .help, .setup: break
    case .find(let options):
      let notices = await installVoiceprintNames()
      let (lines, code) = FindCommand.run(options, in: store)
      finish(lines + notices + TagCommand.waitingNotice(mailbox), code)
    case .get(let options):
      let notices = await installVoiceprintNames()
      let (lines, code) = GetCommand.run(options, in: store)
      finish(lines + (options.kinds.contains { $0 == .transcript || $0 == .minutes } ? notices : []), code)
    case .names: tags { try NamesCommand.run(in: store, mailbox: mailbox) }
    case .tag(let options): tags { try TagCommand.run(options, in: store, mailbox: mailbox) }
    }
  }

  /// 列名字时盘断了。
  private static func tags(_ run: () throws -> ([String], ExitCode)) -> Never {
    do {
      let (lines, code) = try run()
      finish(lines, code)
    } catch {
      finish(["存放会议的磁盘没有连接。"], .storageUnavailable)
    }
  }

  private static func finish(_ lines: [String], _ code: ExitCode) -> Never {
    print(lines.joined(separator: "\n"))
    exit(code.rawValue)
  }

  /// 靠声音自动认出的名字只存了编号，名字在名册和声纹档案里。App 由界面装这份对照，命令自己读一次，只读。
  private static func installVoiceprintNames() async -> [String] {
    do {
      let names = try await VoiceprintStore.shared.displayNames()
      MeetingPaths.setProfileNameResolver { names[$0] }
      return []
    } catch {
      return ["声纹档案读不出，靠声音认出的发言人只写编号。"]
    }
  }
}
