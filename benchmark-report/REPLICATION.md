# Replication protocol: the same cells on a second machine

Written before the runs rather than after, because a criterion invented once the numbers are in is
not a criterion.

## Why

`FINDINGS.md` says the loopback result is "the strongest reason yet to repeat the whole io_uring
comparison on a second machine before publishing". Everything on this branch comes from one laptop.
A second machine does not have to be better; it has to be **different silicon**, so that a result
which survives is a property of the transport and one which does not is a property of thor.

## The two machines

| | thor | the second machine |
|---|---|---|
| model | Dell XPS 15 9500 | Dell XPS 13 9380 |
| CPU | i5-10300H, Comet Lake-H, 45 W | i7-8565U, Whiskey Lake-U, 15 W |
| cores | 4 physical / 8 logical | 4 physical / 8 logical |
| memory | 64 GB | 16 GB |
| chassis | 15-inch, two fans | 13-inch, one fan |

Same core count, so the structural limit stays: each side of every comparison gets two physical
cores. The 9380 is **not an upgrade** and is not expected to produce better numbers. It is a
different thermal envelope and a different microarchitecture generation, which is what replication
needs.

## Both machines boot the same USB key

This is the design decision that makes the comparison clean. If thor runs its installed Ubuntu with
a self-built `7.0.14-acpica-acpica` and the 9380 runs a live image's stock kernel, then the machine
and the kernel change together, and the result is uninterpretable. One key, booted on both, holds
the kernel, the userland, the images and the jar fixed by construction. **The only variable left is
the hardware.**

### The historical numbers are not the baseline

Every figure in `FINDINGS.md` was measured on **6.8.0-57-generic**. The USB session will be 7.0.x,
which has send-zc buffer coalescing, send/recv bundles and `IORING_ENTER_NO_IOWAIT` -- the three
features `ENVIRONMENT.md` section 3 names as absent and decisive. So the old numbers cannot serve as
the thor side of this comparison.

The order is therefore:

1. **The 9380 first**, because it is the machine not in use, and because it is where the key own
   problems will surface: the clock cap for it is unmeasured, its QCA6174 wireless has to come up
   unattended, and 16 GB has to hold a RAM-resident root plus the image store. A shake-down run on a
   free machine costs nothing; the same run on thor costs thor.
2. **thor, from the same key.** This re-establishes the anchor cells on a 7.0.x kernel, which is
   also the io_uring re-run `ENVIRONMENT.md` has been asking for, so it is not extra work.
3. Compare the two. The 6.8 figures stay in the documents as history, clearly dated, and are never
   differenced against either.

Order does not affect validity here, which is the point of the single key: the environment is fixed
by construction, so neither machine is privileged by going first. **But the key must not change
between them.** No `apt upgrade`, no image re-pull, no edit to the jar between the two sets. The
calibration anchors are what detect it if something does: an anchor that moves between the two
machines by more than its own spread means the key changed, not the hardware.

### The jar is built once, against a pinned netty

`loadtest/` is a standalone pom rather than a module of the netty reactor, so it compiles against a
**resolved** netty artifact and not against the working tree: `netty.version` is
`4.2.18.Final-SNAPSHOT`. Two consequences worth stating, because both are easy to get wrong.

First, rebasing this branch onto current 4.2 does not change what the jar measures. The jar and the
checkout are independent, and a sweep run from a rebased branch still exercises whatever version the
pom pins.

Second, that version should stay at `4.2.18.Final-SNAPSHOT` for this exercise. The historical cells
were measured against it, so holding it fixed leaves kernel and machine as the only differences.
Bumping netty at the same time would add a third variable to a comparison designed to isolate one,
and "io_uring improved" and "netty changed" would be indistinguishable in the result.

Build it once with the command in `loadtest/README.md`:

    ./mvnw -f loadtest/pom.xml package -Dnative.classifier=linux-x86_64

