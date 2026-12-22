// Writes messages to an L2CAP channel's stream one at a time, with a short gap in between.
// The channel is a byte stream: messages written back to back reach the source as one L2CAP packet,
// which it rejects as a single malformed message (AVDTP: BAD_LENGTH, AVRCP: invalid command).
#import <Foundation/Foundation.h>

@interface BABPacedWriter : NSObject   // main thread only
- (instancetype)initWithStream:(NSOutputStream *)stream;
- (void)send:(NSData *)message;
- (void)close;   // drops whatever is still queued; doesn't close the stream
@end
