# StarTech 129UE KVM CLI Switcher

Standalone macOS CLI that switches the active USB-C host on a **StarTech 129UE** KVM dock without StarTech Link / HostBridge.app.

## How it works

The dock exposes Genesys `05E3:0627` (“USB Storage”) with:

- interface 0: USB Mass Storage BOT (subclass 5 / protocol `0x50`)
- interface 1: HID

Host switch is the vendor SCSI CDB StarTech sends as `GlSwitchUfp()`:

```
F2 87 07 80 00 00 00 00 00 00 00 00 00 00 00 00
```

This tool sends that CDB inside a USB BOT CBW on interface 0 via Apple’s `IOUSBHost` framework.

## Important macOS behavior

After the dock enumerates, macOS often claims interface 0 with `IOUSBMassStorageDriver` (it shows up as a virtual “Virtual / CD-ROM DEVICE”). While claimed, userspace cannot open the BOT pipes.

If you see exit code `2`, unplug/replug **this Mac’s** USB-C host cable and immediately run with `--wait` so the tool catches the interface before the mass-storage driver claims it.

## Requirements

- macOS (Apple Silicon or Intel)
- Xcode Command Line Tools
- Run outside App Sandbox (normal Terminal / Stream Deck is fine)

No Full Disk Access, Accessibility, kernel extensions, or Homebrew packages.

## Build

```bash
make
```

Produces `bin/kvm-switch`.

## Usage

```bash
make status                         # is this Mac the active KVM host?
make switch                         # build if needed, then switch (--wait --verbose)
make dry-run                        # build if needed, discover only
./bin/kvm-switch --verbose          # try immediately (no wait)
./kvm-switch.sh --wait              # Stream Deck-safe wrapper
```

**Active-host check:** Genesys `05E3:0627` stays linked on **both** Macs (PD/control).  
`make status` / `--status` keys off whether a real keyboard/mouse is on this Mac (`active` / `standby` / `inactive`).

If `make switch` exits `2` or sits waiting, briefly unplug/replug this Mac’s USB-C host cable.

### Exit codes

| Code | Meaning |
|------|---------|
| 0 | Switched / active (`--status`) / found (`--dry-run`) |
| 1 | Inactive — this Mac is not the active KVM host |
| 2 | Active but claimed by macOS — use `--wait` after unplug/replug |
| 3 | BOT command failed |
| 4 | Usage / internal error |

Success signals for switch: missing CSW after CBW, or the bridge disappearing from this Mac.

## Stream Deck

### One-time setup on this Mac

```bash
cd /Users/jiri/Development/startech-kvm-switch
make
```

That builds `bin/kvm-switch` and a silent native `kvm-switch.app` (no Terminal window).

Quit **StarTech Link / HostBridge** if it is installed (optional, but avoids fighting over the bridge).

### Bind a key (Elgato Stream Deck app)

1. Open the **Stream Deck** editor.
2. Under **System**, drag **Open** onto an empty key.
3. Click the key → **App / File** → **Choose…**
4. Select:

   ```
   /Users/jiri/Development/startech-kvm-switch/kvm-switch.app
   ```

5. Set the key title (e.g. `KVM`) and an icon if you want.
6. Press the key. You should get a **Switching…** notification, then **Switched hosts** (or an error reason).

If macOS blocks the app the first time: Finder → right-click `kvm-switch.app` → **Open** → **Open**, then use the Stream Deck key again.

**Removable Volumes prompt:** macOS may ask once because the dock’s control channel is a USB mass-storage interface. Click **OK**, then check:

**System Settings → Privacy & Security → Removable Volumes → enable `kvm-switch`.**

If you clicked Don’t Allow, every later press will appear to do nothing.

**Audio feedback:** 1 beep = started, 2 beeps = switched, 3 beeps = failed. Details append to `~/Library/Logs/kvm-switch.log`.

**Stream Deck on the KVM hub:** the deck moves with the active Mac. Install/build this app on **both** Macs (or keep the Stream Deck plugged into one Mac only).

After every `make`, re-choose `kvm-switch.app` in the Stream Deck key if launches stop working.

### If the button does nothing

- Listen for beeps (none ⇒ Stream Deck didn’t launch the app).
- Check `~/Library/Logs/kvm-switch.log`.
- Confirm Removable Volumes access is allowed for `kvm-switch`.
- Run `make status` in Terminal on this Mac.

### Install on both Macs?

If the Stream Deck is plugged into the **KVM’s USB hub**, it moves with the active host. Put a built copy of this repo on **both** Macs and point each Stream Deck profile key at that Mac’s path (paths often differ on a Jamf Mac).

If the Stream Deck is plugged **directly into one Mac**, the button only runs on that Mac; that is enough to switch *away* from it when it is active.

## Jamf notes

- User-space only (`IOUSBHost` + IOKit)
- Does not read HostBridge.ini (no FDA prompt path)
- No Accessibility requirement
