#define _GNU_SOURCE
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include "qs-paths.h"

typedef struct {
    void *d;
    void *ptr;
    int64_t size;
} QString;

typedef struct {
    void *d;
    void **ptr;
    int64_t size;
} QList;

typedef struct {
    uint64_t lo;
    uint64_t hi;
} QColorRaw;

extern void _ZN7QString8fromUtf8E14QByteArrayView(QString *sret, int64_t len, const char *str);
extern void _ZN10QArrayData10deallocateEPS_xx(void *d, int64_t size, int64_t align);
extern void _ZNK7QObject10objectNameEv(QString *sret, const void *self);
extern const char *_ZNK11QMetaObject9classNameEv(const void *self);

extern void *_ZN11KMainWindow7toolBarERK7QString(void *self, const QString *name);
extern void *_ZNK11QMainWindow13centralWidgetEv(void *self);
extern void _ZN11QMainWindow16setCentralWidgetEP7QWidget(void *self, void *widget);
extern void _ZN11QMainWindow13removeToolBarEP8QToolBar(void *self, void *toolbar);

extern void _ZN7QWidgetC1EPS_6QFlagsIN2Qt10WindowTypeEE(void *self, void *parent, int flags);
extern void _ZN7QWidget14setFixedHeightEi(void *self, int h);
extern void _ZN7QWidget15setMinimumWidthEi(void *self, int w);
extern void _ZN7QWidget15setMaximumWidthEi(void *self, int w);
extern void _ZN7QWidget18setContentsMarginsEiiii(void *self, int l, int t, int r, int b);
extern void _ZN7QWidget13setStyleSheetERK7QString(void *self, const QString *ss);
extern void _ZN7QWidget4showEv(void *self);
extern void _ZN7QWidget4hideEv(void *self);
extern void _ZN7QWidget6updateEv(void *self);
extern void _ZNK7QWidget11windowTitleEv(QString *sret, void *self);
extern void _ZNK7QWidget7actionsEv(QList *sret, void *self);

extern void _ZN15KFilePlacesView25setAutoResizeItemsEnabledEb(void *self, int enabled);

static int is_places_view(const void *widget) {
    if (!widget) return 0;
    void *const *vtable = *(void *const *const *)widget;
    if (!vtable || !vtable[0]) return 0;

    typedef const void *(*meta_fn_t)(const void *);
    meta_fn_t meta_fn = (meta_fn_t)vtable[0];
    const void *mo = meta_fn(widget);
    if (!mo) return 0;

    typedef int (*inherits_fn_t)(const void *, const void *);
    static inherits_fn_t inherits_fn = NULL;
    static const void *places_mo = NULL;
    static int resolved = 0;
    if (!resolved) {
        inherits_fn = (inherits_fn_t)dlsym(RTLD_DEFAULT, "_ZNK11QMetaObject8inheritsEPKS_");
        places_mo = dlsym(RTLD_DEFAULT, "_ZN15KFilePlacesView16staticMetaObjectE");
        resolved = 1;
    }
    if (inherits_fn && places_mo) {
        return inherits_fn(mo, places_mo);
    }

    const char *cls = _ZNK11QMetaObject9classNameEv(mo);
    if (!cls) return 0;
    return (strcmp(cls, "PlacesPanel") == 0 || strcmp(cls, "KFilePlacesView") == 0);
}

extern void _ZN11QVBoxLayoutC1EP7QWidget(void *self, void *parent);
extern void _ZN7QLayout18setContentsMarginsEiiii(void *self, int l, int t, int r, int b);
extern void _ZN7QLayout10setSpacingEi(void *self, int spacing);
extern void _ZN10QBoxLayout12insertWidgetEiP7QWidgeti6QFlagsIN2Qt13AlignmentFlagEE(
    void *self, int index, void *widget, int stretch, int alignment);

extern void _ZN6QLabelC1ERK7QStringP7QWidget6QFlagsIN2Qt10WindowTypeEE(
    void *self, const QString *text, void *parent, int flags);
