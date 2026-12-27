# Xiaomi Book Pro 14 power management for Linux

English | [简体中文](README.zh-CN.md)

Two independent tools for the **Xiaomi Book Pro 14 (TM2424)**:

- A WMI + EC kernel driver exposes a battery charge limit through the standard Linux battery interface. KDE Plasma can adjust it directly.
- A KDE PowerDevil script switches CPU package power limits and the internal display refresh rate when you plug in or unplug the charger.

Tested on Fedora 45 with KDE Plasma 6.8.4 and Linux 7.3.11. Run the commands below from the repository root.

## Before you install

This unofficial, experimental driver writes to the embedded controller (EC). Check the board, BIOS and EC versions first. The tested combination is **TM2424, BIOS XMAPT4B0P0B0B, EC 1.11**. Keep the hardware checks in place even if another laptop has the same product name.

- Record your current charge limit and keep a bootable older kernel. With Secure Boot enabled, make sure the kernel trusts the DKMS signing key.
- After initial setup or a firmware update, observe whether charging actually stops at the limit. If charging continues beyond it, unplug the charger and check the firmware and driver. Avoid running multiple tools that write the same settings.
- The profile script requires compatible Intel RAPL controls and display modes. Grant write access only to the intended user. Never make the controls world-writable or run the desktop script as root.

## Set a charge limit in KDE

Install DKMS, GCC, Make and the development files for the running kernel. On Fedora:

```bash
sudo dnf install dkms gcc make "kernel-devel-$(uname -r)"
sudo ./native/install.sh

# Optional: restore the limit at boot and after resume
sudo ./native/persistence/install.sh
```

Open **System Settings → Power Management → Advanced Power Settings → Charge Limit**, set the stop threshold and click **Apply**. Check the result in your KDE session:

```bash
./native/check.sh
cat /sys/class/power_supply/BAT0/charge_control_end_threshold
```

Compare the BAT0 and PowerDevil readings. Driver 1.2.1 supports the following settings:

| Mode reported by the check script | Valid limits in KDE |
| --- | --- |
| WMI + EC (`EC 扩展 Y`) | 50–100% in 1% steps |
| WMI only (`EC 扩展 N`) | 50%, 60%, 70%, 80%, 90%, 100% |

100% disables the limit. Lowering the limit below the current charge stops charging without forcing a discharge. The kernel interface also accepts 40%. The firmware has no separate start threshold.

The optional systemd service watches writes to BAT0, saves the value read back from hardware and restores it at boot or resume only if it changed. This includes 100%. There is no background polling.

At boot, `xiaomi-charge-load.service` waits for DKMS and checks that BAT0 reports a valid limit before the graphical login starts. If the control is missing, check `journalctl -b -u xiaomi-charge-load -u xiaomi-limit` and reopen System Settings after the interface is available.

### Upgrading from 1.2.0

Run `sudo ./native/install.sh all-kernels` on Fedora with matching kernel development packages. This replaces the old early module load and updates the restore service if installed. After reboot, run `./native/check.sh` in your KDE session. On the tested TM2424, version 1.2.1 loaded before graphical login and restored the saved threshold after the firmware reset it to 100%.

## Kernel and BIOS updates

- **Before rebooting into a new kernel**, run `./native/check-kernels.sh`. Check that DKMS installed a matching module. Install any missing kernel-devel packages. To build for all installed Fedora kernels, run `sudo ./native/install.sh all-kernels`.
- **After reboot**, run `./native/check.sh` to verify the loaded module, EC mode, BAT0, PowerDevil and saved limit.
- **After a BIOS update**, the driver disables EC writes if the firmware checks fail. If WMI still works, only the presets above are available in KDE. Other values are rejected. A saved limit such as 75% stays on disk but may no longer apply. Check the actual BAT0 value.

To remove the driver and restore service, run `sudo ./native/install.sh uninstall`. The hardware limit and saved record remain. To remove the charge cap, set it to 100% and verify the reading **before** uninstalling. See the [driver guide in Chinese](native/README.md) for details and test results.

## Switch power profiles

| Power source | PowerDevil script | PL1 sustained | PL2 short-term | Internal display |
| --- | --- | ---: | ---: | --- |
| AC | `power_profile.py balance` | 35 W | 45 W | 3120 × 2080 at 120 Hz |
| Battery / Low battery | `power_profile.py powersave` | 6 W | 12 W | 3120 × 2080 at 60 Hz |

**Upgrading from the shell scripts?** Replace the old commands in all three PowerDevil profiles. The shell entry points have been removed. The battery defaults changed from 8 W / 14 W to 6 W / 12 W.

In KDE Power Management, enter the absolute path to [power_profile.py](power_profile.py) followed by a space and the mode in each profile’s load command. For example, use `/path/to/power_profile.py balance` on AC. Set both battery profiles to `/path/to/power_profile.py powersave`. Edit `PROFILES` to change watts and Hz.

Battery mode saves the internal panel’s HDR, wide color gamut and SDR brightness settings before disabling HDR and wide color gamut. Repeated battery events preserve that snapshot. AC mode restores it and clears the snapshot after verification.

Run the script as your desktop user with Python 3 and `kscreen-doctor`. Check that your user can write both RAPL controls. The test machine uses a local udev rule for this permission. The repository does not install that rule.

```bash
ls -l /sys/class/powercap/intel-rapl:0/constraint_{0,1}_power_limit_uw
```

The script checks both settings independently, so it can apply CPU limits with the internal display disconnected. RAPL values cap CPU package power. Whole-system consumption also includes the display and other components. The script verifies the active KScreen mode using `currentModeId` with a refresh rate tolerance below 0.1 Hz.

## Troubleshooting and tests

```bash
# PowerDevil logs for this boot (the script logs in Chinese)
journalctl --user -b -u plasma-powerdevil -g '功耗回读|显示回读|电源配置'

# An asterisk marks the active display mode
kscreen-doctor -o

# Simulated BAT0, RAPL and KScreen tests without hardware writes
python3 -B -m unittest discover -s tests -v
```

Profile script exit codes: 0 for success, 1 for a power or lock failure, 2 for a display failure, 3 if both power and display settings failed, and 64 for invalid arguments.

When reporting an issue, share only relevant versions, errors and readings. Remove usernames, hostnames, serial numbers, UUIDs and personal paths. Keep full ACPI dumps and system logs private.

## Acknowledgments and GPT assistance

Thanks to Xecuss for documenting the Xiaomi Book Pro 14 WMI charging protocol and sharing a working implementation in the [original mibookpro14-powerlimit project](https://github.com/Xecuss/mibookpro14-powerlimit). Its WMI device identifier, WMAA method and charge-limit request formats informed this implementation. See the [original project's licensing notes](https://github.com/Xecuss/mibookpro14-powerlimit#license-and-credits) for its per-file terms.

OpenAI GPT (Codex) assisted with ACPI/WMI analysis, driver and script development, test design and documentation. Hardware testing covered a limited set of firmware versions and charge thresholds. Simulated tests cannot confirm that a battery physically stops charging.

## License

[GNU General Public License version 2 only](LICENSE) (`GPL-2.0-only`).
