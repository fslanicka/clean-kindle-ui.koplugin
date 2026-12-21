local InfoMessage = require("ui/widget/infomessage")
local Panel = require("ckui/panel")
local Selection = require("ckui/selection")
local UIManager = require("ui/uimanager")
local filemanagerutil = require("apps/filemanager/filemanagerutil")
local _ = require("gettext")
local T = require("ffi/util").template
local Common = require("ckui/common")

local Quick = Panel.Quick
local MENU_ID = "clean_kindle_ui"
local BOTTOM_MENU_ID = "ckui_bottom_menu"
local MENU_ORDERS = { "ui/elements/filemanager_menu_order", "ui/elements/reader_menu_order" }

local BUTTON_NAMES = {
    collections = _("Collections"),
    bookmarks = _("Bookmarks"),
    dark_mode = _("Dark Mode"),
    wifi = _("Wi-Fi"),
    bluetooth = _("Bluetooth"),
    localsend = _("LocalSend"),
    ssh = _("SSH server"),
    calibre = _("Calibre wireless connection"),
    sync = _("Sync progress (push)"),
    sync_pull = _("Sync progress (pull)"),
    sync_furthest = _("Sync furthest page"),
    orientation = _("Rotation"),
    page_turn = _("Invert page-turn buttons"),
    statistics = _("Reading statistics"),
    calendar = _("Calendar"),
    dictionary = _("Dictionary lookup"),
    wikipedia = _("Wikipedia lookup"),
    zlibrary = _("Z-Library"),
    appstore = _("App Store"),
    sleep = _("Sleep"),
    exit = _("Exit KOReader"),
}

local function readMetaVersion()
    if Common.ROOT then
        local ok, meta = pcall(dofile, Common.ROOT .. "/_meta.lua")
        if ok and type(meta) == "table" and meta.version then
            return meta.version
        end
    end
    return "0.6.5"
end

local Settings = {}
Settings.VERSION = readMetaVersion()
Settings.TWO_FINGER_KEY = "ckui_cc_two_finger_swipe"
Settings.BOTTOM_ROW_SKIM_KEY = "ckui_bottom_row_skimto"
Settings.BOTTOM_EDGE_CONFIG_KEY = "ckui_bottom_edge_opens_menu"
Settings.USE_AMAZON_FONTS_KEY = Common.Fonts.USE_AMAZON_KEY

local function indexOf(list, value)
    for index, item in ipairs(list) do
        if item == value then return index end
    end
end

local function collectionNames()
    local ReadCollection = require("readcollection")
    local names = {}
    for name in pairs(ReadCollection.coll) do
        table.insert(names, name)
    end
    table.sort(names, function(a, b)
        return (ReadCollection.coll_settings[a].order or 0) < (ReadCollection.coll_settings[b].order or 0)
    end)
    return names
end

local function full(ui)
    return #Quick.shown(ui) >= Quick.MAX
end

local function fullText(ui, text)
    return full(ui) and T(_("%1 (too many selected)"), text) or text
end

local function toggleItem(ui, id, text, explain)
    local function checked()
        return indexOf(Quick.chosen(ui), id) ~= nil
    end
    return {
        text_func = function()
            return explain and not checked() and fullText(ui, text) or text
        end,
        keep_menu_open = true,
        checked_func = checked,
        enabled_func = function()
            if checked() then return #Quick.shown(ui) > 1 end
            return not full(ui)
        end,
        callback = function(touchmenu)
            local list = Quick.chosen(ui)
            local at = indexOf(list, id)
            if at then
                table.remove(list, at)
            else
                table.insert(list, id)
            end
            Quick.save(list)
            touchmenu:updateItems()
        end,
    }
end

