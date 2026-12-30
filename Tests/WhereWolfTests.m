#import <XCTest/XCTest.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <os/lock.h>
#import <sqlite3.h>
#import "GLManager.h"
#import "GLTripActions.h"
#import "GLTrackingPolicy.h"
#import "GLLocationHealth.h"
#import "LOLDatabase.h"
#import "FMDatabase.h"

@interface GLManager (Testing)
+ (NSTimeInterval)retryAfter:(NSString *)value now:(NSDate *)now;
+ (NSString *)iso8601DateStringFromDate:(NSDate *)date;
+ (NSTimeInterval)uploadBackoffForFailure:(NSUInteger)failure jitter:(double)jitter;
+ (void)initializeUsageProfileDefaults:(NSUserDefaults *)defaults domainName:(NSString *)domainName;
- (BOOL)reminderEligible;
- (void)scheduleLocalNotification;
- (void)cancelLocalNotification;
- (BOOL)observeMovementLocation:(CLLocation *)location;
- (void)resetStationaryAnchors;
- (void)setupHTTPClient;
- (NSArray<CLLocation *> *)locationsByApplyingWifiPlace:(NSArray<CLLocation *> *)locations networkInfo:(NSDictionary *)info;
- (void)sendQueueIfTimeElapsed;
- (void)sendQueueIfNotInProgress;
- (void)sendTimeExpired;
- (void)sendQueueNowWithTimeout:(NSTimeInterval)timeout completion:(void (^)(NSError *))completion;
- (void)processLocations:(NSArray *)locations;
- (void)updateSettingsFromResponse:(id)response;
- (NSDictionary *)owntracksDictionaryFromLocation:(CLLocation *)location;
- (void)writeTripToDB:(BOOL)autopause steps:(NSInteger)steps;
- (void)writeTripToDB:(BOOL)autopause steps:(NSInteger)steps endDate:(NSDate *)endDate location:(CLLocation *)location;
- (void)writeTripToDB:(BOOL)autopause steps:(NSInteger)steps floors:(NSDictionary *)floors endDate:(NSDate *)endDate location:(CLLocation *)location;
- (void)checkReminder;
- (NSDate *)stopDateForPrompt:(NSDictionary *)info;
- (void)wifiOnlySendingChanged;
- (void)applyTrackingConfiguration;
- (void)restoreTrackingState;
- (void)rememberMotion:(CMMotionActivity *)activity;
- (void)processMotionActivity:(CMMotionActivity *)activity;
- (NSArray *)motionArrayForDate:(NSDate *)date;
- (void)deferUploadForResponse:(NSHTTPURLResponse *)response error:(NSError *)error;
- (void)scheduleUploadAfter:(NSTimeInterval)delay;
- (void)rememberWifiNetworkInfo:(NSDictionary *)info;
- (void)rememberWifiNetworkInfo:(NSDictionary *)info location:(CLLocation *)fix date:(NSDate *)now;
- (NSDictionary *)wifiNetworkInfoForBatch;
+ (NSArray<NSDictionary *> *)knownWifiNetworksAtDate:(NSDate *)now;
+ (NSArray<NSDictionary *> *)frequentWifiNetworksAtDate:(NSDate *)now places:(NSArray<NSDictionary *> *)places;
- (void)evaluateLocationHealth;
- (void)reconcileLocationHealth;
- (BOOL)processLocationBatch:(NSArray *)locations;
@end

@protocol GLServerCredentialsTesting <NSObject>
+ (void)beginTesting;
+ (void)endTesting;
@end

@protocol GLWifiOnlySendingTesting <NSObject>
+ (id<GLWifiOnlySendingTesting>)shared;
- (void)setForTestingWithEnabled:(BOOL)enabled expensive:(NSNumber *)expensive;
@end

// Removing a persistent domain leaves its empty plist behind, so each run's UUID suites
// (WhereWolf.<Tests>.<UUID>) piled up in the shared simulator's container. Sweep them at load.
@interface TestPreferenceSuiteSweep : NSObject
@end
@implementation TestPreferenceSuiteSweep
+ (void)load {
    NSString *library = NSSearchPathForDirectoriesInDomains(NSLibraryDirectory, NSUserDomainMask, YES).firstObject;
    NSString *directory = [library stringByAppendingPathComponent:@"Preferences"];
    NSRegularExpression *suite = [NSRegularExpression regularExpressionWithPattern:
        @"^WhereWolf\\.[A-Za-z]+\\.[0-9A-F]{8}(-[0-9A-F]{4}){3}-[0-9A-F]{12}\\.plist$"
        options:NSRegularExpressionCaseInsensitive error:nil];
    for(NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:directory error:nil]) {
        if(![suite firstMatchInString:name options:0 range:NSMakeRange(0, name.length)]) continue;
        [NSFileManager.defaultManager removeItemAtPath:[directory stringByAppendingPathComponent:name] error:nil];
    }
}
@end

@interface TestUploadManager : GLManager
@property NSTimeInterval scheduledUploadDelay;
@end
@implementation TestUploadManager
- (void)scheduleUploadAfter:(NSTimeInterval)delay {
    self.scheduledUploadDelay = delay;
    [super scheduleUploadAfter:delay];
}
@end

@interface TestQueueSummaryDatabase : LOLDatabase
@property BOOL summaryReadOnMainThread;
@end
@implementation TestQueueSummaryDatabase
- (NSDictionary<NSString *, NSNumber *> *)queuedTimestampSummaryForCollection:(NSString *)collection {
    self.summaryReadOnMainThread = NSThread.isMainThread;
    return [super queuedTimestampSummaryForCollection:collection];
}
@end

@interface TestCoverageStatusManager : GLManager
@property NSUInteger locationManagerReadCount;
@end
@implementation TestCoverageStatusManager
- (CLLocationManager *)locationManager {
    self.locationManagerReadCount++;
    return [super locationManager];
}
@end

@interface TestLocationManager : CLLocationManager
@property NSUInteger startCount;
@property NSUInteger stopCount;
@property NSUInteger significantStartCount;
@property NSUInteger significantStopCount;
@property NSNumber *authorizationOverride;
@property NSMutableSet<CLRegion *> *regions;
@end
@implementation TestLocationManager
- (CLAuthorizationStatus)authorizationStatus { return self.authorizationOverride ? self.authorizationOverride.intValue : kCLAuthorizationStatusAuthorizedAlways; }
- (void)startUpdatingLocation { self.startCount++; }
- (void)stopUpdatingLocation { self.stopCount++; }
+ (BOOL)significantLocationChangeMonitoringAvailable { return YES; }
+ (BOOL)isMonitoringAvailableForClass:(Class)regionClass { return YES; }
- (void)startMonitoringSignificantLocationChanges { self.significantStartCount++; }
- (void)stopMonitoringSignificantLocationChanges { self.significantStopCount++; }
- (void)startMonitoringVisits {}
- (void)stopMonitoringVisits {}
- (NSSet<CLRegion *> *)monitoredRegions { return self.regions.copy ?: [NSSet set]; }
- (void)startMonitoringForRegion:(CLRegion *)region {
    if(!self.regions) self.regions = [NSMutableSet set];
    [self.regions addObject:region];
}
- (void)stopMonitoringForRegion:(CLRegion *)region { [self.regions removeObject:region]; }
@end

@interface TestCachedLocationManager : TestLocationManager
@property CLLocation *cachedLocation;
@end
@implementation TestCachedLocationManager
- (CLLocation *)location { return self.cachedLocation; }
@end

@interface TestUnavailableRecoveryManager : TestLocationManager
@end
@implementation TestUnavailableRecoveryManager
+ (BOOL)significantLocationChangeMonitoringAvailable { return NO; }
@end

@interface TestLocationHealthManager : GLManager
@property NSTimeInterval healthUptime;
@property BOOL saveAllowanceActive;
@property BOOL protectedDuringProcessing;
@property NSUInteger allowanceEndCount;
@property NSURL *healthDirectory;
@property NSDictionary *wifiInfo;
@end
@implementation TestLocationHealthManager
- (NSDictionary *)wifiNetworkInfoForBatch { return self.wifiInfo ?: [super wifiNetworkInfoForBatch]; }
- (NSTimeInterval)locationHealthUptime { return self.healthUptime; }
- (GLLocationSaveAllowance *)newLocationSaveAllowance {
    __weak typeof(self) weakSelf = self;
    return [[GLLocationSaveAllowance alloc] initWithBegin:^UIBackgroundTaskIdentifier(void (^expiration)(void)) {
        weakSelf.saveAllowanceActive = YES;
        return 17;
    } end:^(UIBackgroundTaskIdentifier identifier) {
        weakSelf.saveAllowanceActive = NO;
        weakSelf.allowanceEndCount++;
    }];
}
- (BOOL)processLocationBatch:(NSArray *)locations {
    BOOL saved = [super processLocationBatch:locations];
    self.protectedDuringProcessing = self.saveAllowanceActive;
    return saved;
}
@end

@interface TestMotionActivity : CMMotionActivity
@property (nonatomic, strong) NSDate *date;
@property BOOL inCar;
@end
@implementation TestMotionActivity
- (NSDate *)startDate { return self.date; }
- (BOOL)walking { return !self.inCar; }
- (BOOL)automotive { return self.inCar; }
- (BOOL)stationary { return NO; }
- (CMMotionActivityConfidence)confidence { return CMMotionActivityConfidenceHigh; }
@end

@interface TestMotionManager : GLManager
@end
@implementation TestMotionManager
- (NSString *)motionAuthorizationStatus { return @"Allowed"; }
@end

@interface TestCloudWriter : GLCloudFileWriter
@property NSArray *captured;
@property (copy) void (^finish)(NSString *);
@end
@implementation TestCloudWriter
- (void)writeFeatures:(NSArray *)features mode:(GLCloudFileMode)mode completion:(void (^)(NSString *))completion {
    self.captured = features;
    self.finish = completion;
}
@end

@interface TestStationaryActivity : TestMotionActivity
@end
@implementation TestStationaryActivity
- (BOOL)walking { return NO; }
- (BOOL)stationary { return YES; }
- (CMMotionActivityConfidence)confidence { return CMMotionActivityConfidenceLow; }
@end

@interface WhereWolfTestProtocol : NSURLProtocol
@end

static void (^requestHandler)(WhereWolfTestProtocol *);
@implementation WhereWolfTestProtocol
+ (BOOL)canInitWithRequest:(NSURLRequest *)request { return [request.URL.host isEqualToString:@"wherewolf.test"]; }
+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)request { return request; }
- (void)startLoading { if(requestHandler) requestHandler(self); }
- (void)stopLoading {}
- (void)respond:(NSString *)body status:(NSInteger)status {
    [self respond:body status:status headers:@{}];
}
- (void)respond:(NSString *)body status:(NSInteger)status headers:(NSDictionary *)headers {
    NSMutableDictionary *fields = [@{@"Content-Type": @"application/json"} mutableCopy];
    [fields addEntriesFromDictionary:headers];
    NSHTTPURLResponse *response = [[NSHTTPURLResponse alloc] initWithURL:self.request.URL statusCode:status HTTPVersion:@"HTTP/1.1" headerFields:fields];
    [self.client URLProtocol:self didReceiveResponse:response cacheStoragePolicy:NSURLCacheStorageNotAllowed];
    [self.client URLProtocol:self didLoadData:[body dataUsingEncoding:NSUTF8StringEncoding]];
    [self.client URLProtocolDidFinishLoading:self];
}
@end

@interface NSURLSessionConfiguration (WhereWolfTests)
+ (NSURLSessionConfiguration *)wherewolf_testConfiguration;
@end

@implementation NSURLSessionConfiguration (WhereWolfTests)
+ (NSURLSessionConfiguration *)wherewolf_testConfiguration {
    NSURLSessionConfiguration *config = [self wherewolf_testConfiguration];
    config.protocolClasses = [@[WhereWolfTestProtocol.class] arrayByAddingObjectsFromArray:config.protocolClasses ?: @[]];
    return config;
}
@end

// Keep fixture writes out of the running app host's preference domain. Background queues, such as the
// transition log's, read it while setUp and tearDown replace it, so a reader must retain it under the lock
// before the old one can be released.
static NSUserDefaults *fixtureDefaults;
static os_unfair_lock fixtureDefaultsLock = OS_UNFAIR_LOCK_INIT;

static void setFixtureDefaults(NSUserDefaults *defaults) {
    os_unfair_lock_lock(&fixtureDefaultsLock);
    // Released when this returns, outside the lock.
    __attribute__((objc_precise_lifetime)) NSUserDefaults *previous = fixtureDefaults;
    fixtureDefaults = defaults;
    os_unfair_lock_unlock(&fixtureDefaultsLock);
}

@interface NSUserDefaults (WhereWolfTests)
+ (NSUserDefaults *)wherewolf_testDefaults;
@end

@implementation NSUserDefaults (WhereWolfTests)
+ (NSUserDefaults *)wherewolf_testDefaults {
    os_unfair_lock_lock(&fixtureDefaultsLock);
    NSUserDefaults *defaults = fixtureDefaults;
    os_unfair_lock_unlock(&fixtureDefaultsLock);
    return defaults ?: [self wherewolf_testDefaults];
}
@end

@interface TestWifiDefaults : NSUserDefaults
@property BOOL rejectPlaces;
@property NSUInteger catalogWrites;
@end
@implementation TestWifiDefaults
- (void)setObject:(id)value forKey:(NSString *)key {
    if(self.rejectPlaces && [key isEqual:GLWifiPlacesDefaultsName]) return;
    if([key isEqual:GLWifiKnownNetworksDefaultsName]) self.catalogWrites++;
    [super setObject:value forKey:key];
}
@end

static int denyCommit(void *context, int action, const char *first, const char *second, const char *database, const char *trigger) {
    return action == SQLITE_TRANSACTION && first && strcmp(first, "COMMIT") == 0 ? SQLITE_DENY : SQLITE_OK;
}

@interface WhereWolfTests : XCTestCase
@property GLManager *manager;
@property LOLDatabase *db;
@property NSDictionary *defaults;
@property NSString *defaultsSuite;
@end

