-- Controller: JSON data endpoint polled by the status page.
-- Registered through /usr/share/luci/menu.d/lte-stick.json

module("luci.controller.lte_stick", package.seeall)

function index()
	-- kept for the LuCI module index; menu entries come from menu.d
	return true
end

-- GET admin/services/lte_stick/data -> JSON status snapshot
function data()
	local http  = require "luci.http"
	local jsonc = require "luci.jsonc"
	local uci   = require "luci.model.uci".cursor()

	-- NOTE: uci:get_first(config, type) returns the section NAME (string)
	-- when no option is given, not the section table - read the first
	-- section of the type explicitly instead.
	local s
	uci:foreach("lte-stick", "lte_stick", function(sec)
		s = sec
		return false
	end)
	s = s or {}
	if s.enabled == "0" then
		http.prepare_content("application/json")
		http.write_json({ error = "disabled" })
		return
	end

	local api = require "luci.lte_stick.api"
	local ok, status, err = api.status(s.url or "auto", s.password or "")

	local out = { ts = os.time() }
	if ok then
		out.stick = status
		if s.ping_target and s.ping_target ~= "" then
			local ping = api.ping(s.ping_target, 4)
			if ping then out.ping = ping end
		end
	else
		out.error = err or "unknown error"
	end

	http.prepare_content("application/json")
	http.write_json(out)
end
