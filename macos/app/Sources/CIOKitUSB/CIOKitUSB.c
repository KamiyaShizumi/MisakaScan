#include "CIOKitUSB.h"
#include <stdlib.h>
#include <string.h>

#ifdef __APPLE__
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOCFPlugIn.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/usb/IOUSBLib.h>

struct MisakaUsbHandle {
    IOUSBDeviceInterface300 **dev;
    IOUSBInterfaceInterface300 **intf;
    uint8_t bulk_in_pipe;
    uint8_t bulk_out_pipe;
};

static void copy_cf_string_prop(io_service_t service, CFStringRef key, char *dst, size_t dst_len) {
    dst[0] = '\0';
    CFTypeRef ref = IORegistryEntryCreateCFProperty(service, key, kCFAllocatorDefault, 0);
    if (!ref) return;
    if (CFGetTypeID(ref) == CFStringGetTypeID()) {
        CFStringGetCString((CFStringRef)ref, dst, (CFIndex)dst_len, kCFStringEncodingUTF8);
    }
    CFRelease(ref);
}

static uint32_t get_cf_u32_prop(io_service_t service, CFStringRef key) {
    uint32_t val = 0;
    CFTypeRef ref = IORegistryEntryCreateCFProperty(service, key, kCFAllocatorDefault, 0);
    if (!ref) return 0;
    if (CFGetTypeID(ref) == CFNumberGetTypeID()) {
        CFNumberGetValue((CFNumberRef)ref, kCFNumberSInt32Type, &val);
    }
    CFRelease(ref);
    return val;
}

static void inspect_endpoints(io_service_t usb_dev, MisakaUsbDeviceInfo *info) {
    IOCFPlugInInterface **plugin = NULL;
    SInt32 score = 0;
    if (IOCreatePlugInInterfaceForService(usb_dev, kIOUSBDeviceUserClientTypeID, kIOCFPlugInInterfaceID, &plugin, &score) != kIOReturnSuccess || !plugin) {
        return;
    }
    IOUSBDeviceInterface300 **dev = NULL;
    (*plugin)->QueryInterface(plugin, CFUUIDGetUUIDBytes(kIOUSBDeviceInterfaceID300), (LPVOID *)&dev);
    (*plugin)->Release(plugin);
    if (!dev) return;
    /* Read cached configuration metadata only. No USBDeviceOpen, SetConfiguration or vendor IO. */
    UInt8 selected = 0;
    if ((*dev)->GetConfiguration(dev, &selected) == kIOReturnSuccess) {
        info->current_configuration_known = 1;
        info->current_configuration = selected;
    }
    IOUSBConfigurationDescriptorPtr desc = NULL;
    if ((*dev)->GetConfigurationDescriptorPtr(dev, 0, &desc) == kIOReturnSuccess && desc) {
        int total = USBToHostWord(desc->wTotalLength);
        const UInt8 *bytes = (const UInt8 *)desc;
        if (total >= 9 && total <= 4096 && bytes[0] >= 9 && bytes[1] == 2) {
            info->advertised_configuration = desc->bConfigurationValue;
            int vendorInterface = 0;
            for (int i = 0; i + 2 <= total;) {
                int length = bytes[i], type = bytes[i+1];
                if (length < 2 || length > total-i) break;
                if (type == 4) vendorInterface = length >= 9 && bytes[i+5] == 0xff;
                if (vendorInterface && type == 5 && length >= 7 && (bytes[i+3] & 3) == 2) {
                    UInt8 addr = bytes[i+2];
                    if ((addr & 0x80) && !info->advertised_bulk_in) info->advertised_bulk_in = addr;
                    if (!(addr & 0x80) && !info->advertised_bulk_out) info->advertised_bulk_out = addr;
                }
                i += length;
            }
        }
    }
    if (info->current_configuration_known && selected == 0) {
        (*dev)->Release(dev);
        return;  /* no published interface while the USB configuration is zero */
    }

    IOUSBFindInterfaceRequest req;
    req.bInterfaceClass = 0xFF; /* prefer vendor-specific scanner interface */
    req.bInterfaceSubClass = kIOUSBFindInterfaceDontCare;
    req.bInterfaceProtocol = kIOUSBFindInterfaceDontCare;
    req.bAlternateSetting = kIOUSBFindInterfaceDontCare;

    io_iterator_t it = 0;
    if ((*dev)->CreateInterfaceIterator(dev, &req, &it) == kIOReturnSuccess) {
        io_service_t intf_svc;
        while ((intf_svc = IOIteratorNext(it)) != 0) {
            IOCFPlugInInterface **ip = NULL;
            SInt32 iscore = 0;
            if (IOCreatePlugInInterfaceForService(intf_svc, kIOUSBInterfaceUserClientTypeID, kIOCFPlugInInterfaceID, &ip, &iscore) == kIOReturnSuccess && ip) {
                IOUSBInterfaceInterface300 **intf = NULL;
                (*ip)->QueryInterface(ip, CFUUIDGetUUIDBytes(kIOUSBInterfaceInterfaceID300), (LPVOID *)&intf);
                (*ip)->Release(ip);
                if (intf) {
                    UInt8 ic = 0, isc = 0, ipro = 0, ne = 0;
                    (*intf)->GetInterfaceClass(intf, &ic);
                    (*intf)->GetInterfaceSubClass(intf, &isc);
                    (*intf)->GetInterfaceProtocol(intf, &ipro);
                    (*intf)->GetNumEndpoints(intf, &ne);
                    info->interface_class = ic;
                    info->interface_subclass = isc;
                    info->interface_protocol = ipro;
                    /* Strictly non-seizing open during read-only enumeration. */
                    if ((*intf)->USBInterfaceOpen(intf) == kIOReturnSuccess) {
                        for (UInt8 p = 1; p <= ne && info->num_endpoints < 16; ++p) {
                            UInt8 dir = 0, num = 0, ttype = 0, interval = 0;
                            UInt16 mps = 0;
                            if ((*intf)->GetPipeProperties(intf, p, &dir, &num, &ttype, &mps, &interval) == kIOReturnSuccess) {
                                MisakaUsbEndpointInfo *ep = &info->endpoints[info->num_endpoints++];
                                ep->address = (UInt8)((dir ? 0x80 : 0x00) | (num & 0x0F));
                                ep->direction_in = dir ? 1 : 0;
                                ep->transfer_type = ttype;
                                ep->max_packet_size = mps;
                                ep->pipe_ref = p;
                            }
                        }
                        (*intf)->USBInterfaceClose(intf);
                    }
                    (*intf)->Release(intf);
                }
            }
            IOObjectRelease(intf_svc);
            if (info->num_endpoints > 0) break;
        }
        IOObjectRelease(it);
    }
    (*dev)->Release(dev);
}

