// QuickJS 與 Kotlin 之間的橋。文字一律用 UTF-8 位元組傳，避開 JNI 自己那套編碼。
// 一個環境只能在同一條執行緒上用。
#include <jni.h>
#include <stdlib.h>
#include <string.h>
#include "quickjs/quickjs.h"

typedef struct {
  JSRuntime *rt;
  JSContext *ctx;
  JNIEnv *env;
  jobject host;
  jmethodID handle;
} Box;

static jbyteArray bytes(JNIEnv *env, const char *s, size_t n) {
  jbyteArray a = (*env)->NewByteArray(env, (jsize)n);
  if (a) (*env)->SetByteArrayRegion(env, a, 0, (jsize)n, (const jbyte *)s);
  return a;
}

// sendMessage(通道, 訊息) → 字串
static JSValue send(JSContext *ctx, JSValueConst self, int argc, JSValueConst *argv) {
  Box *b = JS_GetContextOpaque(ctx);
  JNIEnv *env = b->env;
  size_t n = 0;
  const char *s = argc > 1 ? JS_ToCStringLen(ctx, &n, argv[1]) : NULL;
  if (!s) return JS_EXCEPTION;
  jbyteArray in = bytes(env, s, n);
  JS_FreeCString(ctx, s);
  if (!in) { (*env)->ExceptionClear(env); return JS_ThrowOutOfMemory(ctx); }
  jbyteArray out = (*env)->CallObjectMethod(env, b->host, b->handle, in);
  (*env)->DeleteLocalRef(env, in);
  if ((*env)->ExceptionCheck(env)) { (*env)->ExceptionClear(env); return JS_ThrowInternalError(ctx, "App 內部錯誤"); }
  if (!out) return JS_NULL;
  jsize len = (*env)->GetArrayLength(env, out);
  jbyte *p = (*env)->GetByteArrayElements(env, out, NULL);
  JSValue v = JS_NewStringLen(ctx, (const char *)p, len);
  (*env)->ReleaseByteArrayElements(env, out, p, JNI_ABORT);
  (*env)->DeleteLocalRef(env, out);
  return v;
}

JNIEXPORT jlong JNICALL Java_com_yueduo_reader_core_QuickJs_create(JNIEnv *env, jobject self, jlong stack) {
  Box *b = calloc(1, sizeof(Box));
  b->rt = JS_NewRuntime();
  JS_SetMaxStackSize(b->rt, (size_t)stack);
  JS_UpdateStackTop(b->rt);
  b->ctx = JS_NewContext(b->rt);
  JS_SetContextOpaque(b->ctx, b);
  b->host = (*env)->NewWeakGlobalRef(env, self);
  b->handle = (*env)->GetMethodID(env, (*env)->GetObjectClass(env, self), "handle", "([B)[B");
  JSValue g = JS_GetGlobalObject(b->ctx);
  JS_SetPropertyStr(b->ctx, g, "sendMessage", JS_NewCFunction(b->ctx, send, "sendMessage", 2));
  JS_FreeValue(b->ctx, g);
  return (jlong)(intptr_t)b;
}

JNIEXPORT void JNICALL Java_com_yueduo_reader_core_QuickJs_destroy(JNIEnv *env, jobject self, jlong p) {
  Box *b = (Box *)(intptr_t)p;
  JS_FreeContext(b->ctx);
  JS_FreeRuntime(b->rt);
  (*env)->DeleteWeakGlobalRef(env, b->host);
  free(b);
}

JNIEXPORT void JNICALL Java_com_yueduo_reader_core_QuickJs_setText(JNIEnv *env, jobject self, jlong p, jstring name, jbyteArray value) {
  Box *b = (Box *)(intptr_t)p;
  jsize len = (*env)->GetArrayLength(env, value);
  jbyte *v = (*env)->GetByteArrayElements(env, value, NULL);
  const char *n = (*env)->GetStringUTFChars(env, name, NULL);
  JSValue g = JS_GetGlobalObject(b->ctx);
  JS_SetPropertyStr(b->ctx, g, n, JS_NewStringLen(b->ctx, (const char *)v, len));
  JS_FreeValue(b->ctx, g);
  (*env)->ReleaseStringUTFChars(env, name, n);
  (*env)->ReleaseByteArrayElements(env, value, v, JNI_ABORT);
}

// 結果轉成文字；出錯時第一個位元組是 0x01，後面是錯誤訊息
JNIEXPORT jbyteArray JNICALL Java_com_yueduo_reader_core_QuickJs_run(JNIEnv *env, jobject self, jlong p, jbyteArray code) {
  Box *b = (Box *)(intptr_t)p;
  JNIEnv *old = b->env;
  b->env = env;
  if (!old) JS_UpdateStackTop(b->rt);
  // QuickJS 要求原始碼最後有一個 0
  jsize len = (*env)->GetArrayLength(env, code);
  char *src = malloc((size_t)len + 1);
  (*env)->GetByteArrayRegion(env, code, 0, len, (jbyte *)src);
  src[len] = 0;
  JSValue r = JS_Eval(b->ctx, src, (size_t)len, "source", JS_EVAL_TYPE_GLOBAL);
  free(src);
  int bad = JS_IsException(r);
  if (bad) r = JS_GetException(b->ctx);
  if (!old) {
    JSContext *c;
    while (JS_ExecutePendingJob(b->rt, &c) > 0) {}
  }
  size_t n = 0;
  const char *s = JS_ToCStringLen(b->ctx, &n, r);
  jbyteArray out;
  if (s) {
    char *t = malloc(n + 1);
    if (bad) t[0] = 1;
    memcpy(t + (bad ? 1 : 0), s, n);
    out = bytes(env, t, n + (bad ? 1 : 0));
    free(t);
    JS_FreeCString(b->ctx, s);
  } else {
    JS_FreeValue(b->ctx, JS_GetException(b->ctx));
    out = bytes(env, "\1", 1);
  }
  JS_FreeValue(b->ctx, r);
  b->env = old;
  return out;
}
