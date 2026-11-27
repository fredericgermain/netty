#!/bin/bash
# Build the replication USB key: a stock Ubuntu live ISO, plus a persistent BENCHDATA partition
# carrying everything the sweeps need and a tiny CIDATA partition carrying the cloud-init seed.
#
#   scripts/usb-build.sh --iso ubuntu-26.04.1-desktop-amd64.iso --dev /dev/sdX --yes
#
# DESTRUCTIVE. Every byte of --dev is overwritten. It refuses a device that is not removable, is
# mounted, or was not named explicitly, and it has no default target.
#
# Why no remastered ISO: rebuilding a squashfs is a second thing that can silently differ between
# two boots, and the whole point of one key on two machines is that the environment is identical by
# construction. A stock ISO plus a data partition keeps the image byte-identical and puts everything
# variable in one place that can be inspected.
#
# Why two partitions. cloud-init's NoCloud datasource only reads a seed from a filesystem labelled
# CIDATA whose TYPE is vfat or iso9660 (DataSourceNoCloud._get_devices). The data volume has to be
# ext4: docker's overlay2 needs it, and wifi.conf needs a real mode 600. The first key put both jobs
# on one ext4 partition labelled CIDATA. ds-identify, the shell pre-check, has no type filter, so it
# reported NoCloud found and enabled cloud-init; the datasource itself then skipped the ext4 volume
# and used the ISO's own empty seed in /var/lib/cloud/seed/nocloud instead. cloud-init finished
# "done" with empty user-data, and nothing ran (2026-11-27, first boot on the 9380). So the seed
# lives on a 16 MiB vfat CIDATA, and everything else on ext4 BENCHDATA.
#
# Boot it with `toram` on the kernel command line so the session is RAM-resident and no state
# accumulates between the two machines. BENCHDATA stays on the key and is the only thing that
# persists, which is deliberate: it holds the raw output.

set -u
ISO="" ; DEV="" ; CONFIRM=0
REPO=$(cd "$(dirname "$0")/../.." && pwd)
WIFI_SRC="${WIFI_SRC:-}"
# How big the data partition is. NOT the whole remaining device, which is what `--new=0:0:0` did: on
# a 238 GB USB SSD that made a 232 GB ext4 whose inode tables are gigabytes of writes, for a payload
# of 1.7 GB of images and results that have never exceeded a few hundred MB. The old 29 GB key gave
# 23 GB and ran at 8% used. Space past this is left unallocated and can be added later.
DATA_SIZE="${DATA_SIZE:-32G}"
# An ssh public key so the booted machine can be driven from the other one. Public key material, so
# it is safe on removable media -- unlike wifi.conf, which is not. The default is this host's own
# key, because the useful direction is thor -> the machine under test: a session driven from its own
# keyboard puts a terminal and an input stack on the cores being measured. The 9380 standby kit
# installed authorized_keys on every boot for exactly this reason.
SSH_KEY="${SSH_KEY:-$HOME/.ssh/id_ed25519_fred_thor.pub}"

# The images the cells need. Saved from this host rather than pulled on the target, so the two
# machines run byte-identical images and neither depends on a registry mid-sweep.
#   temurin:21-jdk          glibc; the QUIC sweeps' default
#   temurin:21-jdk-alpine   musl; what the TCP and TLS sweeps have always used
#   iouring-control:latest  cell C's client, echo_bench_stock from pinned upstream SHAs. Build it
#                           with: docker build --network=host -t iouring-control:latest c-control/
IMAGES="${IMAGES:-eclipse-temurin:21-jdk eclipse-temurin:21-jdk-alpine iouring-control:latest}"
# What the live session needs beyond the stock image. They are installed with dpkg alone, from the
# key, so the session never runs apt and the two machines cannot end up with different versions.
# Staged as the closure the LIVE IMAGE lacks, not what this host lacks; see the debs step. Against
# 26.04.1 that is six debs: docker.io, containerd, runc, and openssh-server with the matching
# openssh-client and openssh-sftp-server. iw, ethtool, jq and unzip are already in the image and
# stay listed so a future ISO that drops one gets it staged rather than silently missing.
# No libsmbios-bin: it does not exist in 26.04, and the thermal mode goes through
# /sys/firmware/acpi/platform_profile, which needs no package.
DEBS="docker.io openssh-server iw ethtool jq unzip"

