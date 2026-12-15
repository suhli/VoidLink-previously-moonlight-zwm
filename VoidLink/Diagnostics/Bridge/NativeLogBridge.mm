//
//  NativeLogBridge.mm
//  VoidLink
//
//  Created in unofficial fork (suhli/VoidLink-previously-moonlight-zwm).
//  Licensed under GPL-3.0 (see LICENSE.txt).
//

#import "NativeLogBridge.h"
#import "VoidLink-Swift.h"

#include <atomic>
#include <cstdio>
#include <cstring>

static std::atomic<int32_t> g_vl_fast_min_level(VL_LOG_LEVEL_INFO);

void vl_log_set_fast_min_level(int32_t min_level) {
    g_vl_fast_min_level.store(min_level, std::memory_order_relaxed);
}

bool vl_log_is_enabled(int32_t level, const char * _Nullable category) {
    int32_t floorLevel = g_vl_fast_min_level.load(std::memory_order_relaxed);
    if (level < floorLevel) {
        return false;
    }
    if (!category || category[0] == '\0') {
        return [VLDiagnosticsBridge isEnabledWithLevel:level category:@"diagnostics"];
    }
    @autoreleasepool {
        NSString *catStr = [NSString stringWithUTF8String:category];
        return [VLDiagnosticsBridge isEnabledWithLevel:level category:catStr ?: @"diagnostics"];
    }
}

void vl_log_emit_c(
    int32_t level,
    const char * _Nonnull category,
    const char * _Nonnull event,
    const char * _Nonnull message,
    const char * _Nullable json_fields,
    const char * _Nullable operation_id,
    const char * _Nullable source_file,
    int32_t source_line
) {
    if (level < g_vl_fast_min_level.load(std::memory_order_relaxed)) {
        return;
    }
    @autoreleasepool {
        NSString *catStr = category ? [NSString stringWithUTF8String:category] : @"diagnostics";
        NSString *evtStr = event ? [NSString stringWithUTF8String:event] : @"native.log";
        NSString *msgStr = message ? [NSString stringWithUTF8String:message] : @"";
        NSString *jsonStr = json_fields ? [NSString stringWithUTF8String:json_fields] : nil;
        NSString *opStr = operation_id ? [NSString stringWithUTF8String:operation_id] : nil;
        NSString *fileStr = source_file ? [NSString stringWithUTF8String:source_file] : nil;
        [VLDiagnosticsBridge emitWithLevel:level
                                  category:catStr ?: @"diagnostics"
                                     event:evtStr ?: @"native.log"
                                   message:msgStr ?: @""
                                jsonFields:jsonStr
                               operationId:opStr
                              rateLimitKey:nil
                        minIntervalSeconds:0
                                sourceFile:fileStr
                                sourceLine:source_line];
    }
}

void vl_log_emit_c_rate_limited(
    int32_t level,
    const char * _Nonnull category,
    const char * _Nonnull event,
    const char * _Nonnull message,
    const char * _Nullable rate_limit_key,
    double min_interval_seconds,
    const char * _Nullable source_file,
    int32_t source_line
) {
    if (level < g_vl_fast_min_level.load(std::memory_order_relaxed)) {
        return;
    }
    @autoreleasepool {
        NSString *catStr = category ? [NSString stringWithUTF8String:category] : @"diagnostics";
        NSString *evtStr = event ? [NSString stringWithUTF8String:event] : @"native.log";
        NSString *msgStr = message ? [NSString stringWithUTF8String:message] : @"";
        NSString *rateKey = rate_limit_key ? [NSString stringWithUTF8String:rate_limit_key] : nil;
        NSString *fileStr = source_file ? [NSString stringWithUTF8String:source_file] : nil;
        [VLDiagnosticsBridge emitWithLevel:level
                                  category:catStr ?: @"diagnostics"
                                     event:evtStr ?: @"native.log"
                                   message:msgStr ?: @""
                                jsonFields:nil
                               operationId:nil
                              rateLimitKey:rateKey
                        minIntervalSeconds:min_interval_seconds
                                sourceFile:fileStr
                                sourceLine:source_line];
    }
}

