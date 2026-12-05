// Process-level Concord bridge for MimoX: the :core process owns the native core,
// the descriptor moves exactly once to it, and Dart drives it over JSON-RPC.
#include <dlfcn.h>
#include <jni.h>
#include <pthread.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <android/log.h>

#define TAG "mimox-concord"
#define LOGW(...) __android_log_print(ANDROID_LOG_WARN, TAG, __VA_ARGS__)

typedef struct {
  void *context;
  bool (*protect)(void *, int32_t);
  int32_t (*resolve_uid)(void *, int32_t, const char *, const char *);
  size_t (*resolve_package)(void *, int32_t, uint8_t *, size_t);
  void (*release)(void *);
} ConcordPlatformHost;

static JavaVM *g_vm;
static void *g_lib;
static int32_t (*p_start)(void (*)(void *), void *);
static int32_t (*p_set_host)(const ConcordPlatformHost *);
static uint64_t (*p_adopt_fd)(int32_t);
static uint64_t (*p_open)(bool (*)(void *, const uint8_t *, size_t), void *, void (*)(void *));
static int32_t (*p_send)(uint64_t, const uint8_t *, size_t);
static void (*p_close)(uint64_t);
static bool g_started;

JNIEXPORT jint JNI_OnLoad(JavaVM *vm, void *reserved) {
  (void)reserved;
  g_vm = vm;
  return JNI_VERSION_1_6;
}

static JNIEnv *env_for_thread(void) {
  JNIEnv *env = NULL;
  if ((*g_vm)->GetEnv(g_vm, (void **)&env, JNI_VERSION_1_6) == JNI_OK) return env;
  if ((*g_vm)->AttachCurrentThreadAsDaemon(g_vm, &env, NULL) != JNI_OK) return NULL;
  return env;
}

static void on_thread_start(void *ctx) {
  (void)ctx;
  env_for_thread();
}

// The core retains each immutable context until release(), including in-flight
// callbacks. Never swap/delete a global reference underneath a core worker.
typedef struct {
  jobject service;
  jmethodID protect;
  jmethodID owner_uid;
  jmethodID package_for_uid;
} HostContext;

static bool clear_exception(JNIEnv *env) {
  if (!(*env)->ExceptionCheck(env)) return false;
  (*env)->ExceptionClear(env);
  return true;
}

static bool host_protect(void *ctx, int32_t fd) {
  HostContext *host = ctx;
  JNIEnv *env = env_for_thread();
  if (!env) return false;
  jboolean ok = (*env)->CallBooleanMethod(env, host->service, host->protect, (jint)fd);
  return !clear_exception(env) && ok == JNI_TRUE;
}

static int32_t host_resolve_uid(void *ctx, int32_t protocol, const char *source, const char *target) {
  HostContext *host = ctx;
  JNIEnv *env = env_for_thread();
  if (!env || !source || !target) return -1;
  jstring s = (*env)->NewStringUTF(env, source);
  if (clear_exception(env) || !s) return -1;
  jstring t = (*env)->NewStringUTF(env, target);
  if (clear_exception(env) || !t) {
    (*env)->DeleteLocalRef(env, s);
    return -1;
  }
  jint uid = (*env)->CallIntMethod(env, host->service, host->owner_uid, (jint)protocol, s, t);
  if (clear_exception(env)) uid = -1;
  (*env)->DeleteLocalRef(env, s);
  (*env)->DeleteLocalRef(env, t);
  return uid;
}

static size_t host_resolve_package(void *ctx, int32_t uid, uint8_t *buf, size_t cap) {
  HostContext *host = ctx;
  JNIEnv *env = env_for_thread();
  if (!env) return 0;
  jstring name = (jstring)(*env)->CallObjectMethod(env, host->service, host->package_for_uid, (jint)uid);
  if (clear_exception(env) || !name) return 0;
  // Android package identifiers are ASCII: modified UTF-8 is identical here.
  const char *bytes = (*env)->GetStringUTFChars(env, name, NULL);
  if (clear_exception(env) || !bytes) {
    (*env)->DeleteLocalRef(env, name);
    return 0;
  }
  size_t len = strlen(bytes);
  if (buf && len <= cap) memcpy(buf, bytes, len);
  (*env)->ReleaseStringUTFChars(env, name, bytes);
  (*env)->DeleteLocalRef(env, name);
  return len;
}

