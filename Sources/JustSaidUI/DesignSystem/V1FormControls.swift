import AppKit
import SwiftUI

/// Shared form geometry mirrors .field / .popup; call sites choose a size, never restyle the frame.
enum V1FormSize {
  /// 首页起会卡上的客户和项目用 `V1HomeFieldLabel` 那种格。其余尺寸仍用标准表单表面。
  case regular, compact, home
  var height: CGFloat {
    switch self {
    case .regular: return Tokens.V1.Size.control
    case .compact: return Tokens.V1.Size.controlSm
    case .home: return Tokens.V1.Size.homeField
    }
  }
  var inset: CGFloat { self == .compact ? Tokens.V1.Space.xs : Tokens.V1.Space.sm }
  var textStyle: Tokens.V1.TextStyle { self == .compact ? Tokens.V1.Text.meta : Tokens.V1.Text.body }
  var font: Font { textStyle.font }
  /// 输入框里一行字的高，多行框按它定最小高。
  var lineHeight: CGFloat {
    let font = NSFont.systemFont(ofSize: textStyle.size)
    return (font.ascender - font.descender + font.leading).rounded(.up)
  }
}

struct V1FormSurface: ViewModifier {
  var focused = false
  var hovered = false
  @Environment(\.isEnabled) private var enabled

  func body(content: Content) -> some View {
    content
      .background(
        hovered && enabled ? Tokens.V1.Color.paper2 : Tokens.V1.Color.raised,
        in: RoundedRectangle(cornerRadius: Tokens.V1.Radius.sm)
      )
      .overlay {
        RoundedRectangle(cornerRadius: Tokens.V1.Radius.sm)
          .strokeBorder(
            focused ? Tokens.V1.Color.focus : Tokens.V1.Color.controlRule,
            lineWidth: focused ? Tokens.V1.Size.focusWidth : Tokens.V1.Size.controlRuleWidth)
      }
      .opacity(enabled ? 1 : Tokens.V1.Feedback.disabledOpacity)
  }
}

struct V1TextField: View {
  let placeholder: String
  @Binding var text: String
  var size: V1FormSize = .regular
  var multiline = false
  var minimumLines = 1
  var focusRequested = false
  var identifier: String
  var onCommit: () -> Void = {}
  @FocusState private var focused: Bool

  var body: some View {
    TextField(
      placeholder, text: $text,
      prompt: Text(placeholder).foregroundColor(Tokens.V1.Color.ink3),
      axis: multiline ? .vertical : .horizontal
    )
    .textFieldStyle(.plain)
    .font(size.font).foregroundStyle(Tokens.V1.Color.ink)
    // 最少几行不写成 `lineLimit(3...)`：SwiftUI 预留空行时偶尔拿同页别的文字的行高（会名每行 30），
    // 框就高出一截，把下面往下顶。
    .lineLimit(multiline ? nil : 1)
    .frame(
      minHeight: multiline ? CGFloat(minimumLines) * size.lineHeight : nil, alignment: .topLeading)
    .background { if multiline { TextFieldBlankArea() } }
    .padding(.horizontal, size.inset)
    .padding(.vertical, multiline ? Tokens.V1.Space.xs : 0)
    .frame(maxWidth: .infinity, minHeight: size.height, alignment: .leading)
    .focused($focused)
    .modifier(V1FormSurface(focused: focused))
    .focusedOnAppear($focused, when: focusRequested)
    .onSubmit(onCommit)
    .onChange(of: focused) { wasFocused, isFocused in
      if wasFocused && !isFocused { onCommit() }
    }
    .accessibilityLabel(placeholder)
    .runtimeAccessibilityIdentifier(identifier)
    .runtimeAccessibilityIdentifier("\(identifier).control.input")
  }
}

/// 垫在多行输入框后面。字下面的空行不属于输入框，点或拖选时转给它，和点在字上一样。
private struct TextFieldBlankArea: NSViewRepresentable {
  func makeNSView(context: Context) -> NSView { BlankView() }
  func updateNSView(_ nsView: NSView, context: Context) {}

