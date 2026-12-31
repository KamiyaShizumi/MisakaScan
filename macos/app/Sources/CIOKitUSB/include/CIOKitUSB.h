#ifndef MISAKA_CIOKIT_USB_H
#define MISAKA_CIOKIT_USB_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct MisakaUsbEndpointInfo {
    uint8_t address;
    uint8_t direction_in;
    uint8_t transfer_type;
    uint16_t max_packet_size;
    uint8_t pipe_ref;
} MisakaUsbEndpointInfo;

typedef struct MisakaUsbDeviceInfo {
    uint16_t vendor_id;
    uint16_t product_id;
    uint32_t location_id;
    uint8_t interface_class;
    uint8_t interface_subclass;
    uint8_t interface_protocol;
    uint8_t num_endpoints;
    uint8_t current_configuration_known;
    uint8_t current_configuration;
    uint8_t advertised_configuration;
    uint8_t advertised_bulk_in;
    uint8_t advertised_bulk_out;
    char manufacturer[128];
    char product[128];
    char serial[128];
    MisakaUsbEndpointInfo endpoints[16];
} MisakaUsbDeviceInfo;

typedef struct MisakaUsbHandle MisakaUsbHandle;

/* Enumerates matching user-space USB devices without kernel extensions or driver installation. */
int misaka_usb_enumerate(
    uint16_t vendor_id,
    uint16_t product_id,
    MisakaUsbDeviceInfo *out_devices,
    size_t max_devices,
    size_t *out_count
);

/* Opens the vendor-specific interface (0xFF) with Bulk IN/OUT pipes on the matching locationID. */
int misaka_usb_open(uint32_t location_id, MisakaUsbHandle **out_handle);
void misaka_usb_close(MisakaUsbHandle *handle);

/* Timeout-bounded bulk transfers (return 0 on success, non-zero IOReturn on error). */
int misaka_usb_write_bulk(
    MisakaUsbHandle *handle,
    const uint8_t *data,
    size_t len,
    uint32_t timeout_ms,
    size_t *out_written
);
int misaka_usb_read_bulk(
    MisakaUsbHandle *handle,
    uint8_t *buf,
    size_t len,
    uint32_t timeout_ms,
    size_t *out_read
);

#ifdef __cplusplus
}
#endif

#endif /* MISAKA_CIOKIT_USB_H */
