import AppKit
import SwiftUI

/// 首页起会卡的两张背景图，浅深各一张，随 App 打包。来源、提示词和换图要求见 `docs/design-system/home-card/README.md`。
@MainActor
public enum HomeCardArtwork {
  public private(set) static var light = image(in: Bundle.main.resourceURL, "HomeCardLight")
  public private(set) static var dark = image(in: Bundle.main.resourceURL, "HomeCardDark")

  /// 检查和离屏图没有 App 包，从仓库读同一份图。读不全返回 false，调用方要当失败处理，不然看到的是回退渐变。
  public static func load(from directory: URL) -> Bool {
    light = image(in: directory, "HomeCardLight")
    dark = image(in: directory, "HomeCardDark")
    return light != nil && dark != nil
  }

  private static func image(in directory: URL?, _ name: String) -> NSImage? {
    directory.flatMap { NSImage(contentsOf: $0.appendingPathComponent("\(name).heic")) }
  }
}

/// 起会卡的背景，常态和录制中共用。换背景只改这里。
/// 图等比铺满再裁，不拉伸；渐变一直垫在下面，读不到图时露出来的是它。
struct HomeCardBackdrop: View {
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    LinearGradient(
      colors: [Tokens.V1.Color.entryStart, Tokens.V1.Color.entryEnd],
      startPoint: .topLeading, endPoint: .bottomTrailing
    )
    .overlay {
      if let image = scheme == .dark ? HomeCardArtwork.dark : HomeCardArtwork.light {
        Image(nsImage: image).resizable().interpolation(.high).scaledToFill()
      }
    }
    .clipShape(RoundedRectangle(cornerRadius: Tokens.V1.Radius.panel))
    // 只是陪衬：点击、拖窗口、拖入录音都穿过它。
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}
