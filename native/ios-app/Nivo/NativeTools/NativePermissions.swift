import CoreBluetooth
import Contacts
import EventKit
import HealthKit
import MediaPlayer
import SwiftUI

/// One of the seven iPhone permissions behind Nivo's native tools, as Settings › Connectors ›
/// System Permissions lists it: what it is for, where it stands, and the one thing iOS allows next.
///
/// Calendar, Reminders, Contacts, Bluetooth and Apple Music report their own state. HealthKit never
/// tells an app whether reads were allowed and HomeKit never reports its own, so those two say when
/// they were asked and point at the app that does know.
enum NativePermission: String, CaseIterable, Identifiable {
    case calendar, reminders, contacts, health, home, bluetooth, music

    var id: String { rawValue }

    var title: LocalizedStringResource {
        switch self {
        case .calendar: return LocalizedStringResource("Calendar")
        case .reminders: return LocalizedStringResource("Reminders")
        case .contacts: return LocalizedStringResource("Contacts")
        case .health: return LocalizedStringResource("Health")
        // "Home" is the app's own home page in the catalogue; the Home app is named apart.
        case .home: return LocalizedStringResource("Home App")
        case .bluetooth: return LocalizedStringResource("Bluetooth")
        case .music: return LocalizedStringResource("Apple Music")
        }
    }

    var caption: LocalizedStringKey {
        switch self {
        case .calendar: return "Events and schedules: list, add, change and delete."
        case .reminders: return "Reminders and memos: list, add, complete and delete."
        case .contacts: return "People: search, read and add."
        case .health: return "Steps, heart rate, sleep, water and weight."
        case .home: return "Homes, accessories and scenes."
        case .bluetooth: return "Scan for nearby devices; never connects or pairs."
        case .music: return "The music library on this iPhone and playback."
        }
    }

    var symbol: String {
        switch self {
        case .calendar: return "calendar"
        case .reminders: return "checklist"
        case .contacts: return "person.crop.circle"
        case .health: return "heart.text.square"
        case .home: return "house"
        case .bluetooth: return "antenna.radiowaves.left.and.right"
        case .music: return "music.note"
        }
    }

    @MainActor var status: NativePermissionStatus {
        switch self {
        case .calendar:
            switch EKEventStore.authorizationStatus(for: .event) {
            case .fullAccess, .writeOnly: return .allowed
            case .notDetermined: return .notAsked
            case .denied, .restricted: return .denied
            @unknown default: return .denied
            }
        case .reminders:
            switch EKEventStore.authorizationStatus(for: .reminder) {
            case .fullAccess, .writeOnly: return .allowed
            case .notDetermined: return .notAsked
            case .denied, .restricted: return .denied
            @unknown default: return .denied
            }
        case .contacts:
            switch CNContactStore.authorizationStatus(for: .contacts) {
            case .authorized, .limited: return .allowed
            case .notDetermined: return .notAsked
            case .denied, .restricted: return .denied
            @unknown default: return .denied
            }
        case .health:
            guard HKHealthStore.isHealthDataAvailable() else { return .unavailable }
            // A signature without Health cannot be given the permission at all: iOS ignores the
            // request and shows no sheet, so the row says so instead of waiting for one.
            guard !NativePermissionMemory.wasToldMissingCapability(.health) else { return .unavailable }
            // HealthKit reports the share answer only and reveals nothing about reads, so the probe
            // asks iOS whether a sheet is still owed and says when it was asked otherwise.
            return HealthPermissionProbe.status ?? (NativePermissionMemory.wasAsked(.health) ? .asked : .notAsked)
        case .home:
            // HomeKit never reports its own authorization, so the page only knows whether it asked.
            return NativePermissionMemory.wasAsked(.home) ? .asked : .notAsked
        case .bluetooth:
            switch CBCentralManager.authorization {
            case .allowedAlways: return .allowed
            case .denied, .restricted: return .denied
            case .notDetermined:
                // The simulator has no Bluetooth radio: asking can never be answered there.
                if NativePermissionMemory.wasAsked(.bluetooth), BluetoothRadio.shared.state == .unsupported {
                    return .unavailable
                }
                return .notAsked
            @unknown default: return .notAsked
            }
        case .music:
            switch MPMediaLibrary.authorizationStatus() {
            case .authorized: return .allowed
            case .notDetermined: return .notAsked
            case .denied, .restricted: return .denied
            @unknown default: return .denied
            }
        }
    }

