-- Local Code::Stats client. Counts only real user keypresses (mapping lhs chars
-- included), drops macros/auto-repeat/synthetic input, and sends pulses to
-- codestats.net in the same format as codestats.nvim.
local filetype_map = require("codestats.filetypes")

local VERSION = "0.1.0"
local LEVEL_FACTOR = 0.025
local USER_AGENT = "code-stats-local/" .. VERSION

local M = {
	config = {
		base_url = "https://codestats.net",
		send_on_exit = true,
		send_on_timer = true,
		timer_interval = 60000,
		curl_timeout = 5,
		repeat_window_ms = 50,
	},
	profile = {},
	pending = {},
}

local function calculate_level(xp)
	return math.floor(LEVEL_FACTOR * math.sqrt(xp))
end

local function filetype_to_language(ft)
	return filetype_map[ft] or ft
end

-- Keytrans turns raw typed keys into <Left>/<C-S>/<lt> tokens; each token or
-- UTF-8 character is one physical keypress.
local function count_typed_keys(typed)
	if not typed or typed == "" then
		return 0
	end
	local readable = vim.fn.keytrans(typed)
	local count = 0
	local i = 1
	local n = #readable
	while i <= n do
		if readable:sub(i, i) == "<" then
			local close = readable:find(">", i + 1, true)
			if close then
				i = close + 1
			else
				i = i + 1
			end
			count = count + 1
		else
			local b = readable:byte(i)
			if b < 0xC0 then
				i = i + 1
			elseif b < 0xE0 then
				i = i + 2
			elseif b < 0xF0 then
				i = i + 3
			else
				i = i + 4
			end
			count = count + 1
		end
	end
	return count
end

local function state_file_path()
	return M.config.state_file or (vim.fn.stdpath("state") .. "/codestats-pending.json")
end

local function save_pending()
	local ok, encoded = pcall(vim.json.encode, M.pending)
	if not ok or type(encoded) ~= "string" then
		return false
	end
	return (pcall(vim.fn.writefile, { encoded }, state_file_path()))
end

local function load_pending()
	local path = state_file_path()
	if vim.fn.filereadable(path) == 0 then
		return
	end
	local ok, lines = pcall(vim.fn.readfile, path)
	if not ok or type(lines) ~= "table" or #lines == 0 then
		return
	end
	local decoded_ok, data = pcall(vim.json.decode, table.concat(lines, "\n"))
	if not decoded_ok or type(data) ~= "table" then
		return
	end
	for language, xp in pairs(data) do
		if type(language) == "string" and type(xp) == "number" and xp > 0 then
			M.pending[language] = (M.pending[language] or 0) + xp
		end
	end
end

local function now_ms()
	return vim.uv.hrtime() / 1e6
end

local function add_xp(language, count)
	if not M.session or count <= 0 then
		return
	end
	M.pending[language] = (M.pending[language] or 0) + count
	M.session.keys = M.session.keys + count
	M.session.by_language[language] = (M.session.by_language[language] or 0) + count
end

local function remove_xp(language, count)
	if not M.session or count <= 0 then
		return
	end
	M.session.keys = math.max(0, M.session.keys - count)
	local by_language = (M.session.by_language[language] or 0) - count
	if by_language > 0 then
		M.session.by_language[language] = by_language
	else
		M.session.by_language[language] = nil
	end
	local pending = (M.pending[language] or 0) - count
	if pending > 0 then
		M.pending[language] = pending
	else
		M.pending[language] = nil
	end
end

-- Synthetic input (feedkeys/input/paste from scripts and plugins) is buffered
-- and dropped in on_key. Sync feedkeys('x') is caught by the depth counter;
-- async input is matched against the queued raw keys.
local synthetic_depth = 0
local synthetic_buffer = ""
local synthetic_at = 0
local SYNTHETIC_TTL_MS = 2000

local function queue_synthetic(keys)
	if type(keys) ~= "string" or keys == "" then
		return
	end
	if synthetic_buffer == "" then
		synthetic_at = now_ms()
	end
	synthetic_buffer = synthetic_buffer .. keys
