//
//  Logger.m
//  Moonlight
//
//  Created by Diego Waxemberg on 2/10/15.
//  Copyright (c) 2015 Moonlight Stream. All rights reserved.
//
//  Modified in unofficial fork (suhli/VoidLink-previously-moonlight-zwm) on 2026-12-15:
//  route LogTag and source-file categories through unified NativeLogBridge.
//  Licensed under GPL-3.0 (see LICENSE.txt).
//

#import "Logger.h"
#include <string.h>

const char * _Nonnull vl_category_for_source_file(const char * _Nullable filePath) {
    if (!filePath || filePath[0] == '\0') {
        return "diagnostics";
    }
    const char *base = strrchr(filePath, '/');
    base = base ? (base + 1) : filePath;

    if (strstr(base, "VideoDecoderRenderer") != NULL) return "media.video.decoder";
    if (strstr(base, "MetalVideoRenderer") != NULL || strstr(base, "MetalView") != NULL) return "media.video.renderer";
    if (strstr(base, "FrameQueue") != NULL || strstr(base, "Frame.m") != NULL) return "media.video.pacing";
    if (strstr(base, "FrameInterpolator") != NULL) return "media.video.interpolation";
    if (strstr(base, "Connection") != NULL) return "stream.connection";
    if (strstr(base, "StreamManager") != NULL) return "stream.session";
    if (strstr(base, "StreamFrameViewController") != NULL) return "stream.session";
    if (strstr(base, "HttpManager") != NULL || strstr(base, "HttpRequest") != NULL || strstr(base, "ServerInfo") != NULL) return "network.http";
    if (strstr(base, "MDNS") != NULL || strstr(base, "Discovery") != NULL) return "host.discovery";
    if (strstr(base, "WakeOnLan") != NULL) return "host.wol";
    if (strstr(base, "PairManager") != NULL) return "host.pairing";
    if (strstr(base, "CryptoManager") != NULL || strstr(base, "IdManager") != NULL) return "host.authentication";
    if (strstr(base, "AppList") != NULL || strstr(base, "AppAsset") != NULL) return "host.applist";
    if (strstr(base, "ControllerSupport") != NULL || strstr(base, "OnScreenControls") != NULL) return "input.gamepad";
    if (strstr(base, "Haptic") != NULL) return "input.haptics";
    if (strstr(base, "Touch") != NULL || strstr(base, "StreamView") != NULL) return "input.touch";
    if (strstr(base, "Keyboard") != NULL) return "input.keyboard";
    if (strstr(base, "LayoutOnScreenControls") != NULL) return "layout.editor";
    if (strstr(base, "OSCProfile") != NULL) return "layout.profile";
    if (strstr(base, "MainFrameViewController") != NULL || strstr(base, "LoadingFrameViewController") != NULL || strstr(base, "SWRevealViewController") != NULL) return "ui.navigation";
    if (strstr(base, "AppDelegate") != NULL || strstr(base, "SceneDelegate") != NULL) return "app.lifecycle";
    if (strstr(base, "DataManager") != NULL) return "storage.database";
    if (strstr(base, "ImGui") != NULL || strstr(base, "Plot") != NULL || strstr(base, "BandwidthTracker") != NULL) return "performance";
    return "diagnostics";
}

void LogTag(LogLevel level, NSString * _Nullable tag, NSString * _Nonnull fmt, ...) {
    const char *cat = "diagnostics";
    if (!vl_log_is_enabled((int32_t)level, cat)) {
        return;
    }
    va_list args;
    va_start(args, fmt);
    NSString *eventName = (tag.length > 0) ? [NSString stringWithFormat:@"tag.%@", tag] : @"legacy.log";
    vl_log_objc_vformat((int32_t)level, @(cat), eventName, nil, 0.0, NULL, 0, fmt, args);
    va_end(args);
}