static void host_release(void *ctx) {
  HostContext *host = ctx;
  JNIEnv *env = env_for_thread();
  if (env) (*env)->DeleteGlobalRef(env, host->service);
  free(host);
}

static bool load(void) {
  if (g_lib) return true;
  g_lib = dlopen("libconcord.so", RTLD_NOW | RTLD_GLOBAL);
  if (!g_lib) {
    LOGW("libconcord.so not loadable: %s", dlerror());
    return false;
  }
  p_start = dlsym(g_lib, "concord_start");
  p_set_host = dlsym(g_lib, "concord_set_platform_host");
  p_adopt_fd = dlsym(g_lib, "concord_adopt_fd");
  p_open = dlsym(g_lib, "concord_open_callback");
  p_send = dlsym(g_lib, "concord_send");
  p_close = dlsym(g_lib, "concord_close");
  if (!p_start || !p_set_host || !p_adopt_fd || !p_open || !p_send || !p_close) {
    LOGW("libconcord.so is missing required C ABI symbols");
    dlclose(g_lib);
    g_lib = NULL;
    return false;
  }
  return true;
}

JNIEXPORT jboolean JNICALL Java_io_github_seweratian_mimox_core_ConcordNative_nativeStart(JNIEnv *env, jclass cls) {
  (void)env; (void)cls;
  if (g_started) return JNI_TRUE;
  if (!load() || p_start(on_thread_start, NULL) != 0) return JNI_FALSE;
  g_started = true;
  return JNI_TRUE;
}

JNIEXPORT jint JNICALL Java_io_github_seweratian_mimox_core_ConcordNative_nativeSetHost(JNIEnv *env, jclass cls, jobject service) {
  (void)cls;
  if (!g_started) return -1;
  if (!service) return p_set_host(NULL);
  HostContext *host = calloc(1, sizeof(*host));
  if (!host) return -1;
  jclass c = (*env)->GetObjectClass(env, service);
  if (c) {
    host->protect = (*env)->GetMethodID(env, c, "protect", "(I)Z");
    if (!(*env)->ExceptionCheck(env))
      host->owner_uid = (*env)->GetMethodID(env, c, "ownerUid", "(ILjava/lang/String;Ljava/lang/String;)I");
    if (!(*env)->ExceptionCheck(env))
      host->package_for_uid = (*env)->GetMethodID(env, c, "packageForUid", "(I)Ljava/lang/String;");
    (*env)->DeleteLocalRef(env, c);
  }
  if (clear_exception(env) || !host->protect || !host->owner_uid || !host->package_for_uid) {
    free(host);
    return -1;
  }
  host->service = (*env)->NewGlobalRef(env, service);
  if (clear_exception(env) || !host->service) {
    free(host);
    return -1;
  }
  const ConcordPlatformHost callbacks = {
    .context = host, .protect = host_protect, .resolve_uid = host_resolve_uid,
    .resolve_package = host_resolve_package, .release = host_release,
  };
  // The ABI releases host even when it returns failure.
  return p_set_host(&callbacks);
}

JNIEXPORT jlong JNICALL Java_io_github_seweratian_mimox_core_ConcordNative_nativeAdoptFd(JNIEnv *env, jclass cls, jint fd) {
  (void)env; (void)cls;
  if (!g_started) {
    if (fd >= 0) close(fd);
    return 0;
  }
  return (jlong)p_adopt_fd(fd);
}

// Caller and core each hold one reference. Timing out cannot free live callbacks.
typedef struct {
  pthread_mutex_t mutex;
  pthread_cond_t ready;
  unsigned refs;
  bool closed;
  char *reply;
} RpcContext;