then put that one file on the key and never rebuild it between machines. `calibrate.sh` reads
`Implementation-Version` out of the jar manifest into every anchor row, so a jar that was swapped
mid-exercise is visible afterwards rather than merely regrettable.

### The 9380 clock cap: 50%, measured

`bench-usb.sh` refuses a machine until it has a measured figure. The 9380's is **50%, 2300 MHz**,
measured 2026-11-27 with `scripts/capsweep.sh` from the key, on mains power. The raw output is in
`logs/capsweep-XPS-13-9380-20261127T185820Z.log`. All 8 logical CPUs were loaded, each level was
started at <= 50 C and held for 120 s, and the first 10 s were excluded:

| cap | target MHz | mean / min MHz | peak C | package W | throttle events | verdict |
|---|---|---|---|---|---|---|
| 70% | 3220 | 2895 / 2099 | 100 | 27.7 | 94,782 | throttled |
| 65% | 2990 | 2652 / 2099 | 100 | 23.3 | 24,442 | throttled |
| 60% | 2760 | 2610 / 2099 | 95 | 21.7 | 0 | **power-limited** |
| 55% | 2530 | 2566 / 2099 | 90 | 20.5 | 0 | **power-limited** |
| **50%** | **2300** | **2299 / 2299** | 81 | 16.2 | 0 | **clean** |
| 45% | 2070 | 2099 / 2099 | 76 | 13.7 | 0 | clean (confirms) |

The 60% and 55% rows are why this needed its own script rather than the rig repo's
`sweeps/coresweep3.sh`. Their throttle counters never moved, so the rule thor's 62% was chosen by
(zero throttle events) would have accepted 60%. But the delivered clock repeatedly fell to the
same 2.1 GHz floor: Dell's firmware enforces the 15 W part's power limit outside the RAPL limits
the OS sees (PL1 reads 200 W, PL2 51 W), and a power-limit drop increments no throttle counter.
`capsweep.sh` therefore also requires the delivered clock to stay within 3% of the request for the
whole window. `coresweep3.sh` could not have run here anyway: it reads temperatures through
`sensors` and the thermal mode through `smbios-thermal-ctl`, neither of which is on the live
image, and its exit trap writes thor's 62% back.

So the two machines run at **2.8 GHz (thor) and 2.3 GHz (9380)**. That is expected, and it is not a
confound: each machine runs at the highest clock it can hold still, and the comparison is about
which transport wins on each machine, not about absolute numbers across them. With the cap in place,
`bench-usb.sh check` on the 9380 reports `READY`.

## The anchor cells

Four, interleaved, five rounds each. Not the whole catalogue: the claims that block the article.

| # | cell | thor on 6.8, for orientation only |
|---|---|---|
| A | TCP echo, 64 KB, 2000 conns, 4 threads, whole-core pinning | epoll 40,630 / io_uring 17,257 (43.2%) |
| B | as A, plus `--rcvbuf-max=512K` and 1 MB `maxCachedBufferCapacity` | io_uring 28,687 (+60.7%), epoll -3.6% |
| C | raw framing, 1 KB and 64 KB, **1 thread, 50 conns**, C client | io_uring 1.11x at both |
| D | TLS, 1 KB, 10k conns | io_uring +16.8% |

Cell D is the stretch: 10k connections is about 20k descriptors per side, and the 9380 has 16 GB
against thor's 64. Validate that it establishes before trusting a number from it, and if it does not,
say so rather than quietly running 2k and calling it D.

Cell C carries the most weight, because it is the cell that inverted the headline and the branch's
open question is which of its four differences from cell A is responsible. Running it on a second
machine does not answer that question, but a C that fails to reproduce would tell us the inversion
was thor-specific, which would be the most important thing this exercise could find.

## The calibration, and how to read it

`scripts/calibrate.sh` runs before and after each machine's set and appends to
`logs/calibration.tsv`. Two anchors: a single-core sha256 over a fixed 256 MiB buffer, and one fixed
cheap network cell. Both run inside the benchmark image.

