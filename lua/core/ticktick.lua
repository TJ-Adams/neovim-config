-- Read-only client for the TickTick Open API (https://developer.ticktick.com).
--
-- Setup: register an app at https://developer.ticktick.com/manage with the
-- redirect URI below, then run :TickTickAuth. The client ID/secret and the
-- access token are kept in stdpath("data")/ticktick.json (mode 0600), outside
-- of this repo. TICKTICK_CLIENT_ID / TICKTICK_CLIENT_SECRET override the file.

local M = {}

local AUTH_URL = "https://ticktick.com/oauth/authorize"
local TOKEN_URL = "https://ticktick.com/oauth/token"
local API_URL = "https://api.ticktick.com/open/v1"
local SCOPE = "tasks:read"

M.redirect_uri = "http://localhost:8765/callback"
M.creds_path = vim.fn.stdpath "data" .. "/ticktick.json"

local function read_json(path)
    local fd = io.open(path, "r")
    if not fd then
        return nil
    end
    local text = fd:read "*a"
    fd:close()
    local ok, data = pcall(vim.json.decode, text)
    return ok and data or nil
end

local function write_secret_json(path, data)
    local fd = assert(io.open(path, "w"))
    fd:write(vim.json.encode(data))
    fd:close()
    vim.uv.fs_chmod(path, tonumber("600", 8))
end

local function urlencode(s)
    return (tostring(s):gsub("[^%w%-%._~]", function(c)
        return string.format("%%%02X", c:byte())
    end))
end

-- Secrets go to curl on stdin (-K -) so they never show up in `ps`.
local function curl_config(lines)
    return table.concat(lines, "\n") .. "\n"
end

local function quote(s)
    return '"' .. tostring(s):gsub("\\", "\\\\"):gsub('"', '\\"') .. '"'
end

-- A short reason for a failed curl call; error pages come back as HTML.
local function failure_message(res)
    local body = vim.trim(res.stdout or "")
    if body:match "^<" then
        body = body:match "<title>(.-)</title>" or ""
    end
    local err = vim.trim(res.stderr or ""):gsub("^curl: %(%d+%) ", "")
    return body ~= "" and body or err
end

function M.is_configured()
    local creds = read_json(M.creds_path)
    return creds ~= nil and creds.access_token ~= nil
end

local function get_token()
    local creds = read_json(M.creds_path)
    if not creds or not creds.access_token then
        return nil, "TickTick is not set up yet, run :TickTickAuth"
    end
    if creds.expires_at and os.time() >= creds.expires_at then
        return nil, "TickTick token expired, run :TickTickAuth again"
    end
    return creds.access_token
end

--- Runs the OAuth authorization-code flow. TickTick redirects to
--- `M.redirect_uri` with `?code=...`; nothing needs to listen there, the
--- browser's address bar is pasted back in.
function M.auth()
    local creds = read_json(M.creds_path) or {}
    local client_id = vim.env.TICKTICK_CLIENT_ID or creds.client_id
    if not client_id or client_id == "" then
        client_id = vim.trim(vim.fn.input "TickTick client ID: ")
    end
    local client_secret = vim.env.TICKTICK_CLIENT_SECRET or creds.client_secret
    if not client_secret or client_secret == "" then
        client_secret = vim.trim(vim.fn.inputsecret "TickTick client secret: ")
    end
    if client_id == "" or client_secret == "" then
        vim.notify("TickTick: client ID and secret are required", vim.log.levels.ERROR)
        return
    end

    -- Hex only: a number like 1.8e+15 would come back with "+" decoded as a space.
    local state = vim.fn.sha256(vim.uv.hrtime() .. ":" .. os.time()):sub(1, 32)
    local url = AUTH_URL
        .. "?client_id="
        .. urlencode(client_id)
        .. "&scope="
        .. urlencode(SCOPE)
        .. "&state="
        .. state
        .. "&redirect_uri="
        .. urlencode(M.redirect_uri)
        .. "&response_type=code"
    vim.ui.open(url)

    local pasted = vim.trim(vim.fn.input "Approve in the browser, then paste the URL it redirected to: ")
    if pasted == "" then
        return
    end
    local oauth_error = pasted:match "[?&]error=([^&#]+)"
    local description = pasted:match "[?&]error_description=([^&#]+)"
    if oauth_error then
        local msg = vim.uri_decode((description or oauth_error):gsub("+", " "))
        if msg:find "redirect_uri" then
            msg = msg
                .. "\nSet the app's OAuth redirect URL to "
                .. M.redirect_uri
                .. " at https://developer.ticktick.com/manage"
        end
        vim.notify("TickTick: authorization failed: " .. msg, vim.log.levels.ERROR)
        return
    end
    if pasted:match "^%a+://" and not pasted:match "[?&]code=" then
        vim.notify("TickTick: that URL has no ?code= in it; paste the one after approving", vim.log.levels.ERROR)
        return
    end
    local code = pasted:match "[?&]code=([^&#]+)" or pasted
    local returned_state = pasted:match "[?&]state=([^&#]+)"
    if returned_state and vim.uri_decode(returned_state) ~= state then
        vim.notify("TickTick: OAuth state mismatch, try again", vim.log.levels.ERROR)
        return
    end

    local res = vim.system({ "curl", "-sS", "--fail-with-body", "-K", "-", TOKEN_URL }, {
        text = true,
        stdin = curl_config({
            "user = " .. quote(client_id .. ":" .. client_secret),
            "data-urlencode = " .. quote("code=" .. code),
            "data-urlencode = " .. quote "grant_type=authorization_code",
            "data-urlencode = " .. quote("scope=" .. SCOPE),
            "data-urlencode = " .. quote("redirect_uri=" .. M.redirect_uri),
        }),
    }):wait()
    local ok, token = pcall(vim.json.decode, res.stdout or "")
    if res.code ~= 0 or not ok or type(token) ~= "table" or not token.access_token then
        vim.notify("TickTick: token request failed: " .. failure_message(res), vim.log.levels.ERROR)
        return
    end

    creds.client_id = client_id
    creds.client_secret = client_secret
    creds.access_token = token.access_token
    creds.expires_at = token.expires_in and (os.time() + token.expires_in) or nil
    write_secret_json(M.creds_path, creds)
    local days = token.expires_in and math.floor(token.expires_in / 86400)
    vim.notify("TickTick: authorized" .. (days and (" (token valid for " .. days .. " days)") or ""))
end

local function request(path, token, cb)
    vim.system({ "curl", "-sS", "--fail-with-body", "-K", "-", API_URL .. path }, {
        text = true,
        stdin = curl_config({ "header = " .. quote("Authorization: Bearer " .. token) }),
    }, function(res)
        if res.code ~= 0 then
            return cb(("%s: %s"):format(path, failure_message(res)))
        end
        local ok, data = pcall(vim.json.decode, res.stdout, { luanil = { object = true, array = true } })
        if not ok then
            return cb(path .. ": invalid JSON")
        end
        cb(nil, data)
    end)
end

local function by_sort_order(a, b)
    return (a.sortOrder or 0) < (b.sortOrder or 0)
end

--- Fetches every open list with its incomplete tasks, Inbox first.
--- Calls `cb(err, lists, warnings)` on the main loop, where each list is
--- `{ id, name, tasks }` and `warnings` names lists that failed to load.
function M.fetch(cb)
    cb = vim.schedule_wrap(cb)
    local token, err = get_token()
    if not token then
        return cb(err)
    end

    request("/project", token, function(perr, projects)
        if perr then
            return cb(perr)
        end
        table.sort(projects, by_sort_order)
        local lists = { { id = "inbox", name = "Inbox" } }
        for _, p in ipairs(projects) do
            if not p.closed and p.kind ~= "NOTE" then
                table.insert(lists, { id = p.id, name = p.name })
            end
        end

        local pending, warnings = #lists, {}
        for _, list in ipairs(lists) do
            request("/project/" .. list.id .. "/data", token, function(derr, data)
                if derr then
                    table.insert(warnings, list.name .. " (" .. derr .. ")")
                end
                list.tasks = data and data.tasks or {}
                table.sort(list.tasks, by_sort_order)
                pending = pending - 1
                if pending == 0 then
                    cb(nil, lists, warnings)
                end
            end)
        end
    end)
end

-- Days since 1970-01-01 for a proleptic Gregorian date (Howard Hinnant's algorithm).
local function days_from_civil(y, m, d)
    y = m <= 2 and y - 1 or y
    local era = math.floor(y / 400)
    local yoe = y - era * 400
    local doy = math.floor((153 * ((m + 9) % 12) + 2) / 5) + d - 1
    local doe = yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy
    return era * 146097 + doe - 719468
end

--- The task's due date as a local "YYYY-MM-DD", or nil if it has none.
--- TickTick sends e.g. "2026-12-03T06:00:00.000+0000".
function M.due_date(task)
    local stamp = task.dueDate or task.startDate
    if type(stamp) ~= "string" then
        return nil
    end
    local y, mo, d, h, mi, s, sign, oh, om =
        stamp:match "^(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)[%.%d]*([+-])(%d%d):?(%d%d)$"
    if not y then
        return nil
    end
    local offset = (tonumber(oh) * 3600 + tonumber(om) * 60) * (sign == "-" and -1 or 1)
    local epoch = days_from_civil(tonumber(y), tonumber(mo), tonumber(d)) * 86400
        + tonumber(h) * 3600
        + tonumber(mi) * 60
        + tonumber(s)
        - offset
    return os.date("%Y-%m-%d", epoch)
end

return M
