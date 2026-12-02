-- markings.nvim
-- Zero-dependency single-buffer Markdown renderer for Neovim 0.12+ with
-- proportional per-cell wrapped tables, padded code cards, and Normal-mode styling.

local config = require("markings.config")
local highlights = require("markings.highlights")
local parse = require("markings.parse")
local render = require("markings.render")

local M = {}

---@class MarkingsBufferState
---@field enabled boolean Whether Markdown rendering is enabled for this buffer
---@field document MarkingsDocument|nil Most recently parsed document structure
---@field unfolded_tables table<integer, boolean> Table `start_row`s explicitly revealed as raw Markdown
---@field table_scroll_offsets table<integer, integer> Sticky body slice start per tall table
---@field active_table_row integer|nil Active 0-based cursor row inside a rendered table
---@field last_cursor_row integer|nil Previous 0-based cursor row (for separator skipping)

---@type table<integer, MarkingsBufferState>
local buffer_states = {}

local scroll_key_namespace = vim.api.nvim_create_namespace("markings_viewport_scroll")
local last_input_was_viewport_scroll = false

local VIEWPORT_SCROLL_KEYS = {
	[vim.keycode("<ScrollWheelDown>")] = true,
	[vim.keycode("<ScrollWheelUp>")] = true,
	[vim.keycode("<ScrollWheelLeft>")] = true,
	[vim.keycode("<ScrollWheelRight>")] = true,
	[vim.keycode("<C-e>")] = true,
	[vim.keycode("<C-y>")] = true,
}

---@param key string
---@return boolean
local function is_viewport_scroll_key(key)
	if VIEWPORT_SCROLL_KEYS[key] then
		return true
	end
	-- Modified mouse scroll sequences (e.g. <S-ScrollWheelDown>) carry a
	-- 0x80-prefixed modifier before the 3-byte scroll key suffix.
	if #key >= 3 and key:byte(1) == 0x80 and VIEWPORT_SCROLL_KEYS[key:sub(-3)] then
		return true
	end
	return false
end

-- =============================================================================
-- Buffer & Window Helpers
-- =============================================================================

---@param bufnr integer
---@return MarkingsBufferState
local function get_buffer_state(bufnr)
	local state = buffer_states[bufnr]
	if not state then
		state = {
			enabled = true,
			document = nil,
			unfolded_tables = {},
			table_scroll_offsets = {},
			active_table_row = nil,
			last_cursor_row = nil,
		}
		buffer_states[bufnr] = state
	end
	return state
end

---@param bufnr integer
---@return boolean
local function is_renderable_markdown_buffer(bufnr)
	if not vim.api.nvim_buf_is_valid(bufnr) then
		return false
	end
	if vim.bo[bufnr].filetype ~= "markdown" or vim.bo[bufnr].buftype ~= "" then
		return false
	end
	if vim.api.nvim_buf_line_count(bufnr) > config.options.max_lines then
		return false
	end
	local window = vim.fn.bufwinid(bufnr)
	if window ~= -1 and vim.api.nvim_win_get_config(window).relative ~= "" then
		return false
	end
	return true
end

---@return boolean
local function is_normal_mode()
	return vim.api.nvim_get_mode().mode:sub(1, 1) == "n"
end

---@param bufnr integer
---@param rendered boolean
local function apply_window_options(bufnr, rendered)
	local window = vim.fn.bufwinid(bufnr)
	if window == -1 or vim.api.nvim_win_get_config(window).relative ~= "" then
		return
	end
	vim.wo[window].wrap = true
	vim.wo[window].linebreak = true
	vim.wo[window].smoothscroll = true
	vim.wo[window].conceallevel = rendered and 2 or 0
	vim.wo[window].concealcursor = rendered and "nc" or ""
end

-- =============================================================================
-- Table Cursor & Unfold Helpers
-- =============================================================================