@implementation WhereWolfTests
+ (void)setUp {
    [super setUp];
    [(Class<GLServerCredentialsTesting>)NSClassFromString(@"GLServerCredentials") beginTesting];
    method_exchangeImplementations(class_getClassMethod(NSUserDefaults.class, @selector(standardUserDefaults)), class_getClassMethod(NSUserDefaults.class, @selector(wherewolf_testDefaults)));
    method_exchangeImplementations(class_getClassMethod(NSURLSessionConfiguration.class, @selector(defaultSessionConfiguration)), class_getClassMethod(NSURLSessionConfiguration.class, @selector(wherewolf_testConfiguration)));
}
+ (void)tearDown {
    [(Class<GLServerCredentialsTesting>)NSClassFromString(@"GLServerCredentials") endTesting];
    method_exchangeImplementations(class_getClassMethod(NSURLSessionConfiguration.class, @selector(defaultSessionConfiguration)), class_getClassMethod(NSURLSessionConfiguration.class, @selector(wherewolf_testConfiguration)));
    method_exchangeImplementations(class_getClassMethod(NSUserDefaults.class, @selector(standardUserDefaults)), class_getClassMethod(NSUserDefaults.class, @selector(wherewolf_testDefaults)));
    [super tearDown];
}
- (void)setUp {
    [super setUp];
    NSUserDefaults *hostDefaults = NSUserDefaults.standardUserDefaults;
    self.defaults = [hostDefaults persistentDomainForName:NSBundle.mainBundle.bundleIdentifier] ?: @{};
    [[GLManager sharedManager] stopAllUpdates];
    self.defaultsSuite = [@"WhereWolf.ManagerTests." stringByAppendingString:NSUUID.UUID.UUIDString];
    NSUserDefaults *fixture = [[NSUserDefaults alloc] initWithSuiteName:self.defaultsSuite];
    [fixture registerDefaults:[hostDefaults volatileDomainForName:NSRegistrationDomain]];
    setFixtureDefaults(fixture);
    // The app host's pending uploads must not reach a test's request handler.
    [[GLManager sharedManager] setupHTTPClient];
    self.manager = [[TestUploadManager alloc] init];
    [self.manager setValue:@(UIBackgroundTaskInvalid) forKey:@"sendBackgroundTask"];
    self.db = [[LOLDatabase alloc] initWithPath:@":memory:"];
    self.db.serializer = ^NSData *(id object) {
        if(![NSJSONSerialization isValidJSONObject:object]) return nil;
        return [NSJSONSerialization dataWithJSONObject:object options:0 error:NULL];
    };
    self.db.deserializer = ^id(NSData *data) { return [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL]; };
    [self.manager setValue:self.db forKey:@"db"];
    self.manager.sendingInterval = @-1;
    [NSURLProtocol registerClass:WhereWolfTestProtocol.class];
}
- (void)tearDown {
    requestHandler = nil;
    [self.manager stopAllUpdates];
    if([self.manager isKindOfClass:TestLocationHealthManager.class]) {
        TestLocationHealthManager *health = (TestLocationHealthManager *)self.manager;
        XCTestExpectation *flushed = [self expectationWithDescription:@"Health fixture writes finished"];
        [health loadLocationHealthLog:^(NSArray *entries) { [flushed fulfill]; }];
        [self waitForExpectationsWithTimeout:5 handler:nil];
        [NSFileManager.defaultManager removeItemAtURL:health.healthDirectory error:nil];
    }
    // Clearing the endpoint resets backoff; discard this fixture's retry intent first.
    [self.manager setValue:@NO forKey:@"uploadPending"];
    [self.manager setValue:@NO forKey:@"drainAll"];
    [self.manager saveNewAPIEndpoint:nil andAccessToken:nil];
    [NSURLProtocol unregisterClass:WhereWolfTestProtocol.class];
    self.manager = nil;
    [fixtureDefaults removePersistentDomainForName:self.defaultsSuite];
    setFixtureDefaults(nil);
    [[NSUserDefaults standardUserDefaults] setPersistentDomain:self.defaults forName:NSBundle.mainBundle.bundleIdentifier];
    [super tearDown];
}
- (void)queue:(NSDictionary *)value key:(NSString *)key {
    [self.db accessCollection:@"GLLocationQueue" withBlock:^(id<LOLDatabaseAccessor> accessor) { [accessor setDictionary:value forKey:key]; }];
}
- (NSDictionary *)queued:(NSString *)key {
    __block NSDictionary *value;
    [self.db accessCollection:@"GLLocationQueue" withBlock:^(id<LOLDatabaseAccessor> accessor) { value = [accessor dictionaryForKey:key]; }];
    return value;
}
- (long)count {
    __block long count = -1;
    [self.manager numberOfLocationsInQueue:^(long num) { count = num; }];
    return count;
}
- (NSDictionary<NSString *, NSNumber *> *)pendingServerSummary {
    XCTestExpectation *done = [self expectationWithDescription:@"Pending server queue metadata"];
    __block NSDictionary *summary;
    [self.manager loadPendingServerQueueSummary:^(NSDictionary *metadata) {
        XCTAssertTrue(NSThread.isMainThread);
        summary = metadata;
        [done fulfill];
    }];
    [self waitForExpectationsWithTimeout:5 handler:nil];
    return summary;
}
- (void)testPendingServerSummaryReadsOnlyMetadataOffMainAndPreservesImportReceipts {
    TestQueueSummaryDatabase *database = [[TestQueueSummaryDatabase alloc] initWithPath:@":memory:"];
    database.serializer = self.db.serializer;
    database.deserializer = ^id(NSData *data) { XCTFail(@"The summary must not decode records or coordinates"); return nil; };
    database.summaryReadOnMainThread = YES;
    self.db = database;
    [self.manager setValue:database forKey:@"db"];
    NSDictionary *ordinary = @{@"type": @"Feature", @"geometry": @{@"type": @"Point", @"coordinates": @[@45, @(-122)]},
                              @"properties": @{@"timestamp": @"2026-11-01T01:30:00-04:00"}};
    NSDictionary *workout = @{@"type": @"Feature", @"geometry": ordinary[@"geometry"],
                             @"properties": @{@"source": @"healthkit", @"timestamp": @"2026-10-31T23:45:00.250-07:00"}};
    NSDate *first = [[NSISO8601DateFormatter new] dateFromString:@"2026-11-01T05:30:00Z"];
    NSDate *last = [[NSISO8601DateFormatter new] dateFromString:@"2026-11-01T06:45:00Z"];
    [self queue:ordinary key:@"ordinary"];
    [self queue:@{@"_type": @"location", @"tst": @(first.timeIntervalSince1970 + 60), @"lat": @45, @"lon": @(-122)} key:@"owntracks"];
    NSUInteger inserted = 0;
    XCTAssertTrue([database importRecords:@[workout] keys:@[@"healthkit:fixture"] intoCollection:@"GLLocationQueue" insertedCount:&inserted]);
    XCTAssertEqual(inserted, 1);

    NSDictionary *summary = [self pendingServerSummary];

    XCTAssertFalse(database.summaryReadOnMainThread);
    XCTAssertEqualObjects(summary[@"count"], @3);
    XCTAssertEqualObjects(summary[@"importedCount"], @1);
    XCTAssertEqualWithAccuracy([summary[@"oldest"] doubleValue], first.timeIntervalSince1970, 0.001);
    XCTAssertEqualWithAccuracy([summary[@"newest"] doubleValue], last.timeIntervalSince1970 + 0.25, 0.001);
    XCTAssertEqualObjects([NSSet setWithArray:summary.allKeys], ([NSSet setWithArray:@[@"count", @"importedCount", @"oldest", @"newest"]]));
    XCTAssertEqual(self.count, 3);
    XCTAssertTrue([database importRecords:@[workout] keys:@[@"healthkit:fixture"] intoCollection:@"GLLocationQueue" insertedCount:&inserted]);
    XCTAssertEqual(inserted, 0);
    database.deserializer = ^id(NSData *data) { return [NSJSONSerialization JSONObjectWithData:data options:0 error:nil]; };
    XCTAssertEqualObjects([self queued:@"ordinary"], ordinary);
    XCTAssertEqualObjects([self queued:@"healthkit:fixture"], workout);
}
- (void)testPendingServerSummaryHandlesEmptyQueueOnePointAndMissingTimestamps {
    NSDictionary *empty = [self pendingServerSummary];
    XCTAssertEqualObjects(empty[@"count"], @0);
    XCTAssertEqualObjects(empty[@"importedCount"], @0);
    XCTAssertNil(empty[@"oldest"]);
    XCTAssertNil(empty[@"newest"]);
    [self queue:@{@"_type": @"location", @"tst": @1700000000} key:@"one"];
    NSDictionary *one = [self pendingServerSummary];
    XCTAssertEqualObjects(one[@"count"], @1);
    XCTAssertEqualObjects(one[@"oldest"], @1700000000);
    XCTAssertEqualObjects(one[@"newest"], one[@"oldest"]);
    [self queue:@{@"properties": @{@"timestamp": @"invalid"}} key:@"missing-date"];
    NSDictionary *mixed = [self pendingServerSummary];
    XCTAssertEqualObjects(mixed[@"count"], @2);
    XCTAssertEqualObjects(mixed[@"oldest"], one[@"oldest"]);
    XCTAssertEqualObjects(mixed[@"newest"], one[@"newest"]);
}
- (void)testPendingServerSummaryReportsFailureInsteadOfAnEmptyQueue {
    [self queue:@{@"_type": @"location", @"tst": @1700000000} key:@"kept"];
    [self failCommits:YES];
    XCTAssertNil([self pendingServerSummary]);
    [self failCommits:NO];
    XCTAssertEqual(self.count, 1);
    XCTAssertNotNil([self queued:@"kept"]);
}
- (CLLocation *)location:(double)latitude time:(NSTimeInterval)time {
    return [[CLLocation alloc] initWithCoordinate:CLLocationCoordinate2DMake(latitude, -122.67) altitude:10 horizontalAccuracy:5 verticalAccuracy:5 course:0 speed:2 timestamp:[NSDate dateWithTimeIntervalSince1970:time]];
}
// Counts short run loop passes rather than elapsed time, so a pause of the whole process costs one pass.
- (void)waitUntil:(BOOL (^)(void))condition {
    for(int pass = 0; pass < 500 && !condition(); pass++) {
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
    XCTAssertTrue(condition(), @"The condition was not met in 500 passes");
}
- (void)waitForSend {
    [self waitUntil:^BOOL { return !self.manager.sendInProgress; }];
}
- (void)failCommits:(BOOL)fail {
    Ivar ivar = class_getInstanceVariable(LOLDatabase.class, "db");
    sqlite3 *handle = *(sqlite3 **)((uint8_t *)(__bridge void *)self.db + ivar_getOffset(ivar));
    sqlite3_set_authorizer(handle, fail ? denyCommit : NULL, NULL);
}
- (TestLocationHealthManager *)healthManager {
    TestLocationHealthManager *manager = [TestLocationHealthManager new];
    manager.healthUptime = 100;
    manager.healthDirectory = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString] isDirectory:YES];
    [manager setValue:[[GLLocationHealthLog alloc] initWithDirectory:manager.healthDirectory] forKey:@"locationHealthLog"];
    [manager setValue:self.db forKey:@"db"];
    [manager setValue:@(UIBackgroundTaskInvalid) forKey:@"sendBackgroundTask"];
    [manager setValue:[TestLocationManager new] forKey:@"locationManager"];
    manager.sendingInterval = @-1;
    manager.trackingMode = kGLTrackingModeStandard;
    manager.desiredAccuracy = 10;
    manager.pausesAutomatically = NO;
    self.manager = manager;
    return manager;
}
- (void)testLocationUpdateRetryDefaultsAndThresholdValidation {
    XCTAssertFalse([self.manager.advancedTrackingOptions[@"automatic_location_retry"] boolValue]);
    XCTAssertFalse([self.manager.advancedTrackingOptions[@"location_health_log"] boolValue]);
    XCTAssertEqual([self.manager.advancedTrackingOptions[@"location_retry_after"] intValue], 120);
    self.manager.advancedTrackingOptions = @{@"location_retry_after": @0};
    XCTAssertEqual([self.manager.advancedTrackingOptions[@"location_retry_after"] intValue], 60);
    self.manager.advancedTrackingOptions = @{@"location_retry_after": @100000};
    XCTAssertEqual([self.manager.advancedTrackingOptions[@"location_retry_after"] intValue], 1800);
}
- (void)testAutomaticLocationRetryRestartsAtMostThreeTimesAndKeepsSettings {
    TestLocationHealthManager *manager = [self healthManager];
    [manager setAdvancedTrackingOption:@YES forKey:@"automatic_location_retry"];
    [manager startAllUpdates];
    TestLocationManager *location = (TestLocationManager *)manager.locationManager;
    NSUInteger starts = location.startCount;
    for(NSNumber *time in @[@220, @460, @1060, @10000]) {
        manager.healthUptime = time.doubleValue;
        [manager evaluateLocationHealth];
    }
    XCTAssertEqual(location.startCount, starts + 3);
    XCTAssertEqual([manager.locationUpdateHealth[@"attempts"] intValue], 3);
    XCTAssertEqual(manager.desiredAccuracy, 10);
    XCTAssertFalse(manager.pausesAutomatically);
    XCTAssertEqual(manager.trackingMode, kGLTrackingModeStandard);
}
- (void)testLocationRetryRespectsPausesPermissionsEventModeAndStop {
    TestLocationHealthManager *manager = [self healthManager];
    [manager setAdvancedTrackingOption:@YES forKey:@"automatic_location_retry"];
    [manager startAllUpdates];
    TestLocationManager *location = (TestLocationManager *)manager.locationManager;
    NSUInteger starts = location.startCount;
    [manager setValue:@YES forKey:@"engineStationary"];
    manager.healthUptime = 1000;
    [manager evaluateLocationHealth];
    XCTAssertEqual(location.startCount, starts);
    XCTAssertEqualObjects(manager.locationUpdateHealth[@"reason"], @"automatic_pause");
    [manager setValue:@NO forKey:@"engineStationary"];
    [manager setValue:@YES forKey:@"didPauseByRadius"];
    [manager evaluateLocationHealth];
    XCTAssertEqualObjects(manager.locationUpdateHealth[@"reason"], @"radius_pause");
    XCTAssertEqual(location.startCount, starts);
    [manager setValue:@NO forKey:@"didPauseByRadius"];
    location.authorizationOverride = @(kCLAuthorizationStatusDenied);
    [manager evaluateLocationHealth];
    XCTAssertEqualObjects(manager.locationUpdateHealth[@"reason"], @"permission");
    XCTAssertEqual(location.startCount, starts);
    location.authorizationOverride = @(kCLAuthorizationStatusAuthorizedAlways);
    manager.trackingMode = kGLTrackingModeSignificant;
    [manager evaluateLocationHealth];
    XCTAssertEqualObjects(manager.locationUpdateHealth[@"reason"], @"event_mode");
    XCTAssertEqual(location.startCount, starts);
    [manager stopAllUpdates];
    manager.healthUptime = 100000;
    [manager evaluateLocationHealth];
    XCTAssertEqual(location.startCount, starts);
    XCTAssertEqualObjects(manager.locationUpdateHealth[@"reason"], @"tracking_off");
}
- (void)testFreshRejectedPointsDoNotTriggerAutomaticLocationRetry {
    TestLocationHealthManager *manager = [self healthManager];
    [manager setAdvancedTrackingOption:@YES forKey:@"automatic_location_retry"];
    manager.discardPointsOutsideAccuracy = 10;
    [manager startAllUpdates];
    TestLocationManager *location = (TestLocationManager *)manager.locationManager;
    NSUInteger starts = location.startCount;
    for(int t = 100; t <= 250; t += 10) {
        manager.healthUptime = t;
        CLLocation *fix = [[CLLocation alloc] initWithCoordinate:CLLocationCoordinate2DMake(45, -122)
            altitude:0 horizontalAccuracy:500 verticalAccuracy:5 timestamp:[NSDate dateWithTimeIntervalSinceNow:-1]];
        [manager processLocations:@[fix]];
    }
    XCTAssertEqual(location.startCount, starts);
    XCTAssertEqual(self.count, 0);
    XCTAssertEqual([manager.locationUpdateHealth[@"attempts"] intValue], 0);
    XCTAssertEqualObjects(manager.locationUpdateHealth[@"state"], @"points_skipped");
}
- (void)testLocationRetryDoesNotInterruptAdaptivePowerSaving {
    TestLocationHealthManager *manager = [self healthManager];
    manager.advancedTrackingOptions = @{@"automatic_location_retry": @YES, @"adaptive": @YES, @"adaptive_require_motion": @NO};
    [manager startAllUpdates];
    GLAdaptivePolicy *policy = [GLAdaptivePolicy new];
    for(int t = 1000; t <= 1120; t += 60) {
        CLLocation *fix = [[CLLocation alloc] initWithCoordinate:CLLocationCoordinate2DMake(45, -122)
            altitude:0 horizontalAccuracy:5 verticalAccuracy:5 timestamp:[NSDate dateWithTimeIntervalSince1970:t]];
        [policy observeLocation:fix motion:GLMovementStationary now:fix.timestamp dwell:120 radius:30 maxAccuracy:25 requireMotion:NO];
    }
    XCTAssertTrue(policy.stationary);
    [manager setValue:policy forKey:@"adaptivePolicy"];
    TestLocationManager *location = (TestLocationManager *)manager.locationManager;
    NSUInteger starts = location.startCount;
    manager.healthUptime = 10000;
    [manager evaluateLocationHealth];
    XCTAssertEqual(location.startCount, starts);
    XCTAssertEqualObjects(manager.locationUpdateHealth[@"reason"], @"adaptive_pause");
}
- (void)testHealthLoggingAndOptionChangesDoNotRestartUnchangedAcquisition {
    TestLocationHealthManager *manager = [self healthManager];
    [manager startAllUpdates];
    TestLocationManager *location = (TestLocationManager *)manager.locationManager;
    NSUInteger starts = location.startCount;
    [manager setAdvancedTrackingOption:@YES forKey:@"location_health_log"];
    [manager setAdvancedTrackingOption:@60 forKey:@"location_retry_after"];
    manager.healthUptime = 10000;
    [manager evaluateLocationHealth];
    XCTAssertEqual(location.startCount, starts);
    XCTAssertEqual([manager.locationUpdateHealth[@"attempts"] intValue], 0);
    [manager setAdvancedTrackingOption:@NO forKey:@"location_health_log"];
    XCTAssertNil([manager valueForKey:@"locationHealthTimer"]);
}
- (void)testLocationSavingIsProtectedUntilArchiveWritesFinish {
    TestLocationHealthManager *manager = [self healthManager];
    [manager setValue:@YES forKey:@"trackingEnabled"];
    [manager processLocations:@[[self location:45.5 time:1000]]];
    XCTAssertTrue(manager.protectedDuringProcessing);
    XCTAssertEqual(self.count, 1);
    [self waitUntil:^BOOL { return !manager.saveAllowanceActive; }];
    XCTAssertEqual(manager.allowanceEndCount, 1);
}
- (void)testFailedQueueSaveEndsItsAllowanceAndRetainsTheAcceptedBaseline {
    TestLocationHealthManager *manager = [self healthManager];
    [manager setValue:@YES forKey:@"trackingEnabled"];
    [self failCommits:YES];
    [manager processLocations:@[[self location:45.5 time:1000]]];
    [self failCommits:NO];
    XCTAssertTrue(manager.protectedDuringProcessing);
    XCTAssertFalse(manager.saveAllowanceActive);
    XCTAssertEqual(manager.allowanceEndCount, 1);
    XCTAssertNil(manager.lastLocation);
    XCTAssertEqual(self.count, 0);
}
- (void)testCommitFailureReportsErrorAndRollsBack {
    [self queue:@{@"original": @YES} key:@"kept"];
    [self failCommits:YES];
    BOOL committed = [self.db accessCollection:@"GLLocationQueue" withBlock:^(id<LOLDatabaseAccessor> accessor) {
        [accessor deleteAllData];
        [accessor setDictionary:@{@"replacement": @YES} forKey:@"lost"];
    }];
    XCTAssertFalse(committed);
    XCTAssertNotNil(self.db.lastError);
    [self failCommits:NO];
    XCTAssertNotNil([self queued:@"kept"]);
    XCTAssertNil([self queued:@"lost"]);
}
- (void)testFailedSecureConnectionRetriesWhileAnInvalidAddressWaitsForTheUser {
    SEL defer = NSSelectorFromString(@"deferUploadForResponse:error:");
    void (*send)(id, SEL, id, id) = (void (*)(id, SEL, id, id))[self.manager methodForSelector:defer];
    [self.manager setValue:@YES forKey:@"uploadPending"];
    for(NSNumber *code in @[@(NSURLErrorSecureConnectionFailed), @(NSURLErrorServerCertificateUntrusted)]) {
        send(self.manager, defer, nil, [NSError errorWithDomain:NSURLErrorDomain code:code.integerValue userInfo:nil]);
        XCTAssertFalse(self.manager.uploadsBlocked);
        XCTAssertNotNil(self.manager.uploadRetryDate);
        XCTAssertTrue([[self.manager valueForKey:@"waitingForNetwork"] boolValue]);
    }
    send(self.manager, defer, nil, [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorBadURL userInfo:nil]);
    XCTAssertTrue(self.manager.uploadsBlocked);
    XCTAssertNil(self.manager.uploadRetryDate);
    [[self.manager valueForKey:@"uploadTimer"] invalidate];
    [self.manager setValue:nil forKey:@"uploadTimer"];
    [self.manager setValue:@NO forKey:@"uploadPending"];
    [self.manager setValue:@NO forKey:@"uploadBlocked"];
    [self.manager setValue:@0 forKey:@"uploadFailures"];
}
- (NSArray<NSDictionary *> *)queuedActions {
    NSMutableArray *actions = [NSMutableArray array];
    [self.db accessCollection:@"GLLocationQueue" withBlock:^(id<LOLDatabaseAccessor> accessor) {
        [accessor enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSDictionary *object) {
            if(object[@"properties"][@"action"]) [actions addObject:object];
            return NO;
        }];
    }];
    return actions;
}
- (void)testLoggedActionsAlwaysCarryAGeometry {
    self.manager.includeTrackingStats = YES;
    TestCachedLocationManager *location = [TestCachedLocationManager new];
    [self.manager setValue:location forKey:@"locationManager"];
    XCTAssertNil(self.manager.lastLocation);

    [self.manager logAction:@"before_any_location"];
    XCTAssertEqual(self.queuedActions.count, 0, @"An action without any location must not reach the queue");

    location.cachedLocation = [self location:45.25 time:NSDate.date.timeIntervalSince1970 - 60];
    [self.manager logAction:@"cached_location"];
    NSArray<NSDictionary *> *actions = self.queuedActions;
    XCTAssertEqual(actions.count, 1);
    XCTAssertEqualObjects(actions.firstObject[@"geometry"][@"type"], @"Point");
    XCTAssertEqualWithAccuracy([actions.firstObject[@"geometry"][@"coordinates"][1] doubleValue], 45.25, 1e-9);

    [self.manager setValue:[self location:45.75 time:NSDate.date.timeIntervalSince1970 - 5] forKey:@"lastLocation"];
    [self.manager logAction:@"last_location"];
    NSDictionary *latest = [self.queuedActions filteredArrayUsingPredicate:
        [NSPredicate predicateWithFormat:@"properties.action == 'last_location'"]].firstObject;
    XCTAssertEqualWithAccuracy([latest[@"geometry"][@"coordinates"][1] doubleValue], 45.75, 1e-9);
}
- (void)testDeletePendingUploadsClearsRetryStateAndPreservesOtherCollections {
    [self queue:@{@"original": @YES} key:@"pending"];
    [self.db accessCollection:@"UnrelatedData" withBlock:^(id<LOLDatabaseAccessor> accessor) {
        [accessor setDictionary:@{@"kept": @YES} forKey:@"separate-record"];
    }];
    NSArray *import = @[@{@"source": @"healthkit"}];
    NSUInteger inserted = 0;
    XCTAssertTrue(([self.db importRecords:import keys:@[@"workout-point"] intoCollection:@"GLLocationQueue" insertedCount:&inserted]));
    XCTAssertEqual(inserted, 1);
    [self.manager setValue:@YES forKey:@"uploadPending"];
    [self.manager setValue:@YES forKey:@"drainAll"];
    [self.manager setValue:@YES forKey:@"uploadBlocked"];
    [self.manager setValue:@3 forKey:@"uploadFailures"];
    [self.manager setValue:[NSDate dateWithTimeIntervalSinceNow:600] forKey:@"nextUploadDate"];
    NSTimer *timer = [NSTimer scheduledTimerWithTimeInterval:600 repeats:NO block:^(NSTimer *timer) { XCTFail(@"Deleted queue retried"); }];
    [self.manager setValue:timer forKey:@"uploadTimer"];
    CLLocation *fix = [self location:45.5 time:1000];
    [self.manager setValue:fix forKey:@"lastLocation"];

    XCTAssertTrue([self.manager deleteAllData]);

    XCTAssertEqual(self.count, 0);
    XCTAssertEqual(self.manager.currentPointsInQueue, 0);
    XCTAssertFalse([[self.manager valueForKey:@"uploadPending"] boolValue]);
    XCTAssertFalse([[self.manager valueForKey:@"drainAll"] boolValue]);
    XCTAssertFalse(self.manager.uploadsBlocked);
    XCTAssertNil(self.manager.uploadRetryDate);
    XCTAssertFalse(timer.valid);
    XCTAssertEqual(self.manager.lastLocation, fix);
    [self.db accessCollection:@"UnrelatedData" withBlock:^(id<LOLDatabaseAccessor> accessor) {
        XCTAssertNotNil([accessor dictionaryForKey:@"separate-record"]);
    }];
    XCTAssertTrue(([self.db importRecords:import keys:@[@"workout-point"] intoCollection:@"GLLocationQueue" insertedCount:&inserted]));
    XCTAssertEqual(inserted, 0);
    XCTAssertEqual(self.count, 0);
    NSDictionary *state = [NSUserDefaults.standardUserDefaults dictionaryForKey:@"GLUploadRetryState"];
    XCTAssertFalse([state[@"pending"] boolValue]);
    XCTAssertFalse([state[@"flush"] boolValue]);
}
- (void)testDeletePendingUploadsKeepsRecordsAndRetryStateWhenCommitFails {
    [self queue:@{@"original": @YES} key:@"pending"];
    [self.manager setValue:@YES forKey:@"uploadPending"];
    [self.manager setValue:@YES forKey:@"drainAll"];
    NSDate *retry = [NSDate dateWithTimeIntervalSinceNow:600];
    [self.manager setValue:retry forKey:@"nextUploadDate"];
    [self failCommits:YES];

    XCTAssertFalse([self.manager deleteAllData]);

    [self failCommits:NO];
    XCTAssertEqual(self.count, 1);
    XCTAssertTrue([[self.manager valueForKey:@"uploadPending"] boolValue]);
    XCTAssertTrue([[self.manager valueForKey:@"drainAll"] boolValue]);
    XCTAssertEqual(self.manager.uploadRetryDate, retry);
}
- (void)testDeletePendingUploadsRefusesInFlightBatches {
    [self queue:@{@"original": @YES} key:@"pending"];
    [self.manager setValue:@YES forKey:@"sendInProgress"];
    XCTAssertFalse([self.manager deleteAllData]);
    [self.manager setValue:@NO forKey:@"sendInProgress"];
    [self.manager setValue:@YES forKey:@"batchInProgress"];
    XCTAssertFalse([self.manager deleteAllData]);
    [self.manager setValue:@NO forKey:@"batchInProgress"];
    XCTAssertEqual(self.count, 1);
}
- (void)testFailedQueueCommitDoesNotAdvanceAcceptedFix {
    [self.manager setValue:@YES forKey:@"trackingEnabled"];
    CLLocation *first = [self location:45.5 time:1000];
    CLLocation *second = [self location:45.501 time:1010];
    [self.manager processLocations:@[first]];
    [self failCommits:YES];
    [self.manager processLocations:@[second]];
    XCTAssertEqual(self.manager.lastLocation, first);
    [self failCommits:NO];
    XCTAssertEqual(self.count, 1);
    [self.manager processLocations:@[second]];
    XCTAssertEqual(self.manager.lastLocation, second);
    XCTAssertEqual(self.count, 2);
}
- (NSArray<NSDictionary *> *)queuedReplaySnapshotForTesting {
    XCTestExpectation *loaded = [self expectationWithDescription:@"Queued replay loaded"];
    __block NSArray<NSDictionary *> *snapshot;
    __block BOOL returned = NO;
    [self.manager loadQueuedReplayLocations:^(NSArray<NSDictionary *> *records) {
        XCTAssertTrue(NSThread.isMainThread);
        XCTAssertTrue(returned);
        snapshot = records;
        [loaded fulfill];
    }];
    returned = YES;
    [self waitForExpectationsWithTimeout:5 handler:nil];
    return snapshot;
}

- (void)testQueuedReplaySnapshotCachesUnchangedReads {
    [self.db accessCollection:@"GLLocationQueue" withBlock:^(id<LOLDatabaseAccessor> accessor) {
        for(NSUInteger i = 0; i < 513; i++) {
            [accessor setDictionary:@{@"_type": @"location", @"tst": @(1000 + i)}
                forKey:[NSString stringWithFormat:@"point-%lu", (unsigned long)i]];
        }
        [accessor setDictionary:@{@"_type": @"location", @"tst": @1000} forKey:@"healthkit:excluded"];
        [accessor setDictionary:@{@"properties": @{@"action": @"stats"}} forKey:@"stats"];
    }];
    __block NSUInteger decoded = 0;
    id (^deserialize)(NSData *) = self.db.deserializer;
    self.db.deserializer = ^id(NSData *data) { decoded++; return deserialize(data); };

    NSArray *first = [self queuedReplaySnapshotForTesting];
    XCTAssertEqual(first.count, 513);
    XCTAssertEqual(decoded, 515);
    XCTAssertEqualObjects(first.firstObject[@"key"], @"point-0");
    XCTAssertEqualObjects(first.lastObject[@"key"], @"point-512");
    XCTAssertEqual([self queuedReplaySnapshotForTesting], first);
    XCTAssertEqual(decoded, 515);

    uint64_t revision = [self.db revisionForCollection:@"GLLocationQueue"];
    [self.db accessCollection:@"UnrelatedData" withBlock:^(id<LOLDatabaseAccessor> accessor) {
        [accessor setDictionary:@{@"other": @YES} forKey:@"separate"];
    }];
    [self.db accessCollection:@"GLLocationQueue" withBlock:^(id<LOLDatabaseAccessor> accessor) {
        [accessor removeDictionaryForKey:@"missing"];
        [accessor countObjectsUsingBlock:^(long count) { XCTAssertEqual(count, 515); }];
    }];
    XCTAssertEqual([self.db revisionForCollection:@"GLLocationQueue"], revision);
    XCTAssertEqual([self queuedReplaySnapshotForTesting], first);
    XCTAssertEqual(decoded, 515);
}

- (void)testQueuedReplaySnapshotInvalidatesForCommittedQueueChanges {
    [self queue:@{@"_type": @"location", @"tst": @1000} key:@"one"];
    NSArray *snapshot = [self queuedReplaySnapshotForTesting];
    XCTAssertEqual(snapshot.count, 1);
    uint64_t revision = [self.db revisionForCollection:@"GLLocationQueue"];

    [self queue:@{@"_type": @"location", @"tst": @1001} key:@"two"];
    revision++;
    XCTAssertEqual([self.db revisionForCollection:@"GLLocationQueue"], revision);
    snapshot = [self queuedReplaySnapshotForTesting];
    XCTAssertEqual(snapshot.count, 2);

    // Replacement must invalidate even when the queue count does not change.
    [self queue:@{@"_type": @"location", @"tst": @2000} key:@"two"];
    revision++;
    XCTAssertEqual([self.db revisionForCollection:@"GLLocationQueue"], revision);
    snapshot = [self queuedReplaySnapshotForTesting];
    XCTAssertEqual(snapshot.count, 2);
    XCTAssertEqualObjects(snapshot.lastObject[@"record"][@"tst"], @2000);

    [self.db accessCollection:@"GLLocationQueue" withBlock:^(id<LOLDatabaseAccessor> accessor) {
        [accessor removeDictionaryForKey:@"one"];
    }];
    revision++;
    XCTAssertEqual([self.db revisionForCollection:@"GLLocationQueue"], revision);
    snapshot = [self queuedReplaySnapshotForTesting];
    XCTAssertEqual(snapshot.count, 1);
    XCTAssertEqualObjects(snapshot.firstObject[@"key"], @"two");

    NSUInteger inserted = 0;
    NSArray *records = @[@{@"_type": @"location", @"tst": @3000}];
    XCTAssertTrue(([self.db importRecords:records keys:@[@"imported"]
        intoCollection:@"GLLocationQueue" insertedCount:&inserted]));
    XCTAssertEqual(inserted, 1);
    revision++;
    XCTAssertEqual([self.db revisionForCollection:@"GLLocationQueue"], revision);
    snapshot = [self queuedReplaySnapshotForTesting];
    XCTAssertEqual(snapshot.count, 2);
    XCTAssertEqualObjects(snapshot.lastObject[@"key"], @"imported");

    XCTAssertTrue(([self.db importRecords:records keys:@[@"imported"]
        intoCollection:@"GLLocationQueue" insertedCount:&inserted]));
    XCTAssertEqual(inserted, 0);
    XCTAssertEqual([self.db revisionForCollection:@"GLLocationQueue"], revision);
    XCTAssertEqual([self queuedReplaySnapshotForTesting], snapshot);

    [self.db accessCollection:@"GLLocationQueue" withBlock:^(id<LOLDatabaseAccessor> accessor) {
        [accessor deleteAllData];
    }];
    revision++;
    XCTAssertEqual([self.db revisionForCollection:@"GLLocationQueue"], revision);
    XCTAssertEqual([self queuedReplaySnapshotForTesting].count, 0);
    [self.db accessCollection:@"GLLocationQueue" withBlock:^(id<LOLDatabaseAccessor> accessor) {
        [accessor deleteAllData];
    }];
    XCTAssertEqual([self.db revisionForCollection:@"GLLocationQueue"], revision);
}

- (void)testQueuedReplaySnapshotSurvivesRolledBackQueueChanges {
    [self queue:@{@"_type": @"location", @"tst": @1000} key:@"kept"];
    __block NSUInteger decoded = 0;
    id (^deserialize)(NSData *) = self.db.deserializer;
    self.db.deserializer = ^id(NSData *data) { decoded++; return deserialize(data); };
    NSArray *snapshot = [self queuedReplaySnapshotForTesting];
    uint64_t revision = [self.db revisionForCollection:@"GLLocationQueue"];
    [self failCommits:YES];
    BOOL committed = [self.db accessCollection:@"GLLocationQueue" withBlock:^(id<LOLDatabaseAccessor> accessor) {
        [accessor deleteAllData];
        [accessor setDictionary:@{@"_type": @"location", @"tst": @2000} forKey:@"lost"];
    }];
    [self failCommits:NO];
    XCTAssertFalse(committed);
    XCTAssertEqual([self.db revisionForCollection:@"GLLocationQueue"], revision);
    XCTAssertEqual([self queuedReplaySnapshotForTesting], snapshot);
    XCTAssertEqual(decoded, 1);

    [self failCommits:YES];
    NSUInteger inserted = 99;
    committed = [self.db importRecords:@[@{@"_type": @"location", @"tst": @3000}]
        keys:@[@"import-rollback"] intoCollection:@"GLLocationQueue" insertedCount:&inserted];
    [self failCommits:NO];
    XCTAssertFalse(committed);
    XCTAssertEqual(inserted, 0);
    XCTAssertEqual([self.db revisionForCollection:@"GLLocationQueue"], revision);
    XCTAssertEqual([self queuedReplaySnapshotForTesting], snapshot);
    XCTAssertEqual(decoded, 1);

    committed = [self.db accessCollection:@"GLLocationQueue" withBlock:^(id<LOLDatabaseAccessor> accessor) {
        [accessor deleteAllData];
        [accessor setDictionary:@{@"bad": NSDate.date} forKey:@"invalid"];
    }];
    XCTAssertFalse(committed);
    XCTAssertEqual([self.db revisionForCollection:@"GLLocationQueue"], revision);
    XCTAssertEqual([self queuedReplaySnapshotForTesting], snapshot);
    XCTAssertEqual(decoded, 1);

    @try {
        [self.db accessCollection:@"GLLocationQueue" withBlock:^(id<LOLDatabaseAccessor> accessor) {
            [accessor deleteAllData];
            @throw [NSException exceptionWithName:@"ReplayRollback" reason:nil userInfo:nil];
        }];
        XCTFail(@"The fixture exception should propagate");
    } @catch(NSException *exception) {
        XCTAssertEqualObjects(exception.name, @"ReplayRollback");
    }
    XCTAssertEqual([self.db revisionForCollection:@"GLLocationQueue"], revision);
    XCTAssertEqual([self queuedReplaySnapshotForTesting], snapshot);
    XCTAssertEqual(decoded, 1);

    // A rolled-back import receipt must not prevent the later committed import.
    XCTAssertTrue(([self.db importRecords:@[@{@"_type": @"location", @"tst": @3000}]
        keys:@[@"import-rollback"] intoCollection:@"GLLocationQueue" insertedCount:&inserted]));
    XCTAssertEqual(inserted, 1);
    XCTAssertEqual([self queuedReplaySnapshotForTesting].count, 2);
}

