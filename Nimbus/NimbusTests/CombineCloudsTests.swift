import Foundation
import Testing
import RcloneKit
@testable import Nimbus

@Suite("CombineClouds")
struct CombineCloudsTests {
    private func remote(_ name: String, type: String = "drive", config: [String: String] = [:]) -> Remote {
        Remote(name: name, type: type, config: config)
    }

    // MARK: - allowedMembers

    @Test func allowedMembersExcludesMultiUpstreamsWrappersAndSelf() {
        let gdrive = remote("gdrive")
        let vault = remote("vault", type: "crypt", config: ["remote": "gdrive:Vault"])
        let localRemote = remote("mac", type: "local")
        let localAlias = remote("desk", type: "alias", config: ["remote": "/Users/me/Desktop"])
        let clouds = remote("clouds", type: "combine", config: ["upstreams": "g=gdrive:"])
        let merged = remote("merged", type: "union", config: ["upstreams": "gdrive:"])
        let aliasCombine = remote("aliasCombine", type: "alias", config: ["remote": "clouds:"])
        let cryptCombine = remote("cryptCombine", type: "crypt", config: ["remote": "clouds:gdrive/Sec"])
        let all = [gdrive, vault, localRemote, localAlias, clouds, merged, aliasCombine, cryptCombine]

        #expect(CombineClouds.allowedMembers(in: all).map(\.name) == ["gdrive", "vault", "mac", "desk"])
        #expect(CombineClouds.allowedMembers(in: all, excluding: "gdrive").map(\.name) == ["vault", "mac", "desk"])
    }

    // MARK: - editableMembers

