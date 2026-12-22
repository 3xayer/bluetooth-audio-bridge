// Plays the audio source's side of the signaling (AVDTP), remote control (AVRCP) and SBC, without Bluetooth.
#import <Foundation/Foundation.h>
#import "SinkSession.h"
#import "AACPlayer.h"
#import "AVRCP.h"
#include "sbc_frame.h"
#include "oi_codec_sbc.h"
#include <time.h>

void BABLog(NSString *fmt, ...) {}
NSString *BABLogPath(void) { return @""; }

static int fails;
static void check(BOOL ok, const char *what) {
    printf("%s %s\n", ok ? "ok  " : "FAIL", what);
    if (!ok) fails++;
}

#pragma mark - fake channel

// Records every write with its time: one write is one L2CAP packet, unless the next follows at once.
@interface Recorder : NSOutputStream
@property NSMutableArray<NSData *> *writes;
@property NSMutableArray<NSNumber *> *times;
@property(copy) void (^onWrite)(NSData *);
@end
@implementation Recorder
@synthesize delegate;
- (instancetype)init { if ((self = [super initToMemory])) { _writes = [NSMutableArray array]; _times = [NSMutableArray array]; } return self; }
- (void)open {}
- (void)close {}
- (void)scheduleInRunLoop:(NSRunLoop *)l forMode:(NSRunLoopMode)m {}
- (NSInteger)write:(const uint8_t *)b maxLength:(NSUInteger)n {
    NSData *d = [NSData dataWithBytes:b length:n];
    [_writes addObject:d];
    [_times addObject:@(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e6)];
    void (^h)(NSData *) = _onWrite;
    if (h) dispatch_async(dispatch_get_main_queue(), ^{ h(d); });
    return (NSInteger)n;
}
- (double)smallestGapMs {
    double g = 1e9;
    for (NSUInteger i = 1; i < _times.count; i++) g = fmin(g, _times[i].doubleValue - _times[i - 1].doubleValue);
    return g;
}
@end

@interface FakeChannel : NSObject
@property NSInputStream *inputStream;
@property Recorder *outputStream;
@property NSOutputStream *feed;
@property unsigned short PSM;
@end
@implementation FakeChannel
- (instancetype)init {
    if ((self = [super init])) {
        NSInputStream *in; NSOutputStream *out;
        [NSStream getBoundStreamsWithBufferSize:4096 inputStream:&in outputStream:&out];
        _inputStream = in; _feed = out; _outputStream = [Recorder new];
        [_feed open];
    }
    return self;
}
- (void)receive:(NSData *)d { [_feed write:d.bytes maxLength:d.length]; }
@end

static void spin(double s) { [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:s]]; }
static NSData *bytes(const uint8_t *b, size_t n) { return [NSData dataWithBytes:b length:n]; }
#define B(...) bytes((const uint8_t[]){__VA_ARGS__}, sizeof((const uint8_t[]){__VA_ARGS__}))

#pragma mark - AVDTP

@interface SinkSession (Tests)
- (void)signalingOpened:(id)ch code:(long)code;
- (void)playSBC:(const uint8_t *)p len:(size_t)n;
@end

// The first command with this signal that the session sent, nil if none.
static NSData *sent(FakeChannel *c, uint8_t sig) {
    for (NSData *d in c.outputStream.writes) {
        const uint8_t *b = d.bytes;
        if ((b[0] & 3) == 0 && b[1] == sig) return d;
    }
    return nil;
}

typedef NS_ENUM(int, Source) { FireTV, OldAAC, OldSBCOnly };

