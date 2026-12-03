import SwiftUI

/// Settings > About: what this is, and the two apps that pay for it.
struct AboutSettingsView: View {
    var body: some View {
        SettingsPane(tab: .about, identifier: "settings-about") {
            AboutSettingsSection()
            StudioAppsSection()
        }
    }
}

/// Where a speaker of another language reports a translation. Matches the
/// first preferred language by its base language, so `en-GB` and `en_US` are
/// English; `Base` is not a language, so it gets nothing either.
enum TranslationLink {
    static let form = URL(string: "https://github.com/CasaVargas/Nimbus/issues/new?template=translation.yml")!

    static func url(preferredLocalizations: [String]) -> URL? {
        guard let first = preferredLocalizations.first else { return nil }
        let base = first.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map { $0.lowercased() }
        guard let base, base != "en", base != "base" else { return nil }
        return form
    }
}

struct AboutSettingsSection: View {
    /// A property so a test can show the row with and without the link.
    var translationURL: URL? = TranslationLink.url(preferredLocalizations: Bundle.main.preferredLocalizations)

    private var version: String? {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    }

    private var build: String? {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
    }

    /// The build number tracks the version since #100, so it is shown only
    /// when it says something more. A bundle with no version at all says so
    /// in a sentence of its own: "Unknown" is never put into one.
    static func versionLine(version: String?, build: String?) -> String {
        switch (version, build) {
        case (nil, nil):
            return String(localized: "Version Unknown",
                          comment: "Line under the app name in About when neither the version nor the build number can be read.")
        case (nil, let build?):
            return String(localized: "Version Unknown (\(build))",
                          comment: "Line under the app name in About. The version number can't be read; the text is the build number.")
        case (let version?, nil):
            return String(localized: "Version \(version) (Unknown)",
                          comment: "Line under the app name in About. First: the version number. The build number can't be read.")
        case (let version?, let build?) where build == version:
            return String(localized: "Version \(version)",
                          comment: "Line under the app name in About. The text is the version number, such as 1.6.0.")
        case (let version?, let build?):
            return String(localized: "Version \(version) (\(build))",
                          comment: "Line under the app name in About. First: the version number. Second: the build number.")
        }
    }

    private var versionLine: String { Self.versionLine(version: version, build: build) }

    @Environment(\.stratosphere) private var palette

    var body: some View {
        VStack(spacing: DesignSystem.Spacing.xs) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 96, height: 96)
                .shadow(color: .black.opacity(0.35), radius: 14, y: 8)
                .background {
                    Circle()
                        .fill(RadialGradient(colors: [palette.actionGlow.color, palette.actionGlow.withAlpha(0).color],
                                             center: .center, startRadius: 0, endRadius: 95))
                        .frame(width: 220, height: 220)
                }
                .accessibilityHidden(true)
            Text("Nimbus")
                .font(DesignSystem.Stratosphere.Typography.pageTitle)
                .foregroundStyle(.themeText(.primary))
                .padding(.top, DesignSystem.Spacing.xs)
                .accessibilityAddTraits(.isHeader)
            Text(versionLine)
                .font(DesignSystem.Typography.body)
                .foregroundStyle(.themeText(.secondary))
                .textSelection(.enabled)
            HStack(spacing: DesignSystem.Spacing.s) {
                Link("Website", destination: URL(string: "https://casavargas.app")!)
                Link("Source Code", destination: URL(string: "https://github.com/CasaVargas/Nimbus")!)
                Link("License", destination: URL(string: "https://github.com/CasaVargas/Nimbus/blob/main/LICENSE")!)
                if let translationURL {
                    Link(destination: translationURL) {
                        Text("Help improve this translation",
                             comment: "Link in About, shown only when Nimbus runs in a language other than English. Opens a form on GitHub to report a translation that reads wrong.")
                    }
                }
            }
            .padding(.top, DesignSystem.Spacing.m)
            HStack(spacing: DesignSystem.Spacing.xs) {
                Text("© 2026 CasaVargas LLC")
                Text(verbatim: "·").accessibilityHidden(true)
                Link("Built on rclone", destination: URL(string: "https://rclone.org/")!)
                    .buttonStyle(.plain)
                    .underline()
            }
            .font(DesignSystem.Typography.caption)
            .foregroundStyle(.themeText(.tertiary))
            .padding(.top, DesignSystem.Spacing.s)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, DesignSystem.Spacing.xl)
        .padding(.horizontal, DesignSystem.Spacing.l)
        .settingsCard()
    }
}

