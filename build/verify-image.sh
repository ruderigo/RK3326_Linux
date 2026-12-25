#!/bin/bash
# Checks on a built image that need no handheld:
#   verify-image.sh <image> <upstream dir> <kernel 5.10|4.4>
# It cannot show that the image starts on a handheld; it shows that the
# pieces a start depends on are where they have to be.
set -euo pipefail
IMG=$1; UP=$2; KERNEL=$3
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail() { echo "VERIFY FAILED: $*" >&2; exit 1; }
ok() { echo "  ok  $*"; }

echo "=== Verify $IMG"
# boot chain at its fixed sectors
for pair in idbloader.img:64 uboot.img:16384 trust.img:24576; do
    f=${pair%%:*}; seek=${pair##*:}; size=$(stat -c %s "$UP/uboot/$f")
    cmp -s <(dd if="$IMG" bs=512 skip=$seek status=none | head -c "$size") "$UP/uboot/$f" || fail "$f is not at sector $seek"
    ok "$f at sector $seek"
done
[ $(( 64 * 512 + $(stat -c %s "$UP/uboot/idbloader.img") )) -le $(( 16384 * 512 )) ] || fail "idbloader overlaps uboot"

# partition table
read -r P1S P1N P1T < <(sfdisk -d "$IMG" | sed -n 's/.*img1 : start= *\([0-9]*\), size= *\([0-9]*\), type=\([0-9a-f]*\).*/\1 \2 \3/p')
read -r P2S P2N P2T < <(sfdisk -d "$IMG" | sed -n 's/.*img2 : start= *\([0-9]*\), size= *\([0-9]*\), type=\([0-9a-f]*\).*/\1 \2 \3/p')
[ "$P1S" = 32768 ] && [ "$P1T" = b ] || fail "partition 1 is not FAT32 at 16 MiB (start=$P1S type=$P1T)"
[ "$P2S" = $(( P1S + P1N )) ] && [ "$P2T" = 83 ] || fail "partition 2 does not follow partition 1"
[ $(( (P2S + P2N) * 512 )) -eq "$(stat -c %s "$IMG")" ] || fail "partition 2 does not end at the end of the image"
ok "partitions: BOOT ${P1N}s at ${P1S}s, system ${P2N}s at ${P2S}s"

# boot partition
dd if="$IMG" of="$T/boot.img" bs=512 skip="$P1S" count="$P1N" status=none
fsck.vfat -n "$T/boot.img" >/dev/null || fail "FAT filesystem check"
mcopy -i "$T/boot.img" ::boot.ini "$T/boot.ini"
head -n 1 "$T/boot.ini" | grep -q '^odroidgoa-uboot-config' || fail "boot.ini does not start with the u-boot marker"
grep -q '^booti \${loadaddr} - \${dtb_loadaddr}' "$T/boot.ini" || fail "boot.ini does not start the kernel without a ramdisk"
grep -q 'root=/dev/mmcblk0p2' "$T/boot.ini" || fail "boot.ini does not name the system partition"
grep -q 'loglevel=4 console=tty1"' "$T/boot.ini" || fail "boot.ini does not keep routine kernel messages off the screen"
while read -r f; do
    mcopy -i "$T/boot.img" "::$f" "$T/loaded" 2>/dev/null || fail "boot.ini loads $f, which is not on the boot partition"
    [ -s "$T/loaded" ] || fail "$f is empty"
    ok "boot.ini loads $f ($(stat -c %s "$T/loaded") bytes)"
    case $f in
        Image) src="$UP/boot/dArkOS/consoles/kernel/$([ "$KERNEL" = 5.10 ] && echo 5.10 || echo original)/Image"
               cmp -s "$T/loaded" "$src" || fail "Image is not the $KERNEL kernel" ;;
        *.dtb) [ "$(head -c 4 "$T/loaded" | od -An -tx1 | tr -d ' ')" = d00dfeed ] || fail "$f is not a device tree" ;;
    esac
    rm -f "$T/loaded"