extern void _ZN6QLabel7setTextERK7QString(void *self, const QString *text);
extern void *_ZN8QToolBar12insertWidgetEP7QActionP7QWidget(void *self, void *before, void *widget);
extern void _ZN8QToolBar10setMovableEb(void *self, int movable);
extern void _ZN8QToolBar12setFloatableEb(void *self, int floatable);

extern void _ZN11QDockWidget17setTitleBarWidgetEP7QWidget(void *self, void *widget);
extern void *_ZN13QStyleFactory6createERK7QString(const QString *key);
extern void _ZN12QApplication8setStyleEP6QStyle(void *style);
extern void _ZN12QApplication10allWidgetsEv(QList *sret);
extern void _ZN12QPixmapCache5clearEv(void);
extern void _ZN11DolphinView13updatePaletteEv(void *self);

extern void _ZN13KSharedConfig10openConfigERK7QString6QFlagsIN7KConfig8OpenFlagEEN14QStandardPaths16StandardLocationE(
    void **sret, const QString *fileName, int mode, int locationType);
extern void _ZN7KConfig20reparseConfigurationEv(void *self);
extern void _ZN10KIconTheme11reconfigureEv(void);

extern void *_ZNK17KActionCollection6actionERK7QString(void *self, const QString *name);
extern void _ZN7QAction10setCheckedEb(void *self, int checked);
extern void _ZN7QAction10setEnabledEb(void *self, int enabled);
extern void _ZN7QAction10setVisibleEb(void *self, int visible);
extern void _ZN7QAction8activateENS_11ActionEventE(void *self, int event);

static void qstring_init(QString *out, const char *utf8) {
    if (!out) return;
    out->d = NULL;
    out->ptr = NULL;
    out->size = 0;
    if (!utf8) return;
    _ZN7QString8fromUtf8E14QByteArrayView(out, (int64_t)strlen(utf8), utf8);
}

static void qstring_free(QString *s) {
    if (!s || !s->d) return;
    int32_t *ref = (int32_t *)s->d;
    if (__atomic_sub_fetch(ref, 1, __ATOMIC_ACQ_REL) == 0) {
        _ZN10QArrayData10deallocateEPS_xx(s->d, 2, 16);
    }
    s->d = NULL;
    s->ptr = NULL;
    s->size = 0;
}

static int qstring_equals_ascii(const QString *s, const char *ascii) {
    if (!s || !ascii) return 0;
    size_t len = strlen(ascii);
    if (s->size != (int64_t)len) return 0;
    if (len == 0) return 1;
    if (!s->ptr) return 0;
    const uint16_t *u16 = (const uint16_t *)s->ptr;
    for (size_t i = 0; i < len; i++) {
        if (u16[i] != (uint8_t)ascii[i]) return 0;
    }
    return 1;
}

static void qlist_free(QList *l) {
    if (!l || !l->d) return;
    int32_t *ref = (int32_t *)l->d;
    if (__atomic_sub_fetch(ref, 1, __ATOMIC_ACQ_REL) == 0) {
        _ZN10QArrayData10deallocateEPS_xx(l->d, 8, 16);
    }
    l->d = NULL;
    l->ptr = NULL;
    l->size = 0;
}

typedef struct {
    void *window;
    void *toolbar;
    void *wrapper;
    void *title_label;
} TrackedWindow;

static TrackedWindow g_windows[8];
static int g_window_count = 0;

static void *g_action_collection = NULL;
static void *g_open_terminal_action = NULL;
static void *g_show_terminal_panel_action = NULL;
static void *g_focus_terminal_panel_action = NULL;
static void *g_terminal_dock = NULL;
static void *g_other_hidden_docks[16];
static int g_other_hidden_dock_count = 0;
static int g_finder_ready = 0;

static int64_t g_last_kv_sec = 0;
static int64_t g_last_kv_nsec = 0;

