//
//  AboutComponents.swift
//  VoidLink
//
//  Created in unofficial fork (suhli/VoidLink-previously-moonlight-zwm).
//  Licensed under GPL-3.0 (see LICENSE.txt).
//

import SwiftUI
import UIKit

enum AboutStrings {
    static func localized(_ key: String, fallback: String) -> String {
        let resolved = LocalizationHelper.localizedString(forKey: key)
        return resolved == key ? fallback : resolved
    }
}

enum AboutURLOpener {
    static func open(_ url: URL) {
        UIApplication.shared.open(url, options: [:], completionHandler: nil)
    }
}

enum AboutClipboard {
    static var isSupported: Bool {
#if os(tvOS)
        return false
#else
        return true
#endif
    }

    static func copy(_ text: String) {
#if !os(tvOS)
        UIPasteboard.general.string = text
        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.impactOccurred()
#else
        _ = text
#endif
    }
}

@available(iOS 14.0, tvOS 14.0, *)
struct AboutNavigationContainer<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        if #available(iOS 16.0, tvOS 16.0, *) {
            NavigationStack {
                content
            }
        } else {
            NavigationView {
                content
            }
            .navigationViewStyle(StackNavigationViewStyle())
        }
    }
}

@available(iOS 14.0, tvOS 14.0, *)
extension View {
    @ViewBuilder
    func aboutListStyle() -> some View {
#if os(tvOS)
        self.listStyle(GroupedListStyle())
#else
        self.listStyle(InsetGroupedListStyle())
#endif
    }

    @ViewBuilder
    func aboutInlineNavigationTitle(_ title: String) -> some View {
#if os(tvOS)
        self.navigationTitle(title)
#else
        self.navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
#endif
    }

    @ViewBuilder
    func aboutTextSelectable() -> some View {
#if !os(tvOS)
        if #available(iOS 15.0, *) {
            self.textSelection(.enabled)
        } else {
            self
        }
#else
        self
#endif
    }
}

@available(iOS 14.0, tvOS 14.0, *)
struct AboutBadgeView: View {
    let text: String
    let tint: Color

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundColor(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(tint.opacity(0.14))
            .clipShape(Capsule())
    }
}

@available(iOS 14.0, tvOS 14.0, *)
struct AboutMenuRow: View {
    let iconName: String
    let iconTint: Color
    let title: String
    let subtitle: String?

    init(iconName: String, iconTint: Color = Color(ThemeManager.appPrimaryColor), title: String, subtitle: String? = nil) {
        self.iconName = iconName
        self.iconTint = iconTint
        self.title = title
        self.subtitle = subtitle
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: iconName)
                .font(.body.weight(.semibold))
                .foregroundColor(iconTint)
                .frame(width: 26, alignment: .center)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body)
                    .foregroundColor(.primary)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
        }
        .padding(.vertical, 2)
    }
}

@available(iOS 14.0, tvOS 14.0, *)
struct CopyableInfoRow: View {
    let label: String
    let value: String
    let monospaced: Bool

    @SwiftUI.State private var copied = false

    init(label: String, value: String, monospaced: Bool = false) {
        self.label = label
        self.value = value
        self.monospaced = monospaced
    }

    var body: some View {
        if AboutClipboard.isSupported {
            Button(action: handleCopy) {
                rowContent
            }
            .buttonStyle(PlainButtonStyle())
        } else {
            rowContent
        }
    }

    private var rowContent: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label)
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer()
                if AboutClipboard.isSupported {
                    Text(copied
                         ? AboutStrings.localized("about.copied", fallback: "Copied")
                         : AboutStrings.localized("about.tapToCopy", fallback: "Tap to copy"))
                        .font(.caption2)
                        .foregroundColor(copied ? .green : .secondary)
                }
            }
            Text(value)
                .font(monospaced ? .system(.footnote, design: .monospaced) : .subheadline)
                .foregroundColor(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .aboutTextSelectable()
        }
        .padding(.vertical, 2)
    }

    private func handleCopy() {
        AboutClipboard.copy(value)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            copied = false
        }
    }
}

@available(iOS 14.0, tvOS 14.0, *)
struct ExternalLinkRow: View {
    let title: String
    let subtitle: String?
    let url: URL
    var iconName: String = "arrow.up.right.square"

    var body: some View {
        Button(action: { AboutURLOpener.open(url) }) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.body)
                        .foregroundColor(.primary)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text(url.absoluteString)
                        .font(.caption2)
                        .foregroundColor(Color(ThemeManager.appPrimaryColor))
                        .lineLimit(2)
                }
                Spacer(minLength: 8)
                Image(systemName: iconName)
                    .foregroundColor(Color(ThemeManager.appPrimaryColor))
            }
            .padding(.vertical, 2)
        }
        .buttonStyle(PlainButtonStyle())
    }
}

@available(iOS 14.0, tvOS 14.0, *)
struct MonospaceTextDetailView: View {
    let title: String
    let text: String?
    let emptyMessage: String
    let headerLinkTitle: String?
    let headerLinkURL: URL?

    @SwiftUI.State private var copiedAll = false

    init(
        title: String,
        text: String?,
        emptyMessage: String,
        headerLinkTitle: String? = nil,
        headerLinkURL: URL? = nil
    ) {
        self.title = title
        self.text = text
        self.emptyMessage = emptyMessage
        self.headerLinkTitle = headerLinkTitle
        self.headerLinkURL = headerLinkURL
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let headerLinkTitle, let headerLinkURL {
                    Button(action: { AboutURLOpener.open(headerLinkURL) }) {
                        HStack {
                            Label(headerLinkTitle, systemImage: "safari")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            Image(systemName: "arrow.up.right")
                                .font(.caption)
                        }
                        .padding(12)
                        .background(Color(ThemeManager.appPrimaryColor).opacity(0.12))
                        .foregroundColor(Color(ThemeManager.appPrimaryColor))
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(PlainButtonStyle())
                }

                if let text, !text.isEmpty {
                    Text(text)
                        .font(.system(.footnote, design: .monospaced))
                        .foregroundColor(.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .aboutTextSelectable()
                } else {
                    Text(emptyMessage)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding()
        }
        .aboutInlineNavigationTitle(title)
#if !os(tvOS)
        .toolbar {
            ToolbarItem(placement: .automatic) {
                if let text, !text.isEmpty {
                    Button(copiedAll
                           ? AboutStrings.localized("about.copied", fallback: "Copied")
                           : AboutStrings.localized("about.copy", fallback: "Copy")) {
                        AboutClipboard.copy(text)
                        copiedAll = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                            copiedAll = false
                        }
                    }
                }
            }
        }
#endif
    }
}
