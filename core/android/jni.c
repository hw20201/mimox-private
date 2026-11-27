//go:build android

// JNI glue for io.github.seweratian.mimox.core.NativeCore.
// Keeps all JNI types on the C side; Go only sees plain C strings.

#include <jni.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <android/log.h>
#include "_cgo_export.h"

void mimox_logcat(int prio, const char *msg) {
    __android_log_write(prio, "mimox-core", msg);
}

static char *dup_jstring(JNIEnv *env, jstring s) {
    if (s == NULL) return NULL;
    const char *utf = (*env)->GetStringUTFChars(env, s, NULL);
    char *copy = strdup(utf);
    (*env)->ReleaseStringUTFChars(env, s, utf);
    return copy;
}

// Converts a malloc'ed C string (or NULL) to a jstring and frees it.
static jstring take_cstring(JNIEnv *env, char *s) {
    if (s == NULL) return NULL;
    jstring out = (*env)->NewStringUTF(env, s);
    free(s);
    return out;
}

#define NATIVE(name) Java_io_github_seweratian_mimox_core_NativeCore_##name

JNIEXPORT jstring JNICALL NATIVE(nativeStart)(JNIEnv *env, jobject thiz, jstring home, jstring config,
                                              jint fd, jstring unixPath, jstring secret, jstring xray) {
    char *h = dup_jstring(env, home), *c = dup_jstring(env, config);
    char *u = dup_jstring(env, unixPath), *s = dup_jstring(env, secret);
    char *x = dup_jstring(env, xray);
    char *err = mimoxStart(h, c, fd, u, s, x);
    free(h); free(c); free(u); free(s); free(x);
    return take_cstring(env, err);
}

JNIEXPORT jstring JNICALL NATIVE(nativeReload)(JNIEnv *env, jobject thiz, jstring config) {
    char *c = dup_jstring(env, config);
    char *err = mimoxReload(c);
    free(c);
    return take_cstring(env, err);
}

JNIEXPORT void JNICALL NATIVE(nativeStop)(JNIEnv *env, jobject thiz) {
    mimoxStop();
}

JNIEXPORT jstring JNICALL NATIVE(nativeValidate)(JNIEnv *env, jobject thiz, jstring home, jstring config) {
    char *h = dup_jstring(env, home), *c = dup_jstring(env, config);
    char *err = mimoxValidate(h, c);
    free(h); free(c);
    return take_cstring(env, err);
}

JNIEXPORT jlongArray JNICALL NATIVE(nativeTraffic)(JNIEnv *env, jobject thiz) {
    int64_t vals[4] = {0, 0, 0, 0};
    mimoxTraffic(vals);
    jlongArray out = (*env)->NewLongArray(env, 4);
    (*env)->SetLongArrayRegion(env, out, 0, 4, (const jlong *) vals);
    return out;
}

JNIEXPORT jstring JNICALL NATIVE(nativeVersion)(JNIEnv *env, jobject thiz) {
    return take_cstring(env, mimoxVersion());
}

JNIEXPORT jstring JNICALL NATIVE(nativeCall)(JNIEnv *env, jobject thiz, jstring in, jstring out) {
    char *i = dup_jstring(env, in), *o = dup_jstring(env, out);
    char *err = mimoxCall(i, o);
    free(i); free(o);
    return take_cstring(env, err);
}
