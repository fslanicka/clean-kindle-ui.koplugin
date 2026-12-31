-- Clean UI book picker for "Add a book to collection".
-- Replaces the stock PathChooser with a library-style multi-select list.
-- Add-only: books already in the collection are shown checked and cannot
-- be toggled; removal stays in the collection view itself.
local BookList = require("ui/widget/booklist")
local ButtonDialog = require("ui/widget/buttondialog")
local DocumentRegistry = require("document/documentregistry")
local FileManagerCollection = require("apps/filemanager/filemanagercollection")
local InfoMessage = require("ui/widget/infomessage")
local ReadCollection = require("readcollection")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local _ = require("gettext")

local Picker = {}

local function isSkippedDir(name)
    return name:sub(1, 1) == "." or name:match("%.sdr$") ~= nil
        or name:match("%.koplugin$") ~= nil
end

-- Recursive scan of the library root. Supported documents only, no
-- metadata extraction: sorting is by filename, covers load per row.
function Picker.scan(root, has_provider)
    local files = {}
    local function walk(dir)
        local ok, iter, state = pcall(lfs.dir, dir)
        if not ok then return end
        for name in iter, state do
            if name ~= "." and name ~= ".." then
                local path = (dir == "/" and "" or dir) .. "/" .. name
                local link = lfs.symlinkattributes(path, "mode")
                if link == "directory" and not isSkippedDir(name) then
                    walk(path)
                elseif link == "file" and has_provider(path) then
                    table.insert(files, path)
                end
            end
        end
    end
    walk(root)
    table.sort(files, function(a, b)
        local an = a:match("([^/]+)$"):lower()
        local bn = b:match("([^/]+)$"):lower()
        if an ~= bn then return an < bn end
        return a < b
    end)
    return files
end

-- Sorted names of the other collections a book belongs to, as one label.
function Picker.collectionsLabel(file, current, get_collections)
    local names = {}
    for name in pairs(get_collections(file)) do
        if name ~= current then
            table.insert(names, name)
        end
    end
    table.sort(names)
    if #names == 0 then return nil end
    return table.concat(names, ", ")
end

function Picker.show(manager)
    local collection_name = manager.booklist_menu and manager.booklist_menu.path
    local home = G_reader_settings:readSetting("home_dir")
    if not collection_name or not home or lfs.attributes(home, "mode") ~= "directory" then
        return false
    end
    local root = home:gsub("/+$", "")
    local files = Picker.scan(root == "" and "/" or root, function(path)
        return DocumentRegistry:hasProvider(path)
    end)
    if #files == 0 then
        UIManager:show(InfoMessage:new{ text = _("No books found in the home folder.") })
        return true
    end
    local selected = {}
    local items = {}
    for _i, file in ipairs(files) do
        local already = ReadCollection:isFileInCollection(file, collection_name)
        table.insert(items, {
            file = file,
            path = file,
            text = file:match("([^/]+)$"),
            is_file = true,
            dim = already or nil,
            _ckui_in_collection = already or nil,
            _ckui_no_more = true,
            _ckui_collections = Picker.collectionsLabel(file, collection_name, function(f)
                return ReadCollection:getCollectionsWithFile(f)
            end),
        })
    end
    local menu
    menu = BookList:new{
        name = "ckui_book_picker",
        _ckui_book_picker = true,
        _ckui_collection = collection_name,
        ui = manager.ui,
        _manager = manager,
        item_table = items,
        onMenuSelect = function(_self, item)
            if item._ckui_in_collection then return end
            if selected[item.file] then
                selected[item.file] = nil
                item.dim = nil
            else
                selected[item.file] = true
                item.dim = true
            end
            menu:updateItems(nil, true)
        end,
        onMenuHold = function(_self, item)
            menu:onMenuSelect(item)
        end,
    }
    menu.close_callback = function() UIManager:close(menu) end
    menu._ckui_apply = function()
        local pending, first = {}, nil
        for file in pairs(selected) do
            if lfs.attributes(file, "mode") == "file"
                    and not ReadCollection:isFileInCollection(file, collection_name) then
                pending[file] = true
                first = first or file
            end
        end
        if first then
            local added = ReadCollection:addItemsMultiple(pending, { [collection_name] = true })
            if added > 0 then
                manager.updated_collections[collection_name] = true
                manager.files_updated = manager.show_mark
                manager:updateItemTable(nil, first)
            end
        end
        UIManager:close(menu)
    end
    UIManager:show(menu)
    return true
end

-- The stock dialog is built inside showCollDialog with local buttons.
-- Capture it the same way Toolbar.present does, swap the one callback,
-- then hand the dialog on so present/restyle still see it. On any
-- mismatch the stock PathChooser stays untouched.
function Picker.install()
    if Picker.installed then return end
    Picker.installed = true
    local orig = FileManagerCollection.showCollDialog
    FileManagerCollection.showCollDialog = function(manager, ...)
        local captured
        local orig_show = UIManager.show
        UIManager.show = function(um, widget, ...)
            if not captured and getmetatable(widget) == ButtonDialog then
                captured = widget
                return
            end
            return orig_show(um, widget, ...)
        end
        local ok, err = pcall(orig, manager, ...)
        UIManager.show = orig_show
        if not ok then error(err, 0) end
        if not captured then return end
        local label = _("Add a book to collection")
        local matches = {}
        for _i, row in ipairs(captured.buttons or {}) do
            for _j, button in ipairs(row) do
                if button.text == label and button.callback then
                    table.insert(matches, button)
                end
            end
        end
        if #matches == 1 then
            local stock = matches[1].callback
            matches[1].callback = function()
                local home = G_reader_settings:readSetting("home_dir")
                if not manager.booklist_menu or not manager.booklist_menu.path or not home
                        or lfs.attributes(home, "mode") ~= "directory" then
                    stock()
                    return
                end
                UIManager:close(captured)
                Picker.show(manager)
            end
        end
        UIManager:show(captured)
    end
end

return Picker