Read them together:

- **network anchor moves, compute anchor does not** -- the difference is in the kernel network path
  or the stack, not the silicon. Transport ratios remain comparable.
- **both move by the same factor** -- clock and memory speed. Express every cell as a ratio to the
  anchor and the comparison survives.
- **compute anchor moves more than the network anchor** -- the slower machine is bottlenecked
  somewhere other than CPU, which is itself a finding about the cell.

A ratio to the anchor is the number that outlives both machines. An absolute req/s from a 2026
laptop is not comparable to anything.

## What counts as a reproduction

Applying the branch's existing rule on spreads -- if a range overlaps the cell it is compared
against, the difference is not established -- to the **ratio** rather than to the absolute rate:

| outcome | criterion | what it means |
|---|---|---|
| **Reproduced** | the two machines' ratio ranges overlap | the finding is a property of the transport. Publish with both columns. |
| **Direction holds, magnitude differs** | same side of 1.0, ranges do not overlap | publish the direction, give both magnitudes, and do not quote a single figure as "the" ratio |
| **Divergence** | opposite sides of 1.0 | the finding is host-specific. It does not publish as a general claim, and that is a result worth writing up on its own |

Record the outcome per cell before looking at the next cell, so the criterion cannot drift.

## The key

Built by `scripts/usb-build.sh`, which writes a stock Ubuntu live ISO to the device and adds two
partitions beside it: **`BENCHDATA`**, ext4, the persistent data and results volume, and
**`CIDATA`**, 16 MiB vfat, which holds nothing but the cloud-init seed. Why they cannot be one
partition is under "Why this works" below.

The image is **`ubuntu-26.04.1-desktop-amd64.iso`**, 6,482,409,472 bytes, sha256
`601e30fbf5d97759367c632e2c33630665039b7e2158fd068403da3ccf1bda1f`, checked against
`releases.ubuntu.com/resolute/SHA256SUMS` on 2026-11-17. Verify any replacement copy the same way
before writing it: a truncated ISO costs a boot cycle on the other machine to discover.


### The drive it is written to, and the quirk that makes that possible

The current target is a **Fanxiang FF951 256 GB USB SSD** (Silicon Motion SM2320), replacing a 29 GB
flash key. It is worth the swap -- 677 MB/s on a direct USB3 root port, 330 MB/s through the dock
hub, against roughly 25 MB/s before -- but it does not work out of the box:

**Its UAS implementation stalls whenever the kernel has several tagged commands outstanding**, and
the error handler cannot then recover the device; it leaves the bus and needs a physical re-plug.
The signature is in `dmesg`, not in the tool that fails:

```
scsi host0: uas_eh_device_reset_handler ...
sd 0:0:0:0: [sda] tag#N CDB: Write(10) 2a 00 ...     (several tags inflight)
```

What makes it easy to misdiagnose is that **large sequential I/O is completely fine**. `dd bs=4M`
writes the whole 6.5 GB ISO at full speed with no errors, because it keeps almost nothing queued; it
is `mkfs` and the small-file copies that kill it, within seconds. Three plausible causes were chased
first and all three were wrong: the whole-device TRIM `mkfs` issues (the hung commands are
`Write(10)`; a discard would be `UNMAP` 0x42), the dock hub's power (it also failed on a direct root
port, and it builds fine through the hub once UAS is off), and a faulty drive (it does sustained
sequential I/O at 400+ MB/s with zero errors).

The fix is the usb-storage `u` (IGNORE_UAS) quirk, which binds it with BOT instead -- no command
queue, and then a plain `mkfs.ext4` including its TRIM completes without complaint:

```
usb-storage.quirks=090c:2320:u
```

