#import <Foundation/Foundation.h>
#import <IOKit/IOCFSerialize.h>
#import <dlfcn.h>
#import <math.h>
#import <xpc/xpc.h>

// CoreSimulator は実行時に読み込み、使用するメソッドだけを宣言する。
@interface SimDevice : NSObject
- (mach_port_t)lookup:(NSString *)service error:(NSError **)error;
@end

@interface SimDeviceSet : NSObject
@property (readonly) NSDictionary<NSUUID *, SimDevice *> *devicesByUDID;
@end

@interface SimServiceContext : NSObject
+ (instancetype)sharedServiceContextForDeveloperDir:(NSString *)directory error:(NSError **)error;
- (SimDeviceSet *)defaultDeviceSetWithError:(NSError **)error;
@end

extern xpc_endpoint_t xpc_endpoint_create_mach_port_4sim(mach_port_t port) NS_RETURNS_RETAINED;
extern void xpc_connection_enable_sim2host_4sim(xpc_connection_t connection);

static NSString *developerDirectory(void) {
    NSString *directory = NSProcessInfo.processInfo.environment[@"DEVELOPER_DIR"];
    if (directory.length) return directory;

    NSPipe *output = [NSPipe pipe];
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/xcode-select"];
    task.arguments = @[@"-p"];
    task.standardOutput = output;
    if (![task launchAndReturnError:nil]) return nil;
    [task waitUntilExit];
    if (task.terminationStatus != 0) return nil;
    directory = [[NSString alloc] initWithData:output.fileHandleForReading.readDataToEndOfFile
                                      encoding:NSUTF8StringEncoding];
    return [directory stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

static xpc_connection_t connectHinge(NSUUID *udid) {
    NSString *directory = developerDirectory();
    if (!directory.length) {
        fprintf(stderr, "Cannot determine DEVELOPER_DIR\n");
        return nil;
    }
    if (!dlopen("/Library/Developer/PrivateFrameworks/CoreSimulator.framework/CoreSimulator", RTLD_NOW)) {
        fprintf(stderr, "CoreSimulator: %s\n", dlerror());
        return nil;
    }
    NSError *error = nil;
    SimServiceContext *context = [NSClassFromString(@"SimServiceContext")
        sharedServiceContextForDeveloperDir:directory error:&error];
    SimDeviceSet *devices = [context defaultDeviceSetWithError:&error];
    SimDevice *device = devices.devicesByUDID[udid];
    mach_port_t port = [device lookup:@"com.apple.coredevice.feature.remote.hid.vendordefined"
                                error:&error];
    if (!MACH_PORT_VALID(port)) {
        fprintf(stderr, "%s: %s\n", udid.UUIDString.UTF8String,
                (error.localizedDescription ?: @"Simulator or HID service not found").UTF8String);
        return nil;
    }

    xpc_endpoint_t endpoint = xpc_endpoint_create_mach_port_4sim(port);
    xpc_connection_t connection = endpoint ? xpc_connection_create_from_endpoint(endpoint) : nil;
    if (!connection) {
        fprintf(stderr, "Cannot connect to dtuhidd\n");
        return nil;
    }
    xpc_connection_enable_sim2host_4sim(connection);
    xpc_connection_set_event_handler(connection, ^(__unused xpc_object_t event) {});
    xpc_connection_resume(connection);
    // dtuhidd が仮想 HID サービスを backboardd に登録するまで初回イベントを送らない。
    [NSThread sleepForTimeInterval:0.5];
    return connection;
}

static BOOL sendAngle(xpc_connection_t connection, double angle) {
    NSDictionary *control = @{
        @"provider": @"com.apple.Virtualization.VirtualMachines",
        @"source": @"hinge-slider-control",
        @"type": @"range",
        @"value": @(angle),
    };
    NSData *data = CFBridgingRelease(IOCFSerialize((__bridge CFDictionaryRef)control,
                                                  kIOCFSerializeToBinary));
    if (!data) {
        fprintf(stderr, "Cannot serialize hinge event\n");
        return NO;
    }
    xpc_object_t payload = xpc_dictionary_create_empty();
    xpc_dictionary_set_uint64(payload, "usagePage", 0xFF61);
    xpc_dictionary_set_uint64(payload, "usage", 0x5B);
    xpc_dictionary_set_uint64(payload, "version", 0);
    xpc_dictionary_set_data(payload, "data", data.bytes, data.length);
    xpc_object_t event = xpc_dictionary_create_empty();
    xpc_dictionary_set_string(event, "messageType", "IndigoVendorDefinedEvent");
    xpc_dictionary_set_value(event, "payload", payload);
    xpc_connection_send_message(connection, event);
    return YES;
}

static BOOL moveHinge(xpc_connection_t connection, double target) {
    // 反対側の端から動かし、開閉の状態遷移を確実に発生させる。
    double start = target > 1.0 ? 0.0 : 180.0;
    for (int step = 0; step <= 10; step++) {
        if (step) [NSThread sleepForTimeInterval:0.03];
        double angle = step == 10 ? target : start + (target - start) * step / 10.0;
        if (!sendAngle(connection, angle)) return NO;
    }

    // isBarrier をイベントに混ぜると dtuhidd がそのイベントを破棄するため、必ず単独で送る。
    xpc_object_t barrier = xpc_dictionary_create_empty();
    xpc_dictionary_set_bool(barrier, "isBarrier", true);
    xpc_object_t reply = xpc_connection_send_message_with_reply_sync(connection, barrier);
    if (!reply || xpc_get_type(reply) != XPC_TYPE_DICTIONARY) {
        fprintf(stderr, "dtuhidd did not acknowledge the barrier\n");
        return NO;
    }
    [NSThread sleepForTimeInterval:1.0];
    return YES;
}

static int usage(void) {
    fprintf(stderr, "Usage: duo-hinge <udid> <open|close|angle_deg>\n");
    return 2;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc != 3) return usage();
        NSUUID *udid = [[NSUUID alloc] initWithUUIDString:@(argv[1])];
        if (!udid) return usage();

        double target;
        if (strcmp(argv[2], "open") == 0) {
            target = 180.0;
        } else if (strcmp(argv[2], "close") == 0) {
            target = 0.0;
        } else {
            char *end;
            target = strtod(argv[2], &end);
            if (end == argv[2] || *end || !isfinite(target)) return usage();
            target = fmin(180.0, fmax(0.0, target));
        }

        xpc_connection_t connection = connectHinge(udid);
        if (!connection) return 1;
        BOOL success = moveHinge(connection, target);
        xpc_connection_cancel(connection);
        return success ? 0 : 1;
    }
}