/// One of Casa Vargas's paid apps, as shown in About.
struct StudioApp: Identifiable, Equatable {
    let id: String
    let name: String
    let tagline: String
    let model: String
    let buttonTitle: String
    let imageName: String
    let url: URL

    /// Computed, not stored, so the language is read each time it is shown.
    static var all: [StudioApp] { [
        StudioApp(
            id: "beltr", name: "Beltr",
            tagline: String(localized: "Karaoke from the music you already own, on your TV.",
                            comment: "One line about Beltr, a karaoke app made by the same studio, in About. Beltr is the app's name and stays as it is."),
            model: String(localized: "Bought once, yours to keep.",
                          comment: "How Beltr is sold: one purchase, no subscription."),
            buttonTitle: String(localized: "See Beltr",
                                comment: "Button that opens the Beltr web page. Beltr is the app's name."),
            imageName: "BeltrIcon",
            url: URL(string: "https://beltr.app/?utm_source=nimbus-app&utm_medium=about&utm_campaign=nimbus")!
        ),
        StudioApp(
            id: "onescribe", name: "OneScribe",
            tagline: String(localized: "A scanner for iPhone and iPad that reads what it scans.",
                            comment: "One line about OneScribe, a scanner app made by the same studio, in About. OneScribe is the app's name and stays as it is."),
            model: String(localized: "Free to try, Pro bought once.",
                          comment: "How OneScribe is sold: free to try, and one purchase unlocks Pro, no subscription."),
            buttonTitle: String(localized: "View in the App Store",
                                comment: "Button that opens OneScribe's page in the App Store."),
            imageName: "OneScribeIcon",
            url: URL(string: "https://apps.apple.com/us/app/onescribe-ai-note-scanner/id6756506734")!
        ),
    ] }
}

/// "Nimbus is free. These two pay for it.": a card per app, large enough
/// to be seen. This replaced a single caption-sized row of links.
struct StudioAppsSection: View {
    var body: some View {
        FormSection(
            title: LocalizedStringResource("Nimbus is free. These two pay for it.", comment: "Heading in About. These two are apps by the same studio, listed below it."),
            footer: "Nimbus costs nothing and never will. If it's useful to you, these are how to say thanks."
        ) {
            HStack(alignment: .top, spacing: DesignSystem.Spacing.m) {
                ForEach(StudioApp.all) { app in
                    StudioAppCard(app: app)
                }
            }
            .padding(.vertical, DesignSystem.Spacing.xs)
            .padding(.bottom, DesignSystem.Spacing.xs)
        }
    }
}

struct StudioAppCard: View {
    let app: StudioApp
    @Environment(\.openURL) private var openURL
    @Environment(\.stratosphere) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.s) {
            HStack(spacing: DesignSystem.Spacing.m) {
                Image(app.imageName)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 44, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .shadow(color: .black.opacity(0.25), radius: 6, y: 3)
                    .accessibilityHidden(true)
                Text(verbatim: app.name)
                    .font(DesignSystem.Stratosphere.Typography.sectionTitle)
                    .foregroundStyle(.themeText(.primary))
            }
            Text(verbatim: app.tagline)
                .font(DesignSystem.Typography.body)
                .foregroundStyle(.themeText(.primary))
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: app.model)
                .font(DesignSystem.Typography.caption)
                .foregroundStyle(.themeText(.secondary))
            Spacer(minLength: 0)
            Button {
                openURL(app.url)
            } label: {
                Label { Text(verbatim: app.buttonTitle) } icon: { Image(systemName: "arrow.up.right") }
            }
        }
        .padding(DesignSystem.Spacing.m)
        .frame(maxWidth: .infinity, minHeight: 170, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(palette.chipFill.color))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(palette.glassBorder.color, lineWidth: 1))
        .accessibilityElement(children: .combine)
    }
}

#Preview {
    AboutSettingsView()
        .frame(width: 688, height: 640)
        .background(StratosphereBackdrop())
}
