-- Proportional column-width solver, styled per-cell word wrapper, and
-- sticky-header viewport slicer for multi-line GFM Markdown tables.

local parse = require("markings.parse")

local M = {}

local MIN_COLUMN_WIDTH = 4

local ACTIVE_HIGHLIGHT_MAP = {
	MarkingsTableCell = "MarkingsTableActiveCell",
	MarkingsTableBold = "MarkingsTableActiveBold",
	MarkingsTableItalic = "MarkingsTableActiveItalic",
	MarkingsTableStrike = "MarkingsTableActiveStrike",
	MarkingsTableLink = "MarkingsTableActiveLink",
}

-- =============================================================================
-- Styled Text Measurement & Word Wrapping
-- =============================================================================

---@param runs MarkingsStyledRun[]
---@return integer
local function measure_runs_width(runs)
	local width = 0
	for _, run in ipairs(runs) do
		width = width + vim.fn.strdisplaywidth(run.text)
	end
	return width
end

---Hard-split a single long token that exceeds `max_width` along UTF-8 character
---boundaries so no cell ever overflows its vertical column border.
---@param text string
---@param highlight string
---@param max_width integer
---@return MarkingsStyledRun[][]
local function break_long_token(text, highlight, max_width)
	local lines = {}
	local total_chars = vim.fn.strchars(text)
	local start_char = 0

	while start_char < total_chars do
		local piece = ""
		local piece_width = 0
		local cursor = start_char
		while cursor < total_chars do
			local next_char = vim.fn.strcharpart(text, cursor, 1)
			local char_width = vim.fn.strdisplaywidth(next_char)
			if piece_width > 0 and (piece_width + char_width) > max_width then
				break
			end
			piece = piece .. next_char
			piece_width = piece_width + char_width
			cursor = cursor + 1
		end
		table.insert(lines, { { text = piece, highlight = highlight } })
		start_char = cursor
	end
	return lines
end

---Split styled runs into alternating word and whitespace tokens while keeping
---every token's original highlight group intact.
---@param runs MarkingsStyledRun[]
---@return { text: string, highlight: string, is_space: boolean }[]
local function tokenize_styled_runs(runs)
	local tokens = {}
	for _, run in ipairs(runs) do
		local index, length = 1, #run.text
		while index <= length do
			local ws = run.text:match("^%s+", index)
			if ws then
				table.insert(tokens, { text = " ", highlight = run.highlight, is_space = true })
				index = index + #ws
			else
				local word = run.text:match("^%S+", index)
				if word then
					table.insert(tokens, { text = word, highlight = run.highlight, is_space = false })
					index = index + #word
				else
					index = index + 1
				end
			end
		end
	end
	return tokens
end

