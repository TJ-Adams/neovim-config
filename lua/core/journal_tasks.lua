-- Fills Neorg journal entries (journal/YYYY/MM/DD.norg) with tasks.
--
-- TickTick tasks due that day (plus overdue ones, when the entry is today's)
-- land under `* TickTick` -> `** <list name>`, which is a triage area. Pulling
-- only ever adds lines: a task is skipped if it was pulled into this entry
-- before (by TickTick id), so moving, rewording or deleting a pulled task
-- sticks, and hand-written tasks are never touched. Each entry tracks its own
-- ids, so a task still open in TickTick shows up again in the next day's.
--
-- Only entries in the personal notes journal (`M.journal_dir`) are touched.

local M = {}

M.state_path = vim.fn.stdpath "data" .. "/journal_tasks.json"
M.journal_dir = vim.fn.expand "~/projects/notes/personal/journal"

local KEEP_STATE_DAYS = 90

---------------------------------------------------------------------------
-- State: per entry date, which TickTick ids were pulled and when.
---------------------------------------------------------------------------

local function load_state()
    local fd = io.open(M.state_path, "r")
    if not fd then
        return {}
    end
    local text = fd:read "*a"
    fd:close()
    local ok, data = pcall(vim.json.decode, text)
    return ok and type(data) == "table" and data or {}
end

local function save_state(state)
    local cutoff = os.date("%Y-%m-%d", os.time() - KEEP_STATE_DAYS * 86400)
    for date in pairs(state) do
        if date < cutoff then
            state[date] = nil
        end
    end
    local fd = assert(io.open(M.state_path, "w"))
    fd:write(vim.json.encode(state))
    fd:close()
end

local function update_entry_state(date, fn)
    local state = load_state()
    state[date] = state[date] or {}
    fn(state[date])
    save_state(state)
end

---------------------------------------------------------------------------
-- Norg helpers
---------------------------------------------------------------------------

--- The "YYYY-MM-DD" of a buffer that is a `M.journal_dir` entry, else nil.
local function entry_date(buf)
    local name = vim.fs.normalize(vim.fn.resolve(vim.api.nvim_buf_get_name(buf)))
    local root = vim.fs.normalize(vim.fn.resolve(M.journal_dir))
    if name:sub(1, #root + 1) ~= root .. "/" then
        return nil
    end
    local y, m, d = name:sub(#root + 1):match "^/(%d%d%d%d)/(%d%d)/(%d%d)%.norg$"
    return y and (y .. "-" .. m .. "-" .. d) or nil
end

local function parse_heading(line)
    local stars, title = line:match "^%s*(%*+)%s+(.-)%s*$"
    if stars then
        return #stars, title
    end
end

local function parse_task(line)
    return line:match "^%s*%-+%s+%((.)%)%s+(.-)%s*$"
end

local function get_lines(buf)
    return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
end

--- Line number of the heading at `path` (titles from the top level down).
local function find_heading(lines, path)
    local stack = {}
    for i, line in ipairs(lines) do
        local level, title = parse_heading(line)
        if level then
            for l = level, 6 do
                stack[l] = nil
            end
            stack[level] = title
            if level == #path then
                local match = true
                for l = 1, level do
                    if stack[l] ~= path[l] then
                        match = false
                        break
                    end
                end
                if match then
                    return i
                end
            end
        end
    end
end

--- Last line of the heading at `idx`, including its subheadings.
local function section_end(lines, idx)
    local level = parse_heading(lines[idx])
    for i = idx + 1, #lines do
        local l = parse_heading(lines[i])
        if l and l <= level then
            return i - 1
        end
    end
    return #lines
end

--- Last line of the heading's own body, before any subheading.
local function body_end(lines, idx)
    for i = idx + 1, #lines do
        if parse_heading(lines[i]) then
            return i - 1
        end
    end
    return #lines
end

local function last_nonblank(lines, from, to)
    for i = to, from, -1 do
        if lines[i] and lines[i]:match "%S" then
            return i
        end
    end
    return from - 1
end

--- Returns the heading at `path`, creating it (and its parents) if missing.
--- A missing top-level heading goes before the `opts.before` heading if
--- there is one, else at the end of the file.
local function ensure_heading(buf, path, opts)
    local lines = get_lines(buf)
    local idx = find_heading(lines, path)
    if idx then
        return idx
    end

    local new = string.rep("*", #path) .. " " .. path[#path]
    local after
    if #path == 1 then
        local before = opts.before and find_heading(lines, { opts.before })
        if before then
            vim.api.nvim_buf_set_lines(buf, before - 1, before - 1, false, { new, "" })
            return before
        end
        after = last_nonblank(lines, 1, #lines)
    else
        local parent = ensure_heading(buf, vim.list_slice(path, 1, #path - 1), opts)
        lines = get_lines(buf)
        after = last_nonblank(lines, parent, section_end(lines, parent))
    end
    local insert = (after == 0 or parse_heading(lines[after])) and { new } or { "", new }
    vim.api.nvim_buf_set_lines(buf, after, after, false, insert)
    return after + #insert
end

--- Appends `new_lines` to the end of the body of the heading at `path`.
local function append_to_heading(buf, path, new_lines, opts)
    local idx = ensure_heading(buf, path, opts or {})
    local lines = get_lines(buf)
    local after = last_nonblank(lines, idx, body_end(lines, idx))
    vim.api.nvim_buf_set_lines(buf, after, after, false, new_lines)
end

-- Run `fn` editing `buf`, then save it if it had no unsaved changes before.
local function edit_and_save(buf, fn)
    local was_modified = vim.bo[buf].modified
    local changed = fn()
    if changed and not was_modified and vim.api.nvim_buf_get_name(buf) ~= "" then
        vim.api.nvim_buf_call(buf, function()
            vim.cmd "silent write"
        end)
    end
    return changed
end

---------------------------------------------------------------------------
-- TickTick
---------------------------------------------------------------------------

local TICKTICK_HEADING = "TickTick"

--- Merges TickTick tasks for the entry's date into `buf`.
function M.pull(buf)
    buf = buf or vim.api.nvim_get_current_buf()
    local date = entry_date(buf)
    if not date then
        vim.notify("Not a journal entry in " .. M.journal_dir, vim.log.levels.WARN)
        return
    end

    require("core.ticktick").fetch(function(err, lists, warnings)
        if err then
            vim.notify("TickTick: " .. err, vim.log.levels.ERROR)
            return
        end
        if not vim.api.nvim_buf_is_valid(buf) then
            return
        end
        local due_date = require("core.ticktick").due_date
        local today = os.date "%Y-%m-%d"
        local seen = {}
        for _, id in ipairs((load_state()[date] or {}).ticktick_ids or {}) do
            seen[id] = true
        end

        local added = 0
        edit_and_save(buf, function()
            for _, list in ipairs(lists) do
                local new = {}
                for _, task in ipairs(list.tasks) do
                    local due = due_date(task)
                    local wanted = task.status == 0 and due and (due == date or (date == today and due < date))
                    if wanted and not seen[task.id] then
                        seen[task.id] = true
                        local title = vim.trim((task.title or ""):gsub("%s+", " "))
                        if title ~= "" then
                            table.insert(new, "   - ( ) " .. title)
                        end
                    end
                end
                if #new > 0 then
                    append_to_heading(buf, { TICKTICK_HEADING, list.name }, new, { before = "Tasks" })
                    added = added + #new
                end
            end
            return added > 0
        end)

        update_entry_state(date, function(entry)
            entry.ticktick_ids = vim.tbl_keys(seen)
            entry.pulled_on = today
        end)

        local msg = ("TickTick: %s new task%s"):format(added == 0 and "no" or added, added == 1 and "" or "s")
        if #warnings > 0 then
            msg = msg .. "\nCouldn't load: " .. table.concat(warnings, ", ")
        end
        vim.notify(msg, #warnings > 0 and vim.log.levels.WARN or vim.log.levels.INFO)
    end)
end

---------------------------------------------------------------------------
-- Entry point
---------------------------------------------------------------------------

local warned_unconfigured = false

--- Called after Neorg opens a journal entry.
--- Pulls from TickTick when the entry is today's or a future one and hasn't
--- been pulled yet. A pull made ahead of time (via a future date) doesn't
--- count once the day comes, since it's out of date by then. Past entries
--- are left alone; <leader>njr still refreshes them on demand.
function M.on_open(buf)
    local date = entry_date(buf)
    local today = os.date "%Y-%m-%d"
    if not date or date < today then
        return
    end

    local entry = load_state()[date] or {}
    local stale = not entry.pulled_on or (date == today and entry.pulled_on < today)
    if not stale then
        return
    end
    if require("core.ticktick").is_configured() then
        M.pull(buf)
    elseif not warned_unconfigured then
        warned_unconfigured = true
        vim.notify("TickTick isn't set up; run :TickTickAuth to pull tasks into the journal", vim.log.levels.WARN)
    end
end

return M
