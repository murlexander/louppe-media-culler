import SwiftUI

extension Binding where Value == Bool {
    /// True while something is there to present. `onDismiss` takes it away when
    /// SwiftUI closes the alert or dialog; nothing else is ever written.
    @MainActor
    static func presence(
        _ isPresent: @escaping @MainActor () -> Bool, onDismiss: @escaping @MainActor () -> Void
    ) -> Binding<Bool> {
        Binding(get: { isPresent() }, set: { if !$0 { onDismiss() } })
    }
}
