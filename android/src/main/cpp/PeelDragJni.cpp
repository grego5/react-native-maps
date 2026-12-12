#include "../../../../core/PeelDrag.hpp"

#include <fbjni/fbjni.h>
#include <limits>
#include <memory>
#include <new>

namespace {

struct BridgeSession {
  jobject buffer;
  void* data;
  size_t bytes;
  PeelReleaseSession* release;
};

jint releaseOutputBytes(JNIEnv*, jobject, jint count) {
  const auto bytes = count > 0 ? peelReleaseOutputBytes(count) : 0;
  return bytes <= static_cast<size_t>(std::numeric_limits<jint>::max()) ? static_cast<jint>(bytes) : 0;
}

jlong startRelease(JNIEnv* env, jobject, jfloatArray route, jfloatArray stops, jboolean reattach,
                   jfloat pressX, jfloat pressY, jfloat targetX, jfloat targetY, jobject buffer) {
  if (!route || !buffer) return 0;
  const jsize values = env->GetArrayLength(route);
  if (values < 4 || values % 2 != 0) return 0;
  const jsize stopValues = stops ? env->GetArrayLength(stops) : 0;
  if (stopValues % 2 != 0) return 0;
  void* data = env->GetDirectBufferAddress(buffer);
  const size_t bytes = releaseOutputBytes(env, nullptr, values / 2);
  if (!data || bytes == 0 || env->GetDirectBufferCapacity(buffer) < static_cast<jlong>(bytes)) return 0;

  auto session = std::unique_ptr<BridgeSession>(new (std::nothrow) BridgeSession{});
  if (!session) return 0;
  session->buffer = env->NewGlobalRef(buffer);
  if (!session->buffer) return 0;

  jfloat* points = env->GetFloatArrayElements(route, nullptr);
  jfloat* stopPoints = (points && stopValues > 0) ? env->GetFloatArrayElements(stops, nullptr) : nullptr;
  if (points && (stopValues == 0 || stopPoints)) {
    session->release = peelReleaseStart(
        points, values / 2, stopPoints, stopValues / 2, reattach != JNI_FALSE,
        pressX, pressY, targetX, targetY);
    if (session->release && !peelReleaseStep(session->release, targetX, targetY, data, bytes)) {
      peelReleaseDestroy(session->release);
      session->release = nullptr;
    }
  }
  if (stopPoints) env->ReleaseFloatArrayElements(stops, stopPoints, JNI_ABORT);
  if (points) env->ReleaseFloatArrayElements(route, points, JNI_ABORT);
  if (!session->release) {
    env->DeleteGlobalRef(session->buffer);
    return 0;
  }
  session->data = data;
  session->bytes = bytes;
  return reinterpret_cast<jlong>(session.release());
}

jboolean step(JNIEnv*, jobject, jlong handle, jfloat x, jfloat y) {
  const auto* session = reinterpret_cast<BridgeSession*>(handle);
  return session && peelReleaseStep(session->release, x, y, session->data, session->bytes);
}

void destroy(JNIEnv* env, jobject, jlong handle) {
  const auto session = std::unique_ptr<BridgeSession>(reinterpret_cast<BridgeSession*>(handle));
  if (!session) return;
  peelReleaseDestroy(session->release);
  env->DeleteGlobalRef(session->buffer);
}

} // namespace

void registerPeelDragNatives() {
  facebook::jni::registerNatives(
      "com/margelo/nitro/mapssession/PeelDragBridge",
      {makeNativeMethod("releaseOutputBytes", "(I)I", releaseOutputBytes),
       makeNativeMethod("startRelease", "([F[FZFFFFLjava/nio/ByteBuffer;)J", startRelease),
       makeNativeMethod("step", "(JFF)Z", step),
       makeNativeMethod("destroy", "(J)V", destroy)});
}