while [ $# -gt 0 ]; do
  case "$1" in
    --iso) ISO=$2; shift 2 ;;
    --dev) DEV=$2; shift 2 ;;
    --wifi) WIFI_SRC=$2; shift 2 ;;
    --data-size) DATA_SIZE=$2; shift 2 ;;
    --ssh-key) SSH_KEY=$2; shift 2 ;;
    --no-ssh-key) SSH_KEY=""; shift ;;
    --yes) CONFIRM=1; shift ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

die() {
  echo "FATAL: $*" >&2
  # A USB disk that drops off the bus mid-build makes every step after it fail with something that
  # sounds like a filesystem or partition problem. A Fanxiang FF951 256 GB (Silicon Motion SM2320)
  # stalled its UAS command queue during mkfs and reported only "mkfs.ext4: Input/output error",
  # which sent the investigation at ext4 and then at the hub, when the cause was in dmesg all along
  # as uas_eh_device_reset_handler. Say which layer actually broke.
  if [ -n "${DEV:-}" ] && [ ! -b "$DEV" ]; then
    cat >&2 <<EOM
       NOTE: $DEV is no longer a block device. The drive left the bus during the build, so this is
       an enumeration or power failure, not a filesystem one. Confirm with:
         dmesg | tail -20          # look for "not accepting address" or "error -71"
       Re-seat it, preferably on a different physical port, and re-run. A USB SSD under a sustained
       multi-gigabyte write draws real power and gets hot; a port that enumerates it fine at idle
       can still drop it under load.
EOM
  fi
  exit 1
}
[ -n "$ISO" ] || die "--iso is required"
[ -n "$DEV" ] || die "--dev is required; there is no default"
[ -f "$ISO" ] || die "ISO not found: $ISO"
[ -b "$DEV" ] || die "not a block device: $DEV"

# This writes a partition table, so it wants the whole disk. A partition would get the ISO dd'd
# into it and then be handed to sgdisk, which is not a recoverable kind of wrong.
dev_type=$(lsblk -dno TYPE "$DEV" 2>/dev/null | tr -d ' ')
if [ "$dev_type" = part ]; then
  die "$DEV is a partition. Pass the whole disk: /dev/$(lsblk -dno PKNAME "$DEV" 2>/dev/null | tr -d ' ')"
fi
[ "$dev_type" = disk ] || die "$DEV is a '${dev_type:-unknown}', not a disk"

# The name to look up in sysfs. NOT `${name%%[0-9]*}`: that turns nvme0n1 into "nvme", so every
# lookup below silently found nothing and the refusal said "transport unknown" when it meant "I
# could not parse the name". It refused either way, but for the wrong reason.
base=$(basename "$DEV")

# Refuse anything that is not externally attached, because this overwrites the whole device.
#
# `removable` alone is NOT that test, and it cost a build: a Fanxiang FF951 256 GB USB SSD
# (Silicon Motion SM2320) reports `removable=0` and was refused. That flag means "the MEDIUM can be
# ejected from the drive" -- true of a card reader or a classic flash stick, false of any USB SSD,
# which presents as a fixed disk that happens to hang off USB. `rotational` is no help either: the
# same drive reports 1.
#
# The question that actually matters is whether the disk is external, so ask the transport. Accept
# removable media or a USB-attached disk; refuse everything else, which still rules out every
# internal nvme and SATA disk on this host.
dev_tran=$(lsblk -dno TRAN "/dev/$base" 2>/dev/null | tr -d ' ')
dev_removable=$(cat "/sys/block/$base/removable" 2>/dev/null)
# sysfs fallback for the case where lsblk reports no transport: a USB-attached disk's device path
# runs through a usb controller (".../usb4/4-2/..."), an nvme or SATA one does not.
case "$(readlink -f "/sys/block/$base" 2>/dev/null)" in
  */usb*) dev_usbpath=yes ;;
  *)      dev_usbpath=no  ;;
