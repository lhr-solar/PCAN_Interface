#!/usr/bin/env bash
# Build a platform test from 2027-Firmware and flash it to the dev board.
#
#   ./flash_board.sh                 # pcan_link test over USB (boot switch)
#   ./flash_board.sh --stlink        # same, through an ST-Link (no switch needed)
#   ./flash_board.sh blinky          # any test in firmware/platform/tests/Src/<name>_test.c
#
# Then run: bustest
set -euo pipefail

TEST=pcan_link
METHOD=usb
for arg in "$@"; do
    case "$arg" in
        --stlink) METHOD=stlink ;;
        -h|--help) sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        -*) echo "Unknown option $arg (try --help)"; exit 1 ;;
        *) TEST="$arg" ;;
    esac
done

REPO="$(cd "$(dirname "$0")/../2027-Firmware" && pwd)"
SRC="$REPO/firmware/platform/tests/Src/${TEST}_test.c"
MAP="$REPO/firmware/platform/build/App.map"
[[ -f "$SRC" ]] || { echo "No test called $TEST ($SRC not found)"; exit 1; }

dfu_present() {   # STM32 bootloader, USB 0483:df11
    if command -v ioreg >/dev/null; then
        ioreg -p IOUSB -l -w0 | grep -q '"USB Product Name" = "DFU in FS Mode"'
    else
        for d in /sys/bus/usb/devices/*; do
            [[ "$(cat "$d/idVendor" 2>/dev/null)" == 0483 && "$(cat "$d/idProduct" 2>/dev/null)" == df11 ]] && return 0
        done
        return 1
    fi
}

# Run a make target in the firmware's nix shell with its output in $LOG. If it fails, show the
# end of the output and stop, so a failed step never falls through to flashing.
LOG="$(mktemp "${TMPDIR:-/tmp}/flash_board.XXXXXX")"
run_step() {
    if ! (cd "$REPO" && nix develop -c bash -c "cd firmware/platform && $2") >"$LOG" 2>&1; then
        grep -v -E "^warning: Git tree|nix_hook|^Dev environment|^ARM cross" "$LOG" | tail -25
        echo
        echo "$1 failed. Nothing was flashed. Full output: $LOG"
        exit 1
    fi
}

echo "== Building $TEST"
run_step "The build" "make TEST=$TEST"
grep -v "^warning: Git tree" "$LOG" | grep -E "error|warning:" || true
# build/ keeps the last binary, whatever test it was: make sure this one is the test asked for.
grep -qF "tests/Src/${TEST}_test.c" "$MAP" 2>/dev/null || {
    echo "The build finished, but App.bin is not the $TEST test. Nothing was flashed."
    echo "Full output: $LOG"
    exit 1
}

if [[ "$METHOD" == stlink ]]; then
    echo "== Flashing through the ST-Link"
    run_step "Flashing" "make flash"
    tail -5 "$LOG"
    echo
    echo "Done. The board resets and runs the test (if the boot switch is on BOOT, flip it to"
    echo "NORMAL and press reset). Then: bustest"
    exit 0
fi

if ! dfu_present; then
    echo
    echo "== Put the board in boot mode:"
    echo "   1. Flip the boot switch to BOOT."
    echo "   2. Press reset (or unplug and replug the board's USB)."
    echo "   Waiting for it to appear..."
    until dfu_present; do sleep 0.5; done
fi

echo "== Flashing over USB"
run_step "Flashing" "make flash-usb"
grep -E "Device name|File download complete|verified|✅" "$LOG" || true
grep -q "Download verified successfully" "$LOG" || {
    echo "The flash did not verify. Full output: $LOG"
    exit 1
}

echo
echo "== Flashed. To start it:"
echo "   1. Flip the boot switch back to NORMAL."
echo "   2. Press reset."
echo "   Waiting for the board to leave the bootloader..."
# Gone for 2 s in a row: a reset with the switch still on BOOT drops off USB only briefly.
gone=0
while (( gone < 4 )); do
    if dfu_present; then gone=0; else gone=$((gone + 1)); fi
    sleep 0.5
done
echo
echo "== The board is running $TEST. Now: bustest"
