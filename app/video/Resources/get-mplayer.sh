#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
# shellcheck disable=SC2006
# Backticks are intentional for Mac OS X 10.4 Tiger /bin/sh (bash 2.05b).
#
# Fetches MPlayer OSX Extended rev8 from the Raspberry Pi, verifies SHA-1 of
# both the disk image and the mplayer binary inside, and installs mplayer.app
# into ~/Library/Application Support/G4 Video/mplayer.app atomically.
#
# Usage:
#   sh get-mplayer.sh [pi_base_url] [dest_dir]

set -e

LC_ALL=C
export LC_ALL

PI_BASE=${1:-http://10.77.0.1:8080}
DEST_DIR=${2:-$HOME/Library/Application Support/G4 Video}
MPLAYER_DMG_NAME=${MPLAYER_DMG_NAME:-MPlayer-OSX-Extended_rev8.dmg}
MPLAYER_DMG_SHA1=${MPLAYER_DMG_SHA1:-a1947ea2d967f80d2eafd73c716a07db492a9e45}
MPLAYER_BIN_SHA1=${MPLAYER_BIN_SHA1:-bffa601652dbc6cb9958a5d7ff16e900e1c72c0e}
MIN_FREE_KB=${MIN_FREE_KB:-51200}
CURL_BIN=${CURL_BIN:-curl}
HDIUTIL_BIN=${HDIUTIL_BIN:-hdiutil}
OPENSSL_BIN=${OPENSSL_BIN:-openssl}
DF_BIN=${DF_BIN:-df}

WORK=`mktemp -d /tmp/g4mplayer.XXXXXX`
MP_MOUNT=""
CHILD_PID=""
STAGE_DIR=""

cleanup() {
  if [ -n "$CHILD_PID" ]; then
    kill "$CHILD_PID" >/dev/null 2>&1 || true
    wait "$CHILD_PID" >/dev/null 2>&1 || true
    CHILD_PID=""
  fi
  if [ -n "$MP_MOUNT" ]; then
    "$HDIUTIL_BIN" detach "$MP_MOUNT" -quiet >/dev/null 2>&1 \
      || "$HDIUTIL_BIN" detach -force "$MP_MOUNT" -quiet >/dev/null 2>&1 \
      || true
    MP_MOUNT=""
  fi
  if [ -n "$STAGE_DIR" ] && [ -d "$STAGE_DIR" ]; then
    rm -rf "$STAGE_DIR" >/dev/null 2>&1 || true
  fi
  if [ -n "$WORK" ] && [ -d "$WORK" ]; then
    rm -rf "$WORK" >/dev/null 2>&1 || true
  fi
}

on_signal() {
  cleanup
  exit 130
}

trap cleanup EXIT
trap on_signal HUP INT TERM

fail() {
  _f_code=$1
  _f_msg=$2
  printf 'ERROR %s %s\n' "$_f_code" "$_f_msg"
  exit 1
}

file_sha1() {
  "$OPENSSL_BIN" sha1 < "$1" | awk '{ print $NF }' | LC_ALL=C tr '[:upper:]' '[:lower:]'
}

check_free_space() {
  _cfs_path=$1
  while [ ! -d "$_cfs_path" ] && [ "$_cfs_path" != "/" ] && [ -n "$_cfs_path" ]; do
    _cfs_path=`dirname "$_cfs_path"`
  done
  [ -d "$_cfs_path" ] || _cfs_path="/"
  _cfs_kb=`"$DF_BIN" -k "$_cfs_path" 2>/dev/null | awk 'NR==2 { print $4 }'`
  case "$_cfs_kb" in
    ''|*[!0-9]*) return 0 ;;
  esac
  if [ "$_cfs_kb" -lt "$MIN_FREE_KB" ]; then
    return 1
  fi
  return 0
}

printf 'STAGE checking\n'

check_free_space "/tmp" || fail DISK_FULL "Not enough free disk space in /tmp to download MPlayer (at least 50 MB needed)."
check_free_space "$DEST_DIR" || fail DISK_FULL "Not enough free disk space to install MPlayer (at least 50 MB needed)."

mkdir -p "$DEST_DIR" 2>/dev/null || fail INSTALL_FAILED "Could not create $DEST_DIR."

TMP_DMG="$WORK/$MPLAYER_DMG_NAME"
HTTP_FILE="$WORK/http.code"
ERR_FILE="$WORK/curl.err"

printf 'STAGE downloading\n'

http_proxy='' HTTP_PROXY='' all_proxy='' ALL_PROXY='' \
  "$CURL_BIN" -s -S -m 300 -w '%{http_code}' -o "$TMP_DMG" \
  "$PI_BASE/drop/$MPLAYER_DMG_NAME" > "$HTTP_FILE" 2> "$ERR_FILE" &
CHILD_PID=$!
_curl_rc=0
wait "$CHILD_PID" || _curl_rc=$?
CHILD_PID=""

