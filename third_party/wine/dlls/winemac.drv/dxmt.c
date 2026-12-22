/*
 * Miro Metal Bridge: MACDRV interface for DXMT
 *
 * Copyright 2026 Miro contributors
 *
 * This library is free software; you can redistribute it and/or
 * modify it under the terms of the GNU Lesser General Public
 * License as published by the Free Software Foundation; either
 * version 2.1 of the License, or (at your option) any later version.
 *
 * This library is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
 * Lesser General Public License for more details.
 *
 * You should have received a copy of the GNU Lesser General Public
 * License along with this library; if not, write to the Free Software
 * Foundation, Inc., 51 Franklin St, Fifth Floor, Boston, MA 02110-1301, USA
 */

/*
 * DXMT (https://github.com/3Shain/dxmt) renders Direct3D 10/11 with Metal. Its Unix library asks the
 * Mac driver for a Metal view on a window through an exported `macdrv_functions` table, the interface
 * CrossOver provides. That table hands out the driver's window data and DXMT reads the first four
 * fields of it, laid out as { hwnd, cocoa_window, cocoa_view, client_cocoa_view }.
 *
 * This driver keeps neither that layout nor a permanent client view: Vulkan and OpenGL draw into
 * client surfaces instead. So the table exported here does not expose the real window data. Each
 * get_win_data() call creates a client surface for the window, exactly like the Vulkan path does, and
 * returns a small record in the layout DXMT expects that points at the surface's view. DXMT then puts
 * its Metal view inside that view, the same way MetalViewSwapChain does for Vulkan.
 *
 * Unlike Vulkan, DXMT presents straight to its CAMetalLayer and never calls back into the driver, so
 * nothing else would keep the view visible and positioned. Surfaces that carry a DXMT view are therefore
 * re-presented whenever their window moves (macdrv_dxmt_window_pos_changed), and the window surface
 * flush leaves them visible (macdrv_dxmt_owns_view). The surface is released together with the view.
 *
 * A window of another process has no view here. That is how a Chromium browser draws: its GPU process
 * presents into a child window of the browser process. DXMT then gets a Metal layer that this process
 * exports through a CAContext (a WineCAContextSwapChain, as Vulkan uses for top-level windows of other
 * processes), and the window's process is told its ID with WM_MACDRV_CREATE_REMOTE_LAYER. There,
 * macdrv_dxmt_show_remote_layer() creates a client surface for the window and puts a CALayerHost for
 * that ID in its view. From then on that view is kept in place like one with a DXMT view in it. This
 * is also how Chromium shows its own GPU process's layers on macOS.
 */

#if 0
#pragma makedep unix
#endif

#include "config.h"

#include <dispatch/dispatch.h>
#include <errno.h>
#include <signal.h>

#include "macdrv.h"

WINE_DEFAULT_DEBUG_CHANNEL(macdrv);

/* The part of CrossOver's struct macdrv_win_data that DXMT reads, followed by our own field */
struct dxmt_win_data
{
    HWND                  hwnd;
    WineWindow           *cocoa_window;
    WineContentView      *cocoa_view;
    WineContentView      *client_cocoa_view;
    struct dxmt_surface  *surface;
    struct dxmt_remote   *remote;
};

/* A client surface in a window of this process, and what is shown in it: the Metal view that DXMT
 * created, or the layer of another process (context_id, exported by the process pid) */
struct dxmt_surface
{
    struct list            entry;
    HWND                   hwnd;
    HWND                   toplevel;
    struct client_surface *client;
    WineContentView       *view;
    WineMetalView         *metal_view;
    unsigned int           context_id;
    pid_t                  pid;
};

/* A Metal layer of this process for a window of another one. DXMT gets its address as the view to
 * draw in and as the Metal view, so those two are only ever compared, never used as views. */
struct dxmt_remote
{
    struct list            entry;
    HWND                   hwnd;
    WineMetalSwapChain_id  swapchain;
};

/* Same order as CrossOver's table; DXMT reads fields by position */
struct macdrv_functions_t
{
    void (*macdrv_init_display_devices)(BOOL);
    struct dxmt_win_data *(*get_win_data)(HWND hwnd);
    void (*release_win_data)(struct dxmt_win_data *data);
    WineWindow *(*macdrv_get_cocoa_window)(HWND hwnd, BOOL require_on_screen);
    MTLDevice_id (*macdrv_create_metal_device)(void);
    void (*macdrv_release_metal_device)(MTLDevice_id device);
    WineMetalView *(*macdrv_view_create_metal_view)(WineContentView *view, MTLDevice_id device);
    CAMetalLayer *(*macdrv_view_get_metal_layer)(WineMetalView *view);
    void (*macdrv_view_release_metal_view)(WineMetalView *view);
    void (*on_main_thread)(dispatch_block_t block);
};

