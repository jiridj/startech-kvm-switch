#import "HostBridge.h"

#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#import <IOKit/usb/IOUSBHostFamilyDefinitions.h>
#import <IOUSBHost/IOUSBHost.h>

#include <stdarg.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

enum {
    kVendorID = 0x05E3,
    kProductID = 0x0627,
    kInterfaceNumber = 0
};

#pragma pack(push, 1)
typedef struct {
    uint32_t dCBWSignature;
    uint32_t dCBWTag;
    uint32_t dCBWDataTransferLength;
    uint8_t bmCBWFlags;
    uint8_t bCBWLUN;
    uint8_t bCBWCBLength;
    uint8_t CBWCB[16];
} USBBOT_CBW;

typedef struct {
    uint32_t dCSWSignature;
    uint32_t dCSWTag;
    uint32_t dCSWDataResidue;
    uint8_t bCSWStatus;
} USBBOT_CSW;
#pragma pack(pop)

static void hb_set_error(char *err_buf, size_t err_buf_len, const char *msg) {
    if (err_buf == NULL || err_buf_len == 0) {
        return;
    }
    snprintf(err_buf, err_buf_len, "%s", msg);
}

static void hb_log(int verbose, const char *fmt, ...) {
    if (!verbose) {
        return;
    }
    va_list args;
    va_start(args, fmt);
    vfprintf(stderr, fmt, args);
    va_end(args);
}

static void hb_checksum_cdb(uint8_t cdb[16]) {
    uint8_t sum = 0;
    cdb[1] = 0;
    for (int i = 0; i < 16; i++) {
        sum = (uint8_t)(sum + cdb[i]);
    }
    cdb[1] = (uint8_t)(-sum);
}

static void hb_build_switch_cdb(uint8_t cdb[16]) {
    memset(cdb, 0, 16);
    cdb[0] = 0xF2;
    cdb[2] = 0x07;
    cdb[3] = 0x80;
    hb_checksum_cdb(cdb);
}

static CFMutableDictionaryRef hb_iface_matching(void) {
    CFMutableDictionaryRef matching = IOServiceMatching(kIOUSBHostInterfaceClassName);
    CFMutableDictionaryRef props = CFDictionaryCreateMutable(
        kCFAllocatorDefault,
        0,
        &kCFTypeDictionaryKeyCallBacks,
        &kCFTypeDictionaryValueCallBacks
    );
    int vendor = kVendorID;
    int product = kProductID;
    int iface = kInterfaceNumber;
    CFNumberRef nv = CFNumberCreate(kCFAllocatorDefault, kCFNumberSInt32Type, &vendor);
    CFNumberRef np = CFNumberCreate(kCFAllocatorDefault, kCFNumberSInt32Type, &product);
    CFNumberRef nn = CFNumberCreate(kCFAllocatorDefault, kCFNumberSInt32Type, &iface);
    CFDictionarySetValue(props, CFSTR(kUSBHostMatchingPropertyVendorID), nv);
    CFDictionarySetValue(props, CFSTR(kUSBHostMatchingPropertyProductID), np);
    CFDictionarySetValue(props, CFSTR(kUSBHostMatchingPropertyInterfaceNumber), nn);
    CFDictionarySetValue(matching, CFSTR(kIOPropertyMatchKey), props);
    CFRelease(props);
    CFRelease(nv);
    CFRelease(np);
    CFRelease(nn);
    return matching;
}

