return {
    "nvim-lualine/lualine.nvim",
    opts = {
        options = {
            theme = "gruvbox",
        },
        sections = {
            lualine_a = {
                "mode",
                -- Shown while yank append mode (`Y`) is on. Gruvbox purple,
                -- which none of the mode colors use, so it stands out next to
                -- the mode whatever the mode is, and is hard to leave on by
                -- accident.
                {
                    color = { fg = "#282828", bg = "#d3869b", gui = "bold" },
                    function()
                        return require("core.yank_append").status()
                    end,
                    cond = function()
                        return require("core.yank_append").active()
                    end,
                },
            },
            lualine_c = {
                {
                    "filename",
                    path = 1,
                },
            },
        },
        inactive_sections = {
            lualine_c = {
                {
                    "filename",
                    path = 1,
                },
            },
        },
    },
}
