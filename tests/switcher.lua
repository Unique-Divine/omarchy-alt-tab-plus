-- Run from the repository root with lua tests/switcher.lua.
local normal, keys, windows = {}, {}, {}
local bindings = normal
local command, release, submap
for i = 1, 12 do
  windows[i] = {
    class = i % 2 == 0 and "browser" or "editor",
    title = "Window " .. i, address = "0x" .. i,
    mapped = true, workspace = { name = "1" }, focus_history_id = i,
  }
end
windows[2].title = [[<img src="file:///example"> O'Brien]]
hl = {
  get_windows = function() return windows end,
  get_active_window = function() return windows[1] end,
  bind = function(key, fn) bindings[key] = fn end,
  unbind = function() end,
  define_submap = function(_, fn) bindings = keys; fn() end,
  on = function(_, fn) release = fn end,
  timer = function() return { set_enabled = function() end } end,
  dsp = { no_op = function() end, submap = function(name) return name end },
  dispatch = function(name) submap = name end,
  exec_cmd = function(value) command = value end,
}
dofile("bindings.lua")

local function check(key, index)
  keys["ALT + " .. key]()
  assert(command:find('"index":' .. (index - 1) .. ',', 1, true), key)
end

normal["ALT + TAB"]()
assert(submap == "alt-tab-plus")
assert(not command:find("Brien") and not command:find("title"))
local panel = assert(io.open("AltTabPlus.qml"))
local source = panel:read("*a")
panel:close()
assert(source:match("component RowText: Text%s*{[^}]*textFormat: Text.PlainText"))
assert(source:match("RowText%s*{[^}]*text: root.bounded"))
check("DOWN", 5)
check("RIGHT", 6)
__alt_tab_plus_direction(-1)
check("RIGHT", 5)
check("0", 10)
check("b", 1)
check("2", 2)
check("9", 2)
release(64, nil, 0)
assert(command:find("address:0x4", 1, true) and submap == "reset")
normal["ALT + TAB"]()
release(64, nil, 0)
assert(command:find("address:0x2", 1, true))
normal["ALT + grave"]()
check("CTRL + j", 3)
check("CTRL + k", 2)
check("z", 1)
assert(command:find('"windows":[]', 1, true))
check("CTRL + u", 2)
keys.ESCAPE()
assert(submap == "reset" and command:match("hide$"))

-- Large titles stay local. Page boundaries preserve global selection and clicks.
windows[2].title = "private" .. string.rep("界", 50000) .. "suffix"
for i = 13, 505 do
  windows[i] = { class = "editor", address = "0x" .. i, mapped = true,
    workspace = { name = "1" }, focus_history_id = i }
end
normal["ALT + TAB"]()
assert(#command < 16384 and not command:find("private"))
assert(command:find('"matches":505') and not command:find('"0x253"'))
check("p", 1)
assert(command:find('"matches":1'))
check("CTRL + u", 2)
__alt_tab_plus_point(251)
check("TAB", 1)
assert(command:find('"offset":252') and command:find('"0x253"'))
check("SHIFT + TAB", 252)
assert(command:find('"offset":0'))
check("0", 10)
keys["ALT + CTRL + w"]()
assert(command:find('"matches":504') and not command:find('"0x10"'))
__alt_tab_plus_pick(251)
assert(command:find("address:0x253", 1, true) and submap == "reset")
