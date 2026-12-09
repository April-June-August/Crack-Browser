#ifndef CRACK_DETACHED_DOWNLOADS_ABI_H_
#define CRACK_DETACHED_DOWNLOADS_ABI_H_

#include <stdint.h>

// Private in-process CEF bridge. Both sides run on the browser UI thread.
// Change the exported function and structure versions together for ABI changes.
enum CrackDetachedDownloadStateV1 : int32_t {
    kCrackDetachedInProgress = 0,
    kCrackDetachedComplete = 1,
    kCrackDetachedCancelled = 2,
    kCrackDetachedInterrupted = 3,
    kCrackDetachedObservationEnded = 4,
};

enum CrackDetachedDownloadFlagV1 : uint32_t {
    kCrackDetachedPaused = 1u << 0,
    kCrackDetachedResumeKnown = 1u << 1,
    kCrackDetachedCanResume = 1u << 2,
};

struct CrackDetachedDownloadSnapshotV1 {
    uint32_t size;
    int32_t source_browser_id;
    uint32_t download_id;
    CrackDetachedDownloadStateV1 state;
    int64_t received_bytes;
    int64_t total_bytes;
    int64_t bytes_per_second;
    int32_t percent;
    // Bit zero retains the original ABI's paused value.
    uint32_t flags;
    // Borrowed UTF-8 data, valid for the synchronous callback only.
    const char* full_path;
};

using CrackDetachedDownloadObserverV1 =
    void (*)(const CrackDetachedDownloadSnapshotV1* snapshot);
using CrackSetDetachedDownloadObserverV1 =
    bool (*)(CrackDetachedDownloadObserverV1 observer);

#endif  // CRACK_DETACHED_DOWNLOADS_ABI_H_
