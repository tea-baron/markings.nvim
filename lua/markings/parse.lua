-- Single-pass pure-Lua GFM Markdown block parser and inline run tokenizer.
-- Runs in O(N) time with zero external dependencies or subprocesses.

local M = {}

---@alias MarkingsAlignment "left" | "center" | "right"

---@class MarkingsStyledRun
---@field text string Visible text after stripping Markdown syntax delimiters
---@field highlight string Highlight group name

---@class MarkingsHeading
---@field row integer 0-based line index
---@field level integer Heading level (1..6)
---@field marker_end integer 0-based byte offset immediately after `# `

---@class MarkingsCodeBlock
---@field start_row integer 0-based opening fence row
---@field end_row integer 0-based closing fence row (or last buffer row if unclosed)
---@field language string Language identifier (empty string when untagged)
---@field closed boolean Whether a matching closing fence was found

---@class MarkingsTable
---@field start_row integer 0-based header row
---@field end_row integer 0-based last body row
---@field alignments MarkingsAlignment[] Per-column horizontal alignment
---@field header string[] Header cell raw text
---@field rows string[][] Body rows (each normalized to `#header` columns)

---@class MarkingsQuote
---@field row integer 0-based line index
---@field marker_start integer 0-based column of `>`
---@field marker_end integer 0-based exclusive end column of `> `
---@field callout_kind? string Optional GitHub callout (`NOTE`, `TIP`, `IMPORTANT`, `WARNING`, `CAUTION`)
---@field callout_end? integer 0-based exclusive end column of `[!KIND]`

---@class MarkingsListItem
---@field row integer 0-based line index
---@field indent integer Leading indentation width in spaces
---@field marker_start integer 0-based start column of bullet, checkbox, or number
---@field marker_end integer 0-based exclusive end column of marker
---@field ordered boolean True for numbered lists (`1. `, `2) `, ...)
---@field checkbox? "checked" | "unchecked" Present when item is a GFM task checkbox

---@class MarkingsImage
---@field row integer 0-based line index
---@field prefix_start integer 0-based start column of `![`
---@field prefix_end integer 0-based exclusive end column of `![`
---@field caption_start integer 0-based start column of caption text
---@field caption_end integer 0-based exclusive end column of caption text
---@field suffix_start integer 0-based start column of `](...)`
---@field suffix_end integer 0-based exclusive end column of `](...)`

---@class MarkingsDocument
---@field headings MarkingsHeading[]
---@field rules integer[] 0-based row indices of horizontal rules
---@field code_blocks MarkingsCodeBlock[]
---@field tables MarkingsTable[]
---@field quotes MarkingsQuote[]
---@field list_items MarkingsListItem[]
---@field images MarkingsImage[]

-- =============================================================================
-- Table Helpers
-- =============================================================================

---Split a GFM pipe-table row into trimmed cell strings, honoring escaped pipes
---(`\|`) and pipes inside inline backtick spans (`` `a | b` ``).
---@param line string
---@return string[]|nil
local function split_table_cells(line)
	if not line:find("|", 1, true) then
		return nil
	end

	local trimmed = vim.trim(line)
	if trimmed:sub(1, 1) == "|" then
		trimmed = trimmed:sub(2)
	end
	if trimmed:sub(-1) == "|" and trimmed:sub(-2, -2) ~= "\\" then
		trimmed = trimmed:sub(1, -2)
	end

	local cells, buffer = {}, {}
	local in_code = false
	local index, length = 1, #trimmed

	while index <= length do
		local char = trimmed:sub(index, index)
		if char == "\\" and not in_code and trimmed:sub(index + 1, index + 1) == "|" then
			table.insert(buffer, "|")
			index = index + 2
		elseif char == "`" then
			in_code = not in_code
			table.insert(buffer, char)
			index = index + 1
		elseif char == "|" and not in_code then
			table.insert(cells, vim.trim(table.concat(buffer)))
			buffer = {}
			index = index + 1
		else
			table.insert(buffer, char)
			index = index + 1
		end
	end
	table.insert(cells, vim.trim(table.concat(buffer)))
	return cells
end

