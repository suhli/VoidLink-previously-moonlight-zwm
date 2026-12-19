//
//  DiagnosticsSettingsView.swift
//  VoidLink
//
//  Native SwiftUI diagnostics settings, module overrides, markers, and export flow.
//  Licensed under GPL-3.0 (see LICENSE.txt).
//

import SwiftUI
import UIKit

enum DiagnosticsStrings {
    static func localized(_ key: String, fallback: String) -> String {
        let resolved = LocalizationHelper.localizedString(forKey: key)
        return resolved == key ? fallback : resolved
    }
}

struct DiagnosticsExportBanner: Equatable {
    enum Kind: Equatable {
        case generated(fileName: String, formattedSize: String, archiveURL: URL)
        case saved(fileName: String)
        case failure(message: String)
    }
    let kind: Kind
}

@available(iOS 14.0, tvOS 14.0, *)
final class DiagnosticsSettingsViewModel: ObservableObject {
    @Published var snapshot: LogConfigurationSnapshot
    @Published var storageUsageBytes: Int64 = 0
    @Published var fileCount: Int = 0
    @Published var exportedArchives: [StoredExportArchiveInfo] = []
    @Published var exportStatusBanner: DiagnosticsExportBanner?
    @Published var bufferedCount: Int = 0
    @Published var droppedLowPriority: UInt64 = 0
    @Published var droppedOverflow: UInt64 = 0
    @Published var currentQueueEvents: Int = 0
    @Published var currentQueueBytes: Int = 0
    @Published var peakQueueEvents: Int = 0
    @Published var peakQueueBytes: Int = 0
    @Published var writtenEventCount: UInt64 = 0
    @Published var writeErrorCount: UInt64 = 0
    @Published var activeDiagnosticSessionId: String?
    @Published var activeStreamSessionId: String?
    @Published var markerCount: Int = 0

    private(set) var pendingShareArchiveURL: URL?
    private let storage: LogStorageManager
    private var observers: [NSObjectProtocol] = []

    init(storage: LogStorageManager = AppLogger.shared.storage) {
        self.storage = storage
        self.snapshot = AppLogger.shared.configurationStore.snapshot
        refreshStats()
        refreshExportedArchives()

        let nc = NotificationCenter.default
        observers.append(nc.addObserver(
            forName: LogConfigurationStore.configurationDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshStats()
        })
        observers.append(nc.addObserver(
            forName: AppLogger.eventsDidUpdateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshStats()
        })
        observers.append(nc.addObserver(
            forName: AppLogger.markersDidUpdateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshStats()
        })
    }

