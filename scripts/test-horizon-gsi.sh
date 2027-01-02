#!/usr/bin/env bash
# End-to-end CI test for the Meta Horizon OS one-tap preset.
#
# 1. Downloads the pinned LineageOS 24 base VM (SHA-256 checked).
# 2. Downloads the Horizon OS GSI ZIP from SourceForge (MD5 checked).
# 3. Unpacks both, lists the archive, converts a sparse image to raw, and
#    reads build.prop from the raw ext4 image with debugfs.
# 4. Patches GRUBENV with the app's own LineageGSIBootDefault Swift helper.
# 5. Boots QEMU with the same machine, firmware, disks and devices the app
#    uses for an Android VM with a GSI on vdc, and saves screenshots and logs.
#
# The report is written to <work>/report for upload as a CI artifact.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="${1:-$ROOT/horizon-ci}"
REPORT="$WORK/report"
SCREENS="$WORK/screens"
BASE_URL="https://github.com/jqssun/android-lineage-qemu/releases/download/v2026.11.29/UTM-VM-lineage-24.0-20261129-jqssun-virtio_arm64only.zip"
BASE_SHA256="a3f70a6fb2b354fe15a18daeaaeae55617d0436c5e4a1e40b710adf51fcc2480"
GSI_URL="https://downloads.sourceforge.net/project/mystic-gsi-updates/Oculus/Oculus-eureka-14-50912730063100520-AB-20250411-MysticGSI.zip?viasf=1"
GSI_MD5="dfe961c32816725e8b255df72bc01b4f"
FW_URL="https://deb.debian.org/debian/pool/main/e/edk2/qemu-efi-aarch64_2022.11-6+deb12u2_all.deb"

rm -rf "$WORK"
mkdir -p "$WORK/base" "$WORK/gsi" "$SCREENS" "$REPORT/screens"

echo "== 1. Download the LineageOS 24 base VM =="
curl -fL --retry 5 --retry-all-errors --retry-delay 3 --connect-timeout 30 \
  -o "$WORK/base.zip" "$BASE_URL"
echo "$BASE_SHA256  $WORK/base.zip" | sha256sum -c -
unzip -q -o "$WORK/base.zip" -d "$WORK/base"
rm -f "$WORK/base.zip"
find "$WORK/base" -maxdepth 3 -type f -printf '%10s %p\n' > "$WORK/base-files.txt"
cat "$WORK/base-files.txt"

VDISK="$(find "$WORK/base" -name vda.qcow2 -print -quit)"
VDB="$(find "$WORK/base" -name vdb.qcow2 -print -quit)"
VARS="$(find "$WORK/base" -name efi_vars.fd -print -quit)"
test -n "$VDISK" && test -n "$VDB" && test -n "$VARS"

echo "== 2. Download the Horizon OS GSI ZIP =="
download_gsi() {
  local urls=(
    "$GSI_URL"
    "https://gigenet.dl.sourceforge.net/project/mystic-gsi-updates/Oculus/Oculus-eureka-14-50912730063100520-AB-20250411-MysticGSI.zip?viasf=1"
    "https://gigenet.dl.sourceforge.net/project/mystic-gsi-updates/Oculus/Oculus-eureka-14-50912730063100520-AB-20250411-MysticGSI.zip"
    "https://sourceforge.net/projects/mystic-gsi-updates/files/Oculus/Oculus-eureka-14-50912730063100520-AB-20250411-MysticGSI.zip/download?use_mirror=gigenet"
  )
  local url
  for url in "${urls[@]}"; do
    echo "Trying: $url"
    rm -f "$WORK/horizon.zip" "$WORK/horizon-headers.txt"
    if curl -sS -L --retry 2 --retry-delay 2 --connect-timeout 30 --max-time 1800 \
      -A 'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Safari/537.36' \
      -e 'https://sourceforge.net/projects/mystic-gsi-updates/files/Oculus/' \
      -D "$WORK/horizon-headers.txt" -o "$WORK/horizon.zip" "$url"; then
      grep -Ei '^HTTP/|^content-type:|^content-length:|^location:|^cf-mitigated:' "$WORK/horizon-headers.txt" | tail -10 || true
      if [ -s "$WORK/horizon.zip" ] && [ "$(head -c 2 "$WORK/horizon.zip")" = "PK" ]; then
        echo "$GSI_MD5  $WORK/horizon.zip" | md5sum -c -
        return 0
      fi
      echo "Response is not a ZIP:"
      file "$WORK/horizon.zip" || true
      head -c 300 "$WORK/horizon.zip" || true
      echo
    else
      echo "Request failed:"
      grep -Ei '^HTTP/|^content-type:|^location:|^cf-mitigated:' "$WORK/horizon-headers.txt" 2>/dev/null | tail -10 || true
    fi
  done
  return 1
}
download_gsi
file "$WORK/horizon.zip"
ls -l "$WORK/horizon.zip"
unzip -l "$WORK/horizon.zip" | tee "$WORK/horizon-zip-list.txt"