static void rpc_release(void *ctx) {
  RpcContext *rpc = ctx;
  pthread_mutex_lock(&rpc->mutex);
  bool last = --rpc->refs == 0;
  pthread_mutex_unlock(&rpc->mutex);
  if (last) {
    free(rpc->reply);
    pthread_cond_destroy(&rpc->ready);
    pthread_mutex_destroy(&rpc->mutex);
    free(rpc);
  }
}

static bool rpc_deliver(void *ctx, const uint8_t *bytes, size_t len) {
  RpcContext *rpc = ctx;
  pthread_mutex_lock(&rpc->mutex);
  bool open = !rpc->closed;
  if (open && !rpc->reply) {
    if (len <= 256 * 1024) {
      rpc->reply = malloc(len + 1);
      if (rpc->reply) {
        memcpy(rpc->reply, bytes, len);
        rpc->reply[len] = 0;
      }
    }
    if (!rpc->reply) rpc->closed = true;
    pthread_cond_signal(&rpc->ready);
  }
  pthread_mutex_unlock(&rpc->mutex);
  return open;
}

static char *rpc_wait(RpcContext *rpc, const struct timespec *deadline) {
  pthread_mutex_lock(&rpc->mutex);
  while (!rpc->reply && !rpc->closed) {
    int rc = pthread_cond_timedwait(&rpc->ready, &rpc->mutex, deadline);
    if (rc != 0) break;
  }
  char *reply = rpc->reply;
  rpc->reply = NULL;
  if (!reply) rpc->closed = true;
  pthread_mutex_unlock(&rpc->mutex);
  return reply;
}

static jstring rpc_failure(JNIEnv *env, const char *message) {
  jclass cls = (*env)->FindClass(env, "java/lang/IllegalStateException");
  if (cls) {
    (*env)->ThrowNew(env, cls, message);
    (*env)->DeleteLocalRef(env, cls);
  }
  return NULL;
}

static jstring utf8_string(JNIEnv *env, const char *bytes) {
  jsize len = (jsize)strlen(bytes);
  jbyteArray utf8 = (*env)->NewByteArray(env, len);
  if (!utf8) return NULL;
  (*env)->SetByteArrayRegion(env, utf8, 0, len, (const jbyte *)bytes);
  if ((*env)->ExceptionCheck(env)) { (*env)->DeleteLocalRef(env, utf8); return NULL; }
  jclass string_class = (*env)->FindClass(env, "java/lang/String");
  jmethodID ctor = string_class ? (*env)->GetMethodID(env, string_class, "<init>", "([BLjava/lang/String;)V") : NULL;
  jstring charset = ctor ? (*env)->NewStringUTF(env, "UTF-8") : NULL;
  jstring result = (ctor && charset) ? (*env)->NewObject(env, string_class, ctor, utf8, charset) : NULL;
  if (charset) (*env)->DeleteLocalRef(env, charset);
  if (string_class) (*env)->DeleteLocalRef(env, string_class);
  (*env)->DeleteLocalRef(env, utf8);
  return result;
}

