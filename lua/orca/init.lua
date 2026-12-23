local M = {}

local defaults = {
  key = "<leader>oa",
}

local MACOS_BIN = "/Applications/Orca.app/Contents/Resources/bin/orca"

local function orca_bin()
  for _, bin in ipairs({ "orca", MACOS_BIN }) do
    if vim.fn.executable(bin) == 1 then
      return bin
    end
  end
end

local function notify(message, level)
  vim.notify(message, level or vim.log.levels.INFO, { title = "orca.nvim" })
end

local function range_title(start_line, end_line)
  return start_line == end_line and ("Line " .. start_line) or ("Lines " .. start_line .. "-" .. end_line)
end

local function format_payload(filepath, worktree_path, start_line, end_line, lines, question)
  local path = vim.fn.fnamemodify(filepath, ":.")
  if worktree_path and worktree_path ~= "" then
    local prefix = worktree_path:gsub("/$", "") .. "/"
    path = vim.startswith(filepath, prefix) and filepath:sub(#prefix + 1) or filepath
  end

  local out = { "File: " .. path, range_title(start_line, end_line), "Excerpt:" }
  for _, line in ipairs(lines) do
    table.insert(out, "> " .. line)
  end
  if question ~= "" then
    table.insert(out, 'User comment: "' .. question .. '"')
  end
  return table.concat(out, "\n")
end

local function decode_list(res, field)
  if res.code ~= 0 then
    return {}
  end
  local ok, decoded = pcall(vim.json.decode, res.stdout or "", { luanil = { object = true, array = true } })
  return ok and type(decoded) == "table" and decoded.result and decoded.result[field] or {}
end

local function list_targets(bin, cwd, cb)
  local function list(kind, done)
    vim.system({ bin, kind, "list", "--worktree", "current", "--json" }, { cwd = cwd }, vim.schedule_wrap(done))
  end

  list("terminal", function(terminals)
    list("agent", function(agents)
      if terminals.code ~= 0 and agents.code ~= 0 then
        notify("Could not list Orca agents: " .. (agents.stderr or ""), vim.log.levels.ERROR)
        return
      end
      local targets = {}
      for _, t in ipairs(decode_list(terminals, "terminals")) do
        if t.verdict == "live" and t.agentIdentity and t.agentIdentity ~= "" then
          table.insert(targets, {
            kind = "terminal",
            id = t.handle,
            worktree_path = t.worktreePath,
            label = string.format("%s (%s)", t.agentIdentity, t.title or t.handle),
          })
        end
      end
      for _, a in ipairs(decode_list(agents, "agents")) do
        if a.kind == "chat" and a.orcaSessionId then
          table.insert(targets, {
            kind = "chat",
            id = a.orcaSessionId,
            label = string.format("%s chat (%s)", a.agent or "agent", a.title or a.orcaSessionId),
          })
        end
      end
      cb(targets)
    end)
  end)
end

local function send_to_target(bin, cwd, target, payload, question)
  local args
  if target.kind == "chat" then
    args = { bin, "agent", "send", "orca_session_id:" .. target.id, "--text", payload }
  elseif question ~= "" then
    args = { bin, "terminal", "send", "--terminal", target.id, "--text", payload, "--enter" }
  else
    args = { bin, "terminal", "send", "--terminal", target.id, "--text", "\27[200~" .. payload .. "\n\27[201~" }
  end

  vim.system(args, { cwd = cwd }, vim.schedule_wrap(function(res)
    if res.code ~= 0 then
      notify("Orca send failed: " .. (res.stderr or ""), vim.log.levels.ERROR)
      return
    end
    if target.kind == "chat" then
      notify("Sent to " .. target.label)
    else
      vim.system({ bin, "terminal", "switch", "--terminal", target.id }, { cwd = cwd })
    end
  end))
end

local ns = vim.api.nvim_create_namespace("orca.nvim")
local INPUT_HEIGHT = 3

--- Open an input box in the gap it makes under `end_line`. Calls `on_submit` with the text, or never when cancelled.
local function ask_inline(start_line, end_line, on_submit)
  local source_win = vim.api.nvim_get_current_win()
  local source_buf = vim.api.nvim_get_current_buf()
  local view = vim.fn.winsaveview()
  local box_height = INPUT_HEIGHT + 2

  vim.api.nvim_win_set_cursor(source_win, { end_line, 0 })
  local rows = vim.api.nvim_win_text_height(source_win, { start_row = end_line - 1, end_row = end_line - 1 }).all
  local overflow = vim.fn.winline() + rows - 1 + box_height - vim.api.nvim_win_get_height(source_win)

  local marks = {}
  for line = start_line, end_line do
    table.insert(marks, vim.api.nvim_buf_set_extmark(source_buf, ns, line - 1, 0, { line_hl_group = "Visual" }))
  end
  local gap = {}
  for _ = 1, box_height do
    table.insert(gap, { { "" } })
  end
  table.insert(marks, vim.api.nvim_buf_set_extmark(source_buf, ns, end_line - 1, 0, { virt_lines = gap }))
  if overflow > 0 then
    vim.cmd("normal! " .. overflow .. vim.keycode("<C-e>"))
  end

  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  local text_width = vim.api.nvim_win_get_width(source_win) - vim.fn.getwininfo(source_win)[1].textoff
  local win = vim.api.nvim_open_win(buf, true, {
    relative = "win",
    win = source_win,
    bufpos = { end_line - 1, 0 },
    row = rows,
    col = 0,
    width = math.max(20, math.min(72, text_width - 2)),
    height = INPUT_HEIGHT,
    style = "minimal",
    border = "rounded",
    title = " " .. range_title(start_line, end_line) .. " ",
    footer = " Enter: send   Esc Esc: cancel ",
    footer_pos = "right",
  })
  vim.wo[win].wrap = true
  vim.wo[win].linebreak = true

  local function text()
    return vim.trim(table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n"))
  end

  local function show_placeholder()
    vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
    if vim.api.nvim_buf_line_count(buf) == 1 and vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] == "" then
      vim.api.nvim_buf_set_extmark(buf, ns, 0, 0, {
        virt_text = { { "Ask about this code (empty sends just the code)", "Comment" } },
        virt_text_pos = "overlay",
      })
    end
  end

  local closed = false
  local function close()
    if closed then
      return
    end
    closed = true
    vim.cmd("stopinsert")
    if vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
    if vim.api.nvim_buf_is_valid(source_buf) then
      for _, mark in ipairs(marks) do
        vim.api.nvim_buf_del_extmark(source_buf, ns, mark)
      end
    end
    if vim.api.nvim_win_is_valid(source_win) and vim.api.nvim_win_get_buf(source_win) == source_buf then
      vim.api.nvim_win_call(source_win, function()
        vim.fn.winrestview(view)
      end)
    end
  end

  vim.keymap.set({ "i", "n" }, "<CR>", function()
    local question = text()
    close()
    on_submit(question)
  end, { buffer = buf, desc = "Send to the Orca agent" })
  vim.keymap.set("n", "<Esc>", close, { buffer = buf, desc = "Cancel" })
  vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, { buffer = buf, callback = show_placeholder })
  vim.api.nvim_create_autocmd("WinLeave", { buffer = buf, callback = vim.schedule_wrap(close) })

  show_placeholder()
  vim.cmd("startinsert")
