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
    private var activeViewModelStorage: AnyObject?
    private var activeSaveArchiveName: String?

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
            self.activeViewModelStorage = viewModel
            let rootView = DiagnosticsSettingsView(
                viewModel: viewModel,
                inStreamMode: inStreamMode,
                onDismiss: { [weak self] in
                    self?.dismiss(animated: true)
                },
                onShareArchive: { [weak self] archiveURL in
                    self?.presentExportShare(for: archiveURL)
                },
                onSaveArchive: { [weak self] archiveURL in
                    self?.presentSaveToFiles(for: archiveURL)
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

    @available(iOS 14.0, tvOS 14.0, *)
    var settingsViewModel: DiagnosticsSettingsViewModel? {
        activeViewModelStorage as? DiagnosticsSettingsViewModel
    }

    func presentExportShare(
        for archiveURL: URL,
        animated: Bool = true,
        onPresented: ((UIViewController) -> Void)? = nil
    ) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                self?.presentExportShare(for: archiveURL, animated: animated, onPresented: onPresented)
            }
            return
        }

        guard let sizeBytes = Self.validatedReadableArchiveSize(at: archiveURL) else {
            let message = DiagnosticsStrings.localized(
                "diagnostics.export.errorFileUnavailable",
                fallback: "Diagnostic archive could not be read: \(archiveURL.lastPathComponent)"
            )
            AppLogger.shared.warn(
                .diagnostics,
                event: "diagnostics.export.share_missing_file",
                "Skipped share sheet because diagnostic archive is missing or unreadable",
                fields: ["file": .string(archiveURL.lastPathComponent)]
            )
            reportUIError(message)
            return
        }

        resolvePresenterAndRun { [weak self] presenter in
            guard let self else { return }
#if !os(tvOS)
            let activity = UIActivityViewController(activityItems: [archiveURL], applicationActivities: nil)
            activity.completionWithItemsHandler = { [weak self] activityType, completed, _, error in
                AppLogger.shared.info(
                    .diagnostics,
                    event: "diagnostics.export.share_finished",
                    "Diagnostic export share sheet closed",
                    fields: [
                        "file": .string(archiveURL.lastPathComponent),
                        "completed": .bool(completed),
                        "activity": .string(activityType?.rawValue ?? "none"),
                        "has_error": .bool(error != nil),
                    ]
                )
                if let error {
                    DispatchQueue.main.async {
                        self?.reportUIError(error.localizedDescription)
                    }
                }
            }
            self.configurePopoverIfNeeded(for: activity, on: presenter)
            presenter.present(activity, animated: animated) {
                AppLogger.shared.info(
                    .diagnostics,
                    event: "diagnostics.export.share_presented",
                    "Presented diagnostic export share sheet",
                    fields: [
                        "file": .string(archiveURL.lastPathComponent),
                        "size_bytes": .int(sizeBytes),
                        "in_stream": .bool(self.inStreamMode),
                        "is_ipad": .bool(UIDevice.current.userInterfaceIdiom == .pad),
                    ]
                )
                onPresented?(activity)
            }
#else
            let formattedSize = ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
            let alert = UIAlertController(
                title: DiagnosticsStrings.localized("diagnostics.export.tvSavedTitle", fallback: "Diagnostic Archive Ready"),
                message: DiagnosticsStrings.localized(
                    "diagnostics.export.tvSavedMessage",
                    fallback: "Saved locally on Apple TV: \(archiveURL.lastPathComponent) (\(formattedSize))"
                ),
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            presenter.present(alert, animated: animated) {
                onPresented?(alert)
            }
#endif
        }
    }

    func presentSaveToFiles(
        for archiveURL: URL,
        animated: Bool = true,
        onPresented: ((UIViewController) -> Void)? = nil
    ) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                self?.presentSaveToFiles(for: archiveURL, animated: animated, onPresented: onPresented)
            }
            return
        }

        guard let sizeBytes = Self.validatedReadableArchiveSize(at: archiveURL) else {
            let message = DiagnosticsStrings.localized(
                "diagnostics.export.errorFileUnavailable",
                fallback: "Diagnostic archive could not be read: \(archiveURL.lastPathComponent)"
            )
            reportUIError(message)
            return
        }

        resolvePresenterAndRun { [weak self] presenter in
            guard let self else { return }
#if !os(tvOS)
            if #available(iOS 14.0, *) {
                let picker = UIDocumentPickerViewController(forExporting: [archiveURL], asCopy: true)
                picker.delegate = self
                self.activeSaveArchiveName = archiveURL.lastPathComponent
                self.configurePopoverIfNeeded(for: picker, on: presenter)
                presenter.present(picker, animated: animated) {
                    AppLogger.shared.info(
                        .diagnostics,
                        event: "diagnostics.export.save_picker_presented",
                        "Presented Files save picker for diagnostic archive",
                        fields: [
                            "file": .string(archiveURL.lastPathComponent),
                            "size_bytes": .int(sizeBytes),
                            "in_stream": .bool(self.inStreamMode),
                        ]
                    )
                    onPresented?(picker)
                }
            } else {
                self.presentExportShare(for: archiveURL, animated: animated, onPresented: onPresented)
            }