  private final class BlankView: NSView {
    /// 离得最近、落在这一块里的输入框。SwiftUI 的输入框左右各伸出 2。
    private var field: NSTextField? {
      let area = convert(bounds, to: nil).insetBy(dx: -4, dy: -4)
      func find(_ view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.isEditable,
          area.contains(field.convert(field.bounds, to: nil))
        {
          return field
        }
        return view.subviews.lazy.compactMap(find).first
      }
      var ancestor = superview
      while let view = ancestor {
        if let field = find(view) { return field }
        ancestor = view.superview
      }
      return nil
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .iBeam) }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
      field?.acceptsFirstMouse(for: event) ?? false
    }

    override func mouseDown(with event: NSEvent) {
      guard let field, field.isEnabled else { return super.mouseDown(with: event) }
      // 已经在输入时不再要一次焦点，免得先失焦、提交一遍。
      if field.currentEditor() == nil { window?.makeFirstResponder(field) }
      field.currentEditor()?.mouseDown(with: event)
    }
  }
}

struct V1PopupLabel: View {
  let value: String
  var placeholder = false
  var size: V1FormSize = .regular
  var symbol = "chevron.down"
  /// 值本身是提醒（详情里的「待确认」「截止待确认」）时用警示色，框下不再另写一行。
  var warns = false

  var body: some View {
    HStack(spacing: Tokens.V1.Space.xs) {
      Text(value).lineLimit(1)
        .foregroundStyle(
          placeholder ? Tokens.V1.Color.ink3 : (warns ? Tokens.V1.Color.warn : Tokens.V1.Color.ink))
      Spacer(minLength: 0)
      Image(systemName: symbol).font(Tokens.V1.Text.meta.font)
        .foregroundStyle(Tokens.V1.Color.ink3).accessibilityHidden(true)
    }
    .font(size.font)
    .padding(.leading, size.inset)
    .padding(.trailing, size == .compact ? Tokens.V1.Space.s2xs : Tokens.V1.Space.xs)
    .frame(maxWidth: .infinity, minHeight: size.height, alignment: .leading)
    .contentShape(Rectangle())
  }
}

struct V1Dropdown<Options: View>: View {
  @Environment(\.settingsCardLayout) private var settingsLayout
  let value: String
  var size: V1FormSize = .regular
  var identifier: String
  @ViewBuilder var options: () -> Options
  @State private var hovering = false
  @FocusState private var focused: Bool

  var body: some View {
    Menu(content: options) {
      if settingsLayout {
        HStack(spacing: Tokens.V1.Space.xs) {
          Text(verbatim: value).font(Tokens.V1.Text.label.font)
            .lineLimit(1).truncationMode(.middle)
            .foregroundStyle(Tokens.V1.Color.ink)
          Image(systemName: "chevron.down").font(Tokens.V1.Text.micro.font)
            .foregroundStyle(Tokens.V1.Color.ink3)
        }
        .frame(maxWidth: .infinity, minHeight: size.height, alignment: .trailing)
        // 箭头右缘贴内容右缘，悬停底向两侧各伸出一点。
        .background {
          RoundedRectangle(cornerRadius: Tokens.V1.Radius.sm)
            .fill(hovering || focused ? Tokens.V1.Color.paper2 : .clear)
            .padding(.horizontal, -Tokens.V1.Space.xs)
        }
        .contentShape(Rectangle())
        .help(value)
      } else {
        V1PopupLabel(value: value, size: size)
          .modifier(V1FormSurface(focused: focused, hovered: hovering))
      }
    }
    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
    .focused($focused)
    .onHover { hovering = $0 }
    .runtimeAccessibilityIdentifier(identifier)
    .runtimeAccessibilityIdentifier("\(identifier).control.dropdown")
  }
}

/// 首页起会卡的设置格：客户、项目、麦克风同一种。撑满给它的宽，整格可点，箭头贴右。
struct V1HomeFieldLabel: View {
  let symbol: String
  let title: String
  var showsChevron = true
  var highlighted = false

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: Tokens.V1.Radius.sm)
    HStack(spacing: Tokens.V1.Space.xs) {
      Image(systemName: symbol).foregroundStyle(Tokens.V1.Color.ink2).accessibilityHidden(true)
      Text(title).lineLimit(1).truncationMode(.tail).foregroundStyle(Tokens.V1.Color.ink)
      Spacer(minLength: 0)
      if showsChevron {
        Image(systemName: "chevron.down")
          .font(Tokens.V1.Text.micro.font)
          .foregroundStyle(Tokens.V1.Color.ink2)
          .accessibilityHidden(true)
      }
    }
    .font(Tokens.V1.Text.label.font)
    .padding(.horizontal, Tokens.V1.Space.sm)
    .frame(height: Tokens.V1.Size.homeField)
    .background(highlighted ? Tokens.V1.Color.scrim : .clear, in: shape)
    .background(Tokens.V1.Color.raised, in: shape)
    .contentShape(Rectangle())
  }
}