static CFMutableDictionaryRef hb_device_matching(void) {
    CFMutableDictionaryRef matching = IOServiceMatching(kIOUSBHostDeviceClassName);
    CFMutableDictionaryRef props = CFDictionaryCreateMutable(
        kCFAllocatorDefault,
        0,
        &kCFTypeDictionaryKeyCallBacks,
        &kCFTypeDictionaryValueCallBacks
    );
    int vendor = kVendorID;
    int product = kProductID;
    CFNumberRef nv = CFNumberCreate(kCFAllocatorDefault, kCFNumberSInt32Type, &vendor);
    CFNumberRef np = CFNumberCreate(kCFAllocatorDefault, kCFNumberSInt32Type, &product);
    CFDictionarySetValue(props, CFSTR(kUSBHostMatchingPropertyVendorID), nv);
    CFDictionarySetValue(props, CFSTR(kUSBHostMatchingPropertyProductID), np);
    CFDictionarySetValue(matching, CFSTR(kIOPropertyMatchKey), props);
    CFRelease(props);
    CFRelease(nv);
    CFRelease(np);
    return matching;
}

/*
 * When macOS has claimed the mass-storage interface, ask the driver to release
 * and reset the USB device so we can race --wait on the re-enumerated iface.
 */
static void hb_reset_bridge_device(int verbose) {
    io_iterator_t iterator = IO_OBJECT_NULL;
    kern_return_t kr = IOServiceGetMatchingServices(
        kIOMainPortDefault,
        hb_device_matching(),
        &iterator
    );
    if (kr != KERN_SUCCESS) {
        return;
    }

    io_service_t service;
    while ((service = IOIteratorNext(iterator)) != 0) {
        NSError *error = nil;
        IOUSBHostDevice *device = [[IOUSBHostDevice alloc]
            initWithIOService:service
                      options:IOUSBHostObjectInitOptionsDeviceSeize
                        queue:nil
                        error:&error
              interestHandler:nil];
        if (device == nil) {
            hb_log(verbose, "DeviceSeize open failed: %s\n",
                   error.localizedDescription.UTF8String ?: "unknown");
            IOObjectRelease(service);
            continue;
        }

        error = nil;
        BOOL reset_ok = [device resetWithError:&error];
        hb_log(
            verbose,
            "USB device reset %s%s%s\n",
            reset_ok ? "ok" : "failed",
            reset_ok ? "" : ": ",
            reset_ok ? "" : (error.localizedDescription.UTF8String ?: "unknown")
        );
        [device destroy];
        IOObjectRelease(service);
        break;
    }
    IOObjectRelease(iterator);
}

static int hb_iface_is_unowned(io_service_t service) {
    CFTypeRef owner = IORegistryEntryCreateCFProperty(
        service,
        CFSTR("UsbExclusiveOwner"),
        kCFAllocatorDefault,
        0
    );
    if (owner == NULL) {
        return 1;
    }
    CFRelease(owner);
    return 0;
}

/*
 * Bridge link role (05E3:0627 stays enumerated on BOTH USB-C hosts for
 * PD / control — presence alone does NOT mean peripherals are here):
 *   0  no bridge
 *   1  bridge claimed by macOS
 *   2  bridge unclaimed
 */
static int hb_probe_bridge(int verbose) {
    io_iterator_t iterator = IO_OBJECT_NULL;
    kern_return_t kr = IOServiceGetMatchingServices(
        kIOMainPortDefault,
        hb_iface_matching(),
        &iterator
    );
    if (kr != KERN_SUCCESS) {
        return 0;
    }

    int role = 0;
    io_service_t service;
    while ((service = IOIteratorNext(iterator)) != 0) {
        if (hb_iface_is_unowned(service)) {
            role = 2;
            hb_log(verbose, "Bridge 05E3:0627 iface 0 present (unclaimed)\n");
        } else {
            if (role == 0) {
                role = 1;
            }
            hb_log(verbose, "Bridge 05E3:0627 iface 0 present (claimed)\n");
        }
        IOObjectRelease(service);
    }
    IOObjectRelease(iterator);
    return role;
}

static int hb_bridge_still_present(void) {
    return hb_probe_bridge(0) != 0;
}

static int hb_cfnumber_int(CFTypeRef value, int *out) {
    if (value == NULL || CFGetTypeID(value) != CFNumberGetTypeID()) {
        return 0;
    }
    return CFNumberGetValue((CFNumberRef)value, kCFNumberIntType, out) ? 1 : 0;
}

