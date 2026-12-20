import AppKit
import SwiftUI

/// 两张原图随应用打包。离屏图册从 Support/Assets 注入同一份资源。
@MainActor
public enum HomeEntryArtwork {
  public static var image: NSImage? = Bundle.main.image(forResource: "HomeEntryBackground")
  public static var findImage: NSImage? = Bundle.main.image(forResource: "HomeFindBackground")
}

/// 左侧留给会名与来源，右侧的静态线稿只表示声音，不表示正在收音。
struct HomeEntryBackground: View {
  let isRecording: Bool
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    GeometryReader { proxy in
      let size = proxy.size
      let voiceWidth = size.width * Tokens.V1.Size.homeVoiceWidth
      let voiceHeight = min(size.height, Tokens.V1.Size.homeEntryMinHeight)
        * Tokens.V1.Size.homeVoiceHeight
      let readingWidth = Tokens.V1.Size.meetingTitleMaxWidth + Tokens.V1.Space.xl
        + Tokens.V1.Space.xs
      let available = isRecording ? max(0, size.width - readingWidth) : voiceWidth
      let scale = voiceWidth > 0 ? min(1, available / voiceWidth) : 0
      ZStack(alignment: .topTrailing) {
        LinearGradient(
          colors: [Tokens.V1.Color.entryStart, Tokens.V1.Color.entryEnd],
          startPoint: .leading, endPoint: .trailing)
        ZStack {
          if let image = HomeEntryArtwork.image {
            artwork(image, size: size, alignment: .topLeading)
              .runtimeAccessibilityIdentifier("home.start-artwork")
          }
          if let image = HomeEntryArtwork.findImage {
            artwork(image, size: size, alignment: .center)
              .mask(
                LinearGradient(
                  colors: [.clear, .clear, .white, .white], startPoint: .leading, endPoint: .trailing)
              )
              .runtimeAccessibilityIdentifier("home.find-artwork")
          }
        }
        .compositingGroup()
        .opacity(scheme == .dark ? Tokens.V1.Feedback.entryWash : 1)
        HomeVoiceLinework()
          .frame(width: voiceWidth * scale, height: voiceHeight * scale)
          .frame(height: voiceHeight)
          .padding(.top, Tokens.V1.Space.xs)
      }
    }
    .clipShape(RoundedRectangle(cornerRadius: Tokens.V1.Radius.panel))
    // 仅裁切图像并不会缩小 SwiftUI 的命中范围。所有图层都不参与点击或拖放。
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }

  private func artwork(_ image: NSImage, size: CGSize, alignment: Alignment) -> some View {
    Image(nsImage: image)
      .resizable()
      .scaledToFill()
      .frame(width: size.width, height: size.height, alignment: alignment)
      .clipped()
  }
}

private struct HomeVoiceLinework: View {
  var body: some View {
    Canvas { context, size in
      let color = Tokens.V1.Color.accent
      let gradient = Gradient(stops: [
        .init(color: color.opacity(0), location: 0),
        .init(color: color.opacity(0.46), location: 0.34),
        .init(color: color.opacity(0.78), location: 0.65),
        .init(color: Tokens.V1.Color.find.opacity(0.46), location: 1),
      ])
      let transform = CGAffineTransform(scaleX: size.width / 420, y: size.height / 210)
      context.stroke(
        Self.ribbon.applying(transform),
        with: .linearGradient(gradient, startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0)),
        lineWidth: Tokens.V1.Size.controlRuleWidth)
    }
  }

  // 选定稿中的矢量原图，420 × 210。每段的首控制点是上一段末控制点的镜像。
  private static let ribbon = Path { path in
    for index in 0...26 {
      let t = CGFloat(index) / 26
      path.move(to: CGPoint(x: 0, y: 108))
      path.addCurve(
        to: CGPoint(x: 124, y: 106 - 5 * t),
        control1: CGPoint(x: 66, y: 108), control2: CGPoint(x: 76, y: 101 - 45 * t))
      path.addCurve(
        to: CGPoint(x: 247, y: 86 + 27 * t),
        control1: CGPoint(x: 172, y: 111 + 35 * t), control2: CGPoint(x: 193, y: 197 - 117 * t))
      path.addCurve(
        to: CGPoint(x: 440, y: 115 - 34 * t),
        control1: CGPoint(x: 301, y: -25 + 171 * t), control2: CGPoint(x: 340, y: 4 + 178 * t))
    }
  }
}