echo "== 3. Unpack and inspect the raw image =="
unzip -q -o "$WORK/horizon.zip" -d "$WORK/gsi"
rm -f "$WORK/horizon.zip"
find "$WORK/gsi" -maxdepth 3 -type f -printf '%10s %p\n' | tee "$WORK/unpacked-files.txt"
GSI_SRC="$(find "$WORK/gsi" -type f -name '*.img' -printf '%s %p\n' | sort -nr | head -1 | cut -d' ' -f2-)"
if [ -z "$GSI_SRC" ] || [ ! -s "$GSI_SRC" ]; then
  echo "No .img file was found in the Horizon OS ZIP." >&2
  exit 1
fi
file "$GSI_SRC" | tee "$WORK/gsi-file.txt"
MAGIC="$(od -An -tx1 -N4 "$GSI_SRC" | tr -d ' \n')"
if [ "$MAGIC" = "3aff26ed" ]; then
  echo "The image is an Android sparse image. Converting to raw..."
  simg2img "$GSI_SRC" "$WORK/gsi/system.raw.img"
  GSI="$WORK/gsi/system.raw.img"
  rm -f "$GSI_SRC"
else
  GSI="$GSI_SRC"
fi
chmod 644 "$GSI"
stat -c '%s' "$GSI" > "$WORK/gsi-size.txt"
echo "Raw image bytes: $(cat "$WORK/gsi-size.txt")"
file "$GSI" | tee "$WORK/gsi-raw-file.txt"
python3 - "$GSI" <<'PY' | tee "$WORK/gsi-ext4.txt"
import sys
p = sys.argv[1]
with open(p, 'rb') as f:
    f.seek(1024)
    sb = f.read(1024)
magic = sb[0x38:0x3a]
print('superblock magic at 1024+0x38:', magic.hex())
if magic != b'\x53\xef':
    raise SystemExit('The raw image is not an ext4 filesystem')
print('ext4 superblock OK')
PY

DUMPED=""
for path in /system/build.prop /build.prop /system/system/build.prop /system/etc/prop.default /etc/prop.default /system/product/etc/build.prop /product/etc/build.prop /vendor/build.prop; do
  out="$WORK/build-prop$(echo "$path" | tr '/' '_').txt"
  debugfs -R "cat $path" "$GSI" > "$out" 2>/dev/null || true
  if grep -q 'ro\.build\.' "$out" 2>/dev/null; then
    cp "$out" "$WORK/build.prop"
    DUMPED="$path"
    break
  fi
done
if [ -z "$DUMPED" ]; then
  echo "build.prop was not found in the expected paths. Listing the image root:"
  debugfs -R 'ls -l /' "$GSI" > "$WORK/root-listing.txt" 2>&1 || true
  cat "$WORK/root-listing.txt"
  exit 1
fi
echo "Read build.prop from $DUMPED"
grep -E '^(ro\.product\.(brand|manufacturer|model|device|name)|ro\.build\.fingerprint|ro\.build\.version\.(release|sdk)|ro\.vros[^=]*|ro\.oculus[^=]*|ro\.boot\.hardware|ro\.treble[^=]*)=' "$WORK/build.prop" \
  | sort -u | tee "$WORK/horizon-props.txt" || true
grep -q 'ro\.product\.brand=oculus' "$WORK/build.prop"
grep -q 'ro\.build\.fingerprint=oculus/eureka/eureka:14/' "$WORK/build.prop"

