//
//  NativeLogBridge.m
//  VoidLink
//
//  Lock-free C11 atomic fast-path filtering, pre-format bounded rate-limit table,
//  pre-format Moonlight Common C classifier, and non-blocking RT numeric ring buffer.
//  Implemented in pure Objective-C (not Objective-C++) so `#import "VoidLink-Swift.h"`
//  remains compatible with `@import` directives in bridged ObjC headers without `-fcxx-modules`.
//  Licensed under GPL-3.0 (see LICENSE.txt).
//

#import "NativeLogBridge.h"
#import "VoidLink-Swift.h"
#import <os/lock.h>
#import <QuartzCore/QuartzCore.h>

#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

static _Atomic(int32_t) g_vl_fast_min_level = VL_LOG_LEVEL_INFO;

// Bounded, fixed-slot native pre-format rate-limit cache (zero heap allocations on hot paths!)
enum {
    kNativeRateLimitSlots = 128,
    kNativeRTRingCap = 128,
};

typedef struct {
    uint64_t keyHash;
    double lastTimestamp;
} NativeRateLimitSlot;

static os_unfair_lock g_vl_rate_lock = OS_UNFAIR_LOCK_INIT;
static NativeRateLimitSlot g_vl_rate_slots[kNativeRateLimitSlots] = { { 0, 0.0 } };

static uint64_t vl_fnv1a_pair(const char *a, const char *b) {
    uint64_t h = 14695981039346656037ULL;
    if (a) {
        for (const unsigned char *p = (const unsigned char *)a; *p; ++p) {
            h ^= (uint64_t)(*p);
            h *= 1099511628211ULL;
        }
    }
    h ^= (uint64_t)'|';
    h *= 1099511628211ULL;
    if (b) {
        for (const unsigned char *p = (const unsigned char *)b; *p; ++p) {
            h ^= (uint64_t)(*p);
            h *= 1099511628211ULL;
        }
    }
    return h == 0 ? 1 : h;
}

static bool vl_check_native_rate_limit(const char *category, const char *rateKey, double minIntervalSeconds) {
    if (!rateKey || rateKey[0] == '\0' || minIntervalSeconds <= 0.0) {
        return true;
    }
    const uint64_t hash = vl_fnv1a_pair(category ? category : "diagnostics", rateKey);
    const double now = CACurrentMediaTime();

    os_unfair_lock_lock(&g_vl_rate_lock);
    size_t idx = (size_t)(hash % kNativeRateLimitSlots);
    // Linear probe up to 4 slots to avoid hash collision starvation
    size_t emptyOrOldest = idx;
    double oldestTs = 1e300;
    for (size_t probe = 0; probe < 4; ++probe) {
        size_t s = (idx + probe) % kNativeRateLimitSlots;
        if (g_vl_rate_slots[s].keyHash == hash) {
            if ((now - g_vl_rate_slots[s].lastTimestamp) < minIntervalSeconds) {
                os_unfair_lock_unlock(&g_vl_rate_lock);
                return false;
            }
            g_vl_rate_slots[s].lastTimestamp = now;
            os_unfair_lock_unlock(&g_vl_rate_lock);
            return true;
        }
        if (g_vl_rate_slots[s].keyHash == 0) {
            emptyOrOldest = s;
            break;
        }
        if (g_vl_rate_slots[s].lastTimestamp < oldestTs) {
            oldestTs = g_vl_rate_slots[s].lastTimestamp;
            emptyOrOldest = s;
        }
    }
    g_vl_rate_slots[emptyOrOldest].keyHash = hash;
    g_vl_rate_slots[emptyOrOldest].lastTimestamp = now;
    os_unfair_lock_unlock(&g_vl_rate_lock);
    return true;
}

void vl_log_set_fast_min_level(int32_t min_level) {
    atomic_store_explicit(&g_vl_fast_min_level, min_level, memory_order_relaxed);
}

