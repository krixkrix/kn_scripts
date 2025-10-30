#!/usr/bin/env bash
#
# shrink_sd_to_imgb.sh
#
# Safely rebuild a smaller SD card image from an existing SD card
#
# Usage:
#   sudo bash shrink_sd_to_img.sh /dev/sda new-minimal.img 10G


set -euo pipefail
IFS=$'\n\t'

# ---------- helper functions ----------
pause_continue() {
  read -rp "Continue to next step? [Y/n]: " answer
  [[ "${answer:-Y}" =~ ^[Yy]$ ]] || { echo "Aborted."; exit 1; }
}

headline() {
  echo -e "\n============================================================"
  echo ">>> $1"
  echo "============================================================"
}

verify_cmd() {
  if ! command -v "$1" &>/dev/null; then
    echo "Error: required command '$1' not found. Install it first."; exit 1
  fi
}

# ---------- sanity checks ----------
for cmd in parted losetup mkfs.vfat mkfs.ext4 rsync blkid tune2fs e2fsck resize2fs; do
  verify_cmd "$cmd"
done

if [[ $EUID -ne 0 ]]; then
  echo "Please run this script with sudo or as root."
  exit 1
fi

SRC_DEV=${1:-/dev/sda}
NEW_IMG=${2:-new-minimal.img}
NEW_SIZE=${3:-10G}

headline "0) Pre-checks and cleanup"
echo "Source device: $SRC_DEV"
echo "Target image:  $NEW_IMG"
echo "Target size:  $NEW_SIZE"
lsblk "$SRC_DEV"
echo
echo "Ensure that no partitions from $SRC_DEV are mounted."
mount | grep "$SRC_DEV" || echo "No active mounts."
pause_continue

# ---------- STEP 1 ----------
headline "1) Create $NEW_SIZE empty image and attach loop device"
truncate -s $NEW_SIZE "$NEW_IMG"
LOOP=$(losetup --show -f "$NEW_IMG")
echo "Attached loop device: $LOOP"

parted -s "$LOOP" mklabel msdos
parted -s "$LOOP" mkpart primary fat32 1MiB 513MiB
parted -s "$LOOP" mkpart primary ext4 513MiB 100%
parted -s "$LOOP" set 1 boot on
partprobe "$LOOP"

echo "Partition layout:"
lsblk "$LOOP"
if [[ ! -e "${LOOP}p1" || ! -e "${LOOP}p2" ]]; then
  echo "Error: partitions not detected under ${LOOP}p1 and ${LOOP}p2"
  losetup -d "$LOOP"; exit 1
fi
pause_continue

# ---------- STEP 2 ----------
headline "2) Format new partitions"
mkfs.vfat -F32 -n BOOT "${LOOP}p1"
mkfs.ext4 -F -L rootfs "${LOOP}p2"
pause_continue

# ---------- STEP 3 ----------
headline "3) Mount source and destination partitions"
mkdir -p /mnt/src_boot /mnt/src_root /mnt/dst_boot /mnt/dst_root

mount "${SRC_DEV}1" /mnt/src_boot
mount "${SRC_DEV}2" /mnt/src_root
mount "${LOOP}p1" /mnt/dst_boot
mount "${LOOP}p2" /mnt/dst_root

df -h /mnt/src_root /mnt/dst_root
pause_continue

# ---------- STEP 4 ----------
headline "4) Rsync copy of root filesystem (excluding volatile data)"
rsync -aAXHv --numeric-ids --progress \
  --exclude={"/dev/*","/proc/*","/sys/*","/tmp/*","/run/*","/mnt/*","/media/*","/lost+found","/var/tmp/*","/var/cache/apt/archives/*","/swapfile"} \
  /mnt/src_root/ /mnt/dst_root/

echo "Copying /boot contents..."
sudo rsync -aHAX --no-owner --no-group --info=progress2 /mnt/src_boot/ /mnt/dst_boot/
pause_continue

# ---------- STEP 5 ----------
headline "5) Prepare essential directories and verify"
mkdir -p /mnt/dst_root/{dev,proc,sys,run,tmp}
chmod 1777 /mnt/dst_root/tmp
echo "Directory structure ready."
pause_continue

# ---------- STEP 6 ----------
headline "6) Filesystem check and resize on new image"
umount /mnt/dst_root || true
echo "Running e2fsck..."
e2fsck -fy "${LOOP}p2"
echo "Expanding filesystem to fill partition..."
resize2fs "${LOOP}p2"
mount "${LOOP}p2" /mnt/dst_root
echo "Filesystem check and resize done. You can verify with 'df -h /mnt/dst_root'"
pause_continue

# ---------- STEP 7 ----------
headline "7) Update fstab and boot configuration safely"
NEW_BOOT_UUID=$(blkid -s UUID -o value "${LOOP}p1" || true)
NEW_ROOT_UUID=$(blkid -s UUID -o value "${LOOP}p2" || true)
NEW_BOOT_PARTUUID=$(blkid -s PARTUUID -o value "${LOOP}p1" || true)
NEW_ROOT_PARTUUID=$(blkid -s PARTUUID -o value "${LOOP}p2" || true)

if [[ -z "$NEW_BOOT_PARTUUID" || -z "$NEW_ROOT_PARTUUID" ]]; then
  echo "Error: could not read new PARTUUIDs. Aborting for safety."
  losetup -d "$LOOP"; exit 1
fi

echo "New image PARTUUIDs:"
echo "  Boot: $NEW_BOOT_PARTUUID"
echo "  Root: $NEW_ROOT_PARTUUID"

echo "Updating /etc/fstab..."
FSTAB=/mnt/dst_root/etc/fstab
if grep -q "PARTUUID=" "$FSTAB"; then
  sed -i -E "s#PARTUUID=[A-Za-z0-9-]+-01#PARTUUID=${NEW_BOOT_PARTUUID}#; s#PARTUUID=[A-Za-z0-9-]+-02#PARTUUID=${NEW_ROOT_PARTUUID}#" "$FSTAB"
else
  echo "PARTUUID entries not found — adding new minimal fstab."
  cat <<EOF >"$FSTAB"
proc            /proc           proc    defaults          0       0
PARTUUID=${NEW_BOOT_PARTUUID}  /boot/firmware  vfat    defaults          0       2
PARTUUID=${NEW_ROOT_PARTUUID}  /               ext4    defaults,noatime  0       1
EOF
fi

echo "fstab now contains:"
grep -v '^#' "$FSTAB"

echo "Updating cmdline.txt (if PARTUUID present)..."
CMDLINE=/mnt/dst_boot/cmdline.txt
if grep -q "PARTUUID=" "$CMDLINE"; then
  sed -i -E "s#PARTUUID=[A-Za-z0-9-]+-02#PARTUUID=${NEW_ROOT_PARTUUID}#" "$CMDLINE"
  echo "cmdline.txt updated with new root PARTUUID."
else
  echo "cmdline.txt uses /dev/mmcblk0p2 — no change needed."
fi
pause_continue

# ---------- STEP 8 ----------
headline "8) Final sync, unmount and detach"
sync
umount /mnt/src_boot /mnt/src_root /mnt/dst_boot /mnt/dst_root 2>/dev/null || true
losetup -d "$LOOP"

echo "Done! The new image '$NEW_IMG' is ready."
echo "You can verify its partitions using:"
echo "  fdisk -l $NEW_IMG"
echo
echo "Optional step: shrink and auto-resize at boot:  sudo pishrink.sh $NEW_IMG"
echo "Next steps: flash it to an SD card (of sufficient size) and boot."
echo "============================================================"
