#define _POSIX_C_SOURCE 200809L
#include "draw.h"

#include <Imlib2.h>
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>
#include <X11/Xatom.h>

static int dbg_enabled(void) {
    static int cached = -1;
    if (cached < 0) cached = (getenv("FOXDOCK_DEBUG") != NULL);
    return cached;
}

#define BORDER_WIDTH 2

static Window       tip_win  = 0;
static GC           tip_gc   = 0;
static XFontStruct *tip_font = NULL;
static int          tip_w    = 0;
static int          tip_h    = 0;

void draw_init(DockDraw *d, Display *dpy, Window win, int width, int height,
               int icon_size, int padding, const Palette *pal) {
    memset(d, 0, sizeof(*d));
    d->dpy = dpy;
    d->screen = DefaultScreen(dpy);
    d->win = win;
    d->width = width;
    d->height = height;
    d->icon_size = icon_size;
    d->padding = padding;
    d->hover_index = -1;
    d->active_index = -1;
    d->pal = *pal;
    d->gc = XCreateGC(dpy, win, 0, NULL);

    /* Double-Buffering: alles wird in ein Offscreen-Pixmap gezeichnet
     * und in einem Rutsch kopiert -- ohne das flackert jeder Hover-
     * Wechsel, weil Hintergrund und Icons in zwei Schritten sichtbar
     * werden. */
    d->buf = XCreatePixmap(dpy, win, (unsigned)width, (unsigned)height,
                           (unsigned)DefaultDepth(dpy, d->screen));

    imlib_context_set_display(dpy);
    imlib_context_set_visual(DefaultVisual(dpy, d->screen));
    imlib_context_set_colormap(DefaultColormap(dpy, d->screen));
}

static void draw_background(DockDraw *d) {
    XSetForeground(d->dpy, d->gc, d->pal.bg);
    XFillRectangle(d->dpy, d->buf, d->gc, 0, 0,
                   (unsigned)d->width, (unsigned)d->height);
}

static int resolve_icon_path(const DockDraw *d, const char *icon, char *out, size_t outsz) {
    if (icon && icon[0] == '/') {
        snprintf(out, outsz, "%s", icon);
        return 0;
    }
    /* Erst das konfigurierte Theme (palette.conf: icon_theme), dann
     * hicolor und zuletzt das klassische pixmaps-Verzeichnis. */
    const char *theme = d->pal.icon_theme;
    char theme_dirs[3][256];
    const char *roots[8];
    int n = 0;
    if (theme && *theme) {
        snprintf(theme_dirs[0], sizeof(theme_dirs[0]), "/usr/share/icons/%s/48x48/apps", theme);
        snprintf(theme_dirs[1], sizeof(theme_dirs[1]), "/usr/share/icons/%s/32x32/apps", theme);
        snprintf(theme_dirs[2], sizeof(theme_dirs[2]), "/usr/share/icons/%s/scalable/apps", theme);
        roots[n++] = theme_dirs[0];
        roots[n++] = theme_dirs[1];
        roots[n++] = theme_dirs[2];
    }
    roots[n++] = "/usr/share/icons/hicolor/48x48/apps";
    roots[n++] = "/usr/share/icons/hicolor/32x32/apps";
    roots[n++] = "/usr/share/pixmaps";
    roots[n] = NULL;
    /* Zwei Durchlaeufe: zuerst nur Rasterformate -- je nach imlib2-Build
     * kann SVG gar nicht dekodiert werden oder liefert Muell (z. B. 1x1).
     * SVG nur als letzter Ausweg. */
    static const char *raster[] = { ".png", ".xpm", NULL };
    static const char *vector[] = { ".svg", NULL };
    for (int pass = 0; pass < 2; pass++) {
        const char **exts = (pass == 0) ? raster : vector;
        for (int r = 0; roots[r]; r++) {
            for (int e = 0; exts[e]; e++) {
                snprintf(out, outsz, "%s/%s%s", roots[r], icon ? icon : "", exts[e]);
                FILE *f = fopen(out, "r");
                if (f) { fclose(f); return 0; }
            }
        }
    }
    if (dbg_enabled())
        fprintf(stderr, "foxdock: icon '%s' not found (theme '%s', hicolor, pixmaps)\n",
                icon ? icon : "(null)", theme && *theme ? theme : "(none)");
    return -1;
}

