local ButtonDialog = require("ui/widget/buttondialog")
local ConfirmBox = require("ui/widget/confirmbox")
local Event = require("ui/event")
local InfoMessage = require("ui/widget/infomessage")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local T = require("ffi/util").template
local _ = require("gettext")

-- One-button "sync to furthest page" on top of the stock KOSync plugin.
-- KOSync itself only offers unconditional push and pull events, and its
-- server stores a single latest position per document, so the comparison
-- has to happen here: fetch the server position through the loaded KOSync
-- instance, then push when this device is further and offer to jump when
-- the server is further. The KOSync methods used for that are not a public
-- API, so every step is feature-checked and any missing piece falls back
-- to asking the user to push or pull through the stock events.
local Sync = {}

local in_flight = false

local function info(text)
    UIManager:show(InfoMessage:new{ text = text, timeout = 3 })
end

local function syncError()
    info(_("Something went wrong when syncing progress, please check your network connection and try again later."))
end

local function kosyncInstance()
    local ok, loader = pcall(require, "pluginloader")
    if not ok or type(loader) ~= "table" then return end
    local loaded = loader.loaded_plugins
    if type(loaded) ~= "table" then return end
    if type(loaded.kosync) == "table" then
        return loaded.kosync
    end
    for _name, instance in pairs(loaded) do
        if type(instance) == "table" and instance.name == "kosync" then
            return instance
        end
    end
end

-- Everything the furthest comparison needs from the KOSync instance.
-- Returns the instance and its client constructor; on failure returns
-- nil, nil and a reason: "disabled" when the plugin is not loaded at all,
-- "unsupported" when a future KOReader changed it beyond recognition.
local function furthestSupport()
    local kosync = kosyncInstance()
    if not kosync then return nil, nil, "disabled" end
    if type(kosync.settings) ~= "table" or type(kosync.path) ~= "string" then
        return nil, nil, "unsupported"
    end
    for _i, method in ipairs({
        "getDocumentDigest", "getLastPercent", "syncToProgress", "updateProgress",
    }) do
        if type(kosync[method]) ~= "function" then return nil, nil, "unsupported" end
    end
    local ok, client = pcall(require, "KOSyncClient")
    if not ok or type(client) ~= "table" or type(client.new) ~= "function" then
        return nil, nil, "unsupported"
    end
    return kosync, client
end

function Sync.decide(local_percentage, server_percentage)
    if server_percentage == nil then return "push" end
    if local_percentage > server_percentage then return "push" end
    if server_percentage > local_percentage then return "pull" end
    return "equal"
end

local function fire(ui, event)
    ui:handleEvent(Event:new(event))
end

-- Manual push/pull choice: the fallback when the furthest comparison is
-- unavailable, and the hold action for an intentional backward move.
function Sync.choose(ui, panel)
    if not (ui and ui.document) then
        info(_("Open a book to sync its reading progress."))
        return
    end
    if not kosyncInstance() then
        info(_("Enable the Progress sync plugin to sync reading progress."))
        return
    end
    local dialog
    local function pick(event)
        return function()
            UIManager:close(dialog)
            if panel and UIManager:isWidgetShown(panel) then
                UIManager:close(panel)
            end
            fire(ui, event)
        end
    end
    dialog = ButtonDialog:new{
        title = _("Sync reading progress"),
        modal = true,
        buttons = {
            { { text = _("Push"), callback = pick("KOSyncPushProgress") } },
            { { text = _("Pull"), callback = pick("KOSyncPullProgress") } },
            { { text = _("Cancel"), callback = function() UIManager:close(dialog) end } },
        },
    }
    UIManager:show(dialog)
end

function Sync.run(ui, panel)
    if not (ui and ui.document) then
        info(_("Open a book to sync its reading progress."))
        return
    end
    if in_flight then
        info(_("Sync already in progress."))
        return
    end

    local kosync, Client, reason = furthestSupport()
    if not kosync then
        if reason == "disabled" then
            info(_("Enable the Progress sync plugin to sync reading progress."))
        else
            Sync.choose(ui, panel)
        end
        return
    end
    if not kosync.settings.username or not kosync.settings.userkey then
        info(_("Please register or login before using the progress synchronization feature."))
        return
    end
    if NetworkMgr:willRerunWhenOnline(function() Sync.run(ui, panel) end) then
        return
    end

    local document = ui.document
    local ok_digest, digest = pcall(kosync.getDocumentDigest, kosync)
    if not ok_digest or not digest then
        Sync.choose(ui, panel)
        return
    end

    local ok_client, client = pcall(Client.new, Client, {
        custom_url = kosync.settings.custom_server,
        service_spec = kosync.path .. "/api.json",
    })
    if not ok_client or type(client) ~= "table" or type(client.get_progress) ~= "function" then
        Sync.choose(ui, panel)
        return
    end

    in_flight = true
    local ok_call = pcall(client.get_progress, client,
        kosync.settings.username, kosync.settings.userkey, digest,
        function(ok, body)
            in_flight = false
            -- The book may have been closed or swapped while waiting.
            if ui.document ~= document then return end
            if not ok or type(body) ~= "table" then
                syncError()
                return
            end

            local server_percentage = tonumber(body.percentage)
            if body.percentage ~= nil and (not server_percentage
                    or server_percentage < 0 or server_percentage > 1) then
                syncError()
                return
            end
            if server_percentage then
                -- Same rounding stock KOSync applies before comparing.
                server_percentage = math.floor(server_percentage * 10000) / 10000
            end

            -- Read the local position now, not from before the request:
            -- the panel is closed while waiting, so the user may have
            -- paged on, and pushing a stale decision could overwrite the
            -- furthest position with a lower one.
            local ok_percent, local_percentage = pcall(kosync.getLastPercent, kosync)
            if not ok_percent or type(local_percentage) ~= "number" then
                Sync.choose(ui, panel)
                return
            end

            local decision = Sync.decide(local_percentage, server_percentage)
            if decision == "push" then
                if not pcall(kosync.updateProgress, kosync, true, true) then
                    Sync.choose(ui, panel)
                end
            elseif decision == "equal" then
                info(_("The progress has already been synchronized."))
            elseif type(body.progress) ~= "string" and type(body.progress) ~= "number" then
                syncError()
            else
                local device = body.device
                local text = type(device) == "string" and device ~= ""
                    and T(_("Sync to furthest page %1% from device '%2'?"),
                        math.floor(server_percentage * 100 + 0.5), device)
                    or T(_("Sync to furthest page %1%?"),
                        math.floor(server_percentage * 100 + 0.5))
                UIManager:show(ConfirmBox:new{
                    text = text,
                    ok_text = _("Sync"),
                    ok_callback = function()
                        if ui.document ~= document then return end
                        if pcall(kosync.syncToProgress, kosync, body.progress) then
                            info(_("Progress has been synchronized."))
                        else
                            Sync.choose(ui, panel)
                        end
                    end,
                })
            end
        end)
    if not ok_call then
        in_flight = false
        Sync.choose(ui, panel)
    end
end

return Sync
