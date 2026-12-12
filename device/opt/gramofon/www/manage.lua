#!/usr/bin/lua
-- Gramofon management page and JSON API (Lua 5.1 CGI under uhttpd, behind basic auth).
--   GET  manage            -> the page (static HTML + JS, fills itself from the API)
--   GET  manage?api=status -> JSON status
--   GET  manage?api=scan   -> JSON Wi-Fi scan
--   POST manage            -> one action (form-encoded, field "api"). CSRF guard: the POST must
--                             carry the per-boot token embedded in the page ("csrf" field), and a
--                             Referer, when sent, must name this host. (This uhttpd does not pass
--                             custom request headers to CGI, so a header-based guard cannot work.)
-- Secrets (Wi-Fi keys) are never sent to the browser; an empty key field means "keep".

local uci = require "uci"
local iwinfo = require "iwinfo"
local ubus_ok, ubus = pcall(require, "ubus")

local ROLLBACK_DIR = "/tmp/gramofon-rollback"
local PENDING = "/tmp/gramofon-apply-pending"
local AIRPLAY_CONF = "/opt/airplay/etc/shairport-sync.conf"
local APPLY_TIMEOUT = 120
local CSRF_FILE = "/tmp/gramofon-csrf"
local AUTH_KEYS = "/root/.ssh/authorized_keys" -- dropbear: key-only root login
local NTP_OK = "/tmp/gramofon-ntp-ok"
-- name shown on the page -> POSIX TZ string (uClibc reads /tmp/TZ)
local TIMEZONES = {
	{ "Europe/Lisbon", "WET0WEST,M3.5.0/1,M10.5.0" },
	{ "Atlantic/Azores", "<-01>1<+00>,M3.5.0/0,M10.5.0/1" },
	{ "Atlantic/Madeira", "WET0WEST,M3.5.0/1,M10.5.0" },
	{ "Europe/London", "GMT0BST,M3.5.0/1,M10.5.0" },
	{ "Europe/Madrid", "CET-1CEST,M3.5.0,M10.5.0/3" },
	{ "Europe/Paris", "CET-1CEST,M3.5.0,M10.5.0/3" },
	{ "Europe/Berlin", "CET-1CEST,M3.5.0,M10.5.0/3" },
	{ "UTC", "UTC0" },
}

-- helpers -------------------------------------------------------------------------

local function readfile(p)
	local f = io.open(p, "r"); if not f then return nil end
	local s = f:read("*a"); f:close(); return s
end

local function exists(p) local f = io.open(p, "r"); if f then f:close(); return true end; return false end

-- one return value only: gsub also returns a count, which would leak into e.g. tonumber(trim(x))
local function trim(s) local r = (s or ""):gsub("^%s+", ""):gsub("%s+$", ""); return r end

local function cmd(c)
	local p = io.popen(c .. " 2>/dev/null"); if not p then return "" end
	local s = p:read("*a"); p:close(); return trim(s)
end

