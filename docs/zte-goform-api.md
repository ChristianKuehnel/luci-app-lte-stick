# ZTE "goform" web API — reverse engineering notes

This documents the HTTP API used by the bundled web UI of ZTE USB LTE
sticks (verified on a ZTE UFI, device string `ufi/MF79N`, firmware
`BD_XCBZHKMF79UV1.0.0B03`). The API is **unofficial** — treat it as
private and expect it to change with firmware updates.

The stick typically acts as its own gateway (e.g. `192.168.200.1`) and
serves the UI over HTTP (and HTTPS).

## Endpoints

| Purpose | Request |
| --- | --- |
| Read values | `GET /goform/goform_get_cmd_process?cmd=<name>[,<name>...]&multi_data=1` |
| Actions / login | `POST /goform/goform_set_cmd_process` (form-encoded) |

A handful of commands (`imei`, `wa_inner_version`, …) are readable
without authentication.

Note: when requesting a comma-separated list of commands you **must**
add `multi_data=1`, otherwise the device silently returns empty values
for every field.

## The two quirks that break naive clients

### 1. Nonce gating via request headers

The login nonce `LD` (and the POST-protection values `RD`,
`cr_version`) are only returned for requests that look like they come
from the stick's own JavaScript — XHR-style headers:

```http
Accept: application/json, text/javascript, */*; q=0.01
X-Requested-With: XMLHttpRequest
Referer: http://<stick>/index.html
```

Without these headers the device answers `{"LD":""}` — an empty nonce —
and every login attempt then fails with "bad password", which is deeply
confusing.

### 2. Uppercase hex hashing

The stick's bundled `util.js` implements SHA-256 and emits **uppercase**
hex. If you hash with a lowercase-hex tool you get "bad password" too.

## Login flow

The UI config sets `HAS_LOGIN: true` and
`WEB_ATTR_IF_SUPPORT_SHA256: 2`:

1. `GET ...?cmd=LD` (with the headers above) → nonce, e.g. 64 hex chars.
2. `password = SHA256_UPPER( SHA256_UPPER(<password>) + LD )`
3. `POST /goform/goform_set_cmd_process` with body
   `isTest=false&goformId=LOGIN&password=<hash>`
4. Response codes (per the stick's own JS):
   - `"0"` or `"4"` — success
   - `"1"` — login fail
   - `"2"` — duplicate user
   - `"3"` — bad password
   - `"5"` — not logged in
   - generic `{"result":"failure"}` — headers/Referer missing entirely
5. After 5 failed attempts the device locks logins for 300 seconds
   (`login_lock_time`).

The device never sets cookies; a `stok` cookie some clients carry is a
leftover from other tooling and is not required.

## POST protection (`AD`)

POSTs other than `LOGIN` (and `SET_WEB_LANGUAGE`) require an extra field:

```
AD = MD5( MD5(wa_inner_version + cr_version) + RD )
```

with `wa_inner_version`, `cr_version` and `RD` fetched via GET first
(`cr_version` is empty on some firmware builds).

## Useful commands

Availability varies by firmware; on the verified build these return data
after login (many other known command names return empty strings):

| cmd | Meaning | Example |
| --- | --- | --- |
| `network_type` | radio access technology | `LTE` |
| `lte_rsrp` | RSRP in dBm | `-102` |
| `ppp_status` | WAN state | `ppp_connected` |
| `imei` | device IMEI (also without login) | — |
| `pin_status` | SIM PIN state | `0` |
| `wa_inner_version` | firmware string (also without login) | — |

Not provided (empty) on that build: `rssi`, 5G fields (`Z5g_*`), carrier
aggregation, `monthly_tx/rx_bytes`, `current_network`, `signal_bar`.

## RSRP interpretation (rule of thumb)

| RSRP | Quality |
| --- | --- |
| > −85 dBm | good |
| −85 … −95 dBm | fair |
| −95 … −105 dBm | weak |
| ≤ −105 dBm | critical |

If throughput is unstable, stick placement matters more than anything
else on these units — moving the stick (or using a stick with an external
antenna connector) fixed more "mysterious" cellular loss than any
software setting.

## Rules of engagement for automation

- **Never send `LOGOUT`.** The login state is global on the device; a
  logout from a script can kill an active browser session of the user.
- Re-login only on failure; cache the session otherwise.
- Poll no faster than ~30 s (each poll costs a login when the session is
  gone; the lockout is brutal: 5 strikes / 5 min).
- Firmware updates on the stick may rename or gate commands — fail
  gracefully with a clear "stick unreachable / API changed" state.