/*
 * True when a real USB keyboard/mouse is attached to this Mac — excluding
 * Apple internals, Karabiner virtual devices, and the Genesys bridge's own
 * HID interface (which stays up on both hosts).
 */
static int hb_kvm_peripherals_present(int verbose) {
    io_iterator_t iterator = IO_OBJECT_NULL;
    kern_return_t kr = IOServiceGetMatchingServices(
        kIOMainPortDefault,
        IOServiceMatching("IOHIDDevice"),
        &iterator
    );
    if (kr != KERN_SUCCESS) {
        return 0;
    }

    int found = 0;
    io_service_t service;
    while ((service = IOIteratorNext(iterator)) != 0) {
        CFTypeRef page_ref = IORegistryEntryCreateCFProperty(
            service, CFSTR("PrimaryUsagePage"), kCFAllocatorDefault, 0
        );
        CFTypeRef usage_ref = IORegistryEntryCreateCFProperty(
            service, CFSTR("PrimaryUsage"), kCFAllocatorDefault, 0
        );
        int page = -1;
        int usage = -1;
        int ok_page = hb_cfnumber_int(page_ref, &page);
        int ok_usage = hb_cfnumber_int(usage_ref, &usage);
        if (page_ref) {
            CFRelease(page_ref);
        }
        if (usage_ref) {
            CFRelease(usage_ref);
        }
        /* Generic Desktop: mouse=2, keyboard=6 */
        if (!ok_page || !ok_usage || page != 1 || (usage != 2 && usage != 6)) {
            IOObjectRelease(service);
            continue;
        }

        CFTypeRef vend_ref = IORegistryEntryCreateCFProperty(
            service, CFSTR("VendorID"), kCFAllocatorDefault, 0
        );
        CFTypeRef prod_ref = IORegistryEntryCreateCFProperty(
            service, CFSTR("ProductID"), kCFAllocatorDefault, 0
        );
        int vendor = -1;
        int product = -1;
        hb_cfnumber_int(vend_ref, &vendor);
        hb_cfnumber_int(prod_ref, &product);
        if (vend_ref) {
            CFRelease(vend_ref);
        }
        if (prod_ref) {
            CFRelease(prod_ref);
        }

        /* Genesys host-bridge HID stays on both Macs — ignore it. */
        if (vendor == kVendorID && product == kProductID) {
            IOObjectRelease(service);
            continue;
        }

        CFStringRef name_ref = IORegistryEntryCreateCFProperty(
            service, CFSTR("Product"), kCFAllocatorDefault, 0
        );
        char name[128] = {0};
        if (name_ref && CFGetTypeID(name_ref) == CFStringGetTypeID()) {
            CFStringGetCString(name_ref, name, sizeof(name), kCFStringEncodingUTF8);
        }
        if (name_ref) {
            CFRelease(name_ref);
        }

        if (strstr(name, "Apple Internal") != NULL ||
            strstr(name, "Karabiner") != NULL) {
            IOObjectRelease(service);
            continue;
        }

        hb_log(
            verbose,
            "KVM peripheral HID: %s vid=%04X pid=%04X usage=%d\n",
            name[0] ? name : "(unnamed)",
            vendor & 0xFFFF,
            product & 0xFFFF,
            usage
        );
        found = 1;
        IOObjectRelease(service);
        break;
    }
    IOObjectRelease(iterator);
    return found;
}

