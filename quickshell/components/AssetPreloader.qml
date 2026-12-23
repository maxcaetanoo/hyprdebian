import QtQuick
import Quickshell.Io
import ".."

// Pré-carregador silencioso em segundo plano de todas as imagens locais já baixadas
// (Wallpapers salvos, Capas de Jogos, Miniaturas recentes do Clipboard e Capa atual do Spotify).
// Mantém apenas miniaturas reduzidas (sourceSize exato de cada tela, < ~9 MiB totais) fixadas no cache do Qt
// com carregamento escalonado (1 imagem a cada 45ms após 2.5s do boot) para ZERO travamento na abertura dos menus!
Item {
    id: root

    visible: false
    enabled: false
    width: 0
    height: 0

    property var pendingQueue: []
    property var pinnedItems: []
    property string currentMediaArtUrl: ""

    function enqueueAsset(url, w, h) {
        if (!url || url.length === 0) return;
        let key = url + "|" + w + "x" + h;
        for (let i = 0; i < pinnedItems.length; i++) {
            if (pinnedItems[i].key === key) return;
        }
        for (let j = 0; j < pendingQueue.length; j++) {
            if (pendingQueue[j].key === key) return;
        }
        pendingQueue.push({ key: key, url: url, w: w, h: h });
        if (!staggerTimer.running) {
            staggerTimer.start();
        }
    }

    function syncMediaArt(rawJson) {
        if (!rawJson || rawJson.length === 0) return;
        try {
            let d = JSON.parse(rawJson.trim());
            let art = (d && d.artUrl) ? String(d.artUrl) : "";
            if (art !== root.currentMediaArtUrl) {
                root.currentMediaArtUrl = art;
            }
        } catch (e) {}
    }

    // Aguarda 2.5s após o boot para não disputar CPU/IO com a inicialização do Quickshell
    Timer {
        id: bootDelayTimer
        interval: 2500
        repeat: false
        running: true
        onTriggered: {
            if (!prewarmThumbsProc.running) prewarmThumbsProc.running = true;
            if (!gamesCoversProc.running) gamesCoversProc.running = true;
            if (!clipImagesProc.running) clipImagesProc.running = true;
            root.syncMediaArt(WidgetManager.lastMediaJson);
        }
    }

    // Garante miniaturas persistentes ~10KB para todos os wallpapers salvos antes de pré-carregar na RAM
    Process {
        id: prewarmThumbsProc
        command: [Theme.binDir + "/qs-wallpaper", "prewarm-thumbs"]
        onExited: {
            if (!savedWallProc.running) savedWallProc.running = true;
        }
    }

    // Escalonamento suave (1 miniatura a cada 45ms em threads assíncronas do Qt) -> 0 engasgos no sistema
    Timer {
        id: staggerTimer
        interval: 45
        repeat: true
        running: false
        onTriggered: {
            if (root.pendingQueue.length === 0) {
                staggerTimer.stop();
                return;
            }
            let next = root.pendingQueue.shift();
            let list = root.pinnedItems.slice();
            list.push(next);
            root.pinnedItems = list;
        }
    }

    // 1. Descobre todos os papéis de parede salvos localmente (sourceSize 280x170 = 100% cache hit no WallpaperMenuScreen)
    Process {
        id: savedWallProc
        command: [Theme.binDir + "/qs-wallpaper", "search", "--category", "saved", "--page", "1"]
        stdout: StdioCollector {
            onStreamFinished: {
                let raw = (text || "").trim();
                if (raw.length === 0) return;
                try {
                    let parsed = JSON.parse(raw);
                    let arr = parsed.wallpapers || [];
                    let limit = Math.min(arr.length, 18);
                    for (let i = 0; i < limit; i++) {
                        let u = arr[i] && arr[i].thumb_url ? String(arr[i].thumb_url) : "";
                        if (u.startsWith("file://")) {
                            root.enqueueAsset(u, 280, 170);
                        }
                    }
                } catch (e) {}
            }
        }
    }

    // 2. Descobre todas as capas de jogos já baixadas (sourceSize 220x220 = 100% cache hit no GamesMenuScreen)
    Process {
        id: gamesCoversProc
        command: [Theme.binDir + "/qs-games", "list"]
        stdout: StdioCollector {
            onStreamFinished: {
                let raw = (text || "").trim();
                if (raw.length === 0) return;
                try {
                    let parsed = JSON.parse(raw);
                    let arr = parsed.games || [];
                    let limit = Math.min(arr.length, 12);
                    for (let i = 0; i < limit; i++) {
                        let cov = arr[i] && arr[i].cover ? String(arr[i].cover) : "";
                        if (cov.length > 0) {
                            let url = cov.startsWith("file://") ? cov : ("file://" + cov);
                            root.enqueueAsset(url, 220, 220);
                        }
                    }
                } catch (e) {}
            }
        }
    }

    // 3. Descobre as 12 imagens mais recentes do Clipboard (sourceSize 200x120 = 100% cache hit no ClipboardScreen)
    Process {
        id: clipImagesProc
        command: [Theme.binDir + "/qs-clipboard", "list", "image"]
        stdout: StdioCollector {
            onStreamFinished: {
                let raw = (text || "").trim();
                if (raw.length === 0) return;
                try {
                    let parsed = JSON.parse(raw);
                    let arr = Array.isArray(parsed) ? parsed : (parsed.items || []);
                    let limit = Math.min(arr.length, 8);
                    for (let i = 0; i < limit; i++) {
                        let p = arr[i] && arr[i].path ? String(arr[i].path) : "";
                        if (p.length > 0) {
                            let url = p.startsWith("file://") ? p : ("file://" + p);
                            root.enqueueAsset(url, 200, 120);
                        }
                    }
                } catch (e) {}
            }
        }
    }

    // 4. Pré-aquece automaticamente a capa da faixa atual do Spotify nos 2 tamanhos exatos (MediaScreen 240x240 + OSD 128x128)
    Connections {
        target: WidgetManager
        function onLastMediaJsonChanged() {
            root.syncMediaArt(WidgetManager.lastMediaJson);
        }
    }

    Image {
        visible: false
        source: root.currentMediaArtUrl
        sourceSize.width: 240
        sourceSize.height: 240
        asynchronous: true
        cache: true
    }

    Image {
        visible: false
        source: root.currentMediaArtUrl
        sourceSize.width: 128
        sourceSize.height: 128
        asynchronous: true
        cache: true
    }

    // Pool residente de miniaturas locais já decodificadas (visible: false = 0 custo de SceneGraph/renderização)
    Repeater {
        model: root.pinnedItems

        Image {
            required property var modelData
            visible: false
            source: modelData.url
            sourceSize.width: modelData.w
            sourceSize.height: modelData.h
            asynchronous: true
            cache: true
            smooth: true
            mipmap: false
            onStatusChanged: {
                if (status === Image.Error) {
                    source = "";
                }
            }
        }
    }
}
