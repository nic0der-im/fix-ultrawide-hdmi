#!/bin/bash
# fix-ultrawide.sh — Force 2560x1080@56Hz over HDMI on Intel DP++ laptops
#
# The DP-to-HDMI converter in many Intel laptops has a 165 MHz TMDS limit.
# 2560x1080@60Hz needs 185.58 MHz (rejected as CLOCK_HIGH).
# 2560x1080@56Hz with reduced blanking needs 162.20 MHz (fits).
#
# This script patches the monitor EDID to:
#   1. Replace the 60Hz DTD with a 56Hz reduced-blanking DTD (162.20 MHz)
#   2. Extend the HDMI VSDB to declare max_tmds_clock = 340 MHz
#   3. Apply the patched EDID via debugfs (runtime, no reboot needed)
#   4. Create a systemd service for persistence across reboots
#
# Usage: sudo bash fix-ultrawide.sh
#
# After running, add to your Hyprland monitors.conf:
#   monitor = HDMI-A-1, modeline 162.20 2560 2568 2600 2640 1080 1083 1088 1097 -hsync -vsync, 0x0, 1
#
# Tested on: Dell Inspiron 3501 (i3-1115G4, Intel UHD G4) + LG Ultrawide 2560x1080
# Kernel: 6.19.6-arch1-1 (Arch Linux)

set -euo pipefail

# ─── Configuration ──────────────────────────────────────────────────
CONNECTOR="HDMI-A-1"
EDID_DIR="/etc/edid"
EDID_FILE="$EDID_DIR/lg-ultrawide-2560x1080.bin"
SERVICE_NAME="edid-override-hdmi"

# ─── Preflight checks ──────────────────────────────────────────────
if [[ $EUID -ne 0 ]]; then
    echo "ERROR: This script must be run as root (sudo)." >&2
    exit 1
fi

if ! command -v python3 &>/dev/null; then
    echo "ERROR: python3 is required." >&2
    exit 1
fi

# Find debugfs edid_override for the HDMI connector
DEBUGFS=""
for path in /sys/kernel/debug/dri/{0,1,2}/"$CONNECTOR"/edid_override; do
    [[ -e "$path" ]] && DEBUGFS="$path" && break
done

if [[ -z "$DEBUGFS" ]]; then
    echo "ERROR: Could not find debugfs edid_override for $CONNECTOR"
    echo "Check that:"
    echo "  - The monitor is connected via HDMI"
    echo "  - debugfs is mounted (mount -t debugfs debugfs /sys/kernel/debug)"
    echo "  - CONFIG_DRM_LOAD_EDID_FIRMWARE=y in your kernel config"
    exit 1
fi

echo "=== Fix Ultrawide 2560x1080@56Hz over HDMI ==="
echo ""
echo "Connector: $CONNECTOR"
echo "debugfs:   $DEBUGFS"
echo ""

# ─── Step 1: Generate patched EDID ─────────────────────────────────
mkdir -p "$EDID_DIR"

echo "[1/3] Building patched EDID..."
python3 << 'PYEOF'
import sys

