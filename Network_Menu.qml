import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import Quickshell.Wayland

Scope {
    id: networkScope

    // ---------- Shared settings ----------
    property alias settings: settingsObj
    QtObject {
        id: settingsObj
        property bool wifiPowerSave: true
        property int scanInterval: 10
        property bool randomMac: false
        property string bandPref: "auto"   // auto, bg (2.4), a (5)
    }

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

            // ---------- Network state ----------
            property bool wifiEnabled: false
            property bool scanning: false
            property var networks: []
            property string query: ""
            property bool devicesLoaded: false
            property string activeConnection: ""
            property bool ethernetConnected: false

            property var knownSsids: []

            property bool showPasswordPrompt: false
            property string connectingSsid: ""
            property string pendingPassword: ""
            property bool showPassword: false

            property string mode: "available"   // available, saved, settings
            property var savedNetworks: []
            property bool savedLoading: false

            property bool showEditPrompt: false
            property string editingSsid: ""
            property string editingPassword: ""
            property bool showEditPassword: false

            // ---------- Process handlers (unchanged) ----------
            Process { id: wifiStatusProc; command: ["sh", "-c", "nmcli radio wifi | grep -q 'enabled' && echo 'enabled' || echo 'disabled'"]; stdout: StdioCollector { id: wifiStatusOut }
                onExited: {
                    var status = wifiStatusOut.text.trim()
                    wifiEnabled = (status === "enabled")
                    if (wifiEnabled) {
                        scanNetworksProc.running = true
                    } else {
                        networks = []
                        refresh()
                        devicesLoaded = true
                    }
                }
            }
            Process { id: knownSsidsProc; command: ["sh", "-c", "nmcli -t -f NAME,TYPE connection show | grep ':802-11-wireless' | cut -d: -f1"]; stdout: StdioCollector { id: knownSsidsOut }
                onExited: {
                    var lines = knownSsidsOut.text.trim().split("\n")
                    knownSsids = []
                    for (var i = 0; i < lines.length; i++) {
                        var ssid = lines[i].trim()
                        if (ssid) knownSsids.push(ssid)
                    }
                }
            }
            Process { id: scanNetworksProc; command: ["nmcli", "-t", "-f", "SSID,SIGNAL,SECURITY,IN-USE", "dev", "wifi", "list"]; stdout: StdioCollector { id: scanOut }
                onExited: {
                    var lines = scanOut.text.trim().split("\n")
                    networks = []
                    for (var i = 0; i < lines.length; i++) {
                        var l = lines[i].trim()
                        if (!l) continue
                        var parts = l.split(":")
                        if (parts.length >= 4) {
                            var ssid = parts[0]
                            var signal = parseInt(parts[1])
                            var security = parts[2]
                            var inUse = parts[3]
                            if (ssid === "" || ssid === "--") continue
                            networks.push({
                                ssid: ssid,
                                signal: signal,
                                security: security,
                                connected: (inUse === "*")
                            })
                            if (inUse === "*") activeConnection = ssid
                        }
                    }
                    ethernetStatusProc.running = true
                }
            }
            Process { id: ethernetStatusProc; command: ["sh", "-c", "nmcli -t -f TYPE,STATE dev | grep 'ethernet:connected' | wc -l"]; stdout: StdioCollector { id: ethernetOut }
                onExited: {
                    var count = parseInt(ethernetOut.text.trim())
                    ethernetConnected = (count > 0)
                    refresh()
                    devicesLoaded = true
                }
            }
            Process {
                id: connectProc
                property string ssid
                property string password
                onExited: (code) => {
                    if (code === 0) {
                        knownSsidsProc.running = true
                        refreshNetworks()
                    } else {
                        if (showPasswordPrompt) errorText.text = "Connection failed. Check password."
                    }
                }
            }
            Process {
                id: disconnectProc
                property string ssid
                onExited: (code) => { if (code === 0) refreshNetworks() }
            }
            Process {
                id: toggleWifiProc
                property string action
                stdout: StdioCollector { id: toggleOut }
                stderr: StdioCollector { id: toggleErr }
                onExited: (code) => {
                    if (code === 0) {
                        console.log("WiFi turned", action)
                        if (action === "on") {
                            rescan()
                        } else {
                            delayTimer.start()
                        }
                    } else {
                        console.error("Failed to toggle WiFi:", toggleErr.text)
                    }
                }
            }
            Timer { id: delayTimer; interval: 500; onTriggered: refreshNetworks() }
            Process {
                id: rescanProc
                command: ["nmcli", "dev", "wifi", "rescan"]
                stdout: StdioCollector { id: rescanOut }
                stderr: StdioCollector { id: rescanErr }
                onExited: (code) => {
                    if (code === 0) {
                        console.log("Rescan initiated successfully")
                        rescanDelayTimer.start()
                    } else {
                        console.error("Rescan failed:", rescanErr.text)
                        scanning = false
                    }
                }
            }
            Timer { id: rescanDelayTimer; interval: 1000; onTriggered: { scanning = false; refreshNetworks() } }
            Process { id: copyProc }  // command set dynamically
            Process {
                id: editProc
                property string ssid
                property string newPassword
                onExited: (code) => {
                    if (code === 0) {
                        loadSavedNetworks()
                    } else {
                        editError.text = "Failed to update password"
                    }
                }
            }
            Timer {
                id: refreshTimer
                interval: settings.scanInterval * 1000
                running: wifiEnabled && !scanning
                repeat: true
                onTriggered: refreshNetworks()
                onIntervalChanged: restart()
            }

            ListModel { id: model }
            ListModel { id: savedModel }

            function refreshNetworks() { wifiStatusProc.running = true }
            function refresh() {
                model.clear()
                var q = query.trim().toLowerCase()
                var sorted = networks.slice().sort((a, b) => {
                    if (a.connected && !b.connected) return -1
                    if (!a.connected && b.connected) return 1
                    return b.signal - a.signal
                })
                for (var i = 0; i < sorted.length; i++) {
                    var n = sorted[i]
                    var match = !q || n.ssid.toLowerCase().includes(q)
                    if (match) {
                        model.append({
                            ssid: n.ssid,
                            signal: n.signal,
                            security: n.security,
                            connected: n.connected,
                            isKnown: knownSsids.includes(n.ssid)
                        })
                    }
                }
                list.currentIndex = model.count > 0 ? 0 : -1
            }
            function toggleWifi() {
                var action = wifiEnabled ? "off" : "on"
                console.log("Toggling WiFi:", action)
                toggleWifiProc.action = action
                toggleWifiProc.command = ["nmcli", "radio", "wifi", action]
                toggleWifiProc.running = true
            }
            function rescan() {
                if (scanning) return
                console.log("Starting manual rescan")
                scanning = true
                rescanProc.running = true
            }
            function connectNetwork(ssid, security, isKnown) {
                if (security !== "" && security !== "Open" && !security.includes("--")) {
                    if (isKnown) {
                        connectProc.ssid = ssid
                        connectProc.password = ""
                        connectProc.command = ["nmcli", "dev", "wifi", "connect", ssid]
                        connectProc.running = true
                    } else {
                        connectingSsid = ssid
                        pendingPassword = ""
                        showPassword = false
                        showPasswordPrompt = true
                        errorText.text = ""
                        passwordField.focus = true
                    }
                } else {
                    connectProc.ssid = ssid
                    connectProc.password = ""
                    connectProc.command = ["nmcli", "dev", "wifi", "connect", ssid]
                    connectProc.running = true
                }
            }
            function connectWithPassword() {
                if (!pendingPassword) { errorText.text = "Password cannot be empty"; return }
                connectProc.ssid = connectingSsid
                connectProc.password = pendingPassword
                connectProc.command = ["nmcli", "dev", "wifi", "connect", connectingSsid, "password", pendingPassword]
                connectProc.running = true
                showPasswordPrompt = false
            }
            function disconnectNetwork(ssid) {
                disconnectProc.ssid = ssid
                disconnectProc.command = ["nmcli", "connection", "down", "id", ssid]
                disconnectProc.running = true
            }
            function forgetNetwork(ssid) {
                var forgetProc = Qt.createQmlObject(
                    'import Quickshell.Io; Process { command: ["nmcli", "connection", "delete", "id", "' + ssid.replace(/'/g, "'\\''") + '"] }',
                    win
                )
                forgetProc.onExited.connect(function() {
                    forgetProc.destroy()
                    knownSsidsProc.running = true
                    refreshNetworks()
                    if (mode === "saved") loadSavedNetworks()
                })
                forgetProc.running = true
            }
            function getSavedPassword(ssid, callback) {
                var proc = Qt.createQmlObject(
                    'import Quickshell.Io; Process { command: ["nmcli", "-s", "connection", "show", "' + ssid.replace(/'/g, "'\\''") + '"]; stdout: StdioCollector {} }',
                    win
                )
                proc.onExited.connect(function() {
                    var output = proc.stdout.text
                    var match = output.match(/802-11-wireless-security\.psk:\s*(.+)/)
                    var password = match ? match[1].trim() : ""
                    callback(password)
                    proc.destroy()
                })
                proc.running = true
            }
            function loadSavedNetworks() {
                savedLoading = true
                savedNetworks = []
                var remaining = knownSsids.length
                if (remaining === 0) {
                    savedLoading = false
                    filterSaved()
                    return
                }
                for (let i = 0; i < knownSsids.length; i++) {
                    let ssid = knownSsids[i]
                    getSavedPassword(ssid, function(pwd) {
                        savedNetworks.push({ ssid: ssid, password: pwd })
                        remaining--
                        if (remaining === 0) {
                            savedLoading = false
                            savedNetworks.sort((a,b) => a.ssid.localeCompare(b.ssid))
                            filterSaved()
                        }
                    })
                }
            }
            function editNetworkPassword(ssid, newPassword) {
                if (!newPassword) { editError.text = "Password cannot be empty"; return }
                editProc.ssid = ssid
                editProc.newPassword = newPassword
                editProc.command = ["nmcli", "connection", "modify", ssid, "802-11-wireless-security.psk", newPassword]
                editProc.running = true
                showEditPrompt = false
            }
            function filterSaved() {
                savedModel.clear()
                var q = query.trim().toLowerCase()
                for (var i = 0; i < savedNetworks.length; i++) {
                    var s = savedNetworks[i]
                    if (!q || s.ssid.toLowerCase().includes(q)) {
                        savedModel.append({ ssid: s.ssid, password: s.password })
                    }
                }
                savedList.currentIndex = savedModel.count > 0 ? 0 : -1
            }

            // ---------- New: Get active WiFi connection ID ----------
            function getActiveWifiConnection(callback) {
                var proc = Qt.createQmlObject(
                    'import Quickshell.Io; Process { command: ["nmcli", "-t", "-f", "NAME,TYPE,DEVICE", "connection", "show", "--active"]; stdout: StdioCollector {} }',
                    win
                )
                proc.onExited.connect(function() {
                    var lines = proc.stdout.text.trim().split("\n")
                    var activeConn = ""
                    for (var i = 0; i < lines.length; i++) {
                        var parts = lines[i].split(":")
                        if (parts.length >= 2 && parts[1] === "802-11-wireless" && parts[2] !== "") {
                            activeConn = parts[0]
                            break
                        }
                    }
                    callback(activeConn)
                    proc.destroy()
                })
                proc.running = true
            }

            // ---------- Apply WiFi settings to active connection ----------
            function applyRandomMac(enabled) {
                getActiveWifiConnection(function(conn) {
                    if (!conn) return
                    var value = enabled ? "random" : "permanent"
                    var proc = Qt.createQmlObject('import Quickshell.Io; Process { }', win)
                    proc.command = ["nmcli", "connection", "modify", conn, "802-11-wireless.cloned-mac-address", value]
                    proc.onExited.connect(function() { proc.destroy() })
                    proc.running = true
                })
            }

            function applyBandPref(band) {
                getActiveWifiConnection(function(conn) {
                    if (!conn) return
                    var proc = Qt.createQmlObject('import Quickshell.Io; Process { }', win)
                    if (band === "auto") {
                        proc.command = ["nmcli", "connection", "modify", conn, "802-11-wireless.band", ""]
                    } else {
                        proc.command = ["nmcli", "connection", "modify", conn, "802-11-wireless.band", band]
                    }
                    proc.onExited.connect(function() { proc.destroy() })
                    proc.running = true
                })
            }

            property bool exiting: false
            function exitAndQuit() { if (exiting) return; exiting = true; exitAnimation.start() }

            // ---------- Animated content ----------
            FocusScope {
                anchors.fill: parent
                focus: true

                Keys.onEscapePressed: exitAndQuit()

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

                    transform: Translate { id: slideTransform; x: -width * 1.2 }

                    NumberAnimation {
                        id: spawnAnimation
                        target: slideTransform; property: "x"
                        from: -contentRect.width * 1.2; to: 0
                        duration: 300; easing.type: Easing.OutCubic
                        running: true
                    }

                    NumberAnimation {
                        id: exitAnimation
                        target: slideTransform; property: "x"
                        from: 0; to: -contentRect.width * 1.2
                        duration: 150; easing.type: Easing.InCubic
                        onFinished: Qt.quit()
                    }

                    Component.onCompleted: {
                        knownSsidsProc.running = true
                        refreshNetworks()
                    }

                    MouseArea {
                        anchors.fill: parent
                        propagateComposedEvents: false
                        onPressed: mouse.accepted = true
                    }

                    ColumnLayout {
                        anchors.fill: parent
                        anchors.margins: 14
                        spacing: 10

                        // Header
                        RowLayout {
                            Layout.fillWidth: true; spacing: 8

                            Text { text: "󰤨"; font.pixelSize: 24; color: "#ffffff" }
                            Text {
                                Layout.fillWidth: true
                                text: {
                                    if (mode === "available") return "Network Manager"
                                    if (mode === "saved") return "Saved Networks"
                                    return "Settings"
                                }
                                color: "#ffffff"; font.pixelSize: 16; font.bold: true; elide: Text.ElideRight
                            }

                            Rectangle {
                                width: 40; height: 40; radius: 6
                                color: wifiMouse.containsMouse ? "#4a4a4a" : (wifiEnabled ? "#3a3a3a" : "#1a1a1a")
                                border.color: wifiMouse.containsMouse ? "#888888" : (wifiEnabled ? "#666666" : "#333333")
                                border.width: 1
                                MouseArea {
                                    id: wifiMouse
                                    anchors.fill: parent; hoverEnabled: true
                                    onClicked: toggleWifi()
                                }
                                Text {
                                    anchors.centerIn: parent
                                    text: wifiEnabled ? "󰤨" : "󰤮"
                                    font.pixelSize: 22
                                    color: wifiEnabled ? "#ffffff" : "#666666"
                                }
                            }

                            // Mode toggle button (cycles: available -> saved -> settings)
                            Rectangle {
                                width: 40; height: 40; radius: 6
                                color: modeMouse.containsMouse ? "#4a4a4a" : "#1a1a1a"
                                border.color: modeMouse.containsMouse ? "#888888" : "#333333"; border.width: 1
                                MouseArea {
                                    id: modeMouse; anchors.fill: parent; hoverEnabled: true
                                    onClicked: {
                                        if (mode === "available") {
                                            mode = "saved"
                                            loadSavedNetworks()
                                        } else if (mode === "saved") {
                                            mode = "settings"
                                            query = ""
                                            input.text = ""
                                        } else {
                                            mode = "available"
                                            query = ""
                                            input.text = ""
                                            refresh()
                                        }
                                    }
                                }
                                Text {
                                    anchors.centerIn: parent
                                    text: mode === "available" ? "󰌾" : (mode === "saved" ? "󰤨" : "")
                                    font.pixelSize: 20; color: "#888888"
                                }
                            }

                            Rectangle {
                                width: 40; height: 40; radius: 6
                                color: refreshMouse.containsMouse ? "#4a4a4a" : "#1a1a1a"
                                border.color: refreshMouse.containsMouse ? "#888888" : "#333333"; border.width: 1
                                visible: (wifiEnabled || mode === "saved") && mode !== "settings"
                                property bool isSpinning: (mode === "available" && scanning) || (mode === "saved" && savedLoading)
                                MouseArea {
                                    id: refreshMouse; anchors.fill: parent; hoverEnabled: true
                                    onClicked: {
                                        if (mode === "available") {
                                            rescan()
                                        } else {
                                            loadSavedNetworks()
                                        }
                                    }
                                }
                                Text {
                                    anchors.centerIn: parent
                                    text: ""
                                    font.pixelSize: 20
                                    color: "#888888"
                                    RotationAnimator on rotation {
                                        from: 0; to: 360; duration: 1000
                                        running: (mode === "available" && scanning) || (mode === "saved" && savedLoading)
                                        loops: Animation.Infinite
                                    }
                                }
                            }
                        }

                        // Search input
                        TextField {
                            id: input
                            Layout.fillWidth: true
                            placeholderText: mode === "available" ? "Search networks..." : "Search saved networks..."
                            font.pixelSize: 16; color: "#ffffff"; focus: true; padding: 10
                            enabled: (mode === "available" && wifiEnabled) || mode === "saved"
                            visible: (mode === "available" && wifiEnabled) || mode === "saved"
                            background: Rectangle {
                                radius: 6
                                color: enabled ? "#1a1a1a" : "#111111"
                                border.color: enabled ? "#444444" : "#333333"; border.width: 1
                            }
                            onTextChanged: {
                                win.query = text
                                if (mode === "available") refresh()
                                else filterSaved()
                            }
                            Keys.onEscapePressed: exitAndQuit()
                        }

                        // Main content: StackLayout
                        StackLayout {
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            currentIndex: mode === "available" ? 0 : (mode === "saved" ? 1 : 2)

                            // Available networks view
                            Item {
                                Item {
                                    anchors.fill: parent

                                    Rectangle {
                                        anchors.centerIn: parent
                                        width: 40; height: 40; radius: 20; color: "#2a2a2a"
                                        visible: !devicesLoaded
                                        z: 2
                                        Text {
                                            anchors.centerIn: parent
                                            text: ""
                                            font.pixelSize: 24
                                            color: "#888888"
                                            RotationAnimator on rotation {
                                                from: 0; to: 360; duration: 1000
                                                running: !devicesLoaded
                                                loops: Animation.Infinite
                                            }
                                        }
                                    }

                                    Text {
                                        anchors.centerIn: parent
                                        text: "No networks found"
                                        color: "#888888"
                                        font.pixelSize: 16
                                        visible: devicesLoaded && model.count === 0 && !scanning
                                        z: 2
                                    }

                                    ListView {
                                        id: list
                                        anchors.fill: parent
                                        clip: true
                                        model: model
                                        currentIndex: 0; spacing: 2
                                        visible: devicesLoaded && model.count > 0

                                        opacity: 0
                                        Behavior on opacity { NumberAnimation { duration: 200 } }
                                        onVisibleChanged: { if (visible) opacity = 1 }

                                        highlight: Rectangle { radius: 6; color: "#3a3a3a" }
                                        highlightMoveDuration: 100

                                        // Inline delegate for available networks
                                        delegate: Item {
                                            width: ListView.view.width; height: 70
                                            required property string ssid
                                            required property int signal
                                            required property string security
                                            required property bool connected
                                            required property bool isKnown

                                            Rectangle {
                                                anchors.fill: parent; color: "transparent"
                                                MouseArea {
                                                    anchors.fill: parent
                                                    onClicked: list.currentIndex = model.index
                                                    onDoubleClicked: {
                                                        if (connected) disconnectNetwork(ssid)
                                                        else connectNetwork(ssid, security, isKnown)
                                                    }
                                                }

                                                ColumnLayout {
                                                    anchors.fill: parent; anchors.margins: 8; spacing: 4
                                                    RowLayout {
                                                        Layout.fillWidth: true; spacing: 8
                                                        Text {
                                                            text: {
                                                                if (signal >= 80) return "󰤨"
                                                                if (signal >= 60) return "󰤥"
                                                                if (signal >= 40) return "󰤢"
                                                                if (signal >= 20) return "󰤟"
                                                                return "󰤯"
                                                            }
                                                            font.pixelSize: 24; color: connected ? "#ffffff" : "#888888"
                                                        }
                                                        Text {
                                                            Layout.fillWidth: true
                                                            text: ssid; color: "#ffffff"; font.pixelSize: 16
                                                            font.bold: connected; elide: Text.ElideRight
                                                        }
                                                        Rectangle {
                                                            visible: connected
                                                            color: "#2a2a2a"; radius: 4
                                                            implicitWidth: statusText.implicitWidth + 8; implicitHeight: statusText.implicitHeight + 4
                                                            Text {
                                                                id: statusText; anchors.centerIn: parent
                                                                text: "Connected"; color: "#ffffff"; font.pixelSize: 11; font.bold: true
                                                            }
                                                        }
                                                    }
                                                    RowLayout {
                                                        Layout.fillWidth: true; spacing: 6
                                                        RowLayout {
                                                            spacing: 4
                                                            Text { text: signal + "%"; color: "#888888"; font.pixelSize: 11 }
                                                            Text { text: "·"; color: "#888888"; font.pixelSize: 11 }
                                                            Text {
                                                                text: security === "" ? "Open" : security
                                                                color: "#888888"; font.pixelSize: 11; elide: Text.ElideRight
                                                            }
                                                            Text {
                                                                visible: security !== "" && security !== "Open"
                                                                text: "󰌾"; font.pixelSize: 11; color: "#888888"
                                                            }
                                                            Text {
                                                                visible: isKnown && !connected && security !== "" && security !== "Open"
                                                                text: "󰆼"; font.pixelSize: 11; color: "#888888"
                                                            }
                                                        }
                                                        Item { Layout.fillWidth: true }
                                                        RowLayout {
                                                            spacing: 4
                                                            Rectangle {
                                                                width: 28; height: 28; radius: 4
                                                                color: connectMouse.containsMouse ? "#4a4a4a" : "#2a2a2a"
                                                                border.color: connectMouse.containsMouse ? "#888888" : "#666666"; border.width: 1
                                                                MouseArea {
                                                                    id: connectMouse; anchors.fill: parent; hoverEnabled: true
                                                                    onClicked: {
                                                                        if (connected) disconnectNetwork(ssid)
                                                                        else connectNetwork(ssid, security, isKnown)
                                                                    }
                                                                }
                                                                Text {
                                                                    anchors.centerIn: parent
                                                                    text: connected ? "" : ""
                                                                    font.pixelSize: 16; color: "#ffffff"
                                                                }
                                                            }
                                                            Rectangle {
                                                                width: 28; height: 28; radius: 4
                                                                color: forgetMouse.containsMouse ? "#4a4a4a" : "#2a2a2a"
                                                                border.color: forgetMouse.containsMouse ? "#888888" : "#666666"; border.width: 1
                                                                visible: isKnown
                                                                MouseArea {
                                                                    id: forgetMouse; anchors.fill: parent; hoverEnabled: true
                                                                    onClicked: forgetNetwork(ssid)
                                                                }
                                                                Text {
                                                                    anchors.centerIn: parent
                                                                    text: "󰩺"; font.pixelSize: 16; color: "#ffffff"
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

                            // Saved networks view
                            Item {
                                Item {
                                    anchors.fill: parent

                                    Rectangle {
                                        anchors.centerIn: parent
                                        width: 40; height: 40; radius: 20; color: "#2a2a2a"
                                        visible: savedLoading
                                        z: 2
                                        Text {
                                            anchors.centerIn: parent
                                            text: ""
                                            font.pixelSize: 24
                                            color: "#888888"
                                            RotationAnimator on rotation {
                                                from: 0; to: 360; duration: 1000
                                                running: savedLoading
                                                loops: Animation.Infinite
                                            }
                                        }
                                    }

                                    Text {
                                        anchors.centerIn: parent
                                        text: "No saved networks"
                                        color: "#888888"
                                        font.pixelSize: 16
                                        visible: !savedLoading && savedModel.count === 0
                                        z: 2
                                    }

                                    ListView {
                                        id: savedList
                                        anchors.fill: parent
                                        clip: true
                                        model: savedModel
                                        currentIndex: 0; spacing: 2
                                        visible: !savedLoading && savedModel.count > 0

                                        opacity: 0
                                        Behavior on opacity { NumberAnimation { duration: 200 } }
                                        onVisibleChanged: { if (visible) opacity = 1 }

                                        highlight: Rectangle { radius: 6; color: "#3a3a3a" }
                                        highlightMoveDuration: 100

                                        // Inline delegate for saved networks
                                        delegate: Item {
                                            width: ListView.view.width; height: 70
                                            required property string ssid
                                            required property string password

                                            Rectangle {
                                                anchors.fill: parent; color: "transparent"
                                                MouseArea {
                                                    anchors.fill: parent
                                                    onClicked: savedList.currentIndex = model.index
                                                }

                                                ColumnLayout {
                                                    anchors.fill: parent; anchors.margins: 8; spacing: 4
                                                    RowLayout {
                                                        Layout.fillWidth: true; spacing: 8
                                                        Text { text: "󰆼"; font.pixelSize: 24; color: "#888888" }
                                                        Text {
                                                            Layout.fillWidth: true
                                                            text: ssid; color: "#ffffff"; font.pixelSize: 16; font.bold: true; elide: Text.ElideRight
                                                        }
                                                    }
                                                    RowLayout {
                                                        Layout.fillWidth: true; spacing: 6
                                                        Text {
                                                            text: password
                                                            color: "#cccccc"; font.pixelSize: 14; font.family: "monospace"
                                                            elide: Text.ElideRight; Layout.fillWidth: true
                                                        }
                                                        Rectangle {
                                                            width: 28; height: 28; radius: 4
                                                            color: copyMouse.containsMouse ? "#4a4a4a" : "#2a2a2a"
                                                            border.color: copyMouse.containsMouse ? "#888888" : "#666666"; border.width: 1
                                                            MouseArea {
                                                                id: copyMouse; anchors.fill: parent; hoverEnabled: true
                                                                onClicked: {
                                                                    var escaped = password.replace(/'/g, "'\\''")
                                                                    copyProc.command = ["sh", "-c", "echo -n '" + escaped + "' | wl-copy"]
                                                                    copyProc.running = true
                                                                }
                                                            }
                                                            Text {
                                                                anchors.centerIn: parent
                                                                text: "󰆏"; font.pixelSize: 16; color: "#ffffff"
                                                            }
                                                        }
                                                        Rectangle {
                                                            width: 28; height: 28; radius: 4
                                                            color: editMouse.containsMouse ? "#4a4a4a" : "#2a2a2a"
                                                            border.color: editMouse.containsMouse ? "#888888" : "#666666"; border.width: 1
                                                            MouseArea {
                                                                id: editMouse; anchors.fill: parent; hoverEnabled: true
                                                                onClicked: {
                                                                    editingSsid = ssid
                                                                    editingPassword = password
                                                                    showEditPassword = false
                                                                    showEditPrompt = true
                                                                    editField.focus = true
                                                                    editError.text = ""
                                                                }
                                                            }
                                                            Text {
                                                                anchors.centerIn: parent
                                                                text: "󰏓"; font.pixelSize: 16; color: "#ffffff"
                                                            }
                                                        }
                                                        Rectangle {
                                                            width: 28; height: 28; radius: 4
                                                            color: forgetSavedMouse.containsMouse ? "#4a4a4a" : "#2a2a2a"
                                                            border.color: forgetSavedMouse.containsMouse ? "#888888" : "#666666"; border.width: 1
                                                            MouseArea {
                                                                id: forgetSavedMouse; anchors.fill: parent; hoverEnabled: true
                                                                onClicked: forgetNetwork(ssid)
                                                            }
                                                            Text {
                                                                anchors.centerIn: parent
                                                                text: "󰩺"; font.pixelSize: 16; color: "#ffffff"
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }

                            // Settings view
                            Item {
                                ColumnLayout {
                                    anchors.fill: parent
                                    spacing: 15

                                    // Back button
                                    Rectangle {
                                        Layout.fillWidth: true
                                        height: 40
                                        radius: 6
                                        color: backMouse.containsMouse ? "#4a4a4a" : "#2a2a2a"
                                        border.color: backMouse.containsMouse ? "#888888" : "#444444"
                                        border.width: 1
                                        MouseArea {
                                            id: backMouse
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            onClicked: mode = "available"
                                        }
                                        RowLayout {
                                            anchors.centerIn: parent
                                            spacing: 8
                                            Text { text: "←"; font.pixelSize: 20; color: "#ffffff" }
                                            Text { text: "Back to Networks"; color: "#ffffff"; font.pixelSize: 14 }
                                        }
                                    }

                                    // Network section
                                    Text {
                                        text: "Network Settings"
                                        color: "#ffffff"
                                        font.pixelSize: 16
                                        font.bold: true
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: 10
                                        Text { text: "WiFi Power Save"; color: "#ffffff"; Layout.fillWidth: true }
                                        Switch {
                                            checked: settings.wifiPowerSave
                                            onCheckedChanged: {
                                                settings.wifiPowerSave = checked
                                                var proc = Qt.createQmlObject('import Quickshell.Io; Process { }', win)
                                                proc.command = ["nmcli", "connection", "modify", "Wi-Fi", "802-11-power-save", checked ? "on" : "off"]
                                                proc.onExited.connect(function() { proc.destroy() })
                                                proc.running = true
                                            }
                                        }
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: 10
                                        Text { text: "Auto‑scan interval (seconds)"; color: "#ffffff"; Layout.fillWidth: true }
                                        SpinBox {
                                            from: 5; to: 60; stepSize: 5
                                            value: settings.scanInterval
                                            onValueChanged: {
                                                settings.scanInterval = value
                                                refreshTimer.interval = value * 1000
                                                refreshTimer.restart()
                                            }
                                        }
                                    }

                                    Rectangle { Layout.fillWidth: true; height: 1; color: "#444444" }

                                    // Advanced WiFi settings
                                    Text {
                                        text: "Advanced WiFi"
                                        color: "#ffffff"
                                        font.pixelSize: 16
                                        font.bold: true
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: 10
                                        Text { text: "Random MAC Address"; color: "#ffffff"; Layout.fillWidth: true }
                                        Switch {
                                            checked: settings.randomMac
                                            onCheckedChanged: {
                                                settings.randomMac = checked
                                                applyRandomMac(checked)
                                            }
                                        }
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: 10
                                        Text { text: "Band Preference"; color: "#ffffff"; Layout.fillWidth: true }
                                        ComboBox {
                                            model: ["Auto", "2.4 GHz only", "5 GHz only"]
                                            currentIndex: settings.bandPref === "auto" ? 0 : (settings.bandPref === "bg" ? 1 : 2)
                                            onCurrentIndexChanged: {
                                                var newBand = ""
                                                if (currentIndex === 0) newBand = "auto"
                                                else if (currentIndex === 1) newBand = "bg"
                                                else newBand = "a"
                                                settings.bandPref = newBand
                                                applyBandPref(newBand)
                                            }
                                        }
                                    }

                                    Text {
                                        text: "Note: Changes apply to the active WiFi connection.\nReconnect if needed."
                                        color: "#888888"
                                        font.pixelSize: 10
                                        wrapMode: Text.WordWrap
                                        Layout.fillWidth: true
                                    }

                                    Item { Layout.fillHeight: true }
                                }
                            }
                        }

                        // Disabled state view
                        Item {
                            Layout.fillWidth: true; Layout.fillHeight: true
                            visible: mode === "available" && !wifiEnabled
                            ColumnLayout {
                                anchors.centerIn: parent; spacing: 20
                                Text { text: "󰤮"; font.pixelSize: 64; color: "#444444"; Layout.alignment: Qt.AlignHCenter }
                                Text { text: "WiFi is disabled"; color: "#888888"; font.pixelSize: 16; Layout.alignment: Qt.AlignHCenter }
                                Button {
                                    Layout.alignment: Qt.AlignHCenter
                                    text: "Enable WiFi"; onClicked: toggleWifi()
                                    background: Rectangle {
                                        color: enableMouse.containsMouse ? "#4a4a4a" : "#2a2a2a"
                                        border.color: enableMouse.containsMouse ? "#888888" : "#444444"; border.width: 1; radius: 6
                                    }
                                    contentItem: Text {
                                        text: "Enable WiFi"; color: "#ffffff"; font.pixelSize: 14
                                        horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                                    }
                                    MouseArea {
                                        id: enableMouse; anchors.fill: parent; hoverEnabled: true
                                        onClicked: parent.clicked(); cursorShape: Qt.PointingHandCursor
                                    }
                                }
                            }
                        }
                    }

                    // Password prompt overlay
                    Rectangle {
                        anchors.fill: parent
                        color: "#80000000"
                        visible: showPasswordPrompt
                        focus: true
                        Keys.onEscapePressed: showPasswordPrompt = false

                        MouseArea { anchors.fill: parent; onClicked: {} }

                        Rectangle {
                            width: parent.width - 40
                            height: 200
                            anchors.centerIn: parent
                            color: "#252525"
                            radius: 10
                            border.color: "#444444"
                            border.width: 1

                            ColumnLayout {
                                anchors.fill: parent
                                anchors.margins: 20
                                spacing: 15

                                Text {
                                    text: "Enter password for " + connectingSsid
                                    color: "#ffffff"
                                    font.pixelSize: 16
                                    font.bold: true
                                    elide: Text.ElideRight
                                }

                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: 5

                                    TextField {
                                        id: passwordField
                                        Layout.fillWidth: true
                                        placeholderText: "Password"
                                        echoMode: win.showPassword ? TextField.Normal : TextField.Password
                                        color: "#ffffff"
                                        font.pixelSize: 14
                                        padding: 10

                                        background: Rectangle {
                                            radius: 6
                                            color: "#1a1a1a"
                                            border.color: "#444444"
                                            border.width: 1
                                        }

                                        onTextChanged: pendingPassword = text
                                        onAccepted: connectWithPassword()
                                    }

                                    Rectangle {
                                        width: 30; height: 30; radius: 4
                                        color: showMouse2.containsMouse ? "#4a4a4a" : "#2a2a2a"
                                        border.color: showMouse2.containsMouse ? "#888888" : "#666666"
                                        border.width: 1
                                        MouseArea {
                                            id: showMouse2; anchors.fill: parent; hoverEnabled: true
                                            onClicked: win.showPassword = !win.showPassword
                                        }
                                        Text {
                                            anchors.centerIn: parent
                                            text: win.showPassword ? "󰰌" : "󰰩"
                                            font.pixelSize: 16; color: "#ffffff"
                                        }
                                    }
                                }

                                Text {
                                    id: errorText
                                    color: "#ff6b6b"
                                    font.pixelSize: 12
                                    visible: text !== ""
                                }

                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: 10

                                    Rectangle {
                                        Layout.fillWidth: true; height: 36; radius: 6
                                        color: cancelMouse.containsMouse ? "#4a4a4a" : "#2a2a2a"
                                        border.color: cancelMouse.containsMouse ? "#888888" : "#444444"
                                        border.width: 1
                                        MouseArea {
                                            id: cancelMouse; anchors.fill: parent; hoverEnabled: true
                                            onClicked: showPasswordPrompt = false
                                        }
                                        Text { anchors.centerIn: parent; text: "Cancel"; color: "#ffffff"; font.pixelSize: 14 }
                                    }

                                    Rectangle {
                                        Layout.fillWidth: true; height: 36; radius: 6
                                        color: connectPromptMouse.containsMouse ? "#4a4a4a" : "#2a2a2a"
                                        border.color: connectPromptMouse.containsMouse ? "#888888" : "#666666"
                                        border.width: 1
                                        MouseArea {
                                            id: connectPromptMouse; anchors.fill: parent; hoverEnabled: true
                                            onClicked: connectWithPassword()
                                        }
                                        Text { anchors.centerIn: parent; text: "Connect"; color: "#ffffff"; font.pixelSize: 14; font.bold: true }
                                    }
                                }
                            }
                        }
                    }

                    // Edit password prompt
                    Rectangle {
                        anchors.fill: parent
                        color: "#80000000"
                        visible: showEditPrompt
                        focus: true
                        Keys.onEscapePressed: showEditPrompt = false

                        MouseArea { anchors.fill: parent; onClicked: {} }

                        Rectangle {
                            width: parent.width - 40
                            height: 200
                            anchors.centerIn: parent
                            color: "#252525"
                            radius: 10
                            border.color: "#444444"
                            border.width: 1

                            ColumnLayout {
                                anchors.fill: parent
                                anchors.margins: 20
                                spacing: 15

                                Text {
                                    text: "Edit password for " + editingSsid
                                    color: "#ffffff"
                                    font.pixelSize: 16
                                    font.bold: true
                                    elide: Text.ElideRight
                                }

                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: 5

                                    TextField {
                                        id: editField
                                        Layout.fillWidth: true
                                        placeholderText: "New password"
                                        text: editingPassword
                                        echoMode: win.showEditPassword ? TextField.Normal : TextField.Password
                                        color: "#ffffff"
                                        font.pixelSize: 14
                                        padding: 10

                                        background: Rectangle {
                                            radius: 6
                                            color: "#1a1a1a"
                                            border.color: "#444444"
                                            border.width: 1
                                        }

                                        onTextChanged: editingPassword = text
                                        onAccepted: editNetworkPassword(editingSsid, editingPassword)
                                    }

                                    Rectangle {
                                        width: 30; height: 30; radius: 4
                                        color: showEditMouse.containsMouse ? "#4a4a4a" : "#2a2a2a"
                                        border.color: showEditMouse.containsMouse ? "#888888" : "#666666"
                                        border.width: 1
                                        MouseArea {
                                            id: showEditMouse; anchors.fill: parent; hoverEnabled: true
                                            onClicked: win.showEditPassword = !win.showEditPassword
                                        }
                                        Text {
                                            anchors.centerIn: parent
                                            text: win.showEditPassword ? "󰰌" : "󰰩"
                                            font.pixelSize: 16; color: "#ffffff"
                                        }
                                    }
                                }

                                Text {
                                    id: editError
                                    color: "#ff6b6b"
                                    font.pixelSize: 12
                                    visible: text !== ""
                                }

                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: 10

                                    Rectangle {
                                        Layout.fillWidth: true; height: 36; radius: 6
                                        color: cancelEditMouse.containsMouse ? "#4a4a4a" : "#2a2a2a"
                                        border.color: cancelEditMouse.containsMouse ? "#888888" : "#444444"
                                        border.width: 1
                                        MouseArea {
                                            id: cancelEditMouse; anchors.fill: parent; hoverEnabled: true
                                            onClicked: showEditPrompt = false
                                        }
                                        Text { anchors.centerIn: parent; text: "Cancel"; color: "#ffffff"; font.pixelSize: 14 }
                                    }

                                    Rectangle {
                                        Layout.fillWidth: true; height: 36; radius: 6
                                        color: saveEditMouse.containsMouse ? "#4a4a4a" : "#2a2a2a"
                                        border.color: saveEditMouse.containsMouse ? "#888888" : "#666666"
                                        border.width: 1
                                        MouseArea {
                                            id: saveEditMouse; anchors.fill: parent; hoverEnabled: true
                                            onClicked: editNetworkPassword(editingSsid, editingPassword)
                                        }
                                        Text { anchors.centerIn: parent; text: "Save"; color: "#ffffff"; font.pixelSize: 14; font.bold: true }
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