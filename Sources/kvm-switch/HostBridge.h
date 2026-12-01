#ifndef HOST_BRIDGE_H
#define HOST_BRIDGE_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

enum {
    HB_OK = 0,
    HB_NOT_FOUND = 1,
    HB_EXCLUSIVE = 2,
    HB_SCSI_FAIL = 3,
    HB_INTERNAL = 4
};

/*
 * Is keyboard/mouse currently routed to this Mac?
 *
 * The Genesys 05E3:0627 bridge stays up on BOTH USB-C hosts (PD/control).
 * Status therefore keys off real HID keyboard/mouse presence (ignoring the
 * bridge's own HID and Apple/Karabiner internals).
 *
 * Example err_buf lines:
 *   "active — keyboard/mouse on this Mac; bridge ready|claimed|absent"
 *   "standby — dock link present, keyboard/mouse on the other host"
 *   "inactive — KVM dock not detected on this Mac"
 *
 * Returns HB_OK when peripherals are here, HB_NOT_FOUND otherwise.
 */
int HBStatus(int verbose, char *err_buf, size_t err_buf_len);

/*
 * Locate the Genesys host-bridge USB mass-storage interface (05E3:0627 iface 0)
 * and optionally send SwitchUFP over USB BOT.
 */
int HBFindAndSwitch(int dry_run, int verbose, char *err_buf, size_t err_buf_len);

/*
 * Same as HBFindAndSwitch, but if the interface is missing/claimed, wait for an
 * unclaimed attach (unplug/replug the USB-C host cable).
 */
int HBWaitAndSwitch(
    int dry_run,
    int verbose,
    char *err_buf,
    size_t err_buf_len,
    int timeout_sec
);

#ifdef __cplusplus
}
#endif

#endif /* HOST_BRIDGE_H */