bool vl_log_is_enabled(int32_t level, const char * _Nullable category) {
    int32_t floorLevel = atomic_load_explicit(&g_vl_fast_min_level, memory_order_relaxed);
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

bool vl_log_should_emit_rate_limited(
    int32_t level,
    const char * _Nullable category,
    const char * _Nullable rate_limit_key,
    double min_interval_seconds
) {
    if (!vl_log_is_enabled(level, category)) {
        return false;
    }
    return vl_check_native_rate_limit(category, rate_limit_key, min_interval_seconds);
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
    if (level < atomic_load_explicit(&g_vl_fast_min_level, memory_order_relaxed)) {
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
    if (!vl_log_should_emit_rate_limited(level, category, rate_limit_key, min_interval_seconds)) {
        return;
    }
    @autoreleasepool {
        NSString *catStr = category ? [NSString stringWithUTF8String:category] : @"diagnostics";
        NSString *evtStr = event ? [NSString stringWithUTF8String:event] : @"native.log";
        NSString *msgStr = message ? [NSString stringWithUTF8String:message] : @"";
        NSString *fileStr = source_file ? [NSString stringWithUTF8String:source_file] : nil;
        // Already rate-limited at native pre-format gate; pass 0 to avoid double-gating
        [VLDiagnosticsBridge emitWithLevel:level
                                  category:catStr ?: @"diagnostics"
                                     event:evtStr ?: @"native.log"
                                   message:msgStr ?: @""
                                jsonFields:nil
                               operationId:nil
                              rateLimitKey:nil
                        minIntervalSeconds:0
                                sourceFile:fileStr
                                sourceLine:source_line];
    }
}

// Strict real-time non-blocking C ring buffer (fixed POD records, try-lock only, background drain)
typedef struct {
    int32_t level;
    char category[40];
    char event[56];
    int64_t code1;
    int64_t code2;
    double value;
} NativeRTRecord;

static os_unfair_lock g_vl_rt_lock = OS_UNFAIR_LOCK_INIT;
static NativeRTRecord g_vl_rt_ring[kNativeRTRingCap];
static size_t g_vl_rt_head = 0;
static size_t g_vl_rt_count = 0;
static bool g_vl_rt_drain_scheduled = false;

static dispatch_queue_t vl_rt_drain_queue(void) {
    static dispatch_queue_t q = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        q = dispatch_queue_create("com.voidlink.diagnostics.native.rt", DISPATCH_QUEUE_SERIAL);
    });
    return q;
}

static void vl_drain_rt_ring(void) {
    while (true) {
        NativeRTRecord batch[32];
        size_t take = 0;
        os_unfair_lock_lock(&g_vl_rt_lock);
        if (g_vl_rt_count == 0) {
            g_vl_rt_drain_scheduled = false;
            os_unfair_lock_unlock(&g_vl_rt_lock);
            return;
        }
        take = g_vl_rt_count < 32 ? g_vl_rt_count : 32;
        for (size_t i = 0; i < take; ++i) {
            batch[i] = g_vl_rt_ring[(g_vl_rt_head + i) % kNativeRTRingCap];
        }
        g_vl_rt_head = (g_vl_rt_head + take) % kNativeRTRingCap;
        g_vl_rt_count -= take;
        os_unfair_lock_unlock(&g_vl_rt_lock);

        @autoreleasepool {
            for (size_t i = 0; i < take; ++i) {
                NSString *cat = [NSString stringWithUTF8String:batch[i].category] ?: @"performance";
                NSString *evt = [NSString stringWithUTF8String:batch[i].event] ?: @"rt.event";
                [VLDiagnosticsBridge emitRealtimeNumericWithLevel:batch[i].level
                                                         category:cat
                                                            event:evt
                                                            code1:batch[i].code1
                                                            code2:batch[i].code2
                                                      valueDouble:batch[i].value];
            }
        }
    }
}

void vl_log_emit_rt_numeric(
    int32_t level,
    const char * _Nonnull category,
    const char * _Nonnull event,
    int64_t code1,
    int64_t code2,
    double value_double
) {
    if (level < atomic_load_explicit(&g_vl_fast_min_level, memory_order_relaxed)) {
        return;
    }
    if (!os_unfair_lock_trylock(&g_vl_rt_lock)) {
        return; // Never block real-time audio/video thread
    }
    size_t writeIdx;
    if (g_vl_rt_count < kNativeRTRingCap) {
        writeIdx = (g_vl_rt_head + g_vl_rt_count) % kNativeRTRingCap;
        g_vl_rt_count += 1;
    } else {
        writeIdx = g_vl_rt_head;
        g_vl_rt_head = (g_vl_rt_head + 1) % kNativeRTRingCap;
    }
    NativeRTRecord *slot = &g_vl_rt_ring[writeIdx];
    slot->level = level;
    strncpy(slot->category, category ? category : "performance", sizeof(slot->category) - 1);
    slot->category[sizeof(slot->category) - 1] = '\0';
    strncpy(slot->event, event ? event : "rt.event", sizeof(slot->event) - 1);
    slot->event[sizeof(slot->event) - 1] = '\0';
    slot->code1 = code1;
    slot->code2 = code2;
    slot->value = value_double;

    bool shouldSchedule = false;
    if (!g_vl_rt_drain_scheduled) {
        g_vl_rt_drain_scheduled = true;
        shouldSchedule = true;
    }
    os_unfair_lock_unlock(&g_vl_rt_lock);

    if (shouldSchedule) {
        dispatch_async(vl_rt_drain_queue(), ^{
            vl_drain_rt_ring();
        });
    }
}

