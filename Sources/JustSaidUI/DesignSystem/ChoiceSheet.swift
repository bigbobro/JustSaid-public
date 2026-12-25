import SwiftUI

struct ChoiceSheet<Content: View>: View {
  let title: String
  @ViewBuilder let content: () -> Content

  var body: some View {
    VStack(alignment: .leading, spacing: Tokens.V1.Space.md) {
      Text(title).font(Tokens.V1.Text.title.font)
      content()
    }
    .font(Tokens.V1.Text.body.font)
    .fixedSize(horizontal: false, vertical: true)
    .padding(Tokens.V1.Space.lg)
    .frame(width: Tokens.V1.Size.meetingEditorWidth)
    .background(Tokens.V1.Color.raised)
  }
}

struct ChoiceButton: View {
  let title: String
  let selected: Bool
  let expand: Bool
  let action: () -> Void

  init(_ title: String, selected: Bool, expand: Bool = false, action: @escaping () -> Void) {
    self.title = title
    self.selected = selected
    self.expand = expand
    self.action = action
  }

  var body: some View {
    Button(action: action) {
      HStack(spacing: Tokens.V1.Space.xs) {
        ZStack {
          if selected {
            Circle().fill(Tokens.V1.Color.accent)
            Circle().fill(Tokens.V1.Color.onPrimary).padding(Tokens.V1.Space.s2xs)
          } else {
            Circle().strokeBorder(Tokens.V1.Color.controlRule, lineWidth: Tokens.V1.Size.controlRuleWidth)
          }
        }
        .frame(width: Tokens.V1.Size.checkBox, height: Tokens.V1.Size.checkBox)
        Text(title)
        if expand { Spacer(minLength: 0) }
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }
}
