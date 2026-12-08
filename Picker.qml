import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// The wallpaper fan picker: every background as a paint-chip card, fanned like a
// hand along the foot of the screen, with the front card shown full-screen
// behind the deck. Summoned with `omarchy-shell shell toggle pruzicka.wallpaper-fan-picker ''`.
Item {
  id: root

  // Injected by omarchy-shell.
  property var shell: null
  property var manifest: null

  readonly property string pluginId: "pruzicka.wallpaper-fan-picker"
  readonly property string pluginDir: decodeURIComponent(String(Qt.resolvedUrl(".")).replace(/^file:\/\//, "")).replace(/\/$/, "")
  readonly property string stateDir: Quickshell.env("HOME") + "/.local/state/omarchy-wallpaper-fan-picker"

  property bool opened: false
  property bool revealed: false
  property bool animateDeck: false
  property bool peeking: false
  property bool peekWasOn: false
  property real peekStart: 0

  property var all: []            // every wallpaper scan.py reported
  property var cards: []          // the deck in view: filtered and sorted
  property int index: 0
  property real pos: 0
  onIndexChanged: pos = index
  property string selectedPath: ""
  property string currentPath: ""
  property string themeName: ""
  property int scanTotal: 0
  property bool scanning: false

  property string sortMode: "name"        // name | colour | newest
  property string collection: "theme"     // theme | all | favourites | a Wallpapers/... group
  property var favourites: ({})

  readonly property var front: cards.length > 0 && index >= 0 && index < cards.length ? cards[index] : null
  readonly property var collections: {
    var list = ["theme", "all", "favourites"]
    var seen = ({})
    for (var i = 0; i < all.length; i++) {
      var g = all[i].g
      if (g.indexOf("Wallpapers") === 0 && !seen[g]) { seen[g] = true; list.push(g) }
    }
    return list
  }

  // The chrome takes its colours from the card in front, like the original.
  property color schemePrimary: front ? front.k[0] : Commons.Color.accent
  property color schemeSurface: front ? front.k[3] : Commons.Color.background
  property color schemeOnSurface: front ? front.k[4] : Commons.Color.foreground

  Behavior on pos {
    enabled: root.animateDeck
    NumberAnimation { duration: Style.duration(220); easing.type: Easing.OutCubic }
  }

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  // ------------------------------------------------------------ lifecycle

  function open(payload) {
    if (opened) return
    revealed = false
    animateDeck = false
    peeking = false
    opened = true
    stateFile.reload()
    startScan()
    keys.forceActiveFocus()
  }

  function close() {
    opened = false
    revealed = false
    scanProc.running = false
  }

  function dismiss() {
    if (root.shell && typeof root.shell.hide === "function") root.shell.hide(root.pluginId)
    else close()
  }

  function startScan() {
    pendingRows = []
    all = []
    scanProc.running = false
    scanning = true
    scanProc.running = true
  }

  property var pendingRows: []

  Process {
    id: scanProc
    command: ["python3", "-I", root.pluginDir + "/scan.py"]
    stdout: SplitParser {
      onRead: function(line) {
        var row
        try { row = JSON.parse(line) } catch (e) { return }
        if (row.meta) {
          root.themeName = String(row.meta.theme || "")
          root.currentPath = String(row.meta.current || "")
          root.scanTotal = Number(row.meta.total) || 0
          return
        }
        if (typeof row.p !== "string" || typeof row.t !== "string" || !Array.isArray(row.c) || !Array.isArray(row.k)) return
        root.pendingRows.push(row)
        flushTimer.start()
      }
    }
    onExited: {
      root.scanning = false
      root.flushRows()
    }
  }

  // Cards from the cache arrive in one burst; uncached ones trickle in as
  // they are analysed. Batch both so the deck is rebuilt a few times a second
  // at most.
  Timer {
    id: flushTimer
    interval: 120
    onTriggered: root.flushRows()
  }

  function flushRows() {
    if (pendingRows.length === 0) return
    all = all.concat(pendingRows)
    pendingRows = []
    rebuild()
    if (!revealed && cards.length > 0) Qt.callLater(reveal)
  }

  function reveal() {
    revealed = true
    Qt.callLater(function() { root.animateDeck = true })
  }

  // ------------------------------------------------------------ the deck

  function baseName(path) {
    var name = String(path).split("/").pop()
    return name.replace(/\.[^.]+$/, "")
  }

  function label(path) {
    return baseName(path).replace(/^\d+-/, "").replace(/[-_]+/g, " ")
      .replace(/\b(\w)/g, function(c) { return c.toUpperCase() })
  }

  function inCollection(card) {
    if (collection === "theme") return card.g === themeName
    if (collection === "all") return true
    if (collection === "favourites") return favourites[card.p] === true
    return card.g === collection
  }

  // The current theme first, then your own folders, then the other themes.
  function groupRank(g) {
    return g === themeName ? 0 : (g.indexOf("Wallpapers") === 0 ? 1 : 2)
  }

  function compareName(a, b) {
    if (a.g !== b.g) {
      var ra = groupRank(a.g), rb = groupRank(b.g)
      if (ra !== rb) return ra - rb
      return a.g.localeCompare(b.g)
    }
    return baseName(a.p).localeCompare(baseName(b.p), undefined, { numeric: true, sensitivity: "base" })
  }

  function compareColour(a, b) {
    var ga = a.h < 0, gb = b.h < 0
    if (ga !== gb) return ga ? 1 : -1
    if (ga) return a.l - b.l
    return a.h - b.h
  }

  function rebuild() {
    var keep = front ? front.p : (selectedPath || currentPath)
    var next = all.filter(inCollection)
    if (sortMode === "colour") next.sort(function(a, b) { return compareColour(a, b) || compareName(a, b) })
    else if (sortMode === "newest") next.sort(function(a, b) { return (b.m - a.m) || compareName(a, b) })
    else next.sort(compareName)

    var at = -1
    for (var i = 0; i < next.length; i++) {
      if (next[i].p === keep) { at = i; break }
    }
    if (at < 0) {
      for (var j = 0; j < next.length; j++) {
        if (next[j].p === currentPath) { at = j; break }
      }
    }
    var animate = animateDeck
    animateDeck = false
    cards = next
    index = Math.max(0, at)
    pos = index
    animateDeck = animate
  }

  function step(delta) {
    if (cards.length === 0) return
    index = Math.max(0, Math.min(cards.length - 1, index + delta))
  }

  function jump(to) {
    if (cards.length === 0) return
    index = Math.max(0, Math.min(cards.length - 1, to))
  }

  function apply(card) {
    if (!card) return
    Util.execArgv(["omarchy-theme-bg-set", card.p])
    dismiss()
  }

  function toggleFavourite() {
    if (!front) return
    var next = ({})
    for (var k in favourites) next[k] = favourites[k]
    if (next[front.p]) delete next[front.p]
    else next[front.p] = true
    favourites = next
    saveState()
    if (collection === "favourites") rebuild()
  }

  function cycleSort() {
    var modes = ["name", "colour", "newest"]
    sortMode = modes[(modes.indexOf(sortMode) + 1) % modes.length]
    saveState()
    rebuild()
  }

  function cycleCollection(direction) {
    var list = collections
    var at = list.indexOf(collection)
    collection = list[(at + direction + list.length) % list.length]
    saveState()
    rebuild()
  }

  function random() {
    if (cards.length < 2) return
    var to = index
    while (to === index) to = Math.floor(Math.random() * cards.length)
    jump(to)
  }

  function collectionLabel(c) {
    if (c === "theme") return themeName ? strings.t("collection.theme") + " · " + label(themeName) : strings.t("collection.theme")
    if (c === "all") return strings.t("collection.all")
    if (c === "favourites") return strings.t("collection.favourites")
    return c.replace(/^Wallpapers\/?/, "") || "Wallpapers"
  }

  // ------------------------------------------------------------ state file

  FileView {
    id: stateFile
    path: root.stateDir + "/state.json"
    printErrors: false
    onLoaded: {
      var s = ({})
      try { s = JSON.parse(text()) || {} } catch (e) { s = {} }
      var fav = ({})
      if (Array.isArray(s.favourites)) {
        for (var i = 0; i < s.favourites.length && i < 5000; i++) {
          if (typeof s.favourites[i] === "string") fav[s.favourites[i]] = true
        }
      }
      root.favourites = fav
      if (["name", "colour", "newest"].indexOf(s.sort) !== -1) root.sortMode = s.sort
      if (typeof s.collection === "string" && s.collection) root.collection = s.collection
      if (root.all.length > 0) root.rebuild()
    }
  }

  Process { id: mkdirProc }

  function saveState() {
    var favs = []
    for (var k in favourites) favs.push(k)
    var body = JSON.stringify({ favourites: favs, sort: sortMode, collection: collection }, null, 2) + "\n"
    mkdirProc.command = ["mkdir", "-p", stateDir]
    mkdirProc.running = true
    Qt.callLater(function() { stateFile.setText(body) })
  }

  // ------------------------------------------------------------ the window

  OverlayWindow {
    id: panel
    shown: root.opened
    shownKeyboardFocus: WlrKeyboardFocus.Exclusive
    WlrLayershell.namespace: "pruzicka-wallpaper-fan-picker"

    Item {
      id: stage
      anchors.fill: parent
      opacity: root.revealed ? 1 : 0
      Behavior on opacity { NumberAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic } }

      // The front card, full-screen. Its thumbnail shows at once; the
      // full picture replaces it once browsing pauses and it has decoded.
      Rectangle { anchors.fill: parent; color: root.schemeSurface }

      Image {
        id: previewThumb
        anchors.fill: parent
        source: root.front ? "file://" + root.front.t : ""
        fillMode: Image.PreserveAspectCrop
        asynchronous: true
        cache: true
        smooth: true
      }

      Image {
        id: previewFull
        anchors.fill: parent
        fillMode: Image.PreserveAspectCrop
        asynchronous: true
        cache: false
        smooth: true
        sourceSize.width: panel.width * panel.devicePixelRatio
        sourceSize.height: panel.height * panel.devicePixelRatio
        opacity: status === Image.Ready && String(source) === fullTimer.wanted ? 1 : 0
        Behavior on opacity { NumberAnimation { duration: Style.duration(160); easing.type: Easing.OutCubic } }
      }

      Timer {
        id: fullTimer
        property string wanted: root.front && !root.front.v ? "file://" + root.front.p : ""
        onWantedChanged: restart()
        interval: 140
        onTriggered: previewFull.source = wanted
      }

      // Keep the deck and the header readable on any picture.
      Rectangle {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        height: parent.height * 0.55
        opacity: root.peeking ? 0 : 1
        Behavior on opacity { NumberAnimation { duration: Style.duration(160) } }
        gradient: Gradient {
          GradientStop { position: 0.0; color: "transparent" }
          GradientStop { position: 1.0; color: Qt.rgba(0, 0, 0, 0.72) }
        }
      }
      Rectangle {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        height: Style.space(140)
        opacity: root.peeking ? 0 : 1
        Behavior on opacity { NumberAnimation { duration: Style.duration(160) } }
        gradient: Gradient {
          GradientStop { position: 0.0; color: Qt.rgba(0, 0, 0, 0.55) }
          GradientStop { position: 1.0; color: "transparent" }
        }
      }

      // Clicking where there's nothing closes the deck.
      MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.LeftButton | Qt.RightButton
        onClicked: root.dismiss()
        onWheel: function(wheel) { wheelScroll.handle(wheel) }
      }

      QtObject {
        id: wheelScroll
        property real acc: 0
        function handle(wheel) {
          var d = wheel.pixelDelta.x !== 0 || wheel.pixelDelta.y !== 0
            ? -(wheel.pixelDelta.x !== 0 ? wheel.pixelDelta.x : wheel.pixelDelta.y) * Style.touchpadScrollFactor / 60
            : -(wheel.angleDelta.y !== 0 ? wheel.angleDelta.y : wheel.angleDelta.x) / 120
          acc += d
          var n = acc > 0 ? Math.floor(acc) : Math.ceil(acc)
          if (n !== 0) { acc -= n; root.step(n) }
          wheel.accepted = true
        }
      }

      // ---------------------------------------------------------- header

      Item {
        id: header
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.topMargin: Style.space(28)
        height: chips.implicitHeight
        opacity: root.peeking ? 0 : 1
        Behavior on opacity { NumberAnimation { duration: Style.duration(160) } }

        Row {
          id: chips
          anchors.horizontalCenter: parent.horizontalCenter
          spacing: Style.space(8)

          Repeater {
            model: root.collections
            delegate: Rectangle {
              required property string modelData
              readonly property bool chosen: modelData === root.collection
              height: chipText.implicitHeight + Style.space(12)
              width: chipText.implicitWidth + Style.space(24)
              radius: height / 2
              color: chosen ? root.schemePrimary : Qt.rgba(0, 0, 0, 0.35)
              border.width: 1
              border.color: chosen ? root.schemePrimary : Qt.rgba(1, 1, 1, 0.18)

              Text {
                id: chipText
                anchors.centerIn: parent
                textFormat: Text.PlainText
                text: root.collectionLabel(parent.modelData)
                color: parent.chosen ? root.schemeSurface : "white"
                font.family: Style.font.family
                font.pixelSize: Style.font.subtitle
                font.bold: parent.chosen
              }
              MouseArea {
                anchors.fill: parent
                cursorShape: Qt.PointingHandCursor
                onClicked: {
                  root.collection = parent.modelData
                  root.saveState()
                  root.rebuild()
                }
              }
            }
          }
        }

        Text {
          anchors.left: parent.left
          anchors.leftMargin: Style.space(32)
          anchors.verticalCenter: chips.verticalCenter
          textFormat: Text.PlainText
          color: Qt.rgba(1, 1, 1, 0.8)
          font.family: Style.font.family
          font.pixelSize: Style.font.body
          text: root.scanning && root.all.length < root.scanTotal
            ? strings.t("scanning").arg(Commons.I18n.formatNumber(root.all.length)).arg(Commons.I18n.formatNumber(root.scanTotal))
            : (root.cards.length > 0
              ? strings.t("position").arg(Commons.I18n.formatNumber(root.index + 1)).arg(Commons.I18n.formatNumber(root.cards.length))
              : "")
        }

        Rectangle {
          anchors.right: parent.right
          anchors.rightMargin: Style.space(32)
          anchors.verticalCenter: chips.verticalCenter
          height: sortText.implicitHeight + Style.space(12)
          width: sortText.implicitWidth + Style.space(24)
          radius: height / 2
          color: Qt.rgba(0, 0, 0, 0.35)
          border.width: 1
          border.color: Qt.rgba(1, 1, 1, 0.18)
          Text {
            id: sortText
            anchors.centerIn: parent
            textFormat: Text.PlainText
            text: "󰒺  " + strings.t("sort." + root.sortMode)
            color: "white"
            font.family: Style.font.family
            font.pixelSize: Style.font.subtitle
          }
          MouseArea {
            anchors.fill: parent
            cursorShape: Qt.PointingHandCursor
            onClicked: root.cycleSort()
          }
        }
      }

      Text {
        anchors.centerIn: parent
        visible: root.revealed && root.cards.length === 0 && !root.peeking
        textFormat: Text.PlainText
        text: root.collection === "favourites" ? strings.t("empty.favourites") : strings.t("empty.none")
        color: "white"
        font.family: Style.font.family
        font.pixelSize: Style.font.heading
      }

      // ---------------------------------------------------------- the hand

      Item {
        id: hand
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: hints.top
        anchors.bottomMargin: Style.space(26)
        height: cardH * 1.25
        opacity: root.peeking ? 0 : 1
        Behavior on opacity { NumberAnimation { duration: Style.duration(160) } }

        readonly property real cardW: Math.round(Math.max(150, Math.min(230, parent.width / 9)))
        readonly property real cardH: Math.round(cardW * 1.72)
        readonly property int reach: Math.min(11, Math.ceil(parent.width / (cardW * 0.5) / 2) + 1)

        transform: Translate {
          y: root.revealed ? 0 : 40
          Behavior on y { NumberAnimation { duration: Style.duration(220); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut } }
        }

        Repeater {
          model: root.cards

          delegate: Item {
            id: slot
            required property var modelData
            required property int index

            readonly property real d: index - root.pos
            readonly property real ad: Math.abs(d)
            readonly property bool near: ad <= hand.reach
            readonly property real lift: Math.max(0, 1 - ad)
            readonly property bool isFront: index === root.index
            // Cards sit on a wide circle whose centre is far below the
            // screen, so the hand arcs gently. The front card stands apart;
            // the rest overlap more the further out they are.
            readonly property real radius: hand.cardW * 9
            readonly property real theta: {
              var s = d < 0 ? -1 : 1
              var arc = ad < 1 ? ad * hand.cardW * 0.92 : hand.cardW * 0.92 + (ad - 1) * hand.cardW * 0.5
              return s * arc / radius
            }

            visible: near
            width: hand.cardW
            height: hand.cardH
            x: hand.width / 2 + Math.sin(theta) * radius - width / 2
            y: hand.height - height + (1 - Math.cos(theta)) * radius - lift * hand.cardH * 0.10
            z: 1000 - Math.round(ad * 10)
            rotation: theta * 180 / Math.PI
            transformOrigin: Item.Bottom
            scale: 1 + 0.14 * lift

            Loader {
              anchors.fill: parent
              active: slot.near
              sourceComponent: card
            }

            Component {
              id: card
              Rectangle {
                id: chip
                readonly property var w: slot.modelData
                radius: Style.space(12)
                color: w.k[3]
                border.width: slot.isFront ? 2 : 1
                border.color: slot.isFront ? w.k[0] : Qt.rgba(1, 1, 1, 0.12)

                // A shadow under each card so the fan reads as layers.
                Rectangle {
                  z: -1
                  anchors.fill: parent
                  anchors.topMargin: 6
                  anchors.leftMargin: -2
                  anchors.rightMargin: -2
                  anchors.bottomMargin: -10
                  radius: parent.radius + 4
                  color: Qt.rgba(0, 0, 0, 0.35)
                }

                Column {
                  id: face
                  anchors.fill: parent
                  anchors.margins: Style.space(8)
                  spacing: Style.space(6)

                  Item {
                    width: parent.width
                    height: face.height * 0.46
                    clip: true
                    Image {
                      anchors.fill: parent
                      source: "file://" + chip.w.t
                      fillMode: Image.PreserveAspectCrop
                      asynchronous: true
                      cache: true
                      smooth: true
                      sourceSize.height: hand.cardH
                    }
                    Text {
                      visible: root.favourites[chip.w.p] === true
                      anchors.top: parent.top
                      anchors.right: parent.right
                      anchors.margins: Style.space(6)
                      textFormat: Text.PlainText
                      text: "󰋑"
                      color: chip.w.k[0]
                      style: Text.Outline
                      styleColor: Qt.rgba(0, 0, 0, 0.6)
                      font.family: Style.font.family
                      font.pixelSize: Style.font.iconLarge
                    }
                    Rectangle {
                      visible: chip.w.p === root.currentPath
                      anchors.left: parent.left
                      anchors.top: parent.top
                      anchors.margins: Style.space(6)
                      radius: height / 2
                      height: currentText.implicitHeight + Style.space(4)
                      width: currentText.implicitWidth + Style.space(12)
                      color: chip.w.k[0]
                      Text {
                        id: currentText
                        anchors.centerIn: parent
                        textFormat: Text.PlainText
                        text: strings.t("current")
                        color: chip.w.k[3]
                        font.family: Style.font.family
                        font.pixelSize: Style.font.caption
                        font.bold: true
                      }
                    }
                  }

                  // The paint chips: the picture's five commonest colours.
                  Column {
                    width: parent.width
                    spacing: 2
                    Repeater {
                      model: chip.w.c
                      delegate: Rectangle {
                        required property string modelData
                        required property int index
                        width: parent.width
                        height: (face.height * 0.30 - 8) / 5
                        radius: index === 0 ? Style.space(4) : (index === 4 ? Style.space(4) : 1)
                        color: modelData
                        Text {
                          visible: slot.isFront
                          anchors.left: parent.left
                          anchors.leftMargin: Style.space(6)
                          anchors.verticalCenter: parent.verticalCenter
                          textFormat: Text.PlainText
                          text: parent.modelData.toUpperCase()
                          color: Util.luminance(parent.color) > 0.18 ? "black" : "white"
                          opacity: 0.8
                          font.family: Style.font.family
                          font.pixelSize: Style.font.caption
                        }
                      }
                    }
                  }

                  Text {
                    width: parent.width
                    textFormat: Text.PlainText
                    text: root.label(chip.w.p)
                    elide: Text.ElideRight
                    color: chip.w.k[4]
                    font.family: Style.font.family
                    font.pixelSize: Style.font.subtitle
                    font.bold: true
                  }
                  Text {
                    width: parent.width
                    textFormat: Text.PlainText
                    text: root.label(chip.w.g.replace(/^Wallpapers\//, ""))
                    elide: Text.ElideRight
                    color: chip.w.k[1]
                    font.family: Style.font.family
                    font.pixelSize: Style.font.caption
                  }
                }

                MouseArea {
                  anchors.fill: parent
                  acceptedButtons: Qt.LeftButton | Qt.RightButton
                  cursorShape: Qt.PointingHandCursor
                  onWheel: function(wheel) { wheelScroll.handle(wheel) }
                  onClicked: function(mouse) {
                    if (mouse.button === Qt.RightButton) {
                      root.jump(slot.index)
                      root.toggleFavourite()
                    } else if (slot.isFront) {
                      root.apply(slot.modelData)
                    } else {
                      root.jump(slot.index)
                    }
                  }
                }
              }
            }
          }
        }
      }

      // ---------------------------------------------------------- key hints

      Rectangle {
        anchors.centerIn: hints
        width: hints.width + Style.space(28)
        height: hints.height + Style.space(14)
        radius: height / 2
        z: 1
        color: Qt.rgba(0, 0, 0, 0.55)
        opacity: hints.opacity
      }

      Row {
        id: hints
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: Style.space(16)
        spacing: Style.space(18)
        z: 2
        opacity: root.peeking ? 0 : 0.9
        Behavior on opacity { NumberAnimation { duration: Style.duration(160) } }

        Repeater {
          model: [
            ["← →", "hint.browse"], ["Enter", "hint.set"], ["F", "hint.favourite"], ["S", "hint.sort"],
            ["R", "hint.random"], ["Tab", "hint.collection"], ["Space", "hint.peek"], ["Esc", "hint.close"]
          ]
          delegate: Row {
            required property var modelData
            spacing: Style.space(6)
            Rectangle {
              anchors.verticalCenter: parent.verticalCenter
              height: keyText.implicitHeight + Style.space(4)
              width: Math.max(height, keyText.implicitWidth + Style.space(10))
              radius: Style.space(4)
              color: Qt.rgba(1, 1, 1, 0.12)
              border.width: 1
              border.color: Qt.rgba(1, 1, 1, 0.22)
              Text {
                id: keyText
                anchors.centerIn: parent
                textFormat: Text.PlainText
                text: parent.parent.modelData[0]
                color: "white"
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
              }
            }
            Text {
              anchors.verticalCenter: parent.verticalCenter
              textFormat: Text.PlainText
              text: strings.t(parent.modelData[1])
              color: "white"
              font.family: Style.font.family
              font.pixelSize: Style.font.bodySmall
            }
          }
        }
      }
    }

    // ------------------------------------------------------------ keys

    Item {
      id: keys
      anchors.fill: parent
      focus: true

      Keys.onPressed: function(event) {
        var k = event.key
        var shift = (event.modifiers & Qt.ShiftModifier) !== 0
        event.accepted = true
        if (k === Qt.Key_Escape || k === Qt.Key_Q) root.dismiss()
        else if (k === Qt.Key_Space) {
          if (event.isAutoRepeat) return
          if (root.peeking) { root.peeking = false; root.peekWasOn = true }
          else { root.peeking = true; root.peekWasOn = false; root.peekStart = Date.now() }
        }
        else if (Util.readingKey(event, true) === Qt.Key_Left) root.step(-1)
        else if (Util.readingKey(event, true) === Qt.Key_Right) root.step(1)
        else if (k === Qt.Key_Home) root.jump(0)
        else if (k === Qt.Key_End) root.jump(root.cards.length - 1)
        else if (k === Qt.Key_PageUp) root.step(-10)
        else if (k === Qt.Key_PageDown) root.step(10)
        else if (k === Qt.Key_Return || k === Qt.Key_Enter) root.apply(root.front)
        else if (k === Qt.Key_F) root.toggleFavourite()
        else if (k === Qt.Key_S) root.cycleSort()
        else if (k === Qt.Key_R) root.random()
        else if (k === Qt.Key_Backtab) root.cycleCollection(-1)
        else if (k === Qt.Key_Tab) root.cycleCollection(shift ? -1 : 1)
        else event.accepted = false
      }

      // Hold Space to peek, tap it to toggle.
      Keys.onReleased: function(event) {
        if (event.key !== Qt.Key_Space || event.isAutoRepeat) return
        event.accepted = true
        if (!root.peekWasOn && root.peeking && Date.now() - root.peekStart > 300) root.peeking = false
      }
    }
  }
}
