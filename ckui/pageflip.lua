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
    local pad, border = U(10), U.ceil(1)
    local area_h = h - 2 * pad
    local gap, gutter = pad, math.min(U(38), math.floor(w / 8))
    local center_w = w - 2 * (gutter + gap)
    if area_h < U(48) or center_w < U(48) then return end
    if panel.ui.rolling then
        -- Reflowable thumbnails use the screen aspect minus the cropped status bar.
        -- Fixed-layout thumbnails use the native page aspect and need the original width.
        local page_h = panel.dimen.h - panel.ui.document:getHeaderHeight()
        if page_h > 0 then
            local fitted_w = math.ceil((area_h - 2 * border) * w / page_h) + 2 * border
            local fitted_gap = U(20)
            local fitted_gutter = math.floor((w - fitted_w) / 2) - fitted_gap
            if fitted_gutter > gutter and fitted_w >= U(48) then
                gap, gutter, center_w = fitted_gap, fitted_gutter, fitted_w
            end
        end
    end
    local y = panel.panel_h + pad
    local forward = (not not panel.ui.view.inverse_reading_order) == BD.mirroredUILayout() and 1 or -1
    local function backLabel(text)
        return TextWidget:new{
            text = text,
            face = U.face("cfont", 18),
            bold = true,
            fgcolor = Blitbuffer.COLOR_WHITE,
            max_width = math.min(center_w, w) - 2 * U(8),
        }
    end
    local origin_label = backLabel(T(_("Back to %1"), footer.page))
    if origin_label:isTruncated() or origin_label:getSize().w > U(150) then
        -- Absurd page numbers would truncate to a useless partial number;
        -- a plain label stays readable and keeps the button a sane width.
        origin_label:free()
        origin_label = backLabel(_("Back to reading"))
    end
    return setmetatable({
        panel = panel, thumb = thumb, forward = forward,
        origin_page = footer.page, origin_label = origin_label,
        region = rect(0, panel.panel_h, w, h),
        center = rect(gutter + gap, y, center_w, area_h),
        left = rect(0, y, gutter, area_h),
        right = rect(w - gutter, y, gutter, area_h),
        border = border,
    }, PageFlip)
end

function PageFlip:cancel()
    if self.pending then
        UIManager:unschedule(self.pending)
        self.pending = nil
    end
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
    if card.side == "center" then
        -- Bottom-right of the whole preview area, overlapping the next-page
        -- strip: same inset from the right edge as from the page's bottom
        -- edge, which all three frames share.
        local size = self.origin_label:getSize()
        local width, height = size.w + 2 * U(8), size.h + 2 * U(5)
        local inset = U(4)
        card.back = rect(
            math.max(self.region.x, self.region.x + self.region.w - inset - width),
            math.max(box.y, y + h + b - inset - height),
            width, height)
    end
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

function PageFlip:requestPages()
    self.pending = nil
    local page, total = self.page, self.total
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
                -- The back button may move when the centre thumbnail arrives.
                if async then UIManager:setDirty(self.panel, "ui", side == "center" and self.region or box) end
            end)
    end
    request("center", page, self.center)
    request("left", page - self.forward, self.left)
    request("right", page + self.forward, self.right)
end

function PageFlip:setPage(page, total, defer)
    if page == self.page and total == self.total then
        if not defer and self.pending then
            self:cancel()
            self:requestPages()
            UIManager:setDirty(self.panel, "ui", self.region)
        end
        return
    end
    self:cancel()
    self.page, self.total = page, total
    self:clearCards()
    self.panel:updatePreviewFooter(page)
    if defer then
        self.pending = function()
            self:requestPages()
            UIManager:setDirty(self.panel, "ui", self.region)
        end
        UIManager:scheduleIn(0.15, self.pending)
    else
        self:requestPages()
    end
    local r = self.region
    local height = self.panel.footer_hidden and r.h or self.panel.dimen.h - r.y
    UIManager:setDirty(self.panel, "ui", rect(r.x, r.y, r.w, height))
end

function PageFlip:step(direction)
    local page = self.page + direction * self.forward
    if page >= 1 and page <= self.total then self:setPage(page, self.total) end
end

function PageFlip:tap(pos)
    for _, side in ipairs({ "center", "left", "right" }) do
        local card = self.cards[side]
        if card and card.back and self.page ~= self.origin_page and card.back:contains(pos) then
            self:setPage(self.origin_page, self.total)
            return true
        end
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
    local center = self.cards.center
    if center and self.page ~= self.origin_page then
        local back = center.back
        bb:paintRect(back.x, back.y, back.w, back.h, Blitbuffer.COLOR_BLACK)
        bb:paintBorder(back.x, back.y, back.w, back.h, self.border, Blitbuffer.COLOR_WHITE)
        self.origin_label:paintTo(bb, back.x + U(8), back.y + U(5))
    end
end

function PageFlip:close()
    self:cancel()
    self:clearCards()
    self.origin_label:free()
end

return PageFlip