esac
if [ "$dev_removable" != 1 ] && [ "$dev_tran" != usb ] && [ "$dev_usbpath" != yes ]; then
  die "$DEV ($base) is not removable and not USB-attached (transport='${dev_tran:-unknown}', removable='${dev_removable:-unknown}'). Refusing: this script overwrites the whole device."
fi

# Mounted anywhere means in use, whatever it is. This also catches the case of being handed the
# device that holds this host's own root or /home.
if findmnt -rno SOURCE | grep -q "^$DEV"; then
  die "$DEV has mounted partitions ($(findmnt -rno SOURCE,TARGET | awk -v d="$DEV" '$1 ~ "^"d {printf "%s on %s ", $1, $2}')); unmount them first"
fi

echo "== target"
lsblk -o NAME,SIZE,MODEL,TRAN,RM,MOUNTPOINT "$DEV"
# sysfs first, blockdev second. `blockdev --getsize64` needs to open the device, so it needs root --
# which would make the dry run, the whole point of which is to check the target BEFORE running this
# as root, fail with an arithmetic error on an empty string. /sys/block/<dev>/size is world
# readable and is in 512-byte sectors.
size_bytes=""
if [ -r "/sys/block/$base/size" ]; then
  size_bytes=$(( $(cat "/sys/block/$base/size") * 512 ))
else
  size_bytes=$(blockdev --getsize64 "$DEV" 2>/dev/null)
fi
[ -n "$size_bytes" ] && [ "$size_bytes" -gt 0 ] 2>/dev/null ||
  die "could not read the size of $DEV (tried /sys/block/$base/size and blockdev)"
size_gb=$(( size_bytes / 1000000000 ))
iso_gb=$(( $(stat -c %s "$ISO") / 1000000000 ))
data_gb=${DATA_SIZE%G}
echo "   device ${size_gb} GB, iso ${iso_gb} GB, data partition ${data_gb} GB, $(( size_gb - iso_gb - data_gb )) GB left unallocated"
[ $(( size_gb - iso_gb )) -ge "$data_gb" ] ||
  die "a ${data_gb} GB data partition does not fit after the ISO on a ${size_gb} GB device; lower --data-size"
[ "$data_gb" -ge 8 ] || die "--data-size ${data_gb}G is too small: the images alone are 1.7 GB and docker unpacks them"

if [ "$CONFIRM" != 1 ]; then
  echo
  echo "Nothing was written. Re-run with --yes to overwrite $DEV entirely."
  exit 0
fi

# ---------------------------------------------------------------- the ISO
echo "== writing the iso (this takes a while)"
dd if="$ISO" of="$DEV" bs=4M conv=fsync status=progress || die "dd failed"
sync

# ---------------------------------------------------------------- the data partition
#
# Ubuntu's desktop ISO is GPT isohybrid, so after dd the trailing space is unallocated and a further
# partition can be added without touching what the ISO wrote. sgdisk moves the backup GPT header to
# the real end of the device first, which dd left pointing at the end of the ISO image.
echo "== adding the data partition (BENCHDATA, ext4) and the seed partition (CIDATA, vfat)"
command -v mkfs.vfat >/dev/null 2>&1 || die "mkfs.vfat missing: apt install dosfstools"
sgdisk --move-second-header "$DEV" >/dev/null 2>&1 || true
sgdisk --new=0:0:+"$DATA_SIZE" --change-name=0:BENCHDATA "$DEV" >/dev/null ||
  die "sgdisk could not add a ${DATA_SIZE} partition"
sgdisk --new=0:0:+16M --change-name=0:CIDATA "$DEV" >/dev/null ||
  die "sgdisk could not add the 16M seed partition"
partprobe "$DEV" 2>/dev/null || true
sleep 2
part=$(lsblk -lno NAME,PARTLABEL "$DEV" | awk '$2 == "BENCHDATA" {print "/dev/"$1; exit}')
seedpart=$(lsblk -lno NAME,PARTLABEL "$DEV" | awk '$2 == "CIDATA" {print "/dev/"$1; exit}')
[ -n "$part" ] && [ -n "$seedpart" ] || die "the new partitions did not appear; check lsblk $DEV"
mkfs.ext4 -q -L BENCHDATA "$part" || die "mkfs failed on $part"
mkfs.vfat -n CIDATA "$seedpart" >/dev/null || die "mkfs.vfat failed on $seedpart"

