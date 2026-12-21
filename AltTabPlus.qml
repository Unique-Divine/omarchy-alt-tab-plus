// Alt Tab Plus UD: the window list for the Alt+Tab switcher.
//
// Display only. bindings.lua, loaded from the Hyprland config, owns the keys, the
// frozen window list, the filter and the cursor, and drives this panel.
//
// The list arrives most recent first, one row per window: the app's icon and
// name on the left, the title, and the workspace number on the right.
//
// The panel never takes keyboard focus: while a switch is up, Hyprland's "alt-tab-plus"
// submap swallows stray keys, so a grab here would only add a way to get stuck.
// A quick Alt+Tab is committed before showDelay runs out, so the list is never
// drawn for it and the flip feels instant.
//
// Colours and type come from the active Omarchy theme and font.

import Quickshell
import Quickshell.Hyprland
import Quickshell.Widgets
import Quickshell.Io
import Quickshell.Wayland
import QtQuick
import QtQuick.Effects
import QtQuick.Layouts
import qs.Commons
import qs.Commons as Commons

Item {
  id: root

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  // Injected by Omarchy's panel loader.
  property var shell: null
  property var manifest: null

  property bool active: false   // a switch is in progress
  property bool opened: false   // ...and has been held long enough to draw
  property var windows: []
  property int selectedIndex: 0
  property string filterText: ""
  property int total: 0
  property int matches: 0
  property int offset: 0

  function lookup(address) {
    if (!root.opened || !address) return null
    return Hyprland.toplevels.values.find(w =>
      String(w.address).replace(/^0x/, "") === address.slice(2)) || null
  }

  function bounded(text, limit) {
    return String(text || "").slice(0, limit).replace(/[\uD800-\uDBFF]$/, "")
  }

  function appClassOf(w) {
    return w ? bounded(w.lastIpcObject?.class || w.wayland?.appId, 256) : ""
  }

  readonly property int showDelay: 90

  // ---- colour, from the theme ----
  readonly property color background: Commons.Color.menu.background
  readonly property color foreground: Commons.Color.menu.text
  readonly property color accent: Commons.Color.accent
  readonly property bool lightTheme: background.hslLightness > 0.5
  readonly property color hairline: Util.alpha(foreground, lightTheme ? 0.07 : 0.10)
  readonly property color frame: Util.alpha(foreground, lightTheme ? 0.10 : 0.14)
  readonly property color faint: Util.alpha(foreground, 0.42)
  readonly property color muted: Util.alpha(foreground, 0.62)
  readonly property color cursorFill: Util.alpha(accent, 0.16)
  readonly property color scrim: Util.alpha("#000000", lightTheme ? 0.24 : 0.48)

  // ---- type ----
  // The Omarchy system font, as set with `omarchy font set`, matches
  // the bar and the menus.
  readonly property string sans: Style.font.menuFamily
  readonly property int rowFont: Style.font.body                          // 12 at the default size
  readonly property int labelFont: Math.max(9, Math.round(Style.font.caption * 0.95))
  readonly property int footFont: Math.max(9, Math.round(rowFont * 0.8))

  // ---- measure ----
  readonly property int rowHeight: Style.space(32)
  readonly property int appColumn: Style.space(150)
  readonly property int wsColumn: Style.space(28)
  readonly property int rowPadding: Style.space(10)
  readonly property int iconSize: Style.space(20)
  readonly property int maxRows: Math.max(2, Math.min(10, Math.floor(panel.height * 0.32 / rowHeight)))
  readonly property int cardRadius: Style.space(12)
  readonly property int cardWidth: Math.min(Style.space(1080), panel.width * 0.88)
  property int columns: 1
  readonly property bool mirrored: Commons.I18n.rightToLeft
  onMirroredChanged: if (opened) syncDirection()

  function syncDirection() {
    const forward = Util.readingKey({key: Qt.Key_Right}) === Qt.Key_Right
    root.callLua(forward ? "__alt_tab_plus_direction(1)" : "__alt_tab_plus_direction(-1)")
  }
  readonly property int previewCount: Math.min(windows.length, 9)
  readonly property int gridRows: Math.ceil(previewCount / columns)
  // Scroll by a whole row so the arrow keys keep their spatial meaning.
  property int firstRow: 0
  readonly property int firstPreview: firstRow * columns

  readonly property int listHeight: Math.max(1, Math.min(root.windows.length, root.maxRows)) * root.rowHeight

  // ---- pointer ----
  // The pointer may already rest over the list when it opens, so hovering only
  // takes the cursor once the pointer has actually moved.
  property point pointerOrigin: Qt.point(-1, -1)
  property bool pointerLive: false

  function pointerMoved(x, y) {
    if (root.pointerOrigin.x < 0) { root.pointerOrigin = Qt.point(x, y); return false }
    if (!root.pointerLive && Math.abs(x - root.pointerOrigin.x) + Math.abs(y - root.pointerOrigin.y) > 6)
      root.pointerLive = true
    return root.pointerLive
  }

  // Calls back into bindings.lua, which lives inside Hyprland.
  function callLua(expression) {
    Quickshell.execDetached(["hyprctl", "eval", expression])
  }

  function pointAt(index) {
    if (index === root.selectedIndex) return
    root.selectedIndex = index
    watchdog.restart()
    root.callLua("__alt_tab_plus_point(" + (root.offset + index) + ")")
  }

  function pickAt(index) {
    root.callLua("__alt_tab_plus_pick(" + (root.offset + index) + ")")
  }

  function cancel() {
    root.callLua("__alt_tab_plus_cancel()")
  }

  function friendlyAppName(appClass) {
    const raw = String(appClass || "").trim()
    if (!raw) return strings.t("unknown")
    const entry = DesktopEntries.heuristicLookup(raw)
    if (entry && entry.name) return String(entry.name)
    let name = raw.replace(/^steam_app_/i, "")
    if (name.indexOf(".") !== -1) name = name.split(".").pop()
    name = name.replace(/[_-]+/g, " ").trim()
    return name.replace(/(^|\s)\S/g, function(letter) { return letter.toUpperCase() })
  }

  function appIcon(appClass) {
    const raw = String(appClass || "").trim()
    const entry = raw ? DesktopEntries.heuristicLookup(raw) : null
    const icon = entry ? String(entry.icon || "") : ""
    if (icon.indexOf("file://") === 0 || icon.indexOf("image://") === 0) return icon
    if (icon.charAt(0) === "/") return Util.fileUrl(icon)
    return Quickshell.iconPath(icon || "application-x-executable", true)
  }

  function show(payloadJson) {
    // Armed before anything that can throw, so a bad payload can never strand
    // the panel on screen.
    watchdog.restart()

    let payload
    try {
      if (payloadJson.length > 16384 || /[^ -~]/.test(payloadJson))
        throw new Error("Invalid message size or encoding")
      payload = JSON.parse(payloadJson)
      if (!Array.isArray(payload.windows) || payload.windows.length > 256
          || !payload.windows.every(a => typeof a === "string" && /^0x[0-9a-fA-F]{1,16}$/.test(a))
          || ![1, 2, 3].includes(payload.columns)
          || !Number.isInteger(payload.index) || payload.index < 0
          || payload.index >= Math.max(1, payload.windows.length)
          || typeof payload.filter !== "string" || !/^[a-z .-]{0,128}$/.test(payload.filter)
          || ![payload.offset, payload.matches, payload.total].every(n =>
            Number.isInteger(n) && n >= 0 && n <= 2147483647)
          || payload.matches > payload.total || payload.offset > payload.matches
          || payload.windows.length !== Math.min(252, payload.matches - payload.offset))
        throw new Error("Invalid switcher state")
    } catch (error) {
      console.warn("Alt Tab Plus UD: invalid switcher message")
      root.hide()
      return
    }

    if (!root.active || root.filterText !== payload.filter || root.offset !== payload.offset) root.firstRow = 0
    root.offset = payload.offset
    root.matches = payload.matches
    root.columns = payload.columns
    root.windows = payload.windows || []
    root.selectedIndex = payload.index || 0
    const selectedRow = Math.floor(root.selectedIndex / root.columns)
    const lastStart = Math.max(0, Math.ceil(root.windows.length / root.columns) - 3)
    root.firstRow = Math.min(lastStart, selectedRow, Math.max(root.firstRow, selectedRow - 2))
    root.filterText = payload.filter || ""
    root.total = payload.total || root.windows.length

    if (!root.active) {
      Hyprland.refreshToplevels()
      root.active = true
      root.pointerOrigin = Qt.point(-1, -1)
      root.pointerLive = false
      revealTimer.restart()
    }
  }

  function hide() {
    watchdog.stop()
    revealTimer.stop()
    root.active = false
    root.opened = false
    root.windows = []
  }

  Timer {
    id: revealTimer
    interval: root.showDelay
    onTriggered: {
      if (!root.active) return
      root.opened = true
      root.syncDirection()
    }
  }

  // If bindings.lua ever misses the end of a switch, give up and tell it to reset,
  // so the two halves cannot disagree about whether a switch is running.
  Timer {
    id: watchdog
    interval: 20000
    onTriggered: {
      root.hide()
      root.cancel()
    }
  }

  IpcHandler {
    target: "io.github.unique-divine.alt-tab-plus"

    function show(payloadJson: string): string {
      root.show(payloadJson)
      return "ok"
    }

    function hide(): string {
      root.hide()
      return "ok"
    }

    function state(): string {
      return root.opened ? "open" : (root.active ? "pending" : "closed")
    }
  }

  // A small keycap: faint face, hairline edge and a slightly deeper bottom
  // edge, so it reads as a key. `glyph` draws a Nerd Font key icon instead of
  // text (the theme font carries them).
  component KeyCap: Item {
    id: cap
    property string label
    property bool glyph: false
    width: Math.max(height, capText.implicitWidth + Style.space(9))
    height: Math.round(root.footFont * 1.75)

    Rectangle {   // the key's side, peeking out below the face
      anchors.fill: parent
      radius: Style.space(4)
      color: Util.alpha(root.foreground, root.lightTheme ? 0.10 : 0.18)
    }
    Rectangle {   // the face
      anchors.fill: parent
      anchors.bottomMargin: 1.5
      radius: Style.space(4)
      color: root.lightTheme ? Qt.lighter(root.background, 1.0) : Qt.lighter(root.background, 1.35)
      border.width: 1
      border.color: Util.alpha(root.foreground, root.lightTheme ? 0.11 : 0.16)
    }
    Text {
      id: capText
      anchors.centerIn: parent
      anchors.verticalCenterOffset: -0.75
      textFormat: Text.PlainText
      text: cap.label
      color: root.muted
      font.family: cap.glyph ? Style.font.family : root.sans
      font.pixelSize: cap.glyph ? Math.round(root.footFont * 1.15) : root.footFont
      font.weight: Font.Medium
    }
  }

  // Keys and what they do. A key written as "@name" is drawn as an icon.
  component Hint: Row {
    id: hint
    property var keys: []
    property string action
    spacing: Style.space(5)

    Row {
      spacing: Style.space(2)
      anchors.verticalCenter: parent.verticalCenter
      Repeater {
        model: hint.keys
        delegate: KeyCap {
          required property var modelData
          readonly property var icons: ({ "@tab": "\u{F0312}", "@ctrl": "\u{F0634}" })
          glyph: String(modelData).charAt(0) === "@"
          label: glyph ? icons[modelData] : modelData
        }
      }
    }
    Text {
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      text: hint.action
      color: root.faint
      font.family: root.sans
      font.pixelSize: root.footFont
    }
  }

  component RowText: Text {
    // Every text in a row fills the row's height and centres in it, so the
    // app name, title and workspace share one baseline.
    Layout.fillHeight: true
    textFormat: Text.PlainText
    elide: Text.ElideRight
    font.family: root.sans
    font.pixelSize: root.rowFont
    font.features: { "tnum": 1 }
    verticalAlignment: Text.AlignVCenter
  }

  component Badge: Rectangle {
    id: badge
    required property int slotIndex
    required property bool selected
    implicitWidth: Style.space(23)
    implicitHeight: Style.space(21)
    radius: Style.space(6)
    color: selected ? root.accent : Qt.tint(root.background, root.frame)
    Text {
      anchors.centerIn: parent
      textFormat: Text.PlainText
      text: badge.slotIndex < 10 ? String((badge.slotIndex + 1) % 10) : ""
      color: badge.selected ? root.background : root.foreground
      font.family: root.sans
      font.pixelSize: root.rowFont
      font.weight: Font.DemiBold
    }
  }

  PanelWindow {
    id: panel

    visible: root.opened
    anchors { top: true; bottom: true; left: true; right: true }
    color: "transparent"
    WlrLayershell.namespace: "io.github.unique-divine.alt-tab-plus"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
    exclusionMode: ExclusionMode.Ignore

    Rectangle {
      anchors.fill: parent
      color: root.scrim
    }

    // A click outside the card cancels the switch.
    MouseArea {
      anchors.fill: parent
      onClicked: root.cancel()
    }

    Item {
      id: stage
      LayoutMirroring.enabled: root.mirrored
      LayoutMirroring.childrenInherit: true
      width: root.cardWidth
      height: column.implicitHeight + Style.space(12)
      anchors.centerIn: parent

      // Two shadows: a wide, soft one for lift and a tight one for the edge.
      RectangularShadow {
        anchors.fill: card
        radius: root.cardRadius
        offset: Qt.vector2d(0, Style.space(18))
        blur: Style.space(56)
        spread: -Style.space(8)
        color: Util.alpha("#000000", root.lightTheme ? 0.22 : 0.50)
      }
      RectangularShadow {
        anchors.fill: card
        radius: root.cardRadius
        offset: Qt.vector2d(0, 1)
        blur: Style.space(4)
        color: Util.alpha("#000000", root.lightTheme ? 0.08 : 0.30)
      }

      Rectangle {
        id: card
        anchors.fill: parent
        radius: root.cardRadius
        color: root.background
        border.width: 1
        border.color: root.frame

        // Clicks on the card itself (header, padding) must not reach the
        // cancel area behind it.
        MouseArea { anchors.fill: parent }

        // A one-pixel light edge along the top, like a lit bevel.
        Rectangle {
          anchors.top: parent.top
          anchors.topMargin: 1
          anchors.horizontalCenter: parent.horizontalCenter
          width: parent.width - root.cardRadius * 2
          height: 1
          color: Util.alpha("#ffffff", root.lightTheme ? 0.7 : 0.06)
        }

        Column {
          id: column
          anchors.fill: parent
          anchors.margins: Style.space(6)
          spacing: 0

          // ---- header: what you typed (or how many windows) and the column label ----
          Item {
            width: parent.width
            height: Style.space(36)

            Row {
              anchors.left: parent.left
              anchors.leftMargin: root.rowPadding
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(10)

              // Search glyph, the typed filter and a caret, while you type.
              Row {
                visible: root.filterText.length > 0
                spacing: Style.space(2)
                anchors.verticalCenter: parent.verticalCenter

                Text {
                  anchors.verticalCenter: parent.verticalCenter
                  rightPadding: Style.space(6)
                  textFormat: Text.PlainText
                  text: "\u{F0349}"   // nf-md-magnify, from the theme's Nerd Font
                  color: root.faint
                  font.family: Style.font.family
                  font.pixelSize: Math.round(root.rowFont * 1.25)
                }

                RowText {
                  text: root.filterText
                  color: root.foreground
                  font.pixelSize: Math.round(root.rowFont * 1.1)
                  font.weight: Font.Medium
                  width: Math.min(implicitWidth, root.cardWidth * 0.50)
                }
                Rectangle {
                  width: 2
                  height: Math.round(root.rowFont * 1.2)
                  radius: 1
                  color: root.accent
                  anchors.verticalCenter: parent.verticalCenter
                }
              }

              RowText {
                anchors.verticalCenter: parent.verticalCenter
                text: root.filterText.length > 0
                      ? strings.t("filtered").arg(Commons.I18n.formatNumber(root.matches)).arg(Commons.I18n.formatNumber(root.total))
                      : strings.tn("windows", root.total).arg(Commons.I18n.formatNumber(root.total))
                color: root.faint
                font.pixelSize: Math.round(root.rowFont * 0.93)
                elide: Text.ElideNone
              }
            }

            Text {
              anchors.right: parent.right
              anchors.rightMargin: root.rowPadding
              anchors.verticalCenter: parent.verticalCenter
              textFormat: Text.PlainText
              text: strings.t("workspace")
              color: root.faint
              font.family: root.sans
              font.weight: Font.DemiBold
              font.pixelSize: root.labelFont
              font.letterSpacing: 1.4
            }

            Rectangle {
              anchors.bottom: parent.bottom
              anchors.left: parent.left
              anchors.right: parent.right
              anchors.leftMargin: root.rowPadding
              anchors.rightMargin: root.rowPadding
              height: 1
              color: root.hairline
            }
          }

          // Air between the header rule and the first row.
          Item { width: parent.width; height: Style.space(4) }

          ListView {
            id: list
            width: parent.width
            height: root.listHeight
            clip: true
            interactive: false
            model: root.windows
            currentIndex: root.selectedIndex
            highlightMoveDuration: 0
            preferredHighlightBegin: 0
            preferredHighlightEnd: height
            highlightRangeMode: ListView.ApplyRange

            RowText {
              anchors.centerIn: parent
              visible: root.windows.length === 0
              text: strings.t("empty").arg(root.filterText)
              color: root.faint
            }

            delegate: Item {
              id: row
              required property int index
              required property string modelData
              readonly property var client: root.lookup(modelData)
              readonly property string appClass: root.appClassOf(client)
              readonly property bool selected: index === root.selectedIndex

              width: list.width
              height: root.rowHeight

              Rectangle {
                id: pill
                anchors.fill: parent
                radius: Style.space(8)
                color: row.selected ? root.cursorFill : "transparent"

                RowLayout {
                  anchors.fill: parent
                  anchors.leftMargin: root.rowPadding
                  anchors.rightMargin: root.rowPadding
                  spacing: Style.space(10)

                  Badge {
                    slotIndex: root.offset + row.index
                    selected: row.selected
                    opacity: root.offset + row.index < 10 ? 1 : 0
                  }

                  // App column: icon and name, on every row.
                  RowLayout {
                    Layout.preferredWidth: root.appColumn
                    Layout.minimumWidth: root.appColumn
                    Layout.maximumWidth: root.appColumn
                    Layout.fillHeight: true
                    spacing: Style.space(10)

                    Image {
                      Layout.preferredWidth: root.iconSize
                      Layout.preferredHeight: root.iconSize
                      Layout.alignment: Qt.AlignVCenter
                      fillMode: Image.PreserveAspectFit
                      sourceSize.width: width * Screen.devicePixelRatio
                      sourceSize.height: height * Screen.devicePixelRatio
                      source: root.appIcon(row.appClass)
                      asynchronous: true
                      smooth: true
                      mipmap: true
                    }

                    RowText {
                      Layout.fillWidth: true
                      text: root.friendlyAppName(row.appClass)
                      color: row.selected ? root.foreground : root.muted
                      font.weight: Font.Medium
                    }
                  }

                  RowText {
                    Layout.fillWidth: true
                    text: root.bounded(row.client?.title, 1024) || root.friendlyAppName(row.appClass)
                    color: row.client?.activated && !row.selected ? root.muted : root.foreground
                    font.weight: row.selected ? Font.Medium : Font.Normal
                  }

                  RowText {
                    Layout.preferredWidth: root.wsColumn
                    horizontalAlignment: Text.AlignRight
                    text: root.bounded(row.client?.workspace?.name, 64)
                    color: row.selected ? root.accent : root.faint
                    font.weight: row.selected ? Font.DemiBold : Font.Normal
                  }
                }
              }

              // Hover takes the cursor, a click switches to the window.
              MouseArea {
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onPositionChanged: function(mouse) {
                  const p = mapToItem(null, mouse.x, mouse.y)
                  if (root.pointerMoved(p.x, p.y)) root.pointAt(row.index)
                }
                onClicked: root.pickAt(row.index)
              }
            }
          }

          Item {
            id: grid
            width: parent.width
            readonly property int gap: Style.space(12)
            readonly property int tileWidth: Math.floor((width - (root.columns + 1) * gap) / root.columns)
            readonly property int tileHeight: Math.max(1, Math.floor(Math.min(
              tileWidth * 0.60,
              (panel.height * 0.91 - root.listHeight - Style.space(90) -
               (root.gridRows + 1) * gap) / Math.max(1, root.gridRows))))
            height: root.previewCount ? root.gridRows * (tileHeight + gap) + gap : 0

            Repeater {
              model: root.opened ? root.previewCount : 0
              delegate: Rectangle {
                id: tile
                required property int index
                readonly property int slotIndex: root.firstPreview + index
                readonly property var entry: root.windows[slotIndex]
                readonly property bool selected: slotIndex === root.selectedIndex
                readonly property var toplevel: root.lookup(entry)
                visible: !!entry
                width: grid.tileWidth
                height: grid.tileHeight
                readonly property int columnIndex: index % root.columns
                x: grid.gap + (root.mirrored ? root.columns - 1 - columnIndex : columnIndex) * (width + grid.gap)
                y: grid.gap + Math.floor(index / root.columns) * (height + grid.gap)
                color: Qt.tint(root.background, Util.alpha("#000000", 0.22))
                radius: Style.space(10)
                border.width: selected ? Style.space(3) : 1
                border.color: selected ? root.accent : root.frame

                ClippingRectangle {
                  id: viewport
                  anchors.fill: parent
                  anchors.margins: Style.space(5)
                  radius: Style.space(6)
                  color: "transparent"
                  ScreencopyView {
                    id: shot
                    anchors.centerIn: parent
                    captureSource: tile.toplevel ? tile.toplevel.wayland : null
                    live: true
                    readonly property real fit: sourceSize.width && sourceSize.height
                      ? Math.min(viewport.width / sourceSize.width, viewport.height / sourceSize.height) : 0
                    width: sourceSize.width * fit
                    height: sourceSize.height * fit
                  }
                  Image {
                    anchors.centerIn: parent
                    visible: !shot.hasContent
                    width: Math.min(Style.space(52), parent.height * 0.4)
                    height: width
                    source: tile.entry ? root.appIcon(root.appClassOf(tile.toplevel)) : ""
                  }
                }

                Badge {
                  anchors.left: parent.left
                  anchors.top: parent.top
                  anchors.margins: Style.space(10)
                  slotIndex: tile.slotIndex
                  selected: tile.selected
                  visible: root.offset + slotIndex < 10
                }
                MouseArea {
                  anchors.fill: parent
                  hoverEnabled: true
                  cursorShape: Qt.PointingHandCursor
                  onPositionChanged: function(mouse) {
                    const p = mapToItem(null, mouse.x, mouse.y)
                    if (root.pointerMoved(p.x, p.y)) root.pointAt(tile.slotIndex)
                  }
                  onClicked: root.pickAt(tile.slotIndex)
                }
              }
            }
          }

          // ---- footer: the keys, while Alt is held ----
          Item {
            width: parent.width
            height: Style.space(32)

            Rectangle {
              anchors.top: parent.top
              anchors.topMargin: Style.space(4)
              anchors.left: parent.left
              anchors.right: parent.right
              anchors.leftMargin: root.rowPadding
              anchors.rightMargin: root.rowPadding
              height: 1
              color: root.hairline
            }

            Hint {
              anchors.left: parent.left
              anchors.leftMargin: root.rowPadding
              anchors.verticalCenter: parent.verticalCenter
              anchors.verticalCenterOffset: Style.space(2)
              keys: ["1–9", "0"]
              action: strings.t("select")
            }

            Row {
              anchors.right: parent.right
              anchors.rightMargin: root.rowPadding
              anchors.verticalCenter: parent.verticalCenter
              anchors.verticalCenterOffset: Style.space(2)
              spacing: Style.space(14)
              visible: width + Style.space(240) < parent.width

              Hint { keys: ["@tab"]; action: strings.t("next") }
              Hint { keys: ["@ctrl", "J", "K"]; action: strings.t("move") }
              Hint { keys: ["@ctrl", "W"]; action: strings.t("close") }
              Hint { keys: ["@ctrl", "U"]; action: strings.t("clear") }
              Hint { keys: ["Esc"]; action: strings.t("cancel") }
            }
          }
        }
      }
    }
  }
}