---Wrap styled runs into visual lines of at most `max_width` display columns,
---preserving inline highlights across line breaks.
---@param runs MarkingsStyledRun[]
---@param max_width integer
---@return { chunks: table[], width: integer }[]
local function wrap_styled_runs(runs, max_width)
	local tokens = tokenize_styled_runs(runs)
	local wrapped_lines, current_chunks = {}, {}
	local current_width = 0
	local pending_space = nil

	local function flush_line()
		table.insert(wrapped_lines, { chunks = current_chunks, width = current_width })
		current_chunks = {}
		current_width = 0
		pending_space = nil
	end

	local function append_chunk(text, highlight)
		local last = current_chunks[#current_chunks]
		if last and last[2] == highlight then
			last[1] = last[1] .. text
		else
			table.insert(current_chunks, { text, highlight })
		end
	end

	for _, token in ipairs(tokens) do
		if token.is_space then
			if current_width > 0 then
				pending_space = token
			end
		else
			local token_width = vim.fn.strdisplaywidth(token.text)
			local space_width = pending_space and 1 or 0

			if current_width > 0 and (current_width + space_width + token_width) > max_width then
				flush_line()
			end

			if token_width > max_width then
				if current_width > 0 then
					flush_line()
				end
				local broken = break_long_token(token.text, token.highlight, max_width)
				for piece_index, piece_runs in ipairs(broken) do
					local piece = piece_runs[1]
					append_chunk(piece.text, piece.highlight)
					current_width = vim.fn.strdisplaywidth(piece.text)
					if piece_index < #broken then
						flush_line()
					end
				end
			else
				if pending_space and current_width > 0 then
					append_chunk(" ", pending_space.highlight)
					current_width = current_width + 1
				end
				append_chunk(token.text, token.highlight)
				current_width = current_width + token_width
			end
			pending_space = nil
		end
	end

	if current_width > 0 or #wrapped_lines == 0 then
		flush_line()
	end
	return wrapped_lines
end

-- =============================================================================
-- Proportional Column Width Solver
-- =============================================================================

---Compute per-column content widths that fit cleanly within `max_total_width`.
---Narrow columns keep their exact natural width so labels and statuses stay
---single-line; remaining width is distributed proportionally across wide columns.
---@param parsed_rows MarkingsStyledRun[][][]
---@param column_count integer
---@param max_total_width integer
---@return integer[]
local function solve_column_widths(parsed_rows, column_count, max_total_width)
	local natural = {}
	for column = 1, column_count do
		natural[column] = MIN_COLUMN_WIDTH
	end
	for _, row in ipairs(parsed_rows) do
		for column = 1, column_count do
			local width = measure_runs_width(row[column])
			if width > natural[column] then
				natural[column] = width
			end
		end
	end

	-- Each column adds `│ ` (2) + ` ` (1) = 3 chars, plus the final closing `│` (1).
	local budget = math.max(column_count * MIN_COLUMN_WIDTH, max_total_width - ((3 * column_count) + 1))

	local total_natural = 0
	for column = 1, column_count do
		total_natural = total_natural + natural[column]
	end
	if total_natural <= budget then
		return natural
	end

	local widths, locked = {}, {}
	local remaining_budget = budget
	local remaining_columns = column_count

	local changed = true
	while changed and remaining_columns > 0 do
		changed = false
		local fair_share = math.floor(remaining_budget / remaining_columns)
		for column = 1, column_count do
			if not locked[column] and natural[column] <= fair_share then
				widths[column] = natural[column]
				locked[column] = true
				remaining_budget = remaining_budget - natural[column]
				remaining_columns = remaining_columns - 1
				changed = true
			end
		end
	end

	if remaining_columns > 0 then
		local wide_natural_sum = 0
		local wide_columns = {}
		for column = 1, column_count do
			if not locked[column] then
				wide_natural_sum = wide_natural_sum + natural[column]
				table.insert(wide_columns, column)
			end
		end

		local assigned = 0
		for _, column in ipairs(wide_columns) do
			local share =
				math.max(MIN_COLUMN_WIDTH, math.floor((natural[column] / wide_natural_sum) * remaining_budget))
			widths[column] = share
			assigned = assigned + share
		end

		local leftover = remaining_budget - assigned
		local cursor = 1
		while leftover > 0 do
			local column = wide_columns[cursor]
			widths[column] = widths[column] + 1
			leftover = leftover - 1
			cursor = (cursor % #wide_columns) + 1
		end
		while leftover < 0 do
			local reduced = false
			for _, column in ipairs(wide_columns) do
				if widths[column] > MIN_COLUMN_WIDTH and leftover < 0 then
					widths[column] = widths[column] - 1
					leftover = leftover + 1
					reduced = true
				end
			end
			if not reduced then
				break
			end
		end
	end

	return widths
end

-- =============================================================================
-- Box Rendering & Sticky-Header Viewport Slicing
-- =============================================================================

---@param widths integer[]
---@param left_cap string
---@param mid_cap string
---@param right_cap string
---@param highlight string
---@param fill_char? string
---@return table[]
local function build_border_line(widths, left_cap, mid_cap, right_cap, highlight, fill_char)
	local dash = fill_char or "─"
	local segments = {}
	for _, width in ipairs(widths) do
		table.insert(segments, string.rep(dash, width + 2))
	end
	return { { left_cap .. table.concat(segments, mid_cap) .. right_cap, highlight } }
end

---@param target_line table[]
---@param chunks table[]
---@param content_width integer
---@param target_width integer
---@param alignment MarkingsAlignment
---@param pad_highlight string
---@param is_active boolean
local function append_aligned_cell(
	target_line,
	chunks,
	content_width,
	target_width,
	alignment,
	pad_highlight,
	is_active
)
	local slack = math.max(0, target_width - content_width)
	local left_pad = alignment == "right" and slack or (alignment == "center" and math.floor(slack / 2) or 0)
	local right_pad = slack - left_pad

	table.insert(target_line, { string.rep(" ", left_pad + 1), pad_highlight })
	for _, chunk in ipairs(chunks) do
		local highlight = is_active and (ACTIVE_HIGHLIGHT_MAP[chunk[2]] or chunk[2]) or chunk[2]
		table.insert(target_line, { chunk[1], highlight })
	end
	table.insert(target_line, { string.rep(" ", right_pad + 1), pad_highlight })
end

---@param wrapped_row { chunks: table[], width: integer }[][]
---@param widths integer[]
---@param alignments MarkingsAlignment[]
---@param border_highlight string
---@param pad_highlight string
---@param is_active boolean
---@return table[][]
local function render_wrapped_row(wrapped_row, widths, alignments, border_highlight, pad_highlight, is_active)
	local row_height = 1
	for column = 1, #widths do
		if #wrapped_row[column] > row_height then
			row_height = #wrapped_row[column]
		end
	end

	local left_border_char = is_active and "▌" or "│"
	local left_border_hl = is_active and "MarkingsTableActiveBar" or border_highlight

	local rendered_lines = {}
	for sub_line = 1, row_height do
		local line_chunks = { { left_border_char, left_border_hl } }
		for column = 1, #widths do
			local cell_line = wrapped_row[column][sub_line] or { chunks = {}, width = 0 }
			append_aligned_cell(
				line_chunks,
				cell_line.chunks,
				cell_line.width,
				widths[column],
				alignments[column],
				pad_highlight,
				is_active
			)
			table.insert(line_chunks, { "│", border_highlight })
		end
		table.insert(rendered_lines, line_chunks)
	end
	return rendered_lines
end

---Render a parsed GFM table into Neovim `virt_lines` chunks, word-wrapped per
---column to fit `max_total_width`. When `options.active_row` is inside a table
---taller than `options.max_visible_lines`, pins the header and slices the body
---using a sticky scroll offset so the active row stays cleanly on screen.
---@param table_block MarkingsTable
---@param max_total_width integer
---@param options? { active_row?: integer, max_visible_lines?: integer, scroll_offset?: integer }
---@return table[][] virtual_lines, boolean needs_top_focus, integer next_scroll_offset
function M.build_wrapped_table_lines(table_block, max_total_width, options)
	local column_count = #table_block.header
	if column_count == 0 then
		return {}, false, 1
	end

	local active_row = options and options.active_row or nil
	local max_visible_lines = options and options.max_visible_lines or nil
	local previous_scroll = options and options.scroll_offset or 1

	local parsed_rows = {}
	local header_runs = {}
	for column = 1, column_count do
		header_runs[column] = parse.parse_inline_runs(table_block.header[column], "MarkingsTableHeader")
	end
	table.insert(parsed_rows, header_runs)

	for _, row in ipairs(table_block.rows) do
		local row_runs = {}
		for column = 1, column_count do
			row_runs[column] = parse.parse_inline_runs(row[column], "MarkingsTableCell")
		end
		table.insert(parsed_rows, row_runs)
	end

	local widths = solve_column_widths(parsed_rows, column_count, max_total_width)

	local wrapped_header = {}
	for column = 1, column_count do
		wrapped_header[column] = wrap_styled_runs(parsed_rows[1][column], widths[column])
	end

	local wrapped_body = {}
	local has_multiline_body = false
	for row_index = 2, #parsed_rows do
		local wrapped_row = {}
		for column = 1, column_count do
			wrapped_row[column] = wrap_styled_runs(parsed_rows[row_index][column], widths[column])
			if #wrapped_row[column] > 1 then
				has_multiline_body = true
			end
		end
		table.insert(wrapped_body, wrapped_row)
	end

	local header_is_active = (active_row == table_block.start_row)
	local header_lines = {
		build_border_line(widths, "╭", "┬", "╮", "MarkingsTableBorder"),
	}
	for _, line_chunks in
		ipairs(
			render_wrapped_row(
				wrapped_header,
				widths,
				table_block.alignments,
				"MarkingsTableHeaderBorder",
				"MarkingsTableHeader",
				header_is_active
			)
		)
	do
		table.insert(header_lines, line_chunks)
	end

	local body_lines = {}
	local active_body_start, active_body_end = nil, nil
	local row_divider = build_border_line(widths, "├", "┼", "┤", "MarkingsTableBorder")

	for body_index, wrapped_row in ipairs(wrapped_body) do
		-- Buffer row for body row `body_index` skips `start_row` (header) and `start_row + 1` (separator).
		local buffer_row = table_block.start_row + 1 + body_index
		local is_active = (active_row == buffer_row)
		local row_start_idx = #body_lines + 1
		local border_hl = is_active and "MarkingsTableActiveBorder" or "MarkingsTableBorder"
		local cell_hl = is_active and "MarkingsTableActiveCell" or "MarkingsTableCell"

		for _, line_chunks in
			ipairs(render_wrapped_row(wrapped_row, widths, table_block.alignments, border_hl, cell_hl, is_active))
		do
			table.insert(body_lines, line_chunks)
		end

		if is_active then
			active_body_start = row_start_idx
			active_body_end = #body_lines
		end

		if has_multiline_body and body_index < #wrapped_body then
			table.insert(body_lines, row_divider)
		end
	end

	local slice_start = 1
	local slice_end = #body_lines
	local needs_top_focus = false

	if max_visible_lines and active_body_start and active_body_end then
		local chrome_lines = #header_lines + 2
		local body_budget = math.max(3, max_visible_lines - chrome_lines)
		if #body_lines > body_budget then
			local max_start = math.max(1, #body_lines - body_budget + 1)
			local current_start = math.max(1, math.min(previous_scroll, max_start))
			local current_end = math.min(#body_lines, current_start + body_budget - 1)

			if active_body_end > current_end then
				current_start = math.max(1, active_body_end - body_budget + 1)
			end
			if active_body_start < current_start then
				current_start = active_body_start
			end
			if current_start > active_body_start then
				current_start = active_body_start
			end

			slice_start = current_start
			slice_end = math.min(#body_lines, slice_start + body_budget - 1)
			needs_top_focus = (slice_start > 1)

			-- Avoid double horizontal dividers right against top/bottom scroll edges.
			if body_lines[slice_start] == row_divider and slice_start < slice_end then
				slice_start = slice_start + 1
			end
			if body_lines[slice_end] == row_divider and slice_end > slice_start then
				slice_end = slice_end - 1
			end
		end
	end

	local virtual_lines = {}
	for _, line_chunks in ipairs(header_lines) do
		table.insert(virtual_lines, line_chunks)
	end

	local divider_char = slice_start > 1 and "┈" or "─"
	table.insert(virtual_lines, build_border_line(widths, "├", "┼", "┤", "MarkingsTableBorder", divider_char))

	for index = slice_start, slice_end do
		table.insert(virtual_lines, body_lines[index])
	end

	local bottom_char = slice_end < #body_lines and "┈" or "─"
	table.insert(virtual_lines, build_border_line(widths, "╰", "┴", "╯", "MarkingsTableBorder", bottom_char))

	return virtual_lines, needs_top_focus, slice_start
end

return M