static int32_t vl_classify_moonlight_c_level(const char *msg) {
    // Conservative, deterministic mapping for moonlight-common-c messages (which lack explicit severity).
    // Only escalate on unmistakable fatal/handshake failure prefixes; default to DEBUG so verbose protocol chatter
    // stays quiet in normal Release runs unless network.protocol DEBUG/TRACE is enabled.
    if (!msg || msg[0] == '\0') {
        return VL_LOG_LEVEL_DEBUG;
    }
    if (std::strstr(msg, "RTSP") != nullptr ||
        std::strstr(msg, "handshake") != nullptr ||
        std::strstr(msg, "Terminating") != nullptr ||
        std::strstr(msg, "Failed to") != nullptr ||
        std::strstr(msg, "failed with") != nullptr) {
        if (std::strstr(msg, "Failed") != nullptr ||
            std::strstr(msg, "failed") != nullptr ||
            std::strstr(msg, "Terminating") != nullptr) {
            return VL_LOG_LEVEL_WARN;
        }
        return VL_LOG_LEVEL_INFO;
    }
    if (std::strstr(msg, "IDR") != nullptr ||
        std::strstr(msg, "Video stream") != nullptr ||
        std::strstr(msg, "Audio stream") != nullptr ||
        std::strstr(msg, "Control stream") != nullptr) {
        return VL_LOG_LEVEL_INFO;
    }
    return VL_LOG_LEVEL_DEBUG;
}

void vl_log_moonlight_c_vprintf(const char * _Nonnull format, va_list args) {
    if (!format) {
        return;
    }
    // Format into a bounded stack buffer on protocol threads without touching stderr synchronously.
    char stackBuf[512];
    va_list argsCopy;
    va_copy(argsCopy, args);
    int written = std::vsnprintf(stackBuf, sizeof(stackBuf), format, argsCopy);
    va_end(argsCopy);
    if (written <= 0) {
        return;
    }
    // Trim trailing CR/LF emitted by moonlight-common-c
    size_t len = std::strlen(stackBuf);
    while (len > 0 && (stackBuf[len - 1] == '\n' || stackBuf[len - 1] == '\r')) {
        stackBuf[--len] = '\0';
    }
    if (len == 0) {
        return;
    }

    int32_t mappedLevel = vl_classify_moonlight_c_level(stackBuf);
    if (mappedLevel < g_vl_fast_min_level.load(std::memory_order_relaxed)) {
        return;
    }
    @autoreleasepool {
        NSString *msgStr = [NSString stringWithUTF8String:stackBuf];
        if (!msgStr) {
            msgStr = [[NSString alloc] initWithBytes:stackBuf length:len encoding:NSISOLatin1StringEncoding];
        }
        [VLDiagnosticsBridge emitWithLevel:mappedLevel
                                  category:@"network.protocol"
                                     event:@"moonlight_c.log"
                                   message:msgStr ?: @""
                                jsonFields:nil
                               operationId:nil
                              rateLimitKey:nil
                        minIntervalSeconds:0
                                sourceFile:@"moonlight-common-c"
                                sourceLine:0];
    }
}

void vl_log_objc_vformat(
    int32_t level,
    NSString *category,
    NSString *event,
    NSString * _Nullable rateLimitKey,
    double minIntervalSeconds,
    const char * _Nullable sourceFile,
    int32_t sourceLine,
    NSString *format,
    va_list args
) {
    if (level < g_vl_fast_min_level.load(std::memory_order_relaxed)) {
        return;
    }
    NSString *resolvedCategory = (category.length > 0) ? category : @"diagnostics";
    if (![VLDiagnosticsBridge isEnabledWithLevel:level category:resolvedCategory]) {
        return;
    }
    @autoreleasepool {
        NSString *formatted = [[NSString alloc] initWithFormat:format arguments:args];
        NSString *fileStr = sourceFile ? [NSString stringWithUTF8String:sourceFile] : nil;
        [VLDiagnosticsBridge emitWithLevel:level
                                  category:resolvedCategory
                                     event:(event.length > 0) ? event : @"objc.log"
                                   message:formatted ?: @""
                                jsonFields:nil
                               operationId:nil
                              rateLimitKey:rateLimitKey
                        minIntervalSeconds:minIntervalSeconds
                                sourceFile:fileStr
                                sourceLine:sourceLine];
    }
}

void vl_log_objc_format(
    int32_t level,
    NSString *category,
    NSString *event,
    NSString * _Nullable rateLimitKey,
    double minIntervalSeconds,
    const char * _Nullable sourceFile,
    int32_t sourceLine,
    NSString *format,
    ...
) {
    if (level < g_vl_fast_min_level.load(std::memory_order_relaxed)) {
        return;
    }
    va_list args;
    va_start(args, format);
    vl_log_objc_vformat(level, category, event, rateLimitKey, minIntervalSeconds, sourceFile, sourceLine, format, args);
    va_end(args);
}
