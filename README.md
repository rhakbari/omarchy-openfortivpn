# FortiVPN for Omarchy

A **FortiVPN** client that lives in your Omarchy bar. Connect to your company's
Fortinet SSL VPN, switch between profiles, pick which ones come up at boot, and
import the `.conf` your admin sent you — without opening a terminal.

![The FortiVPN panel](screenshots/panel.png)

Under the hood it drives [openfortivpn](https://github.com/adrienverge/openfortivpn),
the open-source FortiGate SSL VPN client, through systemd. That is where the
package name, config paths and unit names throughout this README come from — you
do not have to touch any of them; a single setup command installs openfortivpn
along with the widget's privileged helpers.

> **Unofficial.** Not affiliated with, authorised by, or endorsed by Fortinet.
> "FortiVPN", "FortiGate" and "FortiClient" are trademarks of Fortinet, Inc.
> This project just automates the open-source `openfortivpn` client.

![The widget in the bar](screenshots/bar.png)

## Installation

```bash
omarchy plugin add https://github.com/rhakbari/omarchy-openfortivpn.git --enable
```

The manifest places the widget on the right side of the bar. To put it
somewhere specific:

```bash
omarchy bar move rhakbari.openfortivpn --before omarchy.network
```

Plugin changes normally hot-reload. If the widget does not appear, run
`omarchy restart shell`. Later, `omarchy plugin update rhakbari.openfortivpn`
and `omarchy plugin remove rhakbari.openfortivpn` manage it.

### Then run setup, once

```bash
cd ~/.config/omarchy/plugins/rhakbari.openfortivpn
sudo ./ofv-setup install
```

That does two things: it copies the widget's privileged helpers into
`/usr/local/lib/omarchy-openfortivpn/` as `root:root`, adds a systemd drop-in that
checks each profile before it starts, and installs the
`openfortivpn` package if it is missing. Until it has been run, the panel shows
the command and importing, editing, renaming and deleting profiles stay unavailable —
connecting stays unavailable too, so that no profile starts unchecked.
Disconnecting always works.

**This step cannot be a button in the panel, and that is the point.** See
[Privileges](#privileges) for why.

Re-run the same command after `omarchy plugin update` — the panel says so when
the installed helpers no longer match the plugin. `./ofv-setup status` reports
the current state, and `sudo ./ofv-setup install --helpers-only` skips the
package.

`ofv-setup` installs a helper only if its bytes hash to a digest committed in
`ofv-setup` itself, so a checkout tampered with between download and setup
installs nothing. See [Privileges](#privileges).

## Requirements

- Omarchy 4.5 or newer
- systemd and a running polkit agent (Omarchy's shell provides one)
- `openfortivpn` — installed for you by `sudo ./ofv-setup install`, or by hand
  with `sudo pacman -S openfortivpn`
- one run of `sudo ./ofv-setup install`, to place the privileged helpers

## How it works

Each profile is a `*.conf` file in `/etc/openfortivpn/`, which is exactly what
the packaged `openfortivpn@.service` systemd template expands `%I` into. So a
profile named `work` means:

| Thing | Value |
| --- | --- |
| Config | `/etc/openfortivpn/work.conf` (mode `0600`, `root:root`) |
| Unit | `openfortivpn@work.service` |
| Connect | `systemctl start openfortivpn@work` |
| Start at boot | `systemctl enable openfortivpn@work` |

**Instance names are systemd-escaped.** systemd unescapes the instance name to
produce `%I`, which turns `-` into `/` -- so a profile named `work-vpn` must be
started as `openfortivpn@work\x2dvpn`, or the unit looks for
`/etc/openfortivpn/work/vpn.conf` and fails instantly with status 254. The
plugin runs every name through `systemd-escape`, so dashes in profile names are
safe. If you drive the units by hand, escape them yourself:

```bash
systemctl start "openfortivpn@$(systemd-escape -- work-vpn)"
```

Because these are ordinary systemd units, a tunnel keeps running if the shell
restarts, and `Restart=on-failure` from the packaged unit still applies.

## Privileges

openfortivpn needs root to create the tunnel interface. Nothing here is setuid.

- **Connect / disconnect / boot toggle** run plain `systemctl`, so systemd asks
  polkit. Out of the box you get a graphical password prompt from Omarchy's own
  polkit agent.
- **Import / edit / rename / delete / install the backend** run through `pkexec`, which
  prompts the same way.

### Why setup is a command you type, not a button

`pkexec` resolves the program it was handed *after* the authorization dialog has
been answered. So if the program named on that command line sits in a directory
you can write — and a plugin checkout under `~/.config/omarchy/plugins/` is
exactly that — then anything else running as you has a window as long as the
prompt in which to replace the file. You would authorize "import a VPN profile"
and `pkexec` would execute whatever landed there instead, as root.

That is why the `*-root` helpers do not run from the checkout. `ofv-setup`
copies them to `/usr/local/lib/omarchy-openfortivpn/`, `root:root` and mode
`0755`, and the wrappers refuse to hand `pkexec` anything that is not a
root-owned regular file inside a directory chain that is root-owned all the way
up from `/`. A directory only root can write has no window to race.

The bootstrap cannot come from the panel for the same reason: a button that
installed those helpers would itself have to run checkout code as root, which is
the hole it exists to close. Typing `sudo ./ofv-setup install` makes installing
privileged code a deliberate act you can inspect first, and it happens once.

### What the install step itself has to survive

Typing the command is not on its own enough, because `sudo ./ofv-setup install`
is root running out of the same user-writable checkout, for as long as the
password prompt and the package install take. Anything running as you during
that window could otherwise swap a helper after it was checked and have its own
code installed root-owned — and then executed through `pkexec` later. So:

- **`ofv-setup` sources nothing.** Not `ofv-lib`, not anything else out of the
  checkout. The constants and trust checks it needs are inlined, duplicated from
  `ofv-lib` on purpose. Its shebang is `#!/bin/bash -p`, which stops bash
  reading `BASH_ENV` or importing exported functions — the same rule applied to
  the shell itself.
- **It carries the SHA-256 of each helper**, committed in the file and reviewed
  with it. Pathnames inside a directory you can write prove nothing about the
  bytes at the other end of them; a digest does.
- **Each source is opened exactly once and never reopened.** The pathname is
  `lstat`ed and has to be a regular file, owned by root or by you, not
  group- or world-writable, with one hard link; the descriptor that the open
  actually returned has to report the same device and inode, which is how a
  symlink or a mid-check swap gets caught without an `O_NOFOLLOW` bash does not
  have. The bytes are then read *off that descriptor*.
- **They are staged before anything is installed.** The copies land in a
  `0700` directory under `/usr/local/lib`, root-owned all the way up from `/`
  and so out of reach from the moment they exist. The digest is taken there, and
  what gets installed is the staged copy — not a fresh read of the checkout.
- **A mismatch installs nothing at all.** The whole allowlist is staged and
  verified before the first file is installed, so a failure leaves the previous
  install exactly as it was rather than half replaced.

Editing a `*-root` script therefore means refreshing that table:
`./ofv-setup digests` prints it ready to paste. A forgotten refresh is a failed
install with a message saying so, never a silent one.

### How a profile crosses the boundary

Importing never hands root a pathname. `ofv-install` reads the file you chose
with your own privileges, before the prompt, into a temporary file it unlinks
immediately — from then on a file descriptor is the only way to reach those
bytes, so nothing running as you can swap them mid-prompt. It passes the bytes
to `ofv-install-root` on stdin along with their SHA-256.

The root half stages that stream once inside `/etc/openfortivpn`, then checks
size, digest and `host =` against *that staged copy* — the same bytes it goes on
to install, rather than a path it would have to open again and might find
changed. A digest mismatch installs nothing. Both halves cap the read at 1 MiB.

Every setting in the profile must also be on a fixed list that describes the
connection: gateway, credentials, certificates, TLS, routes and DNS. openfortivpn
runs as root and has settings that load, run or write a file the profile names
(`pppd-plugin`, `pppd-call`, `pppd-log`, `pinentry`), so a profile using one of
those, or any setting not on the list, is refused. `user-cert` and `user-key` must
be file paths, because a `pkcs11:` address can name a module to load.

The same list is applied by `ofv-check-root` before every start of
`openfortivpn@`, including at boot and from `systemctl`, and before an edit is
saved. A profile stored by an older version, or written by hand, that uses any
other setting will not start until that line is removed. After updating, re-run
setup: until then, profiles enabled at boot are not checked. Setup lists the
profiles that will be refused; disconnect any that are already up.

### How editing crosses it

Configs are readable only by root, so opening the edit form asks for
authorization. `ofv-edit-root` then stays running until the form is saved,
cancelled, or left idle for ten minutes, which is why saving does not prompt
again.

It reads and writes a fixed list of settings: host, port, username, password,
realm, trusted certificates and the SAML port. Everything else in the file is
kept as it was and cannot be set from the form, because openfortivpn has keys
(`pppd-plugin`, `pinentry`) that would load or run a file as root. The stored
password is never sent to the panel, only whether one exists. A blank password
field keeps the stored one only while host and port are unchanged.

### Optional: passwordless connect

If you would rather not type a password every time you connect, install a
polkit rule scoped to these units only. This is a deliberate trade-off:
anything running as your user can then bring a tunnel up or down without
re-authenticating. Import and delete keep prompting either way.

Save as `/etc/polkit-1/rules.d/49-openfortivpn.rules`, replacing `YOUR-USER`:

```javascript
polkit.addRule(function (action, subject) {
    if (action.id !== "org.freedesktop.systemd1.manage-units" &&
        action.id !== "org.freedesktop.systemd1.manage-unit-files") {
        return polkit.Result.NOT_HANDLED;
    }
    var unit = action.lookup("unit");
    if (!unit || !/^openfortivpn@.+\.service$/.test(unit)) {
        return polkit.Result.NOT_HANDLED;
    }
    var allowed = ["start", "stop", "restart", "try-restart",
                   "reload-or-restart", "reset-failed", "enable", "disable"];
    if (allowed.indexOf(action.lookup("verb")) < 0) {
        return polkit.Result.NOT_HANDLED;
    }
    if (subject.user === "YOUR-USER" && subject.local && subject.active) {
        return polkit.Result.YES;
    }
    return polkit.Result.NOT_HANDLED;
});
```

Requiring `subject.local && subject.active` means an SSH session is still
prompted. Delete the file to go back to prompting for everything.

Profile configs hold your VPN password, which is why they are written `0600
root:root`. Your own user cannot read them back. The widget works from filenames
and unit state, and reads settings only when you open the edit form.

## Usage

Left-click the shield icon in the bar to open the panel.

- **Connect / Disconnect** — starts or stops the profile's unit.
- **Plug icon** — toggles "start at boot" (`systemctl enable`/`disable`).
  The row's subtitle tells you the current setting.
- **Sign in** — shown while a SAML profile waits for its browser login; opens
  the sign-in page again.
- **Cancel** — stops a connection attempt.
- **Pencil icon** — edits the connection: gateway, credentials, realm, trusted
  certificate, and SAML sign-in. Changes apply at the next connect.
- **Rename icon** — renames the profile. The config file is moved, a
  start-at-boot setting is carried across, and a live tunnel is reconnected
  under the new name rather than silently dropped.
- **Trash icon** — disconnects, clears the boot setting, and deletes the config.
- **Import profile** — opens the desktop file picker, checks the file really is
  an openfortivpn config, then lets you name it before installing.
- **Tunnel section** — while connected, shows the interface, addresses, DNS,
  and live receiving/transmitting speeds with a one-minute graph for each.
  Speeds come from the ppp interface's counters in
  `/sys/class/net/<iface>/statistics`, read unprivileged once a second.

Keyboard, while the panel has focus:

| Key | Action |
| --- | --- |
| `R` | Refresh |
| `I` | Import a profile |
| `Esc` | Close the panel, or dismiss a dialog |
| `Tab` | Switch to the next Omarchy panel |

## Profile format

Profiles use openfortivpn's own config format, so a file your admin hands you for
the command-line client works unchanged. A minimal `/etc/openfortivpn/<name>.conf`:

```ini
host = vpn.example.com
port = 443
username = you
password = your-password
trusted-cert = 1234abcd...
```

Get `trusted-cert` by running `sudo openfortivpn -c yourfile.conf` once in a
terminal and copying the certificate digest it prints.

The widget does **not** prompt for a password or an OTP at connect time — with
`Type=notify` under systemd there is no interactive stdin to read them from. If
the gateway needs a second factor, use SAML sign-in.

### SAML sign-in

Turn on **SAML sign-in** in the edit form, or put this in the config instead of
a username and password:

```ini
host = vpn.example.com
port = 443
saml-login = 8020
```

**Connect** then opens the gateway's login page in your browser. When the login
finishes, the browser is redirected to `http://127.0.0.1:8020`, where
openfortivpn is listening, and the tunnel comes up. FortiGate redirects to port
8020 unless its administrator changed that.

- openfortivpn waits 50 seconds, then systemd restarts it and it waits again, so
  a slow login still works. The profile shows "Waiting for sign-in" until you
  finish or press **Cancel**.
- The same happens after a dropped session, or at boot with the plug icon on:
  the profile waits for you to press **Sign in**. No browser opens by itself.
- The sign-in address is read from the system journal, so your user has to be
  able to read it (a member of `wheel`, `adm` or `systemd-journal`).
- The FortiClient GUI uses port 8020 too. Quit it before connecting.

## Settings

Stored in this widget's entry in `~/.config/omarchy/shell.json`.

| Setting | Default | Description |
| --- | ---: | --- |
| `profile` | empty | Show only this one profile. Empty lists all of them. |
| `refreshIntervalSec` | `5` | Status poll interval, clamped to 2–300. |
| `showLabel` | `false` | Show the connected profile's name next to the bar icon. Horizontal bars only. |

```bash
omarchy bar set rhakbari.openfortivpn showLabel true
omarchy bar set rhakbari.openfortivpn refreshIntervalSec 10
```

## Uninstalling

**Do this from the panel first, while the widget is still installed.** Once it is
gone there is no UI left for these, and a profile set to start at boot will keep
reconnecting on every reboot:

1. **Disconnect** anything that is connected.
2. Turn off the **plug icon** on every profile, so nothing starts at boot.
3. **Delete** any profiles you no longer want (the trash icon also stops and
   disables the unit for you).
4. Take the privileged helpers back off the system, from the plugin folder:

   ```bash
   sudo ./ofv-setup uninstall
   ```

   That removes `/usr/local/lib/omarchy-openfortivpn/` and touches nothing else.

Then remove the widget:

```bash
omarchy plugin remove rhakbari.openfortivpn
```

That takes it off the bar and unloads it. What happens to the folder depends on
how it was installed: a plugin added from git is deleted outright, while a
hand-copied folder is moved to a timestamped backup inside
`~/.config/omarchy/plugins/`.

### What removal does not touch

`omarchy plugin remove` only deals with the plugin folder. Everything the widget
put on the system stays until you remove it yourself:

```bash
# 1. The privileged helpers, if you skipped step 4 above
sudo rm -rf /usr/local/lib/omarchy-openfortivpn

# 2. Any profiles still in place (each holds a VPN password)
sudo systemctl disable --now "openfortivpn@$(systemd-escape -- <name>)"
sudo rm /etc/openfortivpn/<name>.conf

# 3. The optional passwordless-connect polkit rule, if you installed it
sudo rm -f /etc/polkit-1/rules.d/49-openfortivpn.rules

# 4. The backend package, if nothing else uses it
sudo pacman -Rns openfortivpn
```

Check nothing is left running or enabled:

```bash
systemctl list-units --all 'openfortivpn@*'
ls /etc/openfortivpn/
```

A note on what `pacman -Rns` leaves behind. Your imported profiles are not
package-owned files, so pacman will not touch them — and because the directory
is not empty, `/etc/openfortivpn/` survives too. The `config` file that ships
with the package is registered as a pacman backup file, so if you ever edited it
you will be left with `/etc/openfortivpn/config.pacsave`. Remove profiles first
(step 2 above) if you want the directory gone, then delete whatever remains:

```bash
sudo rm -rf /etc/openfortivpn
```

## Files

| File | Role |
| --- | --- |
| `BarWidget.qml` | Panel and bar icon |
| `OfvService.qml` | State, polling, and process plumbing |
| `OfvPill.qml`, `OfvInfoRow.qml`, `OfvActionButton.qml` | Themed controls |
| `OfvField.qml` | Labelled text input for the edit form |
| `OfvTrafficGraph.qml` | Speed label and sparkline for one traffic direction |
| `ofv-query` | Unprivileged status reads (profile list, tunnel details) |
| `ofv-unit` | `systemctl start/stop/enable/disable` |
| `ofv-pick` | File picker + config sanity check |
| `ofv-lib` | Shared unprivileged code: helper resolution, trust checks |
| `ofv-setup` | One-time `sudo` step that stages and installs the `*-root` helpers |
| `ofv-check-root` | Settings allowlist, run at every start, import and edit |
| `ofv-install` → `ofv-install-root` | Import, via `pkexec` |
| `ofv-edit` → `ofv-edit-root` | Edit, via `pkexec` |
| `ofv-rename` → `ofv-rename-root` | Rename, via `pkexec` |
| `ofv-remove` → `ofv-remove-root` | Delete, via `pkexec` |
| `ofv-deps` → `ofv-deps-root` | Dependency check and install, via `pkexec` |

The `*-root` scripts run from `/usr/local/lib/omarchy-openfortivpn/`, not
from the plugin folder; `ofv-setup` is what puts them there. They are the
security boundary, so they are also self-contained — none of them sources
`ofv-lib`, because a privileged script that read a library out of a
user-writable checkout would be the same problem in a different shape. Neither
does `ofv-setup`, which runs as root out of that same checkout; see
[What the install step itself has to survive](#what-the-install-step-itself-has-to-survive).

They re-validate every argument rather than trusting the caller, because
`pkexec` hands them a caller-controlled argv. Profile names are restricted to
`[A-Za-z0-9._-]` so they cannot escape `/etc/openfortivpn`, and `ofv-deps-root`
hardcodes the package it installs — a pkexec helper that took a caller-supplied
package name would let anyone who can run it install anything.

## Troubleshooting

**Connect fails immediately, `status=254`.** The unit could not read its config.
Check the path it actually used:

```bash
systemctl show "openfortivpn@$(systemd-escape -- <name>).service" -p ExecStart --value
```

If that names a path with a `/` where your profile has a `-`, the instance name
was not escaped.

**A unit refuses to start after repeated failures.** `Restart=on-failure` trips
systemd's start limit. The plugin clears this automatically before connecting;
by hand it is `systemctl reset-failed "openfortivpn@$(systemd-escape -- <name>).service"`.

## Hacking on it

Saving a file under `~/.config/omarchy/plugins/` reloads the plugin, and that is
enough for the unprivileged shell scripts. **Editing a `*-root` script is
different:** the widget runs the copy under `/usr/local/lib/omarchy-openfortivpn/`,
so re-run `sudo ./ofv-setup install` to push your change across. The panel
notices the mismatch and tells you to. That re-run will refuse the edited helper
until you also refresh the digest table in `ofv-setup` — `./ofv-setup digests`
prints the block to paste. Re-reviewing a privileged script when it changes is
the point of the table, so the refresh belongs in the same commit as the edit. **Editing the QML is different again:** Quickshell caches
compiled QML, and a hot reload can keep serving the old component — a newly
added control simply will not appear. Run `omarchy restart shell` after QML
changes.

`tests/edit-root.sh` and `tests/install-root.sh` check the edit and import helpers
against a scratch directory, without root.

Validate the manifest before publishing:

```bash
omarchy plugin validate .
```

## Known limits

- The tunnel details block reads the first `ppp` interface on the system. With
  two tunnels up at once it may attribute the wrong interface; unprivileged
  state offers no way to map an interface back to a specific unit.
- Connecting one profile does not disconnect the others. Two FortiGate tunnels
  at once will usually fight over routes — disconnect one first.

## License

MIT.