/* SVG in eine gecachte PNG rendern -- imlib2 kann SVG je nach Build
 * gar nicht dekodieren oder liefert Muell (z. B. 1x1).  Verfuegbare
 * Helfer werden der Reihe nach probiert; der Cache-Key enthaelt Groesse
 * und mtime der Quelle, ein Theme-Update invalidiert ihn also selbst. */
static int rasterize_svg(const char *svg_path, char *out, size_t outsz) {
    const char *home = getenv("HOME");
    if (!home || !*home) return -1;
    if (strlen(home) + 32 > 448) return -1;

    struct stat st;
    if (stat(svg_path, &st) != 0) return -1;

    char cache_dir[512];
    snprintf(cache_dir, sizeof(cache_dir), "%s/.cache/foxdock", home);
    if (mkdir(cache_dir, 0755) != 0 && errno != EEXIST) return -1;

    const char *base = strrchr(svg_path, '/');
    base = base ? base + 1 : svg_path;
    char cache_file[1024];
    snprintf(cache_file, sizeof(cache_file), "%s/%s-%ld-%ld.png",
             cache_dir, base, (long)st.st_size, (long)st.st_mtime);

    struct stat cst;
    if (stat(cache_file, &cst) == 0 && cst.st_size > 0) {
        snprintf(out, outsz, "%s", cache_file);
        return 0;
    }

    /* out_before_in: rsvg-convert/inkscape wollen '-o OUT IN',
     * convert/magick 'IN ... OUT'. */
    struct rasterizer {
        const char *exe;
        const char *pre[4];
        int         out_before_in;
    };
    static const struct rasterizer rasterizers[] = {
        { "rsvg-convert", { "-w", "64", "-h", "64" },      1 },
        { "inkscape",     { "-w", "64", "-h", "64" },      1 },
        { "convert",      { "-resize", "64x64", NULL },    0 },
        { "magick",       { "-resize", "64x64", NULL },    0 },
    };

    for (size_t i = 0; i < sizeof(rasterizers) / sizeof(rasterizers[0]); i++) {
        pid_t pid = fork();
        if (pid < 0) return -1;
        if (pid == 0) {
            char *argv[10];
            int a = 0;
            argv[a++] = (char *)rasterizers[i].exe;
            for (int k = 0; rasterizers[i].pre[k] && a < 8; k++)
                argv[a++] = (char *)rasterizers[i].pre[k];
            if (rasterizers[i].out_before_in) {
                argv[a++] = (char *)"-o";
                argv[a++] = cache_file;
                argv[a++] = (char *)svg_path;
            } else {
                argv[a++] = (char *)svg_path;
                argv[a++] = cache_file;
            }
            argv[a] = NULL;
            execvp(argv[0], argv);
            _exit(127);
        }
        int status = 0;
        waitpid(pid, &status, 0);
        if (WIFEXITED(status) && WEXITSTATUS(status) == 0 &&
            stat(cache_file, &cst) == 0 && cst.st_size > 0) {
            snprintf(out, outsz, "%s", cache_file);
            return 0;
        }
    }
    return -1;
}

static void draw_icon_fallback(DockDraw *d, int x, int y, int size, unsigned long fg) {
    XSetForeground(d->dpy, d->gc, fg);
    XDrawRectangle(d->dpy, d->buf, d->gc, x + 2, y + 2,
                   (unsigned)(size - 4), (unsigned)(size - 4));
}

