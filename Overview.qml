import QtQuick
import QtQuick.Effects
import Quickshell
import Quickshell.Io
import Quickshell.Widgets
import Quickshell.Wayland
import Quickshell.Hyprland
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "model/OverviewModel.js" as Model
import "model/Dispatch.js" as Dispatch
import "model/Settings.js" as Settings

// Mission Control for Omarchy — the overlay surface.
//
// One keep-loaded OverlayWindow. Window metadata comes from `hyprctl clients -j`
// (full fields: tags, floating, fullscreen, groups), matched to Quickshell
// toplevels by normalised address for the ScreencopyView capture source.
// Workspace/monitor models come from the Quickshell Hyprland singletons. Every
// window operation is a Lua dispatch built and validated in model/Dispatch.js.
//
// Capture policy is static-first: thumbnails are single-shot; only the selected
// tile and Quick Look stream live, and the whole grid is capped. That keeps the
// surface usable on weak GPUs (Intel HD 3000 / AMD Turks) and avoids the
// per-open overlay churn implicated in Quickshell issue #22584.
//
// Modes: "overview" (grouped by space), "app" (one app's windows), "desktop"
// (visual Show Desktop). Drag-to-space is resolved by hit-testing the tile
// DragHandler's scene position against the space cards (DropArea did not
// deliver drops inside this layer overlay).
Item {
  id: root

  property string omarchyPath: Quickshell.env("OMARCHY_PATH")
  property var shell: null
  property var manifest: null
  readonly property string pluginId: (manifest && manifest.id)
    ? String(manifest.id) : "io.github.hornos.mission-control"

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  // ---- host contract ------------------------------------------------------
  property bool opened: false
  property bool trackingGesture: false
  // The always-loaded Service singleton (injected by the shell). It owns the
  // workspace-mode map so symbols are ready before the overlay opens.
  property var service: null

  // ---- model state --------------------------------------------------------
  property var rawClients: []
  property var windows: []
  property var entries: []
  property var visibleWindows: []
  property var appChipGroups: []
  property var toplevelMap: ({})
  property var pendingMoves: []
  property var detachingAddresses: ({})
  property int ignoreWorkspaceUntil: 0

  // ---- ui state -----------------------------------------------------------
  property string mode: "overview"
  property string scope: "monitor"
  property string query: ""
  property string appFilter: ""
  property int activeWorkspaceId: 0
  property int focusedBlock: 0
  property string focusedMonitorName: ""
  property int selectedIndex: -1
  readonly property string selectedAddress: root.dragAddress === "" ? root.addrAt(root.selectedIndex) : ""
  property bool quickLook: false
  property bool showHelp: false
  property var killTarget: null
  property bool searchActive: false
  property bool pendingAppActive: false
  // Delayed live-capture address so sweeping the pointer across tiles does not
  // spin up Screencopy streams on every hover pixel (important on weak GPUs).
  property string liveAddress: ""
  // A space picked in the Spaces bar: the grid previews that space's windows
  // instead of switching. 0 = none (show the whole overview).
  property int selectedSpaceId: 0
  property string dragAddress: ""
  property int dragSourceWorkspaceId: 0
  property int dropTargetId: 0
  property point dragPoint: Qt.point(-1, -1)
  property var activeDragHandler: null
  property double lastDragEndMs: 0
  property string toastText: ""
  property string wallpaperUrl: ""

  // In-place diffed ListModel for the bottom window grid so updates (drag-to-space,
  // workspace refreshes, title changes) mutate existing rows instead of destroying
  // and recreating ScreencopyView delegates (which caused flicker + icon flashes).
  ListModel { id: tileModel }

  // Shared sampler for whichever DragHandler (bottom tile or top mini-window)
  // is currently dragging, so the floating ghost and target Space card stay live.
  Timer {
    id: dragSampler
    interval: 30
    repeat: true
    running: root.activeDragHandler !== null && root.activeDragHandler.active
    onTriggered: {
      if (!root.activeDragHandler || !root.activeDragHandler.active) return
      root.dragPoint = root.activeDragHandler.centroid.scenePosition
      var hit = root.resolveDropTargetAt(root.dragPoint.x, root.dragPoint.y)
      root.dropTargetId = (hit > 0 && hit !== root.dragSourceWorkspaceId) ? hit : 0
    }
  }

  onSelectedIndexChanged: {
    if (!root.opened || !root.cfg().liveSelectedTile) {
      liveDwellTimer.stop()
      root.liveAddress = ""
      return
    }
    var addr = root.addrAt(root.selectedIndex)
    if (addr === root.liveAddress) return
    root.liveAddress = ""
    if (addr !== "") liveDwellTimer.restart()
    else liveDwellTimer.stop()
  }

  Timer {
    id: liveDwellTimer
    interval: 180
    onTriggered: {
      if (!root.opened || !root.cfg().liveSelectedTile || root.dragAddress !== "") return
      var w = root.windowAt(root.selectedIndex)
      // Only stream live for windows on the active workspace: hidden-workspace
      // clients (like foot) stop committing frames after a resize/move, which
      // causes a live ScreencopyView to drop its buffer (hasContent = false).
      if (w && Number(w.workspaceId) === root.activeWorkspaceId && !w.minimized)
        root.liveAddress = w.address
      else
        root.liveAddress = ""
    }
  }

  // Frosted-glass backdrop: a one-shot still of the desktop, grabbed while the
  // overlay content is still at opacity 0 (OverlayWindow reveals lazily), then
  // blurred. A live capture would feed the overlay's own surface back into it.
  property var shotSource: null
  property int shotSerial: 0
  property var _iconCache: ({})

  // ---- settings (own copy; Service reads the same file) -------------------
  readonly property string settingsPath: Quickshell.env("HOME") + "/.config/omarchy/mission-control.json"
  WatchedFile {
    id: settingsFile
    path: root.settingsPath
    onTextChanged: settingsCache.values = Settings.parse(settingsFile.text)
  }
  QtObject {
    id: settingsCache
    property var values: Settings.cloneDefaults()
  }
  Component.onCompleted: settingsCache.values = Settings.parse(settingsFile.text)
  // Fallback alias so inline bindings stay short.
  function cfg() { return settingsCache.values }

  // Reactive read of the service-owned workspace mode map (Nerd Font glyphs match
  // the Omarchy bar). service.modeById is a property access, so the card re-renders
  // when the service refreshes it.
  function modeFor(id) {
    var map = (service && service.modeById) ? service.modeById : ({})
    var m = map[String(id)] || map["default"]
    return (m === "scrolling" || m === "floating" || m === "dwindle") ? m : "dwindle"
  }
  function modeGlyph(mode) {
    if (mode === "scrolling") return "󰝥"
    if (mode === "floating") return "󰔶"
    return "󱓻"
  }

  // ---- theme / metrics ----------------------------------------------------
  property color background: Color.menu.background
  property color foreground: Color.menu.text
  property color accent: Color.accent
  property color urgent: Color.urgent
  property color selectedText: Color.menu.selectedText
  property color cardFill: Color.menu.selectedBackground
  property color borderColor: Color.menu.border
  property color scrim: Color.menu.scrim
  // Preview canvas differs from a window's own background so a smaller window's
  // real rectangle and edges stay visible (letterboxed to the true aspect).
  readonly property color previewCanvas: Qt.rgba(0, 0, 0, 0.28)
  readonly property color previewEdge: Qt.rgba(foreground.r, foreground.g, foreground.b, 0.62)
  readonly property int radius: Style.cornerRadius
  property string fontFamily: Style.font.family
  property real shade: 0.72
  readonly property int outerMargin: Style.space(30)
  readonly property int gap: Style.space(12)

  // ======================================================================
  //  Surface
  // ======================================================================
  OverlayWindow {
    id: panel
    shown: root.opened
    WlrLayershell.namespace: root.pluginId + ".overlay"
    shownKeyboardFocus: root.trackingGesture ? WlrKeyboardFocus.None : WlrKeyboardFocus.Exclusive

    readonly property real spaceBarHeight: Math.max(Style.space(84), Math.floor(panel.height * 0.20))
    readonly property real searchHeight: Math.max(Style.space(40), Style.font.heading + Style.spacing.controlPaddingY * 2)

    // Frosted glass: one-shot desktop still, blurred. Only active when enabled
    // and only until Quick Look opens (which needs to see live content).
    Item {
      id: glassLayer
      anchors.fill: parent
      visible: root.cfg().frostedGlass && root.opened && !root.quickLook && desktopShot.hasContent
      z: -1

      ScreencopyView {
        id: desktopShot
        anchors.fill: parent
        captureSource: root.shotSource
        live: false
        paintCursor: false
        // Quarter-res still + blurMax 24 is visually identical to 1080p blur
        // while using 1/16th the GPU bandwidth on weak iGPUs/dGPUs.
        constraintSize: Qt.size(Math.max(1, Math.ceil(width / 4)), Math.max(1, Math.ceil(height / 4)))
      }
      MultiEffect {
        anchors.fill: desktopShot
        source: desktopShot
        autoPaddingEnabled: false
        blurEnabled: true
        blur: root.cfg().glassBlur
        blurMax: 24
        saturation: -0.05
      }
    }

    Rectangle {
      anchors.fill: parent
      // Lighter dim over the blur so it still reads as "smoothed desktop"; the
      // full shade remains for the opaque desktop-mode and no-glass fallbacks.
      color: Qt.rgba(0, 0, 0,
        root.mode === "desktop" ? 0.86
        : (glassLayer.visible ? root.cfg().glassDim : root.shade))
    }

    MouseArea {
      anchors.fill: parent
      enabled: root.dragAddress === ""
      onClicked: {
        if (root.quickLook) { root.quickLook = false; return }
        if (root.showHelp) { root.showHelp = false; return }
        if (root.mode !== "desktop") root.dismiss()
      }
    }

    Item {
      id: keyCatcher
      anchors.fill: parent
      focus: root.opened
      Keys.priority: Keys.BeforeItem
      Keys.onPressed: function (event) { root.handleKey(event) }
    }

    // ---------------- Desktop mode -----------------------------------------
    Item {
      anchors.fill: parent
      visible: root.mode === "desktop" && root.opened

      Image {
        anchors.fill: parent
        fillMode: Image.PreserveAspectCrop
        // Only bind source while in desktop mode and decode off the GUI thread
        // (avoids synchronous 6K JPEG decode stalls on normal overview open).
        source: (root.mode === "desktop" && root.opened) ? root.wallpaperUrl : ""
        sourceSize.width: Math.max(1, Math.ceil(width * panel.devicePixelRatio))
        sourceSize.height: Math.max(1, Math.ceil(height * panel.devicePixelRatio))
        asynchronous: true
        smooth: true
        onStatusChanged: if (status === Image.Error) root.wallpaperUrl = ""
      }
      BorderSurface {
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: root.outerMargin * 1.5
        width: desktopHint.implicitWidth + Style.space(36)
        height: desktopHint.implicitHeight + Style.space(20)
        radius: height / 2
        color: Qt.rgba(root.background.r, root.background.g, root.background.b, 0.88)
        borderSpec: Border.surfaceSpec("menu", "border", root.borderColor, Math.max(1, Style.space(1)))
        Text {
          id: desktopHint
          anchors.centerIn: parent
          textFormat: Text.PlainText
          text: strings.t("toast.desktopHint")
          color: root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
        }
      }
      MouseArea { anchors.fill: parent; onClicked: root.dismiss() }
    }

    // ---------------- Overview / app mode ----------------------------------
    Item {
      id: content
      anchors.fill: parent
      anchors.margins: root.outerMargin
      visible: root.mode !== "desktop" && root.opened
      opacity: root.opened ? 1 : 0
      scale: root.opened ? 1.0 : 0.98
      Behavior on opacity { NumberAnimation { duration: Style.duration(110); easing.type: Easing.OutCubic } }
      Behavior on scale { NumberAnimation { duration: Style.duration(110); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut } }

      // Search pill -----------------------------------------------------------
      BorderSurface {
        id: searchBox
        anchors.top: parent.top
        anchors.horizontalCenter: parent.horizontalCenter
        width: Math.min(Style.space(560), parent.width)
        height: panel.searchHeight
        radius: height / 2
        color: (root.searchActive || root.query !== "")
          ? Qt.rgba(root.background.r, root.background.g, root.background.b, 0.55)
          : Qt.rgba(root.background.r, root.background.g, root.background.b, 0.25)
        borderSpec: Border.surfaceSpec("menu", "border",
          (root.searchActive || root.query !== "") ? root.accent : root.borderColor,
          Math.max(1, Style.space((root.searchActive || root.query !== "") ? 2 : 1)))
        Text {
          anchors.left: parent.left
          anchors.leftMargin: Style.space(16)
          anchors.right: searchCount.left
          anchors.rightMargin: Style.space(8)
          anchors.verticalCenter: parent.verticalCenter
          textFormat: Text.PlainText
          text: root.query !== ""
            ? (root.searchActive ? root.query + "▏" : root.query)
            : (root.searchActive ? strings.t("search.activePlaceholder") : strings.t("search.placeholder"))
          color: root.foreground
          opacity: root.query !== "" ? 1 : (root.searchActive ? 0.72 : 0.52)
          font.family: root.fontFamily
          font.pixelSize: Style.font.heading
          elide: Text.ElideLeft
        }
        Text {
          id: searchCount
          anchors.right: clearSearchBtn.visible ? clearSearchBtn.left : parent.right
          anchors.rightMargin: clearSearchBtn.visible ? Style.space(8) : Style.space(16)
          anchors.verticalCenter: parent.verticalCenter
          textFormat: Text.PlainText
          text: root.visibleWindows.length + " / " + root.windows.length
          color: root.foreground
          opacity: 0.55
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
        }
        Text {
          id: clearSearchBtn
          visible: root.query !== ""
          anchors.right: parent.right
          anchors.rightMargin: Style.space(14)
          anchors.verticalCenter: parent.verticalCenter
          textFormat: Text.PlainText
          text: "✕"
          color: root.foreground
          opacity: 0.75
          font.family: root.fontFamily
          font.pixelSize: Style.font.bodySmall
          MouseArea {
            anchors.fill: parent
            anchors.margins: -6
            cursorShape: Qt.PointingHandCursor
            onClicked: {
              root.query = ""
              root.searchActive = false
              root.rebuildVisible()
            }
          }
        }
        MouseArea {
          anchors.fill: parent
          anchors.rightMargin: clearSearchBtn.visible ? Style.space(34) : 0
          cursorShape: Qt.IBeamCursor
          onClicked: {
            root.searchActive = true
            keyCatcher.forceActiveFocus()
          }
        }
      }

      // "All apps" button: returns to the initial all-windows state.
      BorderSurface {
        id: allAppsBtn
        anchors.left: parent.left
        anchors.verticalCenter: searchBox.verticalCenter
        width: allAppsLabel.implicitWidth + Style.space(28)
        height: searchBox.height
        radius: height / 2
        color: root.showingAll ? Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.22) : root.cardFill
        borderSpec: Border.surfaceSpec("menu", "border",
          root.showingAll ? root.accent : root.borderColor,
          Math.max(1, Style.space(root.showingAll ? 2 : 1)))
        Text {
          id: allAppsLabel
          anchors.centerIn: parent
          textFormat: Text.PlainText
          text: "󰀹  " + strings.t("action.showAllApps")
          color: root.showingAll ? root.accent : root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
          font.bold: root.showingAll
        }
        MouseArea {
          anchors.fill: parent
          hoverEnabled: true
          cursorShape: Qt.PointingHandCursor
          onClicked: root.showAllApps()
        }
      }

      // Spaces bar ------------------------------------------------------------
      ListView {
        id: spacesBar
        orientation: ListView.Horizontal
        model: root.entries
        spacing: root.gap
        clip: true
        interactive: false
        boundsBehavior: Flickable.StopAtBounds
        anchors.top: searchBox.bottom
        anchors.topMargin: root.gap
        anchors.left: parent.left
        anchors.right: parent.right
        height: panel.spaceBarHeight

        // Size cards to the full bar width so every space is visible at once.
        readonly property real cardWidth: {
          var count = Math.max(1, root.entries.length)
          var w = (width - (count - 1) * spacing) / count
          var min = Math.round(height * 0.9)
          return Math.max(min, Math.round(Math.min(w, height * 16 / 9)))
        }

        delegate: BorderSurface {
          id: spaceCard
          required property var modelData
          required property int index
          width: spacesBar.cardWidth
          height: spacesBar.height
          radius: root.radius
          clip: true
          readonly property bool isDropTarget: root.dragAddress !== ""
            && root.dropTargetId === modelData.id
            && modelData.id !== root.dragSourceWorkspaceId
          readonly property bool isActive: modelData.active
          readonly property bool isPicked: root.selectedSpaceId === modelData.id && modelData.id > 0
          color: isDropTarget
            ? Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.24)
            : (isPicked ? Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.16) : root.background)
          borderSpec: Border.surfaceSpec("menu", "border",
            (isDropTarget || isPicked) ? root.accent : (isActive ? root.accent : root.borderColor),
            Math.max(1, Style.space((isActive || isPicked || isDropTarget) ? 3 : 1)))

          // Subtle desktop wallpaper inside each Space card (macOS Mission Control
          // miniature desktop look). Fixed 320x180 sourceSize + cache lets Qt
          // decode the wallpaper once and share one tiny texture across all cards.
          Image {
            anchors.fill: parent
            anchors.margins: Style.space(2)
            visible: root.wallpaperUrl !== "" && spaceCard.modelData.kind !== "new"
            source: root.wallpaperUrl
            fillMode: Image.PreserveAspectCrop
            sourceSize: Qt.size(320, 180)
            cache: true
            opacity: spaceCard.isDropTarget ? 0.52 : (spaceCard.isActive || spaceCard.isPicked ? 0.42 : 0.26)
            smooth: true
            asynchronous: true
          }

          // Top header readability scrim over the wallpaper.
          Rectangle {
            anchors.top: parent.top
            anchors.left: parent.left
            anchors.right: parent.right
            height: Style.space(28)
            visible: root.wallpaperUrl !== "" && spaceCard.modelData.kind !== "new"
            color: Qt.rgba(0, 0, 0, 0.35)
          }

          // Drop targeting is done manually from the tile DragHandler (see
          // resolveDropTargetAt()): QQuick DropArea did not receive drop events for
          // the drag started by a DragHandler inside this layer overlay, so we
          // hit-test the drag position against the space cards instead.

          // Background click handler sits behind miniArea so miniature windows
          // can be hovered and dragged directly between Space cards.
          MouseArea {
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            acceptedButtons: Qt.LeftButton | Qt.BackButton
            // Single click: select + preview. Double click: switch there.
            onClicked: function (mouse) {
              if (root.dragAddress !== "" || Date.now() - root.lastDragEndMs < 150) return
              if (mouse.button === Qt.BackButton) { root.clearSpacePreview(); return }
              root.focusSpace(spaceCard.modelData)
            }
            onDoubleClicked: {
              if (root.dragAddress !== "" || Date.now() - root.lastDragEndMs < 150) return
              root.activateSpace(spaceCard.modelData)
            }
          }

          Item {
            anchors.fill: parent
            anchors.margins: Style.space(8)

            Row {
              id: slotLabel
              anchors.top: parent.top
              anchors.left: parent.left
              spacing: Style.space(5)
              // Mode symbol (matches the bar) beside the number, top-left.
              Text {
                visible: spaceCard.modelData.kind !== "new"
                textFormat: Text.PlainText
                text: root.modeGlyph(root.modeFor(spaceCard.modelData.id))
                color: spaceCard.isActive ? root.accent : root.foreground
                opacity: spaceCard.isActive ? 1 : 0.8
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
                anchors.verticalCenter: parent.verticalCenter
              }
              Text {
                textFormat: Text.PlainText
                text: spaceCard.modelData.kind === "new"
                  ? strings.t("space.new")
                  : (spaceCard.modelData.kind === "guest" ? "↦ " + spaceCard.modelData.slot : String(spaceCard.modelData.slot))
                color: spaceCard.isActive ? root.accent : root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
                font.bold: true
              }
            }

            Text {
              anchors.top: parent.top
              anchors.right: parent.right
              visible: spaceCard.modelData.count > 0
              textFormat: Text.PlainText
              text: String(spaceCard.modelData.count)
              color: root.foreground
              opacity: 0.6
              font.family: root.fontFamily
              font.pixelSize: Style.font.bodySmall
            }

            // Mini window rectangles from real geometry.
            Item {
              id: miniArea
              anchors.top: slotLabel.bottom
              anchors.topMargin: Style.space(4)
              anchors.left: parent.left
              anchors.right: parent.right
              anchors.bottom: parent.bottom
              Repeater {
                id: miniRepeater
                model: root.miniRects(spaceCard.modelData.id, miniArea.width, miniArea.height)
                delegate: Rectangle {
                  id: miniWin
                  required property var modelData
                  required property int index
                  readonly property bool highlighted: root.selectedAddress !== ""
                    && modelData.address === root.selectedAddress
                  readonly property bool isDragged: root.dragAddress !== ""
                    && modelData.address === root.dragAddress
                  z: highlighted ? 100 : (miniRepeater.count - index)
                  x: modelData.x; y: modelData.y
                  width: modelData.width; height: modelData.height
                  radius: Math.max(1, Style.space(2))
                  opacity: isDragged ? 0.3 : 1.0
                  color: highlighted
                    ? Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.42)
                    : Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.18)
                  border.width: highlighted ? Math.max(2, Style.space(2)) : 1
                  border.color: highlighted
                    ? root.accent
                    : Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.35)
                  Behavior on opacity { NumberAnimation { duration: Style.duration(90); easing.type: Easing.OutCubic } }
                  Behavior on color { ColorAnimation { duration: Style.duration(90); easing.type: Easing.OutCubic } }
                  Behavior on border.color { ColorAnimation { duration: Style.duration(90); easing.type: Easing.OutCubic } }

                  DragHandler {
                    id: miniDrag
                    target: null
                    dragThreshold: Style.space(6)
                    onActiveChanged: {
                      if (active)
                        root.beginWindowDrag(miniWin.modelData.address, spaceCard.modelData.id, miniDrag)
                      else
                        root.endWindowDrag(miniWin.modelData.address, spaceCard.modelData.id)
                    }
                  }

                  MouseArea {
                    anchors.fill: parent
                    hoverEnabled: true
                    acceptedButtons: Qt.LeftButton | Qt.BackButton
                    cursorShape: miniDrag.active ? Qt.ClosedHandCursor : Qt.OpenHandCursor
                    onEntered: {
                      if (root.dragAddress === "") root.selectAddress(miniWin.modelData.address)
                    }
                    onClicked: function (mouse) {
                      if (root.dragAddress !== "" || Date.now() - root.lastDragEndMs < 150) return
                      if (mouse.button === Qt.BackButton) { root.clearSpacePreview(); return }
                      root.focusSpace(spaceCard.modelData)
                    }
                    onDoubleClicked: {
                      if (root.dragAddress !== "" || Date.now() - root.lastDragEndMs < 150) return
                      root.activateSpace(spaceCard.modelData)
                    }
                  }
                }
              }
            }

            Text {
              visible: spaceCard.modelData.kind === "new"
              anchors.centerIn: parent
              textFormat: Text.PlainText
              text: "+"
              color: root.accent
              font.family: root.fontFamily
              font.pixelSize: Style.font.display
            }
          }

          // "Previewing this space" badge on the picked card (bottom, so it
          // never collides with the top-right window count).
          Rectangle {
            visible: spaceCard.isPicked
            anchors.bottom: parent.bottom
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.bottomMargin: Style.space(6)
            width: pickedLabel.implicitWidth + Style.space(12)
            height: pickedLabel.implicitHeight + Style.space(6)
            radius: height / 2
            color: root.accent
            Text {
              id: pickedLabel
              anchors.centerIn: parent
              textFormat: Text.PlainText
              text: strings.t("space.previewing")
              color: root.background
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              font.bold: true
            }
          }
        }
      }

      // App chips (app mode) --------------------------------------------------
      Row {
        id: chips
        visible: root.mode === "app" && root.appChipGroups.length > 0
        anchors.top: spacesBar.bottom
        anchors.topMargin: Style.space(6)
        anchors.horizontalCenter: parent.horizontalCenter
        spacing: Style.space(6)
        Repeater {
          model: root.appChipGroups
          delegate: Rectangle {
            required property var modelData
            readonly property bool on: root.appFilter === modelData.appClass
            width: chipText.implicitWidth + Style.space(18)
            height: chipText.implicitHeight + Style.space(10)
            radius: height / 2
            color: on ? Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.25) : root.cardFill
            border.width: 1
            border.color: on ? root.accent : root.borderColor
            Text {
              id: chipText
              anchors.centerIn: parent
              textFormat: Text.PlainText
              text: modelData.label + " " + modelData.count
              color: root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.bodySmall
            }
            MouseArea { anchors.fill: parent; onClicked: root.showApp(modelData.appClass) }
          }
        }
      }

      // Window grid -----------------------------------------------------------
      Flickable {
        id: gridFlick
        anchors.top: (chips.visible ? chips.bottom : spacesBar.bottom)
        anchors.topMargin: root.gap
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: footer.top
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        contentWidth: width
        contentHeight: Math.max(height, gridFlow.height + gridFlow.y * 2)

        // Fit all tiles inside the visible box (no bottom overflow): pick the
        // column count that maximises uniform, aspect-consistent cells.
        readonly property int n: root.visibleWindows.length
        readonly property var layout: Model.fitGrid(n, width, height, root.gap, 16 / 10,
          Style.space(150), Style.space(110))
        readonly property int cols: n <= 0 ? 0 : layout.cols
        readonly property int rows: n <= 0 ? 0 : layout.rows
        readonly property real cellW: n <= 0 ? 0 : Math.min(layout.cellW, Style.space(360))
        readonly property real cellH: n <= 0 ? 0 : Math.min(layout.cellH, Style.space(248))
        interactive: !layout.fits

        Flow {
          id: gridFlow
          width: Math.min(gridFlick.width, gridFlick.cols * gridFlick.cellW + Math.max(0, gridFlick.cols - 1) * root.gap)
          height: Math.max(0, gridFlick.rows * gridFlick.cellH + Math.max(0, gridFlick.rows - 1) * root.gap)
          x: (gridFlick.width - width) / 2
          y: Math.max(0, (gridFlick.height - height) / 2)
          spacing: root.gap

          Repeater {
            model: tileModel

            delegate: BorderSurface {
              id: tile
              required property int index
              required property string address
              required property string title
              required property string app
              required property string appClass
              required property int workspaceId
              required property bool minimized
              required property string spaceTag
              required property string badgeText
              readonly property bool selected: root.selectedIndex === index
              readonly property bool captured: index < root.cfg().maxCapturedTiles
              readonly property var wayland: root.toplevelMap[tile.address] || null
              readonly property bool live: !root.quickLook && root.dragAddress === ""
                && root.cfg().liveSelectedTile
                && tile.workspaceId === root.activeWorkspaceId && !tile.minimized
                && root.liveAddress !== "" && root.liveAddress === tile.address
              width: gridFlick.cellW
              height: gridFlick.cellH
              radius: root.radius
              color: root.cardFill
              borderSpec: Border.surfaceSpec("menu", "border",
                selected ? root.accent : root.borderColor,
                Math.max(1, Style.space(selected ? 3 : 1)))
              opacity: tileDrag.active ? 0.35 : 1.0
              scale: tileDrag.active ? 0.97 : (selected ? 1.02 : 1.0)
              Behavior on opacity { NumberAnimation { duration: Style.duration(100); easing.type: Easing.OutCubic } }
              Behavior on scale { NumberAnimation { duration: Style.duration(90); easing.type: Easing.OutCubic } }
              clip: true

              // Letterbox canvas: a tone distinct from a window's own background
              // (which often equals the card colour) so a smaller window's true
              // rectangle and edges remain visible instead of blending in.
              Rectangle {
                id: canvas
                anchors.fill: parent
                anchors.leftMargin: Style.space(5)
                anchors.rightMargin: Style.space(5)
                anchors.topMargin: Style.space(5)
                anchors.bottom: titleBar.top
                anchors.bottomMargin: Style.space(5)
                radius: Math.max(0, root.radius - Style.space(3))
                color: root.previewCanvas
              }

              // Placeholder icon when there is no live capture.
              IconImage {
                anchors.centerIn: canvas
                visible: !shot.hasContent
                implicitSize: Math.min(canvas.width, canvas.height) * 0.4
                source: root.iconFor(tile.appClass)
              }

              // One rounded, clipped frame sized to the real window rectangle:
              // an opaque pad + layered ScreencopyView (layer.enabled blends
              // alpha over the pad so transparent/resized buffers never punch
              // holes through the overlay to the live desktop).
              Rectangle {
                id: frame
                anchors.centerIn: canvas
                width: shot.previewW
                height: shot.previewH
                radius: Math.max(0, root.radius - Style.space(6))
                visible: shot.hasContent
                color: root.background
                border.width: Math.max(1, Style.space(1))
                border.color: root.previewEdge
                clip: true

                Item {
                  anchors.fill: parent
                  layer.enabled: shot.hasContent
                  layer.smooth: true

                  ScreencopyView {
                    id: shot
                    anchors.fill: parent
                    readonly property bool hasAspect: sourceSize.width > 0 && sourceSize.height > 0
                    readonly property real boxW: Math.max(1, canvas.width - Style.space(10))
                    readonly property real boxH: Math.max(1, canvas.height - Style.space(10))
                    readonly property real fit: hasAspect
                      ? Math.min(boxW / sourceSize.width, boxH / sourceSize.height) : 1
                    readonly property real previewW: hasAspect ? Math.round(sourceSize.width * fit) : boxW
                    readonly property real previewH: hasAspect ? Math.round(sourceSize.height * fit) : boxH
                    // Self-healing: a session can stop for legit reasons (live->static
                    // toggle, resize). Re-arm a static capture a few times with
                    // backoff so the tile doesn't stay stuck on the fallback icon.
                    property bool arm: true
                    property int recaptures: 0
                    readonly property bool wantCapture: tile.captured && root.opened && !!tile.wayland && arm
                    captureSource: wantCapture ? tile.wayland : null
                    live: tile.live && root.opened
                    // Bound to fixed boxW x boxH (never sourceSize-derived previewW/H)
                    // to avoid constraintSize <-> sourceSize feedback loops on resize.
                    constraintSize: Qt.size(Math.ceil(boxW * panel.devicePixelRatio),
                                            Math.ceil(boxH * panel.devicePixelRatio))
                    paintCursor: false
                    visible: hasContent
                    onHasContentChanged: if (hasContent) recaptures = 0
                    onStopped: {
                      if (root.opened && tile.captured && !hasContent && recaptures < 3) {
                        recaptures++
                        recaptureTimer.interval = 400 + recaptures * 500
                        recaptureTimer.restart()
                      }
                    }
                    Timer {
                      id: recaptureTimer
                      onTriggered: {
                        shot.arm = false
                        Qt.callLater(function () { shot.arm = true })
                      }
                    }
                  }
                }
              }

              // Title bar.
              Rectangle {
                id: titleBar
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                height: tileLabel.implicitHeight + Style.space(10)
                color: Qt.rgba(0, 0, 0, 0.5)
                // App icon + Title + always-visible "(space)" tag, kept clear of the badges.
                Row {
                  id: titleGroup
                  anchors.left: parent.left
                  anchors.leftMargin: Style.space(8)
                  anchors.right: badgeTextItem.visible ? badgeTextItem.left : parent.right
                  anchors.rightMargin: Style.space(10)
                  anchors.verticalCenter: parent.verticalCenter
                  spacing: Style.space(5)

                  IconImage {
                    id: tileIcon
                    anchors.verticalCenter: parent.verticalCenter
                    implicitSize: Style.font.body
                    source: root.iconFor(tile.appClass)
                    visible: String(source || "") !== ""
                  }
                  Text {
                    id: tileLabel
                    readonly property real iconW: tileIcon.visible ? (tileIcon.implicitSize + parent.spacing) : 0
                    width: Math.max(0, Math.min(implicitWidth, parent.width - spaceTagItem.width - iconW - parent.spacing))
                    anchors.verticalCenter: parent.verticalCenter
                    textFormat: Text.PlainText
                    text: Model.clampText(tile.title, 80)
                    color: "white"
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                    elide: Text.ElideRight
                  }
                  Text {
                    id: spaceTagItem
                    anchors.verticalCenter: parent.verticalCenter
                    textFormat: Text.PlainText
                    text: tile.spaceTag
                    color: root.accent
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                    font.bold: true
                  }
                }
                Text {
                  id: badgeTextItem
                  visible: tile.badgeText !== ""
                  anchors.right: parent.right
                  anchors.rightMargin: Style.space(8)
                  anchors.verticalCenter: parent.verticalCenter
                  textFormat: Text.PlainText
                  text: tile.badgeText
                  color: root.accent
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                }
              }

              DragHandler {
                id: tileDrag
                target: null
                onActiveChanged: {
                  if (active)
                    root.beginWindowDrag(tile.address, tile.workspaceId, tileDrag)
                  else
                    root.endWindowDrag(tile.address, tile.workspaceId)
                }
              }

              MouseArea {
                anchors.fill: parent
                acceptedButtons: Qt.LeftButton | Qt.MiddleButton
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onPressed: function (mouse) {
                  if (mouse.button === Qt.MiddleButton && root.cfg().enableMiddleClickClose) {
                    root.closeWindow(tile.address, tile.app); return
                  }
                  root.selectedIndex = tile.index
                }
                onPositionChanged: if (containsMouse) root.selectedIndex = tile.index
                onClicked: function (mouse) {
                  if (mouse.button === Qt.MiddleButton) return
                  root.selectedIndex = tile.index
                  root.focusWindow(tile.address)
                }
              }

              // Subtle hover/selected action pill (top-right): Quick Look, Minimize, Close.
              Rectangle {
                id: tileActions
                visible: tile.selected && root.dragAddress === ""
                anchors.top: parent.top
                anchors.right: parent.right
                anchors.margins: Style.space(10)
                width: actionRow.implicitWidth + Style.space(12)
                height: actionRow.implicitHeight + Style.space(6)
                radius: height / 2
                color: Qt.rgba(root.background.r, root.background.g, root.background.b, 0.86)
                border.width: 1
                border.color: Qt.rgba(root.borderColor.r, root.borderColor.g, root.borderColor.b, 0.65)
                Row {
                  id: actionRow
                  anchors.centerIn: parent
                  spacing: Style.space(10)
                  Text {
                    textFormat: Text.PlainText
                    text: "⤢"
                    color: root.foreground
                    opacity: qlHover.containsMouse ? 1 : 0.78
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                    MouseArea {
                      id: qlHover
                      anchors.fill: parent
                      anchors.margins: -5
                      hoverEnabled: true
                      cursorShape: Qt.PointingHandCursor
                      onClicked: { root.selectedIndex = tile.index; root.quickLook = true }
                    }
                  }
                  Text {
                    visible: !tile.minimized
                    textFormat: Text.PlainText
                    text: "−"
                    color: root.foreground
                    opacity: minHover.containsMouse ? 1 : 0.78
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                    MouseArea {
                      id: minHover
                      anchors.fill: parent
                      anchors.margins: -5
                      hoverEnabled: true
                      cursorShape: Qt.PointingHandCursor
                      onClicked: root.minimizeWindow(tile.address, tile.workspaceId, tile.app)
                    }
                  }
                  Text {
                    textFormat: Text.PlainText
                    text: "✕"
                    color: closeHover.containsMouse ? root.accent : root.foreground
                    opacity: closeHover.containsMouse ? 1 : 0.78
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                    MouseArea {
                      id: closeHover
                      anchors.fill: parent
                      anchors.margins: -5
                      hoverEnabled: true
                      cursorShape: Qt.PointingHandCursor
                      onClicked: root.closeWindow(tile.address, tile.app)
                    }
                  }
                  Text {
                    textFormat: Text.PlainText
                    text: "󰚌"
                    color: killHover.containsMouse ? root.urgent : root.foreground
                    opacity: killHover.containsMouse ? 1 : 0.78
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                    MouseArea {
                      id: killHover
                      anchors.fill: parent
                      anchors.margins: -5
                      hoverEnabled: true
                      cursorShape: Qt.PointingHandCursor
                      onClicked: root.requestKill(tile.address)
                    }
                  }
                }
              }
            }
          }
        }

        Text {
          anchors.centerIn: parent
          visible: root.visibleWindows.length === 0
          textFormat: Text.PlainText
          text: root.selectedSpaceId > 0 ? strings.t("grid.emptySpace")
            : (root.query ? strings.t("grid.emptyQuery") : strings.t("grid.empty"))
          color: root.foreground
          opacity: 0.85
          font.family: root.fontFamily
          font.pixelSize: Style.font.title
        }
      }

      Item {
        id: footer
        anchors.bottom: parent.bottom
        anchors.left: parent.left
        anchors.right: parent.right
        height: Math.max(footerText.implicitHeight, footerRight.implicitHeight)
        Text {
          id: footerText
          anchors.left: parent.left
          anchors.verticalCenter: parent.verticalCenter
          textFormat: Text.PlainText
          text: root.selectedSpaceId > 0
            ? strings.t("hints.preview").replace("%1", String(root.selectedSpaceId))
            : strings.t("hints")
          color: root.foreground
          opacity: 0.55
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
        }
        Text {
          id: footerRight
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          textFormat: Text.PlainText
          text: root.mode === "app" ? strings.t("mode.app")
            : (root.scope === "all" ? "All displays" : (root.focusedMonitorName || ""))
          color: root.accent
          opacity: 0.8
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
        }
        // "All windows" affordance appears while previewing a single space.
        Text {
          id: allWindowsBtn
          visible: root.selectedSpaceId > 0
          anchors.right: footerRight.left
          anchors.rightMargin: Style.space(14)
          anchors.verticalCenter: parent.verticalCenter
          textFormat: Text.PlainText
          text: "⟲ " + strings.t("action.allWindows")
          color: root.accent
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          MouseArea {
            anchors.fill: parent
            anchors.margins: -6
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: root.clearSpacePreview()
          }
        }
      }
    }

    // ---------------- Floating drag ghost (macOS Mission Control feel) -----
    BorderSurface {
      id: dragGhost
      readonly property var draggedWin: root.dragAddress !== "" ? root.windowByAddress(root.dragAddress) : null
      visible: root.opened && root.dragAddress !== "" && root.dragPoint.x >= 0
      z: 20
      width: Math.min(Style.space(260), ghostRow.implicitWidth + Style.space(28))
      height: ghostRow.implicitHeight + Style.space(18)
      x: Math.max(Style.space(8), Math.min(panel.width - width - Style.space(8), root.dragPoint.x - width / 2))
      y: Math.max(Style.space(8), Math.min(panel.height - height - Style.space(8), root.dragPoint.y - height / 2))
      radius: height / 2
      color: Qt.rgba(root.background.r, root.background.g, root.background.b, 0.92)
      borderSpec: Border.surfaceSpec("menu", "border",
        root.dropTargetId > 0 ? root.accent : root.borderColor,
        Math.max(1, Style.space(root.dropTargetId > 0 ? 2 : 1)))
      scale: root.dropTargetId > 0 ? 0.92 : 1.0
      Behavior on scale { NumberAnimation { duration: Style.duration(100); easing.type: Easing.OutCubic } }

      Row {
        id: ghostRow
        anchors.centerIn: parent
        spacing: Style.space(8)
        IconImage {
          anchors.verticalCenter: parent.verticalCenter
          implicitSize: Style.font.title
          source: dragGhost.draggedWin ? root.iconFor(dragGhost.draggedWin.appClass) : ""
          visible: String(source || "") !== ""
        }
        Text {
          anchors.verticalCenter: parent.verticalCenter
          textFormat: Text.PlainText
          text: dragGhost.draggedWin
            ? Model.clampText(dragGhost.draggedWin.app || dragGhost.draggedWin.title, 24)
            : ""
          color: root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.bodySmall
          font.bold: true
        }
        Text {
          visible: root.dropTargetId > 0
          anchors.verticalCenter: parent.verticalCenter
          textFormat: Text.PlainText
          text: "→ " + Model.slotOf(root.dropTargetId)
          color: root.accent
          font.family: root.fontFamily
          font.pixelSize: Style.font.bodySmall
          font.bold: true
        }
      }
    }

    // ---------------- Quick Look -------------------------------------------
    Item {
      anchors.fill: parent
      anchors.margins: root.outerMargin
      visible: root.quickLook && root.opened
      z: 10

      // Clicking outside the Quick Look panel exits Quick Look.
      MouseArea {
        anchors.fill: parent
        onClicked: root.quickLook = false
      }

      BorderSurface {
        id: qlPanel
        anchors.centerIn: parent
        width: Math.min(parent.width * 0.86, Style.space(1280))
        height: Math.min(parent.height * 0.86, Style.space(820))
        radius: root.radius
        color: Qt.rgba(root.background.r, root.background.g, root.background.b, 0.94)
        borderSpec: Border.surfaceSpec("menu", "border", root.accent, Math.max(1, Style.space(2)))
        clip: true

        readonly property var win: root.windowAt(root.selectedIndex)
        readonly property var wayland: (root.quickLook && root.opened)
          ? (root.toplevelMap[root.addrAt(root.selectedIndex)] || null) : null

        // Absorb clicks inside the panel so they don't dismiss Quick Look.
        MouseArea { anchors.fill: parent }

        // Metadata header.
        Item {
          id: qlHeader
          anchors.top: parent.top
          anchors.left: parent.left
          anchors.right: parent.right
          height: Style.space(42)

          Row {
            anchors.left: parent.left
            anchors.leftMargin: Style.space(14)
            anchors.right: qlCloseBtn.left
            anchors.rightMargin: Style.space(10)
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(8)

            IconImage {
              anchors.verticalCenter: parent.verticalCenter
              implicitSize: Style.font.heading
              source: qlPanel.win ? root.iconFor(qlPanel.win.appClass) : ""
              visible: String(source || "") !== ""
            }
            Text {
              anchors.verticalCenter: parent.verticalCenter
              width: Math.min(implicitWidth, parent.width - Style.space(120))
              textFormat: Text.PlainText
              text: qlPanel.win ? Model.clampText(qlPanel.win.title || qlPanel.win.app, 90) : ""
              color: root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.subtitle
              font.bold: true
              elide: Text.ElideRight
            }
            Text {
              anchors.verticalCenter: parent.verticalCenter
              textFormat: Text.PlainText
              text: qlPanel.win ? root.spaceSuffix(qlPanel.win) : ""
              color: root.accent
              font.family: root.fontFamily
              font.pixelSize: Style.font.bodySmall
              font.bold: true
            }
          }

          Text {
            id: qlCloseBtn
            anchors.right: parent.right
            anchors.rightMargin: Style.space(14)
            anchors.verticalCenter: parent.verticalCenter
            textFormat: Text.PlainText
            text: "✕"
            color: root.foreground
            opacity: 0.75
            font.family: root.fontFamily
            font.pixelSize: Style.font.subtitle
            MouseArea {
              anchors.fill: parent
              anchors.margins: -8
              cursorShape: Qt.PointingHandCursor
              onClicked: root.quickLook = false
            }
          }
        }

        // Aspect-preserved live preview canvas.
        Rectangle {
          id: qlCanvas
          anchors.top: qlHeader.bottom
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.bottom: qlFooter.top
          anchors.leftMargin: Style.space(12)
          anchors.rightMargin: Style.space(12)
          radius: Math.max(0, root.radius - Style.space(3))
          color: root.previewCanvas

          IconImage {
            anchors.centerIn: parent
            visible: !qlShot.hasContent
            implicitSize: Math.min(parent.width, parent.height) * 0.25
            source: qlPanel.win ? root.iconFor(qlPanel.win.appClass) : ""
          }

          Rectangle {
            anchors.centerIn: parent
            width: qlShot.previewW
            height: qlShot.previewH
            radius: Math.max(0, root.radius - Style.space(5))
            visible: qlShot.hasContent
            color: root.background
            border.width: 1
            border.color: root.previewEdge
            clip: true

            Item {
              anchors.fill: parent
              layer.enabled: qlShot.hasContent
              layer.smooth: true

              ScreencopyView {
                id: qlShot
                anchors.fill: parent
                readonly property bool hasAspect: sourceSize.width > 0 && sourceSize.height > 0
                readonly property real boxW: Math.max(1, qlCanvas.width - Style.space(16))
                readonly property real boxH: Math.max(1, qlCanvas.height - Style.space(16))
                readonly property real fit: hasAspect
                  ? Math.min(boxW / sourceSize.width, boxH / sourceSize.height) : 1
                readonly property real previewW: hasAspect ? Math.round(sourceSize.width * fit) : boxW
                readonly property real previewH: hasAspect ? Math.round(sourceSize.height * fit) : boxH
                captureSource: qlPanel.wayland
                live: root.quickLook && root.cfg().liveQuickLook && root.opened
                constraintSize: Qt.size(Math.ceil(boxW * panel.devicePixelRatio),
                                        Math.ceil(boxH * panel.devicePixelRatio))
                paintCursor: false
              }
            }
          }
        }

        // Action bar + hints footer.
        Item {
          id: qlFooter
          anchors.bottom: parent.bottom
          anchors.left: parent.left
          anchors.right: parent.right
          height: Style.space(52)

          Row {
            anchors.centerIn: parent
            spacing: Style.space(10)
            Repeater {
              model: ["focus", "close", "kill", "minimize", "float", "fullscreen"]
              delegate: Rectangle {
                required property var modelData
                readonly property bool isDestructive: modelData === "kill"
                width: qlActText.implicitWidth + Style.space(18)
                height: qlActText.implicitHeight + Style.space(10)
                radius: height / 2
                color: qlActMouse.containsMouse
                  ? (isDestructive
                      ? Qt.rgba(root.urgent.r, root.urgent.g, root.urgent.b, 0.28)
                      : Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.25))
                  : root.cardFill
                border.width: 1
                border.color: qlActMouse.containsMouse
                  ? (isDestructive ? root.urgent : root.accent)
                  : root.borderColor
                Text {
                  id: qlActText
                  anchors.centerIn: parent
                  textFormat: Text.PlainText
                  text: root.actionLabel(modelData)
                  color: isDestructive && qlActMouse.containsMouse ? root.urgent : root.foreground
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.bodySmall
                }
                MouseArea {
                  id: qlActMouse
                  anchors.fill: parent
                  hoverEnabled: true
                  cursorShape: Qt.PointingHandCursor
                  onClicked: root.quickLookAction(modelData)
                }
              }
            }
          }

          Text {
            anchors.right: parent.right
            anchors.rightMargin: Style.space(14)
            anchors.verticalCenter: parent.verticalCenter
            visible: qlPanel.width > Style.space(840)
            textFormat: Text.PlainText
            text: strings.t("quicklook.hints")
            color: root.foreground
            opacity: 0.5
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
          }
        }
      }
    }

    // ---------------- Keyboard shortcuts help (?) --------------------------
    Item {
      anchors.fill: parent
      visible: root.showHelp && root.opened
      z: 15

      MouseArea {
        anchors.fill: parent
        onClicked: root.showHelp = false
      }

      BorderSurface {
        anchors.centerIn: parent
        width: Math.min(Style.space(460), parent.width - root.outerMargin * 2)
        height: helpCol.implicitHeight + Style.space(36)
        radius: root.radius
        color: Qt.rgba(root.background.r, root.background.g, root.background.b, 0.96)
        borderSpec: Border.surfaceSpec("menu", "border", root.accent, Math.max(1, Style.space(2)))

        MouseArea { anchors.fill: parent }

        Column {
          id: helpCol
          anchors.centerIn: parent
          width: parent.width - Style.space(36)
          spacing: Style.space(8)

          Text {
            textFormat: Text.PlainText
            text: strings.t("help.title")
            color: root.accent
            font.family: root.fontFamily
            font.pixelSize: Style.font.subtitle
            font.bold: true
          }

          Repeater {
            model: [
              ["← ↑ → ↓ / h j k l", "Navigate windows"],
              ["Tab / Shift+Tab", "Next / previous window"],
              ["Enter", "Focus (or restore minimized)"],
              ["Space", "Quick Look preview"],
              ["1 – 9, 0", "Preview space (twice to switch)"],
              ["/  or  Ctrl+F", "Search windows"],
              ["a  /  w", "App Exposé / All apps"],
              ["d  /  g", "Show Desktop / All displays"],
              ["x  /  Shift+X", "Close / Force kill (-9)"],
              ["m", "Minimize window"],
              ["f  /  Shift+F", "Toggle float / Fullscreen"],
              ["Esc", "Back / Clear / Close"]
            ]
            delegate: Item {
              required property var modelData
              width: helpCol.width
              height: keyText.implicitHeight + Style.space(2)
              Text {
                id: keyText
                anchors.left: parent.left
                textFormat: Text.PlainText
                text: modelData[0]
                color: root.accent
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
                font.bold: true
              }
              Text {
                anchors.right: parent.right
                textFormat: Text.PlainText
                text: modelData[1]
                color: root.foreground
                opacity: 0.85
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
              }
            }
          }

          Text {
            anchors.horizontalCenter: parent.horizontalCenter
            textFormat: Text.PlainText
            text: strings.t("help.close")
            color: root.foreground
            opacity: 0.55
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
          }
        }
      }
    }

    // ---------------- Force kill (-9) confirmation modal -------------------
    Item {
      id: killModal
      anchors.fill: parent
      visible: root.killTarget !== null && root.opened
      z: 18

      Rectangle {
        anchors.fill: parent
        color: Qt.rgba(0, 0, 0, 0.45)
      }

      MouseArea {
        anchors.fill: parent
        onClicked: root.killTarget = null
      }

      BorderSurface {
        anchors.centerIn: parent
        width: Math.min(Style.space(440), parent.width - root.outerMargin * 2)
        height: killCol.implicitHeight + Style.space(40)
        radius: root.radius
        color: Qt.rgba(root.background.r, root.background.g, root.background.b, 0.97)
        borderSpec: Border.surfaceSpec("menu", "border", root.urgent, Math.max(2, Style.space(2)))

        MouseArea { anchors.fill: parent }

        Column {
          id: killCol
          anchors.centerIn: parent
          width: parent.width - Style.space(40)
          spacing: Style.space(12)

          Row {
            width: parent.width
            spacing: Style.space(10)
            Text {
              anchors.verticalCenter: parent.verticalCenter
              textFormat: Text.PlainText
              text: "󰚌"
              color: root.urgent
              font.family: root.fontFamily
              font.pixelSize: Style.font.heading
            }
            Text {
              anchors.verticalCenter: parent.verticalCenter
              width: parent.width - Style.space(32)
              textFormat: Text.PlainText
              text: root.killTarget
                ? strings.t("kill.title").replace("%1", Model.clampText(root.killTarget.app || root.killTarget.title, 40))
                : ""
              color: root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.subtitle
              font.bold: true
              elide: Text.ElideRight
            }
          }

          Text {
            width: parent.width
            visible: root.killTarget !== null && (root.killTarget.title !== "" || root.killTarget.pid > 0)
            textFormat: Text.PlainText
            text: root.killTarget
              ? (Model.clampText(root.killTarget.title || "", 72)
                 + (root.killTarget.pid > 0 ? "  ·  PID " + String(root.killTarget.pid) : ""))
              : ""
            color: root.accent
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            elide: Text.ElideRight
          }

          Text {
            width: parent.width
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
            text: strings.t("kill.body")
            color: root.foreground
            opacity: 0.8
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
          }

          Row {
            anchors.right: parent.right
            spacing: Style.space(10)

            Rectangle {
              id: killCancelBtn
              width: killCancelLabel.implicitWidth + Style.space(24)
              height: killCancelLabel.implicitHeight + Style.space(12)
              radius: height / 2
              color: killCancelMouse.containsMouse
                ? Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.16)
                : root.cardFill
              border.width: 1
              border.color: root.borderColor
              Text {
                id: killCancelLabel
                anchors.centerIn: parent
                textFormat: Text.PlainText
                text: strings.t("kill.cancel") + " (Esc)"
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
              }
              MouseArea {
                id: killCancelMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: root.killTarget = null
              }
            }

            Rectangle {
              id: killConfirmBtn
              width: killConfirmLabel.implicitWidth + Style.space(24)
              height: killConfirmLabel.implicitHeight + Style.space(12)
              radius: height / 2
              color: killConfirmMouse.containsMouse
                ? root.urgent
                : Qt.rgba(root.urgent.r, root.urgent.g, root.urgent.b, 0.85)
              border.width: 1
              border.color: root.urgent
              Text {
                id: killConfirmLabel
                anchors.centerIn: parent
                textFormat: Text.PlainText
                text: "󰚌 " + strings.t("kill.confirm") + " (Enter)"
                color: root.background
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
                font.bold: true
              }
              MouseArea {
                id: killConfirmMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: root.confirmKill()
              }
            }
          }
        }
      }
    }

    // ---------------- Toast ------------------------------------------------
    BorderSurface {
      visible: root.toastText !== ""
      anchors.horizontalCenter: parent.horizontalCenter
      anchors.bottom: parent.bottom
      anchors.bottomMargin: root.outerMargin
      width: toastText.implicitWidth + Style.space(28)
      height: toastText.implicitHeight + Style.space(16)
      radius: height / 2
      color: root.background
      borderSpec: Border.surfaceSpec("menu", "border", root.borderColor, 1)
      opacity: visible ? 1 : 0
      Behavior on opacity { NumberAnimation { duration: Style.duration(140); easing.type: Easing.OutCubic } }
      Text {
        id: toastText
        anchors.centerIn: parent
        textFormat: Text.PlainText
        text: root.toastText
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.bodySmall
      }
    }
  }

  // ======================================================================
  //  Data
  // ======================================================================
  Process {
    id: clientsProc
    command: ["hyprctl", "clients", "-j"]
    stdout: StdioCollector {
      onStreamFinished: {
        var data = []
        try { data = JSON.parse(text) } catch (e) { data = [] }
        root.rawClients = Array.isArray(data) ? data : []
        root.rebuild()
        if (root.pendingAppActive) {
          root.pendingAppActive = false
          var cls = root.resolveActiveClass()
          if (cls) { root.appFilter = cls; root.mode = "app" }
          else { root.appFilter = ""; root.mode = "overview"; root.toast(strings.t("toast.noActive")) }
          root.rebuildVisible()
        }
        if (root.pendingSelect !== "") {
          root.selectAddress(root.pendingSelect)
          root.pendingSelect = ""
        }
        if (root.selectedIndex < 0 && root.visibleWindows.length > 0) root.selectedIndex = 0
      }
    }
  }

  Process {
    id: wallpaperProc
    command: ["readlink", "-f", Quickshell.env("HOME") + "/.local/state/omarchy/current/background"]
    stdout: StdioCollector {
      onStreamFinished: {
        var p = String(text || "").trim()
        root.wallpaperUrl = (p.charAt(0) === "/") ? "file://" + p : ""
      }
    }
  }

  // Per-workspace layout modes live in the always-loaded Service (kept fresh on
  // Hyprland events) so the Spaces bar shows the right glyph before the overlay
  // opens. The overlay just reads service.modeById via modeFor().
  Timer {
    id: refreshTimer
    onTriggered: {
      root.refreshSources()
      clientsProc.running = true
      if (service && typeof service.refreshModes === "function") service.refreshModes()
    }
  }
  Timer { id: toastTimer; interval: 1800; onTriggered: root.toastText = "" }

  Connections {
    target: Hyprland
    function onRawEvent(event) {
      if (!root.opened || root.trackingGesture || !event) return
      var name = String(event.name || "")
      if (Date.now() < root.ignoreWorkspaceUntil && (name === "workspace" || name === "workspacev2")) return
      if (name === "openwindow" || name === "closewindow" || name === "movewindow"
          || name === "movewindowv2" || name === "workspace" || name === "workspacev2"
          || name === "activewindow" || name === "activewindowv2" || name === "focuswindow"
          || name === "fullscreen" || name === "changefloatingmode")
        root.queueRefresh()
    }
  }

  Connections {
    target: Quickshell
    function onScreensChanged() {
      if (!root.opened) return
      root.refreshSources()
      root.rebuild()
    }
  }

  // ======================================================================
  //  Model helpers
  // ======================================================================
  function rebuild() {
    var mon = Hyprland.focusedMonitor
    root.focusedMonitorName = mon && mon.name ? String(mon.name) : ""
    var aw = (mon && mon.activeWorkspace) ? mon.activeWorkspace : (Hyprland.focusedWorkspace || null)
    if (aw && Model.isValidWorkspaceId(aw.id)) root.activeWorkspaceId = Number(aw.id)
    else if (root.activeWorkspaceId <= 0) root.activeWorkspaceId = 1
    var fb = Model.blockOf(root.activeWorkspaceId)
    root.focusedBlock = fb < 0 ? 0 : fb

    root.syncToplevelMap()

    var wss = Hyprland.workspaces ? Hyprland.workspaces.values : []
    var wsList = []
    for (var w = 0; w < wss.length; w++)
      if (wss[w]) wsList.push({ id: wss[w].id, name: String(wss[w].name || wss[w].id) })

    var vals = root.cfg()
    var normalized = Model.normalizeClients(root.rawClients, {
      includeSpecial: true,
      showMinimized: vals.showMinimizedWindows
    })
    root.windows = Model.applyPendingMoves(normalized, root.pendingMoves, Date.now())

    root.entries = Model.workspaceEntries(wsList, root.scopeWindows(root.windows), root.focusedBlock, root.activeWorkspaceId)
    root.rebuildVisible()
  }

  function scopeWindows(all) {
    if (root.scope === "all") return all
    var monIdx = root.monitorIndexByName(root.focusedMonitorName)
    if (monIdx < 0) return all
    return all.filter(function (w) { return w.monitor === monIdx })
  }

  function monitorIndexByName(name) {
    if (!name) return -1
    var mons = Hyprland.monitors ? Hyprland.monitors.values : []
    for (var i = 0; i < mons.length; i++)
      if (mons[i] && String(mons[i].name) === name) return Number(mons[i].id)
    return -1
  }

  function rebuildVisible() {
    var base
    if (root.mode === "app") {
      var cls = (root.appFilter && root.appFilter !== "active") ? root.appFilter : root.resolveActiveClass()
      base = cls ? Model.windowsForApp(root.windows, cls) : root.scopeWindows(root.windows)
    } else if (root.selectedSpaceId > 0) {
      // Space preview: only that workspace's windows, regardless of scope.
      base = Model.windowsForWorkspace(root.windows, root.selectedSpaceId)
    } else {
      base = root.scopeWindows(root.windows)
      if (root.activeWorkspaceId > 0) base = root.sortCurrentFirst(base, root.activeWorkspaceId)
    }
    var before = root.addrAt(root.selectedIndex)
    var filtered = Model.filterWindows(base, root.query)
    root.visibleWindows = filtered
    root.syncTileModel(filtered)
    root.appChipGroups = Model.appGroups(root.scopeWindows(root.windows))
    var addrs = filtered.map(function (w) { return w.address })
    if (filtered.length === 0) root.selectedIndex = -1
    else root.selectedIndex = Model.selectionAfterChange(addrs, before, Math.max(0, root.selectedIndex))
  }

  // Diff `tileModel` in place by window address so existing ScreencopyView
  // delegates are moved/updated instead of destroyed and recreated on drag.
  function syncTileModel(list) {
    var want = ({})
    for (var i = 0; i < list.length; i++) want[list[i].address] = true

    // 1. Remove rows no longer present.
    for (var r = tileModel.count - 1; r >= 0; r--) {
      if (!want[tileModel.get(r).address]) tileModel.remove(r)
    }

    // 2. Move/update existing rows in place, or insert new ones.
    for (var k = 0; k < list.length; k++) {
      var w = list[k]
      var row = {
        address: String(w.address || ""),
        title: String(w.title || ""),
        app: String(w.app || ""),
        appClass: String(w.appClass || ""),
        workspaceId: Number(w.workspaceId) || 0,
        minimized: w.minimized === true,
        spaceTag: root.spaceSuffix(w),
        badgeText: root.badges(w).join(" ")
      }
      var found = -1
      for (var j = k; j < tileModel.count; j++) {
        if (tileModel.get(j).address === row.address) { found = j; break }
      }
      if (found >= 0) {
        if (found !== k) tileModel.move(found, k, 1)
        var cur = tileModel.get(k)
        if (cur.title !== row.title) tileModel.setProperty(k, "title", row.title)
        if (cur.app !== row.app) tileModel.setProperty(k, "app", row.app)
        if (cur.appClass !== row.appClass) tileModel.setProperty(k, "appClass", row.appClass)
        if (cur.workspaceId !== row.workspaceId) tileModel.setProperty(k, "workspaceId", row.workspaceId)
        if (cur.minimized !== row.minimized) tileModel.setProperty(k, "minimized", row.minimized)
        if (cur.spaceTag !== row.spaceTag) tileModel.setProperty(k, "spaceTag", row.spaceTag)
        if (cur.badgeText !== row.badgeText) tileModel.setProperty(k, "badgeText", row.badgeText)
      } else {
        tileModel.insert(k, row)
      }
    }
  }

  function sortCurrentFirst(list, currentId) {
    var first = [], rest = []
    for (var i = 0; i < list.length; i++) {
      if (Number(list[i].workspaceId) === Number(currentId)) first.push(list[i])
      else rest.push(list[i])
    }
    return first.concat(rest)
  }

  function addrAt(index) {
    if (index < 0 || index >= root.visibleWindows.length) return ""
    return String(root.visibleWindows[index].address)
  }
  function windowAt(index) {
    if (index < 0 || index >= root.visibleWindows.length) return null
    return root.visibleWindows[index]
  }
  function windowByAddress(address) {
    var a = Model.ensure0x(address)
    for (var i = 0; i < root.windows.length; i++)
      if (root.windows[i].address === a) return root.windows[i]
    return null
  }
  function selectAddress(address) {
    var a = Model.ensure0x(address)
    for (var i = 0; i < root.visibleWindows.length; i++)
      if (root.visibleWindows[i].address === a) { root.selectedIndex = i; return }
  }

  function miniRects(workspaceId, w, h) {
    if (w <= 0 || h <= 0) return []
    var wins = root.windows.filter(function (x) { return Number(x.workspaceId) === Number(workspaceId) })
    return Model.miniWindowRects(wins, w, h, 8, panel.width, panel.height)
  }

  function badges(w) {
    var out = []
    if (!w) return out
    if (w.minimized) out.push(strings.t("badge.minimized"))
    if (w.fullscreen) out.push(strings.t("badge.fullscreen"))
    if (w.floating && !w.fullscreen) out.push(strings.t("badge.floating"))
    if (w.special && !w.minimized) out.push(strings.t("badge.special"))
    return out
  }

  function iconFor(appClass) {
    if (!appClass) return ""
    var key = String(appClass)
    if (root._iconCache[key] !== undefined) return root._iconCache[key]
    var entry = DesktopEntries.heuristicLookup ? DesktopEntries.heuristicLookup(key) : null
    var name = entry && entry.icon ? entry.icon : key.toLowerCase()
    var resolved = Quickshell.iconPath(name, true)
    root._iconCache[key] = resolved
    return resolved
  }

  function resolveActiveClass() {
    var active = root.activeAddress()
    for (var i = 0; i < root.windows.length; i++)
      if (root.windows[i].address === active) return root.windows[i].appClass || root.windows[i].app
    return ""
  }
  function activeAddress() {
    var at = Hyprland.activeToplevel
    // Hyprland.activeToplevel is a Hyprland toplevel: .address is on it directly.
    if (at && at.address) return Model.ensure0x(at.address)
    // Fallback: hyprctl clients -j marks the focused window with focusHistoryID === 0.
    for (var i = 0; i < root.windows.length; i++)
      if (root.windows[i].focusOrder === 0) return root.windows[i].address
    return ""
  }

  // ======================================================================
  //  Actions
  // ======================================================================
  function syncToplevelMap() {
    var prev = root.toplevelMap || ({})
    var detaching = root.detachingAddresses || ({})
    var map = ({})
    var tls = Hyprland.toplevels ? Hyprland.toplevels.values : []
    for (var i = 0; i < tls.length; i++) {
      var t = tls[i]
      if (!t) continue
      var a = Model.ensure0x(t.address)
      if (a === "") continue
      if (detaching[a]) continue
      // Reuse the previously bound handle for known addresses. refreshToplevels()
      // recreates wrapper objects while the underlying window (and its capture
      // resource) is unchanged — rebinding captureSource would restart every
      // ScreencopyView session. Hidden windows (e.g. Chromium apps like Spotify)
      // never re-commit frames while off-screen, so a restarted capture can
      // leave a healthy preview stuck on the fallback icon forever.
      map[a] = prev[a] || (t.wayland ? t.wayland : t)
    }
    // Swap the map when the address set changed (window opened/closed) or any
    // address was dropped for detaching (kill/close).
    var differs = false
    for (var k in map) { if (!(k in prev)) { differs = true; break } }
    if (!differs) {
      for (var p in prev) {
        if (!(p in map) || detaching[p]) { differs = true; break }
      }
    }
    if (differs) root.toplevelMap = map
  }

  function open(payloadJson) {
    var payload = Model.parsePayload(payloadJson)
    root.mode = payload.mode
    root.scope = payload.scope
    root.query = payload.query
    root.searchActive = payload.query !== ""
    root.appFilter = payload.app
    root.pendingAppActive = (payload.app === "active")
    root.quickLook = false
    root.showHelp = false
    root.killTarget = null
    root.dragAddress = ""
    root.dragSourceWorkspaceId = 0
    root.dropTargetId = 0
    root.activeDragHandler = null
    root.liveAddress = ""
    liveDwellTimer.stop()
    root.selectedSpaceId = 0
    root.pendingMoves = []
    if (payload.workspace > 0) { root.activeWorkspaceId = payload.workspace; root.selectedSpaceId = payload.workspace }
    // Populate toplevelMap synchronously before mapping so warm tiles paint
    // on frame 1 while clientsProc reconciles in the background.
    root.syncToplevelMap()
    root.opened = true
    root.grabGlass()
    root.refreshSources()
    if (root.wallpaperUrl === "") root.resolveWallpaper()
    if (service && typeof service.refreshModes === "function") service.refreshModes()
    if (root.mode === "desktop") { root.resolveWallpaper(); return }
    root.pendingSelect = payload.select !== "" ? payload.select : ""
    clientsProc.running = true
    Qt.callLater(function () {
      if (!root.opened) return
      keyCatcher.forceActiveFocus()
    })
  }

  function close() {
    liveDwellTimer.stop()
    root.liveAddress = ""
    root.opened = false
    root.quickLook = false
    root.showHelp = false
    root.killTarget = null
    root.searchActive = false
    root.pendingAppActive = false
    root.trackingGesture = false
    root.selectedIndex = -1
    root.selectedSpaceId = 0
    root.dragAddress = ""
    root.dragSourceWorkspaceId = 0
    root.dropTargetId = 0
    root.activeDragHandler = null
    root.query = ""
    root.appFilter = ""
    root.mode = "overview"
    root.toplevelMap = ({})
    root.shotSource = null
  }

  // Take a single desktop still for the frosted backdrop. Dropped to null first
  // so re-setting it forces a fresh grab; done a tick later, while OverlayWindow
  // still holds content at opacity 0, so the capture is the clean desktop.
  function grabGlass() {
    if (!cfg().frostedGlass) { root.shotSource = null; return }
    root.shotSource = null
    root.shotSerial++
    Qt.callLater(function () {
      if (!root.opened || !cfg().frostedGlass) return
      root.shotSource = panel.targetScreen
    })
  }

  function dismiss() {
    if (root.shell && typeof root.shell.hide === "function") root.shell.hide(root.pluginId)
    else root.close()
  }

  function refreshSources() {
    Hyprland.refreshToplevels()
    Hyprland.refreshWorkspaces()
    Hyprland.refreshMonitors()
  }

  function queueRefresh(delay) {
    refreshTimer.interval = delay || 90
    refreshTimer.restart()
  }

  function resolveWallpaper() { wallpaperProc.running = true }

  function doDispatch(expr) { if (expr && expr !== "") Hyprland.dispatch(expr) }
  function doDispatchList(list) { var a = list || []; for (var i = 0; i < a.length; i++) doDispatch(a[i]) }

  function focusWindow(address) {
    var win = root.windowByAddress(address)
    if (win && win.minimized) {
      var origin = Model.minimizedOrigin(win) || (root.activeWorkspaceId > 0 ? root.activeWorkspaceId : 1)
      doDispatchList(Dispatch.restoreWindow(address, origin))
      dismiss()
      return
    }
    doDispatch(Dispatch.focusWindow(address))
    dismiss()
  }
  // Detach a window's ScreencopyView BEFORE Hyprland kills/closes it.
  // Killing a window with SIGKILL while Quickshell still holds its Wayland
  // foreign-toplevel handle causes a fatal `wl_display: invalid object` error
  // that exits and restarts omarchy-shell.
  function detachWindow(address) {
    var a = Model.ensure0x(address)
    if (a === "") return
    liveDwellTimer.stop()
    if (root.liveAddress === a) root.liveAddress = ""
    if (root.quickLook && root.addrAt(root.selectedIndex) === a) root.quickLook = false
    var det = Object.assign({}, root.detachingAddresses)
    det[a] = true
    root.detachingAddresses = det
    // Drop from toplevelMap so ScreencopyView.captureSource becomes null immediately.
    var prev = root.toplevelMap || ({})
    if (a in prev) {
      var next = ({})
      for (var k in prev) if (k !== a) next[k] = prev[k]
      root.toplevelMap = next
    }
    // Remove its row from tileModel so the delegate tears down cleanly now.
    for (var r = tileModel.count - 1; r >= 0; r--) {
      if (tileModel.get(r).address === a) tileModel.remove(r)
    }
  }

  property string pendingTerminateExpr: ""
  property string pendingTerminateAddr: ""
  Timer {
    id: terminateTimer
    interval: 75
    onTriggered: {
      var expr = root.pendingTerminateExpr
      var addr = root.pendingTerminateAddr
      root.pendingTerminateExpr = ""
      root.pendingTerminateAddr = ""
      if (expr !== "") root.doDispatch(expr)
      if (addr !== "") {
        var det = Object.assign({}, root.detachingAddresses)
        delete det[addr]
        root.detachingAddresses = det
      }
      root.queueRefresh(180)
    }
  }

  function closeWindow(address, label) {
    var expr = Dispatch.closeWindow(address)
    if (expr === "") return
    root.detachWindow(address)
    if (label) root.toast(strings.t("toast.closed").replace("%1", label))
    root.pendingTerminateAddr = Model.ensure0x(address)
    root.pendingTerminateExpr = expr
    terminateTimer.restart()
  }
  function requestKill(address) {
    var win = root.windowByAddress(address)
    if (!win) return
    root.killTarget = {
      address: win.address,
      app: win.app || win.title || "Window",
      title: win.title || "",
      pid: Number(win.pid) || 0
    }
  }
  function confirmKill() {
    var target = root.killTarget
    root.killTarget = null
    if (!target || !target.address) return
    var expr = Dispatch.killWindow(target.address)
    if (expr === "") return
    root.detachWindow(target.address)
    if (target.app) root.toast(strings.t("toast.killed").replace("%1", target.app))
    root.pendingTerminateAddr = Model.ensure0x(target.address)
    root.pendingTerminateExpr = expr
    terminateTimer.restart()
  }
  function minimizeWindow(address, workspaceId, label) {
    doDispatchList(Dispatch.minimizeWindow(address, workspaceId))
    if (label) root.toast(strings.t("toast.minimized").replace("%1", label))
    root.queueRefresh()
  }
  function toggleFloat(address) { doDispatch(Dispatch.toggleFloat(address)); root.queueRefresh() }
  function toggleFullscreen(address) { doDispatch(Dispatch.toggleFullscreen(address)); root.queueRefresh() }

  function moveWindow(address, workspaceId, label) {
    var expr = Dispatch.moveWindowToWorkspace(address, workspaceId, false)
    if (expr === "") return
    doDispatch(expr)
    root.pendingMoves.push({ address: Model.ensure0x(address), to: Number(workspaceId), ts: Date.now() })
    root.rebuild()
    if (label) root.toast(strings.t("toast.moved").replace("%1", label).replace("%2", Model.slotOf(workspaceId)))
    root.ignoreWorkspaceUntil = Date.now() + 500
    root.queueRefresh(460)
  }

  // Shared drag lifecycle used by both bottom window tiles and top Space-card
  // miniature windows.
  function beginWindowDrag(address, sourceWorkspaceId, handler) {
    liveDwellTimer.stop()
    root.liveAddress = ""
    root.dragAddress = Model.ensure0x(address)
    root.dragSourceWorkspaceId = Number(sourceWorkspaceId) || 0
    root.activeDragHandler = handler
    if (handler) root.dragPoint = handler.centroid.scenePosition
    var hit = root.resolveDropTargetAt(root.dragPoint.x, root.dragPoint.y)
    root.dropTargetId = (hit > 0 && hit !== root.dragSourceWorkspaceId) ? hit : 0
    dragSampler.restart()
  }

  function endWindowDrag(address, sourceWorkspaceId) {
    dragSampler.stop()
    var addr = Model.ensure0x(address)
    if (root.activeDragHandler) root.dragPoint = root.activeDragHandler.centroid.scenePosition
    var target = root.resolveDropTargetAt(root.dragPoint.x, root.dragPoint.y)
    var src = Number(sourceWorkspaceId) || root.dragSourceWorkspaceId
    if (addr !== "" && target > 0 && target !== src)
      root.moveWindow(addr, target, root.labelFor(addr))
    root.dragAddress = ""
    root.dragSourceWorkspaceId = 0
    root.dropTargetId = 0
    root.activeDragHandler = null
    root.lastDragEndMs = Date.now()
  }

  // Resolve which space card is under a scene point (DragHandler centroid).
  // Returns the workspace id to move onto, or 0. "new" cards target the next
  // free slot (still a valid id).
  function resolveDropTargetAt(sx, sy) {
    if (sx < 0 || sy < 0) return 0
    var list = spacesBar
    if (!list) return 0
    for (var i = 0; i < root.entries.length; i++) {
      var item = list.itemAtIndex(i)
      if (!item) continue
      var top = item.mapToItem(null, 0, 0)
      if (!top) continue
      if (sx >= top.x && sx < top.x + item.width && sy >= top.y && sy < top.y + item.height) {
        var e = root.entries[i]
        return (e && e.id > 0) ? e.id : 0
      }
    }
    return 0
  }

  function spaceSwitchExpr(entry) {
    var expr = (entry.kind === "guest")
      ? Dispatch.focusWorkspaceId(entry.id)
      : Dispatch.focusOmarchySlot(entry.slot, root.focusedMonitorName)
    if (expr === "") expr = Dispatch.focusWorkspaceId(entry.id)
    return expr
  }

  // Click a space: first click previews its windows; clicking the already-selected
  // space (or the "new space" card) actually switches there.
  function focusSpace(entry) {
    if (!entry) return
    if (entry.kind === "new") { activateSpace(entry); return }
    if (root.selectedSpaceId === entry.id) { activateSpace(entry); return }
    root.mode = "overview"
    root.appFilter = ""
    root.selectedSpaceId = entry.id
    root.selectedIndex = 0
    root.rebuildVisible()
  }

  function activateSpace(entry) {
    if (!entry) return
    doDispatch(spaceSwitchExpr(entry))
    root.selectedSpaceId = 0
    dismiss()
  }

  function clearSpacePreview() {
    root.selectedSpaceId = 0
    root.rebuildVisible()
  }

  function showApp(appClass) {
    root.appFilter = appClass
    root.mode = "app"
    root.selectedIndex = 0
    root.rebuildVisible()
  }

  // Return to the initial state: every window, all apps, no single-space filter.
  function showAllApps() {
    root.mode = "overview"
    root.appFilter = ""
    root.selectedSpaceId = 0
    root.query = ""
    root.searchActive = false
    root.quickLook = false
    root.selectedIndex = 0
    root.rebuildVisible()
    Qt.callLater(function () { if (root.opened) keyCatcher.forceActiveFocus() })
  }

  // Whether the "All apps" button is the current state (used for its style).
  readonly property bool showingAll: root.mode === "overview" && root.appFilter === ""
    && root.selectedSpaceId === 0 && root.query === ""

  // "(N)" space tag appended to a tile title; "(min)" for minimized windows.
  function spaceSuffix(w) {
    if (!w) return ""
    if (w.minimized) return "(min)"
    var slot = Number(w.workspaceId) > 0 ? Model.slotOf(w.workspaceId) : 0
    return slot > 0 ? "(" + String(slot) + ")" : ""
  }

  function actionLabel(kind) {
    if (kind === "focus") return strings.t("action.focus")
    if (kind === "close") return strings.t("action.close")
    if (kind === "kill") return strings.t("action.kill")
    if (kind === "minimize") return strings.t("action.minimize")
    if (kind === "float") return strings.t("action.float")
    if (kind === "fullscreen") return strings.t("action.fullscreen")
    return kind
  }
  function quickLookAction(kind) {
    var w = root.windowAt(root.selectedIndex)
    if (!w) return
    if (kind === "focus") root.focusWindow(w.address)
    else if (kind === "close") { root.closeWindow(w.address, w.app); root.quickLook = false }
    else if (kind === "kill") root.requestKill(w.address)
    else if (kind === "minimize") { root.minimizeWindow(w.address, w.workspaceId, w.app); root.quickLook = false }
    else if (kind === "float") root.toggleFloat(w.address)
    else if (kind === "fullscreen") root.toggleFullscreen(w.address)
  }

  function toast(text) { root.toastText = String(text || ""); toastTimer.restart() }

  // ======================================================================
  //  Keyboard
  // ======================================================================
  property string pendingSelect: ""

  function handleKey(event) {
    var count = root.visibleWindows.length
    var ctrl = (event.modifiers & Qt.ControlModifier) !== 0
    var shift = (event.modifiers & Qt.ShiftModifier) !== 0
    var alt = (event.modifiers & Qt.AltModifier) !== 0

    // Force-kill confirmation modal captures all keys until resolved.
    if (root.killTarget !== null) {
      if (event.key === Qt.Key_Escape || event.key === Qt.Key_N) {
        root.killTarget = null
      } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Y) {
        root.confirmKill()
      }
      event.accepted = true; return
    }

    if (event.key === Qt.Key_Escape) {
      if (root.quickLook) root.quickLook = false
      else if (root.showHelp) root.showHelp = false
      else if (root.query !== "") { root.query = ""; root.searchActive = false; root.rebuildVisible() }
      else if (root.searchActive) root.searchActive = false
      else if (root.selectedSpaceId > 0) root.clearSpacePreview()
      else root.dismiss()
      event.accepted = true; return
    }
    if (root.showHelp) {
      if (event.key === Qt.Key_Question) root.showHelp = false
      event.accepted = true; return
    }
    if (root.mode === "desktop") {
      if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Space) {
        root.mode = "overview"; root.rebuildVisible()
      }
      event.accepted = true; return
    }

    // Quick Look keyboard map: arrows / [ ] cycle windows, Space closes, Enter focuses.
    if (root.quickLook) {
      var qrk = Util.readingKey ? Util.readingKey(event) : event.key
      if (qrk === Qt.Key_Left || event.key === Qt.Key_BracketLeft || event.key === Qt.Key_Backtab
          || (event.key === Qt.Key_Tab && shift)) {
        root.cycleSelected(-1); event.accepted = true; return
      }
      if (qrk === Qt.Key_Right || event.key === Qt.Key_BracketRight || event.key === Qt.Key_Tab) {
        root.cycleSelected(1); event.accepted = true; return
      }
      if (event.key === Qt.Key_Space) { root.quickLook = false; event.accepted = true; return }
      if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
        var qw = root.windowAt(root.selectedIndex)
        if (qw) root.focusWindow(qw.address)
        event.accepted = true; return
      }
      if (event.key === Qt.Key_X && shift) { root.quickLookAction("kill"); event.accepted = true; return }
      if (event.key === Qt.Key_X) { root.quickLookAction("close"); event.accepted = true; return }
      if (event.key === Qt.Key_M) { root.quickLookAction("minimize"); event.accepted = true; return }
      if (event.key === Qt.Key_F && shift) { root.quickLookAction("fullscreen"); event.accepted = true; return }
      if (event.key === Qt.Key_F) { root.quickLookAction("float"); event.accepted = true; return }
      event.accepted = true; return
    }

    // Ctrl+F enters search from anywhere.
    if (ctrl && event.key === Qt.Key_F) {
      root.searchActive = true; event.accepted = true; return
    }

    // Arrow / Tab / Enter always navigate & activate, even while searching.
    var rk = Util.readingKey ? Util.readingKey(event) : event.key
    if (rk === Qt.Key_Left) { root.moveSelected("left"); event.accepted = true; return }
    if (rk === Qt.Key_Right) { root.moveSelected("right"); event.accepted = true; return }
    if (rk === Qt.Key_Up) { root.moveSelected("up"); event.accepted = true; return }
    if (rk === Qt.Key_Down) { root.moveSelected("down"); event.accepted = true; return }
    if (event.key === Qt.Key_Tab) { root.cycleSelected(shift ? -1 : 1); event.accepted = true; return }
    if (event.key === Qt.Key_Backtab) { root.cycleSelected(-1); event.accepted = true; return }
    if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
      var w = root.windowAt(root.selectedIndex) || (count > 0 ? root.visibleWindows[0] : null)
      if (w) root.focusWindow(w.address)
      event.accepted = true; return
    }

    // Active search mode: all printable chars and filter-edit keys go to `query`
    // so letters like f/m/a/d/x/h/j/k/l and digits are never hijacked.
    if (root.searchActive || root.query !== "") {
      if (Util.editsFilter && Util.editsFilter(event, root.query)) {
        root.query = Util.editedFilter(event, root.query)
        root.rebuildVisible()
        event.accepted = true; return
      }
      if (event.key === Qt.Key_Backspace) {
        if (root.query.length > 0) { root.query = root.query.slice(0, -1); root.rebuildVisible() }
        else root.searchActive = false
        event.accepted = true; return
      }
      if (!ctrl && !alt && event.text && event.text.length === 1) {
        var sc = event.text.charCodeAt(0)
        if (sc >= 32 && sc !== 127 && root.query.length < 128) {
          root.query = root.query + event.text
          root.rebuildVisible()
          event.accepted = true; return
        }
      }
      return
    }

    // Overview shortcuts (only when not actively typing a search).
    if (event.key === Qt.Key_Question || event.text === "?") { root.showHelp = !root.showHelp; event.accepted = true; return }
    if (event.key === Qt.Key_Slash && !shift) { root.searchActive = true; event.accepted = true; return }
    if (!ctrl && !alt && event.text >= "1" && event.text <= "9") { root.activateSlot(Number(event.text)); event.accepted = true; return }
    if (!ctrl && !alt && event.text === "0") { root.activateSlot(10); event.accepted = true; return }
    if (event.key === Qt.Key_H) { root.moveSelected("left"); event.accepted = true; return }
    if (event.key === Qt.Key_L) { root.moveSelected("right"); event.accepted = true; return }
    if (event.key === Qt.Key_K) { root.moveSelected("up"); event.accepted = true; return }
    if (event.key === Qt.Key_J) { root.moveSelected("down"); event.accepted = true; return }
    if (event.key === Qt.Key_Space) {
      if (count > 0) { if (root.selectedIndex < 0) root.selectedIndex = 0; root.quickLook = true }
      event.accepted = true; return
    }
    if (event.key === Qt.Key_X && shift) { var wk = root.windowAt(root.selectedIndex); if (wk) root.requestKill(wk.address); event.accepted = true; return }
    if (event.key === Qt.Key_X) { var wx = root.windowAt(root.selectedIndex); if (wx) root.closeWindow(wx.address, wx.app); event.accepted = true; return }
    if (event.key === Qt.Key_M) { var wm = root.windowAt(root.selectedIndex); if (wm) root.minimizeWindow(wm.address, wm.workspaceId, wm.app); event.accepted = true; return }
    if (event.key === Qt.Key_F && shift) { var wfs = root.windowAt(root.selectedIndex); if (wfs) root.toggleFullscreen(wfs.address); event.accepted = true; return }
    if (event.key === Qt.Key_F) { var wf = root.windowAt(root.selectedIndex); if (wf) root.toggleFloat(wf.address); event.accepted = true; return }
    if (event.key === Qt.Key_D) { root.mode = "desktop"; root.quickLook = false; root.resolveWallpaper(); event.accepted = true; return }
    if (event.key === Qt.Key_A) { var wa = root.windowAt(root.selectedIndex); if (wa) root.showApp(wa.appClass || wa.app); event.accepted = true; return }
    if (event.key === Qt.Key_G) { root.scope = root.scope === "monitor" ? "all" : "monitor"; root.rebuild(); event.accepted = true; return }
    if (event.key === Qt.Key_W) { root.showAllApps(); event.accepted = true; return }
  }

  function moveSelected(direction) {
    if (root.visibleWindows.length === 0) return
    var cols = (gridFlick && gridFlick.cols > 0) ? gridFlick.cols : 1
    if (root.selectedIndex < 0) root.selectedIndex = 0
    else root.selectedIndex = Model.moveSelection(root.selectedIndex, direction, root.visibleWindows.length, cols)
  }
  function cycleSelected(delta) {
    if (root.visibleWindows.length === 0) return
    root.selectedIndex = Model.cycleSelection(root.selectedIndex, delta, root.visibleWindows.length)
  }
  function activateSlot(slot) {
    for (var i = 0; i < root.entries.length; i++) {
      var e = root.entries[i]
      if ((e.kind === "own" || e.kind === "new") && e.slot === slot) { root.focusSpace(e); return }
    }
    var id = Model.workspaceIdForBlockSlot(root.focusedBlock, slot)
    if (id > 0) root.focusSpace({ id: id, slot: slot, kind: "own" })
  }
  function labelFor(address) {
    var a = Model.ensure0x(address)
    for (var i = 0; i < root.windows.length; i++)
      if (root.windows[i].address === a) return root.windows[i].app || root.windows[i].title
    return ""
  }
}
