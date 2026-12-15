//
//  LogCoreTypes.swift
//  VoidLink
//
//  Created in unofficial fork (suhli/VoidLink-previously-moonlight-zwm).
//  Licensed under GPL-3.0 (see LICENSE.txt).
//

import Foundation

enum DiagnosticsSchema {
    static let logSchemaVersion = 1
    static let exportSchemaVersion = 1
}

// MARK: - Log Level

@objc(VLLogLevel)
enum DiagnosticsLogLevel: Int32, Codable, CaseIterable, Comparable, Hashable {
    case trace = 0
    case debug = 1
    case info = 2
    case warn = 3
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

    /// Returns parent hierarchy from most-specific to root, e.g.
    /// `media.video.decoder` -> `["media.video.decoder", "media.video", "media"]`.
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
            fallbackName: "App",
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
            fallbackName: "Video & Audio",
            children: [
                .mediaVideoDecoder, .mediaVideoRenderer, .mediaVideoPacing, .mediaVideoInterpolation,
                .mediaAudioDecoder, .mediaAudioPlayback, .mediaAudioMicrophone,
            ]
        ),
        LogCategoryGroupDescriptor(
            id: "input",
            localizationKey: "diagnostics.module.input",
            fallbackName: "Touch & Input",
            children: [
                .inputTouch, .inputOwnership, .inputGesture, .inputKeyboard, .inputMouse,
                .inputGamepad, .inputMapping, .inputJoystick, .inputActivation, .inputHaptics,
            ]
        ),
        LogCategoryGroupDescriptor(
            id: "layout",
            localizationKey: "diagnostics.module.layout",
            fallbackName: "Layout & Profiles",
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

enum LogFieldValue: Equatable, Codable {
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

// MARK: - Log Event & Context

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
    let sessionId: String?
    let operationId: String?
    let thread: String?
    let sourceFile: String?
    let sourceLine: Int?
    let repeatCount: Int?
    let fields: [String: LogFieldValue]?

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
        case sessionId = "session_id"
        case operationId = "operation_id"
        case thread
        case sourceFile = "source_file"
        case sourceLine = "source_line"
        case repeatCount = "repeat_count"
        case fields
    }

    func formattedReadableLine() -> String {
        var parts: [String] = [
            "[\(timestamp)]",
            "[\(level.name)]",
            "[\(category)]",
            "[\(event)]",
        ]
        if let sessionId, !sessionId.isEmpty {
            parts.append("[sid=\(sessionId)]")
        }
        if let operationId, !operationId.isEmpty {
            parts.append("[op=\(operationId)]")
        }
        parts.append(message)
        if let repeatCount, repeatCount > 1 {
            parts.append("(x\(repeatCount))")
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
    let sessionId: String?
    let kind: String
    let label: String
    let note: String?
    let summary: [String: String]
}

// MARK: - Privacy Redactor (Applied at Log Creation Time)

enum PrivacyRedactor {
    private static let sensitiveFieldKeyTokens: Set<String> = [
        "pin", "salt", "rikey", "rikeyid", "token", "password", "passwd", "secret",
        "privatekey", "private_key", "cert", "certificate", "clientcert", "servercert",
        "credential", "auth", "authorization", "cookie", "clipboard", "clipboard_text",
        "key_text", "input_text", "typed_text", "uniqueid", "clientchallenge",
        "challengeresp", "serverchallengeresp", "aeskey", "sessionkey",
    ]

    private static let hostIdentityFieldKeys: Set<String> = [
        "host", "hostname", "host_name", "address", "ip", "ip_address",
        "local_address", "external_address", "ipv6_address", "active_address", "mac", "mac_address",
    ]

    // Regexes compiled once
    private static let querySecretRegex = try? NSRegularExpression(
        pattern: #"([?&](?:pin|salt|rikey|rikeyid|uniqueid|clientcert|clientchallenge|serverchallengeresp|clientpairingsecret|token|password|auth)=)([^&\s]+)"#,
        options: [.caseInsensitive]
    )
    private static let inlineSecretRegex = try? NSRegularExpression(
        pattern: #"(\b(?:pin|salt|rikey|rikeyid|password|token|secret|clientcert|uniqueid)\b\s*[:=]\s*)([^\s,;]+)"#,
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
    private static let pemRegex = try? NSRegularExpression(
        pattern: #"-----BEGIN [A-Z0-9 ]+-----[\s\S]*?-----END [A-Z0-9 ]+-----"#,
        options: []
    )

    static let maxMessageLength = 1024

    /// Deterministic non-cryptographic short hash for session-local correlation without revealing raw IP/MAC/host.
    static func anonymizeIdentifier(_ raw: String, prefix: String, salt: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "\(prefix)#empty" }
        var hash: UInt64 = 14695981039346656037
        for byte in (salt + ":" + trimmed.lowercased()).utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return String(format: "%@#%06llx", prefix, hash & 0xFFFFFF)
    }

    static func sanitizeURLString(_ raw: String, salt: String) -> String {
        guard let components = URLComponents(string: raw) else {
            return redactMessage(raw, salt: salt)
        }
        let scheme = components.scheme ?? "http"
        let hostToken = components.host.map { anonymizeIdentifier($0, prefix: "host", salt: salt) } ?? "host#unknown"
        let portSuffix = components.port.map { ":\($0)" } ?? ""
        let path = components.path
        let querySummary: String
        if let items = components.queryItems, !items.isEmpty {
            let safeKeys = items.map { item -> String in
                let lower = item.name.lowercased()
                if sensitiveFieldKeyTokens.contains(lower) {
                    return "\(item.name)=<redacted>"
                }
                return item.name
            }.joined(separator: "&")
            querySummary = "?\(safeKeys)"
        } else {
            querySummary = ""
        }
        return "\(scheme)://\(hostToken)\(portSuffix)\(path)\(querySummary)"
    }

    static func redactMessage(_ input: String, salt: String) -> String {
        var text = input
        if text.count > maxMessageLength {
            text = String(text.prefix(maxMessageLength)) + "…[truncated]"
        }
        if let pemRegex {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = pemRegex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "<redacted-pem>")
        }
        if let querySecretRegex {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = querySecretRegex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "$1<redacted>")
        }
        if let inlineSecretRegex {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = inlineSecretRegex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "$1<redacted>")
        }
        if let macAddressRegex {
            text = replaceMatches(in: text, regex: macAddressRegex) { match in
                anonymizeIdentifier(match, prefix: "mac", salt: salt)
            }
        }
        if let ipv4Regex {
            text = replaceMatches(in: text, regex: ipv4Regex) { match in
                if match == "127.0.0.1" || match == "0.0.0.0" { return match }
                return anonymizeIdentifier(match, prefix: "ip", salt: salt)
            }
        }
        return text
    }

    static func redactFields(_ fields: [String: LogFieldValue], salt: String) -> [String: LogFieldValue] {
        guard !fields.isEmpty else { return [:] }
        var result: [String: LogFieldValue] = [:]
        result.reserveCapacity(fields.count)
        for (key, value) in fields {
            let lowerKey = key.lowercased()
            if sensitiveFieldKeyTokens.contains(lowerKey)
                || lowerKey.contains("password")
                || lowerKey.contains("secret")
                || lowerKey.contains("token")
                || lowerKey.contains("pin")
                || lowerKey.contains("private_key")
                || lowerKey.contains("clipboard_content") {
                result[key] = .string("<redacted>")
                continue
            }
            if hostIdentityFieldKeys.contains(lowerKey), case .string(let rawVal) = value {
                let prefix = lowerKey.contains("mac") ? "mac" : (lowerKey.contains("ip") ? "ip" : "host")
                result[key] = .string(anonymizeIdentifier(rawVal, prefix: prefix, salt: salt))
                continue
            }
            switch value {
            case .string(let s):
                result[key] = .string(redactMessage(s, salt: salt))
            default:
                result[key] = value
            }
        }
        return result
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
