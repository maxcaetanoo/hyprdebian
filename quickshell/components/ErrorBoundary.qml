import QtQuick
import ".."
import "../i18n"

// Contenção individual para telas carregadas sob demanda via Loader (Seção 4 do GEMINI.md)
Item {
    id: root

    property string sourceFile: ""
    property bool active: true
    property bool asyncLoad: false
    property bool showBackButton: false
    property alias item: loader.item
    property alias status: loader.status
    property string errorDetails: ""
    property int retryRevision: 0
    property bool retrying: false

    signal backRequested()
    signal errorCloseRequested()

    readonly property string componentName: {
        if (!root.sourceFile || root.sourceFile.length === 0) return "";
        let clean = root.sourceFile.split("?")[0];
        return clean.split("/").pop() || "";
    }

    readonly property string effectiveSource: {
        if (!root.sourceFile || root.sourceFile.length === 0) return "";
        return root.retryRevision > 0 ? (root.sourceFile + "?retry=" + root.retryRevision) : root.sourceFile;
    }

    function extractErrorDetails(): void {
        if (loader.sourceComponent) {
            let directMsg = (loader.sourceComponent.errorString() || "").trim();
            if (directMsg.length > 0) {
                root.errorDetails = directMsg;
                return;
            }
        }
        if (root.effectiveSource.length === 0) {
            root.errorDetails = I18n.t("errorInstantiation");
            return;
        }
        let probe = Qt.createComponent(root.effectiveSource);
        let msg = probe ? (probe.errorString() || "").trim() : "";
        if (probe) {
            probe.destroy();
        }
        root.errorDetails = msg.length > 0 ? msg : I18n.t("errorInstantiation");
    }

    function retry(): void {
        root.errorDetails = "";
        root.retrying = true;
        root.retryRevision += 1;
        Qt.callLater(() => {
            root.retrying = false;
        });
    }

    onSourceFileChanged: {
        root.retryRevision = 0;
        root.errorDetails = "";
    }

    onActiveChanged: {
        if (root.active && loader.status === Loader.Error) {
            Qt.callLater(() => {
                if (root.active && loader.status === Loader.Error) {
                    root.forceActiveFocus();
                }
            });
        }
    }

    implicitWidth: loader.status === Loader.Error
        ? errorCard.implicitWidth
        : (loader.item ? loader.item.implicitWidth : 0)
    implicitHeight: loader.status === Loader.Error
        ? errorCard.implicitHeight
        : (loader.item ? loader.item.implicitHeight : 0)

    focus: loader.status === Loader.Error

    Keys.onEscapePressed: event => {
        if (loader.status === Loader.Error) {
            event.accepted = true;
            if (root.showBackButton) {
                root.backRequested();
            } else {
                root.errorCloseRequested();
            }
        }
    }

    Loader {
        id: loader
        anchors.fill: parent
        clip: true
        source: root.effectiveSource
        active: root.active && !root.retrying
        asynchronous: root.asyncLoad

        onStatusChanged: {
            if (status === Loader.Error) {
                root.extractErrorDetails();
                if (root.active) {
                    Qt.callLater(() => {
                        if (root.active && loader.status === Loader.Error) {
                            root.forceActiveFocus();
                        }
                    });
                }
            } else if (status === Loader.Ready) {
                root.errorDetails = "";
            }
        }
    }

    ErrorPanelCard {
        id: errorCard
        visible: loader.status === Loader.Error
        anchors.centerIn: parent
        maxCardWidth: 340
        width: root.width > 0 ? Math.min(340, Math.max(260, root.width - 16)) : implicitWidth
        framed: true
        componentName: root.componentName
        errorText: root.errorDetails
        showBackButton: root.showBackButton
        onRetryRequested: root.retry()
        onBackRequested: root.backRequested()
    }
}
