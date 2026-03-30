import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.LocalStorage 2.0
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Hyprland

Scope {
    id: launcherScope

    Variants {
        id: launcherVariants
        model: Quickshell.screens

        PanelWindow {
            id: launcher
            required property var modelData
            screen: modelData
            visible: true

            WlrLayershell.namespace: "quickshell:launcher"
            WlrLayershell.layer: WlrLayer.Overlay
            WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive

            color: "transparent"
            implicitWidth: modelData.width
            implicitHeight: modelData.height

            // ---------- Persistent pinned apps storage (SQLite) ----------
            property var db: null

            function initDatabase() {
                if (db) return;
                db = LocalStorage.openDatabaseSync("LauncherPins", "1.0", "Pinned apps", 1000000);
                db.transaction(function(tx) {
                    tx.executeSql('CREATE TABLE IF NOT EXISTS pins(id TEXT PRIMARY KEY)');
                });
            }

            function loadPinnedApps() {
                initDatabase();
                var list = [];
                db.transaction(function(tx) {
                    var rs = tx.executeSql('SELECT id FROM pins');
                    for (var i = 0; i < rs.rows.length; i++) {
                        list.push(rs.rows.item(i).id);
                    }
                });
                for (var j = 0; j < list.length; j++) {
                    pinnedAppsModel.append({appId: list[j]});
                }
            }

            function savePinnedApps() {
                initDatabase();
                db.transaction(function(tx) {
                    tx.executeSql('DELETE FROM pins');
                    for (var i = 0; i < pinnedAppsModel.count; i++) {
                        tx.executeSql('INSERT INTO pins(id) VALUES(?)', [pinnedAppsModel.get(i).appId]);
                    }
                });
            }

            // ---------- Data sources ----------
            ListModel { id: pinnedAppsModel }
            property string query: ""
            property var allAppsCache: []
            property bool appsLoaded: false

            // Animation state
            property bool exiting: false

            // Load pinned apps from database at startup
            Component.onCompleted: {
                loadPinnedApps();
            }

            function pinApp(appId) {
                var found = false;
                for (var i = 0; i < pinnedAppsModel.count; i++) {
                    if (pinnedAppsModel.get(i).appId === appId) {
                        found = true;
                        break;
                    }
                }
                if (!found) {
                    pinnedAppsModel.append({appId: appId});
                    savePinnedApps();
                    reloadApps();
                }
            }

            function unpinApp(appId) {
                for (var i = 0; i < pinnedAppsModel.count; i++) {
                    if (pinnedAppsModel.get(i).appId === appId) {
                        pinnedAppsModel.remove(i);
                        savePinnedApps();
                        reloadApps();
                        break;
                    }
                }
            }

            function isAppPinned(appId) {
                for (var i = 0; i < pinnedAppsModel.count; i++) {
                    if (pinnedAppsModel.get(i).appId === appId) {
                        return true;
                    }
                }
                return false;
            }

            function getAppById(appId) {
                for (var i = 0; i < allAppsCache.length; i++) {
                    var id = allAppsCache[i].desktopFile || allAppsCache[i].id || allAppsCache[i].name;
                    if (id === appId) {
                        return allAppsCache[i];
                    }
                }
                return null;
            }

            function launchApp(app) {
                if (!app) {
                    console.warn("No app to launch");
                    return;
                }
                if (app.execute) {
                    app.execute();
                    exitAndQuit();
                } else if (app.exec) {
                    Qt.openUrlExternally(app.exec);
                    exitAndQuit();
                } else {
                    console.warn("App has no execute method", app);
                }
            }

            function launchSelected() {
                if (list.currentIndex >= 0 && list.currentItem) {
                    var app = getAppById(list.currentItem.appId);
                    launchApp(app);
                }
            }

            function exitAndQuit() {
                if (exiting) return;
                exiting = true;
                exitAnimation.start();
            }

            // ---------- App loading with retry ----------
            property int loadAttempts: 0
            function reloadApps() {
                appsLoaded = false;
                loadAttempts = 0;
                attemptLoad();
            }

            function attemptLoad() {
                try {
                    var appsArray = Array.from(DesktopEntries.applications.values);
                    if (appsArray.length > 0) {
                        allAppsCache = appsArray;
                        appsLoaded = true;
                        filterAndDisplay();
                        loadAttempts = 0;
                    } else {
                        throw new Error("Empty apps array");
                    }
                } catch (e) {
                    if (loadAttempts < 20) {
                        loadAttempts++;
                        retryTimer.start();
                    } else {
                        console.warn("Failed to load apps after multiple attempts");
                        appsLoaded = true; // Stop showing spinner
                    }
                }
            }

            Timer {
                id: retryTimer
                interval: 200
                onTriggered: attemptLoad()
            }

            function filterAndDisplay() {
                appModel.clear();

                var q = query.trim().toLowerCase();
                var filtered = allAppsCache.filter(a => !q || (a.name && a.name.toLowerCase().includes(q)));

                function appId(a) { return a.desktopFile || a.id || a.name; }

                var pinned = [];
                var unpinned = [];
                for (let a of filtered) {
                    if (isAppPinned(appId(a))) pinned.push(a);
                    else unpinned.push(a);
                }

                pinned.sort((a, b) => a.name.localeCompare(b.name));
                unpinned.sort((a, b) => a.name.localeCompare(b.name));

                for (let a of pinned) {
                    appModel.append({
                        appName: a.name,
                        appIcon: a.icon || "application-x-executable",
                        appId: appId(a),
                        isPinned: true,
                        isSeparator: false
                    });
                }

                if (pinned.length > 0 && unpinned.length > 0) {
                    appModel.append({
                        appName: "Other Apps",
                        appIcon: "",
                        appId: "",
                        isPinned: false,
                        isSeparator: true
                    });
                }

                for (let a of unpinned) {
                    appModel.append({
                        appName: a.name,
                        appIcon: a.icon || "application-x-executable",
                        appId: appId(a),
                        isPinned: false,
                        isSeparator: false
                    });
                }

                list.currentIndex = appModel.count > 0 ? 0 : -1;
            }

            // Debounce search input
            property string pendingQuery: ""
            Timer {
                id: debounceTimer
                interval: 150
                onTriggered: {
                    launcher.query = launcher.pendingQuery;
                    launcher.filterAndDisplay();
                }
            }

            // ---------- Animated content (slides in/out) ----------
            FocusScope {
                anchors.fill: parent
                focus: true

                Keys.onEscapePressed: exitAndQuit()

                // Background click area (closes menu)
                MouseArea {
                    anchors.fill: parent
                    onClicked: exitAndQuit()
                    propagateComposedEvents: true
                }

                // The actual panel (same as before)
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
                            reloadApps()
                        }

                        // Mouse area to block background clicks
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

                                // Search input
                                TextField {
                                    id: input
                                    Layout.fillWidth: true
                                    placeholderText: "Search apps…"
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
                                        launcher.pendingQuery = text;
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
                                            launcher.launchSelected();
                                        } else if (event.key === Qt.Key_C && ctrl) {
                                            event.accepted = true;
                                            exitAndQuit();
                                        }
                                    }
                                }

                                ListModel { id: appModel }

                                // Main list area with fade-in effect
                                Item {
                                    Layout.fillWidth: true
                                    Layout.fillHeight: true

                                    // Loading indicator
                                    Rectangle {
                                        anchors.centerIn: parent
                                        width: 40
                                        height: 40
                                        radius: 20
                                        color: "#2a2a2a"
                                        visible: !appsLoaded
                                        z: 2
                                        Text {
                                            anchors.centerIn: parent
                                            text: ""
                                            font.pixelSize: 24
                                            color: "#888888"
                                            RotationAnimator on rotation {
                                                from: 0; to: 360; duration: 1000
                                                running: !appsLoaded
                                                loops: Animation.Infinite
                                            }
                                        }
                                    }

                                    // Empty message
                                    Text {
                                        anchors.centerIn: parent
                                        text: "No apps found"
                                        color: "#888888"
                                        font.pixelSize: 16
                                        visible: appsLoaded && appModel.count === 0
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
                                        visible: appsLoaded && appModel.count > 0

                                        opacity: 0
                                        Behavior on opacity { NumberAnimation { duration: 200 } }
                                        onVisibleChanged: { if (visible) opacity = 1 }

                                        highlight: Rectangle {
                                            radius: 6
                                            color: "#323232"
                                        }

                                        delegate: Item {
                                            id: appEntry
                                            width: ListView.view.width
                                            height: isSeparator ? 32 : 56

                                            property bool isHovered: false

                                            required property string appName
                                            required property string appIcon
                                            required property string appId
                                            required property bool isPinned
                                            required property bool isSeparator

                                            Rectangle {
                                                anchors.fill: parent
                                                color: appEntry.isHovered ? "#3a3a3a" : "transparent"
                                                radius: 6
                                                visible: !isSeparator
                                            }

                                            MouseArea {
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                onContainsMouseChanged: appEntry.isHovered = containsMouse
                                                onClicked: {
                                                    if (mouseX > width - 48) {
                                                        if (isPinned) unpinApp(appId);
                                                        else pinApp(appId);
                                                    } else {
                                                        list.currentIndex = model.index;
                                                    }
                                                }
                                                onDoubleClicked: {
                                                    if (!(mouseX > width - 48)) {
                                                        try {
                                                            var app = launcher.getAppById(appId);
                                                            launcher.launchApp(app);
                                                        } catch (e) {
                                                            console.error("Launch error:", e);
                                                        }
                                                    }
                                                }
                                            }

                                            RowLayout {
                                                anchors {
                                                    fill: parent
                                                    leftMargin: 8
                                                    rightMargin: 8
                                                }
                                                spacing: 10
                                                visible: !isSeparator

                                                Rectangle {
                                                    width: 40
                                                    height: 40
                                                    radius: 6
                                                    color: "#2a2a2a"
                                                    clip: true
                                                    Layout.alignment: Qt.AlignVCenter

                                                    Image {
                                                        id: iconImage
                                                        anchors.centerIn: parent
                                                        width: 32
                                                        height: 32
                                                        sourceSize: Qt.size(32, 32)
                                                        source: appIcon ? Quickshell.iconPath(appIcon, true) : ""
                                                        asynchronous: true
                                                        cache: true
                                                        property bool fallbackTried: false
                                                        onStatusChanged: {
                                                            if (status === Image.Error && !fallbackTried) {
                                                                fallbackTried = true;
                                                                source = "image://icon/application-x-executable";
                                                            }
                                                        }
                                                    }
                                                }

                                                Text {
                                                    Layout.fillWidth: true
                                                    color: "#ffffff"
                                                    text: appName
                                                    font.pixelSize: 18
                                                    font.weight: isPinned ? Font.Medium : Font.Normal
                                                    elide: Text.ElideRight
                                                }

                                                Text {
                                                    text: isPinned ? "" : ""
                                                    font.pixelSize: 18
                                                    color: "#ffffff"
                                                    opacity: 0.5
                                                }
                                            }

                                            Rectangle {
                                                anchors.fill: parent
                                                color: "#333333"
                                                visible: isSeparator

                                                Text {
                                                    anchors.centerIn: parent
                                                    color: "#888888"
                                                    font.pixelSize: 12
                                                    font.italic: true
                                                    text: appName
                                                }
                                            }
                                        }

                                        Keys.onReturnPressed: launcher.launchSelected()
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