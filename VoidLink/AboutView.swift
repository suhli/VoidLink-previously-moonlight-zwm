//
//  AboutView.swift
//  VoidLink
//
//  Created by True砖家 on 5/18/25.
//  Copyright © 2025 True砖家 @ Bilibili. All rights reserved.
//
//  Modified in unofficial fork (suhli/VoidLink-previously-moonlight-zwm) on 2026-12-15:
//  remove upstream publisher/ICP metadata and redesign About screen around unified AppMetadata.
//  Licensed under GPL-3.0 (see LICENSE.txt).
//

import SwiftUI
import UIKit

@available(iOS 13.0, *)
struct AboutView: View {
    let onDismiss: () -> Void
    let snapshot: AppMetadataSnapshot

    init(aboutVC: UIViewController?, snapshot: AppMetadataSnapshot = AppMetadataLoader.shared.load()) {
        // Capture weakly to break AboutViewController -> UIHostingController -> AboutView retain cycle.
        self.onDismiss = { [weak aboutVC] in
            aboutVC?.dismiss(animated: true)
        }
        self.snapshot = snapshot
    }

    init(onDismiss: @escaping () -> Void = {}, snapshot: AppMetadataSnapshot = AppMetadataLoader.shared.load()) {
        self.onDismiss = onDismiss
        self.snapshot = snapshot
    }

    var body: some View {
        if #available(iOS 14.0, tvOS 14.0, *) {
            AboutHomeContentView(onDismiss: onDismiss, snapshot: snapshot)
        } else {
            legacyFallbackBody
        }
    }

    private var legacyFallbackBody: some View {
        VStack(spacing: 12) {
            Text(snapshot.appDisplayName)
                .font(.title)
                .bold()
            Text(snapshot.displayReleaseVersion)
                .font(.subheadline)
                .foregroundColor(.secondary)
            Text(snapshot.metadata.lineageSummary)
                .font(.footnote)
                .foregroundColor(.secondary)
            Text(snapshot.metadata.independenceNotice)
                .font(.caption)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal)
            Button(LocalizationHelper.localizedString(forKey: "OK")) {
                onDismiss()
            }
            .padding(.top, 8)
        }
        .padding()
    }
}

@available(iOS 14.0, tvOS 14.0, *)
private struct AboutHomeContentView: View {
    let onDismiss: () -> Void
    let snapshot: AppMetadataSnapshot

    private var iconSize: CGFloat {
#if os(tvOS)
        return 120
#else
        return 76
#endif
    }

    var body: some View {
        AboutNavigationContainer {
            List {
                Section {
                    headerSection
                }

                Section {
                    NavigationLink(destination: AboutSourceCodeView(snapshot: snapshot)) {
                        AboutMenuRow(
                            iconName: "chevron.left.forwardslash.chevron.right",
                            title: AboutStrings.localized("about.row.sourceCode", fallback: "Source Code"),
                            subtitle: snapshot.metadata.lineageSummary
                        )
                    }

                    NavigationLink(destination: AboutChangelogView(snapshot: snapshot)) {
                        AboutMenuRow(
                            iconName: "doc.text",
                            title: AboutStrings.localized("about.row.changelog", fallback: "Changelog"),
                            subtitle: snapshot.displayReleaseVersion
                        )
                    }

                    NavigationLink(destination: AboutContributorsView(snapshot: snapshot)) {
                        AboutMenuRow(
                            iconName: "person.2",
                            title: AboutStrings.localized("about.row.contributors", fallback: "Contributors & Credits"),
                            subtitle: AboutStrings.localized("about.row.contributorsSubtitle", fallback: "Moonlight, VoidLink & Fork")
                        )
                    }

                    NavigationLink(destination: AboutLicensesView(snapshot: snapshot)) {
                        AboutMenuRow(
                            iconName: "text.book.closed",
                            title: AboutStrings.localized("about.row.licenses", fallback: "Open Source Licenses"),
                            subtitle: snapshot.metadata.licenseIdentifier
                        )
                    }

                    NavigationLink(destination: AboutDependenciesView(snapshot: snapshot)) {
                        AboutMenuRow(
                            iconName: "shippingbox",
                            title: AboutStrings.localized("about.row.dependencies", fallback: "Third-Party Dependencies"),
                            subtitle: dependenciesSubtitle
                        )
                    }

                    NavigationLink(destination: AboutBuildInfoView(snapshot: snapshot)) {
                        AboutMenuRow(
                            iconName: "wrench.and.screwdriver",
                            title: AboutStrings.localized("about.row.buildInfo", fallback: "Build Information"),
                            subtitle: buildInfoSubtitle
                        )
                    }
                }
            }
            .aboutListStyle()
            .aboutInlineNavigationTitle(AboutStrings.localized("about.title", fallback: "About"))
#if !os(tvOS)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(AboutStrings.localized("about.done", fallback: "Done")) {
                        onDismiss()
                    }
                }
            }
