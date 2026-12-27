-- CBI configuration for luci-app-lte-stick

local uci = require "luci.model.uci".cursor()
local http = require "luci.http"

local s = uci:get_first("lte-stick", "lte_stick") or {}
if not s then
	uci:set("lte-stick", "cfg", "lte_stick")
	s = uci:get_all("lte-stick", "cfg")
end

local m, sec = Map("lte-stick", translate("ZTE LTE Stick"),
	translate("Status and monitoring of a ZTE USB LTE stick via its web API. " ..
	"The password is stored in plain text in /etc/config (like PPP secrets) " ..
	"and will be part of any config backup or sysupgrade backup file."))

sec = m:section(TypedSection, "lte_stick", translate("Settings"),
	translate(""))
sec.anonymous = true
sec.addremove = false

sec:option(Flag, "enabled", translate("Enable"),
	translate("Query the stick periodically from the status page and collectd."))
sec.enabled.default = 1

sec:option(Value, "url", translate("Stick URL"),
	translate("Base URL of the stick web interface."))
sec.url.default = "http://192.168.200.1"
sec.url.rmempty = false

sec:option(Value, "password", translate("Web UI password"),
	translate("Password of the stick web interface (clear text input). " ..
	"Needed on every login; hashing alone is not enough because the " ..
	"device mixes a fresh nonce into the hash."))
sec.password.password = true
sec.password.rmempty = false

sec:option(Value, "ping_target", translate("Ping target"),
	translate("End-to-end ping target measured from the router."))
sec.ping_target.default = "8.8.8.8"

return m
