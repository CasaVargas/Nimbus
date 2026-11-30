import Testing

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
}
