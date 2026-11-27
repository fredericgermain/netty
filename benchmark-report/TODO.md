# Open

What is open in the benchmark work, with the next action and when the line can go. Conclusions live
in `FINDINGS.md`, the procedure in `RUNBOOK.md`, the two-machine protocol in `REPLICATION.md`; this
file is only the list of things not yet done.

## Blocked on the other machine

- **Rebuild the key, then boot the 9380 from it and let it bring itself up.** Since 2026-11-19. The
  first boot (2026-11-27) reached a shell but nothing ran by itself: the seed sat on ext4, which
  cloud-init's datasource skips, and it also showed a UAS reset, sshd half-installed, docker.io
  pulled from apt, and `docker run` failing on the overlay root. All four are fixed in the scripts
  and each fix was tried on the 9380 itself, but the key on the desk predates them. Plug it into
  thor (whose runtime quirk is still set, see below) and run `usb-build.sh` again. Then F12, pick
  it, wait. Success is a `results/boot-*.log` on the key, `cloud-init status --long` naming the vfat
  partition as its seed, and a readiness gate red only on the clock cap. Delete this line once that
  log exists. (`REPLICATION.md`, "The key")
- **Derive the 9380's clock cap** with the rig repo's `sweeps/coresweep3.sh` and add it to the table
  in `scripts/bench-usb.sh`, which refuses that machine until it is there. Since 2026-11-18. Delete
  when the table has a measured figure for `XPS 13 9380`.
- **Run the four anchor cells on the 9380, then thor, from the same key.** Since 2026-11-18. Blocked
  on the two above. Delete when both machines have a full set and the three-way outcome table in
  `REPLICATION.md` is filled in.

## Blocked on thor's configuration

- **Apply the `usb_quirks` ansible role.** Since 2026-11-26. The FF951's UAS quirk currently exists
  only in `/sys/module/usb_storage/parameters/quirks` and dies at reboot, after which a rebuild
  binds `uas` again and fails. `ansible-playbook playbooks/thor.yml -t usb_quirks` in `~/ansible`,
  which needs the Bitwarden ssh agent unlocked. Delete once
  `/etc/modprobe.d/ansible-usb-quirks.conf` exists on thor. Tracked in `~/ansible/TODO.md` too.
- **`sudo chown -R "$USER" ~/.m2`.** Since 2026-11-16. 3,491 root-owned files make any non-root
  maven build fail with `resolver-status.properties (Permission denied)`; the workaround used so far
  is building against a `cp -al` copy. See `loadtest/README.md`. Delete when the build runs clean
  without the copy.

## Measurement work the kernel upgrade unblocked

- **Repeat the io_uring size sweeps on 7.0.14.** The highest-value open item here. Every published
  figure was taken on 6.8.0-57, which predates send-zc buffer coalescing and send/recv bundles
  (6.10) and `IORING_ENTER_NO_IOWAIT` (6.15), so the SEND_ZC result is a property of that kernel
  rather than of io_uring. thor has run 7.0.14 since before 2026-11-18, so this is no longer blocked
  on anything. Record `IORING_SETUP_SINGLE_ISSUER` and `IORING_SETUP_DEFER_TASKRUN` per cell, and
  assert `IoUringBufferRing.isUsable()` before measuring. (`ENVIRONMENT.md` §3, `RUNBOOK.md` §6)
- **A7 is a fact with a shelf life.** Re-run `scripts/endpoint-probe.sh`
  immediately before publishing any figure from it; server-side group preferences move with fleet
  rollouts. Permanent line, do not delete.

## Repository hygiene

- **`microbench-ssl-jar-resources`**: local-only, 2 ahead of `origin/4.2`, no `fg` upstream. Push or
  drop. Since 2026-11-14.
- **`netty-tcnative` has uncommitted work from another session**: `pr997-comment.md` and a 7-file
  `scripts/musl-audit/`, from 2026-08, one `git clean` from gone. Not this work's to decide; raise it
  rather than acting. Since 2026-11-14.
