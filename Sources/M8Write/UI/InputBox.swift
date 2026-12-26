import SwiftUI

/// A text field that looks like one. In a grouped form, macOS draws its own without any edge until it is clicked.
struct InputBox: View {
    var label: String
    @Binding var text: String
    var prompt: String
    var isSecret: Bool
    /// More than one line makes a box that grows with its text.
    var lines: ClosedRange<Int>
    @FocusState private var isFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(_ label: String, text: Binding<String>, prompt: String = "", isSecret: Bool = false, lines: ClosedRange<Int> = 1...1) {
        self.label = label
        _text = text
        self.prompt = prompt
        self.isSecret = isSecret
        self.lines = lines
    }

    private var isTall: Bool { lines.upperBound > 1 }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        field
            .textFieldStyle(.plain)
            .labelsHidden()
            .multilineTextAlignment(.leading)
            .focused($isFocused)
            .padding(.horizontal, 10)
            .padding(.vertical, isTall ? 9 : 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .textBackgroundColor).opacity(0.7), in: shape)
            .overlay { shape.strokeBorder(isFocused ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.primary.opacity(0.16)), lineWidth: isFocused ? 1.5 : 1) }
            .contentShape(shape)
            .onTapGesture { isFocused = true }
            .animation(reduceMotion ? nil : .smooth(duration: 0.15), value: isFocused)
    }

    @ViewBuilder private var field: some View {
        if isSecret {
            SecureField(label, text: $text, prompt: Text(prompt))
        } else if isTall {
            // A text field ends on Return, and an instruction needs line breaks. The hidden copy gives the editor its height.
            Text(text.isEmpty ? prompt : text + " ")
                .lineLimit(lines).lineSpacing(2)
                .foregroundStyle(.tertiary).opacity(text.isEmpty ? 1 : 0)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .accessibilityHidden(true)
                .overlay {
                    // The editor insets its text by 5 points.
                    TextEditor(text: $text).lineSpacing(2).font(.body).scrollContentBackground(.hidden).padding(.horizontal, -5).accessibilityLabel(label)
                }
        } else {
            TextField(label, text: $text, prompt: Text(prompt))
        }
    }
}

/// A label above its field and a hint below, for sheets.
struct Labeled<Content: View>: View {
    var title: String
    var hint: String?
    var content: Content

    init(_ title: String, hint: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.hint = hint
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.callout.weight(.medium))
            content
            if let hint { Text(hint).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
        }
    }
}