static void record_kvconfig_mtime(int64_t *out_sec, int64_t *out_nsec) {
    const char *home = qs_get_home();
    char path[512];
    int n = snprintf(path, sizeof(path), "%s/.config/Kvantum/KvMacFinderPywal/KvMacFinderPywal.kvconfig", home);
    if (n < 0 || (size_t)n >= sizeof(path)) return;
    struct stat st;
    if (stat(path, &st) == 0) {
        if (out_sec) *out_sec = (int64_t)st.st_mtim.tv_sec;
        if (out_nsec) *out_nsec = (int64_t)st.st_mtim.tv_nsec;
    }
}

static int has_kvconfig_mtime_changed(void) {
    int64_t sec = 0;
    int64_t nsec = 0;
    record_kvconfig_mtime(&sec, &nsec);
    if (sec == 0 && nsec == 0) return 0;
    if (g_last_kv_sec == 0 && g_last_kv_nsec == 0) {
        g_last_kv_sec = sec;
        g_last_kv_nsec = nsec;
        return 0;
    }
    if (sec != g_last_kv_sec || nsec != g_last_kv_nsec) {
        g_last_kv_sec = sec;
        g_last_kv_nsec = nsec;
        return 1;
    }
    return 0;
}

static void reparse_kconfig_by_name(const char *name_utf8) {
    QString name = {0};
    if (name_utf8 && name_utf8[0] != '\0') {
        qstring_init(&name, name_utf8);
    }
    void *cfg = NULL;
    _ZN13KSharedConfig10openConfigERK7QString6QFlagsIN7KConfig8OpenFlagEEN14QStandardPaths16StandardLocationE(
        &cfg, &name, 3, 0x10);
    qstring_free(&name);
    if (cfg) {
        _ZN7KConfig20reparseConfigurationEv(cfg);
        int32_t *ref = (int32_t *)((char *)cfg + 0x10);
        __atomic_sub_fetch(ref, 1, __ATOMIC_ACQ_REL);
    }
}

static void reload_sonoma_theme_live(void) {
    static int in_reload = 0;
    if (in_reload) return;
    in_reload = 1;

    record_kvconfig_mtime(&g_last_kv_sec, &g_last_kv_nsec);
    reparse_kconfig_by_name("");
    reparse_kconfig_by_name("kdeglobals");
    _ZN10KIconTheme11reconfigureEv();
    _ZN12QPixmapCache5clearEv();

    QString kv = {0};
    qstring_init(&kv, "kvantum");
    void *st = _ZN13QStyleFactory6createERK7QString(&kv);
    qstring_free(&kv);
    if (st) {
        _ZN12QApplication8setStyleEP6QStyle(st);
    }

    QList widgets = {0};
    _ZN12QApplication10allWidgetsEv(&widgets);
    if (widgets.ptr && widgets.size > 0) {
        for (int64_t i = 0; i < widgets.size; i++) {
            void *w = widgets.ptr[i];
            if (!w) continue;
            void **vtable = *(void ***)w;
            if (vtable && vtable[0]) {
                typedef const void *(*meta_fn_t)(void *);
                meta_fn_t meta_fn = (meta_fn_t)vtable[0];
                const void *mo = meta_fn(w);
                if (mo) {
                    const char *cls = _ZNK11QMetaObject9classNameEv(mo);
                    if (cls && strcmp(cls, "DolphinView") == 0) {
                        _ZN11DolphinView13updatePaletteEv(w);
                    }
                }
            }
            _ZN7QWidget6updateEv(w);
        }
    }
    qlist_free(&widgets);

    in_reload = 0;
}

static TrackedWindow *find_tracked(void *win) {
    for (int i = 0; i < g_window_count; i++) {
        if (g_windows[i].window == win) {
            return &g_windows[i];
        }
    }
    return NULL;
}

static int is_toolbar_wrapped(const void *tb) {
    if (!tb) return 0;
    for (int i = 0; i < g_window_count; i++) {
        if (g_windows[i].toolbar == tb) {
            return 1;
        }
    }
    return 0;
}

