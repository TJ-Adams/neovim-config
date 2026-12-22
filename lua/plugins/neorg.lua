local function get_current_year()
    return os.date "%Y"
end

local function get_current_week()
    local days_in_week = 7

    local current_year = get_current_year()
    local first_day_of_year = os.time({ year = tostring(current_year), month = 1, day = 1 })
    local days_missing_week1 = os.date("%w", first_day_of_year)
    local year_progress_in_days = os.date "%j" + days_missing_week1

    return math.ceil(year_progress_in_days / days_in_week)
end

local function get_current_month()
    return os.date "%m"
end

local function get_current_quarter()
    local months_in_quarter = 3

    local month = get_current_month()
    local current_quarter = math.ceil(month / months_in_quarter)
    return string.format("%02d", current_quarter)
end

-- Notes live in ~/projects/notes/personal or ~/projects/notes/work, never both
-- on one machine. Register whichever exists as the Neorg workspace so journal
-- commands open it no matter what the cwd is.
local notes_workspaces = {}
local notes_default
for _, name in ipairs({ "personal", "work" }) do
    local dir = vim.fn.expand("~/projects/notes/" .. name)
    if vim.fn.isdirectory(dir) == 1 then
        notes_workspaces[name] = dir
        notes_default = notes_default or name
    end
end

--- `edit` a path relative to the notes workspace (falls back to the cwd).
local function edit_note(path)
    local root = notes_workspaces[notes_default] or "."
    vim.cmd.edit(vim.fn.fnameescape(root .. "/" .. path))
end

-- Yank the text of the task on the cursor line: everything after the
-- `- ( )` (any list depth or task state), without the surrounding
-- whitespace -- handy for turning a task into a heading for notes on it.
-- It's done as a real yank of that span, so it honors a register prefix
-- (`"a<leader>ty`), yank append mode (`Y`) and the yank highlight.
local function yank_task_text()
    local line = vim.api.nvim_get_current_line()
    local first, last = line:match "^%s*[-~*]+%s+%(.%)%s*()%S.-()%s*$"
    if not first then
        vim.notify("Not a task", vim.log.levels.WARN)
        return
    end
    -- Read before `normal! v`, which resets it.
    local reg = vim.v.register
    local view = vim.fn.winsaveview()
    local row = vim.api.nvim_win_get_cursor(0)[1]
    vim.api.nvim_win_set_cursor(0, { row, first - 1 })
    vim.cmd "normal! v"
    vim.api.nvim_win_set_cursor(0, { row, last - 2 })
    vim.cmd('normal! "' .. reg .. "y")
    vim.fn.winrestview(view)
end

-- Journal keymaps that only open a note (or a calendar) work from anywhere.
vim.keymap.set("n", "<leader>njt", "<cmd>Neorg journal today<cr>")
vim.keymap.set("n", "<leader>njc", "<cmd>Neorg journal custom<cr>")
vim.keymap.set("n", "<leader>njf", "<cmd>Neorg journal tomorrow<cr>")
vim.keymap.set("n", "<leader>njy", "<cmd>Neorg journal yesterday<cr>")
vim.keymap.set("n", "<leader>njL", function()
    edit_note "journal/life.norg"
end)
-- vim.keymap.set("n", "<leader>njY", "<cmd>edit journal/2024/year.norg<cr>")
vim.keymap.set("n", "<leader>njY", function()
    edit_note("journal/" .. get_current_year() .. "/year.norg")
end)
-- vim.keymap.set("n", "<leader>njw", "<cmd>edit journal/2024/week.norg<cr>")
vim.keymap.set("n", "<leader>njw", function()
    edit_note("journal/" .. get_current_year() .. "/weeks/" .. "w" .. get_current_week() .. ".norg")
end)
-- vim.keymap.set("n", "<leader>njm", "<cmd>edit journal/2024/month.norg<cr>")
vim.keymap.set("n", "<leader>njm", function()
    edit_note("journal/" .. get_current_year() .. "/months/" .. "m" .. get_current_month() .. ".norg")
end)
-- vim.keymap.set("n", "<leader>njq", "<cmd>edit journal/2024/quarter.norg<cr>")
vim.keymap.set("n", "<leader>njq", function()
    edit_note("journal/" .. get_current_year() .. "/quarters/" .. "q" .. get_current_quarter() .. ".norg")
end)