static pthread_mutex_t dxmt_mutex = PTHREAD_MUTEX_INITIALIZER;
static struct list dxmt_surfaces = LIST_INIT(dxmt_surfaces);
static struct list dxmt_remotes = LIST_INIT(dxmt_remotes);

/* Returned when there is nothing to draw into; DXMT does not check for NULL */
static struct dxmt_win_data no_window;


static void dxmt_update_views(HWND hwnd, BOOL may_hide);

static void dxmt_surface_free(struct dxmt_surface *surface)
{
    client_surface_release(surface->client);
    free(surface);
}


/* Whether a surface has something in it to keep on screen */
static inline BOOL dxmt_surface_is_shown(const struct dxmt_surface *surface)
{
    return surface->metal_view || surface->context_id;
}


/* Returns the remote layer that DXMT knows by this address, if it is one. Called with the mutex held. */
static struct dxmt_remote *dxmt_find_remote(const void *ptr)
{
    struct dxmt_remote *remote;

    LIST_FOR_EACH_ENTRY(remote, &dxmt_remotes, struct dxmt_remote, entry)
        if (remote == ptr) return remote;
    return NULL;
}


/* The first half of a remote layer: something to hand to DXMT in place of a view */
static struct dxmt_remote *dxmt_remote_create(HWND hwnd)
{
    struct dxmt_remote *remote;
    DWORD pid = 0;

    if (!NtUserGetWindowThread(hwnd, &pid) || pid == GetCurrentProcessId()) return NULL;
    if (!(remote = calloc(1, sizeof(*remote)))) return NULL;
    remote->hwnd = hwnd;

    pthread_mutex_lock(&dxmt_mutex);
    list_add_tail(&dxmt_remotes, &remote->entry);
    pthread_mutex_unlock(&dxmt_mutex);
    return remote;
}


static struct dxmt_win_data *dxmt_get_win_data(HWND hwnd)
{
    struct macdrv_win_data *data;
    struct dxmt_win_data *ret;
    struct dxmt_surface *surface;
    struct client_surface *client;
    WineWindow *cocoa_window;

    /* Only windows of this process have a Cocoa window to put a view in */
    if (!(data = get_win_data(hwnd)))
    {
        struct dxmt_remote *remote;

        if (!(ret = calloc(1, sizeof(*ret))) || !(remote = dxmt_remote_create(hwnd)))
        {
            free(ret);
            return &no_window;
        }
        ret->hwnd = hwnd;
        ret->cocoa_view = ret->client_cocoa_view = (WineContentView *)remote;
        ret->remote = remote;
        TRACE("hwnd %p of another process, remote %p\n", hwnd, remote);
        return ret;
    }
    cocoa_window = data->cocoa_window;
    release_win_data(data);

    if (!(ret = calloc(1, sizeof(*ret)))) return &no_window;
    ret->hwnd = hwnd;
    ret->cocoa_window = cocoa_window;

    if (!(surface = calloc(1, sizeof(*surface))) || !(client = macdrv_CreateClientSurface(hwnd, 0, FALSE)))
    {
        free(surface);
        return ret;
    }
    surface->client = client;
    surface->hwnd = hwnd;
    surface->toplevel = client->toplevel;
    surface->view = impl_from_client_surface(client)->cocoa_view;

    pthread_mutex_lock(&dxmt_mutex);
    list_add_tail(&dxmt_surfaces, &surface->entry);
    pthread_mutex_unlock(&dxmt_mutex);

    ret->cocoa_view = ret->client_cocoa_view = surface->view;
    ret->surface = surface;
    TRACE("hwnd %p view %p\n", hwnd, surface->view);
    return ret;
}