#else
            self.presentExportShare(for: archiveURL, animated: animated, onPresented: onPresented)
#endif
        }
    }

    static func validatedReadableArchiveSize(at archiveURL: URL) -> Int64? {
        let fm = FileManager.default
        guard fm.isReadableFile(atPath: archiveURL.path),
              let attrs = try? fm.attributesOfItem(atPath: archiveURL.path),
              let size = (attrs[.size] as? NSNumber)?.int64Value,
              size > 0 else {
            return nil
        }
        return size
    }

    private func resolvePresenterAndRun(remainingDismissHops: Int = 5, _ action: @escaping (UIViewController) -> Void) {
        assert(Thread.isMainThread)
        var target: UIViewController = self
        while let presented = target.presentedViewController, !presented.isBeingDismissed {
            target = presented
        }

        if let dismissing = target.presentedViewController, dismissing.isBeingDismissed {
            if let coordinator = dismissing.transitionCoordinator {
                coordinator.animate(alongsideTransition: nil) { [weak self] _ in
                    self?.resolvePresenterAndRun(remainingDismissHops: max(0, remainingDismissHops - 1), action)
                }
                return
            }
            if remainingDismissHops > 0 {
                DispatchQueue.main.async { [weak self] in
                    self?.resolvePresenterAndRun(remainingDismissHops: remainingDismissHops - 1, action)
                }
                return
            }
        }

        guard target.viewIfLoaded?.window != nil, !target.isBeingDismissed else {
            let message = DiagnosticsStrings.localized(
                "diagnostics.export.errorPresenterUnavailable",
                fallback: "Unable to open the system share sheet right now. Your archive is saved in Exported Reports."
            )
            AppLogger.shared.warn(
                .diagnostics,
                event: "diagnostics.export.share_no_window",
                "Skipped presenting export sheet because presenter is not in window hierarchy"
            )
            reportUIError(message)
            return
        }

        action(target)
    }

#if !os(tvOS)
    private func configurePopoverIfNeeded(for controller: UIViewController, on presenter: UIViewController) {
        guard let popover = controller.popoverPresentationController,
              let sourceView = presenter.view else { return }
        popover.sourceView = sourceView
        popover.sourceRect = CGRect(x: sourceView.bounds.midX, y: sourceView.bounds.midY, width: 1, height: 1)
        popover.permittedArrowDirections = []
    }
#endif

    private func reportUIError(_ message: String) {
        if #available(iOS 14.0, tvOS 14.0, *) {
            settingsViewModel?.recordExportFailure(message)
        }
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

#if !os(tvOS)
extension DiagnosticsViewController: UIDocumentPickerDelegate {
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        let savedName = activeSaveArchiveName ?? urls.first?.lastPathComponent ?? "archive.zip"
        activeSaveArchiveName = nil
        AppLogger.shared.info(
            .diagnostics,
            event: "diagnostics.export.save_finished",
            "Saved diagnostic archive to Files",
            fields: ["file": .string(savedName)]
        )
        if #available(iOS 14.0, *) {
            settingsViewModel?.recordSaveCompleted(fileName: savedName)
        }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        activeSaveArchiveName = nil
        AppLogger.shared.debug(
            .diagnostics,
            event: "diagnostics.export.save_cancelled",
            "Cancelled Files save picker for diagnostic archive"
        )
    }
}
#endif
