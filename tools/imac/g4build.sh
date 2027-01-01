#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
# shellcheck disable=SC2003,SC2006,SC2010,SC2012,SC2046,SC2086,SC2162,SC2230
# Disabled codes are intentional for Mac OS X 10.4 Tiger /bin/sh (bash 2.05b):
# backticks, expr arithmetic, ls -1t crash-log mtime sorting, intentional
# CFLAGS/FRAMEWORKS word splitting, and `which gcc` probe output.
#
# Runs on the iMac (Mac OS X 10.4 Tiger, bash 2.05b /bin/sh, curl 7.1x,
# openssl 0.9.7, gzip).
#
# Usage:
#   sh g4build.sh [--send-log]            Build G4 Music.app (fetches app.zip
#                                         from the Pi if needed), install into
#                                         /Applications, and launch.
#   sh g4build.sh [--send-log] video      Build G4 Video.app (fetches app.zip
#                                         and MPlayer-OSX-Extended_rev8.dmg
#                                         from the Pi if needed), install, and
#                                         launch.
#   sh g4build.sh [--send-log] chat       Build G4 Chat.app from app/chat/,
#                                         install into /Applications, and launch.
#   sh g4build.sh probe                   Send OS/gcc/QuickTime versions and
#                                         Tiger framework header word list to
#                                         the Pi.
#   sh g4build.sh log                     Send G4Music.log, G4Video.log,
#                                         G4Chat.log (if present), crash
#                                         log tails and ps memory line to Pi.
#   sh g4build.sh dmg                     Create "G4 Music <version>.dmg" on
#                                         the Desktop from G4 Music.app.
#   sh g4build.sh dmg-video               Create "G4 Video <version>.dmg" on
#                                         the Desktop from G4 Video.app (with
#                                         Applications link, GPL-2.0.txt, and
#                                         README-MPlayer.txt).
#   sh g4build.sh release                 Build all three apps in a temp folder
#                                         (without MPlayer, without touching
#                                         /Applications) and write release DMGs
#                                         + SHA1SUMS.txt to ~/Desktop/Sunflower/.
#
# Build logs are only sent to the Pi when --send-log or SEND_LOG=1 is set.
# Only the fixed items above are ever sent; never arbitrary files or clipboard.

set -e

LC_ALL=C
export LC_ALL

PI_BASE=${PI_BASE:-http://10.77.0.1:8080}
DROP_DIR=${DROP_DIR:-$HOME/Desktop/Drop}
APPS_DIR=${APPS_DIR:-/Applications}
DMG_DIR=${DMG_DIR:-$HOME/Desktop}
RELEASE_DIR=${RELEASE_DIR:-$HOME/Desktop/Sunflower}
RELEASE_TAG=${RELEASE_TAG:-v2.0}
REPO_URL=${REPO_URL:-https://github.com/fhoeg/sunflower}
APP_NAME=${APP_NAME:-G4 Music}
VIDEO_APP_NAME=${VIDEO_APP_NAME:-G4 Video}
CHAT_APP_NAME=${CHAT_APP_NAME:-G4 Chat}
APP_ZIP=${APP_ZIP:-$DROP_DIR/app.zip}
MPLAYER_DMG=${MPLAYER_DMG:-$DROP_DIR/MPlayer-OSX-Extended_rev8.dmg}
MPLAYER_DMG_SHA1=${MPLAYER_DMG_SHA1:-a1947ea2d967f80d2eafd73c716a07db492a9e45}
MPLAYER_BIN_SHA1=${MPLAYER_BIN_SHA1:-bffa601652dbc6cb9958a5d7ff16e900e1c72c0e}
MPLAYER_ZIP=${MPLAYER_ZIP:-}
SEND_LOG=${SEND_LOG:-0}
VIDEO_DIST_DIR=${VIDEO_DIST_DIR:-}
PICTURE_VIEW_SRC=${PICTURE_VIEW_SRC:-}
APP_SRC=${APP_SRC:-}
CC=${CC:-gcc}
CFLAGS=${CFLAGS:--O2 -Wall}
FRAMEWORKS=${FRAMEWORKS:-}
NO_LAUNCH=${NO_LAUNCH:-0}
CHUNK_SIZE=${CHUNK_SIZE:-3800}
APP_LOG=${APP_LOG:-$HOME/Library/Logs/G4Music.log}
VIDEO_LOG=${VIDEO_LOG:-$HOME/Library/Logs/G4Video.log}
CHAT_LOG=${CHAT_LOG:-$HOME/Library/Logs/G4Chat.log}
CRASH_DIR=${CRASH_DIR:-$HOME/Library/Logs/CrashReporter}
CRASH_LINES=${CRASH_LINES:-200}
HEADER_DIRS=${HEADER_DIRS:-}
PS_CMD=${PS_CMD:-}
RUN_ID=${RUN_ID:-`date +%Y%m%d-%H%M%S`-$$}

WORK=`mktemp -d /tmp/g4build.XXXXXX`
MP_MOUNT=""
cleanup() {
  if [ -n "$MP_MOUNT" ]; then
    hdiutil detach "$MP_MOUNT" -quiet >/dev/null 2>&1 || hdiutil detach -force "$MP_MOUNT" -quiet >/dev/null 2>&1 || true
    MP_MOUNT=""
  fi
  rm -rf "$WORK"
}
trap cleanup EXIT HUP INT TERM

usage() {
  cat <<'EOF'
usage: sh g4build.sh [--send-log] [build | video | chat | probe | log | dmg | dmg-video | release]
  build      (default) fetch/unpack app.zip, compile G4 Music, install, launch
  video                fetch/unpack app.zip and MPlayer dmg, compile G4 Video, install, launch
  chat                 fetch/unpack app.zip, compile G4 Chat, install, launch
  probe                send OS/gcc/QuickTime versions and Tiger header word list to the Pi
  log                  send app logs, crash logs, and ps memory usage to the Pi
  dmg                  pack installed G4 Music.app + Applications link into a .dmg
  dmg-video            pack installed G4 Video.app + Applications link + GPL/notice into a .dmg
  release              build all three apps in a temp folder and pack release .dmg files + SHA1SUMS.txt
  --send-log           opt-in: send compiler output to the Pi's nginx log (or set SEND_LOG=1)
EOF
}

file_sha1() {
  openssl sha1 < "$1" | awk '{ print $NF }' | LC_ALL=C tr '[:upper:]' '[:lower:]'
}

fetch_drop_file() {
  _fdf_name=$1
  _fdf_dst=$2
  _fdf_dir=`dirname "$_fdf_dst"`
  mkdir -p "$_fdf_dir"
  _fdf_tmp="$WORK/fetch-$_fdf_name"
  echo "fetching $_fdf_name from $PI_BASE/drop/$_fdf_name ..."
  if http_proxy='' HTTP_PROXY='' all_proxy='' ALL_PROXY='' \
     curl -f -s -S -m 300 -o "$_fdf_tmp" "$PI_BASE/drop/$_fdf_name"; then
    mv "$_fdf_tmp" "$_fdf_dst"
    return 0
  fi
  rm -f "$_fdf_tmp"
  return 1
}

maybe_send_build_log() {
  _msbl_name=$1
  _msbl_file=$2
  if [ "$SEND_LOG" = "1" ]; then
    send_file "$_msbl_name" "$_msbl_file" || echo "g4build: warning: could not send build log to Pi" >&2
  fi
}

# Send a file to the Pi via gzip + base64url chunks in GET /imac-log/... URLs.
# Only fixed item names are allowed.
send_file() {
  _sf_name=$1
  _sf_file=$2
  case "$_sf_name" in
    build|video-build|chat-build|probe-info|tiger-words|app-log|video-log|chat-log|crash-log|video-crash-log|chat-crash-log|ps) ;;
    *)
      echo "g4build: refusing unknown log item: $_sf_name" >&2
      return 1
      ;;
  esac
  if [ ! -f "$_sf_file" ]; then
    echo "g4build: missing file to send: $_sf_file" >&2
    return 1
  fi

  _sf_dir="$WORK/send-$_sf_name"
  rm -rf "$_sf_dir"
  mkdir -p "$_sf_dir"

  gzip -c "$_sf_file" > "$_sf_dir/payload.gz" || return 1
  # OpenSSL 0.9.7 on Tiger has no -A flag; strip CR/LF and '=' with tr.
  openssl enc -base64 < "$_sf_dir/payload.gz" \
    | LC_ALL=C tr '+/' '-_' \
    | LC_ALL=C tr -d '\012\015=' > "$_sf_dir/payload.b64" || return 1

  if [ ! -s "$_sf_dir/payload.b64" ]; then
    echo "g4build: empty encoded payload for $_sf_name" >&2
    return 1
  fi

  split -b "$CHUNK_SIZE" -a 4 "$_sf_dir/payload.b64" "$_sf_dir/p." || return 1

  _sf_total=0
  for _sf_pf in "$_sf_dir"/p.*; do
    [ -f "$_sf_pf" ] || continue
    _sf_total=`expr $_sf_total + 1`
  done
  if [ "$_sf_total" -eq 0 ]; then
    echo "g4build: no chunks generated for $_sf_name" >&2
    return 1
  fi

  _sf_n=0
  for _sf_pf in "$_sf_dir"/p.*; do
    [ -f "$_sf_pf" ] || continue
    _sf_n=`expr $_sf_n + 1`
    _sf_piece=`cat "$_sf_pf"`
    _sf_url="$PI_BASE/imac-log/$RUN_ID/$_sf_name/$_sf_n-$_sf_total/$_sf_piece"
    _sf_code=`http_proxy='' HTTP_PROXY='' all_proxy='' ALL_PROXY='' \
      curl -s -m 15 -o /dev/null -w '%{http_code}' "$_sf_url"` || {
      echo "g4build: failed sending $_sf_name piece $_sf_n/$_sf_total to $PI_BASE" >&2
      return 1
    }
    case "$_sf_code" in
      404|200|204) ;;
      *)
        echo "g4build: unexpected HTTP $_sf_code sending $_sf_name piece $_sf_n/$_sf_total" >&2
        return 1
        ;;
    esac
  done

  echo "sent $_sf_name ($_sf_total piece(s), run $RUN_ID)"
  return 0
}

