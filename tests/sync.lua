local passed, failed = 0, 0

local function test(name, fn)
    local ok, err = pcall(fn)
    if ok then
        passed = passed + 1
    else
        failed = failed + 1
        io.stderr:write(name, ": ", tostring(err), "\n")
    end
end

local function fixture()
    local f = { gets = {}, puts = {}, events = {}, jumps = {}, shown = {}, warnings = {}, percentage = 0.4, progress = 40 }
    f.stock_pushes = 0
    local widget = { new = function(_, props) return props end }
    local client = {
        get_progress = function(_, _, _, _, cb) table.insert(f.gets, cb) end,
        update_progress = function(_, username, key, digest, metadata, progress, percentage, device, id, callback)
            table.insert(f.puts, { username, key, digest, metadata, progress, percentage, device, id, callback })
        end,
    }
    f.kosync = {
        settings = { username = "reader", userkey = "fixture", kosync_hostname = "Reader" },
        device_id = "reader-id",
        path = "/kosync",
        getDocumentDigest = function() return "book" end,
        getLastPercent = function() return f.percentage end,
        getLastProgress = function() return f.progress end,
        getMetadata = function() return { title = "Fixture" } end,
        syncToProgress = function(_, progress) table.insert(f.jumps, progress) end,
        updateProgress = function() f.stock_pushes = f.stock_pushes + 1 end,
    }
    f.ui = {
        document = { info = { has_pages = true }, getPageCount = function() return 100 end },
        handleEvent = function(_, event) table.insert(f.events, event) end,
    }
    f.client = client
    package.loaded["device"] = { model = "Fixture Model" }
    package.loaded["gettext"] = function(text) return text end
    package.loaded["logger"] = { warn = function(...) table.insert(f.warnings, { ... }) end, info = function() end }
    package.loaded["ffi/util"] = { template = function(text) return text end }
    package.loaded["pluginloader"] = { loaded_plugins = { kosync = f.kosync } }
    package.loaded["KOSyncClient"] = { new = function() return client end }
    package.loaded["ui/event"] = { new = function(_, name) return name end }
    package.loaded["ui/network/manager"] = {
        isWifiOn = function() return true end,
        isConnected = function() return f.connected ~= false end,
        isOnline = function() return f.online ~= false end,
        willRerunWhenOnline = function(_, cb)
            if f.offline then
                f.reconnect = cb
                return true
            end
        end,
    }
    package.loaded["ui/uimanager"] = {
        scheduleIn = function(_, _, cb) f.scheduled = cb end,
        show = function(_, dialog) table.insert(f.shown, dialog) end,
        close = function() end,
    }
    package.loaded["ui/widget/buttondialog"] = widget
    package.loaded["ui/widget/confirmbox"] = widget
    package.loaded["ui/widget/infomessage"] = widget
    f.sync = dofile("ckui/sync.lua")
    f.run = function() f.sync.run(f.ui) end
    return f
end

local function record(percentage, progress)
    return { document = "book", percentage = percentage, progress = progress }
end