int HBStatus(int verbose, char *err_buf, size_t err_buf_len) {
    @autoreleasepool {
        int bridge = hb_probe_bridge(verbose);
        int peripherals = hb_kvm_peripherals_present(verbose);

        if (peripherals) {
            if (bridge == 2) {
                hb_set_error(
                    err_buf,
                    err_buf_len,
                    "active — keyboard/mouse on this Mac; bridge ready"
                );
            } else if (bridge == 1) {
                hb_set_error(
                    err_buf,
                    err_buf_len,
                    "active — keyboard/mouse on this Mac; bridge claimed"
                );
            } else {
                hb_set_error(
                    err_buf,
                    err_buf_len,
                    "active — keyboard/mouse on this Mac; bridge absent"
                );
            }
            return HB_OK;
        }

        if (bridge != 0) {
            hb_set_error(
                err_buf,
                err_buf_len,
                "standby — dock link present, keyboard/mouse on the other host"
            );
            return HB_NOT_FOUND;
        }

        hb_set_error(
            err_buf,
            err_buf_len,
            "inactive — KVM dock not detected on this Mac"
        );
        return HB_NOT_FOUND;
    }
}

static int hb_bot_switch_on_service(
    io_service_t service,
    int dry_run,
    int verbose,
    char *err_buf,
    size_t err_buf_len
) {
    NSError *error = nil;
    IOUSBHostInterface *iface = [[IOUSBHostInterface alloc]
        initWithIOService:service
                  options:IOUSBHostObjectInitOptionsNone
                    queue:nil
                    error:&error
          interestHandler:nil];
    if (iface == nil) {
        hb_log(verbose, "IOUSBHostInterface init failed: %s — trying DeviceSeize\n",
               error.localizedDescription.UTF8String ?: "unknown");
        error = nil;
        iface = [[IOUSBHostInterface alloc]
            initWithIOService:service
                      options:IOUSBHostObjectInitOptionsDeviceSeize
                        queue:nil
                        error:&error
              interestHandler:nil];
    }
    if (iface == nil) {
        hb_log(verbose, "IOUSBHostInterface DeviceSeize failed: %s\n",
               error.localizedDescription.UTF8String ?: "unknown");
        return HB_EXCLUSIVE;
    }

    [iface setIdleTimeout:0 error:nil];

    const IOUSBConfigurationDescriptor *cdesc = iface.configurationDescriptor;
    const IOUSBInterfaceDescriptor *idesc = iface.interfaceDescriptor;
    if (idesc == NULL ||
        idesc->bInterfaceClass != 8 ||
        idesc->bInterfaceProtocol != 0x50) {
        hb_log(verbose, "Interface is not Mass Storage BOT\n");
        [iface destroy];
        return HB_NOT_FOUND;
    }

    const IOUSBDescriptorHeader *cur = NULL;
    uint8_t in_addr = 0;
    uint8_t out_addr = 0;
    while ((cur = (const IOUSBDescriptorHeader *)IOUSBGetNextEndpointDescriptor(
                cdesc, idesc, cur)) != NULL) {
        const IOUSBEndpointDescriptor *ep = (const IOUSBEndpointDescriptor *)cur;
        if ((ep->bmAttributes & 0x3) != 2) {
            continue;
        }
        if (ep->bEndpointAddress & 0x80) {
            in_addr = ep->bEndpointAddress;
        } else {
            out_addr = ep->bEndpointAddress;
        }
    }

    if (in_addr == 0 || out_addr == 0) {
        hb_log(verbose, "Missing bulk endpoints\n");
        [iface destroy];
        return HB_INTERNAL;
    }

    hb_log(verbose, "BOT endpoints in=0x%02x out=0x%02x\n", in_addr, out_addr);

    NSError *pipe_error = nil;
    IOUSBHostPipe *in_pipe = [iface copyPipeWithAddress:in_addr error:&pipe_error];
    IOUSBHostPipe *out_pipe = [iface copyPipeWithAddress:out_addr error:&pipe_error];
    if (in_pipe == nil || out_pipe == nil) {
        hb_log(verbose, "copyPipe failed: %s\n",
               pipe_error.localizedDescription.UTF8String ?: "unknown");
        [iface destroy];
        return HB_INTERNAL;
    }

    if (dry_run) {
        [iface destroy];
        hb_set_error(err_buf, err_buf_len, "device found (dry-run)");
        return HB_OK;
    }

    /*
     * Prefer clearStall + CBW first. MSC bulk-only reset talks to the mass
     * storage class and tends to trigger macOS "Removable Volumes" TCC when
     * launched from Stream Deck — only use it if the first CBW fails.
     */
    [out_pipe clearStallWithError:nil];
    [in_pipe clearStallWithError:nil];

    uint8_t cdb[16];
    hb_build_switch_cdb(cdb);
    hb_log(
        verbose,
        "Sending SwitchUFP via USB BOT: "
        "%02X %02X %02X %02X %02X %02X %02X %02X "
        "%02X %02X %02X %02X %02X %02X %02X %02X\n",
        cdb[0], cdb[1], cdb[2], cdb[3], cdb[4], cdb[5], cdb[6], cdb[7],
        cdb[8], cdb[9], cdb[10], cdb[11], cdb[12], cdb[13], cdb[14], cdb[15]
    );

    USBBOT_CBW cbw;
    memset(&cbw, 0, sizeof(cbw));
    cbw.dCBWSignature = 0x43425355;
    cbw.dCBWTag = 1;
    cbw.dCBWDataTransferLength = 0;
    cbw.bmCBWFlags = 0x00;
    cbw.bCBWLUN = 0;
    cbw.bCBWCBLength = 16;
    memcpy(cbw.CBWCB, cdb, 16);

    /* Plain NSMutableData matches the probe that successfully switched hosts. */
    NSMutableData *cbw_data = [NSMutableData dataWithBytes:&cbw length:sizeof(cbw)];
    NSUInteger transferred = 0;
    NSError *io_error = nil;
    BOOL ok = NO;
    for (int attempt = 0; attempt < 3; attempt++) {
        transferred = 0;
        io_error = nil;
        ok = [out_pipe sendIORequestWithData:cbw_data
                           bytesTransferred:&transferred
                          completionTimeout:5.0
                                      error:&io_error];
        if (ok) {
            break;
        }
        hb_log(
            verbose,
            "BOT CBW write attempt %d failed: %s\n",
            attempt + 1,
            io_error.localizedDescription.UTF8String ?: "unknown"
        );
        if (attempt == 0) {
            IOUSBDeviceRequest reset = {
                .bmRequestType = IOUSBHostDeviceRequestType(
                    kIOUSBDeviceRequestDirectionValueOut,
                    kIOUSBDeviceRequestTypeValueClass,
                    kIOUSBDeviceRequestRecipientValueInterface
                ),
                .bRequest = 0xFF,
                .wValue = 0,
                .wIndex = idesc->bInterfaceNumber,
                .wLength = 0
            };
            NSError *reset_error = nil;
            BOOL reset_ok = [iface sendDeviceRequest:reset error:&reset_error];
            hb_log(
                verbose,
                "MSC reset after CBW fail %s%s%s\n",
                reset_ok ? "ok" : "failed",
                reset_ok ? "" : ": ",
                reset_ok ? "" : (reset_error.localizedDescription.UTF8String ?: "unknown")
            );
        }
        [out_pipe clearStallWithError:nil];
        [in_pipe clearStallWithError:nil];
        usleep(50000);
    }

    if (!ok) {
        [iface destroy];
        /*
         * If the bridge vanished mid-write, the switch already happened
         * (common right after a successful first SwitchUFP).
         */
        usleep(100000);
        if (!hb_bridge_still_present()) {
            hb_log(verbose, "Bridge gone after CBW failure — treating as switched\n");
            hb_set_error(err_buf, err_buf_len, "switched");
            return HB_OK;
        }
        hb_set_error(err_buf, err_buf_len, "USB BOT SwitchUFP write failed");
        return HB_SCSI_FAIL;
    }

    NSMutableData *csw_data = [NSMutableData dataWithLength:sizeof(USBBOT_CSW)];
    transferred = 0;
    io_error = nil;
    BOOL csw_ok = [in_pipe sendIORequestWithData:csw_data
                               bytesTransferred:&transferred
                              completionTimeout:2.0
                                          error:&io_error];
    [iface destroy];

    if (!csw_ok) {
        /*
         * After a successful host switch the USB path often drops before CSW.
         * A completed CBW with a missing CSW is the normal success signal.
         */
        hb_log(verbose, "CSW missing after CBW (switched): %s\n",
               io_error.localizedDescription.UTF8String ?: "unknown");
        hb_set_error(err_buf, err_buf_len, "switched");
        return HB_OK;
    }

    USBBOT_CSW *csw = (USBBOT_CSW *)csw_data.bytes;
    hb_log(verbose, "CSW status=%u residue=%u\n", csw->bCSWStatus, csw->dCSWDataResidue);
    if (csw->bCSWStatus == 0) {
        hb_set_error(err_buf, err_buf_len, "switched");
        return HB_OK;
    }

    /* Non-zero CSW can still mean the dock tore down USB as it switched. */
    usleep(150000);
    if (!hb_bridge_still_present()) {
        hb_log(verbose, "Bridge gone after CSW status=%u — treating as switched\n",
               csw->bCSWStatus);
        hb_set_error(err_buf, err_buf_len, "switched");
        return HB_OK;
    }

    hb_set_error(err_buf, err_buf_len, "USB BOT SwitchUFP reported failure");
    return HB_SCSI_FAIL;
}

