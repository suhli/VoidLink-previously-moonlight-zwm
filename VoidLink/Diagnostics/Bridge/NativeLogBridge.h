//
//  NativeLogBridge.h
//  VoidLink
//
//  Platform-independent C ABI & Objective-C bridge for the unified VoidLink logging system.
//  Includes pre-format rate-limit gating and a non-blocking real-time numeric submission path.
//  Designed for C, C++, Objective-C, Moonlight Common C callbacks, and future Rust Core FFI.
//  Licensed under GPL-3.0 (see LICENSE.txt).
//

#ifndef VoidLink_NativeLogBridge_h
#define VoidLink_NativeLogBridge_h

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdarg.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum {
    VL_LOG_LEVEL_TRACE = 0,
    VL_LOG_LEVEL_DEBUG = 1,
    VL_LOG_LEVEL_INFO  = 2,
    VL_LOG_LEVEL_WARN  = 3,
    VL_LOG_LEVEL_ERROR = 4
} VLLogLevelC;

/// Updates the lock-free atomic minimum active level floor (called by Swift LogConfigurationStore).
void vl_log_set_fast_min_level(int32_t min_level);

/// Fast check evaluated BEFORE string formatting or diagnostic argument computation.
bool vl_log_is_enabled(int32_t level, const char * _Nullable category);

/// Combined level + category + bounded rate-limit gate evaluated BEFORE formatting arguments!
/// Returns true only if the event is enabled AND passes the per-(category,key) rate-limit window.
bool vl_log_should_emit_rate_limited(
    int32_t level,
    const char * _Nullable category,
    const char * _Nullable rate_limit_key,
    double min_interval_seconds
);

/// Pure C / C++ / future Rust Core FFI entry point (UTF-8 strings, optional JSON fields string).
void vl_log_emit_c(
    int32_t level,
    const char * _Nonnull category,
    const char * _Nonnull event,
    const char * _Nonnull message,
    const char * _Nullable json_fields,
    const char * _Nullable operation_id,
    const char * _Nullable source_file,
    int32_t source_line
);

/// Rate-limited pure C entry point for hot paths.
void vl_log_emit_c_rate_limited(
    int32_t level,
    const char * _Nonnull category,
    const char * _Nonnull event,
    const char * _Nonnull message,
    const char * _Nullable rate_limit_key,
    double min_interval_seconds,
    const char * _Nullable source_file,
    int32_t source_line
);

/// Strict real-time thread numeric diagnostic submission (no formatting, try-lock only, never blocks).
void vl_log_emit_rt_numeric(
    int32_t level,
    const char * _Nonnull category,
    const char * _Nonnull event,
    int64_t code1,
    int64_t code2,
    double value_double
);

/// Moonlight Common C logMessage callback adapter (pre-format filter where possible, non-blocking, rate-limited).
void vl_log_moonlight_c_vprintf(const char * _Nonnull format, va_list args);

#ifdef __cplusplus
}
#endif

#ifdef __OBJC__
#import <Foundation/Foundation.h>

#ifdef __cplusplus
extern "C" {
#endif

NS_ASSUME_NONNULL_BEGIN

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
) NS_FORMAT_FUNCTION(8, 9);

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
);

NS_ASSUME_NONNULL_END

#ifdef __cplusplus
}
#endif
#endif

#endif /* VoidLink_NativeLogBridge_h */
