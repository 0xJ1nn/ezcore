// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/* Turns the Surface from a Flutter SurfaceProducer into the ANativeWindow the
 * runtime writes into. Each fromSurface call takes one reference; the Kotlin
 * side releases that reference, and the runtime takes and releases its own
 * reference on attach and detach. */
#include <jni.h>
#include <stdint.h>
#include <android/native_window.h>
#include <android/native_window_jni.h>

JNIEXPORT jlong JNICALL
Java_com_ezcore_app_VideoTextureBridge_nativeWindowFromSurface(
    JNIEnv *env, jobject thiz, jobject surface) {
  (void)thiz;
  if (!surface) return 0;
  return (jlong)(uintptr_t)ANativeWindow_fromSurface(env, surface);
}

JNIEXPORT void JNICALL
Java_com_ezcore_app_VideoTextureBridge_releaseNativeWindow(
    JNIEnv *env, jobject thiz, jlong handle) {
  (void)env;
  (void)thiz;
  if (handle != 0) {
    ANativeWindow_release((ANativeWindow *)(uintptr_t)handle);
  }
}