static int hb_try_existing(int dry_run, int verbose, char *err_buf, size_t err_buf_len) {
    io_iterator_t iterator = IO_OBJECT_NULL;
    kern_return_t kr = IOServiceGetMatchingServices(
        kIOMainPortDefault,
        hb_iface_matching(),
        &iterator
    );
    if (kr != KERN_SUCCESS) {
        return HB_NOT_FOUND;
    }

    hb_log(verbose, "Scanning USB 05E3:0627 interface 0\n");
    int saw_owned = 0;
    io_service_t service;
    while ((service = IOIteratorNext(iterator)) != 0) {
        if (!hb_iface_is_unowned(service)) {
            saw_owned = 1;
            hb_log(verbose, "Interface is claimed by a kernel driver\n");
            IOObjectRelease(service);
            continue;
        }

        int rc = hb_bot_switch_on_service(service, dry_run, verbose, err_buf, err_buf_len);
        IOObjectRelease(service);
        IOObjectRelease(iterator);
        return rc;
    }
    IOObjectRelease(iterator);

    if (saw_owned) {
        hb_set_error(
            err_buf,
            err_buf_len,
            "active (claimed) — KVM mass-storage interface is held by macOS. "
            "Unplug/replug this Mac's USB-C host cable and run: kvm-switch --wait"
        );
        return HB_EXCLUSIVE;
    }
    hb_set_error(
        err_buf,
        err_buf_len,
        "inactive — this Mac is not the active KVM host "
        "(Genesys 05E3:0627 absent)"
    );
    return HB_NOT_FOUND;
}