done < <(sed -n 's/^load mmc 1:1 \${[a-z_]*} \(.*\)$/\1/p' "$T/boot.ini" | tr -d '\r')
# our device tree changes are in the tree the card starts
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
mcopy -i "$T/boot.img" ::rk-device.txt "$T/rk-device.txt"
# the boot logo: ours, in the only format u-boot shows (a BMP that is not
# compressed, 24 bits), and the size of the panel of the handheld the image starts on
mcopy -i "$T/boot.img" ::logo.bmp "$T/logo.bmp" 2>/dev/null || fail "no logo.bmp on the boot partition"
LOGO_DIR=$(mcopy -i "$T/boot.img" ::consoles/logos.txt - | awk -F'|' -v c="$(mcopy -i "$T/boot.img" ::rk-device.txt - | sed -n 's/^console=//p' | tr -d '\r')" '$1==c {print $2; exit}')
[ -n "$LOGO_DIR" ] && [ -f "$UP/boot/dArkOS/consoles/$LOGO_DIR/logo.bmp" ] || fail "no logo folder known for this image's handheld"
python3 - "$T/logo.bmp" "$UP/boot/dArkOS/consoles/$LOGO_DIR/logo.bmp" <<'PY' || fail "the boot logo is not ours in the panel's size, or not a plain 24-bit BMP"
import struct, sys
def head(p):
    b = open(p, "rb").read()
    return b[:2], struct.unpack("<iiHHI", b[18:34]), b
(m1, (w1, h1, _, bpp1, comp1), ours), (m2, (w2, h2, _, _, _), stock) = head(sys.argv[1]), head(sys.argv[2])
sys.exit(0 if m1 == b"BM" and (w1, h1) == (w2, h2) and bpp1 == 24 and comp1 == 0 and ours != stock else 1)
PY
ok "boot logo: ours, a plain 24-bit BMP in the size of $LOGO_DIR"
CONSOLE=$(sed -n 's/^console=//p' "$T/rk-device.txt" | tr -d '\r')
DTB=$(sed -n 's/^load mmc 1:1 \${dtb_loadaddr} \(.*\)$/\1/p' "$T/boot.ini" | tr -d '\r' | head -n 1)
mcopy -i "$T/boot.img" "::$DTB" "$T/started.dtb"
while IFS='|' read -r console action node prop value; do
    console=$(echo "$console" | xargs); action=$(echo "$action" | xargs)
    node=$(echo "$node" | xargs); prop=$(echo "$prop" | xargs); value=$(echo "${value:-}" | xargs)
    scope=; case $console in *@*) scope=${console##*@}; console=${console%@*} ;; esac
    [ "$console" = "$CONSOLE" ] || continue
    [ -z "$scope" ] || [ "$scope" = "$KERNEL" ] || continue
    if [ "$action" = set-u32 ]; then
        got=$(fdtget -t u "$T/started.dtb" "$node" "$prop" 2>/dev/null) || fail "$DTB has no $prop in $node"
        [ "$got" = "$value" ] || fail "$DTB: $prop is $got, not $value"
        ok "$DTB: $prop is $value"
    elif [ "$action" = set-last-cell ]; then
        got=$(fdtget -t u "$T/started.dtb" "$node" "$prop" 2>/dev/null) || fail "$DTB has no $prop in $node"
        [ "${got##* }" = "$value" ] || fail "$DTB: the last cell of $prop is ${got##* }, not $value"
        ok "$DTB: the last cell of $prop is $value"
    else
        fdtget "$T/started.dtb" "$node" "$prop" >/dev/null 2>&1 && fail "$DTB still has $prop in $node"
        ok "$DTB: $prop is not in $node"
    fi
done < <(grep -vE '^[[:space:]]*(#|$)' "$HERE/dtb-fixes.txt")
for f in wifi.txt README.txt hostname.txt rk-device.txt consoles/logos.txt consoles/names.txt consoles/rk-boot-select fallback-4.4/boot.ini fallback-4.4/Image; do
    mdir -i "$T/boot.img" "::$f" >/dev/null 2>&1 || fail "missing on the boot partition: $f"
done
ok "settings files and the 4.4 fallback set are on the boot partition"

# system partition
dd if="$IMG" of="$T/root.img" bs=512 skip="$P2S" count="$P2N" status=none
e2fsck -fn "$T/root.img" >/dev/null 2>&1 || fail "ext4 filesystem check"
FEAT=$(dumpe2fs -h "$T/root.img" 2>/dev/null | sed -n 's/^Filesystem features: *//p')
for bad in orphan_file metadata_csum_seed; do
    case " $FEAT " in *" $bad "*) fail "ext4 feature $bad is on: kernels 4.4 and 5.10 cannot mount it" ;; esac