    @Test func editableMembersParsesPlainCombinesAndMissingClouds() {
        let gdrive = remote("gdrive")
        let sftp = remote("sftp", type: "sftp")
        let vault = remote("vault", type: "crypt", config: ["remote": "gdrive:Vault"])
        let combine = remote("clouds", type: "combine", config: [
            "upstreams": #"Work=gdrive:Work/ abs=sftp:/srv/data root=sftp:/ Secret=vault: Old=gone:Sub"#
        ])
        let all = [gdrive, sftp, vault, combine]

        let members = CombineClouds.editableMembers(of: combine, in: all)
        #expect(members == [
            CombineClouds.Member(folder: "Work", cloud: "gdrive", subfolder: "Work/", rawTarget: "gdrive:Work/", isMissing: false),
            CombineClouds.Member(folder: "abs", cloud: "sftp", subfolder: "/srv/data", rawTarget: "sftp:/srv/data", isMissing: false),
            CombineClouds.Member(folder: "root", cloud: "sftp", subfolder: "/", rawTarget: "sftp:/", isMissing: false),
            CombineClouds.Member(folder: "Secret", cloud: "vault", subfolder: "", rawTarget: "vault:", isMissing: false),
            CombineClouds.Member(folder: "Old", cloud: "gone", subfolder: "Sub", rawTarget: "gone:Sub", isMissing: true),
        ])
    }

    @Test func editableMembersRejectsUnsupportedConfigs() {
        let gdrive = remote("gdrive")
        let otherCombine = remote("other", type: "combine", config: ["upstreams": "g=gdrive:"])
        let aliasToCombine = remote("aliasOther", type: "alias", config: ["remote": "other:"])
        let all = [gdrive, otherCombine, aliasToCombine]

        // Non-combine and empty upstreams.
        #expect(CombineClouds.editableMembers(of: gdrive, in: all) == nil)
        #expect(CombineClouds.editableMembers(of: remote("c", type: "combine", config: [:]), in: all) == nil)
        #expect(CombineClouds.editableMembers(of: remote("c", type: "combine", config: ["upstreams": ""]), in: all) == nil)

        // Inline options, local path, on-the-fly backend.
        #expect(CombineClouds.editableMembers(of: remote("c", type: "combine", config: ["upstreams": "g=gdrive,shared_with_me:"]), in: all) == nil)
        #expect(CombineClouds.editableMembers(of: remote("c", type: "combine", config: ["upstreams": "d=/Users/me/Docs"]), in: all) == nil)
        #expect(CombineClouds.editableMembers(of: remote("c", type: "combine", config: ["upstreams": "m=:memory:"]), in: all) == nil)

        // Nested combine or wrapper over combine, and self-reference.
        #expect(CombineClouds.editableMembers(of: remote("c", type: "combine", config: ["upstreams": "o=other:"]), in: all) == nil)
        #expect(CombineClouds.editableMembers(of: remote("c", type: "combine", config: ["upstreams": "a=aliasOther:"]), in: all) == nil)
        let selfRef = remote("selfc", type: "combine", config: ["upstreams": "s=selfc:"])
        #expect(CombineClouds.editableMembers(of: selfRef, in: all + [selfRef]) == nil)

        // Malformed or duplicate token dropped by `parse`.
        #expect(CombineClouds.editableMembers(of: remote("c", type: "combine", config: ["upstreams": "g=gdrive: badtoken"]), in: all) == nil)
        #expect(CombineClouds.editableMembers(of: remote("c", type: "combine", config: ["upstreams": "g=gdrive: g=gdrive:Sub"]), in: all) == nil)

        // Folder name rules refused (case-insensitive duplicate, leading `.`, `:`, `"`, `` ` ``, untrimmed).
        #expect(CombineClouds.editableMembers(of: remote("c", type: "combine", config: ["upstreams": "Docs=gdrive: docs=gdrive:Sub"]), in: all) == nil)
        #expect(CombineClouds.editableMembers(of: remote("c", type: "combine", config: ["upstreams": ".hidden=gdrive:"]), in: all) == nil)
        #expect(CombineClouds.editableMembers(of: remote("c", type: "combine", config: ["upstreams": "a:b=gdrive:"]), in: all) == nil)
        #expect(CombineClouds.editableMembers(of: remote("c", type: "combine", config: ["upstreams": #""a""b=gdrive:""#]), in: all) == nil)
        #expect(CombineClouds.editableMembers(of: remote("c", type: "combine", config: ["upstreams": #""a`b=gdrive:""#]), in: all) == nil)
        #expect(CombineClouds.editableMembers(of: remote("c", type: "combine", config: ["upstreams": #"" lead=gdrive:""#]), in: all) == nil)
    }

    // MARK: - Folder name & subfolder rules

    @Test func folderNameRulesEnforceAllConstraints() {
        #expect(CombineClouds.folderNameProblem("Work") == nil)
        #expect(CombineClouds.folderNameProblem("My Docs 2026") == nil)
        #expect(CombineClouds.folderNameProblem("  Trimmed  ") == nil)
        #expect(CombineClouds.folderNameProblem("a.b") == nil)

        #expect(CombineClouds.folderNameProblem("") != nil)
        #expect(CombineClouds.folderNameProblem("   ") != nil)
        #expect(CombineClouds.folderNameProblem(".") != nil)
        #expect(CombineClouds.folderNameProblem("..") != nil)
        #expect(CombineClouds.folderNameProblem(".hidden") != nil)
        #expect(CombineClouds.folderNameProblem("a/b") != nil)
        #expect(CombineClouds.folderNameProblem("a=b") != nil)
        #expect(CombineClouds.folderNameProblem("a:b") != nil)
        #expect(CombineClouds.folderNameProblem("a\"b") != nil)
        #expect(CombineClouds.folderNameProblem("a`b") != nil)
        #expect(CombineClouds.folderNameProblem("a\nb") != nil)
        #expect(CombineClouds.folderNameProblem("a\rb") != nil)
        #expect(CombineClouds.folderNameProblem(String(repeating: "a", count: 255)) == nil)
        #expect(CombineClouds.folderNameProblem(String(repeating: "a", count: 256)) != nil)
        // Multi-byte UTF-8 counts bytes, not characters.
        #expect(CombineClouds.folderNameProblem(String(repeating: "é", count: 128)) != nil)

        // Duplicate check is case-insensitive.
        #expect(CombineClouds.folderNameProblem("docs", otherNames: ["Docs"]) != nil)
        #expect(CombineClouds.folderNameProblem("DOCS", otherNames: ["docs"]) != nil)
        #expect(CombineClouds.folderNameProblem("Photos", otherNames: ["Docs"]) == nil)
    }

    @Test func targetNormalisationAndSubfolderValidation() {
        #expect(CombineClouds.target(cloud: "gdrive", subfolder: "") == "gdrive:")
        #expect(CombineClouds.target(cloud: "gdrive", subfolder: "Work/") == "gdrive:Work")
        #expect(CombineClouds.target(cloud: "sftp", subfolder: "/srv/data/") == "sftp:/srv/data")
        #expect(CombineClouds.target(cloud: "sftp", subfolder: "/") == "sftp:/")
        #expect(CombineClouds.target(cloud: "sftp", subfolder: "///") == "sftp:/")

        #expect(CombineClouds.normalizedTarget("gdrive:Work/") == CombineClouds.normalizedTarget("gdrive:Work"))
        #expect(CombineClouds.normalizedTarget("sftp:/") != CombineClouds.normalizedTarget("sftp:"))
        #expect(CombineClouds.normalizedTarget("sftp:/srv/data") != CombineClouds.normalizedTarget("sftp:srv/data"))

        #expect(CombineClouds.subfolderProblem("Work/2026") == nil)
        #expect(CombineClouds.subfolderProblem("/srv/data") == nil)
        #expect(CombineClouds.subfolderProblem("a\nb") != nil)
        #expect(CombineClouds.subfolderProblem("a\rb") != nil)
    }

    // MARK: - Default folder names

    @Test func defaultFolderNameUsesCloudOrSubfolderSanitisesAndDeduplicates() {
        #expect(CombineClouds.defaultFolderName(cloud: "gdrive", subfolder: "", taken: []) == "gdrive")
        #expect(CombineClouds.defaultFolderName(cloud: "sftp", subfolder: "/", taken: []) == "sftp")
        #expect(CombineClouds.defaultFolderName(cloud: "gdrive", subfolder: "Work/2026", taken: []) == "2026")
        #expect(CombineClouds.defaultFolderName(cloud: "sftp", subfolder: "/srv/data/", taken: []) == "data")

        // Same cloud twice and case-insensitive numbering.
        #expect(CombineClouds.defaultFolderName(cloud: "gdrive", subfolder: "", taken: ["gdrive"]) == "gdrive 2")
        #expect(CombineClouds.defaultFolderName(cloud: "gdrive", subfolder: "", taken: ["GDrive", "gdrive 2"]) == "gdrive 3")

        // Disallowed characters replaced; fallback to cloud name when nothing remains.
        #expect(CombineClouds.defaultFolderName(cloud: "gdrive", subfolder: "2026=Q1", taken: []) == "2026 Q1")
        #expect(CombineClouds.defaultFolderName(cloud: "gdrive", subfolder: ".config", taken: []) == "config")
        #expect(CombineClouds.defaultFolderName(cloud: "gdrive", subfolder: "===", taken: []) == "gdrive")
        #expect(CombineClouds.defaultFolderName(cloud: "gdrive", subfolder: "...", taken: []) == "gdrive")
    }

    // MARK: - One-save rule

    @Test func oneSaveRuleRefusesRepointSwapsChainsAndCaseVariants() {
        let saved: [String: CombineClouds.SavedEntry] = [
            "work": .init(folder: "Work", target: "gdrive:Work/"),
            "photos": .init(folder: "Photos", target: "s3:Photos"),
        ]

        // Same target (ignoring trailing `/`): allowed.
        #expect(CombineClouds.oneSaveProblem(folder: "Work", target: "gdrive:Work", savedByLowercasedFolder: saved) == nil)
        // Case-only rename of the same target: allowed.
        #expect(CombineClouds.oneSaveProblem(folder: "work", target: "gdrive:Work", savedByLowercasedFolder: saved) == nil)
        // Rename to a new folder name: allowed.
        #expect(CombineClouds.oneSaveProblem(folder: "Projects", target: "gdrive:Work", savedByLowercasedFolder: saved) == nil)
        // Different target under a brand-new name: allowed.
        #expect(CombineClouds.oneSaveProblem(folder: "Archive", target: "b2:Archive", savedByLowercasedFolder: saved) == nil)

        // Re-point in place: refused, naming the cloud (with subfolder when present), not raw `cloud:`.
        let repoint = CombineClouds.oneSaveProblem(folder: "Work", target: "s3:Other", savedByLowercasedFolder: saved)
        #expect(repoint == "The folder \"Work\" was used for gdrive/Work until now. Use a different name, or remove it and save first.")

        let rootSaved: [String: CombineClouds.SavedEntry] = [
            "a": .init(folder: "A", target: "gdrive:"),
            "b": .init(folder: "B", target: "s3:"),
        ]
        let rootRepoint = CombineClouds.oneSaveProblem(folder: "A", target: "b2:", savedByLowercasedFolder: rootSaved)
        #expect(rootRepoint == "The folder \"A\" was used for gdrive until now. Use a different name, or remove it and save first.")

        // Case-variant name with a new target: refused.
        #expect(CombineClouds.oneSaveProblem(folder: "work", target: "s3:Other", savedByLowercasedFolder: saved) != nil)

        // Swap (`A` takes `s3:`, `B` takes `gdrive:`): both refused.
        #expect(CombineClouds.oneSaveProblem(folder: "A", target: "s3:", savedByLowercasedFolder: rootSaved) != nil)
        #expect(CombineClouds.oneSaveProblem(folder: "B", target: "gdrive:", savedByLowercasedFolder: rootSaved) != nil)

        // Chain (`A` -> `B` while `B` -> `C`): `B` taking `A`'s target is refused, `C` taking `B`'s target is allowed.
        #expect(CombineClouds.oneSaveProblem(folder: "B", target: "gdrive:", savedByLowercasedFolder: rootSaved) != nil)
        #expect(CombineClouds.oneSaveProblem(folder: "C", target: "s3:", savedByLowercasedFolder: rootSaved) == nil)
    }
}
