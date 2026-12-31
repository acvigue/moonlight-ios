//
//  RemoteWakeManager.h
//  Moonlight
//
//  Copyright (c) 2026 Moonlight Stream. All rights reserved.
//

#import "TemporaryHost.h"

NS_ASSUME_NONNULL_BEGIN

// Optional per-host HTTP request that is sent alongside Wake-on-LAN packets.
// This allows waking hosts that WoL can't reach (over the Internet, or via a
// KVM, smart plug, home automation system, etc).
@interface RemoteWakeConfig : NSObject

@property (nonatomic, copy) NSString *url;
@property (nonatomic, copy) NSString *method;  // Empty means POST
@property (nonatomic, copy) NSString *headers; // "Name: value" separated by newlines or '|'
@property (nonatomic, copy) NSString *body;

// Returns nil if the configuration is usable, otherwise a user-visible error
- (nullable NSString*) validate;

// Returns nil if the configuration is not valid
- (nullable NSURLRequest*) createRequest;

@end

@interface RemoteWakeManager : NSObject

// Returns nil if no remote wake request is configured for this host
+ (nullable RemoteWakeConfig*) configForHost:(TemporaryHost*)host;

// Passing nil (or a config without a URL) removes the host's configuration
+ (void) setConfig:(nullable RemoteWakeConfig*)config forHost:(TemporaryHost*)host;

// Sends the host's request. The completion handler is called on the main
// queue with nil on success or a user-visible error.
+ (void) wakeHost:(TemporaryHost*)host completion:(void (^)(NSString* _Nullable error))completion;

@end

NS_ASSUME_NONNULL_END