read_plist_version() {
  _rpv_plist=$1
  _rpv_short=`defaults read "$_rpv_plist" CFBundleShortVersionString 2>/dev/null || true`
  _rpv_ver=`defaults read "$_rpv_plist" CFBundleVersion 2>/dev/null || true`
  if [ -n "$_rpv_short" ] || [ -n "$_rpv_ver" ]; then
    printf '%s (build %s)\n' "${_rpv_short:-?}" "${_rpv_ver:-?}"
  fi
}

cmd_probe() {
  _pr_info="$WORK/probe-info.txt"
  _pr_words="$WORK/tiger-words.txt"
  _pr_raw="$WORK/raw-headers.txt"
  : > "$_pr_raw"

  _pr_hcount=0
  if [ -n "$HEADER_DIRS" ]; then
    _pr_list="$HEADER_DIRS"
  else
    _pr_list="/System/Library/Frameworks/Foundation.framework/Headers"
    _pr_list="$_pr_list:/System/Library/Frameworks/AppKit.framework/Headers"
    _pr_list="$_pr_list:/System/Library/Frameworks/CoreFoundation.framework/Headers"
    _pr_list="$_pr_list:/System/Library/Frameworks/CoreAudio.framework/Headers"
    _pr_list="$_pr_list:/System/Library/Frameworks/ApplicationServices.framework/Frameworks/CoreGraphics.framework/Headers"
    _pr_list="$_pr_list:/System/Library/Frameworks/QTKit.framework/Headers"
    _pr_list="$_pr_list:/System/Library/Frameworks/CoreServices.framework/Frameworks/OSServices.framework/Headers/Power.h"
    _pr_list="$_pr_list:/System/Library/Frameworks/QuickTime.framework/Headers/Movies.h"
  fi

  _pr_scan_report="$WORK/scan-report.txt"
  : > "$_pr_scan_report"

  _pr_old_ifs=$IFS
  IFS=':'
  set -f
  set -- $_pr_list
  set +f
  IFS=$_pr_old_ifs

  for _pr_entry in "$@"; do
    [ -n "$_pr_entry" ] || continue
    if [ -d "$_pr_entry" ]; then
      find "$_pr_entry/." -name '*.h' \( -type f -o -type l \) -print0 > "$WORK/dir.z" 2>/dev/null || true
      _pr_dcount=`find "$_pr_entry/." -name '*.h' \( -type f -o -type l \) -print 2>/dev/null | wc -l | tr -d ' '`
      printf '  %s: %s header(s)\n' "$_pr_entry" "$_pr_dcount" >> "$_pr_scan_report"
      _pr_hcount=`expr $_pr_hcount + $_pr_dcount`
      if [ -s "$WORK/dir.z" ]; then
        xargs -0 cat < "$WORK/dir.z" >> "$_pr_raw" 2>/dev/null || true
      fi
    elif [ -f "$_pr_entry" ]; then
      printf '  %s: 1 header\n' "$_pr_entry" >> "$_pr_scan_report"
      _pr_hcount=`expr $_pr_hcount + 1`
      cat "$_pr_entry" >> "$_pr_raw" 2>/dev/null || true
    else
      printf '  %s: (not found)\n' "$_pr_entry" >> "$_pr_scan_report"
    fi
  done

  LC_ALL=C tr -cs 'A-Za-z0-9_' '\012' < "$_pr_raw" \
    | grep '^[A-Za-z_]' \
    | LC_ALL=C sort -u > "$_pr_words" || true

  _pr_wcount=`wc -l < "$_pr_words" | tr -d ' '`

  {
    echo "=== G4 Music Tiger probe ==="
    echo "run: $RUN_ID"
    echo "date: `date`"
    echo "uname: `uname -a`"
    echo ""
    echo "--- sw_vers ---"
    sw_vers 2>&1 || true
    echo ""
    echo "--- gcc ---"
    echo "which gcc: `which gcc 2>&1 || true`"
    gcc --version 2>&1 || true
    echo ""
    echo "--- QuickTime / QTKit ---"
    _pr_v=`read_plist_version "/System/Library/Frameworks/QuickTime.framework/Versions/A/Resources/Info"`
    echo "QuickTime.framework Info: ${_pr_v:-(not found)}"
    _pr_v=`read_plist_version "/System/Library/Frameworks/QuickTime.framework/Versions/A/Resources/version"`
    echo "QuickTime.framework version: ${_pr_v:-(not found)}"
    _pr_v=`read_plist_version "/System/Library/Frameworks/QTKit.framework/Versions/A/Resources/Info"`
    echo "QTKit.framework Info: ${_pr_v:-(not found)}"
    _pr_v=`read_plist_version "/Applications/QuickTime Player.app/Contents/Info"`
    echo "QuickTime Player.app: ${_pr_v:-(not found)}"
    echo ""
    echo "--- tools ---"
    echo "sh: `/bin/sh --version 2>&1 | head -n 1 || true`"
    echo "curl: `curl --version 2>&1 | head -n 1 || true`"
    echo "openssl: `openssl version 2>&1 | head -n 1 || true`"
    echo "gzip: `gzip --version 2>&1 | head -n 1 || true`"
    echo ""
    echo "--- headers scanned ---"
    cat "$_pr_scan_report"
    echo "total headers: $_pr_hcount"
    echo "unique words: $_pr_wcount"
  } > "$_pr_info"

  echo "G4 Music probe: $_pr_hcount header(s), $_pr_wcount unique word(s)"
  send_file probe-info "$_pr_info" || exit 1
  send_file tiger-words "$_pr_words" || exit 1
  echo "PROBE OK (run $RUN_ID)"
}

find_crash_log() {
  if [ ! -d "$CRASH_DIR" ]; then
    return 1
  fi
  # Prefer Tiger CrashReporter names, else newest matching crash/ips file.
  for _fc_cand in \
    "$CRASH_DIR/$APP_NAME.crash.log" \
    "$CRASH_DIR/G4Music.crash.log"
  do
    if [ -f "$_fc_cand" ]; then
      printf '%s\n' "$_fc_cand"
      return 0
    fi
  done
  _fc_newest=`ls -1t "$CRASH_DIR" 2>/dev/null | grep -E '^(G4 Music|G4Music).*\.(crash(\.log)?|ips)$' | head -n 1 || true`
  if [ -n "$_fc_newest" ] && [ -f "$CRASH_DIR/$_fc_newest" ]; then
    printf '%s\n' "$CRASH_DIR/$_fc_newest"
    return 0
  fi
  return 1
}

