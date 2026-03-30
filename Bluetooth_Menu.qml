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

            // ---------- Mode ----------
            property string mode: "main"   // main, settings

            // ---------- Bluetooth state ----------
            property bool bluetoothEnabled: false
            property bool scanning: false
            property var devices: []
            property string query: ""
            property bool adapterPresent: true
            property bool devicesLoaded: false

            // ---------- Settings ----------
            property int scanDuration: 10           // seconds
            property int discoverableTimeout: 120   // seconds, 0 = always
            property string adapterName: ""

            // ---------- Process handlers ----------
            Process {
                id: btStatusProc
                command: ["sh", "-c", "bluetoothctl show | grep 'Powered:' | awk '{print $2}'"]
                stdout: StdioCollector { id: btStatusOut }
                onExited: {
                    var status = btStatusOut.text.trim()
                    bluetoothEnabled = (status === "yes" || status === "yes\n")
                    if (bluetoothEnabled) {
                        getAdapterInfo()       // fetch current settings
                        listDevicesProc.running = true
                    } else {
                        devices = []
                        refresh()
                        devicesLoaded = true
                    }
                }
            }

            // ---------- Get current adapter settings ----------
            function getAdapterInfo() {
                var proc = Qt.createQmlObject(
                    'import Quickshell.Io; Process { command: ["bluetoothctl", "show"]; stdout: StdioCollector {} }',
                    win
                )
                proc.onExited.connect(function() {
                    var output = proc.stdout.text
                    var aliasMatch = output.match(/Alias:\s+(.+)/)
                    if (aliasMatch) adapterName = aliasMatch[1].trim()

                    var discoverableTimeoutMatch = output.match(/DiscoverableTimeout:\s+(\d+)/)
                    if (discoverableTimeoutMatch) discoverableTimeout = parseInt(discoverableTimeoutMatch[1])

                    proc.destroy()
                })
                proc.running = true
            }

            Process {
                id: listDevicesProc
                command: ["sh", "-c", "bluetoothctl devices | while read -r line; do mac=$(echo $line | awk '{print $2}'); name=$(echo $line | cut -d' ' -f3-); echo \"$mac|$name\"; done"]
                stdout: StdioCollector { id: listDevicesOut }
                onExited: {
                    var lines = listDevicesOut.text.trim().split("\n")
                    devices = []

                    var deviceList = []
                    for (var i = 0; i < lines.length; i++) {
                        var l = lines[i].trim()
                        if (!l) continue

                        var parts = l.split("|")
                        if (parts.length >= 2) {
                            deviceList.push({
                                mac: parts[0].trim(),
                                name: parts.slice(1).join("|").trim(),
                                connected: false,
                                paired: false,
                                trusted: false
                            })
                        }
                    }

                    if (deviceList.length > 0) {
                        getDeviceInfo(deviceList, 0)
                    } else {
                        refresh()
                        devicesLoaded = true
                    }
                }
            }

            function getDeviceInfo(deviceList, index) {
                if (index >= deviceList.length) {
                    devices = deviceList
                    refresh()
                    devicesLoaded = true
                    return
                }

                var dev = deviceList[index]
                var mac = dev.mac

                var infoProc = Qt.createQmlObject(
                    'import Quickshell.Io; Process { command: ["sh", "-c", "bluetoothctl info ' + mac + ' | grep -E \'Connected:|Paired:|Trusted:\'"]; stdout: StdioCollector {} }',
                    win
                )

                infoProc.onExited.connect(function() {
                    var output = infoProc.stdout.text
                    dev.connected = output.includes("Connected: yes")
                    dev.paired = output.includes("Paired: yes")
                    dev.trusted = output.includes("Trusted: yes")

                    infoProc.destroy()
                    getDeviceInfo(deviceList, index + 1)
                })

                infoProc.running = true
            }

            Process {
                id: scanProc
                command: ["bluetoothctl", "scan", "on"]
                onExited: { scanning = false }
            }

            Process {
                id: connectProc
                property string deviceMac
                onExited: (code) => { if (code === 0) refreshDevices() }
            }

            Process {
                id: disconnectProc
                property string deviceMac
                onExited: (code) => { if (code === 0) refreshDevices() }
            }

            Process {
                id: pairProc
                property string deviceMac
                onExited: (code) => { if (code === 0) refreshDevices() }
            }

            Process {
                id: trustProc
                property string deviceMac
                onExited: (code) => { if (code === 0) refreshDevices() }
            }

            Process {
                id: toggleBtProc
                onExited: refreshDevices()
            }

            Process {
                id: removeProc
                property string deviceMac
                onExited: (code) => { if (code === 0) refreshDevices() }
            }

            // ---------- Settings processes ----------
            Process {
                id: setDiscoverableTimeoutProc
                property int timeout
                command: ["bluetoothctl", "discoverable-timeout", timeout.toString()]
            }

            Process {
                id: setAliasProc
                property string alias
                command: ["bluetoothctl", "set-alias", alias]
            }

            Timer {
                id: refreshTimer
                interval: 5000
                running: bluetoothEnabled && !scanning
                repeat: true
                onTriggered: refreshDevices()
            }

            Timer {
                id: scanTimer
                interval: scanDuration * 1000
                onTriggered: {
                    if (scanning) {
                        scanProc.running = false
                        scanning = false
                        refreshDevices()
                    }
                }
            }

            ListModel { id: model }

            function refreshDevices() { btStatusProc.running = true }

            function refresh() {
                model.clear()
                var q = query.trim().toLowerCase()
                var sorted = devices.slice().sort((a, b) => {
                    if (a.connected && !b.connected) return -1
                    if (!a.connected && b.connected) return 1
                    if (a.paired && !b.paired) return -1
                    if (!a.paired && b.paired) return 1
                    return a.name.localeCompare(b.name)
                })

                for (var i = 0; i < sorted.length; i++) {
                    var d = sorted[i]
                    var match = !q || d.name.toLowerCase().includes(q) || d.mac.includes(q)
                    if (match) {
                        model.append({
                            mac: d.mac,
                            name: d.name,
                            connected: d.connected,
                            paired: d.paired,
                            trusted: d.trusted
                        })
                    }
                }
                list.currentIndex = model.count > 0 ? 0 : -1
            }

            function toggleBluetooth() {
                var cmd = bluetoothEnabled ? "power off" : "power on"
                toggleBtProc.command = ["bluetoothctl", cmd]
                toggleBtProc.running = true
            }

            function toggleScan() {
                if (scanning) {
                    scanProc.running = false
                    scanning = false
                } else {
                    scanning = true
                    scanProc.running = true
                    scanTimer.restart()
                }
            }

            function connectDevice(mac) {
                connectProc.deviceMac = mac
                connectProc.command = ["bluetoothctl", "connect", mac]
                connectProc.running = true
            }

            function disconnectDevice(mac) {
                disconnectProc.deviceMac = mac
                disconnectProc.command = ["bluetoothctl", "disconnect", mac]
                disconnectProc.running = true
            }

            function pairDevice(mac) {
                pairProc.deviceMac = mac
                pairProc.command = ["bluetoothctl", "pair", mac]
                pairProc.running = true
            }

            function trustDevice(mac) {
                trustProc.deviceMac = mac
                trustProc.command = ["bluetoothctl", "trust", mac]
                trustProc.running = true
            }

            function removeDevice(mac) {
                removeProc.deviceMac = mac
                removeProc.command = ["bluetoothctl", "remove", mac]
                removeProc.running = true
            }

            // ---------- Settings functions ----------
            function applyDiscoverableTimeout() {
                setDiscoverableTimeoutProc.timeout = discoverableTimeout
                setDiscoverableTimeoutProc.running = true
            }

            function applyAdapterName() {
                if (adapterName) {
                    setAliasProc.alias = adapterName
                    setAliasProc.running = true
                }
            }

            property bool exiting: false
            function exitAndQuit() {
                if (exiting) return
                exiting = true
                exitAnimation.start()
            }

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

                Item {
                    anchors.fill: parent
                    clip: true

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

                        NumberAnimation {
                            id: spawnAnimation
                            target: slideTransform
                            property: "x"
                            from: -contentRect.width * 1.2
                            to: 0
                            duration: 300
                            easing.type: Easing.OutCubic
                            running: true
                        }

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
                            refreshDevices()
                        }

                        MouseArea {
                            anchors.fill: parent
                            propagateComposedEvents: false
                            onPressed: mouse.accepted = true
                        }

                        // StackLayout to switch between main and settings
                        StackLayout {
                            anchors.fill: parent
                            anchors.margins: 14
                            currentIndex: mode === "main" ? 0 : 1

                            // Main device list view
                            ColumnLayout {
                                spacing: 10

                                // Header
                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: 8

                                    Rectangle {
                                        width: 40; height: 40; radius: 6
                                        color: toggleMouse.containsMouse ? "#4a4a4a" : (bluetoothEnabled ? "#3a3a3a" : "#1a1a1a")
                                        border.color: toggleMouse.containsMouse ? "#888888" : (bluetoothEnabled ? "#666666" : "#333333")
                                        border.width: 1
                                        MouseArea {
                                            id: toggleMouse
                                            anchors.fill: parent; hoverEnabled: true
                                            onClicked: toggleBluetooth()
                                        }
                                        Text {
                                            anchors.centerIn: parent
                                            text: "󰂯"
                                            font.pixelSize: 22
                                            color: bluetoothEnabled ? "#ffffff" : "#666666"
                                        }
                                    }

                                    Text {
                                        Layout.fillWidth: true
                                        text: {
                                            if (!adapterPresent) return "No Bluetooth adapter"
                                            if (!bluetoothEnabled) return "Bluetooth disabled"
                                            if (scanning) return "Scanning..."
                                            return "Bluetooth enabled"
                                        }
                                        color: (!adapterPresent || !bluetoothEnabled) ? "#888888" : "#ffffff"
                                        font.pixelSize: 14; font.bold: true; elide: Text.ElideRight
                                    }

                                    Rectangle {
                                        width: 40; height: 40; radius: 6
                                        color: scanMouse.containsMouse ? "#4a4a4a" : (scanning ? "#3a3a3a" : "#1a1a1a")
                                        border.color: scanMouse.containsMouse ? "#888888" : (scanning ? "#666666" : "#333333")
                                        border.width: 1
                                        visible: bluetoothEnabled
                                        MouseArea {
                                            id: scanMouse
                                            anchors.fill: parent; hoverEnabled: true
                                            onClicked: toggleScan()
                                        }
                                        Text {
                                            anchors.centerIn: parent
                                            text: scanning ? "" : "󰑩"
                                            font.pixelSize: 20
                                            color: scanning ? "#ffffff" : "#888888"
                                            RotationAnimator on rotation {
                                                from: 0; to: 360; duration: 1000
                                                running: scanning
                                                loops: Animation.Infinite
                                            }
                                        }
                                    }

                                    // Settings button
                                    Rectangle {
                                        width: 40; height: 40; radius: 6
                                        color: settingsMouse.containsMouse ? "#4a4a4a" : "#1a1a1a"
                                        border.color: settingsMouse.containsMouse ? "#888888" : "#333333"
                                        border.width: 1
                                        MouseArea {
                                            id: settingsMouse
                                            anchors.fill: parent; hoverEnabled: true
                                            onClicked: mode = "settings"
                                        }
                                        Text {
                                            anchors.centerIn: parent
                                            text: ""      // Font Awesome cog
                                            font.pixelSize: 20
                                            color: "#888888"
                                        }
                                    }
                                }

                                // Search input
                                TextField {
                                    id: input
                                    Layout.fillWidth: true
                                    placeholderText: "Search devices..."
                                    font.pixelSize: 16; color: "#ffffff"; focus: true; padding: 10
                                    enabled: bluetoothEnabled
                                    background: Rectangle {
                                        radius: 6
                                        color: enabled ? "#1a1a1a" : "#111111"
                                        border.color: enabled ? "#444444" : "#333333"
                                        border.width: 1
                                    }
                                    onTextChanged: { win.query = text; refresh() }
                                    Keys.onEscapePressed: exitAndQuit()
                                }

                                // Device list area
                                Item {
                                    Layout.fillWidth: true
                                    Layout.fillHeight: true
                                    visible: bluetoothEnabled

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
                                        text: "No devices found"
                                        color: "#888888"
                                        font.pixelSize: 16
                                        visible: devicesLoaded && model.count === 0 && !scanning
                                        z: 2
                                    }

                                    Text {
                                        anchors.centerIn: parent
                                        text: "Scanning for devices..."
                                        color: "#888888"
                                        font.pixelSize: 16
                                        visible: scanning && model.count === 0
                                        z: 2
                                    }

                                    ListView {
                                        id: list
                                        anchors.fill: parent
                                        clip: true
                                        model: model
                                        currentIndex: 0
                                        spacing: 2
                                        visible: devicesLoaded && model.count > 0

                                        opacity: 0
                                        Behavior on opacity { NumberAnimation { duration: 200 } }
                                        onVisibleChanged: { if (visible) opacity = 1 }

                                        highlight: Rectangle { radius: 6; color: "#3a3a3a" }
                                        highlightMoveDuration: 100

                                        delegate: Item {
                                            width: ListView.view.width; height: 70
                                            required property string mac
                                            required property string name
                                            required property bool connected
                                            required property bool paired
                                            required property bool trusted

                                            Rectangle {
                                                anchors.fill: parent
                                                color: rowMouse.containsMouse ? "#3a3a3a" : "transparent"
                                                radius: 6
                                            }

                                            MouseArea {
                                                id: rowMouse
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                onClicked: list.currentIndex = model.index
                                                onDoubleClicked: {
                                                    if (connected) disconnectDevice(mac)
                                                    else connectDevice(mac)
                                                }
                                            }

                                            ColumnLayout {
                                                anchors.fill: parent; anchors.margins: 8; spacing: 4

                                                RowLayout {
                                                    Layout.fillWidth: true; spacing: 8
                                                    Text {
                                                        text: connected ? "󰂱" : "󰂲"
                                                        font.pixelSize: 24
                                                        color: connected ? "#ffffff" : "#888888"
                                                    }
                                                    Text {
                                                        Layout.fillWidth: true
                                                        text: name
                                                        color: "#ffffff"
                                                        font.pixelSize: 16
                                                        font.bold: connected
                                                        elide: Text.ElideRight
                                                    }
                                                    Rectangle {
                                                        visible: connected
                                                        color: "#2a2a2a"; radius: 4
                                                        implicitWidth: statusText.implicitWidth + 8
                                                        implicitHeight: statusText.implicitHeight + 4
                                                        Text {
                                                            id: statusText; anchors.centerIn: parent
                                                            text: "Connected"; color: "#ffffff"; font.pixelSize: 11; font.bold: true
                                                        }
                                                    }
                                                }

                                                RowLayout {
                                                    Layout.fillWidth: true; spacing: 6

                                                    Text {
                                                        text: mac
                                                        color: "#888888"; font.pixelSize: 11; font.family: "monospace"
                                                    }

                                                    Rectangle {
                                                        visible: paired
                                                        color: "#1a1a1a"; radius: 3
                                                        implicitWidth: pairedText.implicitWidth + 6
                                                        implicitHeight: pairedText.implicitHeight + 4
                                                        Text {
                                                            id: pairedText; anchors.centerIn: parent
                                                            text: "Paired"; color: "#cccccc"; font.pixelSize: 10
                                                        }
                                                    }

                                                    Rectangle {
                                                        visible: trusted
                                                        color: "#1a1a1a"; radius: 3
                                                        implicitWidth: trustedText.implicitWidth + 6
                                                        implicitHeight: trustedText.implicitHeight + 4
                                                        Text {
                                                            id: trustedText; anchors.centerIn: parent
                                                            text: "Trusted"; color: "#cccccc"; font.pixelSize: 10
                                                        }
                                                    }

                                                    Item { Layout.fillWidth: true }

                                                    RowLayout {
                                                        spacing: 4

                                                        Rectangle {
                                                            width: 28; height: 28; radius: 4
                                                            color: connectMouse.containsMouse ? "#4a4a4a" : "#2a2a2a"
                                                            border.color: connectMouse.containsMouse ? "#888888" : "#666666"
                                                            border.width: 1
                                                            MouseArea {
                                                                id: connectMouse; anchors.fill: parent; hoverEnabled: true
                                                                onClicked: {
                                                                    if (connected) disconnectDevice(mac)
                                                                    else connectDevice(mac)
                                                                }
                                                            }
                                                            Text {
                                                                anchors.centerIn: parent
                                                                text: connected ? "󰂲" : "󰂱"
                                                                font.pixelSize: 16; color: "#ffffff"
                                                            }
                                                        }

                                                        Rectangle {
                                                            width: 28; height: 28; radius: 4
                                                            color: pairMouse.containsMouse ? "#4a4a4a" : "#2a2a2a"
                                                            border.color: pairMouse.containsMouse ? "#888888" : (paired ? "#444444" : "#666666")
                                                            border.width: 1
                                                            visible: !paired
                                                            MouseArea {
                                                                id: pairMouse; anchors.fill: parent; hoverEnabled: true
                                                                onClicked: pairDevice(mac)
                                                            }
                                                            Text {
                                                                anchors.centerIn: parent
                                                                text: "󰐻"; font.pixelSize: 16; color: "#ffffff"
                                                            }
                                                        }

                                                        Rectangle {
                                                            width: 28; height: 28; radius: 4
                                                            color: trustMouse.containsMouse ? "#4a4a4a" : "#2a2a2a"
                                                            border.color: trustMouse.containsMouse ? "#888888" : (trusted ? "#444444" : "#666666")
                                                            border.width: 1
                                                            visible: !trusted && paired
                                                            MouseArea {
                                                                id: trustMouse; anchors.fill: parent; hoverEnabled: true
                                                                onClicked: trustDevice(mac)
                                                            }
                                                            Text {
                                                                anchors.centerIn: parent
                                                                text: "󰌋"; font.pixelSize: 16; color: "#ffffff"
                                                            }
                                                        }

                                                        Rectangle {
                                                            width: 28; height: 28; radius: 4
                                                            color: removeMouse.containsMouse ? "#4a4a4a" : "#2a2a2a"
                                                            border.color: removeMouse.containsMouse ? "#888888" : "#666666"
                                                            border.width: 1
                                                            MouseArea {
                                                                id: removeMouse; anchors.fill: parent; hoverEnabled: true
                                                                onClicked: removeDevice(mac)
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

                                // Disabled state view
                                Item {
                                    Layout.fillWidth: true; Layout.fillHeight: true
                                    visible: !bluetoothEnabled
                                    ColumnLayout {
                                        anchors.centerIn: parent; spacing: 20
                                        Text {
                                            Layout.alignment: Qt.AlignHCenter
                                            text: "󰂲"; font.pixelSize: 64; color: "#444444"
                                        }
                                        Text {
                                            Layout.alignment: Qt.AlignHCenter
                                            text: "Bluetooth is disabled"; color: "#888888"; font.pixelSize: 16
                                        }
                                        Button {
                                            Layout.alignment: Qt.AlignHCenter
                                            text: "Enable Bluetooth"; onClicked: toggleBluetooth()
                                            background: Rectangle {
                                                color: enableMouse.containsMouse ? "#4a4a4a" : "#2a2a2a"
                                                border.color: enableMouse.containsMouse ? "#888888" : "#444444"
                                                border.width: 1; radius: 6
                                            }
                                            contentItem: Text {
                                                text: "Enable Bluetooth"; color: "#ffffff"; font.pixelSize: 14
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

                            // Settings page
                            ColumnLayout {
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
                                        onClicked: mode = "main"
                                    }
                                    RowLayout {
                                        anchors.centerIn: parent
                                        spacing: 8
                                        Text { text: "←"; font.pixelSize: 20; color: "#ffffff" }
                                        Text { text: "Back to Devices"; color: "#ffffff"; font.pixelSize: 14 }
                                    }
                                }

                                Text {
                                    text: "Bluetooth Settings"
                                    color: "#ffffff"
                                    font.pixelSize: 16
                                    font.bold: true
                                }

                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: 10
                                    Text { text: "Scan duration (seconds)"; color: "#ffffff"; Layout.fillWidth: true }
                                    SpinBox {
                                        from: 5; to: 60; stepSize: 5
                                        value: scanDuration
                                        onValueChanged: {
                                            scanDuration = value
                                            scanTimer.interval = value * 1000
                                            // No need to apply to system; it's just a UI timer
                                        }
                                    }
                                }

                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: 10
                                    Text { text: "Discoverable timeout (seconds, 0 = always)"; color: "#ffffff"; Layout.fillWidth: true }
                                    SpinBox {
                                        from: 0; to: 600; stepSize: 30
                                        value: discoverableTimeout
                                        onValueChanged: {
                                            discoverableTimeout = value
                                            applyDiscoverableTimeout()
                                        }
                                    }
                                }

                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: 10
                                    Text { text: "Adapter name"; color: "#ffffff"; Layout.fillWidth: true }
                                    TextField {
                                        Layout.fillWidth: true
                                        text: adapterName
                                        placeholderText: "Enter device name"
                                        color: "#ffffff"
                                        onTextChanged: {
                                            adapterName = text
                                            applyAdapterName()
                                        }
                                        background: Rectangle {
                                            radius: 6
                                            color: "#1a1a1a"
                                            border.color: "#444444"
                                            border.width: 1
                                        }
                                    }
                                }

                                Text {
                                    text: "Note: Changes to discoverable timeout and name\napply immediately and are saved permanently."
                                    color: "#888888"
                                    font.pixelSize: 10
                                    wrapMode: Text.WordWrap
                                    Layout.fillWidth: true
                                }

                                Item { Layout.fillHeight: true }
                            }
                        }
                    }
                }
            }
        }
    }
}