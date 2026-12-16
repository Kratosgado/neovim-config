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

-- fathom: end

-- Use Super+Backspace to close windows instead of Super+W.
hl.unbind("SUPER + W")
hl.unbind("SUPER + BACKSPACE")
o.bind("SUPER + BACKSPACE", "Close window", hl.dsp.window.close())

o.rebind("SUPER + SHIFT + A", "Agent console", hl.dsp.workspace.toggle_special("qconsole"))

o.rebind("SUPER + SHIFT + D", "Containers", { tui = "omarchy-launch-podman-tui" })

-- Add a new binding.
o.bind("SUPER + SHIFT + R", "SSH", "foot -e ssh bet24")
o.bind("SUPER + CTRL + GRAVE", "Toggle floating window peek", "omarchy-shell b.peek toggle")

o.rebind("SUPER + SHIFT + T", "Telegram", "/usr/bin/Telegram")
o.bind("SUPER + ALT + T", "Activity", { tui = "btop" })

-- flea --default: begin. Written by `flea --default`; `flea --default off` removes the block whole.
hl.unbind("SUPER + SHIFT + F")
o.bind("SUPER + SHIFT + F", "File manager", { launch = "flea --gui" })
hl.unbind("SUPER + ALT + SHIFT + F")
o.bind("SUPER + ALT + SHIFT + F", "File manager (cwd)", { launch = 'flea --gui "$(omarchy-cmd-terminal-cwd)"' })
-- flea --default: end.

-- flea --picker: begin. Written by `flea --picker`; `flea --picker off` removes the block whole.
o.window("com.thisisgm.flea.picker", { tag = "+floating-window" })
-- flea --picker: end.
o.rebind("SUPER + SHIFT + W", "ZapFast", { launch = "zapfast" })
