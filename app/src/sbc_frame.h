// SBC frame and media payload lengths (A2DP spec 12.9).
#pragma once
#include <stddef.h>
#include <stdint.h>

// Frame length from the frame's header; -1 if this isn't a frame header.
static inline int sbcFrameLength(const uint8_t *f, size_t n) {
    if (n < 3 || f[0] != 0x9C) return -1;
    int blocks = 4 * (((f[1] >> 4) & 3) + 1), mode = (f[1] >> 2) & 3, subbands = (f[1] & 1) ? 8 : 4, bitpool = f[2];
    int ch = mode == 0 ? 1 : 2;
    int bits = mode < 2 ? blocks * ch * bitpool : (mode == 3 ? subbands : 0) + blocks * bitpool;
    return 4 + (4 * subbands * ch) / 8 + (bits + 7) / 8;
}

// Length of one SBC media payload (1-byte header + frames): 0 ok, -2 incomplete, -1 invalid.
// The media socket is a byte stream, so this is what separates merged packets.
static inline int sbcPayloadLength(const uint8_t *p, size_t n, size_t *len) {
    if (n < 4) return -2;
    int frames = p[0] & 0x0F;
    if (frames == 0 || (p[0] & 0x80)) return -1;   // fragmented frames aren't used at A2DP packet sizes
    size_t off = 1;
    for (int i = 0; i < frames; i++) {
        if (n - off < 3) return -2;
        int fl = sbcFrameLength(p + off, n - off);
        if (fl < 0) return -1;
        off += (size_t)fl;
        if (off > n) return -2;
    }
    *len = off;
    return 0;
}