if [ "$_curl_rc" -eq 23 ] || grep -Eiq 'no space|disk full' "$ERR_FILE" 2>/dev/null; then
  fail DISK_FULL "Not enough free disk space to save the MPlayer download."
fi
if [ "$_curl_rc" -ne 0 ]; then
  fail PI_UNREACHABLE "Could not reach the Raspberry Pi at $PI_BASE. Check that the Ethernet cable is connected and the Pi is running."
fi

_http_code=`LC_ALL=C tr -d '\012\015 ' < "$HTTP_FILE"`
case "$_http_code" in
  200) ;;
  404|403)
    fail MISSING_ON_PI "MPlayer is not on the Raspberry Pi. On the Pi, run ./setup.sh update (or put $MPLAYER_DMG_NAME in /var/lib/g4music/drop/)."
    ;;
  000|'')
    fail PI_UNREACHABLE "Could not reach the Raspberry Pi at $PI_BASE. Check that the Ethernet cable is connected and the Pi is running."
    ;;
  *)
    fail PI_UNREACHABLE "The Raspberry Pi returned HTTP $_http_code while downloading MPlayer."
    ;;
esac

if [ ! -f "$TMP_DMG" ] || [ ! -s "$TMP_DMG" ]; then
  fail BAD_CHECKSUM "The downloaded MPlayer disk image is empty."
fi

printf 'STAGE verifying\n'

_dmg_got=`file_sha1 "$TMP_DMG"`
if [ "$_dmg_got" != "$MPLAYER_DMG_SHA1" ]; then
  fail BAD_CHECKSUM "The MPlayer disk image failed its SHA-1 checksum check. On the Pi, run ./setup.sh update and try again."
fi

printf 'STAGE mounting\n'

_mp_mnt="$WORK/mp-mnt"
mkdir -p "$_mp_mnt"
"$HDIUTIL_BIN" attach -nobrowse -readonly -mountpoint "$_mp_mnt" "$TMP_DMG" </dev/null >/dev/null 2>"$WORK/hdiutil.err" &
CHILD_PID=$!
_att_rc=0
wait "$CHILD_PID" || _att_rc=$?
CHILD_PID=""
if [ "$_att_rc" -ne 0 ]; then
  fail MOUNT_FAILED "Could not open the MPlayer disk image."
fi
MP_MOUNT="$_mp_mnt"

_mp_found=`find "$_mp_mnt" -type f -name mplayer 2>/dev/null | head -n 1 || true`
if [ -z "$_mp_found" ] || [ ! -f "$_mp_found" ]; then
  fail BAD_CHECKSUM "The MPlayer program was not found inside the disk image."
fi

_mp_bin_got=`file_sha1 "$_mp_found"`
if [ "$_mp_bin_got" != "$MPLAYER_BIN_SHA1" ]; then
  fail BAD_CHECKSUM "The MPlayer program inside the disk image failed its SHA-1 checksum check."
fi

printf 'STAGE installing\n'

STAGE_DIR="$DEST_DIR/.mplayer.app.staging.$$"
rm -rf "$STAGE_DIR"
mkdir -p "$STAGE_DIR/Contents/MacOS" 2>/dev/null || fail INSTALL_FAILED "Could not create staging folder in $DEST_DIR."

if ! cp "$_mp_found" "$STAGE_DIR/Contents/MacOS/mplayer" 2>"$WORK/cp.err"; then
  if grep -Eiq 'no space|disk full' "$WORK/cp.err" 2>/dev/null; then
    fail DISK_FULL "Not enough free disk space to copy MPlayer."
  fi
  fail INSTALL_FAILED "Could not copy MPlayer into $DEST_DIR."
fi
chmod 0755 "$STAGE_DIR/Contents/MacOS/mplayer"

_inst_sha=`file_sha1 "$STAGE_DIR/Contents/MacOS/mplayer"`
if [ "$_inst_sha" != "$MPLAYER_BIN_SHA1" ]; then
  fail DISK_FULL "Copied MPlayer binary is incomplete (disk may be full)."
fi

FINAL_APP="$DEST_DIR/mplayer.app"
BACKUP_APP="$DEST_DIR/.mplayer.app.old.$$"
rm -rf "$BACKUP_APP"
if [ -e "$FINAL_APP" ]; then
  mv "$FINAL_APP" "$BACKUP_APP" || fail INSTALL_FAILED "Could not replace existing MPlayer."
fi
if mv "$STAGE_DIR" "$FINAL_APP"; then
  STAGE_DIR=""
  rm -rf "$BACKUP_APP"
else
  if [ -e "$BACKUP_APP" ]; then
    mv "$BACKUP_APP" "$FINAL_APP" >/dev/null 2>&1 || true
  fi
  fail INSTALL_FAILED "Could not install MPlayer into $FINAL_APP."
fi

"$HDIUTIL_BIN" detach "$MP_MOUNT" -quiet >/dev/null 2>&1 || true
MP_MOUNT=""

printf 'OK %s\n' "$FINAL_APP/Contents/MacOS/mplayer"
exit 0
