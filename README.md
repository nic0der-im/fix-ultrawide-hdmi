# Dell Inspiron 3501 + LG Ultrawide 2560x1080 HDMI Fix (EDID Override for Intel i915 DP++ 165 MHz TMDS Limit)

Force native 2560x1080 ultrawide resolution over HDMI on the Dell Inspiron 3501 (Intel i3-1115G4 / UHD Graphics G4), which uses a DP-to-HDMI converter that limits the TMDS clock to 165 MHz — blocking the 185 MHz required for 60 Hz.

**Fix:** Custom EDID override via debugfs + reduced blanking timings at 56 Hz (162 MHz pixel clock)
**Result:** 2560x1080 @ 56 Hz (vs stuck at 1920x1080 @ 60 Hz)

---

## The Problem

Many Intel laptops implement their HDMI port as a **DisplayPort++ (Dual-Mode)** output with an integrated DP-to-HDMI protocol converter. This converter has a maximum TMDS clock of **165 MHz** (the DVI single-link limit).

The native resolution of a 2560x1080 ultrawide at 60 Hz requires a pixel clock of **185.58 MHz**, which exceeds this limit. The Linux kernel's `i915` driver correctly identifies this and rejects the mode:

```
drm:drm_mode_prune_invalid  Rejected mode: "2560x1080": 60 185580 ... (CLOCK_HIGH)
```

The monitor is forced to fall back to **1920x1080 @ 60 Hz**, wasting 640 horizontal pixels and displaying a stretched or pillarboxed image on the ultrawide panel.

> **Note:** This only affects HDMI connections through DP++ converters. The same monitor works at full 2560x1080 @ 60 Hz when connected via native DisplayPort.

## Root Cause Analysis

Three independent clock validation checks must pass for a mode to be accepted by the i915 driver. All three conspire to block 2560x1080:

### 1. Monitor EDID: Missing `max_tmds_clock` field

The monitor's EDID contains a **CTA-861 extension block** with an HDMI Vendor-Specific Data Block (VSDB). This VSDB is only 5 bytes long:

```
Offset  Bytes         Meaning
0x96    65            Tag: Vendor-Specific, length 5
0x97    03 0C 00      OUI: 00-0C-03 (HDMI Licensing)
0x9A    20 00         Physical address: 2.0.0.0
                      (no more bytes — max_tmds_clock field is ABSENT)
```

When `max_tmds_clock` is missing, the kernel defaults to **165 MHz** per the DVI spec. The VSDB would need to be at least 7 bytes to include the clock field:

```c
// Linux kernel: drivers/gpu/drm/drm_edid.c
if (len >= 6)
    info->dvi_dual = db[6] & 1;    // byte 6 = flags
if (len >= 7)
    info->max_tmds_clock = db[7] * 5000;  // byte 7 = clock / 5 MHz
```

### 2. DP++ Adapter Detection Failure

The i915 driver calls `drm_dp_dual_mode_detect()` to identify the DP-to-HDMI adapter type. On this laptop, the detection **fails** with error `-ENXIO`:

```
drm_dp_dual_mode_detect: DP dual mode HDMI ID: (err -6)
```

When detection fails and the VBT (Video BIOS Table) marks the port as DP, the driver assumes it's a **Type 1 adapter** with a hardcoded limit of **165 MHz** — regardless of what the EDID says about the monitor's capabilities.

### 3. The 2560x1080 DTD Exists But is Ignored

Ironically, the monitor's base EDID block already contains 2560x1080 @ 60 Hz as **DTD 1** (the preferred timing descriptor). But the CTA-861 block's Video Data Block only lists standard VICs up to 1920x1080. The i915 driver builds the HDMI mode list primarily from CTA data, and even when it does parse DTD 1, the clock validation in steps 1 and 2 kills it.

### Clock Validation Chain

```
2560x1080@60Hz → pixel clock 185.58 MHz

Check 1: Monitor EDID VSDB max_tmds_clock
         → field missing → defaults to 165 MHz
         → 185.58 > 165 → CLOCK_HIGH ✗

Check 2: DP++ adapter type (source-side)
         → detection failed → assumes Type 1 → 165 MHz limit
         → 185.58 > 165 → CLOCK_HIGH ✗

Check 3: Intel GPU PHY max clock
         → Tiger Lake supports up to 594 MHz → PASS ✓
         (irrelevant — already blocked by checks 1 and 2)
```

## The Fix

Since the 165 MHz limit is a hardware constraint of the DP-to-HDMI converter (check 2 cannot be bypassed in software), we work **within** the limit by using a **lower refresh rate with reduced blanking**:

| Parameter | Original (60 Hz) | Fixed (56 Hz) |
|-----------|:-----------------:|:-------------:|
| Resolution | 2560 x 1080 | 2560 x 1080 |
| Pixel clock | 185.58 MHz | **162.20 MHz** |
| H Total | 2784 | 2640 (reduced blanking) |
| V Total | 1111 | 1097 |
| Refresh rate | 60.00 Hz | **56.01 Hz** |
| vs. 165 MHz limit | 20.58 MHz over | **2.80 MHz under** |

The fix also patches the EDID's HDMI VSDB to include `max_tmds_clock = 340 MHz`, which satisfies check 1.

### What the script does

1. **Patches the monitor's EDID binary** (in memory, not on the monitor):
   - Replaces the 2560x1080 @ 60 Hz DTD with a custom 56 Hz reduced-blanking DTD
   - Extends the HDMI VSDB from 5 to 7 bytes, adding `max_tmds_clock = 340 MHz`
   - Fixes all EDID checksums

2. **Applies the patched EDID at runtime** via the kernel debugfs interface:
   ```
   /sys/kernel/debug/dri/<N>/HDMI-A-1/edid_override
   ```

3. **Creates a systemd service** so the override persists across reboots

4. **Configures Hyprland** with a custom modeline for the new timing

## Tested Hardware

### Laptop: Dell Inspiron 3501

| Component | Specification |
|-----------|--------------|
| CPU | Intel Core i3-1115G4 (11th Gen Tiger Lake) |
| GPU | Intel UHD Graphics G4 [8086:9a78] |
| HDMI port | DP++ Dual-Mode via DDI B/PHY B |
| HDMI adapter | Type 1 (165 MHz max TMDS clock) |
| Thunderbolt | Not available |
| USB-C DP Alt Mode | Not available |

### Monitor: LG Ultrawide (25UM58 / 29WK500 series)

| Specification | Value |
|--------------|-------|
| Native resolution | 2560 x 1080 (21:9) |
| Panel size | ~25" (670 x 280 mm) |
| EDID manufacturer | GSM (LG Electronics) |
| EDID product code | 0x59F1 |
| HDMI version | 1.4 (OUI 00-0C-03) |
| Refresh range | 56 - 75 Hz |
| Max pixel clock | 240 MHz |
| HDMI VSDB | 5 bytes (missing `max_tmds_clock`) |

### Software

| Component | Version |
|-----------|---------|
| Kernel | 6.19.6-arch1-1 |
| Distribution | Arch Linux (Omarchy) |
| Compositor | Hyprland (Wayland) |
| DRM driver | i915 |
| Boot | Limine + UKI |

## Installation

### Prerequisites

- Linux with kernel 5.18+ (for `drm.edid_firmware` and debugfs EDID override)
- `CONFIG_DRM_LOAD_EDID_FIRMWARE=y` in kernel config (default on Arch, Ubuntu, Fedora)
- Python 3
- Root access

### Quick Start

```bash
git clone https://github.com/YOUR_USER/fix-ultrawide-hdmi.git
cd fix-ultrawide-hdmi

# Apply the fix (requires root)
sudo bash fix-ultrawide.sh

# Configure Hyprland (run as your user)
# Add to ~/.config/hypr/monitors.conf:
monitor = HDMI-A-1, modeline 162.20 2560 2568 2600 2640 1080 1083 1088 1097 -hsync -vsync, 0x0, 1
```

### Verify

```bash
# Check DRM mode list
cat /sys/class/drm/card*-HDMI-A-1/modes | grep 2560

# Check Hyprland
hyprctl monitors | grep -A 2 "HDMI-A-1"
# Expected: 2560x1080@56.00600

# Check systemd service
systemctl status edid-override-hdmi.service
```

### Hyprland Configuration

Add this to your `~/.config/hypr/monitors.conf`:

```conf
# Ultrawide via HDMI (56Hz due to DP++ 165 MHz TMDS limit)
monitor = HDMI-A-1, modeline 162.20 2560 2568 2600 2640 1080 1083 1088 1097 -hsync -vsync, 0x0, 1

# Fallback for when no external monitor is connected
monitor = , preferred, auto, auto
```

For a stacked layout (ultrawide on top, laptop below):