#endif
        }
        .accentColor(Color(ThemeManager.appPrimaryColor))
    }

    private var headerSection: some View {
        VStack(spacing: 10) {
            if let appIcon = UIImage(named: "AppIconMedium") {
                Image(uiImage: appIcon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: iconSize, height: iconSize)
                    .clipShape(RoundedRectangle(cornerRadius: iconSize * 0.24, style: .continuous))
            }

            Text(snapshot.appDisplayName)
                .font(.title2.weight(.bold))
                .foregroundColor(.primary)

            HStack(spacing: 8) {
                Text(formattedVersionBadge)
                    .font(.system(.subheadline, design: .monospaced))
                    .foregroundColor(.secondary)
                AboutBadgeView(
                    text: AboutStrings.localized("about.unofficialForkBadge", fallback: snapshot.metadata.forkBadge),
                    tint: Color(ThemeManager.appPrimaryColor)
                )
            }

            Text(snapshot.metadata.lineageSummary)
                .font(.caption.weight(.medium))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)

            Text(AboutStrings.localized(
                "about.headerSummary",
                fallback: "Unofficial personal fork based on VoidLink (originally derived from Moonlight iOS). Licensed under GPL-3.0 and not affiliated with the official upstream App Store release."
            ))
            .font(.caption)
            .foregroundColor(.secondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }

    private var formattedVersionBadge: String {
        let ver = snapshot.displayReleaseVersion
        return ver == "Unknown" ? ver : "v\(ver)"
    }

    private var dependenciesSubtitle: String? {
        let linkedCount = snapshot.dependencies.dependencies.filter(\.includedInCurrentTarget).count
        guard linkedCount > 0 else { return nil }
        return String(
            format: AboutStrings.localized("about.row.dependenciesCountFormat", fallback: "%d linked components"),
            linkedCount
        )
    }

    private var buildInfoSubtitle: String {
        if let shortSHA = snapshot.buildInfo.gitShortSHA, !shortSHA.isEmpty {
            return "\(snapshot.buildInfo.buildConfiguration) · \(shortSHA)"
        }
        return snapshot.buildInfo.buildConfiguration
    }
}

#if DEBUG
@available(iOS 14.0, tvOS 14.0, *)
struct AboutView_Previews: PreviewProvider {
    static var previews: some View {
        Group {
            AboutView(aboutVC: nil, snapshot: AppMetadataLoader.previewSnapshot())
                .preferredColorScheme(.light)
            AboutView(aboutVC: nil, snapshot: AppMetadataLoader.previewSnapshot())
                .preferredColorScheme(.dark)
            AboutView(aboutVC: nil, snapshot: AppMetadataLoader.shared.load(resourceRootURL: nil, bundleShortVersion: "3.5.23", bundleBuildVersion: "3.5.23000"))
                .previewDisplayName("Fallback Local Build")
        }
    }
}
#endif