    /// Asks iOS for this permission now. Each call is what the tool would do on its first use, so
    /// the page and the chat raise the same prompt. A nil answer means the request went through; a
    /// string is what the owner has to know instead, because this install cannot be asked.
    @MainActor func request() async -> String? {
        switch self {
        case .calendar:
            _ = try? await NativeEventStore.shared.requestFullAccessToEvents()
        case .reminders:
            _ = try? await NativeEventStore.shared.requestFullAccessToReminders()
        case .contacts:
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                ContactsTool.store.requestAccess(for: .contacts) { _, _ in continuation.resume() }
            }
        case .health:
            // HealthKit answers a request two ways that look the same on this page: a sheet the owner
            // can answer, or silence because this signature carries no Health capability. The error
            // is the only evidence of the second, so it is read and shown rather than swallowed.
            do {
                let owed = try await HealthTool.store.statusForAuthorizationRequest(toShare: HealthTool.shareTypes,
                                                                                    read: HealthTool.readTypes)
                guard owed == .shouldRequest else {
                    NativePermissionMemory.markAsked(.health)
                    await HealthPermissionProbe.refresh()
                    return AppLocalization.text("iOS already answered for Health, so it asks no more. Change it in the Health app, under Sharing, Apps, Nivo.")
                }
                try await HealthTool.store.requestAuthorization(toShare: HealthTool.shareTypes,
                                                                read: HealthTool.readTypes)
                NativePermissionMemory.markAsked(.health)
                await HealthPermissionProbe.refresh()
            } catch {
                AppLog.shared.add("health", "authorization: \(error.localizedDescription)")
                if nativeMissingCapability(error) {
                    NativePermissionMemory.markToldMissingCapability(.health)
                    await HealthPermissionProbe.refresh()
                    return AppLocalization.text("This build was signed without the Health capability, so iOS has nothing to ask. Sign it with a profile that includes Health, then try again.")
                }
                await HealthPermissionProbe.refresh()
                return error.localizedDescription
            }
        case .home:
            _ = await HomeHub.shared.ready(timeout: 12)
            NativePermissionMemory.markAsked(.home)
        case .bluetooth:
            _ = await BluetoothRadio.shared.ready()
            NativePermissionMemory.markAsked(.bluetooth)
        case .music:
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                MPMediaLibrary.requestAuthorization { _ in continuation.resume() }
            }
        }
        return nil
    }
}

enum NativePermissionStatus: Equatable {
    /// iOS has not been asked yet; this page can ask.
    case notAsked
    /// Asked, and iOS keeps the answer to itself (Health reads, Home).
    case asked
    case allowed
    case denied
    /// The iPhone or the build cannot offer it at all.
    case unavailable

    var label: LocalizedStringResource {
        switch self {
        case .notAsked: return LocalizedStringResource("Not Asked")
        case .asked: return LocalizedStringResource("Asked")
        case .allowed: return LocalizedStringResource("Allowed")
        case .denied: return LocalizedStringResource("Denied")
        case .unavailable: return LocalizedStringResource("Unavailable")
        }
    }

    var isAllowed: Bool { self == .allowed }
}

/// What HealthKit will say about the permission, asked afresh each time the page opens: whether a
/// sheet is still owed, and whether the share answer was a refusal. Reads stay invisible either way.
@MainActor
enum HealthPermissionProbe {
    private(set) static var status: NativePermissionStatus?

    static func refresh() async {
        guard HKHealthStore.isHealthDataAvailable() else {
            status = .unavailable
            return
        }
        guard !NativePermissionMemory.wasToldMissingCapability(.health) else {
            status = nil
            return
        }
        if HealthTool.store.authorizationStatus(for: HealthTool.water) == .sharingDenied {
            status = .denied
            return
        }
        do {
            let owed = try await HealthTool.store.statusForAuthorizationRequest(toShare: HealthTool.shareTypes,
                                                                                read: HealthTool.readTypes)
            switch owed {
            case .shouldRequest: status = .notAsked
            case .unnecessary: status = .asked
            default: status = nil
            }
        } catch {
            AppLog.shared.add("health", "status: \(error.localizedDescription)")
            if nativeMissingCapability(error) {
                NativePermissionMemory.markToldMissingCapability(.health)
            }
            status = nil
        }
    }
}

/// The answers iOS keeps to itself are remembered here, so the page can tell "never asked" from
/// "asked and answered", and from "this build cannot carry it at all".
enum NativePermissionMemory {
    private static func key(_ permission: NativePermission) -> String {
        "nativePermissionAsked.\(permission.rawValue)"
    }

    private static func missingKey(_ permission: NativePermission) -> String {
        "nativePermissionMissingCapability.\(permission.rawValue)"
    }

    static func wasAsked(_ permission: NativePermission) -> Bool {
        UserDefaults.standard.bool(forKey: key(permission))
    }

    static func markAsked(_ permission: NativePermission) {
        UserDefaults.standard.set(true, forKey: key(permission))
    }

    /// iOS answered a request by naming a missing entitlement: no prompt can ever appear here, and
    /// asking again would only fail the same way.
    static func wasToldMissingCapability(_ permission: NativePermission) -> Bool {
        UserDefaults.standard.bool(forKey: missingKey(permission))
    }

    static func markToldMissingCapability(_ permission: NativePermission) {
        UserDefaults.standard.set(true, forKey: missingKey(permission))
    }
}
