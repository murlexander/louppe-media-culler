import SwiftUI

/// What the menu bar of an iPad can do now. The screen in front says so with its keys, and the menu reads it only
/// when something changed, so that going through photos does not make the menu again.
@MainActor @Observable final class MenuBar {
    static let shared = MenuBar()

    /// The titles of the keys that would do something, and of those that are switched on.
    private(set) var possible: Set<String> = []
    private(set) var chosen: Set<String> = []
    @ObservationIgnored private weak var front: KeyView?

    func show(_ view: KeyView) {
        front = view
        let keys = view.keys
        let possible = Set(keys.filter(\.isOn).map(\.title)), chosen = Set(keys.filter(\.isChosen).map(\.title))
        if possible != self.possible { self.possible = possible }
        if chosen != self.chosen { self.chosen = chosen }
    }

    func leave(_ view: KeyView) {
        guard front === view || front == nil else { return }
        front = nil
        if !possible.isEmpty { possible = [] }
        if !chosen.isEmpty { chosen = [] }
    }

    func isFront(_ view: KeyView) -> Bool { front === view }
    func run(_ title: String) { front?.run(title) }
}

/// The menus. What can't be done now is dimmed and keeps its place. Keys without Command stay out of them: a held
/// one would mark photo after photo.
struct MenuCommands: Commands {
    var body: some Commands {
        CommandGroup(replacing: .newItem) { Item("Choose Folder…", key: "o") }
        CommandGroup(replacing: .saveItem) {
            Item("Import…", key: "e")
            Item("Add to Album…", key: "e")
            Item("Share…", key: "s")
        }
        CommandGroup(before: .toolbar) {
            Item("Larger Tiles", key: "+")
            Item("Smaller Tiles", key: "-")
            Divider()
            Choice("All")
            Choice("Photos")
            Choice("Videos")
            Divider()
            Choice("Unmarked")
            Choice("Marked Yes")
            Choice("Marked No")
            Divider()
            Choice("Group Similar")
            Divider()
        }
        CommandMenu("Photo") {
            Item("Open")
            Item("Zoom")
            Item("Play or Pause")
            Item("Mute or Unmute")
            Item("Next Photo")
            Item("Previous Photo")
            Divider()
            Item("Mark Yes")
            Item("Mark No")
            Divider()
            Item("Delete…")
            Divider()
            Item("Back", key: "[")
        }
    }

    private struct Item: View {
        let title: String
        var key: KeyEquivalent?

        init(_ title: String, key: KeyEquivalent? = nil) { (self.title, self.key) = (title, key) }

        var body: some View {
            let isOn = MenuBar.shared.possible.contains(title)
            Button(title) { MenuBar.shared.run(title) }
                .disabled(!isOn)
                // Two of them share a key, and only one of the two is ever possible.
                .keyboardShortcut(isOn ? key.map { KeyboardShortcut($0) } : nil)
        }
    }

    private struct Choice: View {
        let title: String

        init(_ title: String) { self.title = title }

        var body: some View {
            Toggle(title, isOn: Binding { MenuBar.shared.chosen.contains(title) } set: { _ in MenuBar.shared.run(title) })
                .disabled(!MenuBar.shared.possible.contains(title))
        }
    }
}
