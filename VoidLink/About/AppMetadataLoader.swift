//
//  AppMetadataLoader.swift
//  VoidLink
//
//  Created in unofficial fork (suhli/VoidLink-previously-moonlight-zwm).
//  Licensed under GPL-3.0 (see LICENSE.txt).
//

import Foundation

final class AppMetadataLoader {
    static let shared = AppMetadataLoader()

    private let metadataSubdirectory = "BuildMetadata"
    private let decoder = JSONDecoder()

    private let licenseManifest: [(id: String, title: String, subtitle: String, relativePath: String)] = [
        ("gpl-3.0", "GNU General Public License v3.0", "Application License (LICENSE.txt)", "LICENSE.txt"),
        ("third-party-notices", "Third-Party Notices", "Copyrights & Dependency Notices (THIRD-PARTY-NOTICES.txt)", "THIRD-PARTY-NOTICES.txt"),
        ("lgpl-2.1", "GNU Lesser General Public License v2.1", "FFmpeg License (licenses/LGPL-2.1.txt)", "licenses/LGPL-2.1.txt"),
        ("apache-2.0", "Apache License 2.0", "OpenSSL, Audio Haptics & Swift Collections (licenses/Apache-2.0.txt)", "licenses/Apache-2.0.txt"),
        ("swift-exception", "Swift Runtime Library Exception", "Swift Collections Exception (licenses/Swift-Runtime-Library-Exception.txt)", "licenses/Swift-Runtime-Library-Exception.txt"),
    ]

    init() {}

    func load(from bundle: Bundle = .main) -> AppMetadataSnapshot {
        let resourceRoot = bundle.resourceURL
        let displayName = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? "VoidLink"
        let shortVersion = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let buildVersion = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        return load(
            resourceRootURL: resourceRoot,
            appDisplayName: displayName,
            bundleShortVersion: shortVersion,
            bundleBuildVersion: buildVersion
        )
    }

    func load(
        resourceRootURL: URL?,
        appDisplayName: String = "VoidLink",
        bundleShortVersion: String? = nil,
        bundleBuildVersion: String? = nil
    ) -> AppMetadataSnapshot {
        let metadataDir = resourceRootURL?.appendingPathComponent(metadataSubdirectory, isDirectory: true)

        var usedFallback = false

        let metadata: AppMetadataDocument
        if let decoded: AppMetadataDocument = decodeJSON(named: "AppMetadata.json", in: metadataDir),
           decoded.schemaVersion == AppMetadataSchema.currentVersion {
            metadata = decoded
        } else {
            metadata = Self.fallbackMetadata()
            usedFallback = true
        }

        let buildInfo: BuildInfoDocument
        if let decoded: BuildInfoDocument = decodeJSON(named: "BuildInfo.json", in: metadataDir),
           decoded.schemaVersion == AppMetadataSchema.currentVersion {
            buildInfo = decoded
        } else {
            buildInfo = Self.fallbackBuildInfo(
                marketingVersion: bundleShortVersion,
                buildVersion: bundleBuildVersion,
                releasesURL: metadata.repositories.fork.releasesUrl
            )
            usedFallback = true
        }

        let contributors: ContributorsDocument
        if let decoded: ContributorsDocument = decodeJSON(named: "Contributors.json", in: metadataDir),
           decoded.schemaVersion == AppMetadataSchema.currentVersion {
            contributors = decoded
        } else {
            contributors = Self.fallbackContributors(attributions: metadata.requiredAttributions, namedUpstream: metadata.upstreamNamedContributors)
            usedFallback = true
        }

        let dependencies: DependenciesDocument
        if let decoded: DependenciesDocument = decodeJSON(named: "Dependencies.json", in: metadataDir),
           decoded.schemaVersion == AppMetadataSchema.currentVersion {
            dependencies = decoded
        } else {
            dependencies = Self.fallbackDependencies()
            usedFallback = true
        }

        let changelogText = readTextFile(at: metadataDir?.appendingPathComponent("CHANGELOG.md"))
        let licenses = licenseManifest.map { item -> LicenseDocumentItem in
            let url = resourceRootURL?.appendingPathComponent(item.relativePath)
            return LicenseDocumentItem(
                id: item.id,
                title: item.title,
                subtitle: item.subtitle,
                relativePath: item.relativePath,
                content: readTextFile(at: url)
            )
        }

        return AppMetadataSnapshot(
            appDisplayName: appDisplayName,
            bundleShortVersion: bundleShortVersion,
            bundleBuildVersion: bundleBuildVersion,
            metadata: metadata,
            buildInfo: buildInfo,
            contributors: contributors,
            dependencies: dependencies,
            changelogText: changelogText,
            licenseDocuments: licenses,
            usedFallbackMetadata: usedFallback
        )
    }

