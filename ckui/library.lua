local Blitbuffer = require("ffi/blitbuffer")
local BookList = require("ui/widget/booklist")
local DataStorage = require("datastorage")
local Device = require("device")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local ImageWidget = require("ui/widget/imagewidget")
local InputContainer = require("ui/widget/container/inputcontainer")
local LineWidget = require("ui/widget/linewidget")
local OverlapGroup = require("ui/widget/overlapgroup")
local RenderImage = require("ui/renderimage")
local Size = require("ui/size")
local Toolbar = require("ckui/toolbar")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Widget = require("ui/widget/widget")
local _ = require("gettext")
local CenterContainer = require("ui/widget/container/centercontainer")
local Epub = require("ckui/epub")
local DocSettings = require("docsettings")
local FileChooser = require("ui/widget/filechooser")
local ffiUtil = require("ffi/util")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local md5 = require("ffi/sha2").md5
local sort = require("sort")
local time = require("ui/time")
local util = require("util")
local Backup = require("ckui/backup")
local BookMenu = require("ckui/bookmenu")
local Common = require("ckui/common")
local T = ffiUtil.template
local Screen = Device.screen
local Dates = Common.Dates
local Gray = Common.Gray
local Progress = Common.Progress
local KindleFonts = Common.Fonts
local U = Common.U

local ICONS = debug.getinfo(1, "S").source:match("^@(.*)/ckui/library%.lua$") .. "/icons"
local CACHE_DIR = DataStorage:getDataDir() .. "/cache/ckui"
local READING_MARKER = CACHE_DIR .. "/reading"
local INTERRUPTED = "interrupted"
local MAX_INTERRUPTIONS = 2
local MAX_IMAGES = 48
local NOTICE_AFTER = 3
local FLUSH_EVERY = 20
local EBOOK_FORMATS = {
    -- Only used to decide cover-thumbnail trimming; this plugin does not
    -- register document providers and does not change which files KOReader
    -- can open (AZW3/KFX/DRM books remain unsupported by KOReader itself).
    epub = true, epub3 = true, mobi = true, azw = true, prc = true, fb2 = true,
}
local IMAGE_FORMATS = {
    bmp = true, gif = true, jpeg = true, jpg = true, jxl = true, png = true, svg = true, tif = true, tiff = true,
    webp = true,
}
local MAX_IMAGE_BYTES = 32 * 1024 * 1024
local THUMB_H = 640
local DETAILS = "details"
local DETAILS_VERSION = 2
local VIEW = "ckui_library_view"
local GROUP_SERIES = "ckui_group_series"
local SORT_FIRST = "ckui_sort_first"
local SORT_SECOND = "ckui_sort_second"
local HISTORY_FILTER = "ckui_history_filter"
local GRID = "grid"
local LIST = "list"
local GRID_COLUMNS = 3
local GRID_ASPECT = 1.5
local PAGER_SCALE = 1.6
local PAGER_FONT = math.floor(13 * PAGER_SCALE + 0.5)
local PAGER_DOTS_FONT = math.floor(9 * PAGER_SCALE + 0.5)

local PAGER_DROP = 6
local PAGER_REACH = 40
local FLAG = { w = 37, body = 29, point = 10, inset = 7, font = 14 }

local function P(units)
    return U.ceil(units * PAGER_SCALE)
end
local BLACK = Blitbuffer.COLOR_BLACK
local WHITE = Blitbuffer.COLOR_WHITE

local Books = {}

local Library = {
    GROUP_SERIES = GROUP_SERIES,
    GRID = GRID,
    LIST = LIST,
    Books = Books,
    SORTS = {
        { id = "ckui_title", text = _("Title") },
        { id = "ckui_author", text = _("Author (surname)") },
    },
}

local Rows = {
    ROW_HEIGHT = 92,
    HISTORY_ROW_HEIGHT = 114.1,
    PICK_ROW_HEIGHT = 56,
    UP_ROW_HEIGHT = Toolbar.BACK_ROW_HEIGHT,
}

local db
local images = {}
local image_order = {}
local flush_scheduled = false
local unsaved = 0
local pending = {}

local function mtime(file)
    return lfs.attributes(file, "modification")
end

local function isDocument(file)
    local ext = file:match("%.([^./]+)$")
    return ext ~= nil and not EBOOK_FORMATS[ext:lower()]
end

local function isImage(file)
    local ext = file:match("%.([^./]+)$")
    return ext ~= nil and IMAGE_FORMATS[ext:lower()] == true
end

Library.isImage = isImage

local function renderImage(file)
    local size = lfs.attributes(file, "size")
    if not size or size > MAX_IMAGE_BYTES then return end
    return RenderImage:renderImageFile(file, false)
end

local function newEntry(file)
    return { mtime = mtime(file), thumb_h = THUMB_H, trimmed = isDocument(file) or nil, image = isImage(file) or nil }
end

local function skipInterrupted()
    local marker = io.open(READING_MARKER, "r")
    if not marker then return end
    local file = marker:read("*a")
    marker:close()
    os.remove(READING_MARKER)
    if not file or file == "" then return end
    local interrupted = db:readSetting(INTERRUPTED, {})
    interrupted[file] = (interrupted[file] or 0) + 1
    if interrupted[file] >= MAX_INTERRUPTIONS then
        local entry = newEntry(file)
        db:saveSetting(file, entry)
        db:readSetting(DETAILS, {})[file] = {
            mtime = entry.mtime, first_author = false, series = false, version = DETAILS_VERSION,
        }
        interrupted[file] = nil
        logger.warn("Books: giving up on", file, "after repeated interruptions")
    end
    db:flush()
end

local function open()
    if not db then
        util.makePath(CACHE_DIR)
        db = Common.State.open(CACHE_DIR .. "/books.lua")
        skipInterrupted()
    end
    return db
end

local function startReading(file)
    local marker = io.open(READING_MARKER, "w")
    if marker then
        marker:write(file)
        marker:close()
    end
end

local function doneReading()
    os.remove(READING_MARKER)
end

local function blank(bb, x, y)
    local c = bb:getPixel(x, y):getColor8A()
    return c.alpha < 128 or c.a > 235
end

local function trimMargins(bb)
    local w, h = bb:getWidth(), bb:getHeight()
    local function rowBlank(y)
        for x = 0, w - 1 do
            if not blank(bb, x, y) then return false end
        end
        return true
    end
    local function colBlank(x, top, bottom)
        for y = top, bottom do
            if not blank(bb, x, y) then return false end
        end
        return true
    end
    local top, bottom = 0, h - 1
    while top < bottom and rowBlank(top) do top = top + 1 end
    while bottom > top and rowBlank(bottom) do bottom = bottom - 1 end
    local left, right = 0, w - 1
    while left < right and colBlank(left, top, bottom) do left = left + 1 end
    while right > left and colBlank(right, top, bottom) do right = right - 1 end
    if top == 0 and left == 0 and bottom == h - 1 and right == w - 1 then return bb end
    if right - left < 8 or bottom - top < 8 then return bb end
    local trimmed = Blitbuffer.new(right - left + 1, bottom - top + 1, bb:getType())
    trimmed:blitFrom(bb, 0, 0, left, top, right - left + 1, bottom - top + 1)
    bb:free()
    return trimmed
end

function Books.peek(file)
    return open():readSetting(file)
end

function Books.get(file)
    local entry = open():readSetting(file)
    if entry and entry.mtime == mtime(file) and entry.thumb_h == THUMB_H and (entry.trimmed or not isDocument(file))
            and (entry.image or not isImage(file)) then
        return entry
    end
end

local function readProps(ui, file)
    local info = ui and ui.bookinfo
    if not info then return end
    local ok, props = pcall(info.getDocProps, info, file, nil, false)
    if not (ok and props) then return end
    local authors = props.authors and props.authors:gsub("\n", ", ")
    local first_author = props.authors and props.authors:match("[^\n&;]*[^\n&;%s][^\n&;]*")
    return props.display_title or props.title, authors, first_author, props.series, props.series_index
end

local function customProps(file)
    local path = DocSettings:findCustomMetadataFile(file)
    return path and DocSettings.openSettingsFile(path):readSetting("custom_props") or {}
end

local function seriesFields(file, series, index)
    local read, own_series, own_index = Epub.series(file)
    if read then
        series, index = own_series, own_index
    end
    local custom = customProps(file)
    if custom.series ~= nil then series = custom.series end
    if custom.series_index ~= nil then index = custom.series_index end
    series = type(series) == "string" and series:match("^%s*(.-)%s*$") or ""
    return series ~= "" and series or nil, tonumber(index)
end

local function scheduleFlush()
    if flush_scheduled then return end
    flush_scheduled = true
    UIManager:nextTick(function()
        flush_scheduled = false
        unsaved = 0
        open():flush()
    end)
end

local function noteProgress()
    unsaved = unsaved + 1
    if unsaved % FLUSH_EVERY == 0 then
        open():flush()
    end
    scheduleFlush()
end

local function isCurrent(entry, stamp)
    return entry ~= nil and entry.mtime == stamp and entry.version == DETAILS_VERSION
end

local function knownDetails(file)
    local entry = open():readSetting(DETAILS, {})[file]
    if isCurrent(entry, mtime(file)) then
        return entry
    end
end

function Books.details(ui, file)
    local all = open():readSetting(DETAILS, {})
    local stamp = mtime(file)
    local entry = all[file]
    if isCurrent(entry, stamp) then
        if Books.get(file) == nil then
            Books.extract(ui, file, entry)
            noteProgress()
        end
        return entry
    end
    startReading(file)
    local title, authors, first_author, series, series_index
    if not isImage(file) then
        title, authors, first_author, series, series_index = readProps(ui, file)
        series, series_index = seriesFields(file, series, series_index)
    end
    entry = {
        mtime = stamp,
        version = DETAILS_VERSION,
        title = title,
        authors = authors,
        first_author = first_author or false,
        series = series or false,
        series_index = series_index,
    }
    doneReading()
    all[file] = entry
    if Books.get(file) == nil then
        Books.extract(ui, file, entry)
    end
    noteProgress()
    return entry
end

function Books.describe(file)
    local details = knownDetails(file) or Books.get(file)
    if not (details and details.title and details.title ~= "") then return end
    if details.authors and details.authors ~= "" then
        return details.title .. " - " .. details.authors
    end
    return details.title
end

function Books.ready(file)
    return knownDetails(file) ~= nil and Books.get(file) ~= nil
end

