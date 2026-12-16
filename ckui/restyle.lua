local BD = require("ui/bidi")
local Blitbuffer = require("ffi/blitbuffer")
local Button = require("ui/widget/button")
local ButtonDialog = require("ui/widget/buttondialog")
local ButtonTable = require("ui/widget/buttontable")
local CenterContainer = require("ui/widget/container/centercontainer")
local ConfirmBox = require("ui/widget/confirmbox")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local IconWidget = require("ui/widget/iconwidget")
local ImageWidget = require("ui/widget/imagewidget")
local InfoMessage = require("ui/widget/infomessage")
local InputContainer = require("ui/widget/container/inputcontainer")
local LineWidget = require("ui/widget/linewidget")
local MovableContainer = require("ui/widget/container/movablecontainer")
local MultiConfirmBox = require("ui/widget/multiconfirmbox")
local PathChooser = require("ui/widget/pathchooser")
local ReaderFooter = require("apps/reader/modules/readerfooter")
local ReaderStatus = require("apps/reader/modules/readerstatus")
local ReaderView = require("apps/reader/modules/readerview")
local RenderImage = require("ui/renderimage")
local Size = require("ui/size")
local SpinWidget = require("ui/widget/spinwidget")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local TitleBar = require("ui/widget/titlebar")
local Backup = require("ckui/backup")
local Panel = require("ckui/panel")
local Themes = require("ckui/themes")
local TopBar = Panel.TopBar
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Widget = require("ui/widget/widget")
local filemanagerutil = require("apps/filemanager/filemanagerutil")
local util = require("util")
local _ = require("gettext")
local N_ = _.ngettext
local T = require("ffi/util").template
local Common = require("ckui/common")
local Screen = Device.screen
local Divider = Common.Divider
local Gray = Common.Gray
local U = Common.U

local ICONS = debug.getinfo(1, "S").source:match("^@(.*)/ckui/restyle%.lua$") .. "/icons"

local STATUS_PAD = 3

local Popup = {}

local MAX_HEIGHT_RATIO = 0.95
local MIN_FONT_SIZE = 10
local BUTTON_FONT = "cfont"

local function padding()
    return U(20)
end

local function innerWidth()
    return math.floor(math.min(Screen:getWidth(), Screen:getHeight()) * 0.9) - 2 * Size.border.window
end

function Popup.textWidth()
    return innerWidth() - 2 * padding()
end

function Popup.face()
    return U.face("cfont", 19)
end

function Popup.titleFace()
    return U.face("tfont", 19)
end

local function buttonFace()
    return U.face(BUTTON_FONT, 17)
end

local function buttonRowPadding()
    return U(14)
end

function Popup.message(text, face)
    return TextBoxWidget:new{
        text = text,
        face = face or Popup.face(),
        width = Popup.textWidth(),
        alignment = "center",
    }
end

local function isEnabled(entry)
    if entry.enabled_func then
        return entry.enabled_func()
    end
    return entry.enabled ~= false
end

local function separator(w, h)
    return LineWidget:new{
        background = Gray.outline,
        dimen = Geom:new{ w = w, h = h },
    }
end

