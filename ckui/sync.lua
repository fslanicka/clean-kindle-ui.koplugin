local ButtonDialog = require("ui/widget/buttondialog")
local ConfirmBox = require("ui/widget/confirmbox")
local Device = require("device")
local Event = require("ui/event")
local InfoMessage = require("ui/widget/infomessage")
local NetworkMgr = require("ui/network/manager")
local logger = require("logger")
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

local in_flight

local function info(text)
    UIManager:show(InfoMessage:new{ text = text, timeout = 3 })
end

-- The reason is a developer-facing constant for crash.log, never user
-- data: the generic message alone made past failures undiagnosable.
local function syncError(reason)
    logger.warn("Clean Kindle UI: sync furthest failed:", reason or "unknown")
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
        "getDocumentDigest", "getLastPercent", "getLastProgress", "getMetadata", "syncToProgress",
    }) do
        if type(kosync[method]) ~= "function" then return nil, nil, "unsupported" end
    end
    local ok, client = pcall(require, "KOSyncClient")
    if not ok or type(client) ~= "table" or type(client.new) ~= "function" then
        return nil, nil, "unsupported"
    end
    return kosync, client
end

local function validPercentage(value)
    return type(value) == "number" and value >= 0 and value <= 1
end

local function validProgress(document, progress)
    if document.info.has_pages then
        local page = tonumber(progress)
        return page and page >= 1 and page % 1 == 0
    end
    return type(progress) == "string" and progress:find("%S") ~= nil
end

local function jumpToProgress(kosync, document, progress)
    if document.info.has_pages then
        if tonumber(progress) > document:getPageCount() then return false end
    elseif not document:isXPointerInDocument(progress) then
        return false
    end
    kosync:syncToProgress(progress)
    return true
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
    if in_flight then
        info(_("Sync already in progress."))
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
    local settings = kosync.settings
    local username, userkey = settings.username, settings.userkey
    if not username or not userkey then
        info(_("Please register or login before using the progress synchronization feature."))
        return
    end

    local document = ui.document
    if NetworkMgr:willRerunWhenOnline(function()
        if ui.document == document then Sync.run(ui, panel) end
    end) then
        return
    end

    local request = {}
    in_flight = request
    local function finish()
        if in_flight ~= request then return false end
        in_flight = nil
        return ui.document == document
    end

    local function fail(reason)
        if finish() then syncError(reason) end
    end

    local ok_digest, digest = pcall(kosync.getDocumentDigest, kosync)
    if not ok_digest or not digest then
        if finish() then Sync.choose(ui, panel) end
        return
    end

    local ok_client, client = pcall(Client.new, Client, {
        custom_url = settings.custom_server,
        service_spec = kosync.path .. "/api.json",
    })
    if not ok_client or type(client) ~= "table" or type(client.get_progress) ~= "function"
            or type(client.update_progress) ~= "function" then
        if finish() then Sync.choose(ui, panel) end
        return
    end

    local function push(percentage)
        local ok, progress, metadata = pcall(function()
            return kosync:getLastProgress(), kosync:getMetadata()
        end)
        if not ok then
            fail("reading local progress failed")
            return
        end
        if not validProgress(document, progress) then
            fail("invalid local progress")
            return
        end
        -- Wait for the stock client callback rather than queueing a retry
        -- that would write the old position without comparing it again.
        local sent = pcall(client.update_progress, client, username, userkey, digest,
            metadata, progress, percentage, settings.kosync_hostname or Device.model, kosync.device_id,
            function(success)
                if not finish() then return end
                if success then
                    info(_("Progress has been pushed."))
                else
                    syncError("push failed")
                end
            end)
        if not sent then fail("update_progress call failed") end
    end

    local function start()
    local reading = true
    local ok_call = pcall(client.get_progress, client, username, userkey, digest, function(ok, body)
        if not reading or in_flight ~= request then return end
        reading = false
        if ui.document ~= document then
            finish()
            return
        end
        if not ok or type(body) ~= "table" then
            fail("get_progress failed")
            return
        end

        -- Only an empty response means there is no position on the server.
        -- The stored percentage is already rounded by the sending device.
        local server_percentage = tonumber(body.percentage)
        if next(body) and (not validPercentage(server_percentage)
                or not validProgress(document, body.progress)
                or (body.document ~= nil and body.document ~= digest)) then
            fail("invalid server response")
            return
        end

        -- Read the local position after the GET in case the reader paged on.
        local ok_percent, local_percentage = pcall(kosync.getLastPercent, kosync)
        if not ok_percent then
            fail("reading local percentage failed")
        elseif not validPercentage(local_percentage) then
            fail("invalid local percentage")
        elseif server_percentage == nil or local_percentage > server_percentage then
            push(local_percentage)
        elseif finish() then
            if local_percentage == server_percentage then
                info(_("The progress has already been synchronized."))
                return
            end
            local device = body.device
            local percentage = math.floor(server_percentage * 100 + 0.5)
            local text = type(device) == "string" and device ~= ""
                and T(_("Sync to furthest page %1% from device '%2'?"), percentage, device)
                or T(_("Sync to furthest page %1%?"), percentage)
            UIManager:show(ConfirmBox:new{
                text = text,
                ok_text = _("Sync"),
                ok_callback = function()
                    if ui.document ~= document then return end
                    if in_flight then
                        info(_("Sync already in progress."))
                        return
                    end
                    local applied, jumped = pcall(jumpToProgress, kosync, document, body.progress)
                    if applied and jumped then
                        info(_("Progress has been synchronized."))
                    else
                        syncError("jump failed")
                    end
                end,
            })
        end
    end)
    if not ok_call and reading then fail("get_progress call failed") end
    end

    -- willRerunWhenOnline only guarantees Wi-Fi is connected, not that
    -- DNS works yet; on device the rerun beat DNS by a second and the
    -- GET failed. Wait for the online state itself, bounded, instead of
    -- retrying blindly. Wi-Fi on but not connected will not fix itself
    -- by waiting, so that fails immediately with its own reason.
    local function networkState()
        local function probe(name)
            if type(NetworkMgr[name]) ~= "function" then return nil end
            local ok, value = pcall(NetworkMgr[name], NetworkMgr)
            if ok then return value end
        end
        return probe("isWifiOn"), probe("isConnected"), probe("isOnline")
    end

    local waited = 0
    local function waitOnline()
        if in_flight ~= request then return end
        if ui.document ~= document then
            finish()
            return
        end
        local wifi_on, connected, online = networkState()
        -- online == nil means the probe is unavailable on this platform;
        -- fall back to the pre-existing behaviour and just try.
        if online == nil or online then
            if waited > 0 then
                logger.info("Clean Kindle UI: network online after", waited, "s")
            end
            start()
        elseif wifi_on and connected == false then
            fail("wifi not connected")
        elseif waited >= 10 then
            logger.warn("Clean Kindle UI: network state wifi_on=", wifi_on,
                "connected=", connected, "online=", online)
            fail("network not online")
        else
            waited = waited + 1
            UIManager:scheduleIn(1, waitOnline)
        end
    end
    waitOnline()
end

return Sync
