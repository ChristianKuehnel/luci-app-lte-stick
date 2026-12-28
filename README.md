# luci-app-lte-stick

LuCI app for OpenWrt that shows the cellular status of a **ZTE USB LTE
stick** (ZTE UFI / "Mobile Broadband" sticks, e.g. MF79N family, sold by
many MVNOs): LTE registration, **RSRP signal quality**, PPP status and an
end-to-end ping from the router. Includes a `collectd` exec script so the
values can be graphed with [`luci-app-statistics`][stats].

[stats]: https://openwrt.org/docs/guide-user/luci/luci-app-statistics

> **Why?** The web UIs of these sticks are closed, show no useful signal
> history and are often awkward to embed. This app talks to the stick's
> own (undocumented) "goform" web API — the same one its bundled JS uses —
> and brings the numbers into LuCI.

## Features

- **Status page** (LuCI → Services → LTE Stick): network type (LTE),
  RSRP with color scale (good / fair / weak / critical), PPP status,
  end-to-end ping RTT and loss. Auto-refresh every 10 s.
- **Configuration page**: stick URL, web UI password (stored in UCI,
  file mode `0600`), ping target.
- **collectd integration**: `/usr/libexec/lte-stick-exec` emits
  `PUTVAL` gauges (`lte_rsrp_dbm`, `lte_ping_avg_ms`,
  `lte_ping_loss_pct`) for the collectd exec plugin.
- **Zero compiled code**: pure Lua + shell, `Architecture: all`.

## Installation

### From the online repository (recommended)

Every release is published as a signed opkg feed on GitHub Pages — no
local build needed:

```sh
# 1. (optional) statistics stack — pick packages from your firmware feed
opkg update
opkg install luci-app-statistics luci-i18n-statistics-de \
            collectd-mod-exec collectd-mod-ping

# 2. trust the feed signing key (one time) + add the feed
wget -O /tmp/lte-stick.key \
    https://christiankuehnel.github.io/luci-app-lte-stick/release.key
opkg-key add /tmp/lte-stick.key
echo 'src/gz lte-stick https://christiankuehnel.github.io/luci-app-lte-stick' \
    >> /etc/opkg/customfeeds.conf

# 3. install (later: opkg update && opkg upgrade luci-app-lte-stick)
opkg update
opkg install luci-app-lte-stick

# 4. configure
# LuCI → Services → LTE Stick → Configuration: set password, URL, ping target
```

The package is `Architecture: all`, so this works on any OpenWrt/GL.iNet
device with opkg. Details, including maintainer setup of the signing key:
[`docs/opkg-feed.md`](docs/opkg-feed.md).

### Manual install

```sh
# download the .ipk from the releases page, then:
opkg install ./luci-app-lte-stick_1.0.1-r1_all.ipk
```

On GL.iNet routers (e.g. GL-MT3000) the official vendor feed already
contains the `collectd*` and `luci-app-statistics` packages.

## Usage with collectd

The exec script emits `PUTVAL` commands (three gauges that must exist
in the collectd TypesDB — see
[`docs/collectd-integration.md`](docs/collectd-integration.md) for the
types.db snippet and the step-by-step setup, including the GL.iNet /
luci-app-statistics UCI variant). On a hand-written `/etc/collectd.conf`:

```
LoadPlugin exec
<Plugin exec>
    Exec nobody:nogroup "/usr/libexec/lte-stick-exec"
</Plugin>
```

(The exec plugin refuses to run programs as root.) The values appear
under *Collectd exec* in the LuCI statistics graphs after the first
interval.

## Building

The package has no compiled part; a ready `.ipk` can be built without the
OpenWrt buildroot:

```sh
./build-ipk.sh        # writes out/luci-app-lte-stick_1.0.1-r1_all.ipk
```

Alternatively build through the OpenWrt SDK / GL.iNet SDK with the
included `Makefile`.

## How it works (TL;DR)

The stick exposes an HTTP API at `/goform/...`. Login requires a
double-SHA256 of the password mixed with a server-provided nonce `LD`.
Two quirks make naive scripts fail — both are documented in detail in
[`docs/zte-goform-api.md`](docs/zte-goform-api.md):

1. The nonce is only handed out for requests carrying XHR-style headers
   (`X-Requested-With: XMLHttpRequest` + `Referer`); otherwise an empty
   nonce is returned.
2. The hash must use **uppercase** hex (the stick's own JavaScript does).

The app never sends `LOGOUT` (the login state is global on the device and
a logout can kill an active browser session).

## Security notes

- The web UI password is stored in clear text in `/etc/config/lte-stick`
  (mode `0600`), like PPP secrets elsewhere in OpenWrt. It ends up in
  config backups / sysupgrade backup files.
- The API is **unofficial**; firmware updates on the stick may break it.
  The app degrades gracefully ("stick unreachable / API changed").
- The stick locks logins for 5 minutes after 5 failed attempts. The app
  logs in at most once per refresh interval.

## License

GPL-3.0-or-later — see [LICENSE](LICENSE).

---

## Deutsch (Kurzfassung)

LuCI-App für OpenWrt, die den Mobilfunk-Status eines **ZTE-LTE-USB-Sticks**
(UFI/Stick diversi MVNOs, z. B. MF79N-Familie) in LuCI anzeigt:
LTE-Registrierung, **RSRP-Signalqualität** mit Farbskala, PPP-Status und
End-to-End-Ping. Integration über ein `collectd`-exec-Script in die
offiziellen LuCI-Statistik-Graphen (`luci-app-statistics`).

Installation aus dem signierten opkg-Feed (GitHub Pages, kein lokaler
Build nötig): `release.key` per `opkg-key add` eintragen, Feed in
`/etc/opkg/customfeeds.conf`, dann `opkg update && opkg install
luci-app-lte-stick` — Details in [`docs/opkg-feed.md`](docs/opkg-feed.md).
Alternativ direkt aus den GitHub-Releases: `opkg install
luci-app-lte-stick_*.ipk`. Dann in LuCI → *Dienste → LTE Stick* Passwort
und Ziel konfigurieren. Passwort liegt wie PPP-Zugangsdaten im Klartext in
`/etc/config` (0600). Die API des Sticks ist inoffiziell — Details und
Reverse-Engineering in [`docs/zte-goform-api.md`](docs/zte-goform-api.md).