# ┌──────────────────────────────────────────────────────────────────┐
# │ ORIGINAL EDID — LG Ultrawide (GSM 0x59F1)                       │
# │ Captured from /sys/class/drm/card1-HDMI-A-1/edid                │
# │                                                                  │
# │ If adapting for a different monitor, replace these bytes with    │
# │ your monitor's EDID:                                             │
# │   cat /sys/class/drm/card*-HDMI-A-1/edid | xxd -i              │
# └──────────────────────────────────────────────────────────────────┘
ORIGINAL_EDID = bytes([
    0x00,0xff,0xff,0xff,0xff,0xff,0xff,0x00,0x1e,0x6d,0xf1,0x59,0xca,0xa4,0x03,0x00,
    0x09,0x1b,0x01,0x03,0x80,0x43,0x1c,0x78,0xea,0xca,0x95,0xa6,0x55,0x4e,0xa1,0x26,
    0x0f,0x50,0x54,0xa5,0x4b,0x80,0x71,0x4f,0x81,0x80,0x81,0xc0,0xa9,0xc0,0xb3,0x00,
    0x01,0x01,0x01,0x01,0x01,0x01,0x7e,0x48,0x00,0xe0,0xa0,0x38,0x1f,0x40,0x40,0x40,
    0x3a,0x00,0xa1,0x1c,0x21,0x00,0x00,0x18,0x02,0x3a,0x80,0x18,0x71,0x38,0x2d,0x40,
    0x58,0x2c,0x45,0x00,0xa1,0x1c,0x21,0x00,0x00,0x1e,0x00,0x00,0x00,0xfc,0x00,0x4c,
    0x47,0x20,0x55,0x4c,0x54,0x52,0x41,0x57,0x49,0x44,0x45,0x0a,0x00,0x00,0x00,0xfd,
    0x00,0x38,0x4b,0x1e,0x5a,0x18,0x00,0x0a,0x20,0x20,0x20,0x20,0x20,0x20,0x01,0x20,
    0x02,0x03,0x1c,0xf1,0x49,0x90,0x04,0x03,0x14,0x12,0x05,0x1f,0x01,0x13,0x23,0x09,
    0x07,0x07,0x83,0x01,0x00,0x00,0x65,0x03,0x0c,0x00,0x20,0x00,0x02,0x3a,0x80,0x18,
    0x71,0x38,0x2d,0x40,0x58,0x2c,0x45,0x00,0x56,0x51,0x21,0x00,0x00,0x1e,0x01,0x1d,
    0x80,0x18,0x71,0x1c,0x16,0x20,0x58,0x2c,0x25,0x00,0x56,0x51,0x21,0x00,0x00,0x9e,
    0x01,0x1d,0x00,0x72,0x51,0xd0,0x1e,0x20,0x6e,0x28,0x55,0x00,0x56,0x51,0x21,0x00,
    0x00,0x1e,0x8c,0x0a,0xd0,0x8a,0x20,0xe0,0x2d,0x10,0x10,0x3e,0x96,0x00,0x56,0x51,
    0x21,0x00,0x00,0x18,0x00,0x00,0x00,0xff,0x00,0x37,0x30,0x39,0x4e,0x54,0x58,0x52,
    0x37,0x30,0x37,0x39,0x34,0x0a,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x8c,
])

edid = bytearray(ORIGINAL_EDID)

# ┌──────────────────────────────────────────────────────────────────┐
# │ CUSTOM DTD: 2560x1080 @ 56 Hz with reduced blanking             │
# │                                                                  │
# │ HActive=2560  HBlank=80  (HFP=8, HSW=32, HBP=40)  HTotal=2640 │
# │ VActive=1080  VBlank=17  (VFP=3, VSW=5,  VBP=9)   VTotal=1097 │
# │ Pixel clock = 2640 × 1097 × 56 = 162,201,600 Hz ≈ 162.20 MHz  │
# │                                                                  │
# │ To adapt: calculate your clock = HTotal × VTotal × target_Hz    │
# │ Ensure clock < your TMDS limit (165 MHz for Type 1 DP++)        │
# └──────────────────────────────────────────────────────────────────┘
dtd_56hz = bytes([
    0x5C, 0x3F,              # pixel clock: 16220 × 10 kHz = 162.20 MHz
    0x00,                    # H active low 8 bits (2560 & 0xFF)
    0x50,                    # H blanking low 8 bits (80)
    0xA0,                    # H active high nibble (0xA) | H blank high nibble (0x0)
    0x38,                    # V active low 8 bits (1080 & 0xFF)
    0x11,                    # V blanking low 8 bits (17)
    0x40,                    # V active high nibble (0x4) | V blank high nibble (0x0)
    0x08,                    # H front porch (8 px)
    0x20,                    # H sync width (32 px)
    0x35,                    # V front porch (3) | V sync width (5)
    0x00,                    # upper bits (all zero)
    0xA1, 0x1C, 0x21,       # image size: 673 × 284 mm
    0x00, 0x00,              # no border
    0x18,                    # non-interlaced, separate sync, -HSync -VSync
])

# ── Patch 1: Replace base EDID DTD 1 (offset 0x36) ────────────────
edid[0x36:0x36+18] = dtd_56hz
edid[0x7F] = (256 - (sum(edid[:0x7F]) % 256)) % 256  # fix base checksum
print("  [OK] Base EDID DTD 1 → 2560x1080@56Hz (162.20 MHz)")

# ── Patch 2: Extend HDMI VSDB with max_tmds_clock ─────────────────
CTA = 0x80
dtd_off = edid[CTA + 2]  # byte offset where CTA DTDs start

# Find HDMI VSDB (tag type 3, OUI 00-0C-03)
pos = CTA + 4
vsdb_pos = vsdb_len = None
while pos < CTA + dtd_off:
    tag = edid[pos]
    btype, blen = (tag >> 5) & 7, tag & 0x1F
    if btype == 3 and blen >= 3:
        oui = edid[pos+1] | (edid[pos+2] << 8) | (edid[pos+3] << 16)
        if oui == 0x000C03:
            vsdb_pos, vsdb_len = pos, blen
            break
    pos += 1 + blen