// Runs the setup up to (not including) the answer to OPEN.
static SinkSession *setUp(Source kind, FakeChannel **channel) {
    FakeChannel *c = [FakeChannel new];
    *channel = c;
    SinkSession *s = [[SinkSession alloc] initWithAddress:@"00-00-00-00-00-00"];
    __weak FakeChannel *wc = c;
    c.outputStream.onWrite = ^(NSData *d) {
        const uint8_t *b = d.bytes;
        if ((b[0] & 3) != 0) return;   // our answer to a command of the source
        uint8_t ok = b[0] | 2, no = b[0] | 3, seid = d.length > 2 ? b[2] >> 2 : 0;
        const uint8_t sbc[] = {1, 0, 7, 6, 0, 0, kind == OldSBCOnly ? 0x28 : 0x29, 0xF5, 2, 0x35, 8, 0};
        const uint8_t aac[] = {1, 0, 7, 8, 0, 2, 0x80, 1, 4, 4, 0xE2, 0, 8, 0};
        NSMutableData *caps = [NSMutableData dataWithData:B(ok, b[1])];
        size_t cut = kind == FireTV ? 0 : 2;   // old sources: no delay reporting
        if (seid == 1) [caps appendBytes:sbc length:sizeof sbc - cut]; else [caps appendBytes:aac length:sizeof aac - cut];
        switch (b[1]) {
        case 1:
            if (kind == OldSBCOnly) [wc receive:B(ok, 1, 1 << 2, 0)];
            else [wc receive:B(ok, 1, 1 << 2, 0, 2 << 2, 0)];
            break;
        case 12: [wc receive:kind == FireTV ? caps : B(no, 12, 0x19)]; break;
        case 2: [wc receive:caps]; break;
        case 3: [wc receive:B(ok, 3)]; break;
        case 13:   // as logged from a Fire TV: its own commands arrive along with the answer
            [wc receive:B(0x00, 0x01)];
            [wc receive:B(ok, 13, 0x10, 0x0C, 0x04)];
            break;
        }
    };
    [s signalingOpened:c code:0];
    spin(0.8);
    return s;
}

static void testSignaling(void) {
    FakeChannel *c;
    SinkSession *s = setUp(FireTV, &c);
    NSData *conf = sent(c, 3), *open = sent(c, 6);
    check(conf && ((const uint8_t *)conf.bytes)[conf.length - 2] == 8, "Fire TV: AAC configured with delay reporting");
    check(sent(c, 13) != nil && open != nil, "Fire TV: delay report, then OPEN");
    NSUInteger answers = 0;
    for (NSData *d in c.outputStream.writes) answers += (((const uint8_t *)d.bytes)[0] & 3) == 2;
    check(answers == 2, "Fire TV: its own DISCOVER and GET_ALL_CAPABILITIES are answered");
    printf("     smallest gap between messages: %.0f ms\n", c.outputStream.smallestGapMs);
    check(c.outputStream.smallestGapMs >= 35, "Fire TV: no messages back to back (they'd merge, and OPEN be rejected)");
    [s stop];

    s = setUp(OldAAC, &c);
    conf = sent(c, 3);   // header 2, SEIDs 2, transport 2, codec: type, length, media type, codec ID (byte 9), ...
    check(sent(c, 2) != nil, "old source: falls back to GET_CAPABILITIES");
    check(conf.length == 16 && ((const uint8_t *)conf.bytes)[9] == 2, "old source: AAC without delay reporting");
    check(sent(c, 13) == nil && sent(c, 6) != nil, "old source: OPEN without a delay report");
    [s stop];

    [NSUserDefaults.standardUserDefaults registerDefaults:@{@"sbcEnabled": @YES}];
    s = setUp(OldSBCOnly, &c);
    conf = sent(c, 3);
    check(conf.length == 14 && ((const uint8_t *)conf.bytes)[9] == 0 && sent(c, 6), "SBC-only source: SBC configured, OPEN sent");
    [s stop];
    spin(0.4);
}

#pragma mark - SBC

typedef struct { uint8_t *b; size_t bit; } Bits;
static void put(Bits *w, unsigned v, int n) {
    while (n--) { if (v >> n & 1) w->b[w->bit >> 3] |= 0x80 >> (w->bit & 7); w->bit++; }
}

