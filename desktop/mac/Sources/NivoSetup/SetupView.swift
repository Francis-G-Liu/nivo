import SwiftUI
import UniformTypeIdentifiers

struct SetupView: View {
    @EnvironmentObject var model: AppModel
    @State private var handOff = false
    @State private var result: InstallAnswer?
    /// Set when the Apple Account is at its certificate limit: the question to put to the person.
    @State private var certificateQuestion: CoreError?
    @State private var checking = false
    @State private var channelError: String?

    private var installing: Bool { model.busyJobs.contains("install") }

    var body: some View {
        Form {
            HeroSection {
                PageHero(symbol: nil, title: localized("Set Up Nivo"), subtitle: localized("Nivo Setup signs Nivo with your Apple Account, installs it on your iPhone or iPad and keeps it signed."))
            }
            phoneSection
            accountSection
            appSection
            if let result { resultSection(result) }
        }
        .nivoPage()
        .task { await model.refreshChannels() }
        .alert(localized("Replace the Certificate?"), isPresented: Binding(get: { certificateQuestion != nil }, set: { if !$0 { certificateQuestion = nil } })) {
            Button(localized("Replace Certificate"), role: .destructive) {
                Task {
                    do {
                        try await model.approveCertificateReplacement()
                        await install()
                    } catch { model.report(error) }
                }
            }
            Button(localized("Cancel"), role: .cancel) {}
        } message: {
            Text(certificateQuestion?.localizedDescription ?? "")
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task { await install() }
                } label: {
                    Label(localized("Install Nivo"), systemImage: "arrow.down.app")
                }
                .disabled(!canInstall)
                .help(localized("Sign Nivo with your Apple Account and install it on the device"))
            }
        }
    }

    // MARK: iPhone

    @ViewBuilder private var phoneSection: some View {
        Section {
            if let err = model.phonesError {
                Label {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(localized("Nivo Setup can't see devices right now"))
                        Text(err.localizedDescription).font(.callout).foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "cable.connector.slash").foregroundStyle(.orange)
                }
            } else if model.phones.isEmpty {
                HStack(spacing: 14) {
                    Image(systemName: "cable.connector")
                        .font(.system(size: 26, weight: .light))
                        .foregroundStyle(Color.nivoBlue)
                        .frame(width: 40)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(localized("Connect your iPhone or iPad")).font(.headline)
                        Text(localized("Use a cable, unlock the device and tap Trust when it asks."))
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    ProgressView().controlSize(.small)
                }
                .padding(.vertical, 4)
            } else {
                if model.phones.count > 1 {
                    Picker(localized("Device"), selection: Binding(get: { model.selectedPhone?.id ?? "" }, set: { model.selectedUDID = $0 })) {
                        ForEach(model.phones) { Text($0.title).tag($0.id) }
                    }
                }
                if let row = model.selectedPhone { phoneRows(row) }
            }
        } header: {
            Text(localized("Device"))
        }
    }

    @ViewBuilder private func phoneRows(_ row: PhoneRow) -> some View {
        HStack(spacing: 14) {
            Image(systemName: deviceSymbol(row.facts?.productType, name: row.title))
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(Color.nivoBlue)
                .frame(width: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.title).font(.headline)
                if let f = row.facts {
                    Text("iOS \(f.ios) · \(f.productType)").font(.callout).foregroundStyle(.secondary)
                } else if let e = row.error {
                    Text(progressLine(e)).font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
        if let f = row.facts {
            LabeledContent(localized("Trusts This Mac")) {
                if f.pairedWithThisComputer {
                    statusText(localized("Yes"), .green)
                } else {
                    Button(localized("Pair")) { Task { await run { try await model.pair(udid: f.udid) } } }
                        .disabled(model.busyJobs.contains("pair"))
                }
            }
            LabeledContent(localized("Developer Mode")) {
                switch f.developerMode {
                case .some(true): statusText(localized("On"), .green)
                case .some(false):
                    Button(localized("Turn On…")) { Task { await run { try await model.enableDeveloperMode(udid: f.udid) } } }
                        .disabled(model.busyJobs.contains("devmode"))
                case .none: Text(localized("Checked during setup")).foregroundStyle(.secondary)
                }
            }
            if let s = model.steps["devmode"], !s.isEmpty, model.busyJobs.contains("devmode") { StepsView(steps: s) }
            if let s = model.steps["pair"], !s.isEmpty, model.busyJobs.contains("pair") { StepsView(steps: s) }
            if let r = row.record {
                LabeledContent("Nivo") {
                    statusText("\(r.version) · \(relativeDays(r))", r.daysLeft <= 2 ? .orange : .green)
                }
            }
        }
    }

    private func statusText(_ s: String, _ color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(s).foregroundStyle(.secondary)
        }
    }

    // MARK: Account

    @ViewBuilder private var accountSection: some View {
        Section(localized("Apple Account")) {
            if let a = model.account, a.signedIn {
                LabeledContent(localized("Signed In As")) { Text(a.name ?? a.appleId ?? "").foregroundStyle(.secondary) }
                if model.teams.count > 1 {
                    Picker(localized("Team"), selection: Binding(get: { a.teamId ?? model.teams.first?.teamId ?? "" }, set: { id in
                        if let t = model.teams.first(where: { $0.teamId == id }) { Task { await model.chooseTeam(t) } }
                    })) {
                        ForEach(model.teams) { t in Text(t.isFree ? localized("\(t.name) (free)") : t.name).tag(t.teamId) }
                    }
                } else if let t = model.teams.first {
                    LabeledContent(localized("Team")) { Text(t.isFree ? localized("\(t.name), free (7-day apps)") : t.name).foregroundStyle(.secondary) }
                }
                if model.account?.pendingFactor != nil {
                    Button(localized("Enter 6-Digit Verification Code…")) { model.needsCode = true }
                }
            } else if let err = model.accountError {
                VStack(alignment: .leading, spacing: 8) {
                    Label {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(localized("Could not read your saved Apple Account"))
                            if err.kind == "keychain" {
                                Text(localized("When macOS asks for keychain access, enter your Mac login password and choose “Always Allow”, then retry."))
                                    .font(.callout).foregroundStyle(.secondary)
                            }
                            Text(err.localizedDescription)
                                .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    } icon: {
                        Image(systemName: "key.slash").foregroundStyle(.orange)
                    }
                    HStack {
                        Spacer()
                        Button(localized("Retry")) { Task { await model.refreshAccount() } }
                    }
                }
            } else {
                LabeledContent(localized("Sign in with the Apple Account Nivo is signed for")) {
                    Button(localized("Sign In…")) { model.page = .account }
                }
            }
        }
    }

    // MARK: Channel and updates

    private var channelChoice: Binding<String> {
        Binding(
            get: { model.channel?.id ?? "stable" },
            set: { id in
                Task {
                    do {
                        try await model.setChannel(id)
                        model.update = nil
                        channelError = nil
                    } catch { channelError = error.localizedDescription }
                }
            }
        )
    }

    /// Downloads the newer Nivo Setup, puts it in place of this one and restarts.
    private func installUpdate() async {
        do { try await model.installUpdate() } catch { channelError = error.localizedDescription }
    }

    private func checkForUpdates() async {
        checking = true
        defer { checking = false }
        await model.refreshChannels()
        await model.refreshLatest()
        do {
            model.update = try await model.bridge.call("check_update")
            channelError = nil
        } catch { channelError = error.localizedDescription }
    }

    // MARK: App

    @ViewBuilder private var appSection: some View {
        Section {
            // What gets installed: the channel, with the release under it. Test builds and IPA
            // files are under Developer.
            Picker(selection: channelChoice) {
                ForEach(model.channels) { c in Text(c.displayTitle).tag(c.id) }
            } label: {
                Text("Nivo")
                Text(installLine)
            }
            // Nivo Setup itself.
            LabeledContent {
                if let u = model.update, u.newer {
                    Button(model.installingUpdate ? localized("Updating…") : localized("Restart to Update")) { Task { await installUpdate() } }
                        .disabled(model.installingUpdate)
                } else {
                    Button(checking ? localized("Checking…") : localized("Check for Updates")) { Task { await checkForUpdates() } }
                        .disabled(checking)
                }
            } label: {
                Text("Nivo Setup")
                Text(setupLine)
            }
            HStack {
                Menu {
                    Toggle(localized("Also Show a QR Code for Wi-Fi Pairing"), isOn: $handOff)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(localized("More install options"))
                Spacer()
                Button {
                    Task { await install() }
                } label: {
                    Text(installing ? localized("Installing…") : localized("Install Nivo")).frame(minWidth: 140)
                }
                .nivoProminentButton()
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
                .disabled(!canInstall)
            }
            if let steps = model.steps["install"], !steps.isEmpty, certificateQuestion == nil {
                JobProgress(steps: steps, running: installing, weights: JobProgress.install, doneTitle: localized("Nivo is installed"), detailsOnly: result != nil)
            }
            if let message = channelError ?? model.latestError {
                Text(message).font(.callout).foregroundStyle(.red).textSelection(.enabled)
            }
        } header: {
            Text("Nivo")
        } footer: {
            if let f = footer { Text(f).font(.footnote).foregroundStyle(.secondary) }
        }
    }

    /// The line under "Nivo": what Install will put on the device.
    private var installLine: String {
        if let latest = model.latest { return buildLine(latest) }
        return model.latestError == nil ? localized("Checking for a Nivo release…") : localized("Could Not Check for a Nivo Release")
    }

    /// The line under "Nivo Setup": its version, or what the last check found.
    private var setupLine: String {
        let version = displayVersion(model.info?.version ?? "")
        guard let update = model.update else { return version }
        return update.newer ? localized("\(version), \(displayVersion(update.latest ?? "")) is available") : localized("\(version), up to date")
    }

    /// The release Install will use; says so when the chosen channel has none and a less stable one stands in.
    private func buildLine(_ r: Release) -> String {
        let id = r.channel ?? model.channel?.id ?? ""
        let title = model.channels.first(where: { $0.id == id })?.displayTitle ?? id.capitalized
        if let chosen = model.channel, !id.isEmpty, chosen.id != id {
            return localized("\(title) \(r.version) (\(r.build)), no \(chosen.displayTitle) release yet")
        }
        return "\(r.version) (\(r.build))"
    }

    /// Why Install is not available yet, if it is not.
    private var footer: String? {
        if model.accountError != nil { return nil }
        if model.account?.signedIn != true { return localized("Sign in first. Your Apple Account password goes to Apple only.") }
        return nil
    }

    private var canInstall: Bool {
        !installing && model.selectedPhone?.facts != nil && model.account?.signedIn == true && model.latest != nil
    }

    @ViewBuilder private func resultSection(_ r: InstallAnswer) -> some View {
        let style = Date.FormatStyle(date: .abbreviated, time: .shortened).locale(SetupLocalization.shared.locale)
        let expiry = r.record.expires.formatted(style)
        Section(localized("Done")) {
            Label(localized("Nivo \(r.record.version) is on \(r.record.phoneName). It stays signed until \(expiry)."), systemImage: "checkmark.seal.fill")
                .foregroundStyle(.primary)
            ForEach(Array(r.notes.enumerated()), id: \.offset) { _, n in
                Text(progressLine(n)).font(.callout).foregroundStyle(.secondary)
            }
            Text(localized("Open Nivo on your device. If it says the developer is untrusted, go to Settings › General › VPN & Device Management and trust your Apple Account."))
                .font(.callout)
            if let h = r.handoff {
                HStack(alignment: .top, spacing: 16) {
                    QRCode(text: h.link, size: 150)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(localized("Scan with the device's Camera")).font(.headline)
                        Text(localized("Keep the device on the same Wi-Fi as this Mac. Nivo opens and saves its pairing file."))
                            .font(.callout).foregroundStyle(.secondary)
                        Button(localized("Copy Link")) { copyToPasteboard(h.link) }
                    }
                }
            }
        }
    }

    private func install() async {
        guard let phone = model.selectedPhone else { return }
        result = nil
        do {
            result = try await model.install(udid: phone.id, ipa: nil, handOff: handOff)
        } catch let e as CoreError where e.kind == "certificate_limit" {
            model.steps["install"] = []
            certificateQuestion = e
        } catch {}
    }

    private func run(_ body: () async throws -> Void) async {
        do { try await body() } catch { model.report(error) }
    }
}