{
  for d in /system/priv-app /system/app /system/product/priv-app /system/product/app /system_ext/priv-app /system_ext/app; do
    echo "== $d =="
    debugfs -R "ls -l $d" "$GSI" 2>/dev/null | grep -iE 'vr|horizon|oculus|vros|meta' || true
  done
} > "$WORK/horizon-packages.txt" || true
cat "$WORK/horizon-packages.txt"

echo "== 4. Patch the LineageOS GRUB default with the app helper =="
VARS_FMT="raw"
if [ "$(od -An -tx1 -N4 "$VARS" | tr -d ' \n')" = "514649fb" ]; then
  VARS_FMT="qcow2"
fi
echo "efi_vars.fd format: $VARS_FMT" | tee "$WORK/efi-vars-format.txt"

mkdir -p "$WORK/patch"
cat > "$WORK/patch/main.swift" <<'SWIFT'
import Foundation

let url = URL(fileURLWithPath: CommandLine.arguments[1])
do {
    let changed = try LineageGSIBootDefault.apply(toDiskAt: url)
    print("LineageGSIBootDefault changed=\(changed)")
} catch {
    fputs("LineageGSIBootDefault error: \(error)\n", stderr)
    exit(1)
}
SWIFT
swiftc -O "$ROOT/ePhone/Services/LineageGSIBootDefault.swift" "$WORK/patch/main.swift" \
  -o "$WORK/patch-lineage-gsi"
"$WORK/patch-lineage-gsi" "$VDISK" | tee "$WORK/grubenv-patch.txt"

echo "== 5. Download the bundled AArch64 UEFI firmware =="
curl -fL --retry 3 --connect-timeout 30 -o "$WORK/fw.deb" "$FW_URL"
mkdir -p "$WORK/fw"
( cd "$WORK/fw" && ar x "$WORK/fw.deb" && tar -xf data.tar.xz ./usr/share/AAVMF/AAVMF_CODE.fd )
cp "$WORK/fw/usr/share/AAVMF/AAVMF_CODE.fd" "$WORK/edk2-aarch64-code.fd"
rm -f "$WORK/fw.deb"
ls -l "$WORK/edk2-aarch64-code.fd"

echo "== 6. Boot QEMU with the app's Android VM + vdc layout =="
SERIAL="$WORK/serial.log"
QEMU_LOG="$WORK/qemu.log"
QMP_SOCK="$WORK/qmp.sock"
: > "$SERIAL"
: > "$QEMU_LOG"

CORES="$(nproc)"
if [ "$CORES" -gt 4 ]; then CORES=4; fi
CPU="max,pauth-impdef=on"

QEMU_ARGS=(
  -name "ePhone-Meta"
  -M virt
  -cpu "$CPU"
  -m 4096
  -smp "$CORES"
  -accel "tcg,thread=multi,tb-size=512"
  -display none
  -rtc base=utc
  -audiodev none,id=audio0
  -monitor none
  -qmp "unix:$QMP_SOCK,server=on,wait=off"
  -serial "file:$SERIAL"
  -drive "if=pflash,unit=0,format=raw,readonly=on,file=$WORK/edk2-aarch64-code.fd"
  -drive "if=pflash,unit=1,format=$VARS_FMT,file=$VARS"
  -drive "file=$VDISK,format=qcow2,if=none,id=primary,media=disk"
  -device "virtio-blk-device,drive=primary,bootindex=0"
  -drive "file=$VDB,format=qcow2,if=none,id=userdata,media=disk"
  -device "virtio-blk-device,drive=userdata,bootindex=1"
  -drive "file=$GSI,format=raw,if=none,id=vdc,media=disk"
  -device "virtio-blk-device,drive=vdc"
  -device "virtio-rng-pci"
  -netdev "user,id=net0"
  -device "virtio-net-pci,netdev=net0,romfile="
  -device "qemu-xhci,id=usb-bus"
  -device "usb-tablet,bus=usb-bus.0"
  -device "usb-kbd,bus=usb-bus.0"
  -device "virtio-gpu-pci,xres=1080,yres=2340"
)

start_qemu() {
  rm -f "$QMP_SOCK"
  qemu-system-aarch64 "${QEMU_ARGS[@]}" > "$QEMU_LOG" 2>&1 &
  QEMU_PID=$!
  for _ in $(seq 1 40); do
    if [ -S "$QMP_SOCK" ]; then return 0; fi
    if ! kill -0 "$QEMU_PID" 2>/dev/null; then return 1; fi
    sleep 0.5
  done
  return 1
}

