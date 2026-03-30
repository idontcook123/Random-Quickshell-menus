import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.LocalStorage 2.0
import Quickshell
import Quickshell.Io
import Quickshell.Wayland

Scope {
    id: runScope

    Variants {
        model: Quickshell.screens

        PanelWindow {
            id: runWindow
            required property var modelData
            screen: modelData
            visible: true

            WlrLayershell.namespace: "quickshell:run"
            WlrLayershell.layer: WlrLayer.Overlay
            WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive

            color: "transparent"
            implicitWidth: modelData.width
            implicitHeight: modelData.height

            // ---------- Mode state ----------
            property bool killMode: false

            // ---------- Process for running commands ----------
            Process {
                id: runner
                property string cmdLine

                onStarted: {
                    console.log("Running command:", cmdLine)
                    runWindow.exitAndQuit()
                }
                onExited: (code) => {
                    console.log("Command process exited with code", code)
                }
            }

            // ---------- Process for killing commands ----------
            Process {
                id: killer
                property string cmdName

                onStarted: {
                    console.log("Killing command:", cmdName)
                    runWindow.exitAndQuit()
                }
                onExited: (code) => {
                    console.log("Kill process exited with code", code)
                }
            }

            // ---------- Persistent pinned commands storage (SQLite) ----------
            property var db: null

            function initDatabase() {
                if (db) return;
                db = LocalStorage.openDatabaseSync("RunPins", "1.0", "Pinned commands", 1000000);
                db.transaction(function(tx) {
                    tx.executeSql('CREATE TABLE IF NOT EXISTS pins(cmd TEXT PRIMARY KEY)');
                });
            }

            function loadPinnedCommands() {
                initDatabase();
                var list = [];
                db.transaction(function(tx) {
                    var rs = tx.executeSql('SELECT cmd FROM pins');
                    for (var i = 0; i < rs.rows.length; i++) {
                        list.push(rs.rows.item(i).cmd);
                    }
                });
                for (var j = 0; j < list.length; j++) {
                    pinnedModel.append({cmd: list[j]});
                }
            }

            function savePinnedCommands() {
                initDatabase();
                db.transaction(function(tx) {
                    tx.executeSql('DELETE FROM pins');
                    for (var i = 0; i < pinnedModel.count; i++) {
                        tx.executeSql('INSERT INTO pins(cmd) VALUES(?)', [pinnedModel.get(i).cmd]);
                    }
                });
            }

            // ---------- Data sources ----------
            ListModel { id: pinnedModel }
            property string query: ""
            property var allCommandsCache: []
            property bool commandsLoaded: false

            // Animation state
            property bool exiting: false

            Component.onCompleted: {
                loadPinnedCommands(); // pins load immediately
            }

            function isCommandPinned(cmd) {
                for (var i = 0; i < pinnedModel.count; i++) {
                    if (pinnedModel.get(i).cmd === cmd) return true;
                }
                return false;
            }

            function pinCommand(cmd) {
                if (!isCommandPinned(cmd)) {
                    pinnedModel.append({cmd: cmd});
                    savePinnedCommands();
                    filterAndDisplay();
                }
            }

            function unpinCommand(cmd) {
                for (var i = 0; i < pinnedModel.count; i++) {
                    if (pinnedModel.get(i).cmd === cmd) {
                        pinnedModel.remove(i);
                        savePinnedCommands();
                        filterAndDisplay();
                        break;
                    }
                }
            }

            function runCommand(cmd) {
                if (!cmd) return;
                runner.cmdLine = cmd;
                runner.command = ["sh", "-c", "nohup " + cmd + " > /dev/null 2>&1 &"];
                runner.running = true;
                // exitAndQuit will be called from onStarted
            }

            function killCommand(cmd) {
                if (!cmd) return;
                killer.cmdName = cmd;
                // Use pkill with -f to match the full command line (safer)
                killer.command = ["sh", "-c", "pkill -f " + cmd];
                killer.running = true;
                // exitAndQuit will be called from onStarted
            }

            function executeSelected() {
                if (list.currentIndex >= 0 && list.currentItem) {
                    if (killMode) {
                        killCommand(list.currentItem.cmd);
                    } else {
                        runCommand(list.currentItem.cmd);
                    }
                }
            }

            function exitAndQuit() {
                if (exiting) return;
                exiting = true;
                exitAnimation.start();
            }

            // ---------- Load commands from PATH ----------
            Process {
                id: listProc
                command: ["bash", "-c", "compgen -c"]
                stdout: StdioCollector { id: listOut }
                onExited: {
                    var lines = listOut.text.trim().split("\n");
                    allCommandsCache = lines.filter(cmd => cmd.trim() !== "").sort();
                    commandsLoaded = true;
                    filterAndDisplay();
                }
            }

            function loadCommands() {
                commandsLoaded = false;
                listProc.running = true;
            }

            // Debounce search input
            property string pendingQuery: ""
            Timer {
                id: debounceTimer
                interval: 150
                onTriggered: {
                    runWindow.query = runWindow.pendingQuery;
                    runWindow.filterAndDisplay();
                }
            }

            function filterAndDisplay() {
                appModel.clear();
                var q = query.trim().toLowerCase();

                var filtered = allCommandsCache.filter(c => !q || c.toLowerCase().includes(q));

                var pinned = [];
                var unpinned = [];
                for (let c of filtered) {
                    if (isCommandPinned(c)) pinned.push(c);
                    else unpinned.push(c);
                }

                pinned.sort();
                unpinned.sort();

                for (let c of pinned) {
                    appModel.append({ cmd: c, isPinned: true, isSeparator: false });
                }

                if (pinned.length > 0 && unpinned.length > 0) {
                    appModel.append({ cmd: "Other Commands", isPinned: false, isSeparator: true });
                }

                for (let c of unpinned) {
                    appModel.append({ cmd: c, isPinned: false, isSeparator: false });
                }

                list.currentIndex = appModel.count > 0 ? 0 : -1;
            }

            function toggleKillMode() {
                killMode = !killMode;
                console.log("Kill mode:", killMode);
            }

            // ---------- Animated content ----------
            FocusScope {
                anchors.fill: parent
                focus: true

                Keys.onEscapePressed: exitAndQuit()

                // Background click area
                MouseArea {
                    anchors.fill: parent
                    onClicked: exitAndQuit()
                    propagateComposedEvents: true
                }

                Rectangle {
                    id: contentRect
                    x: 0
                    y: 17.5
                    width: 400
                    height: 500
                    color: "#151515"
                    border.color: "#dcdcdc"
                    border.width: 1
                    radius: 10

                    transform: Translate {
                        id: slideTransform
                        x: -width * 1.2
                    }

                    // Spawn animation – slower and smoother
                    NumberAnimation {
                        id: spawnAnimation
                        target: slideTransform
                        property: "x"
                        from: -contentRect.width * 1.2
                        to: 0
                        duration: 450
                        easing.type: Easing.OutExpo
                        running: true

                        onFinished: {
                            // Start loading commands after animation completes
                            loadCommands();
                        }
                    }

                    // Exit animation – remains quick
                    NumberAnimation {
                        id: exitAnimation
                        target: slideTransform
                        property: "x"
                        from: 0
                        to: -contentRect.width * 1.2
                        duration: 150
                        easing.type: Easing.InCubic
                        onFinished: Qt.quit()
                    }

                    Component.onCompleted: {
                        spawnAnimation.start();
                    }

                    // Block background clicks from reaching the panel's children
                    MouseArea {
                        anchors.fill: parent
                        propagateComposedEvents: false
                        onPressed: mouse.accepted = true
                    }

                    Item {
                        anchors.fill: parent

                        ColumnLayout {
                            anchors {
                                fill: parent
                                margins: 14
                            }
                            spacing: 10

                            // Search bar + kill mode toggle button
                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 8

                                TextField {
                                    id: input
                                    Layout.fillWidth: true
                                    placeholderText: "Search commands…"
                                    font.pixelSize: 18
                                    color: "#ffffff"
                                    focus: true
                                    padding: 12

                                    background: Rectangle {
                                        radius: 7
                                        color: "#1a1a1a"
                                        border.color: "#444444"
                                        border.width: 1
                                    }

                                    onTextChanged: {
                                        runWindow.pendingQuery = text;
                                        debounceTimer.restart();
                                    }

                                    Keys.onEscapePressed: exitAndQuit()
                                    Keys.onPressed: event => {
                                        const ctrl = event.modifiers & Qt.ControlModifier;
                                        if ((event.key === Qt.Key_Up) || (event.key === Qt.Key_P && ctrl)) {
                                            event.accepted = true;
                                            if (list.currentIndex > 0)
                                                list.currentIndex--;
                                        } else if ((event.key === Qt.Key_Down) || (event.key === Qt.Key_N && ctrl)) {
                                            event.accepted = true;
                                            if (list.currentIndex < list.count - 1)
                                                list.currentIndex++;
                                        } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                                            event.accepted = true;
                                            executeSelected();
                                        } else if (event.key === Qt.Key_C && ctrl) {
                                            event.accepted = true;
                                            exitAndQuit();
                                        }
                                    }
                                }

                                // Kill mode toggle button
                                Rectangle {
                                    width: 40
                                    height: 40
                                    radius: 6
                                    color: killMode ? "#323232" : (modeMouse.containsMouse ? "#4a4a4a" : "#1a1a1a")
                                    border.color: killMode ? "#cccccc" : (modeMouse.containsMouse ? "#888888" : "#333333")
                                    border.width: killMode ? 2 : 1
                                    MouseArea {
                                        id: modeMouse
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        onClicked: toggleKillMode()
                                    }
                                    Text {
                                        anchors.centerIn: parent
                                        text: killMode ? "" : "󰆍"
                                        font.pixelSize: 20
                                        color: killMode ? "#ffffff" : "#888888"
                                    }
                                }
                            }

                            ListModel { id: appModel }

                            // Main list area with fade-in effect
                            Item {
                                Layout.fillWidth: true
                                Layout.fillHeight: true

                                // Loading indicator (visible while loading)
                                Rectangle {
                                    anchors.centerIn: parent
                                    width: 40
                                    height: 40
                                    radius: 20
                                    color: "#2a2a2a"
                                    visible: !commandsLoaded
                                    z: 2
                                    Text {
                                        anchors.centerIn: parent
                                        text: ""  // Font Awesome sync icon
                                        font.pixelSize: 24
                                        color: "#888888"
                                        RotationAnimator on rotation {
                                            from: 0
                                            to: 360
                                            duration: 1000
                                            running: !commandsLoaded
                                            loops: Animation.Infinite
                                        }
                                    }
                                }

                                // Empty message (visible when loaded and empty)
                                Text {
                                    anchors.centerIn: parent
                                    text: "No commands found"
                                    color: "#888888"
                                    font.pixelSize: 16
                                    visible: commandsLoaded && allCommandsCache.length === 0
                                    z: 2
                                }

                                // The actual list – fades in when loaded
                                ListView {
                                    id: list
                                    anchors.fill: parent
                                    clip: true
                                    model: appModel
                                    currentIndex: 0
                                    keyNavigationWraps: true
                                    highlightMoveDuration: 100
                                    spacing: 2
                                    visible: commandsLoaded && appModel.count > 0

                                    // Fade-in animation
                                    opacity: 0
                                    Behavior on opacity { NumberAnimation { duration: 200 } }

                                    // Trigger fade-in when list becomes visible
                                    onVisibleChanged: {
                                        if (visible) opacity = 1
                                    }

                                    highlight: Rectangle {
                                        radius: 6
                                        color: "#3a3a3a"
                                    }

                                    delegate: Item {
                                        id: cmdEntry
                                        width: ListView.view.width
                                        height: isSeparator ? 32 : 56

                                        property int delegateIndex: index
                                        property string cmd: model.cmd
                                        property bool isPinned: model.isPinned
                                        property bool isSeparator: model.isSeparator

                                        // Background hover effect (only for command entries)
                                        Rectangle {
                                            anchors.fill: parent
                                            color: !isSeparator && mouseArea.containsMouse ? "#3a3a3a" : "transparent"
                                            radius: 6
                                            visible: !isSeparator
                                        }

                                        MouseArea {
                                            id: mouseArea
                                            anchors.fill: parent
                                            hoverEnabled: !isSeparator
                                            onClicked: !isSeparator ? list.currentIndex = cmdEntry.delegateIndex : null
                                            onDoubleClicked: {
                                                if (!isSeparator) {
                                                    if (killMode) {
                                                        killCommand(cmdEntry.cmd);
                                                    } else {
                                                        runCommand(cmdEntry.cmd);
                                                    }
                                                }
                                            }
                                        }

                                        // Command entry
                                        RowLayout {
                                            anchors {
                                                fill: parent
                                                leftMargin: 8
                                                rightMargin: 8
                                            }
                                            spacing: 10
                                            visible: !isSeparator

                                            // Icon – changes color in kill mode
                                            Text {
                                                text: "󰆍"
                                                font.pixelSize: 24
                                                color: killMode ? "#ff6b6b" : "#888888"
                                            }

                                            // Command name
                                            Text {
                                                Layout.fillWidth: true
                                                color: "#ffffff"
                                                text: cmdEntry.cmd
                                                font.pixelSize: 16
                                                font.weight: cmdEntry.isPinned ? Font.Medium : Font.Normal
                                                elide: Text.ElideRight
                                            }

                                            // Pin button
                                            Rectangle {
                                                width: 28
                                                height: 28
                                                color: "transparent"
                                                radius: 4
                                                Layout.alignment: Qt.AlignVCenter

                                                MouseArea {
                                                    anchors.fill: parent
                                                    hoverEnabled: true
                                                    onClicked: {
                                                        if (cmdEntry.isPinned) unpinCommand(cmdEntry.cmd);
                                                        else pinCommand(cmdEntry.cmd);
                                                    }
                                                }

                                                Text {
                                                    anchors.centerIn: parent
                                                    text: cmdEntry.isPinned ? "" : ""
                                                    font.pixelSize: 18
                                                    color: parent.containsMouse ? "#ffffff" : "#888888"
                                                    Behavior on color { ColorAnimation { duration: 100 } }
                                                }
                                            }
                                        }

                                        // Separator
                                        Rectangle {
                                            anchors.fill: parent
                                            color: "#333333"
                                            visible: isSeparator

                                            Text {
                                                anchors.centerIn: parent
                                                color: "#888888"
                                                font.pixelSize: 12
                                                font.italic: true
                                                text: cmdEntry.cmd  // "Other Commands"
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
}