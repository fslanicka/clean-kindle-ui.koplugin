-- Writing foreign (non-ckui_*) settings keys that this plugin changes
-- only as a direct result of an explicit user action in a dialog.
--
-- No backup of the original value is written; the restore feature
-- that used to keep one was removed in 0.6.0.
local Backup = {}

function Backup.remember(_key) end

function Backup.save(key, value)
    G_reader_settings:saveSetting(key, value)
end

return Backup
