//
//  AppMetadataTests.swift
//  VoidLinkTests
//
//  UI-independent unit tests for AppMetadataLoader, version display priority,
//  diagnostic summary formatting, and missing/invalid resource fallbacks.
//

import XCTest
@testable import VoidLink

final class AppMetadataTests: XCTestCase {

    func testLoadsBundledMetadataAndPrefersFullReleaseVersion() throws {
        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let metaDir = tempRoot.appendingPathComponent("BuildMetadata", isDirectory: true)
        let licensesDir = tempRoot.appendingPathComponent("licenses", isDirectory: true)
        try FileManager.default.createDirectory(at: metaDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: licensesDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let encoder = JSONEncoder()
        let preview = AppMetadataLoader.previewSnapshot()
        try encoder.encode(preview.metadata).write(to: metaDir.appendingPathComponent("AppMetadata.json"))
        try encoder.encode(preview.buildInfo).write(to: metaDir.appendingPathComponent("BuildInfo.json"))
        try encoder.encode(preview.contributors).write(to: metaDir.appendingPathComponent("Contributors.json"))
        try encoder.encode(preview.dependencies).write(to: metaDir.appendingPathComponent("Dependencies.json"))
        try "# Changelog\n\n- Test entry".write(to: metaDir.appendingPathComponent("CHANGELOG.md"), atomically: true, encoding: .utf8)
        try "GNU GENERAL PUBLIC LICENSE Version 3".write(to: tempRoot.appendingPathComponent("LICENSE.txt"), atomically: true, encoding: .utf8)

        let loaded = AppMetadataLoader().load(
            resourceRootURL: tempRoot,
            appDisplayName: "VoidLink",
            bundleShortVersion: "3.5.23",
            bundleBuildVersion: "3.5.23000"
        )

        XCTAssertFalse(loaded.usedFallbackMetadata)
        XCTAssertEqual(loaded.displayReleaseVersion, "3.5.23-cus.rc1")
        XCTAssertEqual(loaded.effectiveMarketingVersion, "3.5.23")
        XCTAssertEqual(loaded.effectiveBuildVersion, "3.5.23000")
        XCTAssertEqual(loaded.metadata.lineageSummary, "Moonlight iOS → VoidLink → Current Fork")
        XCTAssertTrue(loaded.buildInfo.hasCIInfo)
        XCTAssertEqual(loaded.changelogText, "# Changelog\n\n- Test entry")
        XCTAssertTrue(loaded.licenseDocuments.first(where: { $0.id == "gpl-3.0" })?.isAvailable == true)
        XCTAssertEqual(loaded.dependencies.dependencies(in: .notBuilt).first?.id, "swift-log")
        XCTAssertEqual(loaded.dependencies.dependencies(in: .notBuilt).first?.includedInCurrentTarget, false)
    }

    func testMissingResourcesFallBackSafelyToBundleVersion() {
        let emptyRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let loaded = AppMetadataLoader().load(
            resourceRootURL: emptyRoot,
            appDisplayName: "VoidLink",
            bundleShortVersion: "3.5.23",
            bundleBuildVersion: "3.5.23000"
        )

        XCTAssertTrue(loaded.usedFallbackMetadata)
        XCTAssertEqual(loaded.displayReleaseVersion, "3.5.23")
        XCTAssertEqual(loaded.effectiveMarketingVersion, "3.5.23")
        XCTAssertEqual(loaded.effectiveBuildVersion, "3.5.23000")
        XCTAssertFalse(loaded.buildInfo.hasCIInfo)
        XCTAssertEqual(loaded.metadata.licenseIdentifier, "GPL-3.0")
        XCTAssertEqual(loaded.metadata.requiredAttributions.count, 3)
        XCTAssertNil(loaded.changelogText)
    }

    func testIncompatibleSchemaVersionTriggersFallbackWithoutCrashing() throws {
        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let metaDir = tempRoot.appendingPathComponent("BuildMetadata", isDirectory: true)
        try FileManager.default.createDirectory(at: metaDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        try "{\"schemaVersion\": 999}".write(to: metaDir.appendingPathComponent("AppMetadata.json"), atomically: true, encoding: .utf8)
        try "{\"schemaVersion\": 999}".write(to: metaDir.appendingPathComponent("BuildInfo.json"), atomically: true, encoding: .utf8)

        let loaded = AppMetadataLoader().load(
            resourceRootURL: tempRoot,
            appDisplayName: "VoidLink",
            bundleShortVersion: "3.5.24",
            bundleBuildVersion: "3.5.24000"
        )

        XCTAssertTrue(loaded.usedFallbackMetadata)
        XCTAssertEqual(loaded.displayReleaseVersion, "3.5.24")
        XCTAssertEqual(loaded.metadata.lineageSummary, "Moonlight iOS → VoidLink → Current Fork")
    }

    func testDiagnosticSummaryIncludesReleaseVersionAndOmitsMissingCIFields() {
        let fallback = AppMetadataLoader().load(
            resourceRootURL: nil,
            appDisplayName: "VoidLink",
            bundleShortVersion: "3.5.23",
            bundleBuildVersion: "3.5.23000"
        )
        let localSummary = fallback.diagnosticSummaryText()
        XCTAssertTrue(localSummary.contains("Release Version: 3.5.23"))
        XCTAssertTrue(localSummary.contains("License: GPL-3.0"))
        XCTAssertFalse(localSummary.contains("CI Run ID:"))

        let ciSummary = AppMetadataLoader.previewSnapshot().diagnosticSummaryText()
        XCTAssertTrue(ciSummary.contains("Release Version: 3.5.23-cus.rc1"))
        XCTAssertTrue(ciSummary.contains("CI Run ID: 123456789"))
        XCTAssertTrue(ciSummary.contains("Git Commit: 959fa63911b32673a0231e3d8a21206f45094422"))
    }
}