static void dxmt_release_win_data(struct dxmt_win_data *data)
{
    struct dxmt_surface *surface;
    struct dxmt_remote *remote;
    BOOL unused = FALSE;

    if (!data || data == &no_window) return;

    /* Neither is a remote layer that did not get as far as a swapchain */
    if ((remote = data->remote))
    {
        pthread_mutex_lock(&dxmt_mutex);
        if ((unused = !remote->swapchain)) list_remove(&remote->entry);
        pthread_mutex_unlock(&dxmt_mutex);
        if (unused) free(remote);
    }

    /* A surface that did not get a Metal view is not needed any more */
    if ((surface = data->surface))
    {
        pthread_mutex_lock(&dxmt_mutex);
        if ((unused = !surface->metal_view)) list_remove(&surface->entry);
        pthread_mutex_unlock(&dxmt_mutex);
        if (unused) dxmt_surface_free(surface);
    }
    free(data);
}


static WineWindow *dxmt_get_cocoa_window(HWND hwnd, BOOL require_on_screen)
{
    return macdrv_get_cocoa_window(hwnd, !!require_on_screen);
}


/* The second half of a remote layer: the layer itself, which also tells the window's process */
static WineMetalView *dxmt_remote_create_swapchain(struct dxmt_remote *remote)
{
    WineMetalSwapChain_id swapchain;
    HWND hwnd = remote->hwnd;
    RECT rect;

    /* DXMT gives the layer its device and, with the size of its pictures, its real size */
    if (!NtUserGetClientRect(hwnd, &rect, NtUserGetWinMonitorDpi(hwnd, MDT_RAW_DPI))) return NULL;
    if (!(swapchain = macdrv_create_offscreen_swapchain(hwnd, cgrect_from_rect(rect)))) return NULL;

    pthread_mutex_lock(&dxmt_mutex);
    if (dxmt_find_remote(remote) && !remote->swapchain)
    {
        remote->swapchain = swapchain;
        swapchain = NULL;
    }
    pthread_mutex_unlock(&dxmt_mutex);

    if (swapchain)
    {
        macdrv_destroy_swapchain(swapchain);
        return NULL;
    }
    TRACE("hwnd %p remote %p\n", hwnd, remote);
    return (WineMetalView *)remote;
}


static WineMetalView *dxmt_view_create_metal_view(WineContentView *view, MTLDevice_id device)
{
    struct dxmt_surface *surface;
    struct dxmt_remote *remote;
    struct client_surface *client = NULL;
    WineMetalView *metal_view;

    if (!view) return NULL;

    pthread_mutex_lock(&dxmt_mutex);
    remote = dxmt_find_remote(view);
    pthread_mutex_unlock(&dxmt_mutex);
    if (remote) return dxmt_remote_create_swapchain(remote);

    if (!(metal_view = macdrv_view_create_metal_view(view, device))) return NULL;

    pthread_mutex_lock(&dxmt_mutex);
    LIST_FOR_EACH_ENTRY(surface, &dxmt_surfaces, struct dxmt_surface, entry)
    {
        if (surface->view != view || surface->metal_view) continue;
        surface->metal_view = metal_view;
        client = surface->client;
        client_surface_add_ref(client);
        break;
    }
    pthread_mutex_unlock(&dxmt_mutex);

    /* Until now macdrv_dxmt_owns_view() did not know this view, so GDI drawing on another thread may
     * have hidden it. */
    if (client)
    {
        client_surface_present(client);
        client_surface_release(client);
    }

    TRACE("view %p metal view %p\n", view, metal_view);
    return metal_view;
}


static CAMetalLayer *dxmt_view_get_metal_layer(WineMetalView *metal_view)
{
    WineMetalSwapChain_id swapchain = NULL;
    struct dxmt_remote *remote;

    pthread_mutex_lock(&dxmt_mutex);
    if ((remote = dxmt_find_remote(metal_view))) swapchain = remote->swapchain;
    pthread_mutex_unlock(&dxmt_mutex);

    if (remote) return swapchain ? macdrv_swapchain_get_layer(swapchain) : NULL;
    return macdrv_view_get_metal_layer(metal_view);
}


