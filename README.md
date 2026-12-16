<h1 align="center">kcrew.nvim</h1>

Talk to your Kiro Crew bots from Neovim, in the same
conversations as the app: what you type in one shows up in the other.

It talks to the gateway the Kiro Crew desktop app runs on this machine
(loopback only) and starts the app when a command needs it.

<img width="1460" height="923" alt="Screenshot 2026-12-13 at 16 44 36" src="https://github.com/user-attachments/assets/d0e58477-9ba3-4219-83c1-07e40abd58fc" />
<img width="1460" height="923" alt="Screenshot 2026-12-13 at 16 48 51" src="https://github.com/user-attachments/assets/cad275d7-677a-45be-bf38-34ddf396d07c" />
<img width="1460" height="923" alt="Screenshot 2026-12-13 at 16 49 00" src="https://github.com/user-attachments/assets/87cef34c-b958-458c-93a6-c5b706eed750" />

## Requirements

- Neovim >= 0.10 (tested on 0.12)
- The Kiro Crew app, and `kirocrew` in the `PATH`
- `curl`
- [snacks.nvim](https://github.com/folke/snacks.nvim) (pickers)
- [honcho.nvim](https://github.com/maxdlr/honcho.nvim) with its `focus` and `float` parts (menus, confirmations)
- Optional: [prs.nvim](https://github.com/maxdlr/prs.nvim) for `gb` / `K` on
  pull request links, `pngpaste` on macOS for image paste

## Installation

<details open>
<summary><code>vim.pack</code> (Neovim >= 0.12)</summary>

```lua
vim.pack.add({
  'https://github.com/folke/snacks.nvim',
  'https://github.com/maxdlr/honcho.nvim',
  'https://github.com/maxdlr/kcrew.nvim',
})
require('kcrew').setup()
```

</details>

<details>
<summary><a href="https://github.com/folke/lazy.nvim">lazy.nvim</a></summary>

```lua
{
  'maxdlr/kcrew.nvim',
  dependencies = { 'folke/snacks.nvim', 'maxdlr/honcho.nvim' },
  opts = {},
}
```

</details>

## Usage

```vim
:Kcrew               " general menu
:Kcrew chat [bot]    " open a bot's chat
:Kcrew bots          " bots picker, those waiting for you first
:Kcrew send file     " put the current file in the message box
```

```lua
vim.keymap.set('n', '<leader>kk', '<cmd>Kcrew<cr>', { desc = 'Kcrew' })
vim.keymap.set('x', '<leader>km', ':Kcrew send selection<cr>', { desc = 'Kcrew send selection' })
vim.keymap.set({ 'n', 'x' }, '<leader>kf', function() require('kcrew').send_file() end)
-- statusline: busy bots, approvals, questions; empty when calm
require('lualine').setup({ sections = { lualine_y = { require('kcrew').statusline } } })
```

In a chat, `<CR>` opens the menu of what is under the cursor, then of the chat.
Full reference: `:help kcrew`.

<details>
<summary><b>All features</b></summary>

No global keymaps are set. Default keys are buffer-local. `<CR> menu` means
the chat's `<CR>` menu; every menu action is also `<Plug>(kcrew-NAME)` and a
key of `chat.keys`.

**Commands**

| Feature                                       | Command                          |
| --------------------------------------------- | -------------------------------- |
| General menu                                  | `:Kcrew`                         |
| Connection, gateway version, live state       | `:Kcrew status`                  |
| Bots picker                                   | `:Kcrew bots`                    |
| Open a bot's chat                             | `:Kcrew chat [bot]`              |
| Conversations picker (not DMs)                | `:Kcrew chats`                   |
| Create a bot                                  | `:Kcrew new [name]`              |
| New conversation (`!`: choose agent, title)   | `:Kcrew newchat[!]`              |
| Reopen the last closed conversation           | `:Kcrew resume`                  |
| Open the message box                          | `:Kcrew input [bot]`             |
| Stop the running turn                         | `:Kcrew stop [bot]`              |
| Next / previous bot                           | `:Kcrew next` / `:Kcrew prev`    |
| Next bot waiting for you                      | `:Kcrew attention`               |
| Send selection, file or diagnostics           | `:Kcrew send {kind} [bot]`       |
| Read a bot's briefing, rules, goals, activity | `:Kcrew inspect {facet} [bot]`   |
| A bot's dashboard                             | `:Kcrew inspect dashboard [bot]` |
| Artifacts picker with preview                 | `:Kcrew artifacts [bot]`         |
| Credits spent (by day, model, agent...)       | `:Kcrew usage [days] [by]`       |
| Lessons / scheduled jobs (read-only)          | `:Kcrew lessons` / `:Kcrew crons` |
| Mute notifications                            | `:Kcrew mute {30m\|off}`         |
| Log file / diagnostics                        | `:Kcrew log` / `:checkhealth kcrew` |

**Chat buffer**

| Feature                                       | Where       | Default key  |
| --------------------------------------------- | ----------- | ------------ |
| Menu of what is under the cursor, then chat   |             | `<CR>`       |
| Write a message                               | `<CR> menu` | `i` `a` `o`  |
| Stop the turn                                 | `<CR> menu` | `<C-c>`      |
| Read again                                    |             | `R`          |
| Next / previous message                       |             | `]m` / `[m`  |
| Next / previous bot                           | `<CR> menu` | `]b` / `[b`  |
| Open the file under the cursor, beside the chat |           | `gf`         |
| Open the URL under the cursor, else the app   | `<CR> menu` | `go`         |
| Open / preview a pull request (prs.nvim)      | `<CR> menu` | `gb` / `K`   |
| Approve, refuse, always allow a tool call     | `<CR> menu` |              |
| Answer or dismiss a question                  | `<CR> menu` |              |
| Show a card, decline it, open it in the app   | `<CR> menu` |              |
| Pick an option of the last answer             | `<CR> menu` |              |
| Tool call details                             | `<CR> menu` |              |
| Copy a code block / the message, scratch buffer | `<CR> menu` |            |
| File references to the quickfix list          | `<CR> menu` |              |
| Load older messages                           | `<CR> menu` |              |
| Fork, search the history                      | `<CR> menu` |              |
| Rename, change the model, close (conversations) | `<CR> menu` |            |
| Dashboard, inspect, clean context (bots)      | `<CR> menu` |              |
| Close                                         |             | `q`          |

**Message box**

Floats over the bottom of its chat and grows with the text.

| Feature                                       | Default key                  |
| --------------------------------------------- | ---------------------------- |
| Send                                          | `<CR>` (Insert), `<C-CR>`, `<C-s>` |
| New line                                      | `<S-CR>`, `<M-CR>`           |
| Chat menu                                     | `<CR>` (Normal)              |
| Stop the turn                                 | `<C-c>`                      |
| Previous / next message you sent              | `<Up>` / `<Down>` (Normal)   |
| Scroll the chat by 8 lines                    | `<PageUp>` / `<PageDown>`    |
| Next / previous bot (chat and box together)   | `]b` / `[b` (Normal)         |
| Move to the window left, below, above, right  | `<C-h>` `<C-j>` `<C-k>` `<C-l>` |
| Complete `@file`                              | `@`, `<C-f>`                 |
| Paste an image from the clipboard             | `<C-v>` (Insert), `p` (Normal) |
| Close (the draft is kept)                     | `q`                          |

**Bots bar**

Under the message box, the other bots that wait for you (hidden when none does).

| Feature                                       | Default key                  |
| --------------------------------------------- | ---------------------------- |
| Enter the bar from the message box            | `<C-j>`                      |
| Next / previous bot                           | `<Tab>` `l` `<Right>` `w` `e` / `<S-Tab>` `h` `<Left>` `b` `ge` |
| Show that bot and write to it                 | `<CR>`                       |
| Bots picker                                   | `B`                          |
| Back to the message box                       | `<C-k>`, `q`, `<Esc>`        |

**Display**

| Feature                                                         |
| --------------------------------------------------------------- |
| Live answers over WebSocket, polling fallback                   |
| Markdown: aligned tables, highlighted code blocks               |
| Your messages on their own background, between two rules        |
| Tool calls as one-line pills                                    |
| Running strip: one line per worker of the chat (5 at most)      |
| Notifications on reply, approval, question; unread markers      |
| Dashboard, details and usage as centered floats                 |
| Menus and floats give back the window, cursor and mode          |
| Statusline component and `require('kcrew').title()`             |

**Safety**

| Feature                                                         |
| --------------------------------------------------------------- |
| Nothing is sent without you: `send` only fills the message box  |
| `send.deny` files (`.env`, keys...) are never sent              |
| Destructive commands ask before approval (`approval.confirm`)   |
| Cards are applied in the app only                               |

</details>

## Configuration

Defaults, see `:help kcrew-setup` for every option:

```lua
require('kcrew').setup({
  gateway = { port = 5476 },
  app = { autostart = true, start_timeout_ms = 30000 },
  default_bot = nil,
  chat = { markdown = true, max_messages = 40, keys = {} },
  input = { layout = 'float', max_height = 15, window_keys = true },
  notify = { reply = true, approval = true, question = true, mute = false },
  style = { icons = 'nerd' },
})
```