    private func decodeJSON<T: Decodable>(named fileName: String, in directory: URL?) -> T? {
        guard let fileURL = directory?.appendingPathComponent(fileName),
              let data = try? Data(contentsOf: fileURL) else {
            return nil
        }
        return try? decoder.decode(T.self, from: data)
    }

    private func readTextFile(at url: URL?) -> String? {
        guard let url,
              let text = try? String(contentsOf: url, encoding: .utf8),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return text
    }

    // MARK: - Safe Local & Preview Fallbacks

    static func fallbackMetadata() -> AppMetadataDocument {
        AppMetadataDocument(
            schemaVersion: AppMetadataSchema.currentVersion,
            projectName: "VoidLink",
            forkBadge: "Unofficial Fork",
            forkSubtitle: "Independently maintained personal fork of VoidLink",
            projectDescription: "An unofficial, independently maintained iOS/iPadOS/tvOS game streaming client fork based on VoidLink (originally derived from Moonlight iOS).",
            licenseIdentifier: "GPL-3.0",
            lineage: ["Moonlight iOS", "VoidLink", "Current Fork"],
            forkBaseCommit: "201ecd73b157145b369196c8aaadacc7207eb374",
            repositories: RepositoryCollection(
                fork: RepositoryReference(
                    id: "fork",
                    name: "Current Fork (suhli)",
                    role: "Current Fork",
                    url: "https://github.com/suhli/VoidLink-previously-moonlight-zwm",
                    releasesUrl: "https://github.com/suhli/VoidLink-previously-moonlight-zwm/releases",
                    branch: "dev",
                    description: "Unofficial personal fork maintained independently on the dev branch."
                ),
                upstream: RepositoryReference(
                    id: "upstream",
                    name: "VoidLink (Upstream)",
                    role: "Upstream Project",
                    url: "https://github.com/The-Fried-Fish/VoidLink-previously-moonlight-zwm",
                    releasesUrl: nil,
                    branch: "Integration",
                    description: "Upstream VoidLink project by True砖家 (True Zhuanjia) and community contributors."
                ),
                original: RepositoryReference(
                    id: "original",
                    name: "Moonlight iOS",
                    role: "Original Project",
                    url: "https://github.com/moonlight-stream/moonlight-ios",
                    releasesUrl: nil,
                    branch: "master",
                    description: "Original open-source Moonlight Game Streaming client for iOS and tvOS."
                )
            ),
            independenceNotice: "This build is an independently maintained unofficial personal fork, not the official upstream App Store release. It is not affiliated with, authorized by, or endorsed by the upstream VoidLink authors or the Moonlight Game Streaming Project.",
            requiredAttributions: [
                AttributionEntry(
                    id: "moonlight",
                    name: "Moonlight Game Streaming Project",
                    role: "Original Project (moonlight-iOS / moonlight-common-c)",
                    copyright: "Copyright © Moonlight Game Streaming Project and contributors",
                    url: "https://github.com/moonlight-stream/moonlight-ios"
                ),
                AttributionEntry(
                    id: "voidlink",
                    name: "True砖家 (True Zhuanjia) & VoidLink Contributors",
                    role: "Upstream Project (VoidLink)",
                    copyright: "Copyright © True砖家 (True Zhuanjia) and VoidLink contributors",
                    url: "https://github.com/The-Fried-Fish/VoidLink-previously-moonlight-zwm"
                ),
                AttributionEntry(
                    id: "fork",
                    name: "suhli",
                    role: "Unofficial Fork Maintainer (dev branch)",
                    copyright: "Modified in unofficial fork under GNU GPL v3.0",
                    url: "https://github.com/suhli/VoidLink-previously-moonlight-zwm"
                ),
            ],
            upstreamNamedContributors: [
                "TrueZhuangJia",
                "stefanilijev97",
                "Acaki",
                "seastwood",
                "Danos0100",
                "xzzpig",
                "King0fSpace",
            ]
        )
    }

