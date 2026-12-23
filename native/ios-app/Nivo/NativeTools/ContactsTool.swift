import Contacts
import Foundation
import NivoCore

/// The owner's Contacts through Contacts, so a name, number or address is looked up and a new person
/// is saved as data instead of by opening Contacts and tapping its screens.
@MainActor
enum ContactsTool {
    static let name = "contacts"

    static let spec = ToolSpec(
        name: name,
        description: "The owner's own Contacts, through the system Contacts permission. action search finds people by name or organization (query, limit); get reads one person by the id an earlier answer gave; create saves a new person (givenName, familyName, organization, phone, email). Search before creating, so the same person is not saved twice. Use this instead of tapping through Contacts, and answer names, numbers and addresses only as the contact holds them.",
        schema: nativeObject([
            "action": ["type": "string", "enum": ["search", "get", "create"]],
            "query": ["type": "string", "description": "search: the name or organization the owner gave."],
            "id": ["type": "string", "description": "get: the contact id an earlier answer gave."],
            "givenName": nativeString,
            "familyName": nativeString,
            "organization": nativeString,
            "phone": ["type": "string", "description": "create: one phone number, with its country code when the owner says it."],
            "email": nativeString,
            "limit": ["type": "integer", "minimum": 1, "maximum": 50, "description": "How many people to answer, 10 unless the owner asks for another number."],
        ], ["action"]))

    static let store = CNContactStore()

    private static let keys: [CNKeyDescriptor] = [
        CNContactIdentifierKey as CNKeyDescriptor,
        CNContactGivenNameKey as CNKeyDescriptor,
        CNContactFamilyNameKey as CNKeyDescriptor,
        CNContactMiddleNameKey as CNKeyDescriptor,
        CNContactNicknameKey as CNKeyDescriptor,
        CNContactOrganizationNameKey as CNKeyDescriptor,
        CNContactJobTitleKey as CNKeyDescriptor,
        CNContactPhoneNumbersKey as CNKeyDescriptor,
        CNContactEmailAddressesKey as CNKeyDescriptor,
        CNContactPostalAddressesKey as CNKeyDescriptor,
    ]

    static func perform(_ arguments: NativeArguments) async -> NivoCore.ToolAnswer {
        guard let action = arguments.action else {
            return nativeFailure("contacts needs an action: search, get or create.")
        }
        switch action {
        case "search", "get", "create": break
        default:
            return nativeFailure("contacts has no action named \(action). Use search, get or create.")
        }
        if let refusal = await allowed() { return refusal }
        switch action {
        case "search": return search(arguments)
        case "get": return get(arguments)
        default: return create(arguments)
        }
    }

    private static func allowed() async -> NivoCore.ToolAnswer? {
        switch CNContactStore.authorizationStatus(for: .contacts) {
        case .authorized, .limited:
            return nil
        case .notDetermined:
            let granted = await withCheckedContinuation { continuation in
                store.requestAccess(for: .contacts) { granted, _ in
                    continuation.resume(returning: granted)
                }
            }
            return granted ? nil : refusal()
        case .denied, .restricted:
            return refusal()
        @unknown default:
            return refusal()
        }
    }

    private static func refusal() -> NivoCore.ToolAnswer {
        nativeFailure("Contacts access is off for Nivo. The owner can allow it in Settings › Apps › Nivo › Contacts, then ask again.")
    }

    private static func search(_ arguments: NativeArguments) -> NivoCore.ToolAnswer {
        guard let query = arguments.string("query") else {
            return nativeFailure("search needs a query: the name or organization the owner said.")
        }
        let limit = min(max(arguments.int("limit") ?? 10, 1), 50)
        let request = CNContactFetchRequest(keysToFetch: keys)
        request.predicate = CNContact.predicateForContacts(matchingName: query)
        request.sortOrder = .userDefault
        var found: [CNContact] = []
        do {
            try store.enumerateContacts(with: request) { contact, stop in
                found.append(contact)
                if found.count >= limit { stop.pointee = true }
            }
        } catch {
            return nativeFailure("Contacts could not be read: \(error.localizedDescription)")
        }
        guard !found.isEmpty else {
            return nativeAnswer("No contact matches \(query). Call search with another name, or create the person if the owner asked.")
        }
        var lines = ["Contacts matching \(query):"]
        lines.append(contentsOf: found.map(line))
        return nativeAnswer(lines.joined(separator: "\n"))
    }

    private static func get(_ arguments: NativeArguments) -> NivoCore.ToolAnswer {
        guard let id = arguments.string("id") else {
            return nativeFailure("get needs the id of the contact, as an earlier answer gave it.")
        }
        do {
            let contact = try store.unifiedContact(withIdentifier: id, keysToFetch: keys)
            return nativeAnswer("Contact:\n" + line(contact))
        } catch {
            return nativeFailure("There is no contact with id \(id): \(error.localizedDescription)")
        }
    }

    private static func create(_ arguments: NativeArguments) -> NivoCore.ToolAnswer {
        let given = arguments.string("givenName")
        let family = arguments.string("familyName")
        let organization = arguments.string("organization")
        let phone = arguments.string("phone")
        let email = arguments.string("email")
        guard given != nil || family != nil || organization != nil else {
            return nativeFailure("A new contact needs at least a name or an organization.")
        }
        let contact = CNMutableContact()
        contact.givenName = given ?? ""
        contact.familyName = family ?? ""
        contact.organizationName = organization ?? ""
        if let phone {
            contact.phoneNumbers = [CNLabeledValue(label: CNLabelPhoneNumberMobile, value: CNPhoneNumber(stringValue: phone))]
        }
        if let email {
            contact.emailAddresses = [CNLabeledValue(label: CNLabelHome, value: email as NSString)]
        }
        let request = CNSaveRequest()
        request.add(contact, toContainerWithIdentifier: nil)
        do {
            try store.execute(request)
        } catch {
            return nativeFailure("Contacts could not save the person: \(error.localizedDescription)")
        }
        AppLog.shared.add("native", "contacts create")
        return nativeAnswer("Saved:\n" + line(contact))
    }

    private static func line(_ contact: CNContact) -> String {
        var parts: [String] = []
        // The name is put together from the fetched keys; CNContactFormatter asks for its own
        // descriptor set and on the simulator aborted the app while decorating a just-saved contact.
        let full = [contact.givenName, contact.middleName, contact.familyName]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        if !full.isEmpty {
            parts.append(full)
        } else if !contact.nickname.isEmpty {
            parts.append(contact.nickname)
        } else {
            parts.append("(no name)")
        }
        if !contact.organizationName.isEmpty { parts.append(contact.organizationName) }
        if !contact.jobTitle.isEmpty { parts.append(contact.jobTitle) }
        for phone in contact.phoneNumbers.prefix(3) {
            parts.append(phone.value.stringValue)
        }
        for email in contact.emailAddresses.prefix(3) {
            parts.append(email.value as String)
        }
        for address in contact.postalAddresses.prefix(1) {
            parts.append(CNPostalAddressFormatter.string(from: address.value, style: .mailingAddress)
                .replacingOccurrences(of: "\n", with: ", "))
        }
        parts.append("id \(contact.identifier)")
        return "- " + parts.joined(separator: " · ")
    }
}
