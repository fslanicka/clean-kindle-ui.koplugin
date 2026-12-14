local Blitbuffer = require("ffi/blitbuffer")
local CreDocument = require("document/credocument")
local Font = require("ui/font")
local FontList = require("fontlist")
local LuaSettings = require("luasettings")
local Freetype = require("ffi/freetype")
local UIManager = require("ui/uimanager")
local datetime = require("datetime")
local ffi = require("ffi")
local filemanagerutil = require("apps/filemanager/filemanagerutil")
local logger = require("logger")
local C_ = require("gettext").pgettext
local _ = require("gettext")
local T = require("ffi/util").template
local Device = require("device")
local Screen = Device.screen

local ROOT = debug.getinfo(1, "S").source:match("^@(.*)/ckui/common%.lua$")

local REFERENCE_SCALE = math.ceil(1264 / 600 * 10000) / 10000
local REFERENCE_DPI = 300

local Units = {}

local function scale()
    return Screen:getDPI() * REFERENCE_SCALE / REFERENCE_DPI
end

function Units.ceil(units)
    return math.ceil(units * scale())
end

function Units.pixels(count)
    return math.max(1, math.floor(count * Screen:getDPI() / REFERENCE_DPI + 0.5))
end

function Units.face(name, size)
    return Font:getFace(name, size * scale() * 10000 / Screen:scaleBySize(10000))
end

function Units.fit()
    return math.min(1, Screen:getWidth() / math.floor(600 * scale() + 0.5))
end

setmetatable(Units, {
    __call = function(_self, units)
        return math.floor(units * scale() + 0.5)
    end,
})

local Paint = {
    NOTCH = 9,
}

function Paint.fill(bb, x, y, w, h, color)
    if Blitbuffer.isColor8(color) then
        bb:paintRect(x, y, w, h, color)
    else
        bb:paintRectRGB32(x, y, w, h, Screen.night_mode and color:invert() or color)
    end
end

function Paint.disc(bb, cx, cy, r, color)
    bb:paintCircle(cx, cy, r, color)
    bb:paintCircle(cx, cy, r, Blitbuffer.COLOR_DARK_GRAY, Units.ceil(1))
end

local function diagonalInset(border)
    return math.ceil(border * math.sqrt(2))
end

function Paint.notch(bb, cx, edge_y, above, size, border)
    local inset = diagonalInset(border)
    for i = 0, size do
        local half = size - i
        local y = above and edge_y + i or edge_y - i
        bb:paintRect(cx - half, y, 2 * half + 1, 1, Blitbuffer.COLOR_BLACK)
        if half > inset then
            bb:paintRect(cx - half + inset, y, 2 * (half - inset) + 1, 1, Blitbuffer.COLOR_WHITE)
        end
    end
end

function Paint.sideNotch(bb, edge_x, cy, left, size, border)
    local inset = diagonalInset(border)
    for i = 0, size do
        local half = size - i
        local x = left and edge_x - i or edge_x + i
        bb:paintRect(x, cy - half, 1, 2 * half + 1, Blitbuffer.COLOR_BLACK)
        if half > inset then
            bb:paintRect(x, cy - half + inset, 1, 2 * (half - inset) + 1, Blitbuffer.COLOR_WHITE)
        end
    end
end

local KindleFonts = {
    DEFAULT_UI_FAMILY = "Inter",
    DEFAULT_BOOK_FAMILY = "Literata",
    AMAZON_UI_FAMILY = "Amazon Ember",
    AMAZON_BOOK_FAMILY = "Bookerly",
    UI_FAMILY = "Inter",
    BOOK_FAMILY = "Literata",
    DIR = ROOT .. "/fonts",
    PREFER_DEVICE_KEY = "ckui_prefer_device_fonts",
    USE_AMAZON_KEY = "ckui_use_amazon_fonts",
    found = {},
}

-- Opt-in: when enabled and the device already has Amazon Ember / Bookerly
-- installed, use them instead of the bundled open-source Inter / Literata.
function KindleFonts.useAmazon()
    return G_reader_settings:isTrue(KindleFonts.USE_AMAZON_KEY)
end

-- Default on: when the device (or koreader/fonts) already provides a
-- face with the same family/style, use that copy and keep the bundled
-- one only as a per-face fallback.
function KindleFonts.preferDevice()
    return G_reader_settings:nilOrTrue(KindleFonts.PREFER_DEVICE_KEY)
