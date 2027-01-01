import AppKit
import SwiftUI

/// 窗口几何和话题层级由宿主选用。界面样式和尺寸在 DesignTokensV1.swift 中定义。
enum Tokens {
  /// 驾驶舱整理区话题块层级(2026-08-09 P3 定:会上余光扫屏,第一眼必须落在当前话题)。
  /// 2026-11-11 起画法按设计系统 v1「板块隔离」:进行中的话题块是浅井(浅色 paper-2、深色 paper-3),
  /// 旧话题 calm 只把标题降一档,不再用墨青左缘、描边与投影。
  /// standard = 会议库留痕页的盒子,视觉不变。
  enum CardTier {
    case standard
    case focus
    case calm
  }

  enum Layout {
    static let windowMinWidth = V1.Size.windowMinWidth
    static let windowMinHeight = V1.Size.windowMinHeight
    static let cockpitMinWidth = V1.Size.cockpitMinWidth
    static let toolbarHeight = V1.Size.chapterReservedHeight
    static let compactOverlayWidth = V1.Size.overlayWidth
    static let chapterDirectoryWidth = V1.Size.chapterDirectoryWidth
  }
}

extension SwiftUI.Color {
  init(light: UInt32, dark: UInt32) {
    self.init(
      nsColor: NSColor(name: nil) { appearance in
        let best = appearance.bestMatch(from: [.aqua, .darkAqua])
        return NSColor(hex: best == .darkAqua ? dark : light)
      })
  }
}

extension NSColor {
  fileprivate convenience init(hex: UInt32) {
    let red = CGFloat((hex & 0xff_0000) >> 16) / 255
    let green = CGFloat((hex & 0x00_ff00) >> 8) / 255
    let blue = CGFloat(hex & 0x00_00ff) / 255
    self.init(srgbRed: red, green: green, blue: blue, alpha: 1)
  }
}

/// 会议内容阅读缩放：默认 100%，工具栏可在五档之间逐级或直接选择。
///
/// `standard` / `large` 是已经写进用户偏好的旧 raw value，分别继续解释为 100% / 120%；
/// 新增档位使用百分比本身作稳定值，不迁移也不重写旧偏好。
public enum TextScale: String, CaseIterable, Identifiable, Sendable {
  case standard
  case percent110 = "110"
  case large
  case percent130 = "130"
  case percent140 = "140"

  public static let defaultsKey = "justsaid.textScale"

  public var id: String { rawValue }

  public var percentage: Int {
    switch self {
    case .standard: return 100
    case .percent110: return 110
    case .large: return 120
    case .percent130: return 130
    case .percent140: return 140
    }
  }

  public var displayName: String { "\(percentage)%" }

  public var previous: TextScale? {
    guard let index = Self.allCases.firstIndex(of: self), index > Self.allCases.startIndex else {
      return nil
    }
    return Self.allCases[Self.allCases.index(before: index)]
  }

  public var next: TextScale? {
    guard
      let index = Self.allCases.firstIndex(of: self),
      index < Self.allCases.index(before: Self.allCases.endIndex)
    else {
      return nil
    }
    return Self.allCases[Self.allCases.index(after: index)]
  }

  public static func persisted(_ rawValue: String?) -> TextScale {
    rawValue.flatMap(Self.init(rawValue:)) ?? .standard
  }

  public func size(_ base: CGFloat) -> CGFloat {
    base * CGFloat(percentage) / 100
  }
}

private struct TextScaleKey: EnvironmentKey {
  static let defaultValue: TextScale = .standard
}

extension EnvironmentValues {
  public var textScale: TextScale {
    get { self[TextScaleKey.self] }
    set { self[TextScaleKey.self] = newValue }
  }
}

extension View {
  /// 一层投影，取 `V1.Shadow` 的值。
  func tokenShadow(_ level: (color: SwiftUI.Color, radius: CGFloat, y: CGFloat)) -> some View {
    shadow(color: level.color, radius: level.radius, x: 0, y: level.y)
  }
}