// A valid frame with a loud pseudo-random signal.
static size_t makeFrame(uint8_t *f, int blocks, int mode, int subbands, int bitpool) {
    uint8_t cfg = (uint8_t)(1 << 6 | (blocks / 4 - 1) << 4 | mode << 2 | (subbands == 8));
    uint8_t hdr[3] = {0x9C, cfg, (uint8_t)bitpool};
    size_t len = (size_t)sbcFrameLength(hdr, 3);
    for (size_t i = 0; i < len; i++) f[i] = 0;
    Bits crcIn = {(uint8_t[16]){0}, 0}, w = {f, 32};
    put(&crcIn, cfg, 8); put(&crcIn, (unsigned)bitpool, 8);
    if (mode == 3) { put(&crcIn, 0, subbands); put(&w, 0, subbands); }
    for (int i = 0; i < subbands * (mode ? 2 : 1); i++) { put(&crcIn, 12, 4); put(&w, 12, 4); }
    uint8_t crc = 0x0F;
    for (size_t i = 0; i < crcIn.bit; i++) {
        int bit = crcIn.b[i >> 3] >> (7 - (i & 7)) & 1, top = crc >> 7;
        crc = (uint8_t)(crc << 1) ^ (top ^ bit ? 0x1D : 0);
    }
    f[0] = 0x9C; f[1] = cfg; f[2] = (uint8_t)bitpool; f[3] = crc;
    unsigned r = 1;
    while (w.bit < len * 8) { r = r * 1103515245 + 12345; put(&w, r >> 16 & 1, 1); }
    return len;
}

static void testSBC(void) {
    static OI_CODEC_SBC_DECODER_CONTEXT ctx;
    static uint32_t mem[CODEC_DATA_WORDS(2, SBC_CODEC_FAST_FILTER_BUFFERS)];
    uint8_t f[1024];
    int16_t pcm[SBC_MAX_BLOCKS * SBC_MAX_BANDS * 2];
    int combos = 0, bad = 0;
    BOOL monoDoubled = YES, sound = NO;
    for (int blocks = 4; blocks <= 16; blocks += 4) for (int mode = 0; mode < 4; mode++)
        for (int subbands = 4; subbands <= 8; subbands += 4) for (int bitpool = 8; bitpool <= 48; bitpool += 5) {
            size_t len = makeFrame(f, blocks, mode, subbands, bitpool);
            OI_CODEC_SBC_DecoderReset(&ctx, mem, sizeof mem, 2, 2, FALSE);
            const OI_BYTE *p = f;
            uint32_t left = (uint32_t)len, out = sizeof pcm;
            OI_STATUS st = OI_CODEC_SBC_DecodeFrame(&ctx, &p, &left, pcm, &out);
            combos++;
            if (st != OI_OK || left != 0 || out != (uint32_t)(blocks * subbands * 2) * sizeof(int16_t)) bad++;
            for (int i = 0; i < blocks * subbands; i++) {
                if (pcm[2 * i]) sound = YES;
                if (mode == 0 && pcm[2 * i] != pcm[2 * i + 1]) monoDoubled = NO;
            }
        }
    printf("     %d SBC formats, %d wrong\n", combos, bad);
    check(bad == 0, "SBC: frame length matches the decoder for every format");
    check(monoDoubled && sound, "SBC: mono comes out as stereo");

    uint8_t payload[600] = {2};
    size_t n = 1, got = 0;
    n += makeFrame(payload + n, 16, 3, 8, 53);
    n += makeFrame(payload + n, 16, 3, 8, 53);
    check(sbcPayloadLength(payload, sizeof payload, &got) == 0 && got == n, "SBC: payload boundary found");
    check(sbcPayloadLength(payload, n - 1, &got) == -2, "SBC: truncated payload asks for more");

    // mono through the session: 2 frames of 128 samples must queue 256 samples of audio
    [NSUserDefaults.standardUserDefaults registerDefaults:@{@"sbcEnabled": @YES}];
    FakeChannel *c;
    SinkSession *s = setUp(OldSBCOnly, &c);
    AACPlayer *p = [[AACPlayer alloc] initWithSampleRate:44100 channels:2 asc:NULL deviceUID:nil playback:NO];
    [s setValue:p forKey:@"player"];
    n = 1;
    n += makeFrame(payload + n, 16, 0, 8, 31);
    n += makeFrame(payload + n, 16, 0, 8, 31);
    [s playSBC:payload len:n];
    check(fabs(p.bufferedMs - 256 * 1000.0 / 44100) < 0.01, "SBC: mono plays at the right speed");
    [s stop];
}