    static func fallbackBuildInfo(
        marketingVersion: String?,
        buildVersion: String?,
        releasesURL: String?
    ) -> BuildInfoDocument {
#if DEBUG
        let configuration = "Debug"
#else
        let configuration = "Release"
#endif
#if os(tvOS)
        let platform = "appletvos"
        let targetName = "VoidLink TV"
#else
        let platform = "iphoneos"
        let targetName = "VoidLink"
#endif
        return BuildInfoDocument(
            schemaVersion: AppMetadataSchema.currentVersion,
            releaseVersion: marketingVersion,
            marketingVersion: marketingVersion,
            buildVersion: buildVersion,
            gitCommitSHA: nil,
            gitShortSHA: nil,
            gitBranch: nil,
            gitTag: nil,
            buildTimestampUTC: nil,
            buildConfiguration: configuration,
            targetName: targetName,
            platform: platform,
            architecture: "Unknown",
            xcodeVersion: nil,
            xcodeBuildNumber: nil,
            sdkVersion: nil,
            ciRunId: nil,
            ciRunURL: nil,
            commitURL: nil,
            releasesURL: releasesURL,
            nativeDependenciesSourceMode: "Local fallback (BuildMetadata unavailable)",
            nativeDependenciesToolchain: nil,
            submodules: [],
            swiftPackages: [],
            nativeDependencies: []
        )
    }

    static func fallbackContributors(
        attributions: [AttributionEntry],
        namedUpstream: [String]
    ) -> ContributorsDocument {
        ContributorsDocument(
            schemaVersion: AppMetadataSchema.currentVersion,
            historyComplete: false,
            historyNote: "Bundled contributor metadata was not found; showing static project attributions.",
            botFilteredCount: 0,
            requiredAttributions: attributions,
            forkContributors: [
                ContributorRecord(name: "suhli", role: "Fork Contributor", commitCount: nil),
            ],
            upstreamContributors: namedUpstream.map {
                ContributorRecord(name: $0, role: "Upstream Contributor", commitCount: nil)
            }
        )
    }

    static func fallbackDependencies() -> DependenciesDocument {
        DependenciesDocument(
            schemaVersion: AppMetadataSchema.currentVersion,
            targetName: "VoidLink",
            isIOSTarget: true,
            nativeDependenciesSourceMode: "Unknown (BuildMetadata unavailable)",
            dependencies: []
        )
    }

