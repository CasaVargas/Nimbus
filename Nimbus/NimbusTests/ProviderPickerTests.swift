import Testing
import SwiftUI
import RcloneKit
@testable import Nimbus

/// Snapshot coverage for the Add Remote provider list. `Provider` has no
/// public memberwise init (it's decode-only), so fixtures decode the same
/// JSON shape rclone's `config/providers` returns.
@Suite("ProviderPicker", .serialized)
@MainActor
struct ProviderPickerTests {
    private func provider(_ name: String, _ description: String) throws -> Provider {
        let json = #"{"Name":"\#(name)","Description":"\#(description)","Prefix":"\#(name)","Options":[]}"#
        return try JSONDecoder().decode(Provider.self, from: Data(json.utf8))
    }

    private func sampleProviders() throws -> [Provider] {
        try [
            provider("drive", "Google Drive"),
            provider("dropbox", "Dropbox"),
            provider("onedrive", "Microsoft OneDrive"),
            provider("iclouddrive", "iCloud Drive"),
            provider("s3", "Amazon S3 Compliant Storage Providers"),
            provider("box", "Box"),
            provider("mega", "Mega"),
            provider("protondrive", "Proton Drive"),
            provider("sftp", "SSH/SFTP"),
            provider("webdav", "WebDAV"),
            provider("crypt", "Encrypt/Decrypt a remote"),
            provider("pcloud", "Pcloud"),
            provider("b2", "Backblaze B2"),
        ]
    }

    @Test func rendersPopularAndAllSections() throws {
        let view = ProviderPicker(providers: try sampleProviders(), onPick: { _ in })
            .frame(width: 520)
            .padding()
        try SnapshotHelpers.assertSnapshot(
            view,
            size: CGSize(width: 552, height: 640),
            named: "ProviderPicker-sections"
        )
    }
    @Test func catalogKeepsOrderAndSkipsMissingServices() throws {
        let popular = PickerCatalog.entries(PickerCatalog.popular, in: try sampleProviders())
        #expect(popular.map(\.title) == ["Google Drive", "OneDrive", "Dropbox", "iCloud Drive",
                                          "Box", "pCloud", "Proton Drive", "MEGA"])
        #expect(popular.first?.hint == "Sign in with Google")
        let servers = PickerCatalog.entries(PickerCatalog.servers, in: try [provider("sftp", "SSH/SFTP")])
        #expect(servers.map(\.title) == ["NAS or server (SFTP)"])
    }

    @Test func popularServicesKeepTheirHints() throws {
        let hints = PickerCatalog.entries(PickerCatalog.popular, in: try sampleProviders()).map(\.hint)
        #expect(hints == ["Sign in with Google", "Personal or work account", "Sign in with Dropbox",
                          "Uses your Apple Account", "Sign in with Box", "Sign in with pCloud",
                          "End-to-end encrypted", "Email and password"])
        let titles = PickerCatalog.entries(PickerCatalog.servers, in: try sampleProviders()).map(\.title)
        #expect(titles == ["Amazon S3 and compatible", "Backblaze B2", "NAS or server (SFTP)", "WebDAV"])
    }

    @Test(arguments: [(0, "Search services"), (1, "Search services"), (2, "Search 2 services"), (74, "Search 74 services")])
    func searchPromptCountsServices(count: Int, expected: String) {
        #expect(ProviderPicker.searchPrompt(count: count) == expected)
    }

    @Test func searchStillMatchesProviderNamesAndDescriptions() throws {
        let providers = try sampleProviders()
        #expect(ProviderPicker.matches(providers, query: "sftp").map(\.name) == ["sftp"])
        #expect(ProviderPicker.matches(providers, query: "amazon").map(\.name) == ["s3"])
        #expect(ProviderPicker.matches(providers, query: "NAS or").map(\.name) == ["sftp"])
        #expect(ProviderPicker.matches(providers, query: "no such service").isEmpty)
    }

    @Test func addCloudStepsNameTheThirdStepByHowItWorks() {
        #expect(AddRemoteSheet.stepTitles(isOAuth: true) == ["Choose a service", "Name it", "Sign in"])
        #expect(AddRemoteSheet.stepTitles(isOAuth: false) == ["Choose a service", "Name it", "Set up"])
    }

    @Test func signInStepNamesTheService() {
        #expect(OAuthStep.title(service: "Google Drive") == "Sign in to Google Drive")
        #expect(OAuthStep.title(service: "Dropbox") == "Sign in to Dropbox")
    }

    @Test func oauthCatalogMatchesBrowserSignInBackends() {
        for prefix in ["drive", "dropbox", "onedrive", "box", "pcloud"] {
            #expect(PickerCatalog.isOAuth(prefix))
        }
        for prefix in ["s3", "sftp", "mega", "protondrive", "iclouddrive"] {
            #expect(!PickerCatalog.isOAuth(prefix))
        }
    }
}
