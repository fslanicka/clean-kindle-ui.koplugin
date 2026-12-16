local BD = require("ui/bidi")
local Blitbuffer = require("ffi/blitbuffer")
local Screen = require("device").screen
local Event = require("ui/event")
local Geom = require("ui/geometry")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local U = require("ckui/common").U
local T = require("ffi/util").template
local _ = require("gettext")

local PageFlip = {}
PageFlip.__index = PageFlip

local function rect(x, y, w, h)
    return Geom:new{ x = x, y = y, w = w, h = h }
end

function PageFlip.new(panel)
    local thumb, footer = panel.ui.thumbnail, panel.footer
    if not (thumb and thumb.thumbnails_requests and footer.total > 0) then return end
    local w, h = panel.dimen.w, footer.y - panel.panel_h
    local pad, gap, caption = U(10), U(20), U(28)
    local area_h = h - 2 * pad - caption
    if area_h < U(48) then return end
    -- The center page keeps the screen aspect ratio, so its width follows
    -- from the available height. Sizing the center box to that width leaves
    -- only gap between the pages and gives the rest to the side previews,
    -- instead of empty margins inside an oversized center box.
    local min_gutter = math.min(U(38), math.floor(w / 8))
    local page_w = math.floor(area_h * panel.dimen.w / panel.dimen.h)
    local center_w = math.min(page_w, w - 2 * (min_gutter + gap))
    if center_w < U(48) then return end
    local gutter = math.floor((w - center_w) / 2) - gap
    local y = panel.panel_h + pad
    local forward = (not not panel.ui.view.inverse_reading_order) == BD.mirroredUILayout() and 1 or -1
    return setmetatable({
        panel = panel, thumb = thumb, forward = forward,
        region = rect(0, panel.panel_h, w, h),
        center = rect(gutter + gap, y, center_w, area_h),
        left = rect(0, y, gutter, area_h),
        right = rect(w - gutter, y, gutter, area_h),
        caption_y = y + area_h,
        border = U.ceil(1),
    }, PageFlip)
end

function PageFlip:cancel()
    if self.batch then
        self.thumb:cancelPageThumbnailRequests(self.batch)
        self.batch = nil
    end
end

function PageFlip:locate(card, image)
    local box = card.box
    local w, h
    if image then
        w, h = image:getWidth(), image:getHeight()
    else
        local screen = self.panel.dimen
        local scale = math.min((self.center.w - 2 * self.border) / screen.w,
            (self.center.h - 2 * self.border) / screen.h)
        w, h = math.floor(screen.w * scale), math.floor(screen.h * scale)
    end
    local b = self.border
    local x = box.x + math.floor((box.w - w) / 2)
    if card.side == "left" then
        x = box.x + box.w - b - w
    elseif card.side == "right" then
        x = box.x + b
    end
    local y = box.y + math.floor((box.h - h) / 2)
    local left, right = math.max(box.x, x - b), math.min(box.x + box.w, x + w + b)
    card.frame = rect(left, y - b, right - left, h + 2 * b)
    if image then
        local draw_x = math.max(x, left)
        local draw_w = math.min(x + w, right) - draw_x
        if draw_w > 0 then
            -- The thumbnail cache can free its buffers independently of this panel.
            -- Copy only the visible area, especially for the two cropped side strips.
            card.image = Blitbuffer.new(draw_w, h, image:getType())
            card.image:blitFrom(image, 0, 0, draw_x - x, 0, draw_w, h)
            card.x, card.y = draw_x, y
        end
    end
end

function PageFlip:clearCards()
    for _, card in pairs(self.cards or {}) do
        if card.image then card.image:free() end
    end
    self.cards = {}
end

function PageFlip:setPage(page, total)
    if page == self.page and total == self.total then return end
    self:cancel()
    self.page, self.total = page, total
    if self.caption then self.caption:free() end
    self.caption = TextWidget:new{ text = T(_("Preview: Page %1 of %2"), page, total),
        face = U.face("cfont", 14), max_width = self.region.w }
    self:clearCards()
    local batch = {}
    self.batch = batch
    local function request(side, number, box)
        if number < 1 or number > total then return end
        local card = { side = side, box = box }
        self.cards[side] = card
        self:locate(card)
        self.thumb:getPageThumbnail(number, self.center.w - 2 * self.border,
            self.center.h - 2 * self.border, batch, function(tile, id, async)
                if id ~= self.batch or not (tile and tile.bb) then return end
                self:locate(card, tile.bb)
                if async then UIManager:setDirty(self.panel, "ui", box) end
            end)
    end
    request("center", page, self.center)
    request("left", page - self.forward, self.left)
    request("right", page + self.forward, self.right)
    UIManager:setDirty(self.panel, "ui", self.region)
end

function PageFlip:step(direction)
    local page = self.page + direction * self.forward
    if page >= 1 and page <= self.total then self:setPage(page, self.total) end
end

function PageFlip:tap(pos)
    for _, side in ipairs({ "center", "left", "right" }) do
        local card = self.cards[side]
        if card and card.frame:contains(pos) then
            if side == "center" then
                local ui, page = self.panel.ui, self.page
                UIManager:close(self.panel)
                if page ~= ui:getCurrentPage() then
                    local GoTo = require("ckui/goto")
                    GoTo.dismissReturn()
                    GoTo.jumpWithReturn(ui, function()
                        ui:handleEvent(Event:new("GotoPage", page))
                    end)
                end
            else
                self:step(side == "left" and -1 or 1)
            end
            return true
        end
    end
    -- A tap on an absent edge strip at the first/last page does not jump or close.
    return self.left:contains(pos) or self.right:contains(pos)
end

function PageFlip:paintTo(bb)
    local r = self.region
    bb:paintRect(r.x, r.y, r.w, r.h, Blitbuffer.COLOR_GRAY_E)
    for _, card in pairs(self.cards) do
        local f, image = card.frame, card.image
        bb:paintRect(f.x, f.y, f.w, f.h, Blitbuffer.COLOR_WHITE)
        if image then
            if Screen.sw_dithering then
                bb:ditherblitFrom(image, card.x, card.y)
            else
                bb:blitFrom(image, card.x, card.y)
            end
        end
        bb:paintBorder(f.x, f.y, f.w, f.h, self.border, Blitbuffer.COLOR_BLACK)
    end
    self.caption:paintTo(bb, math.floor((r.w - self.caption:getSize().w) / 2), self.caption_y + U(4))
end

function PageFlip:close()
    self:cancel()
    self:clearCards()
    if self.caption then self.caption:free() end
end

return PageFlip