    deinit {
        for obs in observers {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    func refreshStats() {
        snapshot = AppLogger.shared.configurationStore.snapshot
        let stats = AppLogger.shared.runtimeStats()
        let session = AppLogger.shared.currentSessionInfo()
        bufferedCount = stats.bufferedCount
        droppedLowPriority = stats.droppedLowPriorityCount
        droppedOverflow = stats.droppedOverflowCount
        currentQueueEvents = stats.currentQueueEventCount
        currentQueueBytes = stats.currentQueueBytes
        peakQueueEvents = stats.peakQueueEventCount
        peakQueueBytes = stats.peakQueueBytes
        writtenEventCount = stats.writtenEventCount
        writeErrorCount = stats.writeErrorCount
        activeDiagnosticSessionId = session.diagnosticSessionId
        activeStreamSessionId = session.activeStreamSessionId
        markerCount = AppLogger.shared.allMarkers().count

        storage.fetchStorageStatsAsync { [weak self] storageStats in
            self?.storageUsageBytes = storageStats.totalBytes
            self?.fileCount = storageStats.fileCount
        }
    }

    func refreshExportedArchives() {
        let targetStorage = storage
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let archives = targetStorage.listExportedArchives()
            DispatchQueue.main.async {
                self?.exportedArchives = archives
            }
        }
    }

    func queueArchiveShareAfterSheetDismiss(_ archiveURL: URL) {
        let sizeBytes = DiagnosticsViewController.validatedReadableArchiveSize(at: archiveURL) ?? 0
        let formattedSize = ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
        pendingShareArchiveURL = archiveURL
        exportStatusBanner = DiagnosticsExportBanner(
            kind: .generated(
                fileName: archiveURL.lastPathComponent,
                formattedSize: formattedSize,
                archiveURL: archiveURL
            )
        )
        refreshStats()
        refreshExportedArchives()
    }

    func consumePendingShareArchiveURL() -> URL? {
        defer { pendingShareArchiveURL = nil }
        return pendingShareArchiveURL
    }

    func cancelPendingShareArchive() {
        pendingShareArchiveURL = nil
    }

    func recordExportFailure(_ message: String) {
        exportStatusBanner = DiagnosticsExportBanner(kind: .failure(message: message))
    }

    func recordSaveCompleted(fileName: String) {
        exportStatusBanner = DiagnosticsExportBanner(kind: .saved(fileName: fileName))
    }

    func dismissExportStatusBanner() {
        exportStatusBanner = nil
    }

    func deleteExportedArchive(_ archive: StoredExportArchiveInfo) {
        do {
            try storage.deleteExportedArchive(archive.url)
            if case .generated(_, _, let url) = exportStatusBanner?.kind, url == archive.url {
                exportStatusBanner = nil
            }
            refreshStats()
            refreshExportedArchives()
        } catch {
            recordExportFailure(error.localizedDescription)
        }
    }

    func setDetailedDiagnostics(_ enabled: Bool) {
        AppLogger.shared.configurationStore.update { cfg in
            cfg.detailedDiagnosticsEnabled = enabled
            if enabled && cfg.globalLevel >= .info && cfg.categoryOverrides.isEmpty {
                cfg.globalLevel = .debug
            }
        }
        AppLogger.shared.info(
            .diagnostics,
            event: "diagnostics.config.detailed_toggled",
            "Updated detailed diagnostics toggle",
            fields: ["enabled": .bool(enabled)]
        )
        refreshStats()
    }

    func setGlobalLevel(_ level: DiagnosticsLogLevel) {
        AppLogger.shared.configurationStore.update { cfg in
            cfg.globalLevel = level
            if level < .info {
                cfg.detailedDiagnosticsEnabled = true
            }
        }
        refreshStats()
    }

    func setCategoryOverride(_ category: String, level: DiagnosticsLogLevel?) {
        AppLogger.shared.configurationStore.setCategoryOverride(category, level: level)
        refreshStats()
    }

    func setAllGroupsOverride(_ level: DiagnosticsLogLevel) {
        AppLogger.shared.configurationStore.update { config in
            config.detailedDiagnosticsEnabled = true
            for group in LogCategoryRegistry.groups {
                config.categoryOverrides[group.id] = level
            }
        }
        refreshStats()
    }

    func setMetricsEnabled(_ enabled: Bool) {
        AppLogger.shared.configurationStore.update { config in
            config.metricsCollectionEnabled = enabled
        }
        refreshStats()
    }

    func setMetricsInterval(_ seconds: Double) {
        AppLogger.shared.configurationStore.update { config in
            config.metricsSampleIntervalSeconds = seconds
        }
        refreshStats()
    }

    func setTraceSamplingIntervalMs(_ ms: Int) {
        AppLogger.shared.configurationStore.update { config in
            config.traceSamplingIntervalMs = ms
        }
        refreshStats()
    }

    func setIncludeDetailedInputCoordinates(_ enabled: Bool) {
        AppLogger.shared.configurationStore.update { config in
            config.includeDetailedInputCoordinates = enabled
        }
        AppLogger.shared.info(
            .diagnostics,
            event: "diagnostics.config.input_coords_toggled",
            "Updated detailed input coordinate logging opt-in",
            fields: ["enabled": .bool(enabled)]
        )
        refreshStats()
    }

    func startTemporaryDiagnostics(level: DiagnosticsLogLevel, minutes: Int) {
        _ = AppLogger.shared.startDiagnosticSession(
            globalLevel: level,
            durationMinutes: minutes,
            enableMetrics: true
        )
        refreshStats()
    }

    func startDiagnosticSession() {
        let level: DiagnosticsLogLevel = snapshot.globalLevel < .info ? snapshot.globalLevel : .debug
        _ = AppLogger.shared.startDiagnosticSession(
            globalLevel: level,
            durationMinutes: snapshot.temporaryDurationMinutes,
            enableMetrics: true
        )
        refreshStats()
    }

    func endDiagnosticSession() {
        AppLogger.shared.stopDiagnosticSession()
        refreshStats()
    }

    func addMarker(kind: String, label: String, note: String? = nil) {
        _ = AppLogger.shared.addMarker(kind: kind, label: label, note: note)
        refreshStats()
    }

    func resetDefaults() {
        AppLogger.shared.configurationStore.resetToDefaults()
        refreshStats()
    }

    func clearAllLogs() {
        AppLogger.shared.clearInMemoryBuffer()
        storage.clearAllLogs { [weak self] in
            DispatchQueue.main.async {
                self?.exportStatusBanner = nil
                self?.refreshStats()
                self?.refreshExportedArchives()
            }
        }
    }

    var formattedStorageUsage: String {
        ByteCountFormatter.string(fromByteCount: storageUsageBytes, countStyle: .file)
    }

    var temporaryRemainingText: String? {
        guard let expiresAt = snapshot.temporaryDiagnosticsExpiresAt else { return nil }
        let remaining = expiresAt.timeIntervalSinceNow
        guard remaining > 0 else { return nil }
        let mins = Int(ceil(remaining / 60.0))
        return "\(mins)m"
    }
}

@available(iOS 14.0, tvOS 14.0, *)
struct DiagnosticsSettingsView: View {
    @ObservedObject var viewModel: DiagnosticsSettingsViewModel
    let inStreamMode: Bool
    let onDismiss: () -> Void
    let onShareArchive: (URL) -> Void
    let onSaveArchive: (URL) -> Void

    @SwiftUI.State private var showClearConfirmation = false
    @SwiftUI.State private var showExportSheet = false

    init(
        viewModel: DiagnosticsSettingsViewModel,
        inStreamMode: Bool,
        onDismiss: @escaping () -> Void,
        onShareArchive: @escaping (URL) -> Void,
        onSaveArchive: @escaping (URL) -> Void = { _ in }
    ) {
        self._viewModel = ObservedObject(wrappedValue: viewModel)
        self.inStreamMode = inStreamMode
        self.onDismiss = onDismiss
        self.onShareArchive = onShareArchive
        self.onSaveArchive = onSaveArchive
    }