static void draw_icon(DockDraw *d, const DockEntry *e, int idx, int y, int last) {
    int x = d->padding;
    int size = d->icon_size;

    /* Hover fuellt die ganze Zeile des Eintrags randlos: volle
     * Dock-Breite und den kompletten Slot (Tile + umliegendes
     * Padding).  Zeile 0 stoesst oben an den Rand, die letzte Zeile
     * unten; die runden Ecken schneidet die Shape-Maske ab, die
     * Border wird spaeter darueber gezeichnet. */
    int hovered = (idx == d->hover_index);
    if (hovered) {
        int step = d->icon_size + d->padding;
        int y0   = y - d->padding;
        int hh   = last ? (d->height - y0) : step;
        if (y0 < 0) { hh += y0; y0 = 0; }
        XSetForeground(d->dpy, d->gc, d->pal.accent);
        XFillRectangle(d->dpy, d->buf, d->gc, 0, y0,
                       (unsigned)d->width, (unsigned)hh);
    }
    unsigned long tile_fg = hovered ? d->pal.bg : d->pal.fg;

    char path[1024];
    if (resolve_icon_path(d, e->icon, path, sizeof(path)) != 0) {
        draw_icon_fallback(d, x, y, size, tile_fg);
        return;
    }
    size_t plen = strlen(path);
    if (plen > 4 && strcmp(path + plen - 4, ".svg") == 0) {
        char raster[1024];
        if (rasterize_svg(path, raster, sizeof(raster)) == 0) {
            snprintf(path, sizeof(path), "%s", raster);
        } else {
            if (dbg_enabled())
                fprintf(stderr, "foxdock: icon '%s' is SVG but no rasterizer "
                                "(rsvg-convert/inkscape/convert) available\n",
                        e->icon ? e->icon : "(null)");
            draw_icon_fallback(d, x, y, size, tile_fg);
            return;
        }
    }

    imlib_context_set_drawable(d->buf);
    Imlib_Image img = imlib_load_image(path);
    if (!img) {
        if (dbg_enabled())
            fprintf(stderr, "foxdock: icon '%s' found at '%s' but imlib2 cannot decode it\n",
                    e->icon ? e->icon : "(null)", path);
        draw_icon_fallback(d, x, y, size, tile_fg);
        return;
    }
    imlib_context_set_image(img);
    int iw = imlib_image_get_width();
    int ih = imlib_image_get_height();
    if (dbg_enabled())
        fprintf(stderr, "foxdock: icon '%s' -> '%s' (%dx%d)\n",
                e->icon ? e->icon : "(null)", path, iw, ih);
    if (iw >= 4 && ih >= 4) {
        imlib_render_image_on_drawable_at_size(x, y, size, size);
    } else {
        draw_icon_fallback(d, x, y, size, tile_fg);
    }
    imlib_free_image();
}

/* Polybar-Stil: schmale Akzent-Kante an oben, unten und rechts.
 * Links liegt das Dock an der Bildschirmkante an, dort bleibt es
 * kantenlos.  An den abgerundeten rechten Ecken folgt die Kante
 * dem Shape-Radius: die Aussenseite der Viertelkreise liegt genau
 * auf CORNER_RADIUS, damit nichts von der Maske abgeschnitten wird.
 * Wird nach den Icons gezeichnet, damit die Kante auch bei kleinen
 * paddings sichtbar bleibt. */
static void draw_border(DockDraw *d) {
    int b = BORDER_WIDTH;
    int w = d->width, h = d->height;
    int r = CORNER_RADIUS;
    if (r < b || w < 2 * r || h < 2 * r) r = 0;

    XSetForeground(d->dpy, d->gc, d->pal.accent);
    XSetLineAttributes(d->dpy, d->gc, (unsigned)b, LineSolid, CapButt, JoinMiter);

    int x_end = (r > 0) ? w - r + 2 : w - 1;
    XDrawLine(d->dpy, d->buf, d->gc, 0, b / 2, x_end, b / 2);
    XDrawLine(d->dpy, d->buf, d->gc, 0, h - b / 2, x_end, h - b / 2);

    if (r > 0) {
        int pr = r - b / 2;
        XDrawArc(d->dpy, d->buf, d->gc,
                 w - 2 * r + b / 2, b / 2, 2 * pr, 2 * pr, 0, 90 * 64);
        XDrawArc(d->dpy, d->buf, d->gc,
                 w - 2 * r + b / 2, h - 2 * r + b / 2, 2 * pr, 2 * pr,
                 270 * 64, 90 * 64);
        XDrawLine(d->dpy, d->buf, d->gc, w - b / 2, r, w - b / 2, h - r);
    } else {
        XDrawLine(d->dpy, d->buf, d->gc, w - 1, b / 2, w - 1, h - b / 2);
    }

    XSetLineAttributes(d->dpy, d->gc, 0, LineSolid, CapButt, JoinMiter);
}

