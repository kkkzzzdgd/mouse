#ifndef CMOUSE_JVM_BOOTSTRAP_H
#define CMOUSE_JVM_BOOTSTRAP_H

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Starts the embedded OpenJDK Zero VM once per process.
/// `runtime_dir` must point to the jlink image directory (containing lib/modules).
/// `class_path` is the `java.class.path` value (JAR file(s)).
/// `thread_count` sets MaxHeapFreeRatio / Xmx defaults.
/// Returns 0 on success, or a non-zero JNI error code. On failure `error_out` receives a message.
int mouse_jvm_start(const char *runtime_dir, const char *class_path, char *error_out, int error_out_size);

/// Whether JNI_CreateJavaVM already succeeded.
bool mouse_jvm_is_running(void);

/// Calls a static Java method returning String on a class.
/// `signature` is a JNI signature like `(Ljava/lang/String;)Ljava/lang/String;` or `()Ljava/lang/String;`.
/// `arg0` and `arg1` are UTF-8 strings or NULL when unused. Returns a malloc'd UTF-8 string (caller frees with `mouse_jvm_free`).
char *mouse_jvm_call_static_string(const char *class_name, const char *method_name, const char *signature, const char *arg0, const char *arg1);

/// Calls a static Java method returning long (`()J`) for benchmarks; returns -1 on failure.
int64_t mouse_jvm_call_static_long(const char *class_name, const char *method_name);

void mouse_jvm_free(char *pointer);

#ifdef __cplusplus
}
#endif

#endif