---Parse a GFM table delimiter row (e.g., `| :--- | :---: | ---: |`).
---@param line string
---@return MarkingsAlignment[]|nil
local function parse_table_alignments(line)
	local cells = split_table_cells(line)
	if not cells or #cells == 0 then
		return nil
	end

	local alignments = {}
	for _, cell in ipairs(cells) do
		local left_colon, dashes, right_colon = cell:match("^(:?)(%-+)(:?)$")
		if not dashes then
			return nil
		end
		if left_colon == ":" and right_colon == ":" then
			table.insert(alignments, "center")
		elseif right_colon == ":" then
			table.insert(alignments, "right")
		else
			table.insert(alignments, "left")
		end
	end
	return alignments
end

---@param cells string[]
---@param column_count integer
---@return string[]
local function normalize_table_row(cells, column_count)
	local normalized = {}
	for column = 1, column_count do
		normalized[column] = cells[column] or ""
	end
	return normalized
end

-- =============================================================================
-- Block Helpers
-- =============================================================================

---@param line string
---@return boolean
local function is_horizontal_rule(line)
	local stripped = line:gsub("%s+", "")
	if #stripped < 3 then
		return false
	end
	return stripped:match("^%-+$") ~= nil or stripped:match("^%*+$") ~= nil or stripped:match("^_+$") ~= nil
end

---@param line string
---@return string|nil fence_char, integer|nil fence_length, string language
local function match_opening_fence(line)
	local ticks, info = line:match("^%s*(```+)%s*(.*)$")
	if ticks then
		return "`", #ticks, vim.trim(info):match("^(%S+)") or ""
	end
	local tildes, tilde_info = line:match("^%s*(~~~+)%s*(.*)$")
	if tildes then
		return "~", #tildes, vim.trim(tilde_info):match("^(%S+)") or ""
	end
	return nil, nil, ""
end

---@param line string
---@param fence_char string
---@param min_length integer
---@return boolean
local function is_closing_fence(line, fence_char, min_length)
	local pattern = fence_char == "`" and "^%s*(```+)%s*$" or "^%s*(~~~+)%s*$"
	local matched = line:match(pattern)
	return matched ~= nil and #matched >= min_length
end

-- =============================================================================
-- Public API: Block & Inline Parsers
-- =============================================================================

---Parse inline Markdown formatting inside a table cell into styled runs.
---Supports `` `code` ``, `**bold**`, `__bold__`, `*italic*`, `~~strike~~`, and `[label](url)`.
---@param text string
---@param base_highlight string
---@return MarkingsStyledRun[]
function M.parse_inline_runs(text, base_highlight)
	local runs, plain_buffer = {}, {}
	local index, length = 1, #text

	local function flush_plain()
		if #plain_buffer > 0 then
			table.insert(runs, { text = table.concat(plain_buffer), highlight = base_highlight })
			plain_buffer = {}
		end
	end

	while index <= length do
		local remaining = text:sub(index)

		local code_content, code_next = remaining:match("^`([^`]+)`()")
		if code_content then
			flush_plain()
			table.insert(runs, { text = code_content, highlight = "MarkingsTableCode" })
			index = index + code_next - 1
		elseif remaining:sub(1, 1) == "[" then
			local label, _, link_next = remaining:match("^%[([^%]]+)%]%(([^%)]+)%)()")
			if label then
				flush_plain()
				table.insert(runs, { text = label, highlight = "MarkingsTableLink" })
				index = index + link_next - 1
			else
				table.insert(plain_buffer, "[")
				index = index + 1
			end
		elseif remaining:sub(1, 2) == "**" or remaining:sub(1, 2) == "__" then
			local delimiter = remaining:sub(1, 2)
			local close_pos = remaining:find(delimiter, 3, true)
			if close_pos and close_pos > 3 then
				flush_plain()
				table.insert(runs, { text = remaining:sub(3, close_pos - 1), highlight = "MarkingsTableBold" })
				index = index + close_pos + 1
			else
				table.insert(plain_buffer, delimiter)
				index = index + 2
			end
		elseif remaining:sub(1, 2) == "~~" then
			local close_pos = remaining:find("~~", 3, true)
			if close_pos and close_pos > 3 then
				flush_plain()
				table.insert(runs, { text = remaining:sub(3, close_pos - 1), highlight = "MarkingsTableStrike" })
				index = index + close_pos + 1
			else
				table.insert(plain_buffer, "~~")
				index = index + 2
			end
		elseif remaining:sub(1, 1) == "*" and remaining:sub(2, 2) ~= " " then
			local close_pos = remaining:find("*", 2, true)
			if close_pos and close_pos > 2 and remaining:sub(close_pos - 1, close_pos - 1) ~= " " then
				flush_plain()
				table.insert(runs, { text = remaining:sub(2, close_pos - 1), highlight = "MarkingsTableItalic" })
				index = index + close_pos
			else
				table.insert(plain_buffer, "*")
				index = index + 1
			end
		else
			table.insert(plain_buffer, remaining:sub(1, 1))
			index = index + 1
		end
	end

	flush_plain()
	if #runs == 0 then
		return { { text = "", highlight = base_highlight } }
	end
	return runs