void draw_repaint(DockDraw *d, const DockConfig *cfg) {
    draw_background(d);
    int y = d->padding;
    for (int i = 0; i < cfg->n_entries; i++) {
        draw_icon(d, &cfg->entries[i], i, y, i == cfg->n_entries - 1);
        y += d->icon_size + d->padding;
        if (y + d->icon_size > d->height) break;
    }
    draw_border(d);
    XCopyArea(d->dpy, d->buf, d->win, d->gc, 0, 0,
              (unsigned)d->width, (unsigned)d->height, 0, 0);
    XFlush(d->dpy);
}

/* Tooltip-Fenster einmalig erzeugen und danach nur noch mappen/unmappen. */
void draw_tooltip(DockDraw *d, const DockConfig *cfg, int idx, int parent_y) {
    if (idx < 0 || idx >= cfg->n_entries) return;
    const char *text = cfg->entries[idx].name;
    if (!text || !*text) text = cfg->entries[idx].exec;
    if (!text || !*text) return;

    if (dbg_enabled())
        fprintf(stderr, "tooltip: idx=%d text='%s' font=%p fg=%#lx bg2=%#lx\n",
                idx, text, (void*)tip_font, d->pal.fg, d->pal.bg2);

    /* --- Fenster + GC einmalig anlegen -------------------------------
     * Wichtig: _NET_WM_WINDOW_TYPE_TOOLTIP, nicht DOCK.  i3 behandelt
     * Dock-Fenster als statisch und rendert sie nach dem Mappen nicht
     * neu -- der Text bliebe unsichtbar.  Als TOOLTIP rendert i3 das
     * Fenster normal, und XDrawString wird sichtbar.
     *
     * background_pixel = None: Der X-Server fuellt das Fenster beim
     * Mappen nicht selbst, sonst ueberschreibt er unseren Text, den
     * wir nach dem Mappen zeichnen. */
    if (!tip_win) {
        XSetWindowAttributes attrs;
        attrs.override_redirect = True;
        attrs.background_pixel  = None;
        attrs.border_pixel      = d->pal.accent;
        attrs.event_mask        = ExposureMask;
        tip_win = XCreateWindow(d->dpy, DefaultRootWindow(d->dpy),
                                0, 0, 1, 1, 1,
                                CopyFromParent, InputOutput, CopyFromParent,
                                CWOverrideRedirect | CWBackPixel |
                                CWBorderPixel | CWEventMask, &attrs);

        XStoreName(d->dpy, tip_win, "FoxDockTooltip");

        Atom type = XInternAtom(d->dpy, "_NET_WM_WINDOW_TYPE", False);
        Atom tip  = XInternAtom(d->dpy, "_NET_WM_WINDOW_TYPE_TOOLTIP", False);
        XChangeProperty(d->dpy, tip_win, type, XA_ATOM, 32,
                        PropModeReplace, (unsigned char *)&tip, 1);

        tip_gc = XCreateGC(d->dpy, tip_win, 0, NULL);
    }

    /* --- Font laden (einmalig, ausserhalb des if-Blocks!) ------------
     * XSetFont muss NACH dem Laden aufgerufen werden.  Steht der Block
     * im if (!tip_win), wird beim ersten Aufruf kein Font gesetzt,
     * weil tip_font dann noch NULL ist -- und beim zweiten Aufruf wird
     * XSetFont nicht mehr erreicht.  Ergebnis: GC ohne Font,
     * XDrawString zeichnet unsichtbar. */
    if (!tip_font) {
        const char *font_names[] = {
            "6x13", "9x15", "fixed",
            "-*-fixed-*-*-*-*-*-*-*-*-*-*-*-*",
            "-misc-fixed-*-*-*-*-13-*-*-*-*-*-*-*",
            NULL
        };
        for (int i = 0; font_names[i] && !tip_font; i++) {
            tip_font = XLoadQueryFont(d->dpy, font_names[i]);
            if (tip_font && dbg_enabled()) {
                fprintf(stderr, "foxdock: tooltip font '%s' loaded\n", font_names[i]);
            }
        }
        if (tip_font) {
            XSetFont(d->dpy, tip_gc, tip_font->fid);
        } else {
            fprintf(stderr, "foxdock: no usable X font for tooltip\n");
        }
    }

    /* --- Groesse an Text anpassen ------------------------------------ */
    int text_len = (int)strlen(text);
    int text_w   = tip_font ? XTextWidth(tip_font, text, text_len)
                            : text_len * 7;
    int ascent   = tip_font ? tip_font->ascent  : 11;
    int descent  = tip_font ? tip_font->descent : 3;
    int w = text_w + 12;
    int h = ascent + descent + 8;

    if (dbg_enabled())
        fprintf(stderr, "  geometry: text_w=%d ascent=%d descent=%d w=%d h=%d\n",
                text_w, ascent, descent, w, h);

    if (w != tip_w || h != tip_h) {
        XMoveResizeWindow(d->dpy, tip_win, 0, 0, (unsigned)w, (unsigned)h);
        tip_w = w; tip_h = h;
    }

    /* --- Position: rechts neben dem Icon, vertikal zentriert --------- */
    int icon_y = parent_y + d->padding + idx * (d->icon_size + d->padding);
    int x = d->width + 4;
    int y = icon_y + (d->icon_size - h) / 2;
    int scr_h = DisplayHeight(d->dpy, d->screen);
    if (y + h > scr_h) y = scr_h - h;
    if (y < 0) y = 0;
    XMoveWindow(d->dpy, tip_win, x, y);

    if (dbg_enabled())
        fprintf(stderr, "  position: x=%d y=%d icon_y=%d\n", x, y, icon_y);

    /* --- Mappen, dann zeichnen ---------------------------------------
     * Erst mappen und synchronisieren, dann zeichnen.  So ist
     * sichergestellt, dass der X-Server das Fenster nicht mehr mit
     * background_pixel fuellt, nachdem wir gezeichnet haben. */
    XMapRaised(d->dpy, tip_win);
    XRaiseWindow(d->dpy, tip_win);
    XSync(d->dpy, False);

    XSetForeground(d->dpy, tip_gc, d->pal.bg2);
    XFillRectangle(d->dpy, tip_win, tip_gc, 0, 0, (unsigned)w, (unsigned)h);
    XSetForeground(d->dpy, tip_gc, d->pal.fg);
    XDrawString(d->dpy, tip_win, tip_gc, 6, 4 + ascent, text, text_len);
    XSync(d->dpy, False);

    if (dbg_enabled())
        fprintf(stderr, "  drew at y=%d w=%d h=%d\n", 4 + ascent, w, h);
}

/* Border-Farbe des Tooltip-Fensters nach einem Palette-Reload
 * nachziehen (tip_win existiert evtl. noch nicht -> no-op). */
void draw_tooltip_border(DockDraw *d, unsigned long color) {
    if (tip_win) {
        XSetWindowBorder(d->dpy, tip_win, color);
    }
}

void draw_tooltip_hide(DockDraw *d) {
    if (tip_win) {
        XUnmapWindow(d->dpy, tip_win);
        XSync(d->dpy, False);
    }
}

void draw_cleanup(DockDraw *d) {
    if (d->buf) { XFreePixmap(d->dpy, d->buf); d->buf = 0; }
    if (d->gc) { XFreeGC(d->dpy, d->gc); d->gc = 0; }
    if (tip_gc) { XFreeGC(d->dpy, tip_gc); tip_gc = 0; }
    if (tip_font) { XFreeFont(d->dpy, tip_font); tip_font = NULL; }
    if (tip_win) { XDestroyWindow(d->dpy, tip_win); tip_win = 0; }
}