int misaka_usb_enumerate(
    uint16_t vendor_id,
    uint16_t product_id,
    MisakaUsbDeviceInfo *out_devices,
    size_t max_devices,
    size_t *out_count
) {
    if (!out_count) return -1;
    *out_count = 0;

    CFMutableDictionaryRef matching = IOServiceMatching(kIOUSBDeviceClassName);
    if (!matching) return -2;

    SInt32 vid = (SInt32)vendor_id;
    SInt32 pid = (SInt32)product_id;
    CFNumberRef cf_vid = CFNumberCreate(kCFAllocatorDefault, kCFNumberSInt32Type, &vid);
    CFNumberRef cf_pid = CFNumberCreate(kCFAllocatorDefault, kCFNumberSInt32Type, &pid);
    if (!cf_vid || !cf_pid) {
        if (cf_vid) CFRelease(cf_vid);
        if (cf_pid) CFRelease(cf_pid);
        CFRelease(matching);
        return -3;
    }
    CFDictionarySetValue(matching, CFSTR(kUSBVendorID), cf_vid);
    CFDictionarySetValue(matching, CFSTR(kUSBProductID), cf_pid);
    CFRelease(cf_vid);
    CFRelease(cf_pid);

    io_iterator_t iterator = 0;
    kern_return_t kr = IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator);
    if (kr != kIOReturnSuccess) return (int)kr;

    io_service_t svc;
    while ((svc = IOIteratorNext(iterator)) != 0) {
        if (out_devices && *out_count < max_devices) {
            MisakaUsbDeviceInfo *info = &out_devices[*out_count];
            memset(info, 0, sizeof(*info));
            info->vendor_id = vendor_id;
            info->product_id = product_id;
            info->location_id = get_cf_u32_prop(svc, CFSTR(kUSBDevicePropertyLocationID));
            copy_cf_string_prop(svc, CFSTR(kUSBVendorString), info->manufacturer, sizeof(info->manufacturer));
            copy_cf_string_prop(svc, CFSTR(kUSBProductString), info->product, sizeof(info->product));
            copy_cf_string_prop(svc, CFSTR(kUSBSerialNumberString), info->serial, sizeof(info->serial));
            inspect_endpoints(svc, info);
        }
        (*out_count)++;
        IOObjectRelease(svc);
    }
    IOObjectRelease(iterator);
    return 0;
}

