-- Keep only your personal keybinding overrides here. Add new bindings or
-- unbind defaults before replacing them.
-- fathom: begin
do
  local fathom = os.getenv("HOME") .. "/.config/omarchy/plugins/io.github.mtolhuys.fathom/hypr/fathom.lua"
  local file = io.open(fathom, "r")
  if file then
    file:close()
    pcall(dofile, fathom)
  end
end
o.bind("SUPER + GRAVE", "Toggle floating window peek", "omarchy-shell b.peek toggle")

-- fathom: end

-- Use Super+Backspace to close windows instead of Super+W.
hl.unbind("SUPER + W")
hl.unbind("SUPER + BACKSPACE")
o.bind("SUPER + BACKSPACE", "Close window", hl.dsp.window.close())

-- Open OpenCode exactly like the menu row
-- (Setup > Defaults > Agent > OpenCode), which sets the default agent and
-- launches it in ~/Work. Was: ChatGPT web app.
hl.unbind("SUPER + SHIFT + A")
o.bind("SUPER + SHIFT + A", "OpenCode", "omarchy-default-agent opencode")

-- See current bindings and descriptions:
--   omarchy menu keybindings --print

-- Add a new binding.
o.bind("SUPER + SHIFT + R", "SSH", "foot -e ssh bet24")

-- Open Telegram with Super+Shift+T
o.bind("SUPER + SHIFT + T", "Telegram", "/usr/bin/Telegram")

-- Change an existing binding by unbinding it first, then binding the key again.
-- This example changes SUPER+SPACE from the launcher to the Omarchy root menu.
-- hl.unbind("SUPER + SPACE")
-- o.bind("SUPER + SPACE", "Omarchy menu", "omarchy-menu toggle root")

-- Logitech MX Keys examples:
-- o.bind("SUPER + SHIFT + S", nil, "omarchy-capture-screenshot")omarchy plugin add https://github.com/devgtv/omarchy-docker.git --enable
-- o.bind("SUPER + H", nil, "voxtype record toggle")
-- o.bind("SUPER + PERIOD", nil, "omarchy-shell shell toggle omarchy.emojis")
