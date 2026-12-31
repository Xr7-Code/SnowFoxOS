/* ============================================================
 *  SnowFoxOS v4 — foxdock
 *  Vertical icon dock at the left edge, Xlib + Imlib2 only.
 * ============================================================ */
#define _DEFAULT_SOURCE
#define _POSIX_C_SOURCE 200809L
#include <X11/Xlib.h>
#include <X11/Xutil.h>
#include <X11/Xatom.h>
#include <X11/extensions/shape.h>

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <signal.h>
#include <time.h>
#include <poll.h>
#include <sys/stat.h>
#include <sys/types.h>

#include "config.h"
#include "palette.h"
#include "draw.h"
#include "launcher.h"

#define FALLBACK_PALETTE "/etc/snowfox/palette.conf"
#define TOOLTIP_DELAY_MS 500

static volatile sig_atomic_t g_reload  = 0;
static volatile sig_atomic_t g_quit    = 0;
static volatile sig_atomic_t g_repaint = 0;

static void on_sighup(int sig)  { (void)sig; g_reload  = 1; }
static void on_sigterm(int sig) { (void)sig; g_quit    = 1; }
static void on_sigint(int sig)  { (void)sig; g_quit    = 1; }
static void on_expose(int sig)  { (void)sig; g_repaint = 1; }

static long now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (long)ts.tv_sec * 1000L + ts.tv_nsec / 1000000L;
}

/* Debug-Logging nur wenn FOXDOCK_DEBUG gesetzt ist; ohne das mueellt
 * jede Mausbewegung .xsession-errors voll. */
static int dbg_enabled(void) {
    static int cached = -1;
    if (cached < 0) cached = (getenv("FOXDOCK_DEBUG") != NULL);
    return cached;
}

/* Exakter Treffertest: nur echte Icon-Kacheln zaehlen, nicht die
 * Padding-Luecken dazwischen oder den Leerraum unter dem letzten Icon. */
static int hit_index(const DockConfig *cfg, int y) {
    int step = cfg->icon_size + cfg->padding;
    int rel  = y - cfg->padding;
    if (rel < 0) return -1;
    int idx    = rel / step;
    int offset = rel % step;
    if (idx >= cfg->n_entries || offset >= cfg->icon_size) return -1;
    return idx;
}

static char *palette_path(void) {
    static char buf[1024];
    const char *home = getenv("HOME");
    if (home) {
        snprintf(buf, sizeof(buf), "%s/.config/snowfox/palette.conf", home);
        struct stat st;
        if (stat(buf, &st) == 0) return buf;
    }
    snprintf(buf, sizeof(buf), "%s", FALLBACK_PALETTE);
    return buf;
}

static char *dock_conf_path(void) {
    static char buf[1024];
    const char *home = getenv("HOME");
    if (home) {
        snprintf(buf, sizeof(buf), "%s/.config/foxdock/dock.conf", home);
        return buf;
    }
    return NULL;
}

static void apply_rounded_corners(Display *dpy, Window win, int w, int h, int r) {
    Pixmap mask = XCreatePixmap(dpy, win, (unsigned)w, (unsigned)h, 1);
    GC gc = XCreateGC(dpy, mask, 0, NULL);

    XSetForeground(dpy, gc, 0);
    XFillRectangle(dpy, mask, gc, 0, 0, (unsigned)w, (unsigned)h);

    XSetForeground(dpy, gc, 1);
    XFillRectangle(dpy, mask, gc, 0, 0,
                   (unsigned)(w - r), (unsigned)h);
    XFillRectangle(dpy, mask, gc, w - r, r,
                   (unsigned)r, (unsigned)(h - 2*r));

    XFillArc(dpy, mask, gc, w - r*2, 0,
             r*2, r*2, 0*64, 90*64);
    XFillArc(dpy, mask, gc, w - r*2, h - r*2,
             r*2, r*2, 270*64, 90*64);

    XShapeCombineMask(dpy, win, ShapeBounding, 0, 0, mask, ShapeSet);
    XFreePixmap(dpy, mask);
    XFreeGC(dpy, gc);
}