local function buttonRow(entries, width, sep, top, cells)
    local cell_w = math.floor((width - (#entries - 1) * sep) / #entries)
    local labels, label_h = {}, 0
    for i, entry in ipairs(entries) do
        labels[i] = TextBoxWidget:new{
            text = (entry.text_func and entry.text_func()) or entry.text or "",
            face = buttonFace(),
            bold = true,
            fgcolor = isEnabled(entry) and Blitbuffer.COLOR_BLACK or Gray.inactive,
            width = cell_w - 2 * U(8),
            alignment = "center",
        }
        label_h = math.max(label_h, labels[i]:getSize().h)
    end
    local row_h = label_h + 2 * buttonRowPadding()
    local row = HorizontalGroup:new{}
    local x = Size.border.window
    for i, label in ipairs(labels) do
        if i > 1 then
            table.insert(row, separator(sep, row_h))
            x = x + sep
        end
        table.insert(row, CenterContainer:new{
            dimen = Geom:new{ w = cell_w, h = row_h },
            label,
        })
        table.insert(cells, { entry = entries[i], rect = Geom:new{ x = x, y = top, w = cell_w, h = row_h } })
        x = x + cell_w
    end
    return row, row_h
end

function Popup.build(widget, body, rows)
    local pad = padding()
    local width = innerWidth()
    local sep = Size.line.medium
    local body_h = body:getSize().h
    local group = VerticalGroup:new{
        align = "center",
        VerticalSpan:new{ width = pad },
        CenterContainer:new{
            dimen = Geom:new{ w = width, h = body_h },
            body,
        },
        VerticalSpan:new{ width = pad },
    }
    local y = Size.border.window + 2 * pad + body_h
    widget.popup_cells = {}
    for _i, entries in ipairs(rows) do
        if #entries > 0 then
            table.insert(group, separator(width, sep))
            local row, row_h = buttonRow(entries, width, sep, y + sep, widget.popup_cells)
            table.insert(group, row)
            y = y + sep + row_h
        end
    end
    widget.popup_frame = FrameContainer:new{
        bordersize = Size.border.window,
        radius = Size.radius.window,
        padding = 0,
        background = Blitbuffer.COLOR_WHITE,
        group,
    }
    widget.movable = MovableContainer:new{
        widget.popup_frame,
        unmovable = widget.unmovable,
    }
    widget[1] = CenterContainer:new{
        dimen = Screen:getSize(),
        widget.movable,
    }
    if Device:isTouchDevice() then
        widget.ges_events.TapPopup = {
            GestureRange:new{
                ges = "tap",
                range = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() },
            },
        }
    end
    if widget.dismissable and Device:hasKeys() then
        widget.key_events.Close = { { Device.input.group.Back } }
    end
end

function Popup.onTap(widget, ges)
    local frame = widget.popup_frame.dimen
    if not frame or not frame:contains(ges.pos) then
        if widget.dismissable then
            widget:onClose()
        end
        return true
    end
    for _i, cell in ipairs(widget.popup_cells) do
        local rect = cell.rect
        local hit = Geom:new{ x = frame.x + rect.x, y = frame.y + rect.y, w = rect.w, h = rect.h }
        if hit:contains(ges.pos) then
            if isEnabled(cell.entry) then
                cell.entry.callback()
            end
            break
        end
    end
    return true
end

local function tooTall(widget)
    return widget.popup_frame:getSize().h > MAX_HEIGHT_RATIO * Screen:getHeight()
end

local function smallerFace(face)
    local size = face.orig_size
    while size > MIN_FONT_SIZE do
        size = size - 1
        local smaller = Font:getFace(face.orig_font, size)
        if smaller.size < face.size then
            return smaller
        end
    end
end

local function confirmBoxInit(self)
    local face = self.face or Popup.face()
    self.text_widget_width = Popup.textWidth()
    self.text_group = VerticalGroup:new{
        align = "center",
        Popup.message(self.text, face),
    }
    if self._added_widgets then
        table.insert(self.text_group, VerticalSpan:new{ width = Size.padding.large })
        for _i, added in ipairs(self._added_widgets) do
            table.insert(self.text_group, added)
        end
    end
    local function closeUnlessKept()
        if not self.keep_dialog_open then
            UIManager:close(self)
        end
    end
    local main = {
        {
            text = self.cancel_text,
            callback = function()
                self.cancel_callback()
                UIManager:close(self)
            end,
        },
    }
    if not self.no_ok_button then
        table.insert(main, {
            text = self.ok_text,
            callback = function()
                self.ok_callback()
                closeUnlessKept()
            end,
        })
    end
    local rows = { main }
    for i, buttons_row in ipairs(self.other_buttons or {}) do
        local entries = {}
        for _i, button in ipairs(buttons_row) do
            table.insert(entries, {
                text = button.text,
                callback = function()
                    if button.callback then
                        button.callback()
                    end
                    closeUnlessKept()
                end,
            })
        end
        table.insert(rows, self.other_buttons_first and i or #rows + 1, entries)
    end
    Popup.build(self, self.text_group, rows)
    if tooTall(self) then
        local smaller = smallerFace(face)
        if smaller then
            self.face = smaller
            if self._added_widgets then
                self:_preserveAddedWidgets()
            end
            self:free()
            self:init()
        end
    end
end

local function multiConfirmBoxInit(self)
    local function choice(text, text_func, enabled, callback)
        return {
            text = text,
            text_func = text_func,
            enabled = enabled,
            callback = function()
                callback()
                UIManager:close(self)
            end,
        }
    end
    Popup.build(self, Popup.message(self.text, self.face), {
        {
            choice(self.cancel_text, nil, true, self.cancel_callback),
            choice(self.choice1_text, self.choice1_text_func, self.choice1_enabled, self.choice1_callback),
            choice(self.choice2_text, self.choice2_text_func, self.choice2_enabled, self.choice2_callback),
        },
    })
end

local function defaultButtonLabelHeight()
    local probe = TextWidget:new{
        text = "Ag",
        face = Font:getFace(Button.text_font_face, Button.text_font_size),
        bold = Button.text_font_bold,
    }
    local height = probe:getSize().h
    probe:free()
    return height
end

function Popup.tallButtonHeight()
    local probe = TextWidget:new{ text = "Ag", face = buttonFace(), bold = true }
    local height = probe:getSize().h
    probe:free()
    return height + 2 * (buttonRowPadding() - Size.padding.buttontable)
end

local function styleButtonTable(buttons)
    local face, height = buttonFace(), defaultButtonLabelHeight()
    for _i, row in ipairs(buttons) do
        for _i, entry in ipairs(row) do
            if (entry.text or entry.text_func) and not entry.menu_style and not entry.font_face and not entry.font_size then
                entry.font_face = BUTTON_FONT
                entry.font_size = face.orig_size
                entry.height = entry.height or height
            end
        end
    end
end

local function onTapPopup(self, _ev, ges)
    return Popup.onTap(self, ges)
end

local opening

local function installOpeningMessage()
    local ReaderUI = require("apps/reader/readerui")
    if ReaderUI._ckui_opening then return end
    ReaderUI._ckui_opening = true
    local showReaderCoroutine = ReaderUI.showReaderCoroutine
    ReaderUI.showReaderCoroutine = function(reader, file, provider, seamless)
        opening = T(_("Opening file '%1'."), BD.filepath(filemanagerutil.abbreviate(file)))
        showReaderCoroutine(reader, file, provider, seamless)
        opening = nil
    end
end

local function installPopups()
    if ConfirmBox._ckui_popup then return end
    ConfirmBox._ckui_popup = true

    ConfirmBox.face = nil
    ConfirmBox.init = confirmBoxInit
    ConfirmBox.onTapPopup = onTapPopup

    MultiConfirmBox.face = nil
    MultiConfirmBox.init = multiConfirmBoxInit
    MultiConfirmBox.onTapPopup = onTapPopup

    local buttonTableInit = ButtonTable.init
    ButtonTable.init = function(self)
        styleButtonTable(self.buttons)
        buttonTableInit(self)
    end

    ButtonDialog.title_align = "center"
    ButtonDialog.info_face = Popup.face()
    ButtonDialog.title_face = Popup.titleFace()

    local titleBarInit = TitleBar.init
    TitleBar.init = function(self)
        if not self.fullscreen then
            self.align = "center"
            self.title_face = self.title_face or Popup.titleFace()
            self.bottom_line_color = self.bottom_line_color or Gray.outline
        end
        titleBarInit(self)
    end

    InfoMessage.show_icon = false
    InfoMessage.alignment = "center"
    local infoInit = InfoMessage.init
    InfoMessage.init = function(self)
        if opening and self.text == opening then
            self.invisible = true
        end
        if self.image and rawget(self, "show_icon") == nil then
            self.show_icon = true
        end
        if not self.show_icon then
            if not self.face and not self.monospace_font then
                self.face = Popup.face()
            end
            self.width = self.width or Popup.textWidth()
        end
        infoInit(self)
        if not self.show_icon then
            self.movable[1].padding = padding()
        end
    end
end

local END_OF_BOOK_DIALOG = "end_document"

local end_of_book_status

local function installEndOfBook()
    if ReaderStatus._ckui_end_of_book then return end
    ReaderStatus._ckui_end_of_book = true

    local onEndOfBook = ReaderStatus.onEndOfBook
    ReaderStatus.onEndOfBook = function(self, ...)
        end_of_book_status = self
        local result = onEndOfBook(self, ...)
        end_of_book_status = nil
        return result
    end

    local init = ButtonDialog.init
    ButtonDialog.init = function(self)
        if self.name == END_OF_BOOK_DIALOG and end_of_book_status and not self._ckui_customized then
            local reader_status = end_of_book_status
            self._ckui_customized = true
            self.buttons[1][1] = {
                text = _("View cover"),
                callback = function()
                    UIManager:close(self)
                    if reader_status.ui.bookinfo then reader_status.ui.bookinfo:onShowBookCover() end
                end,
            }
            table.insert(self.buttons, {
                {
                    text = _("Mark as finished & return to library"),
                    height = Popup.tallButtonHeight(),
                    callback = function()
                        UIManager:close(self)
                        reader_status:markBook(true)
                        UIManager:nextTick(function()
                            reader_status:openFileBrowser()
                        end)
                    end,
                },
            })
        end
        init(self)
    end
end

local TITLES = {
    ["appbar.filebrowser"] = _("Library"),
    ["appbar.navigation"] = _("Overview"),
    ["appbar.typeset"] = _("Typeset"),
    ["appbar.settings"] = _("Config"),
    ["appbar.tools"] = _("Tools"),
    ["appbar.search"] = _("Explore"),
    ["appbar.menu"] = _("Navigate"),
}

local KINDLE_ICONS = {
    ["appbar.filebrowser"] = "series",
    ["appbar.settings"] = "edit",
    ["appbar.tools"] = "manage-apps",
    ["appbar.search"] = "info-filled",
    ["appbar.menu"] = "list",
}

local function restyleTabs(menu)
    local bar = menu.bar
    if not (bar and bar.icon_widgets and menu.tab_item_table) then return end
    local face = U.face("cfont", 11)
    for k, button in ipairs(bar.icon_widgets) do
        local tab = menu.tab_item_table[k]
        local title = tab and TITLES[tab.icon]
        if title then
            local w, h = button.dimen.w, button.dimen.h
            local size = math.floor(button.image:getSize().h * 0.62 + 0.5)
            button.image:free()
            local kindle = KINDLE_ICONS[tab.icon]
            if kindle then
                button.image = ImageWidget:new{
                    original_in_nightmode = false,
                    file = ICONS .. "/" .. kindle .. ".svg",
                    width = size,
                    height = size,
                    alpha = true,
                }
            else
                button.image = IconWidget:new{ icon = tab.icon, width = size, height = size }
            end
            local label = TextWidget:new{ text = title, face = face, bold = true, max_width = w }
            local extra = U(5)
            button[1] = CenterContainer:new{
                dimen = Geom:new{ w = w, h = h + extra },
                VerticalGroup:new{
                    align = "center",
                    VerticalSpan:new{ width = extra },
                    button.image,
                    VerticalSpan:new{ width = U(2) },
                    label,
                },
            }
            button.dimen = Geom:new{ x = button.dimen.x, y = button.dimen.y, w = w, h = h + extra }
            button:initGesListener()
            bar._ckui_extra = extra
        end
    end
    local extra = bar._ckui_extra
    if extra then
        for _i, sep in ipairs(bar.icon_seps or {}) do
            sep.dimen.h = sep.dimen.h + extra
        end
        bar.height = bar.height + extra
        bar.dimen.h = bar.height
        bar.bar_icon_group:resetLayout()
    end
end

local function packTabs(menu)
    local bar = menu.bar
    if not (bar and bar.bar_icon_group and bar.icon_widgets and #bar.icon_widgets > 1) then return end
    local stretch
    for _i, widget in ipairs(bar.bar_icon_group) do
        if widget.width and not widget.dimen and widget ~= bar.icon_widgets[#bar.icon_widgets] and not widget.icon then
            if widget.width > (stretch and stretch.width or 0) then stretch = widget end
        end
    end
    if not stretch or stretch.width <= 0 then return end
    local shift = stretch.width
    stretch.width = 0
    bar.bar_icon_group:resetLayout()
    local last = bar.icon_widgets[#bar.icon_widgets]
    local orig_callback = last.callback
    last.callback = function()
        orig_callback()
        local mirrored = require("ui/bidi").mirroredUILayout()
        for _i, segment in ipairs(bar.bar_sep.empty_segments or {}) do
            segment.s = segment.s + (mirrored and shift or -shift)
            segment.e = segment.e + (mirrored and shift or -shift)
        end
    end
    local edge
    for i, widget in ipairs(bar.bar_icon_group) do
        if widget == last then
            edge = bar.bar_icon_group[i + 1]
            break
        end
    end
    if edge and edge.dimen and edge.style then
        if bar._ckui_extra then
            edge.dimen.h = edge.dimen.h + bar._ckui_extra
            bar.bar_icon_group:resetLayout()
        end
        for k, button in ipairs(bar.icon_widgets) do
            local callback = button.callback
            button.callback = function()
                callback()
                edge.style = k == #bar.icon_widgets and "solid" or "none"
            end
        end
    end
    local close_size = U(28.4)
    local inset = math.floor(close_size * 0.205)
    local close = InputContainer:new{
        dimen = Geom:new{ w = close_size, h = close_size },
        ImageWidget:new{
            original_in_nightmode = false,
            file = ICONS .. "/close.svg",
            width = close_size,
            height = close_size,
            alpha = true,
        },
    }
    close.ges_events = {
        TapClose = { GestureRange:new{ ges = "tap", range = function()
            return Geom:new{ x = close.dimen.x - U(12), y = close.dimen.y - U(12), w = close_size + U(24), h = close_size + U(24) }
        end } },
    }
    function close:onTapClose()
        menu:closeMenu()
        return true
    end
    local used = bar.bar_icon_group:getSize().w
    local gap = bar.width - used - close_size - U(21.27) + inset
    if gap > 0 then
        table.insert(bar.bar_icon_group, HorizontalSpan:new{ width = gap })
        table.insert(bar.bar_icon_group, close)
        bar.bar_icon_group:resetLayout()
    end
    local current = bar.icon_widgets[menu.cur_tab]
    if current then current.callback() end
end

local function buildHeader(menu)
    -- The header must be exactly as wide as the menu, not the screen:
    -- a TouchMenu narrower than the screen (a plugin's own menu) would
    -- otherwise overflow its frame by the difference and gain a
    -- horizontal scrollbar. The main menu is screen-wide, so it is
    -- unchanged there.
    local width = menu.width or Screen:getWidth()
    local bar = TopBar.new(nil, function() return menu.show_parent end, true, true, nil, width)
    bar.ges_events = {}
    local group = VerticalGroup:new{
        bar,
        VerticalSpan:new{ width = 2 },
        LineWidget:new{
            background = Gray.divider,
            dimen = Geom:new{ w = width, h = Divider.height },
        },
    }
    local header = Widget:new{ group = group }
    function header:getSize()
        local size = self.group:getSize()
        local lift = menu.bordersize or 0
        return Geom:new{ w = size.w, h = size.h - lift }
    end
    function header:paintTo(bb, x, y)
        local top = y - (menu.bordersize or 0)
        self.group:paintTo(bb, x, top)
        local tabs = menu.bar
        local selected = tabs and tabs.icon_widgets and tabs.icon_widgets[menu.cur_tab]
        if not selected then return end
        local offset = 0
        for _i, widget in ipairs(tabs.bar_icon_group) do
            if widget == selected then break end
            offset = offset + widget:getSize().w
        end
        local sep = tabs.icon_seps and tabs.icon_seps[1]
        local sep_w = sep and sep.dimen.w or 0
        local left = math.max(0, offset - sep_w)
        local right = offset + selected:getSize().w + sep_w
        local line_h = Divider.height
        local line_y = top + bar:getSize().h + 2
        bb:paintRect(x + left, line_y, right - left, line_h, Blitbuffer.COLOR_BLACK)
    end
    function header:handleEvent(event)
        return self.group:handleEvent(event)
    end
    return header
end

local function addItemNotes(menu, face)
    for _i, widget in ipairs(menu.item_group) do
        local note = widget.item_frame and widget.item.ckui_note_func and widget.item.ckui_note_func()
        if note then
            local row = widget.item_frame[1]
            local used = 0
            for _j, child in ipairs(row) do
                used = used + child:getSize().w
            end
            local room = widget.dimen.w - 2 * Size.padding.default - used
            if room > Size.padding.default then
                local label = TextWidget:new{ text = note, face = face, fgcolor = Gray.secondary, max_width = room - Size.padding.default }
                table.insert(row, HorizontalSpan:new{ width = math.max(0, room - label:getSize().w) })
                table.insert(row, label)
                row:resetLayout()
            end
        end
    end
end

local function installMainMenu()
    local TouchMenu = require("ui/widget/touchmenu")
    if TouchMenu._ckui_main then return end
    TouchMenu._ckui_main = true
    local orig_init = TouchMenu.init
    TouchMenu.init = function(menu, ...)
        if menu.tab_item_table then
            local tabs = {}
            for i, tab in ipairs(menu.tab_item_table) do
                if tab.icon == "appbar.filebrowser" and tab.callback then
                    if menu.last_index and menu.last_index > i then
                        menu.last_index = menu.last_index - 1
                    end
                else
                    table.insert(tabs, tab)
                end
            end
            if #tabs < #menu.tab_item_table then
                menu.tab_item_table = tabs
                if menu.last_index and menu.last_index > #tabs then
                    menu.last_index = #tabs
                end
            end
        end
        if menu.tab_item_table then
            menu._ckui_header = buildHeader(menu)
        end
        orig_init(menu, ...)
        if menu.not_shown and menu._ckui_header then
            menu._ckui_header.group[1]:onCloseWidget()
        end
        restyleTabs(menu)
        packTabs(menu)
        if menu.device_info and menu.device_info[1] == menu.time_info then
            table.remove(menu.device_info, 1)
            menu.device_info:resetLayout()
        end
    end
    local orig_update = TouchMenu.updateItems
    local item_face = U.face("smallinfofont", 20)
    local note_face = U.face("smallinfofont", 15)
    TouchMenu.updateItems = function(menu, ...)
        orig_update(menu, ...)
        if not TouchMenu._ckui_item_face then
            for _i, widget in ipairs(menu.item_group) do
                if widget.item and widget.menu == menu then
                    local class = getmetatable(widget)
                    if class and class.face then
                        class.face = item_face
                        TouchMenu._ckui_item_face = true
                        orig_update(menu, ...)
                    end
                    break
                end
            end
        end
        addItemNotes(menu, note_face)
        local group = menu.item_group
        if menu._ckui_header and group[1] ~= menu._ckui_header then
            table.insert(group, 1, menu._ckui_header)
        end
        group:resetLayout()
        menu.dimen.h = group:getSize().h + menu.bordersize * 2 + menu.padding
    end
end

local Restyle = {}

function Restyle.registerTapZones(ui)
    local corner = G_defaults:readSetting("DTAP_ZONE_TOP_LEFT")
    ui:registerTouchZones({
        {
            id = "ckui_menu_corner_tap",
            ges = "tap",
            screen_zone = { ratio_x = corner.x, ratio_y = corner.y, ratio_w = corner.w, ratio_h = corner.h },
            handler = function(ges)
                if Common.Corners.run(ui, ges, { "tap_top_left_corner" }) then
                    return true
                end
                return ui.menu:onTapShowMenu(ges)
            end,
        },
    })
end

function Restyle.rebuildOpenPopups()
    for _i, window in ipairs(UIManager._window_stack) do
        local widget = window.widget
        if widget.ok_callback and widget.cancel_callback and widget.text and not widget.popup_frame then
            widget:free()
            widget:init()
            UIManager:setDirty("all", "ui")
        end
    end
end

local function coverPage(view)
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    local cover = view._ckui_cover
    if cover and cover.w == sw and cover.h == sh then
        return cover.image
    end
    if cover and cover.image then
        cover.image:free()
    end
    cover = { w = sw, h = sh, image = false }
    view._ckui_cover = cover
    local ok, image = pcall(function()
        local document = view.ui.document
        local has_pages = document:getPageCount() > 1
        local text = has_pages and document:getTextFromXPointers(document:getPageXPointer(1), document:getPageXPointer(2))
        local found = has_pages and not (text and text:find("%S")) and document:getCoverPageImage()
        if found then
            local scale = math.min(sw / found:getWidth(), sh / found:getHeight())
            return RenderImage:scaleBlitBuffer(found, math.max(1, math.floor(found:getWidth() * scale)),
                math.max(1, math.floor(found:getHeight() * scale)), true)
        end
    end)
    cover.image = ok and image or false
    return cover.image
end

local function installCoverPage()
    if ReaderView._ckui_cover_page then return end
    ReaderView._ckui_cover_page = true
    local paintTo = ReaderView.paintTo
    ReaderView.paintTo = function(view, bb, x, y)
        paintTo(view, bb, x, y)
        local ui = view.ui
        if not (ui.rolling and view.view_mode == "page" and view.state.page == 1 and ui.document:getVisiblePageCount() == 1) then
            return
        end
        local image = coverPage(view)
        if image then
            local sw, sh = Screen:getWidth(), Screen:getHeight()
            bb:paintRect(x, y, sw, sh, Blitbuffer.COLOR_WHITE)
            local ix = x + math.floor((sw - image:getWidth()) / 2)
            local iy = y + math.floor((sh - image:getHeight()) / 2)
            bb:blitFrom(image, ix, iy, 0, 0, image:getWidth(), image:getHeight())
            -- Like ImageWidget in night mode: invert the painted rect instead
            -- of invertblitFrom, which aborts when the cover's blitbuffer type
            -- differs from the framebuffer (BBRGB24 JPEG cover, BBRGB32 screen).
            if Screen.night_mode then
                bb:invertRect(ix, iy, image:getWidth(), image:getHeight())
            end
        end
    end
    local onCloseWidget = ReaderView.onCloseWidget
    ReaderView.onCloseWidget = function(view)
        if view._ckui_cover and view._ckui_cover.image then
            view._ckui_cover.image:free()
        end
        view._ckui_cover = nil
        return onCloseWidget(view)
    end
end

local BOTTOM_EDGE_CONFIG_KEY = "ckui_bottom_edge_opens_menu"

local function installBottomEdgeConfigMenu()
    local ReaderConfig = require("apps/reader/modules/readerconfig")
    if ReaderConfig._ckui_bottom_edge_wrapped then return end
    ReaderConfig._ckui_bottom_edge_wrapped = true
    local orig = ReaderConfig.onTapShowConfigMenu
    ReaderConfig.onTapShowConfigMenu = function(self, ...)
        if not G_reader_settings:isTrue(BOTTOM_EDGE_CONFIG_KEY) then
            return true
        end
        return orig(self, ...)
    end
end

function Restyle.install()
    installCoverPage()
    installMainMenu()
    installPopups()
    installOpeningMessage()
    installBottomEdgeConfigMenu()
    -- Fork: no PathChooser lock bypass, no history-delete interception.
    installEndOfBook()
end

return Restyle