    var body: some View {
        AboutNavigationContainer {
            List {
                if let banner = viewModel.exportStatusBanner {
                    exportStatusBannerSection(banner)
                }
                if inStreamMode {
                    inStreamQuickSection
                }
                statusAndToggleSection
                diagnosticSessionSection
                viewerAndToolsSection
                moduleAndAdvancedSection
                storageSection
            }
            .aboutListStyle()
            .aboutInlineNavigationTitle(
                DiagnosticsStrings.localized("diagnostics.title", fallback: "Logs & Diagnostics")
            )
            .onAppear {
                viewModel.refreshStats()
                viewModel.refreshExportedArchives()
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(DiagnosticsStrings.localized("diagnostics.done", fallback: "Done"), action: onDismiss)
                }
            }
            .alert(isPresented: $showClearConfirmation) {
                Alert(
                    title: Text(DiagnosticsStrings.localized("diagnostics.clear.confirmTitle", fallback: "Clear All Logs?")),
                    message: Text(DiagnosticsStrings.localized(
                        "diagnostics.clear.confirmMessage",
                        fallback: "This removes all buffered and archived diagnostic log files from this device."
                    )),
                    primaryButton: .destructive(Text(DiagnosticsStrings.localized("diagnostics.clear.action", fallback: "Clear"))) {
                        viewModel.clearAllLogs()
                    },
                    secondaryButton: .cancel()
                )
            }
            .sheet(
                isPresented: $showExportSheet,
                onDismiss: {
                    if let url = viewModel.consumePendingShareArchiveURL() {
                        onShareArchive(url)
                    }
                }
            ) {
                DiagnosticsExportSheetView(
                    viewModel: viewModel,
                    onComplete: { url in
                        viewModel.queueArchiveShareAfterSheetDismiss(url)
                        showExportSheet = false
                    },
                    onFailure: { message in
                        viewModel.recordExportFailure(message)
                    },
                    onCancel: {
                        viewModel.cancelPendingShareArchive()
                        showExportSheet = false
                    }
                )
            }
        }
    }

