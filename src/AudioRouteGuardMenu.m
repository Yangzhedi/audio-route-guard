#import <Cocoa/Cocoa.h>
#import <CoreAudio/CoreAudio.h>
#include <unistd.h>

static NSString *const ARGGuardLabel = @"com.local.audio-route-guard";
static NSString *const ARGMenuLabel = @"com.local.audio-route-guard-menu";
static NSString *const ARGInputConfigKey = @"inputDeviceName";
static NSString *const ARGOutputConfigKey = @"outputDeviceName";

@interface ARGTaskResult : NSObject
@property(nonatomic) int status;
@property(nonatomic, copy) NSString *output;
@end

@implementation ARGTaskResult
@end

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

static NSString *ARGConfigPath(void) {
    return [ARGSupportDirectory() stringByAppendingPathComponent:@"config.plist"];
}

static NSString *ARGStatePath(void) {
    return [ARGSupportDirectory() stringByAppendingPathComponent:@"last-safe-output"];
}

static NSString *ARGHelperPath(void) {
    return [ARGSupportDirectory() stringByAppendingPathComponent:@"audio-route-guard"];
}

static NSString *ARGGuardPlistPath(void) {
    return [NSHomeDirectory() stringByAppendingPathComponent:@"Library/LaunchAgents/com.local.audio-route-guard.plist"];
}

static NSString *ARGMenuPlistPath(void) {
    return [NSHomeDirectory() stringByAppendingPathComponent:@"Library/LaunchAgents/com.local.audio-route-guard-menu.plist"];
}

static NSString *ARGLaunchDomain(void) {
    return [NSString stringWithFormat:@"gui/%d", getuid()];
}

static NSString *ARGGuardService(void) {
    return [NSString stringWithFormat:@"%@/%@", ARGLaunchDomain(), ARGGuardLabel];
}

