import Foundation

enum LLMResponseJSON {
  /// 先沿用首尾切片。模型改口或附例子时，按调用方的结构判据从后往前找。
  static func lastMatch<Value>(
    in text: String,
    preferring preferred: (Value) -> Bool = { _ in true },
    decode: (Data) -> Value?
  ) -> Value? {
    guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"),
      start <= end
    else { return nil }
    if let value = decode(Data(text[start...end].utf8)) { return value }
    var fallback: Value?
    for candidate in topLevelJSONObjects(in: text).reversed() {
      guard let value = decode(Data(candidate.utf8)) else { continue }
      if preferred(value) { return value }
      if fallback == nil { fallback = value }
    }
    return fallback
  }

  /// 按括号深度切出文本里每个顶层 `{…}`;字符串里的括号和转义不算。
  static func topLevelJSONObjects(in text: String) -> [String] {
    var objects: [String] = []
    var depth = 0
    var inString = false
    var escaped = false
    var objectStart: String.Index?
    var index = text.startIndex
    while index < text.endIndex {
      let character = text[index]
      if inString {
        if escaped {
          escaped = false
        } else if character == "\\" {
          escaped = true
        } else if character == "\"" {
          inString = false
        }
      } else if character == "\"" {
        if depth > 0 { inString = true }
      } else if character == "{" {
        if depth == 0 { objectStart = index }
        depth += 1
      } else if character == "}", depth > 0 {
        depth -= 1
        if depth == 0, let start = objectStart {
          objects.append(String(text[start...index]))
          objectStart = nil
        }
      }
      index = text.index(after: index)
    }
    return objects
  }
}
