// Derived from the user's tested NintendoNativeInputTest.c. Shared HID only.
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/hid/IOHIDLib.h>
#include <IOKit/hid/IOHIDKeys.h>
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <inttypes.h>

typedef struct Context {
    IOHIDDeviceRef device;
    uint64_t registry;
    uint8_t *buffer;
    CFIndex capacity;
    struct Context *next;
} Context;
static Context *devices, *retired;

static void report(void *opaque, IOReturn result, void *sender, IOHIDReportType type,
                   uint32_t reportID, uint8_t *bytes, CFIndex length) {
    (void)sender; (void)type;
    Context *d = opaque;
    if (result != kIOReturnSuccess || length != 64 || reportID != 9 || bytes[0] != 9) return;
    printf("{\"kind\":\"report\",\"device\":\"%" PRIu64 "\",\"hex\":\"", d->registry);
    for (CFIndex i=0; i<length; ++i) printf("%02x", bytes[i]);
    puts("\"}");
}
static void matched(void *opaque, IOReturn result, void *sender, IOHIDDeviceRef device) {
    (void)opaque; (void)sender;
    if (result != kIOReturnSuccess) return;
    for (Context *p=devices;p;p=p->next) if (p->device==device) return;
    CFTypeRef transport=IOHIDDeviceGetProperty(device,CFSTR(kIOHIDTransportKey));
    if (!transport || !CFEqual(transport,CFSTR("USB"))) return;
    CFIndex size=0;
    CFTypeRef v=IOHIDDeviceGetProperty(device,CFSTR(kIOHIDMaxInputReportSizeKey));
    if (!v || CFGetTypeID(v)!=CFNumberGetTypeID() || !CFNumberGetValue(v,kCFNumberCFIndexType,&size) || size!=64) return;
    Context *d=calloc(1,sizeof *d);
    if (!d) return;
    d->capacity=512; d->buffer=calloc((size_t)d->capacity,1);
    if (!d->buffer) {free(d);return;}
    d->device=(IOHIDDeviceRef)CFRetain(device);
    IOReturn registryResult=IORegistryEntryGetRegistryEntryID(IOHIDDeviceGetService(device),&d->registry);
    IOReturn deviceResult=registryResult==KERN_SUCCESS?IOHIDDeviceOpen(device,0):registryResult;
    if (deviceResult!=kIOReturnSuccess) {
        fprintf(stderr,"HID device open failed: 0x%08x\n",(unsigned int)deviceResult);
        printf("{\"kind\":\"openFailed\",\"device\":\"%" PRIu64 "\"}\n",d->registry);
        CFRelease(d->device);free(d->buffer);free(d);return;
    }
    d->next=devices;devices=d;
    printf("{\"kind\":\"connected\",\"device\":\"%" PRIu64 "\"}\n",d->registry);
    IOHIDDeviceRegisterInputReportCallback(device,d->buffer,d->capacity,report,d);
}
static void removed(void *opaque, IOReturn result, void *sender, IOHIDDeviceRef device) {
    (void)opaque;(void)result;(void)sender;
    Context **link=&devices;
    while (*link && (*link)->device!=device) link=&(*link)->next;
    if (!*link) return;
    Context *d=*link;*link=d->next;
    IOHIDDeviceRegisterInputReportCallback(d->device,d->buffer,d->capacity,NULL,NULL);
    IOHIDDeviceClose(d->device,0);
    printf("{\"kind\":\"disconnected\",\"device\":\"%" PRIu64 "\"}\n",d->registry);
    /* Keep callback storage alive until manager is unscheduled at exit. */
    d->next=retired;retired=d;
}
int main(void) {
    setvbuf(stdout,NULL,_IOLBF,0);
    IOHIDManagerRef m=IOHIDManagerCreate(kCFAllocatorDefault,0);
    if (!m) { fputs("HID manager creation failed\n",stderr); return 1; }
    int vid=0x057e,pid=0x2069;
    CFNumberRef a=CFNumberCreate(NULL,kCFNumberIntType,&vid),b=CFNumberCreate(NULL,kCFNumberIntType,&pid);
    const void *keys[]={CFSTR(kIOHIDVendorIDKey),CFSTR(kIOHIDProductIDKey)},*vals[]={a,b};
    CFDictionaryRef match=CFDictionaryCreate(NULL,keys,vals,2,&kCFTypeDictionaryKeyCallBacks,&kCFTypeDictionaryValueCallBacks);
    IOHIDManagerSetDeviceMatching(m,match);CFRelease(match);CFRelease(a);CFRelease(b);
    IOHIDManagerRegisterDeviceMatchingCallback(m,matched,NULL);
    IOHIDManagerRegisterDeviceRemovalCallback(m,removed,NULL);
    IOHIDManagerScheduleWithRunLoop(m,CFRunLoopGetCurrent(),kCFRunLoopDefaultMode);
    IOReturn openResult=IOHIDManagerOpen(m,0);
    if (openResult!=kIOReturnSuccess) {
        fprintf(stderr,"HID manager open failed: 0x%08x\n",(unsigned int)openResult);
        IOHIDManagerUnscheduleFromRunLoop(m,CFRunLoopGetCurrent(),kCFRunLoopDefaultMode);
        CFRelease(m);return 2;
    }
    puts("{\"kind\":\"ready\"}");
    CFRunLoopRun();
    IOHIDManagerUnscheduleFromRunLoop(m,CFRunLoopGetCurrent(),kCFRunLoopDefaultMode);
    while(devices) removed(NULL,0,NULL,devices->device);
    IOHIDManagerClose(m,0);CFRelease(m);
    while(retired) { Context *d=retired;retired=d->next;CFRelease(d->device);free(d->buffer);free(d); }
    return 0;
}
