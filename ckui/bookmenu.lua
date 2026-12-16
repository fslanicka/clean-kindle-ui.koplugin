local BookList = require("ui/widget/booklist")
local FileManagerCollection = require("apps/filemanager/filemanagercollection")
local filemanagerutil = require("apps/filemanager/filemanagerutil")
local util = require("util")
local _ = require("gettext")
local C_ = require("gettext").pgettext

local BookMenu = {
    METRICS = { pad_x = 22, sep_h = 10.5, row_h = 34, check = 23, lead = 26, trail_gap = 28 },
    STATUS_FONT = 20,
    SHOW_DESCRIPTION_SNIPPET = true,
}

local STATUSES = { "reading", "abandoned", "complete" }

local ITEMS = {
    collections = { icon = "series.svg", lead_size = 20, text = _("Edit collections for this book"), chevron = true },
    info = { icon = "info-outlined.svg" },
    description = { icon = "reflowable-text.svg" },
    cover = { icon = "image.svg" },
    open_with = { icon = "external-link.svg" },
    export = { icon = "share.svg" },
    bookmarks = { icon = "reader/bookmarks.svg" },
    reset = { icon = "sync.svg", text = _("Reset book") },
}

local GROUP = { "info", "description", "cover", "open_with", "export", "bookmarks" }

function BookMenu.item(role, button)
    local style = ITEMS[role]
    button.text = style.text or button.text
    button.lead_icon = style.icon
    button.lead_size = style.lead_size
    button.chevron = style.chevron
    return button
end

function BookMenu.statusRows(row, on_current, text_size)
    local rows = { { { text = _("Reading status"), heading = true, row_h = 26 } } }
    for i, button in ipairs(row) do
        local current = button.enabled == false
        table.insert(rows, { {
            text = BookList.getBookStatusString(STATUSES[i], false, true),
            mark = "radio",
            text_size = text_size,
            checked_func = function() return current end,
            callback = current and on_current or button.callback,
        } })
    end
    return rows
end

local function roleOf(button)
    return button.ckui_role or button.text == _("Open with…") and "open_with" or nil
end

-- Estimated menu height in the same units as METRICS, used only to
-- decide how much to collapse when the menu does not fit the screen.
local function estimateHeight(rows)
    local height = 15 -- border and vertical padding
    for _i, row in ipairs(rows) do
        if #row == 0 then
            height = height + BookMenu.METRICS.sep_h
        else
            for _j, button in ipairs(row) do
                if button.snippet then
                    height = height + (button.max_lines or 3) * 20 + 14
                elseif button.heading then
                    height = height + (button.row_h or 26)
                else
                    height = height + BookMenu.METRICS.row_h
                end
            end
        end
    end
    return height
end

local function submenuButton(text, icon, buttons)
    local rows = { { { text = _("Back"), lead_icon = "chevron-left.svg", back = true } } }
    for _i, button in ipairs(buttons) do
        table.insert(rows, { button })
    end
    return { text = text, lead_icon = icon, chevron = true, submenu = rows }
end

function BookMenu.arrange(rows, available)
    local status, before, after, roles = nil, {}, {}, {}
    for _i, row in ipairs(rows) do
        if row[1] and row[1].ckui_status then
            status = row
        else
            for _j, button in ipairs(row) do
                local role = roleOf(button)
                if role then
                    roles[role] = button
                elseif button.text == C_("File", "Paste") and button.enabled == false then
                    -- Nothing to paste: a disabled Paste row only
                    -- takes menu height.
                else
                    table.insert(status and after or before, button)
                end
            end
        end
    end
    if not status then
        return rows
    end
    local function build(snippet_lines, collapse_file, collapse_more)
        local arranged = {}
        local function section(buttons)
            if #buttons == 0 then return end
            if arranged[1] then
                table.insert(arranged, {})
            end
            for _i, button in ipairs(buttons) do
                table.insert(arranged, { button })
            end
        end
        if snippet_lines and BookMenu.SHOW_DESCRIPTION_SNIPPET
                and roles.description and roles.description.ckui_description then
            section({ {
                text = roles.description.ckui_description,
                snippet = true,
                max_lines = snippet_lines,
                text_size = 15,
                callback = roles.description.callback,
            } })
        end
        if collapse_file and #before > 1 then
            section({ submenuButton(_("File actions"), "folder.svg", before) })
        else
            section(before)
        end
        section(roles.collections and { BookMenu.item("collections", roles.collections) } or {})
        local group = {}
        for _i, role in ipairs(GROUP) do
            if roles[role] then
                table.insert(group, BookMenu.item(role, roles[role]))
            end
        end
        if roles.reset then
            table.insert(group, BookMenu.item("reset", roles.reset))
        end
        section(group)
        if collapse_more and #after > 1 then
            section({ submenuButton(_("More actions"), "more-filled.svg", after) })
        else
            section(after)
        end
        table.insert(arranged, {})
        local status_rows = BookMenu.statusRows(status, function() end)
        table.move(status_rows, 1, #status_rows, #arranged + 1, arranged)
        return arranged
    end
    -- Collapse only as much as the available height requires: first
    -- the description snippet, then the file actions, then the
    -- buttons other plugins added to the dialog.
    local stages = {
        { 3, false, false },
        { 1, false, false },
        { nil, false, false },
        { nil, true, false },
        { nil, true, true },
    }
    local arranged
    for _i, stage in ipairs(stages) do
        arranged = build(stage[1], stage[2], stage[3])
        if not available or estimateHeight(arranged) <= available then
            break
        end
    end
    return arranged, BookMenu.METRICS
end

local function tag(owner, name, role)
    local generate = owner[name]
    owner[name] = function(...)
        local button = generate(...)
        button.ckui_role = role
        return button
    end
end

local function extractDescription(file, book_props)
    local raw = book_props and book_props.description
    if not raw and file then
        local ui = require("apps/filemanager/filemanager").instance
            or require("apps/reader/readerui").instance
        if ui and ui.bookinfo then
            local ok, props = pcall(ui.bookinfo.getDocProps, ui.bookinfo, file)
            if ok and props then
                raw = props.description
            end
        end
    end
    if not raw or raw == "" then return nil end
    local text = util.htmlToPlainTextIfHtml(raw):gsub("%s+", " "):match("^%s*(.-)%s*$")
    return text ~= "" and text or nil
end

function BookMenu.install()
    if BookMenu.installed then return end
    BookMenu.installed = true
    tag(filemanagerutil, "genResetSettingsButton", "reset")
    tag(filemanagerutil, "genBookInformationButton", "info")
    tag(filemanagerutil, "genBookCoverButton", "cover")
    local genDesc = filemanagerutil.genBookDescriptionButton
    filemanagerutil.genBookDescriptionButton = function(file, book_props, ...)
        local button = genDesc(file, book_props, ...)
        button.ckui_role = "description"
        if BookMenu.SHOW_DESCRIPTION_SNIPPET then
            button.ckui_description = extractDescription(file, book_props)
        end
        return button
    end
    tag(FileManagerCollection, "genAddToCollectionButton", "collections")
    tag(FileManagerCollection, "genExportHighlightsButton", "export")
    tag(FileManagerCollection, "genBookmarkBrowserButton", "bookmarks")
    local statusRow = filemanagerutil.genStatusButtonsRow
    filemanagerutil.genStatusButtonsRow = function(...)
        local row = statusRow(...)
        for i, button in ipairs(row) do
            button.ckui_status = STATUSES[i]
        end
        return row
    end
end

return BookMenu