/// Search is local to the popover. Only selecting or explicitly creating commits a value.
struct V1ComboBox: View {
  let label: String
  let value: String
  let suggestions: [String]
  /// 选项右侧的一行灰字说明，例如负责人列表里「会议里说的」。
  var details: [String: String] = [:]
  /// 选项别的叫法：搜得到，选中后给出的仍是选项本身。
  var aliases: [String: [String]] = [:]
  var size: V1FormSize = .regular
  var homeSymbol: String? = nil
  /// 首页样式里可以不填的项：空着时写这句（如「+ 项目」），不带箭头。
  var homeEmptyTitle: String? = nil
  var identifier: String
  /// 「补全」等入口要直接展开时用，与日期框同一套请求方式。
  var focusRequested = false
  var focusRequest = 0
  /// 负责人这类「待确认」本身就在列表里的框，清除和它重复：不画「清除」，
  /// 没输入时也不画灰的「新建…」占位（ui-polish C-25）。
  var listsEmptyChoice = false
  /// 有值时把值画成警示色，见 `V1PopupLabel.warns`。
  var valueWarns = false
  /// 弹层里换成别的内容（负责人），传进去的动作会选中并收起。
  var options: ((_ select: @escaping (String) -> Void) -> AnyView)? = nil
  var onSelect: (String) -> Void
  @State private var presented = false
  @State private var hovering = false
  @FocusState private var focused: Bool

  var body: some View {
    Button {
      presented = true
    } label: {
      if size == .home, let homeSymbol {
        V1HomeFieldLabel(
          symbol: homeSymbol, title: value.isEmpty ? (homeEmptyTitle ?? "选择\(label)") : value,
          showsChevron: !value.isEmpty || homeEmptyTitle == nil, highlighted: hovering || presented
        )
        .overlay {
          if focused {
            RoundedRectangle(cornerRadius: Tokens.V1.Radius.sm)
              .strokeBorder(Tokens.V1.Color.focus, lineWidth: Tokens.V1.Size.focusWidth)
          }
        }
      } else {
        V1PopupLabel(
          value: value.isEmpty ? "选择\(label)" : value, placeholder: value.isEmpty, size: size,
          warns: valueWarns
        )
        .modifier(V1FormSurface(focused: focused || presented, hovered: hovering))
      }
    }
    .buttonStyle(.plain).focused($focused)
    .onHover { hovering = $0 }
    .accessibilityLabel("\(label)：\(value.isEmpty ? "选择或新建" : value)")
    .runtimeAccessibilityIdentifier(identifier, probeLabel: value)
    .runtimeAccessibilityIdentifier("\(identifier).control.combo")
    .onAppear { if focusRequested { presented = true } }
    .onChange(of: focusRequested) { _, value in if value { presented = true } }
    .onChange(of: focusRequest) { _, _ in if focusRequested { presented = true } }
    .popover(isPresented: $presented, arrowEdge: .bottom) {
      let select = { (value: String) in
        onSelect(value)
        presented = false
      }
      if let options {
        options(select)
      } else {
        V1ComboOptions(
          label: label, value: value, suggestions: suggestions, details: details, aliases: aliases,
          listsEmptyChoice: listsEmptyChoice, isHome: size == .home, identifier: identifier, onSelect: select)
      }
    }
  }
}

struct V1ComboOptions: View {
  let label: String
  let value: String
  let suggestions: [String]
  var details: [String: String] = [:]
  var aliases: [String: [String]] = [:]
  var listsEmptyChoice = false
  /// 只能从列表里选，不给「新建」「清除」。
  var onlyExisting = false
  var isHome = false
  let identifier: String
  var onSelect: (String) -> Void
  @State private var query = ""
  @State private var listHeight: CGFloat = 0
  @Environment(\.dismiss) private var dismiss

  private var name: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
  // 搜索前缀可能只是为了筛选，首页有匹配项时需点选带名称的新建动作。
  private var createOnReturn: Bool { !onlyExisting && !name.isEmpty && (!isHome || matches.isEmpty) }
  private var matches: [String] {
    suggestions.filter { name.isEmpty || $0.localizedStandardContains(name) || matchedAlias($0) != nil }
  }

