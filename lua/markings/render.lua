-- Extmark renderer for single-buffer Markdown viewing in Neovim 0.12+.
--
-- Key rendering invariants:
--   1. Code block headers and padding anchor on the code body lines (not the
--      opening/closing ``` fences), because nvim-treesitter's Markdown query
--      conceals fence lines via `conceal_lines`.
--   2. Wrapped tables keep `start_row` unconcealed by `conceal_lines` (hiding
--      its raw text inline and rendering the bottom border as `virt_text`, with
--      all preceding box lines in `virt_lines_above = true`), and conceal only
--      `start_row + 1 .. end_row` with `conceal_lines`. Keeping `conceal_lines`
--      strictly below the `virt_lines_above` anchor avoids Neovim 0.12's
--      upward-scroll `topfill` loop when scrolling back over tall tables.

local config = require("markings.config")
local table_wrap = require("markings.table_wrap")

local M = {}

local render_namespace = vim.api.nvim_create_namespace("markings_render")
local table_namespace = vim.api.nvim_create_namespace("markings_tables")

local HEADING_HIGHLIGHTS = {
	"MarkingsH1",
	"MarkingsH2",
	"MarkingsH3",
	"MarkingsH4",
	"MarkingsH5",
	"MarkingsH6",
}

local CALLOUT_STYLES = {
	NOTE = { icon = "󰋽 ", label = "Note", highlight = "MarkingsCalloutNote" },
	TIP = { icon = "󰌶 ", label = "Tip", highlight = "MarkingsCalloutTip" },
	IMPORTANT = { icon = "󰅾 ", label = "Important", highlight = "MarkingsCalloutImportant" },
	WARNING = { icon = "󰀪 ", label = "Warning", highlight = "MarkingsCalloutWarning" },
	CAUTION = { icon = "󰳦 ", label = "Caution", highlight = "MarkingsCalloutCaution" },
}

-- =============================================================================
-- Geometry & Icon Helpers
-- =============================================================================

---@param bufnr integer
---@return integer
local function resolve_text_width(bufnr)
	local window = vim.fn.bufwinid(bufnr)
	if window == -1 then
		return config.options.max_rule_width
	end
	local info = vim.fn.getwininfo(window)[1]
	if info and info.width and info.textoff then
		return math.max(32, info.width - info.textoff)
	end
	return math.max(32, vim.api.nvim_win_get_width(window) - 8)
end

---@param language string
---@return string
local function format_code_language_label(language)
	local display = (language ~= "" and language) or "text"
	local pad = string.rep(" ", config.options.code_padding)
	local ok, mini_icons = pcall(require, "mini.icons")
	if ok and language ~= "" then
		local icon_ok, icon = pcall(mini_icons.get, "filetype", language)
		if icon_ok and icon and icon ~= "" then
			return pad .. icon .. " " .. display
		end
	end
	return pad .. display
end

---@param text_width integer
---@param highlight_group string
---@return table[]
local function build_padded_band_line(text_width, highlight_group)
	return { { string.rep(" ", text_width), highlight_group } }
end

---@param bufnr integer
---@param row integer
---@param highlight_group string
---@param priority integer
local function highlight_full_line(bufnr, row, highlight_group, priority)
	vim.api.nvim_buf_set_extmark(bufnr, render_namespace, row, 0, {
		end_row = row + 1,
		end_col = 0,
		hl_group = highlight_group,
		hl_eol = true,
		priority = priority,
	})
end

-- =============================================================================
-- Element Renderers
-- =============================================================================

---@param bufnr integer
---@param headings MarkingsHeading[]
---@param rule_width integer
---@param text_width integer
local function render_headings(bufnr, headings, rule_width, text_width)
	local heading_icons = config.options.headings
	local prefixes = {
		[1] = { heading_icons.h1, "MarkingsH1Bar" },
		[2] = { heading_icons.h2, "MarkingsH2Bar" },
		[3] = { heading_icons.h3, "MarkingsH3" },
		[4] = { heading_icons.h4, "MarkingsH4" },
	}

	for _, heading in ipairs(headings) do
		local highlight_group = HEADING_HIGHLIGHTS[heading.level] or "MarkingsH6"
		local prefix = prefixes[heading.level]
		local prefix_chunks = (prefix and prefix[1] ~= "") and { prefix } or nil

		vim.api.nvim_buf_set_extmark(bufnr, render_namespace, heading.row, 0, {
			end_col = heading.marker_end,
			conceal = "",
			virt_text = prefix_chunks,
			virt_text_pos = prefix_chunks and "inline" or nil,
			priority = 120,
		})

		if heading.level == 1 then
			highlight_full_line(bufnr, heading.row, highlight_group, 10)
			vim.api.nvim_buf_set_extmark(bufnr, render_namespace, heading.row, 0, {
				virt_lines = { build_padded_band_line(text_width, "MarkingsH1") },
				virt_lines_above = true,
				priority = 110,
			})
			vim.api.nvim_buf_set_extmark(bufnr, render_namespace, heading.row, 0, {
				virt_lines = { { { string.rep("━", rule_width), "MarkingsH1Rule" } } },
				virt_lines_above = false,
				priority = 110,
			})
		elseif heading.level == 2 then
			highlight_full_line(bufnr, heading.row, highlight_group, 10)
			vim.api.nvim_buf_set_extmark(bufnr, render_namespace, heading.row, 0, {
				virt_lines = { { { string.rep("─", rule_width), "MarkingsRule" } } },
				virt_lines_above = false,
				priority = 110,
			})
		end
	end
end

---@param bufnr integer
---@param rules integer[]
---@param rule_width integer
local function render_horizontal_rules(bufnr, rules, rule_width)
	local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
	local rule_text = string.rep(config.options.rule_char, rule_width)
	for _, row in ipairs(rules) do
		vim.api.nvim_buf_set_extmark(bufnr, render_namespace, row, 0, {
			end_col = #(lines[row + 1] or ""),
			conceal = "",
			virt_text = { { rule_text, "MarkingsRule" } },
			virt_text_pos = "inline",
			priority = 120,
		})
	end
end

---@param bufnr integer
---@param code_blocks MarkingsCodeBlock[]
---@param text_width integer
local function render_code_blocks(bufnr, code_blocks, text_width)
	local line_count = vim.api.nvim_buf_line_count(bufnr)
	local left_pad = string.rep(" ", config.options.code_padding)

	for _, block in ipairs(code_blocks) do
		local body_start = block.start_row + 1
		local body_end = block.closed and (block.end_row - 1) or block.end_row

		if body_start <= body_end then
			vim.api.nvim_buf_set_extmark(bufnr, render_namespace, block.start_row, 0, {
				conceal_lines = "",
				priority = 120,
			})
			if block.closed and block.end_row > block.start_row and block.end_row < line_count then
				vim.api.nvim_buf_set_extmark(bufnr, render_namespace, block.end_row, 0, {
					conceal_lines = "",
					priority = 120,
				})
			end

			local label = format_code_language_label(block.language)
			local label_pad = math.max(0, text_width - vim.fn.strdisplaywidth(label))
			local header_line = {
				{ label, "MarkingsCodeLabel" },
				{ string.rep(" ", label_pad), "MarkingsCodeHeader" },
			}
			local surface_padding = build_padded_band_line(text_width, "MarkingsCodeSurface")

			vim.api.nvim_buf_set_extmark(bufnr, render_namespace, body_start, 0, {
				virt_lines = { header_line, surface_padding },
				virt_lines_above = true,
				priority = 115,
			})

			for row = body_start, body_end do
				highlight_full_line(bufnr, row, "MarkingsCodeSurface", 5)
				if #left_pad > 0 then
					vim.api.nvim_buf_set_extmark(bufnr, render_namespace, row, 0, {
						virt_text = { { left_pad, "MarkingsCodeSurface" } },
						virt_text_pos = "inline",
						priority = 110,
					})
				end
			end

			vim.api.nvim_buf_set_extmark(bufnr, render_namespace, body_end, 0, {
				virt_lines = { surface_padding },
				virt_lines_above = false,
				priority = 115,
			})
		end
	end
end

---@param bufnr integer
---@param quotes MarkingsQuote[]
local function render_quotes(bufnr, quotes)
	for _, quote in ipairs(quotes) do
		local callout = quote.callout_kind and CALLOUT_STYLES[quote.callout_kind] or nil
		local bar_highlight = callout and callout.highlight or "MarkingsQuoteBar"

		vim.api.nvim_buf_set_extmark(bufnr, render_namespace, quote.row, quote.marker_start, {
			end_col = quote.marker_end,
			conceal = "",
			virt_text = { { "▌ ", bar_highlight } },
			virt_text_pos = "inline",
			priority = 120,
		})

		if callout and quote.callout_end then
			vim.api.nvim_buf_set_extmark(bufnr, render_namespace, quote.row, quote.marker_end, {
				end_col = quote.callout_end,
				conceal = "",
				virt_text = { { callout.icon .. callout.label, callout.highlight } },
				virt_text_pos = "inline",
				priority = 125,
			})
		end
	end
end

---@param bufnr integer
---@param list_items MarkingsListItem[]
local function render_list_items(bufnr, list_items)
	local indent_pad = string.rep(" ", config.options.list_indent)
	local bullets = config.options.bullets
	local checkboxes = config.options.checkboxes

	for _, item in ipairs(list_items) do
		if #indent_pad > 0 then
			vim.api.nvim_buf_set_extmark(bufnr, render_namespace, item.row, 0, {
				virt_text = { { indent_pad, "Normal" } },
				virt_text_pos = "inline",
				priority = 115,
			})
		end

		if item.ordered then
			vim.api.nvim_buf_set_extmark(bufnr, render_namespace, item.row, item.marker_start, {
				end_col = item.marker_end,
				hl_group = "MarkingsListNumber",
				priority = 120,
			})
		else
			local symbol, highlight_group
			if item.checkbox == "checked" then
				symbol = checkboxes.checked
				highlight_group = "MarkingsCheckboxChecked"
			elseif item.checkbox == "unchecked" then
				symbol = checkboxes.unchecked
				highlight_group = "MarkingsCheckboxUnchecked"
			elseif item.indent >= 4 then
				symbol = bullets[3] or bullets[#bullets] or "▪ "
				highlight_group = "MarkingsBulletDeep"
			elseif item.indent >= 2 then
				symbol = bullets[2] or bullets[#bullets] or " "
				highlight_group = "MarkingsBulletAlt"
			else
				symbol = bullets[1] or " "
				highlight_group = "MarkingsBullet"
			end

			vim.api.nvim_buf_set_extmark(bufnr, render_namespace, item.row, item.marker_start, {
				end_col = item.marker_end,
				conceal = "",
				virt_text = { { symbol, highlight_group } },
				virt_text_pos = "inline",
				priority = 120,
			})
		end
	end
end

---@param bufnr integer
---@param images MarkingsImage[]
local function render_images(bufnr, images)
	local icon = config.options.image_icon
	if not icon or icon == "" then
		return
	end

	for _, image in ipairs(images) do
		if image.caption_start < image.caption_end then
			vim.api.nvim_buf_set_extmark(bufnr, render_namespace, image.row, image.prefix_start, {
				end_col = image.prefix_end,
				conceal = "",
				virt_text = { { icon .. " ", "MarkingsImageIcon" } },
				virt_text_pos = "inline",
				priority = 130,
			})
			vim.api.nvim_buf_set_extmark(bufnr, render_namespace, image.row, image.caption_start, {
				end_col = image.caption_end,
				hl_group = "MarkingsImageCaption",
				priority = 125,
			})
			vim.api.nvim_buf_set_extmark(bufnr, render_namespace, image.row, image.suffix_start, {
				end_col = image.suffix_end,
				conceal = "",
				virt_text = { { " " .. icon, "MarkingsImageIcon" } },
				virt_text_pos = "inline",
				priority = 130,
			})
		else
			vim.api.nvim_buf_set_extmark(bufnr, render_namespace, image.row, image.prefix_start, {
				end_col = image.suffix_end,
				conceal = "",
				virt_text = { { icon, "MarkingsImageIcon" } },
				virt_text_pos = "inline",
				priority = 130,
			})
		end
	end
end

---@param bufnr integer
---@param tables MarkingsTable[]
---@param max_table_width integer
---@param unfolded_rows table<integer, boolean>
---@param cursor_row integer|nil
---@param max_visible_lines integer|nil
---@param table_scroll_offsets table<integer, integer>
---@return integer|nil focus_table_line 1-based start line of a tall active table needing top focus
---@return integer|nil focus_topfill Number of `virt_lines_above` rows to reveal at `focus_table_line`
local function render_tables(
	bufnr,
	tables,
	max_table_width,
	unfolded_rows,
	cursor_row,
	max_visible_lines,
	table_scroll_offsets
)
	local focus_table_line = nil
	local focus_topfill = nil

	for _, table_block in ipairs(tables) do
		if not unfolded_rows[table_block.start_row] then
			local is_cursor_inside = cursor_row ~= nil
				and cursor_row >= table_block.start_row
				and cursor_row <= table_block.end_row
			local wrapped_lines, needs_top_focus, next_scroll =
				table_wrap.build_wrapped_table_lines(table_block, max_table_width, {
					active_row = is_cursor_inside and cursor_row or nil,
					max_visible_lines = is_cursor_inside and max_visible_lines or nil,
					scroll_offset = is_cursor_inside and table_scroll_offsets[table_block.start_row] or 1,
				})
			if is_cursor_inside then
				table_scroll_offsets[table_block.start_row] = next_scroll
			else
				table_scroll_offsets[table_block.start_row] = nil
			end
			if #wrapped_lines > 0 then
				local above_lines = {}
				for index = 1, #wrapped_lines - 1 do
					above_lines[index] = wrapped_lines[index]
				end
				local bottom_border = wrapped_lines[#wrapped_lines]
				local start_line = vim.api.nvim_buf_get_lines(
					bufnr,
					table_block.start_row,
					table_block.start_row + 1,
					false
				)[1] or ""

				if needs_top_focus then
					focus_table_line = table_block.start_row + 1
					focus_topfill = #above_lines
				end

				vim.api.nvim_buf_set_extmark(bufnr, table_namespace, table_block.start_row, 0, {
					end_col = #start_line,
					conceal = "",
					virt_text = bottom_border,
					virt_text_pos = "inline",
					virt_lines = #above_lines > 0 and above_lines or nil,
					virt_lines_above = true,
					priority = 130,
				})

				if table_block.end_row > table_block.start_row then
					vim.api.nvim_buf_set_extmark(bufnr, table_namespace, table_block.start_row + 1, 0, {
						end_row = table_block.end_row,
						conceal_lines = "",
						priority = 130,
					})
				end
			end
		end
	end
	return focus_table_line, focus_topfill
end

-- =============================================================================
-- Public API
-- =============================================================================

---@param bufnr integer
function M.clear_buffer(bufnr)
	if vim.api.nvim_buf_is_valid(bufnr) then
		vim.api.nvim_buf_clear_namespace(bufnr, render_namespace, 0, -1)
		vim.api.nvim_buf_clear_namespace(bufnr, table_namespace, 0, -1)
	end
end

---@param bufnr integer
---@param document MarkingsDocument
---@param options? { unfolded_rows?: table<integer, boolean>, cursor_row?: integer, table_scroll_offsets?: table<integer, integer> }
---@return integer|nil focus_table_line
---@return integer|nil focus_topfill
function M.render_tables_only(bufnr, document, options)
	if not vim.api.nvim_buf_is_valid(bufnr) then
		return nil
	end
	vim.api.nvim_buf_clear_namespace(bufnr, table_namespace, 0, -1)
	if vim.api.nvim_buf_line_count(bufnr) == 0 then
		return nil
	end

	local text_width = resolve_text_width(bufnr)
	local max_table_width = math.min(text_width - 1, config.options.max_table_width)
	local window = vim.fn.bufwinid(bufnr)
	local max_visible_lines = window ~= -1 and math.max(8, vim.api.nvim_win_get_height(window) - 2) or nil
	local unfolded_rows = options and options.unfolded_rows or {}
	local cursor_row = options and options.cursor_row or nil
	local table_scroll_offsets = options and options.table_scroll_offsets or {}

	return render_tables(
		bufnr,
		document.tables,
		max_table_width,
		unfolded_rows,
		cursor_row,
		max_visible_lines,
		table_scroll_offsets
	)
end

---@param bufnr integer
---@param document MarkingsDocument
---@param options? { unfolded_rows?: table<integer, boolean>, cursor_row?: integer, table_scroll_offsets?: table<integer, integer> }
---@return integer|nil focus_table_line
---@return integer|nil focus_topfill
function M.render_document(bufnr, document, options)
	if not vim.api.nvim_buf_is_valid(bufnr) then
		return nil
	end
	vim.api.nvim_buf_clear_namespace(bufnr, render_namespace, 0, -1)
	vim.api.nvim_buf_clear_namespace(bufnr, table_namespace, 0, -1)
	if vim.api.nvim_buf_line_count(bufnr) == 0 then
		return nil
	end

	local text_width = resolve_text_width(bufnr)
	local rule_width = math.min(text_width, config.options.max_rule_width)

	render_headings(bufnr, document.headings, rule_width, text_width)
	render_horizontal_rules(bufnr, document.rules, rule_width)
	render_code_blocks(bufnr, document.code_blocks, text_width)
	render_quotes(bufnr, document.quotes)
	render_list_items(bufnr, document.list_items)
	render_images(bufnr, document.images)
	return M.render_tables_only(bufnr, document, options)
end

return M
