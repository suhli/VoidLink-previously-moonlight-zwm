//
//  LogCoreTypes.swift
//  VoidLink
//
//  Platform-agnostic core logging models, O(1) circular buffer, session/scope records,
//  and creation-time privacy redactor (pure Foundation; no UIKit dependency).
//  Licensed under GPL-3.0 (see LICENSE.txt).
//

import CommonCrypto
import Foundation
import Security

// MARK: - Schema Version

enum DiagnosticsSchema {
    static let logSchemaVersion = 1
    static let exportSchemaVersion = 2
}

// MARK: - O(1) Fixed-Capacity Circular Buffer

/// Deterministic fixed-capacity ring buffer with O(1) append/overwrite and ordered traversal.
struct CircularBuffer<Element> {
    private var storage: [Element?]
    private var head: Int = 0
    private(set) var count: Int = 0
    let capacity: Int

    init(capacity: Int) {
        let cap = max(1, capacity)
        self.capacity = cap
        self.storage = Array(repeating: nil, count: cap)
    }

    var isEmpty: Bool { count == 0 }
    var isFull: Bool { count == capacity }

    /// Appends an element in O(1), overwriting and returning the evicted oldest element when full.
    @discardableResult
    mutating func append(_ element: Element) -> Element? {
        if count < capacity {
            let tail = (head + count) % capacity
            storage[tail] = element
            count += 1
            return nil
        } else {
            let evicted = storage[head]
            storage[head] = element
            head = (head + 1) % capacity
            return evicted
        }
    }

    /// Removes and returns the oldest element in O(1).
    @discardableResult
    mutating func popFirst() -> Element? {
        guard count > 0 else { return nil }
        let elem = storage[head]
        storage[head] = nil
        head = (head + 1) % capacity
        count -= 1
        return elem
    }

    mutating func removeAll(keepingCapacity: Bool = true) {
        for i in 0..<capacity {
            storage[i] = nil
        }
        head = 0
        count = 0
        if !keepingCapacity {
            storage = Array(repeating: nil, count: capacity)
        }
    }

    /// Returns elements in chronological (oldest -> newest) order.
    func toArray(limit: Int? = nil) -> [Element] {
        guard count > 0 else { return [] }
        let take = min(count, limit ?? count)
        guard take > 0 else { return [] }
        let startOffset = count - take
        var result: [Element] = []
        result.reserveCapacity(take)
        for i in 0..<take {
            let idx = (head + startOffset + i) % capacity
            if let item = storage[idx] {
                result.append(item)
            }
        }
        return result
    }

    /// Returns elements matching predicate in chronological order.
    func filter(_ isIncluded: (Element) -> Bool) -> [Element] {
        guard count > 0 else { return [] }
        var result: [Element] = []
        for i in 0..<count {
            let idx = (head + i) % capacity
            if let item = storage[idx], isIncluded(item) {
                result.append(item)
            }
        }
        return result
    }
}

// MARK: - Log Levels

enum DiagnosticsLogLevel: Int32, CaseIterable, Codable, Comparable, Hashable {
    case trace = 0
    case debug = 1
    case info  = 2
    case warn  = 3
    case error = 4

