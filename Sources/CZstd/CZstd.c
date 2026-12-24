#include "CZstd.h"
#include <errno.h>
#include <stdlib.h>
#include <unistd.h>

#undef DEBUGLEVEL
#undef ZSTD_LEGACY_SUPPORT
#undef ZSTD_MULTITHREAD
#undef ZSTD_TRACE
#undef ZSTD_DISABLE_ASM
// Use upstream's checked Huffman path even for frames without a content checksum.
#undef HUF_DISABLE_FAST_DECODE
#define HUF_DISABLE_FAST_DECODE 1
#define ZSTD_HEAPMODE 1
#include "zstddeclib.inc"

#define CBZSTD_WINDOW_LOG 23

struct CBZstdReader {
    ZSTD_DCtx *context;
    int fd;
    int done;
    ZSTD_inBuffer input;
    unsigned char bytes[128 * 1024];
};

CBZstdReader *CBZstdCreate(void) {
    CBZstdReader *reader = calloc(1, sizeof(*reader));
    if (!reader) return NULL;
    reader->context = ZSTD_createDCtx();
    if (!reader->context) {
        free(reader);
        return NULL;
    }
    return reader;
}

void CBZstdFree(CBZstdReader *reader) {
    ZSTD_freeDCtx(reader->context);
    free(reader);
}

static int refill(CBZstdReader *reader) {
    ssize_t count;
    do {
        count = read(reader->fd, reader->bytes, sizeof(reader->bytes));
    } while (count < 0 && errno == EINTR);
    if (count < 0) return -2;
    reader->input = (ZSTD_inBuffer){reader->bytes, (size_t)count, 0};
    return (int)count;
}

int CBZstdReset(CBZstdReader *reader, int fd) {
    reader->fd = fd;
    reader->done = 0;
    if (ZSTD_isError(ZSTD_DCtx_reset(reader->context, ZSTD_reset_session_only)) ||
        ZSTD_isError(ZSTD_DCtx_setParameter(reader->context, ZSTD_d_windowLogMax, CBZSTD_WINDOW_LOG))) return -2;
    int count = refill(reader);
    if (count < 0) return count;
    // Check the header even when a tiny frame would fit the one-shot fast path.
    ZSTD_FrameHeader header;
    if (ZSTD_getFrameHeader(&header, reader->bytes, reader->input.size) != 0 ||
        header.frameType != ZSTD_frame || header.windowSize > (1ULL << CBZSTD_WINDOW_LOG)) return -1;
    return 0;
}

int CBZstdRead(CBZstdReader *reader, void *buffer, size_t capacity) {
    ZSTD_outBuffer output = {buffer, capacity, 0};
    while (!reader->done && !output.pos) {
        if (reader->input.pos == reader->input.size) {
            int count = refill(reader);
            if (count < 0) return count;
        }
        size_t remaining = ZSTD_decompressStream(reader->context, &output, &reader->input);
        if (ZSTD_isError(remaining)) return -1;
        if (!remaining) {
            // Codex writes one frame. Reject a trailing fragment, even across a read boundary.
            if (reader->input.pos != reader->input.size) return -1;
            int count = refill(reader);
            if (count != 0) return count < 0 ? count : -1;
            reader->done = 1;
        } else if (!reader->input.size && !output.pos) {
            return -1;
        }
    }
    return (int)output.pos;
}
