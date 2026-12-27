# collectd integration

The package ships `/usr/libexec/lte-stick-exec`, a shell script for the
collectd **exec plugin**. It logs into the stick (same flow as the LuCI
app), reads RSRP and runs an end-to-end ping, then prints collectd JSON:

```json
{"gauge/lte-stick-rsrp-db": -101, "gauge/lte-stick-ping-avg-ms": 71.3, "gauge/lte-stick-ping-loss-percent": 0}
```

## Setup

1. Install the statistics stack (packages exist in the OpenWrt and
   GL.iNet vendor feeds for 21.02):

   ```sh
   opkg update
   opkg install luci-app-statistics luci-i18n-statistics-de \
               collectd-mod-exec collectd-mod-ping
   ```

2. Enable the exec plugin in `/etc/collectd.conf`:

   ```
   LoadPlugin exec
   <Plugin exec>
       Exec nogroup "/usr/libexec/lte-stick-exec"
   </Plugin>
   ```

3. Restart collectd: `/etc/init.d/collectd restart` (or reboot).

4. In LuCI → **Statistics → Setup**, enable the *collectd exec* plugin
   (section type `exec`). The values appear under *Collectd exec* in the
   graphs.

## Behaviour notes

- The script is silent and exits 0 when the stick is unreachable or the
  password is unset, so collectd simply misses that interval.
- Config is read from `/etc/config/lte-stick` (`url`, `password`,
  `ping_target`, `enabled`) — the same values as the LuCI app.
- Each run performs one stick login. Keep the collectd interval at
  ≥ 60 s to stay well clear of the stick's login rate limit
  (5 failures / 300 s lockout).
- Values are gauges: RSRP in dBm (higher = better), ping RTT and loss in
  ms / percent.