if vsdb_pos is None:
    print("  ERROR: HDMI VSDB not found in CTA block"); sys.exit(1)

# Insert 2 bytes after VSDB data: flags (db[6]) + max_tmds_clock (db[7])
ins = vsdb_pos + 1 + vsdb_len
for i in range(0xFE, ins + 1, -1):  # shift bytes right by 2
    edid[i] = edid[i - 2]
edid[ins] = 0x00        # db[6]: flags (no DVI dual, no deep color)
edid[ins + 1] = 0x44    # db[7]: max_tmds_clock = 68 × 5 = 340 MHz
edid[vsdb_pos] = (3 << 5) | (vsdb_len + 2)  # update tag length
edid[CTA + 2] = dtd_off + 2                  # update DTD offset
print("  [OK] HDMI VSDB extended: max_tmds_clock = 340 MHz")

# ── Patch 3: Replace first CTA DTD with 56Hz version ──────────────
cta_dtd = CTA + edid[CTA + 2]
edid[cta_dtd:cta_dtd+18] = dtd_56hz
print("  [OK] CTA DTD 1 → 2560x1080@56Hz")

# Fix CTA checksum
edid[0xFF] = (256 - (sum(edid[0x80:0xFF]) % 256)) % 256
print("  [OK] Checksums recalculated")

# Write output
with open("/etc/edid/lg-ultrawide-2560x1080.bin", "wb") as f:
    f.write(edid)
print("  Saved: /etc/edid/lg-ultrawide-2560x1080.bin")
PYEOF

if [[ $? -ne 0 ]]; then
    echo "ERROR: EDID patching failed" >&2
    exit 1
fi

# ─── Step 2: Apply EDID override via debugfs ───────────────────────
echo ""
echo "[2/3] Applying EDID override via debugfs..."
cp "$EDID_FILE" "$DEBUGFS"
echo detect > /sys/class/drm/card1-"$CONNECTOR"/status
sleep 2

echo "  Modes now available:"
sort -u /sys/class/drm/card1-"$CONNECTOR"/modes | while read m; do echo "    $m"; done

if grep -q "2560x1080" /sys/class/drm/card1-"$CONNECTOR"/modes 2>/dev/null; then
    echo ""
    echo "  >>> 2560x1080 is now available <<<"
else
    echo ""
    echo "  FAILED: 2560x1080 not in mode list."
    echo "  Run with DRM debug to diagnose:"
    echo "    echo 0x04 | sudo tee /sys/module/drm/parameters/debug"
    echo "    echo detect | sudo tee /sys/class/drm/card1-$CONNECTOR/status"
    echo "    dmesg | grep -i 'clock\|prune\|2560'"
    exit 1
fi

# ─── Step 3: Create systemd service ───────────────────────────────
echo ""
echo "[3/3] Creating systemd service for boot persistence..."

cat > /etc/systemd/system/"$SERVICE_NAME".service << EOF
[Unit]
Description=Override HDMI EDID for ultrawide 2560x1080
After=systemd-modules-load.service
After=dev-dri-card1.device
ConditionPathExists=$DEBUGFS

[Service]
Type=oneshot
ExecStart=/bin/cp $EDID_FILE $DEBUGFS
ExecStartPost=/bin/sh -c 'sleep 1 && echo detect > /sys/class/drm/card1-$CONNECTOR/status'
RemainAfterExit=yes

[Install]
WantedBy=graphical.target
EOF

systemctl daemon-reload
systemctl enable "$SERVICE_NAME".service 2>/dev/null
echo "  Service '$SERVICE_NAME' enabled"

# ─── Done ──────────────────────────────────────────────────────────
echo ""
echo "============================================================"
echo "  Done! 2560x1080 is available."
echo ""
echo "  To activate in Hyprland, add to ~/.config/hypr/monitors.conf:"
echo ""
echo "  monitor = HDMI-A-1, modeline 162.20 2560 2568 2600 2640 1080 1083 1088 1097 -hsync -vsync, 0x0, 1"
echo ""
echo "  Or apply immediately:"
echo "  hyprctl keyword monitor 'HDMI-A-1,modeline 162.20 2560 2568 2600 2640 1080 1083 1088 1097 -hsync -vsync,0x0,1'"
echo "============================================================"
