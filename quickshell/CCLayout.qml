pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io

QtObject {
    id: root

    readonly property string cachePath: Theme.cacheDir + "/control_center_layout.json"

    readonly property var defaultOrder: [
        "quick_settings",
        "display",
        "sound",
        "system_status",
        "power_buttons"
    ]

    property var moduleOrder: [
        "quick_settings",
        "display",
        "sound",
        "system_status",
        "power_buttons"
    ]

    property var moduleSizes: ({
        "quick_settings": "standard",
        "display": "standard",
        "sound": "standard",
        "system_status": "standard",
        "power_buttons": "standard"
    })

    // Suporte a redução e ajuste de largura dos módulos ("full" = 332px, "half" = 162px)
    property var moduleWidths: ({
        "quick_settings": "full",
        "display": "full",
        "sound": "full",
        "system_status": "full",
        "power_buttons": "full"
    })

    property bool isLoaded: false

    // Processo de inicialização para carregar o arquivo de cache logo no arranque
    property var loaderProc: Process {
        id: loaderProc
        command: ["cat", root.cachePath]
        running: true
        stdout: SplitParser {
            onRead: data => {
                let trimmed = data.trim();
                if (trimmed.length > 0) {
                    try {
                        let parsed = JSON.parse(trimmed);
                        if (parsed.order && Array.isArray(parsed.order)) {
                            root.applyOrder(parsed.order);
                        }
                        if (parsed.sizes && typeof parsed.sizes === "object") {
                            root.applySizes(parsed.sizes);
                        }
                        if (parsed.widths && typeof parsed.widths === "object") {
                            root.applyWidths(parsed.widths);
                        }
                        root.isLoaded = true;
                    } catch (e) {
                        // mantém valores padrão se JSON for ilegível
                    }
                }
            }
        }
    }

    // Processo assíncrono para persistência garantida no cache
    property var saverProc: Process {
        id: saverProc
    }

    function applyOrder(arr) {
        if (!Array.isArray(arr) || arr.length === 0) return;
        let valid = [];
        for (let i = 0; i < arr.length; i++) {
            let id = arr[i];
            if (root.defaultOrder.indexOf(id) !== -1 && valid.indexOf(id) === -1) {
                valid.push(id);
            }
        }
        for (let i = 0; i < root.defaultOrder.length; i++) {
            let defId = root.defaultOrder[i];
            if (valid.indexOf(defId) === -1) {
                valid.push(defId);
            }
        }
        root.moduleOrder = valid;
    }

    function applySizes(sizesObj) {
        if (!sizesObj || typeof sizesObj !== "object") return;
        let updated = Object.assign({}, root.moduleSizes);
        for (let k in sizesObj) {
            if (root.defaultOrder.indexOf(k) !== -1) {
                updated[k] = sizesObj[k];
            }
        }
        root.moduleSizes = updated;
    }

    function applyWidths(widthsObj) {
        if (!widthsObj || typeof widthsObj !== "object") return;
        let updated = Object.assign({}, root.moduleWidths);
        for (let k in widthsObj) {
            if (root.defaultOrder.indexOf(k) !== -1) {
                updated[k] = widthsObj[k];
            }
        }
        root.moduleWidths = updated;
    }

    function save() {
        let payload = JSON.stringify({
            order: root.moduleOrder,
            sizes: root.moduleSizes,
            widths: root.moduleWidths
        });
        saverProc.command = ["sh", "-c", "mkdir -p '" + Theme.cacheDir + "' && cat << 'EOF' > " + root.cachePath + "\n" + payload + "\nEOF"];
        saverProc.running = true;
    }

    function setOrder(newOrder) {
        root.moduleOrder = newOrder;
        save();
    }

    function setModuleSize(id, newSize) {
        let updated = Object.assign({}, root.moduleSizes);
        updated[id] = newSize;
        root.moduleSizes = updated;
        save();
    }

    function setModuleWidth(id, newWidth) {
        let updated = Object.assign({}, root.moduleWidths);
        updated[id] = newWidth;
        root.moduleWidths = updated;
        save();
    }

    function toggleModuleWidth(id) {
        let curr = (root.moduleWidths && root.moduleWidths[id]) ? root.moduleWidths[id] : "full";
        let next = (curr === "full") ? "half" : "full";
        setModuleWidth(id, next);
    }

    function reset() {
        root.moduleOrder = root.defaultOrder.slice();
        root.moduleSizes = ({
            "quick_settings": "standard",
            "display": "standard",
            "sound": "standard",
            "system_status": "standard",
            "power_buttons": "standard"
        });
        root.moduleWidths = ({
            "quick_settings": "full",
            "display": "full",
            "sound": "full",
            "system_status": "full",
            "power_buttons": "full"
        });
        save();
    }
}
