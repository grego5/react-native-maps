#include "../../../../native/PeelDrag.hpp"

#include <fbjni/fbjni.h>
#include <memory>
#include <new>

namespace {

struct BridgeSession {
  jobject buffer;
  void* data;
  PeelDragSession* model;
};

jlong start(JNIEnv* env, jobject, jfloatArray route, jfloat pressX, jfloat pressY,
            jfloat targetX, jfloat targetY, jobject buffer) {
  if (!route || !buffer) return 0;
  const jsize values = env->GetArrayLength(route);
  if (values < 4 || values % 2 != 0) return 0;
  void* data = env->GetDirectBufferAddress(buffer);
  if (!data || env->GetDirectBufferCapacity(buffer) < static_cast<jlong>(peelDragOutputBytes)) return 0;

  auto session = std::unique_ptr<BridgeSession>(new (std::nothrow) BridgeSession{});
  if (!session) return 0;
  session->buffer = env->NewGlobalRef(buffer);
  if (!session->buffer) return 0;

  jfloat* points = env->GetFloatArrayElements(route, nullptr);
  if (points) {
    session->model = peelDragStart(points, values / 2, pressX, pressY, targetX, targetY,
                                   data, peelDragOutputBytes);
    env->ReleaseFloatArrayElements(route, points, JNI_ABORT);
  }
  if (!session->model) {
    env->DeleteGlobalRef(session->buffer);
    return 0;
  }
  session->data = data;
  return reinterpret_cast<jlong>(session.release());
}

jboolean step(JNIEnv*, jobject, jlong handle, jfloat x, jfloat y) {
  const auto* session = reinterpret_cast<BridgeSession*>(handle);
  return session && peelDragStep(session->model, x, y, session->data, peelDragOutputBytes);
}

void destroy(JNIEnv* env, jobject, jlong handle) {
  const auto session = std::unique_ptr<BridgeSession>(reinterpret_cast<BridgeSession*>(handle));
  if (!session) return;
  peelDragDestroy(session->model);
  env->DeleteGlobalRef(session->buffer);
}

} // namespace

void registerPeelDragNatives() {
  facebook::jni::registerNatives(
      "com/margelo/nitro/mapssession/PeelDragBridge",
      {makeNativeMethod("start", "([FFFFFLjava/nio/ByteBuffer;)J", start),
       makeNativeMethod("step", "(JFF)Z", step),
       makeNativeMethod("destroy", "(J)V", destroy)});
}