static NSDictionary<NSString *, NSString *> *ARGReadConfiguration(void) {
    NSDictionary *config = [NSDictionary dictionaryWithContentsOfFile:ARGConfigPath()];
    return [config isKindOfClass:NSDictionary.class] ? config : @{};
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

static ARGDevice *ARGDeviceWithID(AudioDeviceID deviceID, NSArray<ARGDevice *> *devices) {
    for (ARGDevice *device in devices) {
        if (device.deviceID == deviceID) return device;
    }
    return nil;
}

static ARGDevice *ARGDeviceNamed(
    NSString *name,
    BOOL needsInput,
    BOOL needsOutput,
    NSArray<ARGDevice *> *devices
) {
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

static NSString *ARGCurrentDeviceName(
    AudioObjectPropertySelector selector,
    NSArray<ARGDevice *> *devices
) {
    ARGDevice *device = ARGDeviceWithID(ARGDefaultDevice(selector), devices);
    return device.name ?: @"不可用";
}

static NSArray<NSString *> *ARGNamesForDirection(
    NSArray<ARGDevice *> *devices,
    BOOL input
) {
    NSMutableOrderedSet<NSString *> *names = [NSMutableOrderedSet orderedSet];
    for (ARGDevice *device in devices) {
        if ((input && device.hasInput) || (!input && device.hasOutput)) {
            [names addObject:device.name];
        }
    }
    return [names.array sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
}

@interface AudioRouteGuardMenuDelegate : NSObject <NSApplicationDelegate, NSMenuDelegate>
@property(nonatomic, strong) NSStatusItem *statusItem;
@property(nonatomic, strong) NSMenuItem *modeItem;
@property(nonatomic, strong) NSMenuItem *inputItem;
@property(nonatomic, strong) NSMenuItem *outputItem;
@property(nonatomic, strong) NSMenuItem *messageItem;
@property(nonatomic, strong) NSMenuItem *inputChoiceItem;
@property(nonatomic, strong) NSMenuItem *outputChoiceItem;
@property(nonatomic, strong) NSMenu *inputChoiceMenu;
@property(nonatomic, strong) NSMenu *outputChoiceMenu;
@property(nonatomic, strong) NSMenuItem *toggleItem;
@property(nonatomic, strong) NSTimer *refreshTimer;
@property(nonatomic, strong) NSTimer *messageTimer;
@property(nonatomic) dispatch_queue_t workQueue;
@property(nonatomic) BOOL refreshInFlight;
@property(nonatomic) BOOL guardDisabled;
@property(nonatomic) BOOL guardLoaded;
@property(nonatomic, copy) NSString *configuredInputName;
@property(nonatomic, copy) NSString *configuredOutputName;
- (NSDictionary<NSString *, id> *)snapshot;
- (BOOL)setGuardEnabledSynchronously:(BOOL)enabled;
- (void)applySelectionNowPreferringConfiguredOutput:(BOOL)preferConfiguredOutput;
- (NSString *)correctRouteNow;
- (NSString *)correctRouteNowPreferringConfiguredOutput:(BOOL)preferConfiguredOutput;
@end

@implementation AudioRouteGuardMenuDelegate

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
    self.workQueue = dispatch_queue_create("com.local.audio-route-guard-menu.worker", DISPATCH_QUEUE_SERIAL);

    [self ensureConfigurationExists];
    [self installBundledHelperAndLaunchAgents];
    [self startInstalledGuardIfAppropriate];

    self.statusItem = [NSStatusBar.systemStatusBar statusItemWithLength:NSSquareStatusItemLength];
    self.statusItem.button.toolTip = @"Audio Route Guard";

    NSMenu *menu = [NSMenu new];
    menu.delegate = self;

    NSMenuItem *header = [[NSMenuItem alloc] initWithTitle:@"Audio Route Guard" action:nil keyEquivalent:@""];
    header.enabled = NO;
    [menu addItem:header];

    self.modeItem = [[NSMenuItem alloc] initWithTitle:@"状态：检查中…" action:nil keyEquivalent:@""];
    self.modeItem.enabled = NO;
    [menu addItem:self.modeItem];

    self.inputItem = [[NSMenuItem alloc] initWithTitle:@"输入：检查中…" action:nil keyEquivalent:@""];
    self.inputItem.enabled = NO;
    [menu addItem:self.inputItem];

    self.outputItem = [[NSMenuItem alloc] initWithTitle:@"输出：检查中…" action:nil keyEquivalent:@""];
    self.outputItem.enabled = NO;
    [menu addItem:self.outputItem];

    self.messageItem = [[NSMenuItem alloc] initWithTitle:@"" action:nil keyEquivalent:@""];
    self.messageItem.enabled = NO;
    self.messageItem.hidden = YES;
    [menu addItem:self.messageItem];

    [menu addItem:NSMenuItem.separatorItem];

    self.inputChoiceItem = [[NSMenuItem alloc] initWithTitle:@"首选麦克风：检查中…" action:nil keyEquivalent:@""];
    self.inputChoiceMenu = [NSMenu new];
    self.inputChoiceItem.submenu = self.inputChoiceMenu;
    [menu addItem:self.inputChoiceItem];

    self.outputChoiceItem = [[NSMenuItem alloc] initWithTitle:@"首选输出：检查中…" action:nil keyEquivalent:@""];
    self.outputChoiceMenu = [NSMenu new];
    self.outputChoiceItem.submenu = self.outputChoiceMenu;
    [menu addItem:self.outputChoiceItem];

    [menu addItem:NSMenuItem.separatorItem];

    self.toggleItem = [[NSMenuItem alloc] initWithTitle:@"暂停自动纠正"
                                                 action:@selector(toggleGuard:)
                                          keyEquivalent:@""];
    self.toggleItem.target = self;
    [menu addItem:self.toggleItem];

    NSMenuItem *correctItem = [[NSMenuItem alloc] initWithTitle:@"立即纠正"
                                                         action:@selector(correctNow:)
                                                  keyEquivalent:@""];
    correctItem.target = self;
    [menu addItem:correctItem];

    NSMenuItem *soundSettingsItem = [[NSMenuItem alloc] initWithTitle:@"打开声音设置…"
                                                                action:@selector(openSoundSettings:)
                                                         keyEquivalent:@""];
    soundSettingsItem.target = self;
    [menu addItem:soundSettingsItem];

    [menu addItem:NSMenuItem.separatorItem];

    NSMenuItem *quitItem = [[NSMenuItem alloc] initWithTitle:@"退出菜单栏（自动纠正继续）"
                                                      action:@selector(quitMenu:)
                                               keyEquivalent:@"q"];
    quitItem.target = self;
    [menu addItem:quitItem];

    self.statusItem.menu = menu;
    [self updateIcon:@"waveform.circle" accessibility:@"正在检查音频路由"];
    [self refreshStatus];

    self.refreshTimer = [NSTimer scheduledTimerWithTimeInterval:2.0
                                                         target:self
                                                       selector:@selector(refreshStatus)
                                                       userInfo:nil
                                                        repeats:YES];
}

- (void)menuWillOpen:(NSMenu *)menu {
    [self refreshStatus];
}

- (void)updateIcon:(NSString *)symbolName accessibility:(NSString *)description {
    NSImage *image = [NSImage imageWithSystemSymbolName:symbolName accessibilityDescription:description];
    image.template = YES;
    self.statusItem.button.image = image;
}

- (ARGTaskResult *)run:(NSString *)path arguments:(NSArray<NSString *> *)arguments {
    ARGTaskResult *result = [ARGTaskResult new];
    NSTask *task = [NSTask new];
    NSPipe *pipe = [NSPipe pipe];
    task.executableURL = [NSURL fileURLWithPath:path];
    task.arguments = arguments;
    task.standardOutput = pipe;
    task.standardError = pipe;

    @try {
        NSError *error = nil;
        if (![task launchAndReturnError:&error]) {
            result.status = -1;
            result.output = error.localizedDescription ?: @"命令执行失败";
            return result;
        }
        [task waitUntilExit];
        NSData *data = [pipe.fileHandleForReading readDataToEndOfFile];
        result.status = task.terminationStatus;
        NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"";
        result.output = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    } @catch (NSException *exception) {
        result.status = -1;
        result.output = exception.reason ?: @"命令执行失败";
    }
    return result;
}

- (void)ensureConfigurationExists {
    NSFileManager *manager = NSFileManager.defaultManager;
    [manager createDirectoryAtPath:ARGSupportDirectory()
       withIntermediateDirectories:YES
                        attributes:nil
                             error:nil];
    if ([manager fileExistsAtPath:ARGConfigPath()]) return;

    NSArray<ARGDevice *> *devices = ARGDevices();
    NSString *currentInput = ARGCurrentDeviceName(
        kAudioHardwarePropertyDefaultInputDevice,
        devices
    );
    NSString *currentOutput = ARGCurrentDeviceName(
        kAudioHardwarePropertyDefaultOutputDevice,
        devices
    );
    if ([currentInput isEqualToString:@"不可用"]) currentInput = @"";
    if ([currentOutput isEqualToString:@"不可用"]) currentOutput = @"";

    NSDictionary *config = @{
        ARGInputConfigKey: currentInput,
        ARGOutputConfigKey: currentOutput
    };
    [config writeToFile:ARGConfigPath() atomically:YES];
}

- (void)installBundledHelperAndLaunchAgents {
    NSFileManager *manager = NSFileManager.defaultManager;
    [manager createDirectoryAtPath:ARGSupportDirectory()
       withIntermediateDirectories:YES
                        attributes:nil
                             error:nil];
    NSString *launchAgents = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/LaunchAgents"];
    [manager createDirectoryAtPath:launchAgents
       withIntermediateDirectories:YES
                        attributes:nil
                             error:nil];

    NSString *bundledHelper = [NSBundle.mainBundle pathForResource:@"audio-route-guard" ofType:nil];
    NSData *helperData = bundledHelper.length > 0 ? [NSData dataWithContentsOfFile:bundledHelper] : nil;
    if (helperData.length > 0 && [helperData writeToFile:ARGHelperPath() atomically:YES]) {
        [manager setAttributes:@{NSFilePosixPermissions: @0755}
                 ofItemAtPath:ARGHelperPath()
                        error:nil];
    }

    NSDictionary *guardPlist = @{
        @"Label": ARGGuardLabel,
        @"ProgramArguments": @[ARGHelperPath()],
        @"RunAtLoad": @YES,
        @"KeepAlive": @YES,
        @"ProcessType": @"Interactive",
        @"LimitLoadToSessionType": @"Aqua",
        @"StandardOutPath": @"/tmp/com.local.audio-route-guard.stdout.log",
        @"StandardErrorPath": @"/tmp/com.local.audio-route-guard.stderr.log"
    };
    [guardPlist writeToFile:ARGGuardPlistPath() atomically:YES];

    NSDictionary *menuPlist = @{
        @"Label": ARGMenuLabel,
        @"ProgramArguments": @[@"/usr/bin/open", @"-gj", NSBundle.mainBundle.bundlePath],
        @"RunAtLoad": @YES,
        @"ProcessType": @"Interactive",
        @"LimitLoadToSessionType": @"Aqua",
        @"StandardOutPath": @"/tmp/com.local.audio-route-guard-menu.stdout.log",
        @"StandardErrorPath": @"/tmp/com.local.audio-route-guard-menu.stderr.log"
    };
    [menuPlist writeToFile:ARGMenuPlistPath() atomically:YES];
}

- (BOOL)isGuardDisabled {
    ARGTaskResult *result = [self run:@"/bin/launchctl"
                            arguments:@[@"print-disabled", ARGLaunchDomain()]];
    NSString *booleanNeedle = [NSString stringWithFormat:@"\"%@\" => true", ARGGuardLabel];
    NSString *wordNeedle = [NSString stringWithFormat:@"\"%@\" => disabled", ARGGuardLabel];
    return [result.output containsString:booleanNeedle] || [result.output containsString:wordNeedle];
}

- (void)startInstalledGuardIfAppropriate {
    if ([self isGuardDisabled]) return;
    if ([self run:@"/bin/launchctl" arguments:@[@"print", ARGGuardService()]].status != 0) {
        [self run:@"/bin/launchctl"
        arguments:@[@"bootstrap", ARGLaunchDomain(), ARGGuardPlistPath()]];
    }
    [self run:@"/bin/launchctl" arguments:@[@"kickstart", @"-k", ARGGuardService()]];
}

- (NSDictionary<NSString *, id> *)snapshot {
    BOOL disabled = [self isGuardDisabled];
    BOOL loaded = [self run:@"/bin/launchctl" arguments:@[@"print", ARGGuardService()]].status == 0;
    NSArray<ARGDevice *> *devices = ARGDevices();
    NSDictionary *config = ARGReadConfiguration();
    NSString *configuredInput = [config[ARGInputConfigKey] isKindOfClass:NSString.class]
        ? config[ARGInputConfigKey]
        : @"";
    NSString *configuredOutput = [config[ARGOutputConfigKey] isKindOfClass:NSString.class]
        ? config[ARGOutputConfigKey]
        : @"";

    return @{
        @"disabled": @(disabled),
        @"loaded": @(loaded),
        @"input": ARGCurrentDeviceName(kAudioHardwarePropertyDefaultInputDevice, devices),
        @"output": ARGCurrentDeviceName(kAudioHardwarePropertyDefaultOutputDevice, devices),
        @"inputs": ARGNamesForDirection(devices, YES),
        @"outputs": ARGNamesForDirection(devices, NO),
        @"configuredInput": configuredInput ?: @"",
        @"configuredOutput": configuredOutput ?: @""
    };
}

- (void)refreshStatus {
    if (self.refreshInFlight) return;
    self.refreshInFlight = YES;
    dispatch_async(self.workQueue, ^{
        NSDictionary<NSString *, id> *snapshot = [self snapshot];
        dispatch_async(dispatch_get_main_queue(), ^{
            self.guardDisabled = [snapshot[@"disabled"] boolValue];
            self.guardLoaded = [snapshot[@"loaded"] boolValue];
            self.configuredInputName = snapshot[@"configuredInput"];
            self.configuredOutputName = snapshot[@"configuredOutput"];
            NSString *input = snapshot[@"input"];
            NSString *output = snapshot[@"output"];

            if (self.guardDisabled) {
                self.modeItem.title = @"状态：已暂停";
                self.toggleItem.title = @"启用自动纠正";
                [self updateIcon:@"mic.slash.circle" accessibility:@"音频自动纠正已暂停"];
            } else if (self.guardLoaded) {
                self.modeItem.title = @"状态：已启用";
                self.toggleItem.title = @"暂停自动纠正";
                [self updateIcon:@"mic.circle.fill" accessibility:@"音频自动纠正已启用"];
            } else {
                self.modeItem.title = @"状态：未运行";
                self.toggleItem.title = @"启用自动纠正";
                [self updateIcon:@"exclamationmark.triangle" accessibility:@"音频自动纠正未运行"];
            }

            self.inputItem.title = [NSString stringWithFormat:@"输入：%@", input];
            self.outputItem.title = [NSString stringWithFormat:@"输出：%@", output];
            self.statusItem.button.toolTip = [NSString stringWithFormat:@"输入：%@\n输出：%@", input, output];
            [self rebuildChoiceMenusWithInputs:snapshot[@"inputs"] outputs:snapshot[@"outputs"]];

            BOOL routeIsNowCorrect = self.configuredInputName.length > 0 &&
                [input isEqualToString:self.configuredInputName] &&
                ![output isEqualToString:self.configuredInputName];
            if (routeIsNowCorrect && [self.messageItem.title hasPrefix:@"未发现"]) {
                [self showMessage:@""];
            }
            self.refreshInFlight = NO;
        });
    });
}

- (void)rebuildChoiceMenusWithInputs:(NSArray<NSString *> *)inputs
                              outputs:(NSArray<NSString *> *)outputs {
    NSString *inputSummary = self.configuredInputName.length > 0 ? self.configuredInputName : @"未选择";
    NSString *outputSummary = self.configuredOutputName.length > 0 ? self.configuredOutputName : @"自动选择";
    self.inputChoiceItem.title = [NSString stringWithFormat:@"首选麦克风：%@", inputSummary];
    self.outputChoiceItem.title = [NSString stringWithFormat:@"备用输出：%@", outputSummary];

    [self.inputChoiceMenu removeAllItems];
    NSMenuItem *noInput = [[NSMenuItem alloc] initWithTitle:@"不指定（停止路由纠正）"
                                                     action:@selector(selectInputDevice:)
                                              keyEquivalent:@""];
    noInput.target = self;
    noInput.representedObject = @"";
    noInput.state = self.configuredInputName.length == 0 ? NSControlStateValueOn : NSControlStateValueOff;
    [self.inputChoiceMenu addItem:noInput];
    [self.inputChoiceMenu addItem:NSMenuItem.separatorItem];
    for (NSString *name in inputs) {
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:name
                                                     action:@selector(selectInputDevice:)
                                              keyEquivalent:@""];
        item.target = self;
        item.representedObject = name;
        item.state = [name isEqualToString:self.configuredInputName]
            ? NSControlStateValueOn
            : NSControlStateValueOff;
        [self.inputChoiceMenu addItem:item];
    }
    if (inputs.count == 0) {
        NSMenuItem *empty = [[NSMenuItem alloc] initWithTitle:@"未发现输入设备" action:nil keyEquivalent:@""];
        empty.enabled = NO;
        [self.inputChoiceMenu addItem:empty];
    }

    [self.outputChoiceMenu removeAllItems];
    NSMenuItem *followOutput = [[NSMenuItem alloc] initWithTitle:@"保留麦克风接入前的输出（推荐）"
                                                          action:@selector(selectOutputDevice:)
                                                   keyEquivalent:@""];
    followOutput.target = self;
    followOutput.representedObject = @"";
    followOutput.state = self.configuredOutputName.length == 0
        ? NSControlStateValueOn
        : NSControlStateValueOff;
    [self.outputChoiceMenu addItem:followOutput];
    [self.outputChoiceMenu addItem:NSMenuItem.separatorItem];
    for (NSString *name in outputs) {
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:name
                                                     action:@selector(selectOutputDevice:)
                                              keyEquivalent:@""];
        item.target = self;
        item.representedObject = name;
        item.state = [name isEqualToString:self.configuredOutputName]
            ? NSControlStateValueOn
            : NSControlStateValueOff;
        [self.outputChoiceMenu addItem:item];
    }
    if (outputs.count == 0) {
        NSMenuItem *empty = [[NSMenuItem alloc] initWithTitle:@"未发现输出设备" action:nil keyEquivalent:@""];
        empty.enabled = NO;
        [self.outputChoiceMenu addItem:empty];
    }
}