- (void)testChunkedQueueReadReleasesLockBeforeDecodingAndBoundsItsPass {
    [self.db accessCollection:@"GLLocationQueue" withBlock:^(id<LOLDatabaseAccessor> accessor) {
        for(NSUInteger i = 0; i < 7; i++) {
            [accessor setDictionary:@{@"_type": @"location", @"tst": @(1000 + i)}
                forKey:[NSString stringWithFormat:@"point-%lu", (unsigned long)i]];
        }
    }];
    __block NSUInteger decoded = 0;
    __weak LOLDatabase *database = self.db;
    id (^deserialize)(NSData *) = self.db.deserializer;
    dispatch_semaphore_t written = dispatch_semaphore_create(0);
    XCTestExpectation *writeFinished = [self expectationWithDescription:@"Writer ran during decoding"];
    self.db.deserializer = ^id(NSData *data) {
        if(++decoded == 1) {
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                XCTAssertTrue(([database accessCollection:@"GLLocationQueue" withBlock:^(id<LOLDatabaseAccessor> accessor) {
                    [accessor setDictionary:@{@"_type": @"location", @"tst": @3000} forKey:@"late"];
                }]));
                dispatch_semaphore_signal(written);
                [writeFinished fulfill];
            });
            XCTAssertEqual(dispatch_semaphore_wait(written, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC)), 0);
        }
        return deserialize(data);
    };
    uint64_t initialRevision = [self.db revisionForCollection:@"GLLocationQueue"], readRevision = 0;
    NSMutableArray *sizes = [NSMutableArray array];
    NSMutableArray *rows = [NSMutableArray array];
    BOOL unchanged = [self.db readCollection:@"GLLocationQueue" inChunksOfSize:2
        usingBlock:^(NSArray<NSDictionary *> *records) {
            [sizes addObject:@(records.count)];
            [rows addObjectsFromArray:records];
        } revision:&readRevision];
    [self waitForExpectationsWithTimeout:5 handler:nil];
    XCTAssertFalse(unchanged);
    XCTAssertEqual(readRevision, initialRevision);
    XCTAssertEqualObjects(sizes, (@[@2, @2, @2, @1]));
    XCTAssertEqual(rows.count, 7);
    XCTAssertEqual(decoded, 7);
    XCTAssertFalse([[rows valueForKey:@"key"] containsObject:@"late"]);
    XCTAssertEqual([self.db revisionForCollection:@"GLLocationQueue"], initialRevision + 1);
}

- (void)testQueuedReplaySnapshotCoalescesMixedReadWithoutCachingIt {
    [self queue:@{@"_type": @"location", @"tst": @1000} key:@"one"];
    [self queue:@{@"_type": @"location", @"tst": @1001} key:@"two"];
    dispatch_semaphore_t decoding = dispatch_semaphore_create(0);
    dispatch_semaphore_t resume = dispatch_semaphore_create(0);
    __block NSUInteger decoded = 0;
    id (^deserialize)(NSData *) = self.db.deserializer;
    self.db.deserializer = ^id(NSData *data) {
        if(++decoded == 1) {
            dispatch_semaphore_signal(decoding);
            XCTAssertEqual(dispatch_semaphore_wait(resume, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC)), 0);
        }
        return deserialize(data);
    };
    XCTestExpectation *firstDone = [self expectationWithDescription:@"First mixed read"];
    XCTestExpectation *secondDone = [self expectationWithDescription:@"Coalesced mixed read"];
    __block NSArray *first, *second;
    [self.manager loadQueuedReplayLocations:^(NSArray<NSDictionary *> *records) {
        XCTAssertTrue(NSThread.isMainThread);
        first = records;
        [firstDone fulfill];
    }];
    XCTAssertEqual(dispatch_semaphore_wait(decoding, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC)), 0);
    dispatch_semaphore_t written = dispatch_semaphore_create(0);
    XCTestExpectation *writeFinished = [self expectationWithDescription:@"Mutation during mixed read"];
    LOLDatabase *database = self.db;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        XCTAssertTrue(([database accessCollection:@"GLLocationQueue" withBlock:^(id<LOLDatabaseAccessor> accessor) {
            [accessor setDictionary:@{@"_type": @"location", @"tst": @1002} forKey:@"three"];
        }]));
        dispatch_semaphore_signal(written);
        [writeFinished fulfill];
    });
    XCTAssertEqual(dispatch_semaphore_wait(written, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC)), 0);
    [self.manager loadQueuedReplayLocations:^(NSArray<NSDictionary *> *records) {
        XCTAssertTrue(NSThread.isMainThread);
        second = records;
        [secondDone fulfill];
    }];
    dispatch_semaphore_signal(resume);
    [self waitForExpectationsWithTimeout:5 handler:nil];
    XCTAssertEqual(first, second);
    XCTAssertEqual(first.count, 2);
    XCTAssertEqual(decoded, 2);

    NSArray *fresh = [self queuedReplaySnapshotForTesting];
    XCTAssertEqual(fresh.count, 3);
    XCTAssertEqual(decoded, 5);
    XCTAssertEqual([self queuedReplaySnapshotForTesting], fresh);
    XCTAssertEqual(decoded, 5);
}