done
ok "ext4 features: $FEAT"
has() { debugfs -R "stat $1" "$T/root.img" 2>/dev/null | grep -q '^Inode:'; }
# "|| true": with pipefail, "filecat X | grep -q Y" failed whenever grep found
# its line and left before debugfs had written the rest of the file (the
# writer is then stopped by the closed pipe, and the whole check read as
# "not found"). Whether the text is there is grep's answer alone.
filecat() { debugfs -R "cat $1" "$T/root.img" 2>/dev/null || true; }
KVER=$([ "$KERNEL" = 5.10 ] && echo 5.10.252-arkos4clone || echo 4.4.189)
for p in /usr/lib/systemd/systemd /usr/sbin/sshd /usr/sbin/NetworkManager /usr/sbin/sfdisk /usr/sbin/mkfs.ext4 \
         /usr/local/sbin/rk-firstboot /usr/local/sbin/rk-bootcfg /usr/local/sbin/rk-boot-select /usr/local/sbin/rk-data-partition /usr/local/sbin/rk-share /usr/lib/rk/bootlogo.py /usr/share/rk/boot-logo/logo.jpg /usr/share/rk/boot-logo/turns.txt /usr/lib/rk/migrations/0004-boot-logo.sh /usr/local/bin/rk-paths /usr/sbin/mkfs.exfat /usr/sbin/resize2fs /share /etc/systemd/system/sysinit.target.wants/rk-share.service /usr/local/sbin/rk-wifi /usr/local/sbin/rk-scan /usr/local/sbin/rk-tools /usr/local/sbin/rk-apps /usr/local/sbin/rk-pkg /usr/local/sbin/rk-update /usr/local/sbin/rk-migrate /usr/local/sbin/rk-fingerprint \
         /usr/lib/rk/migrations/0001-state-to-data.sh \
         /etc/fstab /etc/hostname /home/ark /boot /data \
         /usr/lib/modules/$KVER/modules.dep /usr/lib/modules/4.4.189/modules.dep \
         /etc/systemd/system/multi-user.target.wants/rk-firstboot.service \
         /etc/systemd/system/multi-user.target.wants/rk-bootcfg.service \
         /etc/systemd/system/multi-user.target.wants/rk-audio.service /usr/local/sbin/rk-audio \
         /etc/systemd/system/multi-user.target.wants/rk-audiod.service /usr/local/sbin/rk-audiod \
         /etc/systemd/system/multi-user.target.wants/rk-mouse.service /usr/local/sbin/rk-mouse \
         /etc/systemd/system/multi-user.target.wants/rk-migrate.service \
         /etc/systemd/system/multi-user.target.wants/rk-battery.service /usr/local/sbin/rk-battery \
         /usr/local/sbin/rk-remote /usr/lib/rk/migrations/0005-safe-defaults.sh /usr/local/sbin/rk-region /usr/share/zoneinfo/zone1970.tab /usr/local/sbin/rk-reset \
         /usr/local/sbin/rk-perf /usr/lib/rk-gpu/libEGL.so /usr/lib/rk-gpu/libGLESv2.so /usr/lib/rk/migrations/0006-core-libraries.sh /usr/lib/rk/migrations/0007-stump-on-data.sh \
         /etc/systemd/system/multi-user.target.wants/NetworkManager.service \
         /etc/systemd/system/multi-user.target.wants/rkshell.service \
         /usr/lib/python3/dist-packages/rkshell/__main__.py /usr/lib/python3/dist-packages/rkshell/backends/device.py \
         /usr/lib/python3/dist-packages/pygame /usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf \
         /usr/lib/python3/dist-packages/pyte /usr/lib/python3/dist-packages/rkshell/pages/terminal.py /usr/bin/nmap \
         /etc/sudoers.d/rkshell /etc/udev/rules.d/90-rk-backlight.rules /usr/share/rk/apps \
         /usr/lib/rk-gpu/libmali.so /usr/lib/rk-gpu/libSDL2-2.0.so.0 /usr/lib/rk-gpu/libEGL.so.1 \
         /usr/lib/rk-gpu/libGLESv2.so.2 /usr/lib/rk-gpu/libgbm.so.1 /usr/share/gamecontrollerdb.txt \
         /etc/udev/rules.d/70-mali-dma-heap.rules /usr/local/bin/rk-stump-pause /usr/local/bin/rk-video /usr/local/bin/rk-games /usr/local/bin/rk-decks4all /usr/share/rk/apps/decks4all.json \
         /usr/share/rk/apps/games.json /usr/share/rk/retroarch/rk.cfg /usr/share/rk/emulators.bundle /usr/lib/rk-gpu/turn1/libSDL2-2.0.so.0 /usr/lib/rk-gpu/turn2/libSDL2-2.0.so.0 /usr/lib/rk-gpu/turn3/libSDL2-2.0.so.0 \
         /usr/share/rk/retroarch/autoconfig/udev /opt/rk-emulators/bin/retroarch /opt/rk-emulators/cores/mupen64plus_next_libretro.so \
         /home/ark/ports/Ember.sh /home/ark/ports/ember/ember /home/ark/firefly/deploy/FireFly.sh \
         /home/ark/firefly/venv/bin/python /home/ark/R36MAX-Stump/handheld/install.sh \
         /home/ark/SandBox_Stump_On/provisioner.py /roms/ports/stump_r36max/drop /usr/bin/gcc \
         /usr/share/rk/apps/provisioner.json /home/ark/rk3326_provisioner/RK3326_Provisioner.sh \
         /home/ark/rk3326_provisioner/provisioner/__main__.py /home/ark/rk3326_provisioner/VERSION \
         /etc/udev/rules.d/99-rk3326-provisioner.rules; do
    has "$p" || fail "missing in the system: $p"