#pragma mark - AVRCP

@interface Remote : NSObject <BABAVRCPDelegate>
@property int updates;
@property float volume;
@end
@implementation Remote
- (void)avrcpDidUpdateMedia:(BABAVRCP *)a { self.updates++; }
- (void)avrcp:(BABAVRCP *)a didSetVolume:(float)v { self.volume = v; }
@end

static NSData *vendor(uint8_t hdr, uint8_t ctype, uint8_t pdu, uint8_t part, NSData *params) {
    NSMutableData *d = [NSMutableData dataWithData:B(hdr, 0x11, 0x0E, ctype, 0x48, 0, 0, 0x19, 0x58, pdu, part,
                                                     (uint8_t)(params.length >> 8), (uint8_t)params.length)];
    [d appendData:params];
    return d;
}

static void testAVRCP(void) {
    FakeChannel *c = [FakeChannel new];
    Remote *r = [Remote new];
    BABAVRCP *a = [[BABAVRCP alloc] initWithChannel:(id)c];
    a.delegate = r;
    spin(0.15);
    check(c.outputStream.writes.count == 2, "AVRCP: registers for play status and track");

    // two notifications merged into one read
    NSMutableData *both = [vendor(0x12, 0x0F, 0x31, 0, B(0x01, 0x01)) mutableCopy];
    [both appendData:vendor(0x22, 0x0F, 0x31, 0, B(0x02, 0, 0, 0, 0, 0, 0, 0, 1))];
    [c receive:both];
    spin(0.15);
    check(a.playStatus == BABPlayStatusPlaying, "AVRCP: play status from a merged read");
    check(c.outputStream.writes.count == 3 && ((const uint8_t *)c.outputStream.writes[2].bytes)[9] == 0x20, "AVRCP: asks for the title");

    // title in two parts, split in the middle of "Hello World"
    NSMutableData *attrs = [NSMutableData dataWithData:B(2, 0, 0, 0, 1, 0, 0x6A, 0, 11)];
    [attrs appendData:[@"Hello World" dataUsingEncoding:NSUTF8StringEncoding]];
    [attrs appendData:B(0, 0, 0, 2, 0, 0x6A, 0, 4)];
    [attrs appendData:[@"Band" dataUsingEncoding:NSUTF8StringEncoding]];
    [c receive:vendor(0x32, 0x0C, 0x20, 1, [attrs subdataWithRange:NSMakeRange(0, 14)])];
    spin(0.1);
    [c receive:vendor(0x42, 0x0C, 0x20, 3, [attrs subdataWithRange:NSMakeRange(14, attrs.length - 14)])];
    spin(0.1);
    check([a.title isEqualToString:@"Hello World"] && [a.artist isEqualToString:@"Band"], "AVRCP: title in several parts");

    // absolute volume, both directions
    [c receive:vendor(0x50, 0x03, 0x31, 0, B(0x0D, 0, 0, 0, 0))];
    [c receive:vendor(0x60, 0x00, 0x50, 0, B(0x40))];
    spin(0.15);
    check(fabsf(r.volume - 64 / 127.0f) < 0.001f, "AVRCP: source sets the volume");
    a.volume = 1.0f;
    spin(0.1);
    const uint8_t *last = c.outputStream.writes.lastObject.bytes;
    check(last[3] == 0x0D && last[0] >> 4 == 5 && last[14] == 127, "AVRCP: volume change reported to the source");

    [a sendKey:BABAVRCPKeyPlay];
    [a sendKey:BABAVRCPKeyNext];
    spin(0.25);
    check(c.outputStream.smallestGapMs >= 35, "AVRCP: no messages back to back");

    __block BOOL closed = NO;
    a.closeHandler = ^{ closed = YES; };
    [c.feed close];
    spin(0.1);
    check(closed, "AVRCP: reports that the source closed the channel");
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        testSignaling();
        testSBC();
        testAVRCP();
        printf(fails ? "%d FAILED\n" : "all passed\n", fails);
    }
    return fails != 0;
}