- (void)testFailedQueueReadKeepsTheUploadPending {
    [self queue:@{@"properties": @{}} key:@"one"];
    [self.manager saveNewAPIEndpoint:@"https://wherewolf.test/" andAccessToken:nil];
    requestHandler = ^(WhereWolfTestProtocol *request) { XCTFail(@"A failed transaction must not send a partial read"); };
    [self failCommits:YES];
    [self.manager sendQueueNow];
    XCTAssertFalse(self.manager.sendInProgress);
    XCTAssertTrue([[self.manager valueForKey:@"uploadPending"] boolValue]);
    XCTAssertTrue([[self.manager valueForKey:@"drainAll"] boolValue]);
    XCTAssertGreaterThan([[self.manager valueForKey:@"nextUploadDate"] timeIntervalSinceNow], 0);
    [self failCommits:NO];
    XCTAssertEqual(self.count, 1);
}
- (void)testFailedTripSummaryCommitRetainsTripForRetry {
    FMDatabase *trip = [FMDatabase databaseWithPath:@":memory:"];
    [trip open];
    [trip executeUpdate:@"CREATE TABLE trips (id INTEGER PRIMARY KEY, timestamp REAL, latitude REAL, longitude REAL)"];
    [self.manager setValue:trip forKey:@"tripdb"];
    [NSUserDefaults.standardUserDefaults setObject:[NSDate dateWithTimeIntervalSince1970:900] forKey:GLTripStartTimeDefaultsName];
    [self.manager setValue:@YES forKey:@"trackingEnabled"];
    [self.manager processLocations:@[[self location:45.5 time:1000], [self location:45.501 time:1010]]];
    double distance = self.manager.currentTripDistance;
    [self failCommits:YES];
    [self.manager writeTripToDB:NO steps:0];
    XCTAssertTrue(self.manager.tripInProgress);
    XCTAssertTrue(trip.isOpen);
    XCTAssertEqual(self.manager.currentTripPoints.count, 2);
    XCTAssertEqual(self.manager.currentTripDistance, distance);
    [self failCommits:NO];
    [self.manager writeTripToDB:NO steps:0];
    XCTAssertFalse(self.manager.tripInProgress);
    XCTAssertEqual(self.count, 3);
}
- (void)startFixtureTrip {
    FMDatabase *trip = [FMDatabase databaseWithPath:@":memory:"];
    [trip open];
    [trip executeUpdate:@"CREATE TABLE trips (id INTEGER PRIMARY KEY, timestamp REAL, latitude REAL, longitude REAL)"];
    [self.manager setValue:trip forKey:@"tripdb"];
    [NSUserDefaults.standardUserDefaults setObject:[NSDate dateWithTimeIntervalSince1970:900] forKey:GLTripStartTimeDefaultsName];
    [self.manager setValue:@YES forKey:@"trackingEnabled"];
    [self.manager processLocations:@[[self location:45.5 time:1000], [self location:45.501 time:1010], [self location:45.505 time:1500]]];
}
- (NSDictionary *)tripSummary {
    __block NSDictionary *summary;
    [self.db accessCollection:@"GLLocationQueue" withBlock:^(id<LOLDatabaseAccessor> accessor) {
        [accessor enumerateKeysAndObjectsUsingBlock:^BOOL(NSString *key, NSDictionary *object) {
            if([object[@"properties"][@"type"] isEqual:@"trip"]) summary = object[@"properties"];
            return summary != nil;
        }];
    }];
    return summary;
}
- (void)testTripEndedEarlierStopsTimeDistanceAndLocationThere {
    [self startFixtureTrip];
    CLLocation *stop = [self location:45.501 time:1010];
    [self.manager writeTripToDB:NO steps:0 endDate:[NSDate dateWithTimeIntervalSince1970:1100] location:stop];
    XCTAssertFalse(self.manager.tripInProgress);
    NSDictionary *summary = [self tripSummary];
    XCTAssertEqualObjects(summary[@"end"], [GLManager iso8601DateStringFromDate:[NSDate dateWithTimeIntervalSince1970:1100]]);
    XCTAssertEqualWithAccuracy([summary[@"duration"] doubleValue], 200, 0.5);
    XCTAssertEqualWithAccuracy([summary[@"distance"] doubleValue], 111.2, 1);
    XCTAssertEqualWithAccuracy([summary[@"end_location"][@"geometry"][@"coordinates"][1] doubleValue], 45.501, 0.00001);
    XCTAssertEqualObjects([NSUserDefaults.standardUserDefaults objectForKey:GLLastTripEndDefaultsName], [NSDate dateWithTimeIntervalSince1970:1100]);
}
- (void)testTripSummaryCarriesFloorsOnlyWhenThePhoneCountedThem {
    [self startFixtureTrip];
    CLLocation *stop = [self location:45.501 time:1010];
    [self.manager writeTripToDB:NO steps:40 floors:@{@"floors_ascended": @3, @"floors_descended": @0}
        endDate:[NSDate dateWithTimeIntervalSince1970:1100] location:stop];
    NSDictionary *summary = [self tripSummary];
    XCTAssertEqualObjects(summary[@"steps"], @40);
    XCTAssertEqualObjects(summary[@"floors_ascended"], @3);
    XCTAssertEqualObjects(summary[@"floors_descended"], @0);
}
- (void)testTripSummaryLeavesFloorsOutWithoutThem {
    [self startFixtureTrip];
    [self.manager writeTripToDB:NO steps:0];
    NSDictionary *summary = [self tripSummary];
    XCTAssertNotNil(summary);
    XCTAssertNil(summary[@"floors_ascended"]);
    XCTAssertNil(summary[@"floors_descended"]);
}
- (void)testStopPromptEndsOnlyItsOwnTripAtTheStop {
    [NSUserDefaults.standardUserDefaults setObject:[NSDate dateWithTimeIntervalSince1970:900] forKey:GLTripStartTimeDefaultsName];
    NSDate *(^stop)(NSDictionary *) = ^NSDate *(NSDictionary *info) { return [self.manager stopDateForPrompt:info]; };
    XCTAssertEqualObjects((stop(@{GLEndTripPromptTripStartKey: @900, GLEndTripPromptStoppedAtKey: @1100})),
                          [NSDate dateWithTimeIntervalSince1970:1100]);
    XCTAssertNil((stop(@{GLEndTripPromptTripStartKey: @500, GLEndTripPromptStoppedAtKey: @1100})));
    XCTAssertNil((stop(@{GLEndTripPromptTripStartKey: @900, GLEndTripPromptStoppedAtKey: @800})));
    XCTAssertNil((stop(@{})));
    NSDate *future = stop(@{GLEndTripPromptTripStartKey: @900, GLEndTripPromptStoppedAtKey: @(NSDate.date.timeIntervalSince1970 + 3600)});
    XCTAssertLessThan(future.timeIntervalSinceNow, 1);
}
- (void)testQuickActionsOfferModesOrStopTrip {
    NSArray *idle = [[GLTripActions quickActionItems] valueForKey:@"type"];
    XCTAssertGreaterThan(idle.count, 0);
    XCTAssertLessThanOrEqual(idle.count, 4);
    XCTAssertFalse([idle containsObject:@"stop"]);
    [NSUserDefaults.standardUserDefaults setObject:NSDate.date forKey:GLTripStartTimeDefaultsName];
    XCTAssertEqualObjects([[GLTripActions quickActionItems] valueForKey:@"type"], (@[@"stop"]));
    [NSUserDefaults.standardUserDefaults removeObjectForKey:GLTripStartTimeDefaultsName];
}
- (void)testTripStatsReplayStoredSpeedAndAltitude {
    FMDatabase *trip = [FMDatabase databaseWithPath:@":memory:"];
    [trip open];
    [trip executeUpdate:@"CREATE TABLE trips (id INTEGER PRIMARY KEY, timestamp REAL, latitude REAL, longitude REAL)"];
    [self.manager setValue:trip forKey:@"tripdb"];
    [NSUserDefaults.standardUserDefaults setObject:[NSDate dateWithTimeIntervalSince1970:900] forKey:GLTripStartTimeDefaultsName];
    [self.manager setValue:@YES forKey:@"trackingEnabled"];
    double altitudes[] = {100, 103, 112, 120, 118};
    NSMutableArray *locations = [NSMutableArray array];
    for(int i = 0; i < 5; i++) {
        [locations addObject:[[CLLocation alloc] initWithCoordinate:CLLocationCoordinate2DMake(45.5 + i * 0.001, -122.67)
            altitude:altitudes[i] horizontalAccuracy:5 verticalAccuracy:4 course:0 courseAccuracy:-1
            speed:(i == 2 ? 14 : 8) speedAccuracy:1 timestamp:[NSDate dateWithTimeIntervalSince1970:1000 + i * 10]]];
    }
    [self.manager processLocations:locations];
    XCTAssertEqualWithAccuracy(self.manager.currentTripTopSpeed, 14, 0.001);
    XCTAssertEqualWithAccuracy(self.manager.currentTripClimb, 20, 0.001);
    [self.manager setValue:@NO forKey:@"tripStatsLoaded"];
    XCTAssertEqualWithAccuracy(self.manager.currentTripClimb, 20, 0.001);
    XCTAssertEqual(self.manager.currentTripPoints.count, 5);
}
- (void)testTripDistanceRestoresOnceAndAddsOnlyCommittedPoints {
    FMDatabase *trip = [FMDatabase databaseWithPath:@":memory:"];
    [trip open];
    [trip executeUpdate:@"CREATE TABLE trips (id INTEGER PRIMARY KEY, timestamp REAL, latitude REAL, longitude REAL)"];
    [trip executeUpdate:@"INSERT INTO trips (timestamp, latitude, longitude) VALUES (1000,45.5,-122.67), (1020,45.502,-122.67)"];
    [self.manager setValue:trip forKey:@"tripdb"];
    [NSUserDefaults.standardUserDefaults setObject:[NSDate dateWithTimeIntervalSince1970:900] forKey:GLTripStartTimeDefaultsName];
    [self.manager setValue:@YES forKey:@"trackingEnabled"];
    CLLocation *a = [self location:45.5 time:1000];
    CLLocation *b = [self location:45.501 time:1010];
    CLLocation *c = [self location:45.502 time:1020];
    XCTAssertEqualWithAccuracy(self.manager.currentTripDistance, [a distanceFromLocation:c], 0.01);
    [self.manager processLocations:@[b]];
    XCTAssertEqualWithAccuracy(self.manager.currentTripDistance, [a distanceFromLocation:b] + [b distanceFromLocation:c], 0.01);
    [self failCommits:YES];
    [self.manager processLocations:@[[self location:45.51 time:1030]]];
    [self failCommits:NO];
    XCTAssertEqualWithAccuracy(self.manager.currentTripDistance, [a distanceFromLocation:b] + [b distanceFromLocation:c], 0.01);
}
- (void)testFailedSerializationRollsBackDeletion {
    [self queue:@{@"saved": @YES} key:@"original"];
    [self.db accessCollection:@"GLLocationQueue" withBlock:^(id<LOLDatabaseAccessor> accessor) {
        [accessor deleteAllData];
        [accessor setDictionary:@{@"bad": NSDate.date} forKey:@"replacement"];
    }];
    XCTAssertEqual(self.count, 1);
    XCTAssertEqualObjects([self queued:@"original"][@"saved"], @YES);
}
- (void)testPrepareFailureDoesNotLeaveTransactionOpen {
    [self.db accessCollection:@"invalid'" withBlock:^(id<LOLDatabaseAccessor> accessor) { XCTFail(@"Invalid table must not run its block"); }];
    [self queue:@{@"ok": @YES} key:@"next"];
    XCTAssertEqual(self.count, 1);
}
- (void)testExceptionRollsBackTransaction {
    @try {
        [self.db accessCollection:@"GLLocationQueue" withBlock:^(id<LOLDatabaseAccessor> accessor) {
            [accessor setDictionary:@{@"ok": @YES} forKey:@"lost"];
            @throw [NSException exceptionWithName:@"Test" reason:nil userInfo:nil];
        }];
    } @catch(NSException *exception) {}
    XCTAssertNil([self queued:@"lost"]);
    [self queue:@{@"ok": @YES} key:@"kept"];
    XCTAssertEqual(self.count, 1);
}
- (void)testRepeatedCountAndEarlyEnumeration {
    [self queue:@{@"ok": @YES} key:@"one"];
    [self queue:@{@"ok": @YES} key:@"two"];
    [self.db accessCollection:@"GLLocationQueue" withBlock:^(id<LOLDatabaseAccessor> accessor) {
        for(int i = 0; i < 2; i++) {
            [accessor countObjectsUsingBlock:^(long count) { XCTAssertEqual(count, 2); }];
            __block int visits = 0;
            [accessor enumerateKeysAndObjectsUsingBlock:^BOOL(NSString *key, NSDictionary *object) { visits++; return YES; }];
            XCTAssertEqual(visits, 1);
        }
    }];
}
- (void)testFirstPointSurvivesFiltersAndBatchUsesLastAcceptedPoint {
    [self.manager setValue:@YES forKey:@"trackingEnabled"];
    self.manager.discardPointsWithinDistance = 20;
    self.manager.discardPointsWithinSeconds = 10;
    [self.manager processLocations:@[[self location:45.5 time:1000], [self location:45.501 time:1011], [self location:45.502 time:1012]]];
    XCTAssertEqual(self.count, 2);
}
- (void)testSameSecondLocationsKeepDistinctKeys {
    [self.manager setValue:@YES forKey:@"trackingEnabled"];
    self.manager.discardPointsWithinSeconds = 0;
    [self.manager processLocations:@[[self location:45.5 time:1000.1], [self location:45.501 time:1000.2]]];
    XCTAssertEqual(self.count, 2);
}
- (void)testStoppedTrackerIgnoresLocationAndRegionCallbacks {
    self.manager.trackingMode = kGLTrackingModeStandardAndSignificant;
    self.manager.visitTrackingEnabled = YES;
    XCTAssertFalse(self.manager.trackingEnabled);
    [self.manager processLocations:@[[self location:45.5 time:1000]]];
    CLCircularRegion *region = [[CLCircularRegion alloc] initWithCenter:CLLocationCoordinate2DMake(45.5, -122.67) radius:100 identifier:@"resume-from-pause"];
    [self.manager locationManager:self.manager.locationManager didExitRegion:region];
    XCTAssertFalse(self.manager.trackingEnabled);
    XCTAssertEqual(self.count, 0);
}
- (void)testRemoteSettingsAcceptNumbersAndOffAndRejectMalformedValues {
    [self.manager updateSettingsFromResponse:@[@"not an object"]];
    [self.manager updateSettingsFromResponse:@{@"set": @{@"main": @[], @"trip": NSNull.null}}];
    [self.manager updateSettingsFromResponse:@{@"set": @{@"send_interval": @"off", @"main": @{@"batch_size": @50, @"visit_tracking": NSNull.null}}}];
    XCTAssertEqual(self.manager.sendingInterval.integerValue, -1);
    XCTAssertEqual(self.manager.pointsPerBatch, 50);
}
- (void)testOwntracksTimestampIsPointTime {
    NSDictionary *point = [self.manager owntracksDictionaryFromLocation:[self location:45.5 time:1700000000]];
    XCTAssertEqualObjects(point[@"tst"], @1700000000);
}
- (void)testEmptyOwntracksQueueDoesNotStartSend {
    self.manager.loggingMode = kGLLoggingModeOwntracks;
    [self.manager saveNewAPIEndpoint:@"https://wherewolf.test/" andAccessToken:nil];
    [self.manager sendQueueNow];
    XCTAssertFalse(self.manager.sendInProgress);
}
- (void)testOwntracksResponseRemovesOnlyTheSentPointAfterModeChanges {
    self.manager.loggingMode = kGLLoggingModeOwntracks;
    [self queue:@{@"_type": @"location", @"tst": @1} key:@"one"];
    [self queue:@{@"_type": @"location", @"tst": @2} key:@"two"];
    [self.manager saveNewAPIEndpoint:@"https://wherewolf.test/" andAccessToken:nil];
    __block WhereWolfTestProtocol *pending;
    XCTestExpectation *received = [self expectationWithDescription:@"Request received"];
    requestHandler = ^(WhereWolfTestProtocol *request) { pending = request; [received fulfill]; };
    self.manager.sendingInterval = @60;
    [self.manager sendQueueIfTimeElapsed];
    [self waitForExpectationsWithTimeout:5 handler:nil];
    [[NSUserDefaults standardUserDefaults] setInteger:kGLLoggingModeAllData forKey:GLLoggingModeDefaultsName];
    [self queue:@{@"_type": @"location", @"tst": @3} key:@"three"];
    self.manager.sendingInterval = @-1;
    [pending respond:@"{\"result\":\"ok\",\"geocode\":123}" status:200];
    [self waitForSend];
    XCTAssertNil([self queued:@"one"]);
    XCTAssertNotNil([self queued:@"two"]);
    XCTAssertNotNil([self queued:@"three"]);
}
- (void)testMalformedAcknowledgementKeepsQueue {
    [self queue:@{@"properties": @{}} key:@"one"];
    [self.manager saveNewAPIEndpoint:@"https://wherewolf.test/" andAccessToken:nil];
    requestHandler = ^(WhereWolfTestProtocol *request) { [request respond:@"{\"result\":123}" status:200]; };
    [self.manager sendQueueNow];
    [self waitForSend];
    XCTAssertEqual(self.count, 1);
}
- (void)testPlainHTTPResponseCanAcknowledgeUpload {
    [self queue:@{@"properties": @{}} key:@"one"];
    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:GLConsiderHTTP200SuccessDefaultsName];
    [self.manager saveNewAPIEndpoint:@"https://wherewolf.test/" andAccessToken:nil];
    requestHandler = ^(WhereWolfTestProtocol *request) { [request respond:@"accepted" status:200]; };
    [self.manager sendQueueNow];
    [self waitForSend];
    XCTAssertEqual(self.count, 0);
}
- (void)testCustomHeadersValidateAndReachRequest {
    self.manager.customHTTPHeaders = @{@"CF-Access-Client-Id": @"test", @"Bad\r\nName": @"invalid", @"X-Bad": @"a\nb", @"Host": @"other", @"Authorization": @"override"};
    XCTAssertEqual(self.manager.customHTTPHeaders.count, 1);
    [self queue:@{@"properties": @{}} key:@"one"];
    [self.manager saveNewAPIEndpoint:@"https://wherewolf.test/" andAccessToken:@"token"];
    requestHandler = ^(WhereWolfTestProtocol *request) {
        XCTAssertEqualObjects([request.request valueForHTTPHeaderField:@"CF-Access-Client-Id"], @"test");
        XCTAssertEqualObjects([request.request valueForHTTPHeaderField:@"Authorization"], @"Bearer token");
        [request respond:@"{\"result\":\"ok\"}" status:200];
    };
    [self.manager sendQueueNow];
    [self waitForSend];
    XCTAssertEqual(self.count, 0);
}
- (NSMutableDictionary *)wifiPlace:(NSString *)name latitude:(double)latitude {
    return [@{@"id": NSUUID.UUID.UUIDString, @"name": name, @"latitude": @(latitude), @"longitude": @(-122.67),
        @"networks": @[name], @"symbol": @"mappin", @"color": @"blue", @"record": @"point"} mutableCopy];
}
- (CLLocation *)wifiFixAtDistance:(double)meters accuracy:(double)accuracy date:(NSDate *)date {
    return [[CLLocation alloc] initWithCoordinate:CLLocationCoordinate2DMake(45.5 + meters / 111132, -122.67)
        altitude:10 horizontalAccuracy:accuracy verticalAccuracy:5 course:0 speed:2 timestamp:date];
}
- (void)testWifiPlacesMigrationGroupsCoordinatesDeduplicatesAndDropsBSSIDs {
    [fixtureDefaults setObject:@[
        @{@"name": @"Home", @"latitude": @"45.5", @"longitude": @"-122.67", @"bssid": @"a:b:c:d:e:f"},
        @{@"name": @"Home 5G", @"latitude": @45.5, @"longitude": @(-122.67), @"BSSID": @"different"},
        @{@"name": @"Home", @"latitude": @45.5, @"longitude": @(-122.67), @"bssid": @"third"},
        @{@"name": @"Office", @"latitude": @46, @"longitude": @(-122.67)}] forKey:GLWifiZonesDefaultsName];
    NSArray *places = self.manager.wifiPlaces;
    XCTAssertEqual(places.count, 2);
    NSDictionary *home = places.firstObject;
    XCTAssertEqualObjects(home[@"name"], @"Home");
    XCTAssertEqualObjects(home[@"networks"], (@[@"Home", @"Home 5G"]));
    XCTAssertNil(home[@"radius"]);
    XCTAssertEqualObjects(home[@"symbol"], @"house.fill");
    XCTAssertEqualObjects(home[@"record"], @"point");
    XCTAssertNotNil([[NSUUID alloc] initWithUUIDString:home[@"id"]]);
    XCTAssertNil(home[@"bssid"]); XCTAssertNil(home[@"BSSID"]);
    XCTAssertNil([fixtureDefaults objectForKey:GLWifiZonesDefaultsName]);
    XCTAssertEqualObjects(places, self.manager.wifiPlaces);
}
- (void)testWifiPlacesMigrationPreservesLegacySingleZone {
    [fixtureDefaults setObject:@"Office" forKey:@"WifiZoneName"];
    [fixtureDefaults setObject:@"45.5" forKey:@"WifiZoneLatitude"];
    [fixtureDefaults setObject:@"-122.67" forKey:@"WifiZoneLongitude"];
    NSDictionary *place = self.manager.wifiPlaces.firstObject;
    XCTAssertEqualObjects(place[@"name"], @"Office");
    XCTAssertEqualObjects(place[@"networks"], (@[@"Office"]));
    XCTAssertEqualObjects(place[@"symbol"], @"building.2.fill");
    XCTAssertEqualObjects(place[@"latitude"], @45.5);
    XCTAssertNil([fixtureDefaults objectForKey:@"WifiZoneName"]);
    XCTAssertNil([fixtureDefaults objectForKey:@"WifiZoneLatitude"]);
    XCTAssertNil([fixtureDefaults objectForKey:@"WifiZoneLongitude"]);
}
- (void)testWifiPlacesMigrationRetainsOldKeysWhenNewSaveFails {
    TestWifiDefaults *failing = [[TestWifiDefaults alloc] initWithSuiteName:self.defaultsSuite];
    setFixtureDefaults(failing);
    failing.rejectPlaces = YES;
    NSArray *zones = @[@{@"name": @"Home", @"latitude": @45.5, @"longitude": @(-122.67)}];
    [failing setObject:zones forKey:GLWifiZonesDefaultsName];
    XCTAssertEqual(self.manager.wifiPlaces.count, 1);
    XCTAssertNil([failing objectForKey:GLWifiPlacesDefaultsName]);
    XCTAssertEqualObjects([failing objectForKey:GLWifiZonesDefaultsName], zones);
    [failing removeObjectForKey:GLWifiZonesDefaultsName];
    [failing setObject:@"Home" forKey:@"WifiZoneName"];
    [failing setObject:@45.5 forKey:@"WifiZoneLatitude"];
    [failing setObject:@(-122.67) forKey:@"WifiZoneLongitude"];
    XCTAssertEqual(self.manager.wifiPlaces.count, 1);
    XCTAssertEqualObjects([failing objectForKey:@"WifiZoneName"], @"Home");
    failing.rejectPlaces = NO;
    XCTAssertEqual(self.manager.wifiPlaces.count, 1);
    XCTAssertNotNil([failing objectForKey:GLWifiPlacesDefaultsName]);
    XCTAssertNil([failing objectForKey:@"WifiZoneName"]);
}
- (void)testWifiPlaceMatchingUsesFixedDistancePlusCappedAccuracy {
    [self.manager replaceWifiPlaces:@[[self wifiPlace:@"Shared" latitude:45.5]]];
    NSDate *now = [NSDate dateWithTimeIntervalSinceNow:-1];
    XCTAssertEqual(GLWifiPlaceMatchDistance, 300);
    XCTAssertNotNil([self.manager matchingWifiPlaceForSSID:@"Shared" location:[self wifiFixAtDistance:299 accuracy:0 date:now]]);
    XCTAssertNil([self.manager matchingWifiPlaceForSSID:@"Shared" location:[self wifiFixAtDistance:301 accuracy:0 date:now]]);
    XCTAssertNotNil([self.manager matchingWifiPlaceForSSID:@"Shared" location:[self wifiFixAtDistance:340 accuracy:50 date:now]]);
    XCTAssertNil([self.manager matchingWifiPlaceForSSID:@"Shared" location:[self wifiFixAtDistance:360 accuracy:50 date:now]]);
    CLLocation *center = [self wifiFixAtDistance:0 accuracy:0 date:now];
    CLLocation *edge = [self wifiFixAtDistance:350 accuracy:0 date:now];
    CLLocationAccuracy accuracy = [center distanceFromLocation:edge] - GLWifiPlaceMatchDistance;
    edge = [[CLLocation alloc] initWithCoordinate:edge.coordinate altitude:10 horizontalAccuracy:accuracy
        verticalAccuracy:5 course:0 speed:2 timestamp:now];
    XCTAssertNotNil([self.manager matchingWifiPlaceForSSID:@"Shared" location:edge]);
    for(NSNumber *error in @[@200, @500]) {
        XCTAssertNotNil([self.manager matchingWifiPlaceForSSID:@"Shared" location:[self wifiFixAtDistance:490 accuracy:error.doubleValue date:now]]);
        XCTAssertNil([self.manager matchingWifiPlaceForSSID:@"Shared" location:[self wifiFixAtDistance:510 accuracy:error.doubleValue date:now]]);
    }
    XCTAssertNil([self.manager matchingWifiPlaceForSSID:@"Shared" location:[self wifiFixAtDistance:0 accuracy:-1 date:now]]);
    XCTAssertNil([self.manager matchingWifiPlaceForSSID:@"Shared" location:[self wifiFixAtDistance:0 accuracy:NAN date:now]]);
    XCTAssertNil([self.manager matchingWifiPlaceForSSID:@"Shared" location:[self wifiFixAtDistance:0 accuracy:INFINITY date:now]]);
    XCTAssertNil([self.manager matchingWifiPlaceForSSID:nil location:[self wifiFixAtDistance:0 accuracy:5 date:now]]);
    XCTAssertNil([self.manager matchingWifiPlaceForSSID:@"Other" location:[self wifiFixAtDistance:0 accuracy:5 date:now]]);
}
- (void)testWifiPlacesSharingSSIDChooseNearestCenter {
    NSMutableDictionary *first = [self wifiPlace:@"Home" latitude:45.5];
    NSMutableDictionary *second = [self wifiPlace:@"Work" latitude:45.501];
    first[@"networks"] = @[@"eduroam"]; second[@"networks"] = @[@"eduroam"];
    XCTAssertTrue(([self.manager replaceWifiPlaces:@[first, second]]));
    CLLocation *fix = [self wifiFixAtDistance:100 accuracy:5 date:NSDate.date];
    XCTAssertEqualObjects([self.manager matchingWifiPlaceForSSID:@"eduroam" location:fix][@"id"], second[@"id"]);
    XCTAssertNil([self.manager matchingWifiPlaceForSSID:@"eduroam" location:[self wifiFixAtDistance:1000 accuracy:5 date:NSDate.date]]);
}
- (void)testWifiPlacePointPreservesHistoryTimestampAndCapsAccuracy {
    [self.manager replaceWifiPlaces:@[[self wifiPlace:@"Home" latitude:45.5]]];
    CLLocation *old = [self location:46 time:NSDate.date.timeIntervalSince1970 - 300];
    CLLocation *current = [self location:45.5001 time:NSDate.date.timeIntervalSince1970 - 1];
    NSArray<CLLocation *> *result = [self.manager locationsByApplyingWifiPlace:@[old, current] networkInfo:@{@"SSID": @"Home"}];
    XCTAssertEqual(result.count, 2);
    XCTAssertEqual(result[0], old);
    XCTAssertEqual(result[1].coordinate.latitude, 45.5);
    XCTAssertEqualObjects(result[1].timestamp, current.timestamp);
    XCTAssertEqual(result[1].horizontalAccuracy, 5);
    XCTAssertEqual(result[1].verticalAccuracy, -1);
    for(NSNumber *accuracy in @[@150, @300, @500]) {
        CLLocation *coarse = [[CLLocation alloc] initWithCoordinate:current.coordinate altitude:10 horizontalAccuracy:accuracy.doubleValue
            verticalAccuracy:5 course:0 speed:2 timestamp:current.timestamp];
        CLLocation *point = [self.manager locationsByApplyingWifiPlace:@[coarse] networkInfo:@{@"SSID": @"Home"}].lastObject;
        XCTAssertEqual(point.horizontalAccuracy, MIN(300, accuracy.doubleValue));
        XCTAssertLessThanOrEqual(point.horizontalAccuracy, coarse.horizontalAccuracy);
    }
    XCTAssertEqualObjects(([self.manager locationsByApplyingWifiPlace:@[old] networkInfo:@{@"SSID": @"Home"}]), (@[old]));
    XCTAssertEqualObjects(([self.manager locationsByApplyingWifiPlace:@[current] networkInfo:@{}]), (@[current]));
}
- (void)testMaxSavedPointErrorKeepsWifiPlacePoints {
    for(NSNumber *rejectJumps in @[@NO, @YES]) {
        TestLocationHealthManager *manager = [self healthManager];
        manager.wifiInfo = @{@"SSID": @"Home"};
        manager.discardPointsWithinDistance = -1; manager.discardPointsWithinSeconds = 0;
        manager.discardPointsOutsideAccuracy = 50;
        [manager setAdvancedTrackingOption:rejectJumps forKey:@"reject_jumps"];
        [manager startAllUpdates];
        [manager replaceWifiPlaces:@[[self wifiPlace:@"Home" latitude:45.5]]];
        NSUInteger before = self.count;
        [manager processLocations:@[[self wifiFixAtDistance:80 accuracy:150 date:[NSDate dateWithTimeIntervalSinceNow:-2]]]];
        XCTAssertEqual(self.count, before + 1, @"On the place's network its point saves however coarse the fix");
        XCTAssertEqual(manager.lastLocation.coordinate.latitude, 45.5);
        manager.wifiInfo = @{@"SSID": @"Other"};
        [manager processLocations:@[[self wifiFixAtDistance:5000 accuracy:150 date:[NSDate dateWithTimeIntervalSinceNow:-1]]]];
        XCTAssertEqual(self.count, before + 1, @"Elsewhere a fix beyond Max Saved-Point Error is still dropped");
    }
}
- (void)testDiscardPointsWithoutGPSKeepsWifiPlacePoints {
    TestLocationHealthManager *manager = [self healthManager];
    manager.wifiInfo = @{@"SSID": @"Home"};
    manager.discardPointsWithinDistance = -1; manager.discardPointsWithinSeconds = 0;
    manager.discardPointsOutsideAccuracy = -1;
    manager.discardPointsWithoutGPS = YES;
    [manager startAllUpdates];
    [manager replaceWifiPlaces:@[[self wifiPlace:@"Home" latitude:45.5]]];
    NSUInteger before = self.count;
    // Indoors iOS often locates by Wi-Fi alone: no altitude and no speed.
    CLLocation *wifiOnly = [[CLLocation alloc] initWithCoordinate:CLLocationCoordinate2DMake(45.5004, -122.67) altitude:0
        horizontalAccuracy:40 verticalAccuracy:-1 course:-1 speed:-1 timestamp:[NSDate dateWithTimeIntervalSinceNow:-2]];
    [manager processLocations:@[wifiOnly]];
    XCTAssertEqual(self.count, before + 1, @"On the place's network its point saves even from a fix without GPS");
    manager.wifiInfo = @{@"SSID": @"Other"};
    CLLocation *elsewhere = [[CLLocation alloc] initWithCoordinate:CLLocationCoordinate2DMake(45.55, -122.67) altitude:0
        horizontalAccuracy:40 verticalAccuracy:-1 course:-1 speed:-1 timestamp:[NSDate dateWithTimeIntervalSinceNow:-1]];
    [manager processLocations:@[elsewhere]];
    XCTAssertEqual(self.count, before + 1, @"Elsewhere a fix without GPS is still dropped");
}
- (void)testWifiPlaceNothingDropsOnlyInsideFixesWithoutChangingAcceptedState {
    TestLocationHealthManager *manager = [self healthManager];
    manager.wifiInfo = @{@"SSID": @"Home"};
    [manager setAdvancedTrackingOption:@YES forKey:@"automatic_location_retry"];
    manager.discardPointsWithinDistance = -1; manager.discardPointsWithinSeconds = 0;
    manager.discardPointsOutsideAccuracy = -1;
    manager.discardPointsWithinDistanceDuringTrip = -1; manager.discardPointsWithinSecondsDuringTrip = 0;
    [manager startAllUpdates];
    NSMutableDictionary *place = [self wifiPlace:@"Home" latitude:45.5]; place[@"record"] = @"nothing";
    [manager replaceWifiPlaces:@[place]];
    CLLocation *outside = [self location:45.51 time:NSDate.date.timeIntervalSince1970 - 300];
    CLLocation *inside = [self location:45.5 time:NSDate.date.timeIntervalSince1970 - 1];
    [manager processLocations:@[outside, inside]];
    XCTAssertEqual(self.count, 1);
    XCTAssertEqualObjects(manager.lastLocation, outside);
    XCTAssertEqualObjects(manager.lastReceivedLocation, inside);
    NSDictionary *accepted = [manager valueForKey:@"lastLocationDictionary"];
    FMDatabase *trip = [FMDatabase databaseWithPath:@":memory:"]; [trip open];
    [trip executeUpdate:@"CREATE TABLE trips (id INTEGER PRIMARY KEY, timestamp REAL, latitude REAL, longitude REAL)"];
    [manager setValue:trip forKey:@"tripdb"];
    [fixtureDefaults setObject:[NSDate dateWithTimeIntervalSinceNow:-600] forKey:GLTripStartTimeDefaultsName];
    TestLocationManager *location = (TestLocationManager *)manager.locationManager;
    NSUInteger starts = location.startCount, stops = location.stopCount;
    for(int t = 100; t <= 250; t += 10) {
        manager.healthUptime = t;
        [manager processLocations:@[[self location:45.5 time:NSDate.date.timeIntervalSince1970 - 1]]];
    }
    XCTAssertEqual(self.count, 1);
    XCTAssertEqualObjects(manager.lastLocation, outside);
    XCTAssertEqualObjects([manager valueForKey:@"lastLocationDictionary"], accepted);
    XCTAssertEqual(manager.currentTripPoints.count, 0);
    XCTAssertEqual(manager.currentTripDistance, 0);
    XCTAssertEqual(location.startCount, starts); XCTAssertEqual(location.stopCount, stops);
    XCTAssertEqual([manager.locationUpdateHealth[@"attempts"] intValue], 0);
    XCTAssertEqualObjects(manager.locationUpdateHealth[@"state"], @"points_skipped");
    XCTAssertGreaterThan([manager.locationUpdateHealth[@"rejected"][@"wifi_place"] intValue], 0);
    manager.wifiInfo = @{@"SSID": @"Other"};
    [manager processLocations:@[[self location:45.5 time:NSDate.date.timeIntervalSince1970 - 1]]];
    XCTAssertEqual(self.count, 2);
}
- (void)testWifiPlaceNothingDoesNotWriteHealthOrReplay {
    TestLocationHealthManager *manager = [self healthManager];
    manager.wifiInfo = @{@"SSID": @"Home"};
    [manager setValue:@YES forKey:@"trackingEnabled"];
    NSMutableDictionary *place = [self wifiPlace:@"Home" latitude:45.5]; place[@"record"] = @"nothing";
    [manager replaceWifiPlaces:@[place]];
    Class healthClass = NSClassFromString(@"WhereWolf.HealthTripRecorder") ?: NSClassFromString(@"HealthTripRecorder");
    Method health = class_getInstanceMethod(healthClass, NSSelectorFromString(@"recordAcceptedLocation:"));
    Method replay = class_getClassMethod(NSClassFromString(@"RecentLocationHistory"), NSSelectorFromString(@"recordUpdate:"));
    XCTAssertTrue(health != NULL && replay != NULL);
    if(!health || !replay) return;
    __block NSUInteger healthWrites = 0, replayWrites = 0;
    IMP healthSpy = imp_implementationWithBlock(^(id receiver, CLLocation *fix) { healthWrites++; });
    IMP replaySpy = imp_implementationWithBlock(^(id receiver, NSDictionary *update) { replayWrites++; });
    IMP originalHealth = method_setImplementation(health, healthSpy);
    IMP originalReplay = method_setImplementation(replay, replaySpy);
    @try {
        [manager processLocations:@[[self location:45.5 time:NSDate.date.timeIntervalSince1970 - 1]]];
    } @finally {
        method_setImplementation(health, originalHealth); method_setImplementation(replay, originalReplay);
        imp_removeBlock(healthSpy); imp_removeBlock(replaySpy);
    }
    XCTAssertEqual(healthWrites, 0); XCTAssertEqual(replayWrites, 0);
    XCTAssertNil(manager.lastLocation);
    XCTAssertEqual(self.count, 0);
}
- (void)testWifiPlaceNothingUsesEachFixAccuracyWithTheSameCap {
    TestLocationHealthManager *manager = [self healthManager];
    manager.wifiInfo = @{@"SSID": @"Home"};
    manager.discardPointsWithinDistance = -1; manager.discardPointsWithinSeconds = 0;
    manager.discardPointsOutsideAccuracy = -1;
    [manager setValue:@YES forKey:@"trackingEnabled"];
    NSMutableDictionary *place = [self wifiPlace:@"Home" latitude:45.5]; place[@"record"] = @"nothing";
    [manager replaceWifiPlaces:@[place]];
    CLLocation *allowed = [self wifiFixAtDistance:510 accuracy:500 date:[NSDate dateWithTimeIntervalSinceNow:-2]];
    [manager processLocations:@[
        [self wifiFixAtDistance:490 accuracy:500 date:[NSDate dateWithTimeIntervalSinceNow:-3]], allowed,
        [self wifiFixAtDistance:0 accuracy:5 date:[NSDate dateWithTimeIntervalSinceNow:-1]]]];
    XCTAssertEqual(self.count, 1);
    XCTAssertEqualObjects(manager.lastLocation, allowed);
}
- (void)testWifiPlaceNothingRequiresFreshCurrentMatchAndAllowsOutsideCurrentFix {
    TestLocationHealthManager *manager = [self healthManager];
    manager.wifiInfo = @{@"SSID": @"Home"};
    manager.discardPointsWithinDistance = -1; manager.discardPointsWithinSeconds = 0;
    manager.discardPointsOutsideAccuracy = -1;
    [manager setValue:@YES forKey:@"trackingEnabled"];
    NSMutableDictionary *place = [self wifiPlace:@"Home" latitude:45.5]; place[@"record"] = @"nothing";
    [manager replaceWifiPlaces:@[place]];
    [manager processLocations:@[[self location:45.5 time:NSDate.date.timeIntervalSince1970 - 300]]];
    XCTAssertEqual(self.count, 1);
    [manager processLocations:@[[self location:45.5 time:NSDate.date.timeIntervalSince1970 - 2], [self location:45.51 time:NSDate.date.timeIntervalSince1970 - 1]]];
    XCTAssertEqual(self.count, 3);
}
- (void)testWifiPlacePointSavesArrivalAndHeartbeatsOnly {
    TestLocationHealthManager *manager = [self healthManager];
    manager.wifiInfo = @{@"SSID": @"Home"};
    manager.discardPointsWithinDistance = 10; manager.discardPointsWithinSeconds = 5;
    manager.discardPointsOutsideAccuracy = -1;
    [manager setValue:@YES forKey:@"trackingEnabled"];
    [manager replaceWifiPlaces:@[[self wifiPlace:@"Home" latitude:45.5]]];
    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    [manager setValue:[self location:45.50004 time:now - 600] forKey:@"lastLocation"];
    [manager processLocations:@[[self location:45.5003 time:now - 19], [self location:45.5002 time:now - 10]]];
    XCTAssertEqual(self.count, 1, @"Arrival saves the point inside the distance filter and drops the earlier inside fix.");
    XCTAssertEqual(manager.lastLocation.coordinate.latitude, 45.5);
    [manager processLocations:@[[self location:45.5004 time:now - 9]]];
    XCTAssertEqual(self.count, 1);
    CLLocation *point = manager.lastLocation;
    [manager setValue:[[CLLocation alloc] initWithCoordinate:point.coordinate altitude:0 horizontalAccuracy:5 verticalAccuracy:-1
        course:-1 speed:0 timestamp:[NSDate dateWithTimeIntervalSince1970:now - 8 - GLWifiPlaceHeartbeatInterval]] forKey:@"lastLocation"];
    [manager processLocations:@[[self location:45.5001 time:now - 8]]];
    XCTAssertEqual(self.count, 2, @"A heartbeat saves the point again.");
}
- (void)testWifiPlaceMatchSurvivesAnUnnamedNetworkUntilAnotherNetworkOrLeaving {
    TestLocationHealthManager *manager = [self healthManager];
    manager.discardPointsWithinDistance = -1; manager.discardPointsWithinSeconds = 0;
    manager.discardPointsOutsideAccuracy = -1;
    [manager setValue:@YES forKey:@"trackingEnabled"];
    NSMutableDictionary *place = [self wifiPlace:@"Home" latitude:45.5]; place[@"record"] = @"nothing";
    [manager replaceWifiPlaces:@[place]];
    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    manager.wifiInfo = @{};
    [manager processLocations:@[[self location:45.5 time:now - 10]]];
    XCTAssertEqual(self.count, 1, @"An unnamed network never starts a match.");
    manager.wifiInfo = @{@"SSID": @"Home"};
    [manager processLocations:@[[self location:45.5001 time:now - 9]]];
    manager.wifiInfo = @{};
    [manager processLocations:@[[self location:45.5002 time:now - 8]]];
    XCTAssertEqual(self.count, 1, @"An unnamed network keeps the match inside the place.");
    [manager processLocations:@[[self location:45.51 time:now - 7]]];
    XCTAssertEqual(self.count, 2, @"A fix outside ends the match.");
    [manager processLocations:@[[self location:45.5 time:now - 6]]];
    XCTAssertEqual(self.count, 3, @"Returning without the network does not resume it.");
    manager.wifiInfo = @{@"SSID": @"Home"};
    [manager processLocations:@[[self location:45.5001 time:now - 5]]];
    manager.wifiInfo = @{@"SSID": @"Other"};
    [manager processLocations:@[[self location:45.5002 time:now - 4]]];
    XCTAssertEqual(self.count, 4, @"Another network ends the match.");
}
- (void)testWifiCatalogMigratesBySSIDAndEnforces64MostRecent {
    [fixtureDefaults setObject:@[
        @{@"SSID": @"CorpNet", @"BSSID": @"one"}, @{@"name": @"CorpNet", @"bssid": @"two"}, @{@"name": @"Guest"}]
        forKey:GLWifiKnownNetworksDefaultsName];
    NSArray *migrated = [GLManager knownWifiNetworks];
    XCTAssertEqual(migrated.count, 2);
    for(NSDictionary *entry in migrated) { XCTAssertNil(entry[@"bssid"]); XCTAssertNil(entry[@"BSSID"]); XCTAssertNotNil(entry[@"days"]); }
    NSDate *now = NSDate.date;
    for(NSUInteger i = 0; i < 65; i++) {
        [self.manager rememberWifiNetworkInfo:@{@"SSID": [NSString stringWithFormat:@"Network-%lu", (unsigned long)i]}
            location:nil date:[now dateByAddingTimeInterval:i]];
    }
    NSArray *known = [GLManager knownWifiNetworksAtDate:[now dateByAddingTimeInterval:65]];
    XCTAssertEqual(known.count, 64);
    XCTAssertEqualObjects(known.firstObject[@"name"], @"Network-64");
    XCTAssertFalse([[known valueForKey:@"name"] containsObject:@"Network-0"]);
    [self.manager rememberWifiNetworkInfo:@{@"SSID": @"Network-64", @"BSSID": @"third"} location:nil date:[now dateByAddingTimeInterval:66]];
    XCTAssertEqual([GLManager knownWifiNetworksAtDate:[now dateByAddingTimeInterval:66]].count, 64);
}
- (void)testWifiCatalogCountsConsecutiveGapsUpToTenMinutesAndSplitsDays {
    NSDate *midnight = [NSDate dateWithTimeIntervalSince1970:1793750400]; // 2026-11-04 UTC
    NSDate *first = [midnight dateByAddingTimeInterval:-300];
    [self.manager rememberWifiNetworkInfo:@{@"SSID": @"Home"} location:nil date:first];
    [self.manager rememberWifiNetworkInfo:@{@"SSID": @"Home"} location:nil date:[midnight dateByAddingTimeInterval:300]];
    NSDictionary *entry = [GLManager knownWifiNetworksAtDate:midnight].firstObject;
    NSArray *values = [entry[@"days"] allValues];
    XCTAssertEqual(values.count, 2);
    for(NSNumber *seconds in values) XCTAssertEqual(seconds.doubleValue, 300);
    NSDate *late = [midnight dateByAddingTimeInterval:901];
    [self.manager rememberWifiNetworkInfo:@{@"SSID": @"Home"} location:nil date:late];
    entry = [GLManager knownWifiNetworksAtDate:late].firstObject;
    XCTAssertEqualObjects(entry[@"days"], (@{@"2026-11-03": @300, @"2026-11-04": @300}));
    [self.manager rememberWifiNetworkInfo:@{} location:nil date:[late dateByAddingTimeInterval:1]];
    [self.manager rememberWifiNetworkInfo:@{@"SSID": @"Home"} location:nil date:[late dateByAddingTimeInterval:2]];
    XCTAssertEqualObjects([GLManager knownWifiNetworksAtDate:late].firstObject[@"days"], entry[@"days"]);
    NSArray *sixDays = [GLManager knownWifiNetworksAtDate:[midnight dateByAddingTimeInterval:6 * 86400]];
    XCTAssertEqualObjects(sixDays.firstObject[@"days"], (@{@"2026-11-04": @300}));
    NSArray *pruned = [GLManager knownWifiNetworksAtDate:[midnight dateByAddingTimeInterval:7 * 86400]];
    XCTAssertEqual([pruned.firstObject[@"days"] count], 0);
}
- (void)testWifiCatalogKeepsLastAccurateCoordinateAndWritesOnlyChanges {
    TestWifiDefaults *defaults = [[TestWifiDefaults alloc] initWithSuiteName:self.defaultsSuite];
    setFixtureDefaults(defaults);
    NSDate *now = NSDate.date;
    CLLocation *good = [self wifiFixAtDistance:0 accuracy:100 date:now];
    [self.manager rememberWifiNetworkInfo:@{@"SSID": @"Home"} location:good date:now];
    NSUInteger writes = defaults.catalogWrites;
    [self.manager rememberWifiNetworkInfo:@{@"SSID": @"Home"} location:good date:now];
    XCTAssertEqual(defaults.catalogWrites, writes);
    [GLManager knownWifiNetworksAtDate:now]; XCTAssertEqual(defaults.catalogWrites, writes);
    for(NSNumber *accuracy in @[@101, @(-1), @(NAN)]) {
        [self.manager rememberWifiNetworkInfo:@{@"SSID": @"Home"}
            location:[self wifiFixAtDistance:500 accuracy:accuracy.doubleValue date:now] date:now];
    }
    NSDictionary *entry = [GLManager knownWifiNetworksAtDate:now].firstObject;
    XCTAssertEqualObjects(entry[@"latitude"], @45.5);
    XCTAssertEqualObjects(entry[@"longitude"], @(-122.67));
    XCTAssertEqual(defaults.catalogWrites, writes);
    [self.manager rememberWifiNetworkInfo:@{@"SSID": @"New"} location:[self wifiFixAtDistance:0 accuracy:101 date:now] date:now];
    entry = [[GLManager knownWifiNetworksAtDate:now] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"name == 'New'"]].firstObject;
    XCTAssertNil(entry[@"latitude"]);
}
- (void)testFrequentWifiNetworksThresholdExclusionOrderingAndTopThree {
    NSDate *now = [NSDate dateWithTimeIntervalSince1970:1793750400];
    NSMutableArray *catalog = [NSMutableArray array];
    NSArray *names = @[@"Assigned", @"First", @"Second", @"Third", @"Fourth", @"Short"];
    NSArray *seconds = @[@25000, @20000, @10000, @7200, @3600, @3599];
    for(NSUInteger i = 0; i < names.count; i++) [catalog addObject:@{@"name": names[i], @"lastSeen": @(now.timeIntervalSince1970), @"days": @{@"2026-11-04": seconds[i]}}];
    [fixtureDefaults setObject:catalog forKey:GLWifiKnownNetworksDefaultsName];
    NSArray *frequent = [GLManager frequentWifiNetworksAtDate:now places:@[[self wifiPlace:@"Assigned" latitude:45.5]]];
    XCTAssertEqualObjects([frequent valueForKey:@"name"], (@[@"First", @"Second", @"Third"]));
    NSArray *threshold = [GLManager frequentWifiNetworksAtDate:now places:@[@{@"networks": @[@"Assigned", @"First", @"Second", @"Third"]}]];
    XCTAssertEqualObjects([threshold valueForKey:@"name"], (@[@"Fourth"]));
    XCTAssertEqualObjects(threshold.firstObject[@"connectedSeconds"], @3600);
    XCTAssertEqual(([GLManager frequentWifiNetworksAtDate:[now dateByAddingTimeInterval:7 * 86400] places:@[]].count), 0);
}
- (void)testWifiPlaceLegacyRadiusIsIgnoredAndDroppedOnSave {
    NSDictionary *point = [self wifiPlace:@"Home" latitude:45.5];
    for(NSNumber *legacy in @[@25, @2000]) {
        NSMutableDictionary *place = point.mutableCopy;
        place[@"radius"] = legacy;
        [fixtureDefaults setObject:@[place] forKey:GLWifiPlacesDefaultsName];
        XCTAssertEqualObjects(self.manager.wifiPlaces, (@[point]));
        XCTAssertNotNil([self.manager matchingWifiPlaceForSSID:@"Home" location:[self wifiFixAtDistance:299 accuracy:0 date:NSDate.date]]);
        XCTAssertNil([self.manager matchingWifiPlaceForSSID:@"Home" location:[self wifiFixAtDistance:510 accuracy:200 date:NSDate.date]]);
        XCTAssertTrue(([self.manager replaceWifiPlaces:@[place]]));
        NSArray *saved = [fixtureDefaults objectForKey:GLWifiPlacesDefaultsName];
        XCTAssertEqualObjects(saved, (@[point]));
        XCTAssertNil(saved.firstObject[@"radius"]);
    }
    for(id legacy in @[@(NAN), @YES, @"unused", NSNull.null]) {
        NSMutableDictionary *place = point.mutableCopy;
        place[@"radius"] = legacy;
        XCTAssertEqualObjects(([GLManager validatedWifiPlaces:@[place]]), (@[point]));
    }
}
- (void)testWifiPlaceValidationIsAtomicAndAllowsSharedSSID {
    NSMutableDictionary *place = [self wifiPlace:@"Home" latitude:45.5];
    place[@"networks"] = @[@"Home", @"Home", @" Home "];
    NSArray *valid = [GLManager validatedWifiPlaces:@[place]];
    XCTAssertEqualObjects(valid.firstObject[@"networks"], (@[@"Home", @" Home "]));
    XCTAssertTrue(([self.manager replaceWifiPlaces:@[place]]));
    NSArray *before = self.manager.wifiPlaces;
    for(NSDictionary *change in @[@{@"id": @"bad"}, @{@"id": @""}, @{@"id": NSNull.null}, @{@"symbol": @"trash"}, @{@"color": @"black"}, @{@"record": @"stop"},
        @{@"networks": @[]}, @{@"networks": @[@""]}, @{@"networks": @[[@"é" stringByPaddingToLength:17 withString:@"é" startingAtIndex:0]]},
        @{@"latitude": @91}]) {
        NSMutableDictionary *invalid = [place mutableCopy]; invalid[@"id"] = NSUUID.UUID.UUIDString; [invalid addEntriesFromDictionary:change];
        XCTAssertNil(([GLManager validatedWifiPlaces:@[invalid]]));
        XCTAssertFalse(([self.manager replaceWifiPlaces:@[place, invalid]]));
        XCTAssertEqualObjects(self.manager.wifiPlaces, before);
    }
    NSMutableDictionary *sameID = [place mutableCopy];
    XCTAssertNil(([GLManager validatedWifiPlaces:@[place, sameID]]));
    sameID[@"id"] = NSUUID.UUID.UUIDString;
    XCTAssertNotNil(([GLManager validatedWifiPlaces:@[place, sameID]]));
    place[@"networks"] = @[[ @"é" stringByPaddingToLength:16 withString:@"é" startingAtIndex:0]];
    XCTAssertNotNil(([GLManager validatedWifiPlaces:@[place]]));
}
- (void)testUsageProfilesApplyAndRecognizeCustomEdits {
    for(NSInteger profile = 1; profile <= 5; profile++) {
        [self.manager applyUsageProfile:profile];
        XCTAssertEqual(self.manager.usageProfile, profile);
        XCTAssertFalse(self.manager.trackingEnabled);
        XCTAssertFalse(self.manager.visitTrackingEnabled);
        XCTAssertEqual(self.manager.discardPointsWithinDistance, -1);
        XCTAssertEqual(self.manager.discardPointsWithinSeconds, 0);
        XCTAssertEqual(self.manager.discardPointsOutsideAccuracy, -1);
    }
    XCTAssertEqual(self.manager.activityType, CLActivityTypeAutomotiveNavigation);
    XCTAssertEqual(self.manager.desiredAccuracy, kCLLocationAccuracyBestForNavigation);
    self.manager.discardPointsWithinDistance = 25;
    XCTAssertEqual(self.manager.usageProfile, 0);
    [self.manager applyUsageProfile:4];
    XCTAssertEqual(self.manager.activityType, CLActivityTypeFitness);
    XCTAssertEqual(self.manager.desiredAccuracy, kCLLocationAccuracyBest);
}

