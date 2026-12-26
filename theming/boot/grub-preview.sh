# hydrix-grub-preview: boot the installed GRUB menu in a throwaway QEMU and save a screenshot.
#
# Copies /boot (grub.cfg, the theme, the wal override, fonts; not kernels/ or EFI/) into a
# disk image whose FAT volume has the ESP's UUID, so grub.cfg's `search --fs-uuid` finds it as
# it does at boot. grub.cfg's timeouts become -1 in the copy so the menu stays up; nothing else
# changes. /boot itself is only read. Set by the Nix wrapper: OVMF (firmware file), GRUB_EFI
# (grub package with x86_64-efi), MODE (gfxmodeEfi, WIDTHxHEIGHT).

usage() {
  echo "usage: hydrix-grub-preview [--boot DIR] [--out FILE.png] [--wait SECONDS] [--no-open]" >&2
  exit 2
}

boot=/boot
out=${XDG_CACHE_HOME:-$HOME/.cache}/hydrix/grub-preview.png
wait_max=60
open=1
while [ $# -gt 0 ]; do
  case $1 in
    --boot) [ $# -ge 2 ] || usage; boot=$2; shift 2 ;;
    --out) [ $# -ge 2 ] || usage; out=$2; shift 2 ;;
    --wait) [ $# -ge 2 ] || usage; wait_max=$2; shift 2 ;;
    --no-open) open=; shift ;;
    *) usage ;;
  esac
done

tmp=$(mktemp -d)
qemu_pid=
cleanup() {
  [ -n "$qemu_pid" ] && kill "$qemu_pid" 2>/dev/null
  rm -rf "$tmp"
}
trap cleanup EXIT
mkdir -p "$tmp/esp"

# The ESP is readable by root only on most installs (fmask=0077).
copy() { tar -C "$boot" --exclude=./kernels --exclude=./EFI -cf - .; }
if [ -r "$boot/grub/grub.cfg" ]; then
  copy | tar -C "$tmp/esp" -xf -
else
  echo "Reading $boot needs root (sudo):"
  sudo tar -C "$boot" --exclude=./kernels --exclude=./EFI -cf - . | tar -C "$tmp/esp" -xf -
fi
cfg=$tmp/esp/grub/grub.cfg
[ -f "$cfg" ] || { echo "hydrix-grub-preview: no grub/grub.cfg in $boot" >&2; exit 1; }
chmod -R u+rwX "$tmp/esp"
sed -i -E 's/^([[:space:]]*set timeout=)[0-9-]+/\1-1/' "$cfg"

uuid=$(grep -m1 -oE -- '--fs-uuid [0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}' "$cfg" | cut -d' ' -f2 || true)
if [ -z "$uuid" ]; then
  echo "hydrix-grub-preview: grub.cfg does not search a FAT /boot by UUID; only that layout is supported" >&2
  exit 1
fi

# GRUB from this system's build, with the modules grub.cfg loads built in.
mkdir -p "$tmp/esp/EFI/BOOT"
rm -rf "$tmp/esp/grub/x86_64-efi"
cp -r --no-preserve=mode "$GRUB_EFI/lib/grub/x86_64-efi" "$tmp/esp/grub/"
cat > "$tmp/early.cfg" <<EOF
search --no-floppy --fs-uuid --set=root $uuid
set prefix=(\$root)/grub
EOF
grub-mkimage -O x86_64-efi -d "$GRUB_EFI/lib/grub/x86_64-efi" -p /grub -c "$tmp/early.cfg" \
  -o "$tmp/esp/EFI/BOOT/BOOTX64.EFI" \
  part_gpt part_msdos fat search search_fs_uuid normal configfile test echo loadenv \
  efi_gop efi_uga all_video video_bochs gfxterm gfxterm_background gfxmenu font png jpeg

# GPT disk, one ESP partition at 1 MiB carrying the same volume ID.
part=$(($(du -sm "$tmp/esp" | cut -f1) + 48))
truncate -s "$((part + 2))M" "$tmp/disk.img"
printf 'label: gpt\nstart=2048, size=%s, type=uefi\n' $((part * 2048)) | sfdisk -q "$tmp/disk.img"
# The count leaves the backup GPT alone; mkfs notes the spare space, which is expected.
mkfs.vfat -F 32 --offset 2048 -i "${uuid//-/}" "$tmp/disk.img" $((part * 1024)) 2>&1 \
  | { grep -v -e 'block count mismatch' -e '^mkfs.fat' || true; } >&2
MTOOLS_SKIP_CHECK=1 mcopy -s -i "$tmp/disk.img@@1M" "$tmp/esp"/* ::

w=${MODE%x*}
h=${MODE#*x}
case $w$h in *[!0-9]*) w=1920 h=1080 ;; esac
accel=tcg
[ -w /dev/kvm ] && accel=kvm
# The desktop's LD_LIBRARY_PATH can point QEMU at libraries from another glibc.
env -u LD_LIBRARY_PATH qemu-system-x86_64 -machine q35,accel=$accel -m 512 -nodefaults \
  -bios "$OVMF" -drive "file=$tmp/disk.img,format=raw,if=virtio" \
  -device "VGA,edid=on,xres=$w,yres=$h,vgamem_mb=64" -display none -net none \
  -monitor "unix:$tmp/mon,server=on,wait=off" 2>"$tmp/qemu.log" &
qemu_pid=$!

# The menu is drawn once and then holds still: wait for three identical frames.
echo "Booting GRUB in QEMU ($accel, ${w}x$h)..."
prev='' same=0
for _ in $(seq "$wait_max"); do
  sleep 1
  kill -0 "$qemu_pid" 2>/dev/null || { echo "hydrix-grub-preview: QEMU exited:" >&2; cat "$tmp/qemu.log" >&2; exit 1; }
  printf 'screendump %s\n' "$tmp/shot.ppm" | socat - "UNIX-CONNECT:$tmp/mon" >/dev/null 2>&1 || continue
  [ -s "$tmp/shot.ppm" ] || continue
  sum=$(md5sum < "$tmp/shot.ppm")
  if [ "$sum" = "$prev" ]; then same=$((same + 1)); else same=0; fi
  prev=$sum
  [ "$same" -ge 2 ] && break
done
[ "$same" -ge 2 ] || echo "hydrix-grub-preview: the screen kept changing; saving the last frame" >&2

kill "$qemu_pid" 2>/dev/null || true
wait "$qemu_pid" 2>/dev/null || true
qemu_pid=

mkdir -p "$(dirname "$out")"
magick "$tmp/shot.ppm" "$out"
got=$(magick identify -format '%wx%h' "$out")
echo "GRUB menu as it boots: $out ($got)"
[ "$got" = "${w}x$h" ] || echo "Note: GRUB drew at $got, not $MODE; the firmware here lacks that mode." >&2
if [ -n "$open" ] && [ -n "${WAYLAND_DISPLAY:-}" ]; then
  echo "Showing it fullscreen; any key or click closes it."
  hydrix-grub-preview-view "$out"
fi
