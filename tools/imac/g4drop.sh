#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Felix
# shellcheck disable=SC2006,SC2046,SC2162
# Disabled codes are intentional for Mac OS X 10.4 Tiger /bin/sh (bash 2.05b):
# backticks, unquoted numeric id -u, and plain read.
#
# Runs on the iMac (Tiger). Fetches what tools/send puts on the Pi into
# ~/Desktop/Drop; clipboard.txt also goes onto the iMac's clipboard.
# It only downloads: nothing fetched is ever run. Stop with Ctrl-C.
BASE=${BASE:-http://10.77.0.1:8080/drop}
DIR=${DIR:-$HOME/Desktop/Drop}
STATE=${STATE:-$HOME/.g4drop}
# make pbcopy read UTF-8 instead of MacRoman
__CF_USER_TEXT_ENCODING=`printf '0x%X' \`id -u\``:0x8000100:0x8000100
export __CF_USER_TEXT_ENCODING
mkdir -p "$DIR" "$STATE"
echo "Watching the Pi. New files appear in $DIR"
while :; do
  if curl -s -f -m 20 -o "$STATE/index" "$BASE/index.txt"; then
    while read stamp name; do
      case "$name" in ''|.*|*/*) continue ;; esac
      _cur=`cat "$STATE/$name.stamp" 2>/dev/null`
      [ "$_cur" = "$stamp" ] && continue
      curl -s -f -o "$STATE/tmp" "$BASE/$name" || continue
      mv "$STATE/tmp" "$DIR/$name"
      echo "$stamp" > "$STATE/$name.stamp"
      echo "new: $name"
      if [ "$name" = clipboard.txt ]; then
        pbcopy < "$DIR/$name" && echo "  (now on the clipboard: Cmd-V)"
      fi
    done < "$STATE/index"
  fi
  [ -n "${ONCE:-}" ] && exit 0
  sleep 3
done