done
filecat /usr/share/gamecontrollerdb.txt | grep -q "GO-Super Gamepad" || fail "the controller database has no entry for the built-in pad"
ok "system files, both kernels' modules and enabled services are present"
for p in /etc/ssh/ssh_host_ed25519_key /etc/ssh/ssh_host_rsa_key /usr/sbin/policy-rc.d \
         /etc/systemd/system/getty.target.wants/getty@tty1.service \
         /etc/systemd/system/multi-user.target.wants/ssh.service /etc/systemd/system/sockets.target.wants/ssh.socket; do
    has "$p" && fail "must not be in the image: $p"
done
ok "no SSH host keys in the image (each card makes its own), and SSH is off until the owner turns it on"
filecat /etc/sudoers.d/rkshell | grep -q 'systemctl enable --now ssh' &&
    fail "the desktop can still turn SSH on without rk-remote's password check"
[ "$(debugfs -R "stat /etc/sudoers.d/rkshell" "$T/root.img" 2>/dev/null | sed -n 's/.*Mode: *\([0-7]*\).*/\1/p')" = 0440 ] ||
    fail "/etc/sudoers.d/rkshell is not mode 0440: sudo would ignore it"
# the desktop must start while ark's password is still the first one, due for a change
filecat /etc/systemd/system/rkshell.service | grep -q '^PAMName' &&
    fail "rkshell.service logs in through PAM: it cannot start before the first password change"