static void update_sonoma_title(TrackedWindow *tw) {
    if (!tw || !tw->window || !tw->title_label) return;
    QString title = {0};
    _ZNK7QWidget11windowTitleEv(&title, tw->window);
    if (title.size > 0) {
        _ZN6QLabel7setTextERK7QString(tw->title_label, &title);
    }
    qstring_free(&title);
}

static void bind_kitty_terminal_actions(void) {
    if (!g_action_collection) return;

    if (!g_open_terminal_action) {
        QString s_open = {0};
        qstring_init(&s_open, "open_terminal");
        g_open_terminal_action = _ZNK17KActionCollection6actionERK7QString(g_action_collection, &s_open);
        qstring_free(&s_open);
    }
    if (!g_show_terminal_panel_action) {
        QString s_show = {0};
        qstring_init(&s_show, "show_terminal_panel");
        g_show_terminal_panel_action = _ZNK17KActionCollection6actionERK7QString(g_action_collection, &s_show);
        qstring_free(&s_show);
    }
    if (!g_focus_terminal_panel_action) {
        QString s_focus = {0};
        qstring_init(&s_focus, "focus_terminal_panel");
        g_focus_terminal_panel_action = _ZNK17KActionCollection6actionERK7QString(g_action_collection, &s_focus);
        qstring_free(&s_focus);
    }

    if (g_show_terminal_panel_action) {
        _ZN7QAction10setCheckedEb(g_show_terminal_panel_action, 0);
    }

    if (g_focus_terminal_panel_action) {
        _ZN7QAction10setEnabledEb(g_focus_terminal_panel_action, 0);
        _ZN7QAction10setVisibleEb(g_focus_terminal_panel_action, 0);
    }
}

static void hide_non_sidebar_docks(void) {
    if (g_terminal_dock) {
        _ZN7QWidget4hideEv(g_terminal_dock);
    }
    for (int i = 0; i < g_other_hidden_dock_count; i++) {
        if (g_other_hidden_docks[i]) {
            _ZN7QWidget4hideEv(g_other_hidden_docks[i]);
        }
    }
}

void *_ZN17KActionCollection9addActionERK7QStringP7QAction(void *self, const QString *name, void *action) {
    typedef void *(*orig_fn_t)(void *, const QString *, void *);
    static orig_fn_t orig_fn = NULL;
    if (!orig_fn) {
        orig_fn = (orig_fn_t)dlsym(RTLD_NEXT, "_ZN17KActionCollection9addActionERK7QStringP7QAction");
    }
    g_action_collection = self;
    void *ret = orig_fn ? orig_fn(self, name, action) : action;
    if (name) {
        if (qstring_equals_ascii(name, "open_terminal")) {
            g_open_terminal_action = ret;
        } else if (qstring_equals_ascii(name, "show_terminal_panel")) {
            g_show_terminal_panel_action = ret;
        } else if (qstring_equals_ascii(name, "focus_terminal_panel")) {
            g_focus_terminal_panel_action = ret;
        }
    }
    return ret;
}