end

local function take_synthetic(typed)
	if synthetic_depth > 0 then
		return true
	end
	if synthetic_buffer == "" or not typed or typed == "" then
		return false
	end
	if now_ms() - synthetic_at > SYNTHETIC_TTL_MS then
		synthetic_buffer = ""
		return false
	end
	if #typed <= #synthetic_buffer and synthetic_buffer:sub(1, #typed) == typed then
		synthetic_buffer = synthetic_buffer:sub(#typed + 1)
		synthetic_at = synthetic_buffer == "" and 0 or now_ms()
		return true
	end
	synthetic_buffer = ""
	return false
end

local function install_input_guards()
	if M._guards_installed then
		return
	end
	M._guards_installed = true

	local orig_feedkeys = vim.api.nvim_feedkeys
	vim.api.nvim_feedkeys = function(keys, mode, escape_ks)
		mode = mode or ""
		if mode:find("x", 1, true) then
			synthetic_depth = synthetic_depth + 1
			local results = table.pack(pcall(orig_feedkeys, keys, mode, escape_ks))
			synthetic_depth = synthetic_depth - 1
			if not results[1] then
				error(results[2])
			end
			return table.unpack(results, 2, results.n)
		end
		if type(keys) == "string" then
			queue_synthetic(keys)
		end
		return orig_feedkeys(keys, mode, escape_ks)
	end

	local orig_input = vim.api.nvim_input
	vim.api.nvim_input = function(keys)
		if type(keys) == "string" then
			local ok, converted = pcall(vim.api.nvim_replace_termcodes, keys, true, true, true)
			queue_synthetic(ok and converted or keys)
		end
		return orig_input(keys)
	end

	local orig_vim_feedkeys = vim.fn.feedkeys
	vim.fn.feedkeys = function(keys, mode)
		mode = mode or ""
		if type(keys) == "string" then
			if mode:find("x", 1, true) then
				synthetic_depth = synthetic_depth + 1
				local results = table.pack(pcall(orig_vim_feedkeys, keys, mode))
				synthetic_depth = synthetic_depth - 1
				if not results[1] then
					error(results[2])
				end
				return table.unpack(results, 2, results.n)
			end
			local ok, converted = pcall(vim.api.nvim_replace_termcodes, keys, true, true, true)
			queue_synthetic(ok and converted or keys)
		end
		return orig_vim_feedkeys(keys, mode)
	end

	local orig_paste = vim.api.nvim_paste
	vim.api.nvim_paste = function(...)
		synthetic_depth = synthetic_depth + 1
		local results = table.pack(pcall(orig_paste, ...))
		synthetic_depth = synthetic_depth - 1
		if not results[1] then
			error(results[2])
		end
		return table.unpack(results, 2, results.n)
	end
end

local function handle_typed_key(typed)
	if not typed or typed == "" then
		return
	end
	if vim.fn.reg_executing() ~= "" then
		M.last_typed = nil
		return
	end
	if take_synthetic(typed) then
		M.last_typed = nil
		return
	end
	local now = now_ms()
	if typed == M.last_typed and now - M.last_time <= M.config.repeat_window_ms then
		if M.last_counted then
			remove_xp(M.last_language, M.last_count)
			M.last_counted = false
			M.last_count = 0
		end
		M.last_time = now
		return
	end
	local count = count_typed_keys(typed)
	if count <= 0 then
		return
	end
	local language = filetype_to_language(vim.bo.filetype)
	add_xp(language, count)
	M.last_typed = typed
	M.last_time = now
	M.last_counted = true
	M.last_language = language
	M.last_count = count
end

local function subtract_pending(snapshot)
	for language, xp in pairs(snapshot) do
		local left = (M.pending[language] or 0) - xp
		if left > 0 then
			M.pending[language] = left
		else
			M.pending[language] = nil
		end
	end
end

local function api_headers()
	return {
		"-H",
		"Content-Type: application/json",
		"-H",
		"Accept: */*",
		"-H",
		"User-Agent: " .. USER_AGENT,
		"-H",
		"X-API-Token: " .. M.config.api_key,
	}
end

function M.send_xp(opts)
	opts = opts or {}
	if M.inflight then
		return false
	end
	local snapshot = {}
	local xps = {}
	for language, xp in pairs(M.pending) do
		if xp > 0 then
			snapshot[language] = xp
			xps[#xps + 1] = { language = language, xp = xp }
		end
	end
	if #xps == 0 then
		return false
	end
	local body = vim.json.encode({
		coded_at = os.date("%FT%T%z"),
		xps = xps,
	})
	local cmd = { "curl", "-fsS", "--max-time", tostring(M.config.curl_timeout), "-X", "POST" }
	for _, arg in ipairs(api_headers()) do
		cmd[#cmd + 1] = arg
	end
	cmd[#cmd + 1] = "--data-binary"
	cmd[#cmd + 1] = body
	cmd[#cmd + 1] = M.config.pulse_url

	M.inflight = true
	local function finish(ok)
		M.inflight = false
		if ok then
			subtract_pending(snapshot)
			save_pending()
			vim.schedule(function()
				vim.api.nvim_exec_autocmds("User", { pattern = "CodeStatsXpSent" })
			end)
			if not opts.sync then
				M.update_profile()
			end
		else
			save_pending()
		end
	end

	if opts.sync then
		local ok, result = pcall(function()
			return vim.system(cmd, { text = true }):wait((M.config.curl_timeout + 1) * 1000)
		end)
		finish(ok and result ~= nil and result.code == 0)
	else
		local ok = pcall(vim.system, cmd, { text = true }, function(result)
			vim.schedule(function()
				finish(result ~= nil and result.code == 0)
			end)
		end)
		if not ok then
			M.inflight = false
			return false
		end
	end
	return true
end

function M.update_profile()
	if not M.config.profile_url then
		return false
	end
	local cmd = { "curl", "-fsS", "--max-time", tostring(M.config.curl_timeout) }
	for _, arg in ipairs(api_headers()) do
		cmd[#cmd + 1] = arg
	end
	cmd[#cmd + 1] = M.config.profile_url
	local ok = pcall(vim.system, cmd, { text = true }, function(result)
		if not result or result.code ~= 0 or not result.stdout or result.stdout == "" then
			return
		end
		vim.schedule(function()
			local decoded_ok, json = pcall(vim.json.decode, result.stdout)
			if not decoded_ok or type(json) ~= "table" then
				return
			end
			if type(json.total_xp) ~= "number" or type(json.languages) ~= "table" then
				return
			end
			M.profile.user = json.user
			M.profile.total_xp = json.total_xp
			M.profile.new_xp = json.new_xp
			M.profile.languages = json.languages
			M.profile.level = calculate_level(json.total_xp)
			vim.api.nvim_exec_autocmds("User", { pattern = "CodeStatsProfileUpdated" })
		end)
	end)
	return ok
end

function M.setup(config)
	config = config or {}
	vim.validate({
		base_url = { config.base_url, "s", true },
		send_on_exit = { config.send_on_exit, "b", true },
		send_on_timer = { config.send_on_timer, "b", true },
		timer_interval = { config.timer_interval, "n", true },
		curl_timeout = { config.curl_timeout, "n", true },
		repeat_window_ms = { config.repeat_window_ms, "n", true },
		state_file = { config.state_file, "s", true },
		api_key = { config.api_key, "s" },
	})
	M.config = vim.tbl_deep_extend("force", {
		base_url = "https://codestats.net",
		send_on_exit = true,
		send_on_timer = true,
		timer_interval = 60000,
		curl_timeout = 5,
		repeat_window_ms = 50,
	}, config)
	if M.config.timer_interval < 1000 then
		M.config.timer_interval = 1000
	end
	local base = (M.config.base_url or "https://codestats.net"):gsub("/+$", "")
	if M.config.username and M.config.username ~= "" then
		M.config.profile_url = base .. "/api/users/" .. M.config.username
	else
		M.config.profile_url = nil
	end
	M.config.pulse_url = base .. "/api/my/pulses"

	if M.timer then
		pcall(function()
			M.timer:stop()
			M.timer:close()
		end)
		M.timer = nil
	end
	if M.on_key_ns then
		pcall(vim.on_key, nil, M.on_key_ns)
	end

	M.pending = {}
	M.profile = {}
	M.inflight = false
	M.last_typed = nil
	M.last_time = 0
	M.last_counted = false
	M.last_language = nil
	M.last_count = 0
	synthetic_depth = 0
	synthetic_buffer = ""
	synthetic_at = 0
	install_input_guards()
	load_pending()
	M.session = {
		keys = 0,
		by_language = {},
		started_at = os.time(),
	}

	M.on_key_ns = vim.api.nvim_create_namespace("codestats-on-key")
	vim.on_key(function(_, typed)
		handle_typed_key(typed)
	end, M.on_key_ns)

	local group = vim.api.nvim_create_augroup("codestats-local", { clear = true })
	vim.api.nvim_create_autocmd("VimLeavePre", {
		group = group,
		pattern = "*",
		callback = function()
			if M.config.send_on_exit == nil or M.config.send_on_exit then
				M.send_xp({ sync = true })
			end
			save_pending()
		end,
	})
	if M.config.send_on_timer == nil or M.config.send_on_timer then
		M.timer = vim.uv.new_timer()
		M.timer:start(
			M.config.timer_interval,
			M.config.timer_interval,
			vim.schedule_wrap(function()
				M.send_xp()
			end)
		)
	end

	pcall(vim.api.nvim_del_user_command, "CodeStatsXpSend")
	pcall(vim.api.nvim_del_user_command, "CodeStatsProfileUpdate")
	vim.api.nvim_create_user_command("CodeStatsXpSend", function()
		M.send_xp()
	end, { desc = "Explicitly send XP to Code::Stats" })
	vim.api.nvim_create_user_command("CodeStatsProfileUpdate", function()
		M.update_profile()
	end, { desc = "Explicitly pull profile data from Code::Stats" })

	if M.config.profile_url then
		M.update_profile()
	end
end

function M.get_session_stats()
	local session = M.session or { keys = 0, by_language = {}, started_at = os.time() }
	local pending = 0
	for _, xp in pairs(M.pending) do
		pending = pending + xp
	end
	return {
		keys = session.keys,
		xp = session.keys,
		started_at = session.started_at,
		duration = os.time() - session.started_at,
		by_language = vim.deepcopy(session.by_language),
		pending = pending,
	}
end

function M.session_summary()
	local stats = M.get_session_stats()
	local keys
	if stats.keys >= 1000000 then
		keys = string.format("%.1fM", stats.keys / 1000000)
	elseif stats.keys >= 1000 then
		keys = string.format("%.1fk", stats.keys / 1000)
	else
		keys = tostring(stats.keys)
	end
	local d = stats.duration
	local elapsed
	if d < 60 then
		elapsed = d .. "s"
	elseif d < 3600 then
		elapsed = math.floor(d / 60) .. "m"
	else
		elapsed = string.format("%dh%02dm", math.floor(d / 3600), math.floor((d % 3600) / 60))
	end
	return string.format("⌨ %s · %s", keys, elapsed)
end

local function get_xp(buf)
	if not buf then
		return M.profile.total_xp or 0
	end
	if type(M.profile.languages) ~= "table" then
		return 0
	end
	local filetype = vim.bo[buf].filetype
	local language = filetype_to_language(filetype)
	local xp = (M.profile.languages[filetype] and M.profile.languages[filetype].xps) or 0
	return xp + ((M.profile.languages[language] and M.profile.languages[language].xps) or 0)
end

local function get_level(buf)
	if not buf then
		return M.profile.level or 0
	end
	return calculate_level(get_xp(buf))
end

M.calculate_level = calculate_level
M.filetype_to_language = filetype_to_language
M.get_xp = get_xp
M.get_level = get_level

return M