```conf
# Ultrawide on top (primary)
monitor = HDMI-A-1, modeline 162.20 2560 2568 2600 2640 1080 1083 1088 1097 -hsync -vsync, 0x0, 1

# Laptop below, centered under the ultrawide
# Offset X = (2560 - 1366) / 2 = 597
monitor = eDP-1, 1366x768@60, 597x1080, 1

# Fallback
monitor = , preferred, auto, auto

# Workspaces
workspace = 1, monitor:HDMI-A-1, default:true
workspace = 2, monitor:HDMI-A-1
workspace = 3, monitor:HDMI-A-1
workspace = 4, monitor:HDMI-A-1
workspace = 5, monitor:HDMI-A-1
workspace = 6, monitor:HDMI-A-1
workspace = 7, monitor:HDMI-A-1
workspace = 8, monitor:eDP-1, default:true
workspace = 9, monitor:eDP-1
```

## Adapting for Your Hardware

This fix is designed for the Dell Inspiron 3501 + LG Ultrawide combination, but the technique applies to **any** Intel laptop with a DP++ HDMI port and an ultrawide monitor.

### Step 1: Confirm the problem

```bash
# Enable DRM debug logging
echo 0x04 | sudo tee /sys/module/drm/parameters/debug

# Trigger a mode probe
sudo dmesg -C
echo detect | sudo tee /sys/class/drm/card*-HDMI-A-1/status
sleep 2

# Look for CLOCK_HIGH
dmesg | grep -i "2560\|clock_high\|tmds"

# Disable debug logging
echo 0x00 | sudo tee /sys/module/drm/parameters/debug
```

If you see `(CLOCK_HIGH)` for your desired resolution, this fix applies to you.

### Step 2: Determine your clock limit

From the dmesg output, find the highest pixel clock that passes. Common limits:

| Max pixel clock | Adapter type | Max resolution @ 60 Hz |
|:--------------:|:------------:|:---------------------:|
| 165 MHz | DP++ Type 1 / DVI | 1920x1200 |
| 300 MHz | DP++ Type 2 | 2560x1440 |
| 340 MHz | HDMI 1.4 native | 2560x1600 |
| 594 MHz | HDMI 2.0 | 3840x2160 |

### Step 3: Calculate your maximum refresh rate

```
max_refresh = max_clock / (H_total * V_total)
```

For 2560x1080 with reduced blanking (HTotal=2640, VTotal=1097):

```
max_refresh = 165,000,000 / (2640 * 1097) = 56.9 Hz
```

### Step 4: Modify the script

In `fix-ultrawide.sh`, you need to change:

1. **The `ORIGINAL_EDID` bytes** — capture your monitor's EDID:
   ```bash
   cat /sys/class/drm/card*-HDMI-A-1/edid | xxd -i
   ```

2. **The `dtd_56hz` timing descriptor** — adjust for your resolution and clock limit. Use `cvt` to generate timings:
   ```bash
   cvt 2560 1080 56  # generates a modeline you can convert to DTD bytes
   ```

3. **The Hyprland modeline** in `monitors.conf`

## How It Works (Technical Deep Dive)

### EDID Binary Patching

The EDID is a 256-byte binary structure (128-byte base block + 128-byte CTA-861 extension):

```
Offset  Size  Content
────────────────────────────────────────────
BASE BLOCK (128 bytes)
0x00    8     Header (00 FF FF FF FF FF FF 00)
0x08    10    Manufacturer / Product ID
0x12    2     Serial Number
0x14    2     Week / Year of manufacture
0x18    2     EDID version (1.3)
0x1A    5     Basic display parameters
0x23    10    Chromaticity coordinates
0x2D    3     Established timings
0x35    16    Standard timings
0x36    18    *** DTD 1: 2560x1080@56Hz (PATCHED) ***
0x48    18    DTD 2: 1920x1080@60Hz
0x5A    18    Monitor name: "LG ULTRAWIDE"
0x6C    18    Display range limits (56-75 Hz)
0x7E    1     Extension count (1)
0x7F    1     Checksum

CTA-861 EXTENSION (128 bytes)
0x80    1     Tag (0x02 = CTA)
0x82    1     DTD offset (PATCHED: +2 bytes)
0x83    1     Flags
0x84    var   Video Data Block (VICs)
0x8E    var   Audio Data Block
0x92    var   Speaker Allocation
0x96    var   *** HDMI VSDB (PATCHED: +2 bytes for max_tmds_clock) ***
0x9E    18    *** CTA DTD 1: 2560x1080@56Hz (PATCHED) ***
0xB0    ...   Remaining DTDs
0xFF    1     CTA Checksum
```

### VSDB Extension

Original VSDB (5 bytes of data):
```
65  03 0C 00  20 00
│   └──OUI──┘  └addr┘
└─ tag: type 3, length 5
```

Patched VSDB (7 bytes of data):
```
67  03 0C 00  20 00  00    44
│   └──OUI──┘  └addr┘  │     │
│                       │     └─ max_tmds_clock = 68 × 5 = 340 MHz
│                       └─ flags (no DVI dual, no deep color)
└─ tag: type 3, length 7
```

