import Testing
import RcloneKit

@testable import Nimbus

@Suite("Import from rclone.conf")
struct RcloneConfImportTests {
    private let conf = """
        [gdrive]
        type = drive
        token = {"access_token":"a","token_type":"Bearer","refresh_token":"r","expiry":"2030-01-01T00:00:00Z"}

        [vault]
        type = crypt
        remote = gdrive:Vault
        password = c106z_vLbq6PtksIH3Px9Zo9NXwFm7yMqA
        """

    @Test func aRemoteWithASignInIsImportedWithoutANewOne() throws {
        let gdrive = try #require(RcloneConfParser.parse(conf).first { $0.name == "gdrive" })
        #expect(gdrive.creationParameters["config_refresh_token"] == "false")
        #expect(gdrive.creationParameters["token"] == gdrive.parameters["token"])
    }

    @Test func aRemoteWithoutASignInIsImportedAsItIs() throws {
        let vault = try #require(RcloneConfParser.parse(conf).first { $0.name == "vault" })
        #expect(vault.creationParameters == vault.parameters)
    }

    @Test func storedValuesAreNotObscuredAgainAndNothingIsAsked() {
        #expect(ParsedRemote.creationOptions == ["noObscure": true, "nonInteractive": true])
    }

    // MARK: Edit Cloud

    private let stored: [String: String] = [
        "type": "onedrive", "token": "{\"refresh_token\":\"r\"}", "drive_id": "abc", "drive_type": "business",
    ]

    @Test func savingAnUnchangedCloudSendsNothing() {
        #expect(RemoteEdit.parameters(original: stored, edited: stored, passwordKeys: []).isEmpty)
    }

    @Test func editingASignedInCloudSendsOnlyTheChangeAndKeepsTheSignIn() {
        var edited = stored
        edited["drive_type"] = "personal"
        let sent = RemoteEdit.parameters(original: stored, edited: edited, passwordKeys: [])
        #expect(sent == ["drive_type": "personal", "config_refresh_token": "false"])
        #expect(RemoteEdit.options == ["noObscure": true, "nonInteractive": true])
    }

    @Test func aNewPasswordIsObscuredAndAnUnchangedOneIsNotSent() throws {
        let original = ["type": "smb", "host": "nas", "pass": RcloneObscure.obscure("old secret")]
        var edited = original
        #expect(RemoteEdit.parameters(original: original, edited: edited, passwordKeys: ["pass"]).isEmpty)
        edited["pass"] = "new secret"
        let sent = RemoteEdit.parameters(original: original, edited: edited, passwordKeys: ["pass"])
        let obscured = try #require(sent["pass"])
        #expect(obscured != "new secret")
        #expect(RcloneObscure.reveal(obscured) == "new secret")
        #expect(sent["config_refresh_token"] == nil)
    }
}
