// W-338: see jarhost.h. Patterned on Yingxia's AppleRuntime.m (GPL-3.0), rewritten in C.
#include "jarhost.h"

#include <jni.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static JavaVM *vm;
static jclass hostClass;
static jmethodID requestMethod;
static webhtv_jvm_http_fn httpFn;

void webhtv_jvm_set_http(webhtv_jvm_http_fn fn) { httpFn = fn; }

static char *dupString(const char *s) {
    size_t n = strlen(s) + 1;
    char *out = malloc(n);
    if (out) memcpy(out, s, n);
    return out;
}

// Java strings cross as modified UTF-8 from GetStringUTFChars; real UTF-8 needs String.getBytes.
static char *utf8FromJava(JNIEnv *env, jstring s) {
    if (!s) return NULL;
    jclass stringClass = (*env)->FindClass(env, "java/lang/String");
    jmethodID getBytes = (*env)->GetMethodID(env, stringClass, "getBytes", "(Ljava/lang/String;)[B");
    jstring charset = (*env)->NewStringUTF(env, "UTF-8");
    jbyteArray bytes = (jbyteArray)(*env)->CallObjectMethod(env, s, getBytes, charset);
    if ((*env)->ExceptionCheck(env) || !bytes) { (*env)->ExceptionClear(env); return NULL; }
    jsize len = (*env)->GetArrayLength(env, bytes);
    char *out = malloc((size_t)len + 1);
    if (out) { (*env)->GetByteArrayRegion(env, bytes, 0, len, (jbyte *)out); out[len] = 0; }
    (*env)->DeleteLocalRef(env, bytes);
    (*env)->DeleteLocalRef(env, charset);
    (*env)->DeleteLocalRef(env, stringClass);
    return out;
}

static jstring javaFromUTF8(JNIEnv *env, const char *s) {
    jsize len = (jsize)strlen(s);
    jbyteArray bytes = (*env)->NewByteArray(env, len);
    (*env)->SetByteArrayRegion(env, bytes, 0, len, (const jbyte *)s);
    jclass stringClass = (*env)->FindClass(env, "java/lang/String");
    jmethodID init = (*env)->GetMethodID(env, stringClass, "<init>", "([BLjava/lang/String;)V");
    jstring charset = (*env)->NewStringUTF(env, "UTF-8");
    jstring out = (jstring)(*env)->NewObject(env, stringClass, init, bytes, charset);
    (*env)->DeleteLocalRef(env, bytes);
    (*env)->DeleteLocalRef(env, charset);
    (*env)->DeleteLocalRef(env, stringClass);
    return out;
}

static jstring JNICALL nativeHttp(JNIEnv *env, jclass cls, jstring request) {
    (void)cls;
    char *json = utf8FromJava(env, request);
    char *reply = (httpFn && json) ? httpFn(json) : NULL;
    free(json);
    jstring out = javaFromUTF8(env, reply ? reply : "{\"status\":0,\"error\":\"no http bridge\"}");
    free(reply);
    return out;
}

int webhtv_jvm_start(const char *javaHome, const char *classPath, const char *tmpDir, long heapMegabytes, char **error) {
    if (vm) return 0;
    char home[4096], cp[8192], tmp[4096], heap[64];
    snprintf(home, sizeof home, "-Djava.home=%s", javaHome);
    snprintf(cp, sizeof cp, "-Djava.class.path=%s", classPath);
    snprintf(tmp, sizeof tmp, "-Djava.io.tmpdir=%s", tmpDir);
    snprintf(heap, sizeof heap, "-Xmx%ldm", heapMegabytes);
    // Serial GC and a small class space keep address-space reservations small on phones.
    JavaVMOption options[] = {
        {heap, NULL}, {"-Xms16m", NULL}, {"-Xss2m", NULL}, {"-XX:+UseSerialGC", NULL},
        {"-XX:CompressedClassSpaceSize=64m", NULL}, {"-XX:MinHeapFreeRatio=10", NULL}, {"-XX:MaxHeapFreeRatio=30", NULL},
        {"-XX:+DisableAttachMechanism", NULL}, {"-Xrs", NULL}, {"-Dfile.encoding=UTF-8", NULL}, {"-Dstderr.encoding=UTF-8", NULL},
        {home, NULL}, {cp, NULL}, {tmp, NULL},
    };
    JavaVMInitArgs args = {.version = JNI_VERSION_1_8, .nOptions = sizeof options / sizeof options[0], .options = options, .ignoreUnrecognized = JNI_FALSE};
    JNIEnv *env = NULL;
    if (JNI_CreateJavaVM(&vm, (void **)&env, &args) != JNI_OK) {
        vm = NULL;
        *error = dupString("JNI_CreateJavaVM failed");
        return -1;
    }
    // Zero cannot read a signal's pc; let these two fail the write instead of aborting the app.
    signal(SIGPIPE, SIG_IGN);
    signal(SIGXFSZ, SIG_IGN);
    jclass native = (*env)->FindClass(env, "webhtv/jarhost/Native");
    JNINativeMethod methods[] = {{"http", "(Ljava/lang/String;)Ljava/lang/String;", (void *)nativeHttp}};
    jclass host = native ? (*env)->FindClass(env, "webhtv/jarhost/Host") : NULL;
    if (!native || (*env)->RegisterNatives(env, native, methods, 1) != 0 || !host) {
        (*env)->ExceptionDescribe(env);
        (*env)->ExceptionClear(env);
        *error = dupString("host classes missing from the class path");
        return -1;
    }
    hostClass = (*env)->NewGlobalRef(env, host);
    requestMethod = (*env)->GetStaticMethodID(env, hostClass, "request", "(Ljava/lang/String;)Ljava/lang/String;");
    return requestMethod ? 0 : -1;
}

char *webhtv_jvm_request(const char *json) {
    JNIEnv *env = NULL;
    if (!vm || (*vm)->AttachCurrentThread(vm, (void **)&env, NULL) != JNI_OK) return dupString("{\"error\":\"JVM not running\"}");
    jstring request = javaFromUTF8(env, json);
    jstring reply = (jstring)(*env)->CallStaticObjectMethod(env, hostClass, requestMethod, request);
    char *out = NULL;
    if ((*env)->ExceptionCheck(env)) {
        (*env)->ExceptionDescribe(env);
        (*env)->ExceptionClear(env);
    } else {
        out = utf8FromJava(env, reply);
    }
    (*env)->DeleteLocalRef(env, request);
    if (reply) (*env)->DeleteLocalRef(env, reply);
    return out ? out : dupString("{\"error\":\"host call failed\"}");
}