    private func exportStatusBannerSection(_ banner: DiagnosticsExportBanner) -> some View {
        Section {
            switch banner.kind {
            case .generated(let fileName, let formattedSize, let archiveURL):
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundColor(.green)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(DiagnosticsStrings.localized("diagnostics.export.statusReady", fallback: "Diagnostic Report Generated"))
                                .font(.subheadline.weight(.semibold))
                            Text("\(fileName) (\(formattedSize))")
                                .font(.system(.caption, design: .monospaced))
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Button(action: { viewModel.dismissExportStatusBanner() }) {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(PlainButtonStyle())
                    }
                    HStack(spacing: 12) {
                        Button(action: { onShareArchive(archiveURL) }) {
                            Label(
                                DiagnosticsStrings.localized("diagnostics.export.shareAction", fallback: "Share"),
                                systemImage: "square.and.arrow.up"
                            )
                            .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(PlainButtonStyle())
                        .foregroundColor(.accentColor)
#if !os(tvOS)
                        Button(action: { onSaveArchive(archiveURL) }) {
                            Label(
                                DiagnosticsStrings.localized("diagnostics.export.saveAction", fallback: "Save to Files"),
                                systemImage: "folder.badge.plus"
                            )
                            .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(PlainButtonStyle())
                        .foregroundColor(.accentColor)
#endif
                    }
                }
                .padding(.vertical, 4)

            case .saved(let fileName):
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(.green)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(DiagnosticsStrings.localized("diagnostics.export.statusSaved", fallback: "Report Saved"))
                            .font(.subheadline.weight(.semibold))
                        Text(fileName)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    Button(action: { viewModel.dismissExportStatusBanner() }) {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(PlainButtonStyle())
                }
                .padding(.vertical, 2)

            case .failure(let message):
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(.red)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(DiagnosticsStrings.localized("diagnostics.export.statusFailed", fallback: "Export Failed"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.red)
                        Text(message)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    Button(action: { viewModel.dismissExportStatusBanner() }) {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(PlainButtonStyle())
                }
                .padding(.vertical, 2)
            }
        }
    }

    private var inStreamQuickSection: some View {
        Section(header: Text(DiagnosticsStrings.localized("diagnostics.quick.header", fallback: "In-Stream Quick Controls"))) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(DiagnosticsStrings.localized("diagnostics.quick.status", fallback: "Diagnostic Capture"))
                        .font(.headline)
                    Text(viewModel.snapshot.detailedDiagnosticsEnabled
                         ? DiagnosticsStrings.localized("diagnostics.status.detailedActive", fallback: "Detailed DEBUG/TRACE active (resets on restart)")
                         : DiagnosticsStrings.localized("diagnostics.status.normal", fallback: "Normal mode (INFO / WARN / ERROR)"))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
                AboutBadgeView(
                    text: viewModel.snapshot.detailedDiagnosticsEnabled ? viewModel.snapshot.globalLevel.name : "NORMAL",
                    tint: viewModel.snapshot.detailedDiagnosticsEnabled ? .orange : .green
                )
            }

            Button(action: {
                if viewModel.activeDiagnosticSessionId == nil {
                    viewModel.startDiagnosticSession()
                } else {
                    viewModel.endDiagnosticSession()
                }
            }) {
                AboutMenuRow(
                    iconName: viewModel.activeDiagnosticSessionId == nil ? "record.circle" : "stop.circle.fill",
                    iconTint: viewModel.activeDiagnosticSessionId == nil ? .red : .orange,
                    title: viewModel.activeDiagnosticSessionId == nil
                        ? DiagnosticsStrings.localized("diagnostics.session.start", fallback: "Start Diagnostic Recording")
                        : DiagnosticsStrings.localized("diagnostics.session.end", fallback: "End Diagnostic Recording"),
                    subtitle: viewModel.activeDiagnosticSessionId
                )
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    quickMarkerChip(kind: "touch_anomaly", label: DiagnosticsStrings.localized("diagnostics.marker.touch", fallback: "Touch Anomaly"))
                    quickMarkerChip(kind: "stutter", label: DiagnosticsStrings.localized("diagnostics.marker.stutter", fallback: "Stutter"))
                    quickMarkerChip(kind: "stuck_key", label: DiagnosticsStrings.localized("diagnostics.marker.stuckKey", fallback: "Stuck Key"))
                    quickMarkerChip(kind: "ui_issue", label: DiagnosticsStrings.localized("diagnostics.marker.uiIssue", fallback: "UI Issue"))
                }
                .padding(.vertical, 4)
            }

            Button(action: { showExportSheet = true }) {
                AboutMenuRow(
                    iconName: "square.and.arrow.up",
                    iconTint: Color(ThemeManager.appPrimaryColor),
                    title: DiagnosticsStrings.localized("diagnostics.export.title", fallback: "Export Diagnostic Report"),
                    subtitle: DiagnosticsStrings.localized("diagnostics.export.inStreamHint", fallback: "Export current stream & diagnostic session")
                )
            }

            if !viewModel.exportedArchives.isEmpty {
                NavigationLink(destination: DiagnosticsExportedReportsView(
                    viewModel: viewModel,
                    onShareArchive: onShareArchive,
                    onSaveArchive: onSaveArchive
                )) {
                    AboutMenuRow(
                        iconName: "archivebox.fill",
                        iconTint: .green,
                        title: DiagnosticsStrings.localized("diagnostics.exportedReports.title", fallback: "Exported Diagnostic Reports"),
                        subtitle: "\(viewModel.exportedArchives.count) " + DiagnosticsStrings.localized("diagnostics.files.unit", fallback: "files")
                    )
                }
            }
        }
    }

    private func quickMarkerChip(kind: String, label: String) -> some View {
        Button(action: {
            viewModel.addMarker(kind: kind, label: label, note: nil)
        }) {
            Text("+ \(label)")
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.accentColor.opacity(0.15))
                .foregroundColor(.accentColor)
                .clipShape(Capsule())
        }
        .buttonStyle(PlainButtonStyle())
    }

    private var statusAndToggleSection: some View {
        Section(
            header: Text(DiagnosticsStrings.localized("diagnostics.general.header", fallback: "Runtime Logging")),
            footer: Text(DiagnosticsStrings.localized(
                "diagnostics.general.footer",
                fallback: "Release builds support full runtime DEBUG/TRACE diagnostics without recompiling. Detailed diagnostics automatically revert to normal mode after an app restart."
            ))
        ) {
            Toggle(
                DiagnosticsStrings.localized("diagnostics.detailed.toggle", fallback: "Detailed Diagnostics (DEBUG / TRACE)"),
                isOn: Binding(
                    get: { viewModel.snapshot.detailedDiagnosticsEnabled },
                    set: { viewModel.setDetailedDiagnostics($0) }
                )
            )

            Picker(
                DiagnosticsStrings.localized("diagnostics.level.global", fallback: "Global Minimum Level"),
                selection: Binding(
                    get: { viewModel.snapshot.globalLevel },
                    set: { viewModel.setGlobalLevel($0) }
                )
            ) {
                ForEach(DiagnosticsLogLevel.allCases, id: \.self) { level in
                    Text(level.name).tag(level)
                }
            }

            if let remaining = viewModel.temporaryRemainingText {
                HStack {
                    Text(DiagnosticsStrings.localized("diagnostics.temp.active", fallback: "Temporary Auto-Disable"))
                    Spacer()
                    AboutBadgeView(text: remaining, tint: .orange)
                }
            } else {
                HStack {
                    Text(DiagnosticsStrings.localized("diagnostics.temp.quickStart", fallback: "Temporary Debug Mode"))
                    Spacer()
                    Button("15m") { viewModel.startTemporaryDiagnostics(level: .debug, minutes: 15) }
                        .buttonStyle(PlainButtonStyle())
                        .foregroundColor(.accentColor)
                    Text("/")
                        .foregroundColor(.secondary)
                    Button("30m") { viewModel.startTemporaryDiagnostics(level: .debug, minutes: 30) }
                        .buttonStyle(PlainButtonStyle())
                        .foregroundColor(.accentColor)
                }
            }

            Button(action: { viewModel.resetDefaults() }) {
                Text(DiagnosticsStrings.localized("diagnostics.resetDefaults", fallback: "Restore Default Logging Settings"))
                    .foregroundColor(.orange)
            }
        }
    }

    private var diagnosticSessionSection: some View {
        Section(header: Text(DiagnosticsStrings.localized("diagnostics.session.header", fallback: "Diagnostic Session & Markers"))) {
            if !inStreamMode {
                Button(action: {
                    if viewModel.activeDiagnosticSessionId == nil {
                        viewModel.startDiagnosticSession()
                    } else {
                        viewModel.endDiagnosticSession()
                    }
                }) {
                    AboutMenuRow(
                        iconName: viewModel.activeDiagnosticSessionId == nil ? "record.circle" : "stop.circle.fill",
                        iconTint: viewModel.activeDiagnosticSessionId == nil ? .red : .orange,
                        title: viewModel.activeDiagnosticSessionId == nil
                            ? DiagnosticsStrings.localized("diagnostics.session.start", fallback: "Start Diagnostic Recording")
                            : DiagnosticsStrings.localized("diagnostics.session.end", fallback: "End Diagnostic Recording"),
                        subtitle: viewModel.activeDiagnosticSessionId
                            ?? DiagnosticsStrings.localized("diagnostics.session.idleSubtitle", fallback: "Captures a redacted state snapshot and marks the timeline")
                    )
                }
            }

            NavigationLink(destination: DiagnosticsMarkersView(viewModel: viewModel)) {
                AboutMenuRow(
                    iconName: "bookmark.circle",
                    iconTint: .purple,
                    title: DiagnosticsStrings.localized("diagnostics.markers.title", fallback: "Diagnostic Markers"),
                    subtitle: "\(viewModel.markerCount)"
                )
            }
        }
    }

    private var viewerAndToolsSection: some View {
        Section(header: Text(DiagnosticsStrings.localized("diagnostics.inspect.header", fallback: "Inspect & Export"))) {
            NavigationLink(destination: DiagnosticsLogViewerView()) {
                AboutMenuRow(
                    iconName: "doc.text.magnifyingglass",
                    iconTint: Color(ThemeManager.appPrimaryColor),
                    title: DiagnosticsStrings.localized("diagnostics.viewer.title", fallback: "Live Log Viewer"),
                    subtitle: "\(viewModel.bufferedCount) " + DiagnosticsStrings.localized("diagnostics.events.unit", fallback: "buffered")
                )
            }

            NavigationLink(destination: DiagnosticsHistoryView(onShareArchive: onShareArchive)) {
                AboutMenuRow(
                    iconName: "clock.arrow.circlepath",
                    iconTint: .blue,
                    title: DiagnosticsStrings.localized("diagnostics.history.title", fallback: "Historical Log Files"),
                    subtitle: "\(viewModel.fileCount) " + DiagnosticsStrings.localized("diagnostics.files.unit", fallback: "files")
                )
            }

            Button(action: { showExportSheet = true }) {
                AboutMenuRow(
                    iconName: "archivebox",
                    iconTint: .green,
                    title: DiagnosticsStrings.localized("diagnostics.export.title", fallback: "Export Diagnostic Report"),
                    subtitle: DiagnosticsStrings.localized("diagnostics.export.subtitle", fallback: "Bundle logs, metadata, markers, and redacted settings")
                )
            }

            NavigationLink(destination: DiagnosticsExportedReportsView(
                viewModel: viewModel,
                onShareArchive: onShareArchive,
                onSaveArchive: onSaveArchive
            )) {
                AboutMenuRow(
                    iconName: "archivebox.fill",
                    iconTint: .blue,
                    title: DiagnosticsStrings.localized("diagnostics.exportedReports.title", fallback: "Exported Diagnostic Reports"),
                    subtitle: viewModel.exportedArchives.isEmpty
                        ? DiagnosticsStrings.localized("diagnostics.exportedReports.none", fallback: "No exported ZIP reports yet")
                        : "\(viewModel.exportedArchives.count) " + DiagnosticsStrings.localized("diagnostics.files.unit", fallback: "files")
                )
            }
        }
    }

    private var moduleAndAdvancedSection: some View {
        Section(header: Text(DiagnosticsStrings.localized("diagnostics.advanced.header", fallback: "Modules & Advanced"))) {
            NavigationLink(destination: DiagnosticsModuleOverridesView(viewModel: viewModel)) {
                AboutMenuRow(
                    iconName: "slider.horizontal.3",
                    iconTint: .purple,
                    title: DiagnosticsStrings.localized("diagnostics.modules.title", fallback: "Per-Module Log Levels"),
                    subtitle: "\(viewModel.snapshot.categoryOverrides.count) " + DiagnosticsStrings.localized("diagnostics.modules.overridesUnit", fallback: "overrides")
                )
            }

            NavigationLink(destination: DiagnosticsAdvancedSettingsView(viewModel: viewModel)) {
                AboutMenuRow(
                    iconName: "gearshape.2",
                    iconTint: .gray,
                    title: DiagnosticsStrings.localized("diagnostics.advanced.title", fallback: "Advanced & Sampling"),
                    subtitle: viewModel.snapshot.metricsCollectionEnabled
                        ? DiagnosticsStrings.localized("diagnostics.metrics.enabled", fallback: "Performance metrics ON")
                        : DiagnosticsStrings.localized("diagnostics.metrics.disabled", fallback: "Performance metrics OFF")
                )
            }
        }
    }

    private var storageSection: some View {
        Section(header: Text(DiagnosticsStrings.localized("diagnostics.storage.header", fallback: "Storage & Health"))) {
            HStack {
                Text(DiagnosticsStrings.localized("diagnostics.storage.usage", fallback: "Log Storage Used"))
                Spacer()
                Text(viewModel.formattedStorageUsage)
                    .foregroundColor(.secondary)
            }
            HStack {
                Text(DiagnosticsStrings.localized("diagnostics.storage.dropped", fallback: "Dropped Events (Low / High)"))
                Spacer()
                Text("\(viewModel.droppedLowPriority) / \(viewModel.droppedOverflow)")
                    .font(.system(.subheadline, design: .monospaced))
                    .foregroundColor((viewModel.droppedLowPriority + viewModel.droppedOverflow) > 0 ? .orange : .secondary)
            }
            HStack {
                Text(DiagnosticsStrings.localized("diagnostics.storage.queuePeak", fallback: "Write Queue (Current / Peak)"))
                Spacer()
                Text("\(viewModel.currentQueueEvents) / \(viewModel.peakQueueEvents) (\(viewModel.peakQueueBytes / 1024) KB)")
                    .font(.system(.caption, design: .monospaced))
                    .foregroundColor(.secondary)
            }
            HStack {
                Text(DiagnosticsStrings.localized("diagnostics.storage.written", fallback: "Persisted / Write Errors"))
                Spacer()
                Text("\(viewModel.writtenEventCount) / \(viewModel.writeErrorCount)")
                    .font(.system(.caption, design: .monospaced))
                    .foregroundColor(viewModel.writeErrorCount > 0 ? .red : .secondary)
            }
            Button(action: { showClearConfirmation = true }) {
                Text(DiagnosticsStrings.localized("diagnostics.clear.button", fallback: "Clear All Stored Logs"))
                    .foregroundColor(.red)
            }
        }
    }
}