typedef struct {
    int dry_run;
    int verbose;
    char *err_buf;
    size_t err_buf_len;
    int result;
    int done;
} HBWaitContext;

static void hb_wait_callback(void *refcon, io_iterator_t iterator) {
    HBWaitContext *ctx = (HBWaitContext *)refcon;
    io_service_t service;
    while ((service = IOIteratorNext(iterator)) != 0) {
        if (ctx->done) {
            IOObjectRelease(service);
            continue;
        }
        if (!hb_iface_is_unowned(service)) {
            hb_log(ctx->verbose, "Ignoring claimed interface appearance\n");
            IOObjectRelease(service);
            continue;
        }

        /* Tiny yield so the service finishes registering. */
        usleep(5000);
        if (!hb_iface_is_unowned(service)) {
            IOObjectRelease(service);
            continue;
        }

        hb_log(ctx->verbose, "Unclaimed KVM interface appeared\n");
        ctx->result = hb_bot_switch_on_service(
            service,
            ctx->dry_run,
            ctx->verbose,
            ctx->err_buf,
            ctx->err_buf_len
        );
        ctx->done = 1;
        IOObjectRelease(service);
    }
}

static int hb_wait_for_attach(
    int dry_run,
    int verbose,
    char *err_buf,
    size_t err_buf_len,
    int timeout_sec
) {
    HBWaitContext ctx = {
        .dry_run = dry_run,
        .verbose = verbose,
        .err_buf = err_buf,
        .err_buf_len = err_buf_len,
        .result = HB_NOT_FOUND,
        .done = 0
    };

    IONotificationPortRef notify = IONotificationPortCreate(kIOMainPortDefault);
    CFRunLoopSourceRef source = IONotificationPortGetRunLoopSource(notify);
    CFRunLoopAddSource(CFRunLoopGetCurrent(), source, kCFRunLoopDefaultMode);

    io_iterator_t iterator = IO_OBJECT_NULL;
    kern_return_t kr = IOServiceAddMatchingNotification(
        notify,
        kIOFirstMatchNotification,
        hb_iface_matching(),
        hb_wait_callback,
        &ctx,
        &iterator
    );
    if (kr != KERN_SUCCESS) {
        IONotificationPortDestroy(notify);
        hb_set_error(err_buf, err_buf_len, "Failed to register USB attach notification");
        return HB_INTERNAL;
    }

    hb_log(
        verbose,
        "Waiting up to %ds for unclaimed 05E3:0627 interface 0. "
        "Unplug/replug this Mac's USB-C host cable now.\n",
        timeout_sec
    );

    /* Drain already-present devices too (in case one is currently unclaimed). */
    hb_wait_callback(&ctx, iterator);

    CFAbsoluteTime deadline = CFAbsoluteTimeGetCurrent() + timeout_sec;
    while (!ctx.done && CFAbsoluteTimeGetCurrent() < deadline) {
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.05, true);
    }

    IONotificationPortDestroy(notify);

    if (!ctx.done) {
        hb_set_error(
            err_buf,
            err_buf_len,
            "Timed out waiting for unclaimed KVM interface"
        );
        return HB_NOT_FOUND;
    }
    return ctx.result;
}