static void apply_sonoma_finder_layout(void *main_win) {
    if (!main_win || find_tracked(main_win) != NULL) return;
    if (g_window_count >= 8) return;

    record_kvconfig_mtime(&g_last_kv_sec, &g_last_kv_nsec);
    bind_kitty_terminal_actions();
    hide_non_sidebar_docks();

    QString empty_name = {0};
    void *tb = _ZN11KMainWindow7toolBarERK7QString(main_win, &empty_name);
    void *old_central = _ZNK11QMainWindow13centralWidgetEv(main_win);
    if (!tb || !old_central) return;

    _ZN11QMainWindow13removeToolBarEP8QToolBar(main_win, tb);
    _ZN8QToolBar10setMovableEb(tb, 0);
    _ZN8QToolBar12setFloatableEb(tb, 0);
    _ZN7QWidget18setContentsMarginsEiiii(tb, 8, 6, 10, 6);

    void *title_lbl = calloc(1, 128);
    if (title_lbl) {
        QString init_title = {0};
        _ZNK7QWidget11windowTitleEv(&init_title, main_win);
        if (init_title.size == 0) {
            qstring_init(&init_title, "Finder");
        }
        _ZN6QLabelC1ERK7QStringP7QWidget6QFlagsIN2Qt10WindowTypeEE(title_lbl, &init_title, tb, 0);
        qstring_free(&init_title);

        QString lbl_ss = {0};
        qstring_init(&lbl_ss, "font-weight: 700; font-size: 11.5pt; padding-left: 8px; padding-right: 14px;");
        _ZN7QWidget13setStyleSheetERK7QString(title_lbl, &lbl_ss);
        qstring_free(&lbl_ss);

        QList actions = {0};
        _ZNK7QWidget7actionsEv(&actions, tb);
        void *before_act = (actions.size >= 2 && actions.ptr) ? actions.ptr[2] : NULL;
        _ZN8QToolBar12insertWidgetEP7QActionP7QWidget(tb, before_act, title_lbl);
        qlist_free(&actions);
    }

    void *wrapper = calloc(1, 128);
    void *vbox = calloc(1, 128);
    if (!wrapper || !vbox) {
        free(wrapper);
        free(vbox);
        return;
    }

    _ZN7QWidgetC1EPS_6QFlagsIN2Qt10WindowTypeEE(wrapper, main_win, 0);
    _ZN11QVBoxLayoutC1EP7QWidget(vbox, wrapper);
    _ZN7QLayout18setContentsMarginsEiiii(vbox, 0, 0, 0, 0);
    _ZN7QLayout10setSpacingEi(vbox, 0);

    _ZN10QBoxLayout12insertWidgetEiP7QWidgeti6QFlagsIN2Qt13AlignmentFlagEE(vbox, 0, tb, 0, 0);
    _ZN10QBoxLayout12insertWidgetEiP7QWidgeti6QFlagsIN2Qt13AlignmentFlagEE(vbox, 1, old_central, 1, 0);

    _ZN7QWidget4showEv(tb);
    _ZN7QWidget4showEv(old_central);
    _ZN11QMainWindow16setCentralWidgetEP7QWidget(main_win, wrapper);

    TrackedWindow *tw = &g_windows[g_window_count++];
    tw->window = main_win;
    tw->toolbar = tb;
    tw->wrapper = wrapper;
    tw->title_label = title_lbl;
    g_finder_ready = 1;
}

int _ZNK11QMainWindow11toolBarAreaEPK8QToolBar(void *self, const void *tb) {
    (void)self;
    (void)tb;
    return 4; /* Qt::TopToolBarArea */
}

void _ZN11QMainWindow10addToolBarEN2Qt11ToolBarAreaEP8QToolBar(void *self, int area, void *tb) {
    if (is_toolbar_wrapped(tb)) {
        return;
    }
    typedef void (*orig_fn_t)(void *, int, void *);
    static orig_fn_t orig_fn = NULL;
    if (!orig_fn) {
        orig_fn = (orig_fn_t)dlsym(RTLD_NEXT, "_ZN11QMainWindow10addToolBarEN2Qt11ToolBarAreaEP8QToolBar");
    }
    if (orig_fn) {
        orig_fn(self, area, tb);
    }
}

#define SONOMA_SIDEBAR_MIN_WIDTH 175
#define SONOMA_SIDEBAR_IDEAL_WIDTH 190
#define SONOMA_SIDEBAR_MAX_WIDTH 210

static void *g_places_docks[8];
static int g_places_dock_count = 0;

static void clamp_places_dock_width(void *dock) {
    if (!dock) return;
    _ZN7QWidget15setMinimumWidthEi(dock, SONOMA_SIDEBAR_MIN_WIDTH);
    _ZN7QWidget15setMaximumWidthEi(dock, SONOMA_SIDEBAR_MAX_WIDTH);
}

