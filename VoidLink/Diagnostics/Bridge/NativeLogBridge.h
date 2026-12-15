//
//  NativeLogBridge.h
//  VoidLink
//
//  Platform-independent C ABI & Objective-C bridge for the unified VoidLink logging system.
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

/// Ultra-fast check evaluated BEFORE string formatting or diagnostic argument computation.
/// When detailed diagnostics are off (floor == INFO), TRACE/DEBUG return false via a single atomic load.
bool vl_log_is_enabled(int32_t level, const char * _Nullable category);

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

/// Moonlight Common C logMessage callback adapter (non-blocking, conservative level mapping, redacted).
void vl_log_moonlight_c_vprintf(const char * _Nonnull format, va_list args);

#ifdef __cplusplus
}
#endif

#ifdef __OBJC__
#import <Foundation/Foundation.h>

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
#endif

#endif /* VoidLink_NativeLogBridge_h */
