import Foundation
import Security

/// Where a restic repository is: a folder on one of the user's clouds.
struct ResticLocation: Hashable, Sendable {
    let remote: String
    let path: String

    init(remote: String, path: String) {
        self.remote = remote
        self.path = path.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
    }

    var fs: String { "\(remote):\(path)" }
}

/// Saved repository passwords. Blocking: macOS may ask before giving one out,
/// so call these off the main actor.
protocol ResticPasswordStoring: Sendable {
    func password(for location: ResticLocation) -> String?
    /// Returns false when the password could not be saved.
    @discardableResult
    func save(_ password: String, for location: ResticLocation) -> Bool
    func delete(for location: ResticLocation)
}

/// One generic-password item per repository in the login Keychain.
struct ResticKeychain: ResticPasswordStoring {
    var service = "app.casavargas.nimbus.restic"

    private func query(_ location: ResticLocation) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: location.fs]
    }

    func password(for location: ResticLocation) -> String? {
        var query = query(location)
        query[kSecReturnData] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    func save(_ password: String, for location: ResticLocation) -> Bool {
        let value: [CFString: Any] = [kSecValueData: Data(password.utf8)]
        let status = SecItemUpdate(query(location) as CFDictionary, value as CFDictionary)
        guard status == errSecItemNotFound else { return status == errSecSuccess }
        let item = query(location).merging(value) { $1 }
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    func delete(for location: ResticLocation) {
        SecItemDelete(query(location) as CFDictionary)
    }
}
