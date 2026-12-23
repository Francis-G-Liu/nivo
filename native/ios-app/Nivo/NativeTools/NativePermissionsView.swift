import SwiftUI
import UIKit

/// Settings › Connectors › System Permissions: the seven iPhone permissions behind Nivo's own tools
/// (calendar, reminders, contacts, health, home, Bluetooth, music) with where each one stands and the
/// one thing iOS allows next — ask, or open the place the owner changes it.
struct NativePermissionsView: View {
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var statuses: [NativePermission: NativePermissionStatus] = [:]
    @State private var asking: NativePermission?
    /// What the owner has to know instead of a sheet: a signature without the capability, an answer
    /// iOS already has, or an error Health returned.
    @State private var problem: String?
    /// Health needs HealthKit, which a free-Apple-ID signature cannot carry; the shortcut setup is
    /// what turns its row into something useful there.
    @State private var healthGuide = false

    var body: some View {
        List {
            Section {
                ForEach(NativePermission.allCases) { permission in
                    Button { act(permission) } label: { row(permission) }
                        .accessibilityIdentifier("permissions.\(permission.rawValue)")
                }
            } footer: {
                Group {
                    Text("iOS asks for a permission the first time Nivo uses it, so the prompts arrive on their own. This page asks in advance. Health and Home never tell Nivo whether reading was allowed; those two show when they were asked, and their own apps show the answer.")
                }
                .settingsFooter()
            }
        }
        .navigationTitle(AppLocalization.text("System Permissions"))
        .navigationBarTitleDisplayMode(.inline)
        .task { await refresh() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await refresh() } }
        }
        .alert(AppLocalization.text("Cannot Ask Yet"), isPresented: Binding(get: { problem != nil },
                                                                         set: { if !$0 { problem = nil } })) {
            Button("OK", role: .cancel) { problem = nil }
        } message: {
            Text(problem ?? "")
        }
        .sheet(isPresented: $healthGuide) {
            HealthShortcutGuide()
        }
    }

    private func row(_ permission: NativePermission) -> some View {
        let status = statuses[permission] ?? .notAsked
        let value = asking == permission
            ? AppLocalization.text("Asking…")
            : AppLocalization.text(status.label)
        let accessory: SettingsRow.Accessory? = switch status {
        case .allowed: .done
        case .denied: .leaves
        default: nil
        }
        return SettingsRow(title: "",
                           verbatimTitle: AppLocalization.text(permission.title),
                           caption: permission.caption,
                           symbol: permission.symbol,
                           value: value,
                           warns: status == .denied,
                           accessory: accessory)
    }

    /// A row asks once, opens what changes it after a refusal, and explains itself when iOS will not
    /// ask at all.
    private func act(_ permission: NativePermission) {
        guard asking == nil else { return }
        switch statuses[permission] ?? .notAsked {
        case .allowed:
            return
        case .unavailable:
            // Health's way out is the shortcut setup, not a sentence about a missing service.
            if permission == .health {
                healthGuide = true
            } else {
                problem = AppLocalization.text("This iPhone cannot offer this permission to Nivo: iOS has no such service here, or this build was signed without the capability it needs.")
            }
        case .denied, .asked:
            open(permission)
        case .notAsked:
            asking = permission
            Task {
                let message = await permission.request()
                asking = nil
                await refresh()
                // A signature that cannot carry Health learns so from the failed request; the guide
                // is the useful answer, not HealthKit's own wording.
                if permission == .health, NativePermissionMemory.wasToldMissingCapability(.health) {
                    healthGuide = true
                } else {
                    problem = message
                }
            }
        }
    }

    /// Where the owner changes what iOS already answered: Health keeps its own page, the rest are
    /// Nivo's page in Settings.
    private func open(_ permission: NativePermission) {
        let address = permission == .health
            ? URL(string: "x-apple-health://")
            : URL(string: UIApplication.openSettingsURLString)
        if let address { openURL(address) }
    }

    private func refresh() async {
        statuses = Dictionary(uniqueKeysWithValues: NativePermission.allCases.map { ($0, $0.status) })
        await HealthPermissionProbe.refresh()
        statuses[.health] = NativePermission.health.status
    }
}

extension NativePermissionsView {
    /// The count the Connectors row shows beside its name, such as "3/7".
    @MainActor static var allowedSummary: String {
        let allowed = NativePermission.allCases.filter { $0.status.isAllowed }.count
        return "\(allowed)/\(NativePermission.allCases.count)"
    }
}
