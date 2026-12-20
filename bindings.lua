-- Alt Tab Plus UD: the Alt+Tab switcher for the Omarchy shell.
--
-- Load it from ~/.config/hypr/bindings.lua:
--
--   dofile(os.getenv("HOME") .. "/.config/omarchy/plugins/io.github.unique-divine.alt-tab-plus/bindings.lua")
--
-- This half owns all state and all keys; AltTabPlus.qml only draws what it is told,
-- over `omarchy-shell io.github.unique-divine.alt-tab-plus show|hide`.
--
--   Alt+Tab, release        flip to the last window (no list is drawn)
--   hold Alt, tap Tab       walk the list, most recently used first
--   hold Alt, type letters  fuzzy filter by app name or title
--   Alt+Ctrl+J / Alt+Ctrl+K move down / up (letters alone are the filter)
--   Alt+Ctrl+H              delete a letter (as does Alt+Backspace)
--   Alt+Ctrl+U              clear the filter
--   Alt+Delete, Alt+Ctrl+W  close the selected window, list stays open
--   Alt+`                   same, but only windows of the current app
--   Alt+Escape              cancel
--
-- While the list is up, Hyprland is in the "alt-tab-plus" submap, whose catchall
-- swallows every key the switcher does not bind, so nothing leaks into the window
-- underneath. Three things end the submap so it can never trap the keyboard:
-- the Alt release, a poll that notices Alt is up, and a hard timeout.

local switcher = {
  direction = 1,
  windows = {},   -- frozen snapshot, most recent first (plain tables)
  shown = {},     -- the filtered view of `windows`
  index = 1,
  filter = "",
  mode = "all",   -- all | app
  active = false,
  started = 0,
  alt_down = false,
}

local SUBMAP = "alt-tab-plus"
if hl.get_current_submap and hl.get_current_submap() == SUBMAP then
  hl.dispatch(hl.dsp.submap("reset"))
end
local ALT_KEYCODES = { [64] = true, [108] = true } -- Alt_L, Alt_R
local TIMEOUT_MS = 20000

local function shell_quote(value)
  return "'" .. tostring(value):gsub("'", "'\\''") .. "'"
end

local function send(method, argument)
  local command = "omarchy-shell -q io.github.unique-divine.alt-tab-plus " .. method
  if argument then command = command .. " " .. shell_quote(argument) end
  hl.exec_cmd(command)
end

-- Out of process on purpose: a dispatch from inside a key callback does not
-- settle until the next input event, so a focus change would look dead.
local function dispatch_later(expression)
  hl.exec_cmd("hyprctl dispatch " .. shell_quote(expression))
end

-- Cut at a UTF-8 boundary without scanning a potentially huge title.
local function bounded(text, limit)
  text = text or ""
  if #text <= limit then return text end
  while limit > 0 and text:byte(limit + 1) >= 128 and text:byte(limit + 1) < 192 do
    limit = limit - 1
  end
  return text:sub(1, limit)
end

-- "com.mitchellh.ghostty" -> "ghostty", "brave-browser" stays as is.
local function app_name(class)
  local name = bounded(class, 256)
  return (name:match("([^.]+)$") or name):lower()
end

-- Filtering ------------------------------------------------------------------

local function initials(text)
  local out = {}
  for word in text:gmatch("[%w]+") do out[#out + 1] = word:sub(1, 1) end
  return table.concat(out)
end

local function is_subsequence(needle, haystack)
  local at = 1
  for i = 1, #needle do
    at = haystack:find(needle:sub(i, i), at, true)
    if not at then return false end
    at = at + 1
  end
  return true
end

-- Higher is better; nil means no match. The app name wins over the title, and
-- an acronym ("vsc", "gc") counts almost as much as a prefix.
local function score(window, query)
  local app = window.app
  local title = window.title:lower()
  local all = app .. " " .. title

  if app:sub(1, #query) == query then return 5 end
  local acronym = initials(all):find(query, 1, true)
  if acronym == 1 then return 4 end
  -- Titles often lead with a file or page name ("main.go - api - Visual
  -- Studio Code"), so an acronym later in the title still counts.
  if acronym and #query > 1 then return 3 end
  local at = all:find(query, 1, true)
  if at then
    local prev = at > 1 and all:sub(at - 1, at - 1) or " "
    return prev:match("[%w]") and 2 or 3
  end
  if is_subsequence(query, all) then return 1 end
  return nil
end

local function refilter()
  local query = switcher.filter:lower()
  if query == "" then
    switcher.shown = switcher.windows
    return
  end

  local scored = {}
  for order, window in ipairs(switcher.windows) do
    local s = score(window, query)
    if s then scored[#scored + 1] = { window = window, score = s, order = order } end
  end
  -- Recency breaks ties, so the window you used last wins among equals.
  table.sort(scored, function(a, b)
    if a.score ~= b.score then return a.score > b.score end
    return a.order < b.order
  end)

  switcher.shown = {}
  for _, entry in ipairs(scored) do switcher.shown[#switcher.shown + 1] = entry.window end

  -- You are already on the window you are leaving. Push it to the end, so a
  -- query that matches it and something else lands on the something else.
  if #switcher.shown > 1 and switcher.shown[1].current then
    table.insert(switcher.shown, table.remove(switcher.shown, 1))
  end
end

-- Snapshot -------------------------------------------------------------------

local function snapshot(mode)
  local active = hl.get_active_window()
  local active_address = active and active.address
  local active_app = active and app_name(active.class)

  local raw = {}
  for _, window in ipairs(hl.get_windows()) do
    local workspace = window.workspace
    if window.mapped and workspace and not workspace.special
        and type(window.address) == "string" and #window.address <= 18
        and window.address:match("^0x%x+$") then
      raw[#raw + 1] = window
    end
  end
  table.sort(raw, function(a, b) return a.focus_history_id < b.focus_history_id end)

  -- Copy out what we need. Window handles do not survive past the callback,
  -- and reading one later throws inside a key handler, losing the switch.
  local windows = {}
  for _, window in ipairs(raw) do
    local app = app_name(window.class)
    if mode ~= "app" or app == active_app then
      windows[#windows + 1] = {
        address = window.address,
        title = bounded(window.title, 1024),
        app = app,
        current = window.address == active_address,
      }
    end
  end
  return windows
end

-- Panel ----------------------------------------------------------------------

local function columns()
  local count = #switcher.shown
  if count <= 1 then return 1 end
  if count == 2 or count == 4 then return 2 end
  return 3
end

-- Keep whole grid rows together. Pages contain addresses only.
local PAGE = 252
local function redraw()
  local offset = (switcher.index - 1) // PAGE * PAGE
  local rows = {}
  for i = offset + 1, math.min(offset + PAGE, #switcher.shown) do
    rows[#rows + 1] = '"' .. switcher.shown[i].address .. '"'
  end
  -- Filter input is limited to ASCII letters, spaces, periods and hyphens.
  local payload = string.format(
    '{"windows":[%s],"index":%d,"filter":"%s","total":%d,"matches":%d,"offset":%d,"columns":%d}',
    table.concat(rows, ","), switcher.index - 1 - offset, switcher.filter,
    #switcher.windows, #switcher.shown, offset, columns()
  )
  send("show", payload)
end

-- Lifecycle ------------------------------------------------------------------

local poll -- created at the bottom, once the functions it calls exist

local function teardown()
  if not switcher.active then return end
  switcher.active = false
  switcher.windows, switcher.shown, switcher.filter = {}, {}, ""
  if poll then poll:set_enabled(false) end
  hl.dispatch(hl.dsp.submap("reset"))
  send("hide")
end

local function commit()
  if not switcher.active then return end
  local target = switcher.shown[switcher.index]
  local address = target and target.address
  teardown()

  if address then
    dispatch_later(string.format('hl.dsp.focus({ window = "address:%s" })', address))
  end
end

local function start(mode, delta)
  local windows = snapshot(mode)
  -- Nothing to switch to. Alt+` still jumps to a lone window of this app when
  -- another app has focus.
  local lone_elsewhere = mode == "app" and #windows == 1 and not windows[1].current
  if #windows < 2 and not lone_elsewhere then return end

  switcher.windows = windows
  switcher.shown = windows
  switcher.mode = mode
  switcher.filter = ""
  switcher.active = true
  switcher.alt_down = true -- the bind that got us here needs Alt held
  switcher.started = os.time()

  -- Entry 1 is where you are, so one tap lands on entry 2 and one back-tap
  -- wraps to the oldest.
  switcher.index = delta % #switcher.shown + 1

  hl.dispatch(hl.dsp.submap(SUBMAP))
  if poll then poll:set_enabled(true) end
  redraw()
