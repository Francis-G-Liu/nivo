import SwiftUI
import UniformTypeIdentifiers

/// Settings › Local Files: the folders whose files the chat may search. The owner adds a folder from
/// Files, Nivo indexes it on this iPhone, and only files in that index can be found in chat.
struct LocalFilesView: View {
    @State private var index = LocalFileIndex.shared
    @State private var adding = false
    @State private var problem: String?

    var body: some View {
        Form {
            Section {
                LabeledContent("Indexed Files") {
                    Text(verbatim: "\(index.files.count)").monospacedDigit()
                }
                LabeledContent("Status") { Text(statusKey).foregroundStyle(statusColor) }
                if let built = index.builtAt {
                    LabeledContent("Last Built") {
                        Text(built.formatted(.dateTime.month(.abbreviated).day().hour().minute().locale(AppLocalization.locale)))
                            .foregroundStyle(Color(.secondaryLabel))
                    }
                }
            } header: {
                SettingsHeader("Local Files")
            } footer: {
                Text("Only files in this index can be found in chat. Nivo reads them on this iPhone and never uploads them.")
                    .settingsFooter()
            }

            Section {
                ForEach(index.roots) { root in
                    LabeledContent {
                        Image(systemName: "folder").foregroundStyle(Color(.secondaryLabel))
                    } label: {
                        Text(verbatim: root.name).lineLimit(1)
                    }
                    .swipeActions {
                        Button("Remove", role: .destructive) {
                            index.removeRoot(root.id)
                            Task { await index.rebuild() }
                        }
                    }
                }
                Button {
                    adding = true
                } label: {
                    Label { Text("Add Folder") } icon: {
                        Image(systemName: "plus.circle.fill").foregroundStyle(.blue)
                    }
                }
                .disabled(index.phase == .building)
            } header: {
                SettingsHeader("Indexed Folders")
            } footer: {
                Text("Add folders from Files. Nivo indexes their names and readable text so the chat can search them.")
                    .settingsFooter()
            }

            Section {
                Button {
                    Task { await index.rebuild() }
                } label: {
                    Label("Rebuild Index", systemImage: "arrow.clockwise")
                }
                .disabled(index.roots.isEmpty || index.phase == .building)
            } footer: {
                Text("Rebuild after adding, removing or changing files in an indexed folder.")
                    .settingsFooter()
            }
        }
        .navigationTitle(AppLocalization.text("Local Files"))
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $adding, allowedContentTypes: [.folder], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls):
                for url in urls {
                    do { try index.addRoot(url) } catch { problem = error.localizedDescription }
                }
                Task { await index.rebuild() }
            case .failure(let error):
                problem = error.localizedDescription
            }
        }
        .alert("Could not add the folder", isPresented: Binding(
            get: { problem != nil },
            set: { if !$0 { problem = nil } }
        )) {
            Button("OK", role: .cancel) { problem = nil }
        } message: {
            Text(verbatim: problem ?? "")
        }
    }

    private var statusKey: LocalizedStringKey {
        switch index.phase {
        case .building: "Building index…"
        case .ready: "Index ready"
        case .failed: "Index failed"
        case .notBuilt: "Not built yet"
        }
    }

    private var statusColor: Color {
        switch index.phase {
        case .building: Color.secondary
        case .ready: Color.green
        case .failed: Color.red
        case .notBuilt: Color.secondary
        }
    }
}
