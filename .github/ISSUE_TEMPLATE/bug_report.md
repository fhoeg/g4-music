---
name: Bug report
about: Report a problem with g4-music (shared as is, best effort)
title: ""
labels: bug
assignees: ""
---

> **Before posting:**
> - Try `sudo /opt/g4music/bin/g4-update` on the Pi first if YouTube playback or search suddenly stopped working.
> - **Never paste** `cookies.txt`, Google/YouTube account IDs, or `/var/log/nginx/g4music-access.log` (which contains your search history).
> - This project is shared as is with no guarantee of a fix.

## Environment

- **Raspberry Pi model & OS:** (e.g. Pi 3 / Pi 5, Raspberry Pi OS Lite 64-bit Debian 13)
- **Mac model & macOS version:** (e.g. iMac G4, Mac OS X 10.4.11 Tiger)
- **Mode:** Signed out / Signed in (with or without YouTube Premium)
- **Versions:** (output of `curl -s http://10.77.0.1:8080/api/status?format=json` on the Pi, with any personal `account_name` removed)

## What happened

Describe what you expected and what happened instead.

## Steps to reproduce

1.
2.
3.

## Relevant output

Paste output from `sudo /opt/g4music/bin/g4-verify` or `~/Library/Logs/G4Music.log` / `G4Video.log` (never cookies or nginx access logs).