static void dxmt_view_release_metal_view(WineMetalView *metal_view)
{
    struct dxmt_surface *surface, *found = NULL;
    struct dxmt_remote *remote;
    HWND hwnd;

    pthread_mutex_lock(&dxmt_mutex);
    if ((remote = dxmt_find_remote(metal_view))) list_remove(&remote->entry);
    pthread_mutex_unlock(&dxmt_mutex);
    if (remote)
    {
        /* This tells the window's process, too */
        TRACE("remote %p\n", remote);
        if (remote->swapchain) macdrv_destroy_swapchain(remote->swapchain);
        free(remote);
        return;
    }

    pthread_mutex_lock(&dxmt_mutex);
    LIST_FOR_EACH_ENTRY(surface, &dxmt_surfaces, struct dxmt_surface, entry)
    {
        if (surface->metal_view != metal_view) continue;
        list_remove(&surface->entry);
        found = surface;
        break;
    }
    pthread_mutex_unlock(&dxmt_mutex);

    TRACE("metal view %p\n", metal_view);
    macdrv_view_release_metal_view(metal_view);
    if (found)
    {
        hwnd = found->hwnd;
        dxmt_surface_free(found);
        /* Creating this surface hid any older one on the window. Bring that back. */
        dxmt_update_views(hwnd, FALSE);
    }
}


__attribute__((visibility("default"))) const struct macdrv_functions_t macdrv_functions =
{
    .macdrv_init_display_devices = NULL,
    .get_win_data = dxmt_get_win_data,
    .release_win_data = dxmt_release_win_data,
    .macdrv_get_cocoa_window = dxmt_get_cocoa_window,
    .macdrv_create_metal_device = macdrv_create_metal_device,
    .macdrv_release_metal_device = macdrv_release_metal_device,
    .macdrv_view_create_metal_view = dxmt_view_create_metal_view,
    .macdrv_view_get_metal_layer = dxmt_view_get_metal_layer,
    .macdrv_view_release_metal_view = dxmt_view_release_metal_view,
    .on_main_thread = NULL,
};


/***********************************************************************
 *              macdrv_dxmt_owns_view
 *
 * Whether a client view carries a DXMT Metal view. Called with the window data locked.
 */
bool macdrv_dxmt_owns_view(WineContentView *view)
{
    struct dxmt_surface *surface;
    bool ret = false;

    if (!view) return false;

    pthread_mutex_lock(&dxmt_mutex);
    LIST_FOR_EACH_ENTRY(surface, &dxmt_surfaces, struct dxmt_surface, entry)
    {
        if (surface->view != view || !dxmt_surface_is_shown(surface)) continue;
        ret = true;
        break;
    }
    pthread_mutex_unlock(&dxmt_mutex);

    return ret;
}


/* Whether a window is another one or somewhere inside it */
static BOOL dxmt_is_inside(HWND hwnd, HWND outer)
{
    for (; hwnd; hwnd = NtUserGetAncestor(hwnd, GA_PARENT))
        if (hwnd == outer) return TRUE;
    return FALSE;
}


/* Moves and shows the views in a window and in the windows inside it. Called without locks held.
 *
 * A window in between can hide a view as well, and nobody else would do that: a process that draws
 * goes on presenting. The layers of other processes always follow that. A view of this process only
 * does if the window really changed (may_hide), because some programs make a window visible with
 * SetWindowLong() alone, which does not get here. */
static void dxmt_update_views(HWND hwnd, BOOL may_hide)
{
    struct { struct client_surface *client; HWND hwnd; HWND toplevel; BOOL remote; } *found = NULL;
    struct dxmt_surface *surface;
    UINT i, count = 0;

    pthread_mutex_lock(&dxmt_mutex);
    if (!list_empty(&dxmt_surfaces) && (found = calloc(list_count(&dxmt_surfaces), sizeof(*found))))
    {
        LIST_FOR_EACH_ENTRY(surface, &dxmt_surfaces, struct dxmt_surface, entry)
        {
            if (!dxmt_surface_is_shown(surface)) continue;
            client_surface_add_ref(surface->client);
            found[count].client = surface->client;
            found[count].hwnd = surface->hwnd;
            found[count].toplevel = surface->toplevel;
            found[count++].remote = surface->context_id != 0;
        }
    }
    pthread_mutex_unlock(&dxmt_mutex);

    for (i = 0; i < count; i++)
    {
        if (found[i].toplevel == hwnd || dxmt_is_inside(found[i].hwnd, hwnd))
        {
            client_surface_present(found[i].client);
            if (found[i].remote || (may_hide && NtUserGetAncestor(found[i].hwnd, GA_ROOT) != found[i].hwnd))
            {
                /* win32u refreshes the toplevel of the surface in client_surface_present() */
                BOOL hidden = !NtUserIsWindowVisible(found[i].hwnd);
                struct macdrv_win_data *data = get_win_data(found[i].hwnd);

                /* The view is gone if its window is, even while DXMT still has its swapchain. The
                 * window forgets it first, with the window data locked. */
                if (data)
                {
                    if (data->client_view == impl_from_client_surface(found[i].client)->cocoa_view)
                        macdrv_set_view_hidden(data->client_view, hidden);
                    release_win_data(data);
                }
            }
        }
        client_surface_release(found[i].client);
    }
    free(found);
}


