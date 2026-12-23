# orca.nvim

Ask your [Orca](https://github.com/stablyai/orca) agents about code without
leaving Neovim. Select some lines, type a question, and the file path, line
numbers, and excerpt go to an agent running in the same Orca workspace.

![Selecting a Rust function in Neovim, typing a question in the box under it, and the message the agent receives](assets/demo.gif)

## Requirements

- Neovim 0.10+
- Orca, with its `orca` CLI on your `PATH` (on macOS, the copy inside
  `/Applications/Orca.app` is used as a fallback)

## Install (lazy.nvim)

```lua
{ "kerry-berri/orca.nvim", opts = {} }
```

## Usage

| Key / command                 | What it does                                 |
| ----------------------------- | -------------------------------------------- |
| `<leader>oa`                  | ask about the current line or the selection  |
| `:OrcaAsk [question]`         | send the current line, with no prompt        |
| `:'<,'>OrcaAsk [question]`    | send a range, with no prompt                 |

`<leader>oa` opens a small input box right under the selected lines. Press Enter
to send, `<C-j>` for a new line, or Esc twice to cancel.

The agent gets a message like this:

```
File: src/auth.rs
Lines 10-12
Excerpt:
> fn unexpired(expiry: SystemTime) -> bool {
>     expiry > SystemTime::now()
> }
User comment: "what does this do?"
```

## Which agent gets it

The workspace comes from the file you are editing. If one agent is running
there, the message goes straight to it. If there are several, you pick one.

With a question, the message is sent right away. Without one, a terminal agent
gets the snippet pasted into its input but not submitted. A chat gets it as a
sent message, because the Orca CLI cannot leave a draft in a chat.

## Options

```lua
{
  key = "<leader>oa", -- false to disable
}
```
