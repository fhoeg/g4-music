# avahi on the g4-music Pi

Debian's avahi-daemon has no configuration drop-in directory, and the
rest of `/etc/avahi/avahi-daemon.conf` differs between releases, so
`setup.sh` does not replace the file.  It edits one key in the existing
`/etc/avahi/avahi-daemon.conf`:

    deny-interfaces=eth0

so mDNS never announces anything on the cable side.  If the key already
exists, `setup.sh` replaces its value; otherwise it is added to the
`[server]` section.  If avahi-daemon is not installed, this step is
skipped.

To check by hand:

    grep deny-interfaces /etc/avahi/avahi-daemon.conf
