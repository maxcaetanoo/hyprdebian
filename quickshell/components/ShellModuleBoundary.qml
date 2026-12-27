import QtQuick
import Quickshell
import Quickshell.Wayland
import ".."
import "../i18n"

// Contenção isolada para janelas e escopos de nível superior (ShellRoot / PanelWindow)
Scope {
    id: root

    property string sourceFile: ""
    property string moduleName: ""
    property var initialProperties: ({})
    property bool active: true
    property bool asyncLoad: false
    property int errorIndex: 0

    property var item: null
    property var activeComponent: null
    property int status: Loader.Null
    property string errorString: ""
    property bool errorDismissed: false
    property int retryRevision: 0
    property bool isAlive: true
    property bool componentReady: false
    property int loadToken: 0

    signal loaded()
    signal errorCloseRequested()

    readonly property string displayName: {
        if (root.moduleName && root.moduleName.length > 0) return root.moduleName;
        if (!root.sourceFile || root.sourceFile.length === 0) return "";
        let clean = root.sourceFile.split("?")[0];
        return clean.split("/").pop() || "";
    }

    function cleanupLoaded(): void {
        if (root.item) {
            try {
                root.item.destroy();
            } catch (e) {}
            root.item = null;
        }
        if (root.activeComponent) {
            try {
                root.activeComponent.destroy();
            } catch (e) {}
            root.activeComponent = null;
        }
    }

    function finishComponentLoad(comp): void {
        if (!root.isAlive || comp !== root.activeComponent) {
            return;
        }
        if (comp.status === Component.Ready) {
            let props = root.initialProperties || ({});
            let instance = comp.createObject(root, props);
            if (instance) {
                root.item = instance;
                root.status = Loader.Ready;
                root.errorString = "";
                root.errorDismissed = false;
                root.loaded();
            } else {
                let errMsg = (comp.errorString() || "").trim();
                console.warn("ShellModuleBoundary:", root.displayName, errMsg);
                root.item = null;
                root.status = Loader.Error;
                root.errorString = errMsg.length > 0 ? errMsg : I18n.t("errorInstantiation");
                root.errorDismissed = false;
            }
        } else if (comp.status === Component.Error) {
            let errMsg = (comp.errorString() || "").trim();
            console.warn("ShellModuleBoundary:", root.displayName, errMsg);
            root.item = null;
            root.status = Loader.Error;
            root.errorString = errMsg.length > 0 ? errMsg : I18n.t("errorInstantiation");
            root.errorDismissed = false;
        }
    }

    function instantiateModule(token): void {
        if (!root.isAlive || token !== root.loadToken) return;
        if (!root.active || !root.sourceFile || root.sourceFile.length === 0) {
            root.status = Loader.Null;
            root.errorString = "";
            return;
        }

        let url = root.retryRevision > 0 ? (root.sourceFile + "?retry=" + root.retryRevision) : root.sourceFile;
        let loadMode = root.asyncLoad ? Component.Asynchronous : Component.PreferSynchronous;
        let comp = Qt.createComponent(url, loadMode);
        if (!comp) {
            root.status = Loader.Error;
            root.errorString = I18n.t("errorInstantiation");
            root.errorDismissed = false;
            return;
        }

        root.activeComponent = comp;
        if (comp.status === Component.Loading) {
            root.status = Loader.Loading;
            comp.statusChanged.connect(() => {
                if (root.isAlive && token === root.loadToken && comp === root.activeComponent && comp.status !== Component.Loading) {
                    root.finishComponentLoad(comp);
                }
            });
        } else {
            finishComponentLoad(comp);
        }
    }

    function loadModule(): void {
        if (!root.isAlive || !root.componentReady) return;
        root.loadToken += 1;
        let token = root.loadToken;
        let hadItem = (root.item !== null || root.activeComponent !== null);
        cleanupLoaded();

        if (!root.active || !root.sourceFile || root.sourceFile.length === 0) {
            root.status = Loader.Null;
            root.errorString = "";
            return;
        }

        if (hadItem) {
            // Aguarda um ciclo de eventos para QObject::destroy() encerrar IpcHandlers antigos antes de recriar
            Qt.callLater(() => root.instantiateModule(token));
        } else {
            instantiateModule(token);
        }
    }

    function reload(): void {
        root.errorDismissed = false;
        root.retryRevision += 1;
        loadModule();
    }

    // Recria a instância do módulo (ex.: nova superfície zwlr_layer_surface_v1 após hotplug de monitor)
    // reutilizando o bytecode QML já compilado sem vazar memória
    function recreate(): void {
        root.errorDismissed = false;
        loadModule();
    }

    onActiveChanged: {
        if (root.componentReady) loadModule();
    }
    onSourceFileChanged: {
        root.retryRevision = 0;
        root.errorDismissed = false;
        if (root.componentReady) loadModule();
    }

    Component.onCompleted: {
        root.componentReady = true;
        loadModule();
    }
    Component.onDestruction: {
        root.isAlive = false;
        cleanupLoaded();
    }

    // Janela de fallback isolada instanciada apenas se este módulo falhar
    LazyLoader {
        id: errorWindowLoader
        active: root.active && root.status === Loader.Error && !root.errorDismissed
        component: PanelWindow {
            id: errorWin
            anchors.top: true
            anchors.right: true
            margins.top: 12 + (root.errorIndex * 168)
            margins.right: 14
            color: "transparent"
            exclusionMode: ExclusionMode.Ignore
            WlrLayershell.layer: WlrLayer.Overlay
            WlrLayershell.keyboardFocus: WlrKeyboardFocus.OnDemand

            implicitWidth: fallbackCard.implicitWidth + 16
            implicitHeight: fallbackCard.implicitHeight + 16
            mask: Region { item: fallbackCard }

            ErrorPanelCard {
                id: fallbackCard
                anchors.centerIn: parent
                maxCardWidth: 360
                width: 348
                framed: true
                componentName: root.displayName
                errorText: root.errorString
                showBackButton: false
                focus: true

                Keys.onEscapePressed: {
                    root.errorDismissed = true;
                    root.errorCloseRequested();
                }

                onRetryRequested: root.reload()
            }
        }
    }
}
