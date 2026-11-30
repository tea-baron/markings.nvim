-- Default highlight group definitions for markings.nvim.
-- All groups use `default = true` so user colorschemes can override any group
-- freely without racing plugin load order.

local M = {}

---@type table<string, vim.api.keyset.highlight>
local DEFAULT_HIGHLIGHTS = {
	-- Headings
	MarkingsH1 = { fg = "#C96D74", bg = "#21262c", bold = true },
	MarkingsH1Bar = { fg = "#C96D74", bg = "#21262c", bold = true },
	MarkingsH1Rule = { fg = "#70708f" },
	MarkingsH2 = { fg = "#f39660", bg = "#21262c", bold = true },
	MarkingsH2Bar = { fg = "#f39660", bg = "#21262c", bold = true },
	MarkingsH3 = { fg = "#e5c07b", bold = true },
	MarkingsH4 = { fg = "#61a670", bold = true },
	MarkingsH5 = { fg = "#7CAAD9", bold = true },
	MarkingsH6 = { fg = "#AF86D1", bold = true },

	-- Horizontal rules & fenced code block cards
	MarkingsRule = { fg = "#424a56" },
	MarkingsCodeSurface = { bg = "#21262c" },
	MarkingsCodeHeader = { fg = "#c6ccd7", bg = "#2c323a", italic = true },
	MarkingsCodeLabel = { fg = "#7f8490", bg = "#2c323a", italic = true },

	-- Wrapped tables & active-row cursor tracking
	MarkingsTableBorder = { fg = "#424a56" },
	MarkingsTableHeader = { fg = "#ececd5", bg = "#21262c", bold = true },
	MarkingsTableHeaderBorder = { fg = "#424a56", bg = "#21262c" },
	MarkingsTableCell = { fg = "#e3e2d9" },
	MarkingsTableBold = { fg = "#ececd5", bold = true },
	MarkingsTableItalic = { fg = "#e3e2d9", italic = true },
	MarkingsTableStrike = { fg = "#7f8490", strikethrough = true },
	MarkingsTableCode = { fg = "#e5c07b", bg = "#2c323a" },
	MarkingsTableLink = { fg = "#7CAAD9", underline = true },
	MarkingsTableActiveBar = { fg = "#e5c07b", bg = "#21262c", bold = true },
	MarkingsTableActiveBorder = { fg = "#424a56", bg = "#21262c" },
	MarkingsTableActiveCell = { fg = "#ececd5", bg = "#21262c" },
	MarkingsTableActiveBold = { fg = "#ececd5", bg = "#21262c", bold = true },
	MarkingsTableActiveItalic = { fg = "#ececd5", bg = "#21262c", italic = true },
	MarkingsTableActiveStrike = { fg = "#7f8490", bg = "#21262c", strikethrough = true },
	MarkingsTableActiveLink = { fg = "#7CAAD9", bg = "#21262c", underline = true },

	-- Quotes, callouts, lists, images, and task checkboxes
	MarkingsImageIcon = { fg = "#7CAAD9" },
	MarkingsImageCaption = { fg = "#AF86D1", italic = true },
	MarkingsQuoteBar = { fg = "#424a56" },
	MarkingsQuoteText = { fg = "#c6ccd7", italic = true },
	MarkingsBullet = { fg = "#C96D74" },
	MarkingsBulletAlt = { fg = "#f39660" },
	MarkingsBulletDeep = { fg = "#e5c07b" },
	MarkingsListNumber = { fg = "#f39660", bold = true },
	MarkingsCheckboxUnchecked = { fg = "#7f8490" },
	MarkingsCheckboxChecked = { fg = "#61a670" },
	MarkingsCalloutNote = { fg = "#7CAAD9", bold = true },
	MarkingsCalloutTip = { fg = "#61a670", bold = true },
	MarkingsCalloutImportant = { fg = "#AF86D1", bold = true },
	MarkingsCalloutWarning = { fg = "#e5c07b", bold = true },
	MarkingsCalloutCaution = { fg = "#C96D74", bold = true },
}

---Register default highlight groups without overwriting colorscheme overrides.
function M.apply_default_highlights()
	for group_name, attributes in pairs(DEFAULT_HIGHLIGHTS) do
		local definition = vim.tbl_extend("force", attributes, { default = true })
		vim.api.nvim_set_hl(0, group_name, definition)
	end
end

return M
