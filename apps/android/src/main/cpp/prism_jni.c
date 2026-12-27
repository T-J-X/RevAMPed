#include <stddef.h>
#include <jni.h>
#include "PrismCore.h"

// Only scoped, numeric signals cross JNI. Release the read-only array before allocating the result.
JNIEXPORT jintArray JNICALL
Java_dev_revamped_Discovery_rank(JNIEnv *env, jclass type, jintArray input, jint mode, jint limit) {
    (void)type;
    if (!input || limit < 1 || limit > 50) return NULL;
    const jsize length = (*env)->GetArrayLength(env, input);
    if (length < 8 || length % 8 || length > 8 * 250000) return NULL;

    jint *rows = (*env)->GetIntArrayElements(env, input, NULL);
    if (!rows) return NULL;
    int result[50 * 4];
    const int count = prism_recommend_v1(rows, length / 8, mode, result, limit);
    (*env)->ReleaseIntArrayElements(env, input, rows, JNI_ABORT);
    if (count < 0 || count > limit) return NULL;
    jintArray hits = (*env)->NewIntArray(env, count * 4);
    if (hits && count) (*env)->SetIntArrayRegion(env, hits, 0, count * 4, result);
    return hits;
}
