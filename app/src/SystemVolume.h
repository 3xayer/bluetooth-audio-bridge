// The Mac output device in use, and its volume (what the menu bar volume and the keyboard's volume
// keys change). While the chosen device is gone (unplugged, switched off), that's the system default.
#import <Foundation/Foundation.h>

@interface BABSystemVolume : NSObject
// uid nil = follow the system default output. Both handlers run on the main queue: volumeHandler
// whenever the volume changes (from anywhere, including -setVolume:), deviceHandler when another
// device is in use than before.
- (instancetype)initWithDeviceUID:(NSString *)uid
                    volumeHandler:(void (^)(float volume))volumeHandler deviceHandler:(void (^)(void))deviceHandler;
@property(nonatomic, copy) NSString *deviceUID;             // the chosen device
@property(readonly, copy) NSString *activeDeviceUID;        // the chosen device if it's there, else nil (system default)
@property(nonatomic) float volume;              // 0..1; reads NAN if the device has no volume control
@property(readonly) BOOL settable;              // the device has a volume macOS can change
@end
