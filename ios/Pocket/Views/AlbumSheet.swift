import PhotosUI
import SwiftUI

/// Puts the picks into an album, in post order.
struct AlbumSheet: View {
    @Environment(PocketModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let picks: [String]
    let suggestedName: String

    @State private var name = ""
    @State private var isWorking = false
    @State private var failure: String?
    @State private var result: Result?

    private struct Result { let album: String; let added: Int }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Group {
                if let result { done(result) } else if model.access == .limited { limited } else { form }
            }
            .navigationTitle(result == nil ? "Add \(picks.count) to Album" : "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if result == nil { ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() } } }
            }
        }
        .presentationDetents(result == nil ? [.large] : [.medium])
        .onAppear { if name.isEmpty { name = suggestedName } }
        .alert("Not Added", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) { } message: { Text(failure ?? "") }
    }

    private var form: some View {
        Form {
            Section("New Album") {
                TextField("Name", text: $name).submitLabel(.done).accessibilityIdentifier("album name")
                Button("Create and Add") { add(to: .new(trimmed), title: trimmed) }.disabled(trimmed.isEmpty)
            }
            let albums = model.albums.filter(\.canAdd)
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
            Label(result.added == 0 ? "Already There" : result.added == 1 ? "1 Photo Added" : "\(result.added) Photos Added", systemImage: "checkmark.circle")
        } description: {
            Text(result.added < picks.count && result.added > 0 ? "The other \(picks.count - result.added) were already in “\(result.album)”." : "“\(result.album)” in Photos holds them in this order.")
        } actions: {
            Button("Done") { dismiss() }.buttonStyle(.glassProminent).tint(.louppeFilledAccent)
        }
    }

    private var limited: some View {
        ContentUnavailableView {
            Label("Albums Need Full Access", systemImage: "rectangle.stack.badge.plus")
        } description: {
            Text("With access to selected photos only, iOS does not let Louppe Pocket make albums. Your picks are kept.")
        } actions: {
            SettingsButton()
        }
    }

    private func add(to target: PhotoLibrary.AlbumTarget, title: String) {
        isWorking = true
        Task {
            do { result = Result(album: title, added: try await PhotoLibrary.add(picks, to: target).added) } catch { failure = error.localizedDescription }
            isWorking = false
        }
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
            Text("\(album.count)").foregroundStyle(.secondary).monospacedDigit()
        }
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(album.title), \(album.count) photos")
    }
}

struct SettingsButton: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        Button("Open Settings") { URL(string: UIApplication.openSettingsURLString).map { openURL($0) } }.buttonStyle(.glass)
    }
}
