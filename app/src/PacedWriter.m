#import "PacedWriter.h"

static const int64_t kGapMs = 40;

@implementation BABPacedWriter {
    NSOutputStream *_stream;
    NSMutableArray<NSData *> *_queue;
    BOOL _waiting;
}

- (instancetype)initWithStream:(NSOutputStream *)stream {
    if ((self = [super init])) {
        _stream = stream;
        _queue = [NSMutableArray array];
    }
    return self;
}

- (void)send:(NSData *)message {
    if (!_stream) return;
    [_queue addObject:message];
    [self drain];
}

- (void)drain {
    if (_waiting || _queue.count == 0) return;
    NSData *m = _queue.firstObject;
    [_queue removeObjectAtIndex:0];
    [_stream write:m.bytes maxLength:m.length];
    _waiting = YES;
    __weak BABPacedWriter *ws = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, kGapMs * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        BABPacedWriter *s = ws;
        if (!s) return;
        s->_waiting = NO;
        [s drain];
    });
}

- (void)close {
    _stream = nil;
    [_queue removeAllObjects];
}

@end