// Use Android's JSON parser rather than substring matching. Never dispatch a
// control operation before a successful protocol-1 handshake. Kotlin validates
// both exact ids and propagates the full structured errors afterward.
static bool hello_accepted(JNIEnv *env, const char *reply) {
  if ((*env)->PushLocalFrame(env, 12) != JNI_OK) return false;
  bool accepted = false;
  jclass cls = (*env)->FindClass(env, "org/json/JSONObject");
  if (!cls) goto done;
  jmethodID ctor = (*env)->GetMethodID(env, cls, "<init>", "(Ljava/lang/String;)V");
  if (!ctor) goto done;
  jmethodID opt_int = (*env)->GetMethodID(env, cls, "optInt", "(Ljava/lang/String;I)I");
  if (!opt_int) goto done;
  jmethodID opt_object = (*env)->GetMethodID(env, cls, "optJSONObject", "(Ljava/lang/String;)Lorg/json/JSONObject;");
  if (!opt_object) goto done;
  jstring text = utf8_string(env, reply);
  if (!text) goto done;
  jobject root = (*env)->NewObject(env, cls, ctor, text);
  if (!root || (*env)->ExceptionCheck(env)) goto done;
  jstring result_key = (*env)->NewStringUTF(env, "result");
  jstring id_key = (*env)->NewStringUTF(env, "id");
  jstring protocol_key = (*env)->NewStringUTF(env, "protocol");
  if (!result_key || !id_key || !protocol_key || (*env)->ExceptionCheck(env)) goto done;
  jobject result = (*env)->CallObjectMethod(env, root, opt_object, result_key);
  if (!result || (*env)->ExceptionCheck(env)) goto done;
  jint id = (*env)->CallIntMethod(env, root, opt_int, id_key, -1);
  if ((*env)->ExceptionCheck(env)) goto done;
  jint protocol = (*env)->CallIntMethod(env, result, opt_int, protocol_key, -1);
  accepted = !(*env)->ExceptionCheck(env) && id == 1 && protocol == 1;
done:
  clear_exception(env);
  (*env)->PopLocalFrame(env, NULL);
  return accepted;
}

JNIEXPORT jstring JNICALL Java_io_github_seweratian_mimox_core_ConcordNative_nativeExchange(JNIEnv *env, jclass cls, jstring request) {
  (void)cls;
  if (!g_started) return rpc_failure(env, "Core is not started");
  RpcContext *rpc = calloc(1, sizeof(*rpc));
  if (!rpc) return rpc_failure(env, "Native RPC allocation failed");
  pthread_mutex_init(&rpc->mutex, NULL);
  pthread_condattr_t attr;
  pthread_condattr_init(&attr);
  pthread_condattr_setclock(&attr, CLOCK_MONOTONIC);
  pthread_cond_init(&rpc->ready, &attr);
  pthread_condattr_destroy(&attr);
  rpc->refs = 2;
  uint64_t session = p_open(rpc_deliver, rpc, rpc_release);
  if (!session) {
    // open_callback invokes release itself on failure.
    rpc_release(rpc);
    return rpc_failure(env, "Native RPC session could not open");
  }
  struct timespec deadline;
  clock_gettime(CLOCK_MONOTONIC, &deadline);
  deadline.tv_sec += 2; // Total bound across hello and the requested method.
  const char *hello = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"core.hello\",\"params\":{\"protocol\":{\"min\":1,\"max\":1},\"client\":{\"name\":\"chord-android-host\",\"version\":\"11\"}}}";
  char *first = NULL, *second = NULL, *combined = NULL;
  const char *body = NULL;
  const char *failure = "Native RPC timed out or session closed";
  if (!p_send(session, (const uint8_t *)hello, strlen(hello))) goto done;
  first = rpc_wait(rpc, &deadline);
  if (!first) goto done;
  body = (*env)->GetStringUTFChars(env, request, NULL);
  if (!body) goto done;
  if (*body && hello_accepted(env, first)) {
    if (!p_send(session, (const uint8_t *)body, strlen(body))) goto done;
    second = rpc_wait(rpc, &deadline);
    if (!second) goto done;
  }
  size_t size = strlen(first) + (second ? strlen(second) + 1 : 0) + 3;
  combined = malloc(size);
  if (!combined) { failure = "Native RPC reply allocation failed"; goto done; }
  combined[0] = '[';
  strcpy(combined + 1, first);
  if (second) { strcat(combined, ","); strcat(combined, second); }
  strcat(combined, "]");
done:
  if (body) (*env)->ReleaseStringUTFChars(env, request, body);
  pthread_mutex_lock(&rpc->mutex);
  rpc->closed = true;
  pthread_mutex_unlock(&rpc->mutex);
  p_close(session);
  rpc_release(rpc);
  free(first);
  free(second);
  if (!combined) {
    if ((*env)->ExceptionCheck(env)) return NULL;
    return rpc_failure(env, failure);
  }
  jstring result = utf8_string(env, combined);
  free(combined);
  return result;
}