local function folderItems(ui)
    local items = {}
    for _i, id in ipairs(Quick.chosen(ui)) do
        if id:sub(1, #Quick.FOLDER) == Quick.FOLDER then
            local path = id:sub(#Quick.FOLDER + 1)
            table.insert(items, toggleItem(ui, id, Quick.folderName(path), true))
        end
    end
    if items[1] then
        items[#items].separator = true
    end
    table.insert(items, {
        text_func = function() return fullText(ui, _("Add folder…")) end,
        keep_menu_open = true,
        enabled_func = function() return not full(ui) end,
        callback = function(touchmenu)
            local home = G_reader_settings:readSetting("home_dir")
            filemanagerutil.showChooseDialog(_("Folder shortcut"), function(path)
                local list = Quick.chosen(ui)
                local id = Quick.FOLDER .. path
                if not indexOf(list, id) then
                    table.insert(list, id)
                    Quick.save(list)
                end
                touchmenu.item_table = folderItems(ui)
                touchmenu:updateItems()
            end, home, home)
        end,
    })
    return items
end

local function collectionItems(ui)
    local items = {}
    for _i, name in ipairs(collectionNames()) do
        table.insert(items, toggleItem(ui, Quick.COLLECTION .. name, ui.collections:getCollectionTitle(name), true))
    end
    return items
end

local function countIn(ui, prefix)
    local count = 0
    for _i, id in ipairs(Quick.chosen(ui)) do
        if id:sub(1, #prefix) == prefix then count = count + 1 end
    end
    return count
end

local function shortcutMenu(ui, title, prefix, items)
    return {
        text_func = function()
            local count = countIn(ui, prefix)
            return count > 0 and T(_("%1 (%2)"), title, count) or title
        end,
        sub_item_table_func = function() return items(ui) end,
    }
end

local function quickItems(ui)
    local items = {}
    local chosen = {}
    for _i, id in ipairs(Quick.chosen(ui)) do
        chosen[id] = true
    end
    local last = {}
    for _i, id in ipairs(Quick.LAST) do
        last[id] = true
    end
    local order = Quick.menuOrder(ui)
    local function add(keep)
        for _i, entry in ipairs(order) do
            if keep(entry.id) then
                table.insert(items, toggleItem(ui, entry.id, BUTTON_NAMES[entry.id]))
            end
        end
    end
    add(function(id) return chosen[id] and not last[id] end)
    add(function(id) return not chosen[id] and not last[id] end)
    for _i, id in ipairs(Quick.LAST) do
        add(function(entry_id) return entry_id == id end)
    end
    items[#items].separator = true
    table.insert(items, shortcutMenu(ui, _("Folder shortcuts"), Quick.FOLDER, folderItems))
    if ui.collections then
        table.insert(items, shortcutMenu(ui, _("Collection shortcuts"), Quick.COLLECTION, collectionItems))
    end
    items[#items].separator = true
    table.insert(items, {
        text = _("Restore default buttons"),
        keep_menu_open = true,
        callback = function(touchmenu)
            Quick.save(nil)
            touchmenu:updateItems()
        end,
    })
    return items
end

local function selectionItems(ui)
    local available = Selection.availableItems(ui)
    local max_selectable = Selection.maxSelectable(#available)
    local function activeCount()
        local chosen = Selection.chosen()
        local count = 0
        for _i, entry in ipairs(available) do
            if indexOf(chosen, entry.id) then
                count = count + 1
            end
        end
        return count
    end
    local items = {}
    for _i, entry in ipairs(available) do
        local id, label = entry.id, entry.text
        local function checked()
            return indexOf(Selection.chosen(), id) ~= nil
        end
        table.insert(items, {
            text_func = function()
                if not checked() and activeCount() >= max_selectable then
                    return T(_("%1 (too many selected)"), label)
                end
                return label
            end,
            keep_menu_open = true,
            checked_func = checked,
            enabled_func = function()
                if checked() then return activeCount() > 1 end
                return activeCount() < max_selectable
            end,
            callback = function(touchmenu)
                local list = Selection.chosen()
                local at = indexOf(list, id)
                if at then
                    table.remove(list, at)
                else
                    table.insert(list, id)
                end
                Selection.saveItems(list)
                touchmenu:updateItems()
            end,
        })
    end
    if items[1] then
        items[#items].separator = true
    end
    table.insert(items, {
        text = _("Restore default items"),
        keep_menu_open = true,
        callback = function(touchmenu)
            Selection.saveItems(nil)
            touchmenu:updateItems()
        end,
    })
    return items
end

local function menu(ui)
    return {
        text = _("Clean Kindle UI"),
        sorting_hint = "tools",
        sub_item_table_func = function()
            return {
                {
                    text = _("Quick panel buttons"),
                    sub_item_table_func = function() return quickItems(ui) end,
                },
                {
                    text = _("Selection bar"),
                    keep_menu_open = true,
                    checked_func = function()
                        return Selection.isEnabled()
                    end,
                    callback = function(touchmenu)
                        Selection.setEnabled(not Selection.isEnabled())
                        touchmenu:updateItems()
                    end,
                },
                {
                    text = _("Selection bar items"),
                    enabled_func = function()
                        return Selection.isEnabled()
                    end,
                    separator = true,
                    sub_item_table_func = function() return selectionItems(ui) end,
                },
                {
                    text = _("Two-finger swipe down opens quick panel"),
                    keep_menu_open = true,
                    checked_func = function()
                        return G_reader_settings:isTrue(Settings.TWO_FINGER_KEY)
                    end,
                    callback = function(touchmenu)
                        G_reader_settings:saveSetting(Settings.TWO_FINGER_KEY,
                            not G_reader_settings:isTrue(Settings.TWO_FINGER_KEY))
                        touchmenu:updateItems()
                    end,
                },
                {
                    text = _("Tap position line opens skim-to dialog"),
                    keep_menu_open = true,
                    checked_func = function()
                        return G_reader_settings:isTrue(Settings.BOTTOM_ROW_SKIM_KEY)
                    end,
                    callback = function(touchmenu)
                        G_reader_settings:saveSetting(Settings.BOTTOM_ROW_SKIM_KEY,
                            not G_reader_settings:isTrue(Settings.BOTTOM_ROW_SKIM_KEY))
                        touchmenu:updateItems()
                    end,
                },
                {
                    text = _("Tap bottom edge shows KOReader bottom menu"),
                    keep_menu_open = true,
                    checked_func = function()
                        return G_reader_settings:isTrue(Settings.BOTTOM_EDGE_CONFIG_KEY)
                    end,
                    callback = function(touchmenu)
                        G_reader_settings:saveSetting(Settings.BOTTOM_EDGE_CONFIG_KEY,
                            not G_reader_settings:isTrue(Settings.BOTTOM_EDGE_CONFIG_KEY))
                        touchmenu:updateItems()
                    end,
                },
                {
                    text = _("Use device Amazon fonts (Ember / Bookerly)"),
                    keep_menu_open = true,
                    separator = true,
                    checked_func = function()
                        return G_reader_settings:isTrue(Settings.USE_AMAZON_FONTS_KEY)
                    end,
                    callback = function(touchmenu)
                        G_reader_settings:saveSetting(Settings.USE_AMAZON_FONTS_KEY,
                            not G_reader_settings:isTrue(Settings.USE_AMAZON_FONTS_KEY))
                        touchmenu:updateItems()
                        UIManager:show(InfoMessage:new{
                            text = _("Uses Amazon Ember and Bookerly if installed on your device, otherwise falls back to Inter and Literata. Applies after restarting KOReader."),
                            timeout = 4,
                        })
                    end,
                },
                {
                    text = T(_("Version %1"), Settings.VERSION),
                    enabled = false,
                },
            }
        end,
    }
end

function Settings.install()
    for _i, name in ipairs(MENU_ORDERS) do
        local tools = require(name).tools
        if tools and tools[1] ~= MENU_ID then
            table.insert(tools, 1, MENU_ID)
        end
    end
    local typeset = require("ui/elements/reader_menu_order").typeset
    if typeset and typeset[1] ~= BOTTOM_MENU_ID then
        table.insert(typeset, 1, BOTTOM_MENU_ID)
        table.insert(typeset, 2, "----------------------------")
    end
end

function Settings.addTo(menu_items, ui)
    menu_items[MENU_ID] = menu(ui)
    if ui.document then
        menu_items[BOTTOM_MENU_ID] = {
            text = _("Bottom styles menu"),
            callback = function() require("ckui/themes").showBottomMenu(ui) end,
        }
    end
end

return Settings