static void clamp_all_places_docks(void) {
    for (int i = 0; i < g_places_dock_count; i++) {
        clamp_places_dock_width(g_places_docks[i]);
    }
}

void _ZN11QMainWindow13addDockWidgetEN2Qt14DockWidgetAreaEP11QDockWidget(void *self, int area, void *dock) {
    typedef void (*orig_fn_t)(void *, int, void *);
    static orig_fn_t orig_fn = NULL;
    if (!orig_fn) {
        orig_fn = (orig_fn_t)dlsym(RTLD_NEXT, "_ZN11QMainWindow13addDockWidgetEN2Qt14DockWidgetAreaEP11QDockWidget");
    }
    if (orig_fn) {
        orig_fn(self, area, dock);
    }
    if (!dock) return;

    QString obj_name = {0};
    _ZNK7QObject10objectNameEv(&obj_name, dock);
    int is_places = qstring_equals_ascii(&obj_name, "placesDock");
    int is_terminal = (area == 8 || qstring_equals_ascii(&obj_name, "terminalDock"));
    int is_folders = qstring_equals_ascii(&obj_name, "foldersDock");
    int is_info = (area == 2 || qstring_equals_ascii(&obj_name, "infoDock"));
    qstring_free(&obj_name);

    void *empty_title = calloc(1, 128);
    if (empty_title) {
        _ZN7QWidgetC1EPS_6QFlagsIN2Qt10WindowTypeEE(empty_title, dock, 0);
        _ZN7QWidget14setFixedHeightEi(empty_title, 0);
        _ZN11QDockWidget17setTitleBarWidgetEP7QWidget(dock, empty_title);
    }

    if (is_terminal) {
        g_terminal_dock = dock;
        _ZN7QWidget14setFixedHeightEi(dock, 0);
        _ZN7QWidget4hideEv(dock);
        return;
    }

    if (is_folders || is_info) {
        if (g_other_hidden_dock_count < 16) {
            g_other_hidden_docks[g_other_hidden_dock_count++] = dock;
        }
        _ZN7QWidget4hideEv(dock);
        return;
    }

    if (is_places || area == 1) {
        clamp_places_dock_width(dock);
        int known = 0;
        for (int i = 0; i < g_places_dock_count; i++) {
            if (g_places_docks[i] == dock) {
                known = 1;
                break;
            }
        }
        if (!known && g_places_dock_count < 8) {
            g_places_docks[g_places_dock_count++] = dock;
        }
    }
}

void _ZN7QWidget10setVisibleEb(void *self, int visible) {
    typedef void (*orig_fn_t)(void *, int);
    static orig_fn_t orig_fn = NULL;
    if (!orig_fn) {
        orig_fn = (orig_fn_t)dlsym(RTLD_NEXT, "_ZN7QWidget10setVisibleEb");
    }
    if (self && self == g_terminal_dock && visible) {
        if (orig_fn) {
            orig_fn(self, 0);
        }
        if (g_show_terminal_panel_action) {
            _ZN7QAction10setCheckedEb(g_show_terminal_panel_action, 0);
        }
        if (g_finder_ready && g_open_terminal_action) {
            _ZN7QAction8activateENS_11ActionEventE(g_open_terminal_action, 0);
        }
        return;
    }
    if (orig_fn) {
        orig_fn(self, visible);
    }
}

