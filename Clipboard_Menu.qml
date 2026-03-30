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

            // ---------- Clipboard state ----------
            property var entries: []
            property string query: ""
            property bool entriesLoaded: false
            property bool deleteInProgress: false
            property string mode: "copy"
            property string searchMode: "text" // "text" or "id"

            // ---------- Process handlers ----------
            Process {
                id: listProc
                command: ["clipvault", "list"]
                stdout: StdioCollector { id: listOut }
                stderr: StdioCollector { id: listErr }
                onExited: {
                    if (listErr.text.length > 0) {
                        console.error("clipvault list error:", listErr.text)
                    }
                    var lines = listOut.text.trim().split("\n")
                    entries = []
                    for (var i = 0; i < lines.length; i++) {
                        var l = lines[i]
                        if (!l.trim()) continue

                        var tabIdx = l.indexOf("\t")
                        if (tabIdx < 0) continue

                        var id = l.substring(0, tabIdx).trim()
                        var preview = l.substring(tabIdx + 1).trim()
                        
                        // Show exactly 87 characters – no ellipsis
                        var maxPreviewLength = 86
                        if (preview.length > maxPreviewLength) 
                            preview = preview.substring(0, maxPreviewLength)
                            
                        entries.push({ id: id, preview: preview, fullLine: l })
                    }
                    refresh()
                    entriesLoaded = true
                }
            }

            // ---------- Process: copy item (get + wl-copy) ----------
            Process {
                id: copyProc
                property string clipId
                stdout: StdioCollector { id: copyOut }
                stderr: StdioCollector { id: copyErr }
                onExited: (code) => {
                    if (code === 0) {
                        console.log("✅ Copied ID", clipId)
                    } else {
                        console.error("❌ Failed to copy ID", clipId, "stderr:", copyErr.text)
                    }
                }
            }

            // ---------- Process: delete item ----------
            Process {
                id: deleteProc
                property string clipId
                stdout: StdioCollector { id: deleteOut }
                stderr: StdioCollector { id: deleteErr }
                onExited: (code) => {
                    if (code === 0) {
                        console.log("🗑️ Deleted ID", clipId)
                        listProc.running = true
                    } else {
                        console.error("❌ Failed to delete ID", clipId, "stderr:", deleteErr.text)
                    }
                    win.deleteInProgress = false
                }
            }

            // ---------- Process: clear all history ----------
            Process {
                id: clearProc
                command: ["clipvault", "clear"]
                stdout: StdioCollector { id: clearOut }
                stderr: StdioCollector { id: clearErr }
                onExited: (code) => {
                    if (code === 0) {
                        listProc.running = true
                    } else {
                        console.error("Failed to clear clipboard:", clearErr.text)
                    }
                }
            }

            ListModel { id: model }

            function refresh() {
                model.clear()
                var q = query.trim().toLowerCase()
                for (var i = 0; i < entries.length; i++) {
                    var e = entries[i]
                    var match = false
                    
                    if (searchMode === "text") {
                        match = !q || e.preview.toLowerCase().includes(q)
                    } else { // id search
                        match = !q || e.id.toLowerCase().includes(q)
                    }
                    
                    if (match)
                        model.append({ id: e.id, preview: e.preview, fullLine: e.fullLine })
                }
                list.currentIndex = model.count > 0 ? 0 : -1
            }

            function toggleSearchMode() {
                if (searchMode === "text") {
                    searchMode = "id"
                } else {
                    searchMode = "text"
                }
                console.log("🔍 Search mode switched to", searchMode)
                refresh()
            }

            function copyItem(idx) {
                if (idx < 0 || idx >= model.count) return
                var id = model.get(idx).id
                console.log("📋 Copying item at index", idx, "with ID", id)
                copyProc.clipId = id
                copyProc.command = ["sh", "-c", "clipvault get " + id + " | wl-copy"]
                copyProc.running = true
            }

            function deleteItem(idx) {
                if (idx < 0 || idx >= model.count) return
                if (deleteInProgress) {
                    console.log("Delete already in progress")
                    return
                }
                var id = model.get(idx).id
                console.log("🗑️ Deleting item at index", idx, "with ID", id)
                deleteProc.clipId = id
                deleteProc.command = ["clipvault", "delete", id]
                deleteInProgress = true
                deleteProc.running = true
            }

            function toggleMode() {
                mode = (mode === "copy") ? "delete" : "copy"
                console.log("🔄 Mode switched to", mode)
            }

            function handleEnter() {
                if (list.currentIndex < 0) return
                if (mode === "delete") {
                    deleteItem(list.currentIndex)
                } else {
                    copyItem(list.currentIndex)
                }
            }

            // ---------- Animation state ----------
            property bool exiting: false
            function exitAndQuit() {
                if (exiting) return
                exiting = true
                exitAnimation.start()
            }

            // ---------- FocusScope for keyboard handling ----------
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
                        handleEnter()
                        event.accepted = true
                    } else if (event.key === Qt.Key_Delete) {
                        if (list.currentIndex >= 0) deleteItem(list.currentIndex)
                        event.accepted = true
                    }
                }

                // Background click area (closes menu)
                MouseArea {
                    anchors.fill: parent
                    onClicked: exitAndQuit()
                    // Allow the panel's mouse area to intercept clicks
                    propagateComposedEvents: true
                }

                // Centered panel that slides in/out – 800x600
                Rectangle {
                    id: panel
                    width: 800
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
                        id: spawnAnimation
                        target: slide
                        property: "y"
                        from: panel.height * 1.2
                        to: 0
                        duration: 300
                        easing.type: Easing.OutCubic
                        running: true
                        onFinished: { 
                            listProc.running = true 
                        }
                    }

                    NumberAnimation {
                        id: exitAnimation
                        target: slide
                        property: "y"
                        from: 0
                        to: panel.height * 1.2
                        duration: 150
                        easing.type: Easing.InCubic
                        onFinished: Qt.quit()
                    }

                    // Mouse area to prevent background clicks from closing when interacting with panel
                    MouseArea {
                        anchors.fill: parent
                        // Do nothing, just block events from reaching the background
                        propagateComposedEvents: false
                        // Ensure we don't interfere with children
                        onPressed: mouse.accepted = true
                    }

                    ColumnLayout {
                        anchors.fill: parent
                        anchors.margins: 14
                        spacing: 10

                        // Header with mode toggle, search mode toggle, clear, refresh
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 8

                            Text { text: "󰅌"; font.pixelSize: 24; color: "#ffffff" }
                            Text {
                                Layout.fillWidth: true
                                text: "Clipboard History"
                                color: "#ffffff"; font.pixelSize: 16; font.bold: true; elide: Text.ElideRight
                            }

                            // Mode toggle button (copy/delete)
                            Rectangle {
                                width: 40; height: 40; radius: 6
                                color: (mode === "delete") ? "#323232" : (modeMouse.containsMouse ? "#4a4a4a" : "#1a1a1a")
                                border.color: (mode === "delete") ? "#cccccc" : (modeMouse.containsMouse ? "#888888" : "#333333")
                                border.width: (mode === "delete") ? 2 : 1
                                MouseArea {
                                    id: modeMouse
                                    anchors.fill: parent; hoverEnabled: true
                                    onClicked: toggleMode()
                                }
                                Text {
                                    anchors.centerIn: parent
                                    text: (mode === "delete") ? "󰩺" : "󰆏"
                                    font.pixelSize: 20
                                    color: (mode === "delete") ? "#ffffff" : "#888888"
                                }
                            }

                            // Search mode toggle button – icons only
                            Rectangle {
                                width: 40; height: 40; radius: 6
                                color: searchMouse.containsMouse ? "#4a4a4a" : "#1a1a1a"
                                border.color: searchMouse.containsMouse ? "#888888" : "#333333"
                                border.width: 1
                                MouseArea {
                                    id: searchMouse
                                    anchors.fill: parent; hoverEnabled: true
                                    onClicked: toggleSearchMode()
                                }
                                Text {
                                    anchors.centerIn: parent
                                    text: (searchMode === "text") ? "" : ""
                                    font.pixelSize: 20
                                    color: "#888888"
                                }
                            }

                            // Clear all button – red hover (#ff5656)
                            Rectangle {
                                width: 40; height: 40; radius: 6
                                color: clearMouse.containsMouse ? "#ff5656" : "#1a1a1a"
                                border.color: clearMouse.containsMouse ? "#ff8888" : "#333333"
                                border.width: clearMouse.containsMouse ? 2 : 1
                                MouseArea {
                                    id: clearMouse
                                    anchors.fill: parent; hoverEnabled: true
                                    onClicked: clearProc.running = true
                                }
                                Text {
                                    anchors.centerIn: parent
                                    text: "󰩺"
                                    font.pixelSize: 20
                                    color: clearMouse.containsMouse ? "#ffffff" : "#888888"
                                }
                            }

                            // Refresh button
                            Rectangle {
                                width: 40; height: 40; radius: 6
                                color: refreshMouse.containsMouse ? "#4a4a4a" : "#1a1a1a"
                                border.color: refreshMouse.containsMouse ? "#888888" : "#333333"; border.width: 1
                                MouseArea {
                                    id: refreshMouse; anchors.fill: parent; hoverEnabled: true
                                    onClicked: { entriesLoaded = false; listProc.running = true }
                                }
                                Text {
                                    anchors.centerIn: parent
                                    text: "󰑐"; font.pixelSize: 20; color: "#888888"
                                }
                            }
                        }

                        // Search input
                        TextField {
                            id: input
                            Layout.fillWidth: true
                            placeholderText: (searchMode === "text") ? "Search by text..." : "Search by ID..."
                            font.pixelSize: 16; color: "#ffffff"; focus: true; padding: 10
                            background: Rectangle {
                                radius: 6; color: "#1a1a1a"; border.color: "#444444"; border.width: 1
                            }
                            onTextChanged: { win.query = text; refresh() }
                            Keys.onEscapePressed: exitAndQuit()
                            Keys.onReturnPressed: handleEnter()
                            Keys.onEnterPressed: handleEnter()
                            Keys.onPressed: (event) => {
                                if (event.key === Qt.Key_Down) {
                                    list.incrementCurrentIndex(); event.accepted = true
                                } else if (event.key === Qt.Key_Up) {
                                    list.decrementCurrentIndex(); event.accepted = true
                                }
                            }
                        }

                        // Entries list with fade-in effect
                        Item {
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            
                            // Loading indicator (visible while loading)
                            Rectangle {
                                anchors.centerIn: parent
                                width: 40; height: 40; radius: 20; color: "#2a2a2a"
                                visible: !entriesLoaded
                                z: 2
                                Text {
                                    anchors.centerIn: parent
                                    text: ""
                                    font.pixelSize: 24
                                    color: "#888888"
                                    RotationAnimator on rotation {
                                        from: 0; to: 360; duration: 1000
                                        running: !entriesLoaded
                                        loops: Animation.Infinite
                                    }
                                }
                            }
                            
                            // Empty message (visible when loaded and empty)
                            Text {
                                anchors.centerIn: parent
                                text: "Clipboard is empty"
                                color: "#888888"
                                font.pixelSize: 16
                                visible: entriesLoaded && model.count === 0
                                z: 2
                            }
                            
                            // The actual list – fades in when loaded
                            ListView {
                                id: list
                                anchors.fill: parent
                                clip: true
                                model: model
                                currentIndex: 0
                                spacing: 2
                                visible: entriesLoaded && model.count > 0
                                
                                // Fade-in animation
                                opacity: 0
                                Behavior on opacity { NumberAnimation { duration: 200 } }
                                
                                // Trigger fade-in when list becomes visible
                                onVisibleChanged: {
                                    if (visible) opacity = 1
                                }

                                highlight: Rectangle { radius: 6; color: "#323232" }
                                highlightMoveDuration: 100

                                delegate: Item {
                                    width: ListView.view.width; height: 50

                                    required property string id
                                    required property string preview
                                    required property string fullLine

                                    // Background hover effect
                                    Rectangle {
                                        anchors.fill: parent
                                        color: mainMouse.containsMouse ? "#323232" : "transparent"
                                        radius: 6; z: -1
                                    }

                                    MouseArea {
                                        id: mainMouse
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        onClicked: {
                                            var currentMode = win.mode;
                                            // Capture the current index at click time
                                            var clickedIndex = model.index;
                                            console.log("🖱️ Clicked item", clickedIndex, "with ID", id, "mode =", currentMode);
                                            if (currentMode === "delete") {
                                                deleteItem(clickedIndex);
                                            } else {
                                                copyItem(clickedIndex);
                                            }
                                        }
                                    }

                                    RowLayout {
                                        anchors.fill: parent; anchors.margins: 8; spacing: 10
                                        // Truncated ID (first 8 chars) with a dot
                                        Text {
                                            text: id.substring(0, 8) + "."
                                            color: "#aaaaaa"
                                            font.pixelSize: 14
                                            font.bold: true
                                            font.family: "monospace"
                                            horizontalAlignment: Text.AlignRight
                                            width: 70
                                        }
                                        // Preview text – exactly 87 characters, no ellipsis
                                        Text {
                                            Layout.fillWidth: true
                                            text: preview
                                            color: "white"
                                            font.pixelSize: 14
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
}