int misaka_usb_open(uint32_t location_id, MisakaUsbHandle **out_handle) {
    if (!out_handle) return -1;
    *out_handle = NULL;

    CFMutableDictionaryRef matching = IOServiceMatching(kIOUSBDeviceClassName);
    if (!matching) return -2;

    SInt32 vid = 0x04b8, pid = 0x013b;
    CFNumberRef v = CFNumberCreate(NULL, kCFNumberSInt32Type, &vid);
    CFNumberRef p = CFNumberCreate(NULL, kCFNumberSInt32Type, &pid);
    if (!v || !p) { if (v) CFRelease(v); if (p) CFRelease(p); CFRelease(matching); return kIOReturnNoMemory; }
    CFDictionarySetValue(matching, CFSTR(kUSBVendorID), v);
    CFDictionarySetValue(matching, CFSTR(kUSBProductID), p);
    CFRelease(v); CFRelease(p);
    io_iterator_t matches = 0;
    IOReturn matchRC = IOServiceGetMatchingServices(kIOMainPortDefault, matching, &matches);
    if (matchRC != kIOReturnSuccess) return (int)matchRC;
    io_service_t candidate, svc = IO_OBJECT_NULL;
    while ((candidate = IOIteratorNext(matches)) != IO_OBJECT_NULL) {
        if (get_cf_u32_prop(candidate, CFSTR(kUSBDevicePropertyLocationID)) == location_id) { svc = candidate; break; }
        IOObjectRelease(candidate);
    }
    IOObjectRelease(matches);
    if (!svc) return kIOReturnNoDevice;

    IOCFPlugInInterface **plugin = NULL;
    SInt32 score = 0;
    IOReturn ret = IOCreatePlugInInterfaceForService(svc, kIOUSBDeviceUserClientTypeID, kIOCFPlugInInterfaceID, &plugin, &score);
    IOObjectRelease(svc);
    if (ret != kIOReturnSuccess || !plugin) return (int)ret;

    IOUSBDeviceInterface300 **dev = NULL;
    (*plugin)->QueryInterface(plugin, CFUUIDGetUUIDBytes(kIOUSBDeviceInterfaceID300), (LPVOID *)&dev);
    (*plugin)->Release(plugin);
    if (!dev) return kIOReturnError;

    IOUSBFindInterfaceRequest req;
    req.bInterfaceClass = 0xFF; // vendor-specific scanner interface
    req.bInterfaceSubClass = kIOUSBFindInterfaceDontCare;
    req.bInterfaceProtocol = kIOUSBFindInterfaceDontCare;
    req.bAlternateSetting = kIOUSBFindInterfaceDontCare;

    io_iterator_t it = 0;
    ret = (*dev)->CreateInterfaceIterator(dev, &req, &it);
    if (ret != kIOReturnSuccess) {
        (*dev)->Release(dev);
        return (int)ret;
    }

    io_service_t intf_svc = IOIteratorNext(it);
    IOObjectRelease(it);
    if (!intf_svc) {
        (*dev)->Release(dev);
        return kIOReturnNotFound;
    }

    IOCFPlugInInterface **ip = NULL;
    SInt32 iscore = 0;
    ret = IOCreatePlugInInterfaceForService(intf_svc, kIOUSBInterfaceUserClientTypeID, kIOCFPlugInInterfaceID, &ip, &iscore);
    IOObjectRelease(intf_svc);
    if (ret != kIOReturnSuccess || !ip) {
        (*dev)->Release(dev);
        return (int)ret;
    }

    IOUSBInterfaceInterface300 **intf = NULL;
    (*ip)->QueryInterface(ip, CFUUIDGetUUIDBytes(kIOUSBInterfaceInterfaceID300), (LPVOID *)&intf);
    (*ip)->Release(ip);
    if (!intf) {
        (*dev)->Release(dev);
        return kIOReturnError;
    }

    ret = (*intf)->USBInterfaceOpen(intf);
    if (ret != kIOReturnSuccess) {
        (*intf)->Release(intf);
        (*dev)->Release(dev);
        return (int)ret;
    }

    UInt8 ne = 0;
    (*intf)->GetNumEndpoints(intf, &ne);
    uint8_t bulk_in = 0, bulk_out = 0;
    for (UInt8 p = 1; p <= ne; ++p) {
        UInt8 dir = 0, num = 0, ttype = 0, interval = 0;
        UInt16 mps = 0;
        if ((*intf)->GetPipeProperties(intf, p, &dir, &num, &ttype, &mps, &interval) == kIOReturnSuccess) {
            if (ttype == kUSBBulk) {
                if (dir == kUSBIn && bulk_in == 0) bulk_in = p;
                if (dir == kUSBOut && bulk_out == 0) bulk_out = p;
            }
        }
    }

    if (bulk_in == 0 || bulk_out == 0) {
        (*intf)->USBInterfaceClose(intf);
        (*intf)->Release(intf);
        (*dev)->Release(dev);
        return kIOReturnNotFound;
    }

    MisakaUsbHandle *h = (MisakaUsbHandle *)calloc(1, sizeof(MisakaUsbHandle));
    if (!h) {
        (*intf)->USBInterfaceClose(intf);
        (*intf)->Release(intf);
        (*dev)->Release(dev);
        return kIOReturnNoMemory;
    }
    h->dev = dev;
    h->intf = intf;
    h->bulk_in_pipe = bulk_in;
    h->bulk_out_pipe = bulk_out;
    *out_handle = h;
    return 0;
}

