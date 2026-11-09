import Foundation
import AppKit
import Contacts

/// เบอร์และอีเมลจาก "My Card" ในแอป Contacts — ใช้เป็นตัวเลือกผู้รับ ไม่บันทึกเก็บไว้
struct MyCard {
    var name: String
    var phones: [String]
    var emails: [String]

    var handles: [String] { phones + emails }

    static var authorization: CNAuthorizationStatus { CNContactStore.authorizationStatus(for: .contacts) }

    /// ขอสิทธิ์ (ถ้ายังไม่เคยถาม) แล้วอ่าน My Card
    static func load() async throws -> MyCard {
        let store = CNContactStore()
        if authorization == .notDetermined {
            _ = try? await store.requestAccess(for: .contacts)
        }
        guard authorization == .authorized else {
            throw NotifyError("ไม่ได้รับสิทธิ์ Contacts — พิมพ์เบอร์/อีเมลเองด้านล่างได้เลย")
        }
        return try await Task.detached {
            let keys = [CNContactGivenNameKey, CNContactFamilyNameKey,
                        CNContactPhoneNumbersKey, CNContactEmailAddressesKey] as [CNKeyDescriptor]
            let me: CNContact
            do {
                me = try store.unifiedMeContactWithKeys(toFetch: keys)
            } catch {
                throw NotifyError("ไม่พบ My Card ในแอป Contacts — พิมพ์เบอร์/อีเมลเองด้านล่างได้เลย")
            }
            return MyCard(
                name: [me.givenName, me.familyName].filter { !$0.isEmpty }.joined(separator: " "),
                phones: me.phoneNumbers.map { $0.value.stringValue },
                emails: me.emailAddresses.map { $0.value as String })
        }.value
    }

    static func openContactsSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Contacts")!)
    }
}