filecat /etc/sudoers.d/rkshell | grep -q '/usr/bin/nmcli' &&
    fail "the desktop may run nmcli as root: a Wi-Fi password would be written to the log"
filecat /etc/sudoers.d/rkshell | grep -Eq '/usr/bin/nmap|rk-scan (hosts|ports) \*' &&
    fail "the desktop may pass its own arguments to a scan run as root"
ok "the desktop is installed and starts in place of the text login on the first console"
# the user: a password is set, it must be changed at the first login, root has none
ARK=$(filecat /etc/shadow | grep '^ark:') || fail "no user ark"
[ "$(echo "$ARK" | cut -d: -f2 | cut -c1)" = '$' ] || fail "ark has no password set"
[ "$(echo "$ARK" | cut -d: -f3)" = 0 ] || fail "ark's password is not marked to be changed at the first login"
filecat /etc/shadow | grep -qE '^root:[!*]' || fail "root is not locked"
ok "user ark: password set and due for change at first login; root locked"
filecat /etc/fstab | grep -q '^/dev/mmcblk0p2[[:space:]]*/[[:space:]]' || fail "fstab has no system partition line"
filecat /etc/fstab | grep -q 'RKDATA' && fail "fstab waits for the data partition, which the first start has not made yet"
filecat /usr/local/sbin/rk-firstboot | grep -q "^FSTAB_DATA='LABEL=RKDATA[[:space:]]*/data[[:space:]]" ||
    fail "rk-firstboot does not add the /data line to fstab"
[ -z "$(filecat /etc/machine-id)" ] || fail "machine-id is not empty"
ok "fstab and an empty machine-id"
# firmware of the Wi-Fi dongle the project uses (Ralink RT3070, driver rt2800usb)
has /usr/lib/firmware/rt2870.bin && ok "firmware for the RT3070 dongle (rt2870.bin)" ||
    echo "  WARNING: /usr/lib/firmware/rt2870.bin is missing: the RT3070 dongle will not start"
# firmware for the other common dongles: Debian's packages and build/firmware-upstream.txt
for fw in rtw88/rtw8821c_fw.bin rtw88/rtw8822b_fw.bin mt7601u.bin ath9k_htc/htc_9271-1.4.0.fw \
          aic8800DC/fmacfw_patch_8800dc_u02.bin rtl_nic/rtl8153a-4.fw; do
    has /usr/lib/firmware/$fw && ok "firmware $fw" ||
        echo "  WARNING: /usr/lib/firmware/$fw is missing: dongles that need it will not start"
done
DEP=$(filecat /usr/lib/modules/$KVER/modules.dep)
for m in rt2800usb cp210x; do
    echo "$DEP" | grep -q "/$m\.ko" && ok "kernel $KVER has the $m module" ||
        echo "  note: $m is not a module of $KVER (it may be built in)"
done
# The CH340/CH341 serial driver (most ESP32 boards): arkos4clone's 5.10
# kernel is built without it, so the build adds it (build/kernel-modules.env).
# It must be listed for loading and carry the alias of the chip (1a86:7523),
# or a board plugged in gets no /dev/ttyUSB*.
K510=5.10.252-arkos4clone
if [ "${KMODS:-}" = none ]; then
    echo "  WARNING: built with KMODS=none: no CH340 serial driver, such a board gets no serial port"
