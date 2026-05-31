# rsync `--compare-dest` / `--link-dest` regression (3.4.1 → 3.4.3)

Incremental backups that push to an **rsync daemon** configured with
`use chroot = no` and use a **relative alternate-destination path**
(e.g. `--compare-dest=../prev`, `--link-dest=../prev`) **silently stopped
working in rsync 3.4.3**. Every file is re-transferred on each run, so an
incremental backup behaves like a full backup. rsync **3.4.1 is the last good
release**; 3.4.2 is also good.

This was reported in the wild (see [`report.png`](report.png) and
RsyncProject/rsync#929). This repository reproduces it deterministically and
**a CI job demonstrates it on every commit**.

## TL;DR

| Transfer to a daemon (`use chroot = no`), unchanged files, alt-dest `../ref` | 3.4.1 | 3.4.3 |
|---|---|---|
| `--compare-dest=../ref` | 0 transferred, dest empty ✅ | **all files re-copied** ❌ |
| `--link-dest=../ref` | 0 transferred, **hard-linked** ✅ | **all files re-copied, not linked** ❌ |

3.4.3 returns exit code **0** with **no warning** — the failure is silent.

## Root cause (git-bisected)

First bad commit:

> **`30656c5e`** — *“syscall: add symlink-race-safe `do_*_at()` wrappers and
> harden secure_relative_open”* (part of the CVE-2026-29518 / CVE-2026-43619
> symlink-race hardening shipped in the 3.4.2/3.4.3 line).

The receiver’s path-based syscalls (`do_unlink`, `do_link`, `do_stat`, …) were
replaced with `*_at` wrappers. Each wrapper is gated:

```c
if (!am_daemon || am_chrooted)
    return <plain syscall>;     /* unchanged for local / SSH / chrooted */
```

so behaviour only changes for **a daemon running with `use chroot = no`**, where
the operation is routed through the new `secure_relative_open()`. That function
**rejects any path containing a `..` component** (its own commit message:
*“reject any '..' component (bare '..', 'foo/..', 'subdir/..')”*). A relative
alt-dest such as `../prev` therefore can no longer be resolved, the basis-file
lookup in `try_dests_reg()` / `try_dests_non()` fails, and the generator falls
back to a full transfer.

The basis-dir matching loop itself, `MAX_BASIS_DIRS`, and the option parsing are
**unchanged** between 3.4.1 and 3.4.3 — this is not an off-by-one in the
compare-dest logic; it is a side effect of the security hardening.

## Scope

* **Affected:** rsync **daemon** + `use chroot = no` + a **relative** alt-dest
  containing `..`. (Common for rotating snapshots: `--link-dest=../yesterday`.)
* **Not affected:** local copies and `ssh`-transport (the wrappers fall through
  to the plain syscalls); daemons with `use chroot = yes`; and relative
  alt-dest paths that contain no `..`. The *number* of `--compare-dest` flags is
  irrelevant.

## Workarounds

* Set **`use chroot = yes`** on the daemon module (sets `am_chrooted`, so the
  wrappers become no-ops and 3.4.1 behaviour returns).
* Transfer over **ssh / locally** instead of to the daemon.
* **Pin rsync 3.4.1** until upstream fixes `..` handling for trusted alt-dest
  paths.
* Restructure so the alt-dest is reachable **without** `..`.
* ❌ *Not* a workaround: absolute alt-dest paths — they are clipped by
  pre-existing daemon path sanitisation in **both** 3.4.1 and 3.4.3.

## Reproduce it yourself

```sh
# Build the two official release tarballs (vendored under vendor/) and run the
# daemon demonstration. Requires only a C toolchain.
scripts/build-rsync.sh 3.4.1 vendor/rsync-3.4.1.tar.gz "$PWD/out/341"
scripts/build-rsync.sh 3.4.3 vendor/rsync-3.4.3.tar.gz "$PWD/out/343"
scripts/reproduce.sh "$PWD/out/341/rsync" "$PWD/out/343/rsync"
```

`reproduce.sh` exits **0** when the regression is reproduced (so a green CI run
means “confirmed”).

## What’s in this repo

```
.github/workflows/demonstrate-bug.yml   CI: build both versions + demonstrate, on every push
scripts/build-rsync.sh                   minimal build of an rsync release tarball
scripts/reproduce.sh                     daemon-mode demonstration + assertions
vendor/rsync-3.4.1.tar.gz                official source (download.samba.org)
vendor/rsync-3.4.3.tar.gz                official source (download.samba.org)
vendor/SHA256SUMS                        checksums for the vendored tarballs
report.png                               the original in-the-wild report
```