    static func previewSnapshot() -> AppMetadataSnapshot {
        let meta = fallbackMetadata()
        let build = BuildInfoDocument(
            schemaVersion: AppMetadataSchema.currentVersion,
            releaseVersion: "3.5.23-cus.rc1",
            marketingVersion: "3.5.23",
            buildVersion: "3.5.23000",
            gitCommitSHA: "959fa63911b32673a0231e3d8a21206f45094422",
            gitShortSHA: "959fa639",
            gitBranch: "dev",
            gitTag: "v3.5.23-cus.rc1",
            buildTimestampUTC: "2026-12-15T08:00:00Z",
            buildConfiguration: "Release",
            targetName: "VoidLink",
            platform: "iphoneos",
            architecture: "arm64",
            xcodeVersion: "26.2",
            xcodeBuildNumber: "17C52",
            sdkVersion: "26.2",
            ciRunId: "123456789",
            ciRunURL: "https://github.com/suhli/VoidLink-previously-moonlight-zwm/actions/runs/123456789",
            commitURL: "https://github.com/suhli/VoidLink-previously-moonlight-zwm/commit/959fa63911b32673a0231e3d8a21206f45094422",
            releasesURL: meta.repositories.fork.releasesUrl,
            nativeDependenciesSourceMode: "rebuilt from official source",
            nativeDependenciesToolchain: "Xcode 26.2 / iOS SDK 26.2",
            submodules: [
                SubmoduleBuildRecord(path: "moonlight-common/moonlight-common-c", commit: "efed38d070d0a271e56190b3525173b56ef3d102", shortCommit: "efed38d0", describe: nil, initialized: true, url: "https://github.com/TrueZhuangJia/voidlink-c.git"),
            ],
            swiftPackages: [
                SwiftPackageBuildRecord(identity: "svgkit", version: "3.0.0", revision: "58152b9f7c85eab239160b36ffdfd364aa43d666", shortRevision: "58152b9f", location: "https://github.com/SVGKit/SVGKit.git"),
            ],
            nativeDependencies: [
                NativeDependencyBuildRecord(name: "FFmpeg", version: "6.1.2", sourceURL: "https://ffmpeg.org/releases/ffmpeg-6.1.2.tar.xz", sourceSHA256: "3b624649", provenanceStatus: .verified),
                NativeDependencyBuildRecord(name: "OpenSSL", version: "3.3.2", sourceURL: "https://github.com/openssl/openssl/releases/download/openssl-3.3.2/openssl-3.3.2.tar.gz", sourceSHA256: "2e8a40b0", provenanceStatus: .verified),
            ]
        )
        return AppMetadataSnapshot(
            appDisplayName: "VoidLink",
            bundleShortVersion: "3.5.23",
            bundleBuildVersion: "3.5.23000",
            metadata: meta,
            buildInfo: build,
            contributors: fallbackContributors(attributions: meta.requiredAttributions, namedUpstream: meta.upstreamNamedContributors),
            dependencies: DependenciesDocument(
                schemaVersion: AppMetadataSchema.currentVersion,
                targetName: "VoidLink",
                isIOSTarget: true,
                nativeDependenciesSourceMode: "rebuilt from official source",
                dependencies: [
                    DependencyRecord(id: "ffmpeg", name: "FFmpeg", versionOrCommit: "6.1.2", license: "LGPL-2.1-or-later", sourceURL: "https://ffmpeg.org/releases/ffmpeg-6.1.2.tar.xz", purpose: "Video bitstream parsing and FLV muxing", buildMethod: "Source-built", category: .direct, includedInCurrentTarget: true, provenanceStatus: .verified, notes: nil),
                    DependencyRecord(id: "swift-log", name: "swift-log", versionOrCommit: "1.8.0", license: "Apache-2.0", sourceURL: "https://github.com/apple/swift-log", purpose: "Unused SwiftPM manifest entry", buildMethod: "Not linked", category: .notBuilt, includedInCurrentTarget: false, provenanceStatus: .verified, notes: nil),
                ]
            ),
            changelogText: "# Changelog\n\n## [Unreleased] - dev\n- Redesigned About screen and automated build metadata.",
            licenseDocuments: [
                LicenseDocumentItem(id: "gpl-3.0", title: "GNU General Public License v3.0", subtitle: "LICENSE.txt", relativePath: "LICENSE.txt", content: "GNU GENERAL PUBLIC LICENSE Version 3..."),
            ],
            usedFallbackMetadata: false
        )
    }
}