// MARK: - Module Overrides

@available(iOS 14.0, tvOS 14.0, *)
struct DiagnosticsModuleOverridesView: View {
    @ObservedObject var viewModel: DiagnosticsSettingsViewModel

    var body: some View {
        List {
            Section(header: Text(DiagnosticsStrings.localized("diagnostics.modules.quickActions", fallback: "Quick Actions"))) {
                Button(DiagnosticsStrings.localized("diagnostics.modules.allDebug", fallback: "Enable DEBUG for All Modules")) {
                    viewModel.setAllGroupsOverride(.debug)
                }
                Button(DiagnosticsStrings.localized("diagnostics.modules.allTrace", fallback: "Enable TRACE for All Modules")) {
                    viewModel.setAllGroupsOverride(.trace)
                }
                Button(DiagnosticsStrings.localized("diagnostics.modules.clearOverrides", fallback: "Clear All Module Overrides")) {
                    AppLogger.shared.configurationStore.update { $0.categoryOverrides.removeAll() }
                    viewModel.refreshStats()
                }
                .foregroundColor(.orange)
            }

            ForEach(LogCategoryRegistry.groups) { group in
                Section(header: Text(group.displayName)) {
                    overrideRow(
                        title: "\(group.displayName) (" + DiagnosticsStrings.localized("diagnostics.modules.groupAll", fallback: "All") + ")",
                        categoryKey: group.id
                    )
                    ForEach(group.categories, id: \.rawValue) { cat in
                        overrideRow(title: cat.rawValue, categoryKey: cat.rawValue)
                    }
                }
            }
        }
        .aboutListStyle()
        .aboutInlineNavigationTitle(DiagnosticsStrings.localized("diagnostics.modules.title", fallback: "Per-Module Log Levels"))
    }