  /// 名字对不上、靠它搜到的那个叫法。写在行尾，免得看不出为什么出现。
  private func matchedAlias(_ option: String) -> String? {
    guard !name.isEmpty, !option.localizedStandardContains(name) else { return nil }
    return aliases[option]?.first { $0.localizedStandardContains(name) }
  }

  /// 打的字正好是一个选项，或正好是唯一一个选项的叫法。
  private var exact: String? {
    if suggestions.contains(name) { return name }
    let owners = suggestions.filter { aliases[$0]?.contains(name) == true }
    return owners.count == 1 ? owners[0] : nil
  }

  var body: some View {
    let showsReturn = isHome && createOnReturn
    VStack(alignment: .leading, spacing: Tokens.V1.Space.xs) {
      V1TextField(
        placeholder: onlyExisting ? "搜索\(label)" : "搜索或新建\(label)", text: $query, focusRequested: true,
        identifier: "\(identifier).search", onCommit: {}
      )
      .onSubmit {
        if let exact {
          onSelect(exact)
        } else if createOnReturn {
          onSelect(name)
        }
      }
      ScrollView {
        VStack(spacing: Tokens.V1.Space.s3xs) {
          ForEach(matches, id: \.self) { option in
            Button {
              onSelect(option)
            } label: {
              HStack {
                Text(option)
                Spacer(minLength: Tokens.V1.Space.xs)
                if let detail = details[option] ?? matchedAlias(option) {
                  Text(detail).font(Tokens.V1.Text.meta.font).foregroundStyle(Tokens.V1.Color.ink3)
                }
                if option == value { Image(systemName: "checkmark") }
              }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.v1Quiet)
            .runtimeAccessibilityIdentifier("\(identifier).option.\(option)")
          }
          if matches.isEmpty && !showsReturn {
            Text("没有匹配的\(label)").font(Tokens.V1.Text.meta.font)
              .foregroundStyle(Tokens.V1.Color.ink3)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
        }
        // 偏好值传不出 macOS 的 ScrollView，直接量内容高度。
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
      }
      // 列表按内容收放（最多 side-w 高再滚动），输入新名字时弹层跟着变矮，不留一块空白。
      .frame(height: min(listHeight, Tokens.V1.Size.sideWidth))
      let canCreate = !name.isEmpty && !suggestions.contains(name)
      let showsCreate = onlyExisting ? false : isHome ? canCreate : (!listsEmptyChoice || !name.isEmpty)
      let showsClear = !onlyExisting && !listsEmptyChoice && !value.isEmpty
      if !showsReturn && (showsCreate || showsClear) { Divider() }
      if showsCreate {
        Button { onSelect(name) } label: {
          HStack(spacing: Tokens.V1.Space.xs) {
            Text(name.isEmpty ? "新建\(label)…" : "新建「\(name)」")
            if showsReturn { Image(systemName: "return").accessibilityHidden(true) }
          }
        }
        .buttonStyle(.v1Quiet)
        .disabled(!canCreate)
        .runtimeAccessibilityIdentifier("\(identifier).create")
      }
      if showsClear {
        Button("清除\(label)") { onSelect("") }.buttonStyle(.v1Quiet)
          .runtimeAccessibilityIdentifier("\(identifier).clear")
      }
    }
    .padding(Tokens.V1.Space.sm)
    .frame(width: Tokens.V1.Size.sideWidth)
    .background(Tokens.V1.Color.raised)
    .onExitCommand { dismiss() }
    .runtimeAccessibilityIdentifier("\(identifier).options")
  }
}

/// 补充记录和提问共用的输入框尾部操作。回车与按钮走同一提交入口。
struct V1SubmitButton: View {
  let title: String
  let enabled: Bool
  let action: () -> Void
  @Environment(\.isEnabled) private var isEnabled

  var body: some View {
    let enabled = enabled && isEnabled
    Button(action: action) {
      Image(systemName: "arrow.up")
        .font(Tokens.V1.Text.strong.font)
        .frame(width: Tokens.V1.Size.controlSm, height: Tokens.V1.Size.controlSm)
        .foregroundStyle(enabled ? Tokens.V1.Color.accentInk : Tokens.V1.Color.disabledInk)
        .background(enabled ? Tokens.V1.Color.accent : Tokens.V1.Color.paper2, in: Circle())
    }
    // 底色自己画，不用会再淡一次的 `.plain`。
    .buttonStyle(SegmentButtonStyle())
    .help(title)
    .accessibilityLabel(Text(title))
    .disabled(!enabled)
  }
}
