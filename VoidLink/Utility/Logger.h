//
//  Logger.h
//  Moonlight
//
//  Created by Diego Waxemberg on 2/10/15.
//  Copyright (c) 2015 Moonlight Stream. All rights reserved.
//
//  Modified in unofficial fork (suhli/VoidLink-previously-moonlight-zwm) on 2026-12-15:
//  replace Release-stripped NSLog wrapper with unified runtime-configurable diagnostics logger,
//  pre-format rate limiting, and non-consuming VLLogOnce/LogOnce semantics.
//  Licensed under GPL-3.0 (see LICENSE.txt).
//

#ifndef Limelight_Logger_h
#define Limelight_Logger_h

#import <dispatch/dispatch.h>
#import <stdarg.h>
#import "../Diagnostics/Bridge/NativeLogBridge.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef enum {
    LOG_T = VL_LOG_LEVEL_TRACE,
    LOG_D = VL_LOG_LEVEL_DEBUG,
    LOG_I = VL_LOG_LEVEL_INFO,
    LOG_W = VL_LOG_LEVEL_WARN,
    LOG_E = VL_LOG_LEVEL_ERROR
} LogLevel;

#define PRFX_TRACE @"<TRACE>"
#define PRFX_DEBUG @"<DEBUG>"
#define PRFX_INFO  @"<INFO>"
#define PRFX_WARN  @"<WARN>"
#define PRFX_ERROR @"<ERROR>"

const char * _Nonnull vl_category_for_source_file(const char * _Nullable filePath);
void LogTag(LogLevel level, NSString * _Nullable tag, NSString * _Nonnull fmt, ...) NS_FORMAT_FUNCTION(3, 4);

#ifdef __cplusplus
}
#endif

#define CONCAT(a,b)   CONCAT2(a,b)
#define CONCAT2(a,b)  a##b

// Runtime-gated structured logging macros (active in both Debug and Release; zero formatting when disabled).
#define VLLog(level, catCStr, evtNSString, fmt, ...)                                                        \
  do {                                                                                                      \
    if (__builtin_expect(vl_log_is_enabled((int32_t)(level), (catCStr)), 0)) {                              \
      vl_log_objc_format((int32_t)(level), @(catCStr), (evtNSString), nil, 0.0,                             \
                         __FILE__, __LINE__, (fmt), ##__VA_ARGS__);                                         \
    }                                                                                                       \
  } while (0)

// Pre-format rate-limited macro: evaluates level, category, AND rate-limit window BEFORE formatting arguments!
#define VLLogRateLimited(level, catCStr, evtNSString, rateKeyNSString, minIntervalSec, fmt, ...)            \
  do {                                                                                                      \
    if (__builtin_expect(vl_log_should_emit_rate_limited((int32_t)(level), (catCStr),                       \
                         [(rateKeyNSString) UTF8String], (minIntervalSec)), 0)) {                           \
      vl_log_objc_format((int32_t)(level), @(catCStr), (evtNSString), nil, 0.0,                             \
                         __FILE__, __LINE__, (fmt), ##__VA_ARGS__);                                         \
    }                                                                                                       \
  } while (0)

// Non-consuming VLLogOnce: only consumes the once token when the target level+category is actually enabled!
#define VLLogOnce(level, catCStr, evtNSString, fmt, ...)                                                    \
  do {                                                                                                      \
    if (__builtin_expect(vl_log_is_enabled((int32_t)(level), (catCStr)), 0)) {                              \
      static dispatch_once_t CONCAT(_vlOnceToken_, __LINE__);                                               \
      dispatch_once(&CONCAT(_vlOnceToken_, __LINE__), ^{                                                    \
        vl_log_objc_format((int32_t)(level), @(catCStr), (evtNSString), nil, 0.0,                           \
                           __FILE__, __LINE__, (fmt), ##__VA_ARGS__);                                       \
      });                                                                                                   \
    }                                                                                                       \
  } while (0)

// Legacy Log() macro preserved for compatibility, routed to unified runtime-gated logger with cached file category.
#define Log(level, fmt, ...)                                                                                \
  do {                                                                                                      \
    static const char * _vlCachedCat = NULL;                                                                \
    if (__builtin_expect(_vlCachedCat == NULL, 0)) {                                                        \
      _vlCachedCat = vl_category_for_source_file(__FILE__);                                                 \
    }                                                                                                       \
    if (__builtin_expect(vl_log_is_enabled((int32_t)(level), _vlCachedCat), 0)) {                           \
      vl_log_objc_format((int32_t)(level), @(_vlCachedCat), @"legacy.log", nil, 0.0,                        \
                         __FILE__, __LINE__, (fmt), ##__VA_ARGS__);                                         \
    }                                                                                                       \
  } while (0)

// Non-consuming LogOnce(): level check runs BEFORE dispatch_once so toggling DEBUG later still emits it!
#define LogOnce(level, fmt, ...)                                                                            \
  do {                                                                                                      \
    static const char * _vlOnceCat = NULL;                                                                  \
    if (__builtin_expect(_vlOnceCat == NULL, 0)) {                                                          \
      _vlOnceCat = vl_category_for_source_file(__FILE__);                                                   \
    }                                                                                                       \
    if (__builtin_expect(vl_log_is_enabled((int32_t)(level), _vlOnceCat), 0)) {                             \
      static dispatch_once_t CONCAT(_onceToken_, __LINE__);                                                 \
      dispatch_once(&CONCAT(_onceToken_, __LINE__), ^{                                                      \
        vl_log_objc_format((int32_t)(level), @(_vlOnceCat), @"legacy.log_once", nil, 0.0,                   \
                           __FILE__, __LINE__, (fmt), ##__VA_ARGS__);                                       \
      });                                                                                                   \
    }                                                                                                       \
  } while (0)

// FrameQueue log helpers: routed to media.video.pacing TRACE with pre-format rate-limit guard
// so FQLogPrefix() is NEVER called when TRACE is off OR within the rate-limit window!
static inline NSString * _Nonnull FQQoSString(qos_class_t qos) {
    switch (qos) {
        case QOS_CLASS_USER_INTERACTIVE: return @"UI-25";
        case QOS_CLASS_USER_INITIATED:   return @"IN-19";
        case QOS_CLASS_DEFAULT:          return @"DF-15";
        case QOS_CLASS_UTILITY:          return @"UT-11";
        case QOS_CLASS_BACKGROUND:       return @"BG-09";
        default:                         return [NSString stringWithFormat:@"??-%d", qos];
    }
}

static inline NSString * _Nonnull FQLogPrefix(void) {
    CFTimeInterval now = CACurrentMediaTime();
    NSString *qos = FQQoSString(qos_class_self());
    return [NSString stringWithFormat:@"[%.3f] [%@]", now, qos];
}

#define FQLog(level, fmt, ...)                                                                              \
  do {                                                                                                      \
    if (__builtin_expect(vl_log_should_emit_rate_limited(VL_LOG_LEVEL_TRACE, "media.video.pacing",          \
                         "fq.trace", 0.05), 0)) {                                                           \
      vl_log_objc_format(VL_LOG_LEVEL_TRACE, @"media.video.pacing", @"frame_queue.trace",                   \
                         nil, 0.0, __FILE__, __LINE__, @"%@ " fmt, FQLogPrefix(), ##__VA_ARGS__);           \
    }                                                                                                       \
  } while (0)

#endif