- (void)showMessage:(NSString *)message {
    [self.messageTimer invalidate];
    self.messageTimer = nil;
    self.messageItem.title = message ?: @"";
    self.messageItem.hidden = message.length == 0;
    if (message.length > 0) {
        __weak typeof(self) weakSelf = self;
        self.messageTimer = [NSTimer scheduledTimerWithTimeInterval:5.0
                                                           repeats:NO
                                                             block:^(__unused NSTimer *timer) {
            [weakSelf showMessage:@""];
        }];
    }
}

- (BOOL)writeConfiguredInput:(NSString *)input output:(NSString *)output {
    NSDictionary *config = @{
        ARGInputConfigKey: input ?: @"",
        ARGOutputConfigKey: output ?: @""
    };
    return [config writeToFile:ARGConfigPath() atomically:YES];
}

- (void)selectInputDevice:(NSMenuItem *)sender {
    NSString *name = [sender.representedObject isKindOfClass:NSString.class] ? sender.representedObject : @"";
    if (![self writeConfiguredInput:name output:self.configuredOutputName ?: @""]) {
        [self showMessage:@"保存麦克风选择失败"];
        return;
    }
    self.configuredInputName = name;
    [self showMessage:name.length > 0
        ? [NSString stringWithFormat:@"已选择麦克风：%@", name]
        : @"已停止路由纠正"];
    [self applySelectionNow];
}