/// Pre-format classifier inspecting static format strings from moonlight-common-c BEFORE calling vsnprintf.
/// Returns:
///   >= 0: known level determined directly from format string (enables zero-format drop when disabled!)
///   -1  : unknown format; must format and inspect conservatively so important errors are never dropped.
static int32_t vl_preclassify_moonlight_format(const char *fmt) {
    if (!fmt || fmt[0] == '\0') {
        return VL_LOG_LEVEL_DEBUG;
    }
    // High-frequency verbose packet/jitter/FEC chatter in moonlight-common-c -> DEBUG (skip vsnprintf when OFF!)
    if (strstr(fmt, "Duplicate packet") != NULL ||
        strstr(fmt, "Out of order") != NULL ||
        strstr(fmt, "Discarding") != NULL ||
        strstr(fmt, "Received OOS") != NULL ||
        strstr(fmt, "FEC ") != NULL ||
        strstr(fmt, "Packet ") != NULL ||
        strstr(fmt, "Ping ") != NULL) {
        return VL_LOG_LEVEL_DEBUG;
    }
    if (strstr(fmt, "Failed") != NULL ||
        strstr(fmt, "failed") != NULL ||
        strstr(fmt, "Terminating") != NULL ||
        strstr(fmt, "error") != NULL ||
        strstr(fmt, "Error") != NULL) {
        return VL_LOG_LEVEL_WARN;
    }
    if (strstr(fmt, "RTSP") != NULL ||
        strstr(fmt, "handshake") != NULL ||
        strstr(fmt, "Video stream") != NULL ||
        strstr(fmt, "Audio stream") != NULL ||
        strstr(fmt, "Control stream") != NULL ||
        strstr(fmt, "IDR") != NULL) {
        return VL_LOG_LEVEL_INFO;
    }
    return -1;
}

static int32_t vl_classify_moonlight_c_level(const char *msg) {
    if (!msg || msg[0] == '\0') {
        return VL_LOG_LEVEL_DEBUG;
    }
    if (strstr(msg, "Failed") != NULL ||
        strstr(msg, "failed") != NULL ||
        strstr(msg, "Terminating") != NULL) {
        return VL_LOG_LEVEL_WARN;
    }
    if (strstr(msg, "RTSP") != NULL ||
        strstr(msg, "handshake") != NULL ||
        strstr(msg, "IDR") != NULL ||
        strstr(msg, "Video stream") != NULL ||
        strstr(msg, "Audio stream") != NULL ||
        strstr(msg, "Control stream") != NULL) {
        return VL_LOG_LEVEL_INFO;
    }
    return VL_LOG_LEVEL_DEBUG;
}

void vl_log_moonlight_c_vprintf(const char * _Nonnull format, va_list args) {
    if (!format) {
        return;
    }
    // 1. Pre-format gate for known format strings: skip vsnprintf completely when disabled!
    int32_t preLevel = vl_preclassify_moonlight_format(format);
    if (preLevel >= 0 && preLevel < atomic_load_explicit(&g_vl_fast_min_level, memory_order_relaxed)) {
        return;
    }

    // 2. Bounded stack formatting without touching stderr synchronously.
    char stackBuf[512];
    va_list argsCopy;
    va_copy(argsCopy, args);
    int written = vsnprintf(stackBuf, sizeof(stackBuf), format, argsCopy);
    va_end(argsCopy);
    if (written <= 0) {
        return;
    }
    size_t len = strlen(stackBuf);
    while (len > 0 && (stackBuf[len - 1] == '\n' || stackBuf[len - 1] == '\r')) {
        stackBuf[--len] = '\0';
    }
    if (len == 0) {
        return;
    }

    int32_t mappedLevel = (preLevel >= 0) ? preLevel : vl_classify_moonlight_c_level(stackBuf);
    if (mappedLevel < atomic_load_explicit(&g_vl_fast_min_level, memory_order_relaxed)) {
        return;
    }
    // Rate-limit repetitive unclassified DEBUG chatter from moonlight-common-c using format pointer as key
    if (mappedLevel <= VL_LOG_LEVEL_DEBUG) {
        if (!vl_check_native_rate_limit("network.protocol", format, 0.25)) {
            return;
        }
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

NS_ASSUME_NONNULL_BEGIN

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
    if (level < atomic_load_explicit(&g_vl_fast_min_level, memory_order_relaxed)) {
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
    if (level < atomic_load_explicit(&g_vl_fast_min_level, memory_order_relaxed)) {
        return;
    }
    va_list args;
    va_start(args, format);
    vl_log_objc_vformat(level, category, event, rateLimitKey, minIntervalSeconds, sourceFile, sourceLine, format, args);
    va_end(args);
}

NS_ASSUME_NONNULL_END
