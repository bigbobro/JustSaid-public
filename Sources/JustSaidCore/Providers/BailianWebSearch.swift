import Foundation

/// 百炼 Chat Completions 在流式末块单独返回用量。只在本问请求搜索统计时读取，
/// 扩展字段解码失败不影响正文或 token 统计。计数只反映搜索意图，不能用于对账。
struct BailianWebSearch: Decodable {
  static let options = ["search_strategy": "turbo"]

  let count: Int?

  private enum Key: String, CodingKey {
    case usage, tools = "x_tools", search, count
  }

  init(from decoder: Decoder) throws {
    let frame = try decoder.container(keyedBy: Key.self)
    let usage = try frame.nestedContainer(keyedBy: Key.self, forKey: .usage)
    // 未触发搜索时省略 x_tools。已返回 x_tools 却缺少计数时不能推断为零。
    guard usage.contains(.tools) else {
      count = 0
      return
    }
    let tools = try usage.nestedContainer(keyedBy: Key.self, forKey: .tools)
    let search = try tools.nestedContainer(keyedBy: Key.self, forKey: .search)
    let value = try search.decode(Int.self, forKey: .count)
    count = value >= 0 ? value : nil
  }
}