find_video_crash_log() {
  if [ ! -d "$CRASH_DIR" ]; then
    return 1
  fi
  for _fvc_cand in \
    "$CRASH_DIR/$VIDEO_APP_NAME.crash.log" \
    "$CRASH_DIR/G4Video.crash.log"
  do
    if [ -f "$_fvc_cand" ]; then
      printf '%s\n' "$_fvc_cand"
      return 0
    fi
  done
  _fvc_newest=`ls -1t "$CRASH_DIR" 2>/dev/null | grep -E '^(G4 Video|G4Video).*\.(crash(\.log)?|ips)$' | head -n 1 || true`
  if [ -n "$_fvc_newest" ] && [ -f "$CRASH_DIR/$_fvc_newest" ]; then
    printf '%s\n' "$CRASH_DIR/$_fvc_newest"
    return 0
  fi
  return 1
}

find_chat_crash_log() {
  if [ ! -d "$CRASH_DIR" ]; then
    return 1
  fi
  for _fcc_cand in \
    "$CRASH_DIR/$CHAT_APP_NAME.crash.log" \
    "$CRASH_DIR/G4Chat.crash.log"
  do
    if [ -f "$_fcc_cand" ]; then
      printf '%s\n' "$_fcc_cand"
      return 0
    fi
  done
  _fcc_newest=`ls -1t "$CRASH_DIR" 2>/dev/null | grep -E '^(G4 Chat|G4Chat)[^ ]*\.(crash(\.log)?|ips)$' | head -n 1 || true`
  if [ -n "$_fcc_newest" ] && [ -f "$CRASH_DIR/$_fcc_newest" ]; then
    printf '%s\n' "$CRASH_DIR/$_fcc_newest"
    return 0
  fi
  return 1
}

cmd_log() {
  _lg_app="$WORK/app-log.txt"
  _lg_vid="$WORK/video-log.txt"
  _lg_chat="$WORK/chat-log.txt"
  _lg_crash="$WORK/crash-log.txt"
  _lg_vcrash="$WORK/video-crash-log.txt"
  _lg_ccrash="$WORK/chat-crash-log.txt"
  _lg_ps="$WORK/ps.txt"

  if [ -f "$APP_LOG" ]; then
    cp "$APP_LOG" "$_lg_app"
  else
    printf '(no app log at %s)\n' "$APP_LOG" > "$_lg_app"
  fi

  if [ -f "$VIDEO_LOG" ]; then
    cp "$VIDEO_LOG" "$_lg_vid"
  else
    printf '(no video log at %s)\n' "$VIDEO_LOG" > "$_lg_vid"
  fi

  if [ -f "$CHAT_LOG" ]; then
    cp "$CHAT_LOG" "$_lg_chat"
  fi

  _lg_cfile=`find_crash_log || true`
  if [ -n "$_lg_cfile" ] && [ -f "$_lg_cfile" ]; then
    {
      echo "=== $_lg_cfile (last $CRASH_LINES lines) ==="
      tail -n "$CRASH_LINES" "$_lg_cfile"
    } > "$_lg_crash"
  else
    printf '(no crash log found in %s)\n' "$CRASH_DIR" > "$_lg_crash"
  fi

  _lg_vcfile=`find_video_crash_log || true`
  if [ -n "$_lg_vcfile" ] && [ -f "$_lg_vcfile" ]; then
    {
      echo "=== $_lg_vcfile (last $CRASH_LINES lines) ==="
      tail -n "$CRASH_LINES" "$_lg_vcfile"
    } > "$_lg_vcrash"
  fi

  _lg_ccfile=`find_chat_crash_log || true`
  if [ -n "$_lg_ccfile" ] && [ -f "$_lg_ccfile" ]; then
    {
      echo "=== $_lg_ccfile (last $CRASH_LINES lines) ==="
      tail -n "$CRASH_LINES" "$_lg_ccfile"
    } > "$_lg_ccrash"
  fi

  {
    echo "=== G4 Music / G4 Video / G4 Chat process memory ==="
    echo "date: `date`"
    echo "uptime: `uptime 2>&1 || true`"
    if [ -n "$PS_CMD" ]; then
      sh -c "$PS_CMD"
    else
      ps -ax -o pid,rss,vsz,%cpu,%mem,time,command 2>&1
    fi | awk '
      NR == 1 { print; next }
      (/G4 Music\.app/ || /G4Music/ || /\/G4 Music( |$)/ || /G4 Video\.app/ || /G4Video/ || /\/G4 Video( |$)/ || /G4 Chat\.app/ || /G4Chat/ || /\/G4 Chat( |$)/ || /mplayer/) && !/g4build/ && !/awk/ { print; found = 1 }
      END { if (!found) print "(G4 Music / G4 Video not running)" }
    '
  } > "$_lg_ps"

  send_file app-log "$_lg_app" || exit 1
  send_file video-log "$_lg_vid" || exit 1
  if [ -f "$_lg_chat" ]; then
    send_file chat-log "$_lg_chat" || exit 1
  fi
  send_file crash-log "$_lg_crash" || exit 1
  if [ -f "$_lg_vcrash" ]; then
    send_file video-crash-log "$_lg_vcrash" || exit 1
  fi
  if [ -f "$_lg_ccrash" ]; then
    send_file chat-crash-log "$_lg_ccrash" || exit 1
  fi
  send_file ps "$_lg_ps" || exit 1
  echo "LOG OK (run $RUN_ID)"
}

