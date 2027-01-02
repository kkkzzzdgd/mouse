#include "MouseJVMBootstrap.h"

#include <dlfcn.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#import <jni.h>

static JavaVM *g_vm = NULL;
static bool g_started = false;

// The pinned STATIC_BUILD JVM calls dlopen(NULL, RTLD_FIRST) for its native libraries.
// In a SwiftPM bundle host that resolves to the test runner executable rather than this image.
// Bind only this image's static references to a hidden wrapper (same trick as the reference probe).
__attribute__((visibility("hidden")))
void *mouse_embedded_dlopen(const char *path, int mode) __asm__("_dlopen");

typedef void *(*MouseRealLoader)(const char *, int);

void *mouse_embedded_dlopen(const char *path, int mode) {
    static MouseRealLoader realLoader = NULL;
    if (!realLoader) {
        realLoader = (MouseRealLoader)dlsym(RTLD_DEFAULT, "dlopen");
    }
    if (!realLoader) {
        return NULL;
    }
    if (path == NULL && (mode & RTLD_FIRST)) {
        Dl_info image = {0};
        if (!dladdr((const void *)&JNI_CreateJavaVM, &image) || !image.dli_fname) {
            return NULL;
        }
        return realLoader(image.dli_fname, mode | RTLD_NOLOAD);
    }
    return realLoader(path, mode);
}

#include <execinfo.h>

static void mouse_crash_trace_handler(int sig, siginfo_t *info, void *ctx) {
    (void)ctx;
    char line[256];
    int n = snprintf(line, sizeof(line), "MouseJVM-CRASH signal=%d si_addr=%p\n", sig, info ? info->si_addr : NULL);
    write(2, line, n);
    void *frames[64];
    int count = backtrace(frames, 64);
    for (int i = 0; i < count; i++) {
        Dl_info dli;
        if (dladdr(frames[i], &dli) && dli.dli_sname) {
            unsigned long off = (unsigned long)frames[i] - (unsigned long)dli.dli_saddr;
            n = snprintf(line, sizeof(line), "  #%d %s + 0x%lx (%s)\n", i, dli.dli_sname, off, dli.dli_fname ? dli.dli_fname : "?");
        } else {
            Dl_info img;
            dladdr(frames[i], &img);
            n = snprintf(line, sizeof(line), "  #%d %p (unknown)\n", i, frames[i]);
            (void)img;
        }
        write(2, line, n);
    }
    signal(sig, SIG_DFL);
    raise(sig);
}

static void install_mouse_crash_trace(void) {
    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_sigaction = mouse_crash_trace_handler;
    sa.sa_flags = SA_SIGINFO;
    sigaction(SIGSEGV, &sa, NULL);
    sigaction(SIGBUS, &sa, NULL);
}

int mouse_jvm_start(const char *runtime_dir, const char *class_path, char *error_out, int error_out_size) {
    if (g_started) {
        return JNI_OK;
    }
    fprintf(stderr, "MouseJVM-SYMS JNI_CreateJavaVM=%p regSystem=%p regLoader=%p JVM_CurrentTimeMillis=%p\n",
            (void *)&JNI_CreateJavaVM,
            dlsym(RTLD_DEFAULT, "Java_java_lang_System_registerNatives"),
            dlsym(RTLD_DEFAULT, "Java_java_lang_ClassLoader_registerNatives"),
            dlsym(RTLD_DEFAULT, "JVM_CurrentTimeMillis"));
    install_mouse_crash_trace();
    setenv("JAVA_HOME", runtime_dir, 1);

    char homeOpt[2048];
    char cpOpt[2048];
    snprintf(homeOpt, sizeof(homeOpt), "-Djava.home=%s", runtime_dir);
    snprintf(cpOpt, sizeof(cpOpt), "-Djava.class.path=%s", class_path);

    char *argStrings[12];
    int count = 0;
    argStrings[count++] = strdup(homeOpt);
    argStrings[count++] = strdup(cpOpt);
    argStrings[count++] = strdup("-Duser.dir=/tmp");
    argStrings[count++] = strdup("-Djava.awt.headless=true");
    argStrings[count++] = strdup("-Dfile.encoding=UTF-8");
    argStrings[count++] = strdup("-Xmx256m");
    argStrings[count++] = strdup("-XX:CompressedClassSpaceSize=128m");
    argStrings[count++] = strdup("-Xint");
    if (getenv("MOUSE_JVM_VERBOSE") != NULL) {
        argStrings[count++] = strdup("-verbose:jni");
        argStrings[count++] = strdup("-verbose:class");
    }

    JavaVMOption options[12];
    memset(options, 0, sizeof(options));
    for (int i = 0; i < count; i++) {
        options[i].optionString = argStrings[i];
    }

    JavaVMInitArgs settings;
    memset(&settings, 0, sizeof(settings));
    settings.version = JNI_VERSION_1_8;
    settings.nOptions = count;
    settings.options = options;
    settings.ignoreUnrecognized = JNI_FALSE;

    JNIEnv *env = NULL;
    jint result = JNI_CreateJavaVM(&g_vm, (void **)&env, &settings);
    for (int i = 0; i < count; i++) {
        free(argStrings[i]);
    }
    if (result != JNI_OK) {
        if (error_out && error_out_size > 0) {
            snprintf(error_out, error_out_size, "JNI_CreateJavaVM failed with %d", result);
        }
        g_vm = NULL;
        return result;
    }
    g_started = true;
    return JNI_OK;
}

