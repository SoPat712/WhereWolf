//
//  AppDelegate.m
//  WhereWolf
//
//  Created by Aaron Parecki on 9/17/15.
//  Copyright © 2015 Esri. All rights reserved.
//

#import "AppDelegate.h"
#import "GLManager.h"
#import "GLTripActions.h"
#import "WhereWolf-Swift.h"
#import "NSArray+map.h"

@interface AppDelegate ()

@end

@implementation AppDelegate

#pragma mark - UISceneSession lifecycle

- (UISceneConfiguration *)application:(UIApplication *)application configurationForConnectingSceneSession:(UISceneSession *)connectingSceneSession options:(UISceneConnectionOptions *)options {
    // Called when a new scene session is being created.
    // Use this method to select a configuration to create the new scene with.
    return [[UISceneConfiguration alloc] initWithName:@"Default Configuration" sessionRole:connectingSceneSession.role];
}

- (void)application:(UIApplication *)application didDiscardSceneSessions:(NSSet<UISceneSession *> *)sceneSessions {
    // Called when the user discards a scene session.
    // If any sessions were discarded while the application was not running, this will be called shortly after application:didFinishLaunchingWithOptions.
    // Use this method to release any resources that were specific to the discarded scenes, as they will not return.
}

#pragma mark -

- (BOOL)application:(UIApplication *)application willFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    return YES;
}

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {

    if ([WhereWolfRootHosting historyPreviewEnabled]) return YES;

    [GLManager sharedManager];
    [[GLManager sharedManager] noteLocationLaunch:launchOptions[UIApplicationLaunchOptionsLocationKey] != nil];
    [[WhereWolfBackgroundRuntime shared] start];
    [[SharedStateObserver shared] start];
    [[HealthTripRecorder shared] start];
    [[WorkoutRouteImporter shared] start];
    [[GLManager sharedManager] syncTripLiveActivity];
    [[WhereWolfUploadScheduler shared] start];
    [[WhereWolfWatchLink shared] start];
    [[GLTripEndPrompt shared] start];
    [[GLWifiPlaceAlerts shared] start];
    [[WhereWolfSettingsSync shared] start];
    [AppShortcutParameters update];
    [GLTripActions startUpdatingQuickActions];
#if WHEREWOLF_TESTFLIGHT_DIAGNOSTICS
    // TestFlight diagnostics: left out of App Store builds (WHEREWOLF_APP_STORE=YES).
    [TestFlightDiagnostics start];
#endif
    [FieldLog start];
    if(launchOptions.count) [FieldLog event:@"launch.options" fields:@{@"location": @(launchOptions[UIApplicationLaunchOptionsLocationKey] != nil),
        @"keys": [[launchOptions.allKeys valueForKey:@"description"] componentsJoinedByString:@","]}];
    
    if([launchOptions objectForKey:UIApplicationLaunchOptionsLocationKey]) {
        [[GLManager sharedManager] logAction:@"application_launched_with_location"];
    }

    return YES;
}

- (void)applicationWillResignActive:(UIApplication *)application {
    // Sent when the application is about to move from active to inactive state. This can occur for certain types of temporary interruptions (such as an incoming phone call or SMS message) or when the user quits the application and it begins the transition to the background state.
    // Use this method to pause ongoing tasks, disable timers, and throttle down OpenGL ES frame rates. Games should use this method to pause the game.
    
}

- (void)applicationDidEnterBackground:(UIApplication *)application {
    if ([WhereWolfRootHosting historyPreviewEnabled]) return;
    // Use this method to release shared resources, save user data, invalidate timers, and store enough application state information to restore your application to its current state in case it is terminated later.
    // If your application supports background execution, this method is called instead of applicationWillTerminate: when the user quits.
    [[NSUserDefaults standardUserDefaults] synchronize];
}

- (void)applicationWillEnterForeground:(UIApplication *)application {
}

- (void)applicationDidBecomeActive:(UIApplication *)application {
    // Restart any tasks that were paused (or not yet started) while the application was inactive. If the application was previously in the background, optionally refresh the user interface.
}

- (void)applicationWillTerminate:(UIApplication *)application {
    if ([WhereWolfRootHosting historyPreviewEnabled]) return;
    // Called when the application is about to terminate. Save data if appropriate. See also applicationDidEnterBackground:.
    NSLog(@"Application is terminating");
    [[NSUserDefaults standardUserDefaults] synchronize];
    [[GLManager sharedManager] applicationWillTerminate];
}
           
- (BOOL)application:(UIApplication *)application continueUserActivity:(NSUserActivity *)userActivity restorationHandler:(void (^)(NSArray<id<UIUserActivityRestoring>> * _Nullable))restorationHandler
{
    if ([WhereWolfRootHosting historyPreviewEnabled]) return NO;
    // get Bundle ID and add ...
    NSString *bundleIDStarter = [NSString stringWithFormat:@"%@.startTracking", [[NSBundle mainBundle] bundleIdentifier]];
    
    // Check to make sure it's the correct activity type
    if ([userActivity.activityType isEqualToString:bundleIDStarter])
    {
        NSLog(@"startTracking - called from shortcut");
        
        [[GLManager sharedManager] startAllUpdates];
        
        return YES;
    }
    
    return NO;
}

@end
