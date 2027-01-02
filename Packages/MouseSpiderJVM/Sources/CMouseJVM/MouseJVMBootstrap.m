#include "MouseJVMBootstrap.h"

#include <dlfcn.h>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#import <jni.h>

static JavaVM *g_vm = NULL;
static JNIEnv *g_env = NULL;
static bool g_started = false;

// Dedicated large-stack thread that hosts the Zero VM for its whole lifetime.
// Zero interprets bytecode on the native C stack, so attaching from default 512 KB
// worker threads (or running JNI_CreateJavaVM on them) exhausts the native stack
// during System.<clinit>. A 32 MB pthread plus -Xss16m avoids native stack overflow.
static pthread_t g_jvm_thread;
static bool g_thread_created = false;
static pthread_mutex_t g_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t g_cond = PTHREAD_COND_INITIALIZER;
static struct Job *g_queue_head = NULL;
static struct Job *g_queue_tail = NULL;

// The pinned STATIC_BUILD JVM calls dlopen(NULL, RTLD_FIRST) for its native libraries.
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
        // Return the global symbol scope so os::dll_lookup can find statically linked JNI
        // symbols (Java_java_lang_System_registerNatives etc.) via -export_dynamic.
        return realLoader(NULL, RTLD_DEFAULT);
    }
    return realLoader(path, mode);
}

enum JobKind { JOB_INIT = 0, JOB_CALL_STRING = 1 };

struct Job {
    enum JobKind kind;
    char runtime_dir[2048];
    char class_path[2048];
    char class_name[256];
    char method_name[128];
    char signature[128];
    char *arg0;
    char *arg1;
    int done;
    int result_int;
    char *result_str;
    struct Job *next;
};

static JNIEnv *attached_env(void) {
    if (!g_started || !g_vm) return NULL;
    return g_env;
}

static char *do_call_static_string(JNIEnv *env, const char *class_name, const char *method_name,
                                   const char *signature, const char *arg0, const char *arg1) {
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
            (*env)->ExceptionDescribe(env);
            (*env)->ExceptionClear(env);
        }
        (*env)->DeleteLocalRef(env, cls);
        return NULL;
    }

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