extract_exec_name() {
  _ee_plist=$1
  _ee_val=""
  if [ -f "$_ee_plist" ]; then
    _ee_val=`awk '
      /<key>CFBundleExecutable<\/key>/ {
        found = 1
        sub(/^.*<key>CFBundleExecutable<\/key>/, "")
      }
      found && /<string>/ {
        sub(/^.*<string>/, "")
        sub(/<\/string>.*$/, "")
        print
        exit
      }
    ' "$_ee_plist"`
  fi
  case "$_ee_val" in
    ''|*/*|*..*) _ee_val="G4Music" ;;
  esac
  printf '%s\n' "$_ee_val"
}

write_default_plist() {
  _wdp_out=$1
  _wdp_exec=$2
  _wdp_ver=$3
  _wdp_name=${4:-$APP_NAME}
  cat > "$_wdp_out" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key>
	<string>English</string>
	<key>CFBundleExecutable</key>
	<string>$_wdp_exec</string>
	<key>CFBundleIdentifier</key>
	<string>local.g4music.app</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundleName</key>
	<string>$_wdp_name</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>$_wdp_ver</string>
	<key>CFBundleSignature</key>
	<string>????</string>
	<key>CFBundleVersion</key>
	<string>$_wdp_ver</string>
</dict>
</plist>
EOF
}

cmd_build() {
  _cb_subdir=${1:-}
  _cb_app_name=${2:-$APP_NAME}
  _cb_def_exec=${3:-G4Music}
  _cb_def_fw=${4:-}
  _cb_log_item=${5:-build}
  _cb_with_api=${6:-0}

  if [ -n "$APP_SRC" ]; then
    if [ ! -d "$APP_SRC" ]; then
      echo "g4build: APP_SRC directory not found: $APP_SRC" >&2
      exit 1
    fi
    SRC_DIR="$APP_SRC"
  else
    if [ ! -f "$APP_ZIP" ]; then
      fetch_drop_file "app.zip" "$APP_ZIP" || {
        echo "g4build: $APP_ZIP not found and could not fetch from $PI_BASE/drop/app.zip" >&2
        exit 1
      }
    fi
    mkdir -p "$WORK/src"
    unzip -qo "$APP_ZIP" -d "$WORK/src"
    if [ -d "$WORK/src/app" ]; then
      SRC_DIR="$WORK/src/app"
    else
      SRC_DIR="$WORK/src"
    fi
  fi

  if [ -n "$_cb_subdir" ]; then
    TARGET_SRC="$SRC_DIR/$_cb_subdir"
    if [ ! -d "$TARGET_SRC" ]; then
      echo "g4build: source directory not found: $TARGET_SRC" >&2
      exit 1
    fi
  else
    TARGET_SRC="$SRC_DIR"
  fi

  VERSION="unknown"
  if [ -f "$TARGET_SRC/VERSION" ]; then
    _v=`LC_ALL=C tr -d '\012\015' < "$TARGET_SRC/VERSION" | sed 's/^[ 	]*//;s/[ 	]*$//'`
    [ -n "$_v" ] && VERSION="$_v"
  fi
  echo "$_cb_app_name $VERSION"

  EXEC_NAME=`extract_exec_name "$TARGET_SRC/Info.plist"`
  if [ "$EXEC_NAME" = "G4Music" ] && [ ! -f "$TARGET_SRC/Info.plist" ]; then
    EXEC_NAME="$_cb_def_exec"
  fi
  STAGE_APP="$WORK/stage/$_cb_app_name.app"
  mkdir -p "$STAGE_APP/Contents/MacOS" "$STAGE_APP/Contents/Resources"
  printf 'APPL????' > "$STAGE_APP/Contents/PkgInfo"

  if [ -f "$TARGET_SRC/Info.plist" ]; then
    awk -v ver="$VERSION" '{ gsub(/@VERSION@/, ver); print }' \
      "$TARGET_SRC/Info.plist" > "$STAGE_APP/Contents/Info.plist"
  else
    write_default_plist "$STAGE_APP/Contents/Info.plist" "$EXEC_NAME" "$VERSION" "$_cb_app_name"
  fi

  if [ -f "$TARGET_SRC/VERSION" ]; then
    cp "$TARGET_SRC/VERSION" "$STAGE_APP/Contents/Resources/VERSION"
  fi
  for _ic_f in "$TARGET_SRC"/*.icns; do
    [ -f "$_ic_f" ] && cp "$_ic_f" "$STAGE_APP/Contents/Resources/"
  done
  if [ -d "$TARGET_SRC/Resources" ]; then
    cp -R "$TARGET_SRC/Resources/"* "$STAGE_APP/Contents/Resources/" 2>/dev/null || true
  fi
  if [ -d "$TARGET_SRC/marbles" ]; then
    mkdir -p "$STAGE_APP/Contents/Resources/marbles"
    for _mb_f in "$TARGET_SRC/marbles"/*.png; do
      [ -f "$_mb_f" ] && cp "$_mb_f" "$STAGE_APP/Contents/Resources/marbles/"
    done
  fi

  if [ -z "$FRAMEWORKS" ]; then
    if [ -n "$_cb_def_fw" ]; then
      _fw="$_cb_def_fw"
    else
      _fw="-framework Cocoa -framework QTKit -framework CoreServices"
      if [ -d "/System/Library/Frameworks/QuickTime.framework" ]; then
        _fw="$_fw -framework QuickTime"
      fi
    fi
  else
    _fw="$FRAMEWORKS"
  fi
  if [ "$_fw" = "none" ]; then
    _fw=""
  fi

  # Collect top-level .m and .c source files in TARGET_SRC only (skip subdirs like tests/).
  set --
  if [ "$_cb_with_api" = "1" ] && [ -n "$_cb_subdir" ] && [ -f "$SRC_DIR/Api.m" ]; then
    set -- "$@" "$SRC_DIR/Api.m"
  fi
  for _src_f in "$TARGET_SRC"/*.m "$TARGET_SRC"/*.c; do
    [ -f "$_src_f" ] && set -- "$@" "$_src_f"
  done

  BUILD_LOG="$WORK/$_cb_log_item.log"
  CC_OUT="$WORK/cc.out"
  : > "$CC_OUT"

  {
    echo "=== $_cb_app_name build ==="
    echo "run: $RUN_ID"
    echo "version: $VERSION"
    echo "date: `date`"
    echo "cc: $CC $CFLAGS"
    echo "frameworks: ${_fw:-(none)}"
    echo "sources: $#"
  } > "$BUILD_LOG"

  if [ $# -eq 0 ]; then
    echo "error: no .m or .c source files found in $TARGET_SRC" > "$CC_OUT"
    _cc_rc=1
  else
    if [ -n "$_cb_subdir" ]; then
      if "$CC" $CFLAGS -I"$SRC_DIR" -I"$TARGET_SRC" -o "$STAGE_APP/Contents/MacOS/$EXEC_NAME" "$@" $_fw > "$CC_OUT" 2>&1; then
        _cc_rc=0
      else
        _cc_rc=$?
      fi
    else
      if "$CC" $CFLAGS -I"$SRC_DIR" -o "$STAGE_APP/Contents/MacOS/$EXEC_NAME" "$@" $_fw > "$CC_OUT" 2>&1; then
        _cc_rc=0
      else
        _cc_rc=$?
      fi
    fi
  fi

  {
    echo "--- compiler output ---"
    cat "$CC_OUT"
    echo "--- result ---"
    echo "exit_status: $_cc_rc"
  } >> "$BUILD_LOG"

  if [ "$_cc_rc" -ne 0 ] || [ ! -x "$STAGE_APP/Contents/MacOS/$EXEC_NAME" ]; then
    echo "BUILD FAILED (version $VERSION)"
    _errs=`grep -E '(: (fatal )?error:|^error:|^fatal:|Undefined symbols|^ld:|/ld:|collect2:)' "$CC_OUT" | grep -v ': warning:' | head -n 10 || true`
    if [ -n "$_errs" ]; then
      printf '%s\n' "$_errs"
    else
      head -n 10 "$CC_OUT"
    fi
    maybe_send_build_log "$_cb_log_item" "$BUILD_LOG"
    exit 1
  fi

  mkdir -p "$APPS_DIR"
  DEST_APP="$APPS_DIR/$_cb_app_name.app"
  BACKUP_APP="$APPS_DIR/.$_cb_app_name.app.old"

  if [ "$NO_LAUNCH" != "1" ]; then
    killall "$EXEC_NAME" 2>/dev/null || true
  fi

  rm -rf "$BACKUP_APP"
  if [ -d "$DEST_APP" ]; then
    mv "$DEST_APP" "$BACKUP_APP"
  fi
  if mv "$STAGE_APP" "$DEST_APP"; then
    rm -rf "$BACKUP_APP"
    touch "$DEST_APP"
  else
    if [ -d "$BACKUP_APP" ]; then
      mv "$BACKUP_APP" "$DEST_APP" || true
    fi
    echo "BUILD FAILED: could not install into $DEST_APP" >&2
    echo "install_error: could not move bundle to $DEST_APP" >> "$BUILD_LOG"
    maybe_send_build_log "$_cb_log_item" "$BUILD_LOG"
    exit 1
  fi

  echo "BUILD OK (version $VERSION)"
  maybe_send_build_log "$_cb_log_item" "$BUILD_LOG"

  if [ "$NO_LAUNCH" != "1" ]; then
    open "$DEST_APP"
  fi
}

cmd_build_video() {
  if [ -n "$APP_SRC" ]; then
    if [ ! -d "$APP_SRC" ]; then
      echo "g4build: APP_SRC directory not found: $APP_SRC" >&2
      exit 1
    fi
    SRC_DIR="$APP_SRC"
  else
    if [ ! -f "$APP_ZIP" ]; then
      fetch_drop_file "app.zip" "$APP_ZIP" || {
        echo "g4build: $APP_ZIP not found and could not fetch from $PI_BASE/drop/app.zip" >&2
        exit 1
      }
    fi
    mkdir -p "$WORK/src"
    unzip -qo "$APP_ZIP" -d "$WORK/src"
    if [ -d "$WORK/src/app" ]; then
      SRC_DIR="$WORK/src/app"
    else
      SRC_DIR="$WORK/src"
    fi
  fi

  VIDEO_SRC="$SRC_DIR/video"
  if [ ! -d "$VIDEO_SRC" ]; then
    echo "g4build: video source directory not found: $VIDEO_SRC" >&2
    exit 1
  fi

  VERSION="unknown"
  if [ -f "$VIDEO_SRC/VERSION" ]; then
    _v=`LC_ALL=C tr -d '\012\015' < "$VIDEO_SRC/VERSION" | sed 's/^[ 	]*//;s/[ 	]*$//'`
    [ -n "$_v" ] && VERSION="$_v"
  fi
  echo "$VIDEO_APP_NAME $VERSION"

  EXEC_NAME=`extract_exec_name "$VIDEO_SRC/Info.plist"`
  if [ "$EXEC_NAME" = "G4Music" ] && [ ! -f "$VIDEO_SRC/Info.plist" ]; then
    EXEC_NAME="G4Video"
  fi
  STAGE_APP="$WORK/stage/$VIDEO_APP_NAME.app"
  mkdir -p "$STAGE_APP/Contents/MacOS" "$STAGE_APP/Contents/Resources"
  printf 'APPL????' > "$STAGE_APP/Contents/PkgInfo"

  if [ -f "$VIDEO_SRC/Info.plist" ]; then
    awk -v ver="$VERSION" '{ gsub(/@VERSION@/, ver); print }' \
      "$VIDEO_SRC/Info.plist" > "$STAGE_APP/Contents/Info.plist"
  else
    _old_app_name="$APP_NAME"
    APP_NAME="$VIDEO_APP_NAME"
    write_default_plist "$STAGE_APP/Contents/Info.plist" "$EXEC_NAME" "$VERSION"
    APP_NAME="$_old_app_name"
  fi

  if [ -f "$VIDEO_SRC/VERSION" ]; then
    cp "$VIDEO_SRC/VERSION" "$STAGE_APP/Contents/Resources/VERSION"
  fi
  for _ic_f in "$VIDEO_SRC"/*.icns; do
    [ -f "$_ic_f" ] && cp "$_ic_f" "$STAGE_APP/Contents/Resources/"
  done
  if [ -d "$VIDEO_SRC/Resources" ]; then
    cp -R "$VIDEO_SRC/Resources/"* "$STAGE_APP/Contents/Resources/" 2>/dev/null || true
    if [ -f "$STAGE_APP/Contents/Resources/get-mplayer.sh" ]; then
      chmod 0755 "$STAGE_APP/Contents/Resources/get-mplayer.sh"
    fi
  fi
  if [ -d "$VIDEO_SRC/dist" ]; then
    for _df in GPL-2.0.txt README-MPlayer.txt; do
      if [ -f "$VIDEO_SRC/dist/$_df" ]; then
        cp "$VIDEO_SRC/dist/$_df" "$STAGE_APP/Contents/Resources/$_df"
      fi
    done
  fi

  if [ -z "$FRAMEWORKS" ]; then
    _fw="-framework Cocoa -framework Carbon -framework CoreServices"
    if [ -d "/System/Library/Frameworks/QuickTime.framework" ]; then
      _fw="$_fw -framework QuickTime"
    fi
  else
    _fw="$FRAMEWORKS"
  fi
  if [ "$_fw" = "none" ]; then
    _fw=""
  fi

  DEST_APP="$APPS_DIR/$VIDEO_APP_NAME.app"
  _mp_dst="$STAGE_APP/Contents/Resources/mplayer.app"
  _mp_installed="$DEST_APP/Contents/Resources/mplayer.app/Contents/MacOS/mplayer"

  if [ -n "$MPLAYER_ZIP" ] && { [ -e "$MPLAYER_ZIP" ] || [ -L "$MPLAYER_ZIP" ]; }; then
    if [ -L "$MPLAYER_ZIP" ] || [ ! -f "$MPLAYER_ZIP" ]; then
      echo "g4build: refusing non-regular MPlayer archive: $MPLAYER_ZIP" >&2
      exit 1
    fi
    unzip -qo "$MPLAYER_ZIP" -d "$STAGE_APP/Contents/Resources"
    if [ -L "$_mp_dst/Contents/MacOS/mplayer" ] || [ ! -f "$_mp_dst/Contents/MacOS/mplayer" ]; then
      echo "g4build: $MPLAYER_ZIP did not unpack mplayer.app/Contents/MacOS/mplayer" >&2
      exit 1
    fi
    _mp_got=`file_sha1 "$_mp_dst/Contents/MacOS/mplayer"`
    if [ "$_mp_got" != "$MPLAYER_BIN_SHA1" ]; then
      echo "g4build: MPlayer binary SHA-1 mismatch (expected $MPLAYER_BIN_SHA1, got $_mp_got)" >&2
      exit 1
    fi
    chmod 0755 "$_mp_dst/Contents/MacOS/mplayer"
  else
    if [ ! -e "$MPLAYER_DMG" ] && [ ! -L "$MPLAYER_DMG" ]; then
      if [ ! -L "$_mp_installed" ] && [ -x "$_mp_installed" ]; then
        _mp_inst_sha=`file_sha1 "$_mp_installed"`
        if [ "$_mp_inst_sha" = "$MPLAYER_BIN_SHA1" ]; then
          mkdir -p "$_mp_dst/Contents/MacOS"
          cp "$_mp_installed" "$_mp_dst/Contents/MacOS/mplayer"
          chmod 0755 "$_mp_dst/Contents/MacOS/mplayer"
        fi
      fi
      if [ ! -x "$_mp_dst/Contents/MacOS/mplayer" ]; then
        fetch_drop_file "MPlayer-OSX-Extended_rev8.dmg" "$MPLAYER_DMG" || {
          echo "g4build: missing MPlayer (put MPlayer-OSX-Extended_rev8.dmg with SHA-1 $MPLAYER_DMG_SHA1 in $DROP_DIR or on the Pi)" >&2
          exit 1
        }
      fi
    fi

    if [ ! -x "$_mp_dst/Contents/MacOS/mplayer" ]; then
      if [ -L "$MPLAYER_DMG" ] || [ ! -f "$MPLAYER_DMG" ]; then
        echo "g4build: refusing non-regular MPlayer disk image: $MPLAYER_DMG" >&2
        exit 1
      fi
      _dmg_got=`file_sha1 "$MPLAYER_DMG"`
      if [ "$_dmg_got" != "$MPLAYER_DMG_SHA1" ]; then
        echo "g4build: MPlayer DMG SHA-1 mismatch for $MPLAYER_DMG (expected $MPLAYER_DMG_SHA1, got $_dmg_got)" >&2
        exit 1
      fi
      _mp_mnt="$WORK/mp-mnt"
      mkdir -p "$_mp_mnt"
      hdiutil attach -nobrowse -readonly -mountpoint "$_mp_mnt" "$MPLAYER_DMG" </dev/null >/dev/null || {
        echo "g4build: failed to mount $MPLAYER_DMG" >&2
        exit 1
      }
      MP_MOUNT="$_mp_mnt"
      _mp_found=`find "$_mp_mnt" -type f -name mplayer 2>/dev/null | head -n 1 || true`
      if [ -z "$_mp_found" ] || [ ! -f "$_mp_found" ]; then
        echo "g4build: mplayer binary not found inside $MPLAYER_DMG" >&2
        exit 1
      fi
      _mp_bin_got=`file_sha1 "$_mp_found"`
      if [ "$_mp_bin_got" != "$MPLAYER_BIN_SHA1" ]; then
        echo "g4build: MPlayer binary SHA-1 mismatch inside DMG (expected $MPLAYER_BIN_SHA1, got $_mp_bin_got)" >&2
        exit 1
      fi
      mkdir -p "$_mp_dst/Contents/MacOS"
      cp "$_mp_found" "$_mp_dst/Contents/MacOS/mplayer"
      chmod 0755 "$_mp_dst/Contents/MacOS/mplayer"
      hdiutil detach "$MP_MOUNT" -quiet >/dev/null 2>&1 || true
      MP_MOUNT=""
    fi
  fi

  # Build G4 Video from app/video/*.m (and *.c) plus shared app/Api.m.
  set --
  if [ -f "$SRC_DIR/Api.m" ]; then
    set -- "$@" "$SRC_DIR/Api.m"
  fi
  for _src_f in "$VIDEO_SRC"/*.m "$VIDEO_SRC"/*.c; do
    [ -f "$_src_f" ] || continue
    _src_base=`basename "$_src_f"`
    if [ -n "$PICTURE_VIEW_SRC" ] && [ "$_src_base" = "PictureView.m" ]; then
      set -- "$@" "$PICTURE_VIEW_SRC"
    else
      set -- "$@" "$_src_f"
    fi
  done

  BUILD_LOG="$WORK/video-build.log"
  CC_OUT="$WORK/cc.out"
  : > "$CC_OUT"

  {
    echo "=== $VIDEO_APP_NAME build ==="
    echo "run: $RUN_ID"
    echo "version: $VERSION"
    echo "date: `date`"
    echo "cc: $CC $CFLAGS"
    echo "frameworks: ${_fw:-(none)}"
    echo "sources: $#"
  } > "$BUILD_LOG"

  if [ $# -eq 0 ]; then
    echo "error: no source files found in $VIDEO_SRC" > "$CC_OUT"
    _cc_rc=1
  else
    if "$CC" $CFLAGS -I"$SRC_DIR" -I"$VIDEO_SRC" -o "$STAGE_APP/Contents/MacOS/$EXEC_NAME" "$@" $_fw > "$CC_OUT" 2>&1; then
      _cc_rc=0
    else
      _cc_rc=$?
    fi
  fi

  {
    echo "--- compiler output ---"
    cat "$CC_OUT"
    echo "--- result ---"
    echo "exit_status: $_cc_rc"
  } >> "$BUILD_LOG"

  if [ "$_cc_rc" -ne 0 ] || [ ! -x "$STAGE_APP/Contents/MacOS/$EXEC_NAME" ]; then
    echo "BUILD FAILED (version $VERSION)"
    _errs=`grep -E '(: (fatal )?error:|^error:|^fatal:|Undefined symbols|^ld:|/ld:|collect2:)' "$CC_OUT" | grep -v ': warning:' | head -n 10 || true`
    if [ -n "$_errs" ]; then
      printf '%s\n' "$_errs"
    else
      head -n 10 "$CC_OUT"
    fi
    maybe_send_build_log video-build "$BUILD_LOG"
    exit 1
  fi

  mkdir -p "$APPS_DIR"
  BACKUP_APP="$APPS_DIR/.$VIDEO_APP_NAME.app.old"

  if [ "$NO_LAUNCH" != "1" ]; then
    killall "$EXEC_NAME" 2>/dev/null || true
  fi

  rm -rf "$BACKUP_APP"
  if [ -d "$DEST_APP" ]; then
    mv "$DEST_APP" "$BACKUP_APP"
  fi
  if mv "$STAGE_APP" "$DEST_APP"; then
    rm -rf "$BACKUP_APP"
    touch "$DEST_APP"
  else
    if [ -d "$BACKUP_APP" ]; then
      mv "$BACKUP_APP" "$DEST_APP" || true
    fi
    echo "BUILD FAILED: could not install into $DEST_APP" >&2
    echo "install_error: could not move bundle to $DEST_APP" >> "$BUILD_LOG"
    maybe_send_build_log video-build "$BUILD_LOG"
    exit 1
  fi

  echo "BUILD OK (version $VERSION)"
  maybe_send_build_log video-build "$BUILD_LOG"

  if [ "$NO_LAUNCH" != "1" ]; then
    open "$DEST_APP"
  fi
}

extract_plist_key() {
  _epk_plist=$1
  _epk_key=$2
  _epk_val=""
  if [ -f "$_epk_plist" ]; then
    _epk_val=`awk -v k="$_epk_key" '
      $0 ~ ("<key>" k "</key>") {
        found = 1
        sub("^.*<key>" k "</key>", "")
      }
      found && /<string>/ {
        sub(/^.*<string>/, "")
        sub(/<\/string>.*$/, "")
        print
        exit
      }
    ' "$_epk_plist"`
  fi
  printf '%s\n' "$_epk_val"
}

cmd_dmg() {
  _dm_src="$APPS_DIR/$APP_NAME.app"
  if [ ! -d "$_dm_src" ] || [ ! -f "$_dm_src/Contents/Info.plist" ]; then
    echo "g4build: installed app not found: $_dm_src" >&2
    exit 1
  fi

  _dm_ver=""
  if [ -f "$_dm_src/Contents/Resources/VERSION" ]; then
    _dm_ver=`LC_ALL=C tr -d '\012\015' < "$_dm_src/Contents/Resources/VERSION" | sed 's/^[ 	]*//;s/[ 	]*$//'`
  fi
  if [ -z "$_dm_ver" ]; then
    _dm_ver=`extract_plist_key "$_dm_src/Contents/Info.plist" CFBundleShortVersionString`
  fi
  case "$_dm_ver" in
    ''|*/*|*..*) _dm_ver="unknown" ;;
  esac

  _dm_root="$WORK/dmg-root"
  mkdir -p "$_dm_root"
  ditto "$_dm_src" "$_dm_root/$APP_NAME.app"
  find "$_dm_root" -name '.DS_Store' -exec rm -f {} \; 2>/dev/null || true
  ln -s /Applications "$_dm_root/Applications"

  _dm_vol="$APP_NAME $_dm_ver"
  _dm_tmp="$WORK/out.dmg"
  mkdir -p "$DMG_DIR"
  _dm_out="$DMG_DIR/$APP_NAME $_dm_ver.dmg"

  hdiutil create \
    -srcfolder "$_dm_root" \
    -volname "$_dm_vol" \
    -fs HFS+ \
    -format UDZO \
    -ov \
    "$_dm_tmp" >/dev/null

  mv -f "$_dm_tmp" "$_dm_out"
  echo "DMG OK: $_dm_out"
}

find_video_dist_file() {
  _fvd_name=$1
  _fvd_bundle=$2
  if [ -n "$VIDEO_DIST_DIR" ] && [ -f "$VIDEO_DIST_DIR/$_fvd_name" ]; then
    printf '%s\n' "$VIDEO_DIST_DIR/$_fvd_name"
    return 0
  fi
  if [ -f "$_fvd_bundle/Contents/Resources/$_fvd_name" ]; then
    printf '%s\n' "$_fvd_bundle/Contents/Resources/$_fvd_name"
    return 0
  fi
  if [ -n "$APP_SRC" ] && [ -f "$APP_SRC/video/dist/$_fvd_name" ]; then
    printf '%s\n' "$APP_SRC/video/dist/$_fvd_name"
    return 0
  fi
  if [ -f "$APP_ZIP" ]; then
    if [ ! -d "$WORK/dist-src" ]; then
      mkdir -p "$WORK/dist-src"
      unzip -qo "$APP_ZIP" -d "$WORK/dist-src" || true
    fi
    if [ -f "$WORK/dist-src/app/video/dist/$_fvd_name" ]; then
      printf '%s\n' "$WORK/dist-src/app/video/dist/$_fvd_name"
      return 0
    fi
    if [ -f "$WORK/dist-src/video/dist/$_fvd_name" ]; then
      printf '%s\n' "$WORK/dist-src/video/dist/$_fvd_name"
      return 0
    fi
  fi
  return 1
}

cmd_dmg_video() {
  _dmv_src="$APPS_DIR/$VIDEO_APP_NAME.app"
  if [ ! -d "$_dmv_src" ] || [ ! -f "$_dmv_src/Contents/Info.plist" ]; then
    echo "g4build: installed app not found: $_dmv_src" >&2
    exit 1
  fi
  if [ ! -x "$_dmv_src/Contents/Resources/mplayer.app/Contents/MacOS/mplayer" ]; then
    echo "g4build: MPlayer missing inside $_dmv_src" >&2
    exit 1
  fi

  _dmv_gpl=`find_video_dist_file GPL-2.0.txt "$_dmv_src" || true`
  if [ -z "$_dmv_gpl" ] || [ ! -f "$_dmv_gpl" ]; then
    echo "g4build: missing GPL-2.0.txt for dmg-video" >&2
    exit 1
  fi
  _dmv_note=`find_video_dist_file README-MPlayer.txt "$_dmv_src" || true`
  if [ -z "$_dmv_note" ] || [ ! -f "$_dmv_note" ]; then
    echo "g4build: missing README-MPlayer.txt for dmg-video" >&2
    exit 1
  fi

  _dmv_ver=""
  if [ -f "$_dmv_src/Contents/Resources/VERSION" ]; then
    _dmv_ver=`LC_ALL=C tr -d '\012\015' < "$_dmv_src/Contents/Resources/VERSION" | sed 's/^[ 	]*//;s/[ 	]*$//'`
  fi
  if [ -z "$_dmv_ver" ]; then
    _dmv_ver=`extract_plist_key "$_dmv_src/Contents/Info.plist" CFBundleShortVersionString`
  fi
  case "$_dmv_ver" in
    ''|*/*|*..*) _dmv_ver="unknown" ;;
  esac

  _dmv_root="$WORK/dmg-video-root"
  mkdir -p "$_dmv_root"
  ditto "$_dmv_src" "$_dmv_root/$VIDEO_APP_NAME.app"
  find "$_dmv_root" -name '.DS_Store' -exec rm -f {} \; 2>/dev/null || true
  ln -s /Applications "$_dmv_root/Applications"
  cp "$_dmv_gpl" "$_dmv_root/GPL-2.0.txt"
  cp "$_dmv_note" "$_dmv_root/README-MPlayer.txt"

  _dmv_vol="$VIDEO_APP_NAME $_dmv_ver"
  _dmv_tmp="$WORK/out-video.dmg"
  mkdir -p "$DMG_DIR"
  _dmv_out="$DMG_DIR/$VIDEO_APP_NAME $_dmv_ver.dmg"

  hdiutil create \
    -srcfolder "$_dmv_root" \
    -volname "$_dmv_vol" \
    -fs HFS+ \
    -format UDZO \
    -ov \
    "$_dmv_tmp" >/dev/null

  mv -f "$_dmv_tmp" "$_dmv_out"
  echo "DMG OK: $_dmv_out"
  echo "GPL notice: G4 Video bundles MPlayer (GPL v2). If you share this disk"
  echo "image or G4 Video.app with anyone else, you must also supply MPlayer's"
  echo "matching source code (see README-MPlayer.txt)."
}

write_release_readme() {
  _wrr_out=$1
  _wrr_app=$2
  _wrr_ver=$3
  _wrr_kind=$4
  cat > "$_wrr_out" <<EOF
$_wrr_app $_wrr_ver (Sunflower $RELEASE_TAG)
============================================

Drag "$_wrr_app.app" onto the "Applications" link to install.

System requirements:
- PowerPC Mac with Mac OS X 10.4.11 Tiger
- Raspberry Pi running Sunflower on a direct Ethernet cable (10.77.0.1)

EOF
  if [ "$_wrr_kind" = "video" ]; then
    cat >> "$_wrr_out" <<'EOF'
MPlayer:
- This disk image does NOT include MPlayer.
- On first start (or when you play a video), G4 Video offers to download the
  original MPlayer OSX Extended rev8 from your Raspberry Pi and verifies its
  SHA-1 checksums before installing it into:
    ~/Library/Application Support/G4 Video/mplayer.app

EOF
  fi
  cat >> "$_wrr_out" <<EOF
Source code & license (GNU General Public License v2.0 or later):
- License text: GPL-2.0.txt in this disk image.
- Exact source tag: $RELEASE_TAG
- Repository: $REPO_URL
- Source tree: $REPO_URL/tree/$RELEASE_TAG

Not affiliated with Apple, Google, or YouTube.
EOF
}

build_release_bundle() {
  _brb_src_dir=$1
  _brb_subdir=$2
  _brb_app_name=$3
  _brb_def_exec=$4
  _brb_def_fw=$5
  _brb_with_api=$6
  _brb_is_video=$7
  _brb_out_dir=$8

  if [ -n "$_brb_subdir" ]; then
    _brb_target="$_brb_src_dir/$_brb_subdir"
  else
    _brb_target="$_brb_src_dir"
  fi
  if [ ! -d "$_brb_target" ]; then
    echo "g4build: source directory not found: $_brb_target" >&2
    exit 1
  fi

  _brb_ver="unknown"
  if [ -f "$_brb_target/VERSION" ]; then
    _v=`LC_ALL=C tr -d '\012\015' < "$_brb_target/VERSION" | sed 's/^[ 	]*//;s/[ 	]*$//'`
    [ -n "$_v" ] && _brb_ver="$_v"
  fi
  echo "release build: $_brb_app_name $_brb_ver"

  _brb_exec=`extract_exec_name "$_brb_target/Info.plist"`
  if [ "$_brb_exec" = "G4Music" ] && [ ! -f "$_brb_target/Info.plist" ]; then
    _brb_exec="$_brb_def_exec"
  fi

  _brb_bundle="$_brb_out_dir/$_brb_app_name.app"
  rm -rf "$_brb_bundle"
  mkdir -p "$_brb_bundle/Contents/MacOS" "$_brb_bundle/Contents/Resources"
  printf 'APPL????' > "$_brb_bundle/Contents/PkgInfo"

  if [ -f "$_brb_target/Info.plist" ]; then
    awk -v ver="$_brb_ver" '{ gsub(/@VERSION@/, ver); print }' \
      "$_brb_target/Info.plist" > "$_brb_bundle/Contents/Info.plist"
  else
    write_default_plist "$_brb_bundle/Contents/Info.plist" "$_brb_exec" "$_brb_ver" "$_brb_app_name"
  fi

  if [ -f "$_brb_target/VERSION" ]; then
    cp "$_brb_target/VERSION" "$_brb_bundle/Contents/Resources/VERSION"
  fi
  for _ic_f in "$_brb_target"/*.icns; do
    [ -f "$_ic_f" ] && cp "$_ic_f" "$_brb_bundle/Contents/Resources/"
  done
  if [ -d "$_brb_target/Resources" ]; then
    cp -R "$_brb_target/Resources/"* "$_brb_bundle/Contents/Resources/" 2>/dev/null || true
    if [ -f "$_brb_bundle/Contents/Resources/get-mplayer.sh" ]; then
      chmod 0755 "$_brb_bundle/Contents/Resources/get-mplayer.sh"
    fi
  fi
  if [ -d "$_brb_target/marbles" ]; then
    mkdir -p "$_brb_bundle/Contents/Resources/marbles"
    for _mb_f in "$_brb_target/marbles"/*.png; do
      [ -f "$_mb_f" ] && cp "$_mb_f" "$_brb_bundle/Contents/Resources/marbles/"
    done
  fi
  if [ "$_brb_is_video" = "1" ] && [ -d "$_brb_target/dist" ]; then
    for _df in GPL-2.0.txt README-MPlayer.txt; do
      if [ -f "$_brb_target/dist/$_df" ]; then
        cp "$_brb_target/dist/$_df" "$_brb_bundle/Contents/Resources/$_df"
      fi
    done
  fi

  if [ -z "$FRAMEWORKS" ]; then
    _fw="$_brb_def_fw"
  else
    _fw="$FRAMEWORKS"
  fi
  if [ "$_fw" = "none" ]; then
    _fw=""
  fi

  set --
  if [ "$_brb_with_api" = "1" ] && [ -n "$_brb_subdir" ] && [ -f "$_brb_src_dir/Api.m" ]; then
    set -- "$@" "$_brb_src_dir/Api.m"
  fi
  for _src_f in "$_brb_target"/*.m "$_brb_target"/*.c; do
    [ -f "$_src_f" ] || continue
    _src_base=`basename "$_src_f"`
    if [ "$_brb_is_video" = "1" ] && [ -n "$PICTURE_VIEW_SRC" ] && [ "$_src_base" = "PictureView.m" ]; then
      set -- "$@" "$PICTURE_VIEW_SRC"
    else
      set -- "$@" "$_src_f"
    fi
  done

  _cc_out="$WORK/rel-cc-$_brb_exec.out"
  : > "$_cc_out"
  if [ $# -eq 0 ]; then
    echo "g4build: no source files found in $_brb_target" >&2
    exit 1
  fi
  if [ -n "$_brb_subdir" ]; then
    if ! "$CC" $CFLAGS -I"$_brb_src_dir" -I"$_brb_target" -o "$_brb_bundle/Contents/MacOS/$_brb_exec" "$@" $_fw > "$_cc_out" 2>&1; then
      echo "RELEASE BUILD FAILED: $_brb_app_name $_brb_ver" >&2
      head -n 20 "$_cc_out" >&2
      exit 1
    fi
  else
    if ! "$CC" $CFLAGS -I"$_brb_src_dir" -o "$_brb_bundle/Contents/MacOS/$_brb_exec" "$@" $_fw > "$_cc_out" 2>&1; then
      echo "RELEASE BUILD FAILED: $_brb_app_name $_brb_ver" >&2
      head -n 20 "$_cc_out" >&2
      exit 1
    fi
  fi
  if [ ! -x "$_brb_bundle/Contents/MacOS/$_brb_exec" ]; then
    echo "RELEASE BUILD FAILED: missing executable for $_brb_app_name" >&2
    exit 1
  fi
  BUILT_VERSION="$_brb_ver"
}

pack_release_dmg() {
  _prd_bundle=$1
  _prd_app_name=$2
  _prd_file_prefix=$3
  _prd_ver=$4
  _prd_kind=$5
  _prd_gpl=$6

  _prd_root="$WORK/dmg-rel-$_prd_kind"
  rm -rf "$_prd_root"
  mkdir -p "$_prd_root"
  ditto "$_prd_bundle" "$_prd_root/$_prd_app_name.app"
  find "$_prd_root" -name '.DS_Store' -exec rm -f {} \; 2>/dev/null || true
  ln -s /Applications "$_prd_root/Applications"
  cp "$_prd_gpl" "$_prd_root/GPL-2.0.txt"
  write_release_readme "$_prd_root/Read Me.txt" "$_prd_app_name" "$_prd_ver" "$_prd_kind"

  # Refuse to pack a release image if any MPlayer binary or app is inside.
  _prd_mp_hit=`find "$_prd_root" \( -iname 'mplayer' -o -iname 'mplayer.app' -o -iname 'mplayer*.dmg' \) 2>/dev/null | head -n 1 || true`
  if [ -n "$_prd_mp_hit" ]; then
    echo "g4build: REFUSING release image for $_prd_app_name: found forbidden MPlayer file: $_prd_mp_hit" >&2
    exit 1
  fi

  _prd_vol="$_prd_app_name $_prd_ver"
  _prd_dmg_name="$_prd_file_prefix-$_prd_ver.dmg"
  _prd_tmp="$WORK/$_prd_dmg_name"
  _prd_out="$RELEASE_DIR/$_prd_dmg_name"

  hdiutil create \
    -srcfolder "$_prd_root" \
    -volname "$_prd_vol" \
    -fs HFS+ \
    -format UDZO \
    -ov \
    "$_prd_tmp" >/dev/null

  mv -f "$_prd_tmp" "$_prd_out"
  PACKED_DMG_NAME="$_prd_dmg_name"
  echo "RELEASE DMG OK: $_prd_out"
}

cmd_release() {
  _rel_zip_used=""
  if [ -n "$APP_SRC" ]; then
    if [ ! -d "$APP_SRC" ]; then
      echo "g4build: APP_SRC directory not found: $APP_SRC" >&2
      exit 1
    fi
    SRC_DIR="$APP_SRC"
  else
    if [ ! -f "$APP_ZIP" ]; then
      fetch_drop_file "app.zip" "$APP_ZIP" || {
        echo "g4build: $APP_ZIP not found and could not fetch from $PI_BASE/drop/app.zip" >&2
        exit 1
      }
    fi
    _rel_zip_used="$APP_ZIP"
    mkdir -p "$WORK/src"
    unzip -qo "$APP_ZIP" -d "$WORK/src"
    if [ -d "$WORK/src/app" ]; then
      SRC_DIR="$WORK/src/app"
    else
      SRC_DIR="$WORK/src"
    fi
  fi

  _rel_gpl=""
  if [ -n "$VIDEO_DIST_DIR" ] && [ -f "$VIDEO_DIST_DIR/GPL-2.0.txt" ]; then
    _rel_gpl="$VIDEO_DIST_DIR/GPL-2.0.txt"
  elif [ -f "$SRC_DIR/video/dist/GPL-2.0.txt" ]; then
    _rel_gpl="$SRC_DIR/video/dist/GPL-2.0.txt"
  fi
  if [ -z "$_rel_gpl" ] || [ ! -f "$_rel_gpl" ]; then
    echo "g4build: missing GPL-2.0.txt for release images" >&2
    exit 1
  fi

  _rel_stage="$WORK/release-stage"
  mkdir -p "$_rel_stage" "$RELEASE_DIR"

  _fw_music="-framework Cocoa -framework QTKit -framework CoreServices"
  if [ -d "/System/Library/Frameworks/QuickTime.framework" ]; then
    _fw_music="$_fw_music -framework QuickTime"
  fi
  _fw_video="-framework Cocoa -framework Carbon -framework CoreServices"
  if [ -d "/System/Library/Frameworks/QuickTime.framework" ]; then
    _fw_video="$_fw_video -framework QuickTime"
  fi
  _fw_chat="-framework Cocoa -framework CoreServices"

  build_release_bundle "$SRC_DIR" "" "$APP_NAME" "G4Music" "$_fw_music" "0" "0" "$_rel_stage"
  _m_ver="$BUILT_VERSION"

  build_release_bundle "$SRC_DIR" "video" "$VIDEO_APP_NAME" "G4Video" "$_fw_video" "1" "1" "$_rel_stage"
  _v_ver="$BUILT_VERSION"

  build_release_bundle "$SRC_DIR" "chat" "$CHAT_APP_NAME" "G4Chat" "$_fw_chat" "1" "0" "$_rel_stage"
  _c_ver="$BUILT_VERSION"

  pack_release_dmg "$_rel_stage/$APP_NAME.app" "$APP_NAME" "G4-Music" "$_m_ver" "music" "$_rel_gpl"
  _m_dmg="$PACKED_DMG_NAME"

  pack_release_dmg "$_rel_stage/$VIDEO_APP_NAME.app" "$VIDEO_APP_NAME" "G4-Video" "$_v_ver" "video" "$_rel_gpl"
  _v_dmg="$PACKED_DMG_NAME"

  pack_release_dmg "$_rel_stage/$CHAT_APP_NAME.app" "$CHAT_APP_NAME" "G4-Chat" "$_c_ver" "chat" "$_rel_gpl"
  _c_dmg="$PACKED_DMG_NAME"

  _sums="$RELEASE_DIR/SHA1SUMS.txt"
  : > "$_sums"
  printf '%s  %s\n' "`file_sha1 "$RELEASE_DIR/$_m_dmg"`" "$_m_dmg" >> "$_sums"
  printf '%s  %s\n' "`file_sha1 "$RELEASE_DIR/$_v_dmg"`" "$_v_dmg" >> "$_sums"
  printf '%s  %s\n' "`file_sha1 "$RELEASE_DIR/$_c_dmg"`" "$_c_dmg" >> "$_sums"
  if [ -n "$_rel_zip_used" ] && [ -f "$_rel_zip_used" ]; then
    printf '%s  app.zip\n' "`file_sha1 "$_rel_zip_used"`" >> "$_sums"
  fi
  echo "RELEASE OK: $RELEASE_DIR"
}

CMD=""
while [ $# -gt 0 ]; do
  case "$1" in
    --send-log)
      SEND_LOG=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    -*)
      echo "g4build: unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
    *)
      if [ -n "$CMD" ]; then
        usage >&2
        exit 2
      fi
      CMD=$1
      shift
      ;;
  esac
done
CMD=${CMD:-build}

case "$CMD" in
  build)       cmd_build ;;
  video)       cmd_build_video ;;
  chat)        cmd_build "chat" "$CHAT_APP_NAME" "G4Chat" "-framework Cocoa -framework CoreServices" "chat-build" "1" ;;
  probe)       cmd_probe ;;
  log)         cmd_log ;;
  dmg)         cmd_dmg ;;
  dmg-video)   cmd_dmg_video ;;
  release)     cmd_release ;;
  *)
    echo "g4build: unknown command: $CMD" >&2
    usage >&2
    exit 2
    ;;
esac