---@param document MarkingsDocument|nil
---@param cursor_row integer
---@return MarkingsTable|nil
local function find_table_containing_row(document, cursor_row)
	if not document then
		return nil
	end
	for _, table_block in ipairs(document.tables) do
		if cursor_row >= table_block.start_row and cursor_row <= table_block.end_row then
			return table_block
		end
	end
	return nil
end

---@param document MarkingsDocument|nil
---@param cursor_row integer
---@return MarkingsTable|nil
local function find_adjacent_table(document, cursor_row)
	if not document then
		return nil
	end
	for _, table_block in ipairs(document.tables) do
		if
			(cursor_row >= table_block.start_row and cursor_row <= table_block.end_row)
			or cursor_row == (table_block.end_row + 1)
			or cursor_row == (table_block.start_row - 1)
		then
			return table_block
		end
	end
	return nil
end

---Keep only manually unfolded tables that the cursor is still inside.
---@param document MarkingsDocument|nil
---@param unfolded table<integer, boolean>
---@param cursor_row integer
---@return table<integer, boolean>, boolean changed
local function prune_left_unfolded_tables(document, unfolded, cursor_row)
	if next(unfolded) == nil then
		return unfolded, false
	end
	local kept = {}
	local changed = false
	for _, table_block in ipairs(document and document.tables or {}) do
		if unfolded[table_block.start_row] then
			if cursor_row >= table_block.start_row and cursor_row <= table_block.end_row then
				kept[table_block.start_row] = true
			else
				changed = true
			end
		end
	end
	for start_row in pairs(unfolded) do
		if not kept[start_row] then
			changed = true
		end
	end
	return kept, changed
end

---@param bufnr integer
---@param state MarkingsBufferState
---@param cursor_row integer
---@param tables_only? boolean
local function render_with_cursor_state(bufnr, state, cursor_row, tables_only)
	local is_current_buffer = vim.api.nvim_get_current_buf() == bufnr
	local prev_view = is_current_buffer and vim.fn.winsaveview() or nil
	local render_fn = tables_only and render.render_tables_only or render.render_document
	local focus_line, focus_topfill = render_fn(bufnr, state.document, {
		unfolded_rows = state.unfolded_tables,
		cursor_row = cursor_row,
		table_scroll_offsets = state.table_scroll_offsets,
	})
	if is_current_buffer and prev_view then
		if focus_line then
			local target_topfill = focus_topfill or 0
			if prev_view.topline ~= focus_line or prev_view.topfill ~= target_topfill then
				vim.fn.winrestview({ topline = focus_line, topfill = target_topfill })
			end
		elseif tables_only then
			vim.fn.winrestview({
				topline = prev_view.topline,
				topfill = prev_view.topfill,
				skipcol = prev_view.skipcol,
			})
		end
	end
end

-- =============================================================================
-- Render Pipeline
-- =============================================================================

---Parse and render `bufnr` according to its enabled flag and current Vim mode.
---@param bufnr? integer
function M.refresh_buffer(bufnr)
	bufnr = bufnr or vim.api.nvim_get_current_buf()
	if not is_renderable_markdown_buffer(bufnr) then
		return
	end

	local state = get_buffer_state(bufnr)
	local should_render = state.enabled and (vim.api.nvim_get_current_buf() ~= bufnr or is_normal_mode())
	apply_window_options(bufnr, should_render)

	if not should_render then
		state.unfolded_tables = {}
		state.table_scroll_offsets = {}
		state.active_table_row = nil
		if config.options.disable_snacks_scroll_on_tables then
			vim.b[bufnr].snacks_scroll = nil
		end
		render.clear_buffer(bufnr)
		return
	end

	local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
	state.document = parse.parse_document(lines)

	-- Disable snacks.scroll's animated WinScrolled loop on buffers containing
	-- concealed wrapped tables so it never fights cursor steps across `conceal_lines`.
	if config.options.disable_snacks_scroll_on_tables then
		if #state.document.tables > 0 then
			vim.b[bufnr].snacks_scroll = false
		else
			vim.b[bufnr].snacks_scroll = nil
		end
	end

	local cursor_row = vim.api.nvim_get_current_buf() == bufnr and (vim.api.nvim_win_get_cursor(0)[1] - 1) or -1
	state.unfolded_tables = prune_left_unfolded_tables(state.document, state.unfolded_tables, cursor_row)

	local inside_table = find_table_containing_row(state.document, cursor_row)
	state.active_table_row = (inside_table and not state.unfolded_tables[inside_table.start_row]) and cursor_row or nil
	state.last_cursor_row = cursor_row

	render_with_cursor_state(bufnr, state, cursor_row)
