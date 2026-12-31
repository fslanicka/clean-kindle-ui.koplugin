-- Run from the plugin root: luajit tests/collectionpicker.lua
package.path = "./?.lua;" .. package.path

for _, name in ipairs({
    "ui/widget/booklist", "ui/widget/buttondialog", "document/documentregistry",
    "apps/filemanager/filemanagercollection", "ui/widget/infomessage",
    "readcollection", "ui/uimanager", "gettext",
}) do
    package.preload[name] = function() return {} end
end
package.preload["gettext"] = function()
    return function(text) return text end
end
package.preload["libs/libkoreader-lfs"] = function()
    local libs = os.getenv("KOREADER_LIBS")
    if libs then
        return assert(package.loadlib(libs .. "/libkoreader-lfs.so",
            "luaopen_lfs"))()
    end
    return require("lfs")
end

local Picker = require("ckui/collectionpicker")

local root = os.tmpname() .. "-picker"
os.execute("mkdir -p " .. root .. "/sub " .. root .. "/.hidden " .. root .. "/book.sdr")
for _, file in ipairs({ "b.epub", "A.epub", "sub/c.epub", "notes.txt",
        ".hidden/d.epub", "book.sdr/e.epub" }) do
    local f = assert(io.open(root .. "/" .. file, "w"))
    f:close()
end

local files = Picker.scan(root, function(path)
    return path:match("%.epub$") ~= nil
end)
assert(#files == 3, "scan count: " .. #files)
assert(files[1]:match("A%.epub$") and files[2]:match("b%.epub$")
    and files[3]:match("c%.epub$"), "scan order")

local label = Picker.collectionsLabel("x", "Mine", function()
    return { Mine = true, Zebra = true, Alpha = true }
end)
assert(label == "Alpha, Zebra", "label: " .. tostring(label))
assert(Picker.collectionsLabel("x", "Mine", function()
    return { Mine = true }
end) == nil, "label empty")

os.execute("rm -rf " .. root)
print("collectionpicker: 3 passed")