else
    has /usr/lib/modules/$K510/kernel/drivers/usb/serial/ch341.ko || fail "kernel $K510 has no ch341 module (the CH340 serial driver)"
    filecat /usr/lib/modules/$K510/modules.dep | grep -q '^kernel/drivers/usb/serial/ch341\.ko:' || fail "ch341 is not in $K510's modules.dep"
    filecat /usr/lib/modules/$K510/modules.alias | grep -qi '^alias usb:v1A86p7523d.* ch341$' || fail "$K510's modules.alias does not load ch341 for a CH340 (1a86:7523)"
    filecat /usr/lib/modules/$K510/modules.dep | grep -q '^kernel/drivers/usb/serial/cp210x\.ko:' || fail "$K510's modules.dep lost the modules it had (cp210x)"
    WANT=$(filecat /usr/share/rk/kernel-modules.bundle | head -1)
    [ -n "$WANT" ] && [ "$(filecat /usr/lib/modules/rk-kernel-modules.bundle | head -1)" = "bundle $WANT" ] ||
        fail "the image's kernel modules are not bundle '$WANT', the one /usr/share/rk/kernel-modules.bundle asks for"
    filecat /usr/lib/modules/rk-kernel-modules.bundle | grep -qx "$K510/kernel/drivers/usb/serial/ch341.ko" || fail "the kernel modules' list does not name ch341"
    ok "kernel $K510 has the CH340 serial driver (ch341), loaded when the chip is plugged in (bundle $WANT)"
fi
# The first start adds the data partition. Do the same to a larger copy of
# the image, as on a real card, and make sure the boot chain is untouched and
# the new partition starts right after the system. (A first version let the
# partition land in the space before partition 1 and formatted over u-boot.)
cp --sparse=always "$IMG" "$T/card.img"
truncate -s +2G "$T/card.img"
"$HERE/../overlay/usr/local/sbin/rk-data-partition" "$T/card.img" || fail "rk-data-partition failed on a copy of the image"
read -r P3S P3N < <(sfdisk -d "$T/card.img" | grep ' : start=' | sed -n 3p | sed -n 's/.*start= *\([0-9]*\), *size= *\([0-9]*\).*/\1 \2/p')
[ "$P3S" = $(( P2S + P2N )) ] || fail "the data partition starts at sector $P3S, not right after the system ($(( P2S + P2N )))"
[ "$P3N" -gt 4000000 ] || fail "the data partition does not fill the space after the system ($P3N sectors)"
[ "$(sfdisk -d "$T/card.img" | grep ' : start=' | sed -n 1,2p | sed 's/^[^:]*//')" = "$(sfdisk -d "$IMG" | grep ' : start=' | sed 's/^[^:]*//')" ] ||
    fail "adding the data partition changed partitions 1 or 2"
cmp -s <(head -c $(( 32768 * 512 )) "$IMG" | tail -c +513) <(head -c $(( 32768 * 512 )) "$T/card.img" | tail -c +513) ||
    fail "adding the data partition changed the boot chain area"
"$HERE/../overlay/usr/local/sbin/rk-data-partition" "$T/card.img" >/dev/null || fail "a second run of rk-data-partition failed"
ok "first-start data partition: sector $P3S, after the system; boot chain untouched; a second run changes nothing"
filecat /etc/fstab | grep -q 'RKSHARE' && fail "fstab waits for the visible partition, which the first start has not made yet"
filecat /usr/local/sbin/rk-firstboot | grep -q 'rk-share convert "$disk"' || fail "rk-firstboot does not make the visible partition"
for k in "$UP"/rootfs/dArkOS/usr/lib/modules/*/; do
    grep -q 'fs/exfat/exfat.ko' "$k/modules.order" "$k/modules.builtin" 2>/dev/null || fail "kernel $(basename "$k") has no exFAT driver"
done
ok "the visible partition: rk-share and mkfs.exfat are in the image, both kernels have the exFAT driver (what rk-share does to a card: shell/tests/test_share.sh)"
# a partition 3 in the wrong place must be refused, not formatted
cp --sparse=always "$IMG" "$T/bad.img"; truncate -s +1G "$T/bad.img"
echo 'start=2048, size=30720, type=83' | sfdisk --quiet --force --append "$T/bad.img" >/dev/null 2>&1
"$HERE/../overlay/usr/local/sbin/rk-data-partition" "$T/bad.img" >/dev/null && fail "a partition 3 in the boot chain area was accepted"
ok "a partition 3 in the boot chain area is refused"
rm -f "$T/card.img" "$T/bad.img"
echo "=== Verify passed (not a boot test)"
