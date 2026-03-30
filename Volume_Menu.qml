import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import Quickshell.Wayland

Scope {
    id: volumeScope

    Variants {
        id: volumeVariants
        model: Quickshell.screens

        PanelWindow {
            id: volumeMenu
            required property var modelData
            screen: modelData
            visible: true

            WlrLayershell.namespace: "quickshell:volume"
            WlrLayershell.layer: WlrLayer.Overlay
            WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive

            color: "transparent"
            implicitWidth: modelData.width
            implicitHeight: modelData.height

            // ---------- Mode: main or settings ----------
            property string mode: "main"   // main, settings

            // ---------- Volume state ----------
            property string defaultSink: ""
            property int volumePercent: 0
            property bool isMuted: false
            property bool sliderUpdating: false
            property bool updatingSinks: false
            property bool updatingApps: false
            property bool overAmplify: false          // toggle for >100%
            readonly property int maxVolume: overAmplify ? 150 : 100

            // ---------- Settings ----------
            property int volumeStep: 1                // step size for master slider

            // ---------- Sink model for output devices ----------
            ListModel { id: sinkModel }

            // ---------- Model for active audio streams (apps) ----------
            ListModel { id: appStreamModel }

            // ---------- Helper: get default sink name ----------
            function getDefaultSink(callback) {
                var proc = Qt.createQmlObject(
                    'import Quickshell.Io; Process { command: ["sh", "-c", "pactl info | grep \'Default Sink\' | awk \'{print $3}\'"]; stdout: StdioCollector {} }',
                    volumeMenu
                )
                proc.onExited.connect(function() {
                    var sink = proc.stdout.text.trim()
                    callback(sink)
                    proc.destroy()
                })
                proc.running = true
            }

            // ---------- Get sink list using pactl JSON ----------
            function getSinkList(callback) {
                var proc = Qt.createQmlObject(
                    'import Quickshell.Io; Process { command: ["pactl", "--format=json", "list", "sinks"]; stdout: StdioCollector {} }',
                    volumeMenu
                )
                proc.onExited.connect(function() {
                    var output = proc.stdout.text
                    try {
                        var json = JSON.parse(output)
                        var sinks = []
                        for (var i = 0; i < json.length; i++) {
                            var sink = json[i]
                            var name = sink.name
                            var description = sink.description || sink.name
                            sinks.push({ name: name, description: description })
                        }
                        callback(sinks)
                    } catch (e) {
                        console.warn("Failed to parse pactl JSON for sinks:", e)
                        callback([])
                    }
                    proc.destroy()
                })
                proc.running = true
            }

            // ---------- Update sink model and select current ----------
            function refreshSinkList() {
                getSinkList(function(sinks) {
                    updatingSinks = true
                    sinkModel.clear()
                    for (var i = 0; i < sinks.length; i++) {
                        sinkModel.append({ sinkName: sinks[i].name, sinkDesc: sinks[i].description })
                    }
                    for (var j = 0; j < sinkModel.count; j++) {
                        if (sinkModel.get(j).sinkName === defaultSink) {
                            sinkCombo.currentIndex = j
                            break
                        }
                    }
                    updatingSinks = false
                })
            }

            // ---------- Set default sink ----------
            function setDefaultSink(sinkName) {
                if (!sinkName || sinkName === defaultSink) return
                var proc = Qt.createQmlObject('import Quickshell.Io; Process { }', volumeMenu)
                proc.command = ["pactl", "set-default-sink", sinkName]
                proc.onExited.connect(function() {
                    proc.destroy()
                    defaultSink = sinkName
                    updateVolumeInfo()
                })
                proc.running = true
            }

            // ---------- Get current volume and mute for the default sink ----------
            function updateVolumeInfo() {
                if (!defaultSink) return

                var proc = Qt.createQmlObject(
                    'import Quickshell.Io; Process { command: ["sh", "-c", "pactl list sinks | grep -A 15 \'Name: ' + defaultSink + '\' | grep -E \'Volume:|Mute:\'"]; stdout: StdioCollector {} }',
                    volumeMenu
                )
                proc.onExited.connect(function() {
                    var output = proc.stdout.text
                    var volumeMatch = output.match(/Volume:.*?(\d+)%/);
                    var muteMatch = output.match(/Mute:\s*(yes|no)/);
                    if (volumeMatch) volumePercent = parseInt(volumeMatch[1])
                    if (muteMatch) isMuted = (muteMatch[1] === "yes")
                    sliderUpdating = true
                    slider.value = volumePercent
                    sliderUpdating = false
                    proc.destroy()
                })
                proc.running = true
            }

            // ---------- Set volume for default sink ----------
            function setVolume(vol) {
                if (!defaultSink) return
                var intVol = Math.round(vol)
                if (!overAmplify && intVol > 100) intVol = 100
                var proc = Qt.createQmlObject('import Quickshell.Io; Process { }', volumeMenu)
                proc.command = ["pactl", "set-sink-volume", defaultSink, intVol + "%"]
                proc.onExited.connect(function() { proc.destroy() })
                proc.running = true

                if (isMuted) toggleMute()
                volumePercent = intVol
                sliderUpdating = true
                slider.value = intVol
                sliderUpdating = false
            }

            // ---------- Toggle mute for default sink ----------
            function toggleMute() {
                if (!defaultSink) return

                var proc = Qt.createQmlObject('import Quickshell.Io; Process { }', volumeMenu)
                proc.command = ["pactl", "set-sink-mute", defaultSink, "toggle"]
                proc.onExited.connect(function() { proc.destroy() })
                proc.running = true

                isMuted = !isMuted
                if (!isMuted) {
                    updateVolumeInfo()
                }
            }

            // ---------- Toggle over‑amplification ----------
            function toggleOverAmplify() {
                overAmplify = !overAmplify
                if (!overAmplify && volumePercent > 100) {
                    setVolume(100)
                }
                slider.to = maxVolume
                if (volumePercent > maxVolume) {
                    setVolume(maxVolume)
                }
            }

            // ---------- Get active sink inputs (apps) ----------
            function refreshAppStreams() {
                var savedY = appListView.contentY
                var proc = Qt.createQmlObject(
                    'import Quickshell.Io; Process { command: ["pactl", "--format=json", "list", "sink-inputs"]; stdout: StdioCollector {} }',
                    volumeMenu
                )
                proc.onExited.connect(function() {
                    var output = proc.stdout.text
                    try {
                        var json = JSON.parse(output)
                        var streams = []
                        for (var i = 0; i < json.length; i++) {
                            var si = json[i]
                            var props = si.properties || {}
                            var name = props["application.name"] || props["media.name"] || "Unknown"
                            var vol = 0
                            if (si.volume && si.volume.values && si.volume.values.length > 0) {
                                vol = Math.round(si.volume.values[0])
                            }
                            var mute = si.mute || false
                            streams.push({
                                index: si.index,
                                name: name,
                                volume: vol,
                                muted: mute
                            })
                        }
                        streams.sort(function(a,b) { return a.name.localeCompare(b.name); })
                        updatingApps = true
                        appStreamModel.clear()
                        for (var j = 0; j < streams.length; j++) {
                            appStreamModel.append(streams[j])
                        }
                        Qt.callLater(function() {
                            appListView.contentY = savedY
                        })
                        updatingApps = false
                    } catch (e) {
                        console.warn("Failed to parse pactl JSON for sink inputs:", e)
                    }
                    proc.destroy()
                })
                proc.running = true
            }

            // ---------- Set volume for a specific sink input ----------
            function setAppVolume(index, vol) {
                if (index === undefined) return
                var intVol = Math.round(vol)
                var proc = Qt.createQmlObject('import Quickshell.Io; Process { }', volumeMenu)
                proc.command = ["pactl", "set-sink-input-volume", index.toString(), intVol + "%"]
                proc.onExited.connect(function() { proc.destroy() })
                proc.running = true
                for (var i = 0; i < appStreamModel.count; i++) {
                    if (appStreamModel.get(i).index === index) {
                        appStreamModel.setProperty(i, "volume", intVol)
                        break
                    }
                }
            }

            // ---------- Toggle mute for a specific sink input ----------
            function toggleAppMute(index) {
                if (index === undefined) return
                var proc = Qt.createQmlObject('import Quickshell.Io; Process { }', volumeMenu)
                proc.command = ["pactl", "set-sink-input-mute", index.toString(), "toggle"]
                proc.onExited.connect(function() { proc.destroy() })
                proc.running = true
                for (var i = 0; i < appStreamModel.count; i++) {
                    if (appStreamModel.get(i).index === index) {
                        appStreamModel.setProperty(i, "muted", !appStreamModel.get(i).muted)
                        break
                    }
                }
            }

            // ---------- Initial load ----------
            Component.onCompleted: {
                getDefaultSink(function(sink) {
                    defaultSink = sink
                    updateVolumeInfo()
                    refreshSinkList()
                    refreshAppStreams()
                })
            }

            // ---------- Timers ----------
            Timer {
                id: masterSyncTimer
                interval: 2000
                running: true
                repeat: true
                onTriggered: { if (defaultSink) updateVolumeInfo() }
            }
            Timer {
                id: sinkRefreshTimer
                interval: 5000
                running: true
                repeat: true
                onTriggered: refreshSinkList()
            }
            Timer {
                id: appRefreshTimer
                interval: 2000
                running: true
                repeat: true
                onTriggered: refreshAppStreams()
            }

            // ---------- Exit handling ----------
            property bool exiting: false
            function exitAndQuit() {
                if (exiting) return
                exiting = true

                masterSyncTimer.running = false
                sinkRefreshTimer.running = false
                appRefreshTimer.running = false

                exitAnimation.start()
            }

            FocusScope {
                anchors.fill: parent
                focus: true

                Keys.onEscapePressed: exitAndQuit()

                MouseArea {
                    anchors.fill: parent
                    onClicked: exitAndQuit()
                }

                Rectangle {
                    id: panel
                    width: 500
                    height: 450
                    anchors {
                        top: parent.top
                        left: parent.left
                        topMargin: 17.5
                        leftMargin: 0
                    }

                    color: "#151515"
                    border.color: "#dcdcdc"
                    border.width: 1
                    radius: 10

                    transform: Translate { id: slideTransform; x: -width * 1.2 }

                    NumberAnimation {
                        id: spawnAnimation
                        target: slideTransform
                        property: "x"
                        from: -panel.width * 1.2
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
                        to: -panel.width * 1.2
                        duration: 150
                        easing.type: Easing.InCubic
                        onFinished: { Qt.quit() }
                    }

                    MouseArea {
                        anchors.fill: parent
                        propagateComposedEvents: false
                        onPressed: (mouse) => mouse.accepted = true
                    }

                    // StackLayout to switch between main and settings
                    StackLayout {
                        anchors.fill: parent
                        anchors.margins: 14
                        currentIndex: mode === "main" ? 0 : 1

                        // Main volume controls
                        ColumnLayout {
                            spacing: 12

                            // Master volume row
                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 10

                                Text {
                                    text: isMuted ? "󰖁" : (volumePercent > 100 ? "🔊+" : (volumePercent > 50 ? "󰕾" : (volumePercent > 0 ? "󰖀" : "󰖁")))
                                    font.pixelSize: 32
                                    color: "#ffffff"
                                }

                                Text {
                                    Layout.fillWidth: true
                                    text: volumePercent + "%"
                                    color: "#ffffff"
                                    font.pixelSize: 20
                                    font.bold: true
                                }

                                // Mute button
                                Rectangle {
                                    width: 40; height: 40; radius: 6
                                    color: muteMouse.containsMouse ? "#4a4a4a" : "#2a2a2a"
                                    border.color: muteMouse.containsMouse ? "#888888" : "#666666"
                                    border.width: 1
                                    MouseArea {
                                        id: muteMouse
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        onClicked: toggleMute()
                                    }
                                    Text {
                                        anchors.centerIn: parent
                                        text: isMuted ? "󰖁" : "󰖀"
                                        font.pixelSize: 22
                                        color: "#ffffff"
                                    }
                                }

                                // Settings button (opens settings page)
                                Rectangle {
                                    width: 40; height: 40; radius: 6
                                    color: settingsMouse.containsMouse ? "#4a4a4a" : "#1a1a1a"
                                    border.color: settingsMouse.containsMouse ? "#888888" : "#333333"
                                    border.width: 1
                                    MouseArea {
                                        id: settingsMouse
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        onClicked: mode = "settings"
                                    }
                                    Text {
                                        anchors.centerIn: parent
                                        text: ""                     // Font Awesome cog
                                        font.pixelSize: 20
                                        color: "#888888"
                                    }
                                }
                            }

                            // Master volume slider
                            Slider {
                                id: slider
                                Layout.fillWidth: true
                                from: 0
                                to: maxVolume
                                value: volumePercent
                                stepSize: volumeStep
                                live: true
                                onValueChanged: {
                                    if (sliderUpdating) return
                                    if (value !== volumePercent) {
                                        setVolume(value)
                                    }
                                }
                                background: Rectangle {
                                    x: slider.leftPadding
                                    y: slider.topPadding + slider.availableHeight / 2 - height / 2
                                    implicitWidth: 200; implicitHeight: 4
                                    width: slider.availableWidth; height: implicitHeight
                                    radius: 2; color: "#444444"
                                    Rectangle {
                                        width: slider.visualPosition * parent.width
                                        height: parent.height; color: "#ffffff"; radius: 2
                                    }
                                }
                                handle: Rectangle {
                                    x: slider.leftPadding + slider.visualPosition * (slider.availableWidth - width)
                                    y: slider.topPadding + slider.availableHeight / 2 - height / 2
                                    width: 16; height: 16; radius: 8
                                    color: slider.pressed ? "#ffffff" : "#cccccc"
                                    border.color: "#888888"; border.width: 1
                                }
                            }

                            // Output device selector
                            RowLayout {
                                Layout.fillWidth: true; spacing: 10
                                Text { text: "󰓃"; font.pixelSize: 18; color: "#ffffff" }
                                ComboBox {
                                    id: sinkCombo
                                    Layout.fillWidth: true
                                    model: sinkModel
                                    textRole: "sinkDesc"
                                    currentIndex: -1
                                    onCurrentIndexChanged: {
                                        if (updatingSinks) return
                                        if (currentIndex >= 0 && sinkModel.get(currentIndex).sinkName !== defaultSink) {
                                            setDefaultSink(sinkModel.get(currentIndex).sinkName)
                                        }
                                    }
                                    background: Rectangle { color: "#2a2a2a"; border.color: "#666666"; border.width: 1; radius: 4 }
                                    contentItem: Text { text: sinkCombo.displayText; color: "#ffffff"; verticalAlignment: Text.AlignVCenter; leftPadding: 8 }
                                    delegate: ItemDelegate {
                                        width: sinkCombo.width
                                        contentItem: Text { text: model.sinkDesc; color: "#ffffff"; elide: Text.ElideRight }
                                        highlighted: sinkCombo.highlightedIndex === index
                                    }
                                    indicator: Canvas {
                                        width: 12; height: 8
                                        contextType: "2d"
                                        onPaint: {
                                            context.reset()
                                            context.moveTo(0, 0)
                                            context.lineTo(width, 0)
                                            context.lineTo(width / 2, height)
                                            context.fillStyle = "#ffffff"
                                            context.fill()
                                        }
                                    }
                                }
                            }

                            Rectangle { Layout.fillWidth: true; height: 1; color: "#444444" }

                            Text { text: "Applications"; color: "#ffffff"; font.pixelSize: 14; font.bold: true }

                            // Application list with scrollbar
                            ListView {
                                id: appListView
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                clip: true
                                model: appStreamModel
                                spacing: 10

                                ScrollBar.vertical: ScrollBar { }

                                delegate: Item {
                                    width: appListView.width
                                    height: 50
                                    RowLayout {
                                        anchors.fill: parent
                                        spacing: 8

                                        Text {
                                            Layout.minimumWidth: 80
                                            text: model.name
                                            color: "#ffffff"
                                            font.pixelSize: 12
                                            elide: Text.ElideRight
                                        }

                                        Slider {
                                            Layout.fillWidth: true
                                            from: 0; to: 150
                                            value: model.volume
                                            stepSize: 1
                                            live: true
                                            onValueChanged: {
                                                if (updatingApps) return
                                                var intVal = Math.round(value)
                                                if (intVal !== model.volume) {
                                                    setAppVolume(model.index, intVal)
                                                }
                                            }
                                            background: Rectangle {
                                                x: parent.leftPadding
                                                y: parent.topPadding + parent.availableHeight / 2 - height / 2
                                                implicitWidth: 200; implicitHeight: 4
                                                width: parent.availableWidth; height: implicitHeight
                                                radius: 2; color: "#444444"
                                                Rectangle {
                                                    width: parent.parent.visualPosition * parent.width
                                                    height: parent.height; color: "#ffffff"; radius: 2
                                                }
                                            }
                                            handle: Rectangle {
                                                x: parent.leftPadding + parent.visualPosition * (parent.availableWidth - width)
                                                y: parent.topPadding + parent.availableHeight / 2 - height / 2
                                                width: 12; height: 12; radius: 6
                                                color: "#cccccc"
                                                border.color: "#888888"; border.width: 1
                                            }
                                        }

                                        Text {
                                            text: model.volume + "%"
                                            color: "#ffffff"
                                            font.pixelSize: 10
                                            width: 35
                                        }

                                        Rectangle {
                                            width: 30; height: 30; radius: 4
                                            color: muteAppMouse.containsMouse ? "#4a4a4a" : "#2a2a2a"
                                            border.color: muteAppMouse.containsMouse ? "#888888" : "#666666"
                                            border.width: 1
                                            MouseArea {
                                                id: muteAppMouse
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                onClicked: toggleAppMute(model.index)
                                            }
                                            Text {
                                                anchors.centerIn: parent
                                                text: model.muted ? "󰖁" : "󰖀"
                                                font.pixelSize: 16
                                                color: "#ffffff"
                                            }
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
                                    Text { text: "Back to Volume"; color: "#ffffff"; font.pixelSize: 14 }
                                }
                            }

                            Text {
                                text: "Audio Settings"
                                color: "#ffffff"
                                font.pixelSize: 16
                                font.bold: true
                            }

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 10
                                Text { text: "Over-amplify (allow volume > 100%)"; color: "#ffffff"; Layout.fillWidth: true }
                                Switch {
                                    checked: overAmplify
                                    onCheckedChanged: toggleOverAmplify()
                                }
                            }

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 10
                                Text { text: "Volume step size (1-10)"; color: "#ffffff"; Layout.fillWidth: true }
                                SpinBox {
                                    from: 1; to: 10; stepSize: 1
                                    value: volumeStep
                                    onValueChanged: volumeStep = value
                                }
                            }

                            Item { Layout.fillHeight: true }
                        }
                    }
                }
            }
        }
    }
}