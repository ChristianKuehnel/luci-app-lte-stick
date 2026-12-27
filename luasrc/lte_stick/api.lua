-----------------------------------------------------------------------
-- ZTE "goform" API client for ZTE USB LTE sticks (UFI/MF79N family).
--
-- Reverse engineered from the stick's own web UI JavaScript
-- (js/service.js, WEB_ATTR_IF_SUPPORT_SHA256 = 2). Verified against
-- firmware BD_XCBZHKMF79UV1.0.0B03 (2026-12).
--
-- Login flow:
--   1. GET  /goform/goform_get_cmd_process?cmd=LD   (XHR headers are
--      MANDATORY, otherwise the device returns an empty nonce)
--   2. password_hash = SHA256_UPPER( SHA256_UPPER(password) .. LD )
--   3. POST /goform/goform_set_cmd_process
--      isTest=false&goformId=LOGIN&password=<hash>
--   Result "0"/"4" = success, "3" = bad password, "1" = login fail.
--   After 5 failures the device locks logins for 300 seconds.
--
-- POSTs other than LOGIN additionally require
--   AD = MD5( MD5(wa_inner_version .. cr_version) .. RD )
--
-- IMPORTANT: never send LOGOUT. The login state is global on the
-- device; logging out can kill an active browser session.
--
-- Implementation note: hashing is done via busybox sha256sum/md5sum
-- and HTTP via curl, both guaranteed present on OpenWrt. All values
-- are passed through the shell single-quote-safe encoder below.
-----------------------------------------------------------------------

local jsonc = require "luci.jsonc"

local XHR_HEADERS = {
	'Accept: application/json, text/javascript, */*; q=0.01',
	'X-Requested-With: XMLHttpRequest',
}

-- shell-quote a value for safe inclusion inside single quotes
local function shq(s)
	return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

local function run(cmd)
	local p = io.popen(cmd, "r")
	if not p then return nil end
	local out = p:read("*a")
	local ok = p:close()
	if not ok then return nil end
	return out
end

local function curl(base, path, extra_args)
	local cmd = "curl -s -m 8"
	for _, h in ipairs(XHR_HEADERS) do
		cmd = cmd .. " -H " .. shq(h)
	end
	cmd = cmd .. " -H " .. shq("Referer: " .. base .. "/index.html")
	cmd = cmd .. " -A 'Mozilla/5.0'"
	if extra_args then cmd = cmd .. " " .. extra_args end
	cmd = cmd .. " " .. shq(base .. path)
	return run(cmd)
end

local function sha256_upper(s)
	local out = run("printf %s " .. shq(s) .. " | sha256sum | cut -d' ' -f1 | tr 'a-f' 'A-F'")
	if not out then return nil end
	return (out:gsub("%s+", ""))
end

local function md5(s)
	local out = run("printf %s " .. shq(s) .. " | md5sum | cut -d' ' -f1")
	if not out then return nil end
	return (out:gsub("%s+", ""))
end

local function get_json(base, cmd)
	-- multi_data=1 is REQUIRED for comma-separated cmd lists, otherwise
	-- the device returns empty values for every field
	local body = curl(base, "/goform/goform_get_cmd_process?cmd=" .. cmd .. "&multi_data=1")
	if not body then return nil end
	return jsonc.parse(body)
end

local M = {}

-- Detect the stick URL: probe candidate gateways for the goform API via
-- the login-free "imei" command. On a router the stick usually is the
-- default route; the common stick address is added as fallback.
function M.detect_url()
	local cands = {}
	local out = run("ip -4 route show default 2>/dev/null")
	if out then
		for gw in out:gmatch("via (%d+%.%d+%.%d+%.%d+)") do
			table.insert(cands, "http://" .. gw)
		end
	end
	table.insert(cands, "http://192.168.200.1")
	for _, u in ipairs(cands) do
		local body = curl(u, "/goform/goform_get_cmd_process?cmd=imei")
		if body and body:find('"imei"') then
			return u
		end
	end
	return nil
end

-- Fetch the status fields the firmware actually reports.
-- `base` may be "auto" (or nil) to auto-detect the stick URL.
-- Returns: ok (bool), data (table), err (string or nil)
function M.status(base, password)
	if not base or base == "" or base == "auto" then
		base = M.detect_url()
		if not base then
			return false, nil, "no ZTE stick found (auto-detection failed)"
		end
	end
	base = base:gsub("/+$", "")
	local data = {}

	-- 1) LD nonce (requires XHR headers, see curl())
	local ld = get_json(base, "LD")
	if not ld or not ld.LD or ld.LD == "" then
		return false, nil, "stick returned empty LD nonce (unreachable or API changed)"
	end

	-- 2) hash password with nonce
	local p1 = sha256_upper(password)
	if not p1 then return false, nil, "sha256sum failed" end
	local p2 = sha256_upper(p1 .. ld.LD)

	-- 3) login
	local body = curl(base, "/goform/goform_set_cmd_process",
		"--data " .. shq("isTest=false&goformId=LOGIN&password=" .. p2))
	local res = body and jsonc.parse(body) or nil
	if not res or (res.result ~= "0" and res.result ~= "4") then
		local msg = "login failed"
		if res and res.result == "3" then msg = "wrong password"
		elseif res and res.result == "1" then msg = "login rejected"
		elseif res and res.result == "5" then msg = "not logged in (lockout?)"
		else msg = msg .. " (result: " .. tostring(res and res.result or "no response") .. ")"
		end
		return false, nil, msg
	end

	-- 4) read status fields
	local q = get_json(base, "network_type,lte_rsrp,ppp_status,imei,pin_status," ..
		"wa_inner_version,cr_version,RD")
	if not q then return false, nil, "status query failed after login" end

	data.network_type  = q.network_type
	data.rsrp          = tonumber(q.lte_rsrp)
	data.ppp_status    = q.ppp_status
	data.imei          = q.imei
	data.pin_status    = q.pin_status
	data.firmware      = q.wa_inner_version

	-- 5) AD token for further POSTs (kept for future use)
	local rd0 = q.wa_inner_version or ""
	local rd  = q.RD or ""
	if rd0 ~= "" then
		local a = md5(rd0)
		data.ad = a and md5(a .. rd) or nil
	end

	return true, data, nil
end

-- Optional end-to-end ping from the router itself.
-- Returns rtt_ms (number) and loss_percent (number), or nil on error.
function M.ping(target, count)
	target = target or "8.8.8.8"
	count  = count or 4
	local out = run("ping -c " .. count .. " -W 2 " .. shq(target) .. " 2>&1")
	if not out then return nil, nil end
	local loss = out:match("([%d%.]+)%% packet loss")
	if not loss then return nil, nil end
	local min, avg, max = out:match("min/avg/max%s*=%s*([%d%.]+)/([%d%.]+)/([%d%.]+)")
	return {
		loss = tonumber(loss),
		min  = tonumber(min),
		avg  = tonumber(avg),
		max  = tonumber(max),
	}, nil
end

return M
