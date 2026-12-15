//
//  AboutViewController.swift
//  VoidLink
//
//  Created by Weimin on 2025/7/14.
//  Copyright © 2025 True砖家 @ Bilibili. All rights reserved.
//
//  Modified in unofficial fork (suhli/VoidLink-previously-moonlight-zwm) on 2026-12-15:
//  host redesigned AboutView with AppMetadata loading, theme synchronization, and tvOS/iPadOS layout support.
//  Licensed under GPL-3.0 (see LICENSE.txt).
//

import SwiftUI

@available(iOS 13.0, *)
@objc class AboutViewController: UIViewController, ControllerUINavigationDelegate, UIAdaptivePresentationControllerDelegate {
    private var hasNotifiedDismissal = false

    private func notifyDismissal() {
        guard !hasNotifiedDismissal else { return }
        hasNotifiedDismissal = true
        NotificationCenter.default.post(name: Notification.Name("AboutViewDidDismissNotification"), object: self)
    }

    func getNavigationElements() -> [ControllerNavigationElement] {
#if os(tvOS)
        return []
#else
        return [
            ControllerNavigationElement(control: .b, action: "close"),
        ]
#endif
    }

    func navigateByController(forward: Bool) {}
    func navigateByController(downward: Bool) {}
    func persistControllerNavigationHighlight() {}
    func restoreControllerNavigationHighlight() {}
    func restoreControllerNavigationHighlightAfterSettingsModeSwitch() {}
    func uiWidgetActionForControllerNavigator(forward: Bool, from navigation: ControllerNavigationElement) {}

    func uiButtonActionForControllerNavigator(pressed: Bool, from navigation: ControllerNavigationElement) {
        if pressed, navigation.action == "close" {
            self.dismiss(animated: true)
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        applyThemeStyle()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleThemeDidChange),
            name: Notification.Name(ThemeManager.ThemeDidChangeNotification),
            object: nil
        )

        let snapshot = AppMetadataLoader.shared.load()
        let hostingVC = UIHostingController(rootView: AboutView(aboutVC: self, snapshot: snapshot))

        addChild(hostingVC)
        hostingVC.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(hostingVC.view)
        hostingVC.didMove(toParent: self)

        NSLayoutConstraint.activate([
            hostingVC.view.topAnchor.constraint(equalTo: view.topAnchor),
            hostingVC.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            hostingVC.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hostingVC.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])

#if os(tvOS)
        modalPresentationStyle = .fullScreen
#else
        preferredContentSize = CGSize(width: 580, height: 640)
        modalPresentationStyle = .formSheet
#endif
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func handleThemeDidChange() {
        applyThemeStyle()
    }

    private func applyThemeStyle() {
        overrideUserInterfaceStyle = ThemeManager.userInterfaceStyle()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        ControllerNavigator.setUINavigationDelegate(self)
        presentationController?.delegate = self
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed {
            notifyDismissal()
        }
        ControllerNavigator.restorePreviousUINavigationDelegate(ifCurrentDelegateIs: self)
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        notifyDismissal()
    }
}

func isIPhone() -> Bool {
    return UIDevice.current.userInterfaceIdiom == .phone
}
