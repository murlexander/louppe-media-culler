import PhotosUI
import SwiftUI

/// Puts the photos marked Yes into an album, in his order.
struct AlbumSheet: View {
    @Environment(LouppeModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let picks: [String]
    let suggestedName: String
    var videos: Set<String> = []
    /// Every pick is in the album. Told what to say about it, and closes the sheet.
    let added: (String) -> Void

    @State private var name = ""
    @State private var selection: TextSelection?
    @FocusState private var isNaming: Bool
    /// The album he added to last is the likeliest one, so it stands first.
    @State private var last = UserDefaults.standard.string(forKey: lastKey)
    private static let lastKey = "last album"
    @State private var isWorking = false
    @State private var failure: String?
    @State private var result: Result?

    /// An album of the same name that he has not been asked about.
    @State private var twin: PhotoLibrary.Album?

    struct Result { let name: String; let what: PhotoLibrary.Added; var hasVideos = false }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Group {
                if let result { done(result) } else if model.access == .limited { limited } else { form }
            }
            .moves(with: result == nil)
            .navigationTitle(result == nil ? "Add \(picks.count) to Album" : "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if result == nil { ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() }.keyboardShortcut(.cancelAction) } }
                // A long post takes Photos a while, and the rows are off until then.
                if isWorking { ToolbarItem(placement: .confirmationAction) { ProgressView() } }
            }
        }
        .buttonBorderShape(.capsule)
        // Glass at half height, and room for all albums above that.
        .presentationDetents(result == nil ? [.medium, .large] : [.medium])
        .onAppear { if name.isEmpty { name = suggestedName }; twin = namesake }
        .onChange(of: name) { twin = namesake }
        .alert("Not Added", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) { } message: { Text(failure ?? "") }
    }

    private var form: some View {
        Form {
            Section("New Album") {
                // The first letter takes the place of the whole name.
                TextField("Name", text: $name, selection: $selection).focused($isNaming).submitLabel(.done).onSubmit(create).accessibilityIdentifier("album name")
                    .onChange(of: isNaming) { if isNaming { selection = TextSelection(range: name.startIndex..<name.endIndex) } }
                if let twin {
                    Text("You already have an album “\(twin.title)” with \(twin.words).").foregroundStyle(Color.quiet)
                    Button("Add to It") { add(to: .existing(twin.id), title: twin.title) }
                    Button("Make a Second One") { add(to: .new(trimmed), title: trimmed) }
                } else {
                    Button("Create and Add") { create() }.disabled(trimmed.isEmpty)
                }
            }
            let all = model.albums.filter(\.canAdd), albums = all.filter { $0.id == last } + all.filter { $0.id != last }
            if !albums.isEmpty {
                Section("My Albums") {
                    ForEach(albums) { album in
                        Button { add(to: .existing(album.id), title: album.title) } label: { AlbumRow(album: album) }.buttonStyle(.plain)
                    }
                }
            }
        }
        .disabled(isWorking)
    }

    private func done(_ result: Result) -> some View {
        ContentUnavailableView {
            Label { Text(result.title) } icon: { DrawnSymbol(name: "checkmark.circle") }
        } description: {
            Text(result.details).foregroundStyle(Color.quiet)
        } actions: {
            Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).tint(.louppeFilledAccent)
        }
    }

    private var namesake: PhotoLibrary.Album? {
        model.albums.first { $0.canAdd && $0.title.compare(trimmed, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
    }

    private var limited: some View {
        ContentUnavailableView {
            Label("Albums Need Full Access", systemImage: "rectangle.stack.badge.plus")
        } description: {
            Text("With access to selected photos only, iOS does not let Louppe make albums. Your marks are kept.").foregroundStyle(Color.quiet)
        } actions: {
            SettingsButton()
        }
    }

    /// Asks Photos once more, since the list may be a moment old. With an album of this name in sight he has two
    /// buttons to choose from, and Return is no answer.
    private func create() {
        let title = trimmed
        guard !title.isEmpty, twin == nil, !isWorking else { return }
        isWorking = true
        Task {
            twin = await Task.detached { PhotoLibrary.album(named: title) }.value
            isWorking = false
            if twin == nil { add(to: .new(title), title: title) }
        }
    }

    private func add(to target: PhotoLibrary.AlbumTarget, title: String) {
        isWorking = true
        Task {
            do {
                let what = try await PhotoLibrary.add(picks, to: target)
                UserDefaults.standard.set(what.album, forKey: Self.lastKey)
                let result = Result(name: title, what: what, hasVideos: picks.contains(where: videos.contains))
                if what.added > 0, what.missing == 0 {
                    model.reached(.firstFinish)
                    // The rows stay off while the sheet closes, or a second tap would make a second album.
                    return added(result.line)
                }
                self.result = result
            } catch { failure = error.localizedDescription }
            isWorking = false
        }
    }
}

extension AlbumSheet.Result {
    /// Said on the screen below when every pick is in the album. What went another way has a page to read.
    var line: String {
        let there = what.present == 0 ? "" : what.present == 1 ? ", 1 was there already" : ", \(what.present) were there already"
        return "\(what.added) added to “\(name)”\(there)" + (what.added + what.present > 1 && !what.isInOrder ? ". The album keeps its own order." : "")
    }

    var title: String {
        switch what.added {
        case 0: "Nothing New to Add"
        case 1: hasVideos ? "1 Added" : "1 Photo Added"
        default: hasVideos ? "\(what.added) Added" : "\(what.added) Photos Added"
        }
    }

    /// Each sentence is there only when it is true.
    var details: String {
        var lines: [String] = []
        if what.present > 0 {
            if what.added == 0 {
                lines.append(what.present == 1 ? "It is already in “\(name)”." : "All \(what.present) are already in “\(name)”.")
            } else {
                lines.append(what.present == 1 ? "Another was already in “\(name)”." : "\(what.present) others were already in “\(name)”.")
            }
        }
        if what.missing > 0 { lines.append(what.missing == 1 ? "One is no longer in your library." : "\(what.missing) are no longer in your library.") }
        if what.added > 0, what.present == 0 { lines.insert(what.added == 1 ? "It is in “\(name)”." : "They are in “\(name)”.", at: 0) }
        if what.added + what.present > 1, !what.isInOrder { lines.append("The album keeps its own order.") }
        return lines.joined(separator: " ")
    }
}

struct AlbumRow: View {
    let album: PhotoLibrary.Album

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let cover = album.cover { LibraryImage(id: cover, size: .tile(200)) } else { Color(uiColor: .secondarySystemFill) }
            }
            .frame(width: 48, height: 48).clipShape(.rect(cornerRadius: 8))
            Text(album.title)
            Spacer()
            Text("\(album.count)").foregroundStyle(Color.quiet).monospacedDigit()
        }
        .contentShape(.rect)
        .pointed(.rect(cornerRadius: 8, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(album.title), \(album.words)")
    }
}

struct SettingsButton: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        Button("Open Settings") { URL(string: UIApplication.openSettingsURLString).map { openURL($0) } }.buttonStyle(.bordered).tint(.primary)
    }
}
