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
    if (utf == NULL) return NULL;
    char *copy = strdup(utf);
    (*env)->ReleaseStringUTFChars(env, s, utf);
    return copy;
}

// Converts a malloc'ed standard UTF-8 C string (or NULL) to a jstring via
// UTF-16 and frees it. JNI NewStringUTF requires Modified UTF-8 and aborts ART
// on 4-byte UTF-8 characters (such as flag emojis in proxy/group names).
static jstring take_cstring(JNIEnv *env, char *s) {
    if (s == NULL) return NULL;
    const unsigned char *p = (const unsigned char *)s;
    size_t cap = strlen(s) + 1;
    jchar *u16 = (jchar *)malloc(cap * sizeof(jchar));
    if (u16 == NULL) {
        free(s);
        return NULL;
    }
    jsize len = 0;
    while (*p) {
        uint32_t cp;
        if (*p < 0x80) {
            cp = *p++;
        } else if ((*p & 0xE0) == 0xC0 && (p[1] & 0xC0) == 0x80) {
            cp = ((uint32_t)(*p & 0x1F) << 6) | (p[1] & 0x3F);
            p += 2;
        } else if ((*p & 0xF0) == 0xE0 && (p[1] & 0xC0) == 0x80 && (p[2] & 0xC0) == 0x80) {
            cp = ((uint32_t)(*p & 0x0F) << 12) | ((uint32_t)(p[1] & 0x3F) << 6) | (p[2] & 0x3F);
            p += 3;
        } else if ((*p & 0xF8) == 0xF0 && (p[1] & 0xC0) == 0x80 && (p[2] & 0xC0) == 0x80 && (p[3] & 0xC0) == 0x80) {
            cp = ((uint32_t)(*p & 0x07) << 18) | ((uint32_t)(p[1] & 0x3F) << 12) | ((uint32_t)(p[2] & 0x3F) << 6) | (p[3] & 0x3F);
            p += 4;
        } else {
            cp = 0xFFFD;
            p++;
        }
        if (cp <= 0xFFFF) {
            u16[len++] = (jchar)cp;
        } else if (cp <= 0x10FFFF) {
            cp -= 0x10000;
            u16[len++] = (jchar)(0xD800 + (cp >> 10));
            u16[len++] = (jchar)(0xDC00 + (cp & 0x3FF));
        } else {
            u16[len++] = 0xFFFD;
        }
    }
    jstring out = (*env)->NewString(env, u16, len);
    free(u16);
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

JNIEXPORT jstring JNICALL NATIVE(nativeValidate)(JNIEnv *env, jobject thiz, jstring home, jstring config, jstring xray) {
    char *h = dup_jstring(env, home), *c = dup_jstring(env, config), *x = dup_jstring(env, xray);
    char *err = mimoxValidate(h, c, x);
    free(h); free(c); free(x);
    return take_cstring(env, err);
}

JNIEXPORT jlongArray JNICALL NATIVE(nativeTraffic)(JNIEnv *env, jobject thiz) {
    int64_t vals[4] = {0, 0, 0, 0};
    mimoxTraffic(vals);
    jlongArray out = (*env)->NewLongArray(env, 4);
    if (out == NULL) return NULL;
    (*env)->SetLongArrayRegion(env, out, 0, 4, (const jlong *) vals);
    return out;
}

JNIEXPORT void JNICALL NATIVE(nativeCloseConnections)(JNIEnv *env, jobject thiz) {
    mimoxCloseConnections();
}

JNIEXPORT void JNICALL NATIVE(nativeUpdateSystemDns)(JNIEnv *env, jobject thiz, jstring servers) {
    char *s = dup_jstring(env, servers);
    mimoxUpdateSystemDns(s);
    free(s);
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