if ! start_qemu; then
  cat "$QEMU_LOG"
  if grep -q 'pauth-impdef' "$QEMU_LOG"; then
    echo "Retrying with -cpu max"
    CPU="max"
    QEMU_ARGS=( -name "ePhone-Meta" -M virt -cpu "$CPU" "${QEMU_ARGS[@]:6}" )
    start_qemu || { cat "$QEMU_LOG"; exit 1; }
  else
    exit 1
  fi
fi
echo "QEMU PID $QEMU_PID started with CPU $CPU, $CORES cores, 4096 MB RAM"

screendump() {
  local out="$1"
  local ppm="${out%.png}.ppm"
  rm -f "$ppm" "$out"
  if ! python3 - "$QMP_SOCK" "$ppm" <<'PY'
import json, socket, sys
path, filename = sys.argv[1], sys.argv[2]
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.settimeout(20)
s.connect(path)
f = s.makefile("rwb")
f.readline()
def cmd(obj):
    f.write((json.dumps(obj) + "\n").encode())
    f.flush()
    while True:
        line = f.readline()
        if not line:
            raise SystemExit("QMP connection closed")
        msg = json.loads(line)
        if "return" in msg or "error" in msg:
            if "error" in msg:
                raise SystemExit("QMP error: %s" % (msg["error"],))
            return msg
cmd({"execute": "qmp_capabilities"})
cmd({"execute": "screendump", "arguments": {"filename": filename}})
PY
  then
    return 1
  fi
  if [ -s "$ppm" ]; then
    if command -v convert >/dev/null 2>&1 && convert "$ppm" "$out" 2>/dev/null; then
      rm -f "$ppm"
    else
      mv "$ppm" "${out%.png}.ppm"
    fi
  fi
}

START="$(date +%s)"
for t in 5 15 30 45 60 90 120 180 240 300 360 420 480 540 600 660 720 780 840 900 960 1020 1080 1140 1200; do
  while [ $(( $(date +%s) - START )) -lt "$t" ]; do
    if ! kill -0 "$QEMU_PID" 2>/dev/null; then break; fi
    sleep 5
  done
  if ! kill -0 "$QEMU_PID" 2>/dev/null; then
    echo "QEMU exited before t=${t}s"
    break
  fi
  stamp="$(printf '%04d' "$t")"
  screendump "$SCREENS/shot-${stamp}s.png" || echo "screendump at ${t}s failed"
  echo "t=${t}s serial_lines=$(wc -l < "$SERIAL")"
done

screendump "$SCREENS/final.png" || true
echo "== 7. Stop QEMU and collect the report =="
python3 - "$QMP_SOCK" <<'PY' 2>/dev/null || true
import json, socket, sys
try:
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.settimeout(5)
    s.connect(sys.argv[1])
    f = s.makefile("rwb")
    f.readline()
    f.write(b'{"execute":"qmp_capabilities"}\n'); f.flush(); f.readline()
    f.write(b'{"execute":"quit"}\n'); f.flush()
except Exception:
    pass
PY
sleep 2
if kill -0 "$QEMU_PID" 2>/dev/null; then kill -TERM "$QEMU_PID" 2>/dev/null || true; fi
wait "$QEMU_PID" 2>/dev/null || true

cp "$SCREENS/"* "$REPORT/screens/" 2>/dev/null || true
for f in serial.log qemu.log build.prop horizon-props.txt horizon-packages.txt \
         horizon-zip-list.txt unpacked-files.txt gsi-size.txt gsi-file.txt \
         gsi-raw-file.txt gsi-ext4.txt grubenv-patch.txt efi-vars-format.txt \
         base-files.txt; do
  cp "$WORK/$f" "$REPORT/" 2>/dev/null || true
done
grep -iE 'horizon|oculus|eureka|vros|gsi|android|init:|kernel panic|panic|error|fail' "$SERIAL" \
  | tail -300 > "$REPORT/serial-key-lines.txt" || true
ls -lh "$REPORT" "$REPORT/screens" | tee "$REPORT/listing.txt"
echo "Horizon OS GSI CI test finished. Inspect the horizon-gsi-report artifact."