end

---@param bufnr integer
local function sync_cursor_table_state(bufnr)
	if last_input_was_viewport_scroll then
		return
	end
	local state = buffer_states[bufnr]
	if not state or not state.enabled or not state.document or not is_normal_mode() then
		return
	end

	local cursor_pos = vim.api.nvim_win_get_cursor(0)
	local cursor_row = cursor_pos[1] - 1
	local cursor_col = cursor_pos[2]
	local inside_table = find_table_containing_row(state.document, cursor_row)
	local is_in_rendered_table = inside_table ~= nil and not state.unfolded_tables[inside_table.start_row]

	-- Automatically hop over the invisible `|---|---|` separator row so every
	-- `j`/`k` step lands directly on a visible table row.
	if is_in_rendered_table and cursor_row == (inside_table.start_row + 1) then
		local moving_down = (state.last_cursor_row == nil) or (cursor_row > state.last_cursor_row)
		local target_row = moving_down and math.min(inside_table.end_row, inside_table.start_row + 2)
			or inside_table.start_row
		if target_row ~= cursor_row then
			state.last_cursor_row = target_row
			vim.api.nvim_win_set_cursor(0, { target_row + 1, 0 })
			cursor_row = target_row
			cursor_col = 0
		end
	end

	-- Pin the real terminal cursor to column 0 while on a concealed table row so
	-- horizontal motions don't make it wander across the top border.
	if is_in_rendered_table and cursor_col ~= 0 then
		vim.api.nvim_win_set_cursor(0, { cursor_row + 1, 0 })
	end

	state.last_cursor_row = cursor_row

	local next_unfolded, unfold_changed = prune_left_unfolded_tables(state.document, state.unfolded_tables, cursor_row)
	local next_active_row = (inside_table and not next_unfolded[inside_table.start_row]) and cursor_row or nil

	if unfold_changed or next_active_row ~= state.active_table_row then
		state.unfolded_tables = next_unfolded
		state.active_table_row = next_active_row
		render_with_cursor_state(bufnr, state, cursor_row, true)
	end
end

-- =============================================================================
-- Public Actions & Setup
-- =============================================================================

---Toggle Markdown rendering for the current buffer.
function M.toggle_buffer_render()
	local bufnr = vim.api.nvim_get_current_buf()
	if not is_renderable_markdown_buffer(bufnr) then
		return
	end
	local state = get_buffer_state(bufnr)
	state.enabled = not state.enabled
	state.unfolded_tables = {}
	state.table_scroll_offsets = {}
	state.active_table_row = nil
	M.refresh_buffer(bufnr)
	vim.notify("Markdown view: " .. (state.enabled and "rendered" or "raw"), vim.log.levels.INFO)
end

