G4 Video - MPlayer & License Notice
===================================

G4 Video uses MPlayer to decode live video streams on PowerPC Mac OS X 10.4
Tiger.

Release disk images do NOT include MPlayer. On first launch (or when you play
a video), G4 Video offers to download the original MPlayer OSX Extended rev8
disk image from your Raspberry Pi, verifies its SHA-1 checksums, and installs
mplayer.app into ~/Library/Application Support/G4 Video/mplayer.app.

If you build G4 Video locally on your own Mac with `sh g4build.sh video`, the
build script may copy MPlayer inside G4 Video.app/Contents/Resources/mplayer.app
for personal use on that machine.

MPlayer build
-------------
- Version:        MPlayer dev-SVN-r28284 (PowerPC)
- Origin:         MPlayer OSX Extended rev8 (MPlayer-OSX-Extended_rev8.dmg)
- DMG SHA-1:      a1947ea2d967f80d2eafd73c716a07db492a9e45
- DMG SHA-256:    7bbcc948de290bd79dc93de0623a71c38d5ef9430175314cc3cc0533d5c5ce3c
- Binary SHA-1:   bffa601652dbc6cb9958a5d7ff16e900e1c72c0e  (mplayer)
- Binary SHA-256: 562480baa3d7a055064e7ba21554b3db744aae9cf7147cb37afcb095f015e52b  (mplayer)

Upstream source
---------------
- MPlayer OSX Extended archive: https://code.google.com/archive/p/mplayerosxext
- MPlayer project:              https://www.mplayerhq.hu/

License (GNU General Public License v2)
---------------------------------------
MPlayer is free software licensed under the GNU General Public License,
version 2 (see GPL-2.0.txt alongside this file).

If you ever redistribute a locally built G4 Video.app or disk image that
contains MPlayer, MPlayer's matching source code must accompany it in
accordance with the GPL.
