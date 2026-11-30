-- Configuration defaults, type annotations, and option merging for markings.nvim.

---@class MarkingsHeadingsConfig
---@field h1 string Prefix glyph for level 1 headings
---@field h2 string Prefix glyph for level 2 headings
---@field h3 string Prefix glyph for level 3 headings
---@field h4 string Prefix glyph for level 4 headings

---@class MarkingsCheckboxesConfig
---@field unchecked string Glyph for unchecked GFM task items (`- [ ]`)
---@field checked string Glyph for checked GFM task items (`- [x]`)

---@class MarkingsKeymapsConfig
---@field toggle string|false Global keymap to toggle rendered vs. raw Markdown view
---@field toggle_table string|false Buffer-local Normal-mode keymap to unfold/refold adjacent table

---@class MarkingsConfig
---@field max_lines integer Skip buffers larger than this line count
---@field max_rule_width integer Maximum display width for horizontal rules and heading underlines
---@field max_table_width integer Maximum display width for wrapped tables
---@field list_indent integer Extra visual spaces prepended to ordered and unordered list items
---@field code_padding integer Left visual padding (in spaces) applied to fenced code block lines
---@field disable_snacks_scroll_on_tables boolean Set `vim.b.snacks_scroll = false` when tables are present
---@field rule_char string Character repeated for `---` horizontal breaks
---@field image_icon string Icon placed before and after Markdown image captions (empty string disables)
---@field headings MarkingsHeadingsConfig Heading prefix glyphs
---@field bullets string[] Bullet glyphs by nesting depth (level 1, level 2, level 3+)
---@field checkboxes MarkingsCheckboxesConfig Task list checkbox glyphs
---@field keymaps MarkingsKeymapsConfig Keymaps (set any entry to `false` to disable)

local M = {}

---@type MarkingsConfig
M.defaults = {
	max_lines = 15000,
	max_rule_width = 88,
	max_table_width = 96,
	list_indent = 2,
	code_padding = 2,
	disable_snacks_scroll_on_tables = true,
	rule_char = "═",
	image_icon = "󰋩",
	headings = {
		h1 = "█ ",
		h2 = "▌ ",
		h3 = "▎ ",
		h4 = "¶ ",
	},
	bullets = { " ", " ", "▪ " },
	checkboxes = {
		unchecked = "󰄱 ",
		checked = "󰱒 ",
	},
	keymaps = {
		toggle = "<leader>mt",
		toggle_table = "<CR>",
	},
}

---@type MarkingsConfig
M.options = vim.deepcopy(M.defaults)

---Merge user options into the active configuration.
---@param user_options? table
---@return MarkingsConfig
function M.apply_options(user_options)
	M.options = vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), user_options or {})
	return M.options
end

return M
