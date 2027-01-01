# YouTube Music Login (Optional)

Login is optional. Without it, **G4 Video** works in full, and **G4 Music** lets you search and play songs at 128 kbps AAC.

With a login, **G4 Music** also shows your YouTube Music playlists and fetches 256 kbps AAC audio (`itag 141`) when your account has YouTube Premium.

> **Reminder:** YouTube's terms forbid automated access and downloading without permission, and Google may limit or close the account used. Do not use an account you cannot afford to lose. Treat `cookies.txt` like a password.

---

## 1. Recommended: one-command login (`tools/login`)

On your regular computer (macOS or Linux, with **Firefox** and Python 3.9+ installed, inside a clone of this repository), run:

```sh
./tools/login <user>@<pi-address>
```

What it does:

1. Launches Firefox with a fresh, temporary profile (`0700`) at `https://www.youtube.com`.
2. Sign in to YouTube. If your YouTube Music library belongs to a **brand account / secondary channel**, click your profile icon in the top-right corner and switch to that channel now.
3. **Quit that Firefox window completely** (`Cmd-Q` on macOS, `Ctrl-Q` on Linux) without signing out.
4. `tools/login` reads `cookies.sqlite` from the temporary profile, keeps only `youtube.com` cookies, checks that `__Secure-3PAPISID` is present, streams them directly over `ssh` stdin to `~/cookies.txt` on the Pi with `umask 077` (no local cookie file is ever written), and deletes the temporary profile.

How it works with `./setup.sh`:

- **During `./setup.sh` or `./setup.sh login`:** when `setup.sh` is waiting for `~/cookies.txt` on the Pi, `tools/login` detects this, uploads the file, and leaves installation to the waiting `setup.sh` terminal (just switch back and press Enter).
- **Standalone refresh (expired cookies):** when no `setup.sh` login step is waiting and `/opt/g4music/bin/g4-install-cookies` is already installed on the Pi, `tools/login` offers to run `sudo /opt/g4music/bin/g4-install-cookies ~/cookies.txt` over `ssh -t` right away.

---

## 2. Fallback: manual export from a browser

If you do not want to use `tools/login` or Firefox, you can export `cookies.txt` manually. Use a fresh private/incognito window so the browser does not immediately rotate the exported session:

1. Install a Netscape `cookies.txt` export extension in Firefox or Chromium on your regular computer.
2. Open a **private / incognito window** and sign in to `https://www.youtube.com`.
3. If your YouTube Music library belongs to a **brand account / secondary channel**, click your profile icon in the top-right corner and switch to that channel now.
4. In the same tab, open `https://www.youtube.com/robots.txt`.
5. Export cookies for `youtube.com` as `~/cookies.txt` (Netscape format).
6. **Close the private window right away** without signing out.
7. Copy it to the Pi with `scp ~/cookies.txt <user>@<pi-address>:~/cookies.txt` (as printed by `./setup.sh login`).

---

## 3. Install and verify on the Pi

On the Pi, run:

```sh
cd ~/sunflower
./setup.sh login
```

`./setup.sh login` prints the `./tools/login` command (and the fallback `scp` command) for your user name and Pi address, waits for `~/cookies.txt`, and runs `sudo /opt/g4music/bin/g4-install-cookies`, which:

- refuses anything that is not a Netscape `cookies.txt` export,
- keeps only `youtube.com` cookies (all other domains are dropped),
- checks that `__Secure-3PAPISID` is present,
- writes `/var/lib/g4music/secrets/cookies.txt` owned by `g4music`, mode `0600`, inside a `0700` directory,
- deletes the uploaded copy from your home directory.

It then runs `g4-probe` to show the account name and playlist count and asks whether that matches your library.

---

## 4. Finding a brand account ID (if needed)

If your playlists live under a YouTube brand account and `g4-probe` shows the wrong channel or 0 playlists:

1. Open `https://myaccount.google.com/brandaccounts` in your browser.
2. Select the channel. The 21-digit number in the address bar is its ID
   (for example `100000000000000000001`).
3. Run `./setup.sh login` on the Pi, keep the installed login, and answer
   "no" when asked whether this is the library you want.
4. Enter that ID when `./setup.sh login` asks for your brand account ID. It is saved in `/etc/g4music.conf` under `brand_account = ...` (no secrets are stored in `/etc/g4music.conf`).

---

## 5. When cookies expire

When YouTube expires the session, G4 Music will display:

> YouTube no longer accepts the Pi's login. On the Pi, run `./setup.sh login`.

Run `./tools/login <user>@<pi-address>` from your regular computer (or repeat the fallback export with `./setup.sh login` on the Pi). `g4-server` picks up the new cookie file automatically, and your saved `brand_account` ID is preserved.

---

## Security notes

- `/var/lib/g4music/secrets/cookies.txt` is readable only by the `g4music` service user (`0600` in a `0700` directory); `nginx` (`www-data`) and your normal SSH user cannot read it directly.
- If your SSH user has passwordless `sudo`, any program running as your SSH user could escalate to root and read the cookie file. Switching off passwordless `sudo` on the Pi removes that path.
- Never paste `cookies.txt` or raw HTTP headers into bug reports.
