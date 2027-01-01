import Foundation
import JustSaidCore

/// 命令行写了什么。读完就是合法的，后面不再核对。
enum Arguments {
  struct Find {
    var terms: [String] = []
    /// 按显示时区算的日期，两头都含。
    var since: DateComponents?
    var until: DateComponents?
    var client: String?
    var project: String?
    var untaggedOnly = false
    var listsAll = false
  }

  struct Get {
    var meetings: [String] = []
    var kinds: [ContentKind] = []
    var includingExcluded = false
    var output = ""
  }

  struct Tag {
    var meeting: String
    /// 要写成的样子，两格都写全；没写的当作空的。
    var tags: MeetingTags
    var allowsNew: Bool
  }

  case help
  case find(Find)
  case get(Get)
  case names
  case tag(Tag)
  case setup(removing: Bool)

  struct Invalid: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
  }

  static let usage = """
    用法：
      justsaid find [词…] [--since 日期] [--until 日期] [--client 名] [--project 名] [--untagged] [--all]
          找会议。每个词都要在同一场里出现；引号里的按整句。日期写成 2026-12-17，两头都含。
          --untagged 只列没填客户或项目的。默认列 10 场，--all 列全部。
      justsaid get <会议>… --transcript|--live|--minutes|--notes --out <位置>
          取内容，存成文件，返回文件地址。会议写 find 列出的编号，前 8 位就够。可以一次取几场、几样。
          --transcript 完整转写，--live 会中转写，--minutes 纪要，--notes 补充记录（含本机截图地址）。
          默认略去标成闲聊的和整个排除的发言人，加 --include-excluded 取全文。
      justsaid get --dictionary --out <位置>
          取词典。
      justsaid names
          列出用过的客户、项目，各有几场会、几条待办。
      justsaid tag <会议> [--client 名] [--project 名] [--new]
          请 JustSaid 补上空着的客户、项目。已经填了的那格也要照现在的写上，没写就当它是空的。
          没用过的名字先不递，加 --new 才新建。JustSaid 没开时先记下，下次打开时写入。
      justsaid setup [--remove]
          给 Claude Code、Codex 装好 skill 和命令，放三个指向 App 的链接。已有同名的不覆盖。--remove 移除。
      --out 写目录，或以 .md 结尾的文件名。从不覆盖已有的文件。

    退出码：0 完成，1 有内容给不了、客户或项目没有写，或没装全，2 写法不对，3 没找到，4 存放会议的磁盘没有连接或读不出。
    """

  init(_ raw: [String]) throws {
    // `--名=值` 和 `--名 值` 都认；`--` 后面的都当词。
    var words: [String] = []
    var options: [(name: String, inline: String?)] = []
    var values: [String: String] = [:]
    var flags: Set<String> = []
    guard let name = raw.first, !["help", "-h", "--help"].contains(name) else {
      self = .help
      return
    }
    let (withValue, plain): (Set<String>, Set<String>)
    switch name {
    case "find": (withValue, plain) = (["--since", "--until", "--client", "--project"], ["--untagged", "--all"])
    case "get":
      (withValue, plain) = (["--out"], Set(ContentKind.allCases.map(\.flag)).union(["--include-excluded"]))
    case "names": (withValue, plain) = ([], [])
    case "tag": (withValue, plain) = (["--client", "--project"], ["--new"])
    case "setup": (withValue, plain) = ([], ["--remove"])
    default: throw Invalid("没有「\(name)」这个命令。")
    }
    var rest = raw.dropFirst()
    while let argument = rest.popFirst() {
      guard argument.hasPrefix("--") else {
        words.append(argument)
        continue
      }
      if argument == "--" {
        words += rest
        break
      }
      if argument == "--help" {
        self = .help
        return
      }
      let parts = argument.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
      let option = parts[0]
      if plain.contains(option), parts.count == 1 {
        flags.insert(option)
        options.append((option, nil))
      } else if withValue.contains(option) {
        guard values[option] == nil else { throw Invalid("\(option) 只能写一次。") }
        guard let value = parts.count == 2 ? parts[1] : rest.popFirst(),
          !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, parts.count == 2 || !value.hasPrefix("--")
        else { throw Invalid("\(option) 后面要写内容。") }
        values[option] = value
      } else {
        throw Invalid("\(name) 没有 \(argument) 这个写法。")
      }
    }

    if name == "find" {
      self = .find(Find(
        terms: words.flatMap(Self.terms), since: try values["--since"].map(Self.day),
        until: try values["--until"].map(Self.day), client: values["--client"], project: values["--project"],
        untaggedOnly: flags.contains("--untagged"), listsAll: flags.contains("--all")))
      return
    }
    if name == "names" {
      guard words.isEmpty else { throw Invalid("names 后面不用写别的。") }
      self = .names
      return
    }
    if name == "tag" {
      guard words.count == 1 else { throw Invalid("一次补一场会，写 find 列出的会议编号。") }
      try Self.requireNumbers(words)
      guard !values.isEmpty else { throw Invalid("要补什么？写 --client 或 --project。") }
      for value in values.values {
        guard !value.contains(where: \.isNewline) else { throw Invalid("名字里不能换行。") }
        guard MeetingTag.clean(value) != "未标注" else { throw Invalid("「未标注」在 JustSaid 里是没填的意思，不能当名字。") }
      }
      self = .tag(Tag(
        meeting: words[0], tags: MeetingTags(client: values["--client"], project: values["--project"]),
        allowsNew: flags.contains("--new")))
      return
    }
    if name == "setup" {
      guard words.isEmpty else { throw Invalid("setup 后面只能写 --remove。") }
      self = .setup(removing: flags.contains("--remove"))
      return
    }
    let kinds = ContentKind.allCases.filter { flags.contains($0.flag) }
    guard !kinds.isEmpty else { throw Invalid("要取哪一样？写 --transcript、--live、--minutes、--notes 或 --dictionary。") }
    guard let output = values["--out"] else { throw Invalid("要写 --out，说明存到哪。") }
    guard !words.isEmpty || kinds == [.dictionary] else { throw Invalid("要取哪场会？写 find 列出的会议编号。") }
    guard words.isEmpty || kinds != [.dictionary] else { throw Invalid("取词典不用写会议。") }
    try Self.requireNumbers(words)
    self = .get(Get(
      meetings: words, kinds: kinds, includingExcluded: flags.contains("--include-excluded"), output: output))
  }

  private static func requireNumbers(_ words: [String]) throws {
    for word in words where word.count < 8 || !word.allSatisfy({ $0.isHexDigit || $0 == "-" }) {
      throw Invalid("「\(word)」不是会议编号。写 find 列出的编号，至少前 8 位。")
    }
  }

  /// 外壳已经去掉一层引号，所以一个参数就是一句；参数里还带着引号的，引号里的算一句，外面的按空格分开。
  private static func terms(_ argument: String) -> [String] {
    let quotes: Set<Character> = ["\"", "“", "”"]
    guard argument.contains(where: quotes.contains) else { return [argument] }
    return argument.split(omittingEmptySubsequences: false, whereSeparator: quotes.contains).enumerated()
      .flatMap { index, part in
        index.isMultiple(of: 2) ? part.split(whereSeparator: \.isWhitespace).map(String.init) : [String(part)]
      }
      .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
  }

  private static func day(_ text: String) throws -> DateComponents {
    guard let match = text.wholeMatch(of: /([0-9]{4})-([0-9]{1,2})-([0-9]{1,2})/),
      let year = Int(match.1), let month = Int(match.2), let day = Int(match.3)
    else { throw Invalid("日期「\(text)」要写成 2026-12-17 这样。") }
    let components = DateComponents(calendar: Calendar(identifier: .gregorian), year: year, month: month, day: day)
    guard components.isValidDate else { throw Invalid("没有「\(text)」这一天。") }
    return components
  }
}
