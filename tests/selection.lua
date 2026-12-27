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

local function noop() end

local function fixture(buttons)
    local f = { drawn = {} }
    local settings = {}
    local highlight = { onShowHighlightMenu = noop, getHighlightColor = function() return "gray" end }
    local view = { paintTo = noop }
    local deps = {
        gettext = setmetatable({ pgettext = function(_, text) return text end }, { __call = function(_, text) return text end }),
        ["ffi/util"] = { orderedPairs = pairs },
        ["ffi/blitbuffer"] = {
            COLOR_BLACK = "black",
            COLOR_GRAY = "gray",
            COLOR_WHITE = "white",
            HIGHLIGHT_COLORS = {},
            colorFromString = function(hex)
                return { r = tonumber(hex:sub(2, 3), 16), g = tonumber(hex:sub(4, 5), 16), b = tonumber(hex:sub(6, 7), 16) }
            end,
        },
        ["apps/reader/modules/readerhighlight"] = highlight,
        ["apps/reader/modules/readerview"] = view,
        ["ui/event"] = { new = noop },
        ["device"] = { screen = {
            getWidth = function() return 600 end,
            getHeight = function() return 800 end,
            isColorEnabled = function() return false end,
        } },
        ["ckui/common"] = {
            Gray = { divider = "gray" },
            U = setmetatable({ face = function(_, size) return { size = size } end, ceil = math.ceil }, {
                __call = function(_, value) return value end,
            }),
            Paint = { fill = noop, notch = noop },
        },
        util = { tableDeepCopy = function(source)
            local copy = {}
            for key, value in pairs(source) do
                copy[key] = value
            end
            return copy
        end },
        ["ui/geometry"] = { new = function(_, rect)
            function rect:contains(pos)
                return pos.x >= self.x and pos.x < self.x + self.w and pos.y >= self.y and pos.y < self.y + self.h
            end
            return rect
        end },
        ["ui/gesturerange"] = { new = function(_, props) return props end },
        ["ui/widget/imagewidget"] = { new = function(_, image)
            function image:getSize() return { w = self.width, h = self.height } end
            image.free, image.paintTo = noop, noop
            return image
        end },
        ["ui/widget/container/inputcontainer"] = { extend = function(_, props)
            props.__index = props
            function props:new(o)
                setmetatable(o, self)
                o:init()
                return o
            end
            return props
        end },
        ["ui/widget/textwidget"] = { new = function(_, label)
            function label:getSize() return { w = #self.text * 6, h = 12 } end
            function label:getBaseline() return 9 end
            function label:paintTo(_, x, y)
                f.drawn[self.text] = { color = self.fgcolor, pos = { x = x + 1, y = y + 1 } }
            end
            label.free = noop
            return label
        end },
        ["ui/uimanager"] = {
            setDirty = noop,
            show = function(_, widget) f.dialog = widget end,
            close = function(_, widget)
                assert(f.dialog == widget)
                f.dialog = nil
            end,
        },
    }
    local env = setmetatable({
        require = function(name)
            deps[name] = deps[name] or {}
            return deps[name]
        end,
        G_reader_settings = {
            readSetting = function(_, key) return settings[key] end,
            saveSetting = function(_, key, value) settings[key] = value end,
            nilOrTrue = function(_, key) return settings[key] ~= false end,
        },
    }, { __index = _G })
    f.selection = setfenv(assert(loadfile("./ckui/selection.lua")), env)()
    f.selection.install()
    f.ui = { handleEvent = noop }
    f.ui.highlight = setmetatable({ ui = f.ui, _highlight_buttons = buttons }, { __index = highlight })
    f.ui.view = setmetatable({ ui = f.ui, state = { page = 1 }, highlight = {} }, { __index = view })
    function f:openBar()
        self.ui.highlight.hold_pos = { x = 10, y = 10 }
        self.ui.highlight.selected_text = { text = "Selected passage" }
        self.ui.highlight:onShowHighlightMenu()
    end
    function f:startSelectMode()
        local hl = self.ui.highlight
        hl.highlight_idx = 1
        hl.select_mode = true
        hl.getHighlightVisibleBoxes = function() return { { x = 50, y = 70, w = 140, h = 14 } } end
        self.ui.annotation = { annotations = { { text = "Selected fragment", drawer = "lighten", is_tmp = true } } }
    end
    function f:paintBar()
        self.drawn = {}
        local bb = { paintRoundedRect = noop, paintRect = noop, paintBorder = noop, paintCircle = noop }
        if self.dialog then
            self.dialog:paintTo(bb)
        else
            self.ui.view:paintTo(bb, 0, 0)
        end
        return self.drawn
    end
    function f:tap(button)
        if self.dialog then
            self.dialog:onTapBar(nil, { pos = button.pos })
        else
            self.ui.highlight:onTap(nil, { pos = button.pos })
        end
    end
    return f
end

test("the picker lists dynamic labels without asking hidden actions for a label", function()
    local hidden_label_requested = false
    local f = fixture{
        quote = function()
            return { text_func = function() return "Hardcover quote" end }
        end,
        hidden = function()
            return {
                show_in_highlight_dialog_func = function() return false end,
                text_func = function()
                    hidden_label_requested = true
                    return "Hidden action"
                end,
            }
        end,
    }
    local picker = f.selection.availableItems(f.ui)
    assert(#picker == 1 and picker[1].id == "quote" and picker[1].text == "Hardcover quote")
    assert(not hidden_label_requested, "a hidden action was asked to generate a label")
end)

test("the quick bar reflects dynamic availability and rechecks it on tap", function()
    local enabled, submitted = true, nil
    local f = fixture{
        quote = function(hl)
            return {
                text_func = function() return "Hardcover quote" end,
                enabled = false,
                enabled_func = function() return enabled end,
                callback = function() submitted = hl.selected_text.text end,
            }
        end,
    }
    f.selection.saveItems{ "quote" }
    f:openBar()
    local button = f:paintBar()["Hardcover quote"]
    assert(button.color == "black")

    enabled = false
    f:tap(button)
    assert(not submitted, "an action disabled after painting was run")
    button = f:paintBar()["Hardcover quote"]
    assert(button.color == "gray", "the disabled action was not dimmed when repainted")

    enabled = true
    button = f:paintBar()["Hardcover quote"]
    assert(button.color == "black")
    f:tap(button)
    assert(submitted == "Selected passage" and not f.dialog)
end)

test("the select-mode quick bar keeps selecting when an action becomes disabled", function()
    local enabled, submitted = true, nil
    local f = fixture{
        quote = function(hl)
            return {
                text_func = function() return "Hardcover quote" end,
                enabled_func = function() return enabled and hl.selected_text and hl.selected_text.text == "Selected fragment" end,
                callback = function() submitted = hl.selected_text.text end,
            }
        end,
    }
    f.selection.saveItems{ "quote" }
    f:startSelectMode()
    local button = f:paintBar()["Hardcover quote"]
    assert(button.color == "black")

    enabled = false
    f:tap(button)
    assert(not submitted, "a disabled action ran in select mode")
    local item = f.ui.annotation.annotations[1]
    assert(f.ui.highlight.select_mode and item.is_tmp, "the rejected tap finalized the selection")

    enabled = true
    f:tap(button)
    assert(submitted == "Selected fragment" and not f.ui.highlight.select_mode and not item.is_tmp)
end)

print(string.format("Selection bar: %d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