    static func < (lhs: DiagnosticsLogLevel, rhs: DiagnosticsLogLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    var name: String {
        switch self {
        case .trace: return "TRACE"
        case .debug: return "DEBUG"
        case .info:  return "INFO"
        case .warn:  return "WARN"
        case .error: return "ERROR"
        }
    }

    var shortName: String {
        switch self {
        case .trace: return "T"
        case .debug: return "D"
        case .info:  return "I"
        case .warn:  return "W"
        case .error: return "E"
        }
    }

    init?(name: String) {
        switch name.uppercased() {
        case "TRACE", "T": self = .trace
        case "DEBUG", "D": self = .debug
        case "INFO", "I":  self = .info
        case "WARN", "WARNING", "W": self = .warn
        case "ERROR", "ERR", "E": self = .error
        default: return nil
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let str = try? container.decode(String.self), let parsed = DiagnosticsLogLevel(name: str) {
            self = parsed
            return
        }
        let raw = try container.decode(Int32.self)
        self = DiagnosticsLogLevel(rawValue: raw) ?? .info
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(name)
    }
}

// MARK: - Hierarchical Log Categories

struct LogCategory: Hashable, Codable, ExpressibleByStringLiteral, CustomStringConvertible {
    let rawValue: String

    init(_ rawValue: String) {
        self.rawValue = rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    init(stringLiteral value: String) {
        self.init(value)
    }

    var description: String { rawValue }

    var hierarchyChain: [String] {
        let parts = rawValue.split(separator: ".")
        guard !parts.isEmpty else { return [rawValue] }
        var chain: [String] = []
        chain.reserveCapacity(parts.count)
        for count in stride(from: parts.count, through: 1, by: -1) {
            chain.append(parts.prefix(count).joined(separator: "."))
        }
        return chain
    }

    var parentGroup: String {
        if let dot = rawValue.firstIndex(of: ".") {
            return String(rawValue[..<dot])
        }
        return rawValue
    }

    // Standard hierarchical categories (platform-agnostic)
    static let appLifecycle: LogCategory        = "app.lifecycle"
    static let appConfiguration: LogCategory    = "app.configuration"
    static let appMetadata: LogCategory         = "app.metadata"

    static let uiNavigation: LogCategory        = "ui.navigation"
    static let uiInteraction: LogCategory       = "ui.interaction"
    static let uiPresentation: LogCategory      = "ui.presentation"
    static let uiSettings: LogCategory          = "ui.settings"
    static let uiOnboarding: LogCategory        = "ui.onboarding"
    static let uiFocus: LogCategory             = "ui.focus"

    static let hostDiscovery: LogCategory       = "host.discovery"
    static let hostManagement: LogCategory      = "host.management"
    static let hostWol: LogCategory             = "host.wol"
    static let hostPairing: LogCategory         = "host.pairing"
    static let hostAuthentication: LogCategory  = "host.authentication"
    static let hostApplist: LogCategory         = "host.applist"

    static let networkHttp: LogCategory         = "network.http"
    static let networkRtsp: LogCategory         = "network.rtsp"
    static let networkTransport: LogCategory    = "network.transport"
    static let networkProtocol: LogCategory     = "network.protocol"
    static let networkUsb: LogCategory          = "network.usb"
    static let networkClipboard: LogCategory    = "network.clipboard"

    static let streamSession: LogCategory       = "stream.session"
    static let streamConnection: LogCategory    = "stream.connection"
    static let streamConfiguration: LogCategory = "stream.configuration"
    static let streamRecovery: LogCategory      = "stream.recovery"

    static let mediaVideoDecoder: LogCategory       = "media.video.decoder"
    static let mediaVideoRenderer: LogCategory      = "media.video.renderer"
    static let mediaVideoPacing: LogCategory        = "media.video.pacing"
    static let mediaVideoInterpolation: LogCategory = "media.video.interpolation"
    static let mediaAudioDecoder: LogCategory       = "media.audio.decoder"
    static let mediaAudioPlayback: LogCategory      = "media.audio.playback"
    static let mediaAudioMicrophone: LogCategory    = "media.audio.microphone"

    static let inputTouch: LogCategory          = "input.touch"
    static let inputOwnership: LogCategory      = "input.ownership"
    static let inputGesture: LogCategory        = "input.gesture"
    static let inputKeyboard: LogCategory       = "input.keyboard"
    static let inputMouse: LogCategory          = "input.mouse"
    static let inputGamepad: LogCategory        = "input.gamepad"
    static let inputMapping: LogCategory        = "input.mapping"
    static let inputJoystick: LogCategory       = "input.joystick"
    static let inputActivation: LogCategory     = "input.activation"
    static let inputHaptics: LogCategory        = "input.haptics"

    static let layoutEditor: LogCategory        = "layout.editor"
    static let layoutSelection: LogCategory     = "layout.selection"
    static let layoutGeometry: LogCategory      = "layout.geometry"
    static let layoutSnap: LogCategory          = "layout.snap"
    static let layoutHistory: LogCategory       = "layout.history"
    static let layoutProfile: LogCategory       = "layout.profile"
    static let layoutPersistence: LogCategory   = "layout.persistence"

    static let storageDatabase: LogCategory     = "storage.database"
    static let storageMigration: LogCategory    = "storage.migration"
    static let storagePreferences: LogCategory  = "storage.preferences"
    static let storageFiles: LogCategory        = "storage.files"

    static let performance: LogCategory         = "performance"
    static let diagnostics: LogCategory         = "diagnostics"
}

struct LogCategoryGroupDescriptor: Identifiable, Equatable {
    let id: String
    let localizationKey: String
    let fallbackName: String
    let children: [LogCategory]

    var displayName: String { fallbackName }
    var categories: [LogCategory] { children }
}

enum LogCategoryRegistry {
    static let groups: [LogCategoryGroupDescriptor] = [
        LogCategoryGroupDescriptor(
            id: "app",
            localizationKey: "diagnostics.module.app",
            fallbackName: "App Lifecycle & Metadata",
            children: [.appLifecycle, .appConfiguration, .appMetadata]
        ),
        LogCategoryGroupDescriptor(
            id: "ui",
            localizationKey: "diagnostics.module.ui",
            fallbackName: "UI & Navigation",
            children: [.uiNavigation, .uiInteraction, .uiPresentation, .uiSettings, .uiOnboarding, .uiFocus]
        ),
        LogCategoryGroupDescriptor(
            id: "host",
            localizationKey: "diagnostics.module.host",
            fallbackName: "Host & Pairing",
            children: [.hostDiscovery, .hostManagement, .hostWol, .hostPairing, .hostAuthentication, .hostApplist]
        ),
        LogCategoryGroupDescriptor(
            id: "network",
            localizationKey: "diagnostics.module.network",
            fallbackName: "Network & Protocol",
            children: [.networkHttp, .networkRtsp, .networkTransport, .networkProtocol, .networkUsb, .networkClipboard]
        ),
        LogCategoryGroupDescriptor(
            id: "stream",
            localizationKey: "diagnostics.module.stream",
            fallbackName: "Stream Session",
            children: [.streamSession, .streamConnection, .streamConfiguration, .streamRecovery]
        ),
        LogCategoryGroupDescriptor(
            id: "media",
            localizationKey: "diagnostics.module.media",
            fallbackName: "Video & Audio Media",
            children: [
                .mediaVideoDecoder, .mediaVideoRenderer, .mediaVideoPacing, .mediaVideoInterpolation,
                .mediaAudioDecoder, .mediaAudioPlayback, .mediaAudioMicrophone,
            ]
        ),
        LogCategoryGroupDescriptor(
            id: "input",
            localizationKey: "diagnostics.module.input",
            fallbackName: "Touch & Input Control",
            children: [
                .inputTouch, .inputOwnership, .inputGesture, .inputKeyboard, .inputMouse,
                .inputGamepad, .inputMapping, .inputJoystick, .inputActivation, .inputHaptics,
            ]
        ),
        LogCategoryGroupDescriptor(
            id: "layout",
            localizationKey: "diagnostics.module.layout",
            fallbackName: "Layout Editor & Profiles",
            children: [
                .layoutEditor, .layoutSelection, .layoutGeometry, .layoutSnap,
                .layoutHistory, .layoutProfile, .layoutPersistence,
            ]
        ),
        LogCategoryGroupDescriptor(
            id: "storage",
            localizationKey: "diagnostics.module.storage",
            fallbackName: "Storage & Persistence",
            children: [.storageDatabase, .storageMigration, .storagePreferences, .storageFiles]
        ),
        LogCategoryGroupDescriptor(
            id: "performance",
            localizationKey: "diagnostics.module.performance",
            fallbackName: "Performance",
            children: [.performance]
        ),
        LogCategoryGroupDescriptor(
            id: "diagnostics",
            localizationKey: "diagnostics.module.diagnostics",
            fallbackName: "Diagnostics",
            children: [.diagnostics]
        ),
    ]

    static let allCategories: [LogCategory] = groups.flatMap(\.children)

    static let validCategorySet: Set<String> = {
        var set = Set(groups.map(\.id))
        for cat in allCategories {
            for ancestor in cat.hierarchyChain {
                set.insert(ancestor)
            }
        }
        return set
    }()

    static func isRegistered(_ rawCategory: String) -> Bool {
        validCategorySet.contains(rawCategory.lowercased())
    }
}

// MARK: - Structured Field Values (JSON-Safe, UIKit-Free)

enum LogFieldValue: Equatable, Codable, Hashable {
    case string(String)
    case int(Int64)
    case double(Double)
    case bool(Bool)

    static func intValue(_ value: Int) -> LogFieldValue { .int(Int64(value)) }

    var stringDescription: String {
        switch self {
        case .string(let s): return s
        case .int(let i): return String(i)
        case .double(let d): return String(format: "%.3f", d)
        case .bool(let b): return b ? "true" : "false"
        }
    }

    var estimatedBytes: Int {
        switch self {
        case .string(let s): return s.utf8.count + 16
        case .int, .double, .bool: return 16
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let b = try? container.decode(Bool.self) {
            self = .bool(b)
        } else if let i = try? container.decode(Int64.self) {
            self = .int(i)
        } else if let d = try? container.decode(Double.self) {
            self = .double(d)
        } else {
            self = .string(try container.decode(String.self))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let s): try container.encode(s)
        case .int(let i): try container.encode(i)
        case .double(let d):
            if d.isFinite {
                try container.encode(d)
            } else {
                try container.encode(String(d))
            }
        case .bool(let b): try container.encode(b)
        }
    }
}

// MARK: - Log Event & Session / Scope Records

struct LogEvent: Codable, Equatable, Identifiable {
    let id: UInt64
    let schemaVersion: Int
    let timestamp: String
    let monotonicMs: Int64
    let level: DiagnosticsLogLevel
    let category: String
    let event: String
    let message: String
    let appInstanceId: String
    let connectionAttemptId: String?
    let sessionId: String?
    let diagnosticSessionId: String?
    let operationId: String?
    let thread: String?
    let sourceFile: String?
    let sourceLine: Int?
    let repeatCount: Int?
    let suppressedDuplicateCount: Int?
    let firstTimestamp: String?
    let lastTimestamp: String?
    let originalEventId: UInt64?
    let fields: [String: LogFieldValue]?

    init(
        id: UInt64,
        schemaVersion: Int = DiagnosticsSchema.logSchemaVersion,
        timestamp: String,
        monotonicMs: Int64,
        level: DiagnosticsLogLevel,
        category: String,
        event: String,
        message: String,
        appInstanceId: String,
        connectionAttemptId: String? = nil,
        sessionId: String? = nil,
        diagnosticSessionId: String? = nil,
        operationId: String? = nil,
        thread: String? = nil,
        sourceFile: String? = nil,
        sourceLine: Int? = nil,
        repeatCount: Int? = nil,
        suppressedDuplicateCount: Int? = nil,
        firstTimestamp: String? = nil,
        lastTimestamp: String? = nil,
        originalEventId: UInt64? = nil,
        fields: [String: LogFieldValue]? = nil
    ) {
        self.id = id
        self.schemaVersion = schemaVersion
        self.timestamp = timestamp
        self.monotonicMs = monotonicMs
        self.level = level
        self.category = category
        self.event = event
        self.message = message
        self.appInstanceId = appInstanceId
        self.connectionAttemptId = connectionAttemptId
        self.sessionId = sessionId
        self.diagnosticSessionId = diagnosticSessionId
        self.operationId = operationId
        self.thread = thread
        self.sourceFile = sourceFile
        self.sourceLine = sourceLine
        self.repeatCount = repeatCount
        self.suppressedDuplicateCount = suppressedDuplicateCount
        self.firstTimestamp = firstTimestamp
        self.lastTimestamp = lastTimestamp
        self.originalEventId = originalEventId
        self.fields = fields
    }

    enum CodingKeys: String, CodingKey {
        case id
        case schemaVersion = "schema_version"
        case timestamp
        case monotonicMs = "monotonic_ms"
        case level
        case category
        case event
        case message
        case appInstanceId = "app_instance_id"
        case connectionAttemptId = "connection_attempt_id"
        case sessionId = "session_id"
        case diagnosticSessionId = "diagnostic_session_id"
        case operationId = "operation_id"
        case thread
        case sourceFile = "source_file"
        case sourceLine = "source_line"
        case repeatCount = "repeat_count"
        case suppressedDuplicateCount = "suppressed_duplicate_count"
        case firstTimestamp = "first_timestamp"
        case lastTimestamp = "last_timestamp"
        case originalEventId = "original_event_id"
        case fields
    }

    /// Conservative in-memory byte estimate for bounded queue accounting.
    var estimatedMemoryBytes: Int {
        var bytes = 256
            + timestamp.utf8.count
            + category.utf8.count
            + event.utf8.count
            + message.utf8.count
            + appInstanceId.utf8.count
        if let connectionAttemptId { bytes += connectionAttemptId.utf8.count }
        if let sessionId { bytes += sessionId.utf8.count }
        if let diagnosticSessionId { bytes += diagnosticSessionId.utf8.count }
        if let operationId { bytes += operationId.utf8.count }
        if let sourceFile { bytes += sourceFile.utf8.count }
        if let fields {
            for (k, v) in fields {
                bytes += k.utf8.count + v.estimatedBytes
            }
        }
        return bytes
    }

    func formattedReadableLine() -> String {
        var parts: [String] = [
            "[\(timestamp)]",
            "[\(level.name)]",
            "[\(category)]",
            "[\(event)]",
        ]
        if let connectionAttemptId, !connectionAttemptId.isEmpty {
            parts.append("[attempt=\(connectionAttemptId)]")
        }
        if let sessionId, !sessionId.isEmpty {
            parts.append("[sid=\(sessionId)]")
        }
        if let diagnosticSessionId, !diagnosticSessionId.isEmpty {
            parts.append("[diag=\(diagnosticSessionId)]")
        }
        if let operationId, !operationId.isEmpty {
            parts.append("[op=\(operationId)]")
        }
        parts.append(message)
        if let repeatCount, repeatCount > 1 {
            if let suppressed = suppressedDuplicateCount, suppressed > 0 {
                parts.append("(total=\(repeatCount), suppressed=\(suppressed))")
            } else {
                parts.append("(x\(repeatCount))")
            }
        }
        if let fields, !fields.isEmpty {
            let formattedFields = fields.keys.sorted().compactMap { key -> String? in
                guard let val = fields[key] else { return nil }
                return "\(key)=\(val.stringDescription)"
            }.joined(separator: " ")
            if !formattedFields.isEmpty {
                parts.append("| \(formattedFields)")
            }
        }
        return parts.joined(separator: " ")
    }
}

struct DiagnosticMarker: Codable, Equatable, Identifiable {
    let id: String
    let timestamp: String
    let monotonicMs: Int64
    let appInstanceId: String
    let connectionAttemptId: String?
    let sessionId: String?
    let diagnosticSessionId: String?
    let eventIdAnchor: UInt64?
    let kind: String
    let label: String
    let note: String?
    let summary: [String: String]
}

struct InstanceBuildMetadataSnapshot: Codable, Equatable {
    let releaseVersion: String
    let marketingVersion: String
    let buildVersion: String
    let gitCommitSHA: String?
    let gitBranch: String?
    let buildConfiguration: String
    let buildTimestampUTC: String?
    let osVersion: String
    let hardwareModel: String

    static let unknown = InstanceBuildMetadataSnapshot(
        releaseVersion: "Unknown",
        marketingVersion: "Unknown",
        buildVersion: "Unknown",
        gitCommitSHA: nil,
        gitBranch: nil,
        buildConfiguration: "Unknown",
        buildTimestampUTC: nil,
        osVersion: "Unknown",
        hardwareModel: "Unknown"
    )
}

struct DiagnosticConfigChangeRecord: Codable, Equatable {
    let timestampUTC: String
    let detailedDiagnosticsEnabled: Bool
    let globalLevel: DiagnosticsLogLevel
    let categoryOverrideCount: Int
    let metricsCollectionEnabled: Bool
    let reason: String
}

struct ConnectionAttemptRecord: Codable, Equatable, Identifiable {
    var id: String { attemptId }
    let attemptId: String
    let appInstanceId: String
    let startedAtUTC: String
    var endedAtUTC: String?
    let hostToken: String?
    let appName: String?
    let transport: String
    var streamSessionId: String?
    var outcome: String?
    var failureReason: String?
}

struct DiagnosticSessionRecord: Codable, Equatable, Identifiable {
    var id: String { diagnosticSessionId }
    let diagnosticSessionId: String
    let appInstanceId: String
    let startedAtUTC: String
    var endedAtUTC: String?
    let startEventId: UInt64
    var endEventId: UInt64?
    var connectionAttemptIds: [String]
    var streamSessionIds: [String]
    let initialConfig: LogConfigurationSnapshot
    var finalConfig: LogConfigurationSnapshot?
    var configChanges: [DiagnosticConfigChangeRecord]
    var endReason: String?
    let initialStateSnapshot: [String: String]
    let buildMetadata: InstanceBuildMetadataSnapshot
}

struct PersistedRunMetadata: Codable, Equatable {
    let schemaVersion: Int
    let appInstanceId: String
    let startedAtUTC: String
    let buildMetadata: InstanceBuildMetadataSnapshot
    var diagnosticSessions: [DiagnosticSessionRecord]
    var connectionAttempts: [ConnectionAttemptRecord]
}

enum LogOnceScope: Hashable {
    case appInstance
    case connectionAttempt
    case streamSession
    case operation(String)
}

// MARK: - Privacy Redactor (Creation-Time + Cryptographic HMAC-SHA256 Anonymization)

enum PrivacyRedactor {
    private static let sensitiveFieldKeyTokens: Set<String> = [
        "pin", "salt", "rikey", "rikeyid", "token", "password", "passwd", "secret",
        "privatekey", "private_key", "cert", "certificate", "clientcert", "servercert",
        "credential", "auth", "authorization", "cookie", "set-cookie", "bearer",
        "clipboard", "clipboard_text", "clipboard_content",
        "key_text", "input_text", "typed_text", "key_sequence", "raw_keycodes",
        "uniqueid", "device_udid", "idfa", "idfv",
        "clientchallenge", "challengeresp", "serverchallengeresp", "aeskey", "sessionkey",
        "userinfo", "x-api-key", "api_key",
    ]

    private static let hostIdentityFieldKeys: Set<String> = [
        "host", "hostname", "host_name", "address", "ip", "ip_address",
        "local_address", "external_address", "ipv6_address", "active_address",
        "mac", "mac_address", "fqdn", "domain",
    ]

    // Regexes compiled once
    private static let pemRegex = try? NSRegularExpression(
        pattern: #"-----BEGIN [A-Z0-9 ]+-----[\s\S]*?(?:-----END [A-Z0-9 ]+-----|$)"#,
        options: []
    )
    private static let urlWithUserInfoRegex = try? NSRegularExpression(
        pattern: #"\b([a-z][a-z0-9+.-]*://)([^/\s@]+)@([^\s]+)"#,
        options: [.caseInsensitive]
    )
    private static let bearerOrAuthHeaderRegex = try? NSRegularExpression(
        pattern: #"(\b(?:authorization|proxy-authorization)\s*:\s*(?:(?:Bearer|Basic|Digest|Token|ApiKey|OAuth)\s+)?|\b(?:cookie|set-cookie|x-api-key)\s*:\s*|\bBearer\s+)([^\r\n;,\s]+)"#,
        options: [.caseInsensitive]
    )
    private static let querySecretRegex = try? NSRegularExpression(
        pattern: #"([?&](?:pin|salt|rikey|rikeyid|uniqueid|clientcert|clientchallenge|serverchallengeresp|clientpairingsecret|token|password|auth|access_token|api_key)=)([^&\s]+)"#,
        options: [.caseInsensitive]
    )
    private static let xmlSecretRegex = try? NSRegularExpression(
        pattern: #"(<(?:pin|salt|rikey|rikeyid|uniqueid|plaincert|clientcert|password|token|secret|challenge|challengeresp)>)([^<]*)(</[^>]+>)"#,
        options: [.caseInsensitive]
    )
    private static let jsonSecretRegex = try? NSRegularExpression(
        pattern: #"(\"(?:pin|salt|rikey|rikeyid|uniqueid|password|token|secret|authorization|cookie|private_key|clipboard|clipboard_text|typed_text)\"\s*:\s*\")([^\"]*)(\")"#,
        options: [.caseInsensitive]
    )
    private static let inlineSecretRegex = try? NSRegularExpression(
        pattern: #"(\b(?:pin|salt|rikey|rikeyid|password|passwd|token|secret|clientcert|uniqueid|bearer)\b\s*[:=]\s*)([^\s,;\"']+)"#,
        options: [.caseInsensitive]
    )
    private static let macAddressRegex = try? NSRegularExpression(
        pattern: #"\b([0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}\b"#,
        options: []
    )
    private static let ipv4Regex = try? NSRegularExpression(
        pattern: #"\b(?:(?:25[0-5]|2[0-4]\d|1?\d?\d)\.){3}(?:25[0-5]|2[0-4]\d|1?\d?\d)\b"#,
        options: []
    )
    // Covers standard, compressed (::), and bracketed IPv6 with optional port ([2001:db8::1]:47984)
    private static let ipv6Regex = try? NSRegularExpression(
        pattern: #"\[?(?:[0-9A-Fa-f]{1,4}:){2,7}[0-9A-Fa-f]{0,4}\]?(?::\d{1,5})?|\[?[0-9A-Fa-f]{0,4}::[0-9A-Fa-f:]{1,39}\]?(?::\d{1,5})?"#,
        options: []
    )
    private static let localUserPathRegex = try? NSRegularExpression(
        pattern: #"(?:/Users/|/home/|/var/mobile/Containers/Data/Application/|[A-Za-z]:\\Users\\)[^\s\"',;]+"#,
        options: []
    )

    static let maxMessageLength = 1024
    static let maxScanInputLength = 8192

    /// Generates a cryptographically strong ephemeral 256-bit secret key per run (NEVER exported).
    static func generateEphemeralSecretKey() -> Data {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status == errSecSuccess {
            return Data(bytes)
        }
        // Fallback: combine UUID entropy if SecRandom unavailable
        return Data((UUID().uuidString + UUID().uuidString).utf8)
    }

    /// Cryptographic HMAC-SHA256 keyed anonymizer using an unexported ephemeral per-run secret key.
    /// Prevents offline brute-force reversal of small address spaces (e.g. 192.168.x.x or MAC OUIs).
    static func anonymizeIdentifier(_ raw: String, prefix: String, key: Data) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "\(prefix)#empty" }
        let normalized = trimmed.lowercased()
        let messageData = Data((prefix + ":" + normalized).utf8)
        var mac = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        key.withUnsafeBytes { keyPtr in
            messageData.withUnsafeBytes { msgPtr in
                CCHmac(
                    CCHmacAlgorithm(kCCHmacAlgSHA256),
                    keyPtr.baseAddress,
                    key.count,
                    msgPtr.baseAddress,
                    messageData.count,
                    &mac
                )
            }
        }
        // 48-bit (12 hex chars) HMAC tag: negligible collision probability within a session,
        // uninvertible without the ephemeral in-memory secret key.
        let hex = mac.prefix(6).map { String(format: "%02x", $0) }.joined()
        return "\(prefix)#\(hex)"
    }

    /// Backward-compatible salt wrapper (derives key bytes from provided salt when called from tests/legacy bridges).
    static func anonymizeIdentifier(_ raw: String, prefix: String, salt: String) -> String {
        anonymizeIdentifier(raw, prefix: prefix, key: Data(salt.utf8))
    }

    static func sanitizeURLString(_ raw: String, key: Data) -> String {
        guard let components = URLComponents(string: raw) else {
            return redactMessage(raw, key: key)
        }
        let scheme = components.scheme ?? "http"
        let userPrefix = (components.user != nil || components.password != nil) ? "<redacted-userinfo>@" : ""
        let hostToken = components.host.map { anonymizeIdentifier($0, prefix: "host", key: key) } ?? "host#unknown"
        let portSuffix = components.port.map { ":\($0)" } ?? ""
        let safePath = redactMessage(components.path, key: key)
        let querySummary: String
        if let items = components.queryItems, !items.isEmpty {
            let safeKeys = items.map { item -> String in
                let lower = item.name.lowercased()
                if sensitiveFieldKeyTokens.contains(lower)
                    || lower.contains("token")
                    || lower.contains("secret")
                    || lower.contains("pass")
                    || lower.contains("key")
                    || lower.contains("auth") {
                    return "\(item.name)=<redacted>"
                }
                return item.name
            }.joined(separator: "&")
            querySummary = "?\(safeKeys)"
        } else {
            querySummary = ""
        }
        return "\(scheme)://\(userPrefix)\(hostToken)\(portSuffix)\(safePath)\(querySummary)"
    }

    static func sanitizeURLString(_ raw: String, salt: String) -> String {
        sanitizeURLString(raw, key: Data(salt.utf8))
    }

    /// Redacts BEFORE truncating so truncated PEM blocks, tokens, or XML payloads can never bypass detection.
    /// Extreme oversized inputs (> maxScanInputLength) are conservatively replaced rather than truncated raw.
    static func redactMessage(_ input: String, key: Data) -> String {
        if input.count > maxScanInputLength {
            // Scan bounded prefix + conservative notice so huge payloads neither cause regex DoS nor leak tail secrets
            let bounded = String(input.prefix(maxScanInputLength))
            let redactedPrefix = applyAllRedactionPasses(bounded, key: key)
            let clipped = String(redactedPrefix.prefix(maxMessageLength))
            return clipped + "…[oversized-input-redacted]"
        }
        let redacted = applyAllRedactionPasses(input, key: key)
        if redacted.count > maxMessageLength {
            return String(redacted.prefix(maxMessageLength)) + "…[truncated]"
        }
        return redacted
    }

    static func redactMessage(_ input: String, salt: String) -> String {
        redactMessage(input, key: Data(salt.utf8))
    }

    private static func applyAllRedactionPasses(_ input: String, key: Data) -> String {
        var text = input
        if let pemRegex {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = pemRegex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "<redacted-pem>")
        }
        if let urlWithUserInfoRegex {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = urlWithUserInfoRegex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "$1<redacted-userinfo>@$3")
        }
        if let bearerOrAuthHeaderRegex {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = bearerOrAuthHeaderRegex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "$1<redacted>")
        }
        if let querySecretRegex {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = querySecretRegex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "$1<redacted>")
        }
        if let xmlSecretRegex {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = xmlSecretRegex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "$1<redacted>$3")
        }
        if let jsonSecretRegex {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = jsonSecretRegex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "$1<redacted>$3")
        }
        if let inlineSecretRegex {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = inlineSecretRegex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "$1<redacted>")
        }
        if let localUserPathRegex {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = localUserPathRegex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "<redacted-path>")
        }
        if let macAddressRegex {
            text = replaceMatches(in: text, regex: macAddressRegex) { match in
                anonymizeIdentifier(match, prefix: "mac", key: key)
            }
        }
        if let ipv4Regex {
            text = replaceMatches(in: text, regex: ipv4Regex) { match in
                if match == "127.0.0.1" || match == "0.0.0.0" { return match }
                return anonymizeIdentifier(match, prefix: "ip", key: key)
            }
        }
        if let ipv6Regex {
            text = replaceMatches(in: text, regex: ipv6Regex) { match in
                if match == "::1" || match == "::" || match == "[::1]" { return match }
                // Avoid false positives on ISO timestamps like 12:34:56
                if match.count == 8 && !match.contains("::") && match.filter({ $0 == ":" }).count == 2 {
                    let parts = match.split(separator: ":")
                    if parts.count == 3, parts.allSatisfy({ $0.count == 2 && $0.allSatisfy(\.isNumber) }) {
                        return match
                    }
                }
                return anonymizeIdentifier(match, prefix: "ip6", key: key)
            }
        }
        return text
    }

    static func redactFields(_ fields: [String: LogFieldValue], key: Data) -> [String: LogFieldValue] {
        guard !fields.isEmpty else { return [:] }
        var result: [String: LogFieldValue] = [:]
        result.reserveCapacity(fields.count)
        for (fieldKey, value) in fields {
            let lowerKey = fieldKey.lowercased()
            if isSensitiveKey(lowerKey) {
                result[fieldKey] = .string("<redacted>")
                continue
            }
            if hostIdentityFieldKeys.contains(lowerKey), case .string(let rawVal) = value {
                let prefix = lowerKey.contains("mac") ? "mac" : (lowerKey.contains("ip") ? "ip" : "host")
                result[fieldKey] = .string(anonymizeIdentifier(rawVal, prefix: prefix, key: key))
                continue
            }
            switch value {
            case .string(let s):
                result[fieldKey] = .string(redactMessage(s, key: key))
            default:
                result[fieldKey] = value
            }
        }
        return result
    }

    static func redactFields(_ fields: [String: LogFieldValue], salt: String) -> [String: LogFieldValue] {
        redactFields(fields, key: Data(salt.utf8))
    }

    static func redactStringDictionary(_ dict: [String: String], key: Data) -> [String: String] {
        var result: [String: String] = [:]
        result.reserveCapacity(dict.count)
        for (k, v) in dict {
            let lower = k.lowercased()
            if isSensitiveKey(lower) {
                result[k] = "<redacted>"
            } else if hostIdentityFieldKeys.contains(lower) {
                let prefix = lower.contains("mac") ? "mac" : (lower.contains("ip") ? "ip" : "host")
                result[k] = anonymizeIdentifier(v, prefix: prefix, key: key)
            } else {
                result[k] = redactMessage(v, key: key)
            }
        }
        return result
    }

    private static func isSensitiveKey(_ lowerKey: String) -> Bool {
        if sensitiveFieldKeyTokens.contains(lowerKey) { return true }
        return lowerKey.contains("password")
            || lowerKey.contains("secret")
            || lowerKey.contains("token")
            || lowerKey.contains("pin")
            || lowerKey.contains("private_key")
            || lowerKey.contains("clipboard")
            || lowerKey.contains("authorization")
            || lowerKey.contains("cookie")
            || lowerKey.contains("credential")
    }

    private static func replaceMatches(in text: String, regex: NSRegularExpression, transform: (String) -> String) -> String {
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        let matches = regex.matches(in: text, options: [], range: nsRange)
        guard !matches.isEmpty else { return text }
        var out = text
        for match in matches.reversed() {
            guard let swiftRange = Range(match.range, in: out) else { continue }
            let matchedStr = String(out[swiftRange])
            out.replaceSubrange(swiftRange, with: transform(matchedStr))
        }
        return out
    }
}
