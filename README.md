# markings.nvim

Minimal, zero-dependency in-buffer Markdown renderer for Neovim 0.12+. Renders
headings, double horizontal rules, padded code cards, indented lists, callouts,
and per-cell wrapped Unicode box tables directly in Normal mode, and drops back
to clean raw Markdown in Insert and Visual modes.

## Screenshots

### Headings, Lists, and Padded Code Cards

![Headings, lists, and code card](assets/document.png)

### Code Blocks and Inline Styling

![Code blocks and inline styling](assets/code-blocks.png)

## Features

- **Mode-aware rendering:** Displays rendered Markdown in Normal mode and
  switches automatically to raw Markdown in Insert and Visual modes so editing
  and yanking stay exact.
- **Per-cell wrapped tables:** Wide GFM pipe tables word-wrap cleanly inside
  rounded Unicode boxes (`╭─┬─╮`) with column alignment, inline bold, italic,
  code, strikethrough, and links.
- **Live table navigation:** Tables stay rendered as you navigate in Normal
  mode with a `▌` active-row indicator, automatic separator-row skipping,
  sticky headers on tall tables, and `<CR>` to unfold or refold the table under
  the cursor.
- **Graduated heading hierarchy:** Full-to-thin accent bars (`█` -> `▌` -> `▎`
  -> `¶`) with subtle tinted bands and underlines for H1 and H2.
- **Padded code block cards:** Fenced code blocks render inside elevated cards
  with a muted language header bar (with optional `mini.icons` filetype icons)
  and consistent top, bottom, and left padding.
- **Polished prose primitives:** Double solid `═══` horizontal rules, indented
  ordered and unordered lists with medium Nerd Font bullets, GFM task
  checkboxes, and GitHub-style callouts (`[!NOTE]`, `[!TIP]`, `[!IMPORTANT]`,
  `[!WARNING]`, `[!CAUTION]`).
- **Zero dependencies:** Pure Lua parser and extmark renderer built on Neovim
  0.12's native `conceal_lines` and `virt_lines_above` APIs. Floating windows
  (such as LSP hover popups) are skipped automatically.

## Requirements

- Neovim **0.12+**
- A [Nerd Font](https://www.nerdfonts.com/) for the default bullet and checkbox
  glyphs (all glyphs are configurable)
- Optional: [`mini.icons`](https://github.com/echasnovski/mini.icons) for
  language icons in fenced code block headers

## Installation

### `vim.pack` (Neovim 0.12+)

```lua
vim.pack.add({
	"https://github.com/tea-baron/markings.nvim",
})

require("markings").setup()
```

### `lazy.nvim`

```lua
{
	"tea-baron/markings.nvim",
	ft = "markdown",
	opts = {},
}
```

### `vim-plug`

```vim
Plug 'tea-baron/markings.nvim'
```

Then call setup in your config:

```lua
require("markings").setup()
```

## Configuration

All options are optional. Below are the defaults (set any keymap to `false` to
disable it):

```lua
require("markings").setup({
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
})
```

## Default Keymaps

- `<leader>mt` — Toggle rendered Markdown vs. raw Markdown in the current buffer
- `<CR>` — Unfold or refold the rendered table under the cursor in Normal mode
  (buffer-local in Markdown buffers; falls through normally outside tables)

## Highlight Groups

All highlight groups are defined with `default = true` so your colorscheme can
override any of them cleanly:

- Headings: `MarkingsH1`, `MarkingsH1Bar`, `MarkingsH1Rule`, `MarkingsH2`,
  `MarkingsH2Bar`, `MarkingsH3`, `MarkingsH4`, `MarkingsH5`, `MarkingsH6`
- Rules and code cards: `MarkingsRule`, `MarkingsCodeSurface`,
  `MarkingsCodeHeader`, `MarkingsCodeLabel`
- Tables: `MarkingsTableBorder`, `MarkingsTableHeader`,
  `MarkingsTableHeaderBorder`, `MarkingsTableCell`, `MarkingsTableBold`,
  `MarkingsTableItalic`, `MarkingsTableStrike`, `MarkingsTableCode`,
  `MarkingsTableLink`, `MarkingsTableActiveBar`, `MarkingsTableActiveBorder`,
  `MarkingsTableActiveCell`, `MarkingsTableActiveBold`,
  `MarkingsTableActiveItalic`, `MarkingsTableActiveStrike`,
  `MarkingsTableActiveLink`
- Quotes, lists, images, and callouts: `MarkingsImageIcon`,
  `MarkingsImageCaption`, `MarkingsQuoteBar`, `MarkingsQuoteText`,
  `MarkingsBullet`, `MarkingsBulletAlt`, `MarkingsBulletDeep`,
  `MarkingsListNumber`, `MarkingsCheckboxUnchecked`, `MarkingsCheckboxChecked`,
  `MarkingsCalloutNote`, `MarkingsCalloutTip`, `MarkingsCalloutImportant`,
  `MarkingsCalloutWarning`, `MarkingsCalloutCaution`

## License

MIT
