# FortiVPN menu bar app for macOS

A macOS menu bar app that connects
[openfortivpn](https://github.com/adrienverge/openfortivpn) with **SAML / SSO
login**, opens the login page in your browser automatically, and shows the
tunnel state, all as a **normal user, without `sudo`**.

It is the macOS twin of the
[Omarchy FortiVPN bar widget](https://github.com/pandect/omarchy-fortivpn) and
works the same way: openfortivpn runs as a root service that your user may
start and stop, and nothing else.

| Icon                              | Meaning                                              |
|-----------------------------------|------------------------------------------------------|
| filled shield                     | connected (tooltip shows the VPN address)            |
| shield outline                    | disconnected                                         |
| half-filled shield, pulsing       | waiting for SAML login / connecting / disconnecting  |
| shield outline with an exclamation| failed (see the log, below)                          |
| crossed-out shield                | not set up yet (run `scripts/install-system`)        |

- **Click:** connect (opens the SAML login page) or disconnect.
- **Right-click** (or ⌃/⌥-click): menu with *Open Login Page*, *Open at Login*, *Quit*.
- **Keyboard shortcut:** bind `scripts/fortivpn-ctl toggle` in Shortcuts, Raycast,
  skhd or similar (also `connect`, `disconnect`, `status`, `login`).

## Requirements

- macOS 11 or later (*Open at Login* needs macOS 13)
- Xcode Command Line Tools (`xcode-select --install`; Homebrew already needs them)
- `openfortivpn` (`brew install openfortivpn`)
- A working config for your gateway, for example:

  ```ini
  host = vpn.example.com
  port = 443
  # trusted-cert = <sha256 the first connection prints, if needed>
  ```

  If `sudo openfortivpn --saml-login -v` already works for you, your
  Homebrew config is fine: the setup copies it to `/etc/openfortivpn/config`.

## Install

```bash
cd fortivpn-menubar              # this folder
sudo ./scripts/install-system   # one time, see below
./build.sh install              # builds ~/Applications/FortiVPN.app and starts it
```

## Running openfortivpn without root

openfortivpn has to bring up `pppd` and change routes and DNS, which only root
can do. So `openfortivpn` itself still runs as root, but **you** never need
to: it runs as a **launchd daemon** that never starts on its own, and a
**sudoers rule** lets your user start and stop *that one daemon* without a
password. You never get a root shell, and nothing else is unlocked.

On Linux the same job is done by a systemd service plus a polkit rule; macOS
has neither, so launchd and sudoers take their places.

`sudo ./scripts/install-system` (asks for your password once) installs:

| File | What it is |
|------|------------|
| `/Library/LaunchDaemons/com.github.pandect.fortivpn-bar.plist` | the daemon; no `RunAtLoad`, no `KeepAlive` |
| `/Library/Application Support/FortiVPNBar/fortivpn-daemon` | runs openfortivpn with a fixed command line and writes its state |
| `/Library/Application Support/FortiVPNBar/openfortivpn` + `lib/` | a root-owned copy of Homebrew's openfortivpn and its OpenSSL |
| `/etc/sudoers.d/fortivpn-bar` | the permission, below |
| `/etc/openfortivpn/config` | only if missing: copied from Homebrew's config |

The sudoers rule allows exactly these two commands, with exactly these
arguments, for your uid:

```
/bin/launchctl kickstart system/com.github.pandect.fortivpn-bar
/bin/launchctl kill SIGTERM system/com.github.pandect.fortivpn-bar
```

The installer checks it with `visudo` before putting it in place.

### Why a copy of openfortivpn?

Homebrew's files belong to your user, not to root. If root ran Homebrew's
`openfortivpn` with no password asked, anything running as you could swap
that binary (or the OpenSSL it loads) and get root. That isn't a problem on
Linux, where `/usr/bin` is root's. So the installer copies the binary and its
non-system libraries into a folder only root can change and signs the copies
ad hoc. The config moves to root-owned `/etc/openfortivpn/config` for the same
reason: openfortivpn's config can name pppd plugins.

**After `brew upgrade openfortivpn` (or `openssl@3`), run
`sudo ./scripts/install-system` again** to refresh the copy. Until you do, the
VPN keeps using the old one.

### Use it without sudo

From the app, or from any terminal:

```bash
scripts/fortivpn-ctl connect      # start + open the login page
scripts/fortivpn-ctl disconnect
scripts/fortivpn-ctl status       # "<state>\t<address>"
sudo cat /var/run/fortivpn-bar/openfortivpn.log   # this run's log
```

If connecting says the VPN could not be started, the sudoers rule isn't
matching: run the installer again.

### How the browser opens by itself

With `--saml-login`, openfortivpn starts a small local web server and logs
`Authenticate at '<url>'`. The daemon picks that line out of **this run's**
log (only `http`/`https` URLs) and writes it to
`/var/run/fortivpn-bar/login-url`; the app opens it with your default browser.
After you log in, the gateway redirects back to openfortivpn and the tunnel
comes up. The daemon gives up after 5 minutes without a login.

The full log stays readable by root only; just the status and the login URL
are readable by your user.

## Files

```
Sources/main.swift                              the menu bar app
build.sh                                        builds FortiVPN.app (./build.sh install)
Resources/AppIcon.svg                           the app icon (source)
Resources/AppIcon.icns                          the app icon, made by scripts/make-icon
scripts/make-icon                               regenerates AppIcon.icns from the SVG
scripts/fortivpn-ctl                            status / connect / disconnect / toggle / login
scripts/install-system                          one-time root setup
scripts/uninstall-system                        removes it again
system/fortivpn-daemon                          the root side: runs openfortivpn, writes state
system/com.github.pandect.fortivpn-bar.plist    the launchd daemon
system/fortivpn-bar.sudoers                     the sudoers rule (template)
```

## Uninstall

```bash
sudo ./scripts/uninstall-system
rm -rf ~/Applications/FortiVPN.app
```

`/etc/openfortivpn/config` is left in place.

## Troubleshooting

- **Nothing opens and the icon shows an exclamation mark:** `sudo cat /var/run/fortivpn-bar/openfortivpn.log`.
- **"No login page was offered":** same log; look for `Authenticate at` or an
  openfortivpn error (wrong host, certificate).
- **The daemon itself misbehaves:** `/var/log/fortivpn-bar.log` and
  `sudo launchctl print system/com.github.pandect.fortivpn-bar`.
- **"Not set up yet":** run `sudo ./scripts/install-system`.

## License

MIT
