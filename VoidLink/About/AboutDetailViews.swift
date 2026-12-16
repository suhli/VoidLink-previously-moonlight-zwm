//
//  AboutDetailViews.swift
//  VoidLink
//
//  Created in unofficial fork (suhli/VoidLink-previously-moonlight-zwm).
//  Licensed under GPL-3.0 (see LICENSE.txt).
//

import SwiftUI

// MARK: - 1. Source Code & Project Lineage

@available(iOS 14.0, tvOS 14.0, *)
struct AboutSourceCodeView: View {
    let snapshot: AppMetadataSnapshot

    var body: some View {
        List {
            Section(header: Text(AboutStrings.localized("about.source.lineageHeader", fallback: "Project Lineage"))) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(snapshot.metadata.lineageSummary)
                        .font(.headline)
                    Text(snapshot.metadata.independenceNotice)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 4)

                CopyableInfoRow(
                    label: AboutStrings.localized("about.source.license", fallback: "License"),
                    value: snapshot.metadata.licenseIdentifier
                )
            }

            Section(header: Text(AboutStrings.localized("about.source.repositoriesHeader", fallback: "Source Repositories"))) {
                ForEach(snapshot.metadata.repositories.orderedList) { repo in
                    if let url = repo.parsedURL {
                        ExternalLinkRow(
                            title: "\(repo.name) (\(repo.role))",
                            subtitle: repo.description,
                            url: url
                        )
                    } else {
                        CopyableInfoRow(label: repo.name, value: repo.url)
                    }
                }
            }
        }
        .aboutListStyle()
        .aboutInlineNavigationTitle(AboutStrings.localized("about.row.sourceCode", fallback: "Source Code"))
    }
}

// MARK: - 2. Changelog

@available(iOS 14.0, tvOS 14.0, *)
struct AboutChangelogView: View {
    let snapshot: AppMetadataSnapshot

    var body: some View {
        MonospaceTextDetailView(
            title: AboutStrings.localized("about.row.changelog", fallback: "Changelog"),
            text: snapshot.changelogText,
            emptyMessage: AboutStrings.localized(
                "about.changelog.unavailable",
                fallback: "Bundled CHANGELOG.md is unavailable in this local build. View full release history on GitHub Releases."
            ),
            headerLinkTitle: AboutStrings.localized("about.changelog.viewReleases", fallback: "Open GitHub Releases"),
            headerLinkURL: snapshot.releasesURL
        )
    }
}

// MARK: - 3. Contributors & Credits

@available(iOS 14.0, tvOS 14.0, *)
struct AboutContributorsView: View {
    let snapshot: AppMetadataSnapshot