- (void)testLegacyUsageProfileDictionariesStayUnchanged {
    NSDictionary *highResolution = @{
        GLSignificantLocationModeDefaultsName: @(kGLTrackingModeStandard),
        GLDesiredAccuracyDefaultsName: @(kCLLocationAccuracyBest),
        GLActivityTypeDefaultsName: @(CLActivityTypeOther),
        GLPausesAutomaticallyDefaultsName: @NO,
        GLResumesAutomaticallyDefaultsName: @-1,
        GLStopsAutomaticallyDefaultsName: @-1,
        GLStopsAutomaticallyAfterDefaultsName: @180,
        GLDiscardPointsWithinDistanceDefaultsName: @-1,
        GLDiscardPointsWithinSecondsDefaultsName: @0,
        GLDiscardPointsOutsideAccuracyDefaultsName: @-1,
        GLBackgroundIndicatorDefaultsName: @YES,
        GLVisitTrackingEnabledDefaultsName: @NO
    };
    NSArray<NSDictionary *> *overrides = @[
        @{},
        @{GLSignificantLocationModeDefaultsName: @(kGLTrackingModeSignificant),
          GLDesiredAccuracyDefaultsName: @(kCLLocationAccuracyHundredMeters),
          GLPausesAutomaticallyDefaultsName: @YES, GLResumesAutomaticallyDefaultsName: @500,
          GLBackgroundIndicatorDefaultsName: @NO},
        @{GLSignificantLocationModeDefaultsName: @(kGLTrackingModeStandardAndSignificant),
          GLDesiredAccuracyDefaultsName: @(kCLLocationAccuracyHundredMeters), GLStopsAutomaticallyDefaultsName: @50},
        @{GLActivityTypeDefaultsName: @(CLActivityTypeFitness)},
        @{GLDesiredAccuracyDefaultsName: @(kCLLocationAccuracyBestForNavigation),
          GLActivityTypeDefaultsName: @(CLActivityTypeAutomotiveNavigation)}
    ];
    for(NSUInteger index = 0; index < overrides.count; index++) {
        [NSUserDefaults.standardUserDefaults removePersistentDomainForName:self.defaultsSuite];
        NSMutableDictionary *expected = highResolution.mutableCopy;
        [expected addEntriesFromDictionary:overrides[index]];
        [self.manager applyUsageProfile:index + 1];
        NSMutableDictionary *actual = [[NSUserDefaults.standardUserDefaults persistentDomainForName:self.defaultsSuite] mutableCopy];
        [actual removeObjectForKey:GLDidPauseByRadiusDefaultsName];
        XCTAssertEqualObjects(actual, expected, @"Preset %lu", (unsigned long)index + 1);
    }
}

- (void)testEverydayDetailedAppliesAndRecognizesItsSavedPointThresholds {
    [self.manager applyUsageProfile:6];
    XCTAssertEqual(self.manager.usageProfile, 6);
    XCTAssertEqual(self.manager.trackingMode, kGLTrackingModeStandard);
    XCTAssertEqual(self.manager.desiredAccuracy, kCLLocationAccuracyBest);
    XCTAssertEqual(self.manager.activityType, CLActivityTypeOther);
    XCTAssertFalse(self.manager.pausesAutomatically);
    XCTAssertEqual(self.manager.resumesAfterDistance, -1);
    XCTAssertEqual(self.manager.stopsAutomaticallyRadius, -1);
    XCTAssertEqual(self.manager.stopsAutomaticallyAfterSeconds, 180);
    XCTAssertFalse(self.manager.showBackgroundLocationIndicator);
    XCTAssertFalse(self.manager.visitTrackingEnabled);
    XCTAssertEqual(self.manager.discardPointsWithinDistance, 10);
    XCTAssertEqual(self.manager.discardPointsWithinSeconds, 5);
    XCTAssertEqual(self.manager.discardPointsOutsideAccuracy, 50);
    XCTAssertFalse(self.manager.trackingEnabled);
    self.manager.discardPointsOutsideAccuracy = -1;
    XCTAssertEqual(self.manager.usageProfile, 0, @"Turning the error limit off is a custom setting");
    [self.manager applyUsageProfile:6];
    self.manager.discardPointsWithinSeconds = 1;
    XCTAssertEqual(self.manager.usageProfile, 0);
    [self.manager applyUsageProfile:6];
    self.manager.showBackgroundLocationIndicator = YES;
    XCTAssertEqual(self.manager.usageProfile, 0);
}

- (void)testRecommendedSettingsMatchANewInstallAndKeepEverythingElse {
    [self.manager applyUsageProfile:1];
    self.manager.discardPointsWithoutGPS = NO;
    self.manager.desiredAccuracyDuringTrip = kCLLocationAccuracyHundredMeters;
    self.manager.discardPointsWithoutGPSDuringTrip = NO;
    for(NSString *key in GLManager.recommendedTrackingOptions) [self.manager setAdvancedTrackingOption:@NO forKey:key];
    [self.manager setAdvancedTrackingOption:@YES forKey:@"adaptive"];
    [self.manager replaceWifiPlaces:@[[self wifiPlace:@"Home" latitude:45.5]]];
    [self.manager applyRecommendedSettings];
    XCTAssertEqual(self.manager.usageProfile, 6);
    XCTAssertEqual(self.manager.discardPointsOutsideAccuracy, 50);
    XCTAssertTrue(self.manager.discardPointsWithoutGPS);
    XCTAssertEqual(self.manager.desiredAccuracyDuringTrip, kCLLocationAccuracyBest);
    XCTAssertTrue(self.manager.discardPointsWithoutGPSDuringTrip);
    for(NSString *key in GLManager.recommendedTrackingOptions) {
        XCTAssertTrue([self.manager.advancedTrackingOptions[key] boolValue], @"%@", key);
    }
    XCTAssertTrue([self.manager.advancedTrackingOptions[@"adaptive"] boolValue], @"Options outside the recommendation stay");
    XCTAssertEqual(self.manager.wifiPlaces.count, 1);

    // The same setup a new install starts with.
    [NSUserDefaults.standardUserDefaults removePersistentDomainForName:self.defaultsSuite];
    [GLManager initializeUsageProfileDefaults:NSUserDefaults.standardUserDefaults domainName:self.defaultsSuite];
    NSDictionary *fresh = self.manager.advancedTrackingOptions;
    for(NSString *key in GLManager.recommendedTrackingOptions) XCTAssertTrue([fresh[key] boolValue], @"%@", key);
}

- (void)testFreshPreferencesDefaultToEverydayDetailedWithoutStartingTracking {
    [NSUserDefaults.standardUserDefaults removePersistentDomainForName:self.defaultsSuite];
    [GLManager initializeUsageProfileDefaults:NSUserDefaults.standardUserDefaults domainName:self.defaultsSuite];
    XCTAssertEqual(self.manager.usageProfile, 6);
    XCTAssertEqual(self.manager.discardPointsWithinDistance, 10);
    XCTAssertEqual(self.manager.discardPointsWithinSeconds, 5);
    XCTAssertEqual(self.manager.discardPointsOutsideAccuracy, 50);
    XCTAssertTrue(self.manager.discardPointsWithoutGPS);
    NSDictionary *options = self.manager.advancedTrackingOptions;
    for(NSString *key in @[@"automatic_location_retry", @"background_recovery", @"explicit_service_session",
                           @"reject_jumps", @"background_uploads", @"connectivity_retry"]) {
        XCTAssertTrue([options[key] boolValue], @"%@ starts on for new installs", key);
    }
    XCTAssertFalse([options[@"adaptive"] boolValue]);
    XCTAssertFalse([options[@"location_health_log"] boolValue]);
    XCTAssertFalse([[GLManager normalizedTrackingOptions:nil][@"reject_jumps"] boolValue], @"Existing installs keep the off defaults");
    XCTAssertEqual(self.manager.desiredAccuracyDuringTrip, kCLLocationAccuracyBest);
    XCTAssertTrue(self.manager.discardPointsWithoutGPSDuringTrip);
    XCTAssertEqual([NSUserDefaults.standardUserDefaults integerForKey:@"HistoryRetentionHours"], 168);
    XCTAssertFalse(self.manager.trackingEnabled);
    XCTAssertNil([NSUserDefaults.standardUserDefaults objectForKey:GLTrackingStateDefaultsName]);
    self.manager.discardPointsWithinSeconds = 17;
    NSDictionary *saved = [NSUserDefaults.standardUserDefaults persistentDomainForName:self.defaultsSuite];
    [GLManager initializeUsageProfileDefaults:NSUserDefaults.standardUserDefaults domainName:self.defaultsSuite];
    XCTAssertEqualObjects([NSUserDefaults.standardUserDefaults persistentDomainForName:self.defaultsSuite], saved);
}

- (void)testDefaultPresetInitializationPreservesExistingAndSparsePreferences {
    for(NSInteger profile = 1; profile <= 5; profile++) {
        [self.manager applyUsageProfile:profile];
        NSDictionary *saved = [NSUserDefaults.standardUserDefaults persistentDomainForName:self.defaultsSuite];
        [GLManager initializeUsageProfileDefaults:NSUserDefaults.standardUserDefaults domainName:self.defaultsSuite];
        XCTAssertEqualObjects([NSUserDefaults.standardUserDefaults persistentDomainForName:self.defaultsSuite], saved);
        XCTAssertEqual(self.manager.usageProfile, profile);
    }
    NSDictionary *sparse = @{GLAPIEndpointDefaultsName: @"https://wherewolf.test/"};
    [NSUserDefaults.standardUserDefaults setPersistentDomain:sparse forName:self.defaultsSuite];
    [GLManager initializeUsageProfileDefaults:NSUserDefaults.standardUserDefaults domainName:self.defaultsSuite];
    XCTAssertEqualObjects([NSUserDefaults.standardUserDefaults persistentDomainForName:self.defaultsSuite], sparse);
    XCTAssertEqual(self.manager.desiredAccuracy, kCLLocationAccuracyHundredMeters);
    XCTAssertEqual(self.manager.discardPointsWithinDistance, -1);
    XCTAssertEqual(self.manager.discardPointsWithinSeconds, 1);
}

- (void)testLowPowerAndBalancedProfileThresholds {
    [self.manager applyUsageProfile:2];
    XCTAssertEqual(self.manager.trackingMode, kGLTrackingModeSignificant);
    XCTAssertTrue(self.manager.pausesAutomatically);
    XCTAssertEqual(self.manager.resumesAfterDistance, 500);
    XCTAssertEqual(self.manager.stopsAutomaticallyRadius, -1);
    [self.manager applyUsageProfile:3];
    XCTAssertEqual(self.manager.trackingMode, kGLTrackingModeStandardAndSignificant);
    XCTAssertEqual(self.manager.desiredAccuracy, 100);
    XCTAssertEqual(self.manager.stopsAutomaticallyRadius, 50);
    XCTAssertEqual(self.manager.stopsAutomaticallyAfterSeconds, 180);
    XCTAssertFalse(self.manager.pausesAutomatically);
    XCTAssertEqual(self.manager.resumesAfterDistance, -1);
    XCTAssertTrue(self.manager.showBackgroundLocationIndicator);
}

- (void)testUsageProfilePreservesUploadTripAndQueuedData {
    [self.manager saveNewAPIEndpoint:@"https://wherewolf.test/" andAccessToken:@"test-token"];
    self.manager.loggingMode = kGLLoggingModeOwntracks;
    self.manager.sendingInterval = @900;
    self.manager.pointsPerBatch = 37;
    self.manager.desiredAccuracyDuringTrip = 23;
    [self queue:@{@"saved": @YES} key:@"saved"];
    [self.manager applyUsageProfile:1];
    XCTAssertEqualObjects(self.manager.apiEndpointURL, @"https://wherewolf.test/");
    XCTAssertEqualObjects(self.manager.apiAccessToken, @"test-token");
    XCTAssertNil([NSUserDefaults.standardUserDefaults objectForKey:GLAPIAccessTokenDefaultsName]);
    XCTAssertEqual(self.manager.loggingMode, kGLLoggingModeOwntracks);
    XCTAssertEqualObjects(self.manager.sendingInterval, @900);
    XCTAssertEqual(self.manager.pointsPerBatch, 37);
    XCTAssertEqual(self.manager.desiredAccuracyDuringTrip, 23);
    XCTAssertEqual(self.count, 1);
    XCTAssertEqualObjects([self queued:@"saved"][@"saved"], @YES);
    XCTAssertFalse(self.manager.trackingEnabled);
}

- (void)testInvalidProfilesAndActiveTripDoNotChangeSettings {
    [self.manager applyUsageProfile:1];
    NSDictionary *before = [NSUserDefaults.standardUserDefaults persistentDomainForName:self.defaultsSuite];
    [self.manager applyUsageProfile:0];
    [self.manager applyUsageProfile:-1];
    [self.manager applyUsageProfile:7];
    XCTAssertEqualObjects(before, [NSUserDefaults.standardUserDefaults persistentDomainForName:self.defaultsSuite]);
    [NSUserDefaults.standardUserDefaults setObject:NSDate.date forKey:GLTripStartTimeDefaultsName];
    [self.manager applyUsageProfile:2];
    XCTAssertEqual(self.manager.usageProfile, 1);
    XCTAssertTrue(self.manager.tripInProgress);
}

- (void)testEndpointRequiresHTTPAndHost {
    XCTAssertTrue([GLManager isValidEndpoint:@"https://example.com:8443/track"]);
    XCTAssertTrue([GLManager isValidEndpoint:@"http://localhost/track?lat=%LAT"]);
    XCTAssertFalse([GLManager isValidEndpoint:@"https:"]);
    XCTAssertFalse([GLManager isValidEndpoint:@"file:///tmp/data"]);
}
- (void)testAutomaticSendsWaitForADestination {
    [self queue:@{@"properties": @{}} key:@"one"];
    [self.manager saveNewAPIEndpoint:nil andAccessToken:nil];
    self.manager.savesToICloudDrive = NO;
    __block NSError *answer;
    [self.manager setValue:[@{NSUUID.UUID: [^(NSError *error) { answer = error; } copy]} mutableCopy] forKey:@"sendWaiters"];
    // An attempt would answer the waiting Shortcut or widget.
    [self.manager sendQueueIfTimeElapsed];
    XCTAssertEqual([[self.manager valueForKey:@"sendWaiters"] count], 1);
    XCTAssertEqual(self.count, 1);
    // Send Now still explains what is missing.
    XCTestExpectation *answered = [self expectationWithDescription:@"answered"];
    [self.manager sendQueueNowWithTimeout:5 completion:^(NSError *error) { answer = error; [answered fulfill]; }];
    [self waitForExpectations:@[answered] timeout:2];
    XCTAssertEqual(answer.code, 1);
    XCTAssertEqual(self.count, 1);
    XCTAssertFalse(self.manager.sendInProgress);
}

- (void)testFirstAutomaticSendAndFailureDoNotClaimSuccess {
    [self queue:@{@"properties": @{}} key:@"one"];
    [self.manager saveNewAPIEndpoint:@"https://wherewolf.test/" andAccessToken:nil];
    self.manager.sendingInterval = @60;
    requestHandler = ^(WhereWolfTestProtocol *request) { [request respond:@"unavailable" status:503]; };
    [self.manager sendQueueIfTimeElapsed];
    XCTAssertTrue(self.manager.sendInProgress);
    [self waitForSend];
    XCTAssertNil(self.manager.lastSentDate);
    XCTAssertEqual(self.count, 1);
    XCTAssertEqualObjects(self.manager.recentSendResults.lastObject[@"status"], @1);
    [self.manager sendQueueIfTimeElapsed];
    XCTAssertFalse(self.manager.sendInProgress);
}

- (void)testTripRecordsPointsWithNormalTrackingModeOff {
    self.manager.trackingMode = kGLTrackingModeOff;
    [self.manager setValue:@YES forKey:@"trackingEnabled"];
    FMDatabase *trip = [FMDatabase databaseWithPath:@":memory:"];
    [trip open];
    [trip executeUpdate:@"CREATE TABLE trips (id INTEGER PRIMARY KEY, timestamp REAL, latitude REAL, longitude REAL)"];
    [self.manager setValue:trip forKey:@"tripdb"];
    [[NSUserDefaults standardUserDefaults] setObject:[NSDate dateWithTimeIntervalSince1970:900] forKey:GLTripStartTimeDefaultsName];
    [self.manager processLocations:@[[self location:45.5 time:1000], [self location:45.501 time:1010]]];
    XCTAssertEqual(self.count, 2);
    XCTAssertEqual(self.manager.currentTripPoints.count, 2);
    double distance = self.manager.currentTripDistance;
    XCTAssertGreaterThan(distance, 100);
    XCTAssertEqual(self.manager.currentTripDistance, distance);
    [self.manager writeTripToDB:NO steps:0];
    XCTAssertFalse(self.manager.tripInProgress);
    XCTAssertFalse(self.manager.trackingEnabled);
    XCTAssertFalse(trip.isOpen);
    XCTAssertEqual(self.count, 3);
}

