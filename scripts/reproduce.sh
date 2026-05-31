#!/usr/bin/env bash
# Demonstrate the rsync --compare-dest / --link-dest regression between
# 3.4.1 (last good) and 3.4.3 (regressed) when pushing to an rsync *daemon*
# configured with `use chroot = no`, using a relative alt-dest path (../ref).
#
# Usage: reproduce.sh <rsync-3.4.1-binary> <rsync-3.4.3-binary>
#
# Exit 0  => regression reproduced exactly as reported (CI "green = confirmed").
# Exit 1  => behaviour did not match the expected good/bad pattern.
set -u

GOOD="$1"   # expected: skips unchanged files (correct)
BAD="$2"    # expected: re-copies unchanged files (the bug)

# Run the two daemon scenarios for one rsync binary.
# Echoes: "<compare_dest_files_recopied> <link_dest_hardlinked:1|0>"
run_one() {
  local R="$1"
  local W port i
  W="$(mktemp -d)"
  port=$(( (RANDOM % 4000) + 30000 ))

  mkdir -p "$W/mod/ref" "$W/mod/cur" "$W/src"
  printf 'AAA\n' > "$W/src/a"
  printf 'BBB\n' > "$W/src/b"
  # Prior full backup already present, unchanged, in the reference dir.
  cp "$W/src/a" "$W/src/b" "$W/mod/ref/"

  {
    echo "use chroot = no"
    echo "port = $port"
    echo "address = 127.0.0.1"
    echo "pid file = $W/pid"
    echo "log file = $W/log"
    # Only meaningful when the daemon is started as root (e.g. in CI):
    if [ "$(id -u)" = "0" ]; then echo "uid = root"; echo "gid = root"; fi
    echo "[mod]"
    echo "  path = $W/mod"
    echo "  read only = false"
    echo "  hosts allow = 127.0.0.1"
  } > "$W/conf"

  "$R" --daemon --no-detach --config="$W/conf" >/dev/null 2>&1 &
  local dpid=$!
  for i in $(seq 1 100); do
    "$R" --port="$port" rsync://127.0.0.1/ >/dev/null 2>&1 && break
    sleep 0.1
  done

  # Scenario 1: --compare-dest=../ref with unchanged files.
  # Correct = nothing lands in dest. Bug = files re-copied into dest.
  "$R" -a --compare-dest=../ref "$W/src/" "rsync://127.0.0.1:$port/mod/cur/" >/dev/null 2>&1
  local cd_files
  cd_files=$(find "$W/mod/cur" -type f | wc -l | tr -d ' ')

  # Scenario 2: --link-dest=../ref with unchanged files.
  # Correct = dest file is a hard link to the reference (same inode).
  rm -rf "$W/mod/cur"; mkdir -p "$W/mod/cur"
  "$R" -a --link-dest=../ref "$W/src/" "rsync://127.0.0.1:$port/mod/cur/" >/dev/null 2>&1
  local hl=0 ia ir
  ia=$(stat -c %i "$W/mod/cur/a" 2>/dev/null || echo x)
  ir=$(stat -c %i "$W/mod/ref/a" 2>/dev/null || echo y)
  [ "$ia" = "$ir" ] && hl=1

  kill "$dpid" >/dev/null 2>&1
  wait "$dpid" 2>/dev/null
  rm -rf "$W"
  echo "$cd_files $hl"
}

vg=$("$GOOD" --version | head -1 | grep -oE '3\.4\.[0-9]+' || echo "?")
vb=$("$BAD"  --version | head -1 | grep -oE '3\.4\.[0-9]+' || echo "?")

read -r g_cd g_hl <<<"$(run_one "$GOOD")"
read -r b_cd b_hl <<<"$(run_one "$BAD")"

hl_str() { [ "$1" = "1" ] && echo "hardlinked (correct)" || echo "RE-COPIED (broken)"; }
cd_str() { [ "$1" = "0" ] && echo "0 files / skipped (correct)" || echo "$1 files RE-COPIED (broken)"; }

echo "============================================================"
echo " rsync --compare-dest / --link-dest regression demonstration"
echo " (push UNCHANGED files to a daemon with use chroot = no,"
echo "  alt-dest given as a relative path: ../ref)"
echo "============================================================"
printf '%-26s | %-30s | %-30s\n' "scenario" "rsync $vg (last good)" "rsync $vb (regressed)"
printf '%-26s-+-%-30s-+-%-30s\n' "--------------------------" "------------------------------" "------------------------------"
printf '%-26s | %-30s | %-30s\n' "--compare-dest=../ref" "$(cd_str "$g_cd")" "$(cd_str "$b_cd")"
printf '%-26s | %-30s | %-30s\n' "--link-dest=../ref"    "$(hl_str "$g_hl")" "$(hl_str "$b_hl")"
echo "============================================================"

# The reported regression: GOOD skips/hardlinks; BAD re-copies / fails to link.
if [ "$g_cd" = "0" ] && [ "$g_hl" = "1" ] && [ "$b_cd" -gt 0 ] && [ "$b_hl" = "0" ]; then
  echo "RESULT: REGRESSION REPRODUCED."
  echo "  $vg correctly skips/hard-links unchanged files via the relative alt-dest."
  echo "  $vb silently ignores the alt-dest and re-transfers everything"
  echo "  (incremental backups behave like full backups)."
  echo
  echo "Root cause: commit 30656c5e ('syscall: add symlink-race-safe do_*_at()"
  echo "wrappers and harden secure_relative_open', CVE-2026-29518 / -43619)."
  echo "secure_relative_open() rejects any path containing a '..' component, so a"
  echo "relative alt-dest such as ../ref is refused -> basis lookup fails -> full"
  echo "re-transfer. Triggers only for a daemon with 'use chroot = no'."
  exit 0
else
  echo "RESULT: pattern did NOT match the reported regression (see table above)."
  exit 1
fi