end

--- Send lines of the current buffer to an agent in the file's Orca workspace.
--- Opens an input box under the lines when `question` is nil.
function M.ask(start_line, end_line, question)
  local bin = orca_bin()
  if not bin then
    notify("Orca CLI not found", vim.log.levels.ERROR)
    return
  end
  local filepath = vim.api.nvim_buf_get_name(0)
  if filepath == "" then
    notify("Buffer has no file path", vim.log.levels.WARN)
    return
  end
  local lines = vim.api.nvim_buf_get_lines(0, start_line - 1, end_line, false)
  local cwd = vim.fn.fnamemodify(filepath, ":h")

  local function send(input)
    local text = vim.trim(input)
    list_targets(bin, cwd, function(targets)
      local function dispatch(target)
        if target then
          local payload = format_payload(filepath, target.worktree_path, start_line, end_line, lines, text)
          send_to_target(bin, cwd, target, payload, text)
        end
      end
      if #targets == 0 then
        notify("No running Orca agent found in this workspace", vim.log.levels.WARN)
      elseif #targets == 1 then
        dispatch(targets[1])
      else
        vim.ui.select(targets, {
          prompt = "Send to Orca agent:",
          format_item = function(target)
            return target.label
          end,
        }, dispatch)
      end
    end)
  end

  if question then
    send(question)
  else
    ask_inline(start_line, end_line, send)
  end
end

function M.setup(opts)
  local config = vim.tbl_extend("force", defaults, opts or {})

  vim.api.nvim_create_user_command("OrcaAsk", function(cmd)
    M.ask(cmd.line1, cmd.line2, cmd.args)
  end, { range = true, nargs = "?", desc = "Send lines to an Orca agent" })

  if not config.key then
    return
  end
  vim.keymap.set("n", config.key, function()
    local line = vim.fn.line(".")
    M.ask(line, line)
  end, { desc = "Ask Orca agent about current line" })
  vim.keymap.set("x", config.key, function()
    local from, to = vim.fn.line("v"), vim.fn.line(".")
    vim.api.nvim_feedkeys(vim.keycode("<Esc>"), "nx", false)
    M.ask(math.min(from, to), math.max(from, to))
  end, { desc = "Ask Orca agent about highlighted lines" })
end

return M