**This is managed by ansible**, as `roles/infra/usb_quirks` in `~/ansible`, applied to thor from
`playbooks/thor.yml` and to nvnano from `playbooks/layer1_foundation.yml`. It has to be persistent:
the runtime form lives in `/sys/module/usb_storage/parameters/quirks` and is lost on every boot, so
a rebuild after a reboot silently binds `uas` again and fails exactly as before.

**The key carries the quirk too**, on its own kernel command line (entry 0 of the patched
`grub.cfg`), because the machine it boots on has no ansible. The first boot on the 9380 bound `uas`
and logged the same signature within the session -- `uas_eh_abort_handler` on four `CMD OUT` tags,
then `uas_eh_device_reset_handler start` ... `success` (2026-11-27). That one recovered, but it is
the same fault, and with `toram` the session would keep running after a drive that did not recover,
with no `BENCHDATA` to write results to. The ansible role covers the build host; the boot menu
covers every machine the key is plugged into.

Two things that cost a build each, if `usb-build.sh` is ever run by hand:

- **Stage the ISO locally first.** `/mnt/crypt8T` is an NFS mount that reads at 16 MB/s, which
  throttled the whole build to 25 MB/s and hid the drive's real speed entirely.
- **Docker may not be the one you think.** The build runs under `sudo`, and on thor the images live
  in fred's *rootless* docker; root's daemon at `/var/lib/docker` is empty. `usb-build.sh` falls
  back to the invoking user's socket, but a build that cannot reach it produces a bootable key with
  no payload at all.

What has to fit beside it, measured rather than estimated:

| on `BENCHDATA` | size |
|---|---|
| `eclipse-temurin:21-jdk` | 219 MB |
| `eclipse-temurin:21-jdk-alpine` | 176 MB |
| `iouring-control:latest` (cell C's client) | 305 MB |
| `loadtest.jar` | 22 MB |
| debs: `docker.io`, `containerd`, `runc`, `openssh-server`/`-client`/`-sftp-server` | 72 MB |
| docker graph, once the tars are loaded | roughly 3x the tars |

So about 700 MB of image tars and 728 MB on the partition as built, against a graph that unpacks to
roughly 3x the tars. `usb-build.sh` caps the data partition at **32 GB** (`--data-size`), which runs
at 3% used and leaves plenty for the graph and many rounds of results; it refuses anything under
8 GB. The rest of a larger device is left unallocated deliberately -- an earlier build took all 232
GB of the SSD and spent minutes writing inode tables for a payload under a gigabyte.

Nothing is remastered: a rebuilt squashfs is a second thing that can silently differ between two
boots, and the whole value of one key on two machines is that the image is byte-identical.
Everything variable lives on `BENCHDATA`, where it can be inspected.

The kernel arguments are **already in the key's boot menu**: `usb-build.sh` patches the ISO's own
`grub.cfg` so entry 0, the default, carries `toram systemd.unit=multi-user.target` and the UAS quirk above. `toram` makes the
session RAM-resident so the key is not being read from during a measured cell; `multi-user.target`
stops GNOME ever starting, which matters more than it sounds on a 16 GB machine -- a desktop session
is resident memory, background services and periodic wakeups on the cores under test, and none of it
is doing anything for a benchmark. `BENCHDATA` is then the only thing that persists, which is
deliberate: it holds the raw output, the docker graph and the jar.

### How to boot it without breaking the machine

Carried over from the 9380 standby test kit, whose `README.txt` is emphatic about this and which has
already booted this exact 9380. None of it is optional on a machine that dual-boots Windows:

- **Use the one-time boot menu: tap F12 at the Dell logo and pick the USB key.** Do **not** change
  the permanent boot order.
- **Leave Secure Boot ON.** The key is a stock, signed Ubuntu image written with `dd`, and
  `usb-build.sh` only appends a GPT partition and rewrites `grub.cfg` -- shim and grub are signed
  binaries and are untouched, and Ubuntu's grub does not require a signed `grub.cfg`, so it boots
  with Secure Boot enabled. Turning Secure Boot off, or reordering boot devices, is what can trigger
  a **BitLocker recovery prompt on the next Windows boot**, and on a corporate machine you may not
  hold that key.
- If F12 is password protected or external boot is blocked, **stop**. That is a policy control, not
  an obstacle to work around.
- **Then wait.** The menu defaults to "Benchmark (toram, no desktop)" on a 5-second timeout. Nothing
  to select, nothing to type, nothing to append. The plain "Try or Install Ubuntu" and "Ubuntu (safe
  graphics)" entries are still there as an escape hatch.
