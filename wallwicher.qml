import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import Quickshell.Wayland

Scope {
    Variants {
        model: Quickshell.screens

        PanelWindow {
            id: win
            required property var modelData
            screen: modelData

            implicitWidth: modelData.width
            implicitHeight: modelData.height

            WlrLayershell.layer: WlrLayer.Overlay
            WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive
            color: "transparent"

            // ---------- Wallpaper state ----------
            property var wallpapers: []
            property var monitors: []
            property ListModel monitorModel: ListModel { id: monitorModel }
            property string query: ""
            property bool wallsLoaded: false
            property bool refreshing: false
            property string selectedWallpaperPath: ""
            property string selectedWallpaperName: ""

            property bool allMonitorsMode: false
            property bool testArmed: false
            property int cycleIndex: -1
            property string testTargetLabel: ""

            // ---------- Process handlers ----------
            Process {
                id: listWallsProc
                command: ["sh", "-c", "find ~/walls -maxdepth 1 -type f \\( -iname '*.jpg' -o -iname '*.jpeg' -o -iname '*.png' -o -iname '*.bmp' \\) -printf '%f\\n%p\\n'"]
                stdout: StdioCollector { id: listWallsOut }
                onExited: {
                    var lines = listWallsOut.text.trim().split("\n")
                    wallpapers = []
                    for (var i = 0; i < lines.length; i += 2) {
                        var name = lines[i]
                        var path = lines[i+1]
                        if (name && path) {
                            wallpapers.push({ name: name, path: path })
                        }
                    }
                    monitorsProc.running = true
                }
            }

            Process {
                id: monitorsProc
                command: ["sh", "-c", "hyprctl monitors | awk '/Monitor/ {print $2}'"]
                stdout: StdioCollector { id: monitorsOut }
                onExited: {
                    var lines = monitorsOut.text.trim().split("\n")
                    monitors = []
                    monitorModel.clear()
                    for (var i = 0; i < lines.length; i++) {
                        var mon = lines[i].trim()
                        if (mon) {
                            monitors.push(mon)
                            monitorModel.append({ name: mon, selected: true })
                        }
                    }
                    console.log("Monitors found:", monitors)
                    refresh()
                    wallsLoaded = true
                    refreshing = false
                }
            }

            Process {
                id: setWallpaperProc
                property string wallpaperPath
                property int monitorIndex: 0
                property var targetMonitors: []
                onExited: {
                    monitorIndex++
                    if (monitorIndex < targetMonitors.length) {
                        setWallpaperProc.command = ["hyprctl", "hyprpaper", "wallpaper", targetMonitors[monitorIndex] + "," + wallpaperPath]
                        setWallpaperProc.running = true
                    }
                }
            }

            Timer {
                id: refreshTimer
                interval: 200
                onTriggered: {
                    refreshing = true
                    listWallsProc.running = true
                }
            }

            ListModel { id: wallpaperModel }

            function refresh() {
                wallpaperModel.clear()
                var q = query.trim().toLowerCase()
                var sorted = wallpapers.slice().sort((a, b) => a.name.localeCompare(b.name))
                for (var i = 0; i < sorted.length; i++) {
                    var w = sorted[i]
                    var match = !q || w.name.toLowerCase().includes(q)
                    if (match) wallpaperModel.append({ name: w.name, path: w.path })
                }
                if (wallpaperModel.count > 0) {
                    list.currentIndex = 0
                } else {
                    list.currentIndex = -1
                    selectedWallpaperPath = ""
                    selectedWallpaperName = ""
                }
            }

            function setWallpaper(path) {
                var target = []
                if (allMonitorsMode) {
                    target = monitors.slice()
                } else {
                    for (var i = 0; i < monitorModel.count; i++) {
                        if (monitorModel.get(i).selected)
                            target.push(monitorModel.get(i).name)
                    }
                }
                if (target.length === 0) {
                    console.warn("No monitors selected")
                    return
                }
                startSetWallpaper(path, target)
            }

            function startSetWallpaper(path, targetMonitors) {
                setWallpaperProc.wallpaperPath = path
                setWallpaperProc.monitorIndex = 0
                setWallpaperProc.targetMonitors = targetMonitors
                setWallpaperProc.command = ["hyprctl", "hyprpaper", "wallpaper", targetMonitors[0] + "," + path]
                setWallpaperProc.running = true
            }

            function getTestTarget() {
                if (cycleIndex === -1) return null
                if (cycleIndex === monitors.length) return monitors.slice()
                return [monitors[cycleIndex]]
            }

            function applyTestTarget() {
                var target = getTestTarget()
                if (!target || target.length === 0) return
                startSetWallpaper(selectedWallpaperPath, target)
                console.log("Test applied to:", cycleIndex === monitors.length ? "all monitors" : monitors[cycleIndex])
            }

            function cycleTestTarget() {
                if (monitors.length === 0) return
                if (!testArmed) {
                    testArmed = true
                    cycleIndex = 0
                    testTargetLabel = "1"
                    return
                }
                cycleIndex = (cycleIndex + 1) % (monitors.length + 1)
                if (cycleIndex === monitors.length) {
                    testTargetLabel = "A"
                } else {
                    testTargetLabel = (cycleIndex + 1).toString()
                }
            }

            function handleArmedSelection() {
                applyTestTarget()
            }

            function toggleSelectAll() {
                var allSelected = true
                for (var i = 0; i < monitorModel.count; i++) {
                    if (!monitorModel.get(i).selected) {
                        allSelected = false
                        break
                    }
                }
                var newState = !allSelected
                for (var j = 0; j < monitorModel.count; j++) {
                    monitorModel.setProperty(j, "selected", newState)
                }
            }

            function toggleMode() {
                allMonitorsMode = !allMonitorsMode
            }

            property bool exiting: false
            function exitAndQuit() {
                if (exiting) return
                exiting = true
                despawnAnim.start()
            }

            FocusScope {
                anchors.fill: parent
                focus: true

                Keys.onEscapePressed: exitAndQuit()
                Keys.onPressed: (event) => {
                    if (event.key === Qt.Key_Down) {
                        list.incrementCurrentIndex()
                        event.accepted = true
                    } else if (event.key === Qt.Key_Up) {
                        list.decrementCurrentIndex()
                        event.accepted = true
                    } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                        if (list.currentIndex >= 0) {
                            var path = wallpaperModel.get(list.currentIndex).path
                            if (testArmed) {
                                handleArmedSelection()
                            } else {
                                setWallpaper(path)
                            }
                        }
                        event.accepted = true
                    }
                }

                // Background click area
                MouseArea {
                    anchors.fill: parent
                    onClicked: exitAndQuit()
                    propagateComposedEvents: true
                }

                // Centered panel that slides in/out – from bottom
                Rectangle {
                    id: panel
                    width: 1000
                    height: 600
                    anchors.centerIn: parent

                    color: "#151515"
                    border.color: "#dcdcdc"
                    border.width: 1
                    radius: 10

                    transform: Translate {
                        id: slide
                        y: panel.height * 1.2
                    }

                    NumberAnimation {
                        id: spawnAnim
                        target: slide
                        property: "y"
                        from: panel.height * 1.2
                        to: 0
                        duration: 300
                        easing.type: Easing.OutCubic
                        running: true
                        onFinished: { refreshing = true; listWallsProc.running = true }
                    }

                    NumberAnimation {
                        id: despawnAnim
                        target: slide
                        property: "y"
                        from: 0
                        to: panel.height * 1.2
                        duration: 150
                        easing.type: Easing.InCubic
                        onFinished: Qt.quit()
                    }

                    ColumnLayout {
                        anchors.fill: parent
                        anchors.margins: 14
                        spacing: 10

                        // Header with buttons
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 8

                            Text { text: "󰸉"; font.pixelSize: 24; color: "#ffffff" }
                            Text {
                                Layout.fillWidth: true
                                text: "Wallpaper Switcher"
                                color: "#ffffff"; font.pixelSize: 16; font.bold: true; elide: Text.ElideRight
                            }

                            // Mode Toggle
                            Rectangle {
                                width: 40; height: 40; radius: 6
                                color: modeMouse.containsMouse ? "#4a4a4a" : "#1a1a1a"
                                border.color: modeMouse.containsMouse ? "#888888" : "#333333"; border.width: 1
                                visible: monitors.length > 0
                                MouseArea {
                                    id: modeMouse; anchors.fill: parent; hoverEnabled: true
                                    onClicked: toggleMode()
                                }
                                Text {
                                    anchors.centerIn: parent
                                    text: allMonitorsMode ? "󰤨" : "󰆍"
                                    font.pixelSize: 20; color: "#888888"
                                    Text {
                                        anchors.centerIn: parent
                                        text: allMonitorsMode ? "All" : "Sel"
                                        font.pixelSize: 10; color: "#888888"
                                        visible: parent.text !== "󰤨" && parent.text !== "󰆍"
                                    }
                                }
                            }

                            // Select All
                            Rectangle {
                                id: selectAllButton
                                width: 40; height: 40; radius: 6
                                color: selectAllMouse.containsMouse && !allMonitorsMode ? "#4a4a4a" : (allMonitorsMode ? "#1a1a1a" : "#1a1a1a")
                                border.color: selectAllMouse.containsMouse && !allMonitorsMode ? "#888888" : "#333333"; border.width: 1
                                visible: monitors.length > 0
                                opacity: allMonitorsMode ? 0.5 : 1.0
                                enabled: !allMonitorsMode
                                MouseArea {
                                    id: selectAllMouse
                                    anchors.fill: parent; hoverEnabled: !allMonitorsMode
                                    onClicked: toggleSelectAll()
                                }
                                Text {
                                    anchors.centerIn: parent
                                    text: "󰐌"; font.pixelSize: 20; color: "#888888"
                                    Text {
                                        anchors.centerIn: parent
                                        text: "All"; font.pixelSize: 12; color: "#888888"
                                        visible: parent.text !== "󰐌"
                                    }
                                }
                            }

                            // Test button (cycle through monitors)
                            Rectangle {
                                width: 40; height: 40; radius: 6
                                color: testArmed ? "#323232" : (testMouse.containsMouse ? "#4a4a4a" : "#1a1a1a")
                                border.color: testArmed ? "#cccccc" : (testMouse.containsMouse ? "#888888" : "#333333")
                                border.width: testArmed ? 2 : 1
                                MouseArea {
                                    id: testMouse
                                    anchors.fill: parent; hoverEnabled: true
                                    onClicked: cycleTestTarget()
                                }
                                // Icon when not armed
                                Text {
                                    anchors.centerIn: parent
                                    text: "󰆍"
                                    font.pixelSize: 20
                                    color: "#888888"
                                    visible: !testArmed
                                }
                                // Label when armed
                                Text {
                                    anchors.centerIn: parent
                                    text: testTargetLabel
                                    font.pixelSize: 18
                                    font.bold: true
                                    color: "#ffffff"
                                    visible: testArmed
                                }
                            }

                            // Refresh button
                            Rectangle {
                                width: 40; height: 40; radius: 6
                                color: refreshMouse.containsMouse ? "#4a4a4a" : "#1a1a1a"
                                border.color: refreshMouse.containsMouse ? "#888888" : "#333333"; border.width: 1
                                MouseArea {
                                    id: refreshMouse; anchors.fill: parent; hoverEnabled: true
                                    onClicked: { refreshing = true; listWallsProc.running = true }
                                }
                                Text {
                                    anchors.centerIn: parent
                                    text: refreshing ? "󰑓" : "󰑐"
                                    font.pixelSize: 20
                                    color: refreshing ? "#ffffff" : "#888888"
                                    RotationAnimator on rotation {
                                        from: 0; to: 360; duration: 1000
                                        running: refreshing; loops: Animation.Infinite
                                    }
                                }
                            }
                        }

                        // Search input (with arrow key forwarding)
                        TextField {
                            id: input
                            Layout.fillWidth: true
                            placeholderText: "Search wallpapers..."
                            font.pixelSize: 16; color: "#ffffff"; focus: true; padding: 10
                            background: Rectangle {
                                radius: 6; color: "#1a1a1a"; border.color: "#444444"; border.width: 1
                            }
                            onTextChanged: { win.query = text; refresh() }
                            Keys.onEscapePressed: exitAndQuit()
                            Keys.onPressed: (event) => {
                                if (event.key === Qt.Key_Down) {
                                    list.incrementCurrentIndex()
                                    event.accepted = true
                                } else if (event.key === Qt.Key_Up) {
                                    list.decrementCurrentIndex()
                                    event.accepted = true
                                } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                                    if (list.currentIndex >= 0) {
                                        var path = wallpaperModel.get(list.currentIndex).path
                                        if (testArmed) {
                                            handleArmedSelection()
                                        } else {
                                            setWallpaper(path)
                                        }
                                    }
                                    event.accepted = true
                                }
                            }
                        }

                        // Monitor selection
                        RowLayout {
                            Layout.fillWidth: true; spacing: 10
                            visible: monitors.length > 0
                            opacity: allMonitorsMode ? 0.5 : 1.0
                            Text {
                                text: allMonitorsMode ? "Apply to: All monitors" : "Apply to:"
                                color: "#cccccc"; font.pixelSize: 14
                            }
                            Repeater {
                                model: monitorModel
                                delegate: RowLayout {
                                    spacing: 4
                                    CheckBox {
                                        id: monitorCheck
                                        checked: model.selected
                                        enabled: !allMonitorsMode
                                        onCheckedChanged: {
                                            if (!allMonitorsMode)
                                                monitorModel.setProperty(index, "selected", checked)
                                        }
                                        indicator: Rectangle {
                                            implicitWidth: 16; implicitHeight: 16
                                            x: monitorCheck.leftPadding
                                            y: parent.height / 2 - height / 2
                                            radius: 3
                                            color: monitorCheck.checked ? "#3a3a3a" : "#1a1a1a"
                                            border.color: monitorCheck.hovered && !allMonitorsMode ? "#888888" : "#444444"
                                            border.width: 1
                                            Text {
                                                anchors.centerIn: parent
                                                text: "✓"; color: "#ffffff"; font.pixelSize: 12
                                                visible: monitorCheck.checked
                                            }
                                        }
                                        contentItem: Text {
                                            text: model.name; color: "#ffffff"; font.pixelSize: 14
                                            leftPadding: monitorCheck.indicator.width + monitorCheck.spacing
                                        }
                                    }
                                }
                            }
                            Item { Layout.fillWidth: true }
                        }

                        // Main content: list + preview
                        RowLayout {
                            Layout.fillWidth: true; Layout.fillHeight: true; spacing: 10

                            ListView {
                                id: list
                                Layout.fillWidth: true; Layout.fillHeight: true; Layout.preferredWidth: 2
                                clip: true; model: wallpaperModel; currentIndex: 0; spacing: 2

                                onCurrentIndexChanged: {
                                    if (list.currentIndex >= 0 && list.currentIndex < wallpaperModel.count) {
                                        selectedWallpaperPath = wallpaperModel.get(list.currentIndex).path
                                        selectedWallpaperName = wallpaperModel.get(list.currentIndex).name
                                    } else {
                                        selectedWallpaperPath = ""; selectedWallpaperName = ""
                                    }
                                }

                                // Loading indicator
                                Rectangle {
                                    anchors.centerIn: parent
                                    width: 40; height: 40; radius: 20; color: "#2a2a2a"
                                    visible: !wallsLoaded
                                    Text {
                                        anchors.centerIn: parent
                                        text: "󰑓"; font.pixelSize: 24; color: "#888888"
                                        RotationAnimator on rotation {
                                            from: 0; to: 360; duration: 1000
                                            running: !wallsLoaded; loops: Animation.Infinite
                                        }
                                    }
                                }

                                // No wallpapers message
                                Text {
                                    anchors.centerIn: parent
                                    text: "No wallpapers found in ~/walls/"
                                    color: "#888888"; font.pixelSize: 16
                                    visible: wallsLoaded && wallpaperModel.count === 0
                                    horizontalAlignment: Text.AlignHCenter
                                    width: parent.width - 20; wrapMode: Text.WordWrap
                                }

                                highlight: Rectangle { radius: 6; color: "#3a3a3a" }
                                highlightMoveDuration: 100

                                delegate: Item {
                                    width: ListView.view.width; height: 56
                                    required property string name; required property string path

                                    Rectangle {
                                        anchors.fill: parent; color: "transparent"
                                        // No click selection – only double-click and button
                                        MouseArea {
                                            anchors.fill: parent
                                            // Single click does nothing (selection only via keyboard)
                                            onDoubleClicked: {
                                                if (testArmed) {
                                                    handleArmedSelection()
                                                } else {
                                                    setWallpaper(path)
                                                }
                                            }
                                        }
                                        RowLayout {
                                            anchors.fill: parent; anchors.leftMargin: 12; anchors.rightMargin: 8; spacing: 10
                                            Text { text: "󰈔"; font.pixelSize: 24; color: "#888888" }
                                            Text {
                                                Layout.fillWidth: true
                                                text: name; color: "#ffffff"; font.pixelSize: 16; elide: Text.ElideRight
                                            }
                                            // Set button
                                            Rectangle {
                                                width: 28; height: 28; radius: 4
                                                color: setMouse.containsMouse ? "#4a4a4a" : "#2a2a2a"
                                                border.color: setMouse.containsMouse ? "#888888" : "#666666"; border.width: 1
                                                MouseArea {
                                                    id: setMouse; anchors.fill: parent; hoverEnabled: true
                                                    onClicked: {
                                                        if (testArmed) {
                                                            handleArmedSelection()
                                                        } else {
                                                            setWallpaper(path)
                                                        }
                                                    }
                                                }
                                                Text {
                                                    anchors.centerIn: parent
                                                    text: "󰐊"; font.pixelSize: 16; color: "#ffffff"
                                                }
                                            }
                                        }
                                    }
                                }
                            }

                            // Preview panel
                            Rectangle {
                                Layout.fillWidth: true; Layout.fillHeight: true; Layout.preferredWidth: 1
                                color: "#1a1a1a"; radius: 6; border.color: "#444444"; border.width: 1
                                ColumnLayout {
                                    anchors.fill: parent; anchors.margins: 10; spacing: 10
                                    Rectangle {
                                        Layout.fillWidth: true; Layout.fillHeight: true
                                        color: "#0a0a0a"; radius: 4; clip: true
                                        Image {
                                            anchors.centerIn: parent
                                            width: Math.min(parent.width - 20, implicitWidth)
                                            height: Math.min(parent.height - 20, implicitHeight)
                                            source: selectedWallpaperPath ? "file://" + selectedWallpaperPath : ""
                                            fillMode: Image.PreserveAspectFit
                                            asynchronous: true; cache: true
                                            Text {
                                                anchors.centerIn: parent
                                                text: "󰈔"; font.pixelSize: 48; color: "#444444"
                                                visible: parent.status !== Image.Ready
                                            }
                                        }
                                    }
                                    Text {
                                        Layout.fillWidth: true
                                        text: selectedWallpaperName || "No wallpaper selected"
                                        color: "#cccccc"; font.pixelSize: 14; elide: Text.ElideLeft
                                        horizontalAlignment: Text.AlignHCenter
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}