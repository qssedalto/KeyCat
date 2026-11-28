// Native interface-1 inspection and optional ONE known transient HID activation.
// Never opens/captures interface 0 or the device, configures, resets, changes
// alternate settings, detaches a driver, or issues SPI/firmware commands.
#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#import <IOUSBHost/IOUSBHost.h>
#include <stdio.h>
#include <string.h>

static void dump(const uint8_t *p, NSUInteger n) {
    for (NSUInteger i=0;i<n;++i) printf("%02x%s",p[i],i+1==n?"":" ");
    putchar('\n');
}
static void errorLog(const char *what, NSError *error) {
    printf("%s domain=%s code=0x%08x description=%s\n",what,
           error.domain.UTF8String,(unsigned)error.code,error.localizedDescription.UTF8String);
}
int main(int argc, const char **argv) {
    @autoreleasepool {
        setvbuf(stdout,NULL,_IOLBF,0);
        BOOL activate = argc==2 && strcmp(argv[1],"--activate-hid-once")==0;
        if (argc>1 && !activate) return 2;
        NSDictionary *match = CFBridgingRelease([IOUSBHostInterface
            createMatchingDictionaryWithVendorID:@0x057e productID:@0x2069
            bcdDevice:nil interfaceNumber:@1 configurationValue:@1
            interfaceClass:@255 interfaceSubclass:nil interfaceProtocol:nil
            speed:nil productIDArray:nil]);
        io_iterator_t iterator=0;
        kern_return_t kr=IOServiceGetMatchingServices(kIOMainPortDefault,
                           (__bridge_retained CFDictionaryRef)match,&iterator);
        if (kr!=KERN_SUCCESS) {printf("MATCH_ERROR 0x%08x\n",kr);return 3;}
        io_service_t service=IOIteratorNext(iterator);
        io_service_t extra=IOIteratorNext(iterator);
        IOObjectRelease(iterator);
        if (!service || extra) {puts("Expected exactly one matching interface 1; no action."); if(service)IOObjectRelease(service);if(extra)IOObjectRelease(extra);return 4;}
        CFMutableDictionaryRef raw=NULL;
        IORegistryEntryCreateCFProperties(service,&raw,NULL,0);
        NSDictionary *properties=CFBridgingRelease(raw);
        uint64_t registryID=0;IORegistryEntryGetRegistryEntryID(service,&registryID);
        printf("INTERFACE registry=%llu properties=%s\n",registryID,properties.description.UTF8String);
        if ([properties[@"idVendor"] intValue]!=0x057e ||
            [properties[@"idProduct"] intValue]!=0x2069 ||
            [properties[@"bInterfaceNumber"] intValue]!=1 ||
            [properties[@"bInterfaceClass"] intValue]!=255 ||
            [properties[@"bAlternateSetting"] intValue]!=0 ||
            [properties[@"bConfigurationValue"] intValue]!=1 || properties[@"UsbExclusiveOwner"]) {
            puts("Interface guard failed or existing exclusive owner; no open/write.");
            IOObjectRelease(service);return 5;
        }
        NSError *error=nil;
        IOUSBHostInterface *interface=[[IOUSBHostInterface alloc]
            initWithIOService:service options:IOUSBHostObjectInitOptionsNone
            queue:nil error:&error interestHandler:nil];
        IOObjectRelease(service);
        if (!interface) {errorLog("INTERFACE_OPEN_FAILED",error);return 6;}
        puts("INTERFACE_OPEN_OK options=NONE interface=1 only");
        const IOUSBInterfaceDescriptor *desc=interface.interfaceDescriptor;
        if (!desc || desc->bInterfaceNumber!=1 || desc->bInterfaceClass!=255 || desc->bAlternateSetting!=0) {
            puts("Runtime interface descriptor guard failed.");[interface destroy];return 7;
        }
        const uint8_t *config=(const uint8_t *)interface.configurationDescriptor;
        if (!config || config[0]<9 || config[1]!=2) {[interface destroy];return 8;}
        NSUInteger size=config[2]|(config[3]<<8);
        if (size<9 || size>65535 || config[5]!=1) {[interface destroy];return 8;}
        printf("CONFIG_DESCRIPTOR bytes=%lu active_configuration=%u\n",(unsigned long)size,config[5]);dump(config,size);
        int current=-1,alternate=-1;unsigned in=0,out=0;
        for(NSUInteger pos=0;pos+2<=size;) {
            unsigned len=config[pos],type=config[pos+1];
            if(len<2 || pos+len>size){puts("Malformed descriptor; no write.");[interface destroy];return 8;}
            const uint8_t *d=config+pos;
            if(type==4 && len>=9){current=d[2];alternate=d[3];printf("IF number=%u alt=%u endpoints=%u class=0x%02x subclass=0x%02x protocol=0x%02x\n",d[2],d[3],d[4],d[5],d[6],d[7]);}
            if(type==5 && len>=7){
                printf("EP interface=%d alt=%d address=0x%02x type=%u max_packet=%u interval=%u\n",current,alternate,d[2],d[3]&3,d[4]|(d[5]<<8),d[6]);
                if(current==1 && alternate==0 && (d[3]&3)==2){if(d[2]&0x80)in=d[2];else out=d[2];}
            }
            pos+=len;
        }
        if(!in || !out){puts("No interface-1 bulk IN/OUT pair; no write.");[interface destroy];return 9;}
        IOUSBHostPipe *input=[interface copyPipeWithAddress:in error:&error];
        if(!input){errorLog("BULK_IN_PIPE_FAILED",error);[interface destroy];return 10;}
        IOUSBHostPipe *output=[interface copyPipeWithAddress:out error:&error];
        if(!output){errorLog("BULK_OUT_PIPE_FAILED",error);[interface destroy];return 10;}
        printf("PIPES_OK interface=1 bulk_IN=0x%02x bulk_OUT=0x%02x\n",in,out);
        int exitCode=0;
        if(activate){
            // Exactly PROCON2_INIT_SEQ[0] and procon2tool INIT_COMMAND_0x03.
            // No fallback sequence, automatic retry, or payload variation.
            const uint8_t activation[]={0x03,0x91,0x00,0x0d,0x00,0x08,0x00,0x00,0x01,0x00,0xff,0xff,0xff,0xff,0xff,0xff};
            NSMutableData *data=[NSMutableData dataWithBytes:activation length:sizeof(activation)];
            NSUInteger written=0;
            printf("ACTIVATION_WRITE_ONCE endpoint=0x%02x bytes=%lu\n",out,(unsigned long)data.length);dump(data.bytes,data.length);
            BOOL success=[output sendIORequestWithData:data bytesTransferred:&written completionTimeout:1 error:&error];
            printf("ACTIVATION_RESULT success=%d written=%lu\n",success,(unsigned long)written);
            if(!success || written!=sizeof(activation)){if(error)errorLog("WRITE_ERROR",error);exitCode=11;}
            else {
                [NSThread sleepForTimeInterval:0.01];
                NSMutableData *response=[NSMutableData dataWithLength:64];NSUInteger received=0;error=nil;
                BOOL read=[input sendIORequestWithData:response bytesTransferred:&received completionTimeout:0.3 error:&error];
                printf("BULK_RESPONSE success=%d bytes=%lu\n",read,(unsigned long)received);
                const uint8_t expected[]={0x03,0x01,0x00,0x0d,0x00,0xf8,0x00,0x00,0x01,0x00,0x00,0x00};
                if(read && received<=response.length)dump(response.bytes,received);
                else if(error)errorLog("RESPONSE_ERROR",error);
                if(!read || received!=sizeof(expected) || memcmp(response.bytes,expected,sizeof(expected))!=0) {
                    puts("RESPONSE_NOT_VERIFIED");exitCode=12;
                } else puts("RESPONSE_VERIFIED");
            }
        }else puts("INSPECT_ONLY: no USB transfers issued by this program.");
        [interface destroy];puts("INTERFACE1_CLOSED");return exitCode;
    }
}