end

---Collect Markdown image links (`![caption](target)`) on a single line while
---skipping inline backtick code spans.
---@param line string
---@param row integer
---@param target MarkingsImage[]
local function collect_line_images(line, row, target)
	if not line:find("![", 1, true) then
		return
	end

	local length = #line
	local index = 1
	while index <= length do
		local current_char = line:sub(index, index)

		if current_char == "\\" and index < length then
			index = index + 2
		elseif current_char == "`" then
			local tick_end = index
			while tick_end <= length and line:sub(tick_end, tick_end) == "`" do
				tick_end = tick_end + 1
			end
			local tick_run = line:sub(index, tick_end - 1)
			local close_start, close_end = line:find(tick_run, tick_end, true)
			if close_start then
				index = close_end + 1
			else
				index = tick_end
			end
		elseif current_char == "!" and line:sub(index + 1, index + 1) == "[" then
			local scan = index + 2
			local close_bracket = nil
			while scan <= length do
				local scan_char = line:sub(scan, scan)
				if scan_char == "\\" and scan < length then
					scan = scan + 2
				elseif scan_char == "]" then
					close_bracket = scan
					break
				else
					scan = scan + 1
				end
			end

			if close_bracket and line:sub(close_bracket + 1, close_bracket + 1) == "(" then
				local paren_scan = close_bracket + 2
				local paren_depth = 1
				local close_paren = nil
				while paren_scan <= length do
					local paren_char = line:sub(paren_scan, paren_scan)
					if paren_char == "\\" and paren_scan < length then
						paren_scan = paren_scan + 2
					elseif paren_char == "(" then
						paren_depth = paren_depth + 1
						paren_scan = paren_scan + 1
					elseif paren_char == ")" then
						paren_depth = paren_depth - 1
						if paren_depth == 0 then
							close_paren = paren_scan
							break
						end
						paren_scan = paren_scan + 1
					else
						paren_scan = paren_scan + 1
					end
				end

				if close_paren then
					table.insert(target, {
						row = row,
						prefix_start = index - 1,
						prefix_end = index + 1,
						caption_start = index + 1,
						caption_end = close_bracket - 1,
						suffix_start = close_bracket - 1,
						suffix_end = close_paren,
					})
					index = close_paren + 1
				else
					index = index + 2
				end
			else
				index = index + 2
			end
		else
			index = index + 1
		end
	end
end