    private func overrideRow(title: String, categoryKey: String) -> some View {
        let current = viewModel.snapshot.categoryOverrides[categoryKey]
        let effective = viewModel.snapshot.effectiveLevel(for: categoryKey)
        return HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline)
                Text("Effective: \(effective.name)")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            Spacer()
#if os(tvOS)
            Picker("", selection: Binding<Int>(
                get: { current.map { Int($0.rawValue) } ?? -1 },
                set: { raw in
                    viewModel.setCategoryOverride(categoryKey, level: raw < 0 ? nil : DiagnosticsLogLevel(rawValue: Int32(raw)))
                }
            )) {
                Text(DiagnosticsStrings.localized("diagnostics.modules.inherit", fallback: "Inherit")).tag(-1)
                ForEach(DiagnosticsLogLevel.allCases, id: \.self) { level in
                    Text(level.name).tag(Int(level.rawValue))
                }
            }
            .labelsHidden()
#else
            Menu {
                Button(DiagnosticsStrings.localized("diagnostics.modules.inherit", fallback: "Inherit")) {
                    viewModel.setCategoryOverride(categoryKey, level: nil)
                }
                ForEach(DiagnosticsLogLevel.allCases, id: \.self) { level in
                    Button(level.name) {
                        viewModel.setCategoryOverride(categoryKey, level: level)
                    }
                }
            } label: {
                AboutBadgeView(
                    text: current?.name ?? DiagnosticsStrings.localized("diagnostics.modules.inherit", fallback: "Inherit"),
                    tint: current == nil ? .secondary : (current!.rawValue <= DiagnosticsLogLevel.debug.rawValue ? .orange : .blue)
                )
            }
#endif
        }
    }
}

// MARK: - Advanced Settings

@available(iOS 14.0, tvOS 14.0, *)
struct DiagnosticsAdvancedSettingsView: View {
    @ObservedObject var viewModel: DiagnosticsSettingsViewModel