- **The internal disk is never mounted, never written, never touched.** Booted to
  `multi-user.target` nothing auto-mounts it, and every path this protocol writes to is either RAM
  or `BENCHDATA`. Check once per machine with `findmnt | grep nvme` returning nothing.

### How grub.cfg can be patched at all

The ISO9660 filesystem is read-only, but the block device is not, and ISO9660 stores file content
contiguously at a sector-aligned offset. So `patch_grub` in `usb-build.sh` asks `xorriso` for the
extent (`/boot/grub/grub.cfg` is at LBA 1871, 543 bytes, on this image), proves that the bytes there
are identical in the ISO file and on the device -- which is what confirms `dd` placed ISO byte 0 at
device byte 0 -- and writes a same-size-or-smaller replacement in place, padded with newlines that
grub ignores. The directory record keeps the original length, so nothing is truncated. It refuses if
the extent cannot be parsed, if the bytes differ, or if the replacement does not fit.

The original is kept at `BENCHDATA/grub.cfg.orig` and the replacement at `BENCHDATA/grub.cfg.patched`, so
the key records what was done to it. The only casualty is the ISO's `md5sum.txt`, which no longer
matches -- it is read by the "Check disc for defects" entry, which the replacement does not include.

### The two machines are not memory-equivalent

Recorded by `scripts/hwinfo.sh`, which runs before any cell and writes to `results/`:

| | memory | configured |
|---|---|---|
| thor, XPS 15 9500 | 2 x 32 GB Micron `16ATF4G64HZ-3G2F1`, **rank 2** | 3200 MT/s part running at **2933** |
| 9380, XPS 13 9380 | 2 x 8 GB SK Hynix `H9CCNNNCLGALAR-NVD`, soldered, **rank 2** | **2133** MT/s, as rated; BIOS 1.14.0, `BIOSHASH c7a15ebfea6a` (122 settings), recorded 2026-11-27 |

64 GB at 2933 MT/s against 16 GB at 2133, both rank 2. This does
**not** invalidate the comparison -- the anchor cells are CPU- and syscall-bound, not
capacity-bound -- but it does mean "only the hardware differs" has to be read as "the hardware
differs in known, recorded ways". The `HWSUM` and `BIOSHASH` lines in each machine's `hwinfo` record
are what make that checkable: `BIOSHASH` changes if any BIOS setting differs, which is the guard
against comparing across a settings change nobody remembers making. thor's baseline is committed at
`hwinfo/thor-xps15-9500.txt` (BIOS 1.40.0, `BIOSHASH 8519d4cb42aa`, 111 settings).

### Why the desktop image rather than something smaller

| option | verdict |
|---|---|
| **Ubuntu desktop live** | What study 05 already booted on this 9380 with wi-fi working, so the firmware path is known-good on the exact hardware. Ships NetworkManager, which `usb-setup.sh` targets, and the full `linux-firmware` including the `ath10k` blobs the QCA6174 needs. Booted to `multi-user.target` its size costs RAM for the squashfs and nothing else. |
| **Ubuntu server live** | Saves a few GB and is viable, but uses netplan and systemd-networkd rather than NetworkManager, so the wi-fi path in `usb-setup.sh` would have to be rewritten against `wpa_supplicant`, and its slimmer `linux-firmware` needs checking for `ath10k` rather than assumed. A rewrite of the one component that was singled out as must-work, to save space on a medium that has plenty. |
| **netboot / PXE** | Ruled out. The 9380 has no Ethernet port and PXE cannot join a WPA2 network, so it needs a USB-C dongle and a netboot server. It also defeats the premise: an image fetched at boot is not a frozen environment, and pinning it to make it one is this key with extra steps. |
| **Alpine from RAM** | Ruled out 2026-11-16 on the grounds that `apk add libsmbios` installs the shared library and **no binaries**, so `smbios-thermal-ctl` does not exist there. That reasoning is now obsolete -- see below, the thermal mode is set through sysfs and needs no package -- but the conclusion stands on the other grounds: the wi-fi path, `linux-firmware` for `ath10k`, and NetworkManager. Alpine stays where it belongs, inside the container images. |