---Toggle the table under or directly adjacent to the cursor between wrapped box
---view and raw editable Markdown; falls back to the bound key when outside tables.
local function toggle_adjacent_table_or_fallback()
	local bufnr = vim.api.nvim_get_current_buf()
	local state = buffer_states[bufnr]
	if state and state.enabled and state.document and is_normal_mode() then
		local cursor_row = vim.api.nvim_win_get_cursor(0)[1] - 1
		local table_block = find_adjacent_table(state.document, cursor_row)
		if table_block then
			local was_unfolded = state.unfolded_tables[table_block.start_row] == true
			state.unfolded_tables[table_block.start_row] = not was_unfolded or nil
			state.active_table_row = was_unfolded and cursor_row or nil
			render_with_cursor_state(bufnr, state, cursor_row, true)
			if not was_unfolded and (cursor_row < table_block.start_row or cursor_row > table_block.end_row) then
				vim.api.nvim_win_set_cursor(0, { table_block.start_row + 1, 0 })
			end
			return
		end
	end
	local key = config.options.keymaps.toggle_table
	if type(key) == "string" and key ~= "" then
		vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(key, true, false, true), "n", false)
	end
end

---@param bufnr integer
local function attach_markdown_buffer(bufnr)
	if not is_renderable_markdown_buffer(bufnr) then
		return
	end
	local toggle_table_key = config.options.keymaps.toggle_table
	if type(toggle_table_key) == "string" and toggle_table_key ~= "" then
		vim.keymap.set("n", toggle_table_key, toggle_adjacent_table_or_fallback, {
			buffer = bufnr,
			silent = true,
			desc = "Toggle adjacent Markdown table raw/wrapped",
		})
	end
	M.refresh_buffer(bufnr)
end

---Configure and activate markings.nvim.
---@param user_options? table
function M.setup(user_options)
	local options = config.apply_options(user_options)
	highlights.apply_default_highlights()

	local augroup = vim.api.nvim_create_augroup("markings", { clear = true })

	-- Track mouse/trackpad wheel and viewport-only scroll keys so CursorMoved
	-- side effects from `scrolloff` never re-slice tables or snap `topline`.
	vim.on_key(function(key, typed)
		if typed ~= "" then
			last_input_was_viewport_scroll = is_viewport_scroll_key(typed)
		elseif is_viewport_scroll_key(key) then
			last_input_was_viewport_scroll = true
		end
	end, scroll_key_namespace)

	vim.api.nvim_create_autocmd("ColorScheme", {
		group = augroup,
		callback = highlights.apply_default_highlights,
	})

	vim.api.nvim_create_autocmd({ "FileType", "BufEnter" }, {
		group = augroup,
		callback = function(event)
			if vim.bo[event.buf].filetype == "markdown" then
				attach_markdown_buffer(event.buf)
			end
		end,
	})

	vim.api.nvim_create_autocmd("ModeChanged", {
		group = augroup,
		callback = function()
			local bufnr = vim.api.nvim_get_current_buf()
			if is_renderable_markdown_buffer(bufnr) then
				M.refresh_buffer(bufnr)
			end
		end,
	})

	vim.api.nvim_create_autocmd({ "TextChanged", "BufWritePost" }, {
		group = augroup,
		callback = function(event)
			if is_renderable_markdown_buffer(event.buf) and is_normal_mode() then
				M.refresh_buffer(event.buf)
			end
		end,
	})

	vim.api.nvim_create_autocmd("CursorMoved", {
		group = augroup,
		callback = function(event)
			if vim.bo[event.buf].filetype == "markdown" then
				sync_cursor_table_state(event.buf)
			end
		end,
	})

	vim.api.nvim_create_autocmd("WinResized", {
		group = augroup,
		callback = function()
			local bufnr = vim.api.nvim_get_current_buf()
			if is_renderable_markdown_buffer(bufnr) and is_normal_mode() then
				M.refresh_buffer(bufnr)
			end
		end,
	})

	vim.api.nvim_create_autocmd({ "BufDelete", "BufWipeout" }, {
		group = augroup,
		callback = function(event)
			buffer_states[event.buf] = nil
		end,
	})

	local toggle_key = options.keymaps.toggle
	if type(toggle_key) == "string" and toggle_key ~= "" then
		vim.keymap.set("n", toggle_key, M.toggle_buffer_render, {
			silent = true,
			desc = "Toggle Markdown view",
		})
	end
end

return M