    var body: some View {
        List {
            Section(
                header: Text(DiagnosticsStrings.localized("diagnostics.metrics.header", fallback: "Performance Metrics")),
                footer: Text(DiagnosticsStrings.localized(
                    "diagnostics.metrics.footer",
                    fallback: "Samples FPS, bitrate, RTT, drops, decode time, thermal state, and memory into CSV files separate from event logs."
                ))
            ) {
                Toggle(
                    DiagnosticsStrings.localized("diagnostics.metrics.toggle", fallback: "Record Performance Metrics"),
                    isOn: Binding(
                        get: { viewModel.snapshot.metricsCollectionEnabled },
                        set: { viewModel.setMetricsEnabled($0) }
                    )
                )
                Picker(
                    DiagnosticsStrings.localized("diagnostics.metrics.interval", fallback: "Metrics Sampling Period"),
                    selection: Binding(
                        get: { viewModel.snapshot.metricsSampleIntervalSeconds },
                        set: { viewModel.setMetricsInterval($0) }
                    )
                ) {
                    Text("0.5 s").tag(0.5)
                    Text("1.0 s").tag(1.0)
                    Text("2.0 s").tag(2.0)
                    Text("5.0 s").tag(5.0)
                }
            }

            Section(
                header: Text(DiagnosticsStrings.localized("diagnostics.trace.header", fallback: "High-Frequency TRACE Controls")),
                footer: Text(DiagnosticsStrings.localized(
                    "diagnostics.trace.footer",
                    fallback: "Detailed touch coordinates and stick axes are disabled by default to protect privacy and minimize overhead."
                ))
            ) {
                Picker(
                    DiagnosticsStrings.localized("diagnostics.trace.interval", fallback: "TRACE Rate-Limit Interval"),
                    selection: Binding(
                        get: { viewModel.snapshot.traceSamplingIntervalMs },
                        set: { viewModel.setTraceSamplingIntervalMs($0) }
                    )
                ) {
                    Text("50 ms").tag(50)
                    Text("100 ms").tag(100)
                    Text("250 ms").tag(250)
                    Text("500 ms").tag(500)
                    Text("1000 ms").tag(1000)
                }

                Toggle(
                    DiagnosticsStrings.localized("diagnostics.trace.inputCoords", fallback: "Include Touch Coordinates & Stick Axes (TRACE)"),
                    isOn: Binding(
                        get: { viewModel.snapshot.includeDetailedInputCoordinates },
                        set: { viewModel.setIncludeDetailedInputCoordinates($0) }
                    )
                )
            }

            Section(header: Text(DiagnosticsStrings.localized("diagnostics.temp.header", fallback: "Temporary Diagnostics Presets"))) {
                Button("DEBUG — 5 min") { viewModel.startTemporaryDiagnostics(level: .debug, minutes: 5) }
                Button("DEBUG — 15 min") { viewModel.startTemporaryDiagnostics(level: .debug, minutes: 15) }
                Button("TRACE — 5 min") { viewModel.startTemporaryDiagnostics(level: .trace, minutes: 5) }
                Button("TRACE — 15 min") { viewModel.startTemporaryDiagnostics(level: .trace, minutes: 15) }
            }
        }
        .aboutListStyle()
        .aboutInlineNavigationTitle(DiagnosticsStrings.localized("diagnostics.advanced.title", fallback: "Advanced & Sampling"))
    }
}

// MARK: - Historical Exported Reports View

@available(iOS 14.0, tvOS 14.0, *)
struct DiagnosticsExportedReportsView: View {
    @ObservedObject var viewModel: DiagnosticsSettingsViewModel
    let onShareArchive: (URL) -> Void
    let onSaveArchive: (URL) -> Void

    private static let dateFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.dateStyle = .medium
        fmt.timeStyle = .medium
        return fmt
    }()

    init(
        viewModel: DiagnosticsSettingsViewModel,
        onShareArchive: @escaping (URL) -> Void,
        onSaveArchive: @escaping (URL) -> Void
    ) {
        self._viewModel = ObservedObject(wrappedValue: viewModel)
        self.onShareArchive = onShareArchive
        self.onSaveArchive = onSaveArchive
    }

    var body: some View {
        List {
            if viewModel.exportedArchives.isEmpty {
                Text(DiagnosticsStrings.localized(
                    "diagnostics.exportedReports.empty",
                    fallback: "No exported diagnostic ZIP reports found in exports directory."
                ))
                .foregroundColor(.secondary)
            } else {
                Section(
                    header: Text(DiagnosticsStrings.localized("diagnostics.exportedReports.sectionHeader", fallback: "Generated ZIP Reports")),
                    footer: Text(DiagnosticsStrings.localized(
                        "diagnostics.exportedReports.footer",
                        fallback: "Previously generated ZIP archives remain here so you can re-share, save to Files, or delete them anytime."
                    ))
                ) {
                    ForEach(viewModel.exportedArchives) { archive in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(archive.name)
                                .font(.system(.subheadline, design: .monospaced))
                                .foregroundColor(.primary)
                            HStack(spacing: 10) {
                                Text(archive.formattedSize)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                Text(Self.dateFormatter.string(from: archive.modifiedAt))
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            HStack(spacing: 16) {
                                Button(action: { onShareArchive(archive.url) }) {
                                    Label(
                                        DiagnosticsStrings.localized("diagnostics.export.shareAction", fallback: "Share"),
                                        systemImage: "square.and.arrow.up"
                                    )
                                    .font(.caption.weight(.semibold))
                                }
                                .buttonStyle(PlainButtonStyle())
                                .foregroundColor(.accentColor)
#if !os(tvOS)
                                Button(action: { onSaveArchive(archive.url) }) {
                                    Label(
                                        DiagnosticsStrings.localized("diagnostics.export.saveAction", fallback: "Save"),
                                        systemImage: "folder.badge.plus"
                                    )
                                    .font(.caption.weight(.semibold))
                                }
                                .buttonStyle(PlainButtonStyle())
                                .foregroundColor(.accentColor)
#endif
                                Spacer()
                                Button(action: { viewModel.deleteExportedArchive(archive) }) {
                                    Label(
                                        DiagnosticsStrings.localized("diagnostics.export.deleteAction", fallback: "Delete"),
                                        systemImage: "trash"
                                    )
                                    .font(.caption.weight(.semibold))
                                }
                                .buttonStyle(PlainButtonStyle())
                                .foregroundColor(.red)
                            }
                            .padding(.top, 2)
                        }
                        .padding(.vertical, 4)
                    }
                    .onDelete { offsets in
                        for index in offsets {
                            let target = viewModel.exportedArchives[index]
                            viewModel.deleteExportedArchive(target)
                        }
                    }
                }
            }
        }
        .aboutListStyle()
        .aboutInlineNavigationTitle(DiagnosticsStrings.localized("diagnostics.exportedReports.title", fallback: "Exported Diagnostic Reports"))
        .onAppear {
            viewModel.refreshExportedArchives()
        }
    }
}