- (void)selectOutputDevice:(NSMenuItem *)sender {
    NSString *name = [sender.representedObject isKindOfClass:NSString.class] ? sender.representedObject : @"";
    if (![self writeConfiguredInput:self.configuredInputName ?: @"" output:name]) {
        [self showMessage:@"保存输出选择失败"];
        return;
    }
    self.configuredOutputName = name;
    [self showMessage:name.length > 0
        ? [NSString stringWithFormat:@"已选择备用输出：%@", name]
        : @"将保留麦克风接入前的输出"];
    [self applySelectionNowPreferringConfiguredOutput:name.length > 0];
}

- (void)applySelectionNow {
    [self applySelectionNowPreferringConfiguredOutput:NO];
}

- (void)applySelectionNowPreferringConfiguredOutput:(BOOL)preferConfiguredOutput {
    dispatch_async(self.workQueue, ^{
        [NSThread sleepForTimeInterval:0.15];
        NSString *message = [self correctRouteNowPreferringConfiguredOutput:preferConfiguredOutput];
        dispatch_async(dispatch_get_main_queue(), ^{
            [self showMessage:message];
            self.refreshInFlight = NO;
            [self refreshStatus];
        });
    });
}

- (void)toggleGuard:(NSMenuItem *)sender {
    BOOL shouldEnable = self.guardDisabled || !self.guardLoaded;
    self.toggleItem.enabled = NO;
    [self showMessage:shouldEnable ? @"正在启用…" : @"正在暂停…"];

    dispatch_async(self.workQueue, ^{
        [self setGuardEnabledSynchronously:shouldEnable];
        [NSThread sleepForTimeInterval:0.5];
        dispatch_async(dispatch_get_main_queue(), ^{
            self.toggleItem.enabled = YES;
            [self showMessage:shouldEnable ? @"已启用自动纠正" : @"已暂停自动纠正"];
            self.refreshInFlight = NO;
            [self refreshStatus];
        });
    });
}