/***********************************************************************
 *              macdrv_dxmt_window_pos_changed
 *
 * Moves, shows and hides the DXMT views in a window after it changed, and those in its child windows.
 * Called without locks held.
 */
void macdrv_dxmt_window_pos_changed(HWND hwnd)
{
    dxmt_update_views(hwnd, TRUE);
}


/* Takes the layers of other processes out of the list that match, and gives them up. With all three
 * arguments empty, that is the ones whose process no longer exists. */
static void dxmt_remove_remote_layers(HWND hwnd, unsigned int context_id, BOOL whole_window)
{
    struct list removed = LIST_INIT(removed);
    struct dxmt_surface *surface, *next;

    pthread_mutex_lock(&dxmt_mutex);
    LIST_FOR_EACH_ENTRY_SAFE(surface, next, &dxmt_surfaces, struct dxmt_surface, entry)
    {
        if (!surface->context_id) continue;
        if (whole_window) { if (surface->hwnd != hwnd) continue; }
        else if (context_id) { if (surface->hwnd != hwnd || surface->context_id != context_id) continue; }
        else if (surface->pid <= 0 || kill(surface->pid, 0) != -1 || errno != ESRCH) continue;
        list_remove(&surface->entry);
        list_add_tail(&removed, &surface->entry);
    }
    pthread_mutex_unlock(&dxmt_mutex);

    LIST_FOR_EACH_ENTRY_SAFE(surface, next, &removed, struct dxmt_surface, entry)
    {
        TRACE("hwnd %p context_id %u pid %d\n", surface->hwnd, surface->context_id, (int)surface->pid);
        dxmt_surface_free(surface);
    }
}


/***********************************************************************
 *              macdrv_dxmt_show_remote_layer
 *
 * Shows in a window of this process what another process draws for it. Called on the window's thread
 * when the message of that process arrives, without locks held.
 */
void macdrv_dxmt_show_remote_layer(HWND hwnd, unsigned int context_id, pid_t pid)
{
    struct dxmt_surface *surface;
    struct client_surface *client;

    /* A process that crashed released nothing. This is where its successor turns up. */
    dxmt_remove_remote_layers(0, 0, FALSE);

    if (!context_id || !NtUserIsWindow(hwnd)) return;
    if (!(surface = calloc(1, sizeof(*surface))) || !(client = macdrv_CreateClientSurface(hwnd, 0, FALSE)))
    {
        free(surface);
        return;
    }
    surface->client = client;
    surface->hwnd = hwnd;
    surface->toplevel = client->toplevel;
    surface->view = impl_from_client_surface(client)->cocoa_view;
    surface->context_id = context_id;
    surface->pid = pid;
    macdrv_view_show_remote_layer(surface->view, context_id);

    pthread_mutex_lock(&dxmt_mutex);
    list_add_tail(&dxmt_surfaces, &surface->entry);
    pthread_mutex_unlock(&dxmt_mutex);

    TRACE("hwnd %p context_id %u pid %d view %p\n", hwnd, context_id, (int)pid, surface->view);
    /* The surface came up visible. Its window may not be. */
    dxmt_update_views(hwnd, FALSE);
}


/***********************************************************************
 *              macdrv_dxmt_remove_remote_layer
 *
 * The other process released its layer.
 */
void macdrv_dxmt_remove_remote_layer(HWND hwnd, unsigned int context_id)
{
    if (!context_id) return;
    dxmt_remove_remote_layers(hwnd, context_id, FALSE);
    /* Creating its surface hid any older one on the window. Bring that back. */
    dxmt_update_views(hwnd, FALSE);
}


/***********************************************************************
 *              macdrv_dxmt_window_destroyed
 *
 * A window of this process is going away, and with it what other processes drew for it. They may
 * never release that, and nothing else would take their view out of the toplevel window.
 */
void macdrv_dxmt_window_destroyed(HWND hwnd)
{
    dxmt_remove_remote_layers(hwnd, 0, TRUE);
}