int _ZN11QDockWidget5eventEP6QEvent(void *self, void *ev) {
    typedef int (*orig_fn_t)(void *, void *);
    static orig_fn_t orig_fn = NULL;
    if (!orig_fn) {
        orig_fn = (orig_fn_t)dlsym(RTLD_NEXT, "_ZN11QDockWidget5eventEP6QEvent");
    }

    uint16_t ev_type = ev ? *(const uint16_t *)((const char *)ev + 8) : 0;

    if (self && self == g_terminal_dock && (ev_type == 17 || ev_type == 26)) { /* QEvent::Show || QEvent::ShowToParent */
        _ZN7QWidget4hideEv(self);
        if (g_show_terminal_panel_action) {
            _ZN7QAction10setCheckedEb(g_show_terminal_panel_action, 0);
        }
        if (g_finder_ready && g_open_terminal_action) {
            _ZN7QAction8activateENS_11ActionEventE(g_open_terminal_action, 0);
        }
        return 1;
    }

    return orig_fn ? orig_fn(self, ev) : 0;
}

int64_t _ZNK15KFilePlacesView8sizeHintEv(void *self) {
    (void)self;
    int32_t w = SONOMA_SIDEBAR_IDEAL_WIDTH;
    int32_t h = 400;
    return ((int64_t)h << 32) | (uint32_t)w;
}

void _ZNK9QListView18initViewItemOptionEP20QStyleOptionViewItem(const void *self, void *option) {
    typedef void (*orig_fn_t)(const void *, void *);
    static orig_fn_t orig_fn = NULL;
    if (!orig_fn) {
        orig_fn = (orig_fn_t)dlsym(RTLD_NEXT, "_ZNK9QListView18initViewItemOptionEP20QStyleOptionViewItem");
    }
    if (orig_fn) {
        orig_fn(self, option);
    }
    if (self && option && is_places_view(self)) {
        /* Mantém QStyle::State_Active (0x10000) para que KFilePlacesViewDelegate use HighlightedText (#ffffff) sobre a pílula Accent mesmo sem foco no painel Places */
        uint32_t state = 0;
        memcpy(&state, (const char *)option + 8, sizeof(state));
        state |= 0x10000U;
        memcpy((char *)option + 8, &state, sizeof(state));
    }
}

QColorRaw _ZNK23KStandardItemListWidget9textColorERK7QWidget(const void *self, const void *widget) {
    typedef QColorRaw (*orig_fn_t)(const void *, const void *);
    typedef int (*is_sel_fn_t)(const void *);
    static orig_fn_t orig_fn = NULL;
    static is_sel_fn_t is_sel_fn = NULL;
    static int resolved = 0;

    if (!orig_fn) {
        orig_fn = (orig_fn_t)dlsym(RTLD_NEXT, "_ZNK23KStandardItemListWidget9textColorERK7QWidget");
    }
    if (!resolved) {
        is_sel_fn = (is_sel_fn_t)dlsym(RTLD_DEFAULT, "_ZNK15KItemListWidget10isSelectedEv");
        resolved = 1;
    }

    if (self && is_sel_fn && is_sel_fn(self)) {
        /* QColor(255, 255, 255, 255) puro em ambos os modos Claro e Escuro para itens selecionados pelo Accent */
        QColorRaw white = {0xffffffff00000001ULL, 0x00000000ffffffffULL};
        return white;
    }

    if (orig_fn) {
        return orig_fn(self, widget);
    }

    QColorRaw fallback = {0xffffffff00000001ULL, 0x00000000ffffffffULL};
    return fallback;
}

void *_ZNK23KStandardItemListWidget13pixmapForIconERK7QStringRK5QSizeN5QIcon4ModeE(
    void *sret, const void *self, const void *name, const void *size, int mode) {
    typedef void *(*orig_fn_t)(void *, const void *, const void *, const void *, int);
    typedef int (*is_sel_fn_t)(const void *);
    static orig_fn_t orig_fn = NULL;
    static is_sel_fn_t is_sel_fn = NULL;
    static int resolved = 0;

    if (!orig_fn) {
        orig_fn = (orig_fn_t)dlsym(RTLD_NEXT, "_ZNK23KStandardItemListWidget13pixmapForIconERK7QStringRK5QSizeN5QIcon4ModeE");
    }
    if (!resolved) {
        is_sel_fn = (is_sel_fn_t)dlsym(RTLD_DEFAULT, "_ZNK15KItemListWidget10isSelectedEv");
        resolved = 1;
    }

    if (self && is_sel_fn && is_sel_fn(self) && mode != 1) {
        /* QIcon::Selected (3) garante ícones simbólicos brancos (#ffffff) quando selecionados pelo Accent */
        mode = 3;
    }

    return orig_fn ? orig_fn(sret, self, name, size, mode) : sret;
}

