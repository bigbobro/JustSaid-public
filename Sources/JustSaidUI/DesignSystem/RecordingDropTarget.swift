import SwiftUI
import UniformTypeIdentifiers

extension View {
  /// 拖入录音：恰好拖着一个文件时整块盖上落点，松手把文件交给 `onDrop`。
  /// 不是一个文件时不接收，也不出落点。挂在图标轨右边的整个内容区上。
  func recordingDropTarget(onDrop: @escaping @MainActor (URL) -> Void) -> some View {
    modifier(RecordingDropTarget(onDrop: onDrop))
  }
}

private struct RecordingDropTarget: ViewModifier {
  let onDrop: @MainActor (URL) -> Void
  @State private var isTargeted = false

  func body(content: Content) -> some View {
    content
      .overlay { if isTargeted { RecordingDropOverlay() } }
      .onDrop(of: [.fileURL], delegate: SingleFileDrop(isTargeted: $isTargeted, onDrop: onDrop))
  }
}

/// 落点的样子。不接收点击，离开或松手就撤。
struct RecordingDropOverlay: View {
  var body: some View {
    let shape = RoundedRectangle(cornerRadius: Tokens.V1.Radius.panel)
    shape.fill(Tokens.V1.Color.accentSoft)
      .overlay {
        shape.strokeBorder(
          Tokens.V1.Color.accent,
          style: StrokeStyle(
            lineWidth: Tokens.V1.Size.focusWidth, dash: [Tokens.V1.Space.xs, Tokens.V1.Space.xs]))
      }
      .overlay {
        Label("松开导入录音", systemImage: "square.and.arrow.down")
          .font(Tokens.V1.Text.title.font)
          .foregroundStyle(Tokens.V1.Color.accent)
      }
      .allowsHitTesting(false)
      .runtimeAccessibilityIdentifier("recording.drop-target")
  }
}

private struct SingleFileDrop: DropDelegate {
  @Binding var isTargeted: Bool
  let onDrop: @MainActor (URL) -> Void

  func validateDrop(info: DropInfo) -> Bool { info.itemProviders(for: [.fileURL]).count == 1 }
  func dropEntered(info: DropInfo) { isTargeted = validateDrop(info: info) }
  func dropExited(info: DropInfo) { isTargeted = false }

  func performDrop(info: DropInfo) -> Bool {
    isTargeted = false
    let providers = info.itemProviders(for: [.fileURL])
    guard providers.count == 1, let provider = providers.first else { return false }
    _ = provider.loadObject(ofClass: URL.self) { [onDrop] url, _ in
      guard let url, url.isFileURL else { return }
      Task { @MainActor in onDrop(url) }
    }
    return true
  }
}
