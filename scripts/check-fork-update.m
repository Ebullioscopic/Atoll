// Pointer-free Sparkle update acceptance harness for the iuin8/Atoll fork.
// Builds against a Sparkle.framework with headers (build products) and runs
// SPUUpdater with a no-window SPUUserDriver. No NSWindow, no mouse/keyboard
// events, no app activation. Usage:
//   check-fork-update <bundle path> [optional feed URL override]
// Optional feed override is intended for local synthetic UPDATE_FOUND tests.
#import <Cocoa/Cocoa.h>
#import <Sparkle/Sparkle.h>

static NSString * const kFeedURL = @"https://raw.githubusercontent.com/iuin8/Atoll/update-channel/Updates/appcast.xml";

@interface AtollHeadlessDriver : NSObject <SPUUserDriver>
@property (nonatomic, copy) NSString *mode;
@property (nonatomic, copy) NSString *hostVersion;
@end

@implementation AtollHeadlessDriver

- (void)finish:(NSString *)line code:(int)code {
    printf("%s\n", line.UTF8String);
    fflush(stdout);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        exit(code);
    });
}

- (void)showUpdatePermissionRequest:(SPUUpdatePermissionRequest *)request reply:(void (^)(SUUpdatePermissionResponse *))reply {
    reply([[SUUpdatePermissionResponse alloc] initWithAutomaticUpdateChecks:NO sendSystemProfile:NO]);
}
- (void)showUserInitiatedUpdateCheckWithCancellation:(void (^)(void))cancellation {
    printf("EVENT=check_started\n"); fflush(stdout);
}
- (void)showUpdateFoundWithAppcastItem:(SUAppcastItem *)item state:(SPUUserUpdateState *)state reply:(void (^)(SPUUserUpdateChoice))reply {
    [self finish:[NSString stringWithFormat:@"RESULT=UPDATE_FOUND version=%@ build=%@ title=%@", item.displayVersionString, item.versionString, item.title] code:0];
    reply(SPUUserUpdateChoiceDismiss);
}
- (void)showUpdateReleaseNotesWithDownloadData:(SPUDownloadData *)downloadData {}
- (void)showUpdateReleaseNotesFailedToDownloadWithError:(NSError *)error {}
- (void)showUpdateNotFoundWithError:(NSError *)error acknowledgement:(void (^)(void))acknowledgement {
    [self finish:[NSString stringWithFormat:@"RESULT=UPTODATE hostVersion=%@ error=%@", self.hostVersion ?: @"unknown", error.localizedDescription ?: @"none"] code:0];
    acknowledgement();
}
- (void)showUpdaterError:(NSError *)error acknowledgement:(void (^)(void))acknowledgement {
    [self finish:[NSString stringWithFormat:@"RESULT=ERROR %@ / %@", error.domain, error.localizedDescription] code:2];
    acknowledgement();
}
- (void)showDownloadInitiatedWithCancellation:(void (^)(void))cancellation {}
- (void)showDownloadDidReceiveExpectedContentLength:(uint64_t)expectedContentLength {}
- (void)showDownloadDidReceiveDataOfLength:(uint64_t)length {}
- (void)showDownloadDidStartExtractingUpdate {}
- (void)showExtractionReceivedProgress:(double)progress {}
- (void)showReadyToInstallAndRelaunch:(void (^)(SPUUserUpdateChoice))reply { reply(SPUUserUpdateChoiceDismiss); }
- (void)showInstallingUpdateWithApplicationTerminated:(BOOL)applicationTerminated retryTerminatingApplication:(void (^)(void))retryTerminatingApplication {}
- (void)showUpdateInstalledAndRelaunched:(BOOL)relaunched acknowledgement:(void (^)(void))acknowledgement { acknowledgement(); }
- (void)showUpdateInFocus {}
- (void)dismissUpdateInstallation {}
- (void)showUpdateNotFoundWithAcknowledgement:(void (^)(void))acknowledgement { acknowledgement(); }
- (void)showUpdateInstallationDidFinishWithAcknowledgement:(void (^)(void))acknowledgement { acknowledgement(); }
- (void)dismissUserInitiatedUpdateCheck {}
- (void)showInstallingUpdate {}
- (void)showSendingTerminationSignal {}
- (void)showInstallingUpdateWithApplicationTerminated:(BOOL)applicationTerminated {}
@end

@interface AtollFeedDelegate : NSObject <SPUUpdaterDelegate>
@property (nonatomic, copy) NSString *feedOverride;
@end

@implementation AtollFeedDelegate
- (NSString *)feedURLStringForUpdater:(SPUUpdater *)updater {
    return self.feedOverride;
}
@end

int main(int argc, const char * argv[]) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        NSString *bundlePath = argc > 1 ? [NSString stringWithUTF8String:argv[1]] : @"/Applications/Atoll.app";
        NSBundle *host = [NSBundle bundleWithPath:bundlePath];
        if (host == nil) { printf("RESULT=ERROR missing bundle %s\n", bundlePath.UTF8String); return 2; }
        AtollHeadlessDriver *driver = [AtollHeadlessDriver new];
        driver.hostVersion = [[host objectForInfoDictionaryKey:@"CFBundleShortVersionString"] description] ?: @"unknown";
        AtollFeedDelegate *delegate = [AtollFeedDelegate new];
        if (argc > 2) delegate.feedOverride = [NSString stringWithUTF8String:argv[2]];
        SPUUpdater *updater = [[SPUUpdater alloc] initWithHostBundle:host applicationBundle:host userDriver:driver delegate:delegate];
        NSError *err = nil;
        if (![updater startUpdater:&err]) {
            printf("RESULT=ERROR start %s / %s\n", err.domain.UTF8String ?: "?", err.localizedDescription.UTF8String ?: "?");
            return 2;
        }
        printf("INFO=host=%s version=%s build=%s feed=%s\n",
               bundlePath.UTF8String,
               [[host objectForInfoDictionaryKey:@"CFBundleShortVersionString"] description].UTF8String ?: "?",
               [[host objectForInfoDictionaryKey:@"CFBundleVersion"] description].UTF8String ?: "?",
               updater.feedURL.absoluteString.UTF8String ?: "nil");
        fflush(stdout);
        [updater checkForUpdates];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(45 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            printf("RESULT=TIMEOUT\n"); fflush(stdout); exit(3);
        });
        [[NSRunLoop mainRunLoop] run];
    }
    return 0;
}
