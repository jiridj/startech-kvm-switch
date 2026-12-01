# Project: StarTech 129UE KVM CLI Switcher (macOS / Jamf-Safe)

## 1. Objective
Build a lightweight, standalone CLI tool for macOS to programmatically trigger a host switch on a **StarTech 129UE KVM switch** (Genesys Logic USB Hub/Bridge controller).

The script will be executed via an **Elgato Stream Deck** button (e.g., via "System: Open" or a shell script plugin) to seamlessly switch between two Macs.

## 2. Environment & Constraints
- **Target OS:** macOS (Apple Silicon / Intel) across two machines:
  1. Personal Mac
  2. Work Mac managed by **Jamf Pro**
- **Security & MDM Constraints (CRITICAL):**
  - Must **NOT** require Full Disk Access (FDA), Accessibility permissions, or kernel extensions/DriverKit.
  - Must **NOT** rely on StarTech's official `HostBridge.app` (which triggers FDA prompts by trying to read/write `/Applications/HostBridge/hostbridge.ini`).
  - Must run cleanly in user-space with standard execution permissions so it does not trip Jamf security policies or require admin escalation at runtime.
- **Tech Stack:** Swift CLI + C IOKit/`SCSITaskLib` helper, zero third-party dependencies. Stream Deck entrypoint: `kvm-switch.sh`.

## 3. Reverse-Engineering Findings
- **StarTech framework transport:** IOKit MMC → `SCSITaskDeviceInterface` with vendor CDB (not a USB control transfer).
- **User switch CDB** (`GlSwitchUfp` → `GlSwitchUFP(0x80)` + checksum):

  ```
  F2 87 07 80 00 00 00 00 00 00 00 00 00 00 00 00
  ```

- **On current macOS:** `05E3:0627` iface 0 is Mass Storage BOT and is often claimed by `IOUSBMassStorageDriver` (virtual “CD-ROM DEVICE”). Classic `SCSITaskLib` userspace calls also fail with `MIG_TYPE_ERROR` (`0x10000003`) against the shipping user client.
- **Implemented transport:** send the same CDB as a USB BOT CBW via `IOUSBHost` while iface 0 is unclaimed. Use `--wait` + unplug/replug if macOS has already claimed it.
- Source dump: [`kvm_dump.txt`](kvm_dump.txt).

## 4. Implementation Status
1. ~~Analyze disassembly~~ — done (see §3).
2. ~~Select stack~~ — Swift CLI + Objective-C `IOUSBHost` helper.
3. ~~Build CLI~~ — `make` → `bin/kvm-switch`.
4. ~~Stream Deck wrapper~~ — [`kvm-switch.sh`](kvm-switch.sh).

See [`README.md`](README.md) for build, usage, exit codes, and Jamf notes.