- (void)testSendCannotBeStartedTwice {
    [self queue:@{@"properties": @{}} key:@"one"];
    [self.manager saveNewAPIEndpoint:@"https://wherewolf.test/" andAccessToken:nil];
    __block int requests = 0;
    requestHandler = ^(WhereWolfTestProtocol *request) {
        requests++;
        [request respond:@"{\"result\":\"ok\"}" status:200];
    };
    [self.manager sendQueueNow];
    [self.manager sendQueueNow];
    [self waitForSend];
    XCTAssertEqual(requests, 1);
    XCTAssertEqual(self.count, 0);
}
- (void)testAccountLookupUsesAuthenticationAndCustomHeaders {
    self.manager.customHTTPHeaders = @{@"X-Client": @"where"};
    [self.manager saveNewAPIEndpoint:@"https://wherewolf.test/" andAccessToken:@"token"];
    requestHandler = ^(WhereWolfTestProtocol *request) {
        XCTAssertEqualObjects([request.request valueForHTTPHeaderField:@"Authorization"], @"Bearer token");
        XCTAssertEqualObjects([request.request valueForHTTPHeaderField:@"X-Client"], @"where");
        [request respond:@"{\"name\":\"Test Account\"}" status:200];
    };
    XCTestExpectation *done = [self expectationWithDescription:@"Account lookup"];
    [self.manager accountInfo:^(NSString *name) {
        XCTAssertEqualObjects(name, @"Test Account");
        [done fulfill];
    }];
    [self waitForExpectationsWithTimeout:5 handler:nil];
}

- (void)testPayloadCountsTheActualSentBatch {
    [self queue:@{@"properties": @{@"locations_in_payload": @1}} key:@"one"];
    [self queue:@{@"properties": @{@"locations_in_payload": @1}} key:@"two"];
    [self queue:@{@"properties": @{@"locations_in_payload": @1}} key:@"three"];
    self.manager.pointsPerBatch = 2;
    [self.manager saveNewAPIEndpoint:@"https://wherewolf.test/" andAccessToken:nil];
    requestHandler = ^(WhereWolfTestProtocol *request) {
        NSData *body = request.request.HTTPBody;
        if(!body) {
            NSInputStream *stream = request.request.HTTPBodyStream;
            NSMutableData *data = [NSMutableData data];
            [stream open];
            uint8_t buffer[1024];
            NSInteger count;
            while((count = [stream read:buffer maxLength:sizeof(buffer)]) > 0) [data appendBytes:buffer length:count];
            [stream close];
            body = data;
        }
        NSDictionary *payload = [NSJSONSerialization JSONObjectWithData:body options:0 error:NULL];
        XCTAssertEqual([payload[@"locations"] count], 2);
        for(NSDictionary *point in payload[@"locations"]) XCTAssertEqualObjects(point[@"properties"][@"locations_in_payload"], @2);
        [request respond:@"{\"result\":\"ok\"}" status:200];
    };
    self.manager.sendingInterval = @60;
    [self.manager sendQueueIfTimeElapsed];
    [self waitForSend];
    XCTAssertEqual(self.count, 1);
    XCTAssertNotNil([self queued:@"three"]);
}
- (void)testUploadBackoffAndRetryAfter {
    XCTAssertEqual([GLManager uploadBackoffForFailure:1 jitter:0], 5);
    XCTAssertEqual([GLManager uploadBackoffForFailure:2 jitter:0], 10);
    XCTAssertEqual([GLManager uploadBackoffForFailure:1 jitter:1], 6.25);
    XCTAssertEqual([GLManager uploadBackoffForFailure:32 jitter:1], 3600);
    NSDate *now = [NSDate dateWithTimeIntervalSince1970:0];
    XCTAssertEqual([GLManager retryAfter:@"120" now:now], 120);
    XCTAssertEqual([GLManager retryAfter:@"Thu, 01 Jan 1970 00:02:00 GMT" now:now], 120);
    XCTAssertEqual([GLManager retryAfter:@"garbage" now:now], 0);
    XCTAssertEqual([GLManager retryAfter:@"-1" now:now], 0);
}
- (void)assertManualSendOverridesRetryAfter:(NSInteger)status {
    [self queue:@{@"properties": @{}} key:@"one"];
    [self.manager saveNewAPIEndpoint:@"https://wherewolf.test/" andAccessToken:nil];
    self.manager.sendingInterval = @1;
    __block int requests = 0;
    requestHandler = ^(WhereWolfTestProtocol *request) {
        requests++;
        [request respond:@"busy" status:status headers:@{@"Retry-After": @"120"}];
    };
    [self expectationForNotification:GLSendingFinishedNotification object:self.manager handler:nil];
    [self.manager sendQueueNow];
    [self waitForExpectationsWithTimeout:5 handler:nil];
    NSDate *deadline = [self.manager valueForKey:@"nextUploadDate"];
    XCTAssertNotNil(deadline);
    // The shared CPU guard can pause the process after scheduling. Verify the
    // requested delay, not how much wall-clock time remains when XCTest resumes.
    XCTAssertEqualWithAccuracy(((TestUploadManager *)self.manager).scheduledUploadDelay, 120, 0.001);
    NSTimer *oldTimer = [self.manager valueForKey:@"uploadTimer"];
    NSUInteger failures = [[self.manager valueForKey:@"uploadFailures"] unsignedIntegerValue];
    [self.manager sendQueueIfTimeElapsed];
    [self.manager resumePendingUpload];
    [self.manager sendQueueIfNotInProgress];
    XCTAssertFalse(self.manager.sendInProgress);
    XCTAssertEqual(requests, 1);
    XCTAssertEqualObjects(self.manager.uploadRetryDate, deadline);

    [self expectationForNotification:GLSendingFinishedNotification object:self.manager handler:nil];
    [self.manager sendQueueNow];
    XCTAssertTrue(self.manager.sendInProgress);
    XCTAssertNil(self.manager.uploadRetryDate);
    XCTAssertFalse(oldTimer.valid);
    XCTAssertEqual([[self.manager valueForKey:@"uploadFailures"] unsignedIntegerValue], failures);
    [self waitForExpectationsWithTimeout:5 handler:nil];
    XCTAssertEqual(requests, 2);
    XCTAssertNotNil(self.manager.uploadRetryDate);
    XCTAssertEqualWithAccuracy(((TestUploadManager *)self.manager).scheduledUploadDelay, 120, 0.001);
    XCTAssertEqual([[self.manager valueForKey:@"uploadFailures"] unsignedIntegerValue], failures + 1);
    XCTAssertEqual(self.count, 1);
    XCTAssertNotNil(self.manager.uploadFailureReason);
    XCTAssertEqualObjects(self.manager.uploadFailureReason,
        [NSUserDefaults.standardUserDefaults dictionaryForKey:@"GLUploadRetryState"][@"reason"]);
}
- (void)testUserSendOverrides429RetryAfterButAutomaticSendsWait {
    [self assertManualSendOverridesRetryAfter:429];
}
- (void)testUserSendOverrides503RetryAfterButAutomaticSendsWait {
    [self assertManualSendOverridesRetryAfter:503];
}
- (void)testUserSendSkipsTransportBackoffWithoutResettingFailures {
    [self queue:@{@"properties": @{}} key:@"one"];
    [self.manager saveNewAPIEndpoint:@"https://wherewolf.test/" andAccessToken:nil];
    self.manager.sendingInterval = @0;
    [self.manager setValue:@7 forKey:@"uploadFailures"];
    [self.manager setValue:@YES forKey:@"uploadPending"];
    NSError *offline = [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorNotConnectedToInternet userInfo:nil];
    [self.manager deferUploadForResponse:nil error:offline];
    NSTimer *oldTimer = [self.manager valueForKey:@"uploadTimer"];
    XCTAssertGreaterThan(self.manager.uploadRetryDate.timeIntervalSinceNow, 600);
    [self.manager sendQueueIfTimeElapsed];
    [self.manager resumePendingUpload];
    XCTAssertFalse(self.manager.sendInProgress);
    __block NSUInteger requests = 0;
    requestHandler = ^(WhereWolfTestProtocol *request) {
        requests++;
        [request.client URLProtocol:request didFailWithError:offline];
    };
    [self.manager sendQueueNow];
    XCTAssertTrue(self.manager.sendInProgress);
    XCTAssertNil(self.manager.uploadRetryDate);
    XCTAssertFalse(oldTimer.valid);
    XCTAssertEqual([[self.manager valueForKey:@"uploadFailures"] integerValue], 8);
    [self.manager sendQueueNow];
    [self waitForSend];
    XCTAssertEqual(requests, 1);
    XCTAssertEqual([[self.manager valueForKey:@"uploadFailures"] integerValue], 9);
    XCTAssertGreaterThan(self.manager.uploadRetryDate.timeIntervalSinceNow, 1200);
    XCTAssertEqualObjects(self.manager.uploadFailureReason, @"There is no internet connection.");
}
- (void)testAuthFailureBlocksAutomaticRetries {
    [self queue:@{@"properties": @{}} key:@"one"];
    [self.manager saveNewAPIEndpoint:@"https://wherewolf.test/" andAccessToken:nil];
    self.manager.sendingInterval = @0;
    requestHandler = ^(WhereWolfTestProtocol *request) { [request respond:@"unauthorized" status:401]; };
    [self.manager sendQueueNow];
    [self waitForSend];
    [self.manager sendQueueIfTimeElapsed];
    XCTAssertFalse(self.manager.sendInProgress);
    XCTAssertTrue([[self.manager valueForKey:@"uploadBlocked"] boolValue]);
    XCTAssertEqual(self.count, 1);
}
- (void)testMissingAcknowledgementRetainsQueueAndSchedulesAutomaticRetry {
    for(NSString *body in @[@"not JSON", @"{}", @"{\"result\":\"error\"}"]) {
        [self queue:@{@"properties": @{}} key:@"one"];
        [self.manager saveNewAPIEndpoint:@"https://wherewolf.test/" andAccessToken:nil];
        requestHandler = ^(WhereWolfTestProtocol *request) { [request respond:body status:200]; };
        [self.manager sendQueueNow];
        [self waitForSend];
        XCTAssertEqual(self.count, 1);
        XCTAssertFalse([[self.manager valueForKey:@"uploadBlocked"] boolValue]);
        XCTAssertTrue([[self.manager valueForKey:@"uploadPending"] boolValue]);
        XCTAssertNotNil([self.manager valueForKey:@"nextUploadDate"]);
        XCTAssertGreaterThanOrEqual(((TestUploadManager *)self.manager).scheduledUploadDelay, 5);
        XCTAssertEqualObjects([self.manager valueForKey:@"nextUploadDate"],
                              [NSUserDefaults.standardUserDefaults dictionaryForKey:@"GLUploadRetryState"][@"retry"]);
        XCTAssertFalse([[NSUserDefaults.standardUserDefaults dictionaryForKey:@"GLUploadRetryState"][@"blocked"] boolValue]);
    }
}
- (void)testBackgroundExpirationRetainsQueueAndFlushForRetry {
    [self queue:@{@"properties": @{}} key:@"one"];
    [self.manager saveNewAPIEndpoint:@"https://wherewolf.test/" andAccessToken:nil];
    requestHandler = ^(WhereWolfTestProtocol *request) {};
    [self.manager sendQueueNow];
    XCTAssertTrue(self.manager.sendInProgress);
    [self.manager sendTimeExpired];
    XCTAssertFalse(self.manager.sendInProgress);
    XCTAssertTrue([[self.manager valueForKey:@"uploadPending"] boolValue]);
    XCTAssertTrue([[self.manager valueForKey:@"drainAll"] boolValue]);
    XCTAssertGreaterThan([[self.manager valueForKey:@"nextUploadDate"] timeIntervalSinceNow], 0);
    XCTAssertEqual(self.count, 1);
}
- (void)testManualSendDrainsEveryBatchWithoutAnotherFix {
    for(int i = 0; i < 7; i++) [self queue:@{@"properties": @{}} key:[NSString stringWithFormat:@"%d", i]];
    self.manager.pointsPerBatch = 2;
    [self.manager saveNewAPIEndpoint:@"https://wherewolf.test/" andAccessToken:nil];
    __block int requests = 0;
    requestHandler = ^(WhereWolfTestProtocol *request) {
        requests++;
        [request respond:@"{\"result\":\"ok\"}" status:200];
    };
    [self.manager sendQueueNow];
    [self waitUntil:^BOOL {
        return self.count == 0 && !self.manager.sendInProgress;
    }];
    XCTAssertEqual(requests, 4);
}
- (void)testSendNowDuringAutomaticSendRemembersFlush {
    self.manager.pointsPerBatch = 2;
    for(int i = 0; i < 3; i++) [self queue:@{@"properties": @{}} key:[NSString stringWithFormat:@"%d", i]];
    [self.manager saveNewAPIEndpoint:@"https://wherewolf.test/" andAccessToken:nil];
    self.manager.sendingInterval = @60;
    __block WhereWolfTestProtocol *pending;
    XCTestExpectation *first = [self expectationWithDescription:@"First request"];
    requestHandler = ^(WhereWolfTestProtocol *request) { pending = request; [first fulfill]; };
    [self.manager sendQueueIfTimeElapsed];
    [self waitForExpectationsWithTimeout:5 handler:nil];
    [self.manager sendQueueNow];
    requestHandler = ^(WhereWolfTestProtocol *request) { [request respond:@"{\"result\":\"ok\"}" status:200]; };
    [pending respond:@"{\"result\":\"ok\"}" status:200];
    [self waitUntil:^BOOL {
        return self.count == 0 && !self.manager.sendInProgress;
    }];
}
- (id<GLWifiOnlySendingTesting>)wifiOnlyOnCellular {
    id<GLWifiOnlySendingTesting> wifi = [NSClassFromString(@"GLWifiOnlySending") performSelector:@selector(shared)];
    [wifi setForTestingWithEnabled:YES expensive:@YES];
    [self addTeardownBlock:^{ [wifi setForTestingWithEnabled:NO expensive:nil]; }];
    return wifi;
}
- (void)testWifiOnlyHoldsAutomaticSendsAndFlushesOnWifi {
    id<GLWifiOnlySendingTesting> wifi = [self wifiOnlyOnCellular];
    for(int i = 0; i < 5; i++) [self queue:@{@"properties": @{}} key:[NSString stringWithFormat:@"%d", i]];
    self.manager.pointsPerBatch = 2;
    [self.manager saveNewAPIEndpoint:@"https://wherewolf.test/" andAccessToken:nil];
    self.manager.sendingInterval = @60;
    __block int requests = 0;
    requestHandler = ^(WhereWolfTestProtocol *request) {
        requests++;
        [request respond:@"{\"result\":\"ok\"}" status:200];
    };
    XCTAssertTrue(self.manager.waitingForWifi);
    [self.manager sendQueueIfTimeElapsed];
    [self.manager sendQueueIfNotInProgress];
    XCTAssertFalse(self.manager.sendInProgress);
    XCTAssertTrue(self.manager.pendingUploads);
    [wifi setForTestingWithEnabled:YES expensive:@NO];
    XCTAssertFalse(self.manager.waitingForWifi);
    [self.manager wifiOnlySendingChanged];
    [self waitUntil:^BOOL {
        return self.count == 0 && !self.manager.sendInProgress;
    }];
    XCTAssertEqual(requests, 3);
}
- (void)testSendNowDrainsWhileWaitingForWifi {
    [self wifiOnlyOnCellular];
    for(int i = 0; i < 5; i++) [self queue:@{@"properties": @{}} key:[NSString stringWithFormat:@"%d", i]];
    self.manager.pointsPerBatch = 2;
    [self.manager saveNewAPIEndpoint:@"https://wherewolf.test/" andAccessToken:nil];
    __block int requests = 0;
    requestHandler = ^(WhereWolfTestProtocol *request) {
        requests++;
        [request respond:@"{\"result\":\"ok\"}" status:200];
    };
    [self.manager sendQueueNow];
    [self waitUntil:^BOOL {
        return self.count == 0 && !self.manager.sendInProgress;
    }];
    XCTAssertEqual(requests, 3);
    XCTAssertFalse(self.manager.pendingUploads);
}
- (void)testReminderEligibilityRespectsCoarseAndPausedModesButNotNormalTripSettings {
    [NSUserDefaults.standardUserDefaults setBool:YES forKey:GLNotificationsEnabledDefaultsName];
    [self.manager setValue:@YES forKey:@"trackingEnabled"];
    for(NSNumber *mode in @[@(kGLTrackingModeOff), @(kGLTrackingModeSignificant)]) {
        [NSUserDefaults.standardUserDefaults setInteger:mode.integerValue forKey:GLSignificantLocationModeDefaultsName];
        XCTAssertFalse(self.manager.reminderEligible);
    }
    [NSUserDefaults.standardUserDefaults setBool:YES forKey:GLVisitTrackingEnabledDefaultsName];
    XCTAssertFalse(self.manager.reminderEligible);
    [NSUserDefaults.standardUserDefaults setInteger:kGLTrackingModeStandard forKey:GLSignificantLocationModeDefaultsName];
    XCTAssertTrue(self.manager.reminderEligible);
    [self.manager setValue:@YES forKey:@"engineStationary"];
    XCTAssertFalse(self.manager.reminderEligible);
    [self.manager setValue:@NO forKey:@"engineStationary"];
    [NSUserDefaults.standardUserDefaults setInteger:kGLTrackingModeStandardAndSignificant forKey:GLSignificantLocationModeDefaultsName];
    [NSUserDefaults.standardUserDefaults setDouble:50 forKey:GLStopsAutomaticallyDefaultsName];
    XCTAssertFalse(self.manager.reminderEligible);
    [NSUserDefaults.standardUserDefaults setObject:NSDate.date forKey:GLTripStartTimeDefaultsName];
    XCTAssertTrue(self.manager.reminderEligible);
    [self.manager setValue:@YES forKey:@"didPauseByRadius"];
    XCTAssertFalse(self.manager.reminderEligible);
}
- (void)remindAfterStandardTracking:(TestLocationManager *)location {
    [self.manager setValue:location forKey:@"locationManager"];
    [NSUserDefaults.standardUserDefaults setBool:YES forKey:GLNotificationsEnabledDefaultsName];
    [NSUserDefaults.standardUserDefaults setBool:NO forKey:@"WhereWolfSilentAudioEnabled"];
    [NSUserDefaults.standardUserDefaults setInteger:kGLTrackingModeStandard forKey:GLSignificantLocationModeDefaultsName];
    [self.manager setValue:@YES forKey:@"trackingEnabled"];
    self.manager.desiredAccuracy = kCLLocationAccuracyBest;
}
- (BOOL)reminderPushedBackByCheckAfter:(NSTimeInterval)seconds {
    NSDate *scheduled = [NSDate dateWithTimeIntervalSinceNow:-120];
    [self.manager setValue:scheduled forKey:@"lastScheduledNotificationDate"];
    [self.manager setValue:[NSDate dateWithTimeIntervalSinceNow:-seconds] forKey:@"reminderCheckDate"];
    [self.manager checkReminder];
    return ![[self.manager valueForKey:@"lastScheduledNotificationDate"] isEqual:scheduled];
}
- (void)testReminderWaitsWhileQuietUpdatesAreExpected {
    TestLocationManager *location = [TestLocationManager new];
    [self remindAfterStandardTracking:location];
    XCTAssertFalse([self reminderPushedBackByCheckAfter:240]);  // Moving or unknown, asked for the best accuracy.
    self.manager.desiredAccuracy = kCLLocationAccuracyKilometer;
    XCTAssertTrue([self reminderPushedBackByCheckAfter:240]);
    XCTAssertFalse([self reminderPushedBackByCheckAfter:900]);  // Suspended in between.
    location.authorizationOverride = @(kCLAuthorizationStatusDenied);
    XCTAssertFalse([self reminderPushedBackByCheckAfter:240]);
    location.authorizationOverride = nil;
    // Silent audio keeps the app running even when location updates have stopped.
    [NSUserDefaults.standardUserDefaults setBool:YES forKey:@"WhereWolfSilentAudioEnabled"];
    XCTAssertFalse([self reminderPushedBackByCheckAfter:240]);
    [NSUserDefaults.standardUserDefaults setBool:NO forKey:@"WhereWolfSilentAudioEnabled"];
    [self.manager cancelLocalNotification];
    XCTAssertNil([self.manager valueForKey:@"reminderTimer"]);
}
- (void)testReminderWaitsWhileMotionSaysThePhoneIsStill {
    self.manager = [TestMotionManager new];
    [self remindAfterStandardTracking:[TestLocationManager new]];
    TestMotionActivity *walking = [TestMotionActivity new];
    walking.date = [NSDate dateWithTimeIntervalSinceNow:-60];
    [self.manager rememberMotion:walking];
    XCTAssertFalse([self reminderPushedBackByCheckAfter:240]);
    TestStationaryActivity *still = [TestStationaryActivity new];
    still.date = [NSDate dateWithTimeIntervalSinceNow:-30];
    [self.manager rememberMotion:still];
    XCTAssertTrue([self reminderPushedBackByCheckAfter:240]);
}
- (void)testAdaptiveStopHoldsTheReminderUntilThePhoneLeaves {
    TestLocationManager *location = [TestLocationManager new];
    [self remindAfterStandardTracking:location];
    [self.manager setAdvancedTrackingOption:@YES forKey:@"adaptive"];
    [self.manager setAdvancedTrackingOption:@NO forKey:@"adaptive_require_motion"];
    XCTAssertTrue(self.manager.reminderEligible);
    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    NSTimeInterval dwell = [self.manager.advancedTrackingOptions[@"adaptive_dwell"] doubleValue];
    // The policy ignores readings older than 20 seconds, so it sees the earlier part of the stop as it happened.
    GLAdaptivePolicy *policy = [self.manager valueForKey:@"adaptivePolicy"];
    CLLocation *(^still)(NSTimeInterval) = ^(NSTimeInterval time) {
        return [[CLLocation alloc] initWithCoordinate:CLLocationCoordinate2DMake(45.5, -122.67) altitude:0 horizontalAccuracy:5
                                     verticalAccuracy:-1 timestamp:[NSDate dateWithTimeIntervalSince1970:time]];
    };
    for(NSNumber *time in @[@(now - dwell - 60), @(now - dwell / 2)]) {
        CLLocation *fix = still(time.doubleValue);
        [policy observeLocation:fix motion:GLMovementStationary now:fix.timestamp dwell:dwell radius:30 maxAccuracy:25 requireMotion:NO];
    }
    [self.manager processLocations:@[still(now - 1)]];
    XCTAssertTrue(policy.stationary);
    XCTAssertEqual(location.monitoredRegions.count, 1);
    XCTAssertFalse(self.manager.reminderEligible);
    XCTAssertNil([self.manager valueForKey:@"lastScheduledNotificationDate"]);
    [self.manager locationManager:location didExitRegion:location.monitoredRegions.anyObject];
    XCTAssertTrue(self.manager.reminderEligible);
    XCTAssertNotNil([self.manager valueForKey:@"lastScheduledNotificationDate"]);
}
- (void)testAutomaticSendsSpaceOutWhileIOSAsksAppsToEaseOff {
    if(@available(iOS 27.0, *)) {
        Method eased = class_getInstanceMethod(UIApplication.class, @selector(systemPrefersReducedResourceUsage));
        __block BOOL reduced = YES;
        IMP spy = imp_implementationWithBlock(^BOOL(id receiver) { return reduced; });
        IMP original = method_setImplementation(eased, spy);
        @try {
            __block NSUInteger requests = 0;
            requestHandler = ^(WhereWolfTestProtocol *request) { requests++; [request respond:@"{\"result\":\"ok\"}" status:200]; };
            [self.manager saveNewAPIEndpoint:@"https://wherewolf.test/" andAccessToken:nil];
            self.manager.sendingInterval = @60;
            XCTAssertTrue(self.manager.sendsSpacedOut);
            [self queue:@{@"type": @"Feature"} key:@"a"];
            [self.manager setValue:[NSDate dateWithTimeIntervalSinceNow:-120] forKey:@"lastSendAttempt"];
            [self.manager sendQueueIfTimeElapsed];
            XCTAssertFalse(self.manager.sendInProgress);
            [self.manager setValue:[NSDate dateWithTimeIntervalSinceNow:-301] forKey:@"lastSendAttempt"];
            [self.manager sendQueueIfTimeElapsed];
            [self waitForSend];
            XCTAssertEqual(requests, 1);
            [self queue:@{@"type": @"Feature"} key:@"b"];
            [self.manager sendQueueNow];
            [self waitForSend];
            XCTAssertEqual(requests, 2);
            self.manager.sendingInterval = @900;
            XCTAssertFalse(self.manager.sendsSpacedOut);
            self.manager.sendingInterval = @-1;
            XCTAssertFalse(self.manager.sendsSpacedOut);
            reduced = NO;
            self.manager.sendingInterval = @60;
            XCTAssertFalse(self.manager.sendsSpacedOut);
        } @finally {
            method_setImplementation(eased, original);
            imp_removeBlock(spy);
        }
    }
}
- (void)testReminderCancellationClearsRateLimitAndNotificationsOffCancels {
    [self.manager setValue:NSDate.date forKey:@"lastScheduledNotificationDate"];
    [self.manager cancelLocalNotification];
    XCTAssertNil([self.manager valueForKey:@"lastScheduledNotificationDate"]);
    [self.manager setValue:NSDate.date forKey:@"lastScheduledNotificationDate"];
    self.manager.notificationsEnabled = NO;
    XCTAssertNil([self.manager valueForKey:@"lastScheduledNotificationDate"]);
    XCTAssertFalse(self.manager.reminderEligible);
}
- (void)testFutureFixCannotPoisonAcceptedBaseline {
    [self.manager setValue:@YES forKey:@"trackingEnabled"];
    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    CLLocation *current = [self location:45.5 time:now];
    [self.manager processLocations:@[[self location:45.6 time:now + 3600],
        [self location:45.6 time:now + 30], [self location:45.6 time:now + 0.5], current]];
    XCTAssertEqual(self.count, 1);
    XCTAssertEqual(self.manager.lastLocation, current);
}
- (void)testEqualFixesDeduplicateWithFiltersOffButDistinctSameTimeFixesRemain {
    [self.manager setValue:@YES forKey:@"trackingEnabled"];
    self.manager.discardPointsWithinSeconds = 0;
    self.manager.discardPointsWithinDistance = -1;
    CLLocation *first = [self location:45.5 time:1000];
    [self.manager processLocations:@[first, [self location:45.5 time:1000], [self location:45.501 time:1000]]];
    XCTAssertEqual(self.count, 2);
    [self.manager processLocations:@[[self location:45.501 time:1000]]];
    XCTAssertEqual(self.count, 2);
}
- (void)testOldDeliveredBatchHasNoBlanketAgeCutoff {
    [self.manager setValue:@YES forKey:@"trackingEnabled"];
    [self.manager processLocations:@[[self location:45.5 time:1000], [self location:45.501 time:1010]]];
    XCTAssertEqual(self.count, 2);
}
- (void)testMovementDetectorUsesRawFixesRejectedByRecordingFilters {
    [self.manager applyUsageProfile:3];
    [self.manager setValue:@YES forKey:@"trackingEnabled"];
    self.manager.discardPointsWithinSeconds = 600;
    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    CLLocation *first = [self location:45.5 time:now - 10];
    CLLocation *moving = [self location:45.51 time:now];
    [self.manager processLocations:@[first]];
    self.manager.lastTimeMovedBeyondStopThreshold = [NSDate dateWithTimeIntervalSinceNow:-200];
    [self.manager processLocations:@[moving]];
    XCTAssertEqual(self.count, 1);
    XCTAssertEqual(self.manager.lastLocation, first);
    XCTAssertEqual(self.manager.lastLocationMovedBeyondStopThreshold, moving);
    XCTAssertFalse(self.manager.didPauseByRadius);
}
- (void)testDelayedOrInvalidMovementFixCannotResumeRadiusPause {
    [self.manager applyUsageProfile:3];
    [self.manager setValue:@YES forKey:@"trackingEnabled"];
    self.manager.didPauseByRadius = YES;
    [self.manager setValue:NSDate.date forKey:@"radiusPauseDate"];
    [self.manager processLocations:@[[self location:45.5 time:NSDate.date.timeIntervalSince1970 - 300],
        [self location:45.6 time:NSDate.date.timeIntervalSince1970 + 3600]]];
    XCTAssertTrue(self.manager.didPauseByRadius);
    XCTAssertNil(self.manager.lastLocationMovedBeyondStopThreshold);
}
- (void)testStationaryAnchorsResetAcrossProfilesAndTrackingTransitions {
    [self.manager applyUsageProfile:3];
    self.manager.lastLocationMovedBeyondStopThreshold = [self location:45.5 time:1000];
    self.manager.lastTimeMovedBeyondStopThreshold = NSDate.date;
    [self.manager applyUsageProfile:1];
    XCTAssertNil(self.manager.lastLocationMovedBeyondStopThreshold);
    XCTAssertNil(self.manager.lastTimeMovedBeyondStopThreshold);
    self.manager.lastTimeMovedBeyondStopThreshold = NSDate.date;
    [self.manager stopAllUpdates];
    XCTAssertNil(self.manager.lastTimeMovedBeyondStopThreshold);
}
- (void)testDelayedPostPauseFixRetainsHistoryAndFreshFixResumes {
    [self.manager setValue:[TestLocationManager new] forKey:@"locationManager"];
    [self.manager applyUsageProfile:3];
    [self.manager setValue:@YES forKey:@"trackingEnabled"];
    self.manager.didPauseByRadius = YES;
    [self.manager setValue:[NSDate dateWithTimeIntervalSinceNow:-60] forKey:@"radiusPauseDate"];
    [self.manager processLocations:@[[self location:45.5 time:NSDate.date.timeIntervalSince1970 - 30]]];
    XCTAssertTrue(self.manager.didPauseByRadius);
    XCTAssertNil(self.manager.lastLocationMovedBeyondStopThreshold);
    XCTAssertNil(self.manager.lastTimeMovedBeyondStopThreshold);
    XCTAssertEqual(self.count, 1);
    [self.manager processLocations:@[[self location:45.501 time:NSDate.date.timeIntervalSince1970 - 1]]];
    XCTAssertFalse(self.manager.didPauseByRadius);
    XCTAssertNotNil(self.manager.lastLocationMovedBeyondStopThreshold);
}
- (void)testUncertainRawLocationCannotCauseRadiusPause {
    [self.manager applyUsageProfile:3];
    self.manager.lastTimeMovedBeyondStopThreshold = [NSDate dateWithTimeIntervalSinceNow:-200];
    CLLocation *uncertain = [[CLLocation alloc] initWithCoordinate:CLLocationCoordinate2DMake(45.5, -122.67)
        altitude:0 horizontalAccuracy:100 verticalAccuracy:-1 timestamp:NSDate.date];
    XCTAssertTrue([self.manager observeMovementLocation:uncertain]);
    XCTAssertLessThan(-self.manager.lastTimeMovedBeyondStopThreshold.timeIntervalSinceNow, 1);
}
- (void)testOwntracksRetainsDeliveredBatchAndDrainsSingleObjectsOnArrayResponse {
    [self.manager setValue:@YES forKey:@"trackingEnabled"];
    self.manager.loggingMode = kGLLoggingModeOwntracks;
    [self.manager processLocations:@[[self location:45.5 time:1000], [self location:45.501 time:1010], [self location:45.502 time:1020]]];
    XCTAssertEqual(self.count, 3);
    [self.manager saveNewAPIEndpoint:@"https://wherewolf.test/" andAccessToken:nil];
    self.manager.sendingInterval = @60;
    __block int requests = 0;
    requestHandler = ^(WhereWolfTestProtocol *request) {
        requests++;
        [request respond:@"[]" status:200];
    };
    [self.manager sendQueueIfTimeElapsed];
    [self waitUntil:^BOOL {
        return self.count == 0 && !self.manager.sendInProgress;
    }];
    XCTAssertEqual(requests, 3);
}
- (void)testCoverageStatusDoesNotInitializeLocationAcquisition {
    TestCoverageStatusManager *manager = [TestCoverageStatusManager new];
    [manager setValue:@YES forKey:@"trackingEnabled"];
    [manager reconcileLocationHealth];
    [manager reconcileLocationHealth];
    XCTAssertEqual(manager.locationManagerReadCount, 0);
    XCTAssertTrue(manager.trackingEnabled);
}
- (void)testOwntracksAcceptsEmpty204AndKeepsRecordsOnServerFailure {
    self.manager.loggingMode = kGLLoggingModeOwntracks;
    [self queue:@{@"_type": @"location", @"tst": @1000} key:@"one"];
    [self queue:@{@"_type": @"transition", @"tst": @1010} key:@"event"];
    [self.manager saveNewAPIEndpoint:@"https://wherewolf.test/" andAccessToken:nil];
    __block int requests = 0;
    requestHandler = ^(WhereWolfTestProtocol *request) {
        requests++;
        [request respond:@"" status:requests == 1 ? 204 : 503];
    };
    [self.manager sendQueueNow];
    [self waitUntil:^BOOL {
        return requests == 2 && !self.manager.sendInProgress;
    }];
    XCTAssertNil([self queued:@"one"]);
    XCTAssertNotNil([self queued:@"event"]);
}
- (NSDictionary *)payloadOf:(WhereWolfTestProtocol *)request {
    NSData *body = request.request.HTTPBody;
    if(!body) {
        NSInputStream *stream = request.request.HTTPBodyStream;
        NSMutableData *data = [NSMutableData data];
        [stream open];
        uint8_t buffer[1024];
        NSInteger count;
        while((count = [stream read:buffer maxLength:sizeof(buffer)]) > 0) [data appendBytes:buffer length:count];
        [stream close];
        body = data;
    }
    return [NSJSONSerialization JSONObjectWithData:body options:0 error:NULL];
}
- (void)testTripPointsReachAnOwntracksServerAsOwntracks {
    [NSUserDefaults.standardUserDefaults setObject:[NSDate dateWithTimeIntervalSince1970:900] forKey:GLTripStartTimeDefaultsName];
    self.manager.loggingMode = kGLLoggingModeOwntracks;
    self.manager.loggingModeDuringTrip = kGLLoggingModeAllData;
    [self.manager saveNewDeviceId:@"phone"];
    [self.manager setValue:@YES forKey:@"trackingEnabled"];
    XCTAssertTrue(self.manager.tripInProgress);
    [self.manager processLocations:@[[self location:45.5 time:1000]]];
    XCTAssertEqual(self.count, 1);
    [self.manager saveNewAPIEndpoint:@"https://wherewolf.test/" andAccessToken:nil];
    __block NSDictionary *sent;
    requestHandler = ^(WhereWolfTestProtocol *request) { sent = [self payloadOf:request]; [request respond:@"[]" status:200]; };
    [self.manager sendQueueNow];
    [self waitForSend];
    XCTAssertEqualObjects(sent[@"_type"], @"location");
    XCTAssertEqualObjects(sent[@"tst"], @1000);
    XCTAssertEqualWithAccuracy([sent[@"lat"] doubleValue], 45.5, 1e-6);
    XCTAssertNotNil(sent[@"acc"]); XCTAssertNotNil(sent[@"batt"]);
    XCTAssertEqualObjects(sent[@"topic"], @"owntracks/phone");
    XCTAssertNil(sent[@"locations"]); XCTAssertNil(sent[@"properties"]);
    XCTAssertEqual(self.count, 0);
}
- (void)testQueuedOwntracksRecordsReachAGeoJSONServerAsFeatures {
    [self queue:@{@"_type": @"location", @"tst": @1000, @"lat": @45, @"lon": @(-122), @"acc": @5} key:@"a-old"];
    [self queue:@{@"type": @"Feature", @"geometry": @{@"type": @"Point", @"coordinates": @[@(-122), @45]},
                  @"properties": @{@"timestamp": @"1970-01-01T00:16:50Z"}} key:@"b-new"];
    [self.manager saveNewAPIEndpoint:@"https://wherewolf.test/" andAccessToken:nil];
    __block NSDictionary *sent;
    requestHandler = ^(WhereWolfTestProtocol *request) { sent = [self payloadOf:request]; [request respond:@"{\"result\":\"ok\"}" status:200]; };
    [self.manager sendQueueNow];
    [self waitForSend];
    NSArray *locations = sent[@"locations"];
    XCTAssertEqual(locations.count, 2);
    for(NSDictionary *feature in locations) {
        XCTAssertEqualObjects(feature[@"type"], @"Feature");
        XCTAssertEqualObjects(feature[@"geometry"][@"coordinates"], (@[@(-122), @45]));
    }
    XCTAssertEqualObjects(locations[0][@"properties"][@"timestamp"], @"1970-01-01T00:16:40Z");
    XCTAssertEqual(self.count, 0);
}
- (void)testOwntracksServerSkipsRecordsWithoutAnOwntracksForm {
    self.manager.loggingMode = kGLLoggingModeOwntracks;
    [self queue:@{@"type": @"Feature", @"properties": @{@"type": @"trip", @"timestamp": @"1970-01-01T00:15:00Z"}} key:@"a-trip"];
    [self queue:@{@"type": @"Feature", @"geometry": @{@"type": @"Point", @"coordinates": @[@(-122), @45]},
                  @"properties": @{@"timestamp": @"1970-01-01T00:16:40Z", @"horizontal_accuracy": @4.6}} key:@"b-point"];
    [self.manager saveNewAPIEndpoint:@"https://wherewolf.test/" andAccessToken:nil];
    __block NSMutableArray *sent = [NSMutableArray array];
    requestHandler = ^(WhereWolfTestProtocol *request) { [sent addObject:[self payloadOf:request]]; [request respond:@"" status:204]; };
    [self.manager sendQueueNow];
    [self waitForSend];
    XCTAssertEqual(sent.count, 1);
    XCTAssertEqualObjects(sent.firstObject[@"tst"], @1000);
    XCTAssertEqualObjects(sent.firstObject[@"acc"], @5);
    XCTAssertEqual(self.count, 0);
}
- (void)testOnlyLatestPreservesEventsSummariesAndNewerQueuedLocations {
    [self.manager setValue:@YES forKey:@"trackingEnabled"];
    self.manager.loggingMode = kGLLoggingModeOnlyLatest;
    [self queue:@{@"_type": @"location", @"tst": @900} key:@"older"];
    [self queue:@{@"_type": @"location", @"tst": @1100} key:@"newer"];
    [self queue:@{@"_type": @"transition", @"tst": @900} key:@"transition"];
    [self queue:@{@"type": @"Feature", @"properties": @{@"type": @"trip", @"timestamp": @"1970-01-01T00:15:00Z"}} key:@"trip"];
    [self queue:@{@"type": @"Feature", @"properties": @{@"action": @"visit", @"timestamp": @"1970-01-01T00:15:00Z"}} key:@"visit"];
    [self.manager processLocations:@[[self location:45.5 time:1000]]];
    XCTAssertNil([self queued:@"older"]);
    for(NSString *key in @[@"newer", @"transition", @"trip", @"visit"]) XCTAssertNotNil([self queued:key]);
    XCTAssertEqual(self.count, 5);
}
- (void)testNewEngineToggleDefaultsOffAndPreservesEveryPreset {
    XCTAssertFalse(self.manager.useNewLocationEngine);
    for(NSInteger profile = 1; profile <= 6; profile++) {
        [self.manager applyUsageProfile:profile];
        NSDictionary *before = [NSUserDefaults.standardUserDefaults persistentDomainForName:self.defaultsSuite];
        self.manager.useNewLocationEngine = YES;
        XCTAssertEqual(self.manager.usageProfile, profile);
        XCTAssertEqual(self.manager.shouldUseLiveUpdates, profile != 2);
        NSDictionary *after = [NSUserDefaults.standardUserDefaults persistentDomainForName:self.defaultsSuite];
        for(NSString *key in before) {
            if(![key isEqual:GLUseNewLocationEngineDefaultsName]) XCTAssertEqualObjects(before[key], after[key]);
        }
        self.manager.useNewLocationEngine = NO;
        XCTAssertFalse(self.manager.shouldUseLiveUpdates);
    }
}
- (void)testNewEngineOffPreservesCustomBestAutomaticPausePath {
    [self.manager applyUsageProfile:1];
    self.manager.pausesAutomatically = YES;
    XCTAssertTrue(self.manager.shouldUseLiveUpdates);
    self.manager.pausesAutomatically = NO;
    XCTAssertFalse(self.manager.shouldUseLiveUpdates);
    self.manager.useNewLocationEngine = YES;
    XCTAssertTrue(self.manager.shouldUseLiveUpdates);
    [self.manager applyUsageProfile:2];
    XCTAssertTrue(self.manager.useNewLocationEngine);
    XCTAssertFalse(self.manager.hasContinuousUpdates);
    XCTAssertFalse(self.manager.shouldUseLiveUpdates);
    [NSUserDefaults.standardUserDefaults setObject:NSDate.date forKey:GLTripStartTimeDefaultsName];
    XCTAssertTrue(self.manager.hasContinuousUpdates);
    XCTAssertTrue(self.manager.shouldUseLiveUpdates);
}

