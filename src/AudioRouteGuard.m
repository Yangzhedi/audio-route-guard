#import <CoreAudio/CoreAudio.h>
#import <Foundation/Foundation.h>

static NSString *const ARGInputConfigKey = @"inputDeviceName";
static NSString *const ARGOutputConfigKey = @"outputDeviceName";

@interface ARGDevice : NSObject
@property(nonatomic) AudioDeviceID deviceID;
@property(nonatomic, copy) NSString *name;
@property(nonatomic) BOOL hasInput;
@property(nonatomic) BOOL hasOutput;
@end

@implementation ARGDevice
@end

static NSString *ARGSupportDirectory(void) {
    return [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/AudioRouteGuard"];
}

static AudioObjectPropertyAddress ARGAddress(
    AudioObjectPropertySelector selector,
    AudioObjectPropertyScope scope
) {
    AudioObjectPropertyAddress address = {
        selector,
        scope,
        kAudioObjectPropertyElementMain
    };
    return address;
}

static NSString *ARGDeviceName(AudioDeviceID deviceID) {
    AudioObjectPropertyAddress address = ARGAddress(
        kAudioObjectPropertyName,
        kAudioObjectPropertyScopeGlobal
    );
    CFStringRef name = NULL;
    UInt32 size = sizeof(name);
    OSStatus status = AudioObjectGetPropertyData(deviceID, &address, 0, NULL, &size, &name);
    if (status != noErr || name == NULL) return nil;
    return CFBridgingRelease(name);
}

static BOOL ARGHasStreams(AudioDeviceID deviceID, AudioObjectPropertyScope scope) {
    AudioObjectPropertyAddress address = ARGAddress(kAudioDevicePropertyStreams, scope);
    UInt32 size = 0;
    return AudioObjectGetPropertyDataSize(deviceID, &address, 0, NULL, &size) == noErr && size > 0;
}

static NSArray<ARGDevice *> *ARGDevices(void) {
    AudioObjectPropertyAddress address = ARGAddress(
        kAudioHardwarePropertyDevices,
        kAudioObjectPropertyScopeGlobal
    );
    UInt32 size = 0;
    if (AudioObjectGetPropertyDataSize(kAudioObjectSystemObject, &address, 0, NULL, &size) != noErr ||
        size == 0) {
        return @[];
    }

    AudioDeviceID *deviceIDs = malloc(size);
    if (deviceIDs == NULL) return @[];
    OSStatus status = AudioObjectGetPropertyData(
        kAudioObjectSystemObject,
        &address,
        0,
        NULL,
        &size,
        deviceIDs
    );
    if (status != noErr) {
        free(deviceIDs);
        return @[];
    }

    NSUInteger count = size / sizeof(AudioDeviceID);
    NSMutableArray<ARGDevice *> *devices = [NSMutableArray arrayWithCapacity:count];
    for (NSUInteger index = 0; index < count; index++) {
        NSString *name = ARGDeviceName(deviceIDs[index]);
        if (name.length == 0) continue;
        ARGDevice *device = [ARGDevice new];
        device.deviceID = deviceIDs[index];
        device.name = name;
        device.hasInput = ARGHasStreams(device.deviceID, kAudioDevicePropertyScopeInput);
        device.hasOutput = ARGHasStreams(device.deviceID, kAudioDevicePropertyScopeOutput);
        [devices addObject:device];
    }
    free(deviceIDs);
    return devices;
}

static AudioDeviceID ARGDefaultDevice(AudioObjectPropertySelector selector) {
    AudioObjectPropertyAddress address = ARGAddress(selector, kAudioObjectPropertyScopeGlobal);
    AudioDeviceID deviceID = kAudioObjectUnknown;
    UInt32 size = sizeof(deviceID);
    OSStatus status = AudioObjectGetPropertyData(
        kAudioObjectSystemObject,
        &address,
        0,
        NULL,
        &size,
        &deviceID
    );
    return status == noErr ? deviceID : kAudioObjectUnknown;
}

static BOOL ARGSetDefaultDevice(
    AudioDeviceID deviceID,
    AudioObjectPropertySelector selector
) {
    AudioObjectPropertyAddress address = ARGAddress(selector, kAudioObjectPropertyScopeGlobal);
    UInt32 size = sizeof(deviceID);
    return AudioObjectSetPropertyData(
        kAudioObjectSystemObject,
        &address,
        0,
        NULL,
        size,
        &deviceID
    ) == noErr;
}

@interface AudioRouteGuard : NSObject
@property(nonatomic, copy) NSString *inputName;
@property(nonatomic, copy) NSString *preferredOutputName;
@property(nonatomic, strong) NSURL *configURL;
@property(nonatomic, strong) NSURL *stateURL;
@property(nonatomic, copy) NSString *lastSavedOutput;
- (void)reconcile;
@end

@implementation AudioRouteGuard

- (instancetype)init {
    self = [super init];
    if (self) {
        NSString *supportPath = ARGSupportDirectory();
        [[NSFileManager defaultManager]
            createDirectoryAtPath:supportPath
            withIntermediateDirectories:YES
            attributes:nil
            error:nil];
        _configURL = [NSURL fileURLWithPath:[supportPath stringByAppendingPathComponent:@"config.plist"]];
        _stateURL = [NSURL fileURLWithPath:[supportPath stringByAppendingPathComponent:@"last-safe-output"]];
        NSString *saved = [NSString stringWithContentsOfURL:_stateURL
                                                   encoding:NSUTF8StringEncoding
                                                      error:nil];
        _lastSavedOutput = saved == nil
            ? @""
            : [saved stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        [self reloadConfiguration];
    }
    return self;
}

- (void)reloadConfiguration {
    NSDictionary *config = [NSDictionary dictionaryWithContentsOfURL:self.configURL] ?: @{};
    NSString *input = [config[ARGInputConfigKey] isKindOfClass:NSString.class]
        ? config[ARGInputConfigKey]
        : @"";
    NSString *output = [config[ARGOutputConfigKey] isKindOfClass:NSString.class]
        ? config[ARGOutputConfigKey]
        : @"";
    self.inputName = input ?: @"";
    self.preferredOutputName = output ?: @"";
}

- (void)log:(NSString *)message {
    NSString *timestamp = [NSISO8601DateFormatter.new stringFromDate:NSDate.date];
    fprintf(stdout, "%s %s\n", timestamp.UTF8String, message.UTF8String);
    fflush(stdout);
}

- (void)rememberOutput:(NSString *)name {
    if (name.length == 0 || [name isEqualToString:self.inputName] ||
        [name isEqualToString:self.lastSavedOutput]) {
        return;
    }
    NSError *error = nil;
    BOOL written = [[name stringByAppendingString:@"\n"]
        writeToURL:self.stateURL
        atomically:YES
        encoding:NSUTF8StringEncoding
        error:&error];
    if (written) {
        self.lastSavedOutput = name;
    } else {
        [self log:[NSString stringWithFormat:@"Could not save output state: %@", error.localizedDescription]];
    }
}

- (ARGDevice *)deviceWithID:(AudioDeviceID)deviceID devices:(NSArray<ARGDevice *> *)devices {
    for (ARGDevice *device in devices) {
        if (device.deviceID == deviceID) return device;
    }
    return nil;
}

- (ARGDevice *)deviceNamed:(NSString *)name
                    input:(BOOL)needsInput
                   output:(BOOL)needsOutput
                  devices:(NSArray<ARGDevice *> *)devices {
    if (name.length == 0) return nil;
    for (ARGDevice *device in devices) {
        if ([device.name isEqualToString:name] &&
            (!needsInput || device.hasInput) &&
            (!needsOutput || device.hasOutput)) {
            return device;
        }
    }
    return nil;
}

- (ARGDevice *)safeOutputNamed:(NSString *)name devices:(NSArray<ARGDevice *> *)devices {
    if (name.length == 0 || [name isEqualToString:self.inputName]) return nil;
    return [self deviceNamed:name input:NO output:YES devices:devices];
}

- (BOOL)isSafeOutput:(ARGDevice *)device inputSideOutput:(ARGDevice *)inputSideOutput {
    return device != nil && device.hasOutput &&
        ![device.name isEqualToString:self.inputName] &&
        (inputSideOutput == nil || device.deviceID != inputSideOutput.deviceID);
}

- (void)reconcile {
    @autoreleasepool {
        [self reloadConfiguration];
        if (self.inputName.length == 0) return;
        if (self.preferredOutputName.length > 0 &&
            [self.preferredOutputName isEqualToString:self.inputName]) {
            return;
        }

        NSArray<ARGDevice *> *devices = ARGDevices();
        if (devices.count == 0) return;

        AudioDeviceID outputID = ARGDefaultDevice(kAudioHardwarePropertyDefaultOutputDevice);
        AudioDeviceID systemOutputID = ARGDefaultDevice(kAudioHardwarePropertyDefaultSystemOutputDevice);
        ARGDevice *currentOutput = [self deviceWithID:outputID devices:devices];

        // Observe the active output even while the protected microphone is disconnected.
        // This captures the headphones the user connected before turning on the microphone.
        if (currentOutput != nil && currentOutput.hasOutput &&
            ![currentOutput.name isEqualToString:self.inputName]) {
            [self rememberOutput:currentOutput.name];
        }

        ARGDevice *protectedInput = [self deviceNamed:self.inputName
                                                input:YES
                                               output:NO
                                              devices:devices];
        if (protectedInput == nil) return;

        if (ARGDefaultDevice(kAudioHardwarePropertyDefaultInputDevice) != protectedInput.deviceID &&
            ARGSetDefaultDevice(protectedInput.deviceID, kAudioHardwarePropertyDefaultInputDevice)) {
            [self log:[NSString stringWithFormat:@"Input switched to %@", self.inputName]];
        }

        ARGDevice *inputSideOutput = [self deviceNamed:self.inputName
                                                 input:NO
                                                output:YES
                                               devices:devices];
        if (inputSideOutput == nil) return;

        BOOL outputWasStolen = outputID == inputSideOutput.deviceID;
        BOOL systemOutputWasStolen = systemOutputID == inputSideOutput.deviceID;
        if (!outputWasStolen && !systemOutputWasStolen) return;

        ARGDevice *target = nil;
        if (!outputWasStolen && currentOutput != nil && currentOutput.hasOutput &&
            currentOutput.deviceID != inputSideOutput.deviceID) {
            target = currentOutput;
        }
        if (target == nil) {
            // The most recently active non-microphone output is the primary recovery
            // target. The configured output is only a fallback when that device is gone.
            target = [self safeOutputNamed:self.lastSavedOutput devices:devices];
        }
        if (target == nil) {
            target = [self safeOutputNamed:self.preferredOutputName devices:devices];
        }
        if (target == nil) {
            ARGDevice *currentSystemOutput = [self deviceWithID:systemOutputID devices:devices];
            if ([self isSafeOutput:currentSystemOutput inputSideOutput:inputSideOutput]) {
                target = currentSystemOutput;
            }
        }
        if (target == nil) {
            for (ARGDevice *device in devices) {
                if (device.hasOutput && device.deviceID != inputSideOutput.deviceID) {
                    target = device;
                    break;
                }
            }
        }
        if (target == nil) return;

        BOOL changed = NO;
        if (outputWasStolen) {
            changed = ARGSetDefaultDevice(target.deviceID, kAudioHardwarePropertyDefaultOutputDevice) || changed;
        }
        if (systemOutputWasStolen) {
            changed = ARGSetDefaultDevice(target.deviceID, kAudioHardwarePropertyDefaultSystemOutputDevice) || changed;
        }
        if (changed) {
            [self rememberOutput:target.name];
            [self log:[NSString stringWithFormat:@"Output restored to %@", target.name]];
        }
    }
}

@end

int main(void) {
    @autoreleasepool {
        AudioRouteGuard *routeGuard = [AudioRouteGuard new];
        [routeGuard reconcile];
        [NSTimer scheduledTimerWithTimeInterval:1.0
                                        repeats:YES
                                          block:^(__unused NSTimer *timer) {
            [routeGuard reconcile];
        }];
        [NSRunLoop.currentRunLoop run];
    }
    return 0;
}
