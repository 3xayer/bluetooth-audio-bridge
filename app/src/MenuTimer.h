// A main-run-loop timer that also fires while a menu is open. Timers made with
// +scheduledTimerWithTimeInterval: don't, and the app's menu stays open after most clicks.
#pragma once
#import <Foundation/Foundation.h>

static inline NSTimer *BABTimer(NSTimeInterval interval, BOOL repeats, void (^block)(NSTimer *t)) {
    NSTimer *t = [NSTimer timerWithTimeInterval:interval repeats:repeats block:block];
    [NSRunLoop.mainRunLoop addTimer:t forMode:NSRunLoopCommonModes];
    return t;
}