bool mouse_jvm_is_running(void) {
    return g_started;
}

static JNIEnv *attached_env(void) {
    if (!g_started || !g_vm) {
        return NULL;
    }
    JNIEnv *env = NULL;
    if ((*g_vm)->GetEnv(g_vm, (void **)&env, JNI_VERSION_1_8) != JNI_OK) {
        if ((*g_vm)->AttachCurrentThread(g_vm, (void **)&env, NULL) != JNI_OK) {
            return NULL;
        }
    }
    return env;
}

char *mouse_jvm_call_static_string(const char *class_name, const char *method_name, const char *signature, const char *arg0, const char *arg1) {
    JNIEnv *env = attached_env();
    if (!env) {
        return NULL;
    }
    jclass cls = (*env)->FindClass(env, class_name);
    if (!cls) {
        if ((*env)->ExceptionCheck(env)) {
            (*env)->ExceptionDescribe(env);
            (*env)->ExceptionClear(env);
        }
        return NULL;
    }
    jmethodID mid = (*env)->GetStaticMethodID(env, cls, method_name, signature);
    if (!mid) {
        if ((*env)->ExceptionCheck(env)) {
            (*env)->ExceptionClear(env);
        }
        (*env)->DeleteLocalRef(env, cls);
        return NULL;
    }

    // Count Java String reference parameters from the JNI method descriptor (e.g. "(Ljava/lang/String;I)V").
    int argCount = 0;
    if (signature && signature[0] == '(') {
        const char *p = signature + 1;
        while (*p && *p != ')') {
            if (*p == 'L') {
                const char *semi = strchr(p, ';');
                if (!semi) break;
                p = semi + 1;
            } else {
                while (*p == '[') p++;
                if (*p) p++;
            }
            argCount++;
            if (argCount >= 2) break;
        }
    }
    jvalue values[2];
    memset(values, 0, sizeof(values));
    jstring s0 = arg0 ? (*env)->NewStringUTF(env, arg0) : NULL;
    jstring s1 = arg1 ? (*env)->NewStringUTF(env, arg1) : NULL;
    if (argCount >= 1) values[0].l = s0;
    if (argCount >= 2) values[1].l = s1;

    jstring result = (jstring)(*env)->CallStaticObjectMethodA(env, cls, mid, values);
    char *copy = NULL;
    if (!(*env)->ExceptionCheck(env) && result) {
        const char *utf = (*env)->GetStringUTFChars(env, result, NULL);
        if (utf) {
            copy = strdup(utf);
            (*env)->ReleaseStringUTFChars(env, result, utf);
        }
    } else if ((*env)->ExceptionCheck(env)) {
        fprintf(stderr, "MouseJVM: Java exception in %s.%s\n", class_name, method_name);
        (*env)->ExceptionDescribe(env);
        (*env)->ExceptionClear(env);
    }
    if (s0) (*env)->DeleteLocalRef(env, s0);
    if (s1) (*env)->DeleteLocalRef(env, s1);
    if (result) (*env)->DeleteLocalRef(env, result);
    (*env)->DeleteLocalRef(env, cls);
    return copy;
}

int64_t mouse_jvm_call_static_long(const char *class_name, const char *method_name) {
    JNIEnv *env = attached_env();
    if (!env) return -1;
    jclass cls = (*env)->FindClass(env, class_name);
    if (!cls) {
        if ((*env)->ExceptionCheck(env)) (*env)->ExceptionClear(env);
        return -1;
    }
    jmethodID mid = (*env)->GetStaticMethodID(env, cls, method_name, "()J");
    if (!mid) {
        if ((*env)->ExceptionCheck(env)) (*env)->ExceptionClear(env);
        (*env)->DeleteLocalRef(env, cls);
        return -1;
    }
    jlong value = (*env)->CallStaticLongMethod(env, cls, mid);
    if ((*env)->ExceptionCheck(env)) {
        (*env)->ExceptionClear(env);
        value = -1;
    }
    (*env)->DeleteLocalRef(env, cls);
    return (int64_t)value;
}

void mouse_jvm_free(char *pointer) {
    free(pointer);
}
