# collectd integration

The package ships `/usr/libexec/lte-stick-exec`, a shell script for the
collectd **exec plugin**. It logs into the stick (same flow as the LuCI
app), reads RSRP and runs an end-to-end ping, then prints collectd
PUTVAL commands:

```
PUTVAL "router/lte-stick/lte_rsrp_dbm" N:-101
PUTVAL "router/lte-stick/lte_ping_avg_ms" N:71.3
PUTVAL "router/lte-stick/lte_ping_loss_pct" N:0
```

The exec plugin only parses `PUTVAL`/`PUTNOTIF` lines — plain JSON
output is rejected with `Unable to parse command, ignoring line`. The
PUTVAL identifier is `host/plugin[-instance]/type[-instance]`: slashes
separate the parts, hyphens attach instances (`lte-stick` here is
plugin `lte`, instance `stick`). The script uses the `COLLECTD_HOSTNAME`
environment variable provided by the exec plugin and falls back to the
system hostname.

## Setup

1. Install the statistics stack (packages exist in the OpenWrt and
   GL.iNet vendor feeds for 21.02):

   ```sh
   opkg update
   opkg install luci-app-statistics luci-i18n-statistics-de \
               collectd-mod-exec collectd-mod-ping
   ```

2. Define the three gauge types in the collectd TypesDB. Append to
   `/usr/share/collectd/types.db` (or to your own types file that is
   referenced by the `TypesDB` directive):

   ```
   lte_rsrp_dbm         value:GAUGE:U:U
   lte_ping_avg_ms      value:GAUGE:0:U
   lte_ping_loss_pct    value:GAUGE:0:100
   ```

3. Enable the exec plugin and register the script.

   On GL.iNet 21.02 firmware (luci-app-statistics), configure via UCI or
   LuCI → Statistics → Setup → *Collectd exec*:

   ```sh
   uci set luci_statistics.collectd_exec.enable=1
   uci add luci_statistics collectd_exec_input
   uci set luci_statistics.@collectd_exec_input[-1].cmdline=/usr/libexec/lte-stick-exec
   uci set luci_statistics.@collectd_exec_input[-1].cmduser=nobody
   uci set luci_statistics.@collectd_exec_input[-1].cmdgroup=nogroup
   uci commit luci_statistics
   ```

   The exec plugin refuses to run commands as root (`Cowardly refusing
   to exec program as root`), so run it as an unprivileged user. That
   user must be able to read `/etc/config/lte-stick` (it holds the stick
   password); adjust the file's ownership/permissions or
   `cmduser`/`cmdgroup` accordingly.

   On plain OpenWrt with a hand-written `/etc/collectd.conf`:

   ```
   LoadPlugin exec
   <Plugin exec>
       Exec nobody:nogroup "/usr/libexec/lte-stick-exec"
   </Plugin>
   ```

4. Restart collectd:

   - GL.iNet: `/etc/init.d/luci_statistics restart` (regenerates
     `/var/etc/collectd.conf` and restarts collectd)
   - plain OpenWrt: `/etc/init.d/collectd restart` (or reboot)

5. The values appear under *Collectd exec* in the LuCI statistics graphs
   once the RRDs have been created (first interval).

## Behaviour notes

- The script is silent and exits 0 when the stick is unreachable or the
  password is unset, so collectd simply misses that interval.
- Config is read from `/etc/config/lte-stick` (`url`, `password`,
  `ping_target`, `enabled`) — the same values as the LuCI app.
- Each run performs one stick login. Keep the collectd interval at
  ≥ 60 s to stay well clear of the stick's login rate limit
  (5 failures / 300 s lockout).
- The ping gauges need unprivileged ICMP on the host, which OpenWrt
  gates with `net.ipv4.ping_group_range`. The GL.iNet default is
  `1 0` (denied), so when the script runs as `nobody` the ping fails
  and only the RSRP gauge is emitted — the script stays silent about
  the missing pings and exits 0 (intended behaviour). To enable the
  ping gauges, set a range covering the exec user's group, e.g.
  `sysctl -w net.ipv4.ping_group_range="0 2147483647"`.
- Values are gauges: RSRP in dBm (higher = better), ping RTT and loss in
  ms / percent.
