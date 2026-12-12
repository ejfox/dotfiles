-- Rex config: tmux muscle memory on native tabs/panes.
-- Prefix is ctrl+a, same as ~/.tmux.conf. Reload with `rex config reload`.
-- Docs: https://www.superlogical.com/rex/docs/customize/key-sequences

local P = "ctrl+a>"
local function bind(keys, action, args) rex.bind(P .. keys, action, args) end

-- ctrl+a twice sends a literal ctrl+a (tmux send-prefix)
bind("ctrl+a", "pane.send_key", { key = "ctrl+a" })

-- Windows = tabs
bind("c", "client.tab.new")
bind("n", "client.tab.next")
bind("p", "client.tab.previous")
for i = 1, 9 do bind(tostring(i), "client.tab.goto", { index = i }) end
bind(",", "client.tab.rename")
bind("w", "session.switch")
rex.bind("alt+h", "client.tab.previous")
rex.bind("alt+l", "client.tab.next")
rex.bind("shift+left", "client.tab.previous")
rex.bind("shift+right", "client.tab.next")

-- Panes: - below, _ beside (same as tmux.conf)
bind("-", "pane.split", { direction = "down" })
bind("shift+-", "pane.split", { direction = "right" })
bind("h", "pane.focus", { direction = "left" })
bind("j", "pane.focus", { direction = "down" })
bind("k", "pane.focus", { direction = "up" })
bind("l", "pane.focus", { direction = "right" })
bind("shift+h", "pane.resize", { direction = "left", amount = 5 })
bind("shift+j", "pane.resize", { direction = "down", amount = 5 })
bind("shift+k", "pane.resize", { direction = "up", amount = 5 })
bind("shift+l", "pane.resize", { direction = "right", amount = 5 })
bind("z", "pane.zoom")
bind("x", "pane.close")
bind("[", "pane.copy_mode.enter")

-- Lazygit popup: 85% floating pane in the focused pane's directory.
-- Closes itself when lazygit quits.
local function focused_dir()
  local r = rex.block.call("com.superlogical.terminal", "pwd", {})
  local d = r and r.pwd
  if not d then return nil end
  d = d:gsub("^file://[^/]*", "")
  return (d:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end))
end

rex.action{
  name = "lazygit_popup",
  title = "Lazygit Popup",
  run = function(ctx, args)
    local _, err = rex.session.new_layer{
      bounds = { 0.075, 0.075, 0.85, 0.85 },
      focus = true,
      layout = rex.layout.block{
        flavor = "com.superlogical.terminal.shell",
        options = { command = { "lazygit" }, cwd = focused_dir() },
      },
    }
    if err ~= nil then error(err, 0) end
  end,
}
bind("g", "lazygit_popup")
