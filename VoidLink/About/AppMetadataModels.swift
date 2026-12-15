//
//  AppMetadataModels.swift
//  VoidLink
//
//  Created in unofficial fork (suhli/VoidLink-previously-moonlight-zwm).
//  Licensed under GPL-3.0 (see LICENSE.txt).
//

import Foundation

enum AppMetadataSchema {
    static let currentVersion = 1
}

// MARK: - Static Project Metadata (AppMetadata.json)

struct RepositoryReference: Codable, Equatable, Identifiable {
    let id: String
    let name: String
    let role: String
    let url: String
    let releasesUrl: String?
    let branch: String?
    let description: String

    var parsedURL: URL? {
        URL(string: url)
    }

    var parsedReleasesURL: URL? {
        guard let releasesUrl else { return nil }
        return URL(string: releasesUrl)
    }
}

struct RepositoryCollection: Codable, Equatable {
    let fork: RepositoryReference
    let upstream: RepositoryReference
    let original: RepositoryReference

    var orderedList: [RepositoryReference] {
        [fork, upstream, original]
    }
}

struct AttributionEntry: Codable, Equatable, Identifiable {
    let id: String
    let name: String
    let role: String
    let copyright: String
    let url: String

    var parsedURL: URL? {
        URL(string: url)
    }
}

struct AppMetadataDocument: Codable, Equatable {
    let schemaVersion: Int
    let projectName: String
    let forkBadge: String
    let forkSubtitle: String
    let projectDescription: String
    let licenseIdentifier: String
    let lineage: [String]
    let forkBaseCommit: String
    let repositories: RepositoryCollection
    let independenceNotice: String
    let requiredAttributions: [AttributionEntry]
    let upstreamNamedContributors: [String]

    var lineageSummary: String {
        lineage.joined(separator: " → ")
    }
}

// MARK: - Dynamic Build Info (BuildInfo.json)

struct SubmoduleBuildRecord: Codable, Equatable, Identifiable {
    var id: String { path }
    let path: String
    let commit: String
    let shortCommit: String
    let describe: String?
    let initialized: Bool
    let url: String
}

struct SwiftPackageBuildRecord: Codable, Equatable, Identifiable {
    var id: String { identity }
    let identity: String
    let version: String
    let revision: String
    let shortRevision: String
    let location: String
}

struct NativeDependencyBuildRecord: Codable, Equatable, Identifiable {
    var id: String { name }
    let name: String
    let version: String
    let sourceURL: String
    let sourceSHA256: String
    let provenanceStatus: ProvenanceStatus
}

struct BuildInfoDocument: Codable, Equatable {
    let schemaVersion: Int
    let releaseVersion: String?
    let marketingVersion: String?
    let buildVersion: String?
    let gitCommitSHA: String?
    let gitShortSHA: String?
    let gitBranch: String?
    let gitTag: String?
    let buildTimestampUTC: String?
    let buildConfiguration: String
    let targetName: String
    let platform: String
    let architecture: String
    let xcodeVersion: String?
    let xcodeBuildNumber: String?
    let sdkVersion: String?
    let ciRunId: String?
    let ciRunURL: String?
    let commitURL: String?
    let releasesURL: String?
    let nativeDependenciesSourceMode: String?
    let nativeDependenciesToolchain: String?
    let submodules: [SubmoduleBuildRecord]
    let swiftPackages: [SwiftPackageBuildRecord]
    let nativeDependencies: [NativeDependencyBuildRecord]

    var hasCIInfo: Bool {
        if let ciRunId, !ciRunId.isEmpty { return true }
        if let ciRunURL, !ciRunURL.isEmpty { return true }
        return false
    }

    var parsedCommitURL: URL? {
        guard let commitURL, !commitURL.isEmpty else { return nil }
        return URL(string: commitURL)
    }

    var parsedCIRunURL: URL? {
        guard let ciRunURL, !ciRunURL.isEmpty else { return nil }
        return URL(string: ciRunURL)
    }

    var parsedReleasesURL: URL? {
        guard let releasesURL, !releasesURL.isEmpty else { return nil }
        return URL(string: releasesURL)
    }

    var formattedXcodeToolchain: String? {
        guard let xcodeVersion, !xcodeVersion.isEmpty else { return nil }
        if let xcodeBuildNumber, !xcodeBuildNumber.isEmpty {
            return "Xcode \(xcodeVersion) (\(xcodeBuildNumber))"
        }
        return "Xcode \(xcodeVersion)"
    }
}

// MARK: - Contributors (Contributors.json)

struct ContributorRecord: Codable, Equatable, Identifiable {
    var id: String { "\(role):\(name)" }
    let name: String
    let role: String
    let commitCount: Int?
}

struct ContributorsDocument: Codable, Equatable {
    let schemaVersion: Int
    let historyComplete: Bool
    let historyNote: String?
    let botFilteredCount: Int
    let requiredAttributions: [AttributionEntry]
    let forkContributors: [ContributorRecord]
    let upstreamContributors: [ContributorRecord]
}

// MARK: - Third-Party Dependencies (Dependencies.json)

enum DependencyCategory: String, Codable, CaseIterable, Equatable {
    case direct
    case transitive
    case vendored
    case notBuilt

    var localizationKey: String {
        switch self {
        case .direct: return "about.dependencies.category.direct"
        case .transitive: return "about.dependencies.category.transitive"
        case .vendored: return "about.dependencies.category.vendored"
        case .notBuilt: return "about.dependencies.category.notBuilt"
        }
    }
}

enum ProvenanceStatus: String, Codable, Equatable {
    case verified
    case unverified
    case unknown