-- Fork: cache details/covers for any displayed book, regardless of
-- home_dir; only skip plugin/sidecar/data folders.
function Books.tracked(path)
    if path:find("%.koplugin/") or path:find("%.sdr/") then return false end
    local data_dir = ffiUtil.realpath(DataStorage:getDataDir())
    local real = ffiUtil.realpath(path) or path
    return data_dir == nil or not (real == data_dir or real:sub(1, #data_dir + 1) == data_dir .. "/")
end

-- Fork: no library-wide scan/preload. Details and covers are read lazily,
-- only for books in the folder currently being displayed/sorted, and are
-- stored only in the plugin's own cache (cache/ckui).
function Books.loadVisible(ui, files)
    for _i, file in ipairs(files) do
        local ok, problem = pcall(Books.details, ui, file)
        if not ok then
            logger.warn("Books: details failed for", file, problem)
        end
    end
    open():flush()
end

local function coverPath(file)
    return CACHE_DIR .. "/" .. md5(file) .. ".png"
end

local function saveThumb(file, bb, image)
    local scale = math.min(1, THUMB_H / math.max(1, bb:getHeight()))
    local thumb = RenderImage:scaleBlitBuffer(bb,
        math.max(1, math.floor(bb:getWidth() * scale)), math.max(1, math.floor(bb:getHeight() * scale)), true)
    if isDocument(file) and not image then
        thumb = trimMargins(thumb)
    end
    local written = thumb:writeToFile(coverPath(file), "png")
    thumb:free()
    return written
end

function Books.extract(ui, file, details)
    local entry = newEntry(file)
    local info = ui and ui.bookinfo
    startReading(file)
    local image = isImage(file)
    if details then
        entry.title, entry.authors = details.title, details.authors
    elseif not image and Books.tracked(file) then
        entry.title, entry.authors = readProps(ui, file)
    end
    local ok_cover, bb
    if image then
        ok_cover, bb = pcall(renderImage, file)
    elseif info then
        ok_cover, bb = pcall(info.getCoverImage, info, nil, file)
    end
    if ok_cover and bb then
        local saved, written = pcall(saveThumb, file, bb, image)
        if saved and written then
            entry.cover = true
        elseif not saved then
            logger.warn("Books: thumbnail failed for", file, written)
        end
    elseif ok_cover == false then
        logger.warn("Books: cover failed for", file, bb)
    end
    doneReading()
    images[file] = nil
    open():saveSetting(file, entry)
    if not details then
        open():flush()
    end
    return entry
end

function Books.forget(file)
    local store = open()
    store:delSetting(file)
    store:readSetting(DETAILS, {})[file] = nil
    images[file] = nil
    os.remove(coverPath(file))
    scheduleFlush()
end

local function remember(file, key, bb)
    images[file] = images[file] or {}
    images[file][key] = bb
    table.insert(image_order, { file = file, key = key })
    while #image_order > MAX_IMAGES do
        local oldest = table.remove(image_order, 1)
        if images[oldest.file] then
            images[oldest.file][oldest.key] = nil
        end
    end
end

function Books.cover(file, w, h)
    local entry = Books.get(file)
    if not (entry and entry.cover) then return end
    local key = w .. "x" .. h
    local cached = images[file] and images[file][key]
    if cached then
        return cached
    end
    local ok, bb = pcall(RenderImage.renderImageFile, RenderImage, coverPath(file))
    if not (ok and bb) then return end
    local scale = math.min(w / bb:getWidth(), h / bb:getHeight())
    local scaled = RenderImage:scaleBlitBuffer(bb,
        math.floor(bb:getWidth() * scale), math.floor(bb:getHeight() * scale), true)
    remember(file, key, scaled)
    return scaled
end

local image_folder

local function onlyImages(items)
    local count = 0
    for _i, item in ipairs(items) do
        if item.is_file then
            if not (item.path and isImage(item.path)) then return false end
            count = count + 1
        end
    end
    return count > 0
end

local function noteFolder(path, items)
    if image_folder and image_folder.path == path then return end
    image_folder = onlyImages(items) and { path = path, view = GRID } or nil
end

function Library.view(path)
    if path and image_folder and image_folder.path == path then
        return image_folder.view
    end
    return G_reader_settings:readSetting(VIEW) == GRID and GRID or LIST
end

function Library.setView(view, path)
    if path and image_folder and image_folder.path == path then
        image_folder.view = view
        return
    end
    G_reader_settings:saveSetting(VIEW, view)
end

function Library.isGrid(menu)
    return menu.name == "filemanager" and Library.view(menu.path) == GRID
end

local function titleKey(title)
    local key = title:lower():gsub("^%s+", "")
    key = key:gsub("^the%s+", "")
    key = key:gsub("^an?%s+", "")
    return key
end

local function toSet(words)
    local set = {}
    for _i, word in ipairs(words) do
        set[word] = true
        set[word .. "."] = true
    end
    return set
end

local PREFIXES = toSet{ "mr", "mrs", "ms", "dr", "prof", "sir", "dame", "rev" }
local SUFFIXES = toSet{ "jr", "sr", "junior", "senior", "i", "ii", "iii", "iv", "phd", "ph.d", "md", "m.d", "esq" }
local COPYWORDS = toSet{
    "agency", "corporation", "company", "co", "council", "committee", "inc", "institute", "national", "society",
    "club", "team", "software", "games", "entertainment", "media", "studios", "press", "publishing", "staff",
    "anonymous", "various",
}
local PARTICLES = toSet{
    "da", "das", "de", "del", "della", "den", "der", "di", "do", "dos", "du", "la", "le", "st", "ten", "ter",
    "van", "von", "bin", "ibn",
}

local function surnameFirst(author)
    local name = author:gsub("%b()", ""):gsub("%b[]", ""):match("^%s*(.-)%s*$")
    if name:find(",") then
        local head, tail = name:match("^(.*),%s*(%S+)$")
        if not (tail and SUFFIXES[tail:lower()]) then return name end
        if head:find(",") then return head .. " " .. tail end
        name = head .. " " .. tail
    end
    local tokens, lower = {}, {}
    for word in name:gmatch("%S+") do
        table.insert(tokens, word)
        lower[#tokens] = word:lower()
        if COPYWORDS[lower[#tokens]] then return name end
    end
    if #tokens < 2 then return tokens[1] end
    local first, last = 1, #tokens
    while first < last and PREFIXES[lower[first]] do first = first + 1 end
    while last > first and SUFFIXES[lower[last]] do last = last - 1 end
    local start = last
    while start - 1 > first and PARTICLES[lower[start - 1]] do start = start - 1 end
    local key = table.concat(tokens, " ", start, last)
    if start > first then key = key .. ", " .. table.concat(tokens, " ", first, start - 1) end
    if last < #tokens then key = key .. " " .. table.concat(tokens, " ", last + 1) end
    return key
end

local function authorKey(author)
    local key = author and surnameFirst(author)
    return key and key:lower() or nil
end

local function setKeys(item, details)
    item.ckui_title = titleKey(details.title or item.text:gsub("%.[^.]+$", ""))
    item.ckui_author = authorKey(details.first_author)
end

local function readPending()
    if not pending[1] then return end
    local batch = pending
    pending = {}
    local files, seen = {}, {}
    for _i, entry in ipairs(batch) do
        if not seen[entry.file] then
            seen[entry.file] = true
            table.insert(files, entry.file)
        end
    end
    Books.loadVisible(batch[1].ui, files)
    for _i, entry in ipairs(batch) do
        setKeys(entry.item, knownDetails(entry.file) or {})
    end
end

local function attachKeys(item, ui)
    local file = item.path or item.file
    local details
    if file and ui and ui.bookinfo and Books.tracked(file) then
        details = knownDetails(file)
        if not (details and Books.get(file)) then
            if not pending[1] then
                UIManager:nextTick(readPending)
            end
            table.insert(pending, { item = item, ui = ui, file = file })
        end
    end
    setKeys(item, details or {})
end

local function byKey(key)
    return function(cache)
        local natsort
        natsort, cache = sort.natsort_cmp(cache)
        local reverse = G_reader_settings:isTrue("reverse_collate")
        return function(a, b)
            if pending[1] then
                readPending()
            end
            local ka, kb = a[key], b[key]
            if ka == nil or kb == nil then
                if ka ~= kb then
                    return (kb == nil) ~= reverse
                end
            elseif ka ~= kb then
                return natsort(ka, kb)
            end
            return natsort(a.ckui_title or "", b.ckui_title or "")
        end, cache
    end
end

local folder_matches
local hasMatchingBookIn

local function scanForMatch(chooser, folder, show_dir)
    local ok, iter, dir_obj = pcall(lfs.dir, folder)
    if not ok then return false end
    for name in iter, dir_obj do
        if name ~= "." and name ~= ".." and (FileChooser.show_hidden or not util.stringStartsWith(name, ".")) then
            local path = folder .. "/" .. name
            local mode = lfs.attributes(path, "mode")
            if mode == "file" and not util.stringStartsWith(name, "._") and chooser:show_file(name, path) then
                return true
            end
            if mode == "directory" and show_dir(chooser, name) and hasMatchingBookIn(chooser, path, show_dir) then
                return true
            end
        end
    end
    return false
end

local function hasMatchingBook(chooser, folder, show_dir)
    if not folder_matches then
        folder_matches = {}
        UIManager:nextTick(function() folder_matches = nil end)
    end
    local key = ffiUtil.realpath(folder) or folder
    if folder_matches[key] == nil then
        folder_matches[key] = false
        folder_matches[key] = scanForMatch(chooser, folder, show_dir)
    end
    return folder_matches[key]
end

hasMatchingBookIn = hasMatchingBook

local Series = {}

function Library.groupsSeries()
    return G_reader_settings:isTrue(GROUP_SERIES)
end

function Library.inSeries(chooser)
    return chooser._ckui_series ~= nil
end

function Series.key(menu)
    local inside = menu._ckui_series
    return inside and menu.path .. "//" .. inside.key or menu.path
end

function Series.byIndex(a, b)
    if a.index ~= b.index then
        if a.index == nil or b.index == nil then return b.index == nil end
        return a.index < b.index
    end
    return a.at < b.at
end

function Series.groups(items)
    local groups, owner = {}, {}
    for at, item in ipairs(items) do
        local details = item.is_file and knownDetails(item.path)
        if details and details.series then
            local key = (details.series:lower():gsub("%s+", " "))
            local group = groups[key]
            if not group then
                group = { key = key, name = details.series, at = at, files = {} }
                groups[key] = group
            end
            owner[item] = group
            table.insert(group.files, { item = item, index = details.series_index, at = at, authors = details.authors })
        end
    end
    for _key, group in pairs(groups) do
        table.sort(group.files, Series.byIndex)
        group.authors = group.files[1].authors
        for i, member in ipairs(group.files) do
            group.files[i] = member.item
        end
    end
    return groups, owner
end

function Series.listing(path, group)
    local items = { { text = group.name, path = path .. "/..", is_go_up = true } }
    table.move(group.files, 1, #group.files, 2, items)
    return items
end

function Series.readingOrder(items)
    local owner = select(2, Series.groups(items))
    local ordered = {}
    for at, item in ipairs(items) do
        local own = owner[item]
        if not (own and #own.files > 1) then
            table.insert(ordered, item)
        elseif own.at == at then
            table.move(own.files, 1, #own.files, #ordered + 1, ordered)
        end
    end
    return ordered
end

function Series.isOwnSort(id)
    for _i, entry in ipairs(Library.SORTS) do
        if entry.id == id then return true end
    end
    return false
end

function Series.sortByName(chooser, arranged)
    local collate, id = chooser:getCollate()
    if not Series.isOwnSort(id) then return end
    local first = 1
    while arranged[first] and not (arranged[first].is_file or arranged[first]._ckui_series) do
        first = first + 1
    end
    local entries = table.move(arranged, first, #arranged, 1, {})
    table.sort(entries, chooser:getSortingFunction(collate, G_reader_settings:isTrue("reverse_collate")))
    table.move(entries, 1, #entries, first, arranged)
end

function Series.arrange(chooser, path, items, listing)
    local groups, owner = {}, {}
    if Library.groupsSeries() then
        groups, owner = Series.groups(items)
    end
    local inside = chooser._ckui_series
    if inside and inside.path ~= path then
        inside = nil
    end
    if not inside and Series.reopening and Series.reopening.path == path then
        inside = Series.reopening
    end
    if not inside and listing.focus and Series.last and Series.last.path == path then
        for item, group in pairs(owner) do
            if item.path == listing.focus then
                inside = group.key == Series.last.key and Series.last or nil
                break
            end
        end
    end
    local group = inside and groups[inside.key]
    chooser._ckui_series = group and inside or nil
    if group then
        inside.name = group.name
        inside.group = group
        return Series.listing(path, group)
    end
    local arranged, grouped, focused = {}, false, nil
    for at, item in ipairs(items) do
        local own = owner[item]
        if not (own and #own.files > 1) then
            table.insert(arranged, item)
        else
            if own.at == at then
                table.insert(arranged, {
                    text = own.name,
                    ckui_title = titleKey(own.name),
                    ckui_author = own.files[1].ckui_author,
                    _ckui_series = own,
                })
                grouped = true
            end
            if item.path == listing.focus then
                focused = own
            end
        end
    end
    if grouped then
        Series.sortByName(chooser, arranged)
    end
    if focused then
        listing.match = { _ckui_series = focused }
    end
    return arranged
end

function Library.openSeries(chooser, group)
    chooser._ckui_series = { path = chooser.path, key = group.key, name = group.name }
    Series.last = chooser._ckui_series
    chooser.path_items[Series.key(chooser)] = nil
    chooser:refreshPath()
end

function Library.closeSeries(chooser)
    local first = chooser.item_table[2]
    chooser._ckui_series = nil
    Series.last = nil
    chooser.focused_path = first and first.path
    chooser:refreshPath()
end

function Library.listedFiles(menu)
    local files = {}
    for _i, item in ipairs(menu.item_table) do
        if item.is_file then
            table.insert(files, item.path)
        end
        for _i, member in ipairs(item._ckui_series and item._ckui_series.files or {}) do
            table.insert(files, member.path)
        end
    end
    return files
end

local function installListing()
    local genItemTableFromPath = FileChooser.genItemTableFromPath
    FileChooser.genItemTableFromPath = function(chooser, path)
        local items = genItemTableFromPath(chooser, path)
        if chooser.name == "filemanager" then
            noteFolder(path, items)
            if chooser._ckui_listing then
                items = Series.arrange(chooser, path, items, chooser._ckui_listing)
            end
        end
        if Series.reading_order then
            items = Series.readingOrder(items)
        end
        return items
    end
end

function Series.install()
    local refreshPath = FileChooser.refreshPath
    FileChooser.refreshPath = function(chooser)
        if chooser.name ~= "filemanager" then return refreshPath(chooser) end
        Screen:setWindowTitle(select(2, util.splitFilePathName(chooser.path)))
        local listing = { focus = chooser.focused_path }
        chooser.focused_path = nil
        chooser._ckui_listing = listing
        local ok, items = pcall(chooser.genItemTableFromPath, chooser, chooser.path)
        chooser._ckui_listing = nil
        if not ok then error(items, 0) end
        local match = listing.match or listing.focus and { path = listing.focus } or nil
        local number = chooser.path_items[Series.key(chooser)]
        chooser.itemnumber = number
        chooser:switchItemTable(nil, items, number, match)
    end
    local changeToPath = FileChooser.changeToPath
    FileChooser.changeToPath = function(chooser, ...)
        if chooser.name == "filemanager" then
            chooser._ckui_series = nil
            Series.last = nil
        end
        return changeToPath(chooser, ...)
    end
    local onMenuSelect = FileChooser.onMenuSelect
    FileChooser.onMenuSelect = function(chooser, item)
        if item._ckui_series then
            Library.openSeries(chooser, item._ckui_series)
            return true
        end
        if item.is_go_up and chooser._ckui_series then
            Library.closeSeries(chooser)
            return true
        end
        return onMenuSelect(chooser, item)
    end
    local onFolderUp = FileChooser.onFolderUp
    FileChooser.onFolderUp = function(chooser, ...)
        if chooser._ckui_series then
            Library.closeSeries(chooser)
            return true
        end
        return onFolderUp(chooser, ...)
    end
    local getNextOrPreviousFileInFolder = FileChooser.getNextOrPreviousFileInFolder
    FileChooser.getNextOrPreviousFileInFolder = function(chooser, ...)
        Series.reading_order = Library.groupsSeries()
        local ok, file = pcall(getNextOrPreviousFileInFolder, chooser, ...)
        Series.reading_order = false
        if not ok then error(file, 0) end
        return file
    end
    local FileManager = require("apps/filemanager/filemanager")
    for _i, name in ipairs({ "reinit", "rotate" }) do
        local rebuild = FileManager[name]
        FileManager[name] = function(fm, ...)
            Series.reopening = fm.file_chooser and fm.file_chooser._ckui_series
            local ok, err = pcall(rebuild, fm, ...)
            Series.reopening = nil
            if not ok then error(err, 0) end
        end
    end
    local selectAllFilesInFolder = FileChooser.selectAllFilesInFolder
    FileChooser.selectAllFilesInFolder = function(chooser, do_select)
        local selected = chooser.ui and chooser.ui.selected_files
        if do_select and selected then
            for _i, item in ipairs(chooser.item_table) do
                for _i, member in ipairs(item._ckui_series and item._ckui_series.files or {}) do
                    selected[member.path] = true
                end
            end
        end
        return selectAllFilesInFolder(chooser, do_select)
    end
end

local function activeCollection()
    local name = FileChooser.show_filter.collection
    if name and require("readcollection").coll[name] then
        return name
    end
end

local HISTORY_STATUSES = { "new", "reading", "abandoned", "complete", "deleted" }
local HISTORY_STATUS_SET = {}
for _i, status in ipairs(HISTORY_STATUSES) do
    HISTORY_STATUS_SET[status] = true
end

local function normalizeHistoryStatuses(statuses)
    if type(statuses) ~= "table" then return nil end
    local normalized, count = {}, 0
    for _i, status in ipairs(HISTORY_STATUSES) do
        if statuses[status] then
            normalized[status] = true
            count = count + 1
        end
    end
    if count == 0 or count == #HISTORY_STATUSES then return nil end
    return normalized
end

-- Stock KOReader stores a single history status in history_filter. Keep
-- that setting valid as a fallback (Finished when selected, otherwise the
-- first selected status, or "all") while the full multi-status selection
-- lives in our own ckui_* setting.
local function historyStockFilter(statuses)
    if statuses then
        if statuses.complete then return "complete" end
        for _i, status in ipairs(HISTORY_STATUSES) do
            if statuses[status] then return status end
        end
    end
    return "all"
end

local function saveHistoryStatuses(manager, statuses)
    statuses = normalizeHistoryStatuses(statuses)
    manager._ckui_history_statuses = statuses
    manager.filter = historyStockFilter(statuses)
    if statuses then
        G_reader_settings:saveSetting(HISTORY_FILTER, { statuses = statuses, stock = manager.filter })
    else
        G_reader_settings:delSetting(HISTORY_FILTER)
    end
    G_reader_settings:saveSetting("history_filter", manager.filter)
    return statuses
end

local function syncHistoryStatuses(manager)
    local saved = G_reader_settings:readSetting(HISTORY_FILTER)
    if manager.filter == nil then
        local statuses = type(saved) == "table" and normalizeHistoryStatuses(saved.statuses) or nil
        manager._ckui_history_statuses = statuses
        manager.filter = historyStockFilter(statuses)
        return statuses
    end
    if type(saved) == "table" then
        local statuses = normalizeHistoryStatuses(saved.statuses)
        if statuses and saved.stock == historyStockFilter(statuses) and manager.filter == saved.stock then
            manager._ckui_history_statuses = statuses
            return statuses
        end
    end
    -- No saved selection, or the stock single-status filter was changed
    -- outside Clean Kindle UI: adopt the stock value instead of
    -- resurrecting a stale multi-status selection.
    local statuses = HISTORY_STATUS_SET[manager.filter] and { [manager.filter] = true } or nil
    manager._ckui_history_statuses = statuses
    manager.filter = historyStockFilter(statuses)
    if saved ~= nil then
        saveHistoryStatuses(manager, statuses)
    end
    return statuses
end

local function installHistoryFilter()
    local FileManagerHistory = require("apps/filemanager/filemanagerhistory")
    if FileManagerHistory._ckui_history_filter then return end
    FileManagerHistory._ckui_history_filter = true

    local updateItemTable = FileManagerHistory.updateItemTable
    FileManagerHistory.updateItemTable = function(manager)
        local statuses = syncHistoryStatuses(manager)
        if statuses and not manager.statuses_fetched then
            manager:fetchStatuses(false)
        end
        return updateItemTable(manager)
    end

    local isItemMatch = FileManagerHistory.isItemMatch
    FileManagerHistory.isItemMatch = function(manager, item)
        local statuses = manager._ckui_history_statuses
        if not statuses then return isItemMatch(manager, item) end
        -- Reuse the stock search/collection matching; only the final
        -- single-status comparison is widened to the selected set.
        local filter = manager.filter
        manager.filter = statuses[item.status] and item.status or "__ckui_no_match__"
        local ok, result = pcall(isItemMatch, manager, item)
        manager.filter = filter
        if not ok then error(result, 0) end
        return result
    end

    local getBookListTitle = FileManagerHistory.getBookListTitle
    FileManagerHistory.getBookListTitle = function(manager, item_table)
        local title, subtitle = getBookListTitle(manager, item_table)
        local statuses = manager._ckui_history_statuses
        if statuses and not manager.search_string and not manager.selected_collections then
            local parts = {}
            for _i, status in ipairs(HISTORY_STATUSES) do
                if statuses[status] then
                    table.insert(parts, BookList.getBookStatusString(status))
                end
            end
            if #parts > 1 then
                subtitle = table.concat(parts, ", ")
            end
        end
        return title, subtitle
    end
end

local function installCollectionFilter()
    local show_file = FileChooser.show_file
    FileChooser.show_file = function(chooser, filename, fullpath)
        if not show_file(chooser, filename, fullpath) then return false end
        local name = chooser.name == "filemanager" and fullpath and activeCollection()
        return not name or require("readcollection"):isFileInCollection(fullpath, name)
    end
end

local function installFolderFilter()
    local getPathList = FileChooser.getPathList
    if not getPathList then return end
    FileChooser.getPathList = function(chooser, path, collate, dirs, files)
        if not (chooser.name == "filemanager" and (FileChooser.show_filter.status or activeCollection())) then
            return getPathList(chooser, path, collate, dirs, files)
        end
        local own, outer = rawget(chooser, "show_dir"), chooser._ckui_show_dir
        local show_dir = outer or chooser.show_dir
        chooser._ckui_show_dir = show_dir
        chooser.show_dir = function(self, name)
            return show_dir(self, name) and hasMatchingBook(self, path .. "/" .. name, show_dir)
        end
        local ok, err = pcall(getPathList, chooser, path, collate, dirs, files)
        chooser.show_dir = own
        chooser._ckui_show_dir = outer
        if not ok then error(err, 0) end
    end
end

function Library.install()
    if BookList.collates.ckui_title then return end
    installCollectionFilter()
    installHistoryFilter()
    installFolderFilter()
    installListing()
    Series.install()
    for order, entry in ipairs(Library.SORTS) do
        BookList.collates[entry.id] = {
            text = entry.text:lower(),
            menu_order = 200 + order,
            can_collate_mixed = false,
            item_func = attachKeys,
            init_sort_func = byKey(entry.id),
        }
    end
    -- Chained sort: first criterion, then second, chosen in the
    -- sort sheet and stored in ckui_sort_first/ckui_sort_second.
    -- Read-only: status/percent come from BookList's cache, dates
    -- from file attributes, so nothing is written to books.
    BookList.collates.ckui_chain = {
        text = _("chained sort"),
        menu_order = 199,
        can_collate_mixed = false,
        item_func = function(item, ui)
            attachKeys(item, ui)
            local info = BookList.getBookInfo(item.path)
            item.opened = info.been_opened
            item.ckui_status = info.been_opened and (info.status or "reading") or "new"
            item.ckui_percent = info.percent_finished or 0
        end,
        init_sort_func = function(cache)
            local natsort
            natsort, cache = sort.natsort_cmp(cache)
            local rank = { reading = 1, new = 2, abandoned = 3, complete = 4 }
            local opened_at = {}
            for _i, entry in ipairs(require("readhistory").hist or {}) do
                if entry.file and entry.time then opened_at[entry.file] = entry.time end
            end
            local function cmp(criterion, a, b)
                if criterion == "status" then
                    local ra, rb = rank[a.ckui_status] or 2, rank[b.ckui_status] or 2
                    if ra ~= rb then return ra < rb and -1 or 1 end
                elseif criterion == "added" then
                    local ma = a.attr and a.attr.modification or 0
                    local mb = b.attr and b.attr.modification or 0
                    if ma ~= mb then return ma > mb and -1 or 1 end
                elseif criterion == "opened" then
                    -- Real last-opened time from KOReader history;
                    -- file access time is polluted by cover scans.
                    local aa = opened_at[a.path] or 0
                    local ab = opened_at[b.path] or 0
                    if aa ~= ab then return aa > ab and -1 or 1 end
                elseif criterion == "percent" then
                    if a.ckui_percent ~= b.ckui_percent then
                        return (a.ckui_percent or 0) > (b.ckui_percent or 0) and -1 or 1
                    end
                elseif criterion == "author" then
                    if a.ckui_author ~= b.ckui_author then
                        if a.ckui_author == nil or b.ckui_author == nil then
                            return a.ckui_author ~= nil and -1 or 1
                        end
                        return natsort(a.ckui_author, b.ckui_author) and -1 or 1
                    end
                elseif criterion == "title" then
                    if a.ckui_title ~= b.ckui_title then
                        return natsort(a.ckui_title or "", b.ckui_title or "") and -1 or 1
                    end
                end
                return 0
            end
            local first = G_reader_settings:readSetting(SORT_FIRST) or "status"
            local second = G_reader_settings:readSetting(SORT_SECOND) or "added"
            -- Tie-breakers after the two chosen criteria. With
            -- Status + Last opened this gives reading books by last
            -- opened, then new books (never opened, so tied at 0)
            -- by date added, newest first.
            local chain, seen = {}, {}
            for _i, criterion in ipairs({ first, second, "opened", "added" }) do
                if not seen[criterion] then
                    seen[criterion] = true
                    table.insert(chain, criterion)
                end
            end
            return function(a, b)
                for _i, criterion in ipairs(chain) do
                    local result = cmp(criterion, a, b)
                    if result ~= 0 then return result < 0 end
                end
                return natsort(a.text or "", b.text or "")
            end, cache
        end,
    }
end

local function pagerHeight()
    local probe = TextWidget:new{ text = "0", face = U.face("cfont", PAGER_FONT) }
    local h = probe:getSize().h
    probe:free()
    return h + P(8)
end

local function isDeleted(entry)
    local file = entry.file
    return entry.dim and file ~= nil and lfs.attributes(file, "mode") ~= "file"
end

local function rowGeometry(h)
    local margin = math.floor(h * 0.06)
    local cover_h = math.min(h - 2 * margin, math.floor(U(150) / 0.72))
    local cover_w = math.floor(cover_h * 0.72)
    return cover_h, cover_w, U(21.27) + cover_w + math.floor(cover_h * 0.15)
end

local function isSelected(entry, menu)
    if menu and menu._ckui_tab == "pick" then
        local picked = menu._manager.selected_collections
        return picked ~= nil and picked[entry.name] == true
    end
    return entry.dim and not isDeleted(entry) or false
end

local function collectionSize(name)
    local count = 0
    for _i in pairs(require("readcollection").coll[name] or {}) do
        count = count + 1
    end
    return count
end

local function slotIcon(name, x, center_y, ratio)
    local size = U(21.27)
    local w = math.floor(size * (ratio or 1) + 0.5)
    return ImageWidget:new{
        original_in_nightmode = false,
        file = ICONS .. "/" .. name .. ".svg",
        width = w,
        height = size,
        alpha = true,
        overlap_offset = { x + math.floor((size - w) / 2), center_y - math.floor(size / 2) },
    }
end

local function checkMark(x, center_y)
    return slotIcon("selected", x, center_y)
end

function Series.picked(series, menu)
    local selected = menu.ui and menu.ui.selected_files
    local count = 0
    for _i, item in ipairs(selected and series.files or {}) do
        if selected[item.path] then count = count + 1 end
    end
    return count
end

local function addRowLines(row, w, h, pad, selected)
    local line = U.ceil(1)
    local full = selected or row.next_selected
    if not row.last or full then
        table.insert(row[1], LineWidget:new{
            dimen = Geom:new{ w = full and w or w - 2 * pad, h = line },
            background = Blitbuffer.COLOR_BLACK,
            overlap_offset = { full and 0 or pad, h - line },
        })
    end
    if selected and row.first then
        table.insert(row[1], LineWidget:new{
            dimen = Geom:new{ w = w, h = line },
            background = Blitbuffer.COLOR_BLACK,
            overlap_offset = { 0, 0 },
        })
    end
end

local function listenForTaps(row)
    local function range()
        local d = row.dimen
        if not (row.last and row.content_h) then return d end
        return Geom:new{ x = d.x, y = d.y, w = d.w, h = math.min(d.h, row.content_h) }
    end
    row.ges_events = {
        TapSelect = { GestureRange:new{ ges = "tap", range = range } },
        HoldSelect = { GestureRange:new{ ges = "hold", range = range } },
    }
end

local function readState(file)
    if isImage(file) then return end
    local info = BookList.getBookInfo(file)
    if not info.been_opened then return end
    if info.status == "complete" then return 100 end
    if info.percent_finished then return math.floor(info.percent_finished * 100) end
end

local function tag(text)
    return FrameContainer:new{
        background = Blitbuffer.COLOR_BLACK,
        bordersize = 0,
        radius = U(0.8),
        padding = 0,
        padding_left = U(6.4),
        padding_right = U(6.4),
        padding_top = 0,
        padding_bottom = 0,
        TextWidget:new{
            text = text,
            face = U.face(KindleFonts.found.ui_heavy or "cfont", 14),
            bold = KindleFonts.found.ui_heavy == nil,
            fgcolor = Blitbuffer.COLOR_WHITE,
        },
    }
end

local function barWidth(file, text_w, title_face)
    local probe = TextWidget:new{ text = "abcdef", face = title_face, bold = true }
    local min_w = probe:getSize().w
    probe:free()
    local max_w = math.floor(text_w * 0.5)
    local pages = BookList.getBookInfo(file).pages
    if not pages or pages <= 0 then return max_w end
    local t = math.max(0, math.min(1, pages / 1000))
    return math.floor(min_w + (max_w - min_w) * t)
end

local function fileType(file)
    local ext = file:match("%.([^./]+)$")
    if ext and not EBOOK_FORMATS[ext:lower()] then
        return ext:upper()
    end
end

local ProgressBar = Widget:extend{
    width = nil,
    height = nil,
    percentage = 0,
}

function ProgressBar:getSize()
    return Geom:new{ w = self.width, h = self.height }
end

function ProgressBar:paintTo(bb, x, y)
    local radius = math.floor(self.height / 2)
    bb:paintRoundedRect(x, y, self.width, self.height, Progress.TRACK, radius)
    local fill = math.floor(self.width * self.percentage)
    if fill > 0 then
        bb:paintRoundedRect(x, y, math.max(fill, self.height), self.height, Progress.FILL, radius)
    end
end

local function relative(w, px)
    return math.floor(w * px / 292 + 0.5)
end

local function stackLines(w)
    local stroke = math.max(U.ceil(1), relative(w, 4))
    local gap = math.max(U.ceil(1), relative(w, 5))
    return { stroke = stroke, gap = gap, h = 2 * (stroke + gap) }
end

local function paintStack(bb, x, y, w, lines)
    local color = Blitbuffer.Color8(0x66)
    local outer = math.floor(w * 0.03)
    local inner = math.floor(w * 0.015)
    bb:paintRect(x + outer, y, w - 2 * outer, lines.stroke, color)
    bb:paintRect(x + inner, y + lines.stroke + lines.gap, w - 2 * inner, lines.stroke, color)
end

local Stack = Widget:extend{
    lines = nil,
}

function Stack:getSize()
    local size = self[1]:getSize()
    return Geom:new{ w = size.w, h = size.h + self.lines.h }
end

function Stack:paintTo(bb, x, y)
    paintStack(bb, x, y, self[1]:getSize().w, self.lines)
    self[1]:paintTo(bb, x, y + self.lines.h)
end

function Stack:free()
    if self[1].free then self[1]:free() end
end

local Tile = Widget:extend{
    width = nil,
    height = nil,
    name = nil,
    font_size = 7,
}

function Tile:init()
    local w = self.width
    self.lines = stackLines(w)
    self.border = Size.border.thin
    self.frame_y = self.lines.h
    local frame_h = self.height - self.frame_y
    self.header_h = math.floor(frame_h * 0.3)
    local icon_h = math.max(U(10), math.floor(frame_h * 0.1))
    self.icon = ImageWidget:new{
        original_in_nightmode = false,
        file = ICONS .. (self.has_books and "/collections.svg" or "/folder-open.svg"),
        width = icon_h,
        height = icon_h,
        alpha = true,
    }
    self.inset = math.max(U(3), relative(w, 11))
    if self.name then
        self.label = TextBoxWidget:new{
            text = self.name,
            face = U.face("cfont", self.font_size),
            bold = true,
            bgcolor = Blitbuffer.Color8(0xCC),
            width = w - 2 * self.inset,
            height = math.floor(frame_h * 0.45),
            height_adjust = true,
            height_overflow_show_ellipsis = true,
        }
    end
end

function Tile:getSize()
    return Geom:new{ w = self.width, h = self.height }
end

function Tile:paintTo(bb, x, y)
    local w, h = self.width, self.height
    paintStack(bb, x, y, w, self.lines)
    local fy = y + self.frame_y
    local fh = h - self.frame_y
    local b = self.border
    bb:paintRect(x, fy, w, fh, Blitbuffer.Color8(0x88))
    bb:paintRect(x + b, fy + b, w - 2 * b, fh - 2 * b, Blitbuffer.COLOR_WHITE)
    bb:paintRect(x + b, fy + self.header_h, w - 2 * b, fh - self.header_h - b, Blitbuffer.Color8(0xCC))
    local icon_size = self.icon:getSize()
    self.icon:paintTo(bb, x + self.inset, fy + math.floor((self.header_h - icon_size.h) / 2))
    if self.label then
        self.label:paintTo(bb, x + self.inset, fy + self.header_h + math.floor(self.inset / 2))
    end
end

function Tile:free()
    self.icon:free()
    if self.label then self.label:free() end
end

local function folderMandatory(menu, entry)
    if entry.is_go_up or entry._ckui_counted then return entry.mandatory end
    if entry.mandatory and not entry.folder then return entry.mandatory end
    local path = entry.path or entry.folder
    local fm = require("apps/filemanager/filemanager").instance
    local fc = (menu.ui and menu.ui.file_chooser) or (fm and fm.file_chooser)
    if not fc or not path then return end
    local ok, dirs, files = pcall(fc.getList, fc, path)
    if not ok or not dirs then return end
    entry.mandatory = #dirs .. " \u{F114} " .. #files .. " \u{F016}"
    entry._ckui_counted = true
    return entry.mandatory
end

local function placeholder(title, w, h, bg)
    local border = Size.border.thin
    local inner_w, inner_h = w - 2 * border, h - 2 * border
    local label = TextBoxWidget:new{
        bgcolor = bg,
        text = title,
        face = U.face("cfont", math.max(7, math.min(14, math.floor(7 * w / U(53))))),
        bold = true,
        width = inner_w - 2 * U(4),
        height = inner_h - 2 * U(4),
        height_overflow_show_ellipsis = true,
        height_adjust = true,
        alignment = "center",
    }
    label.overlap_offset = { U(4),
        math.max(U(4), math.floor(inner_h / 3 - label:getSize().h / 2)) }
    return FrameContainer:new{
        bordersize = border,
        color = Gray.outline,
        padding = 0,
        OverlapGroup:new{
            dimen = Geom:new{ w = inner_w, h = inner_h },
            label,
        },
    }
end

local function bookTitle(entry, cached)
    local title = cached and cached.title or entry.text:gsub("%.[^.]+$", "")
    local file = entry.file or entry.path
    local ext = file and isDocument(file) and file:match("%.([^./]+)$")
    if ext and title:sub(-#ext - 1):lower() ~= "." .. ext:lower() then
        return title .. "." .. ext
    end
    return title
end

local function coverImage(file, w, h, framed)
    local border = (framed or isDocument(file)) and Size.border.thin or 0
    local bb = Books.cover(file, w - 2 * border, h - 2 * border)
    if not bb then return end
    local image = ImageWidget:new{ image = bb, image_disposable = false }
    if border == 0 then return image end
    return FrameContainer:new{
        bordersize = border,
        color = Gray.outline,
        padding = 0,
        image,
    }
end

local function fileIcon(w, h)
    local border = Size.border.thin
    local size = math.floor(math.min(w, h) * 0.4)
    return FrameContainer:new{
        bordersize = border,
        color = Gray.outline,
        padding = 0,
        CenterContainer:new{
            dimen = Geom:new{ w = w - 2 * border, h = h - 2 * border },
            ImageWidget:new{
                original_in_nightmode = false,
                file = ICONS .. "/document.svg",
                width = size,
                height = size,
                alpha = true,
            },
        },
    }
end

local function bookCover(file, title, cached, w, h, bg, box_h, framed)
    local image = cached and coverImage(file, w, h, framed)
    if image then return image end
    if cached and Books.tracked(file) then return placeholder(title, w, box_h or h, bg) end
    return fileIcon(w, box_h or h)
end

function Series.cover(series, w, h, bg, box_h, framed)
    local first = series.files[1]
    local cached = Books.get(first.path)
    local lines = stackLines(w)
    local cover = bookCover(first.path, bookTitle(first, cached), cached, w, h - lines.h, bg, box_h and box_h - lines.h, framed)
    return Stack:new{ lines = lines, cover }, cached == nil
end

local Row = InputContainer:extend{
    entry = nil,
    menu = nil,
    dimen = nil,
    show_parent = nil,
}

function Row:init()
    local entry = self.entry
    local series = entry._ckui_series
    self.file = series and series.files[1].path or entry.file or entry.path or entry.folder
    local is_book = not series and (entry.file ~= nil or entry.is_file)
    local is_shortcut = not (is_book or series) and entry.folder ~= nil
    local book_style = is_book or is_shortcut or series ~= nil
    local deleted = isDeleted(entry)
    local selected = isSelected(entry)
    local w, h = self.dimen.w, self.dimen.h
    local pad = U(21.27)
    local right_pad = U(21.27)
    local cover_h, cover_w, text_x = rowGeometry(h)
    local more_size = (entry.is_go_up or entry._ckui_no_more) and 0 or U(25)
    local more_x = w - right_pad - (entry.is_go_up and 0 or U(37.5))
    local dots_left = more_x + math.floor(more_size * 10 / 24)
    local dots_gap = w - right_pad - (more_x + math.ceil(more_size * 14 / 24))
    local check = U(21.27)
    local check_x = dots_left - U(24.6) - check
    local text_right = (more_size > 0 and (selected or series)) and check_x or dots_left
    local text_w = more_size > 0 and text_right - dots_gap - text_x or more_x - text_x
    local bg = selected and Gray.selected or Blitbuffer.COLOR_WHITE
    local gap = Size.padding.small

    local cover, title, authors, percent, kind, count
    if series then
        title = series.name
        authors = series.authors
        cover, self.needs_extract = Series.cover(series, cover_w, cover_h, bg)
    elseif is_book then
        local cached = Books.get(self.file)
        self.needs_extract = not deleted and cached == nil
        title = deleted and entry.text or bookTitle(entry, cached)
        authors = deleted and _("Deleted") or cached and cached.authors
        kind = fileType(self.file)
        if deleted then
            cover = LineWidget:new{
                dimen = Geom:new{ w = cover_w, h = cover_h },
                background = Blitbuffer.Color8(0xEE),
            }
        else
            cover = bookCover(self.file, title, cached, cover_w, cover_h, bg)
        end
        percent = readState(self.file)
    else
        title = entry.is_go_up and ".." or (entry.name or entry.text):gsub("/$", "")
        if self.menu._ckui_tab == "collections" and entry.name then
            title = entry.text
            entry.mandatory = "0 \u{F114} " .. collectionSize(entry.name) .. " \u{F016}"
            entry._ckui_counted = true
        end
        folderMandatory(self.menu, entry)
        if is_shortcut then
            authors = entry.folder:gsub("/+$", ""):match("([^/]+)$") or entry.folder
            if authors == title then
                authors = nil
            end
        end
        local tile_h = h - 2 * math.floor(h * 0.08)
        local tile_w = math.min(cover_w, math.floor(tile_h * 0.65))
        if entry.is_go_up then
            local icon = math.floor(tile_w * 0.8)
            cover = ImageWidget:new{ original_in_nightmode = false, file = ICONS .. "/folder.svg", width = icon, height = icon, alpha = true }
        else
            count = entry.mandatory
            cover = Tile:new{
                name = title, width = tile_w, height = tile_h,
                has_books = (tonumber((entry.mandatory or ""):match("(%d+) \u{F016}")) or 0) > 0 }
        end
    end

    local face = U.face("cfont", 13)
    local function line(text, line_face)
        return TextWidget:new{ text = text, face = line_face or face, fgcolor = Gray.secondary, max_width = text_w }
    end
    local below = {}
    local has_authors = authors ~= nil and authors ~= ""
    local format = is_book and self.menu._ckui_formats and self.menu._ckui_formats[self.file]
    if has_authors and format then
        local author_face = U.face("cfont", 14)
        local suffix = TextWidget:new{ text = " · " .. format, face = author_face, fgcolor = Gray.secondary }
        table.insert(below, HorizontalGroup:new{
            align = "center",
            TextWidget:new{ text = authors, face = author_face, fgcolor = Gray.secondary, max_width = text_w - suffix:getSize().w },
            suffix,
        })
    elseif has_authors then
        table.insert(below, line(authors, U.face("cfont", 14)))
    end
    if percent and percent >= 100 then
        table.insert(below, tag(_("Read")))
    elseif percent then
        local label = TextWidget:new{ text = T(_("%1% Read"), percent), face = U.face("cfont", 13), fgcolor = Gray.secondary }
        local bar_h = U.ceil(5)
        table.insert(below, HorizontalGroup:new{
            align = "center",
            ProgressBar:new{
                width = math.min(barWidth(self.file, text_w, U.face("cfont", 15)), text_w - label:getSize().w - 5 * gap),
                height = bar_h,
                percentage = percent / 100,
            },
            HorizontalSpan:new{ width = 5 * gap },
            label,
        })
    end
    if series then
        local total = #series.files
        table.insert(below, HorizontalGroup:new{
            align = "center",
            line(_("Series")),
            HorizontalSpan:new{ width = 5 * gap },
            line(T(_.ngettext("%1 item", "%1 items", total), total)),
        })
        local picked = Series.picked(series, self.menu)
        if picked > 0 then
            table.insert(below, tag(T(_("%1 selected"), picked)))
        end
    end
    if (kind or format) and not has_authors then table.insert(below, line(kind or format)) end
    if is_book and entry._ckui_in_collection then
        table.insert(below, tag(_("In this collection")))
    elseif is_book and entry._ckui_collections then
        table.insert(below, line(T(_("In: %1"), entry._ckui_collections)))
    end
    if is_book and self.menu._ckui_tab == "history" and entry.time then
        table.insert(below, line(Dates.history(entry.time)))
    end
    if count and count ~= "" then
        local dirs = tonumber(count:match("(%d+) \u{F114}")) or 0
        local files = tonumber(count:match("(%d+) \u{F016}")) or 0
        local digit_h = math.floor(face.size * 0.68 + 0.5)
        local group = HorizontalGroup:new{ align = "center" }
        local function add(n, icon, glyph)
            local icon_h = math.floor(digit_h * 24 / glyph + 0.5)
            if #group > 0 then table.insert(group, HorizontalSpan:new{ width = U(8) }) end
            table.insert(group, line(tostring(n)))
            table.insert(group, HorizontalSpan:new{ width = U(2) })
            table.insert(group, ImageWidget:new{
                original_in_nightmode = false,
                file = ICONS .. "/count/" .. icon .. ".svg",
                width = icon_h,
                height = icon_h,
                alpha = true,
            })
        end
        if dirs > 0 then add(dirs, "folder", 15.5) end
        if files > 0 then add(files, "file", 15) end
        if #group > 0 then table.insert(below, group) end
    end

    local below_h = 0
    for _i, widget in ipairs(below) do
        below_h = below_h + gap + widget:getSize().h
    end
    local title_face = book_style and U.face("cfont", 15)
        or U.face(KindleFonts.found.book_bold or KindleFonts.found.book or "cfont", 18)
    local line_h = math.floor((1 + 0.3) * title_face.size + 0.5)
    local max_lines = 2
    local lines = math.max(1, math.min(max_lines, math.floor(((book_style and cover_h or h) - below_h) / line_h)))
    local text = VerticalGroup:new{
        align = "left",
        TextBoxWidget:new{
            bgcolor = bg,
            text = title,
            face = title_face,
            fgcolor = deleted and Gray.inactive or nil,
            bold = book_style or KindleFonts.found.book_bold == nil,
            width = text_w,
            height = lines * line_h,
            height_adjust = true,
            height_overflow_show_ellipsis = true,
        },
    }
    for _i, widget in ipairs(below) do
        table.insert(text, VerticalSpan:new{ width = gap })
        table.insert(text, widget)
    end

    local cover_size = cover:getSize()
    local cover_y = math.floor((h - cover_size.h) / 2)
    local text_y = math.floor((h - text:getSize().h) / 2)
    cover.overlap_offset = { pad, cover_y }
    text.overlap_offset = { text_x, text_y }
    self.content_h = math.max(cover_y + cover_size.h, text_y + text:getSize().h) + U(6)

    self[1] = OverlapGroup:new{
        dimen = Geom:new{ w = w, h = h },
        cover,
        text,
    }
    if selected then
        table.insert(self[1], 1, LineWidget:new{
            dimen = Geom:new{ w = w, h = h },
            background = bg,
            overlap_offset = { 0, 0 },
        })
    end
    if more_size > 0 then
        local center_y = math.floor(h / 2)
        table.insert(self[1], ImageWidget:new{
            original_in_nightmode = false,
            file = ICONS .. "/more-filled.svg",
            width = more_size,
            height = more_size,
            alpha = true,
            overlap_offset = { more_x, center_y - math.floor(more_size / 2) },
        })
        self.more_x = more_x - U(10)
        if selected then
            table.insert(self[1], checkMark(check_x, center_y))
        elseif series then
            table.insert(self[1], slotIcon("series", check_x, center_y, 22 / 24))
        end
    end
    addRowLines(self, w, h, pad, selected)
    listenForTaps(self)
end

local PickRow = InputContainer:extend{
    entry = nil,
    menu = nil,
    dimen = nil,
    show_parent = nil,
}

function PickRow:init()
    local entry = self.entry
    local w, h = self.dimen.w, self.dimen.h
    local pad = U(21.27)
    local icon_size = U(24)
    local check_x = w - pad - U(21.27)
    local text_x = pad + icon_size + U(20)
    local selected = isSelected(entry, self.menu)
    local count = collectionSize(entry.name)
    local label = count > 0 and TextWidget:new{
        text = T(_.ngettext("(%1 item)", "(%1 items)", count), count),
        face = U.face("cfont", 15),
        fgcolor = Gray.secondary,
    }
    local label_w = label and label:getSize().w + U(9.5) or 0
    local text = HorizontalGroup:new{
        align = "center",
        TextWidget:new{
            text = entry.text,
            face = U.face(KindleFonts.found.book_bold or KindleFonts.found.book or "cfont", 18),
            bold = KindleFonts.found.book_bold == nil,
            max_width = check_x - U(24.6) - text_x - label_w,
        },
    }
    if label then
        table.insert(text, HorizontalSpan:new{ width = U(9.5) })
        table.insert(text, label)
    end
    local center_y = math.floor(h / 2)
    local icon = ImageWidget:new{
        original_in_nightmode = false,
        file = ICONS .. "/collections.svg",
        width = icon_size,
        height = icon_size,
        alpha = true,
    }
    icon.overlap_offset = { pad, center_y - math.floor(icon_size / 2) }
    local text_h = text:getSize().h
    text.overlap_offset = { text_x, center_y - math.floor(text_h / 2) }
    self.content_h = center_y + math.floor(math.max(icon_size, text_h) / 2) + U(6)
    self[1] = OverlapGroup:new{
        dimen = Geom:new{ w = w, h = h },
        icon,
        text,
    }
    if selected then
        table.insert(self[1], 1, LineWidget:new{
            dimen = Geom:new{ w = w, h = h },
            background = Gray.selected,
            overlap_offset = { 0, 0 },
        })
        table.insert(self[1], checkMark(check_x, center_y))
    end
    addRowLines(self, w, h, pad, selected)
    listenForTaps(self)
end

function PickRow:onTapSelect()
    self.menu:onMenuSelect(self.entry)
    return true
end

function PickRow:onHoldSelect()
    return true
end

function Series.select(menu, series, on)
    local selected = menu.ui.selected_files
    if not selected then return end
    for _i, item in ipairs(series.files) do
        selected[item.path] = on or nil
        item.dim = on or nil
    end
    menu:updateItems(nil, true)
end

function Series.showActions(menu, series, anchor)
    local fm = menu.ui
    local button
    if fm.selected_files then
        local all = Series.picked(series, menu) == #series.files
        button = {
            text = all and _("Deselect all in series") or _("Select all in series"),
            callback = function() Series.select(menu, series, not all) end,
        }
    else
        button = {
            text = _("Select series"),
            callback = function()
                fm:onToggleSelectMode()
                Series.select(menu, series, true)
            end,
        }
    end
    UIManager:show(Toolbar.Dropdown:new{
        buttons = { { button } },
        anchor_right = anchor.right,
        anchor_top = anchor.top,
        notch_x = anchor.notch_x,
        fit = true,
        close_first = true,
    })
end

local function actionAnchor(cx, cy)
    return {
        right = Screen:getWidth() - U(8),
        top = cy + U(14) + U(Common.Paint.NOTCH),
        notch_x = cx,
        fit = true,
    }
end

local function showActions(widget, cx, cy)
    local anchor = actionAnchor(cx, cy)
    local series = widget.entry._ckui_series
    if series then
        return Series.showActions(widget.menu, series, anchor)
    end
    Toolbar.present(function() widget.menu:onMenuHold(widget.entry) end, anchor, nil, BookMenu.arrange)
end

function Row:showActions()
    local more_x = self.more_x or self.dimen.w - U(40)
    showActions(self, self.dimen.x + more_x + math.floor((self.dimen.w - more_x) / 2), self.dimen.y + math.floor(self.dimen.h / 2))
end

function Row:onTapSelect(_ev, ges)
    if self.entry._ckui_no_more then
        self.menu:onMenuSelect(self.entry)
        return true
    end
    if self.more_x and ges and ges.pos.x - self.dimen.x >= self.more_x then
        self:showActions()
        return true
    end
    self.menu:onMenuSelect(self.entry)
    return true
end

function Row:onHoldSelect()
    if self.entry._ckui_no_more then
        self.menu:onMenuSelect(self.entry)
        return true
    end
    self:showActions()
    return true
end

local ribbons = {}
local flags = {}

local function flagShape(w, body, point)
    local key = w .. "x" .. body .. "x" .. point
    if flags[key] then
        return flags[key]
    end
    local h = body + point
    local half = w / 2
    local norm = math.sqrt(1 + (point / half) ^ 2)
    local shape = Blitbuffer.new(w, h, Blitbuffer.TYPE_BB8A)
    for y = 0, h - 1 do
        for x = 0, w - 1 do
            local edge = body + point * (1 - math.abs(x + 0.5 - half) / half)
            local coverage = math.max(0, math.min(1, (edge - y - 0.5) / norm + 0.5))
            if coverage > 0 then
                shape:setPixel(x, y, Blitbuffer.Color8A(0, math.floor(coverage * 255 + 0.5)))
            end
        end
    end
    flags[key] = shape
    return shape
end

local function ribbon(text)
    local size = U(65)
    local key = text .. size
    if ribbons[key] then
        return ribbons[key]
    end
    local inner = U(31)
    local face = U.face(KindleFonts.found.ui_heavy or "cfont", 12)
    local label = TextWidget:new{
        text = text,
        face = face,
        bold = KindleFonts.found.ui_heavy == nil,
        fgcolor = Blitbuffer.COLOR_WHITE,
    }
    local label_size = label:getSize()
    local lw, lh = label_size.w, label_size.h
    local cap_center = label:getBaseline() - face.size * 0.667 / 2
    local source = Blitbuffer.new(lw, lh, Blitbuffer.TYPE_BB8)
    source:fill(Blitbuffer.COLOR_BLACK)
    label:paintTo(source, 0, 0)
    label:free()
    local function ink(px, py)
        if px < 0 or py < 0 or px >= lw or py >= lh then return 0 end
        return source:getPixel(px, py):getColor8().a
    end
    local function sample(sx, sy)
        local x0, y0 = math.floor(sx - 0.5), math.floor(sy - 0.5)
        local fx, fy = sx - 0.5 - x0, sy - 0.5 - y0
        local top = ink(x0, y0) * (1 - fx) + ink(x0 + 1, y0) * fx
        local bottom = ink(x0, y0 + 1) * (1 - fx) + ink(x0 + 1, y0 + 1) * fx
        return math.floor(top * (1 - fy) + bottom * fy + 0.5)
    end
    local band = Blitbuffer.new(size, size, Blitbuffer.TYPE_BB8A)
    local diagonal = math.sqrt(2)
    local middle = (inner + size) / 2
    for y = 0, size - 1 do
        for x = 0, size - 1 do
            local px, py = x + 0.5, y + 0.5
            local distance = size - px + py
            local depth = math.min(distance - inner, size - distance) / diagonal
            if depth > -0.5 then
                local along = (px - (size - py)) / diagonal
                local across = (distance - middle) / diagonal
                local gray = sample(along + lw / 2, across + cap_center)
                band:setPixel(x, y, Blitbuffer.Color8A(gray, math.floor(math.min(1, depth + 0.5) * 255)))
            end
        end
    end
    source:free()
    ribbons[key] = band
    return band
end

local Cell = InputContainer:extend{
    entry = nil,
    menu = nil,
    dimen = nil,
    show_parent = nil,
}

function Cell:init()
    local entry = self.entry
    local series = entry._ckui_series
    self.file = series and series.files[1].path or entry.file or entry.path or entry.folder
    local w, h = self.dimen.w, self.dimen.h
    local box_h = math.min(h, math.floor(w * GRID_ASPECT))
    if series then
        self.cover, self.needs_extract = Series.cover(series, w, h, WHITE, box_h, true)
        self.count = TextWidget:new{
            text = tostring(#series.files),
            face = U.face(KindleFonts.found.ui_heavy or "cfont", 13),
            bold = KindleFonts.found.ui_heavy == nil,
            fgcolor = WHITE,
        }
        local size = U(21.27)
        self.count_disc = ImageWidget:new{
            original_in_nightmode = false,
            file = ICONS .. "/series-count.svg",
            width = size,
            height = size,
            alpha = true,
        }
        local picked = Series.picked(series, self.menu)
        if picked > 0 then
            self.picked = tag(T(_("%1 selected"), picked))
        end
    elseif entry.is_file then
        local cached = Books.get(self.file)
        self.needs_extract = cached == nil
        self.cover = bookCover(self.file, bookTitle(entry, cached), cached, w, h, WHITE, box_h, true)
        local percent = readState(self.file)
        self.read = (percent or 0) >= 100
        if percent and percent < 100 then
            self.flag = TextWidget:new{
                text = T(_("%1%"), percent),
                face = U.face(KindleFonts.found.ui_heavy or "cfont", FLAG.font),
                bold = KindleFonts.found.ui_heavy == nil,
                fgcolor = Blitbuffer.COLOR_WHITE,
            }
        end
    else
        local count = folderMandatory(self.menu, entry)
        local tile_w = math.floor(w * 0.86)
        self.cover = Tile:new{
            name = entry.text:gsub("/$", ""),
            width = tile_w,
            height = math.min(h, math.floor(tile_w / 0.65)),
            font_size = 12,
            has_books = (tonumber((count or ""):match("(%d+) \u{F016}")) or 0) > 0,
        }
    end
    self.selected = isSelected(entry)
    if self.selected then
        local check = U(21.27)
        self.check = ImageWidget:new{
            original_in_nightmode = false,
            file = ICONS .. "/selected.svg",
            width = check,
            height = check,
            alpha = true,
        }
    end
    self.more = U(40)
    self.ges_events = {
        TapSelect = { GestureRange:new{ ges = "tap", range = function() return self.dimen end } },
        HoldSelect = { GestureRange:new{ ges = "hold", range = function() return self.dimen end } },
    }
end

function Cell:getSize()
    return Geom:new{ w = self.dimen.w, h = self.dimen.h }
end

function Cell:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    if not self.cover then return end
    local size = self.cover:getSize()
    local cx = x + math.floor((self.dimen.w - size.w) / 2)
    local cy = y + self.dimen.h - size.h
    self.cover:paintTo(bb, cx, cy)
    if self.read then
        local band = ribbon(_("Read"))
        local side = band:getWidth()
        bb:alphablitFrom(band, cx + size.w - side, cy, 0, 0, side, side)
    elseif self.flag then
        self:paintFlag(bb, cx + size.w - U(FLAG.inset), cy)
    end
    local radius, ring = U(2.4), U.ceil(1)
    local dot_x = cx + size.w - U(11) - radius
    for i = 0, 2 do
        local dot_y = cy + size.h - U(12) - i * U(9) - radius
        bb:paintRoundedRect(dot_x - ring, dot_y - ring, 2 * (radius + ring), 2 * (radius + ring), Blitbuffer.COLOR_BLACK, radius + ring)
        bb:paintRoundedRect(dot_x, dot_y, 2 * radius, 2 * radius, Blitbuffer.COLOR_WHITE, radius)
    end
    local inset = U(6)
    if self.check then
        self.check:paintTo(bb, cx + inset, cy + size.h - inset - self.check:getSize().h)
    end
    if self.count then
        self:paintCount(bb, cx + inset, cy + size.h - inset)
    end
    if self.picked then
        self.picked:paintTo(bb, cx + inset, cy + self.cover.lines.h + inset)
    end
end

function Cell:paintCount(bb, left, bottom)
    local text = self.count
    local d = self.count_disc:getSize().h
    local w = math.max(d, text:getSize().w + U(4))
    local top = bottom - d
    if w > d then
        bb:paintRoundedRect(left, top, w, d, Blitbuffer.Color8(0x1D), math.floor(d / 2))
    else
        self.count_disc:paintTo(bb, left, top)
    end
    local cap = math.floor(text.face.size * 0.7 + 0.5)
    text:paintTo(bb, left + math.floor((w - text:getSize().w) / 2),
        top + math.floor(d / 2) - (text:getBaseline() - math.floor(cap / 2)))
end

function Cell:paintFlag(bb, right, top)
    local w, body = U(FLAG.w), U(FLAG.body)
    local shape = flagShape(w, body, U(FLAG.point))
    local x = right - w
    bb:alphablitFrom(shape, x, top, 0, 0, shape:getWidth(), shape:getHeight())
    local text = self.flag
    local cap = math.floor(text.face.size * 0.7 + 0.5)
    text:paintTo(bb, x + math.floor((w - text:getSize().w) / 2),
        top + math.floor(body / 2) - (text:getBaseline() - math.floor(cap / 2)))
end

function Cell:onTapSelect(_ev, ges)
    local pos = ges and ges.pos
    if pos and pos.x >= self.dimen.x + self.dimen.w - self.more and pos.y >= self.dimen.y + self.dimen.h - self.more then
        self:showActions()
        return true
    end
    self.menu:onMenuSelect(self.entry)
    return true
end

function Cell:showActions()
    local half = math.floor(self.more / 2)
    showActions(self, self.dimen.x + self.dimen.w - half, self.dimen.y + self.dimen.h - half)
end

function Cell:onHoldSelect()
    self:showActions()
    return true
end

function Cell:free()
    if self.cover and self.cover.free then self.cover:free() end
    if self.check then self.check:free() end
    if self.flag then self.flag:free() end
    if self.count then self.count:free() end
    if self.count_disc then self.count_disc:free() end
    if self.picked then self.picked:free() end
end

local function scheduleExtraction(menu)
    if menu._ckui_extract then
        UIManager:unschedule(menu._ckui_extract)
        menu._ckui_extract = nil
    end
    local file
    for _i, row in ipairs(menu._ckui_rows or {}) do
        if row.needs_extract then
            file = row.file
            break
        end
    end
    if not file then return end
    menu._ckui_extract = function()
        menu._ckui_extract = nil
        if not UIManager:isWidgetShown(menu.show_parent or menu) then return end
        if Books.get(file) == nil then
            Books.extract(menu.ui, file)
        end
        menu:updateItems(nil, true)
    end
    UIManager:scheduleIn(0.1, menu._ckui_extract)
end

local function reach(widget)
    local d = widget.dimen
    local left = widget.reach_left and widget.reach_left() or d.x
    local right = widget.reach_right and widget.reach_right() or d.x + d.w
    return left, right
end

local function tapArea(widget)
    local left, right = reach(widget)
    local top = widget.dimen.y - U(PAGER_DROP) - U(PAGER_REACH)
    return Geom:new{ x = left, y = top, w = right - left, h = U(PAGER_REACH) + widget.band_h }
end

local PageNumber = InputContainer:extend{
    page = nil,
    current = false,
    menu = nil,
    band_h = nil,
}

function PageNumber:init()
    self.text = TextWidget:new{
        text = self.label or tostring(self.page),
        face = U.face("cfont", PAGER_FONT),
        bold = true,
        fgcolor = self.current and Progress.FILL or Gray.large_secondary,
    }
    local size = self.text:getSize()
    local w = math.max(self.slot_w or 0, size.w) + 2 * P(3)
    self.text_x = math.floor((w - size.w) / 2)
    self.dimen = Geom:new{ x = 0, y = 0, w = w, h = size.h }
    if self.dots then
        self.dots_widget = TextWidget:new{
            text = "…",
            face = U.face("cfont", PAGER_DOTS_FONT),
            fgcolor = Progress.FILL,
        }
    end
    self.ges_events = {
        TapPage = { GestureRange:new{ ges = "tap", range = function() return tapArea(self) end } },
    }
end

function PageNumber:getSize()
    return Geom:new{ w = self.dimen.w, h = self.dimen.h }
end

function PageNumber:paintTo(bb, x, y)
    y = y + U(PAGER_DROP)
    self.dimen.x, self.dimen.y = x, y
    self.text:paintTo(bb, x + self.text_x, y)
    if self.dots then
        local left, right
        if self.dots == "after" then
            local n = self.neighbor
            left = x - n.dimen.w + n.text_x + n.text:getSize().w
            right = x + self.dimen.w + self.arrow_inset
        else
            local n = self.neighbor
            left = x - self.arrow_inset
            right = x + self.dimen.w + n.text_x
        end
        local dots_y = y + self.neighbor.text:getBaseline() - self.dots_widget:getBaseline()
        self.dots_widget:paintTo(bb, math.floor((left + right - self.dots_widget:getSize().w) / 2), dots_y)
    end
end

function PageNumber:activate()
    if not self.page then return false end
    if not self.current then
        self.menu:onGotoPage(self.page)
    end
    return true
end

function PageNumber:onTapPage()
    return self:activate()
end

function PageNumber:free()
    self.text:free()
    if self.dots_widget then self.dots_widget:free() end
end

local PageArrow = InputContainer:extend{
    icon = nil,
    enabled = true,
    action = nil,
    row_h = nil,
    band_h = nil,
}

function PageArrow:init()
    self.size = P(15)
    self.icon_widget = ImageWidget:new{
        original_in_nightmode = false,
        file = ICONS .. "/pager/" .. self.icon .. (self.enabled and "" or "-off") .. ".svg",
        width = self.size,
        height = self.size,
        alpha = true,
    }
    self.dimen = Geom:new{ x = 0, y = 0, w = self.size, h = self.row_h }
    self.ges_events = {
        TapArrow = { GestureRange:new{ ges = "tap", range = function() return tapArea(self) end } },
    }
end

function PageArrow:getSize()
    return Geom:new{ w = self.dimen.w, h = self.dimen.h }
end

function PageArrow:paintTo(bb, x, y)
    y = y + U(PAGER_DROP)
    self.dimen.x, self.dimen.y = x, y
    self.icon_widget:paintTo(bb, x, y + math.floor((self.row_h - self.size) / 2))
end

function PageArrow:activate()
    if self.enabled then self.action() end
    return true
end

function PageArrow:onTapArrow()
    return self:activate()
end

function PageArrow:free()
    self.icon_widget:free()
end

local function updateArrows(menu, band_h)
    local probe = TextWidget:new{ text = "0", face = U.face("cfont", PAGER_FONT) }
    local row_h = probe:getSize().h
    probe:free()
    menu.page_info_spacer.width = P(12)
    local paged = #menu.item_table > 0 and menu.page_num > 1
    local back = paged and menu.page > 1
    local forward = paged and menu.page < menu.page_num
    local arrows = {
        [1] = { "chevron-double-left", back, function() menu:onFirstPage() end },
        [3] = { "chevron-left", back, function() menu:onPrevPage() end },
        [7] = { "chevron-right", forward, function() menu:onNextPage() end },
        [9] = { "chevron-double-right", forward, function() menu:onLastPage() end },
    }
    for slot, arrow in pairs(arrows) do
        if paged then
            menu.page_info[slot] = PageArrow:new{
                icon = arrow[1], enabled = arrow[2], action = arrow[3], row_h = row_h, band_h = band_h,
            }
        else
            menu.page_info[slot] = HorizontalSpan:new{ width = 0 }
        end
    end
end

local function linkArrows(menu, before, pages, after)
    local info = menu.page_info
    local first, previous, following, last = info[1], info[3], info[7], info[9]
    previous.reach_left = function() return first.dimen.x + first.dimen.w end
    previous.reach_right = function()
        return before.page and before.dimen.x or pages[1].dimen.x
    end
    following.reach_left = function()
        local edge = after.page and after or pages[#pages]
        return edge.dimen.x + edge.dimen.w
    end
    following.reach_right = function() return last.dimen.x end
end

local function updatePageNumbers(menu, band_h)
    local slot = 5
    if #menu.item_table == 0 then
        menu.page_info[slot] = menu.page_info_text
    elseif menu.page_num <= 1 then
        menu.page_info[slot] = HorizontalSpan:new{ width = 0 }
    else
        local first = math.max(1, menu.page - 2)
        local last = math.min(menu.page_num, first + 4)
        first = math.max(1, last - 4)
        local numbers = HorizontalGroup:new{ align = "center" }
        local widest = TextWidget:new{
            text = string.rep("0", math.max(3, #tostring(menu.page_num))),
            face = U.face("cfont", PAGER_FONT),
            bold = true,
        }
        local slot_w = widest:getSize().w
        widest:free()
        local dots = TextWidget:new{ text = "…", face = U.face("cfont", PAGER_FONT) }
        local dots_w = dots:getSize().w
        dots:free()
        local spaced = TextWidget:new{ text = "0 0", face = U.face("cfont", PAGER_FONT) }
        local tight = TextWidget:new{ text = "00", face = U.face("cfont", PAGER_FONT) }
        local space_w = spaced:getSize().w - tight:getSize().w
        spaced:free()
        tight:free()
        local pad = P(3)
        local arrow_inset = math.floor(P(15) * 6 / 24)
        local reserve_w = math.max(0, dots_w + 2 * space_w - arrow_inset - 3 * pad)
        local before, after = first > 1, last < menu.page_num
        local items = {}
        for page = first, last do
            table.insert(items, PageNumber:new{
                page = page, current = page == menu.page, menu = menu, slot_w = slot_w, band_h = band_h,
            })
        end
        local reserve_before = PageNumber:new{
            page = before and first - 1 or nil, label = "", menu = menu, slot_w = reserve_w, band_h = band_h,
            dots = before and "before" or nil, neighbor = items[1], arrow_inset = arrow_inset,
        }
        local reserve_after = PageNumber:new{
            page = after and last + 1 or nil, label = "", menu = menu, slot_w = reserve_w, band_h = band_h,
            dots = after and "after" or nil, neighbor = items[#items], arrow_inset = arrow_inset,
        }
        table.insert(numbers, reserve_before)
        for _i, item in ipairs(items) do
            table.insert(numbers, item)
        end
        table.insert(numbers, reserve_after)
        menu.page_info[slot] = numbers
        linkArrows(menu, reserve_before, items, reserve_after)
    end
    menu.page_info[4] = HorizontalSpan:new{ width = 0 }
    menu.page_info[6] = HorizontalSpan:new{ width = 0 }
    menu.page_info.align = "top"
    menu.page_info[10] = VerticalSpan:new{ width = band_h }
    menu.page_info:resetLayout()
end

function Library.updatePager(menu)
    local band_h = pagerHeight()
    updateArrows(menu, band_h)
    updatePageNumbers(menu, band_h)
end

Library.pagerHeight = pagerHeight

function Library.pagerTap(menu, pos)
    local info = menu.page_info
    if not info then return false end
    local targets = { info[1], info[3], info[7], info[9] }
    for _i, widget in ipairs(info[5] or {}) do
        table.insert(targets, widget)
    end
    for _i, widget in ipairs(targets) do
        if widget.activate then
            local left, right = reach(widget)
            if pos.x >= left and pos.x < right and widget:activate() then
                return true
            end
        end
    end
    return false
end

local function isHomePath(menu)
    -- Collection menus use path = true to draw focus, not to name a folder.
    if type(menu.path) ~= "string" then return false end
    local path = menu.path:gsub("/+$", "")
    local home = (G_reader_settings:readSetting("home_dir") or ""):gsub("/+$", "")
    return path ~= "" and home ~= "" and path == home
end

local UpRow = InputContainer:extend{
    entry = nil,
    menu = nil,
    dimen = nil,
    text_x = nil,
}

function UpRow:init()
    local w, h = self.dimen.w, self.dimen.h
    local pad = U(21.27)
    local icon = U(Toolbar.BACK_ICON)
    local count = #self.menu.item_table - (self.entry and 1 or 0)
    local path = (self.menu.path or ""):gsub("/+$", "")
    local label = TextWidget:new{
        text = count > 0 and T(_.ngettext("(%1 item)", "(%1 items)", count), count) or "",
        face = U.face("cfont", 15),
        fgcolor = Gray.secondary,
    }
    local arrow_x = pad - math.floor(icon * 3 / 24)
    local gap = self.text_x - arrow_x - icon
    local home = (G_reader_settings:readSetting("home_dir") or ""):gsub("/+$", "")
    local inside = self.menu._ckui_series
    local center_y = h - U(Toolbar.BACK_ROW_CENTER)
    local more_size = U(25)
    local more_x = w - pad - U(37.5)
    local right = inside and more_x - U(20) or w - pad
    local name_left = self.entry and pad + icon + gap or self.text_x
    local name = TextWidget:new{
        text = inside and inside.name or path == home and _("Library") or path:match("([^/]+)$") or path,
        face = U.face("cfont", 18),
        bold = true,
        max_width = math.max(0, right - name_left - (count > 0 and U(9.5) + label:getSize().w or 0)),
    }
    -- Without an entry this is the locked home folder: keep the title and
    -- item count, but there is nowhere to go back to, so no arrow.
    local group = HorizontalGroup:new{ align = "center" }
    if self.entry then
        table.insert(group, ImageWidget:new{ original_in_nightmode = false, file = ICONS .. "/arrow-left.svg", width = icon, height = icon, alpha = true })
        table.insert(group, HorizontalSpan:new{ width = gap })
    end
    table.insert(group, name)
    if count > 0 then
        table.insert(group, HorizontalSpan:new{ width = U(9.5) })
        table.insert(group, label)
    end
    group.overlap_offset = { self.entry and arrow_x or self.text_x, center_y - math.floor(group:getSize().h / 2) }
    local border = Toolbar.border()
    self[1] = OverlapGroup:new{
        dimen = Geom:new{ w = w, h = h },
        group,
        LineWidget:new{
            dimen = Geom:new{ w = w, h = border },
            background = Gray.divider,
            overlap_offset = { 0, h - border },
        },
    }
    if inside and inside.group then
        table.insert(self[1], ImageWidget:new{
            original_in_nightmode = false,
            file = ICONS .. "/more-filled.svg",
            width = more_size,
            height = more_size,
            alpha = true,
            overlap_offset = { more_x, center_y - math.floor(more_size / 2) },
        })
        self.series = inside.group
        self.more_x = more_x - U(10)
        self.more_center = { more_x + math.floor(more_size / 2), center_y }
    end
    self.ges_events = {
        TapUp = { GestureRange:new{ ges = "tap", range = function() return self.dimen end } },
    }
end

function UpRow:onTapUp(_ev, ges)
    if self.series and ges and ges.pos.x - self.dimen.x >= self.more_x then
        local anchor = actionAnchor(self.dimen.x + self.more_center[1], self.dimen.y + self.more_center[2])
        Series.showActions(self.menu, self.series, anchor)
        return true
    end
    if self.entry then
        self.menu:onMenuSelect(self.entry)
    end
    return true
end

local function hasUp(menu)
    local first = menu.item_table[1]
    return first ~= nil and first.is_go_up == true
end

local function gridGeometry(w, list_h)
    local pad, gap, top = U(21.27), U(15), U(19)
    local cell_w = math.floor((w - 2 * pad - (GRID_COLUMNS - 1) * gap) / GRID_COLUMNS)
    local rows = math.max(1, math.floor((list_h - top + gap) / (math.floor(cell_w * GRID_ASPECT) + gap) + 0.5))
    return {
        pad = pad,
        gap = gap,
        top = top,
        rows = rows,
        cell_w = cell_w,
        cell_h = math.floor((list_h - top) / rows) - gap,
    }
end

-- The header row shows for the parent-folder entry, and also in the home
-- folder when lock_home_folder removes that entry. On short screens, omit
-- only this optional HOME header if it would leave unusable space for items.
local function showHeader(menu)
    if hasUp(menu) then return true end
    if not isHomePath(menu) then return false end

    local top_height = (menu.title_bar and not menu.no_title) and menu.title_bar:getHeight() or 0
    local available = menu.inner_dimen.h - top_height - pagerHeight()
    local content_h = available - U(Rows.UP_ROW_HEIGHT) - Toolbar.heightFor(menu)
    if Library.isGrid(menu) then
        return gridGeometry(menu.inner_dimen.w, content_h).cell_h >= U(32)
    end
    local row_h = menu._ckui_tab == "history" and Rows.HISTORY_ROW_HEIGHT
        or menu._ckui_tab == "pick" and Rows.PICK_ROW_HEIGHT or Rows.ROW_HEIGHT
    local perpage = math.max(1, math.floor(content_h / U(row_h) + 0.5))
    return math.floor(content_h / perpage) >= U(32)
end

local function getPageNumber(menu, item_number)
    local skip = hasUp(menu) and 1 or 0
    local count = #menu.item_table - skip
    if count <= 0 then return 1 end
    local index = math.max(1, math.min(item_number - skip, count))
    return math.ceil(index / menu.perpage)
end

local function keepSearchBar(menu)
    local bar = menu._ckui_search_bar
    if not bar then return end
    for i, widget in ipairs(menu.item_group) do
        if widget == bar then
            table.remove(menu.item_group, i)
            return
        end
    end
end

local function sameBookFormats(menu)
    local books = {}
    for _i, entry in ipairs(menu.item_table) do
        local file = not entry._ckui_series and not isDeleted(entry) and (entry.file or (entry.is_file and entry.path))
        local ext = file and file:match("%.([^./]+)$")
        if ext then
            local cached = Books.peek(file)
            local authors = cached and cached.authors
            local key = bookTitle(entry, cached) .. "\0" .. (authors and authorKey((authors:gsub("%s+", " "))) or "")
            books[key] = books[key] or {}
            books[key][file] = ext:upper()
        end
    end
    local formats = {}
    for _key, files in pairs(books) do
        local kinds, count = {}, 0
        for _file, ext in pairs(files) do
            if not kinds[ext] then
                kinds[ext] = true
                count = count + 1
            end
        end
        if count > 1 then
            for file, ext in pairs(files) do
                formats[file] = ext
            end
        end
    end
    return formats
end

local function updateItems(menu, select_number, no_recalculate_dimen)
    local old_dimen = menu.dimen and menu.dimen:copy()
    menu.layout = {}
    keepSearchBar(menu)
    menu.item_group:clear()
    menu.page_info:resetLayout()
    menu.return_button:resetLayout()
    menu.content_group:resetLayout()
    menu:_recalculateDimen(no_recalculate_dimen)

    menu._ckui_formats = sameBookFormats(menu)
    local skip = hasUp(menu) and 1 or 0
    local header_h = showHeader(menu) and U(Rows.UP_ROW_HEIGHT) or 0
    local toolbar_h = Toolbar.heightFor(menu)
    local row_dimen = menu.item_dimen:copy()
    row_dimen.h = math.floor((menu.available_height - header_h - toolbar_h) / menu.perpage)
    if header_h > 0 then
        local up = UpRow:new{
            entry = skip == 1 and menu.item_table[1] or nil,
            menu = menu,
            dimen = Geom:new{ x = 0, y = 0, w = row_dimen.w, h = header_h },
            text_x = select(3, rowGeometry(row_dimen.h)),
        }
        table.insert(menu.item_group, up)
        table.insert(menu.layout, { up })
    end
    if toolbar_h > 0 then
        table.insert(menu.item_group, Toolbar.build(menu, row_dimen.w))
    end
    local offset = (menu.page - 1) * menu.perpage + skip
    local grid = Library.isGrid(menu)
        and gridGeometry(row_dimen.w, menu.available_height - header_h - toolbar_h)
    local lines = {}
    menu._ckui_rows = {}
    if grid then
        table.insert(menu.item_group, VerticalSpan:new{ width = grid.top })
    end
    for i = 1, menu.perpage do
        local index = offset + i
        local item = menu.item_table[index]
        if item == nil then break end
        item.idx = index
        if index == menu.itemnumber then
            select_number = i
        end
        local row
        if grid then
            row = Cell:new{
                entry = item,
                menu = menu,
                dimen = Geom:new{ x = 0, y = 0, w = grid.cell_w, h = grid.cell_h },
                show_parent = menu.show_parent,
            }
            if i % GRID_COLUMNS == 1 then
                table.insert(lines, HorizontalGroup:new{ align = "top", HorizontalSpan:new{ width = grid.pad } })
                table.insert(menu.item_group, lines[#lines])
                table.insert(menu.item_group, VerticalSpan:new{ width = grid.gap })
                table.insert(menu.layout, {})
            else
                table.insert(lines[#lines], HorizontalSpan:new{ width = grid.gap })
            end
            table.insert(lines[#lines], row)
            table.insert(menu.layout[#menu.layout], row)
        else
            row = (menu._ckui_tab == "pick" and PickRow or Row):new{
                entry = item,
                menu = menu,
                dimen = row_dimen:copy(),
                show_parent = menu.show_parent,
                last = i == menu.perpage or menu.item_table[index + 1] == nil,
                first = i == 1,
                next_selected = i < menu.perpage and menu.item_table[index + 1] ~= nil and isSelected(menu.item_table[index + 1], menu),
            }
            table.insert(menu.item_group, row)
            table.insert(menu.layout, { row })
        end
        table.insert(menu._ckui_rows, row)
    end
    for _i, group in ipairs(lines) do
        table.insert(group, HorizontalSpan:new{ width = row_dimen.w - group:getSize().w })
        group:resetLayout()
    end

    menu:updatePageInfo(select_number)
    if menu.page_return_arrow then
        menu.page_return_arrow:hide()
    end
    local band_h = pagerHeight()
    updateArrows(menu, band_h)
    updatePageNumbers(menu, band_h)
    menu:mergeTitleBarIntoLayout()
    if menu.path_items and menu.path then
        menu.path_items[Series.key(menu)] = (menu.page - 1) * menu.perpage + skip + 1
    end
    UIManager:setDirty(menu.show_parent, function()
        return "ui", old_dimen and old_dimen:combine(menu.dimen) or menu.dimen
    end)
    scheduleExtraction(menu)
end

local function recalculateDimen(menu, no_recalculate_dimen)
    local top_height = (menu.title_bar and not menu.no_title) and menu.title_bar:getHeight() or 0
    local available = menu.inner_dimen.h - top_height - pagerHeight()
    local list_h = available - (showHeader(menu) and U(Rows.UP_ROW_HEIGHT) or 0) - Toolbar.heightFor(menu)
    local row_h = menu._ckui_tab == "history" and Rows.HISTORY_ROW_HEIGHT
        or menu._ckui_tab == "pick" and Rows.PICK_ROW_HEIGHT or Rows.ROW_HEIGHT
    local perpage = Library.isGrid(menu) and gridGeometry(menu.inner_dimen.w, list_h).rows * GRID_COLUMNS
        or math.max(1, math.floor(list_h / U(row_h) + 0.5))
    if menu.perpage ~= perpage then
        menu.perpage = perpage
        no_recalculate_dimen = false
        if menu.itemnumber and menu.item_table[menu.itemnumber] then
            menu.page = menu:getPageNumber(menu.itemnumber)
        end
    end
    if no_recalculate_dimen then return end
    menu.available_height = available
    menu.item_dimen = Geom:new{
        x = 0, y = 0,
        w = menu.inner_dimen.w,
        h = math.floor(menu.available_height / menu.perpage),
    }
    menu.page_num = menu:getPageNumber(#menu.item_table)
    if menu.page > menu.page_num then
        menu.page = menu.page_num
    end
end

function Library.attach(menu)
    -- Prevent CoverBrowser.getUpdateItemTableFunc from overwriting our instance methods
    menu._coverbrowser_overridden = true
    menu._recalculateDimen = recalculateDimen
    menu.updateItems = updateItems
    menu.getPageNumber = getPageNumber
end

local Sheet = InputContainer:extend{
    fm = nil,
    compact = false,
}

local STATUSES = { "new", "reading", "abandoned", "complete" }

local COLLECTION_LINES = 4

local function collectionSection(collections, current, choose)
    local ReadCollection = require("readcollection")
    local names = {}
    for name in pairs(ReadCollection.coll) do
        table.insert(names, name)
    end
    if not names[1] then return end
    table.sort(names, function(a, b)
        return (ReadCollection.coll_settings[a].order or 0) < (ReadCollection.coll_settings[b].order or 0)
    end)
    local chips = {}
    for _i, name in ipairs(names) do
        table.insert(chips, {
            text = collections:getCollectionTitle(name),
            selected = current == name,
            toggle = true,
            action = function() choose(current ~= name and name or nil) end,
        })
    end
    return { key = "collections", title = _("Collections"), max_lines = COLLECTION_LINES, rows = { chips } }
end

local function filterSections(fm)
    local current = FileChooser.show_filter.status
    local function chip(status)
        return {
            text = BookList.getBookStatusString(status or "all"),
            selected = (current == nil and status == nil) or (current ~= nil and status ~= nil and current[status] == true),
            toggle = status ~= nil,
            action = function()
                if status == nil then
                    FileChooser.show_filter.status = nil
                else
                    local filter = {}
                    for key, value in pairs(FileChooser.show_filter.status or {}) do
                        filter[key] = value
                    end
                    filter[status] = not filter[status] or nil
                    local count = 0
                    for _key in pairs(filter) do count = count + 1 end
                    FileChooser.show_filter.status = (count > 0 and count < #STATUSES) and filter or nil
                end
                fm.file_chooser:refreshPath()
            end,
        }
    end
    local chips = { chip(nil) }
    for _i, status in ipairs(STATUSES) do
        table.insert(chips, chip(status))
    end
    local sections = { { title = _("Filters"), row_sizes = { 1, 2, 2 }, rows = { chips } } }
    table.insert(sections, collectionSection(fm.collections, activeCollection(), function(name)
        FileChooser.show_filter.collection = name
        fm.file_chooser:refreshPath()
    end))
    return sections
end

local function historySections(manager)
    local current_statuses = manager._ckui_history_statuses
    local function chip(status)
        return {
            text = BookList.getBookStatusString(status or "all"),
            selected = (current_statuses == nil and status == nil)
                or (current_statuses ~= nil and status ~= nil and current_statuses[status] == true),
            toggle = status ~= nil,
            action = function()
                if status == nil then
                    saveHistoryStatuses(manager, nil)
                else
                    local statuses = {}
                    for key, value in pairs(manager._ckui_history_statuses or {}) do
                        statuses[key] = value
                    end
                    statuses[status] = not statuses[status] or nil
                    saveHistoryStatuses(manager, statuses)
                end
                manager:updateItemTable()
            end,
        }
    end
    local chips = { chip(nil) }
    for _i, status in ipairs(HISTORY_STATUSES) do
        table.insert(chips, chip(status))
    end
    local sections = { { title = _("Filters"), row_sizes = { 1, 2, 2 }, rows = { chips } } }
    local current = manager.selected_collections and next(manager.selected_collections)
    table.insert(sections, collectionSection(manager.ui.collections, current, function(name)
        manager.selected_collections = name and { [name] = true } or nil
        manager:updateItemTable()
    end))
    if (manager.count and manager.count.deleted or 0) > 0 then
        table.insert(sections, { title = _("History"), rows = { { {
            text = _("Clear deleted files"),
            action = function()
                UIManager:show(require("ui/widget/confirmbox"):new{
                    text = _("Clear history of deleted files?"),
                    ok_text = _("Clear"),
                    ok_callback = function()
                        require("readhistory"):clearMissing()
                        manager:updateItemTable()
                    end,
                })
            end,
        } } } })
    end
    return sections
end

function Library.filterLabel(fm)
    local parts = {}
    if FileChooser.show_filter.status then
        for _i, status in ipairs(STATUSES) do
            if FileChooser.show_filter.status[status] then
                table.insert(parts, BookList.getBookStatusString(status))
            end
        end
    end
    local collection = activeCollection()
    if collection then
        table.insert(parts, fm.collections:getCollectionTitle(collection))
    end
    return parts[1] and table.concat(parts, " · ") or nil
end

function Library.clearFilters(fm)
    FileChooser.show_filter.status = nil
    FileChooser.show_filter.collection = nil
    fm.file_chooser:refreshPath()
end

function Library.historyFilterLabel(manager)
    local parts = {}
    local statuses = manager._ckui_history_statuses
    if statuses then
        for _i, status in ipairs(HISTORY_STATUSES) do
            if statuses[status] then
                table.insert(parts, BookList.getBookStatusString(status))
            end
        end
    elseif HISTORY_STATUS_SET[manager.filter] then
        table.insert(parts, BookList.getBookStatusString(manager.filter))
    end
    local collection = manager.selected_collections and next(manager.selected_collections)
    if collection then
        table.insert(parts, manager.ui.collections:getCollectionTitle(collection))
    end
    return parts[1] and table.concat(parts, " · ") or nil
end

function Library.clearHistoryFilters(manager)
    saveHistoryStatuses(manager, nil)
    manager.selected_collections = nil
    manager:updateItemTable()
end

local function sortSections(fm)
    local collate = G_reader_settings:readSetting("collate")
    local reverse = G_reader_settings:isTrue("reverse_collate")
    local path = fm.file_chooser.path
    local view = Library.view(path)
    local criteria = {
        { id = "none", text = _("None") },
        { id = "status", text = _("Status") },
        { id = "added", text = _("Date added") },
        { id = "opened", text = _("Last opened") },
        { id = "title", text = _("Title") },
        { id = "author", text = _("Author") },
        { id = "percent", text = _("Percent read") },
    }
    local function criterionChips(setting, default)
        local current = G_reader_settings:readSetting(setting) or default
        local chips = {}
        for _i, entry in ipairs(criteria) do
            table.insert(chips, {
                text = entry.text,
                selected = collate == "ckui_chain" and current == entry.id,
                action = function()
                    G_reader_settings:saveSetting(setting, entry.id)
                    Backup.remember("collate")
                    Backup.remember("reverse_collate")
                    fm:onSetReverseSorting(false)
                    fm:onSetSortBy("ckui_chain")
                end,
            })
        end
        return chips
    end
    local function direction(text, descending)
        return {
            text = text,
            selected = reverse == descending,
            action = function()
                Backup.remember("reverse_collate")
                fm:onSetReverseSorting(descending)
            end,
        }
    end
    local grouping = Library.groupsSeries()
    local function layout(text, icon, id)
        return {
            text = text,
            icon = icon,
            selected = view == id,
            action = function()
                Library.setView(id, path)
                fm.file_chooser:refreshPath()
            end,
        }
    end
    return {
        {
            title = _("Sort first by"),
            rows = { criterionChips(SORT_FIRST, "status") },
        },
        {
            title = _("Then by"),
            rows = { criterionChips(SORT_SECOND, "added") },
        },
        {
            title = _("View options"),
            row_sizes = { 2 },
            rows = { {
                layout(_("Grid"), "grid", Library.GRID),
                layout(_("List"), "list", Library.LIST),
                {
                    text = _("Group series"),
                    icon = "series",
                    selected_icon = "checkbox-selected-active",
                    selected = grouping,
                    toggle = true,
                    action = function()
                        G_reader_settings:saveSetting(GROUP_SERIES, not grouping)
                        fm.file_chooser:refreshPath()
                    end,
                },
            } },
        },
    }
end

function Sheet:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    self.chevron = ImageWidget:new{
        original_in_nightmode = false,
        file = ICONS .. "/statusbar/chevron.svg",
        width = U(63.81),
        height = math.floor(U(63.81) * 17 / 132),
        alpha = true,
    }
    self.offsets = {}
    self:build()
    self.ges_events = {
        TapSheet = { GestureRange:new{ ges = "tap", range = self.dimen } },
        SwipeSheet = { GestureRange:new{ ges = "swipe", range = self.dimen } },
    }
    if Device:hasKeys() then
        self.key_events.AnyKeyPressed = { { Device.input.group.Any } }
    end
end

function Sheet:release()
    for _i, widget in ipairs(self.widgets or {}) do
        widget:free()
    end
end

function Sheet:scrollOffset(key, chips, lines, shown)
    local offset = self.offsets[key]
    if offset == nil then
        offset = 0
        for _i, chip in ipairs(chips) do
            if chip.selected then
                offset = math.floor(chip.line / shown) * shown
                break
            end
        end
    end
    offset = math.max(0, math.min(lines - shown, offset))
    self.offsets[key] = offset
    return offset
end

function Sheet:build()
    self.line_cap = nil
    self:layout()
end

function Sheet:layout()
    self:release()
    self.widgets, self.chips, self.rules, self.headings, self.scrolls = {}, {}, {}, {}, {}
    local w = self.dimen.w
    local compact = self.compact
    local inset = compact and U(21.27) or U(45)
    local chip_h = compact and U(30) or U(41)
    local chip_gap = compact and U(6) or U(8)
    local chip_pad = compact and U(12) or U(17)
    local pitch = chip_h + chip_gap
    local icon_size, icon_gap = U(20), U(15)
    local face = U.face("cfont", compact and 14 or 15)
    local heading_face = U.face("cfont", compact and 15 or 17)
    local function keep(widget)
        table.insert(self.widgets, widget)
        return widget
    end
    local y = U(3)
    local tallest = 0
    for index, section in ipairs(self.sections(self.fm)) do
        local heading = keep(TextWidget:new{ text = section.title, face = heading_face, bold = true })
        local heading_size = heading:getSize()
        if compact then
            local heading_y = y + (index == 1 and U(36) or U(14))
            table.insert(self.headings, { widget = heading, x = inset, y = heading_y })
            local line_x = inset + heading_size.w + U(14)
            if line_x < w - inset then
                table.insert(self.rules, {
                    x = line_x,
                    y = heading_y + math.floor(heading_size.h / 2),
                    w = w - inset - line_x,
                    h = U.ceil(1),
                    color = Gray.divider,
                })
            end
            y = heading_y + heading_size.h + U(6)
        else
            local center = y + (index == 1 and U(61) or U(49))
            table.insert(self.headings, { widget = heading, x = inset, y = center - math.floor(heading_size.h / 2) })
            local rule = center + U(24)
            table.insert(self.rules, { x = U(17.5), y = rule, w = w - 2 * U(17.5), h = U(2), color = BLACK })
            y = rule + U(2) + U(13)
        end
        for row_index, row in ipairs(section.rows) do
            if row_index > 1 then
                table.insert(self.rules, { x = inset, y = y + U(7.5), w = w - 2 * inset, h = U.ceil(1), color = Gray.divider })
                y = y + U(22.5)
            end
            local x, line = inset, 0
            local placed = 0
            local breaks, total = {}, 0
            for _i, size in ipairs(section.row_sizes or {}) do
                total = total + size
                breaks[total] = true
            end
            for _i, chip in ipairs(row) do
                chip.label = keep(TextWidget:new{
                    text = chip.text,
                    face = face,
                    max_width = w - 2 * inset - 2 * chip_pad - (chip.icon and icon_size + icon_gap or 0),
                    fgcolor = chip.selected and WHITE or BLACK,
                })
                local content = chip.label:getSize().w
                if chip.icon then
                    chip.image = keep(ImageWidget:new{
                        original_in_nightmode = false,
                        file = ICONS .. "/" .. (chip.selected and chip.selected_icon or chip.icon) .. ".svg",
                        width = icon_size,
                        height = icon_size,
                        invert = chip.selected and not chip.selected_icon,
                        alpha = true,
                    })
                    content = content + icon_size + icon_gap
                end
                local chip_w = content + 2 * chip_pad
                if x > inset and (x + chip_w > w - inset or breaks[placed]) then
                    x = inset
                    line = line + 1
                end
                chip.line = line
                chip.rect = Geom:new{ x = x, y = y + line * pitch, w = chip_w, h = chip_h }
                chip.image_x = x + chip_pad
                chip.label_x = x + chip_w - chip_pad - chip.label:getSize().w
                placed = placed + 1
                x = x + chip_w + chip_gap
            end
            local lines = line + 1
            local cap = section.max_lines and math.min(section.max_lines, self.line_cap or section.max_lines)
            local shown = math.min(lines, cap or lines)
            if cap then
                tallest = math.max(tallest, shown)
            end
            local offset = 0
            if shown < lines then
                offset = self:scrollOffset(section.key, row, lines, shown)
                table.insert(self.scrolls, { key = section.key, top = y, h = shown * pitch - chip_gap, lines = lines, shown = shown, offset = offset })
            end
            for _i, chip in ipairs(row) do
                if chip.line >= offset and chip.line < offset + shown then
                    chip.rect.y = chip.rect.y - offset * pitch
                    table.insert(self.chips, chip)
                end
            end
            y = y + shown * pitch - chip_gap
        end
    end
    self.height = y + U(15)
    if self.height > self.dimen.h - U(45) and tallest > 1 then
        self.line_cap = tallest - 1
        return self:layout()
    end
    self.top = self.dimen.h - self.height
end

function Sheet:region()
    return Geom:new{ x = 0, y = self.top, w = self.dimen.w, h = self.height }
end

function Sheet:paintTo(bb, x, y)
    local top = y + self.top
    bb:paintRect(x, top, self.dimen.w, self.height, WHITE)
    bb:paintRect(x, top, self.dimen.w, U(3), BLACK)
    local chevron = self.chevron:getSize()
    self.chevron:paintTo(bb, x + math.floor((self.dimen.w - chevron.w) / 2), top + U(21) - math.floor(chevron.h / 2))
    for _i, rule in ipairs(self.rules) do
        bb:paintRect(x + rule.x, top + rule.y, rule.w, rule.h, rule.color)
    end
    for _i, heading in ipairs(self.headings) do
        heading.widget:paintTo(bb, x + heading.x, top + heading.y)
    end
    for _i, chip in ipairs(self.chips) do
        local r = chip.rect
        local radius = math.floor(r.h / 2)
        if chip.selected then
            bb:paintRoundedRect(x + r.x, top + r.y, r.w, r.h, BLACK, radius)
        else
            bb:paintBorder(x + r.x, top + r.y, r.w, r.h, U.ceil(1), Gray.outline, radius, true)
        end
        if chip.image then
            chip.image:paintTo(bb, x + chip.image_x, top + r.y + math.floor((r.h - chip.image:getSize().h) / 2))
        end
        chip.label:paintTo(bb, x + chip.label_x, top + r.y + math.floor((r.h - chip.label:getSize().h) / 2))
    end
    for _i, scroll in ipairs(self.scrolls) do
        local track_x = x + self.dimen.w - (self.compact and U(12) or U(22))
        local track_top = top + scroll.top
        bb:paintRect(track_x + U(1), track_top, U.ceil(1), scroll.h, Gray.divider)
        local thumb_h = math.max(U(12), math.floor(scroll.h * scroll.shown / scroll.lines))
        local thumb_y = track_top + math.floor((scroll.h - thumb_h) * scroll.offset / (scroll.lines - scroll.shown))
        bb:paintRect(track_x, thumb_y, U(3), thumb_h, BLACK)
    end
end

function Sheet:scrollAt(pos)
    for _i, scroll in ipairs(self.scrolls) do
        local top = self.top + scroll.top
        if pos.y >= top and pos.y < top + scroll.h then
            return scroll
        end
    end
end

function Sheet:dismiss()
    UIManager:close(self)
    return true
end

function Sheet:onTapSheet(_ev, ges)
    local pos = ges.pos
    if pos.y < self.top + U(42) then
        return self:dismiss()
    end
    for _i, chip in ipairs(self.chips) do
        local r = chip.rect
        if pos.x >= r.x and pos.x < r.x + r.w and pos.y >= self.top + r.y and pos.y < self.top + r.y + r.h then
            if chip.closes then
                self:dismiss()
                chip.action()
            elseif not chip.selected or chip.toggle then
                chip.action()
                self:build()
                UIManager:setDirty(self, "ui", self:region())
            end
            break
        end
    end
    return true
end

function Sheet:onAnyKeyPressed()
    return self:dismiss()
end

function Sheet:onSwipeSheet(_ev, ges)
    local scroll = self:scrollAt(ges.pos)
    if scroll and (ges.direction == "north" or ges.direction == "south") then
        local step = ges.direction == "north" and scroll.shown or -scroll.shown
        local offset = math.max(0, math.min(scroll.lines - scroll.shown, scroll.offset + step))
        if offset ~= scroll.offset then
            self.offsets[scroll.key] = offset
            self:build()
            UIManager:setDirty(self, "ui", self:region())
            return true
        end
        if ges.direction == "north" then
            return true
        end
    end
    if ges.direction == "south" then
        return self:dismiss()
    end
    return true
end

function Sheet:onShow()
    UIManager:setDirty(self, "ui", self:region())
    return true
end

function Sheet:onCloseWidget()
    self:release()
    self.chevron:free()
    UIManager:setDirty(nil, "ui", self:region())
end

function Library.showSheet(owner, sections)
    UIManager:show(Sheet:new{ fm = owner, sections = sections, compact = true })
end

function Library.showOptions(fm)
    UIManager:show(Sheet:new{ fm = fm, sections = sortSections })
end

function Library.showFilters(fm)
    UIManager:show(Sheet:new{ fm = fm, sections = filterSections })
end

function Library.showHistoryFilters(manager)
    syncHistoryStatuses(manager)
    if not manager.statuses_fetched then
        manager:fetchStatuses(true)
    end
    UIManager:show(Sheet:new{ fm = manager, sections = historySections })
end

return Library
