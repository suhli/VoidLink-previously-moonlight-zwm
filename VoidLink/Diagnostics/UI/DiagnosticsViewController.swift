//
//  DiagnosticsViewController.swift
//  VoidLink
//
//  UIKit host controller for DiagnosticsSettingsView (full & in-stream quick mode).
//  Licensed under GPL-3.0 (see LICENSE.txt).
//

import SwiftUI
import UIKit

@objcMembers
final class DiagnosticsViewController: UIViewController {
    private let inStreamMode: Bool

    // Explicit Objective-C selector required because first-word "in" in `inStreamMode` is a Swift
    // preposition; without `@objc(initWithInStreamMode:)`, Swift synthesizes `initInStreamMode:`.
    @objc(initWithInStreamMode:)
    init(inStreamMode: Bool = false) {
        self.inStreamMode = inStreamMode
        super.init(nibName: nil, bundle: nil)
#if os(tvOS)
        modalPresentationStyle = .fullScreen
#else
        modalPresentationStyle = .pageSheet
#endif
    }

    required init?(coder: NSCoder) {
        self.inStreamMode = false
        super.init(coder: coder)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        Self.installStateSnapshotProviderIfNeeded()
        view.backgroundColor = ThemeManager.menuBackgroundColor

        if #available(iOS 14.0, tvOS 14.0, *) {
            let viewModel = DiagnosticsSettingsViewModel()
            let rootView = DiagnosticsSettingsView(
                viewModel: viewModel,
                inStreamMode: inStreamMode,
                onDismiss: { [weak self] in
                    self?.dismiss(animated: true)
                },
                onShareArchive: { [weak self] archiveURL in
                    self?.presentExportShare(for: archiveURL)
                }
            )
            let hosting = UIHostingController(rootView: rootView)
            addChild(hosting)
            hosting.view.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(hosting.view)
            NSLayoutConstraint.activate([
                hosting.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                hosting.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                hosting.view.topAnchor.constraint(equalTo: view.topAnchor),
                hosting.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            ])
            hosting.didMove(toParent: self)
        }
    }

    private func presentExportShare(for archiveURL: URL) {
#if !os(tvOS)
        let activity = UIActivityViewController(activityItems: [archiveURL], applicationActivities: nil)
        activity.completionWithItemsHandler = { _, completed, _, error in
            AppLogger.shared.info(
                .diagnostics,
                event: "diagnostics.export.share_finished",
                "Diagnostic export share sheet closed",
                fields: [
                    "completed": .bool(completed),
                    "has_error": .bool(error != nil),
                ]
            )
        }
        if let popover = activity.popoverPresentationController {
            popover.sourceView = view
            popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
            popover.permittedArrowDirections = []
        }
        present(activity, animated: true)
#else
        let alert = UIAlertController(
            title: DiagnosticsStrings.localized("diagnostics.export.tvSavedTitle", fallback: "Diagnostic Archive Ready"),
            message: DiagnosticsStrings.localized(
                "diagnostics.export.tvSavedMessage",
                fallback: "Saved locally on Apple TV: \(archiveURL.lastPathComponent)"
            ),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
#endif
    }

    private static var snapshotProviderInstalled = false

    static func installStateSnapshotProviderIfNeeded() {
        guard !snapshotProviderInstalled else { return }
        snapshotProviderInstalled = true
        AppLogger.shared.registerStateSnapshotProvider {
            collectRedactedSettingsSnapshot()
        }
    }

    static func collectRedactedSettingsSnapshot() -> [String: String] {
        let bundle = AppMetadataLoader.shared.load()
        let config = AppLogger.shared.configurationStore.snapshot
        var result: [String: String] = [
            "release_version": bundle.displayReleaseVersion,
            "git_commit": bundle.buildInfo.gitCommitSHA.map { String($0.prefix(8)) } ?? "unknown",
            "detailed_enabled": config.detailedDiagnosticsEnabled ? "true" : "false",
            "global_level": config.globalLevel.name,
            "metrics_enabled": config.metricsCollectionEnabled ? "true" : "false",
            "stream_active": AppLogger.shared.currentStreamSessionId != nil ? "true" : "false",
        ]
        if let settings = DataManager().getSettings() {
            result["fps_setting"] = "\(settings.framerate?.intValue ?? 0)"
            result["bitrate_kbps"] = "\(settings.bitrate?.intValue ?? 0)"
            result["hdr_enabled"] = settings.enableHdr ? "true" : "false"
            result["touch_mode"] = "\(settings.touchMode?.intValue ?? 0)"
            result["rendering_backend"] = "\(settings.renderingBackend?.intValue ?? 0)"
            result["frame_pacing_mode"] = "\(settings.framePacingMode?.intValue ?? 0)"
        }
        return result
    }
}