    var displayLabel: String {
        switch self {
        case .verified: return "Verified"
        case .unverified: return "Unverified"
        case .unknown: return "Unknown"
        }
    }
}

struct DependencyRecord: Codable, Equatable, Identifiable {
    let id: String
    let name: String
    let versionOrCommit: String
    let license: String
    let sourceURL: String
    let purpose: String
    let buildMethod: String
    let category: DependencyCategory
    let includedInCurrentTarget: Bool
    let provenanceStatus: ProvenanceStatus
    let notes: String?

    var parsedSourceURL: URL? {
        guard !sourceURL.isEmpty else { return nil }
        return URL(string: sourceURL)
    }
}

struct DependenciesDocument: Codable, Equatable {
    let schemaVersion: Int
    let targetName: String
    let isIOSTarget: Bool
    let nativeDependenciesSourceMode: String
    let dependencies: [DependencyRecord]

    func dependencies(in category: DependencyCategory) -> [DependencyRecord] {
        dependencies.filter { $0.category == category }
    }
}

// MARK: - Bundled License Document

struct LicenseDocumentItem: Equatable, Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let relativePath: String
    let content: String?

    var isAvailable: Bool {
        guard let content else { return false }
        return !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

// MARK: - Unified AppMetadata Snapshot

struct AppMetadataSnapshot: Equatable {
    let appDisplayName: String
    let bundleShortVersion: String?
    let bundleBuildVersion: String?
    let metadata: AppMetadataDocument
    let buildInfo: BuildInfoDocument
    let contributors: ContributorsDocument
    let dependencies: DependenciesDocument
    let changelogText: String?
    let licenseDocuments: [LicenseDocumentItem]
    let usedFallbackMetadata: Bool

    /// Displays the full Release version from build metadata first (e.g. `3.5.23-cus.rc1`),
    /// falling back to `CFBundleShortVersionString` for local builds without generated metadata.
    var displayReleaseVersion: String {
        if let releaseVersion = buildInfo.releaseVersion?.trimmingCharacters(in: .whitespacesAndNewlines),
           !releaseVersion.isEmpty {
            return releaseVersion
        }
        if let short = bundleShortVersion?.trimmingCharacters(in: .whitespacesAndNewlines),
           !short.isEmpty {
            return short
        }
        return "Unknown"
    }

    var effectiveMarketingVersion: String {
        if let mv = buildInfo.marketingVersion, !mv.isEmpty { return mv }
        if let short = bundleShortVersion, !short.isEmpty { return short }
        return "Unknown"
    }

    var effectiveBuildVersion: String {
        if let bv = buildInfo.buildVersion, !bv.isEmpty { return bv }
        if let build = bundleBuildVersion, !build.isEmpty { return build }
        return "Unknown"
    }

    var releasesURL: URL? {
        buildInfo.parsedReleasesURL ?? metadata.repositories.fork.parsedReleasesURL
    }

    /// Generates a plain-text diagnostic summary suitable for one-tap clipboard copy.
    func diagnosticSummaryText() -> String {
        var lines: [String] = []
        lines.append("\(appDisplayName) (\(metadata.forkBadge))")
        lines.append("Release Version: \(displayReleaseVersion)")
        lines.append("Marketing Version: \(effectiveMarketingVersion)")
        lines.append("Build Version: \(effectiveBuildVersion)")
        lines.append("Lineage: \(metadata.lineageSummary)")
        lines.append("License: \(metadata.licenseIdentifier)")
        lines.append("Repository: \(metadata.repositories.fork.url)")
        if let sha = buildInfo.gitCommitSHA, !sha.isEmpty {
            lines.append("Git Commit: \(sha)")
        }
        if let branch = buildInfo.gitBranch, !branch.isEmpty {
            lines.append("Git Branch: \(branch)")
        }
        if let tag = buildInfo.gitTag, !tag.isEmpty {
            lines.append("Git Tag: \(tag)")
        }
        if let ts = buildInfo.buildTimestampUTC, !ts.isEmpty {
            lines.append("Build Time (UTC): \(ts)")
        }
        lines.append("Configuration: \(buildInfo.buildConfiguration)")
        lines.append("Target: \(buildInfo.targetName) (\(buildInfo.platform) / \(buildInfo.architecture))")
        if let toolchain = buildInfo.formattedXcodeToolchain {
            lines.append("Toolchain: \(toolchain)")
        }
        if let sdk = buildInfo.sdkVersion, !sdk.isEmpty {
            lines.append("SDK Version: \(sdk)")
        }
        if let runId = buildInfo.ciRunId, !runId.isEmpty {
            lines.append("CI Run ID: \(runId)")
        }
        if let runURL = buildInfo.ciRunURL, !runURL.isEmpty {
            lines.append("CI Run URL: \(runURL)")
        }
        if let depsMode = buildInfo.nativeDependenciesSourceMode, !depsMode.isEmpty {
            lines.append("Native Dependencies Mode: \(depsMode)")
        }
        if !buildInfo.nativeDependencies.isEmpty {
            let summary = buildInfo.nativeDependencies
                .map { "\($0.name) \($0.version) [\($0.provenanceStatus.displayLabel)]" }
                .joined(separator: ", ")
            lines.append("Native Dependencies: \(summary)")
        }
        if !buildInfo.swiftPackages.isEmpty {
            let summary = buildInfo.swiftPackages
                .map { "\($0.identity)@\($0.version) (\($0.shortRevision))" }
                .joined(separator: ", ")
            lines.append("SwiftPM Pins: \(summary)")
        }
        return lines.joined(separator: "\n")
    }
}