### DTD Encoding

The 18-byte Detailed Timing Descriptor for 2560x1080 @ 56 Hz:

```
Byte  Value  Meaning
0-1   5C 3F  Pixel clock = 0x3F5C × 10 kHz = 162.20 MHz
2     00     H active low bits (2560 & 0xFF = 0)
3     50     H blank low bits (80)
4     A0     H active high (0xA) | H blank high (0x0)
5     38     V active low bits (1080 & 0xFF = 0x38)
6     11     V blank low bits (17)
7     40     V active high (0x4) | V blank high (0x0)
8     08     H front porch (8 pixels)
9     20     H sync width (32 pixels)
10    35     V front porch (3) | V sync width (5)
11    00     Upper bits (all zero)
12-14 A1 1C 21  Image size (673 × 284 mm)
15-16 00 00  No border
17    18     Non-interlaced, -HSync, -VSync
```

### Runtime Application via debugfs

The patched EDID is written to the kernel's DRM debugfs interface:

```
/sys/kernel/debug/dri/1/HDMI-A-1/edid_override
```

This replaces the EDID that the i915 driver uses for mode validation without modifying the monitor's actual EEPROM. A connector reprobe (`echo detect > .../status`) forces the driver to re-parse the EDID and rebuild the mode list.

## Approaches That Were Tried and Failed

During debugging, the following approaches were attempted:

| Approach | Why it failed |
|----------|--------------|
| `video=HDMI-A-1:2560x1080@60e` kernel param | i915 validates modes against EDID before applying `video=` |
| `drm.edid_firmware=` kernel param | EDID file not available in initramfs during early KMS (UKI build issues) |
| Hyprland `modeline` without EDID override | wlroots/DRM rejects modes not in the kernel mode list |
| Patching EDID VSDB only (keeping 60Hz DTD) | DP++ adapter Type 1 enforces 165 MHz independently of EDID |
| Patching EDID with 1-byte VSDB extension | `max_tmds_clock` is byte 7 of VSDB, not byte 6 (byte 6 is flags) |
| Removing CTA block entirely (base EDID only) | Without CTA/VSDB, driver defaults to DVI 165 MHz limit anyway |
| Adding VIC 90 to CTA Video Data Block | VIC adds the mode but doesn't bypass the clock validation |

## FAQ

**Q: Will this damage my monitor?**
No. The EDID override only exists in the kernel's memory. The monitor's actual EEPROM is never modified.

**Q: Why 56 Hz and not 60 Hz?**
The DP-to-HDMI converter has a hardware limit of 165 MHz. At 60 Hz, 2560x1080 needs 185.58 MHz. At 56 Hz with reduced blanking, it only needs 162.20 MHz — safely under the limit.

**Q: Is 56 Hz noticeable vs 60 Hz?**
For desktop work (coding, browsing, documents), the difference is imperceptible. For gaming or video playback, you may notice slightly less smooth motion. The tradeoff is worth it for the 33% increase in horizontal workspace.

**Q: Will the fix survive reboots?**
Yes. The systemd service re-applies the EDID override on every boot. You also need the Hyprland modeline in your `monitors.conf` for the compositor to use the new mode.

**Q: What if I disconnect and reconnect the HDMI cable?**
The EDID override is cleared on hotplug. Run `sudo systemctl restart edid-override-hdmi.service` to re-apply, or reboot.

**Q: Does this work on Xorg / Sway / GNOME?**
The EDID override (steps 1-3 of the script) works on any Linux compositor. Only the Hyprland modeline configuration is compositor-specific. For other compositors:
- **Sway:** use `output HDMI-A-1 mode 2560x1080@56Hz` in your sway config
- **Xorg:** use `xrandr --newmode` with the modeline and `xrandr --addmode`
- **GNOME/KDE:** the resolution should appear in display settings after the EDID override

**Q: My laptop has USB-C / Thunderbolt. Should I use this fix?**
No. Use a USB-C to DisplayPort cable instead. DP doesn't have the TMDS clock limitation and will give you 2560x1080 @ 60 Hz without any hacks.

## License

MIT License. See [LICENSE](LICENSE).

## Acknowledgments

- The Linux DRM/i915 developers for the comprehensive debug logging that made diagnosis possible
- The [Arch Wiki KMS article](https://wiki.archlinux.org/title/Kernel_mode_setting) for documenting EDID override techniques
- [edid-decode](https://git.linuxtv.org/edid-decode.git/) for EDID analysis