---Parse buffer lines into structured Markdown blocks for rendering.
---@param lines string[]
---@return MarkingsDocument
function M.parse_document(lines)
	local document = {
		headings = {},
		rules = {},
		code_blocks = {},
		tables = {},
		quotes = {},
		list_items = {},
		images = {},
	}

	local line_count = #lines
	local line_number = 1
	local active_callout = nil

	while line_number <= line_count do
		local line = lines[line_number]
		local row = line_number - 1

		-- 1. Fenced code block (skip inner lines so `#` / `|` inside code are never misparsed)
		local fence_char, fence_length, language = match_opening_fence(line)
		if fence_char and fence_length then
			active_callout = nil
			local end_line = line_number + 1
			local closed = false
			while end_line <= line_count do
				if is_closing_fence(lines[end_line], fence_char, fence_length) then
					closed = true
					break
				end
				end_line = end_line + 1
			end
			local final_end = closed and end_line or line_count
			table.insert(document.code_blocks, {
				start_row = row,
				end_row = final_end - 1,
				language = language,
				closed = closed,
			})
			line_number = final_end + 1

		-- 2. GFM pipe table (header row + delimiter row + 0..N body rows)
		elseif
			line_number < line_count
			and line:find("|", 1, true)
			and parse_table_alignments(lines[line_number + 1])
		then
			active_callout = nil
			local alignments = parse_table_alignments(lines[line_number + 1])
			local header_cells = split_table_cells(line) or {}
			local column_count = math.max(#alignments, #header_cells)
			while #alignments < column_count do
				table.insert(alignments, "left")
			end

			local body_rows = {}
			local scan = line_number + 2
			while scan <= line_count do
				local candidate = lines[scan]
				if vim.trim(candidate) == "" or not candidate:find("|", 1, true) then
					break
				end
				local cells = split_table_cells(candidate)
				if not cells then
					break
				end
				table.insert(body_rows, normalize_table_row(cells, column_count))
				scan = scan + 1
			end

			table.insert(document.tables, {
				start_row = row,
				end_row = scan - 2,
				alignments = alignments,
				header = normalize_table_row(header_cells, column_count),
				rows = body_rows,
			})
			line_number = scan

		-- 3. ATX Heading (`#` .. `######`)
		else
			local hashes, heading_text_start = line:match("^%s*(#+)%s+()")
			if hashes and #hashes <= 6 then
				active_callout = nil
				table.insert(document.headings, {
					row = row,
					level = #hashes,
					marker_end = heading_text_start - 1,
				})

			-- 4. Horizontal rule (`---`, `***`, `___`)
			elseif is_horizontal_rule(line) then
				active_callout = nil
				table.insert(document.rules, row)

			-- 5. Blockquote or GitHub callout (`> [!NOTE]`, `> quote`)
			elseif line:match("^%s*>") then
				local marker_start, marker_end = line:match("^%s*()>()%s?")
				local after_quote = line:sub(marker_end)
				local callout_kind, callout_end = after_quote:match("^%s*%[!(%u+)%]()%s*$")
				if callout_kind then
					active_callout = callout_kind
					table.insert(document.quotes, {
						row = row,
						marker_start = marker_start - 1,
						marker_end = marker_end - 1,
						callout_kind = callout_kind,
						callout_end = (marker_end - 1) + (callout_end - 1),
					})
				else
					table.insert(document.quotes, {
						row = row,
						marker_start = marker_start - 1,
						marker_end = marker_end - 1,
						callout_kind = active_callout,
					})
				end

			-- 6. Task checkboxes, unordered bullets, and ordered lists
			else
				active_callout = nil
				local leading, checkbox_start, check_char, checkbox_end =
					line:match("^(%s*)()[%-%*%+]%s+%[([ xX])%]%s+()")
				if checkbox_start then
					table.insert(document.list_items, {
						row = row,
						indent = #leading,
						marker_start = checkbox_start - 1,
						marker_end = checkbox_end - 1,
						ordered = false,
						checkbox = (check_char == "x" or check_char == "X") and "checked" or "unchecked",
					})
				else
					local bullet_leading, bullet_start, bullet_end = line:match("^(%s*)()[%-%*%+]%s+()")
					if bullet_start then
						table.insert(document.list_items, {
							row = row,
							indent = #bullet_leading,
							marker_start = bullet_start - 1,
							marker_end = bullet_end - 1,
							ordered = false,
						})
					else
						local ordered_leading, ordered_start, ordered_end = line:match("^(%s*)()%d+[%.%)]%s+()")
						if ordered_start then
							table.insert(document.list_items, {
								row = row,
								indent = #ordered_leading,
								marker_start = ordered_start - 1,
								marker_end = ordered_end - 1,
								ordered = true,
							})
						end
					end
				end
			end

			collect_line_images(line, row, document.images)
			line_number = line_number + 1
		end
	end

	return document
end

return M