MNT=$(mktemp -d)
SEED=$(mktemp -d)
mount "$part" "$MNT" || die "could not mount $part"
mount "$seedpart" "$SEED" || die "could not mount $seedpart"
trap 'umount "$MNT" "$SEED" 2>/dev/null; rmdir "$MNT" "$SEED" 2>/dev/null' EXIT
mkdir -p "$MNT"/{scripts,images,debs,results,docker}

# ---------------------------------------------------------------- contents
echo "== scripts"
for f in topology.sh calibrate.sh bench-usb.sh capsweep.sh usb-setup.sh hwinfo.sh wifi.conf.example; do
  cp "$REPO/benchmark-report/scripts/$f" "$MNT/scripts/" || die "missing scripts/$f"
done
# lib.sh is sourced by the sweeps and by calibrate.sh, and it expects ../scripts/topology.sh
# alongside it, so the layout on the key mirrors the repo rather than flattening it.
mkdir -p "$MNT/quic"
cp "$REPO/benchmark-report/quic/"*.sh "$MNT/quic/"
cp "$REPO/benchmark-report/REPLICATION.md" "$MNT/"
# The launcher goes at the partition root, not in scripts/, because its whole purpose is to be
# short to type at a tty: `sudo /mnt/go`.
install -m 755 "$REPO/benchmark-report/scripts/go" "$MNT/go"

# The cloud-init seed, alone on the vfat CIDATA partition (see the header for why it cannot share
# the ext4 one). All three files go at that volume's root because that is where NoCloud looks for
# them. With these present the key boots straight into `go` and nothing has to be typed; without
# them the one-line mount still works.
for f in user-data meta-data network-config; do
  cp "$REPO/benchmark-report/scripts/cloud-init/$f" "$SEED/$f" || die "missing cloud-init/$f"