void misaka_usb_close(MisakaUsbHandle *handle) {
    if (!handle) return;
    if (handle->intf) {
        (*handle->intf)->USBInterfaceClose(handle->intf);
        (*handle->intf)->Release(handle->intf);
    }
    if (handle->dev) {
        (*handle->dev)->Release(handle->dev);
    }
    free(handle);
}

int misaka_usb_write_bulk(
    MisakaUsbHandle *handle,
    const uint8_t *data,
    size_t len,
    uint32_t timeout_ms,
    size_t *out_written
) {
    if (!handle || !data || !out_written || len > UINT32_MAX) return -1;
    *out_written = 0;
    IOReturn ret = (*handle->intf)->WritePipeTO(
        handle->intf,
        handle->bulk_out_pipe,
        (void *)data,
        (UInt32)len,
        timeout_ms,
        timeout_ms
    );
    if (ret == kIOReturnSuccess) {
        *out_written = len;
    }
    return (int)ret;
}

int misaka_usb_read_bulk(
    MisakaUsbHandle *handle,
    uint8_t *buf,
    size_t len,
    uint32_t timeout_ms,
    size_t *out_read
) {
    if (!handle || !buf || !out_read || len > UINT32_MAX) return -1;
    UInt32 size = (UInt32)len;
    IOReturn ret = (*handle->intf)->ReadPipeTO(
        handle->intf,
        handle->bulk_in_pipe,
        buf,
        &size,
        timeout_ms,
        timeout_ms
    );
    *out_read = (size_t)size;
    return (int)ret;
}

#else
/* Non-Apple stub so static analysis / cross-platform checks remain clean. */
int misaka_usb_enumerate(uint16_t vendor_id, uint16_t product_id, MisakaUsbDeviceInfo *out_devices, size_t max_devices, size_t *out_count) {
    (void)vendor_id; (void)product_id; (void)out_devices; (void)max_devices;
    if (out_count) *out_count = 0;
    return -1;
}
int misaka_usb_open(uint32_t location_id, MisakaUsbHandle **out_handle) {
    (void)location_id; if (out_handle) *out_handle = NULL; return -1;
}
void misaka_usb_close(MisakaUsbHandle *handle) { (void)handle; }
int misaka_usb_write_bulk(MisakaUsbHandle *handle, const uint8_t *data, size_t len, uint32_t timeout_ms, size_t *out_written) {
    (void)handle; (void)data; (void)len; (void)timeout_ms; if (out_written) *out_written = 0; return -1;
}
int misaka_usb_read_bulk(MisakaUsbHandle *handle, uint8_t *buf, size_t len, uint32_t timeout_ms, size_t *out_read) {
    (void)handle; (void)buf; (void)len; (void)timeout_ms; if (out_read) *out_read = 0; return -1;
}
#endif
