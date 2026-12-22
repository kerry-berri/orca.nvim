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

local function format_payload(filepath, worktree_path, start_line, end_line, lines, question)
  local path = vim.fn.fnamemodify(filepath, ":.")
  if worktree_path and worktree_path ~= "" then
    local prefix = worktree_path:gsub("/$", "") .. "/"
    path = vim.startswith(filepath, prefix) and filepath:sub(#prefix + 1) or filepath
  end

  local range = start_line == end_line and ("Line " .. start_line) or ("Lines " .. start_line .. "-" .. end_line)
  local out = { "File: " .. path, range, "Excerpt:" }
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

--- Send lines of the current buffer to an agent in the file's Orca workspace.
--- Prompts for a question when `question` is nil.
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
    if input == nil then
      return
    end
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
    vim.ui.input({ prompt = "Ask Orca agent (empty = snippet only): " }, send)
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