-- Calendar. select_date() without a callback just shows it.
vim.keymap.set(
    "n",
    "<leader>nc",
    '<cmd>:lua require"neorg".modules.get_module("core.ui.calendar").select_date({})<cr>'
)

vim.api.nvim_create_user_command("TickTickAuth", function()
    require("core.ticktick").auth()
end, { desc = "Authorize TickTick for pulling tasks into the journal" })

-- Keymaps that change the note they're used in only exist in .norg buffers.
vim.api.nvim_create_autocmd("FileType", {
    pattern = "norg",
    callback = function(args)
        local function map(lhs, rhs, desc)
            vim.keymap.set("n", lhs, rhs, { buffer = args.buf, desc = desc })
        end

        map("<leader>njr", function()
            require("core.journal_tasks").pull()
        end, "Refresh TickTick tasks in this journal entry")

        -- Tasks
        map("<leader>tc", "<Plug>(neorg.qol.todo-items.todo.task-cancelled)")
        map("<leader>td", "<Plug>(neorg.qol.todo-items.todo.task-done)")
        map("<leader>th", "<Plug>(neorg.qol.todo-items.todo.task-on-hold)")
        map("<leader>tp", "<Plug>(neorg.qol.todo-items.todo.task-pending)")
        map("<leader>tu", "<Plug>(neorg.qol.todo-items.todo.task-undone)")
        map("<leader>ty", yank_task_text, "Yank task text")
    end,
})

return {
    "nvim-neorg/neorg",
    dependencies = { "nvim-neorg/tree-sitter-norg" },
    opts = {
        load = {
            ["core.defaults"] = {},
            ["core.concealer"] = {},
            ["core.keybinds"] = {},
            ["core.highlights"] = {
                config = {
                    highlights = {
                        -- Escaped characters (`\[`) take the color of the text around them,
                        -- rather than standing out in yellow (most visible in headings).
                        modifiers = { escape = "+@none" },
                    },
                },
            },
            ["core.dirman"] = {
                config = {
                    workspaces = notes_workspaces,
                    default_workspace = notes_default,
                },
            },
            ["core.journal"] = {
                config = {
                    workspace = notes_default,
                },
            },
        },
    },
    config = function(_, opts)
        require("neorg").setup(opts)

        -- core.journal applies the template to a new entry with `$read template | 1d | w`.
        -- That `1d` yanks into the unnamed register, which with clipboard=unnamedplus is
        -- the system clipboard. Wrap open_diary (used by today/tomorrow/yesterday/custom,
        -- including the calendar picker) so the clipboard and registers survive.
        -- The wrapper also hands the opened entry to core.journal_tasks.
        local function patch_journal()
            local journal = require("neorg.core").modules.get_module("core.journal")
            if not journal or journal._clipboard_safe then
                return
            end
            local open_diary = journal.open_diary
            journal.open_diary = function(...)
                local saved_clipboard = vim.o.clipboard
                local saved_regs = {}
                for _, r in ipairs({ '"', "1", "2", "3", "4", "5", "6", "7", "8", "9" }) do
                    saved_regs[r] = vim.fn.getreginfo(r)
                end
                vim.o.clipboard = ""
                local ok, err = pcall(open_diary, ...)
                for r, info in pairs(saved_regs) do
                    vim.fn.setreg(r, info)
                end
                vim.o.clipboard = saved_clipboard
                if not ok then
                    error(err, 0)
                end
                require("core.journal_tasks").on_open(vim.api.nvim_get_current_buf())
            end
            journal._clipboard_safe = true
        end

        patch_journal()
        vim.api.nvim_create_autocmd("User", { pattern = "NeorgStarted", callback = patch_journal })
    end,
}