local function shq(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end

local function json(v)
	local t = type(v)
	if t == "nil" then return "null"
	elseif t == "boolean" then return v and "true" or "false"
	elseif t == "number" then return tostring(v)
	elseif t == "string" then
		return '"' .. v:gsub('[%c"\\]', function(c)
			local map = { ['"'] = '\\"', ['\\'] = '\\\\', ['\n'] = '\\n', ['\r'] = '\\r', ['\t'] = '\\t' }
			return map[c] or string.format("\\u%04x", c:byte())
		end) .. '"'
	elseif t == "table" then
		if #v > 0 or next(v) == nil and getmetatable(v) == "array" then
			local out = {}
			for _, x in ipairs(v) do out[#out + 1] = json(x) end
			return "[" .. table.concat(out, ",") .. "]"
		end
		local out = {}
		for k, x in pairs(v) do out[#out + 1] = json(tostring(k)) .. ":" .. json(x) end
		return "{" .. table.concat(out, ",") .. "}"
	end
	return "null"
end

local function array(t) return setmetatable(t or {}, { __metatable = "array" }) end

local function urldecode(s)
	s = s:gsub("+", " ")
	return (s:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end))
end

local function parse_form(s)
	local t = {}
	for kv in (s or ""):gmatch("[^&]+") do
		local k, v = kv:match("^([^=]*)=?(.*)$")
		if k then t[urldecode(k)] = urldecode(v) end
	end
	return t
end

local function respond(status, ctype, body)
	io.write("Status: ", status, "\r\nContent-Type: ", ctype,
		"\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nX-Frame-Options: DENY\r\n\r\n", body)
end

local function reply(obj, status) respond(status or "200 OK", "application/json", json(obj)) end

-- validation ----------------------------------------------------------------------

local function ipv4(s)
	if type(s) ~= "string" then return nil end
	local a, b, c, d = s:match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
	if not a then return nil end
	local n = 0
	for _, x in ipairs({ a, b, c, d }) do
		x = tonumber(x); if x > 255 then return nil end
		n = n * 256 + x
	end
	return n
end

local function netmask_ok(s)
	local n = ipv4(s); if not n or n == 0 then return false end
	-- the host part (complement of the mask) plus one must be a power of two
	local x = 4294967295 - n + 1
	while x > 1 do
		if x % 2 ~= 0 then return false end
		x = x / 2
	end
	return true
end

local function check_ip_block(f, prefix, errs)
	local proto = f[prefix .. "_proto"]
	if proto ~= "dhcp" and proto ~= "static" and proto ~= "off" then
		errs[#errs + 1] = prefix .. ": mode must be dhcp, static or off"; return
	end
	if proto ~= "static" then return end
	if not ipv4(f[prefix .. "_ip"]) then errs[#errs + 1] = prefix .. ": IP address is not a valid IPv4 address" end
	if not netmask_ok(f[prefix .. "_mask"]) then errs[#errs + 1] = prefix .. ": netmask is not valid" end
	local gw = f[prefix .. "_gw"] or ""
	if gw ~= "" and not ipv4(gw) then errs[#errs + 1] = prefix .. ": gateway is not a valid IPv4 address" end
	for d in (f[prefix .. "_dns"] or ""):gmatch("[^%s,]+") do
		if not ipv4(d) then errs[#errs + 1] = prefix .. ": DNS server " .. d .. " is not valid" end
	end
end

local function ssid_ok(s) return type(s) == "string" and #s >= 1 and #s <= 32 and not s:find("[%c]") end
local function psk_ok(s) return #s >= 8 and #s <= 63 and not s:find("[%c]") end

-- status --------------------------------------------------------------------------

local function iface_status(conn, name)
	local st = conn and conn:call("network.interface." .. name, "status", {}) or {}
	local r = { up = st.up or false, proto = st.proto, device = st.l3_device or st.device, uptime = st.uptime }
	local a = st["ipv4-address"] and st["ipv4-address"][1]
	if a then r.address = a.address; r.mask = a.mask end
	for _, rt in ipairs(st.route or {}) do
		if rt.target == "0.0.0.0" and rt.mask == 0 then r.gateway = rt.nexthop end
	end
	r.dns = array(st["dns-server"] or {})
	return r
end

local function wifi_live(ifname)
	local t = iwinfo.type(ifname); if not t then return nil end
	local d = iwinfo[t]
	local function g(fn) if d[fn] then local ok, v = pcall(d[fn], ifname); if ok then return v end end end
	local bssid = g("bssid")
	local r = {
		ssid = g("ssid"), bssid = bssid, channel = g("channel"), signal = g("signal"),
		noise = g("noise"), bitrate = g("bitrate"), mode = g("mode"),
		quality = g("quality"), quality_max = g("quality_max"),
	}
	r.associated = (bssid ~= nil and bssid ~= "00:00:00:00:00:00" and r.mode == "Client")
	if r.mode == "Master" then
		local n = 0
		for _ in pairs(g("assoclist") or {}) do n = n + 1 end
		r.clients = n
	end
	return r
end

local function airplay_status()
	local conf = readfile(AIRPLAY_CONF) or ""
	local pcm = readfile("/proc/asound/card0/pcm0p/sub0/status") or ""
	return {
		name = conf:match('\n%s*name%s*=%s*"([^"]*)"'),
		running = cmd("pidof shairport-sync") ~= "",
		playing = pcm:find("RUNNING") ~= nil,
	}
end

local function status()
	local c = uci.cursor()
	local conn = ubus_ok and ubus.connect() or nil
	local mem = {}
	for k, v in (readfile("/proc/meminfo") or ""):gmatch("(%w+):%s+(%d+)") do mem[k] = tonumber(v) end
	local up = tonumber((readfile("/proc/uptime") or "0"):match("^(%d+)")) or 0
	local pend = readfile(PENDING)
	local r = {
		system = {
			hostname = cmd("uname -n"), uptime = up, load = (readfile("/proc/loadavg") or ""):match("^(%S+ %S+ %S+)"),
			mem_total_kb = mem.MemTotal, mem_avail_kb = (mem.MemFree or 0) + (mem.Buffers or 0) + (mem.Cached or 0),
			flash_free = cmd("df -h /overlay | awk 'NR==2{print $4}'"), time = os.date("%Y-%m-%d %H:%M:%S"),
			time_synced = exists(NTP_OK),
		},
		airplay = airplay_status(),
		audio = (function()
			local lvl = tonumber(cmd("amixer cget numid=1 2>/dev/null | sed -n 's/.*: values=\\([0-9]*\\).*/\\1/p'"))
			local t = {}
			for l in ((readfile("/tmp/spotify-track") or "") .. "\n"):gmatch("([^\n]*)\n") do t[#t + 1] = l end
			local sv = tonumber(trim(readfile("/tmp/spotify-volume") or ""))
			return {
				output_level = lvl, output_max = 15,
				spotify_volume = sv and math.floor(sv * 100 / 65535 + 0.5) or nil,
				track = (t[1] or "") ~= "" and { name = t[1], artists = t[2], album = t[3] } or nil,
			}
		end)(),
		spotify = {
			enabled = c:get("gramofon", "main", "spotify") ~= "0",
			running = cmd("pidof librespot") ~= "",
			name = c:get("gramofon", "main", "spotify_name") or "Gramofon",
			state = trim(readfile("/tmp/spotify-state") or "idle"),
			logged_in = exists("/etc/spotify/credentials.json"),
		},
		wan = iface_status(conn, "wan"),
		wwan = iface_status(conn, "wwan"),
		lan = iface_status(conn, "lan"),
		wired_link = trim(readfile("/sys/class/net/eth0/carrier") or "0") == "1",
		lan_port_link = trim(readfile("/sys/class/net/eth1/carrier") or "0") == "1",
		wifi_client = {
			enabled = c:get("wireless", "wcli") == "wifi-iface" and c:get("wireless", "wcli", "disabled") ~= "1",
			ssid = c:get("wireless", "wcli", "ssid"), encryption = c:get("wireless", "wcli", "encryption"),
			has_key = (c:get("wireless", "wcli", "key") or "") ~= "",
			live = exists("/sys/class/net/wcli") and wifi_live("wcli") or nil,
		},
		ap = {
			ssid = c:get("wireless", "private", "ssid"), encryption = c:get("wireless", "private", "encryption"),
			channel_setting = c:get("wireless", "radio", "channel"),
			running = cmd("pidof hostapd") ~= "",
			mode = c:get("gramofon", "main", "rescue_ap") or "auto",
			live = cmd("pidof hostapd") ~= "" and wifi_live("wpriv") or nil,
		},
		ssh_keys = (function()
			local out = array({})
			for line in (readfile(AUTH_KEYS) or ""):gmatch("[^\n]+") do
				local t, k, cm = line:match("^(%S+)%s+(%S+)%s*(.*)$")
				if t and k then out[#out + 1] = { type = t, comment = cm, short = k:sub(1, 10) .. "…" .. k:sub(-10) } end
			end
			return out
		end)(),
		config = {},
		ntp = {
			servers = c:get("gramofon", "main", "ntp"),
			timezone = c:get("system", "system", "zonename") or "UTC",
			last = trim(readfile(NTP_OK) or ""),
			zones = (function() local z = array({}); for _, t in ipairs(TIMEZONES) do z[#z + 1] = t[1] end; return z end)(),
		},
		leds = c:get("gramofon", "main", "leds") or "status",
		led_idle = c:get("gramofon", "main", "led_idle") or "off",
		apply_pending = pend and tonumber(trim(pend)) or nil,
	}
	for _, n in ipairs({ "wan", "wwan", "lan" }) do
		local dns = c:get("network", n, "dns")
		if type(dns) == "table" then dns = table.concat(dns, " ") end
		local enabled = c:get("network", n, "auto") ~= "0"
		r.config[n] = {
			proto = enabled and (c:get("network", n, "proto") or "dhcp") or "off",
			ip = c:get("network", n, "ipaddr"), mask = c:get("network", n, "netmask"),
			gw = c:get("network", n, "gateway"), dns = dns,
		}
	end
	if conn then conn:close() end
	return r
end

local function scan()
	local ifname = exists("/sys/class/net/wcli") and "wcli" or "wpriv"
	local d = iwinfo[iwinfo.type(ifname)]
	local seen, out = {}, array({})
	for _, e in ipairs(d.scanlist(ifname) or {}) do
		local key = e.ssid or ""
		if key ~= "" and (not seen[key] or e.signal > seen[key].signal) then
			seen[key] = {
				ssid = e.ssid, channel = e.channel, signal = e.signal, bssid = e.bssid,
				encryption = e.encryption and e.encryption.description or "?",
				wpa = e.encryption and e.encryption.wpa or 0,
			}
		end
	end
	for _, v in pairs(seen) do out[#out + 1] = v end
	table.sort(out, function(a, b) return a.signal > b.signal end)
	return out
end

-- actions -------------------------------------------------------------------------

local function snapshot()
	os.execute("rm -rf " .. ROLLBACK_DIR .. " && mkdir -p " .. ROLLBACK_DIR ..
		" && cp /etc/config/network /etc/config/wireless /etc/config/firewall /etc/config/mDNSResponder " .. ROLLBACK_DIR .. "/")
end

local function set_ip_block(c, name, f, prefix)
	local proto = f[prefix .. "_proto"]
	if proto == "off" then c:set("network", name, "auto", "0"); return end
	c:delete("network", name, "auto")
	c:set("network", name, "proto", proto)
	for _, o in ipairs({ "ipaddr", "netmask", "gateway", "dns" }) do c:delete("network", name, o) end
	if proto == "static" then
		c:set("network", name, "ipaddr", f[prefix .. "_ip"])
		c:set("network", name, "netmask", f[prefix .. "_mask"])
		if (f[prefix .. "_gw"] or "") ~= "" then c:set("network", name, "gateway", f[prefix .. "_gw"]) end
		local dns = {}
		for d in (f[prefix .. "_dns"] or ""):gmatch("[^%s,]+") do dns[#dns + 1] = d end
		if #dns > 0 then c:set("network", name, "dns", dns) end
	end
end

local function apply_network(f)
	if exists(PENDING) then return { ok = false, error = "Another change is waiting for confirmation or rollback" } end
	local c = uci.cursor()
	local errs = {}
	check_ip_block(f, "wan", errs)
	check_ip_block(f, "wwan", errs)
	local wifi_on = f.wifi_enabled == "1"
	local enc = f.wifi_encryption or "psk2"
	if wifi_on then
		if not ssid_ok(f.wifi_ssid) then errs[#errs + 1] = "Wi-Fi: network name must be 1 to 32 characters" end
		if enc ~= "psk2" and enc ~= "psk-mixed" and enc ~= "psk" and enc ~= "none" then errs[#errs + 1] = "Wi-Fi: unknown security type" end
		local key = f.wifi_key or ""
		if enc ~= "none" then
			if key == "" and ((c:get("wireless", "wcli", "key") or "") == "" or f.wifi_ssid ~= c:get("wireless", "wcli", "ssid")) then
				errs[#errs + 1] = "Wi-Fi: password is required for a new network"
			elseif key ~= "" and not psk_ok(key) then errs[#errs + 1] = "Wi-Fi: password must be 8 to 63 characters" end
		end
		if f.wwan_proto == "off" then errs[#errs + 1] = "Wi-Fi: choose DHCP or static addressing for the Wi-Fi client" end
	end
	if f.wan_proto == "static" and f.wwan_proto == "static" and wifi_on and f.wan_ip == f.wwan_ip then
		errs[#errs + 1] = "Wired and Wi-Fi cannot share one IP address"
	end
	if #errs > 0 then return { ok = false, errors = array(errs) } end

	snapshot()
	set_ip_block(c, "wan", f, "wan")
	c:set("network", "wan", "metric", "10")
	-- Wi-Fi client lives on its own network "wwan"
	c:set("network", "wwan", "interface")
	if wifi_on then set_ip_block(c, "wwan", f, "wwan") else c:set("network", "wwan", "auto", "0") end
	c:set("network", "wwan", "metric", "20")
	c:commit("network")

	c:set("wireless", "wcli", "wifi-iface")
	c:set("wireless", "wcli", "device", "radio")
	c:set("wireless", "wcli", "ifname", "wcli")
	c:set("wireless", "wcli", "mode", "sta")
	c:set("wireless", "wcli", "network", "wwan")
	c:set("wireless", "wcli", "disabled", wifi_on and "0" or "1")
	if wifi_on then
		c:set("wireless", "wcli", "ssid", f.wifi_ssid)
		c:set("wireless", "wcli", "encryption", enc)
		if enc == "none" then c:delete("wireless", "wcli", "key")
		elseif (f.wifi_key or "") ~= "" then c:set("wireless", "wcli", "key", f.wifi_key) end
		-- one radio: the access point has to sit on the client's channel
		local ch = tonumber(f.wifi_channel or "")
		if ch and ch >= 1 and ch <= 13 then c:set("wireless", "radio", "channel", tostring(ch)) end
	end
	c:commit("wireless")

	-- wired and Wi-Fi uplinks are home-network facing; they share the accepting zone
	c:set("firewall", "lan", "network", "lan wan wwan")
	c:commit("firewall")

	os.execute("/opt/gramofon/bin/net-apply " .. APPLY_TIMEOUT .. " </dev/null >/dev/null 2>&1 &")
	return { ok = true, timeout = APPLY_TIMEOUT }
end

local function apply_local(f)
	if exists(PENDING) then return { ok = false, error = "Another change is waiting for confirmation or rollback" } end
	local c = uci.cursor()
	local errs = {}
	if not ipv4(f.lan_ip) then errs[#errs + 1] = "Local network: IP address is not valid" end
	if not netmask_ok(f.lan_mask) then errs[#errs + 1] = "Local network: netmask is not valid" end
	if not ssid_ok(f.ap_ssid) then errs[#errs + 1] = "Access point: network name must be 1 to 32 characters" end
	if (f.ap_key or "") ~= "" and not psk_ok(f.ap_key) then errs[#errs + 1] = "Access point: password must be 8 to 63 characters" end
	if #errs > 0 then return { ok = false, errors = array(errs) } end
	snapshot()
	c:set("network", "lan", "ipaddr", f.lan_ip)
	c:set("network", "lan", "netmask", f.lan_mask)
	c:commit("network")
	c:set("wireless", "private", "ssid", f.ap_ssid)
	if (f.ap_key or "") ~= "" then c:set("wireless", "private", "key", f.ap_key) end
	c:commit("wireless")
	os.execute("/opt/gramofon/bin/net-apply " .. APPLY_TIMEOUT .. " </dev/null >/dev/null 2>&1 &")
	return { ok = true, timeout = APPLY_TIMEOUT }
end

local function set_airplay_name(name)
	if type(name) ~= "string" or not name:match("^[%w _%-]+$") or #name > 32 then
		return { ok = false, error = "Name must be 1 to 32 letters, digits, spaces, _ or -" }
	end
	local conf = readfile(AIRPLAY_CONF) or ""
	conf = conf:gsub('(\n%s*name%s*=%s*")[^"]*(")', "%1" .. name:gsub("%%", "%%%%") .. "%2", 1)
	local fh = io.open(AIRPLAY_CONF, "w"); fh:write(conf); fh:close()
	os.execute("/etc/init.d/airplay restart >/dev/null 2>&1")
	return { ok = true, message = "Renamed to " .. name .. "; AirPlay restarted" }
end

local function set_leds(f)
	local mode, idle = f.leds, f.led_idle
	if mode ~= "status" and mode ~= "off" then return { ok = false, error = "bad LED mode" } end
	if idle ~= "off" and idle ~= "blue" and idle ~= "green" then return { ok = false, error = "bad idle colour" } end
	local c = uci.cursor()
	c:set("gramofon", "main", "settings")
	c:set("gramofon", "main", "leds", mode)
	c:set("gramofon", "main", "led_idle", idle)
	c:commit("gramofon")
	return { ok = true, message = "LED settings saved" }
end

local function host_ok(h) return #h <= 63 and h:match("^[%w][%w%.%-]*$") ~= nil end

local function set_ntp(f)
	local servers = {}
	for h in (f.ntp_servers or ""):gmatch("[^%s,]+") do
		if not host_ok(h) then return { ok = false, error = "NTP server '" .. h .. "' is not a valid host name or address" } end
		servers[#servers + 1] = h
	end
	if #servers > 4 then return { ok = false, error = "At most 4 NTP servers" } end
	local tzs
	for _, t in ipairs(TIMEZONES) do if t[1] == f.timezone then tzs = t[2] end end
	if not tzs then return { ok = false, error = "Unknown time zone" } end
	local c = uci.cursor()
	c:set("gramofon", "main", "settings")
	if #servers > 0 then c:set("gramofon", "main", "ntp", table.concat(servers, " ")) else c:delete("gramofon", "main", "ntp") end
	c:commit("gramofon")
	c:set("system", "system", "zonename", f.timezone)
	c:set("system", "system", "timezone", tzs)
	c:commit("system")
	local fh = io.open("/tmp/TZ", "w"); fh:write(tzs, "\n"); fh:close()
	return { ok = true, message = "Time settings saved" }
end

local function ntp_sync()
	local list = {}
	for h in (uci.cursor():get("gramofon", "main", "ntp") or ""):gmatch("%S+") do list[#list + 1] = h end
	local gw = cmd("route -n | awk '$1==\"0.0.0.0\"{print $2; exit}'")
	if gw ~= "" then list[#list + 1] = gw end
	list[#list + 1] = "pool.ntp.org"
	for _, h in ipairs(list) do
		if os.execute("ntpdate -s -b -u " .. shq(h) .. " >/dev/null 2>&1") == 0 then
			local fh = io.open(NTP_OK, "w"); fh:write(os.date("%Y-%m-%d %H:%M"), " from ", h); fh:close()
			return { ok = true, message = "Clock set from " .. h .. ": " .. os.date("%Y-%m-%d %H:%M:%S") }
		end
	end
	return { ok = false, error = "No NTP server answered (tried " .. table.concat(list, ", ") .. "). Is the Gramofon online?" }
end

local HTTPD_CONF = "/etc/httpd.conf"

local function read_keys()
	local keys = {}
	for line in (readfile(AUTH_KEYS) or ""):gmatch("[^\n]+") do keys[#keys + 1] = line end
	return keys
end

local function write_keys(keys)
	os.execute("umask 077; mkdir -p /root/.ssh")
	local fh = io.open(AUTH_KEYS .. ".new", "w"); fh:write(table.concat(keys, "\n"), "\n"); fh:close()
	os.execute("chmod 600 " .. AUTH_KEYS .. ".new && mv " .. AUTH_KEYS .. ".new " .. AUTH_KEYS)
end

local function ssh_key_add(line)
	line = trim((line or ""):gsub("[\r\n]+", " "))
	local t, k, cm = line:match("^(%S+)%s+([A-Za-z0-9+/=]+)%s*(.*)$")
	local okt = { ["ssh-ed25519"] = true, ["ssh-rsa"] = true, ["ecdsa-sha2-nistp256"] = true,
		["ecdsa-sha2-nistp384"] = true, ["ecdsa-sha2-nistp521"] = true }
	if not t or not okt[t] or #k < 60 then
		return { ok = false, error = "Paste a public key line: ssh-ed25519, ecdsa or ssh-rsa, as in ~/.ssh/id_ed25519.pub" }
	end
	if cm:find("[%c]") or #cm > 100 then return { ok = false, error = "Key comment is not valid" } end
	local keys = read_keys()
	for _, l in ipairs(keys) do if l:find(k, 1, true) then return { ok = false, error = "That key is already allowed" } end end
	keys[#keys + 1] = t .. " " .. k .. (cm ~= "" and (" " .. cm) or "")
	write_keys(keys)
	return { ok = true, message = "Key added; it can log in as root now" }
end

local function ssh_key_remove(i)
	local keys = read_keys()
	i = tonumber(i)
	if not i or not keys[i] then return { ok = false, error = "No such key" } end
	if #keys == 1 then return { ok = false, error = "This is the last key; add another before removing it, or SSH is locked" } end
	table.remove(keys, i)
	write_keys(keys)
	return { ok = true, message = "Key removed" }
end

local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local function base64(data)
	return ((data:gsub(".", function(x)
		local r, b = "", x:byte()
		for i = 8, 1, -1 do r = r .. (b % 2 ^ i - b % 2 ^ (i - 1) > 0 and "1" or "0") end
		return r
	end) .. "0000"):gsub("%d%d%d?%d?%d?%d?", function(x)
		if #x < 6 then return "" end
		local c = 0
		for i = 1, 6 do c = c + (x:sub(i, i) == "1" and 2 ^ (6 - i) or 0) end
		return B64:sub(c + 1, c + 1)
	end) .. ({ "", "==", "=" })[#data % 3 + 1])
end

-- The current password is checked by asking uhttpd itself (over loopback) whether the
-- credentials are accepted; this uhttpd does not pass the browser's Authorization header
-- to CGI.
local function credentials_ok(user, pw)
	local hdr = "Authorization: Basic " .. base64(user .. ":" .. pw)
	return os.execute("wget -q -O /dev/null --header " .. shq(hdr) ..
		" http://127.0.0.1/cgi-bin/manage?api=ping >/dev/null 2>&1") == 0
end

local function set_password(f)
	local cur, new, again = f.current or "", f.new or "", f.again or ""
	local auth = readfile(HTTPD_CONF) or ""
	local user = auth:match("/cgi%-bin/manage:([^:\n]+):")
	if not user then return { ok = false, error = "No password is configured in " .. HTTPD_CONF } end
	if new ~= again then return { ok = false, error = "The two new passwords differ" } end
	if #new < 10 or #new > 64 then return { ok = false, error = "Use 10 to 64 characters" } end
	if new:find("[%c:]") then return { ok = false, error = "The password cannot contain ':' or control characters" } end
	if not credentials_ok(user, cur) then return { ok = false, error = "The current password is wrong" } end
	-- salted MD5-crypt via mkhash (uhttpd -m uses an empty salt); the password goes in on
	-- stdin through a 0600 temp file, never on a command line
	local tmp = "/tmp/gramofon-pw." .. tostring(os.time())
	os.execute("umask 077; : > " .. tmp)
	local fh = io.open(tmp, "w"); fh:write(new, "\n"); fh:close()
	local newhash = cmd("/opt/gramofon/bin/mkhash < " .. tmp)
	os.remove(tmp)
	if not newhash:match("^%$1%$[^%$]+%$") then return { ok = false, error = "Could not hash the new password" } end
	fh = io.open(HTTPD_CONF .. ".new", "w"); fh:write("/cgi-bin/manage:", user, ":", newhash, "\n"); fh:close()
	os.execute("chmod 600 " .. HTTPD_CONF .. ".new && mv " .. HTTPD_CONF .. ".new " .. HTTPD_CONF)
	-- uhttpd reads httpd.conf only at start; restart it from a fully detached process,
	-- because uhttpd kills this CGI's children when the response ends
	os.execute("start-stop-daemon -S -b -x /opt/gramofon/bin/restart-httpd >/dev/null 2>&1")
	return { ok = true, message = "Password changed. Your browser will ask for the new one." }
end

local function post(f)
	local a = f.api
	if a == "network" then return apply_network(f)
	elseif a == "local" then return apply_local(f)
	elseif a == "confirm" then
		if not exists(PENDING) then return { ok = false, error = "Nothing is waiting for confirmation" } end
		os.execute("touch /tmp/gramofon-apply-confirmed")
		return { ok = true, message = "Settings kept" }
	elseif a == "rollback" then
		if not exists(PENDING) then return { ok = false, error = "Nothing to roll back" } end
		os.execute("touch /tmp/gramofon-apply-rollback")
		return { ok = true, message = "Rolling back" }
	elseif a == "airplay_name" then return set_airplay_name(f.name)
	elseif a == "airplay_restart" then
		os.execute("/etc/init.d/airplay restart >/dev/null 2>&1")
		return { ok = true, message = "AirPlay restarted" }
	elseif a == "airplay_stop" then
		os.execute("/etc/init.d/airplay stop >/dev/null 2>&1")
		return { ok = true, message = "AirPlay stopped" }
	elseif a == "tone" then
		-- AirPlay holds the sound card, so pause it around the tone (this drops any stream)
		local was = cmd("pidof shairport-sync") ~= ""
		if was then os.execute("/etc/init.d/airplay stop >/dev/null 2>&1") end
		local rc = os.execute("aplay -q -D plughw:0,0 /opt/airplay/share/tone.wav >/dev/null 2>&1")
		if was then os.execute("/etc/init.d/airplay start >/dev/null 2>&1") end
		if rc ~= 0 then return { ok = false, error = "aplay failed (exit " .. tostring(rc) .. ")" } end
		return { ok = true, message = "Played a 3 s 440 Hz tone at -30 dBFS" .. (was and "; AirPlay restarted" or "") }
	elseif a == "spotify_name" then
		local name = f.name
		if type(name) ~= "string" or not name:match("^[%w _%-]+$") or #name > 32 then
			return { ok = false, error = "Name must be 1 to 32 letters, digits, spaces, _ or -" }
		end
		local c = uci.cursor(); c:set("gramofon", "main", "settings"); c:set("gramofon", "main", "spotify_name", name); c:commit("gramofon")
		os.execute("/etc/init.d/spotify restart >/dev/null 2>&1")
		return { ok = true, message = "Spotify name set to " .. name .. "; restarted" }
	elseif a == "spotify_restart" then
		os.execute("/etc/init.d/spotify restart >/dev/null 2>&1")
		return { ok = true, message = "Spotify Connect restarted" }
	elseif a == "spotify_forget" then
		os.execute("/etc/init.d/spotify stop >/dev/null 2>&1; rm -f /etc/spotify/credentials.json; /etc/init.d/spotify start >/dev/null 2>&1")
		return { ok = true, message = "Spotify login forgotten; select the Gramofon again from the Spotify app to log in" }
	elseif a == "spotify_enable" then
		local on = f.on == "1"
		local c = uci.cursor(); c:set("gramofon", "main", "settings"); c:set("gramofon", "main", "spotify", on and "1" or "0"); c:commit("gramofon")
		os.execute(on and "/etc/init.d/spotify start >/dev/null 2>&1" or "/etc/init.d/spotify stop >/dev/null 2>&1")
		return { ok = true, message = on and "Spotify Connect on" or "Spotify Connect off" }
	elseif a == "output_level" then
		local n = tonumber(f.level)
		if not n or n < 0 or n > 15 or n % 1 ~= 0 then return { ok = false, error = "Level must be 0 to 15" } end
		os.execute("amixer -q cset numid=1 " .. n .. "," .. n .. " >/dev/null 2>&1")
		local c = uci.cursor(); c:set("gramofon", "main", "settings"); c:set("gramofon", "main", "output_level", tostring(n)); c:commit("gramofon")
		return { ok = true, message = "Output level " .. n .. " of 15 (kept after a restart)" }
	elseif a == "password" then return set_password(f)
	elseif a == "ssh_key_add" then return ssh_key_add(f.key)
	elseif a == "ssh_key_remove" then return ssh_key_remove(f.index)
	elseif a == "rescue_mode" then
		if f.mode ~= "auto" and f.mode ~= "on" then return { ok = false, error = "bad mode" } end
		local c = uci.cursor(); c:set("gramofon", "main", "settings"); c:set("gramofon", "main", "rescue_ap", f.mode); c:commit("gramofon")
		os.execute("touch /tmp/gramofon-rescue-now")
		return { ok = true, message = f.mode == "on" and "Rescue Wi-Fi stays on" or "Rescue Wi-Fi now runs only when there is no home connection" }
	elseif a == "leds" then return set_leds(f)
	elseif a == "ntp" then return set_ntp(f)
	elseif a == "ntp_sync" then return ntp_sync()
	elseif a == "wifi_reconnect" then
		os.execute("(wifi >/dev/null 2>&1) &")
		return { ok = true, message = "Wi-Fi restarting; the access point drops for about 10 s" }
	elseif a == "reboot" then
		os.execute("(sleep 2; reboot) >/dev/null 2>&1 &")
		return { ok = true, message = "Rebooting; back in about a minute" }
	end
	return { ok = false, error = "unknown action" }
end

-- main ----------------------------------------------------------------------------

local method = os.getenv("REQUEST_METHOD") or "GET"
local query = parse_form(os.getenv("QUERY_STRING") or "")

local function csrf_token()
	local t = trim(readfile(CSRF_FILE) or "")
	if #t < 32 then
		t = cmd("hexdump -n 16 -e '16/1 \"%02x\"' /dev/urandom")
		local fh = io.open(CSRF_FILE, "w"); fh:write(t); fh:close()
		os.execute("chmod 600 " .. CSRF_FILE)
	end
	return t
end

local function referer_ok()
	local ref, host = os.getenv("HTTP_REFERER") or "", os.getenv("HTTP_HOST") or ""
	if ref == "" then return true end
	local rhost = ref:match("^https?://([^/]+)")
	return rhost ~= nil and rhost == host
end

if method == "POST" then
	local len = tonumber(os.getenv("CONTENT_LENGTH") or "0") or 0
	if len > 8192 then reply({ ok = false, error = "request too large" }, "413 Request Entity Too Large"); return end
	local body = len > 0 and io.read(len) or ""
	local form = parse_form(body)
	local token = csrf_token()
	if not referer_ok() or form.csrf ~= token then
		reply({ ok = false, error = "request refused (CSRF check): reload the page and try again" }, "403 Forbidden"); return
	end
	local ok, res = pcall(post, form)
	if not ok then res = { ok = false, error = "internal error: " .. tostring(res) } end
	reply(res)
elseif query.api == "status" then
	reply(status())
elseif query.api == "ping" then
	reply({ ok = true })
elseif query.api == "scan" then
	reply(scan())
else
	local page = readfile("/opt/gramofon/www/manage.html") or "page missing"
	page = page:gsub("__CSRF_TOKEN__", csrf_token())
	respond("200 OK", "text/html; charset=utf-8", page)
end