static void mouse_reg_trace_handler(int sig, siginfo_t *info, void *ctx) {
    ucontext_t *uc = (ucontext_t *)ctx;
    char buf[1024];
    int n = snprintf(buf, sizeof(buf), "MouseJVM-REG sig=%d si_addr=%p pc=%p\n", sig,
                     info ? info->si_addr : 0, (void *)(uintptr_t)__darwin_arm_thread_state64_get_pc(uc->uc_mcontext->__ss));
    write(2, buf, n);
    for (int i = 0; i < 28; i += 4) {
        n = snprintf(buf, sizeof(buf), "  x%d=%p x%d=%p x%d=%p x%d=%p\n", i,
                     (void *)(uintptr_t)uc->uc_mcontext->__ss.__x[i],
                     (void *)(uintptr_t)uc->uc_mcontext->__ss.__x[i + 1],
                     (void *)(uintptr_t)uc->uc_mcontext->__ss.__x[i + 2],
                     (void *)(uintptr_t)uc->uc_mcontext->__ss.__x[i + 3]);
        write(2, buf, n);
    }
    n = snprintf(buf, sizeof(buf), "  x28=%p fp=%p lr=%p sp=%p\n",
                 (void *)(uintptr_t)uc->uc_mcontext->__ss.__x[28],
                 (void *)(uintptr_t)uc->uc_mcontext->__ss.__fp,
                 (void *)(uintptr_t)uc->uc_mcontext->__ss.__lr,
                 (void *)(uintptr_t)uc->uc_mcontext->__ss.__sp);
    write(2, buf, n);
    uintptr_t pc = (uintptr_t)__darwin_arm_thread_state64_get_pc(uc->uc_mcontext->__ss);
    uintptr_t lr = (uintptr_t)uc->uc_mcontext->__ss.__lr;
    for (int idx = 0; idx < 32; idx++) {
        uintptr_t addr = uc->uc_mcontext->__ss.__x[idx < 29 ? idx : idx];
        if (idx == 29) addr = (uintptr_t)uc->uc_mcontext->__ss.__lr;
        if (idx == 30) addr = pc;
        if (idx == 31) continue;
        Dl_info dli;
        if (dladdr((void *)addr, &dli) && dli.dli_sname && (addr & 0x3) == 0) {
            unsigned long off = addr - (unsigned long)dli.dli_saddr;
            if (off < 0x40000) {
                n = snprintf(buf, sizeof(buf), "  reg[%d] symbol=%s + 0x%lx\n", idx, dli.dli_sname, off);
                write(2, buf, n);
            }
        }
    }
    // Hex dump 64 bytes before PC so we can disassemble the exact faulting instruction locally.
    uint32_t *ins = (uint32_t *)pc;
    char hexline[256];
    for (int k = -8; k < 4; k++) {
        n = snprintf(hexline, sizeof(hexline), "%08x ", ins[k]);
        write(2, hexline, n);
    }
    write(2, "
", 1);
    // Also dump first 64 bytes of memory at x0 (which is 0x11... pointer)
    uintptr_t x0 = (uintptr_t)uc->uc_mcontext->__ss.__x[0];
    n = snprintf(buf, sizeof(buf), "x0_mem:");
    write(2, buf, n);
    for (int k = 0; k < 16; k++) {
        uint64_t v = *(uint64_t *)(x0 + k * 8);
        n = snprintf(hexline, sizeof(hexline), " %p", (void *)(uintptr_t)v);
        write(2, hexline, n);
    }
    write(2, "
", 1);
    signal(sig, SIG_DFL);
    raise(sig);
}

static void *jvm_host_thread_main(void *unused) {
    (void)unused;
    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_sigaction = mouse_reg_trace_handler;
    sa.sa_flags = SA_SIGINFO;
    sigaction(SIGSEGV, &sa, NULL);
    sigaction(SIGBUS, &sa, NULL);
    pthread_mutex_lock(&g_lock);
    while (g_queue_head == NULL) {
        pthread_cond_wait(&g_cond, &g_lock);
    }
    struct Job *first = g_queue_head;
    g_queue_head = g_queue_head->next;
    if (g_queue_head == NULL) g_queue_tail = NULL;
    pthread_mutex_unlock(&g_lock);

    setenv("JAVA_HOME", first->runtime_dir, 1);
    char homeOpt[2048];
    char cpOpt[2048];
    snprintf(homeOpt, sizeof(homeOpt), "-Djava.home=%s", first->runtime_dir);
    snprintf(cpOpt, sizeof(cpOpt), "-Djava.class.path=%s", first->class_path);

    char *argStrings[14];
    int count = 0;
    argStrings[count++] = strdup(homeOpt);
    argStrings[count++] = strdup(cpOpt);
    argStrings[count++] = strdup("-Duser.dir=/tmp");
    argStrings[count++] = strdup("-Djava.awt.headless=true");
    argStrings[count++] = strdup("-Dfile.encoding=UTF-8");
    argStrings[count++] = strdup("-Xmx256m");
    argStrings[count++] = strdup("-Xss16m");
    argStrings[count++] = strdup("-Xint");
    argStrings[count++] = strdup("-XX:-UseCompressedClassPointers");
    argStrings[count++] = strdup("-XX:-UseCompactObjectHeaders");
    JavaVMOption options[14];
    memset(options, 0, sizeof(options));
    for (int i = 0; i < count; i++) options[i].optionString = argStrings[i];

    JavaVMInitArgs settings;
    memset(&settings, 0, sizeof(settings));
    settings.version = JNI_VERSION_1_8;
    settings.nOptions = count;
    settings.options = options;
    settings.ignoreUnrecognized = JNI_FALSE;

    jint result = JNI_CreateJavaVM(&g_vm, (void **)&g_env, &settings);
    for (int i = 0; i < count; i++) free(argStrings[i]);
    if (result != JNI_OK) {
        g_vm = NULL;
        first->result_int = result;
    } else {
        g_started = true;
        first->result_int = JNI_OK;
        fprintf(stderr, "MouseJVM: Zero VM started on dedicated 32 MB stack thread.\n");
    }

    pthread_mutex_lock(&g_lock);
    first->done = 1;
    pthread_cond_broadcast(&g_cond);
    pthread_mutex_unlock(&g_lock);

    while (true) {
        pthread_mutex_lock(&g_lock);
        while (g_queue_head == NULL) {
            pthread_cond_wait(&g_cond, &g_lock);
        }
        struct Job *job = g_queue_head;
        g_queue_head = g_queue_head->next;
        if (g_queue_head == NULL) g_queue_tail = NULL;
        pthread_mutex_unlock(&g_lock);

        if (job->kind == JOB_CALL_STRING) {
            job->result_str = do_call_static_string(g_env, job->class_name, job->method_name,
                                                    job->signature, job->arg0, job->arg1);
        }

        pthread_mutex_lock(&g_lock);
        job->done = 1;
        pthread_cond_broadcast(&g_cond);
        pthread_mutex_unlock(&g_lock);
    }
    return NULL;
}

static void submit_job_and_wait(struct Job *job) {
    pthread_mutex_lock(&g_lock);
    job->next = NULL;
    if (g_queue_tail) {
        g_queue_tail->next = job;
        g_queue_tail = job;
    } else {
        g_queue_head = job;
        g_queue_tail = job;
    }
    pthread_cond_signal(&g_cond);
    while (!job->done) {
        pthread_cond_wait(&g_cond, &g_lock);
    }
    pthread_mutex_unlock(&g_lock);
}

int mouse_jvm_start(const char *runtime_dir, const char *class_path, char *error_out, int error_out_size) {
    if (g_started) {
        return JNI_OK;
    }
    struct Job job;
    memset(&job, 0, sizeof(job));
    job.kind = JOB_INIT;
    snprintf(job.runtime_dir, sizeof(job.runtime_dir), "%s", runtime_dir);
    snprintf(job.class_path, sizeof(job.class_path), "%s", class_path);

    pthread_mutex_lock(&g_lock);
    if (!g_thread_created) {
        pthread_attr_t attr;
        pthread_attr_init(&attr);
        pthread_attr_setstacksize(&attr, 32UL * 1024UL * 1024UL);
        int rc = pthread_create(&g_jvm_thread, &attr, jvm_host_thread_main, NULL);
        pthread_attr_destroy(&attr);
        if (rc != 0) {
            pthread_mutex_unlock(&g_lock);
            if (error_out && error_out_size > 0) {
                snprintf(error_out, error_out_size, "pthread_create failed with %d", rc);
            }
            return rc;
        }
        g_thread_created = true;
    }
    pthread_mutex_unlock(&g_lock);

    submit_job_and_wait(&job);
    if (job.result_int != JNI_OK) {
        g_vm = NULL;
        if (error_out && error_out_size > 0) {
            snprintf(error_out, error_out_size, "JNI_CreateJavaVM failed with %d", job.result_int);
        }
        return job.result_int;
    }
    return JNI_OK;
}

bool mouse_jvm_is_running(void) {
    return g_started;
}

char *mouse_jvm_call_static_string(const char *class_name, const char *method_name, const char *signature, const char *arg0, const char *arg1) {
    if (!g_started || !g_env) return NULL;
    struct Job job;
    memset(&job, 0, sizeof(job));
    job.kind = JOB_CALL_STRING;
    snprintf(job.class_name, sizeof(job.class_name), "%s", class_name);
    snprintf(job.method_name, sizeof(job.method_name), "%s", method_name);
    snprintf(job.signature, sizeof(job.signature), "%s", signature);
    job.arg0 = (char *)arg0;
    job.arg1 = (char *)arg1;
    submit_job_and_wait(&job);
    return job.result_str;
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
