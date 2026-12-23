import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import ".."
import "../i18n"
import "../components"

Item {
    id: root

    signal closeRequested()
    signal inlineRenameFocusRequested(int targetIndex)
    signal cardDeleteAnimRequested(int targetViewIndex, string targetCardId)

    focus: true

    implicitWidth: 880
    implicitHeight: 220
    width: implicitWidth
    height: implicitHeight

    // Foco e seleção por teclado
    property int selectedIndex: 0
    property int currentPage: 1
    property int lastPage: 1
    property bool isLoading: false
    property string activeWallpaperPath: ""
    property string activeWallpaperId: ""
    property bool isActiveWallpaperTemp: false
    property string pendingActionTargetKey: ""
    property string confirmedCardKey: ""
    property int checkTriggerNonce: 0
    property bool isDeleteAnimating: false
    property string deletingCardId: ""
    property int deletingRawIndex: -1
    property int deletingViewIndex: -1
    property bool deleteBackendDone: false
    property bool deleteBackendOk: false
    property bool deleteAnimDone: false

    // Categoria ativa (padrão: "saved" para mostrar imagens baixadas)
    property string currentCategory: "saved"
    property string currentAutoria: "all"
    property string currentSort: "date_added"
    property string searchQuery: ""

    // Nome alvo para reter foco e seleção após renomeação
    property string targetSelectionName: ""

    // Flag para avançar seleção automaticamente assim que próxima página online carregar
    property bool hasPendingAdvance: false

    // Acumulador de delta para rolagem estável com roda do mouse e trackpad
    property real wheelAccumulated: 0

    // Dropdown de filtros expandido: -1 = carrossel, 0 = categoria, 1 = autoria, 2 = ordenação/busca
    property int activeFilterIndex: -1
    property int highlightedOptionIndex: 0

    // Modo Zen: Barra de filtros oculta por padrão, surge no Tab/hover e se oculta após 3s de inatividade
    property bool isFiltersVisible: false

    // Modo Busca: Barra de busca abre no topo SOZINHA ao começar a digitar
    property bool isSearchMode: false

    // Modal de salvamento/renomeação permanente com escolha de nome
    property bool isNamingModalOpen: false
    property bool isRenamingMode: false
    property var pendingItemToSave: null
    property int focusedCardInputCount: 0
    readonly property bool isInputFocused: (searchInput ? searchInput.activeFocus : false) || (modalNameInput ? modalNameInput.activeFocus : false) || root.isNamingModalOpen || root.focusedCardInputCount > 0
    property string pendingExtension: ".jpg"

    // Buffer total de papéis de parede recebidos da busca (Pool)
    property var wallpapersPool: []

    // Gestão de carrossel contínuo infinito para imagens baixadas (Saved)
    property var rawSavedPool: []
    property int rawSavedCount: 0
    property int virtualSavedIndex: 0

    // Lista visível no carrossel (carregada item a item conforme navegação)
    property var wallpapersList: []

    // Item atualmente selecionado
    readonly property var selectedItem: {
        if (root.currentCategory === "saved") {
            if (rawSavedPool && rawSavedPool.length > selectedIndex && selectedIndex >= 0) {
                return rawSavedPool[selectedIndex];
            }
        }
        return (wallpapersList && wallpapersList.length > selectedIndex && selectedIndex >= 0)
            ? wallpapersList[selectedIndex]
            : null;
    }

    readonly property var categoryOptions: [
        { id: "saved",   label: I18n.t("saved"),   icon: "󰆓" },
        { id: "general", label: I18n.t("general"), icon: "󰉍" },
        { id: "anime",   label: I18n.t("anime"),   icon: "󰄛" },
        { id: "people",  label: I18n.t("people"),  icon: "󰉌" },
        { id: "all",     label: I18n.t("all"),     icon: "󰋩" }
    ]

    readonly property var autoriaOptions: [
        { id: "all",       label: I18n.t("allAuthorship"),   icon: "󰋩" },
        { id: "creative",  label: I18n.t("authorOriginal"),  icon: "󰏫" },
        { id: "franchise", label: I18n.t("authorFranchise"), icon: "󰄛" }
    ]

    readonly property var sortOptions: [
        { id: "date_added", label: I18n.t("latest"),    icon: "󰄲" },
        { id: "toplist",    label: I18n.t("toplist"),   icon: "󰓅" },
        { id: "hot",        label: I18n.t("hot"),       icon: "󰈸" },
        { id: "views",      label: I18n.t("views"),     icon: "󰈈" },
        { id: "favorites",  label: I18n.t("favorites"), icon: "󰓆" },
        { id: "random",     label: I18n.t("random"),    icon: "󰒝" }
    ]

    function getActiveCategory() {
        for (let i = 0; i < categoryOptions.length; i++) {
            if (categoryOptions[i].id === root.currentCategory) return categoryOptions[i];
        }
        return categoryOptions[0];
    }

    function getActiveAutoria() {
        for (let i = 0; i < autoriaOptions.length; i++) {
            if (autoriaOptions[i].id === root.currentAutoria) return autoriaOptions[i];
        }
        return autoriaOptions[0];
    }

    function getActiveSort() {
        for (let i = 0; i < sortOptions.length; i++) {
            if (sortOptions[i].id === root.currentSort) return sortOptions[i];
        }
        return sortOptions[0];
    }

    function handleWheelDelta(dy, dx) {
        let delta = (Math.abs(dx) > Math.abs(dy)) ? dx : -dy;
        root.wheelAccumulated += delta;
        let threshold = 50;
        if (root.wheelAccumulated >= threshold) {
            root.moveSelection(1);
            root.wheelAccumulated = 0;
        } else if (root.wheelAccumulated <= -threshold) {
            root.moveSelection(-1);
            root.wheelAccumulated = 0;
        }
    }

    function resetAndFocus() {
        root.isNamingModalOpen = false;
        root.isRenamingMode = false;
        root.pendingActionTargetKey = "";
        root.confirmedCardKey = "";
        root.isDeleteAnimating = false;
        root.deletingCardId = "";
        root.deletingRawIndex = -1;
        root.deletingViewIndex = -1;
        root.deleteBackendDone = false;
        root.deleteBackendOk = false;
        root.deleteAnimDone = false;
        root.isFiltersVisible = false;
        root.isSearchMode = false;
        root.activeFilterIndex = -1;
        root.forceActiveFocus();
        currentStateProc.running = false;
        currentStateProc.running = true;
        if (root.wallpapersList.length === 0) {
            root.reloadSearch(1);
        }
    }

    Component.onCompleted: {
        root.resetAndFocus();
    }

    // Timer para ocultar a barra de filtros após 3 segundos de inatividade
    Timer {
        id: filterHideTimer
        interval: 3000
        repeat: false
        onTriggered: {
            if (root.activeFilterIndex < 0 && !filterHoverArea.hovered && (!searchInput || !searchInput.activeFocus)) {
                root.isFiltersVisible = false;
            }
        }
    }

    function showFiltersTemporarily() {
        root.isFiltersVisible = true;
        if (root.activeFilterIndex < 0) {
            filterHideTimer.restart();
        }
    }

    function openFilter(index) {
        if (root.currentCategory === "saved") {
            if (index === 0) {
                root.isSearchMode = false;
                root.isFiltersVisible = true;
                filterHideTimer.stop();
                root.activeFilterIndex = 0;
                let idx = 0;
                for (let i = 0; i < categoryOptions.length; i++) {
                    if (categoryOptions[i].id === root.currentCategory) { idx = i; break; }
                }
                root.highlightedOptionIndex = idx;
                root.forceActiveFocus();
            } else {
                root.isFiltersVisible = false;
                root.isSearchMode = true;
                root.activeFilterIndex = -1;
                if (searchInput) searchInput.forceActiveFocus();
            }
            return;
        }

        if (index === 3) {
            root.isFiltersVisible = false;
            root.isSearchMode = true;
            root.activeFilterIndex = -1;
            if (searchInput) searchInput.forceActiveFocus();
            return;
        }

        root.isSearchMode = false;
        root.isFiltersVisible = true;
        filterHideTimer.stop();
        root.activeFilterIndex = index;
        if (index === 0) {
            let idx = 0;
            for (let i = 0; i < categoryOptions.length; i++) {
                if (categoryOptions[i].id === root.currentCategory) { idx = i; break; }
            }
            root.highlightedOptionIndex = idx;
            root.forceActiveFocus();
        } else if (index === 1) {
            let idx = 0;
            for (let i = 0; i < autoriaOptions.length; i++) {
                if (autoriaOptions[i].id === root.currentAutoria) { idx = i; break; }
            }
            root.highlightedOptionIndex = idx;
            root.forceActiveFocus();
        } else if (index === 2) {
            let idx = 0;
            for (let i = 0; i < sortOptions.length; i++) {
                if (sortOptions[i].id === root.currentSort) { idx = i; break; }
            }
            root.highlightedOptionIndex = idx;
            root.forceActiveFocus();
        }
    }

    function cycleFilter(step) {
        if (root.currentCategory === "saved") {
            let nextIndex = 0;
            if (root.activeFilterIndex < 0) {
                nextIndex = (step > 0) ? 0 : 1;
            } else {
                nextIndex = (root.activeFilterIndex === 0) ? 1 : 0;
            }
            root.openFilter(nextIndex);
            return;
        }

        let totalFilters = 4;
        let nextIndex = 0;
        if (root.activeFilterIndex < 0) {
            nextIndex = (step > 0) ? 0 : (totalFilters - 1);
        } else {
            nextIndex = (root.activeFilterIndex + step + totalFilters) % totalFilters;
        }
        root.openFilter(nextIndex);
    }

    function closeFilters() {
        root.activeFilterIndex = -1;
        filterHideTimer.restart();
        root.forceActiveFocus();
    }

    function selectHighlightedOption() {
        if (root.activeFilterIndex === 0) {
            if (root.highlightedOptionIndex >= 0 && root.highlightedOptionIndex < categoryOptions.length) {
                let chosenCategory = categoryOptions[root.highlightedOptionIndex].id;
                root.currentCategory = chosenCategory;
                if (chosenCategory === "saved") {
                    root.currentAutoria = "all";
                }
                root.searchQuery = "";
                if (searchInput) searchInput.text = "";
                root.closeFilters();
                root.reloadSearch(1);
            }
        } else if (root.activeFilterIndex === 1 && root.currentCategory !== "saved") {
            if (root.highlightedOptionIndex >= 0 && root.highlightedOptionIndex < autoriaOptions.length) {
                root.currentAutoria = autoriaOptions[root.highlightedOptionIndex].id;
                root.closeFilters();
                root.reloadSearch(1);
            }
        } else if (root.activeFilterIndex === 2 && root.currentCategory !== "saved") {
            if (root.highlightedOptionIndex >= 0 && root.highlightedOptionIndex < sortOptions.length) {
                root.currentSort = sortOptions[root.highlightedOptionIndex].id;
                root.closeFilters();
                root.reloadSearch(1);
            }
        }
    }

    function moveFilterOption(dir) {
        let currentLen = 0;
        if (root.activeFilterIndex === 0) currentLen = categoryOptions.length;
        else if (root.activeFilterIndex === 1 && root.currentCategory !== "saved") currentLen = autoriaOptions.length;
        else if (root.activeFilterIndex === 2 && root.currentCategory !== "saved") currentLen = sortOptions.length;
        if (currentLen <= 0) return;

        let next = root.highlightedOptionIndex + dir;
        if (next < 0) next = currentLen - 1;
        if (next >= currentLen) next = 0;
        root.highlightedOptionIndex = next;
    }

    function reloadSearch(page) {
        if (page > 1) {
            if (root.isLoading) return;
        } else {
            if (searchProc.running) {
                searchProc.running = false;
            }
        }
        root.isLoading = true;
        if (page === 1) {
            root.currentPage = 1;
            root.hasPendingAdvance = false;
            root.wallpapersPool = [];
            root.wallpapersList = [];
            root.rawSavedPool = [];
            root.rawSavedCount = 0;
            root.virtualSavedIndex = 0;
            root.selectedIndex = 0;
        }

        let cmd = [
            Theme.binDir + "/qs-wallpaper", "search",
            "--category", root.currentCategory,
            "--sort", root.currentSort,
            "--autoria", root.currentAutoria,
            "--page", page.toString()
        ];
        if (root.searchQuery.trim().length > 0) {
            cmd.push("--query");
            cmd.push(root.searchQuery.trim());
        }

        searchProc.command = cmd;
        searchProc.running = true;
    }

    function fetchNextPage() {
        if (root.currentCategory === "saved" || root.isLoading || root.currentPage >= root.lastPage) return;
        root.reloadSearch(root.currentPage + 1);
    }

    function moveSelection(delta) {
        if (root.isDeleteAnimating || !root.wallpapersList || root.wallpapersList.length === 0) return;

        // 1. Carrossel Contínuo Sem Espaços Vazios para Imagens Baixadas (Saved)
        if (root.currentCategory === "saved") {
            let rawTotal = root.rawSavedCount;
            if (rawTotal <= 0) return;
            if (rawTotal === 1) {
                root.selectedIndex = 0;
                root.virtualSavedIndex = 0;
                wallpapersView.currentIndex = 0;
                wallpapersView.positionViewAtIndex(0, ListView.Center);
                return;
            }

            let nextVirt = root.virtualSavedIndex + delta;
            let nextReal = (nextVirt % rawTotal + rawTotal) % rawTotal;
            root.selectedIndex = nextReal;
            root.virtualSavedIndex = nextVirt;
            wallpapersView.currentIndex = nextVirt;
            wallpapersView.positionViewAtIndex(nextVirt, ListView.Center);

            // Rebalanceamento invisível: se afastar demais do conjunto central (Set 2),
            // normaliza virtualSavedIndex de volta para o miolo sem saltos perceptíveis
            if (nextVirt < rawTotal || nextVirt >= 4 * rawTotal) {
                let normalized = 2 * rawTotal + nextReal;
                root.virtualSavedIndex = normalized;
                wallpapersView.currentIndex = normalized;
                wallpapersView.positionViewAtIndex(normalized, ListView.Center);
            }
            return;
        }

        // 2. Categorias Online: Começa no Canto Esquerdo e Nunca Dá Loop
        let total = root.wallpapersList.length;
        let newIdx = root.selectedIndex + delta;

        if (newIdx < 0) {
            newIdx = 0;
            root.selectedIndex = 0;
            wallpapersView.currentIndex = 0;
            wallpapersView.positionViewAtIndex(0, ListView.Contain);
            return;
        }

        if (newIdx >= total) {
            // Fim do lote atual: mantém no último card sem voltar ao início
            root.selectedIndex = total - 1;
            wallpapersView.currentIndex = total - 1;
            wallpapersView.positionViewAtIndex(total - 1, ListView.Contain);

            if (root.currentPage < root.lastPage) {
                root.hasPendingAdvance = true;
                root.fetchNextPage();
            }
            return;
        }

        // Movimento normal dentro da lista online (sempre alinhada à esquerda sem espaço vazio)
        root.selectedIndex = newIdx;
        wallpapersView.currentIndex = newIdx;
        wallpapersView.positionViewAtIndex(newIdx, ListView.Contain);

        // Preload antecipado quando estiver a 25 itens do fim (carrega lote de mais 50)
        if ((total - root.selectedIndex) <= 25 && root.currentPage < root.lastPage) {
            root.fetchNextPage();
        }
    }

    function nextCategory(dir) {
        let currentIdx = 0;
        for (let i = 0; i < categoryOptions.length; i++) {
            if (categoryOptions[i].id === root.currentCategory) {
                currentIdx = i;
                break;
            }
        }
        let nextIdx = (currentIdx + dir + categoryOptions.length) % categoryOptions.length;
        let chosenCat = categoryOptions[nextIdx].id;
        root.currentCategory = chosenCat;
        if (chosenCat === "saved") {
            root.currentAutoria = "all";
        }
        root.searchQuery = "";
        if (searchInput) searchInput.text = "";
        root.reloadSearch(1);
    }

    function nextSort(dir) {
        let currentIdx = 0;
        for (let i = 0; i < sortOptions.length; i++) {
            if (sortOptions[i].id === root.currentSort) {
                currentIdx = i;
                break;
            }
        }
        let nextIdx = (currentIdx + dir + sortOptions.length) % sortOptions.length;
        root.currentSort = sortOptions[nextIdx].id;
        root.reloadSearch(1);
    }

    function getItemDisplayName(it) {
        if (!it) return "";
        if (it.name && it.name.length > 0) return it.name;
        if (it.id) {
            let n = it.id.replace(/\.(jpg|jpeg|png|webp)$/i, "");
            return n;
        }
        return "Wallpaper";
    }

    function openSaveModal(it) {
        if (!it || (root.currentCategory === "saved" && !Boolean(it.is_temp))) return;
        root.isRenamingMode = false;
        root.pendingItemToSave = it;
        let url = (it.full_url || "").toLowerCase();
        if (url.includes(".png")) {
            root.pendingExtension = ".png";
        } else if (url.includes(".webp")) {
            root.pendingExtension = ".webp";
        } else {
            root.pendingExtension = ".jpg";
        }

        let defaultName = it.temp_id || it.name || it.id || "wallpaper";
        defaultName = defaultName.replace(/^temp_/, "").replace(/\.(jpg|jpeg|png|webp)$/i, "");
        modalNameInput.text = defaultName;
        root.isNamingModalOpen = true;
        modalNameInput.forceActiveFocus();
        modalNameInput.selectAll();
    }

    function openRenameModal(it) {
        if (!it || root.currentCategory !== "saved" || Boolean(it.is_temp)) return;
        root.focusCurrentCardRename();
    }

    function focusCurrentCardRename() {
        if (root.currentCategory !== "saved" || !root.selectedItem || Boolean(root.selectedItem.is_temp)) return;
        let targetIdx = (root.currentCategory === "saved") ? root.virtualSavedIndex : root.selectedIndex;
        root.inlineRenameFocusRequested(targetIdx);
    }

    function confirmSaveModal() {
        if (!root.pendingItemToSave) return;
        let chosenName = modalNameInput.text.trim();
        if (chosenName.length === 0) chosenName = "wallpaper";
        root.isNamingModalOpen = false;
        root.forceActiveFocus();

        if (root.isRenamingMode && root.currentCategory === "saved") {
            root.targetSelectionName = chosenName;
            root.renameItem(root.pendingItemToSave, chosenName);
        } else {
            root.applySelected(true, chosenName);
        }
    }

    function renameItem(it, newName) {
        if (!it || !it.id || root.currentCategory !== "saved" || Boolean(it.is_temp)) return;
        let cleaned = String(newName || "").trim();
        if (cleaned.length === 0) return;
        root.targetSelectionName = cleaned;

        renameProc.command = [
            Theme.binDir + "/qs-wallpaper", "rename-saved", it.id, cleaned
        ];
        renameProc.running = true;
    }

    function deleteItem(it, rawIdx, viewIdx) {
        if (root.isDeleteAnimating || !it || !it.id || root.currentCategory !== "saved" || Boolean(it.is_temp)) return;
        let resolvedRaw = (rawIdx !== undefined && rawIdx >= 0) ? rawIdx : root.selectedIndex;
        let resolvedView = (viewIdx !== undefined && viewIdx >= 0) ? viewIdx : wallpapersView.currentIndex;

        root.isDeleteAnimating = true;
        root.deletingCardId = it.id;
        root.deletingRawIndex = resolvedRaw;
        root.deletingViewIndex = resolvedView;
        root.deleteBackendDone = false;
        root.deleteBackendOk = false;
        root.deleteAnimDone = false;

        root.cardDeleteAnimRequested(resolvedView, it.id);
        deleteProc.command = [
            Theme.binDir + "/qs-wallpaper", "delete-saved", it.id
        ];
        deleteProc.running = true;
    }

    function markDeleteAnimFinished(): void {
        if (!root.isDeleteAnimating) return;
        root.deleteAnimDone = true;
        root.tryFinalizeAnimatedDelete();
    }

    function tryFinalizeAnimatedDelete(): void {
        if (!root.isDeleteAnimating || !root.deleteBackendDone || !root.deleteAnimDone) return;
        let wasOk = root.deleteBackendOk;
        let deletedPath = "/saved/" + root.deletingCardId;
        root.isDeleteAnimating = false;
        if (wasOk) {
            root.finalizeDeleteListUpdate();
            if (root.activeWallpaperPath.indexOf(deletedPath) >= 0) {
                currentStateProc.running = false;
                currentStateProc.running = true;
            }
        } else {
            root.reloadSearch(1);
        }
        root.deletingCardId = "";
        root.deletingRawIndex = -1;
        root.deletingViewIndex = -1;
        root.forceActiveFocus();
    }

    function finalizeDeleteListUpdate(): void {
        if (root.currentCategory !== "saved") return;
        let oldPool = root.rawSavedPool ? root.rawSavedPool.slice() : [];
        let removeIdx = -1;
        for (let i = 0; i < oldPool.length; i++) {
            if (oldPool[i] && oldPool[i].id === root.deletingCardId) {
                removeIdx = i;
                break;
            }
        }
        if (removeIdx < 0 && root.deletingRawIndex >= 0 && root.deletingRawIndex < oldPool.length) {
            removeIdx = root.deletingRawIndex;
        }
        if (removeIdx < 0) {
            root.reloadSearch(1);
            return;
        }

        let nextPool = oldPool.slice();
        nextPool.splice(removeIdx, 1);
        root.rawSavedPool = nextPool;
        root.rawSavedCount = nextPool.length;
        root.wallpapersPool = nextPool;

        if (nextPool.length === 0) {
            root.wallpapersList = [];
            root.selectedIndex = 0;
            root.virtualSavedIndex = 0;
            wallpapersView.currentIndex = 0;
            return;
        }

        // Seleciona a próxima imagem com índice maior (ou a anterior caso fosse a última), evitando voltar ao índice 0
        let nextRawIdx = (removeIdx < nextPool.length) ? removeIdx : (nextPool.length - 1);
        root.selectedIndex = nextRawIdx;

        if (nextPool.length >= 2) {
            let circular = [];
            for (let r = 0; r < 5; r++) {
                circular = circular.concat(nextPool);
            }
            root.wallpapersList = circular;
            root.virtualSavedIndex = 2 * nextPool.length + nextRawIdx;
            let keepVirtualIdx = root.virtualSavedIndex;
            wallpapersView.currentIndex = keepVirtualIdx;
            wallpapersView.positionViewAtIndex(keepVirtualIdx, ListView.Center);
            Qt.callLater(() => {
                if (root.currentCategory === "saved" && root.virtualSavedIndex === keepVirtualIdx) {
                    wallpapersView.positionViewAtIndex(keepVirtualIdx, ListView.Center);
                }
            });
        } else {
            root.wallpapersList = nextPool;
            root.virtualSavedIndex = 0;
            wallpapersView.currentIndex = 0;
            wallpapersView.positionViewAtIndex(0, ListView.Center);
        }
    }

    function applySelected(isPermanent, customName) {
        if (root.isDeleteAnimating || !root.selectedItem || !root.selectedItem.full_url) return;
        let it = root.selectedItem;
        let isPermanentCard = (root.currentCategory === "saved" && !Boolean(it.is_temp));

        // Se já estiver salva permanentemente em saved/, não cria cópia duplicada
        if (isPermanentCard && isPermanent) {
            return;
        }

        // Se pediu para salvar permanente (online ou temporária atual em /tmp) e ainda não tem nome, abre o modal
        if (isPermanent && !customName && !isPermanentCard) {
            root.openSaveModal(it);
            return;
        }

        root.pendingActionTargetKey = String(it.id || it.full_url || "");
        let targetId = it.temp_id || it.id || "";

        let cmd = [
            Theme.binDir + "/qs-wallpaper",
            (isPermanent && !isPermanentCard) ? "set-permanent" : "set-temp",
            it.full_url,
            targetId
        ];
        if (isPermanent && customName && !isPermanentCard) {
            cmd.push(customName);
        }

        actionProc.command = cmd;
        actionProc.running = true;
    }

    Timer {
        id: debounceTimer
        interval: 350
        repeat: false
        onTriggered: {
            root.reloadSearch(1);
        }
    }

    // Processo C de busca
    Process {
        id: searchProc
        stdout: SplitParser {
            onRead: data => {
                root.isLoading = false;
                let trimmed = data.trim();
                if (trimmed.length > 0) {
                    try {
                        let parsed = JSON.parse(trimmed);
                        root.currentPage = parsed.page || root.currentPage;
                        root.lastPage = parsed.last_page || 1;
                        let incoming = parsed.wallpapers || [];

                        if (root.currentPage === 1) {
                            root.hasPendingAdvance = false;
                            root.wallpapersPool = incoming;

                            let targetIdx = 0;
                            if (root.targetSelectionName && root.targetSelectionName.length > 0) {
                                for (let i = 0; i < incoming.length; i++) {
                                    if (incoming[i].name === root.targetSelectionName ||
                                        incoming[i].id === root.targetSelectionName ||
                                        incoming[i].id.indexOf(root.targetSelectionName) >= 0) {
                                        targetIdx = i;
                                        break;
                                    }
                                }
                                root.targetSelectionName = "";
                            }

                            if (root.currentCategory === "saved") {
                                root.rawSavedPool = incoming;
                                root.rawSavedCount = incoming.length;

                                if (incoming.length >= 2) {
                                    // 5 repetições para carrossel infinito contínuo sem espaços em branco
                                    let circular = [];
                                    for (let r = 0; r < 5; r++) {
                                        circular = circular.concat(incoming);
                                    }
                                    root.wallpapersList = circular;
                                    root.selectedIndex = (incoming.length > 0) ? Math.min(targetIdx, incoming.length - 1) : 0;
                                    root.virtualSavedIndex = 2 * incoming.length + root.selectedIndex;
                                    wallpapersView.currentIndex = root.virtualSavedIndex;
                                    wallpapersView.positionViewAtIndex(root.virtualSavedIndex, ListView.Center);
                                } else {
                                    root.wallpapersList = incoming;
                                    root.selectedIndex = (incoming.length > 0) ? Math.min(targetIdx, incoming.length - 1) : 0;
                                    root.virtualSavedIndex = root.selectedIndex;
                                    wallpapersView.currentIndex = root.selectedIndex;
                                    wallpapersView.positionViewAtIndex(root.selectedIndex, ListView.Center);
                                }
                            } else {
                                root.rawSavedPool = [];
                                root.rawSavedCount = 0;
                                root.wallpapersPool = incoming;
                                root.wallpapersList = incoming;
                                root.selectedIndex = 0;
                                wallpapersView.currentIndex = 0;
                                wallpapersView.positionViewAtIndex(0, ListView.Beginning);
                            }
                        } else {
                            // Deduplica por id para evitar imagens repetidas ao rolar para novas páginas
                            let existingIds = {};
                            for (let i = 0; i < root.wallpapersList.length; i++) {
                                let it = root.wallpapersList[i];
                                if (it && it.id) existingIds[it.id] = true;
                            }
                            let uniqueNewItems = [];
                            for (let j = 0; j < incoming.length; j++) {
                                let it = incoming[j];
                                if (it && it.id && !existingIds[it.id]) {
                                    uniqueNewItems.push(it);
                                    existingIds[it.id] = true;
                                }
                            }
                            if (uniqueNewItems.length > 0) {
                                let savedIndex = root.selectedIndex;
                                let merged = root.wallpapersList.concat(uniqueNewItems);
                                root.wallpapersPool = merged;
                                root.wallpapersList = merged;

                                // Preserva rigidamente a posição de visualização no item atual
                                root.selectedIndex = savedIndex;
                                wallpapersView.currentIndex = savedIndex;
                                wallpapersView.positionViewAtIndex(savedIndex, ListView.Contain);
                                Qt.callLater(() => {
                                    if (root.selectedIndex === savedIndex) {
                                        wallpapersView.positionViewAtIndex(savedIndex, ListView.Contain);
                                    }
                                });

                                if (root.hasPendingAdvance) {
                                    root.hasPendingAdvance = false;
                                    root.moveSelection(1);
                                }
                            } else {
                                root.hasPendingAdvance = false;
                            }
                        }
                    } catch (e) {
                        root.isLoading = false;
                        root.hasPendingAdvance = false;
                    }
                }
                if (!root.isSearchMode && (!searchInput || !searchInput.activeFocus) && !root.isNamingModalOpen) {
                    root.forceActiveFocus();
                }
            }
        }
    }

    // Processo C para ler estado do papel de parede atual (salvo ou temporário em /tmp)
    Process {
        id: currentStateProc
        command: [Theme.binDir + "/qs-wallpaper", "get-current"]
        stdout: SplitParser {
            onRead: data => {
                let trimmed = data.trim();
                try {
                    let res = JSON.parse(trimmed);
                    if (res.status === "ok") {
                        root.activeWallpaperPath = res.path || "";
                        root.activeWallpaperId = res.wall_id || "";
                        root.isActiveWallpaperTemp = Boolean(res.is_temp);
                    }
                } catch(e) {}
            }
        }
    }

    // Processo C para aplicar/salvar papel de parede
    Process {
        id: actionProc
        stdout: SplitParser {
            onRead: data => {
                let trimmed = data.trim();
                try {
                    let res = JSON.parse(trimmed);
                    if (res.status === "ok") {
                        root.activeWallpaperPath = res.path || "";
                        root.activeWallpaperId = res.wall_id || "";
                        root.isActiveWallpaperTemp = Boolean(res.is_temp);

                        if (res.saved && root.currentCategory === "saved") {
                            root.reloadSearch(1);
                        }
                        if (root.pendingActionTargetKey.length > 0) {
                            root.confirmedCardKey = root.pendingActionTargetKey;
                            root.checkTriggerNonce += 1;
                        }
                    } else if (res.message) {
                        console.warn("WallpaperMenuScreen:", res.message);
                    }
                } catch(e) {}
                root.forceActiveFocus();
            }
        }
    }

    // Processo C para excluir papel de parede salvo localmente
    Process {
        id: deleteProc
        stdout: SplitParser {
            onRead: data => {
                let trimmed = data.trim();
                try {
                    let res = JSON.parse(trimmed);
                    if (res.status === "ok") {
                        root.deleteBackendOk = true;
                    } else if (res.message) {
                        console.warn("WallpaperMenuScreen:", res.message);
                    }
                } catch(e) {}
            }
        }
        onExited: {
            if (root.isDeleteAnimating) {
                root.deleteBackendDone = true;
                root.tryFinalizeAnimatedDelete();
            }
        }
    }

    // Processo C para renomear papel de parede salvo localmente
    Process {
        id: renameProc
        stdout: SplitParser {
            onRead: data => {
                let trimmed = data.trim();
                try {
                    let res = JSON.parse(trimmed);
                    if (res.status === "ok") {
                        if (res.filename) {
                            let clean = res.filename.replace(/\.(jpg|jpeg|png|webp)$/i, "");
                            root.targetSelectionName = clean;
                        }
                        root.reloadSearch(1);
                    } else if (res.message) {
                        console.warn("WallpaperMenuScreen:", res.message);
                    }
                } catch(e) {}
                root.forceActiveFocus();
            }
        }
    }

    // ==========================================================
    // 1. Carrossel Horizontal de Imagens (Ocupa toda a largura e altura)
    // ==========================================================
    Item {
        id: carouselContainer
        anchors.fill: parent
        anchors.margins: 10

        WheelHandler {
            target: null
            acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
            onWheel: event => {
                root.handleWheelDelta(event.angleDelta.y, event.angleDelta.x);
            }
        }

        // Indicador de Carregamento / Lista Vazia
        Text {
            anchors.centerIn: parent
            text: root.isLoading && root.wallpapersList.length === 0
                ? ("󰑮 " + I18n.t("loadingWallpapers"))
                : (root.wallpapersList.length === 0 ? ("󰋔 " + I18n.t("noWallpapersFound")) : "")
            font.family: "JetBrainsMono Nerd Font"
            font.pixelSize: 11
            color: Theme.muted
            visible: root.wallpapersList.length === 0
        }

        ListView {
            id: wallpapersView
            anchors.fill: parent
            orientation: ListView.Horizontal
            spacing: 12
            clip: true
            interactive: false
            model: root.wallpapersList
            currentIndex: (root.currentCategory === "saved") ? root.virtualSavedIndex : root.selectedIndex
            preferredHighlightBegin: (root.currentCategory === "saved") ? (width - 270) / 2 : 0
            preferredHighlightEnd: (root.currentCategory === "saved") ? (width + 270) / 2 : width
            highlightRangeMode: (root.currentCategory === "saved") ? ListView.StrictlyEnforceRange : ListView.NoHighlightRange

            WheelHandler {
                target: null
                acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
                onWheel: event => {
                    root.handleWheelDelta(event.angleDelta.y, event.angleDelta.x);
                }
            }

            delegate: Item {
                id: cardItem
                width: 270
                height: wallpapersView.height

                readonly property bool isCurrentCard: (index === wallpapersView.currentIndex)
                readonly property bool isSavedPermanentCard: (root.currentCategory === "saved") && !Boolean(modelData && modelData.is_temp)
                readonly property bool isBeingDeleted: crumpleStage.isAnimatingLocal
                readonly property bool isUnsavedTempCard: (root.currentCategory === "saved")
                    ? Boolean(modelData && modelData.is_temp === true && root.isActiveWallpaperTemp && modelData.full_url === root.activeWallpaperPath)
                    : Boolean(root.isActiveWallpaperTemp
                        && modelData
                        && ((root.activeWallpaperId.length > 0 && modelData.id === root.activeWallpaperId)
                            || (root.activeWallpaperPath.length > 0 && modelData.full_url === root.activeWallpaperPath)))

                // Destaque na selecionada
                opacity: isBeingDeleted ? 1.0 : (isCurrentCard ? 1.0 : 0.38)
                scale: isBeingDeleted ? 1.0 : (isCurrentCard ? 1.0 : 0.96)

                Behavior on opacity { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                Behavior on scale { NumberAnimation { duration: 220; easing.type: Easing.OutBack; easing.overshoot: 1.08 } }

                // Card arredondado 100% compatível com software e OpenGL (RoundedImage nativo em CPU + sourceSize pré-carregado)
                Rectangle {
                    id: cardShell
                    anchors.fill: parent
                    radius: 14
                    color: cardItem.isBeingDeleted ? "transparent" : (modelData.color || Theme.surface)
                    border.width: cardItem.isBeingDeleted ? 0 : (isCurrentCard ? 1.5 : 1)
                    border.color: isCurrentCard ? Qt.rgba(1, 1, 1, 0.28) : Qt.rgba(1, 1, 1, 0.10)

                    RoundedImage {
                        id: thumbImg
                        anchors.fill: parent
                        anchors.margins: 1
                        radius: 13
                        visible: !cardItem.isBeingDeleted
                        fillMode: Image.PreserveAspectCrop
                        source: modelData.thumb_url || ""
                        sourceSize: Qt.size(280, 170)
                        asynchronous: true
                        cache: true
                    }

                    // Indicativo visual de imagem não baixada (exibido exclusivamente na imagem temporária de wallpaper atual)
                    Rectangle {
                        id: unsavedTempBadge
                        visible: cardItem.isUnsavedTempCard && !cardItem.isBeingDeleted
                        anchors.top: parent.top
                        anchors.left: parent.left
                        anchors.topMargin: 8
                        anchors.leftMargin: 8
                        height: 20
                        width: unsavedBadgeRow.implicitWidth + 12
                        radius: 10
                        z: 24
                        color: Qt.rgba(Theme.bg.r, Theme.bg.g, Theme.bg.b, 0.80)
                        border.width: 1
                        border.color: Qt.rgba(Theme.lock.r, Theme.lock.g, Theme.lock.b, 0.62)

                        Row {
                            id: unsavedBadgeRow
                            anchors.centerIn: parent
                            spacing: 4

                            Text {
                                text: "󰇚"
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 10
                                color: Theme.lock
                                anchors.verticalCenter: parent.verticalCenter
                            }

                            Text {
                                text: I18n.t("unsavedTempBadge")
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 9
                                font.bold: true
                                color: Theme.lock
                                anchors.verticalCenter: parent.verticalCenter
                            }
                        }
                    }

                    // Pequeno check verde animado (traçado progressivo em tempo real e fade out no topo direito da imagem)
                    Item {
                        id: appliedCheckBadge
                        anchors.top: parent.top
                        anchors.right: parent.right
                        anchors.topMargin: 8
                        anchors.rightMargin: 8
                        width: 20
                        height: 20
                        z: 25
                        visible: badgeOpacity > 0.01
                        opacity: badgeOpacity
                        scale: badgeScale

                        property real drawProgress: 0.0
                        property real badgeOpacity: 0.0
                        property real badgeScale: 0.85

                        readonly property string ownCardKey: String((modelData && (modelData.id || modelData.full_url)) || "")

                        onDrawProgressChanged: {
                            if (visible) appliedCheckCanvas.requestPaint();
                        }
                        onVisibleChanged: {
                            if (visible) appliedCheckCanvas.requestPaint();
                        }

                        function triggerDraw(): void {
                            checkRevealAnim.restart();
                        }

                        Rectangle {
                            anchors.fill: parent
                            radius: 10
                            color: Qt.rgba(0.05, 0.09, 0.06, 0.72)
                            border.width: 0
                        }

                        Canvas {
                            id: appliedCheckCanvas
                            anchors.fill: parent
                            renderTarget: Canvas.Image

                            onPaint: {
                                let ctx = getContext("2d");
                                ctx.clearRect(0, 0, width, height);
                                let p = Math.max(0.0, Math.min(1.0, appliedCheckBadge.drawProgress));
                                if (p <= 0.005) return;

                                let ax = 5.2;
                                let ay = 10.5;
                                let bx = 8.6;
                                let by = 13.9;
                                let cx = 14.9;
                                let cy = 6.4;
                                let split = 0.34;

                                ctx.beginPath();
                                ctx.moveTo(ax, ay);
                                if (p <= split) {
                                    let t = p / split;
                                    ctx.lineTo(ax + (bx - ax) * t, ay + (by - ay) * t);
                                } else {
                                    let t = (p - split) / (1.0 - split);
                                    ctx.lineTo(bx, by);
                                    ctx.lineTo(bx + (cx - bx) * t, by + (cy - by) * t);
                                }
                                ctx.strokeStyle = "#4ade80";
                                ctx.lineWidth = 2.1;
                                ctx.lineCap = "round";
                                ctx.lineJoin = "round";
                                ctx.stroke();
                            }
                        }

                        SequentialAnimation {
                            id: checkRevealAnim
                            ScriptAction {
                                script: {
                                    appliedCheckBadge.drawProgress = 0.0;
                                    appliedCheckBadge.badgeOpacity = 0.0;
                                    appliedCheckBadge.badgeScale = 0.85;
                                }
                            }
                            ParallelAnimation {
                                NumberAnimation {
                                    target: appliedCheckBadge
                                    property: "badgeOpacity"
                                    from: 0.0
                                    to: 1.0
                                    duration: 120
                                    easing.type: Easing.OutCubic
                                }
                                NumberAnimation {
                                    target: appliedCheckBadge
                                    property: "badgeScale"
                                    from: 0.85
                                    to: 1.0
                                    duration: 160
                                    easing.type: Easing.OutBack
                                }
                            }
                            NumberAnimation {
                                target: appliedCheckBadge
                                property: "drawProgress"
                                from: 0.0
                                to: 1.0
                                duration: 320
                                easing.type: Easing.OutCubic
                            }
                            PauseAnimation { duration: 700 }
                            ParallelAnimation {
                                NumberAnimation {
                                    target: appliedCheckBadge
                                    property: "badgeOpacity"
                                    from: 1.0
                                    to: 0.0
                                    duration: 280
                                    easing.type: Easing.OutCubic
                                }
                                NumberAnimation {
                                    target: appliedCheckBadge
                                    property: "badgeScale"
                                    from: 1.0
                                    to: 0.88
                                    duration: 280
                                    easing.type: Easing.OutCubic
                                }
                            }
                        }

                        Connections {
                            target: root
                            function onCheckTriggerNonceChanged() {
                                if (appliedCheckBadge.ownCardKey.length > 0
                                    && appliedCheckBadge.ownCardKey === root.confirmedCardKey
                                    && cardItem.isCurrentCard) {
                                    appliedCheckBadge.triggerDraw();
                                }
                            }
                        }
                    }

                    // Clique direto na imagem aplica o wallpaper imediatamente (sem botão dedicado)
                    MouseArea {
                        id: cardApplyArea
                        anchors.fill: parent
                        z: 5
                        cursorShape: Qt.PointingHandCursor
                        onWheel: event => {
                            root.handleWheelDelta(event.angleDelta.y, event.angleDelta.x);
                        }
                        onClicked: {
                            if (root.currentCategory === "saved") {
                                root.virtualSavedIndex = index;
                                let rawTotal = root.rawSavedCount;
                                root.selectedIndex = (rawTotal > 0) ? ((index % rawTotal + rawTotal) % rawTotal) : 0;
                                wallpapersView.currentIndex = index;
                                wallpapersView.positionViewAtIndex(index, ListView.Center);
                            } else {
                                root.selectedIndex = index;
                                wallpapersView.currentIndex = index;
                                wallpapersView.positionViewAtIndex(index, ListView.Contain);
                            }
                            root.forceActiveFocus();
                            root.applySelected(false);
                        }
                    }

                    // Barra Liquid-Glass inferior: caixa de texto inline para renomear + lixeira sob hover
                    Rectangle {
                        id: glassActionBar
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.bottom: parent.bottom
                        anchors.margins: 6
                        height: 32
                        radius: 9
                        z: 20

                        // Estética iPhone Liquid-Glass
                        color: Qt.rgba(Theme.bg.r, Theme.bg.g, Theme.bg.b, 0.88)
                        border.width: 1
                        border.color: inlineNameInput.activeFocus ? Theme.accent : Qt.rgba(1, 1, 1, 0.22)

                        readonly property bool isCardActive: !cardItem.isBeingDeleted && (isCurrentCard || cardHover.hovered || inlineNameInput.activeFocus)
                        readonly property bool showSideAction: (cardHover.hovered || glassBarHover.hovered || btnSecHover.hovered)
                        visible: opacity > 0.01
                        opacity: isCardActive ? 1.0 : 0.0

                        Behavior on opacity {
                            NumberAnimation { duration: 160; easing.type: Easing.OutCubic }
                        }
                        Behavior on border.color {
                            ColorAnimation { duration: 120 }
                        }

                        // Absorve cliques nas margens da barra para não disparar aplicação da imagem abaixo
                        MouseArea {
                            anchors.fill: parent
                            z: 0
                            onPressed: mouse => { mouse.accepted = true; }
                            onClicked: mouse => { mouse.accepted = true; }
                        }

                        HoverHandler { id: glassBarHover }

                        // Caixa de texto do nome (editável inline para imagens salvas)
                        Rectangle {
                            id: inlineNameBox
                            anchors.left: parent.left
                            anchors.leftMargin: 4
                            anchors.right: sideActionBtn.left
                            anchors.rightMargin: glassActionBar.showSideAction ? 4 : 0
                            anchors.verticalCenter: parent.verticalCenter
                            height: 24
                            radius: 6
                            z: 2
                            color: cardItem.isSavedPermanentCard
                                ? (inlineNameInput.activeFocus
                                    ? Qt.rgba(Theme.bg.r, Theme.bg.g, Theme.bg.b, 0.72)
                                    : (nameBoxHover.hovered ? Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.15) : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.09)))
                                : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.08)
                            border.width: 1
                            border.color: inlineNameInput.activeFocus
                                ? Theme.accent
                                : ((cardItem.isSavedPermanentCard && nameBoxHover.hovered)
                                    ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.48)
                                    : Qt.rgba(1, 1, 1, 0.14))

                            Behavior on color { ColorAnimation { duration: 120 } }
                            Behavior on border.color { ColorAnimation { duration: 120 } }

                            HoverHandler { id: nameBoxHover }

                            TextInput {
                                id: inlineNameInput
                                anchors.fill: parent
                                anchors.leftMargin: 7
                                anchors.rightMargin: 7
                                verticalAlignment: TextInput.AlignVCenter
                                horizontalAlignment: inlineNameInput.activeFocus ? TextInput.AlignLeft : TextInput.AlignHCenter
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 10
                                font.bold: true
                                color: Theme.fg
                                selectionColor: Theme.accent
                                selectedTextColor: Theme.bg
                                clip: true
                                selectByMouse: true
                                enabled: cardItem.isSavedPermanentCard
                                readOnly: !cardItem.isSavedPermanentCard

                                readonly property string canonicalDisplayName: root.getItemDisplayName(modelData)
                                property bool isFocusedSelf: false
                                property bool wasCanceled: false

                                function setFocusedTracker(active): void {
                                    if (isFocusedSelf === active) return;
                                    isFocusedSelf = active;
                                    root.focusedCardInputCount = Math.max(0, root.focusedCardInputCount + (active ? 1 : -1));
                                }

                                function commitInlineRename(): void {
                                    if (!cardItem.isSavedPermanentCard || !modelData || !modelData.id) return;
                                    let trimmed = text.trim();
                                    if (trimmed.length === 0 || trimmed === canonicalDisplayName) {
                                        text = canonicalDisplayName;
                                        return;
                                    }
                                    root.renameItem(modelData, trimmed);
                                }

                                Component.onCompleted: {
                                    text = canonicalDisplayName;
                                }

                                Component.onDestruction: {
                                    setFocusedTracker(false);
                                }

                                onCanonicalDisplayNameChanged: {
                                    if (!activeFocus) {
                                        text = canonicalDisplayName;
                                    }
                                }

                                onActiveFocusChanged: {
                                    setFocusedTracker(activeFocus);
                                    if (activeFocus) {
                                        wasCanceled = false;
                                        if (root.currentCategory === "saved") {
                                            root.virtualSavedIndex = index;
                                            let rawTotal = root.rawSavedCount;
                                            root.selectedIndex = (rawTotal > 0) ? ((index % rawTotal + rawTotal) % rawTotal) : 0;
                                            wallpapersView.currentIndex = index;
                                            wallpapersView.positionViewAtIndex(index, ListView.Center);
                                        }
                                    } else {
                                        if (wasCanceled) {
                                            wasCanceled = false;
                                            text = canonicalDisplayName;
                                        } else {
                                            commitInlineRename();
                                        }
                                    }
                                }

                                Keys.onPressed: event => {
                                    if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                                        event.accepted = true;
                                        commitInlineRename();
                                        root.forceActiveFocus();
                                    } else if (event.key === Qt.Key_Escape) {
                                        event.accepted = true;
                                        wasCanceled = true;
                                        text = canonicalDisplayName;
                                        root.forceActiveFocus();
                                    } else if (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab) {
                                        event.accepted = true;
                                        commitInlineRename();
                                        root.forceActiveFocus();
                                    }
                                }

                                Connections {
                                    target: root
                                    function onInlineRenameFocusRequested(targetIndex) {
                                        if (index === targetIndex && cardItem.isSavedPermanentCard && inlineNameInput) {
                                            inlineNameInput.forceActiveFocus();
                                            inlineNameInput.selectAll();
                                        }
                                    }
                                }
                            }

                            // Exibição somente-leitura para categorias online ou temporária (permite clicar no nome)
                            Text {
                                visible: !cardItem.isSavedPermanentCard
                                anchors.fill: parent
                                anchors.leftMargin: 7
                                anchors.rightMargin: 7
                                verticalAlignment: Text.AlignVCenter
                                horizontalAlignment: Text.AlignHCenter
                                text: inlineNameInput.canonicalDisplayName
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 10
                                font.bold: true
                                color: Theme.fg
                                elide: Text.ElideRight
                            }
                        }

                        // Botão lateral (ao lado do nome, surge apenas ao posicionar o cursor sobre o card):
                        // Se imagem permanente salva: EXCLUIR (ícone de lixeira 󰆴 em Theme.dangerRed)
                        // Se online ou temporária atual: SALVAR (ícone de disquete 󰆓)
                        Rectangle {
                            id: sideActionBtn
                            anchors.right: parent.right
                            anchors.rightMargin: glassActionBar.showSideAction ? 4 : 0
                            anchors.verticalCenter: parent.verticalCenter
                            width: glassActionBar.showSideAction ? 24 : 0
                            height: 24
                            radius: 6
                            z: 2
                            clip: true
                            opacity: glassActionBar.showSideAction ? 1.0 : 0.0
                            visible: width > 1
                            color: cardItem.isSavedPermanentCard
                                ? (btnSecHover.hovered ? Qt.rgba(Theme.dangerRed.r, Theme.dangerRed.g, Theme.dangerRed.b, 0.40) : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.14))
                                : (btnSecHover.hovered ? Qt.rgba(Theme.reboot.r, Theme.reboot.g, Theme.reboot.b, 0.35) : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.14))
                            border.width: 1
                            border.color: cardItem.isSavedPermanentCard
                                ? (btnSecHover.hovered ? Theme.dangerRed : Qt.rgba(1, 1, 1, 0.12))
                                : (btnSecHover.hovered ? Theme.reboot : Qt.rgba(1, 1, 1, 0.12))

                            Behavior on width { NumberAnimation { duration: 150; easing.type: Easing.OutCubic } }
                            Behavior on opacity { NumberAnimation { duration: 140 } }
                            Behavior on color { ColorAnimation { duration: 120 } }

                            Text {
                                anchors.centerIn: parent
                                text: cardItem.isSavedPermanentCard ? "󰆴" : "󰆓"
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 11
                                color: cardItem.isSavedPermanentCard
                                    ? (btnSecHover.hovered ? Theme.dangerRed : Theme.fg)
                                    : (btnSecHover.hovered ? Theme.reboot : Theme.fg)
                            }

                            HoverHandler { id: btnSecHover }
                            MouseArea {
                                anchors.fill: parent
                                enabled: glassActionBar.showSideAction
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    let resolvedRawIdx = index;
                                    if (root.currentCategory === "saved") {
                                        root.virtualSavedIndex = index;
                                        let rawTotal = root.rawSavedCount;
                                        resolvedRawIdx = (rawTotal > 0) ? ((index % rawTotal + rawTotal) % rawTotal) : 0;
                                        root.selectedIndex = resolvedRawIdx;
                                    } else {
                                        root.selectedIndex = index;
                                    }
                                    if (cardItem.isSavedPermanentCard) {
                                        root.deleteItem(modelData, resolvedRawIdx, index);
                                    } else {
                                        root.openSaveModal(modelData);
                                    }
                                }
                            }
                        }
                    }
                }

                // HoverHandler geral do card para revelar a barra e o botão lateral sob o cursor
                HoverHandler {
                    id: cardHover
                }

                // Animação de exclusão: amassa a própria imagem em 9 facetas 3D de papel e derruba na lixeira
                Item {
                    id: crumpleStage
                    anchors.fill: parent
                    z: 45
                    visible: isAnimatingLocal

                    property bool isAnimatingLocal: false
                    property real crumpleProgress: 0.0
                    property real bundleScale: 1.0
                    property real bundleY: 0.0
                    property real bundleRot: 0.0
                    property real bundleOpacity: 1.0
                    property real trashOpacity: 0.0
                    property real trashScale: 0.72

                    readonly property var crumpleFacets: [
                        { row: 0, col: 0, tx: 34,  ty: 24,  rz: -24, rx: 1.0,  ry: 0.7,  fold: 48,  shrink: 0.34, hi: false, zOrd: 3 },
                        { row: 0, col: 1, tx: -3,  ty: 28,  rz: 14,  rx: 1.0,  ry: 0.2,  fold: -44, shrink: 0.28, hi: true,  zOrd: 5 },
                        { row: 0, col: 2, tx: -36, ty: 22,  rz: 28,  rx: 0.9,  ry: -0.8, fold: 52,  shrink: 0.36, hi: false, zOrd: 4 },
                        { row: 1, col: 0, tx: 32,  ty: -4,  rz: 18,  rx: 0.3,  ry: 1.0,  fold: -46, shrink: 0.30, hi: true,  zOrd: 6 },
                        { row: 1, col: 1, tx: 2,   ty: 3,   rz: -11, rx: 0.6,  ry: 0.5,  fold: 24,  shrink: 0.18, hi: false, zOrd: 9 },
                        { row: 1, col: 2, tx: -30, ty: 5,   rz: -22, rx: 0.2,  ry: -1.0, fold: 45,  shrink: 0.31, hi: true,  zOrd: 7 },
                        { row: 2, col: 0, tx: 30,  ty: -26, rz: 26,  rx: -1.0, ry: 0.6,  fold: -50, shrink: 0.35, hi: true,  zOrd: 2 },
                        { row: 2, col: 1, tx: 4,   ty: -24, rz: -16, rx: -1.0, ry: -0.2, fold: 42,  shrink: 0.29, hi: false, zOrd: 8 },
                        { row: 2, col: 2, tx: -32, ty: -28, rz: -30, rx: -0.8, ry: -0.9, fold: -54, shrink: 0.38, hi: false, zOrd: 1 }
                    ]

                    // Lixeira receptora na base inferior central do espaço da imagem
                    Item {
                        anchors.horizontalCenter: parent.horizontalCenter
                        anchors.bottom: parent.bottom
                        anchors.bottomMargin: 8
                        width: 28
                        height: 28
                        z: 2
                        opacity: crumpleStage.trashOpacity
                        scale: crumpleStage.trashScale

                        Rectangle {
                            anchors.fill: parent
                            radius: 14
                            color: Qt.rgba(Theme.bg.r, Theme.bg.g, Theme.bg.b, 0.86)
                            border.width: 0
                        }

                        Text {
                            anchors.centerIn: parent
                            text: "󰆴"
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 16
                            color: Theme.dangerRed
                        }
                    }

                    // Bola de papel formada pelas 9 facetas recortadas da própria imagem
                    Item {
                        id: crumpleBundle
                        width: parent.width
                        height: parent.height
                        x: 0
                        y: crumpleStage.bundleY
                        z: 5
                        opacity: crumpleStage.bundleOpacity
                        scale: crumpleStage.bundleScale
                        rotation: crumpleStage.bundleRot
                        transformOrigin: Item.Center

                        Repeater {
                            model: crumpleStage.isAnimatingLocal ? crumpleStage.crumpleFacets : []

                            delegate: Item {
                                required property var modelData
                                readonly property real tileW: crumpleBundle.width / 3.0
                                readonly property real tileH: crumpleBundle.height / 3.0
                                readonly property real baseX: modelData.col * tileW
                                readonly property real baseY: modelData.row * tileH
                                readonly property real p: crumpleStage.crumpleProgress

                                x: baseX + p * modelData.tx
                                y: baseY + p * modelData.ty
                                width: Math.ceil(tileW) + 1
                                height: Math.ceil(tileH) + 1
                                clip: true
                                z: modelData.zOrd
                                rotation: p * modelData.rz
                                scale: 1.0 - p * modelData.shrink

                                transform: Rotation {
                                    origin.x: width * 0.5
                                    origin.y: height * 0.5
                                    axis { x: modelData.rx; y: modelData.ry; z: 0.15 }
                                    angle: p * modelData.fold
                                }

                                Image {
                                    x: -baseX
                                    y: -baseY
                                    width: crumpleBundle.width
                                    height: crumpleBundle.height
                                    fillMode: Image.PreserveAspectCrop
                                    source: thumbImg.source
                                    sourceSize: Qt.size(280, 170)
                                    asynchronous: false
                                    cache: true
                                }

                                // Sombreamento de vinco e dobra do papel amassado
                                Rectangle {
                                    anchors.fill: parent
                                    color: modelData.hi
                                        ? Qt.rgba(1, 1, 1, 0.22 * p)
                                        : Qt.rgba(0, 0, 0, 0.44 * p)
                                    border.width: p > 0.04 ? 1 : 0
                                    border.color: Qt.rgba(0, 0, 0, 0.30 * p)
                                }
                            }
                        }
                    }

                    SequentialAnimation {
                        id: paperCrumpleAnim
                        ScriptAction {
                            script: {
                                crumpleStage.crumpleProgress = 0.0;
                                crumpleStage.bundleScale = 1.0;
                                crumpleStage.bundleY = 0.0;
                                crumpleStage.bundleRot = 0.0;
                                crumpleStage.bundleOpacity = 1.0;
                                crumpleStage.trashOpacity = 0.0;
                                crumpleStage.trashScale = 0.72;
                            }
                        }
                        // Fase 1: Amassa a imagem em facetas 3D e revela a lixeira na base
                        ParallelAnimation {
                            NumberAnimation {
                                target: crumpleStage
                                property: "crumpleProgress"
                                from: 0.0
                                to: 1.0
                                duration: 220
                                easing.type: Easing.OutCubic
                            }
                            NumberAnimation {
                                target: crumpleStage
                                property: "bundleScale"
                                from: 1.0
                                to: 0.42
                                duration: 220
                                easing.type: Easing.OutCubic
                            }
                            NumberAnimation {
                                target: crumpleStage
                                property: "bundleRot"
                                from: 0.0
                                to: -14.0
                                duration: 220
                                easing.type: Easing.OutCubic
                            }
                            NumberAnimation {
                                target: crumpleStage
                                property: "trashOpacity"
                                from: 0.0
                                to: 1.0
                                duration: 150
                                easing.type: Easing.OutCubic
                            }
                            NumberAnimation {
                                target: crumpleStage
                                property: "trashScale"
                                from: 0.72
                                to: 1.0
                                duration: 180
                                easing.type: Easing.OutBack
                            }
                        }
                        // Fase 2: Papel amassado cai dentro da lixeira
                        ParallelAnimation {
                            NumberAnimation {
                                target: crumpleStage
                                property: "bundleY"
                                from: 0.0
                                to: Math.max(48, (crumpleStage.height * 0.5) - 22)
                                duration: 210
                                easing.type: Easing.InQuad
                            }
                            NumberAnimation {
                                target: crumpleStage
                                property: "bundleScale"
                                from: 0.42
                                to: 0.06
                                duration: 210
                                easing.type: Easing.InQuad
                            }
                            NumberAnimation {
                                target: crumpleStage
                                property: "bundleRot"
                                from: -14.0
                                to: 36.0
                                duration: 210
                                easing.type: Easing.InQuad
                            }
                            SequentialAnimation {
                                PauseAnimation { duration: 130 }
                                NumberAnimation {
                                    target: crumpleStage
                                    property: "bundleOpacity"
                                    from: 1.0
                                    to: 0.0
                                    duration: 80
                                    easing.type: Easing.InQuad
                                }
                            }
                        }
                        // Fase 3: Lixeira absorve o impacto com bounce e desaparece
                        SequentialAnimation {
                            NumberAnimation {
                                target: crumpleStage
                                property: "trashScale"
                                from: 1.0
                                to: 1.28
                                duration: 75
                                easing.type: Easing.OutBack
                            }
                            ParallelAnimation {
                                NumberAnimation {
                                    target: crumpleStage
                                    property: "trashScale"
                                    from: 1.28
                                    to: 0.85
                                    duration: 120
                                    easing.type: Easing.InCubic
                                }
                                NumberAnimation {
                                    target: crumpleStage
                                    property: "trashOpacity"
                                    from: 1.0
                                    to: 0.0
                                    duration: 120
                                    easing.type: Easing.OutCubic
                                }
                            }
                        }
                        ScriptAction {
                            script: {
                                crumpleStage.isAnimatingLocal = false;
                                root.markDeleteAnimFinished();
                            }
                        }
                    }

                    Connections {
                        target: root
                        function onCardDeleteAnimRequested(targetViewIndex, targetCardId) {
                            if (index === targetViewIndex && modelData && modelData.id === targetCardId) {
                                crumpleStage.isAnimatingLocal = true;
                                paperCrumpleAnim.restart();
                            }
                        }
                    }
                }
            }
        }

        // Detector de aproximação na borda superior para revelar barra de filtros (hover)
        MouseArea {
            anchors.top: parent.top
            anchors.left: parent.left
            anchors.right: parent.right
            height: 22
            hoverEnabled: true
            z: 9
            onEntered: root.showFiltersTemporarily()
        }
    }

    // ==========================================================
    // 2. Menu de Filtros Flutuante em Vidro Fosco (Centralizado no Topo)
    // ==========================================================
    Rectangle {
        id: floatingFilterBar
        anchors.top: root.top
        anchors.topMargin: 8
        anchors.horizontalCenter: root.horizontalCenter
        z: 80
        height: 32
        width: filterRow.implicitWidth + 20
        radius: 10

        // Superfície Liquid-Glass fosca perfeitamente centralizada
        color: Qt.rgba(Theme.bg.r, Theme.bg.g, Theme.bg.b, 0.90)
        border.width: 1
        border.color: Qt.rgba(1, 1, 1, 0.22)

        opacity: (root.isFiltersVisible && !root.isSearchMode) ? 1.0 : 0.0
        visible: opacity > 0.01

        Behavior on opacity {
            NumberAnimation { duration: 180; easing.type: Easing.OutCubic }
        }

        HoverHandler {
            id: filterHoverArea
            onHoveredChanged: {
                if (hovered) {
                    filterHideTimer.stop();
                } else if (root.activeFilterIndex < 0) {
                    filterHideTimer.restart();
                }
            }
        }

        Row {
            id: filterRow
            anchors.centerIn: parent
            spacing: 8

            // 1. Dropdown Pill Categoria
            Rectangle {
                id: pillCat
                width: pillCatRow.implicitWidth + 18
                height: 24
                radius: 7
                color: (root.activeFilterIndex === 0)
                    ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.28)
                    : (pillCatHover.hovered ? Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.12) : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.06))
                border.width: (root.activeFilterIndex === 0) ? 1.2 : 0
                border.color: Theme.accent

                Behavior on color { ColorAnimation { duration: 120 } }

                Row {
                    id: pillCatRow
                    anchors.centerIn: parent
                    spacing: 5

                    Text {
                        text: root.getActiveCategory().icon
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 9
                        color: (root.activeFilterIndex === 0) ? Theme.accent : Theme.muted
                    }
                    Text {
                        text: I18n.t("category") + ": " + root.getActiveCategory().label
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 8
                        font.bold: true
                        color: (root.activeFilterIndex === 0) ? Theme.accent : Theme.fg
                    }
                    Text {
                        text: root.activeFilterIndex === 0 ? "" : ""
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 7
                        color: (root.activeFilterIndex === 0) ? Theme.accent : Theme.muted
                    }
                }

                HoverHandler { id: pillCatHover }
                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        if (root.activeFilterIndex === 0) root.closeFilters();
                        else root.openFilter(0);
                    }
                }
            }

            // 2. Dropdown Pill Autoria
            Rectangle {
                id: pillAut
                visible: root.currentCategory !== "saved"
                width: pillAutRow.implicitWidth + 18
                height: 24
                radius: 7
                color: (root.activeFilterIndex === 1)
                    ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.28)
                    : (pillAutHover.hovered ? Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.12) : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.06))
                border.width: (root.activeFilterIndex === 1) ? 1.2 : 0
                border.color: Theme.accent

                Behavior on color { ColorAnimation { duration: 120 } }

                Row {
                    id: pillAutRow
                    anchors.centerIn: parent
                    spacing: 5

                    Text {
                        text: root.getActiveAutoria().icon
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 9
                        color: (root.activeFilterIndex === 1) ? Theme.accent : Theme.muted
                    }
                    Text {
                        text: I18n.t("authorship") + ": " + root.getActiveAutoria().label
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 8
                        font.bold: true
                        color: (root.activeFilterIndex === 1) ? Theme.accent : Theme.fg
                    }
                    Text {
                        text: root.activeFilterIndex === 1 ? "" : ""
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 7
                        color: (root.activeFilterIndex === 1) ? Theme.accent : Theme.muted
                    }
                }

                HoverHandler { id: pillAutHover }
                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        if (root.activeFilterIndex === 1) root.closeFilters();
                        else root.openFilter(1);
                    }
                }
            }

            // 3. Dropdown Pill Ordenação (se online)
            Rectangle {
                id: pillSort
                visible: root.currentCategory !== "saved"
                width: pillSortRow.implicitWidth + 18
                height: 24
                radius: 7
                color: (root.activeFilterIndex === 2)
                    ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.28)
                    : (pillSortHover.hovered ? Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.12) : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.06))
                border.width: (root.activeFilterIndex === 2) ? 1.2 : 0
                border.color: Theme.accent

                Behavior on color { ColorAnimation { duration: 120 } }

                Row {
                    id: pillSortRow
                    anchors.centerIn: parent
                    spacing: 5

                    Text {
                        text: root.getActiveSort().icon
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 9
                        color: (root.activeFilterIndex === 2) ? Theme.accent : Theme.muted
                    }
                    Text {
                        text: I18n.t("sorting") + ": " + root.getActiveSort().label
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 8
                        font.bold: true
                        color: (root.activeFilterIndex === 2) ? Theme.accent : Theme.fg
                    }
                    Text {
                        text: root.activeFilterIndex === 2 ? "" : ""
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 7
                        color: (root.activeFilterIndex === 2) ? Theme.accent : Theme.muted
                    }
                }

                HoverHandler { id: pillSortHover }
                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        if (root.activeFilterIndex === 2) root.closeFilters();
                        else root.openFilter(2);
                    }
                }
            }

            // 4. Botão Pill de Busca
            Rectangle {
                id: pillSearch
                width: pillSearchRow.implicitWidth + 18
                height: 24
                radius: 7
                color: pillSearchHover.hovered ? Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.12) : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.06)
                border.width: root.searchQuery ? 1.2 : 0
                border.color: Theme.accent

                Behavior on color { ColorAnimation { duration: 120 } }

                Row {
                    id: pillSearchRow
                    anchors.centerIn: parent
                    spacing: 5

                    Text {
                        text: "󰍉"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 9
                        color: root.searchQuery ? Theme.accent : Theme.muted
                    }
                    Text {
                        text: root.searchQuery ? root.searchQuery : I18n.t("search")
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 8
                        font.bold: true
                        color: root.searchQuery ? Theme.accent : Theme.fg
                        elide: Text.ElideRight
                        maximumLineCount: 1
                    }
                }

                HoverHandler { id: pillSearchHover }
                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        root.isFiltersVisible = false;
                        root.isSearchMode = true;
                        if (searchInput) {
                            searchInput.forceActiveFocus();
                        }
                    }
                }
            }
        }
    }

    // ==========================================================
    // 3. Barra de Busca Flutuante Dedicada (Abre Sozinha no Topo)
    // ==========================================================
    Rectangle {
        id: floatingSearchBar
        anchors.top: root.top
        anchors.topMargin: 8
        anchors.horizontalCenter: root.horizontalCenter
        z: 85
        height: 32
        width: 380
        radius: 10

        // Superfície Liquid-Glass fosca perfeitamente centralizada
        color: Qt.rgba(Theme.bg.r, Theme.bg.g, Theme.bg.b, 0.92)
        border.width: (searchInput && searchInput.activeFocus) ? 1.4 : 1.0
        border.color: (searchInput && searchInput.activeFocus)
            ? Theme.accent
            : Qt.rgba(1, 1, 1, 0.22)

        opacity: root.isSearchMode ? 1.0 : 0.0
        visible: opacity > 0.01

        Behavior on opacity { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
        Behavior on border.color { ColorAnimation { duration: 150 } }

        Row {
            id: searchContentRow
            anchors.fill: parent
            anchors.leftMargin: 10
            anchors.rightMargin: 10
            spacing: 8

            Text {
                text: "󰍉"
                font.family: "JetBrainsMono Nerd Font"
                font.pixelSize: 11
                color: (searchInput && searchInput.activeFocus) ? Theme.accent : Theme.muted
                anchors.verticalCenter: parent.verticalCenter
            }

            TextInput {
                id: searchInput
                height: parent.height
                width: parent.width - 24 - (confirmBadge.visible ? confirmBadge.width + 6 : 0)
                verticalAlignment: TextInput.AlignVCenter
                color: Theme.fg
                font.family: "JetBrainsMono Nerd Font"
                font.pixelSize: 9
                clip: true
                selectByMouse: true

                Text {
                    anchors.fill: parent
                    verticalAlignment: Text.AlignVCenter
                    text: (root.currentCategory === "saved")
                        ? I18n.t("wallpaperSearchPlaceholder")
                        : I18n.t("wallpaperTagSearchPlaceholder")
                    color: Theme.muted
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 9
                    visible: !searchInput.text && !searchInput.activeFocus
                    elide: Text.ElideRight
                }

                onTextChanged: {
                    root.searchQuery = text;
                    debounceTimer.restart();
                }

                Keys.onReturnPressed: event => {
                    event.accepted = true;
                    debounceTimer.stop();
                    root.searchQuery = searchInput.text.trim();
                    root.isSearchMode = false;
                    root.reloadSearch(1);
                    root.forceActiveFocus();
                }
                Keys.onEnterPressed: event => {
                    event.accepted = true;
                    debounceTimer.stop();
                    root.searchQuery = searchInput.text.trim();
                    root.isSearchMode = false;
                    root.reloadSearch(1);
                    root.forceActiveFocus();
                }
                Keys.onEscapePressed: event => {
                    event.accepted = true;
                    if (searchInput.text.length > 0) {
                        searchInput.text = "";
                        root.searchQuery = "";
                        root.reloadSearch(1);
                    }
                    root.isSearchMode = false;
                    root.forceActiveFocus();
                }
                Keys.onDownPressed: event => {
                    event.accepted = true;
                    root.isSearchMode = false;
                    root.forceActiveFocus();
                }
                Keys.onTabPressed: event => {
                    event.accepted = true;
                    root.isSearchMode = false;
                    root.openFilter(0);
                }
                Keys.onBacktabPressed: event => {
                    event.accepted = true;
                    root.isSearchMode = false;
                    root.openFilter(root.currentCategory === "saved" ? 0 : 2);
                }
                Keys.onPressed: event => {
                    if ((event.modifiers & Qt.ControlModifier) && (event.key === Qt.Key_S)) {
                        event.accepted = true;
                        if (root.currentCategory === "saved" && root.selectedItem) {
                            root.focusCurrentCardRename();
                        }
                    }
                }
            }

            Rectangle {
                id: confirmBadge
                anchors.verticalCenter: parent.verticalCenter
                height: 18
                width: confirmRow.implicitWidth + 8
                radius: 4
                color: (searchInput && searchInput.activeFocus)
                    ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.22)
                    : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.08)
                border.width: 1
                border.color: (searchInput && searchInput.activeFocus)
                    ? Theme.accent
                    : Qt.rgba(1, 1, 1, 0.15)
                visible: searchInput.text.length > 0

                Row {
                    id: confirmRow
                    anchors.centerIn: parent
                    spacing: 3
                    Text {
                        text: "󰌑"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 8
                        color: (searchInput && searchInput.activeFocus) ? Theme.accent : Theme.muted
                    }
                    Text {
                        text: "Enter"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 7
                        font.bold: true
                        color: (searchInput && searchInput.activeFocus) ? Theme.accent : Theme.muted
                    }
                }

                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        debounceTimer.stop();
                        root.searchQuery = searchInput.text.trim();
                        root.isSearchMode = false;
                        root.reloadSearch(1);
                        root.forceActiveFocus();
                    }
                }
            }
        }
    }

    // Dismiss overlay invisível quando o dropdown está aberto
    MouseArea {
        anchors.fill: parent
        z: 70
        visible: filterDropdownPanel.isDropdownVisible
        onClicked: root.closeFilters()
    }

    // Dropdown Scroll List flutuante com suporte a rolagem e teclado
    Rectangle {
        id: filterDropdownPanel
        z: 90
        anchors.top: floatingFilterBar.bottom
        anchors.topMargin: 4
        width: 220
        height: Math.min(150, activeItemCount * 25 + 10)
        radius: 10

        x: {
            let targetPill = null;
            if (root.activeFilterIndex === 0) targetPill = pillCat;
            else if (root.activeFilterIndex === 1 && root.currentCategory !== "saved") targetPill = pillAut;
            else if (root.activeFilterIndex === 2 && root.currentCategory !== "saved") targetPill = pillSort;

            if (targetPill) {
                try {
                    let mapped = targetPill.mapToItem(root, 0, 0);
                    let targetX = mapped.x + (targetPill.width / 2) - (width / 2);
                    return Math.max(12, Math.min(root.width - width - 12, targetX));
                } catch (e) {}
            }
            return (root.width - width) / 2;
        }

        color: Qt.rgba(Theme.bg.r, Theme.bg.g, Theme.bg.b, 0.96)
        border.width: 1.2
        border.color: Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.45)

        readonly property bool isDropdownVisible: (root.currentCategory === "saved")
            ? (root.activeFilterIndex === 0)
            : (root.activeFilterIndex >= 0 && root.activeFilterIndex <= 2)
        visible: opacity > 0.01
        opacity: isDropdownVisible ? 1.0 : 0.0
        scale: isDropdownVisible ? 1.0 : 0.94

        Behavior on opacity { NumberAnimation { duration: 140; easing.type: Easing.OutCubic } }
        Behavior on scale { NumberAnimation { duration: 160; easing.type: Easing.OutBack; easing.overshoot: 1.1 } }
        Behavior on x { NumberAnimation { duration: 160; easing.type: Easing.OutCubic } }
        Behavior on height { NumberAnimation { duration: 160; easing.type: Easing.OutCubic } }

        readonly property var activeModel: {
            if (root.activeFilterIndex === 0) return root.categoryOptions;
            if (root.activeFilterIndex === 1 && root.currentCategory !== "saved") return root.autoriaOptions;
            if (root.activeFilterIndex === 2 && root.currentCategory !== "saved") return root.sortOptions;
            return [];
        }

        readonly property int activeItemCount: {
            if (root.activeFilterIndex === 0) return root.categoryOptions.length;
            if (root.activeFilterIndex === 1 && root.currentCategory !== "saved") return root.autoriaOptions.length;
            if (root.activeFilterIndex === 2 && root.currentCategory !== "saved") return root.sortOptions.length;
            return 0;
        }

        readonly property string currentSelectedId: {
            if (root.activeFilterIndex === 0) return root.currentCategory;
            if (root.activeFilterIndex === 1 && root.currentCategory !== "saved") return root.currentAutoria;
            if (root.activeFilterIndex === 2 && root.currentCategory !== "saved") return root.currentSort;
            return "";
        }

        WheelHandler {
            target: dropdownListView
            onWheel: event => {
                if (event.angleDelta.y < 0) {
                    root.moveFilterOption(1);
                } else if (event.angleDelta.y > 0) {
                    root.moveFilterOption(-1);
                }
            }
        }

        ListView {
            id: dropdownListView
            anchors.fill: parent
            anchors.margins: 5
            clip: true
            spacing: 2
            model: filterDropdownPanel.activeModel
            currentIndex: root.highlightedOptionIndex

            onCurrentIndexChanged: {
                positionViewAtIndex(currentIndex, ListView.Contain);
            }

            delegate: Rectangle {
                id: optDelegate
                width: dropdownListView.width
                height: 25
                radius: 6

                readonly property bool isHighlighted: (index === root.highlightedOptionIndex)
                readonly property bool isSelected: (modelData.id === filterDropdownPanel.currentSelectedId)

                color: isHighlighted
                    ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.22)
                    : (optHover.hovered ? Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.08) : "transparent")
                border.width: isHighlighted ? 1 : 0
                border.color: Theme.accent

                Behavior on color { ColorAnimation { duration: 100 } }

                Row {
                    anchors.fill: parent
                    anchors.leftMargin: 8
                    anchors.rightMargin: 8
                    spacing: 8

                    Text {
                        text: modelData.icon || ""
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 10
                        color: optDelegate.isSelected ? Theme.accent : Theme.muted
                        anchors.verticalCenter: parent.verticalCenter
                    }

                    Text {
                        text: modelData.label || ""
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 8
                        font.bold: optDelegate.isSelected
                        color: optDelegate.isSelected ? Theme.accent : Theme.fg
                        anchors.verticalCenter: parent.verticalCenter
                        elide: Text.ElideRight
                        width: parent.width - 45
                    }

                    Item {
                        width: 14
                        height: 14
                        anchors.verticalCenter: parent.verticalCenter

                        Text {
                            anchors.centerIn: parent
                            text: "󰄵"
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 10
                            color: Theme.accent
                            visible: optDelegate.isSelected
                        }
                    }
                }

                HoverHandler {
                    id: optHover
                    onHoveredChanged: {
                        if (hovered) {
                            root.highlightedOptionIndex = index;
                        }
                    }
                }

                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        root.highlightedOptionIndex = index;
                        root.selectHighlightedOption();
                    }
                }
            }
        }
    }

    // ==========================================================
    // 3. Modal Liquid-Glass para Escolher Nome ao Salvar Permanente
    // (Preserva estritamente a extensão original sem alteração)
    // ==========================================================
    Rectangle {
        id: nameModalOverlay
        anchors.fill: parent
        radius: 14
        color: Qt.rgba(0, 0, 0, 0.65)
        visible: opacity > 0.01
        opacity: root.isNamingModalOpen ? 1.0 : 0.0
        z: 100

        Behavior on opacity { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }

        MouseArea {
            anchors.fill: parent
            onClicked: {
                root.isNamingModalOpen = false;
                root.forceActiveFocus();
            }
        }

        Rectangle {
            id: modalDialog
            width: 360
            height: 135
            radius: 16
            anchors.centerIn: parent

            color: Qt.rgba(Theme.bg.r, Theme.bg.g, Theme.bg.b, 0.92)
            border.width: 1.5
            border.color: Qt.rgba(1, 1, 1, 0.22)
            scale: root.isNamingModalOpen ? 1.0 : 0.92

            Behavior on scale { NumberAnimation { duration: 220; easing.type: Easing.OutBack; easing.overshoot: 1.15 } }

            MouseArea {
                anchors.fill: parent
            }

            Column {
                anchors.fill: parent
                anchors.margins: 14
                spacing: 10

                Row {
                    spacing: 6
                    Text {
                        text: root.isRenamingMode ? "󰑕" : "󰆓"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 13
                        color: Theme.accent
                        anchors.verticalCenter: parent.verticalCenter
                    }
                    Text {
                        text: root.isRenamingMode ? I18n.t("renamePromptTitle") : I18n.t("savePromptTitle")
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 11
                        font.bold: true
                        color: Theme.fg
                        anchors.verticalCenter: parent.verticalCenter
                    }
                }

                Rectangle {
                    width: parent.width
                    height: 34
                    radius: 8
                    color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.08)
                    border.width: modalNameInput.activeFocus ? 1.5 : 1
                    border.color: modalNameInput.activeFocus ? Theme.accent : Qt.rgba(1, 1, 1, 0.15)

                    Row {
                        anchors.fill: parent
                        anchors.margins: 4
                        spacing: 6

                        TextInput {
                            id: modalNameInput
                            height: parent.height
                            verticalAlignment: TextInput.AlignVCenter
                            width: parent.width - extPill.width - 6
                            color: Theme.fg
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 11
                            clip: true
                            selectByMouse: true

                            Keys.onReturnPressed: event => {
                                event.accepted = true;
                                root.confirmSaveModal();
                            }
                            Keys.onEnterPressed: event => {
                                event.accepted = true;
                                root.confirmSaveModal();
                            }
                            Keys.onEscapePressed: event => {
                                event.accepted = true;
                                root.isNamingModalOpen = false;
                                root.forceActiveFocus();
                            }
                        }

                        // Extensão fixa inalterável (ex: .jpg, .png)
                        Rectangle {
                            id: extPill
                            height: 24
                            width: extLabel.implicitWidth + 12
                            radius: 5
                            color: Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.20)
                            border.width: 1
                            border.color: Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.40)
                            anchors.verticalCenter: parent.verticalCenter

                            Text {
                                id: extLabel
                                anchors.centerIn: parent
                                text: root.pendingExtension
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 10
                                font.bold: true
                                color: Theme.accent
                            }
                        }
                    }
                }

                Row {
                    width: parent.width
                    height: 28
                    spacing: 8
                    layoutDirection: Qt.RightToLeft

                    Rectangle {
                        width: 90
                        height: 28
                        radius: 7
                        color: btnModalSaveHover.hovered ? Theme.accent : Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.25)
                        border.width: 1
                        border.color: Theme.accent

                        Text {
                            anchors.centerIn: parent
                            text: root.isRenamingMode ? I18n.t("rename") : I18n.t("save")
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 10
                            font.bold: true
                            color: btnModalSaveHover.hovered ? Theme.bg : Theme.accent
                        }

                        HoverHandler { id: btnModalSaveHover }
                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: root.confirmSaveModal()
                        }
                    }

                    Rectangle {
                        width: 80
                        height: 28
                        radius: 7
                        color: btnModalCancelHover.hovered ? Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.16) : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.08)
                        border.width: 1
                        border.color: Qt.rgba(1, 1, 1, 0.12)

                        Text {
                            anchors.centerIn: parent
                            text: I18n.t("cancel")
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 10
                            color: Theme.muted
                        }

                        HoverHandler { id: btnModalCancelHover }
                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                root.isNamingModalOpen = false;
                                root.forceActiveFocus();
                            }
                        }
                    }
                }
            }
        }
    }

    // ==========================================================
    // Captura Global de Teclado no Container
    // ==========================================================
    Keys.onLeftPressed: event => {
        if (root.isNamingModalOpen || root.focusedCardInputCount > 0) return;
        event.accepted = true;
        if (filterDropdownPanel.isDropdownVisible) {
            root.cycleFilter(-1);
        } else {
            root.moveSelection(-1);
        }
    }
    Keys.onRightPressed: event => {
        if (root.isNamingModalOpen || root.focusedCardInputCount > 0) return;
        event.accepted = true;
        if (filterDropdownPanel.isDropdownVisible) {
            root.cycleFilter(1);
        } else {
            root.moveSelection(1);
        }
    }
    Keys.onUpPressed: event => {
        if (root.isNamingModalOpen || root.focusedCardInputCount > 0) return;
        if (filterDropdownPanel.isDropdownVisible) {
            event.accepted = true;
            root.moveFilterOption(-1);
        } else if (root.isSearchMode) {
            event.accepted = true;
            if (searchInput) searchInput.forceActiveFocus();
        }
    }
    Keys.onDownPressed: event => {
        if (root.isNamingModalOpen || root.focusedCardInputCount > 0) return;
        if (filterDropdownPanel.isDropdownVisible) {
            event.accepted = true;
            root.moveFilterOption(1);
        }
    }
    Keys.onTabPressed: event => {
        if (root.isNamingModalOpen || root.focusedCardInputCount > 0) return;
        event.accepted = true;
        if (root.isSearchMode) {
            root.isSearchMode = false;
            root.openFilter(0);
        } else {
            root.cycleFilter(1);
        }
    }
    Keys.onBacktabPressed: event => {
        if (root.isNamingModalOpen || root.focusedCardInputCount > 0) return;
        event.accepted = true;
        if (root.isSearchMode) {
            root.isSearchMode = false;
            root.openFilter(root.currentCategory === "saved" ? 0 : 2);
        } else {
            root.cycleFilter(-1);
        }
    }
    Keys.onReturnPressed: event => {
        if (root.isNamingModalOpen || root.focusedCardInputCount > 0) return;
        event.accepted = true;
        if (filterDropdownPanel.isDropdownVisible) {
            root.selectHighlightedOption();
        } else {
            root.applySelected(false);
        }
    }
    Keys.onEnterPressed: event => {
        if (root.isNamingModalOpen || root.focusedCardInputCount > 0) return;
        event.accepted = true;
        if (filterDropdownPanel.isDropdownVisible) {
            root.selectHighlightedOption();
        } else {
            root.applySelected(false);
        }
    }
    Keys.onEscapePressed: event => {
        if (root.focusedCardInputCount > 0) return;
        event.accepted = true;
        if (root.isNamingModalOpen) {
            root.isNamingModalOpen = false;
            root.forceActiveFocus();
        } else if (filterDropdownPanel.isDropdownVisible || root.activeFilterIndex >= 0) {
            root.closeFilters();
        } else if (root.isSearchMode) {
            if (root.searchQuery.length > 0) {
                root.searchQuery = "";
                if (searchInput) searchInput.text = "";
                root.reloadSearch(1);
            }
            root.isSearchMode = false;
            root.forceActiveFocus();
        } else {
            root.closeRequested();
        }
    }
    Keys.onPressed: event => {
        if (root.isNamingModalOpen || root.focusedCardInputCount > 0) return;
        if ((event.modifiers & Qt.ControlModifier) && (event.key === Qt.Key_S)) {
            event.accepted = true;
            if (root.currentCategory === "saved" && root.selectedItem && !Boolean(root.selectedItem.is_temp)) {
                root.focusCurrentCardRename();
            } else {
                root.applySelected(true);
            }
            return;
        }
        if (filterDropdownPanel.isDropdownVisible) {
            if (event.key === Qt.Key_Space) {
                event.accepted = true;
                root.selectHighlightedOption();
                return;
            }
        }
        if (event.key === Qt.Key_Delete) {
            if (root.currentCategory === "saved" && root.selectedItem && !Boolean(root.selectedItem.is_temp)) {
                event.accepted = true;
                root.deleteItem(root.selectedItem, root.selectedIndex, wallpapersView.currentIndex);
            }
            return;
        }

        if (event.key === Qt.Key_Backspace && root.isSearchMode && searchInput) {
            event.accepted = true;
            if (searchInput.text.length > 0) {
                searchInput.text = searchInput.text.slice(0, -1);
            }
            searchInput.cursorPosition = searchInput.text.length;
            searchInput.forceActiveFocus();
            return;
        }

        // Inicia digitação direta na barra de busca ao pressionar qualquer caractere imprimível
        let isTypingModifier = !(event.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier));
        if (isTypingModifier && event.text && event.text.length > 0
            && event.key !== Qt.Key_Tab && event.key !== Qt.Key_Backtab
            && event.key !== Qt.Key_Return && event.key !== Qt.Key_Enter
            && event.key !== Qt.Key_Space && event.key !== Qt.Key_Escape) {
            event.accepted = true;
            root.isFiltersVisible = false;
            root.activeFilterIndex = -1;
            root.isSearchMode = true;
            if (searchInput) {
                searchInput.text = searchInput.text + event.text;
                searchInput.cursorPosition = searchInput.text.length;
                searchInput.forceActiveFocus();
            }
            return;
        }
    }
}
