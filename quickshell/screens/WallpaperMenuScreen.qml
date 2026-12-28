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

    readonly property int visibleCardCount: 5
    readonly property int cardWidth: 292
    readonly property int cardHeight: 172
    readonly property int cardSpacing: 12
    readonly property int horizontalPadding: 14
    readonly property int headerAreaHeight: 46
    readonly property int bottomPadding: 12
    readonly property int carouselWidth: (visibleCardCount * cardWidth) + ((visibleCardCount - 1) * cardSpacing)

    implicitWidth: carouselWidth + (horizontalPadding * 2)
    implicitHeight: headerAreaHeight + cardHeight + bottomPadding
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

    // Origem da listagem ("saved" = Baixadas, "online" = Online API) e provedor/filtros por site
    property string sourceMode: "saved"
    readonly property bool isSavedMode: root.sourceMode === "saved"
    property string currentSite: "all"
    property var similarSourceItem: null
    readonly property bool isSimilarMode: similarSourceItem !== null
    property bool restoreSavedAfterSimilar: false

    // Filtros unificados (Perfil "Todas" as APIs)
    property string allTheme: ""
    property string allSort: "date_added"
    property string allResolution: ""

    // Filtros específicos: Wallhaven
    property string currentCategory: "all"
    property string wallhavenTheme: ""
    property string currentSort: "date_added"
    property string currentTopRange: "1M"
    property string currentResolution: ""
    property string currentRatio: ""

    // Filtros específicos: Konachan / Yande.re / Safebooru
    property string booruCategory: ""
    property string yandereCategory: ""
    property string booruOrder: ""
    property string safebooruSort: ""
    property string booruResolution: ""

    // Filtros específicos: Picsum
    property string picsumStyle: ""

    // Contador de páginas vazias consecutivas em filtros restritivos
    property int sparsePageRetries: 0

    // Filtros específicos: Wikimedia Commons
    property string wikimediaCategory: "featured"
    property string wikimediaResolution: ""

    // Filtros específicos: Bing (Pesquisa de Imagens ilimitada + Destaque Diário)
    property string bingCategory: "all"
    property string bingMarket: "en-US"
    property string bingResolution: ""

    property string searchQuery: ""

    // Nome alvo para reter foco e seleção após renomeação
    property string targetSelectionName: ""

    // Flag para avançar seleção automaticamente assim que próxima página online carregar
    property bool hasPendingAdvance: false

    // Acumulador de delta para rolagem estável com roda do mouse e trackpad
    property real wheelAccumulated: 0

    // Filtro focado/expandido: -1 = carrossel, 0..N-1 = filtros online, sourceFilterIndex = botão único Online/Baixadas (no fim)
    property int activeFilterIndex: -1
    property int highlightedOptionIndex: 0
    readonly property int sourceFilterIndex: root.isSavedMode ? 0 : root.activeOnlineFilterSpecs.length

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

    // Cópia base sem filtro textual para filtragem instantânea durante a digitação
    property var baseSavedPool: []
    property var baseOnlinePool: []
    property int baseOnlineCurrentPage: 1
    property int baseOnlineLastPage: 1

    // Gestão de carrossel contínuo infinito para imagens baixadas (Saved)
    property var rawSavedPool: []
    property int rawSavedCount: 0
    property int virtualSavedIndex: 0

    // Lista visível no carrossel (carregada item a item conforme navegação)
    property var wallpapersList: []

    ListModel {
        id: wallpapersModel
    }

    function appendNormalizedItem(it) {
        if (!it) return;
        wallpapersModel.append({
            id: String(it.id || ""),
            temp_id: String(it.temp_id || ""),
            name: String(it.name || ""),
            category: String(it.category || ""),
            resolution: String(it.resolution || ""),
            full_url: String(it.full_url || ""),
            thumb_url: String(it.thumb_url || ""),
            color: String(it.color || "#1e1e2e"),
            is_temp: Boolean(it.is_temp),
            is_current: Boolean(it.is_current)
        });
    }

    function rebuildModelFromList(arr) {
        wallpapersModel.clear();
        if (!arr) return;
        for (let i = 0; i < arr.length; i++) {
            appendNormalizedItem(arr[i]);
        }
    }

    // Item atualmente selecionado
    readonly property var selectedItem: {
        if (root.isSavedMode) {
            if (rawSavedPool && rawSavedPool.length > selectedIndex && selectedIndex >= 0) {
                return rawSavedPool[selectedIndex];
            }
        }
        return (wallpapersList && wallpapersList.length > selectedIndex && selectedIndex >= 0)
            ? wallpapersList[selectedIndex]
            : null;
    }

    readonly property var siteOptions: [
        { id: "all",       label: I18n.t("all"), icon: "󰖩" },
        { id: "wallhaven", label: "Wallhaven",   icon: "󰖟" },
        { id: "picsum",    label: "Picsum",      icon: "󰄀" },
        { id: "konachan",  label: "Konachan",    icon: "󰄛" },
        { id: "yandere",   label: "Yande.re",    icon: "󰄛" },
        { id: "safebooru", label: "Safebooru",   icon: "󰋩" },
        { id: "wikimedia", label: "Wikimedia",   icon: "󰖬" },
        { id: "bing",      label: "Bing",        icon: "󰍹" }
    ]

    readonly property var allSortOptions: [
        { id: "date_added", label: I18n.t("latest"), icon: "󰄲" },
        { id: "score",      label: I18n.t("score"),  icon: "󰓅" },
        { id: "random",     label: I18n.t("random"), icon: "󰒝" }
    ]

    readonly property var categoryOptions: [
        { id: "all",           label: I18n.t("all"),          icon: "󰋩" },
        { id: "general",       label: I18n.t("general"),      icon: "󰉍" },
        { id: "anime",         label: I18n.t("anime"),        icon: "󰄛" },
        { id: "people",        label: I18n.t("people"),       icon: "󰉌" },
        { id: "general_anime", label: I18n.t("generalAnime"), icon: "󰋩" }
    ]

    readonly property var wallhavenThemeOptions: [
        { id: "",             label: I18n.t("all"),          icon: "󰋩" },
        { id: "nature",       label: I18n.t("nature"),       icon: "󰌪" },
        { id: "space",        label: I18n.t("space"),        icon: "󰖣" },
        { id: "cyberpunk",    label: I18n.t("cyberpunk"),    icon: "󰚩" },
        { id: "minimal",      label: I18n.t("minimalist"),   icon: "󰝣" },
        { id: "abstract",     label: I18n.t("abstract"),     icon: "󰏘" },
        { id: "cityscape",    label: I18n.t("cityscape"),    icon: "󰳇" },
        { id: "dark",         label: I18n.t("dark"),         icon: "󰖔" },
        { id: "fantasy",      label: I18n.t("fantasy"),      icon: "󰓎" },
        { id: "scifi",        label: I18n.t("scifi"),        icon: "󱓷" },
        { id: "landscape",    label: I18n.t("mountains"),    icon: "󰋩" },
        { id: "ocean",        label: I18n.t("ocean"),        icon: "󰖌" },
        { id: "forest",       label: I18n.t("forest"),       icon: "󰌪" },
        { id: "sunset",       label: I18n.t("sunset"),       icon: "󰖨" },
        { id: "architecture", label: I18n.t("architecture"), icon: "󰳇" },
        { id: "cars",         label: I18n.t("cars"),         icon: "󰄋" },
        { id: "gaming",       label: I18n.t("gaming"),       icon: "󰊗" },
        { id: "pixel art",    label: I18n.t("pixelArt"),     icon: "󰊗" }
    ]

    readonly property var sortOptions: [
        { id: "date_added", label: I18n.t("latest"),    icon: "󰄲" },
        { id: "toplist",    label: I18n.t("toplist"),   icon: "󰓅" },
        { id: "hot",        label: I18n.t("hot"),       icon: "󰈸" },
        { id: "views",      label: I18n.t("views"),     icon: "󰈈" },
        { id: "favorites",  label: I18n.t("favorites"), icon: "󰓆" },
        { id: "random",     label: I18n.t("random"),    icon: "󰒝" },
        { id: "relevance",  label: I18n.t("relevance"), icon: "󰍉" }
    ]

    readonly property var topRangeOptions: [
        { id: "1d", label: I18n.t("range1d"), icon: "󰅐" },
        { id: "3d", label: I18n.t("range3d"), icon: "󰅐" },
        { id: "1w", label: I18n.t("range1w"), icon: "󰅐" },
        { id: "1M", label: I18n.t("range1M"), icon: "󰅐" },
        { id: "3M", label: I18n.t("range3M"), icon: "󰅐" },
        { id: "6M", label: I18n.t("range6M"), icon: "󰅐" },
        { id: "1y", label: I18n.t("range1y"), icon: "󰅐" }
    ]

    readonly property var resolutionOptions: [
        { id: "",          label: I18n.t("any"), icon: "󰍹" },
        { id: "1920x1080", label: "1080p+",      icon: "󰍹" },
        { id: "2560x1440", label: "2K+",         icon: "󰍹" },
        { id: "3840x2160", label: "4K+",         icon: "󰍹" }
    ]

    readonly property var ratioOptions: [
        { id: "",      label: I18n.t("any"), icon: "󰩨" },
        { id: "16x9",  label: "16:9",        icon: "󰩨" },
        { id: "16x10", label: "16:10",       icon: "󰩨" },
        { id: "21x9",  label: "21:9",        icon: "󰩨" },
        { id: "9x16",  label: "9:16",        icon: "󰩨" }
    ]

    readonly property var booruCategoryOptions: [
        { id: "",         label: I18n.t("all"),         icon: "󰋩" },
        { id: "scenery",  label: I18n.t("scenery"),     icon: "󰋩" },
        { id: "sky",      label: I18n.t("sky"),         icon: "󰖐" },
        { id: "sunset",   label: I18n.t("sunset"),      icon: "󰖨" },
        { id: "night",    label: I18n.t("night"),       icon: "󰖔" },
        { id: "moon",     label: I18n.t("moon"),        icon: "󰖔" },
        { id: "city",     label: I18n.t("cityscape"),   icon: "󰳇" },
        { id: "forest",   label: I18n.t("forest"),      icon: "󰌪" },
        { id: "water",    label: I18n.t("water"),       icon: "󰖌" },
        { id: "snow",     label: I18n.t("snow"),        icon: "󰖘" },
        { id: "autumn",   label: I18n.t("autumn"),      icon: "󰌪" },
        { id: "flowers",  label: I18n.t("flowers"),     icon: "󰉊" },
        { id: "original", label: I18n.t("originalCat"), icon: "󰏫" },
        { id: "wings",    label: I18n.t("wings"),       icon: "󰓎" },
        { id: "weapon",   label: I18n.t("weapon"),      icon: "󰓥" }
    ]

    readonly property var yandereCategoryOptions: [
        { id: "",            label: I18n.t("all"),          icon: "󰋩" },
        { id: "wallpaper",   label: I18n.t("wallpaperCat"), icon: "󰍹" },
        { id: "landscape",   label: I18n.t("landscapes"),   icon: "󰋩" },
        { id: "flowers",     label: I18n.t("flowers"),      icon: "󰉊" },
        { id: "tree",        label: I18n.t("trees"),        icon: "󰌪" },
        { id: "wings",       label: I18n.t("wings"),        icon: "󰓎" },
        { id: "dress",       label: I18n.t("dress"),        icon: "󰏫" },
        { id: "weapon",      label: I18n.t("weapon"),       icon: "󰓥" },
        { id: "animal_ears", label: I18n.t("animalEars"),   icon: "󰄛" }
    ]

    readonly property var booruOrderOptions: [
        { id: "",       label: I18n.t("latest"), icon: "󰄲" },
        { id: "score",  label: I18n.t("score"),  icon: "󰓅" },
        { id: "random", label: I18n.t("random"), icon: "󰒝" }
    ]

    readonly property var safebooruSortOptions: [
        { id: "",        label: I18n.t("latest"),  icon: "󰄲" },
        { id: "score",   label: I18n.t("score"),   icon: "󰓅" },
        { id: "updated", label: I18n.t("updated"), icon: "󰑮" }
    ]

    readonly property var safebooruResOptions: [
        { id: "",          label: I18n.t("any"), icon: "󰍹" },
        { id: "1920x1080", label: "1080p+",      icon: "󰍹" },
        { id: "2560x1440", label: "2K+",         icon: "󰍹" }
    ]

    readonly property var wikimediaCategoryOptions: [
        { id: "featured",     label: I18n.t("featured"),     icon: "󰓎" },
        { id: "quality",      label: I18n.t("quality"),      icon: "󰄀" },
        { id: "landscapes",   label: I18n.t("landscapes"),   icon: "󰋩" },
        { id: "mountains",    label: I18n.t("mountains"),    icon: "󰋩" },
        { id: "seascapes",    label: I18n.t("seascapes"),    icon: "󰖌" },
        { id: "forests",      label: I18n.t("forest"),       icon: "󰌪" },
        { id: "waterfalls",   label: I18n.t("waterfalls"),   icon: "󰖌" },
        { id: "lakes",        label: I18n.t("lakes"),        icon: "󰖌" },
        { id: "rivers",       label: I18n.t("rivers"),       icon: "󰖌" },
        { id: "autumn",       label: I18n.t("autumn"),       icon: "󰌪" },
        { id: "sunsets",      label: I18n.t("sunsets"),      icon: "󰖨" },
        { id: "night",        label: I18n.t("nightSky"),     icon: "󰖔" },
        { id: "space",        label: I18n.t("space"),        icon: "󰖣" },
        { id: "galaxies",     label: I18n.t("galaxies"),     icon: "󰖣" },
        { id: "architecture", label: I18n.t("architecture"), icon: "󰳇" }
    ]

    readonly property var bingCategoryOptions: [
        { id: "all",          label: I18n.t("all"),          icon: "󰋩" },
        { id: "nature",       label: I18n.t("nature"),       icon: "󰌪" },
        { id: "space",        label: I18n.t("space"),        icon: "󰖣" },
        { id: "cyberpunk",    label: I18n.t("cyberpunk"),    icon: "󰚩" },
        { id: "minimal",      label: I18n.t("minimalist"),   icon: "󰝣" },
        { id: "abstract",     label: I18n.t("abstract"),     icon: "󰏘" },
        { id: "cityscape",    label: I18n.t("cityscape"),    icon: "󰳇" },
        { id: "dark",         label: I18n.t("dark"),         icon: "󰖔" },
        { id: "anime",        label: I18n.t("anime"),        icon: "󰄛" },
        { id: "mountains",    label: I18n.t("mountains"),    icon: "󰋩" },
        { id: "water",        label: I18n.t("water"),        icon: "󰖌" },
        { id: "forest",       label: I18n.t("forest"),       icon: "󰌪" },
        { id: "sunset",       label: I18n.t("sunset"),       icon: "󰖨" },
        { id: "architecture", label: I18n.t("architecture"), icon: "󰳇" },
        { id: "cars",         label: I18n.t("cars"),         icon: "󰄋" },
        { id: "fantasy",      label: I18n.t("fantasy"),      icon: "󰓎" },
        { id: "neon",         label: I18n.t("neon"),         icon: "󰚩" },
        { id: "daily",        label: I18n.t("daily"),        icon: "󰍹" }
    ]

    readonly property var picsumStyleOptions: [
        { id: "",          label: I18n.t("colorStyle"),     icon: "󰏘" },
        { id: "grayscale", label: I18n.t("grayscaleStyle"), icon: "󰖔" }
    ]

    readonly property var bingMarketOptions: [
        { id: "en-US", label: "Global (en-US)",  icon: "󰖟" },
        { id: "pt-BR", label: "Brasil (pt-BR)",  icon: "󰖟" },
        { id: "ja-JP", label: "Japan (ja-JP)",   icon: "󰖟" },
        { id: "de-DE", label: "Germany (de-DE)", icon: "󰖟" },
        { id: "fr-FR", label: "France (fr-FR)",  icon: "󰖟" },
        { id: "zh-CN", label: "China (zh-CN)",   icon: "󰖟" }
    ]

    readonly property var bingResOptions: [
        { id: "",          label: I18n.t("any"), icon: "󰍹" },
        { id: "1920x1080", label: "1080p+",      icon: "󰍹" },
        { id: "2560x1440", label: "2K+",         icon: "󰍹" },
        { id: "UHD",       label: "4K UHD",      icon: "󰍹" }
    ]

    function findOptionById(options, targetId) {
        for (let i = 0; i < options.length; i++) {
            if (options[i].id === targetId) return options[i];
        }
        return options[0];
    }

    function findOptionIndexById(options, targetId) {
        for (let i = 0; i < options.length; i++) {
            if (options[i].id === targetId) return i;
        }
        return 0;
    }

    readonly property var activeOnlineFilterSpecs: {
        if (root.isSavedMode) return [];

        let siteObj = findOptionById(siteOptions, root.currentSite);
        let specs = [
            {
                key: "site",
                icon: siteObj.icon,
                prefix: I18n.t("providerSite"),
                value: siteObj.label,
                options: siteOptions,
                currentVal: root.currentSite
            }
        ];

        if (root.currentSite === "all") {
            specs.push({
                key: "all_theme",
                icon: findOptionById(wallhavenThemeOptions, root.allTheme).icon,
                prefix: I18n.t("category"),
                value: findOptionById(wallhavenThemeOptions, root.allTheme).label,
                options: wallhavenThemeOptions,
                currentVal: root.allTheme
            });
            specs.push({
                key: "all_sort",
                icon: findOptionById(allSortOptions, root.allSort).icon,
                prefix: I18n.t("sorting"),
                value: findOptionById(allSortOptions, root.allSort).label,
                options: allSortOptions,
                currentVal: root.allSort
            });
            specs.push({
                key: "all_res",
                icon: "󰍹",
                prefix: I18n.t("resolution"),
                value: findOptionById(resolutionOptions, root.allResolution).label,
                options: resolutionOptions,
                currentVal: root.allResolution
            });
        } else if (root.currentSite === "wallhaven") {
            specs.push({
                key: "wh_category",
                icon: findOptionById(categoryOptions, root.currentCategory).icon,
                prefix: I18n.t("category"),
                value: findOptionById(categoryOptions, root.currentCategory).label,
                options: categoryOptions,
                currentVal: root.currentCategory
            });
            specs.push({
                key: "wh_theme",
                icon: findOptionById(wallhavenThemeOptions, root.wallhavenTheme).icon,
                prefix: I18n.t("theme"),
                value: findOptionById(wallhavenThemeOptions, root.wallhavenTheme).label,
                options: wallhavenThemeOptions,
                currentVal: root.wallhavenTheme
            });
            specs.push({
                key: "wh_sort",
                icon: findOptionById(sortOptions, root.currentSort).icon,
                prefix: I18n.t("sorting"),
                value: findOptionById(sortOptions, root.currentSort).label,
                options: sortOptions,
                currentVal: root.currentSort
            });
            if (root.currentSort === "toplist") {
                specs.push({
                    key: "wh_range",
                    icon: "󰅐",
                    prefix: I18n.t("topRange"),
                    value: findOptionById(topRangeOptions, root.currentTopRange).label,
                    options: topRangeOptions,
                    currentVal: root.currentTopRange
                });
            }
            specs.push({
                key: "wh_res",
                icon: "󰍹",
                prefix: I18n.t("resolution"),
                value: findOptionById(resolutionOptions, root.currentResolution).label,
                options: resolutionOptions,
                currentVal: root.currentResolution
            });
            specs.push({
                key: "wh_ratio",
                icon: "󰩨",
                prefix: I18n.t("aspectRatio"),
                value: findOptionById(ratioOptions, root.currentRatio).label,
                options: ratioOptions,
                currentVal: root.currentRatio
            });
        } else if (root.currentSite === "konachan") {
            specs.push({
                key: "booru_cat",
                icon: findOptionById(booruCategoryOptions, root.booruCategory).icon,
                prefix: I18n.t("category"),
                value: findOptionById(booruCategoryOptions, root.booruCategory).label,
                options: booruCategoryOptions,
                currentVal: root.booruCategory
            });
            specs.push({
                key: "booru_order",
                icon: findOptionById(booruOrderOptions, root.booruOrder).icon,
                prefix: I18n.t("sorting"),
                value: findOptionById(booruOrderOptions, root.booruOrder).label,
                options: booruOrderOptions,
                currentVal: root.booruOrder
            });
            specs.push({
                key: "booru_res",
                icon: "󰍹",
                prefix: I18n.t("resolution"),
                value: findOptionById(resolutionOptions, root.booruResolution).label,
                options: resolutionOptions,
                currentVal: root.booruResolution
            });
        } else if (root.currentSite === "yandere") {
            specs.push({
                key: "yd_cat",
                icon: findOptionById(yandereCategoryOptions, root.yandereCategory).icon,
                prefix: I18n.t("category"),
                value: findOptionById(yandereCategoryOptions, root.yandereCategory).label,
                options: yandereCategoryOptions,
                currentVal: root.yandereCategory
            });
            specs.push({
                key: "booru_order",
                icon: findOptionById(booruOrderOptions, root.booruOrder).icon,
                prefix: I18n.t("sorting"),
                value: findOptionById(booruOrderOptions, root.booruOrder).label,
                options: booruOrderOptions,
                currentVal: root.booruOrder
            });
            specs.push({
                key: "booru_res",
                icon: "󰍹",
                prefix: I18n.t("resolution"),
                value: findOptionById(resolutionOptions, root.booruResolution).label,
                options: resolutionOptions,
                currentVal: root.booruResolution
            });
        } else if (root.currentSite === "safebooru") {
            specs.push({
                key: "sb_cat",
                icon: findOptionById(booruCategoryOptions, root.booruCategory).icon,
                prefix: I18n.t("category"),
                value: findOptionById(booruCategoryOptions, root.booruCategory).label,
                options: booruCategoryOptions,
                currentVal: root.booruCategory
            });
            specs.push({
                key: "sb_sort",
                icon: findOptionById(safebooruSortOptions, root.safebooruSort).icon,
                prefix: I18n.t("sorting"),
                value: findOptionById(safebooruSortOptions, root.safebooruSort).label,
                options: safebooruSortOptions,
                currentVal: root.safebooruSort
            });
            specs.push({
                key: "sb_res",
                icon: "󰍹",
                prefix: I18n.t("resolution"),
                value: findOptionById(safebooruResOptions, root.booruResolution).label,
                options: safebooruResOptions,
                currentVal: root.booruResolution
            });
        } else if (root.currentSite === "wikimedia") {
            specs.push({
                key: "wm_cat",
                icon: findOptionById(wikimediaCategoryOptions, root.wikimediaCategory).icon,
                prefix: I18n.t("category"),
                value: findOptionById(wikimediaCategoryOptions, root.wikimediaCategory).label,
                options: wikimediaCategoryOptions,
                currentVal: root.wikimediaCategory
            });
            specs.push({
                key: "wm_res",
                icon: "󰍹",
                prefix: I18n.t("resolution"),
                value: findOptionById(resolutionOptions, root.wikimediaResolution).label,
                options: resolutionOptions,
                currentVal: root.wikimediaResolution
            });
        } else if (root.currentSite === "bing") {
            specs.push({
                key: "bing_cat",
                icon: findOptionById(bingCategoryOptions, root.bingCategory).icon,
                prefix: I18n.t("category"),
                value: findOptionById(bingCategoryOptions, root.bingCategory).label,
                options: bingCategoryOptions,
                currentVal: root.bingCategory
            });
            specs.push({
                key: "bing_mkt",
                icon: "󰖟",
                prefix: I18n.t("region"),
                value: findOptionById(bingMarketOptions, root.bingMarket).label,
                options: bingMarketOptions,
                currentVal: root.bingMarket
            });
            specs.push({
                key: "bing_res",
                icon: "󰍹",
                prefix: I18n.t("resolution"),
                value: findOptionById(bingResOptions, root.bingResolution).label,
                options: bingResOptions,
                currentVal: root.bingResolution
            });
        } else if (root.currentSite === "picsum") {
            specs.push({
                key: "picsum_style",
                icon: findOptionById(picsumStyleOptions, root.picsumStyle).icon,
                prefix: I18n.t("style"),
                value: findOptionById(picsumStyleOptions, root.picsumStyle).label,
                options: picsumStyleOptions,
                currentVal: root.picsumStyle
            });
            specs.push({
                key: "booru_res",
                icon: "󰍹",
                prefix: I18n.t("resolution"),
                value: findOptionById(resolutionOptions, root.booruResolution).label,
                options: resolutionOptions,
                currentVal: root.booruResolution
            });
        }
        return specs;
    }

    function handleWheelDelta(dy, dx) {
        let delta = (Math.abs(dx) > Math.abs(dy)) ? dx : -dy;
        root.wheelAccumulated += delta;
        let threshold = 80;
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

    function setSourceMode(mode) {
        if (root.sourceMode === mode && !root.isSimilarMode) return;
        root.similarSourceItem = null;
        root.restoreSavedAfterSimilar = false;
        root.sourceMode = mode;
        root.activeFilterIndex = -1;
        root.isSearchMode = false;
        root.baseOnlinePool = [];
        root.searchQuery = "";
        if (searchInput) searchInput.text = "";
        root.reloadSearch(1);
        root.forceActiveFocus();
    }

    function startSimilarSearch(it): void {
        if (!it || root.isDeleteAnimating) return;
        root.restoreSavedAfterSimilar = root.isSavedMode;
        root.similarSourceItem = {
            id: String(it.id || ""),
            name: root.getItemDisplayName(it),
            thumb_url: String(it.thumb_url || ""),
            full_url: String(it.full_url || ""),
            category: String(it.category || ""),
            color: String(it.color || "#1e1e2e")
        };
        root.activeFilterIndex = -1;
        root.isSearchMode = false;
        root.baseOnlinePool = [];
        root.searchQuery = "";
        if (searchInput) searchInput.text = "";
        if (root.isSavedMode) {
            root.sourceMode = "online";
        }
        root.forceActiveFocus();
        root.reloadSearch(1);
    }

    function clearSimilarSearch(): void {
        if (!root.isSimilarMode) return;
        let backToSaved = root.restoreSavedAfterSimilar;
        root.similarSourceItem = null;
        root.restoreSavedAfterSimilar = false;
        root.baseOnlinePool = [];
        if (backToSaved) {
            root.sourceMode = "saved";
        }
        root.forceActiveFocus();
        root.reloadSearch(1);
    }

    function normalizeSearchText(raw) {
        return String(raw || "").normalize("NFD").replace(/[\u0300-\u036f]/g, "").toLowerCase();
    }

    function itemMatchesSubstr(it, needle) {
        if (!it) return false;
        if (!needle || needle.length === 0) return true;
        let combined = root.normalizeSearchText(
            (it.name || "") + " " + (it.id || "") + " " + (it.category || "") + " " + (it.resolution || "")
        );
        if (combined.indexOf(needle) >= 0) return true;
        return combined.replace(/[_\-]+/g, " ").indexOf(needle) >= 0;
    }

    function filterItemsBySubstr(pool, query) {
        if (!pool || pool.length === 0) return [];
        let needle = root.normalizeSearchText(query).trim();
        if (needle.length === 0) return pool;

        let out = [];
        for (let i = 0; i < pool.length; i++) {
            if (root.itemMatchesSubstr(pool[i], needle)) {
                out.push(pool[i]);
            }
        }
        return out;
    }

    function applySavedPool(items, targetIdx) {
        let list = items || [];
        root.rawSavedPool = list;
        root.rawSavedCount = list.length;
        root.wallpapersPool = list;

        if (list.length >= 2) {
            let circular = [];
            for (let r = 0; r < 5; r++) {
                circular = circular.concat(list);
            }
            root.wallpapersList = circular;
            root.rebuildModelFromList(circular);
            let safeIdx = Math.max(0, Math.min(targetIdx || 0, list.length - 1));
            root.selectedIndex = safeIdx;
            root.virtualSavedIndex = 2 * list.length + safeIdx;
            wallpapersView.currentIndex = root.virtualSavedIndex;
            wallpapersView.positionViewAtIndex(root.virtualSavedIndex, ListView.Center);
        } else {
            root.wallpapersList = list;
            root.rebuildModelFromList(list);
            root.selectedIndex = 0;
            root.virtualSavedIndex = 0;
            wallpapersView.currentIndex = 0;
            wallpapersView.positionViewAtIndex(0, ListView.Center);
        }
    }

    function applyOnlinePool(items, keepScrollPos) {
        let list = items || [];
        root.rawSavedPool = [];
        root.rawSavedCount = 0;
        root.wallpapersPool = list;
        root.wallpapersList = list;
        root.rebuildModelFromList(list);
        if (!keepScrollPos || root.selectedIndex >= list.length) {
            root.selectedIndex = 0;
            wallpapersView.currentIndex = 0;
            wallpapersView.positionViewAtIndex(0, ListView.Beginning);
        } else {
            let safeIdx = Math.max(0, root.selectedIndex);
            wallpapersView.currentIndex = safeIdx;
            wallpapersView.positionViewAtIndex(safeIdx, ListView.Contain);
        }
    }

    function toggleSourceMode() {
        root.setSourceMode(root.isSavedMode ? "online" : "saved");
    }

    function totalFilterCount() {
        return root.isSavedMode ? 1 : (root.activeOnlineFilterSpecs.length + 1);
    }

    function activeFilterSpec() {
        if (root.isSavedMode || root.activeFilterIndex < 0) return null;
        let specs = root.activeOnlineFilterSpecs;
        return (root.activeFilterIndex >= 0 && root.activeFilterIndex < specs.length)
            ? specs[root.activeFilterIndex]
            : null;
    }

    function openFilter(index) {
        if (root.isSavedMode) {
            root.activeFilterIndex = 0;
            root.forceActiveFocus();
            return;
        }

        let specs = root.activeOnlineFilterSpecs;
        if (index >= specs.length) {
            root.activeFilterIndex = specs.length;
            root.forceActiveFocus();
            return;
        }

        let specIdx = Math.max(0, index);
        root.activeFilterIndex = specIdx;
        let spec = specs[specIdx];
        root.highlightedOptionIndex = findOptionIndexById(spec.options, spec.currentVal);
        root.forceActiveFocus();
    }

    function cycleFilter(step) {
        let total = root.totalFilterCount();
        if (total <= 0) return;
        if (root.activeFilterIndex < 0) {
            root.openFilter(step > 0 ? 0 : (total - 1));
            return;
        }
        let next = Math.max(0, Math.min(total - 1, root.activeFilterIndex + step));
        if (next !== root.activeFilterIndex) {
            root.openFilter(next);
        }
    }

    function closeFilters() {
        root.activeFilterIndex = -1;
        root.isSearchMode = false;
        root.forceActiveFocus();
    }

    function selectHighlightedOption() {
        let spec = root.activeFilterSpec();
        if (!spec || root.highlightedOptionIndex < 0 || root.highlightedOptionIndex >= spec.options.length) return;
        let chosenId = spec.options[root.highlightedOptionIndex].id;

        if (spec.key === "site") {
            root.currentSite = chosenId;
        } else if (spec.key === "all_theme") {
            root.allTheme = chosenId;
        } else if (spec.key === "all_sort") {
            root.allSort = chosenId;
        } else if (spec.key === "all_res") {
            root.allResolution = chosenId;
        } else if (spec.key === "wh_category") {
            root.currentCategory = chosenId;
        } else if (spec.key === "wh_theme") {
            root.wallhavenTheme = chosenId;
        } else if (spec.key === "wh_sort") {
            root.currentSort = chosenId;
        } else if (spec.key === "wh_range") {
            root.currentTopRange = chosenId;
        } else if (spec.key === "wh_res") {
            root.currentResolution = chosenId;
        } else if (spec.key === "wh_ratio") {
            root.currentRatio = chosenId;
        } else if (spec.key === "booru_cat" || spec.key === "sb_cat") {
            root.booruCategory = chosenId;
        } else if (spec.key === "yd_cat") {
            root.yandereCategory = chosenId;
        } else if (spec.key === "picsum_style") {
            root.picsumStyle = chosenId;
        } else if (spec.key === "booru_order") {
            root.booruOrder = chosenId;
        } else if (spec.key === "booru_res" || spec.key === "sb_res") {
            root.booruResolution = chosenId;
        } else if (spec.key === "sb_sort") {
            root.safebooruSort = chosenId;
        } else if (spec.key === "wm_cat") {
            root.wikimediaCategory = chosenId;
        } else if (spec.key === "wm_res") {
            root.wikimediaResolution = chosenId;
        } else if (spec.key === "bing_cat") {
            root.bingCategory = chosenId;
        } else if (spec.key === "bing_mkt") {
            root.bingMarket = chosenId;
        } else if (spec.key === "bing_res") {
            root.bingResolution = chosenId;
        }

        if (spec.key !== "site" && root.isSimilarMode) {
            root.similarSourceItem = null;
            root.restoreSavedAfterSimilar = false;
        }
        root.baseOnlinePool = [];
        root.closeFilters();
        root.reloadSearch(1);
    }

    function moveFilterOption(dir) {
        let model = filterDropdownPanel.activeModel;
        let currentLen = model ? model.length : 0;
        if (currentLen <= 0) return;

        let next = Math.max(0, Math.min(currentLen - 1, root.highlightedOptionIndex + dir));
        root.highlightedOptionIndex = next;
    }

    function reloadSearch(page) {
        if (page > 1) {
            if (root.isLoading || searchProc.running) return;
        } else {
            if (searchProc.running) {
                searchProc.running = false;
            }
        }
        searchProc.hasStreamFinished = false;
        searchProc.hasExited = false;
        searchProc.collectedStdout = "";
        root.isLoading = true;
        if (page === 1) {
            root.currentPage = 1;
            root.sparsePageRetries = 0;
            root.hasPendingAdvance = false;
            let keepExistingWhileSearching = (!root.isSavedMode
                && root.searchQuery.trim().length > 0
                && root.wallpapersList.length > 0);
            if (!keepExistingWhileSearching) {
                root.wallpapersPool = [];
                root.wallpapersList = [];
                wallpapersModel.clear();
                root.rawSavedPool = [];
                root.rawSavedCount = 0;
                root.virtualSavedIndex = 0;
                root.selectedIndex = 0;
            }
        }

        let cmd = [];
        if (!root.isSavedMode && root.isSimilarMode && root.similarSourceItem) {
            let sim = root.similarSourceItem;
            cmd = [
                Theme.binDir + "/qs-wallpaper", "similar",
                "--site", root.currentSite,
                "--id", String(sim.id || ""),
                "--thumb", String(sim.thumb_url || ""),
                "--full", String(sim.full_url || ""),
                "--name", String(sim.name || ""),
                "--color", String(sim.color || "#1e1e2e"),
                "--page", page.toString()
            ];
        } else {
            cmd = [
                Theme.binDir + "/qs-wallpaper", "search",
                "--page", page.toString()
            ];

            if (root.isSavedMode) {
                cmd.push("--category", "saved");
            } else {
                cmd.push("--site", root.currentSite);
                if (root.currentSite === "all") {
                    if (root.allTheme.length > 0) cmd.push("--topic", root.allTheme);
                    cmd.push("--sort", root.allSort);
                    if (root.allResolution.length > 0) cmd.push("--atleast", root.allResolution);
                } else if (root.currentSite === "wallhaven") {
                    cmd.push("--category", root.currentCategory);
                    if (root.wallhavenTheme.length > 0) cmd.push("--topic", root.wallhavenTheme);
                    cmd.push("--sort", root.currentSort);
                    if (root.currentSort === "toplist") cmd.push("--top-range", root.currentTopRange);
                    if (root.currentResolution.length > 0) cmd.push("--atleast", root.currentResolution);
                    if (root.currentRatio.length > 0) cmd.push("--ratios", root.currentRatio);
                } else if (root.currentSite === "konachan") {
                    cmd.push("--category", root.booruCategory.length > 0 ? root.booruCategory : "anime");
                    if (root.booruOrder.length > 0) cmd.push("--sort", root.booruOrder);
                    if (root.booruResolution.length > 0) cmd.push("--atleast", root.booruResolution);
                } else if (root.currentSite === "yandere") {
                    cmd.push("--category", root.yandereCategory.length > 0 ? root.yandereCategory : "anime");
                    if (root.booruOrder.length > 0) cmd.push("--sort", root.booruOrder);
                    if (root.booruResolution.length > 0) cmd.push("--atleast", root.booruResolution);
                } else if (root.currentSite === "safebooru") {
                    cmd.push("--category", root.booruCategory.length > 0 ? root.booruCategory : "anime");
                    if (root.safebooruSort.length > 0) cmd.push("--sort", root.safebooruSort);
                    if (root.booruResolution.length > 0) cmd.push("--atleast", root.booruResolution);
                } else if (root.currentSite === "wikimedia") {
                    cmd.push("--category", root.wikimediaCategory);
                    if (root.wikimediaResolution.length > 0) cmd.push("--atleast", root.wikimediaResolution);
                } else if (root.currentSite === "bing") {
                    cmd.push("--category", root.bingCategory);
                    cmd.push("--mkt", root.bingMarket);
                    if (root.bingResolution.length > 0) cmd.push("--atleast", root.bingResolution);
                } else if (root.currentSite === "picsum") {
                    cmd.push("--category", "general");
                    if (root.picsumStyle.length > 0) cmd.push("--topic", root.picsumStyle);
                    if (root.booruResolution.length > 0) cmd.push("--atleast", root.booruResolution);
                }
            }

            if (!root.isSavedMode && root.searchQuery.trim().length > 0) {
                cmd.push("--query", root.searchQuery.trim());
            }
        }

        searchProc.command = cmd;
        searchProc.running = true;
    }

    function fetchNextPage() {
        if (root.isSavedMode || root.isLoading || root.currentPage >= root.lastPage) return;
        root.reloadSearch(root.currentPage + 1);
    }

    function moveSelection(delta) {
        if (root.isDeleteAnimating || !root.wallpapersList || root.wallpapersList.length === 0) return;

        // 1. Carrossel Contínuo Sem Espaços Vazios para Imagens Baixadas (Saved)
        if (root.isSavedMode) {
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

        // Preload antecipado quando estiver a 20 itens do fim
        if ((total - root.selectedIndex) <= 20 && root.currentPage < root.lastPage) {
            root.fetchNextPage();
        }
    }

    function openSaveModal(it) {
        if (!it || (root.isSavedMode && !Boolean(it.is_temp))) return;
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
        if (!it || !root.isSavedMode || Boolean(it.is_temp)) return;
        root.focusCurrentCardRename();
    }

    function focusCurrentCardRename() {
        if (!root.isSavedMode || !root.selectedItem || Boolean(root.selectedItem.is_temp)) return;
        let targetIdx = root.isSavedMode ? root.virtualSavedIndex : root.selectedIndex;
        root.inlineRenameFocusRequested(targetIdx);
    }

    function confirmSaveModal() {
        if (!root.pendingItemToSave) return;
        let chosenName = modalNameInput.text.trim();
        if (chosenName.length === 0) chosenName = "wallpaper";
        root.isNamingModalOpen = false;
        root.forceActiveFocus();

        if (root.isRenamingMode && root.isSavedMode) {
            root.targetSelectionName = chosenName;
            root.renameItem(root.pendingItemToSave, chosenName);
        } else {
            root.applySelected(true, chosenName);
        }
    }

    function renameItem(it, newName) {
        if (!it || !it.id || !root.isSavedMode || Boolean(it.is_temp)) return;
        let cleaned = String(newName || "").trim();
        if (cleaned.length === 0) return;
        root.targetSelectionName = cleaned;

        renameProc.command = [
            Theme.binDir + "/qs-wallpaper", "rename-saved", it.id, cleaned
        ];
        renameProc.running = true;
    }

    function deleteItem(it, rawIdx, viewIdx) {
        if (root.isDeleteAnimating || !it || !it.id || !root.isSavedMode || Boolean(it.is_temp)) return;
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

    function getItemDisplayName(it) {
        if (!it) return "";
        if (it.name && it.name.length > 0) return it.name;
        if (it.id) {
            let n = it.id.replace(/\.(jpg|jpeg|png|webp)$/i, "");
            return n;
        }
        return "Wallpaper";
    }

    function finalizeDeleteListUpdate(): void {
        if (!root.isSavedMode) return;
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

        if (root.baseSavedPool && root.baseSavedPool.length > 0) {
            let nextBase = [];
            for (let b = 0; b < root.baseSavedPool.length; b++) {
                if (root.baseSavedPool[b] && root.baseSavedPool[b].id !== root.deletingCardId) {
                    nextBase.push(root.baseSavedPool[b]);
                }
            }
            root.baseSavedPool = nextBase;
        }

        root.rawSavedPool = nextPool;
        root.rawSavedCount = nextPool.length;
        root.wallpapersPool = nextPool;

        if (nextPool.length === 0) {
            root.wallpapersList = [];
            wallpapersModel.clear();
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
            root.rebuildModelFromList(circular);
            root.virtualSavedIndex = 2 * nextPool.length + nextRawIdx;
            let keepVirtualIdx = root.virtualSavedIndex;
            wallpapersView.currentIndex = keepVirtualIdx;
            wallpapersView.positionViewAtIndex(keepVirtualIdx, ListView.Center);
            Qt.callLater(() => {
                if (root.isSavedMode && root.virtualSavedIndex === keepVirtualIdx) {
                    wallpapersView.positionViewAtIndex(keepVirtualIdx, ListView.Center);
                }
            });
        } else {
            root.wallpapersList = nextPool;
            root.rebuildModelFromList(nextPool);
            root.virtualSavedIndex = 0;
            wallpapersView.currentIndex = 0;
            wallpapersView.positionViewAtIndex(0, ListView.Center);
        }
    }

    function applySelected(isPermanent, customName) {
        if (root.isDeleteAnimating || !root.selectedItem || !root.selectedItem.full_url) return;
        let it = root.selectedItem;
        let isPermanentCard = (root.isSavedMode && !Boolean(it.is_temp));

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

    function handleSearchResponse(rawText) {
        root.isLoading = false;
        let trimmed = (rawText || "").trim();
        if (trimmed.length > 0) {
            try {
                let parsed = JSON.parse(trimmed);
                root.currentPage = parsed.page || root.currentPage;
                root.lastPage = parsed.last_page || 1;
                let incoming = parsed.wallpapers || [];

                if (root.currentPage === 1) {
                    root.hasPendingAdvance = false;

                    if (root.isSavedMode) {
                        root.baseSavedPool = incoming;
                        let visibleSaved = root.filterItemsBySubstr(incoming, root.searchQuery);
                        let targetIdx = 0;
                        if (root.targetSelectionName && root.targetSelectionName.length > 0) {
                            for (let i = 0; i < visibleSaved.length; i++) {
                                if (visibleSaved[i].name === root.targetSelectionName ||
                                    visibleSaved[i].id === root.targetSelectionName ||
                                    visibleSaved[i].id.indexOf(root.targetSelectionName) >= 0) {
                                    targetIdx = i;
                                    break;
                                }
                            }
                            root.targetSelectionName = "";
                        }
                        root.applySavedPool(visibleSaved, targetIdx);
                    } else {
                        let q = root.searchQuery.trim();
                        if (q.length === 0) {
                            root.baseOnlinePool = incoming;
                            root.baseOnlineCurrentPage = root.currentPage;
                            root.baseOnlineLastPage = root.lastPage;
                            root.applyOnlinePool(incoming, false);
                        } else if (incoming.length > 0) {
                            root.applyOnlinePool(incoming, false);
                        } else {
                            let localFallback = root.filterItemsBySubstr(root.baseOnlinePool, q);
                            if (localFallback.length > 0) {
                                root.applyOnlinePool(localFallback, false);
                            } else {
                                root.applyOnlinePool([], false);
                            }
                        }
                    }
                } else {
                    // Deduplica por id e anexa incrementalmente ao ListModel sem recriar cards existentes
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
                        root.sparsePageRetries = 0;
                        let merged = root.wallpapersList.concat(uniqueNewItems);
                        root.wallpapersPool = merged;
                        root.wallpapersList = merged;
                        if (root.searchQuery.trim().length === 0) {
                            root.baseOnlinePool = merged;
                            root.baseOnlineCurrentPage = root.currentPage;
                            root.baseOnlineLastPage = root.lastPage;
                        }
                        for (let k = 0; k < uniqueNewItems.length; k++) {
                            root.appendNormalizedItem(uniqueNewItems[k]);
                        }

                        if (root.hasPendingAdvance) {
                            root.hasPendingAdvance = false;
                            root.moveSelection(1);
                        }
                    } else if (root.currentPage < root.lastPage && root.sparsePageRetries < 3) {
                        root.sparsePageRetries = root.sparsePageRetries + 1;
                        root.fetchNextPage();
                    } else {
                        root.sparsePageRetries = 0;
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

    function tryFinalizeSearch() {
        if (!searchProc.hasStreamFinished || !searchProc.hasExited || searchProc.running) return;
        let payload = searchProc.collectedStdout;
        searchProc.collectedStdout = "";
        searchProc.hasStreamFinished = false;
        searchProc.hasExited = false;
        root.handleSearchResponse(payload);
    }

    // Processo C de busca
    Process {
        id: searchProc
        property bool hasStreamFinished: false
        property bool hasExited: false
        property string collectedStdout: ""

        stdout: StdioCollector {
            onStreamFinished: {
                searchProc.collectedStdout = text;
                searchProc.hasStreamFinished = true;
                Qt.callLater(root.tryFinalizeSearch);
            }
        }
        onExited: {
            searchProc.hasExited = true;
            Qt.callLater(root.tryFinalizeSearch);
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

                        if (res.saved && root.isSavedMode) {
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
    // 1. Espaço Superior Fixo para Busca e Filtros (Sempre visível)
    // ==========================================================
    Item {
        id: topInteractiveArea
        anchors.top: root.top
        anchors.left: root.left
        anchors.right: root.right
        height: root.headerAreaHeight
        z: 75
    }

    // ==========================================================
    // 2. Carrossel Horizontal de Imagens (Sempre 5 imagens visíveis por vez)
    // ==========================================================
    Item {
        id: carouselContainer
        anchors.top: topInteractiveArea.bottom
        anchors.left: root.left
        anchors.right: root.right
        anchors.bottom: root.bottom
        anchors.leftMargin: root.horizontalPadding
        anchors.rightMargin: root.horizontalPadding
        anchors.bottomMargin: root.bottomPadding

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
                ? ("󰑮 " + (root.isSimilarMode ? I18n.t("loadingSimilar") : I18n.t("loadingWallpapers")))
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
            spacing: root.cardSpacing
            cacheBuffer: 1800
            clip: true
            interactive: false
            model: wallpapersModel
            currentIndex: root.isSavedMode ? root.virtualSavedIndex : root.selectedIndex
            preferredHighlightBegin: root.isSavedMode ? (width - root.cardWidth) / 2 : 0
            preferredHighlightEnd: root.isSavedMode ? (width + root.cardWidth) / 2 : width
            highlightRangeMode: root.isSavedMode ? ListView.StrictlyEnforceRange : ListView.NoHighlightRange

            delegate: Item {
                id: cardItem
                width: root.cardWidth
                height: wallpapersView.height

                readonly property var cardData: (index >= 0 && index < root.wallpapersList.length)
                    ? root.wallpapersList[index]
                    : model
                readonly property bool isCurrentCard: (index === wallpapersView.currentIndex)
                readonly property bool isSavedPermanentCard: root.isSavedMode && !Boolean(model.is_temp)
                readonly property bool isBeingDeleted: crumpleStage.isAnimatingLocal
                readonly property bool isUnsavedTempCard: root.isSavedMode
                    ? Boolean(model.is_temp === true && root.isActiveWallpaperTemp && model.full_url === root.activeWallpaperPath)
                    : Boolean(root.isActiveWallpaperTemp
                        && ((root.activeWallpaperId.length > 0 && model.id === root.activeWallpaperId)
                            || (root.activeWallpaperPath.length > 0 && model.full_url === root.activeWallpaperPath)))

                // Destaque na selecionada
                opacity: isBeingDeleted ? 1.0 : (isCurrentCard ? 1.0 : 0.38)
                scale: isBeingDeleted ? 1.0 : (isCurrentCard ? 1.0 : 0.96)

                Behavior on opacity { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                Behavior on scale { NumberAnimation { duration: 220; easing.type: Easing.OutBack; easing.overshoot: 1.08 } }

                // Card arredondado borderless estilo iPhone 17 Liquid Glass (CurveRenderer + SSAA 2x)
                Item {
                    id: cardShell
                    anchors.fill: parent

                    SmoothRect {
                        anchors.fill: parent
                        radius: 16
                        color: (!cardItem.isBeingDeleted && thumbImg.status !== Image.Ready)
                            ? (model.color || Theme.surface)
                            : "transparent"
                    }

                    RoundedImage {
                        id: thumbImg
                        anchors.fill: parent
                        radius: 16
                        visible: !cardItem.isBeingDeleted
                        fillMode: Image.PreserveAspectCrop
                        source: model.thumb_url || ""
                        sourceSize: Qt.size(root.cardWidth * 2, root.cardHeight * 2)
                        asynchronous: true
                        cache: true
                    }

                    // Indicativo visual de imagem não baixada (pílula Liquid Glass borderless)
                    Item {
                        id: unsavedTempBadge
                        visible: cardItem.isUnsavedTempCard && !cardItem.isBeingDeleted
                        anchors.top: parent.top
                        anchors.left: parent.left
                        anchors.topMargin: 8
                        anchors.leftMargin: 8
                        height: 22
                        width: unsavedBadgeRow.implicitWidth + 14
                        z: 24

                        SmoothRect {
                            anchors.fill: parent
                            radius: 11
                            color: Qt.rgba(Theme.bg.r, Theme.bg.g, Theme.bg.b, Theme.isDark ? 0.62 : 0.72)
                        }

                        LiquidGlassOverlay {
                            active: true
                            radius: 11
                            showRim: false
                            showGradient: true
                            z: 0
                        }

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

                        readonly property string ownCardKey: String(model.id || model.full_url || "")

                        onDrawProgressChanged: {
                            if (visible) appliedCheckCanvas.requestPaint();
                        }
                        onVisibleChanged: {
                            if (visible) appliedCheckCanvas.requestPaint();
                        }

                        function triggerDraw(): void {
                            checkRevealAnim.restart();
                        }

                        SmoothRect {
                            anchors.fill: parent
                            radius: 10
                            color: Qt.rgba(0.05, 0.09, 0.06, 0.72)
                        }

                        Canvas {
                            id: appliedCheckCanvas
                            x: 0
                            y: 0
                            width: Math.max(0, Math.round(parent.width)) * 2
                            height: Math.max(0, Math.round(parent.height)) * 2
                            scale: 0.5
                            transformOrigin: Item.TopLeft
                            renderTarget: Canvas.Image
                            antialiasing: true
                            smooth: true

                            onPaint: {
                                let ctx = getContext("2d");
                                ctx.clearRect(0, 0, width, height);
                                let p = Math.max(0.0, Math.min(1.0, appliedCheckBadge.drawProgress));
                                if (p <= 0.005) return;

                                ctx.save();
                                ctx.scale(2, 2);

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
                                ctx.restore();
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

                    // Clique esquerdo aplica imediatamente; botão direito busca imagens similares
                    MouseArea {
                        id: cardApplyArea
                        anchors.fill: parent
                        z: 5
                        acceptedButtons: Qt.LeftButton | Qt.RightButton
                        cursorShape: Qt.PointingHandCursor
                        onClicked: mouse => {
                            if (mouse.button === Qt.RightButton) {
                                if (root.isSearchMode) {
                                    root.isSearchMode = false;
                                }
                                root.startSimilarSearch(cardItem.cardData);
                                return;
                            }
                            if (root.isSavedMode) {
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
                            if (root.isSearchMode) {
                                root.isSearchMode = false;
                            }
                            root.forceActiveFocus();
                            root.applySelected(false);
                        }
                    }

                    // Barra Liquid-Glass iPhone 17 inferior: caixa inline borderless + ação lateral
                    Rectangle {
                        id: glassActionBar
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.bottom: parent.bottom
                        anchors.margins: 6
                        height: 30
                        radius: 13
                        z: 20

                        color: Qt.rgba(Theme.bg.r, Theme.bg.g, Theme.bg.b, Theme.isDark ? 0.62 : 0.72)
                        border.width: 0

                        LiquidGlassOverlay {
                            active: true
                            radius: 13
                            showRim: false
                            showGradient: true
                            z: 0
                        }

                        readonly property bool isCardActive: !cardItem.isBeingDeleted && (isCurrentCard || cardHover.hovered || inlineNameInput.activeFocus)
                        readonly property bool showSideAction: (cardHover.hovered || glassBarHover.hovered || btnSecHover.hovered)
                        visible: opacity > 0.01
                        opacity: isCardActive ? 1.0 : 0.0

                        Behavior on opacity {
                            NumberAnimation { duration: 160; easing.type: Easing.OutCubic }
                        }

                        // Absorve cliques nas margens da barra para não disparar aplicação da imagem abaixo
                        MouseArea {
                            anchors.fill: parent
                            z: 0
                            onPressed: mouse => { mouse.accepted = true; }
                            onClicked: mouse => { mouse.accepted = true; }
                        }

                        HoverHandler { id: glassBarHover }

                        // Caixa de texto do nome (cápsula iOS sem bordas)
                        Rectangle {
                            id: inlineNameBox
                            anchors.left: parent.left
                            anchors.leftMargin: 4
                            anchors.right: sideActionBtn.left
                            anchors.rightMargin: glassActionBar.showSideAction ? 4 : 0
                            anchors.verticalCenter: parent.verticalCenter
                            height: 22
                            radius: 10
                            z: 2
                            color: cardItem.isSavedPermanentCard
                                ? (inlineNameInput.activeFocus
                                    ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.20)
                                    : (nameBoxHover.hovered ? Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.14) : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.07)))
                                : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.07)
                            border.width: 0

                            Behavior on color { ColorAnimation { duration: 120 } }

                            HoverHandler { id: nameBoxHover }

                            TextInput {
                                id: inlineNameInput
                                visible: cardItem.isSavedPermanentCard && inlineNameInput.activeFocus
                                anchors.fill: parent
                                anchors.leftMargin: 7
                                anchors.rightMargin: 7
                                verticalAlignment: TextInput.AlignVCenter
                                horizontalAlignment: TextInput.AlignLeft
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

                                readonly property string canonicalDisplayName: root.getItemDisplayName(cardItem.cardData)
                                property bool isFocusedSelf: false
                                property bool wasCanceled: false

                                function setFocusedTracker(active): void {
                                    if (isFocusedSelf === active) return;
                                    isFocusedSelf = active;
                                    root.focusedCardInputCount = Math.max(0, root.focusedCardInputCount + (active ? 1 : -1));
                                }

                                function commitInlineRename(): void {
                                    if (!cardItem.isSavedPermanentCard || !cardItem.cardData || !cardItem.cardData.id) return;
                                    let trimmed = text.trim();
                                    if (trimmed.length === 0 || trimmed === canonicalDisplayName) {
                                        text = canonicalDisplayName;
                                        return;
                                    }
                                    root.renameItem(cardItem.cardData, trimmed);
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
                                        if (root.isSavedMode) {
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

                            // Exibição única do nome com reticências (...) quando ultrapassar a largura da barra
                            Text {
                                visible: !inlineNameInput.visible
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
                                maximumLineCount: 1
                                wrapMode: Text.NoWrap
                                clip: true
                            }

                            MouseArea {
                                anchors.fill: parent
                                enabled: cardItem.isSavedPermanentCard && !inlineNameInput.activeFocus
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    inlineNameInput.text = inlineNameInput.canonicalDisplayName;
                                    inlineNameInput.forceActiveFocus();
                                    inlineNameInput.selectAll();
                                }
                            }
                        }

                        // Botão lateral circular estilo iPhone 17 (lixeira ou disquete sem bordas)
                        Rectangle {
                            id: sideActionBtn
                            anchors.right: parent.right
                            anchors.rightMargin: glassActionBar.showSideAction ? 4 : 0
                            anchors.verticalCenter: parent.verticalCenter
                            width: glassActionBar.showSideAction ? 22 : 0
                            height: 22
                            radius: 11
                            z: 2
                            clip: true
                            opacity: glassActionBar.showSideAction ? 1.0 : 0.0
                            visible: width > 1
                            color: cardItem.isSavedPermanentCard
                                ? (btnSecHover.hovered ? Qt.rgba(Theme.dangerRed.r, Theme.dangerRed.g, Theme.dangerRed.b, 0.38) : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.14))
                                : (btnSecHover.hovered ? Qt.rgba(Theme.reboot.r, Theme.reboot.g, Theme.reboot.b, 0.34) : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.14))
                            border.width: 0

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
                                    if (root.isSavedMode) {
                                        root.virtualSavedIndex = index;
                                        let rawTotal = root.rawSavedCount;
                                        resolvedRawIdx = (rawTotal > 0) ? ((index % rawTotal + rawTotal) % rawTotal) : 0;
                                        root.selectedIndex = resolvedRawIdx;
                                    } else {
                                        root.selectedIndex = index;
                                    }
                                    if (cardItem.isSavedPermanentCard) {
                                        root.deleteItem(cardItem.cardData, resolvedRawIdx, index);
                                    } else {
                                        root.openSaveModal(cardItem.cardData);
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
                                    sourceSize: Qt.size(root.cardWidth * 2, root.cardHeight * 2)
                                    smooth: true
                                    mipmap: true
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
                            if (index === targetViewIndex && cardItem.cardData && cardItem.cardData.id === targetCardId) {
                                crumpleStage.isAnimatingLocal = true;
                                paperCrumpleAnim.restart();
                            }
                        }
                    }
                }
            }
        }
    }

    // ==========================================================
    // 3. Barra Superior Unificada (Sempre visível: Pesquisa antes dos Filtros)
    // ==========================================================
    Item {
        id: topControlBar
        anchors.verticalCenter: topInteractiveArea.verticalCenter
        anchors.left: root.left
        anchors.right: root.right
        anchors.leftMargin: root.horizontalPadding
        anchors.rightMargin: root.horizontalPadding
        z: 80
        height: 32
        opacity: 1.0
        visible: true

        RowLayout {
            id: topControlRow
            anchors.fill: parent
            spacing: 8

            // 1. Área de Pesquisa (Cápsula Liquid Glass borderless iPhone 17)
            Rectangle {
                id: searchBarBox
                Layout.fillWidth: true
                Layout.preferredHeight: 32
                Layout.minimumWidth: 240
                radius: 16
                color: (searchInput && searchInput.activeFocus)
                    ? Qt.rgba(Theme.bg.r, Theme.bg.g, Theme.bg.b, Theme.isDark ? 0.62 : 0.72)
                    : Qt.rgba(Theme.bg.r, Theme.bg.g, Theme.bg.b, Theme.isDark ? 0.48 : 0.60)
                border.width: 0

                Behavior on color { ColorAnimation { duration: 150 } }

                LiquidGlassOverlay {
                    active: true
                    radius: 16
                    showRim: false
                    showGradient: true
                    z: 0
                }

                Rectangle {
                    anchors.fill: parent
                    radius: 16
                    color: Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.10)
                    opacity: (searchInput && searchInput.activeFocus) ? 1.0 : 0.0
                    z: 0
                    Behavior on opacity { NumberAnimation { duration: 150 } }
                }

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 10
                    anchors.rightMargin: 10
                    spacing: 8

                    Text {
                        text: "󰍉"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 11
                        color: Qt.rgba(1, 1, 1, 0.88)
                        Layout.alignment: Qt.AlignVCenter
                    }

                    Item {
                        id: similarFilterChip
                        visible: root.isSimilarMode
                        Layout.alignment: Qt.AlignVCenter
                        height: 22
                        width: Math.min(182, similarChipRow.implicitWidth + 14)

                        SmoothRect {
                            anchors.fill: parent
                            radius: 11
                            color: similarChipMouse.containsMouse
                                ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.38)
                                : Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.24)
                            Behavior on color { ColorAnimation { duration: 120 } }
                        }

                        Row {
                            id: similarChipRow
                            anchors.centerIn: parent
                            spacing: 5

                            RoundedImage {
                                width: 14
                                height: 14
                                radius: 7
                                anchors.verticalCenter: parent.verticalCenter
                                source: (root.similarSourceItem && root.similarSourceItem.thumb_url)
                                    ? root.similarSourceItem.thumb_url
                                    : ""
                                sourceSize: Qt.size(28, 28)
                            }

                            Text {
                                text: I18n.t("similarLabel") + ": " + ((root.similarSourceItem && root.similarSourceItem.name) ? root.similarSourceItem.name : "")
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 9
                                font.bold: true
                                color: "#ffffff"
                                elide: Text.ElideRight
                                width: Math.min(Math.ceil(implicitWidth), 136)
                                anchors.verticalCenter: parent.verticalCenter
                            }
                        }

                        MouseArea {
                            id: similarChipMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: root.clearSimilarSearch()
                        }
                    }

                    TextInput {
                        id: searchInput
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        verticalAlignment: TextInput.AlignVCenter
                        color: "#ffffff"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 10
                        clip: true
                        selectByMouse: true

                        Text {
                            anchors.fill: parent
                            verticalAlignment: TextInput.AlignVCenter
                            text: root.isSavedMode
                                ? I18n.t("wallpaperSearchPlaceholder")
                                : I18n.t("wallpaperTagSearchPlaceholder")
                            color: Qt.rgba(1, 1, 1, 0.60)
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 10
                            visible: !searchInput.text && !searchInput.activeFocus
                            elide: Text.ElideRight
                        }

                        onActiveFocusChanged: {
                            if (activeFocus) {
                                root.activeFilterIndex = -1;
                                root.isSearchMode = true;
                            } else {
                                root.isSearchMode = false;
                            }
                        }

                        onTextChanged: {
                            root.searchQuery = text;
                            let trimmed = text.trim();

                            if (trimmed.length > 0 && root.isSimilarMode) {
                                root.similarSourceItem = null;
                                root.restoreSavedAfterSimilar = false;
                            }

                            if (root.isSavedMode) {
                                debounceTimer.stop();
                                if (root.baseSavedPool && root.baseSavedPool.length > 0) {
                                    root.applySavedPool(root.filterItemsBySubstr(root.baseSavedPool, trimmed), 0);
                                } else {
                                    debounceTimer.restart();
                                }
                                return;
                            }

                            if (trimmed.length === 0) {
                                debounceTimer.stop();
                                if (searchProc.running) {
                                    searchProc.running = false;
                                }
                                root.isLoading = false;
                                if (root.baseOnlinePool && root.baseOnlinePool.length > 0) {
                                    root.currentPage = root.baseOnlineCurrentPage;
                                    root.lastPage = root.baseOnlineLastPage;
                                    root.applyOnlinePool(root.baseOnlinePool, false);
                                } else {
                                    root.reloadSearch(1);
                                }
                                return;
                            }

                            if (root.baseOnlinePool && root.baseOnlinePool.length > 0) {
                                let localHits = root.filterItemsBySubstr(root.baseOnlinePool, trimmed);
                                if (localHits.length > 0) {
                                    root.applyOnlinePool(localHits, false);
                                }
                            }
                            debounceTimer.restart();
                        }

                        Keys.onReturnPressed: event => {
                            event.accepted = true;
                            debounceTimer.stop();
                            root.searchQuery = searchInput.text.trim();
                            root.reloadSearch(1);
                            root.isSearchMode = false;
                            root.forceActiveFocus();
                        }
                        Keys.onEnterPressed: event => {
                            event.accepted = true;
                            debounceTimer.stop();
                            root.searchQuery = searchInput.text.trim();
                            root.reloadSearch(1);
                            root.isSearchMode = false;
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
                        Keys.onRightPressed: event => {
                            let hasSelection = (searchInput.selectionStart !== searchInput.selectionEnd);
                            let atEnd = (searchInput.cursorPosition >= searchInput.text.length);
                            if (!hasSelection && atEnd && !(event.modifiers & (Qt.ShiftModifier | Qt.ControlModifier))) {
                                event.accepted = true;
                                root.isSearchMode = false;
                                root.forceActiveFocus();
                                return;
                            }
                            event.accepted = false;
                        }
                        Keys.onTabPressed: event => {
                            event.accepted = true;
                            root.isSearchMode = false;
                            root.openFilter(0);
                        }
                        Keys.onBacktabPressed: event => {
                            event.accepted = true;
                            root.isSearchMode = false;
                            root.openFilter(root.totalFilterCount() - 1);
                        }
                        Keys.onPressed: event => {
                            if ((event.modifiers & Qt.ControlModifier) && (event.key === Qt.Key_S)) {
                                event.accepted = true;
                                if (root.isSavedMode && root.selectedItem) {
                                    root.focusCurrentCardRename();
                                }
                            }
                        }
                    }

                    Rectangle {
                        id: confirmBadge
                        Layout.alignment: Qt.AlignVCenter
                        height: 22
                        width: confirmRow.implicitWidth + 12
                        radius: 11
                        color: (searchInput && searchInput.activeFocus)
                            ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.34)
                            : Qt.rgba(1, 1, 1, 0.14)
                        border.width: 0
                        visible: searchInput.text.length > 0

                        Row {
                            id: confirmRow
                            anchors.centerIn: parent
                            spacing: 4
                            Text {
                                text: "󰌑"
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 9
                                color: "#ffffff"
                            }
                            Text {
                                text: "Enter"
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 8
                                font.bold: true
                                color: "#ffffff"
                            }
                        }

                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                debounceTimer.stop();
                                root.searchQuery = searchInput.text.trim();
                                root.reloadSearch(1);
                                root.isSearchMode = false;
                                root.forceActiveFocus();
                            }
                        }
                    }
                }
            }

            // 2. Site + Filtros Específicos (Cápsula Liquid Glass borderless iPhone 17)
            Rectangle {
                id: onlineFiltersContainer
                visible: !root.isSavedMode
                Layout.preferredWidth: onlineFiltersRow.implicitWidth + 10
                Layout.preferredHeight: 32
                radius: 16
                color: Qt.rgba(Theme.bg.r, Theme.bg.g, Theme.bg.b, Theme.isDark ? 0.48 : 0.60)
                border.width: 0

                LiquidGlassOverlay {
                    active: true
                    radius: 16
                    showRim: false
                    showGradient: true
                    z: 0
                }

                Row {
                    id: onlineFiltersRow
                    anchors.centerIn: parent
                    spacing: 5

                    Repeater {
                        id: onlineFiltersRepeater
                        model: root.activeOnlineFilterSpecs

                        delegate: Rectangle {
                            required property int index
                            required property var modelData
                            width: pillInnerRow.implicitWidth + 16
                            height: 24
                            radius: 12

                            readonly property int filterIdx: index
                            readonly property bool isOpen: (root.activeFilterIndex === filterIdx)
                            color: isOpen
                                ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.38)
                                : (pillHover.hovered ? Qt.rgba(1, 1, 1, 0.16) : Qt.rgba(1, 1, 1, 0.08))
                            border.width: 0

                            Behavior on color { ColorAnimation { duration: 120 } }

                            Row {
                                id: pillInnerRow
                                anchors.centerIn: parent
                                spacing: 5

                                Text {
                                    text: modelData.icon
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 9
                                    color: Qt.rgba(1, 1, 1, 0.88)
                                    anchors.verticalCenter: parent.verticalCenter
                                }
                                Text {
                                    text: modelData.prefix + ": " + modelData.value
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 9
                                    font.bold: true
                                    color: "#ffffff"
                                    anchors.verticalCenter: parent.verticalCenter
                                }
                                Text {
                                    text: isOpen ? "" : ""
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 7
                                    color: Qt.rgba(1, 1, 1, 0.80)
                                    anchors.verticalCenter: parent.verticalCenter
                                }
                            }

                            HoverHandler { id: pillHover }
                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    if (isOpen) root.closeFilters();
                                    else root.openFilter(filterIdx);
                                }
                            }
                        }
                    }
                }
            }

            // 3. Botão Único de Alternância (Online <-> Baixadas) em cápsula Liquid Glass borderless iPhone 17
            Rectangle {
                id: sourceTogglePill
                readonly property bool isSourceFocused: (root.activeFilterIndex === root.sourceFilterIndex)
                Layout.preferredWidth: sourceSingleRow.implicitWidth + 22
                Layout.preferredHeight: 32
                radius: 16
                color: isSourceFocused
                    ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.42)
                    : (!root.isSavedMode
                        ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, sourceSingleHover.hovered ? 0.34 : 0.26)
                        : Qt.rgba(Theme.bg.r, Theme.bg.g, Theme.bg.b, sourceSingleHover.hovered ? 0.64 : (Theme.isDark ? 0.48 : 0.60)))
                border.width: 0

                Behavior on color { ColorAnimation { duration: 140 } }

                LiquidGlassOverlay {
                    active: true
                    radius: 16
                    showRim: false
                    showGradient: true
                    z: 0
                }

                Row {
                    id: sourceSingleRow
                    anchors.centerIn: parent
                    spacing: 6

                    Text {
                        text: root.isSavedMode ? "󰆓" : "󰖟"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 10
                        color: Qt.rgba(1, 1, 1, 0.90)
                        anchors.verticalCenter: parent.verticalCenter
                    }
                    Text {
                        text: root.isSavedMode ? I18n.t("saved") : I18n.t("online")
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 9
                        font.bold: true
                        color: "#ffffff"
                        anchors.verticalCenter: parent.verticalCenter
                    }
                    Text {
                        text: "󰓡"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 9
                        color: Qt.rgba(1, 1, 1, 0.80)
                        anchors.verticalCenter: parent.verticalCenter
                    }
                }

                HoverHandler { id: sourceSingleHover }
                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.toggleSourceMode()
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

    // Dropdown Scroll List flutuante borderless Liquid Glass iPhone 17
    Rectangle {
        id: filterDropdownPanel
        z: 90
        anchors.top: topControlBar.bottom
        anchors.topMargin: 6
        width: 224
        height: Math.min(170, activeItemCount * 25 + 12)
        radius: 18

        x: {
            let targetPill = null;
            let specIdx = root.activeFilterIndex;
            if (!root.isSavedMode && specIdx >= 0 && specIdx < onlineFiltersRepeater.count) {
                targetPill = onlineFiltersRepeater.itemAt(specIdx);
            }

            if (targetPill) {
                try {
                    let mapped = targetPill.mapToItem(root, 0, 0);
                    let targetX = mapped.x + (targetPill.width / 2) - (width / 2);
                    return Math.max(14, Math.min(root.width - width - 14, targetX));
                } catch (e) {}
            }
            return (root.width - width) / 2;
        }

        color: Qt.rgba(Theme.bg.r, Theme.bg.g, Theme.bg.b, Theme.isDark ? 0.72 : 0.84)
        border.width: 0

        LiquidGlassOverlay {
            active: true
            radius: 18
            showRim: false
            showGradient: true
            z: 0
        }

        readonly property var currentSpec: root.activeFilterSpec()
        readonly property bool isDropdownVisible: currentSpec !== null
        visible: opacity > 0.01
        opacity: isDropdownVisible ? 1.0 : 0.0
        scale: isDropdownVisible ? 1.0 : 0.94

        Behavior on opacity { NumberAnimation { duration: 140; easing.type: Easing.OutCubic } }
        Behavior on scale { NumberAnimation { duration: 160; easing.type: Easing.OutBack; easing.overshoot: 1.1 } }
        Behavior on x { NumberAnimation { duration: 160; easing.type: Easing.OutCubic } }
        Behavior on height { NumberAnimation { duration: 160; easing.type: Easing.OutCubic } }

        readonly property var activeModel: currentSpec ? currentSpec.options : []
        readonly property int activeItemCount: activeModel ? activeModel.length : 0
        readonly property string currentSelectedId: currentSpec ? currentSpec.currentVal : ""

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
            anchors.margins: 6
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
                radius: 11

                readonly property bool isHighlighted: (index === root.highlightedOptionIndex)
                readonly property bool isSelected: (modelData.id === filterDropdownPanel.currentSelectedId)

                color: isHighlighted
                    ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.34)
                    : (optHover.hovered ? Qt.rgba(1, 1, 1, 0.12) : "transparent")
                border.width: 0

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
                        color: Qt.rgba(1, 1, 1, 0.88)
                        anchors.verticalCenter: parent.verticalCenter
                    }

                    Text {
                        text: modelData.label || ""
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 8
                        font.bold: optDelegate.isSelected
                        color: "#ffffff"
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
                            color: "#ffffff"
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
    // 3. Sheet Liquid-Glass estilo iPhone 17 para Salvamento de Wallpapers
    // (Borderless com brilho especular no topo e cantos contínuos)
    // ==========================================================
    Rectangle {
        id: nameModalOverlay
        anchors.fill: parent
        radius: 18
        color: Qt.rgba(0, 0, 0, 0.44)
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
            width: 376
            height: 152
            radius: 24
            anchors.centerIn: parent

            color: Qt.rgba(Theme.bg.r, Theme.bg.g, Theme.bg.b, Theme.isDark ? 0.72 : 0.84)
            border.width: 0
            scale: root.isNamingModalOpen ? 1.0 : 0.92

            Behavior on scale { NumberAnimation { duration: 220; easing.type: Easing.OutBack; easing.overshoot: 1.12 } }

            LiquidGlassOverlay {
                active: true
                radius: 24
                showRim: false
                showGradient: true
                z: 0
            }

            MouseArea {
                anchors.fill: parent
            }

            Column {
                anchors.fill: parent
                anchors.leftMargin: 18
                anchors.rightMargin: 18
                anchors.topMargin: 10
                anchors.bottomMargin: 14
                spacing: 10

                // Alça sutil de folha iOS no topo do cartão
                Rectangle {
                    anchors.horizontalCenter: parent.horizontalCenter
                    width: 36
                    height: 4
                    radius: 2
                    color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.22)
                }

                Row {
                    spacing: 7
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
                    height: 36
                    radius: 14
                    color: modalNameInput.activeFocus
                        ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.14)
                        : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.08)
                    border.width: 0

                    Behavior on color { ColorAnimation { duration: 140 } }

                    Row {
                        anchors.fill: parent
                        anchors.leftMargin: 10
                        anchors.rightMargin: 6
                        anchors.topMargin: 4
                        anchors.bottomMargin: 4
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

                        // Cápsula iOS para a extensão fixa
                        Rectangle {
                            id: extPill
                            height: 26
                            width: extLabel.implicitWidth + 14
                            radius: 13
                            color: Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.20)
                            border.width: 0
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
                    height: 32
                    spacing: 8
                    layoutDirection: Qt.RightToLeft

                    Rectangle {
                        width: 98
                        height: 32
                        radius: 16
                        color: btnModalSaveHover.hovered ? Qt.lighter(Theme.accent, 1.08) : Theme.accent
                        border.width: 0
                        scale: btnModalSaveHover.hovered ? 1.03 : 1.0

                        Behavior on color { ColorAnimation { duration: 120 } }
                        Behavior on scale { NumberAnimation { duration: 140; easing.type: Easing.OutCubic } }

                        Text {
                            anchors.centerIn: parent
                            text: root.isRenamingMode ? I18n.t("rename") : I18n.t("save")
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 10
                            font.bold: true
                            color: Theme.bg
                        }

                        HoverHandler { id: btnModalSaveHover }
                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: root.confirmSaveModal()
                        }
                    }

                    Rectangle {
                        width: 88
                        height: 32
                        radius: 16
                        color: btnModalCancelHover.hovered
                            ? Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.18)
                            : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.10)
                        border.width: 0

                        Behavior on color { ColorAnimation { duration: 120 } }

                        Text {
                            anchors.centerIn: parent
                            text: I18n.t("cancel")
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 10
                            font.bold: true
                            color: Theme.fg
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
        if (root.activeFilterIndex >= 0) {
            root.closeFilters();
        }
        root.moveSelection(-1);
    }
    Keys.onRightPressed: event => {
        if (root.isNamingModalOpen || root.focusedCardInputCount > 0) return;
        event.accepted = true;
        if (root.activeFilterIndex >= 0) {
            root.closeFilters();
        }
        root.moveSelection(1);
    }
    Keys.onUpPressed: event => {
        if (root.isNamingModalOpen || root.focusedCardInputCount > 0) return;
        if (filterDropdownPanel.isDropdownVisible) {
            event.accepted = true;
            root.moveFilterOption(-1);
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
        root.cycleFilter(1);
    }
    Keys.onBacktabPressed: event => {
        if (root.isNamingModalOpen || root.focusedCardInputCount > 0) return;
        event.accepted = true;
        root.cycleFilter(-1);
    }
    Keys.onReturnPressed: event => {
        if (root.isNamingModalOpen || root.focusedCardInputCount > 0) return;
        event.accepted = true;
        if (root.activeFilterIndex === root.sourceFilterIndex) {
            root.toggleSourceMode();
        } else if (filterDropdownPanel.isDropdownVisible) {
            root.selectHighlightedOption();
        } else {
            root.applySelected(false);
        }
    }
    Keys.onEnterPressed: event => {
        if (root.isNamingModalOpen || root.focusedCardInputCount > 0) return;
        event.accepted = true;
        if (root.activeFilterIndex === root.sourceFilterIndex) {
            root.toggleSourceMode();
        } else if (filterDropdownPanel.isDropdownVisible) {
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
        } else if (root.isSimilarMode) {
            root.clearSimilarSearch();
        } else {
            root.closeRequested();
        }
    }
    Keys.onPressed: event => {
        if (root.isNamingModalOpen || root.focusedCardInputCount > 0) return;
        if ((event.modifiers & Qt.ControlModifier) && (event.key === Qt.Key_S)) {
            event.accepted = true;
            if (root.isSavedMode && root.selectedItem && !Boolean(root.selectedItem.is_temp)) {
                root.focusCurrentCardRename();
            } else {
                root.applySelected(true);
            }
            return;
        }
        if (root.activeFilterIndex === root.sourceFilterIndex && event.key === Qt.Key_Space) {
            event.accepted = true;
            root.toggleSourceMode();
            return;
        }
        if (filterDropdownPanel.isDropdownVisible && event.key === Qt.Key_Space) {
            event.accepted = true;
            root.selectHighlightedOption();
            return;
        }
        if (event.key === Qt.Key_Delete) {
            if (root.isSavedMode && root.selectedItem && !Boolean(root.selectedItem.is_temp)) {
                event.accepted = true;
                root.deleteItem(root.selectedItem, root.selectedIndex, wallpapersView.currentIndex);
            }
            return;
        }

        // Inicia digitação direta na barra de busca ao pressionar qualquer caractere imprimível
        let isTypingModifier = !(event.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier));
        if (isTypingModifier && event.text && event.text.length > 0
            && event.key !== Qt.Key_Tab && event.key !== Qt.Key_Backtab
            && event.key !== Qt.Key_Return && event.key !== Qt.Key_Enter
            && event.key !== Qt.Key_Space && event.key !== Qt.Key_Escape) {
            event.accepted = true;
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
