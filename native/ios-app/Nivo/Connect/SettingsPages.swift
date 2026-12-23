import CoreImage.CIFilterBuiltins
import NivoCore
import SwiftUI

// The pages Settings pushes: a connector's address and its QR code, the relay, diagnostics, the log,
// the Live Activity preview, and Memory with its pages. The Settings home page that used to push
// them is gone; Nivo's profile pushes these routes itself.

/// What a Settings page is, so whichever stack pushed it draws the same page.
enum SettingsRoute: Hashable {
    case connector(ConnectorSecret), relay, diagnostics, log, activityPreview, memory
    /// A page under Memory: About You, an app, Recent Updates.
    case memoryPage(MemoryPage)
}

/// The page for a settings route, in whichever navigation stack pushed it.
struct SettingsDestination: View {
    var route: SettingsRoute
    var push: (SettingsRoute) -> Void
    var pop: () -> Void
    var body: some View {
        switch route {
        case .connector(let secret): ConnectorDetail(secret: secret, back: pop)
        case .relay: RelayView(back: pop)
        // Diagnostics pushes its own pages (Log, Live Activity Preview) and pops itself.
        case .diagnostics: DiagnosticsView(path: Binding(get: { [.diagnostics] }, set: { new in
            if new.count > 1, let last = new.last { push(last) } else if new.isEmpty { pop() }
        }))
        case .log: LogView(back: pop)
        case .memory: MemoryView(back: pop)
        case .memoryPage(let page): MemoryDestination(page: page)
        case .activityPreview: ActivityPreview()
        }
    }
}

/// The person's own relay. There is no default: until it is set, Nivo sends nothing anywhere. The
/// board does not draw this page; it is Settings' white card and footnote style.
struct RelayView: View {
    @Environment(AppModel.self) private var model
    var back: () -> Void
    @State private var text = ""
    @State private var rejected = false
    @FocusState private var focused: Bool

    var body: some View {
        Form {
            Section {
                TextField("https://nivo-relay.you.workers.dev", text: $text)
                    .font(.body.monospaced())
                    .keyboardType(.URL).textContentType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .focused($focused)
                    .submitLabel(.done).onSubmit(save)
            } header: {
                Group {
                    Text("Relay Address")
                }
                .settingsHeader()
            } footer: {
                Group {
                    if rejected {
                        Text("That is not a relay address. Enter the address deploy.sh printed, such as https://nivo-relay.you.workers.dev.").foregroundStyle(.red)
                    } else {
                        Text("Nivo has no default relay. Deploy your own to your Cloudflare account with deploy/cf-relay/deploy.sh from the Nivo repository, then enter the address it prints. Screenshots and taps pass only through that relay.")
                    }
                }
                .settingsFooter()
            }
            Section { LabeledContent("Relay", value: statusText) } header: {
                Group {
     Text("Status") 
                }
                .settingsHeader()
            }
        }
        .navigationTitle(AppLocalization.text("Relay"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Save", action: save).disabled(!canSave) } }
        .onAppear { text = model.relayAddress?.origin.absoluteString ?? ""; if model.relayAddress == nil { focused = true } }
    }

    private var canSave: Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        return !trimmed.isEmpty && trimmed != model.relayAddress?.origin.absoluteString
    }

    /// "Online", or localized "Offline: reason".
    private var statusText: String {
        Health.relayStatusText(model)
    }

    private func save() {
        rejected = !model.setRelay(text)
        if !rejected { focused = false }
    }
}

/// One agent's MCP address: a QR code, the address with its secret hidden, Copy, and Revoke.
struct ConnectorDetail: View {
    @Environment(AppModel.self) private var model
    /// As the page was opened; its name and agent are read live (`secret`), since both can change.
    var opened: ConnectorSecret
    var back: () -> Void
    @State private var copied = false
    @State private var renaming = false
    @State private var newName = ""

    init(secret: ConnectorSecret, back: @escaping () -> Void) { opened = secret; self.back = back }

    private var secret: ConnectorSecret { model.identity.secrets.first { $0.secret == opened.secret } ?? opened }

    var body: some View {
        // Rows and Add open this only once a relay is set, so the address is there.
        let url = model.connectorURL(for: secret)?.absoluteString ?? ""
        Form {
            if url.isEmpty {
                Section {
                    Text("Set your relay in Agents to get this connector’s address.").foregroundStyle(Color(.secondaryLabel))
                }
            } else {
            Section {
                if let qr = QRCode.image(url) {
                    Image(uiImage: qr).interpolation(.none).resizable().scaledToFit()
                        .frame(width: 180, height: 180).padding(16)
                        .background(.white, in: .rect(cornerRadius: 16, style: .continuous))
                        .frame(maxWidth: .infinity)
                        .accessibilityLabel(Text("QR code of the address"))
                }
                Text(verbatim: url.replacingOccurrences(of: secret.secret, with: "••••••"))
                    .font(.footnote.monospaced()).foregroundStyle(Color(.secondaryLabel)).textSelection(.disabled)
                Button(copied ? "Copied" : "Copy Address", systemImage: copied ? "checkmark" : "doc.on.doc") {
                    UIPasteboard.general.string = url
                    copied = true
                }
            } footer: {
                Group {
                    Text("Add this URL as a remote MCP server in your client. Anyone with this link can control this iPhone while Nivo is running. Keep it private, and revoke it here if compromised.")
                }
                .settingsFooter()
            }
            }
            Section {
                let recent = Array(SessionStore.shared.sessions(for: secret, among: model.identity.secrets).prefix(20))
                if recent.isEmpty {
                    Text("No agent has used this connector yet.").foregroundStyle(Color(.secondaryLabel))
                }
                ForEach(recent) { session in
                    HStack(spacing: 12) {
                        AgentBadge(name: session.client ?? "", size: 32)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: session.name).font(.allo(.body, .semibold)).lineLimit(1)
                            let line = session.lastLine
                            if !line.isEmpty { Text(verbatim: line).font(.allo(.subheadline)).foregroundStyle(Color(.secondaryLabel)).lineLimit(2) }
                        }
                        Spacer(minLength: 8)
                        Text(session.live ? AppLocalization.text(LocalizedStringResource("now")) : ChatTime.row(session.updated))
                            .font(.allo(.subheadline)).foregroundStyle(Color(.secondaryLabel))
                    }
                    .accessibilityElement(children: .combine)
                }
            } header: {
                Group {
                    Text("Recent Use")
                }
                .settingsHeader()
            }
            Section {
                LabeledContent("Added", value: secret.created.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted).locale(AppLocalization.locale)))
                Button("Revoke Access", role: .destructive) { model.revoke(secret); back() }
            }
        }
        .navigationTitle(Text(verbatim: secret.name))
        .navigationBarTitleDisplayMode(.inline)
        // The name is the title; its menu renames it, as a session's does.
        .toolbarTitleMenu {
            Button("Rename", systemImage: "pencil") { newName = secret.name; renaming = true }
        }
        .alert("Rename Agent", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Save") { model.rename(secret, to: newName) }
        } message: {
            Text("Your name stays when an agent connects through this address.")
        }
    }
}

enum QRCode {
    static func image(_ text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)),
              let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}
