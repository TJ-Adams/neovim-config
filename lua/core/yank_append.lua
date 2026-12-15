-- Append mode: `Y` toggles a mode in which every yank, delete and change into
-- the default register *adds* to the clipboard instead of replacing it, so a
-- snippet can be gathered from several places in a file (or several files)
-- with plain `yiw`, `yy`, `dd`, `x`, ... before pasting it somewhere else.
-- Whatever is in the clipboard when the mode is switched on is the start of
-- the collection, so `yiw` first, then `Y`, then keep yanking.
--
-- The join follows the shape of what's being added, because that's what the
-- pieces are: words collected with `yiw yiw` are parts of one line and get a
-- space between them, while lines collected with `yy yy` are separate lines
-- and get a newline. A single linewise piece makes the whole register linewise
-- -- once one of the pieces is a whole line, the result can't sensibly paste as
-- part of an existing line. Every delete is a piece of its own, so `xxx` on
-- "foo" collects "f o o".
--
-- Only the default register is affected: `"ayiw` and `"_dd` work as usual.
-- Pasting over a selection (`vp`) adds the replaced text, like any delete.

local M = {}

local REG = "+"

-- The collection so far: { lines = string[], linewise = boolean }, or nil when
-- the mode is off. Kept here rather than read back from the clipboard, because
-- by the time TextYankPost fires the yank has already overwritten it.
local collection

local function is_linewise(regtype)
    -- Blockwise text is a set of lines too ("\22" is CTRL-V).
    return regtype:sub(1, 1) == "V" or regtype:sub(1, 1) == "\22"
end

-- Join `lines` onto `acc` (both lists of lines). Returns the joined lines and
-- whether the result is linewise.
local function join(acc, acc_linewise, lines, linewise)
    local acc_text = table.concat(acc, "\n")
    if acc_text == "" then
        return vim.deepcopy(lines), linewise
    end

    if linewise or acc_linewise then
        local ret = vim.deepcopy(acc)
        vim.list_extend(ret, lines)
        return ret, true
    end

    local text = table.concat(lines, "\n")
    -- Don't double up on whitespace that's already there -- `yiw` on a word
    -- followed by `yaw` on the next one shouldn't produce two spaces.
    local sep = (acc_text:match "%s$" or text:match "^%s") and "" or " "
    return vim.split(acc_text .. sep .. text, "\n"), false
end

local function on_yank()
    local event = vim.v.event
    -- An unprefixed yank/delete reports "", an explicit `"+` reports "+".
    -- Anything else went to a register of its own and is left alone.
    if not collection or (event.regname ~= "" and event.regname ~= REG) then
        return
    end
    local lines, linewise = join(collection.lines, collection.linewise, event.regcontents, is_linewise(event.regtype))
    collection = { lines = lines, linewise = linewise }
    vim.fn.setreg(REG, lines, linewise and "l" or "c")
end

local augroup = vim.api.nvim_create_augroup("yank_append", { clear = true })

function M.toggle()
    if collection then
        collection = nil
        vim.api.nvim_clear_autocmds({ group = augroup })
    else
        local regtype = vim.fn.getregtype(REG)
        local lines = vim.fn.getreg(REG, 1, true)
        -- A linewise register's text ends in a newline; getreg(..., true)
        -- already returns it as a list of whole lines without the trailing
        -- empty element.
        collection = { lines = lines, linewise = is_linewise(regtype) }
        vim.api.nvim_create_autocmd("TextYankPost", { group = augroup, callback = on_yank })
    end
    local ok, lualine = pcall(require, "lualine")
    if ok then
        lualine.refresh()
    else
        vim.cmd.redrawstatus()
    end
end

function M.active()
    return collection ~= nil
end

-- For the statusline: the indicator while the mode is on, "" otherwise.
function M.status()
    return collection and "YANK APPEND" or ""
end

return M
