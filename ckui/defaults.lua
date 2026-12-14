-- Fork note: this module used to rewrite global KOReader settings and the
-- page styles of every opened book on first run, force a home-folder and
-- wallpaper setup dialog, scan the whole library and restart KOReader.
-- All of that has been removed. The plugin is UI-only: it never writes
-- settings on startup and never touches other books.
local Themes = require("ckui/themes")

local Defaults = {}

-- Kept as no-ops so callers do not need to change; intentionally do nothing.
function Defaults.apply() end
function Defaults.firstRun(_ui) end
function Defaults.refreshBookStyles(_ui) end

-- Explicit user action (Aa dialog > Defaults): apply the Kindle-like
-- default theme to the currently open book only.
function Defaults.resetBook(ui)
    Themes.resetCurrentBook(ui)
end

return Defaults