end

local function isPluginFont(path)
    return path:sub(1, #KindleFonts.DIR + 1) == KindleFonts.DIR .. "/"
end

local function styleName(path, index)
    local ok, ftsize = pcall(Freetype.newFaceSize, path, 12, index)
    if not ok then return end
    local style = ffi.string(ftsize.face.style_name)
    ftsize:done()
    return style
end

local function faceKey(info, path)
    return table.concat({ info.name, tostring(info.bold or false),
        tostring(info.italic or false), styleName(path, info.index) or "" }, "|")
end

local function addPluginFonts()
    FontList:getFontList()
    -- Faces available outside the plugin, before adding bundled ones.
    local existing = {}
    if KindleFonts.preferDevice() then
        for _i, path in ipairs(FontList.fontlist) do
            if not isPluginFont(path) then
                for _j, info in ipairs(FontList.fontinfo[path] or {}) do
                    existing[faceKey(info, path)] = true
                end
            end
        end
    end
    local mark = {}
    FontList:_readList(KindleFonts.DIR, mark)
    local cre = CreDocument:engineInit()
    for path in pairs(mark) do
        if path ~= "cache_dirty" then
            local duplicate = KindleFonts.preferDevice()
            for _i, info in ipairs(FontList.fontinfo[path] or {}) do
                local names = FontList.fontnames[info.name] or {}
                FontList.fontnames[info.name] = names
                table.insert(names, info)
                if not existing[faceKey(info, path)] then
                    duplicate = false
                end
            end
            -- Do not register a bundled copy with crengine when the
            -- device already provides every face in the file, so book
            -- font lookup by family name resolves to the device copy.
            if not duplicate then
                pcall(cre.registerFont, path)
            end
        end
    end
    table.sort(FontList.fontlist)
end

local function findFace(family, bold, style, strict, italic)
    local wanted_style = style or (bold and "Bold" or "Regular")
    local prefer_device = KindleFonts.preferDevice()
    -- Tier 1 wins over tier 2. With device preference on, non-plugin
    -- paths are tier 1 and bundled copies tier 2 (per face, so a
    -- missing/blacklisted system cut still falls back to the bundle).
    -- With it off, everything is one tier in FontList path order,
    -- which is the pre-0.4.0 behaviour.
    local exact, fallback = {}, {}
    for _i, path in ipairs(FontList:getFontList()) do
        local tier = (prefer_device and isPluginFont(path)) and 2 or 1
        for _j, info in ipairs(FontList.fontinfo[path] or {}) do
            if info.name == family and (info.italic or false) == (italic or false) and info.bold == bold then
                if styleName(path, info.index) == wanted_style then
                    exact[tier] = exact[tier] or path
                end
                fallback[tier] = fallback[tier] or path
            end
        end
    end
    if exact[1] or exact[2] then return exact[1] or exact[2] end
    if not strict then return fallback[1] or fallback[2] end
end

local function retarget(face, path)
    local ok, ftsize = pcall(Freetype.newFaceSize, path, face.size)
    if not ok then
        logger.warn("KindleFonts: cannot load", path, ftsize)
        return false
    end
    face.ftsize = ftsize
    face.realname = path
    face.is_real_bold = Font:isRealBoldFont(path)
    face.embolden_half_strength = nil
    face._hb_font_data = nil
    face.fallbacks = nil
    face.hash = path .. face.size
    return true
end

local function applyUIFont()
    local family = KindleFonts.DEFAULT_UI_FAMILY
    local regular
    if KindleFonts.useAmazon() then
        regular = findFace(KindleFonts.AMAZON_UI_FAMILY, false)
        if regular then
            family = KindleFonts.AMAZON_UI_FAMILY
        end
    end
    regular = regular or findFace(family, false)
    if not regular then return end
    KindleFonts.UI_FAMILY = family
    local bold = findFace(family, true)
    KindleFonts.found.ui_regular, KindleFonts.found.ui_bold = regular, bold
    KindleFonts.found.ui_heavy = findFace(family, true, "Heavy", true)
        or findFace(family, false, "Heavy", true)
        or findFace(family, true, "ExtraBold", true)
        or findFace(family, false, "ExtraBold", true)
    KindleFonts.found.ui_italic = findFace(family, false, "Italic", true, true)

    if bold then
        Font.bold_font_variant[regular] = bold
        Font.regular_font_variant[bold] = regular
    end
    local replacement = {
        ["NotoSans-Regular.ttf"] = regular,
        ["NotoSans-Bold.ttf"] = bold or regular,
    }

    for name, file in pairs(Font.fontmap) do
        if replacement[file] then
            Font.fontmap[name] = replacement[file]
        end
    end
    local stale = {}
    for key, face in pairs(Font.faces) do
        if replacement[face.realname] then
            local suffix = key:sub(1, #face.hash) == face.hash and key:sub(#face.hash + 1) or ""
            table.insert(stale, { key = key, face = face, suffix = suffix })
        end
    end
    for _i, entry in ipairs(stale) do
        Font.faces[entry.key] = nil
        if retarget(entry.face, replacement[entry.face.realname]) then
            Font.faces[entry.face.hash .. entry.suffix] = entry.face
        else
            Font.faces[entry.key] = entry.face
        end
    end
    CreDocument.header_font = family
end

local function applyBookFont()
    local family = KindleFonts.DEFAULT_BOOK_FAMILY
    local path
    if KindleFonts.useAmazon() then
        path = findFace(KindleFonts.AMAZON_BOOK_FAMILY, false)
        if path then
            family = KindleFonts.AMAZON_BOOK_FAMILY
        end
    end
    path = path or findFace(family, false)
    if not path then return end
    KindleFonts.BOOK_FAMILY = family
    KindleFonts.found.book = path
    KindleFonts.found.book_bold = findFace(family, true)
    -- Fork: do not change KOReader's default book font; the reading font
    -- is only offered in the Aa dialog for the current book.
end

function KindleFonts.apply()
    if KindleFonts.applied then return end
    KindleFonts.applied = true
    addPluginFonts()
    applyUIFont()
    applyBookFont()
    logger.info("KindleFonts: use_amazon =", KindleFonts.useAmazon(),
        "| prefer_device =", KindleFonts.preferDevice(),
        "| UI =", KindleFonts.UI_FAMILY, KindleFonts.found.ui_regular or "default",
        "| bold =", KindleFonts.found.ui_bold or "default",
        "| heavy =", KindleFonts.found.ui_heavy or "default",
        "| book =", KindleFonts.BOOK_FAMILY, KindleFonts.found.book or "default")
end

local GRAYS = {
    light = { secondary = 0x76, large_secondary = 0x94, inactive = 0x76, outline = 0x99, divider = 0xBB, selected = 0xDD },
    dark = { secondary = 0x8A, large_secondary = 0xA5, inactive = 0x8A, outline = 0x88, divider = 0x99, selected = 0xBB },
}

local Progress = {
    FILL = Blitbuffer.Color8(0x40),
    TRACK = Blitbuffer.Color8(0xCC),
}

local Gray = setmetatable({}, {
    __index = function(_gray, name)
        local value = GRAYS[Screen.night_mode and "dark" or "light"][name]
        return value and Blitbuffer.Color8(value)
    end,
})

local Divider = {
    height = Units(1.75),
}

function Divider.paint(bb, x, y, w)
    bb:paintRect(x, y, w, Divider.height, Gray.divider)
end

local Dates = {}

function Dates.day(seconds)
    return os.date("%b ", seconds) .. tonumber(os.date("%d", seconds)) .. os.date(", %Y", seconds)
end

function Dates.time(seconds)
    return datetime.secondsToHour(seconds, G_reader_settings:isTrue("twelve_hour_clock"))
end

function Dates.history(seconds)
    if G_reader_settings:isTrue("history_datetime_short") then
        return os.date(C_("Date string", "%y-%m-%d"), seconds)
    end
    return Dates.day(seconds) .. " · " .. Dates.time(seconds)
end

function Dates.fromStamp(stamp)
    local year, month, day, hour, min, sec = (stamp or ""):match("^(%d+)-(%d+)-(%d+) (%d+):(%d+):(%d+)$")
    if not year then return end
    return os.time{ year = tonumber(year), month = tonumber(month), day = tonumber(day), hour = tonumber(hour), min = tonumber(min), sec = tonumber(sec) }
end

function Dates.stamp(stamp)
    local seconds = Dates.fromStamp(stamp)
    return seconds and Dates.history(seconds) or stamp
end

local Airplane = {}

function Airplane.isOn()
    local utils = package.loaded["utils/flight_utilities"]
    if type(utils) ~= "table" or not utils.getFlightStatus then return false end
    local ok, on = pcall(utils.getFlightStatus, utils)
    return ok and on == true
end

-- Fork 0.5.0: "Rename KOReader" was removed at the user's request.
-- The name shown in the quick panel and the search bar is always the
-- default, and a name saved by an older version is deleted on load so
-- it cannot come back.
local Names = {
    KEY = "ckui_device_name",
    DEFAULT = "KOReader",
}

if G_reader_settings then
    G_reader_settings:delSetting(Names.KEY)
end

function Names.get()
    return Names.DEFAULT
end

function Names.searchLabel()
    return T(_("Search %1"), Names.get())
end

local Navigation = {}

function Navigation.home()
    if filemanagerutil.getHomeFolder then
        return filemanagerutil.getHomeFolder()
    end
    return G_reader_settings:readSetting("home_dir") or Device.home_dir or "."
end

function Navigation.toLibrary(ui, after)
    local home = Navigation.home()
    UIManager:nextTick(function()
        ui:onClose()
        ui:showFileManager(home .. "/")
        local fm = require("apps/filemanager/filemanager").instance
        if fm then
            fm.file_chooser:onGotoPage(1)
            if after then
                after(fm)
            end
        end
    end)
end

function Navigation.toFolder(ui, folder)
    UIManager:nextTick(function()
        ui:onClose()
        ui:showFileManager(folder .. "/")
    end)
end

function Navigation.toBrowser(ui)
    local file = ui.document and ui.document.file
    UIManager:nextTick(function()
        ui:onClose()
        ui:showFileManager(file)
    end)
end

local Highlights = {}

function Highlights.colors(highlight)
    local colors = {}
    for i, color in ipairs(highlight:getHighlightColorList()) do
        if type(color) == "table" then
            table.insert(colors, color)
        else
            local named = highlight.highlight_colors and highlight.highlight_colors[i]
            if named then
                table.insert(colors, { named[1], named[2], color })
            end
        end
    end
    return colors
end

local Rotation = {}

local last_portrait

local function isPortrait(mode)
    return mode % 2 == 0
end

function Rotation.portrait()
    local current = Screen:getRotationMode()
    if isPortrait(current) then
        return current
    end
    return last_portrait or Screen.DEVICE_ROTATED_UPRIGHT
end

-- Fork: previously this rewrote the open book's rotation_mode setting
-- automatically. Removed; rotation is left entirely to KOReader/user.
function Rotation.install() end

local State = {}

local function noBackup()
    return false
end

-- Opens the plugin's own cache file (cache/ckui/books.lua).
function State.open(path)
    local settings = LuaSettings:open(path)
    settings.backup = noBackup
    return settings
end

-- Corner gesture zones (Gestures plugin: tap_top_left_corner etc.)
-- must keep priority over the fork's own tap zones that overlap the
-- corners. Their handler returns nil when no action is assigned to
-- the corner, so delegating first is safe: an assigned corner action
-- runs and consumes the tap, an unassigned corner falls through to
-- the fork's behaviour. (Before 0.5.2 the fork zones listed the
-- corner ids in `overrides`, which ordered them before the corner
-- zones and their always-true handlers swallowed corner taps.)
local Corners = {}

function Corners.run(ui, ges, ids)
    local wanted = {}
    for _i, id in ipairs(ids) do wanted[id] = true end
    for _i, zone in ipairs(ui._ordered_touch_zones or {}) do
        if wanted[zone.def.id] and zone.gs_range:match(ges) and zone.handler(ges) then
            return true
        end
    end
    return false
end

return {
    ROOT = ROOT,
    Corners = Corners,
    State = State,
    U = Units,
    Paint = Paint,
    Fonts = KindleFonts,
    Divider = Divider,
    Gray = Gray,
    Progress = Progress,
    Dates = Dates,
    Airplane = Airplane,
    Navigation = Navigation,
    Names = Names,
    Rotation = Rotation,
    Highlights = Highlights,
}
