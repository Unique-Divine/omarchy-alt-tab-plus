# Alt Tab Plus UD

Alt+Tab window switcher for Omarchy with live previews across workspaces.
Type to filter by app or title, press a number, then release Alt to switch.

![Starting in Herdr, type chr to filter six windows to three Chrome results and press 2 to select Omarchy Plugins](preview.gif)

[View the six-window screenshot](preview.png)

Tap Alt+Tab to flip back immediately. Hold Alt after pressing Tab to see
the list and up to nine previews. For example, type `chr` and press `2`
to select the second matching window, even if both are on the same workspace.
Each browser window counts once, regardless of how many tabs it contains.

## Install

Requires Omarchy's Quickshell desktop, Hyprland with Lua bindings and
`hyprctl`. Tested on Omarchy 4.6.1 and Hyprland 0.57.2. The panel captures
windows through Quickshell while visible and uses app icons when frames
are unavailable.

1. Install the panel.

   ```sh
   omarchy plugin add https://github.com/Unique-Divine/omarchy-alt-tab-plus.git --enable
   ```

2. Comment out any previous third-party Alt+Tab loader. Add this block at
   the end of `~/.config/hypr/bindings.lua`. It replaces the default
   Alt+Tab, Alt+Shift+Tab and Alt+backtick bindings when loaded.

   ```lua
   local switcher = os.getenv("HOME") .. "/.config/omarchy/plugins/io.github.unique-divine.alt-tab-plus/bindings.lua"
   local file = io.open(switcher, "r")
   if file then
     file:close()
     dofile(switcher)
   end
   ```

3. Run `hyprctl reload`, then `hyprctl configerrors`. With at least two
   windows open, hold Alt and tap Tab.

## Keys

Keep Alt held while browsing. Release it to focus the highlighted window.

| Key | Action |
| --- | --- |
| Tab / Shift+Tab | Next / previous in recent focus order |
| Backtick | Start with windows of the focused app |
| Letters, space, period, minus | Fuzzy search |
| 1 through 9, 0 | Select result 1 through 10 in the current list |
| Arrow keys | Move through previews |
| Ctrl+J / Ctrl+K | Next / previous row in the list |
| Backspace or Ctrl+H / Ctrl+U | Erase one character / clear search |
| Ctrl+W or Delete | Close the selected window |
| Enter or click | Switch immediately |
| Escape or click outside | Cancel |

The grid scrolls as you move. Search or use Tab to reach results beyond
the first ten. Windows on special workspaces are excluded.

## Troubleshooting and Updates

If the stock switcher opens, check `hyprctl configerrors` and look for
Alt Tab Plus UD in `omarchy menu keybindings --print`. If the panel is
missing, check `omarchy plugin list` and run
`omarchy plugin enable io.github.unique-divine.alt-tab-plus`.
The command `omarchy-shell io.github.unique-divine.alt-tab-plus state`
should return `closed` while idle.

To update, run `omarchy plugin update io.github.unique-divine.alt-tab-plus`
then run `omarchy restart shell` and `hyprctl reload` so the panel and Lua
controller use the same message format. The controller sends up to 252 window
addresses per page and your search query. The panel reads titles locally.
Search uses the first 1024 bytes of each title and 256 bytes of each app class.

## Remove or Restore the Previous Switcher

Remove the block above, restore any previous loader you commented out,
then run the following. Disabling only the panel leaves the keyboard
bindings loaded until you remove the block and reload.

```sh
hyprctl reload
hyprctl configerrors
omarchy plugin remove io.github.unique-divine.alt-tab-plus
```

## Credits

Derived from [Jumpy](https://github.com/gran-software-solutions/jumpy-omarchy-plugin)
by Gran Software Solutions under the [MIT license](LICENSE.md).
[Window Overview](https://github.com/sschuez/omarchy-window-overview) inspired
the live thumbnail grid and [Fathom](https://github.com/mtolhuys/fathom)
inspired the sizing and styling of the previews.