end

local function step(delta, mode)
  if not switcher.active then
    start(mode or "all", delta)
    return
  end
  if #switcher.shown == 0 then return end
  switcher.index = (switcher.index - 1 + delta) % #switcher.shown + 1
  redraw()
end

local function vertical(direction)
  local width = columns()
  local count = #switcher.shown
  if count <= width then return step(direction) end
  local column = (switcher.index - 1) % width
  local row = (switcher.index - 1) // width
  local next_row = (row + direction) % math.ceil(count / width)
  switcher.index = math.min(count, next_row * width + column + 1)
  redraw()
end

local function set_filter(text)
  switcher.filter = text
  refilter()
  -- With no filter the list is back in recency order, where row 1 is the
  -- window you are on; the cursor goes to row 2, as it did at the start.
  switcher.index = (text == "" and #switcher.shown > 1) and 2 or 1
  redraw()
end

local function type_char(char)
  if switcher.active and #switcher.filter < 128 then set_filter(switcher.filter .. char) end
end

local function backspace()
  if not switcher.active or switcher.filter == "" then return end
  set_filter(switcher.filter:sub(1, -2))
end

local function clear_filter()
  if switcher.active and switcher.filter ~= "" then set_filter("") end
end

local function close_selected()
  if not switcher.active then return end
  local target = switcher.shown[switcher.index]
  if not target then return end

  dispatch_later(string.format('hl.dsp.window.close({ window = "address:%s" })', target.address))

  for i, w in ipairs(switcher.windows) do
    if w.address == target.address then table.remove(switcher.windows, i) break end
  end
  refilter()
  if #switcher.shown == 0 and switcher.filter == "" then
    teardown()
    return
  end
  if switcher.index > #switcher.shown then switcher.index = math.max(1, #switcher.shown) end
  redraw()
end

local function valid_row(row)
  return switcher.active and row >= 0 and row < #switcher.shown
end

-- The panel's own watchdog calls this if it ever outlives a switch.
_G.__alt_tab_plus_cancel = teardown

_G.__alt_tab_plus_direction = function(direction)
  switcher.direction = direction == -1 and -1 or 1
end

-- The pointer, from the panel. Rows arrive zero-based. Hovering moves the
-- cursor (the panel has already drawn it, so there is nothing to send back);
-- a click switches to that window.
_G.__alt_tab_plus_point = function(row)
  if valid_row(row) then switcher.index = row + 1 end
end

_G.__alt_tab_plus_pick = function(row)
  if not valid_row(row) then return end
  switcher.index = row + 1
  commit()
end

-- Keys -----------------------------------------------------------------------

for _, keys in ipairs({ "ALT + TAB", "ALT + SHIFT + TAB", "ALT + grave" }) do
  hl.unbind(keys)
end
hl.bind("ALT + TAB", function() step(1) end, { description = "Alt Tab Plus UD: switch window" })
hl.bind("ALT + SHIFT + TAB", function() step(-1) end, { description = "Alt Tab Plus UD: switch window (reverse)" })
hl.bind("ALT + grave", function() step(1, "app") end, { description = "Alt Tab Plus UD: switch window of this app" })

hl.define_submap(SUBMAP, function()
  hl.bind("ALT + TAB", function() step(1) end)
  hl.bind("ALT + SHIFT + TAB", function() step(-1) end)
  hl.bind("ALT + grave", function() step(1) end)
  hl.bind("ALT + SHIFT + grave", function() step(-1) end)
  hl.bind("ALT + RIGHT", function() step(switcher.direction) end, { repeating = true })
  hl.bind("ALT + LEFT", function() step(-switcher.direction) end, { repeating = true })
  hl.bind("ALT + DOWN", function() vertical(1) end, { repeating = true })
  hl.bind("ALT + UP", function() vertical(-1) end, { repeating = true })
  for index = 1, 10 do
    hl.bind("ALT + " .. (index % 10), function()
      if switcher.shown[index] then
        switcher.index = index
        redraw()
      end
    end)
  end
  hl.bind("ALT + RETURN", commit)
  hl.bind("ALT + ESCAPE", teardown)
  hl.bind("ESCAPE", teardown)
  hl.bind("ALT + BACKSPACE", backspace, { repeating = true })
  hl.bind("ALT + CTRL + j", function() step(1) end, { repeating = true })
  hl.bind("ALT + CTRL + k", function() step(-1) end, { repeating = true })
  hl.bind("ALT + CTRL + h", backspace, { repeating = true })
  hl.bind("ALT + CTRL + u", clear_filter)
  hl.bind("ALT + DELETE", close_selected)
  hl.bind("ALT + CTRL + w", close_selected)

  for code = string.byte("a"), string.byte("z") do
    local char = string.char(code)
    hl.bind("ALT + " .. char, function() type_char(char) end)
  end
  for key, char in pairs({ space = " ", minus = "-", period = "." }) do
    hl.bind("ALT + " .. key, function() type_char(char) end)
  end

  -- Everything else is swallowed while the list is up.
  hl.bind("catchall", hl.dsp.no_op())
end)

-- A release bind on a modifier only fires when it is tapped alone, and Tab in
-- between cancels it, so the raw key stream is read instead. This runs for
-- every key on the system: two compares unless a switch is up.
hl.on("input.keyboard.key", function(keycode, _, state)
  if not ALT_KEYCODES[keycode] then return end
  switcher.alt_down = state ~= 0
  if state == 0 and switcher.active then commit() end
end)

-- Belt and braces: if the release event is ever missed, or the list has been
-- up far too long, end the switch rather than hold the keyboard in the submap.
poll = hl.timer(function()
  if not switcher.active then return end
  if not switcher.alt_down then
    commit()
  elseif (os.time() - switcher.started) * 1000 > TIMEOUT_MS then
    teardown()
  end
end, { timeout = 250, type = "repeat" })
poll:set_enabled(false)