- (void)testAdvancedOptionsDefaultToLegacyBehaviorAndSurviveEveryPreset {
    NSDictionary *options = self.manager.advancedTrackingOptions;
    for(NSString *key in @[@"adaptive", @"motion_assist", @"motion_resume_radius", @"any_threshold", @"reject_jumps",
        @"background_uploads", @"connectivity_retry", @"explicit_service_session"]) XCTAssertFalse([options[key] boolValue]);
    [self.manager setAdvancedTrackingOption:@YES forKey:@"any_threshold"];
    NSDictionary *saved = self.manager.advancedTrackingOptions;
    for(NSInteger profile = 1; profile <= 6; profile++) {
        [self.manager applyUsageProfile:profile];
        XCTAssertEqual(self.manager.usageProfile, profile);
        XCTAssertEqualObjects(self.manager.advancedTrackingOptions, saved);
    }
}

- (void)testMalformedAdvancedOptionsAreIgnoredOrClamped {
    [self.manager updateSettingsFromResponse:@{@"set": @{@"advanced_tracking": @{
        @"adaptive": @YES, @"adaptive_radius": @-50, @"adaptive_idle_accuracy": @90000,
        @"motion_confidence": @100, @"reject_jumps": @"yes", @"unknown": @YES}}}];
    NSDictionary *options = self.manager.advancedTrackingOptions;
    XCTAssertTrue([options[@"adaptive"] boolValue]);
    XCTAssertEqual([options[@"adaptive_radius"] doubleValue], 10);
    XCTAssertEqual([options[@"adaptive_idle_accuracy"] doubleValue], 3000);
    XCTAssertEqual([options[@"motion_confidence"] integerValue], 2);
    XCTAssertFalse([options[@"reject_jumps"] boolValue]);
    XCTAssertNil(options[@"unknown"]);
}

- (void)testOnlyLatestSafelyHandlesACompletelyRejectedBatch {
    self.manager.loggingMode = kGLLoggingModeOnlyLatest;
    [self.manager setValue:@YES forKey:@"trackingEnabled"];
    CLLocation *future = [self location:45 time:NSDate.date.timeIntervalSince1970 + 60];
    XCTAssertNoThrow(([self.manager processLocations:@[future]]));
    XCTAssertEqual(self.count, 0);
    self.manager.discardPointsOutsideAccuracy = 1;
    [self.manager setAdvancedTrackingOption:@YES forKey:@"reject_jumps"];
    CLLocation *inaccurate = [self location:45 time:NSDate.date.timeIntervalSince1970 - 1];
    XCTAssertNoThrow(([self.manager processLocations:@[inaccurate]]));
    XCTAssertEqual(self.count, 0);
    XCTAssertNotNil(self.manager.lastReceivedLocation);
    XCTAssertNil(self.manager.lastLocation);
}

- (void)testOptionalORSelectionRecordsDistanceBeforeFiveSeconds {
    self.manager.discardPointsWithinDistance = 10;
    self.manager.discardPointsWithinSeconds = 5;
    [self.manager setValue:@YES forKey:@"trackingEnabled"];
    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    [self.manager processLocations:@[[self location:45 time:now - 10]]];
    [self.manager processLocations:@[[self location:45.001 time:now - 9]]];
    XCTAssertEqual(self.count, 1);
    [self.manager setAdvancedTrackingOption:@YES forKey:@"any_threshold"];
    [self.manager processLocations:@[[self location:45.001 time:now - 8]]];
    XCTAssertEqual(self.count, 2);
}

- (void)testModeTransitionsRestartTheManagerAndEquivalentSettingsDoNot {
    TestLocationManager *location = [TestLocationManager new];
    [self.manager setValue:location forKey:@"locationManager"];
    [self.manager setValue:@YES forKey:@"trackingEnabled"];
    [self.manager applyTrackingConfiguration];
    XCTAssertEqual(location.startCount, 1);
    [self.manager applyTrackingConfiguration];
    XCTAssertEqual(location.startCount, 1);
    self.manager.trackingMode = kGLTrackingModeSignificant;
    self.manager.trackingMode = kGLTrackingModeStandard;
    XCTAssertEqual(location.startCount, 2);
}

- (void)testRemoteSettingsCoalesceAcquisitionReconfiguration {
    TestLocationManager *location = [TestLocationManager new];
    [self.manager setValue:location forKey:@"locationManager"];
    [self.manager setValue:@YES forKey:@"trackingEnabled"];
    [self.manager applyTrackingConfiguration];
    NSUInteger before = location.startCount;
    [self.manager updateSettingsFromResponse:@{@"set": @{@"main": @{
        @"tracking_mode": @"both", @"activity_type": @"car", @"desired_accuracy": @"10m"}}}];
    XCTAssertEqual(location.startCount, before + 1);
    XCTAssertEqual(self.manager.trackingMode, kGLTrackingModeStandardAndSignificant);
    XCTAssertEqual(self.manager.desiredAccuracy, 10);
}

- (void)testRadiusPauseSurvivesRestoreAndDelayedFixCannotResumeIt {
    TestLocationManager *location = [TestLocationManager new];
    [self.manager setValue:location forKey:@"locationManager"];
    self.manager.trackingMode = kGLTrackingModeStandardAndSignificant;
    self.manager.stopsAutomaticallyRadius = 50;
    self.manager.didPauseByRadius = YES;
    NSDate *pause = [NSDate dateWithTimeIntervalSinceNow:-300];
    [self.manager setValue:pause forKey:@"radiusPauseDate"];
    [NSUserDefaults.standardUserDefaults setBool:YES forKey:GLTrackingStateDefaultsName];
    XCTAssertTrue([NSUserDefaults.standardUserDefaults boolForKey:GLTrackingStateDefaultsName]);
    XCTAssertTrue(self.manager.didPauseByRadius);
    XCTAssertTrue(self.manager.stopsAutomaticallyActive);
    // Reopen the persisted domain as a fresh launch would, without the prior defaults cache.
    XCTAssertTrue([fixtureDefaults synchronize]);
    setFixtureDefaults([[NSUserDefaults alloc] initWithSuiteName:self.defaultsSuite]);
    [self.manager restoreTrackingState];
    XCTAssertTrue(self.manager.trackingEnabled);
    XCTAssertTrue(self.manager.didPauseByRadius);
    XCTAssertEqual(location.startCount, 0);
    CLLocation *delayed = [self location:45 time:[pause timeIntervalSince1970] + 1];
    XCTAssertFalse([self.manager observeMovementLocation:delayed]);
    XCTAssertTrue(self.manager.didPauseByRadius);
    XCTAssertEqual(location.startCount, 0);
}

- (void)testMotionLabelsUseThePointTimestampRatherThanLatestActivity {
    TestMotionManager *manager = [TestMotionManager new];
    NSDate *now = NSDate.date;
    TestMotionActivity *walking = [TestMotionActivity new];
    walking.date = [now dateByAddingTimeInterval:-20];
    TestMotionActivity *driving = [TestMotionActivity new];
    driving.date = [now dateByAddingTimeInterval:-5];
    driving.inCar = YES;
    [manager rememberMotion:walking];
    [manager rememberMotion:driving];
    [manager setValue:driving forKey:@"lastMotion"];
    XCTAssertEqualObjects([manager motionArrayForDate:[now dateByAddingTimeInterval:-10]], (@[@"walking"]));
    XCTAssertEqualObjects([manager motionArrayForDate:now], (@[@"driving"]));
    XCTAssertEqualObjects([manager motionArrayForDate:[now dateByAddingTimeInterval:-30]], (@[]));
}

- (void)testQueuedMotionCannotUndoRadiusPauseOrExplicitStop {
    TestMotionManager *manager = [TestMotionManager new];
    TestLocationManager *location = [TestLocationManager new];
    [manager setValue:location forKey:@"locationManager"];
    manager.trackingMode = kGLTrackingModeStandardAndSignificant;
    manager.stopsAutomaticallyRadius = 50;
    [manager setAdvancedTrackingOption:@YES forKey:@"motion_assist"];
    [manager setAdvancedTrackingOption:@YES forKey:@"motion_resume_radius"];
    [manager setValue:@YES forKey:@"trackingEnabled"];
    manager.didPauseByRadius = YES;
    NSDate *pause = [NSDate dateWithTimeIntervalSinceNow:-5];
    [manager setValue:pause forKey:@"radiusPauseDate"];
    TestMotionActivity *queued = [TestMotionActivity new];
    queued.date = [pause dateByAddingTimeInterval:-1];
    [manager processMotionActivity:queued];
    XCTAssertTrue(manager.didPauseByRadius);
    XCTAssertEqual(location.startCount, 0);
    TestMotionActivity *departure = [TestMotionActivity new];
    departure.date = [pause dateByAddingTimeInterval:1];
    [manager processMotionActivity:departure];
    XCTAssertFalse(manager.didPauseByRadius);
    XCTAssertEqual(location.startCount, 1);
    [manager stopAllUpdates];
    [manager processMotionActivity:departure];
    XCTAssertFalse(manager.trackingEnabled);
    XCTAssertEqual(location.startCount, 1);
}