test("malformed server records never write or report success", function()
    for _, body in ipairs{
        { progress = "60", document = "book" },
        { percentage = 0.1 },
        record("nan", "60"),
        record(1.1, "60"),
        record(0.1, "not a page"),
        { percentage = 0.1, progress = "10", document = "another book" },
    } do
        local f = fixture()
        f.run()
        f.gets[1](true, body)
        assert(#f.puts == 0 and f.stock_pushes == 0, "wrote progress for a malformed response")
        assert(not f.shown[1].ok_callback)
        assert(f.shown[1].text:find("Something went wrong", 1, true))
        assert(#f.warnings == 1 and f.warnings[1][2] == "invalid server response")
    end
end)

test("an empty record pushes the current position through the stock client", function()
    local f = fixture()
    f.run()
    f.gets[1](true, {})
    local put = f.puts[1]
    assert(f.stock_pushes == 0, "smart push used the deferred stock writer")
    assert(put[1] == "reader" and put[2] == "fixture" and put[3] == "book")
    assert(put[4].title == "Fixture" and put[5] == 40 and put[6] == 0.4)
    assert(put[7] == "Reader" and put[8] == "reader-id")
    assert(#f.shown == 0, "claimed success before the write completed")
    put[9](true)
    assert(f.shown[1].text == "Progress has been pushed.")
end)

test("paging while waiting affects the comparison; repeat taps cannot overlap the write", function()
    local f = fixture()
    f.run()
    f.run()
    assert(#f.gets == 1)
    f.percentage, f.progress = 0.7, 70
    f.gets[1](true, record("0.6", "60"))
    assert(f.puts[1][5] == 70 and f.puts[1][6] == 0.7)
    f.run()
    f.sync.choose(f.ui)
    assert(#f.gets == 1 and #f.puts == 1 and not f.shown[#f.shown].buttons)
    f.puts[1][9](true)
    f.run()
    f.puts[1][9](true) -- A callback from the previous request cannot unlock this one.
    f.run()
    assert(#f.gets == 2)
end)

test("failed requests release the lock without replaying a write", function()
    local reasons = {
        get_callback = "get_progress failed",
        get_throw = "get_progress call failed",
        put_callback = "push failed",
        put_throw = "update_progress call failed",
    }
    for _, phase in ipairs{ "get_callback", "get_throw", "put_callback", "put_throw" } do
        local f = fixture()
        local function throw() error("transport failed") end
        if phase == "get_throw" then
            local get = f.client.get_progress
            f.client.get_progress = throw
            f.run()
            f.client.get_progress = get
        else
            f.run()
            if phase == "put_throw" then f.client.update_progress = throw end
            f.gets[1](phase ~= "get_callback", {})
            if phase == "put_callback" then f.puts[1][9](false, 500) end
        end
        assert(f.shown[1].text:find("Something went wrong", 1, true))
        assert(#f.warnings == 1 and f.warnings[1][2] == reasons[phase])
        local gets, puts = #f.gets, #f.puts
        f.run()
        assert(#f.gets == gets + 1 and #f.puts == puts)
    end
end)

test("unusable local progress cannot replace a server record", function()
    local f = fixture()
    f.percentage = 0 / 0
    f.run()
    f.gets[1](true, record(0.2, "20"))
    f.percentage, f.progress = 0.4, nil
    f.run()
    f.gets[2](true, record(0.2, "20"))
    assert(#f.puts == 0 and #f.shown == 2)
end)

test("a server lead requires confirmation, and an unusable position is not applied", function()
    for _, progress in ipairs{ "60", "101", "/body/p[1]", "/body/p[2]" } do
        local f = fixture()
        local reflowable = progress:sub(1, 1) == "/"
        f.ui.document.info.has_pages = not reflowable
        f.ui.document.isXPointerInDocument = function(_, xp) return xp == "/body/p[1]" end
        f.run()
        f.gets[1](true, record(0.6, progress))
        assert(#f.puts == 0 and #f.jumps == 0, "changed progress before confirmation")
        f.shown[1].ok_callback()
        if progress == "60" or progress == "/body/p[1]" then
            assert(f.jumps[1] == progress, "did not apply the confirmed position")
        else
            assert(#f.jumps == 0 and f.shown[2].text:find("Something went wrong", 1, true))
        end
    end
end)

test("equal percentages near the start of a book do not trigger a write", function()
    local f = fixture()
    f.percentage = 0.0003
    f.run()
    f.gets[1](true, record(0.0003, "1"))
    assert(#f.puts == 0 and f.shown[1].text == "The progress has already been synchronized.")
end)

test("closing the book suppresses stale callbacks and deferred network resumption", function()
    local f = fixture()
    f.run()
    local document = f.ui.document
    f.ui.document = nil
    f.gets[1](true, {})
    assert(#f.puts == 0 and #f.shown == 0)
    f.ui.document = document
    f.run()
    f.gets[2](true, {})
    f.ui.document = nil
    f.puts[1][9](true)
    assert(#f.shown == 0)
    f.ui.document = document
    f.run()
    f.gets[3](true, record(0.6, "60"))
    f.ui.document = nil
    f.shown[1].ok_callback()
    assert(#f.jumps == 0)
    f.ui.document = document
    f.offline = true
    f.run()
    f.ui.document = nil
    f.reconnect()
    assert(#f.gets == 3 and #f.shown == 1)
end)

test("an unsupported smart client retains the manual stock actions", function()
    local f = fixture()
    f.client.update_progress = nil
    f.run()
    local dialog = f.shown[1]
    dialog.buttons[1][1].callback()
    dialog.buttons[2][1].callback()
    assert(f.events[1] == "KOSyncPushProgress" and f.events[2] == "KOSyncPullProgress")
    assert(#f.gets == 0)
end)


test("waits for DNS after Wi-Fi connects, fails fast when not connected", function()
    local f = fixture()
    f.online = false
    f.run()
    assert(#f.gets == 0 and f.scheduled, "started before DNS was ready")
    f.scheduled()
    assert(#f.gets == 0, "started while still offline")
    f.online = true
    f.scheduled()
    assert(#f.gets == 1, "did not start once online")
    f.gets[1](true, {})
    assert(#f.puts == 1)

    local g = fixture()
    g.online = false
    g.connected = false
    g.run()
    assert(#g.gets == 0 and not g.scheduled, "waited for a network that is not connected")
    assert(g.warnings[1][2] == "wifi not connected")

    local h = fixture()
    h.online = false
    h.run()
    for _ = 1, 10 do h.scheduled() end
    assert(#h.gets == 0, "started after the wait timed out")
    assert(h.warnings[#h.warnings][2] == "network not online")

    local i = fixture()
    i.online = false
    i.run()
    i.ui.document = {}
    i.scheduled()
    assert(#i.gets == 0, "started after the document changed")
    i.online = true
    i.run()
    assert(#i.gets == 1, "lock was not released after document change")
end)

print(("Passed: %d, Failed: %d, Skipped: 0"):format(passed, failed))
if failed > 0 then os.exit(1) end
