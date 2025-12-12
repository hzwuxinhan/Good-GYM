#import "GoodGymPoseEmitter.h"
#import <React/RCTLog.h>

@implementation GoodGymPoseEmitter

RCT_EXPORT_MODULE();

- (instancetype)init {
  if (self = [super init]) {
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(handleRep:) name:@"GoodGymPoseRepNotification" object:nil];
  }
  return self;
}

- (NSArray<NSString *> *)supportedEvents {
  return @[@"onRep"];
}

- (void)handleRep:(NSNotification *)note {
  if (note.userInfo) {
    [self sendEventWithName:@"onRep" body:note.userInfo];
  } else {
    [self sendEventWithName:@"onRep" body:@{}];
  }
}

RCT_EXPORT_METHOD(start) {
  dispatch_async(dispatch_get_main_queue(), ^{
    [[NSNotificationCenter defaultCenter] postNotificationName:@"GoodGymPoseStartNotification" object:nil];
  });
}

RCT_EXPORT_METHOD(stop) {
  dispatch_async(dispatch_get_main_queue(), ^{
    [[NSNotificationCenter defaultCenter] postNotificationName:@"GoodGymPoseStopNotification" object:nil];
  });
}

- (void)dealloc {
  [[NSNotificationCenter defaultCenter] removeObserver:self];
}

@end