In the session: **type nothing**.

The small vfat partition labelled `CIDATA` makes the key a cloud-init **NoCloud** seed. cloud-init
reads the seed from it, and the seed's `runcmd` mounts `BENCHDATA`, runs `go`, and logs to
`results/boot-<timestamp>.log` on the key. `go` runs `usb-setup.sh` and then the readiness gate, and
records what is still missing.

If no `results/boot-*.log` appears, cloud-init did not use the key's seed. `cloud-init status
--long` says which one it used on its `detail:` line: it must name the key's vfat partition, not
only `seed=/var/lib/cloud/seed/nocloud`. The fallback is one line:

```
sudo mount LABEL=BENCHDATA /mnt && sudo /mnt/go
```

`usb-setup.sh` is self-locating, so the mount point is not fixed; `/mnt` only because it exists
everywhere.

### Why this works, checked against this exact ISO

Worth recording, because every one of these could have gone the other way and the next session
should not have to re-derive them. One of them did: the first version of this table was checked
against the ISO's files rather than on a booted machine, and its "how NoCloud is detected" row was
wrong in a way only a boot could show.

| check | result |
|---|---|
| cloud-init present | yes -- 121 paths in `minimal.squashfs`, `/etc/cloud/cloud.cfg` in the live layer |
| `datasource_list` | `NoCloud` is **first** (`/etc/cloud/cloud.cfg.d/90_dpkg.cfg`) |
| how NoCloud is detected | **Two checks that disagree.** `ds-identify`'s `dscheck_NoCloud` matches label `cidata CIDATA` through `has_fs_with_label` with no filesystem-type filter, and decides whether cloud-init runs at all. The datasource that then reads the seed, `DataSourceNoCloud._get_devices`, only takes `TYPE=vfat` or `TYPE=iso9660`. The first key put the seed on its ext4 data partition: ds-identify said found, the datasource skipped it, and cloud-init ended `done` with empty user-data and no `runcmd` (9380, 2026-11-27). Hence the separate vfat `CIDATA` |
| an empty seed in the image | the ISO ships `/var/lib/cloud/seed/nocloud/{user-data,meta-data}`, both 0 bytes. NoCloud reads that directory first and accepts it, which is why the failure above was a quiet "done" rather than an error. The device seed is merged over it, so it does not get in the way once the device is readable: checked on the 9380 with a vfat seed beside the old ext4 one, `Using data from /dev/loop18` and `seed=/var/lib/cloud/seed/nocloud,/dev/loop18` |
| unit wiring | `cloud-init-generator` links `cloud-init.target` into **`multi-user.target.wants`**. So `systemd.unit=multi-user.target` is what makes this run, not what prevents it |
| suppressed? | `/etc/cloud/cloud-init.disabled` is absent from both squashfs layers |
| does `runcmd` stall? | No. `cloud-final.service` carries `Wants=network-online.target`, but `NetworkManager-wait-online` is **not enabled** in this image, so nothing blocks waiting for the wi-fi that `usb-setup.sh` has not configured yet |

Three details in the seed that are not obvious:

- **`network: {config: disabled}` does not work here.** That is *system* config and belongs in
  `/etc/cloud/cloud.cfg.d/`, which is on the read-only root.
  `cloud-init schema --schema-type network-config` rejects it outright: "`'version' is a required
  property`, `Additional properties are not allowed ('config' was unexpected)`". The seed instead
  carries a valid config that describes **nothing** -- `version: 2`, `renderer: NetworkManager`, no
  interfaces -- so cloud-init uses it in place of its DHCP fallback, writes no netplan, and leaves
  NetworkManager in charge for `usb-setup.sh` to drive.
- **`runcmd` checks for an existing mount first.** `BENCHDATA` may already be mounted (a desktop
  session automounts it), so a bare `mount LABEL=BENCHDATA /mnt` can fail with "already mounted".
- **The boot log goes to the key.** `runcmd` output otherwise lands in
  `/var/log/cloud-init-output.log`, in RAM, and dies with the session -- the exact failure §7.3 of
  `ENVIRONMENT.md` is about. It is written before any cell, so it cannot appear in a cell's
  `usbDelta`.

There is deliberately **no `autoinstall:` key** in the seed. That is the key that would begin an
unattended installation, and this key boots a machine with Windows on its internal disk. With
`multi-user.target` the desktop installer is a GUI snap that never starts. The F12 one-time boot and
Secure-Boot-on rules above remain the actual protection, not this.

### Packages come from the key, with dpkg only

`usb-setup.sh` installs every deb on the key in **one `dpkg -i` transaction, before Wi-Fi**, and the
live session never runs apt. Then both machines run the same versions, and nothing depends on what
the archive serves on the day.

That only works because `usb-build.sh` stages the closure the **live image** lacks, resolved by
pointing apt at a synthetic dpkg status built from the ISO's
`casper/minimal.standard.live.manifest.full`. That manifest matched `dpkg-query` on the booted 9380
exactly, bar snaps. Against 26.04.1 the closure is six debs: `docker.io`, `containerd`, `runc`,
`openssh-server`, and the `openssh-client` and `openssh-sftp-server` versions it pins. The previous
staging resolved against thor instead, which went wrong in both directions. thor runs `docker-ce`, so
`docker.io` was never staged and the session fell back to apt. thor has no ssh packages installed, so
`openssh-server` was staged, but installed **on its own**: it needs `openssh-client` 3.8 and the image
has 3.5, so dpkg left it `unpacked` and sshd was enabled half-installed.

Docker also needs `"features": {"containerd-snapshotter": false}` beside `data-root`. Docker 29
otherwise stores images through containerd, whose snapshots sit in `/var/lib/containerd` on the live
overlay root, and overlayfs cannot stack on overlayfs: on the 9380, `docker load` worked and every
`docker run` failed with `mount source: "overlay" ... invalid argument`. With the classic `overlay2`
driver the whole graph is under `data-root` on ext4, and all three images ran there.

sshd is socket-activated on 26.04: `ssh.socket` listens and `ssh.service` reads `inactive` until the
first connection, so the check is on the socket.

Then Wi-Fi, on purpose -- result shipping and reaching the machine at all depend on it, and a session
that quietly has no network wastes the boot.

## Wi-Fi is both a prerequisite and a contaminant

**As a prerequisite**: the 9380 carries a Qualcomm Atheros QCA6174 on `ath10k_pci`, whose firmware is
in `linux-firmware` and present on the live image, so this is known to work on that machine. The
failure modes that do bite are elsewhere, and `usb-setup.sh` checks each: a soft rfkill block after
boot, firmware that loaded and then crashed, and a world regulatory domain (`00`) under which most
5 GHz channels are passive-scan only, so association to a 5 GHz AP fails with no obvious error while
2.4 GHz works. Credentials come from `wifi.conf` on the key, written into a NetworkManager keyfile at
mode 600 so the PSK never reaches the process table. The script waits for an actual IPv4 lease rather
than trusting "connected", and stops if there is none.

The source of that file on thor is **`~/wifi-bench.conf`, mode 600**, deliberately outside every
repo because it holds the real PSK: never commit it, and copy it nowhere but the key (`wifi.conf` is
in `.gitignore` for the same reason). `COUNTRY=GB` in it is load-bearing rather than cosmetic -- the
AP is on 5180 MHz, channel 36, UNII-1, which is exactly what a `00` regdomain makes passive-scan
only, and the 9380's QCA6174 is the card most likely to refuse it.

**As a contaminant**: these cells run on loopback, so the card is not in the data path -- but it is
in the machine, and its firmware wakes periodically to look for roaming candidates. With four
physical cores and both sides of the comparison pinned, there is no spare core for those interrupts
to land on. Measured on thor on 2026-11-16, two seconds of an idle link absorbed **435 received
packets and 5 interrupts**, so a ten-second window takes on roughly two thousand packets of work on
cores that are fully committed.

This is not worth eliminating, because the link has to stay up. It is worth measuring, so
`lib.sh` now records a `wifiDelta` column per cell as `irq/rx/tx`, on the same principle as the
throttle delta: a cumulative count says the card is sometimes busy, a delta across one cell says
that cell was disturbed. Mitigations applied by `usb-setup.sh` are power save off at both the
NetworkManager and the driver level, a pinned BSSID if `wifi.conf` sets one so the card does not roam
mid-sweep, and the card interrupt steered onto the client cpus -- mitigation rather than a fix, since
the client is merely the less sensitive half.

Results ship **between rounds, never inside a measured window.**

## Before measuring on either machine

`scripts/bench-usb.sh check` gates all of this and exits nonzero when the host is not ready. It
refuses outright on a machine with no measured clock cap, rather than borrowing thor's 62%, which is
a property of a 45 W part in a 15-inch chassis and means nothing on a 15 W part in a 13-inch one.

Known prerequisites, each of which has already bitten this work once:

- **~~Derive the 9380's clock cap.~~ Done 2026-11-27: 50%**, with `scripts/capsweep.sh`. See "The
  9380 clock cap" above for why the rig repo's `coresweep3.sh` was not the tool.
- **Pass environment to `sudo` explicitly.** 26.04's `sudo` is `sudo-rs` 0.2.13, and
  `sudo -E bench-usb.sh` dropped `RESULTS_DIR`, so the gate reported it unset. Write
  `sudo RESULTS_DIR=/mnt/results JAR=/mnt/loadtest.jar /mnt/scripts/bench-usb.sh check`.
- **~~Install `libsmbios-bin` into the USB image.~~ Done differently, 2026-11-19: the package does
  not exist in Ubuntu 26.04 at all, so this was never going to work.** The thermal mode now goes
  through `/sys/firmware/acpi/platform_profile`, which is in-kernel and needs no package, so it
  works on a bare live image. Verified on thor that writing `performance` there drives the same BIOS
  setting libsmbios used to: dell-wmi-sysman's `ThermalManagement` attribute moved
  `Optimized` -> `UltraPerformance` and back. `bench-usb.sh` now treats a wrong profile as a BAD
  that blocks rather than a WARN about a missing tool -- which is what it had been doing silently on
  both machines while the documentation claimed the mode was being set.
- **Stop the `adb-relay` container on thor**, or every cell is marked `CONTENDED` and discarded by
  `lib.sh`'s own rule.
- **`somaxconn` to 8192**, which `bench-usb.sh start` does. thor currently sits at 4096, below the
  `SO_BACKLOG` the sweeps request, which truncates the accept queue silently.
- **`RESULTS_DIR` on persistent storage.** Nothing in a RAM-resident session survives a reboot, and
  section 7.3 of `ENVIRONMENT.md` exists because numbers have already reached documents here without
  their raw record. `usb-setup.sh` points it at `BENCHDATA/results`, on the key itself.
- **A cell whose `wifiDelta` is far above the others is suspect**, and should be re-run rather than
  averaged in with a footnote.