int HBFindAndSwitch(int dry_run, int verbose, char *err_buf, size_t err_buf_len) {
    @autoreleasepool {
        int rc = hb_try_existing(dry_run, verbose, err_buf, err_buf_len);
        if (rc != HB_NOT_FOUND && rc != HB_EXCLUSIVE) {
            return rc;
        }

        /*
         * Default path also waits briefly: a short wait covers the common
         * "I just replugged" case without requiring --wait.
         */
        if (rc == HB_EXCLUSIVE) {
            return rc;
        }

        hb_set_error(
            err_buf,
            err_buf_len,
            "inactive — this Mac is not the active KVM host "
            "(Genesys 05E3:0627 absent)"
        );
        return HB_NOT_FOUND;
    }
}

int HBWaitAndSwitch(
    int dry_run,
    int verbose,
    char *err_buf,
    size_t err_buf_len,
    int timeout_sec
) {
    @autoreleasepool {
        int rc = hb_try_existing(dry_run, verbose, err_buf, err_buf_len);
        if (rc == HB_OK || rc == HB_SCSI_FAIL || rc == HB_INTERNAL) {
            return rc;
        }

        /*
         * After switching back, macOS often re-claims iface 0. Reset the USB
         * device so --wait can catch the unclaimed re-enumeration without a
         * physical cable unplug.
         */
        if (rc == HB_EXCLUSIVE) {
            hb_log(verbose, "Bridge claimed — resetting USB device to reclaim\n");
            hb_reset_bridge_device(verbose);
            usleep(150000);
            rc = hb_try_existing(dry_run, verbose, err_buf, err_buf_len);
            if (rc == HB_OK || rc == HB_SCSI_FAIL || rc == HB_INTERNAL) {
                return rc;
            }
        }

        return hb_wait_for_attach(dry_run, verbose, err_buf, err_buf_len, timeout_sec);
    }
}
