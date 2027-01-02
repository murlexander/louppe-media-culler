import SwiftUI

/// A current value outside a grouped Form, with a neutral menu indicator.
struct ValueMenu<Selection: Hashable, Options: View>: View {
    let title: String
    let value: String
    @Binding var selection: Selection
    @ViewBuilder var options: () -> Options

    init(
        _ title: String, value: String, selection: Binding<Selection>,
        @ViewBuilder options: @escaping () -> Options
    ) {
        self.title = title
        self.value = value
        _selection = selection
        self.options = options
    }

    var body: some View {
        Menu {
            Picker(title, selection: $selection, content: options)
                .pickerStyle(.inline)
                .labelsHidden()
                // Inline choices become menu toggles; an inherited checkbox
                // style would replace their titles with checkbox images.
                .toggleStyle(.automatic)
        } label: {
            Text(verbatim: value)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .frame(minHeight: 22)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .tint(Color.secondary)
        // A native Menu can be as low as its label.
        .frame(minHeight: 22)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityValue(value)
    }
}