- (void)testRadiusPauseClearsAdaptiveQuietStateAndRegion {
    TestLocationManager *location = [TestLocationManager new];
    [self.manager setValue:location forKey:@"locationManager"];
    [self.manager applyUsageProfile:3];
    [self.manager setAdvancedTrackingOption:@YES forKey:@"adaptive"];
    [self.manager setAdvancedTrackingOption:@NO forKey:@"adaptive_require_motion"];
    [self.manager setValue:@YES forKey:@"trackingEnabled"];
    GLAdaptivePolicy *policy = [self.manager valueForKey:@"adaptivePolicy"];
    NSDate *now = NSDate.date;
    CLLocation *fix;
    for(NSNumber *offset in @[@-130, @-65, @-1]) {
        fix = [[CLLocation alloc] initWithCoordinate:CLLocationCoordinate2DMake(45.5, -122.67)
            altitude:0 horizontalAccuracy:5 verticalAccuracy:-1 timestamp:[now dateByAddingTimeInterval:offset.doubleValue]];
        [policy observeLocation:fix motion:GLMovementStationary now:fix.timestamp dwell:120 radius:30 maxAccuracy:25 requireMotion:NO];
    }
    XCTAssertTrue(policy.stationary);
    CLCircularRegion *region = [[CLCircularRegion alloc] initWithCenter:fix.coordinate radius:100 identifier:@"adaptive-stationary"];
    [location startMonitoringForRegion:region];
    self.manager.lastLocationMovedBeyondStopThreshold = fix;
    self.manager.lastTimeMovedBeyondStopThreshold = [now dateByAddingTimeInterval:-400];
    fix = [[CLLocation alloc] initWithCoordinate:fix.coordinate altitude:0 horizontalAccuracy:5 verticalAccuracy:-1 timestamp:now];
    [self.manager processLocations:@[fix]];
    XCTAssertTrue(self.manager.didPauseByRadius);
    XCTAssertFalse(policy.stationary);
    XCTAssertEqual(location.monitoredRegions.count, 0);
}

- (void)testReconcileCannotStartContinuousUpdatesWithoutAuthorization {
    TestLocationManager *location = [TestLocationManager new];
    [self.manager setValue:location forKey:@"locationManager"];
    [self.manager setValue:@YES forKey:@"trackingEnabled"];
    for(NSNumber *status in @[@(kCLAuthorizationStatusDenied), @(kCLAuthorizationStatusRestricted), @(kCLAuthorizationStatusNotDetermined)]) {
        location.authorizationOverride = status;
        [self.manager reconcileTracking];
        XCTAssertEqual(location.startCount, 0);
    }
    location.authorizationOverride = @(kCLAuthorizationStatusAuthorizedAlways);
    [self.manager reconcileTracking];
    XCTAssertEqual(location.startCount, 1);
}

- (void)testConnectivityRetryCannotOverrideServerRetryAfter {
    [self.manager saveNewAPIEndpoint:@"https://wherewolf.test/" andAccessToken:@"test"];
    self.manager.sendingInterval = @60;
    [self.manager setAdvancedTrackingOption:@YES forKey:@"connectivity_retry"];
    [self.manager setValue:@YES forKey:@"uploadPending"];
    NSHTTPURLResponse *response = [[NSHTTPURLResponse alloc] initWithURL:[NSURL URLWithString:@"https://wherewolf.test/"]
        statusCode:503 HTTPVersion:@"HTTP/1.1" headerFields:@{@"Retry-After": @"600"}];
    [self.manager deferUploadForResponse:response error:nil];
    NSDate *retry = self.manager.uploadRetryDate;
    [self.manager resumeUploadAfterConnectivity];
    XCTAssertEqualObjects(self.manager.uploadRetryDate, retry);
    XCTAssertGreaterThan(self.manager.uploadRetryDate.timeIntervalSinceNow, 590);
}
- (TestCloudWriter *)cloudWriterWithQueuedPoint {
    TestCloudWriter *writer = [TestCloudWriter new];
    [self.manager setValue:writer forKey:@"cloudWriter"];
    self.manager.savesToICloudDrive = YES;
    [self queue:@{@"type": @"Feature", @"geometry": NSNull.null, @"properties": @{@"timestamp": @"2026-10-19T12:00:00Z"}} key:@"cloud-point"];
    return writer;
}
- (void)testCloudExportAcknowledgesTheQueuedPointWithoutAServer {
    TestCloudWriter *writer = [self cloudWriterWithQueuedPoint];
    [self.manager sendQueueNow];
    XCTAssertTrue(self.manager.sendInProgress);
    XCTAssertEqualObjects(writer.captured.firstObject[@"id"], @"cloud-point");
    writer.finish(nil);
    writer.finish = nil;
    XCTAssertFalse(self.manager.sendInProgress);
    XCTAssertEqual(self.count, 0);
}
- (void)testSendCompletionJoinsOneInFlightBatchAndWaitsForItsCommit {
    TestCloudWriter *writer = [self cloudWriterWithQueuedPoint];
    self.manager.pointsPerBatch = 1;
    [self queue:@{@"properties": @{}} key:@"second"];
    [self.manager sendQueueNow];
    XCTAssertEqualObjects(self.manager.userSendFeedback, @"sending");
    XCTestExpectation *first = [self expectationWithDescription:@"First batch committed"];
    first.expectedFulfillmentCount = 2;
    __block NSUInteger completions = 0;
    void (^completion)(NSError *) = ^(NSError *error) {
        XCTAssertNil(error);
        XCTAssertEqual(self.count, 1);
        XCTAssertEqual(self.manager.uploadBatchesCompleted, 1);
        completions++;
        [first fulfill];
    };
    [self.manager sendQueueNowWithCompletion:completion];
    [self.manager sendQueueNowWithCompletion:completion];
    XCTAssertEqual(completions, 0);
    XCTAssertEqualObjects(writer.captured.firstObject[@"id"], @"cloud-point");
    void (^finish)(NSString *) = writer.finish;
    writer.finish = nil;
    finish(nil);
    [self waitForExpectationsWithTimeout:5 handler:nil];
    XCTAssertEqual(completions, 2);
    XCTAssertEqualObjects(self.manager.userSendFeedback, @"sending");
    XCTAssertEqual([[self.manager valueForKey:@"sendWaiters"] count], 0);
    [self waitUntil:^BOOL {
        return writer.finish != nil;
    }];
    writer.finish(nil);
    writer.finish = nil;
    XCTAssertEqual(self.count, 0);
    XCTAssertEqualObjects(self.manager.userSendFeedback, @"sent");
}
- (void)testSendCompletionTimeoutDoesNotCancelOrAcknowledgeTheRequest {
    TestCloudWriter *writer = [self cloudWriterWithQueuedPoint];
    XCTestExpectation *timeout = [self expectationWithDescription:@"Bounded wait"];
    __block NSUInteger completions = 0;
    [self.manager sendQueueNowWithTimeout:0 completion:^(NSError *error) {
        XCTAssertEqualObjects(error.domain, @"WhereWolf.Send");
        XCTAssertEqual(error.code, 2);
        completions++;
        [timeout fulfill];
    }];
    [self waitForExpectationsWithTimeout:5 handler:nil];
    XCTAssertTrue(self.manager.sendInProgress);
    XCTAssertEqual(self.count, 1);
    XCTAssertEqual([[self.manager valueForKey:@"sendWaiters"] count], 0);
    writer.finish(nil);
    writer.finish = nil;
    XCTestExpectation *late = [self expectationWithDescription:@"Late result handled"];
    dispatch_async(dispatch_get_main_queue(), ^{ [late fulfill]; });
    [self waitForExpectationsWithTimeout:5 handler:nil];
    XCTAssertEqual(completions, 1);
    XCTAssertEqual(self.count, 0);
    XCTAssertEqualObjects(self.manager.userSendFeedback, @"sent");
}
- (void)testSendCompletionReportsFailureAndKeepsTheQueue {
    TestCloudWriter *writer = [self cloudWriterWithQueuedPoint];
    XCTestExpectation *failed = [self expectationWithDescription:@"Failure reported"];
    [self.manager sendQueueNowWithCompletion:^(NSError *error) {
        XCTAssertEqual(error.code, 3);
        XCTAssertTrue([error.localizedDescription containsString:@"iCloud Drive"]);
        [failed fulfill];
    }];
    writer.finish(@"Could not write");
    writer.finish = nil;
    [self waitForExpectationsWithTimeout:5 handler:nil];
    XCTAssertEqual(self.count, 1);
    XCTAssertEqualObjects(self.manager.userSendFeedback, @"failed");
}
- (void)testSendCompletionDoesNotReportSuccessIfAcknowledgementCannotCommit {
    TestCloudWriter *writer = [self cloudWriterWithQueuedPoint];
    XCTestExpectation *failed = [self expectationWithDescription:@"Commit failure reported"];
    [self.manager sendQueueNowWithCompletion:^(NSError *error) {
        XCTAssertNotNil(error);
        [failed fulfill];
    }];
    [self failCommits:YES];
    writer.finish(nil);
    writer.finish = nil;
    [self failCommits:NO];
    [self waitForExpectationsWithTimeout:5 handler:nil];
    XCTAssertEqual(self.count, 1);
    XCTAssertEqual(self.manager.uploadBatchesCompleted, 0);
}
- (void)testSendCompletionRejectsMissingDestinationAndCompletesEmptyQueue {
    XCTestExpectation *missing = [self expectationWithDescription:@"Missing destination"];
    [self.manager sendQueueNowWithCompletion:^(NSError *error) {
        XCTAssertEqual(error.code, 1);
        XCTAssertTrue([error.localizedDescription containsString:@"destination"] || [error.localizedDescription containsString:@"server URL"]);
        [missing fulfill];
    }];
    [self waitForExpectationsWithTimeout:5 handler:nil];
    [self.manager saveNewAPIEndpoint:@"https://wherewolf.test/" andAccessToken:nil];
    requestHandler = ^(WhereWolfTestProtocol *request) { XCTFail(@"An empty queue must not upload"); };
    XCTestExpectation *empty = [self expectationWithDescription:@"Empty queue"];
    [self.manager sendQueueNowWithCompletion:^(NSError *error) {
        XCTAssertNil(error);
        [empty fulfill];
    }];
    [self waitForExpectationsWithTimeout:5 handler:nil];
    XCTAssertFalse(self.manager.sendInProgress);
}
- (void)testCloudExportFailureKeepsQueuedRecordsAndRetryIntent {
    TestCloudWriter *writer = [self cloudWriterWithQueuedPoint];
    [self.manager sendQueueNow];
    writer.finish(@"iCloud is temporarily unavailable");
    writer.finish = nil;
    XCTAssertFalse(self.manager.sendInProgress);
    XCTAssertEqual(self.count, 1);
    XCTAssertTrue(self.manager.pendingUploads);
    XCTAssertGreaterThan(self.manager.uploadRetryDate.timeIntervalSinceNow, 0);
}
- (void)testCloudExportKeepsRecordsWhenQueueAcknowledgementCannotCommit {
    TestCloudWriter *writer = [self cloudWriterWithQueuedPoint];
    [self.manager sendQueueNow];
    [self failCommits:YES];
    writer.finish(nil);
    writer.finish = nil;
    [self failCommits:NO];
    XCTAssertEqual(self.count, 1);
    XCTAssertFalse(self.manager.sendInProgress);
    XCTAssertTrue(self.manager.pendingUploads);
}
- (void)testStationaryFilterKeepsTheStopAndHourlyHeartbeatDespiteDistanceLimit {
    self.manager = [TestMotionManager new];
    [self.manager setValue:self.db forKey:@"db"];
    [self.manager setValue:@(UIBackgroundTaskInvalid) forKey:@"sendBackgroundTask"];
    [self.manager setValue:@YES forKey:@"trackingEnabled"];
    self.manager.sendingInterval = @-1;
    self.manager.discardPointsWhileStationary = YES;
    self.manager.discardPointsWithinDistance = 100;
    NSDate *start = [NSDate dateWithTimeIntervalSinceNow:-7200];
    TestStationaryActivity *activity = [TestStationaryActivity new];
    activity.date = start;
    [self.manager rememberMotion:activity];
    for(NSNumber *offset in @[@0, @60, @3600]) {
        CLLocation *point = [[CLLocation alloc] initWithCoordinate:CLLocationCoordinate2DMake(45, -122)
            altitude:1 horizontalAccuracy:5 verticalAccuracy:5 course:0 speed:0
            timestamp:[start dateByAddingTimeInterval:offset.doubleValue]];
        [self.manager processLocations:@[point]];
    }
    XCTAssertEqual(self.count, 2);
}
- (void)testGPSHeuristicFilterLeavesTheCommittedBaselineUnchangedForRejectedFixes {
    [self.manager setValue:@YES forKey:@"trackingEnabled"];
    self.manager.discardPointsWithoutGPS = YES;
    CLLocation *point = [[CLLocation alloc] initWithCoordinate:CLLocationCoordinate2DMake(45, -122)
        altitude:0 horizontalAccuracy:5 verticalAccuracy:-1 course:-1 speed:-1 timestamp:NSDate.date];
    [self.manager processLocations:@[point]];
    XCTAssertEqual(self.count, 0);
    XCTAssertNil(self.manager.lastLocation);
    self.manager.discardPointsWithoutGPS = NO;
    [self.manager processLocations:@[point]];
    XCTAssertEqual(self.count, 1);
    XCTAssertEqualObjects(self.manager.lastLocation, point);
}

- (NSDictionary *)workoutImportPoint {
    return @{@"type": @"Feature", @"id": @"healthkit:workout:point", @"geometry": @{@"type": @"Point", @"coordinates": @[@(-122), @45]},
             @"properties": @{@"source": @"healthkit", @"timestamp": @"2020-01-01T00:00:00.125Z"}};
}
- (void)testWorkoutImportDoesNotAdvanceLiveLocationOrStartTrackingAndRetriesDoNotDuplicate {
    self.manager.loggingMode = kGLLoggingModeAllData;
    CLLocation *baseline = [self location:45.5 time:NSDate.date.timeIntervalSince1970];
    [self.manager setValue:baseline forKey:@"lastLocation"];
    BOOL tracking = self.manager.trackingEnabled;
    XCTestExpectation *done = [self expectationWithDescription:@"Historical route queued"];
    [self.manager enqueueWorkoutImportRecords:@[[self workoutImportPoint]] completion:^(NSUInteger inserted, NSString *error) {
        XCTAssertNil(error); XCTAssertEqual(inserted, 1);
        XCTAssertEqualObjects(self.manager.lastLocation, baseline);
        XCTAssertEqual(self.manager.trackingEnabled, tracking);
        [self.manager enqueueWorkoutImportRecords:@[[self workoutImportPoint]] completion:^(NSUInteger repeated, NSString *retryError) {
            XCTAssertNil(retryError); XCTAssertEqual(repeated, 0); [done fulfill];
        }];
    }];
    [self waitForExpectationsWithTimeout:5 handler:nil];
    XCTAssertEqual(self.count, 1);
}
- (void)testOnlyLatestDoesNotPrunePreviouslyQueuedWorkoutImports {
    self.manager.loggingMode = kGLLoggingModeAllData;
    XCTestExpectation *done = [self expectationWithDescription:@"Import committed"];
    [self.manager enqueueWorkoutImportRecords:@[[self workoutImportPoint]] completion:^(NSUInteger inserted, NSString *error) {
        XCTAssertNil(error); [done fulfill];
    }];
    [self waitForExpectationsWithTimeout:5 handler:nil];
    self.manager.loggingMode = kGLLoggingModeOnlyLatest;
    [self.manager setValue:@YES forKey:@"trackingEnabled"];
    [self.manager processLocations:@[[self location:45.5 time:NSDate.date.timeIntervalSince1970 - 1]]];
    XCTAssertEqual(self.count, 2);
}
- (void)testWorkoutImportRequiresFullHistoryLoggingBeforeQueueing {
    self.manager.loggingMode = kGLLoggingModeOwntracks;
    XCTestExpectation *done = [self expectationWithDescription:@"Incompatible mode explained"];
    [self.manager enqueueWorkoutImportRecords:@[[self workoutImportPoint]] completion:^(NSUInteger inserted, NSString *error) {
        XCTAssertNotNil(error); XCTAssertEqual(inserted, 0); [done fulfill];
    }];
    [self waitForExpectationsWithTimeout:5 handler:nil];
    XCTAssertEqual(self.count, 0);
}

- (TestLocationManager *)recoveryLocationManager {
    TestLocationManager *location = [TestLocationManager new];
    [self.manager setValue:location forKey:@"locationManager"];
    self.manager.trackingMode = kGLTrackingModeStandard;
    self.manager.desiredAccuracy = kCLLocationAccuracyBest;
    self.manager.pausesAutomatically = NO;
    return location;
}
- (void)testRecoveryMonitoringDefaultsOffAndDoesNotChangeStandardTracking {
    TestLocationManager *location = [self recoveryLocationManager];
    XCTAssertFalse([self.manager.advancedTrackingOptions[@"background_recovery"] boolValue]);
    [self.manager setValue:@YES forKey:@"trackingEnabled"];
    [self.manager applyTrackingConfiguration];
    XCTAssertEqual(location.startCount, 1);
    XCTAssertEqual(location.significantStartCount, 0);
    XCTAssertGreaterThan(location.significantStopCount, 0);
}
- (void)testRecoveryMonitoringAddsRelaunchSourceDuringStandardTrackingAndTrips {
    TestLocationManager *location = [self recoveryLocationManager];
    [self.manager setAdvancedTrackingOption:@YES forKey:@"background_recovery"];
    [self.manager setValue:@YES forKey:@"trackingEnabled"];
    [self.manager applyTrackingConfiguration];
    XCTAssertEqual(location.startCount, 1);
    XCTAssertEqual(location.significantStartCount, 1);
    [NSUserDefaults.standardUserDefaults setObject:NSDate.date forKey:GLTripStartTimeDefaultsName];
    [self.manager applyTrackingConfiguration];
    XCTAssertEqual(location.significantStartCount, 2);
}
- (void)testRecoveryMonitoringRequiresAlwaysAndCanBeDisabledWithoutRestartingGPS {
    TestLocationManager *location = [self recoveryLocationManager];
    [self.manager setAdvancedTrackingOption:@YES forKey:@"background_recovery"];
    location.authorizationOverride = @(kCLAuthorizationStatusAuthorizedWhenInUse);
    [self.manager setValue:@YES forKey:@"trackingEnabled"];
    [self.manager applyTrackingConfiguration];
    XCTAssertEqual(location.significantStartCount, 0);
    location.authorizationOverride = @(kCLAuthorizationStatusAuthorizedAlways);
    [self.manager applyTrackingConfiguration];
    XCTAssertEqual(location.significantStartCount, 1);
    NSUInteger starts = location.startCount;
    [self.manager setAdvancedTrackingOption:@NO forKey:@"background_recovery"];
    XCTAssertEqual(location.significantStartCount, 1);
    XCTAssertGreaterThan(location.significantStopCount, 0);
    XCTAssertEqual(location.startCount, starts);
}
- (void)testRecoveryMonitoringDoesNotOverrideStopOrEventOnlyMode {
    TestLocationManager *location = [self recoveryLocationManager];
    [self.manager setAdvancedTrackingOption:@YES forKey:@"background_recovery"];
    [self.manager setValue:@YES forKey:@"trackingEnabled"];
    [self.manager applyTrackingConfiguration];
    [self.manager stopAllUpdates];
    NSUInteger starts = location.significantStartCount;
    NSUInteger stops = location.significantStopCount;
    XCTAssertGreaterThan(stops, 0);
    [self.manager applyTrackingConfiguration];
    XCTAssertEqual(location.significantStartCount, starts);
    self.manager.trackingMode = kGLTrackingModeOff;
    [self.manager setValue:@YES forKey:@"trackingEnabled"];
    [self.manager applyTrackingConfiguration];
    XCTAssertEqual(location.significantStartCount, starts);
}
- (void)testRecoveryMonitoringHonorsDeviceSupportAndPreservesPresetSelection {
    TestUnavailableRecoveryManager *location = [TestUnavailableRecoveryManager new];
    [self.manager setValue:location forKey:@"locationManager"];
    [self.manager setAdvancedTrackingOption:@YES forKey:@"background_recovery"];
    [self.manager setValue:@YES forKey:@"trackingEnabled"];
    [self.manager applyUsageProfile:1];
    [self.manager applyTrackingConfiguration];
    XCTAssertEqual(location.significantStartCount, 0);
    XCTAssertEqual(self.manager.usageProfile, 1);
    XCTAssertTrue([self.manager.advancedTrackingOptions[@"background_recovery"] boolValue]);
}

- (void)testChangingDestinationIgnoresLateCloudAcknowledgement {
    TestCloudWriter *writer = [self cloudWriterWithQueuedPoint];
    [self.manager sendQueueNow];
    void (^completion)(NSString *) = writer.finish;
    self.manager.savesToICloudDrive = NO;
    completion(nil);
    writer.finish = nil;
    XCTAssertEqual(self.count, 1);
    XCTAssertFalse(self.manager.sendInProgress);
}
- (void)testUnchangedDestinationKeepsTheActiveCloudExport {
    TestCloudWriter *writer = [self cloudWriterWithQueuedPoint];
    [self.manager sendQueueNow];
    self.manager.savesToICloudDrive = YES;
    XCTAssertTrue(self.manager.sendInProgress);
    writer.finish(nil);
    writer.finish = nil;
    XCTAssertEqual(self.count, 0);
}

- (void)testConnectionRequestMatchesGeoJSONAndOnlyLatestShapes {
    [self.manager saveNewAPIEndpoint:@"https://wherewolf.test/" andAccessToken:@"test-token"];
    self.manager.customHTTPHeaders = @{@"X-API-Key": @"key"};
    for(NSNumber *mode in @[@(kGLLoggingModeAllData), @(kGLLoggingModeOnlyLatest)]) {
        self.manager.loggingMode = mode.intValue;
        NSURLRequest *request = [self.manager connectionTestRequestForLocation:[self location:45.5 time:1000]];
        NSDictionary *body = [NSJSONSerialization JSONObjectWithData:request.HTTPBody options:0 error:nil];
        XCTAssertEqualObjects(request.HTTPMethod, @"POST");
        XCTAssertEqualObjects([request valueForHTTPHeaderField:@"Content-Type"], @"application/json");
        XCTAssertEqualObjects([request valueForHTTPHeaderField:@"Authorization"], @"Bearer test-token");
        XCTAssertEqualObjects([request valueForHTTPHeaderField:@"X-API-Key"], @"key");
        XCTAssertEqual([body[@"locations"] count], 1);
        NSDictionary *point = body[@"locations"][0];
        XCTAssertEqualObjects(point[@"type"], @"Feature");
        XCTAssertEqualObjects(point[@"geometry"][@"type"], @"Point");
        XCTAssertEqualObjects(point[@"properties"][@"test"], @YES);
        XCTAssertEqualObjects(point[@"properties"][@"locations_in_payload"], @1);
        XCTAssertNil(body[@"trip"]);
        XCTAssertEqual(request.timeoutInterval, 15);
    }
    XCTAssertEqual(self.count, 0);
    XCTAssertEqual(self.manager.recentSendResults.count, 0);
}

- (void)testConnectionRequestMatchesOwnTracksWithoutExtraProperties {
    [self.manager saveNewAPIEndpoint:@"https://wherewolf.test/" andAccessToken:@"encoded"];
    self.manager.loggingMode = kGLLoggingModeOwntracks;
    [self.manager saveNewDeviceId:@"phone"];
    NSURLRequest *request = [self.manager connectionTestRequestForLocation:[self location:45.5 time:1000]];
    NSDictionary *body = [NSJSONSerialization JSONObjectWithData:request.HTTPBody options:0 error:nil];
    XCTAssertEqualObjects(body[@"_type"], @"location");
    XCTAssertEqualObjects(body[@"tst"], @1000);
    XCTAssertEqualObjects(body[@"topic"], @"owntracks/phone");
    XCTAssertNil(body[@"locations"]); XCTAssertNil(body[@"test"]); XCTAssertNil(body[@"properties"]);
    XCTAssertEqualObjects([request valueForHTTPHeaderField:@"Authorization"], @"Basic encoded");
}

- (void)testConnectionSendsImmediatelyWithoutChangingQueueHistoryTripOrStats {
    [self queue:@{@"properties": @{}} key:@"keep"];
    [self.manager saveNewAPIEndpoint:@"https://wherewolf.test/" andAccessToken:nil];
    self.manager.sendingInterval = @-1;
    [self wifiOnlyOnCellular];
    NSDate *trip = [NSDate dateWithTimeIntervalSince1970:900];
    [NSUserDefaults.standardUserDefaults setObject:trip forKey:GLTripStartTimeDefaultsName];
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    id tracking = [defaults objectForKey:GLTrackingStateDefaultsName];
    id retry = [defaults objectForKey:@"GLUploadRetryState"];
    id sentDate = [defaults objectForKey:GLLastSentDateDefaultsName];
    CLLocation *last = self.manager.lastLocation;
    XCTestExpectation *sent = [self expectationWithDescription:@"Probe completion"];
    requestHandler = ^(WhereWolfTestProtocol *request) { [request respond:@"{\"result\":\"ok\"}" status:201]; };
    [self.manager testConnectionAtLocation:[self location:45.5 time:1000] completion:^(NSInteger status, BOOL acknowledged, NSError *error) {
        XCTAssertEqual(status, 201); XCTAssertTrue(acknowledged); XCTAssertNil(error);
        [sent fulfill];
    }];
    [self waitForExpectationsWithTimeout:5 handler:nil];
    XCTAssertEqual(self.count, 1);
    XCTAssertEqualObjects(self.manager.lastLocation, last);
    XCTAssertEqualObjects(self.manager.currentTripStart, trip);
    XCTAssertEqual(self.manager.recentSendResults.count, 0);
    XCTAssertFalse(self.manager.sendInProgress);
    XCTAssertEqualObjects([defaults objectForKey:GLTrackingStateDefaultsName], tracking);
    XCTAssertEqualObjects([defaults objectForKey:@"GLUploadRetryState"], retry);
    XCTAssertEqualObjects([defaults objectForKey:GLLastSentDateDefaultsName], sentDate);
}

@end