// MARK: - Export Confirmation Sheet

@available(iOS 14.0, tvOS 14.0, *)
struct DiagnosticsExportSheetView: View {
    @ObservedObject var viewModel: DiagnosticsSettingsViewModel
    let onComplete: (URL) -> Void
    let onFailure: (String) -> Void
    let onCancel: () -> Void

    enum ExportOption: Int, CaseIterable, Identifiable {
        case currentDiagnosticSession
        case currentStreamSession
        case last15Minutes
        case allRetained

        var id: Int { rawValue }

        var title: String {
            switch self {
            case .currentDiagnosticSession:
                return DiagnosticsStrings.localized("diagnostics.export.scope.diagnostic", fallback: "Current Diagnostic Session")
            case .currentStreamSession:
                return DiagnosticsStrings.localized("diagnostics.export.scope.stream", fallback: "Current Stream Session")
            case .last15Minutes:
                return DiagnosticsStrings.localized("diagnostics.export.scope.last15m", fallback: "Last 15 Minutes")
            case .allRetained:
                return DiagnosticsStrings.localized("diagnostics.export.scope.all", fallback: "All Retained Logs")
            }
        }
    }

    @SwiftUI.State private var selectedOption: ExportOption = .allRetained
    @SwiftUI.State private var includePreContext: Bool = false
    @SwiftUI.State private var isWorking = false
    @SwiftUI.State private var errorMessage: String?

    init(
        viewModel: DiagnosticsSettingsViewModel,
        onComplete: @escaping (URL) -> Void,
        onFailure: @escaping (String) -> Void = { _ in },
        onCancel: @escaping () -> Void
    ) {
        self._viewModel = ObservedObject(wrappedValue: viewModel)
        self.onComplete = onComplete
        self.onFailure = onFailure
        self.onCancel = onCancel
    }

    var body: some View {
        AboutNavigationContainer {
            List {
                Section(header: Text(DiagnosticsStrings.localized("diagnostics.export.scopeHeader", fallback: "Export Scope"))) {
                    ForEach(ExportOption.allCases) { option in
                        Button(action: { selectedOption = option }) {
                            HStack {
                                Text(option.title)
                                    .foregroundColor(.primary)
                                Spacer()
                                if selectedOption == option {
                                    Image(systemName: "checkmark")
                                        .foregroundColor(.accentColor)
                                }
                            }
                        }
                    }
                    if selectedOption == .currentDiagnosticSession {
                        Toggle(
                            DiagnosticsStrings.localized("diagnostics.export.preContextToggle", fallback: "Include 60s Pre-Context (INFO/WARN/ERROR)"),
                            isOn: $includePreContext
                        )
                    }
                }

                Section(
                    header: Text(DiagnosticsStrings.localized("diagnostics.export.privacyHeader", fallback: "Included Contents & Privacy")),
                    footer: Text(DiagnosticsStrings.localized(
                        "diagnostics.export.privacyNote",
                        fallback: "Exports are created locally and never uploaded automatically. Pairing PINs, auth tokens, passwords, private keys, clipboard contents, and raw host/MAC identifiers are redacted."
                    ))
                ) {
                    Text(DiagnosticsStrings.localized(
                        "diagnostics.export.contentsSummary",
                        fallback: "Includes manifest, build metadata, device info, session summary, redacted settings, diagnostic markers, structured JSONL & readable logs, and optional performance CSVs."
                    ))
                    .font(.footnote)
                    .foregroundColor(.secondary)
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundColor(.red)
                    }
                }

                Section {
                    Button(action: startExport) {
                        HStack {
                            Spacer()
                            if isWorking {
                                ProgressView()
                            } else {
                                Text(DiagnosticsStrings.localized("diagnostics.export.confirmButton", fallback: "Generate & Export Archive"))
                                    .fontWeight(.semibold)
                            }
                            Spacer()
                        }
                    }
                    .disabled(isWorking)
                }
            }
            .aboutListStyle()
            .aboutInlineNavigationTitle(DiagnosticsStrings.localized("diagnostics.export.title", fallback: "Export Diagnostic Report"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(DiagnosticsStrings.localized("diagnostics.cancel", fallback: "Cancel"), action: onCancel)
                }
            }
        }
    }

    private func startExport() {
        isWorking = true
        errorMessage = nil
        let scope: DiagnosticsExportScope
        switch selectedOption {
        case .currentDiagnosticSession:
            scope = .currentDiagnosticSession(includePreContextSeconds: includePreContext ? 60 : 0)
        case .currentStreamSession:
            if let sid = AppLogger.shared.currentStreamSessionId {
                scope = .streamSession(sid)
            } else {
                scope = .streamSession("none")
            }
        case .last15Minutes:
            scope = .timeRange(since: Date().addingTimeInterval(-15 * 60), until: Date())
        case .allRetained:
            scope = .allRetainedLogs
        }
        let exporter = DiagnosticsExporter(
            settingsProvider: { DiagnosticsViewController.collectRedactedSettingsSnapshot() }
        )
        exporter.exportArchiveAsync(scope: scope) { result in
            isWorking = false
            switch result {
            case .success(let url):
                onComplete(url)
            case .failure(let error):
                let message = error.localizedDescription
                errorMessage = message
                onFailure(message)
            }
        }
    }
}