int main(void) {
    Display *dpy = XOpenDisplay(NULL);
    if (!dpy) {
        fprintf(stderr, "foxdock: cannot open display\n");
        return 1;
    }
    int screen = DefaultScreen(dpy);

    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = on_sighup;  sigaction(SIGHUP,  &sa, NULL);
    sa.sa_handler = on_sigterm; sigaction(SIGTERM, &sa, NULL);
    sa.sa_handler = on_sigint;  sigaction(SIGINT,  &sa, NULL);
    sa.sa_handler = on_expose;  sigaction(SIGUSR1, &sa, NULL);

    DockConfig cfg = {0};
    const char *conf = dock_conf_path();
    config_load(conf, &cfg);

    int width  = cfg.icon_size + 2 * cfg.padding;
    int height = cfg.padding + cfg.n_entries * (cfg.icon_size + cfg.padding);
    if (height < 200) height = 200;

    int screen_height = DisplayHeight(dpy, screen);
    int y_pos = (screen_height - height) / 2;
    if (y_pos < 0) y_pos = 0;

    Palette pal;
    memset(&pal, 0, sizeof(pal));
    if (palette_reload(dpy, screen, palette_path(), &pal) != 0) {
        fprintf(stderr, "foxdock: palette not found, using defaults\n");
    }

    fprintf(stderr, "foxdock: palette fg=%#lx bg=%#lx bg2=%#lx accent=%#lx icon_theme=%s\n",
            pal.fg, pal.bg, pal.bg2, pal.accent, pal.icon_theme);

    XSetWindowAttributes attrs;
    attrs.override_redirect = True;
    attrs.background_pixel  = None;
    attrs.border_pixel      = 0;
    attrs.event_mask = ExposureMask | ButtonPressMask |
                       EnterWindowMask | LeaveWindowMask | PointerMotionMask;
    Window win = XCreateWindow(dpy, DefaultRootWindow(dpy),
                               0, y_pos, (unsigned)width, (unsigned)height, 0,
                               CopyFromParent, InputOutput, CopyFromParent,
                               CWOverrideRedirect | CWBackPixel |
                               CWBorderPixel | CWEventMask,
                               &attrs);
    XStoreName(dpy, win, "FoxDock");
    /* WM_CLASS setzen: ohne ihn matcht die dokumentierte i3-Regel
     * for_window [class="FoxDock"] ... nicht. */
    XClassHint ch;
    ch.res_name  = (char *)"FoxDock";
    ch.res_class = (char *)"FoxDock";
    XSetClassHint(dpy, win, &ch);

    apply_rounded_corners(dpy, win, width, height, CORNER_RADIUS);

    long strut[12] = {0};
    strut[0]  = width;
    strut[4]  = (long)y_pos;
    strut[5]  = (long)(y_pos + height - 1);
    Atom strut_atom = XInternAtom(dpy, "_NET_WM_STRUT_PARTIAL", False);
    XChangeProperty(dpy, win, strut_atom, XA_CARDINAL, 32,
                    PropModeReplace, (unsigned char *)strut, 12);

    /* Typ DOCK: i3 ignoriert override-redirect-Fenster ohnehin, picom
     * gibt dem Dock damit aber weder Schatten noch eigene Eckenrundung. */
    Atom type_atom = XInternAtom(dpy, "_NET_WM_WINDOW_TYPE", False);
    Atom dock_atom = XInternAtom(dpy, "_NET_WM_WINDOW_TYPE_DOCK", False);
    XChangeProperty(dpy, win, type_atom, XA_ATOM, 32,
                    PropModeReplace, (unsigned char *)&dock_atom, 1);

    /* Ganz nach unten im Stapel: i3 sortiert seine Fenster nur
     * untereinander, ein override-redirect-Fenster oben im Stapel bliebe
     * sonst ueber allem, auch ueber Vollbild.  Der Platz neben den
     * gekachelten Fenstern kommt aus "gaps left" in der i3-Config. */
    XLowerWindow(dpy, win);
    XMapWindow(dpy, win);

    DockDraw draw;
    draw_init(&draw, dpy, win, width, height,
              cfg.icon_size, cfg.padding, &pal);
    draw_repaint(&draw, &cfg);

    int hover = -1;
    int tooltip_idx = -1;
    long hover_since = 0;
    int running = 1;

    fprintf(stderr, "foxdock: ready, %d entries, dock at y=%d\n",
            cfg.n_entries, y_pos);

    while (running) {
        while (XPending(dpy)) {
            XEvent ev;
            XNextEvent(dpy, &ev);
            if (ev.type == Expose && ev.xexpose.count == 0) {
                draw_repaint(&draw, &cfg);
            } else if (ev.type == ButtonPress && ev.xbutton.button == Button1) {
                /* Als "schon gezeigt" markieren, sonst erscheint der
                 * Tooltip direkt nach dem Klick wieder. */
                draw_tooltip_hide(&draw);
                tooltip_idx = hover;
                int idx = hit_index(&cfg, ev.xbutton.y);
                if (idx >= 0 && idx < cfg.n_entries) {
                    launcher_run(cfg.entries[idx].exec, idx);
                }
            } else if (ev.type == MotionNotify) {
                int idx = hit_index(&cfg, ev.xmotion.y);

                if (dbg_enabled())
                    fprintf(stderr, "motion y=%d idx=%d hover=%d\n",
                            ev.xmotion.y, idx, hover);

                if (idx != hover) {
                    hover = idx;
                    draw.hover_index = hover;
                    hover_since = now_ms();
                    if (tooltip_idx != -1) {
                        tooltip_idx = -1;
                        draw_tooltip_hide(&draw);
                    }
                    draw_repaint(&draw, &cfg);
                }
            } else if (ev.type == EnterNotify) {
                if (ev.xcrossing.mode != NotifyNormal ||
                    ev.xcrossing.detail == NotifyInferior)
                    continue;
                int idx = hit_index(&cfg, ev.xcrossing.y);
                if (dbg_enabled())
                    fprintf(stderr, "enter y=%d idx=%d hover=%d\n",
                            ev.xcrossing.y, idx, hover);
                if (idx != hover) {
                    hover = idx;
                    draw.hover_index = hover;
                    hover_since = now_ms();
                    draw_repaint(&draw, &cfg);
                }
            } else if (ev.type == LeaveNotify) {
                /* Auch NotifyGrab/Ungrab auswerten: oeffnet sich z.B.
                 * Rofi, bliebe sonst Hover und Tooltip haengen. */
                if (ev.xcrossing.detail == NotifyInferior)
                    continue;
                if (dbg_enabled())
                    fprintf(stderr, "leave hover=%d\n", hover);
                if (hover != -1) {
                    hover = -1;
                    draw.hover_index = -1;
                    tooltip_idx = -1;
                    draw_tooltip_hide(&draw);
                    draw_repaint(&draw, &cfg);
                }
            }
        }

        if (hover >= 0 && tooltip_idx != hover &&
            now_ms() - hover_since >= TOOLTIP_DELAY_MS) {
            if (dbg_enabled())
                fprintf(stderr, "tooltip trigger: hover=%d tooltip_idx=%d elapsed=%ldms\n",
                        hover, tooltip_idx, now_ms() - hover_since);
            tooltip_idx = hover;
            draw_tooltip(&draw, &cfg, hover, y_pos);
        }

        if (g_reload) {
            g_reload = 0;
            Palette new_pal;
            if (palette_reload(dpy, screen, palette_path(), &new_pal) == 0) {
                pal      = new_pal;
                draw.pal = pal;
                XSetWindowBackground(dpy, win, pal.bg);
                draw_tooltip_border(&draw, pal.accent);
                if (tooltip_idx != -1) {
                    tooltip_idx = -1;
                    draw_tooltip_hide(&draw);
                }
                draw_repaint(&draw, &cfg);
            }
        }
        if (g_repaint) { g_repaint = 0; draw_repaint(&draw, &cfg); }
        if (g_quit)    { running = 0; }

        /* Blockierend auf X-Events oder Signale warten; ein fester
         * usleep-Poll wuerde 20x/s Dauer-Wakeups erzeugen.  Timeout nur
         * solange ein Tooltip-Trigger pending ist (Restzeit bis zum
         * Delay).  Signale unterbrechen poll() mit EINTR, die Flags
         * werden am Schleifenanfang geprueft. */
        int timeout_ms = -1;
        if (hover >= 0 && tooltip_idx != hover) {
            long remain = TOOLTIP_DELAY_MS - (now_ms() - hover_since);
            timeout_ms  = (remain > 0) ? (int)remain : 0;
        }
        struct pollfd pfd = { .fd = ConnectionNumber(dpy), .events = POLLIN };
        int poll_rc = poll(&pfd, 1, timeout_ms);
        (void)poll_rc;
    }

    draw_tooltip_hide(&draw);
    draw_cleanup(&draw);
    config_free(&cfg);
    XDestroyWindow(dpy, win);
    XCloseDisplay(dpy);
    return 0;
}

/*

I don't even want you (Want you)
No, you don't take up space
On any given Monday (Monday)
I'm forgetting how you taste
I killed the whole idea of you
Been dancing on your grave
'Cause I don't even want you
Then Friday screams your name

'Cause now you're in my head
My heart, my body parts
You're always coming back on the weekends
You're in every touch
And thought and every shot
No, I can't get you out of my system
(My system)

No, I can't get you out of my system

Hate the morning after
Hate the way you make me feel
I am a disaster
I just need to fix myself for real

'Cause now you're in my head
My heart, my body parts
You're always coming back on the weekends
You're in every touch
And thought and every shot
No, I can't get you out of my system
(My system)

No, I can't get you out of my system
No, I can't get you out of my system

If I deleted all the memories of you and me
And barricaded my walls
If I encrypted all my feelings for security
It wouldn't matter at all

'Cause now you're in my head
My heart, my body parts
You're always coming back on the weekends
You're in every touch
And thought and every shot
No, I can't get you out of my system

(My, my, my system)
No, I can't get you out of my system 

*/