- (BOOL)setGuardEnabledSynchronously:(BOOL)enabled {
    if (enabled) {
        [self run:@"/bin/launchctl" arguments:@[@"enable", ARGGuardService()]];
        if ([self run:@"/bin/launchctl" arguments:@[@"print", ARGGuardService()]].status != 0) {
            [self run:@"/bin/launchctl"
            arguments:@[@"bootstrap", ARGLaunchDomain(), ARGGuardPlistPath()]];
        }
        [self run:@"/bin/launchctl" arguments:@[@"kickstart", @"-k", ARGGuardService()]];
        return YES;
    }

    [self run:@"/bin/launchctl" arguments:@[@"disable", ARGGuardService()]];
    [self run:@"/bin/launchctl" arguments:@[@"bootout", ARGGuardService()]];
    return YES;
}

- (NSString *)correctRouteNow {
    return [self correctRouteNowPreferringConfiguredOutput:NO];
}

- (NSString *)correctRouteNowPreferringConfiguredOutput:(BOOL)preferConfiguredOutput {
    NSDictionary *config = ARGReadConfiguration();
    NSString *inputName = [config[ARGInputConfigKey] isKindOfClass:NSString.class]
        ? config[ARGInputConfigKey]
        : @"";
    NSString *outputName = [config[ARGOutputConfigKey] isKindOfClass:NSString.class]
        ? config[ARGOutputConfigKey]
        : @"";
    if (inputName.length == 0) return @"请先选择麦克风";
    if (outputName.length > 0 && [outputName isEqualToString:inputName]) {
        return @"麦克风和输出不能选择同一设备";
    }

    NSArray<ARGDevice *> *devices = ARGDevices();
    ARGDevice *inputDevice = ARGDeviceNamed(inputName, YES, NO, devices);
    if (inputDevice == nil) {
        return [NSString stringWithFormat:@"未发现麦克风：%@", inputName];
    }

    BOOL inputChanged = ARGDefaultDevice(kAudioHardwarePropertyDefaultInputDevice) == inputDevice.deviceID ||
        ARGSetDefaultDevice(inputDevice.deviceID, kAudioHardwarePropertyDefaultInputDevice);

    ARGDevice *currentOutput = ARGDeviceWithID(
        ARGDefaultDevice(kAudioHardwarePropertyDefaultOutputDevice),
        devices
    );
    ARGDevice *targetOutput = nil;
    BOOL preferredOutputMissing = NO;
    if (outputName.length > 0) {
        preferredOutputMissing = ARGDeviceNamed(outputName, NO, YES, devices) == nil;
    }

    if (preferConfiguredOutput && outputName.length > 0) {
        targetOutput = ARGDeviceNamed(outputName, NO, YES, devices);
    }

    if (targetOutput == nil && currentOutput != nil && currentOutput.hasOutput &&
        ![currentOutput.name isEqualToString:inputName]) {
        targetOutput = currentOutput;
    }
    if (targetOutput == nil) {
        NSString *remembered = [[NSString stringWithContentsOfFile:ARGStatePath()
                                                           encoding:NSUTF8StringEncoding
                                                              error:nil]
            stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: @"";
        if (![remembered isEqualToString:inputName]) {
            targetOutput = ARGDeviceNamed(remembered, NO, YES, devices);
        }
    }
    if (targetOutput == nil && outputName.length > 0) {
        targetOutput = ARGDeviceNamed(outputName, NO, YES, devices);
    }
    if (targetOutput == nil) {
        for (ARGDevice *device in devices) {
            if (device.hasOutput && ![device.name isEqualToString:inputName]) {
                targetOutput = device;
                break;
            }
        }
    }

    if (targetOutput != nil) {
        ARGSetDefaultDevice(targetOutput.deviceID, kAudioHardwarePropertyDefaultOutputDevice);
        ARGSetDefaultDevice(targetOutput.deviceID, kAudioHardwarePropertyDefaultSystemOutputDevice);
        [[targetOutput.name stringByAppendingString:@"\n"]
            writeToFile:ARGStatePath()
            atomically:YES
            encoding:NSUTF8StringEncoding
            error:nil];
    }

    NSArray<ARGDevice *> *verifiedDevices = ARGDevices();
    NSString *verifiedInput = ARGCurrentDeviceName(
        kAudioHardwarePropertyDefaultInputDevice,
        verifiedDevices
    );
    NSString *verifiedOutput = ARGCurrentDeviceName(
        kAudioHardwarePropertyDefaultOutputDevice,
        verifiedDevices
    );
    BOOL routeCorrect = inputChanged && [verifiedInput isEqualToString:inputName] &&
        ![verifiedOutput isEqualToString:inputName] && ![verifiedOutput isEqualToString:@"不可用"];
    if (!routeCorrect) return @"纠正未完成，请检查设备连接";

    if (preferredOutputMissing) {
        return [NSString stringWithFormat:@"路由正常：%@ 输入，%@ 输出（备用输出未连接）",
                                          inputName, verifiedOutput];
    }
    return [NSString stringWithFormat:@"路由正常：%@ 输入，%@ 输出", inputName, verifiedOutput];
}

- (void)correctNow:(NSMenuItem *)sender {
    sender.enabled = NO;
    [self showMessage:@"正在纠正…"];
    dispatch_async(self.workQueue, ^{
        NSString *message = [self correctRouteNow];
        dispatch_async(dispatch_get_main_queue(), ^{
            sender.enabled = YES;
            [self showMessage:message];
            self.refreshInFlight = NO;
            [self refreshStatus];
        });
    });
}

- (void)openSoundSettings:(NSMenuItem *)sender {
    NSURL *URL = [NSURL URLWithString:@"x-apple.systempreferences:com.apple.Sound-Settings.extension"];
    [NSWorkspace.sharedWorkspace openURL:URL];
}

- (void)quitMenu:(NSMenuItem *)sender {
    [NSApp terminate:nil];
}

@end

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc == 2) {
            NSString *command = [NSString stringWithUTF8String:argv[1]];
            AudioRouteGuardMenuDelegate *controller = [AudioRouteGuardMenuDelegate new];
            if ([command isEqualToString:@"--pause"]) {
                [controller setGuardEnabledSynchronously:NO];
                puts("自动纠正已暂停");
                return 0;
            }
            if ([command isEqualToString:@"--enable"]) {
                [controller setGuardEnabledSynchronously:YES];
                puts("自动纠正已启用");
                return 0;
            }
            if ([command isEqualToString:@"--correct"]) {
                puts([controller correctRouteNow].UTF8String);
                return 0;
            }
            if ([command isEqualToString:@"--status"]) {
                NSDictionary<NSString *, id> *snapshot = [controller snapshot];
                NSString *configuredInput = [snapshot[@"configuredInput"] length] > 0
                    ? snapshot[@"configuredInput"]
                    : @"未选择";
                NSString *configuredOutput = [snapshot[@"configuredOutput"] length] > 0
                    ? snapshot[@"configuredOutput"]
                    : @"自动选择";
                printf("状态：%s\n输入：%s\n输出：%s\n首选麦克风：%s\n备用输出：%s\n",
                       [snapshot[@"disabled"] boolValue] ? "已暂停" :
                           ([snapshot[@"loaded"] boolValue] ? "已启用" : "未运行"),
                       [snapshot[@"input"] UTF8String],
                       [snapshot[@"output"] UTF8String],
                       configuredInput.UTF8String,
                       configuredOutput.UTF8String);
                return 0;
            }
        }

        NSApplication *application = NSApplication.sharedApplication;
        AudioRouteGuardMenuDelegate *delegate = [AudioRouteGuardMenuDelegate new];
        application.delegate = delegate;
        [application run];
    }
    return 0;
}