void _ZN15KFilePlacesView9showEventEP10QShowEvent(void *self, void *ev) {
    typedef void (*orig_fn_t)(void *, void *);
    static orig_fn_t orig_fn = NULL;
    if (!orig_fn) {
        orig_fn = (orig_fn_t)dlsym(RTLD_NEXT, "_ZN15KFilePlacesView9showEventEP10QShowEvent");
    }
    if (self) {
        _ZN15KFilePlacesView25setAutoResizeItemsEnabledEb(self, 0);
        _ZN7QWidget15setMinimumWidthEi(self, SONOMA_SIDEBAR_MIN_WIDTH);
        _ZN7QWidget15setMaximumWidthEi(self, SONOMA_SIDEBAR_MAX_WIDTH);
        _ZN7QWidget18setContentsMarginsEiiii(self, 8, 12, 8, 12);
    }
    clamp_all_places_docks();
    if (orig_fn) {
        orig_fn(self, ev);
    }
}

void _ZN13KXmlGuiWindow23applyMainWindowSettingsERK12KConfigGroup(void *self, const void *cg) {
    typedef void (*orig_fn_t)(void *, const void *);
    static orig_fn_t orig_fn = NULL;
    if (!orig_fn) {
        orig_fn = (orig_fn_t)dlsym(RTLD_NEXT, "_ZN13KXmlGuiWindow23applyMainWindowSettingsERK12KConfigGroup");
    }
    if (orig_fn) {
        orig_fn(self, cg);
    }
    if (self) {
        QString empty_name = {0};
        void *tb = _ZN11KMainWindow7toolBarERK7QString(self, &empty_name);
        if (tb) {
            _ZN7QWidget4showEv(tb);
        }
    }
    if (!g_finder_ready) {
        hide_non_sidebar_docks();
    }
    bind_kitty_terminal_actions();
    clamp_all_places_docks();
}

int _ZN13KXmlGuiWindow5eventEP6QEvent(void *self, void *ev) {
    typedef int (*orig_fn_t)(void *, void *);
    static orig_fn_t orig_fn = NULL;
    if (!orig_fn) {
        orig_fn = (orig_fn_t)dlsym(RTLD_NEXT, "_ZN13KXmlGuiWindow5eventEP6QEvent");
    }

    uint16_t ev_type = ev ? *(const uint16_t *)((const char *)ev + 8) : 0;

    if (ev_type == 17) { /* QEvent::Show */
        apply_sonoma_finder_layout(self);
        clamp_all_places_docks();
    } else if (ev_type == 14) { /* QEvent::Resize */
        clamp_all_places_docks();
    }

    int ret = orig_fn ? orig_fn(self, ev) : 0;

    if (ev_type == 33 || ev_type == 17) { /* QEvent::WindowTitleChange || QEvent::Show */
        TrackedWindow *tw = find_tracked(self);
        if (tw) {
            update_sonoma_title(tw);
        }
    } else if (ev_type == 38 || ev_type == 39 || ev_type == 210) {
        /* QEvent::ApplicationPaletteChange (38) || QEvent::PaletteChange (39) || QEvent::ThemeChange (210) */
        reload_sonoma_theme_live();
    } else if (g_finder_ready && (ev_type == 24 || ev_type == 77 || ev_type == 100 || ev_type == 36)) {
        /* QEvent::WindowActivate (24) || QEvent::UpdateRequest (77) || QEvent::StyleChange (100) */
        if (has_kvconfig_mtime_changed()) {
            reload_sonoma_theme_live();
        }
    }

    return ret;
}