done
chmod +x "$MNT"/scripts/*.sh

echo "== wi-fi config"
if [ -n "$WIFI_SRC" ] && [ -f "$WIFI_SRC" ]; then
  install -m 600 "$WIFI_SRC" "$MNT/wifi.conf"
  echo "   wifi.conf installed from $WIFI_SRC, mode 600"
else
  cp "$REPO/benchmark-report/scripts/wifi.conf.example" "$MNT/wifi.conf.example"
  echo "   NO wifi.conf. Copy wifi.conf.example to wifi.conf on the key and fill it in, or the"
  echo "   live session will come up with no network and usb-setup.sh will stop there."
fi


# ---------------------------------------------------------------- the boot menu
#
# Bake the kernel arguments into the ISO's own grub.cfg so nothing has to be typed at boot.
#
# The alternative was telling the operator to press 'e' at the GRUB menu and append
# "toram systemd.unit=multi-user.target" by hand, every boot, on both machines. That is one typo
# away from a run that silently measured something else: a desktop session on the cores under test,
# or a session reading its root filesystem off the USB key all through a measured cell.
#
# The ISO9660 filesystem is read-only, but the block device is not. ISO9660 stores file content
# contiguously at a sector-aligned offset, so a same-size-or-smaller replacement can be written in
# place -- xorriso reports the extent, dd writes it, and the directory record keeps the original
# length, so a shorter file is padded rather than truncated. Grub ignores blank lines.
#
# This does NOT break Secure Boot: shim and grub are signed binaries and are untouched, and Ubuntu's
# grub does not require a signed grub.cfg. It does invalidate the ISO's md5sum.txt, which only
# matters to the "Check disc for defects" menu entry -- not present in the replacement.
patch_grub() {
  local src="$REPO/benchmark-report/scripts/boot/grub.cfg"
  [ -f "$src" ] || { echo "   SKIPPED: $src missing"; return; }
  if ! command -v xorriso >/dev/null 2>&1; then
    echo "   SKIPPED: xorriso not installed, so the extent cannot be located."
    echo "            apt install xorriso and re-run, or append at every boot by hand:"
    echo "            toram systemd.unit=multi-user.target"
    return
  fi

  local line lba size off
  line=$(xorriso -indev "$ISO" -find /boot/grub/grub.cfg -exec report_lba -- 2>/dev/null | grep "File data lba")
  lba=$(echo "$line" | awk -F, '{gsub(/ /,"",$2); print $2}')
  size=$(echo "$line" | awk -F, '{gsub(/ /,"",$4); print $4}')
  case "${lba:-x}" in ''|*[!0-9]*) echo "   SKIPPED: could not parse the grub.cfg extent"; return ;; esac
  case "${size:-x}" in ''|*[!0-9]*) echo "   SKIPPED: could not parse the grub.cfg size"; return ;; esac
  off=$((lba * 2048))

  # The ISO was written with dd, so ISO byte 0 is device byte 0. Prove it rather than assume it: if
  # these differ the offset means nothing and writing there would corrupt the filesystem.
  if [ "$(dd if="$ISO" bs=1 skip=$off count="$size" 2>/dev/null | md5sum)" != \
       "$(dd if="$DEV" bs=1 skip=$off count="$size" 2>/dev/null | md5sum)" ]; then
    echo "   SKIPPED: bytes at offset $off differ between the iso and $DEV; not writing there."
    return
  fi

  local new_size
  new_size=$(stat -c %s "$src")
  if [ "$new_size" -gt "$size" ]; then
    echo "   SKIPPED: replacement is $new_size bytes and will not fit in $size."
    echo "            Shorten $src; a directory record cannot be grown in place."
    return
  fi

  # Keep the original beside the results so the key records what was done to it.
  dd if="$DEV" bs=1 skip=$off count="$size" of="$MNT/grub.cfg.orig" 2>/dev/null
  chmod 644 "$MNT/grub.cfg.orig"

  # Pad to the recorded length with newlines so no byte of the old config survives, then compare the
  # read-back against that exact padded image.
  local tmp want got
  tmp=$(mktemp)
  cp "$src" "$tmp"
  while [ "$(stat -c %s "$tmp")" -lt "$size" ]; do printf '\n' >> "$tmp"; done
  want=$(md5sum < "$tmp" | cut -d' ' -f1)
  dd if="$tmp" of="$DEV" bs=1 seek=$off count="$size" conv=notrunc 2>/dev/null
  sync
  rm -f "$tmp"

  got=$(dd if="$DEV" bs=1 skip=$off count="$size" 2>/dev/null | md5sum | cut -d' ' -f1)
  if [ "$want" = "$got" ]; then
    echo "   grub.cfg patched in place at offset $off; entry 0 carries the bench args"
  else
    echo "   WRITTEN BUT READ-BACK DIFFERS. Mount ${DEV}1 and check boot/grub/grub.cfg"
  fi
  cp "$src" "$MNT/grub.cfg.patched"
}
echo "== boot menu"
patch_grub

echo "== ssh key"
if [ -n "$SSH_KEY" ] && [ -f "$SSH_KEY" ]; then
  install -m 644 "$SSH_KEY" "$MNT/authorized_keys"
  echo "   authorized_keys from $SSH_KEY ($(awk '{print $1, $3}' "$SSH_KEY"))"
else
  echo "   no ssh key, so the booted machine can only be driven at its own keyboard."
  echo "   Pass --ssh-key <path to a .pub>, or --no-ssh-key to mean it."
fi

echo "== jar"
JAR_SRC="$REPO/loadtest/target/loadtest.jar"
if [ -f "$JAR_SRC" ]; then
  cp "$JAR_SRC" "$MNT/loadtest.jar"
  echo "   $(stat -c %s "$MNT/loadtest.jar") bytes"
else
  echo "   MISSING $JAR_SRC"
  echo "   build it: ./mvnw -q -pl loadtest -am package"
fi

# Docker, as whichever user actually has the images.
#
# This script needs root for dd, sgdisk, mkfs and mount, so it runs under sudo -- and root's docker
# is not the one holding the images. On this host fred runs ROOTLESS docker with its graph at
# ~/.local/share/docker, while root's daemon at /var/lib/docker is empty. A build therefore reported
# "MISSING locally: eclipse-temurin:21-jdk" for all three images and produced a key with no payload,
# while `docker images` as fred listed them all. Silent, and only visible as a warning in the middle
# of otherwise successful output.
#
# So: if docker is unreachable or has no images as root, drop to the invoking user and point at
# their rootless socket.
docker_cli() {
  if [ -n "${DOCKER_AS_USER:-}" ]; then
    local uid; uid=$(id -u "$DOCKER_AS_USER")
    sudo -n -u "$DOCKER_AS_USER" env \
      XDG_RUNTIME_DIR="/run/user/$uid" \
      DOCKER_HOST="unix:///run/user/$uid/docker.sock" \
      docker "$@"
  else
    docker "$@"
  fi
}

DOCKER_AS_USER=""
if ! docker info >/dev/null 2>&1 && [ -n "${SUDO_USER:-}" ]; then
  DOCKER_AS_USER=$SUDO_USER
elif [ -n "${SUDO_USER:-}" ] && ! docker image inspect ${IMAGES%% *} >/dev/null 2>&1; then
  # Reachable but does not have the images: almost certainly the wrong daemon.
  DOCKER_AS_USER=$SUDO_USER
fi

echo "== images"
if [ -n "$DOCKER_AS_USER" ]; then
  echo "   using $DOCKER_AS_USER's docker (root's daemon has no images)"
fi
if docker_cli info >/dev/null 2>&1; then
  for ref in $IMAGES; do
    name=$(echo "$ref" | tr '/:' '--')
    if docker_cli image inspect "$ref" >/dev/null 2>&1; then
      # `> file` rather than `docker save -o file`, because docker may be running as the invoking
      # user while $MNT was created by root's mktemp at mode 700: `-o` makes docker open the path
      # itself and it gets "permission denied", whereas a redirect is performed by this shell, which
      # is root, and docker only writes to the descriptor it inherits.
      if docker_cli save "$ref" > "$MNT/images/$name.tar"; then
        echo "$ref" > "$MNT/images/$name.ref"
        echo "   saved $ref ($(( $(stat -c %s "$MNT/images/$name.tar") / 1048576 )) MB)"
      else
        rm -f "$MNT/images/$name.tar"
        echo "   FAILED to save $ref -- the key will have no payload for it"
      fi
    else
      echo "   MISSING locally: $ref -- docker pull it first, or the target has to pull it over wi-fi"
    fi
  done
  # Cell C cannot run without iouring-control, and a key that is missing it fails on the second
  # machine rather than here, which is the expensive place to find out.
  if ! docker_cli image inspect iouring-control:latest >/dev/null 2>&1; then
    echo "   WARNING: iouring-control:latest is not built, so cell C has no client."
    echo "            docker build --network=host -t iouring-control:latest \\"
    echo "              $REPO/benchmark-report/c-control/"
  fi
else
  echo "   docker is not running on this host, so no images were saved."
  echo "   Start it and re-run, or the live session pulls ~800 MB over wi-fi."
fi

echo "== debs (the live session installs these with dpkg only, never apt)"
# The closure is resolved against the LIVE IMAGE's package set, not this host's. The previous
# `apt-get install --download-only --reinstall` resolved against thor, so whatever thor already had
# was never staged: openssh-server came without the openssh-client 3.8 it needs (the image has 3.5),
# dpkg left it unpacked, and docker.io was not staged at all because thor runs docker-ce. Here apt is
# pointed at a synthetic dpkg status built from the ISO's own manifest,
# casper/minimal.standard.live.manifest.full, which is exactly what the booted session has
# installed (checked against dpkg-query on the 9380, 2026-11-27: identical bar snaps).
#
# Image versions that this host's apt lists no longer carry (superseded by updates) get the current
# stanza with the image's version and their relation fields stripped: for an installed package only
# its name and version take part in resolving the new ones, and the newer Depends would otherwise
# pin libraries the image has at older versions and fail the whole resolution.
#
# Still needs this host's apt lists to be the ISO's release, or the debs would be the wrong ones.
# The ISO's release comes from its volume ID ("Ubuntu 26.04.1 LTS amd64"), not its file name: the
# old check parsed the name, got nothing from a copy saved as ubuntu.iso, and then ran `grep -q ""`,
# which matches anything -- so it passed without checking.
host_rel=$(. /etc/os-release 2>/dev/null && echo "${VERSION_ID:-}")
iso_rel=$(xorriso -indev "$ISO" -pvd_info 2>/dev/null | awk -F': ' '/^Volume Id/ {print $2}' |
          grep -oE '[0-9]{2}\.[0-9]{2}' | head -1)
[ -n "$iso_rel" ] && [ "$host_rel" = "$iso_rel" ] ||
  die "this host is Ubuntu '$host_rel' but the ISO is $iso_rel: its apt lists would stage the wrong debs"
W=$(mktemp -d)
xorriso -osirrox on -indev "$ISO" -extract /casper/minimal.standard.live.manifest.full "$W/manifest" \
  >/dev/null 2>&1 || die "could not read casper/minimal.standard.live.manifest.full from the ISO"
awk -F'\t' '$1 !~ /^snap:/ {sub(/:amd64$/,"",$1); print $1"="$2}' "$W/manifest" | sort -u > "$W/want"
# shellcheck disable=SC2046
apt-cache show $(cat "$W/want") > "$W/known" 2>/dev/null
awk '/^Package:/{p=$2} /^Version:/{print p"="$2}' "$W/known" | sort -u | comm -23 "$W/want" - |
  while IFS== read -r p v; do
    apt-cache show "$p" 2>/dev/null | awk -v v="$v" 'BEGIN{RS="";ORS="\n\n"} NR==1{
      n=split($0,L,"\n"); o=""; skip=0
      for(i=1;i<=n;i++){
        if(L[i] ~ /^(Depends|Pre-Depends|Breaks|Conflicts|Recommends|Suggests|Enhances):/){skip=1; continue}
        if(skip && L[i] ~ /^ /) continue
        skip=0; if(L[i] ~ /^Version:/) L[i]="Version: " v; o=o L[i] "\n"}
      sub(/\n$/,"",o); print o}'
  done > "$W/superseded"
awk 'BEGIN{RS="";ORS="\n\n"} {print $0 "\nStatus: install ok installed"}' \
  "$W/known" "$W/superseded" > "$W/status"
: > "$W/extended_states"
n_img=$(wc -l < "$W/want"); n_st=$(grep -c '^Package:' "$W/status")
[ "$n_st" -ge "$n_img" ] || die "synthetic status has $n_st packages for an image of $n_img"
mkdir -p "$MNT/debs/partial"
# shellcheck disable=SC2086
apt-get install -y -q --download-only --no-install-recommends \
    -o Dir::State::status="$W/status" -o Dir::State::extended_states="$W/extended_states" \
    -o Dir::Cache::archives="$MNT/debs" -o Debug::NoLocking=1 $DEBS > "$W/apt.log" 2>&1 ||
  { sed 's/^/   /' "$W/apt.log" | tail -20; die "could not stage the debs; the live session has no apt fallback"; }
rmdir "$MNT/debs/partial" 2>/dev/null
rm -rf "$W"
echo "   $(ls "$MNT"/debs/*.deb | wc -l) debs ($(du -sh "$MNT/debs" | cut -f1)), resolved against the image's $n_img packages:"
ls "$MNT"/debs/*.deb | sed 's|.*/|     |'

sync
cat <<EOF

== done
   Key: $DEV, data partition $part labelled BENCHDATA, seed partition $seedpart labelled CIDATA

   F12 at the Dell logo, pick the key, and leave it alone. The boot menu already defaults to
   "Benchmark (toram, no desktop)" on a 5-second timeout -- nothing to select, nothing to append.
   Leave Secure Boot ON; shim and grub are untouched and signed.

   Then type nothing. The vfat CIDATA partition makes this key a cloud-init NoCloud seed, so
   cloud-init mounts BENCHDATA, runs go, and logs to results/boot-<timestamp>.log on the key
   itself. go does the bring-up and then the readiness gate.

   If no results/boot-*.log appears, cloud-init did not fire (cloud-init status --long names the
   seed it used). The fallback is one line:

       sudo mount LABEL=BENCHDATA /mnt && sudo /mnt/go

   Test the whole path on the 9380 first. It establishes nothing about the transports but it is
   where the key's own problems will surface, and the clock cap for that machine has to be derived
   before any cell on it counts.
EOF