    var body: some View {
        List {
            Section(header: Text(AboutStrings.localized("about.contributors.attributionsHeader", fallback: "Copyright & Attribution"))) {
                ForEach(snapshot.contributors.requiredAttributions) { attr in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(attr.name)
                            .font(.headline)
                        Text(attr.role)
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Text(attr.copyright)
                            .font(.footnote)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 2)
                }
            }

            Section(header: Text(AboutStrings.localized("about.contributors.forkHeader", fallback: "Current Fork Contributors"))) {
                ForEach(snapshot.contributors.forkContributors) { item in
                    contributorRow(item)
                }
            }

            Section(
                header: Text(AboutStrings.localized("about.contributors.upstreamHeader", fallback: "Upstream Contributors (VoidLink & Moonlight)")),
                footer: historyFooter
            ) {
                ForEach(snapshot.contributors.upstreamContributors) { item in
                    contributorRow(item)
                }
            }
        }
        .aboutListStyle()
        .aboutInlineNavigationTitle(AboutStrings.localized("about.row.contributors", fallback: "Contributors & Credits"))
    }

    @ViewBuilder
    private func contributorRow(_ item: ContributorRecord) -> some View {
        HStack {
            Text(item.name)
                .font(.body)
            Spacer()
            if let count = item.commitCount, count > 0 {
                Text("\(count)")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }

    @ViewBuilder
    private var historyFooter: some View {
        if let note = snapshot.contributors.historyNote, !note.isEmpty {
            Text(note)
                .font(.caption)
        }
    }
}

// MARK: - 4. Open Source Licenses

@available(iOS 14.0, tvOS 14.0, *)
struct AboutLicensesView: View {
    let snapshot: AppMetadataSnapshot

    var body: some View {
        List {
            Section(header: Text(AboutStrings.localized("about.licenses.overviewHeader", fallback: "Project License"))) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(snapshot.metadata.licenseIdentifier)
                        .font(.headline)
                    Text(AboutStrings.localized(
                        "about.licenses.gplSummary",
                        fallback: "This application is free software distributed under the GNU General Public License v3.0 (GPL-3.0). Full license texts and third-party copyright notices are bundled for offline viewing below."
                    ))
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 4)
            }

            Section(header: Text(AboutStrings.localized("about.licenses.bundledHeader", fallback: "Bundled License Texts"))) {
                ForEach(snapshot.licenseDocuments) { doc in
                    NavigationLink(destination: MonospaceTextDetailView(
                        title: doc.title,
                        text: doc.content,
                        emptyMessage: AboutStrings.localized(
                            "about.licenses.fileMissing",
                            fallback: "License text file was not found in this local bundle."
                        )
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(doc.title)
                                .font(.body)
                            Text(doc.subtitle)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .aboutListStyle()
        .aboutInlineNavigationTitle(AboutStrings.localized("about.row.licenses", fallback: "Open Source Licenses"))
    }
}

// MARK: - 5. Third-Party Dependencies

@available(iOS 14.0, tvOS 14.0, *)
struct AboutDependenciesView: View {
    let snapshot: AppMetadataSnapshot

    var body: some View {
        List {
            Section(header: Text(AboutStrings.localized("about.dependencies.summaryHeader", fallback: "Target Summary"))) {
                CopyableInfoRow(
                    label: AboutStrings.localized("about.build.target", fallback: "Target"),
                    value: snapshot.dependencies.targetName
                )
                CopyableInfoRow(
                    label: AboutStrings.localized("about.dependencies.nativeMode", fallback: "Native Dependencies Provenance"),
                    value: snapshot.dependencies.nativeDependenciesSourceMode
                )
            }

            if snapshot.dependencies.dependencies.isEmpty {
                Section {
                    Text(AboutStrings.localized(
                        "about.dependencies.unavailable",
                        fallback: "Dependency metadata was not found in this local bundle. Run BuildScripts/generate-app-metadata.py or build via Xcode."
                    ))
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                }
            } else {
                ForEach(DependencyCategory.allCases, id: \.self) { category in
                    let items = snapshot.dependencies.dependencies(in: category)
                    if !items.isEmpty {
                        Section(header: Text(categoryTitle(category))) {
                            ForEach(items) { dep in
                                NavigationLink(destination: AboutDependencyDetailView(dependency: dep)) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack {
                                            Text(dep.name)
                                                .font(.body.weight(.medium))
                                            Spacer()
                                            AboutBadgeView(text: dep.license, tint: .secondary)
                                        }
                                        HStack(spacing: 6) {
                                            Text(dep.versionOrCommit)
                                                .font(.system(.caption, design: .monospaced))
                                                .foregroundColor(.secondary)
                                                .lineLimit(1)
                                            Spacer()
                                            AboutBadgeView(
                                                text: dep.provenanceStatus.displayLabel,
                                                tint: provenanceTint(dep.provenanceStatus)
                                            )
                                        }
                                    }
                                    .padding(.vertical, 2)
                                }
                            }
                        }
                    }
                }
            }
        }
        .aboutListStyle()
        .aboutInlineNavigationTitle(AboutStrings.localized("about.row.dependencies", fallback: "Third-Party Dependencies"))
    }

    private func categoryTitle(_ category: DependencyCategory) -> String {
        switch category {
        case .direct:
            return AboutStrings.localized(category.localizationKey, fallback: "Direct Dependencies")
        case .transitive:
            return AboutStrings.localized(category.localizationKey, fallback: "Transitive Dependencies")
        case .vendored:
            return AboutStrings.localized(category.localizationKey, fallback: "Vendored Source Dependencies")
        case .notBuilt:
            return AboutStrings.localized(category.localizationKey, fallback: "Repository Only (Not Linked into App)")
        }
    }

    private func provenanceTint(_ status: ProvenanceStatus) -> Color {
        switch status {
        case .verified: return .green
        case .unverified: return .orange
        case .unknown: return .gray
        }
    }
}

@available(iOS 14.0, tvOS 14.0, *)
struct AboutDependencyDetailView: View {
    let dependency: DependencyRecord

    var body: some View {
        List {
            Section {
                CopyableInfoRow(
                    label: AboutStrings.localized("about.dependencies.version", fallback: "Version / Commit"),
                    value: dependency.versionOrCommit,
                    monospaced: true
                )
                CopyableInfoRow(
                    label: AboutStrings.localized("about.source.license", fallback: "License"),
                    value: dependency.license
                )
                CopyableInfoRow(
                    label: AboutStrings.localized("about.dependencies.included", fallback: "Included in Current Target"),
                    value: dependency.includedInCurrentTarget
                        ? AboutStrings.localized("about.yes", fallback: "Yes")
                        : AboutStrings.localized("about.no", fallback: "No")
                )
                CopyableInfoRow(
                    label: AboutStrings.localized("about.dependencies.provenance", fallback: "Provenance"),
                    value: dependency.provenanceStatus.displayLabel
                )
                CopyableInfoRow(
                    label: AboutStrings.localized("about.dependencies.buildMethod", fallback: "Build Method"),
                    value: dependency.buildMethod
                )
                CopyableInfoRow(
                    label: AboutStrings.localized("about.dependencies.purpose", fallback: "Purpose"),
                    value: dependency.purpose
                )
                if let notes = dependency.notes, !notes.isEmpty {
                    CopyableInfoRow(
                        label: AboutStrings.localized("about.dependencies.notes", fallback: "Notes"),
                        value: notes
                    )
                }
            }

            if let url = dependency.parsedSourceURL {
                Section(header: Text(AboutStrings.localized("about.dependencies.source", fallback: "Source"))) {
                    ExternalLinkRow(
                        title: dependency.name,
                        subtitle: nil,
                        url: url
                    )
                }
            }
        }
        .aboutListStyle()
        .aboutInlineNavigationTitle(dependency.name)
    }
}

// MARK: - 6. Build Information

@available(iOS 14.0, tvOS 14.0, *)
struct AboutBuildInfoView: View {
    let snapshot: AppMetadataSnapshot
    @SwiftUI.State private var copiedDiagnostics = false

    init(snapshot: AppMetadataSnapshot) {
        self.snapshot = snapshot
    }

    var body: some View {
        List {
            if AboutClipboard.isSupported {
                Section {
                    Button(action: copyFullDiagnostics) {
                        HStack {
                            Image(systemName: copiedDiagnostics ? "checkmark.circle.fill" : "doc.on.doc")
                                .foregroundColor(copiedDiagnostics ? .green : Color(ThemeManager.appPrimaryColor))
                            Text(copiedDiagnostics
                                 ? AboutStrings.localized("about.build.diagnosticsCopied", fallback: "Diagnostic Info Copied")
                                 : AboutStrings.localized("about.build.copyDiagnostics", fallback: "Copy Full Diagnostic Info"))
                                .font(.body.weight(.semibold))
                                .foregroundColor(copiedDiagnostics ? .green : Color(ThemeManager.appPrimaryColor))
                        }
                    }
                }
            }

            Section(header: Text(AboutStrings.localized("about.build.versionHeader", fallback: "Version"))) {
                CopyableInfoRow(
                    label: AboutStrings.localized("about.build.releaseVersion", fallback: "Release Version"),
                    value: snapshot.displayReleaseVersion,
                    monospaced: true
                )
                CopyableInfoRow(
                    label: AboutStrings.localized("about.build.marketingVersion", fallback: "Marketing Version"),
                    value: snapshot.effectiveMarketingVersion,
                    monospaced: true
                )
                CopyableInfoRow(
                    label: AboutStrings.localized("about.build.buildVersion", fallback: "Build Version"),
                    value: snapshot.effectiveBuildVersion,
                    monospaced: true
                )
            }

            Section(header: Text(AboutStrings.localized("about.build.gitHeader", fallback: "Source & Git"))) {
                if let sha = snapshot.buildInfo.gitCommitSHA, !sha.isEmpty {
                    CopyableInfoRow(
                        label: AboutStrings.localized("about.build.gitCommit", fallback: "Git Commit"),
                        value: sha,
                        monospaced: true
                    )
                }
                if let branch = snapshot.buildInfo.gitBranch, !branch.isEmpty {
                    CopyableInfoRow(
                        label: AboutStrings.localized("about.build.gitBranch", fallback: "Git Branch"),
                        value: branch,
                        monospaced: true
                    )
                }
                if let tag = snapshot.buildInfo.gitTag, !tag.isEmpty {
                    CopyableInfoRow(
                        label: AboutStrings.localized("about.build.gitTag", fallback: "Git Tag"),
                        value: tag,
                        monospaced: true
                    )
                }
                if let commitURL = snapshot.buildInfo.parsedCommitURL {
                    ExternalLinkRow(
                        title: AboutStrings.localized("about.build.openCommit", fallback: "Open Source Commit"),
                        subtitle: snapshot.buildInfo.gitShortSHA,
                        url: commitURL
                    )
                }
            }

            Section(header: Text(AboutStrings.localized("about.build.environmentHeader", fallback: "Build Environment"))) {
                if let ts = snapshot.buildInfo.buildTimestampUTC, !ts.isEmpty {
                    CopyableInfoRow(
                        label: AboutStrings.localized("about.build.timestampUTC", fallback: "Build Time (UTC)"),
                        value: ts,
                        monospaced: true
                    )
                }
                CopyableInfoRow(
                    label: AboutStrings.localized("about.build.configuration", fallback: "Configuration"),
                    value: snapshot.buildInfo.buildConfiguration
                )
                CopyableInfoRow(
                    label: AboutStrings.localized("about.build.target", fallback: "Target"),
                    value: "\(snapshot.buildInfo.targetName) (\(snapshot.buildInfo.platform) / \(snapshot.buildInfo.architecture))"
                )
                if let toolchain = snapshot.buildInfo.formattedXcodeToolchain {
                    CopyableInfoRow(
                        label: AboutStrings.localized("about.build.xcode", fallback: "Xcode"),
                        value: toolchain,
                        monospaced: true
                    )
                }
                if let sdk = snapshot.buildInfo.sdkVersion, !sdk.isEmpty {
                    CopyableInfoRow(
                        label: AboutStrings.localized("about.build.sdk", fallback: "SDK Version"),
                        value: sdk,
                        monospaced: true
                    )
                }
            }

            if snapshot.buildInfo.hasCIInfo {
                Section(header: Text(AboutStrings.localized("about.build.ciHeader", fallback: "GitHub Actions CI"))) {
                    if let runId = snapshot.buildInfo.ciRunId, !runId.isEmpty {
                        CopyableInfoRow(
                            label: AboutStrings.localized("about.build.ciRunId", fallback: "Run ID"),
                            value: runId,
                            monospaced: true
                        )
                    }
                    if let runURL = snapshot.buildInfo.parsedCIRunURL {
                        ExternalLinkRow(
                            title: AboutStrings.localized("about.build.openCIRun", fallback: "Open CI Build Record"),
                            subtitle: nil,
                            url: runURL
                        )
                    }
                }
            }

            if !snapshot.buildInfo.nativeDependencies.isEmpty {
                Section(header: Text(AboutStrings.localized("about.build.nativeDepsHeader", fallback: "Native Dependencies Provenance"))) {
                    if let mode = snapshot.buildInfo.nativeDependenciesSourceMode, !mode.isEmpty {
                        CopyableInfoRow(
                            label: AboutStrings.localized("about.dependencies.nativeMode", fallback: "Build Mode"),
                            value: mode
                        )
                    }
                    if let tc = snapshot.buildInfo.nativeDependenciesToolchain, !tc.isEmpty {
                        CopyableInfoRow(
                            label: AboutStrings.localized("about.build.nativeToolchain", fallback: "Dependency Toolchain"),
                            value: tc,
                            monospaced: true
                        )
                    }
                    ForEach(snapshot.buildInfo.nativeDependencies) { dep in
                        CopyableInfoRow(
                            label: "\(dep.name) (\(dep.provenanceStatus.displayLabel))",
                            value: dep.sourceSHA256.isEmpty ? dep.version : "\(dep.version) — sha256:\(dep.sourceSHA256.prefix(16))…",
                            monospaced: true
                        )
                    }
                }
            }

            if !snapshot.buildInfo.submodules.isEmpty {
                Section(header: Text(AboutStrings.localized("about.build.submodulesHeader", fallback: "Git Submodules"))) {
                    ForEach(snapshot.buildInfo.submodules) { sub in
                        CopyableInfoRow(
                            label: sub.path,
                            value: sub.commit,
                            monospaced: true
                        )
                    }
                }
            }

            if !snapshot.buildInfo.swiftPackages.isEmpty {
                Section(header: Text(AboutStrings.localized("about.build.swiftpmHeader", fallback: "SwiftPM Dependencies"))) {
                    ForEach(snapshot.buildInfo.swiftPackages) { pkg in
                        CopyableInfoRow(
                            label: pkg.identity,
                            value: "\(pkg.version) (\(pkg.shortRevision))",
                            monospaced: true
                        )
                    }
                }
            }
        }
        .aboutListStyle()
        .aboutInlineNavigationTitle(AboutStrings.localized("about.row.buildInfo", fallback: "Build Information"))
    }

    private func copyFullDiagnostics() {
        AboutClipboard.copy(snapshot.diagnosticSummaryText())
        copiedDiagnostics = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
            copiedDiagnostics = false
        }
    }
}
