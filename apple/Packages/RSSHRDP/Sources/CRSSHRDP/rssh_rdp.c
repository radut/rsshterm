// The C layer between libfreerdp3 and Swift (rssh_rdp.h). One thread runs a session: rssh_rdp_run connects and
// pumps FreeRDP's event handles; input and clipboard offers from other threads are queued and sent from it.
// Proven first in RSSHRemoteDesktop/spikes/freerdp-grab.
#include "rssh_rdp.h"
#include <freerdp/freerdp.h>
#include <freerdp/gdi/gdi.h>
#include <freerdp/settings.h>
#include <freerdp/input.h>
#include <freerdp/event.h>
#include <freerdp/client/channels.h>
#include <freerdp/client/cliprdr.h>
#include <freerdp/client/disp.h>
#include <freerdp/codec/color.h>
#include <freerdp/graphics.h>
#include <freerdp/client/cmdline.h>
#include <freerdp/channels/channels.h>
#include <freerdp/error.h>
#include <winpr/synch.h>
#include <winpr/user.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#ifdef RSSHRDP_USB
#include <libusb.h>
#include <strings.h>
#include <stdatomic.h>
extern int rssh_urbdrc_change(void *, BYTE, BYTE, BOOL);
#include <stdio.h>
#endif
#include <sys/stat.h>

#define QUEUE_CAP 2048
#define DRIVE_LIMIT 32
#define USB_LIMIT 128
#define FILE_LIST_FORMAT 0xC001
#define FILE_GROUP_NAME "FileGroupDescriptorW"
#define FILE_LIST_LIMIT (4 + 4096 * 592)
#define FILE_CHUNK_LIMIT (1024 * 1024)

typedef struct {
    BYTE *data;
    UINT32 length, count;
    int *fds;
} clipboard_files;

static void free_files(clipboard_files *files) {
    for (UINT32 i = 0; i < files->count; i++) if (files->fds[i] >= 0) close(files->fds[i]);
    free(files->fds);
    free(files->data);
    *files = (clipboard_files){0};
}

typedef enum { EV_MOUSE, EV_SCANCODE, EV_UNICODE, EV_RESIZE, EV_USB } event_kind;

typedef struct {
    event_kind kind;
    uint16_t a, b, c;
    uint32_t request;
    uint16_t vendor, product;
} queued_event;

struct rssh_rdp {
    freerdp *instance;
    rssh_rdp_callbacks cb;
    char *host, *username, *domain, *password;
    uint16_t port;
    struct { char *name, *path; } drives[DRIVE_LIMIT];
    size_t drive_count;
#ifdef RSSHRDP_USB
    struct { uint8_t bus, address; } usb[USB_LIMIT];
    size_t usb_count;
    _Atomic(void *) usb_interface;
#endif
    uint32_t width, height;
    int clipboard, share_files;
    rssh_rdp_config quality;   // only its quality fields are used
    uint32_t reported_w, reported_h;
    volatile int codec;
    pBitmapUpdate gdi_bitmap_update;
    pSurfaceBits gdi_surface_bits;

    HANDLE wake;
    pthread_mutex_t queue_lock;
    queued_event queue[QUEUE_CAP];
    size_t queue_len;
    // Pending clipboard operations are independent of the bounded input queue.
    char *local_text;
    clipboard_files local_files;
    int offer_changed;
    CLIPRDR_FILE_CONTENTS_REQUEST file_request;
    UINT32 request_generation;

    // Owned by the RDP thread.
    char *offered_text;
    clipboard_files offered_files;
    UINT32 remote_generation, remote_files_generation, requested_format, requested_generation;
    UINT32 wanted_format, wanted_generation;
    int clip_ready, offered_files_requested;

    pthread_mutex_t frame_lock;
    volatile int stop;
    int reported_connected;
    CliprdrClientContext *cliprdr;
    DispClientContext *disp;   // the display control channel, once open
    volatile int disp_ready;   // the server sent its display control caps: resizing works
};

typedef struct {
    rdpContext base;
    rssh_rdp *owner;
} rssh_context;

static rssh_rdp *owner_of(rdpContext *context) { return ((rssh_context *)context)->owner; }

static char *dup_or_null(const char *s) { return s ? strdup(s) : NULL; }

static void wipe_free(char *s) {
    if (!s) return;
    memset(s, 0, strlen(s));
    free(s);
}

// MARK: queue

static void enqueue(rssh_rdp *rdp, queued_event ev) {
    pthread_mutex_lock(&rdp->queue_lock);
    if (rdp->queue_len < QUEUE_CAP) rdp->queue[rdp->queue_len++] = ev;
    pthread_mutex_unlock(&rdp->queue_lock);
    SetEvent(rdp->wake);
}

static void send_format_list(rssh_rdp *rdp);
static void send_file_request(rssh_rdp *rdp, UINT32 generation, CLIPRDR_FILE_CONTENTS_REQUEST *request);
static void send_layout(rssh_rdp *rdp, uint32_t width, uint32_t height);

static int change_usb(rssh_rdp *rdp, uint8_t bus, uint8_t address,
                      uint16_t vendor, uint16_t product, int attach);

static void drain(rssh_rdp *rdp) {
    queued_event local[QUEUE_CAP];
    size_t n;
    pthread_mutex_lock(&rdp->queue_lock);
    int offer_changed = rdp->offer_changed;
    if (offer_changed && rdp->clip_ready) {
        wipe_free(rdp->offered_text);
        rdp->offered_files_requested = 0;
        rdp->offered_text = rdp->local_text;
        rdp->local_text = NULL;
        free_files(&rdp->offered_files);
        rdp->offered_files = rdp->local_files;
        rdp->local_files = (clipboard_files){0};
        rdp->offer_changed = 0;
    }
    CLIPRDR_FILE_CONTENTS_REQUEST request = rdp->file_request;
    UINT32 generation = rdp->request_generation;
    rdp->file_request.streamId = 0;
    n = rdp->queue_len;
    memcpy(local, rdp->queue, n * sizeof(queued_event));
    rdp->queue_len = 0;
    ResetEvent(rdp->wake);
    pthread_mutex_unlock(&rdp->queue_lock);

    if (offer_changed && rdp->clip_ready) send_format_list(rdp);
    if (request.streamId) send_file_request(rdp, generation, &request);
    rdpInput *input = rdp->instance->context->input;
    for (size_t i = 0; i < n; i++) {
        queued_event ev = local[i];
        switch (ev.kind) {
        case EV_USB:
            if (rdp->cb.usb_result)
                rdp->cb.usb_result(rdp->cb.ctx, ev.request, change_usb(rdp, ev.a, ev.b, ev.vendor, ev.product, ev.c));
            break;
        case EV_MOUSE:
            (void)freerdp_input_send_mouse_event(input, ev.a, ev.b, ev.c);
            break;
        case EV_SCANCODE: {
            UINT16 flags = (ev.c ? KBD_FLAGS_DOWN : KBD_FLAGS_RELEASE) | (ev.b ? KBD_FLAGS_EXTENDED : 0);
            (void)freerdp_input_send_keyboard_event(input, flags, (UINT8)ev.a);
            break;
        }
        case EV_UNICODE:
            (void)freerdp_input_send_unicode_keyboard_event(input, ev.c ? 0 : KBD_FLAGS_RELEASE, ev.a);
            break;
        case EV_RESIZE:
            send_layout(rdp, ev.a, ev.b);
            break;
        }
    }
}

// MARK: clipboard
static void send_format_list(rssh_rdp *rdp) {
    if (!rdp->cliprdr) return;
    CLIPRDR_FORMAT format = { .formatId = CF_UNICODETEXT };
    if (rdp->offered_files.data) {
        format.formatId = FILE_LIST_FORMAT;
        format.formatName = FILE_GROUP_NAME;
    }
    CLIPRDR_FORMAT_LIST list = { 0 };
    list.numFormats = rdp->offered_text || rdp->offered_files.data ? 1 : 0;
    list.formats = list.numFormats ? &format : NULL;
    (void)rdp->cliprdr->ClientFormatList(rdp->cliprdr, &list);
}

static UINT on_monitor_ready(CliprdrClientContext *cliprdr, const CLIPRDR_MONITOR_READY *ready) {
    (void)ready;
    rssh_rdp *rdp = cliprdr->custom;
    CLIPRDR_GENERAL_CAPABILITY_SET general = { 0 };
    general.capabilitySetType = CB_CAPSTYPE_GENERAL;
    general.capabilitySetLength = CB_CAPSTYPE_GENERAL_LEN;
    general.version = CB_CAPS_VERSION_2;
    general.generalFlags = CB_USE_LONG_FORMAT_NAMES;
    if (rdp->share_files) {
        general.generalFlags |= CB_STREAM_FILECLIP_ENABLED | CB_FILECLIP_NO_FILE_PATHS | CB_HUGE_FILE_SUPPORT_ENABLED;
    }
    CLIPRDR_CAPABILITIES caps = { 0 };
    caps.cCapabilitiesSets = 1;
    caps.capabilitySets = (CLIPRDR_CAPABILITY_SET *)&general;
    UINT rc = cliprdr->ClientCapabilities(cliprdr, &caps);
    if (rc != CHANNEL_RC_OK) return rc;
    rdp->clip_ready = 1;
    pthread_mutex_lock(&rdp->queue_lock);
    int pending = rdp->offer_changed;
    pthread_mutex_unlock(&rdp->queue_lock);
    if (pending) SetEvent(rdp->wake);
    else send_format_list(rdp);
    return CHANNEL_RC_OK;
}

static UINT on_server_capabilities(CliprdrClientContext *cliprdr, const CLIPRDR_CAPABILITIES *caps) {
    (void)cliprdr; (void)caps;
    return CHANNEL_RC_OK;
}

static UINT request_next_format(rssh_rdp *rdp) {
    if (rdp->requested_format || !rdp->wanted_format) return CHANNEL_RC_OK;
    CLIPRDR_FORMAT_DATA_REQUEST request = { 0 };
    request.requestedFormatId = rdp->wanted_format;
    rdp->requested_format = rdp->wanted_format;
    rdp->requested_generation = rdp->wanted_generation;
    rdp->wanted_format = 0;
    return rdp->cliprdr->ClientFormatDataRequest(rdp->cliprdr, &request);
}

static UINT on_server_format_list(CliprdrClientContext *cliprdr, const CLIPRDR_FORMAT_LIST *list) {
    rssh_rdp *rdp = cliprdr->custom;
    if (++rdp->remote_generation == 0) ++rdp->remote_generation;
    rdp->remote_files_generation = 0;
    rdp->wanted_format = 0;
    if (rdp->cb.remote_files) rdp->cb.remote_files(rdp->cb.ctx, 0, NULL, 0);
    CLIPRDR_FORMAT_LIST_RESPONSE response = { 0 };
    response.common.msgFlags = CB_RESPONSE_OK;
    UINT rc = cliprdr->ClientFormatListResponse(cliprdr, &response);
    if (rc != CHANNEL_RC_OK) return rc;
    for (UINT32 i = 0; i < list->numFormats; i++) {
        CLIPRDR_FORMAT format = list->formats[i];
        if (rdp->share_files && format.formatName && strcmp(format.formatName, FILE_GROUP_NAME) == 0) {
            rdp->wanted_format = format.formatId;
            break;
        }
        if (format.formatId == CF_UNICODETEXT) rdp->wanted_format = CF_UNICODETEXT;
    }
    rdp->wanted_generation = rdp->remote_generation;
    return request_next_format(rdp);
}

static UINT on_server_format_list_response(CliprdrClientContext *cliprdr, const CLIPRDR_FORMAT_LIST_RESPONSE *r) {
    (void)cliprdr; (void)r;
    return CHANNEL_RC_OK;
}

static UINT on_server_format_data_response(CliprdrClientContext *cliprdr, const CLIPRDR_FORMAT_DATA_RESPONSE *r) {
    rssh_rdp *rdp = cliprdr->custom;
    UINT32 format = rdp->requested_format;
    rdp->requested_format = 0;
    if (format && rdp->requested_generation == rdp->remote_generation
        && (r->common.msgFlags & CB_RESPONSE_OK) && r->requestedFormatData) {
        if (format == CF_UNICODETEXT && r->common.dataLen >= 2) {
            size_t utf8_len = 0;
            char *utf8 = ConvertWCharNToUtf8Alloc((const WCHAR *)r->requestedFormatData, r->common.dataLen / 2, &utf8_len);
            if (utf8 && rdp->cb.remote_text) rdp->cb.remote_text(rdp->cb.ctx, utf8);
            free(utf8);
        } else if (format != CF_UNICODETEXT && rdp->cb.remote_files) {
            rdp->remote_files_generation = rdp->remote_generation;
            if (r->common.dataLen > FILE_LIST_LIMIT) {
                rdp->cb.remote_files(rdp->cb.ctx, rdp->remote_generation, NULL, 0);
            } else {
                rdp->cb.remote_files(rdp->cb.ctx, rdp->remote_generation, r->requestedFormatData, r->common.dataLen);
            }
        }
    }
    return request_next_format(rdp);
}

static UINT on_server_format_data_request(CliprdrClientContext *cliprdr, const CLIPRDR_FORMAT_DATA_REQUEST *r) {
    rssh_rdp *rdp = cliprdr->custom;
    CLIPRDR_FORMAT_DATA_RESPONSE response = { 0 };
    WCHAR *wide = NULL;
    size_t wide_len = 0;
    if (r->requestedFormatId == FILE_LIST_FORMAT && rdp->offered_files.data) {
        response.common.msgFlags = CB_RESPONSE_OK;
        rdp->offered_files_requested = 1;
        response.common.dataLen = rdp->offered_files.length;
        response.requestedFormatData = rdp->offered_files.data;
        return cliprdr->ClientFormatDataResponse(cliprdr, &response);
    }
    if (r->requestedFormatId == CF_UNICODETEXT && rdp->offered_text)
        wide = ConvertUtf8ToWCharAlloc(rdp->offered_text, &wide_len);
    if (wide) {
        response.common.msgFlags = CB_RESPONSE_OK;
        response.common.dataLen = (UINT32)((wide_len + 1) * sizeof(WCHAR));   // with the terminating NUL
        response.requestedFormatData = (const BYTE *)wide;
    } else {
        response.common.msgFlags = CB_RESPONSE_FAIL;
    }
    UINT rc = cliprdr->ClientFormatDataResponse(cliprdr, &response);
    free(wide);
    return rc;
}

static UINT on_file_request(CliprdrClientContext *cliprdr, const CLIPRDR_FILE_CONTENTS_REQUEST *request) {
    rssh_rdp *rdp = cliprdr->custom;
    CLIPRDR_FILE_CONTENTS_RESPONSE response = { 0 };
    response.streamId = request->streamId;
    response.common.msgFlags = CB_RESPONSE_FAIL;
    BYTE size[8];
    BYTE *range = NULL;
    UINT32 index = request->listIndex;
    // xrdp includes a zero clipDataId even without a negotiated clipboard lock.
    if (rdp->offered_files_requested && (!request->haveClipDataId || request->clipDataId == 0)
        && index < rdp->offered_files.count) {
        int fd = rdp->offered_files.fds[index];
        struct stat info;
        if (request->dwFlags == FILECONTENTS_SIZE && (request->cbRequested == 8 || request->cbRequested == 0)
            && (fd < 0 || fstat(fd, &info) == 0)) {
            uint64_t length = fd < 0 ? 0 : (uint64_t)info.st_size;
            for (size_t i = 0; i < sizeof(size); i++) size[i] = (BYTE)(length >> (i * 8));
            response.common.msgFlags = CB_RESPONSE_OK;
            response.cbRequested = sizeof(size);
            response.requestedData = size;
        } else if (fd >= 0 && request->dwFlags == FILECONTENTS_RANGE &&
                   request->cbRequested <= FILE_CHUNK_LIMIT && request->nPositionHigh <= INT32_MAX) {
            uint64_t offset = ((uint64_t)request->nPositionHigh << 32) | request->nPositionLow;
            range = malloc(request->cbRequested ? request->cbRequested : 1);
            ssize_t n = range ? pread(fd, range, request->cbRequested, (off_t)offset) : -1;
            if (n >= 0) {
                response.common.msgFlags = CB_RESPONSE_OK;
                response.cbRequested = (UINT32)n;
                response.requestedData = range;
            }
        }
    }
    UINT rc = cliprdr->ClientFileContentsResponse(cliprdr, &response);
    free(range);
    return rc;
}

static UINT on_file_response(CliprdrClientContext *cliprdr, const CLIPRDR_FILE_CONTENTS_RESPONSE *response) {
    rssh_rdp *rdp = cliprdr->custom;
    if (rdp->cb.remote_file_chunk) {
        int ok = (response->common.msgFlags & CB_RESPONSE_OK) && response->cbRequested <= FILE_CHUNK_LIMIT;
        rdp->cb.remote_file_chunk(rdp->cb.ctx, response->streamId, ok ? response->requestedData : NULL,
                                  ok ? response->cbRequested : 0);
    }
    return CHANNEL_RC_OK;
}

static void send_file_request(rssh_rdp *rdp, UINT32 generation, CLIPRDR_FILE_CONTENTS_REQUEST *request) {
    if (rdp->cliprdr && generation && generation == rdp->remote_files_generation &&
        rdp->cliprdr->ClientFileContentsRequest(rdp->cliprdr, request) == CHANNEL_RC_OK) return;
    if (rdp->cb.remote_file_chunk) rdp->cb.remote_file_chunk(rdp->cb.ctx, request->streamId, NULL, 0);
}

/// Takes over the cliprdr channel: from its ChannelConnected event, or (when that came first) looked up in
/// PostConnect. The server's MonitorReady then starts the exchange.
static void attach_cliprdr(rssh_rdp *rdp, rdpContext *context, CliprdrClientContext *cliprdr) {
    if (!cliprdr) {
        cliprdr = (CliprdrClientContext *)freerdp_channels_get_static_channel_interface(context->channels,
                                                                                        CLIPRDR_SVC_CHANNEL_NAME);
    }
    if (!cliprdr) return;
    cliprdr->custom = rdp;
    cliprdr->MonitorReady = on_monitor_ready;
    cliprdr->ServerCapabilities = on_server_capabilities;
    cliprdr->ServerFormatList = on_server_format_list;
    cliprdr->ServerFormatListResponse = on_server_format_list_response;
    cliprdr->ServerFormatDataRequest = on_server_format_data_request;
    cliprdr->ServerFormatDataResponse = on_server_format_data_response;
    if (rdp->share_files) {
        cliprdr->ServerFileContentsRequest = on_file_request;
        cliprdr->ServerFileContentsResponse = on_file_response;
    }
    rdp->cliprdr = cliprdr;
}

// MARK: display control (resize the remote desktop while connected)

static UINT on_display_control_caps(DispClientContext *disp, UINT32 max_monitors, UINT32 factor_a, UINT32 factor_b) {
    (void)max_monitors; (void)factor_a; (void)factor_b;
    rssh_rdp *rdp = disp->custom;
    rdp->disp_ready = 1;
    return CHANNEL_RC_OK;
}

static void attach_disp(rssh_rdp *rdp, DispClientContext *disp) {
    if (!disp) return;
    disp->custom = rdp;
    disp->DisplayControlCaps = on_display_control_caps;
    rdp->disp = disp;
}

/// One monitor of width x height (even, 200...8192, as MS-RDPEDISP asks); the server answers with a desktop resize.
static void send_layout(rssh_rdp *rdp, uint32_t width, uint32_t height) {
    if (!rdp->disp || !rdp->disp_ready) return;
    width &= ~1u;
    height &= ~1u;
    if (width < 200 || height < 200 || width > 8192 || height > 8192) return;
    DISPLAY_CONTROL_MONITOR_LAYOUT layout = { 0 };
    layout.Flags = DISPLAY_CONTROL_MONITOR_PRIMARY;
    layout.Width = width;
    layout.Height = height;
    layout.Orientation = 0;   // landscape: the size already says which way the screen is held
    layout.DesktopScaleFactor = 100;
    layout.DeviceScaleFactor = 100;
    (void)rdp->disp->SendMonitorLayout(rdp->disp, 1, &layout);
}

// MARK: FreeRDP callbacks

// The frame lock guards the framebuffer's memory (gdi_init, gdi_resize, gdi_free, the instance's teardown), each
// lock and unlock in one function. Paints do not take it: FreeRDP's update_end_paint calls EndPaint even with no
// BeginPaint open (3.33 update.c), and that EndPaint unlocked the mutex the screen held while copying, so a
// resize (server reactivation after the phone turned) freed the buffer under the copy. A copy during a paint can only tear
// pixels; the frame callback after the paint redraws.
static BOOL begin_paint(rdpContext *context) {
    rdpGdi *gdi = context->gdi;
    gdi->primary->hdc->hwnd->invalid->null = TRUE;
    gdi->primary->hdc->hwnd->ninvalid = 0;
    return TRUE;
}

static BOOL end_paint(rdpContext *context) {
    rssh_rdp *rdp = owner_of(context);
    rdpGdi *gdi = context->gdi;
    HGDI_RGN invalid = gdi->primary->hdc->hwnd->invalid;
    int has = !invalid->null;
    INT32 x = invalid->x, y = invalid->y, w = invalid->w, h = invalid->h;
    UINT32 width = gdi->width, height = gdi->height;
    // The first paint, and any paint at another size, reports the desktop's size.
    if (!rdp->reported_connected || width != rdp->reported_w || height != rdp->reported_h) {
        rdp->reported_connected = 1;
        rdp->reported_w = width;
        rdp->reported_h = height;
        if (rdp->cb.connected) rdp->cb.connected(rdp->cb.ctx, width, height);
    }
    if (has && rdp->cb.frame) rdp->cb.frame(rdp->cb.ctx, x, y, w, h);
    return TRUE;
}

static BOOL desktop_resize(rdpContext *context) {
    rssh_rdp *rdp = owner_of(context);
    rdpSettings *s = context->settings;
    pthread_mutex_lock(&rdp->frame_lock);
    BOOL ok = gdi_resize(context->gdi, freerdp_settings_get_uint32(s, FreeRDP_DesktopWidth),
                         freerdp_settings_get_uint32(s, FreeRDP_DesktopHeight));
    pthread_mutex_unlock(&rdp->frame_lock);
    rdp->reported_connected = 0;   // the next paint reports the new size
    return ok;
}

// MARK: pointer (the remote cursor's shape)

int rssh_rdp_pointer_rgba(uint8_t *dst, uint32_t width, uint32_t height, uint32_t xor_bpp, const uint8_t *xor_mask,
                          uint32_t xor_length, const uint8_t *and_mask, uint32_t and_length) {
    if (!dst || width == 0 || height == 0 || width > 384 || height > 384) return 0;
    if (xor_bpp != 1 && xor_bpp != 16 && xor_bpp != 24 && xor_bpp != 32) return 0;
    return freerdp_image_copy_from_pointer_data(dst, PIXEL_FORMAT_RGBA32, width * 4, 0, 0, width, height, xor_mask,
                                                xor_length, and_mask, and_length, xor_bpp, NULL) ? 1 : 0;
}

static BOOL pointer_new(rdpContext *context, rdpPointer *pointer) {
    (void)context; (void)pointer;
    return TRUE;
}

static void pointer_free(rdpContext *context, rdpPointer *pointer) { (void)context; (void)pointer; }

static BOOL pointer_set(rdpContext *context, rdpPointer *pointer) {
    rssh_rdp *rdp = owner_of(context);
    if (!rdp->cb.cursor || pointer->width == 0 || pointer->height == 0 || pointer->width > 384 || pointer->height > 384)
        return TRUE;
    size_t size = (size_t)pointer->width * pointer->height * 4;
    uint8_t *rgba = calloc(1, size);
    if (!rgba) return TRUE;
    const gdiPalette *palette = context->gdi ? &context->gdi->palette : NULL;
    if (freerdp_image_copy_from_pointer_data(rgba, PIXEL_FORMAT_RGBA32, pointer->width * 4, 0, 0, pointer->width,
                                             pointer->height, pointer->xorMaskData, pointer->lengthXorMask,
                                             pointer->andMaskData, pointer->lengthAndMask, pointer->xorBpp, palette)) {
        rdp->cb.cursor(rdp->cb.ctx, 0, rgba, pointer->width, pointer->height, pointer->xPos, pointer->yPos);
    }
    free(rgba);
    return TRUE;
}

static BOOL pointer_set_null(rdpContext *context) {
    rssh_rdp *rdp = owner_of(context);
    if (rdp->cb.cursor) rdp->cb.cursor(rdp->cb.ctx, 1, NULL, 0, 0, 0, 0);
    return TRUE;
}

static BOOL pointer_set_default(rdpContext *context) {
    rssh_rdp *rdp = owner_of(context);
    if (rdp->cb.cursor) rdp->cb.cursor(rdp->cb.ctx, 2, NULL, 0, 0, 0, 0);
    return TRUE;
}

static BOOL pointer_set_position(rdpContext *context, UINT32 x, UINT32 y) {
    (void)context; (void)x; (void)y;
    return TRUE;
}

static void register_pointer(rdpContext *context) {
    rdpPointer pointer = { 0 };
    pointer.size = sizeof(rdpPointer);
    pointer.New = pointer_new;
    pointer.Free = pointer_free;
    pointer.Set = pointer_set;
    pointer.SetNull = pointer_set_null;
    pointer.SetDefault = pointer_set_default;
    pointer.SetPosition = pointer_set_position;
    graphics_register_pointer(context->graphics, &pointer);
}

// MARK: codec (for the session's stats line)

static BOOL bitmap_update(rdpContext *context, const BITMAP_UPDATE *bitmap) {
    rssh_rdp *rdp = owner_of(context);
    if (rdp->codec == 0) rdp->codec = 1;
    return rdp->gdi_bitmap_update ? rdp->gdi_bitmap_update(context, bitmap) : TRUE;
}

static BOOL surface_bits(rdpContext *context, const SURFACE_BITS_COMMAND *cmd) {
    rssh_rdp *rdp = owner_of(context);
    switch (cmd->bmp.codecID) {
    case RDP_CODEC_ID_REMOTEFX: rdp->codec = 2; break;
    case RDP_CODEC_ID_NSCODEC: rdp->codec = 3; break;
    default: rdp->codec = 4; break;
    }
    return rdp->gdi_surface_bits ? rdp->gdi_surface_bits(context, cmd) : TRUE;
}

int rssh_rdp_codec(rssh_rdp *rdp) { return rdp->codec; }

static void on_channel_connected(void *context, const ChannelConnectedEventArgs *e) {
    rssh_rdp *rdp = owner_of((rdpContext *)context);
#ifdef RSSHRDP_USB
    if (strcasecmp(e->name, "urbdrc") == 0) {
        rdp->usb_interface = e->pInterface;
        return;
    }
#endif
    if (strcmp(e->name, DISP_DVC_CHANNEL_NAME) == 0) {
        attach_disp(rdp, (DispClientContext *)e->pInterface);
        return;
    }
    if (!rdp->clipboard || strcmp(e->name, CLIPRDR_SVC_CHANNEL_NAME) != 0 || rdp->cliprdr) return;
    attach_cliprdr(rdp, (rdpContext *)context, (CliprdrClientContext *)e->pInterface);
}

static void on_channel_disconnected(void *context, const ChannelDisconnectedEventArgs *e) {
    rssh_rdp *rdp = owner_of((rdpContext *)context);
    if (strcmp(e->name, CLIPRDR_SVC_CHANNEL_NAME) == 0) rdp->cliprdr = NULL;
    if (strcmp(e->name, DISP_DVC_CHANNEL_NAME) == 0) {
        rdp->disp_ready = 0;
        rdp->disp = NULL;
    }
}

static BOOL pre_connect(freerdp *instance) {
    // Every session: the display control channel (resize while connected), and cliprdr with the clipboard on.
    PubSub_SubscribeChannelConnected(instance->context->pubSub, on_channel_connected);
    PubSub_SubscribeChannelDisconnected(instance->context->pubSub, on_channel_disconnected);
    return TRUE;
}

// FreeRDP 3 asks for the channel configuration here (also again after a redirection). The channels are built into
// libfreerdp-client3: register that provider first, as the FreeRDP clients do, or cliprdr fails to load.
static BOOL load_channels(freerdp *instance) {
    if (freerdp_register_addin_provider(freerdp_channels_load_static_addin_entry, 0) != CHANNEL_RC_OK) return FALSE;
    return freerdp_client_load_addins(instance->context->channels, instance->context->settings);
}

static BOOL post_connect(freerdp *instance) {
    rssh_rdp *rdp = owner_of(instance->context);
    // Under the frame lock: the screen may read the framebuffer (rssh_rdp_lock_buffer) while gdi is being made.
    pthread_mutex_lock(&rdp->frame_lock);
    BOOL made = gdi_init(instance, PIXEL_FORMAT_BGRX32);
    pthread_mutex_unlock(&rdp->frame_lock);
    if (!made) return FALSE;
    if (rdp->clipboard && !rdp->cliprdr) attach_cliprdr(rdp, instance->context, NULL);
    instance->context->update->BeginPaint = begin_paint;
    instance->context->update->EndPaint = end_paint;
    instance->context->update->DesktopResize = desktop_resize;
    // Counting codecs for the stats line, then handing on to the GDI's own handlers.
    rdp->gdi_bitmap_update = instance->context->update->BitmapUpdate;
    instance->context->update->BitmapUpdate = bitmap_update;
    rdp->gdi_surface_bits = instance->context->update->SurfaceBits;
    instance->context->update->SurfaceBits = surface_bits;
    register_pointer(instance->context);
    return TRUE;
}

static void post_disconnect(freerdp *instance) {
    rssh_rdp *rdp = owner_of(instance->context);
    pthread_mutex_lock(&rdp->frame_lock);
    gdi_free(instance);
    pthread_mutex_unlock(&rdp->frame_lock);
}

// The vault pins the certificate (RDPCertificatePolicy); FreeRDP's own known_hosts file is never written (2 =
// accept for this session only).
static DWORD verify_certificate(freerdp *instance, const char *host, UINT16 port, const char *common_name,
                                const char *subject, const char *issuer, const char *fingerprint, DWORD flags) {
    (void)host; (void)port; (void)common_name; (void)flags;
    rssh_rdp *rdp = owner_of(instance->context);
    if (!rdp->cb.certificate) return 0;
    return rdp->cb.certificate(rdp->cb.ctx, fingerprint ? fingerprint : "", subject ? subject : "",
                               issuer ? issuer : "") ? 2 : 0;
}

static DWORD verify_changed_certificate(freerdp *instance, const char *host, UINT16 port, const char *common_name,
                                        const char *subject, const char *issuer, const char *fingerprint,
                                        const char *old_subject, const char *old_issuer, const char *old_fingerprint,
                                        DWORD flags) {
    (void)old_subject; (void)old_issuer; (void)old_fingerprint;
    return verify_certificate(instance, host, port, common_name, subject, issuer, fingerprint, flags);
}

// Never prompts: what the vault (or the sheet) gave is all there is; with nothing, the remote logon screen asks.
static BOOL authenticate(freerdp *instance, char **username, char **password, char **domain, rdp_auth_reason reason) {
    (void)instance; (void)username; (void)password; (void)domain; (void)reason;
    return TRUE;
}

// MARK: API

rssh_rdp *rssh_rdp_new(const rssh_rdp_config *config, rssh_rdp_callbacks callbacks) {
    rssh_rdp *rdp = calloc(1, sizeof(rssh_rdp));
    if (!rdp) return NULL;
#ifdef RSSHRDP_USB
    atomic_init(&rdp->usb_interface, NULL);
#endif
    rdp->cb = callbacks;
    rdp->host = dup_or_null(config->host);
    rdp->username = dup_or_null(config->username);
    rdp->domain = dup_or_null(config->domain);
    rdp->password = dup_or_null(config->password);
    rdp->port = config->port;
    rdp->width = config->width ? config->width : 1280;
    rdp->height = config->height ? config->height : 800;
    rdp->clipboard = config->clipboard;
    rdp->share_files = rdp->clipboard && config->clipboard_files;
    rdp->quality = *config;
    rdp->quality.host = rdp->quality.username = rdp->quality.domain = rdp->quality.password = NULL;
    pthread_mutex_init(&rdp->queue_lock, NULL);
    pthread_mutex_init(&rdp->frame_lock, NULL);
    rdp->wake = CreateEvent(NULL, TRUE, FALSE, NULL);
    return rdp;
}

int rssh_rdp_add_drive(rssh_rdp *rdp, const char *name, const char *path) {
    if (rdp->drive_count >= DRIVE_LIMIT || !name || !path || path[0] != '/') return 0;
    char *drive_name = strdup(name);
    char *drive_path = strdup(path);
    if (!drive_name || !drive_path) {
        free(drive_name);
        free(drive_path);
        return 0;
    }
    rdp->drives[rdp->drive_count].name = drive_name;
    rdp->drives[rdp->drive_count++].path = drive_path;
    return 1;
}

int rssh_rdp_supports_usb(void) {
#ifdef RSSHRDP_USB
    return 1;
#else
    return 0;
#endif
}

#ifdef RSSHRDP_USB
static int usb_driver_active(libusb_device *device, libusb_device_handle *handle, int *storage) {
    struct libusb_config_descriptor *config = NULL;
    if (libusb_get_active_config_descriptor(device, &config) != LIBUSB_SUCCESS) return 0;
    int claimed = 0;
    for (uint8_t i = 0; i < config->bNumInterfaces; i++) {
        const struct libusb_interface *interface = &config->interface[i];
        if (interface->num_altsetting <= 0) continue;
        if (interface->altsetting[0].bInterfaceClass == LIBUSB_CLASS_MASS_STORAGE) *storage = 1;
        if (handle && libusb_kernel_driver_active(handle, interface->altsetting[0].bInterfaceNumber) == 1)
            claimed = 1;
    }
    libusb_free_config_descriptor(config);
    return claimed;
}
#endif

uint32_t rssh_rdp_usb_devices(rssh_rdp_usb_device *devices, uint32_t capacity) {
#ifdef RSSHRDP_USB
    libusb_context *context = NULL;
    if (libusb_init(&context) != LIBUSB_SUCCESS) return 0;
    libusb_device **list = NULL;
    ssize_t count = libusb_get_device_list(context, &list);
    uint32_t found = 0;
    for (ssize_t i = 0; i < count && found < capacity; i++) {
        libusb_device *device = list[i];
        struct libusb_device_descriptor desc;
        if (libusb_get_device_descriptor(device, &desc) != LIBUSB_SUCCESS || desc.bDeviceClass == LIBUSB_CLASS_HUB)
            continue;
        rssh_rdp_usb_device item = { .vendor = desc.idVendor, .product = desc.idProduct,
            .bus = libusb_get_bus_number(device), .address = libusb_get_device_address(device) };
        int ports = libusb_get_port_numbers(device, item.ports, sizeof(item.ports));
        if (ports <= 0) continue;
        item.port_count = (uint8_t)ports;
        item.storage = desc.bDeviceClass == LIBUSB_CLASS_MASS_STORAGE;
        libusb_device_handle *handle = NULL;
        (void)libusb_open(device, &handle);
        item.claimed = usb_driver_active(device, handle, &item.storage) || !handle;
        if (handle) {
            if (desc.iProduct)
                libusb_get_string_descriptor_ascii(handle, desc.iProduct, (unsigned char *)item.name, sizeof(item.name) - 1);
            if (desc.iSerialNumber)
                libusb_get_string_descriptor_ascii(handle, desc.iSerialNumber, (unsigned char *)item.serial, sizeof(item.serial) - 1);
            libusb_close(handle);
        }
        devices[found++] = item;
    }
    if (list) libusb_free_device_list(list, 1);
    libusb_exit(context);
    return found;
#else
    (void)devices;
    (void)capacity;
    return 0;
#endif
}

int rssh_rdp_add_usb(rssh_rdp *rdp, uint8_t bus, uint8_t address) {
#ifdef RSSHRDP_USB
    if (rdp->usb_count >= USB_LIMIT) return 0;
    rdp->usb[rdp->usb_count].bus = bus;
    rdp->usb[rdp->usb_count++].address = address;
    return 1;
#else
    (void)rdp;
    (void)bus;
    (void)address;
    return 0;
#endif
}

static int change_usb(rssh_rdp *rdp, uint8_t bus, uint8_t address,
                      uint16_t vendor, uint16_t product, int attach) {
#ifdef RSSHRDP_USB
    void *interface = atomic_load(&rdp->usb_interface);
    if (!interface) return -1;
    if (attach) {
        rssh_rdp_usb_device devices[USB_LIMIT];
        uint32_t count = rssh_rdp_usb_devices(devices, USB_LIMIT);
        uint32_t i = 0;
        while (i < count && (devices[i].bus != bus || devices[i].address != address)) i++;
        if (i == count || devices[i].vendor != vendor || devices[i].product != product) return -2;
        if (devices[i].claimed) return -3;
    }
    return rssh_urbdrc_change(interface, bus, address, attach) ? 1 : 0;
#else
    (void)rdp; (void)bus; (void)address; (void)vendor; (void)product; (void)attach;
    return -1;
#endif
}

int rssh_rdp_usb_change(rssh_rdp *rdp, uint32_t request, uint8_t bus, uint8_t address,
                      uint16_t vendor, uint16_t product, int attach) {
    pthread_mutex_lock(&rdp->queue_lock);
    int queued = rdp->queue_len < QUEUE_CAP;
    if (queued) {
        rdp->queue[rdp->queue_len++] = (queued_event){ EV_USB, bus, address, attach != 0, request, vendor, product };
        SetEvent(rdp->wake);
    }
    pthread_mutex_unlock(&rdp->queue_lock);
    return queued;
}

#ifdef RSSHRDP_USB
typedef struct { void (*changed)(void *); void *context; } usb_watch;
static int usb_hotplug(libusb_context *ctx, libusb_device *device, libusb_hotplug_event event, void *data) {
    (void)ctx; (void)device; (void)event;
    usb_watch *watch = data;
    watch->changed(watch->context);
    return 0;
}
#endif

void rssh_rdp_usb_watch(void (*changed)(void *), void *context) {
#ifdef RSSHRDP_USB
    libusb_context *usb = NULL;
    if (libusb_init(&usb) != LIBUSB_SUCCESS) return;
    usb_watch watch = { changed, context };
    libusb_hotplug_callback_handle handle;
    int rc = libusb_hotplug_register_callback(usb, LIBUSB_HOTPLUG_EVENT_DEVICE_ARRIVED |
        LIBUSB_HOTPLUG_EVENT_DEVICE_LEFT, 0, LIBUSB_HOTPLUG_MATCH_ANY, LIBUSB_HOTPLUG_MATCH_ANY,
        LIBUSB_HOTPLUG_MATCH_ANY, usb_hotplug, &watch, &handle);
    changed(context);
    if (rc == LIBUSB_SUCCESS) {
        do { rc = libusb_handle_events(usb); } while (rc == 0 || rc == LIBUSB_ERROR_INTERRUPTED);
        libusb_hotplug_deregister_callback(usb, handle);
    }
    libusb_exit(usb);
#else
    (void)changed; (void)context;
#endif
}

static BOOL apply_settings(rssh_rdp *rdp, rdpSettings *s) {
    BOOL ok = TRUE;
#ifdef RSSHRDP_USB
    {
        char addresses[5 + USB_LIMIT * 6] = "addr:";
        size_t offset = strlen(addresses);
        for (size_t i = 0; i < rdp->usb_count; i++) {
            int written = snprintf(addresses + offset, sizeof(addresses) - offset, "%s%02x:%02x",
                                   i ? "#" : "", (unsigned)rdp->usb[i].bus, (unsigned)rdp->usb[i].address);
            if (written < 0 || (size_t)written >= sizeof(addresses) - offset) return FALSE;
            offset += (size_t)written;
        }
        const char *params[] = { "urbdrc", addresses };
        ok &= freerdp_client_add_dynamic_channel(s, rdp->usb_count ? 2 : 1, params);
    }
#endif
    for (size_t i = 0; i < rdp->drive_count; i++) {
        const char *params[] = { "drive", rdp->drives[i].name, rdp->drives[i].path };
        ok &= freerdp_client_add_device_channel(s, 3, params);
    }
    ok &= freerdp_settings_set_string(s, FreeRDP_ServerHostname, rdp->host);
    ok &= freerdp_settings_set_uint32(s, FreeRDP_ServerPort, rdp->port);
    if (rdp->username) ok &= freerdp_settings_set_string(s, FreeRDP_Username, rdp->username);
    if (rdp->domain) ok &= freerdp_settings_set_string(s, FreeRDP_Domain, rdp->domain);
    if (rdp->password) ok &= freerdp_settings_set_string(s, FreeRDP_Password, rdp->password);
    ok &= freerdp_settings_set_uint32(s, FreeRDP_DesktopWidth, rdp->width);
    ok &= freerdp_settings_set_uint32(s, FreeRDP_DesktopHeight, rdp->height);
    ok &= freerdp_settings_set_uint32(s, FreeRDP_ColorDepth, rdp->quality.color_depth ? rdp->quality.color_depth : 32);
    // Large pointers (96x96, 384x384), as Windows draws them at high DPI.
    ok &= freerdp_settings_set_uint32(s, FreeRDP_LargePointerFlag, 0x03);
    if (rdp->quality.connection_type) {
        // freerdp_set_connection_type sets the performance flags for the type; the quality's own choices follow.
        ok &= freerdp_set_connection_type(s, rdp->quality.connection_type);
        ok &= freerdp_settings_set_bool(s, FreeRDP_NetworkAutoDetect, rdp->quality.network_autodetect ? TRUE : FALSE);
        ok &= freerdp_settings_set_bool(s, FreeRDP_RemoteFxCodec, rdp->quality.remote_fx ? TRUE : FALSE);
        ok &= freerdp_settings_set_bool(s, FreeRDP_DisableWallpaper, rdp->quality.wallpaper ? FALSE : TRUE);
        ok &= freerdp_settings_set_bool(s, FreeRDP_DisableThemes, rdp->quality.themes ? FALSE : TRUE);
        ok &= freerdp_settings_set_bool(s, FreeRDP_DisableMenuAnims, rdp->quality.menu_anims ? FALSE : TRUE);
        ok &= freerdp_settings_set_bool(s, FreeRDP_DisableFullWindowDrag, rdp->quality.full_window_drag ? FALSE : TRUE);
        ok &= freerdp_settings_set_bool(s, FreeRDP_AllowFontSmoothing, rdp->quality.font_smoothing ? TRUE : FALSE);
        ok &= freerdp_settings_set_bool(s, FreeRDP_AllowDesktopComposition, rdp->quality.composition ? TRUE : FALSE);
        ok &= freerdp_settings_set_bool(s, FreeRDP_CompressionEnabled, rdp->quality.compression ? TRUE : FALSE);
    }
    // No graphics pipeline (GFX): this FreeRDP has no H.264, and the classic pipeline paints through BeginPaint/
    // EndPaint into the software gdi's buffer.
    ok &= freerdp_settings_set_bool(s, FreeRDP_SupportGraphicsPipeline, FALSE);
    ok &= freerdp_settings_set_bool(s, FreeRDP_SoftwareGdi, TRUE);
    // drdynvc + disp: the desktop follows the phone's rotation and the resolution picker without reconnecting
    // (Windows 8.1+/Server 2012 R2+, xrdp 0.10+); servers without it get a reconnect at the new size.
    ok &= freerdp_settings_set_bool(s, FreeRDP_SupportDisplayControl, TRUE);
    // ServerHostname is 127.0.0.1 (the tunnel), never the certificate's name: the vault pin decides instead.
    ok &= freerdp_settings_set_bool(s, FreeRDP_AutoAcceptCertificate, FALSE);
    // TLS or NLA only: legacy RDP security has no certificate, so the pin above would never be asked and the
    // password would travel under RC4. A server that offers only that is refused.
    ok &= freerdp_settings_set_bool(s, FreeRDP_RdpSecurity, FALSE);
    ok &= freerdp_settings_set_bool(s, FreeRDP_TlsSecurity, TRUE);
    ok &= freerdp_settings_set_bool(s, FreeRDP_NlaSecurity, TRUE);
    ok &= freerdp_settings_set_bool(s, FreeRDP_RedirectClipboard, rdp->clipboard ? TRUE : FALSE);
    return ok;
}

uint32_t rssh_rdp_run(rssh_rdp *rdp) {
    freerdp *instance = freerdp_new();
    if (!instance) return FREERDP_ERROR_CONNECT_FAILED;
    rdp->instance = instance;
    instance->ContextSize = sizeof(rssh_context);
    instance->PreConnect = pre_connect;
    instance->LoadChannels = load_channels;
    instance->PostConnect = post_connect;
    instance->PostDisconnect = post_disconnect;
    instance->VerifyCertificateEx = verify_certificate;
    instance->VerifyChangedCertificateEx = verify_changed_certificate;
    instance->AuthenticateEx = authenticate;
    if (!freerdp_context_new(instance)) {
        freerdp_free(instance);
        rdp->instance = NULL;
        return FREERDP_ERROR_CONNECT_FAILED;
    }
    ((rssh_context *)instance->context)->owner = rdp;
    // The password lives in FreeRDP's settings from here on; this copy is wiped.
    BOOL ok = apply_settings(rdp, instance->context->settings);
    wipe_free(rdp->password);
    rdp->password = NULL;

    uint32_t result = 0;
    if (!ok) {
        result = FREERDP_ERROR_CONNECT_FAILED;
    } else if (rdp->stop || !freerdp_connect(instance)) {
        result = freerdp_get_last_error(instance->context);
        if (result == 0) result = rdp->stop ? 0 : FREERDP_ERROR_CONNECT_FAILED;
    } else {
        while (!rdp->stop && !freerdp_shall_disconnect_context(instance->context)) {
            HANDLE handles[MAXIMUM_WAIT_OBJECTS];
            DWORD n = freerdp_get_event_handles(instance->context, handles, MAXIMUM_WAIT_OBJECTS - 1);
            if (n == 0) break;
            handles[n++] = rdp->wake;
            (void)WaitForMultipleObjects(n, handles, FALSE, 250);
            drain(rdp);
            if (!freerdp_check_event_handles(instance->context)) {
                result = freerdp_get_last_error(instance->context);
                break;
            }
        }
        freerdp_disconnect(instance);
    }
    rdp->cliprdr = NULL;
    rdp->disp = NULL;
    rdp->disp_ready = 0;
    // The screen reads the framebuffer through rdp->instance under the frame lock: it lets go of the instance
    // before the context is freed, or a redraw during a reconnect (the phone turned) reads freed memory.
    pthread_mutex_lock(&rdp->frame_lock);
    rdp->instance = NULL;
    pthread_mutex_unlock(&rdp->frame_lock);
    freerdp_context_free(instance);
    freerdp_free(instance);
    return result;
}

void rssh_rdp_stop(rssh_rdp *rdp) {
    rdp->stop = 1;
    SetEvent(rdp->wake);
    // Under the frame lock, like the instance's teardown in rssh_rdp_run (this runs on another thread).
    pthread_mutex_lock(&rdp->frame_lock);
    freerdp *instance = rdp->instance;
    if (instance && instance->context) (void)freerdp_abort_connect_context(instance->context);
    pthread_mutex_unlock(&rdp->frame_lock);
}

void rssh_rdp_free(rssh_rdp *rdp) {
    if (!rdp) return;
    for (size_t i = 0; i < rdp->drive_count; i++) {
        free(rdp->drives[i].name);
        free(rdp->drives[i].path);
    }
    free(rdp->host);
    free(rdp->username);
    free(rdp->domain);
    wipe_free(rdp->password);
    wipe_free(rdp->local_text);
    wipe_free(rdp->offered_text);
    free_files(&rdp->local_files);
    free_files(&rdp->offered_files);
    CloseHandle(rdp->wake);
    pthread_mutex_destroy(&rdp->queue_lock);
    pthread_mutex_destroy(&rdp->frame_lock);
    free(rdp);
}

const char *rssh_rdp_error_string(uint32_t code) { return freerdp_get_last_error_string(code); }

int rssh_rdp_is_auth_error(uint32_t code) {
    return code == FREERDP_ERROR_AUTHENTICATION_FAILED || code == FREERDP_ERROR_CONNECT_LOGON_FAILURE ||
           code == FREERDP_ERROR_CONNECT_WRONG_PASSWORD || code == FREERDP_ERROR_CONNECT_ACCOUNT_DISABLED ||
           code == FREERDP_ERROR_CONNECT_ACCOUNT_RESTRICTION || code == FREERDP_ERROR_CONNECT_ACCOUNT_LOCKED_OUT ||
           code == FREERDP_ERROR_CONNECT_ACCOUNT_EXPIRED || code == FREERDP_ERROR_CONNECT_PASSWORD_EXPIRED ||
           code == FREERDP_ERROR_CONNECT_PASSWORD_MUST_CHANGE || code == FREERDP_ERROR_CONNECT_NO_OR_MISSING_CREDENTIALS;
}

const uint8_t *rssh_rdp_lock_buffer(rssh_rdp *rdp, uint32_t *width, uint32_t *height, uint32_t *stride) {
    pthread_mutex_lock(&rdp->frame_lock);
    freerdp *instance = rdp->instance;
    rdpGdi *gdi = instance && instance->context ? instance->context->gdi : NULL;
    if (!gdi || !gdi->primary_buffer) {
        *width = *height = *stride = 0;
        return NULL;
    }
    *width = gdi->width;
    *height = gdi->height;
    *stride = gdi->stride;
    return gdi->primary_buffer;
}

void rssh_rdp_unlock_buffer(rssh_rdp *rdp) { pthread_mutex_unlock(&rdp->frame_lock); }

void rssh_rdp_mouse(rssh_rdp *rdp, uint16_t flags, uint16_t x, uint16_t y) {
    enqueue(rdp, (queued_event){ EV_MOUSE, flags, x, y });
}

void rssh_rdp_scancode(rssh_rdp *rdp, uint16_t scancode, int extended, int down) {
    enqueue(rdp, (queued_event){ EV_SCANCODE, scancode, (uint16_t)(extended != 0), (uint16_t)(down != 0) });
}

void rssh_rdp_unicode(rssh_rdp *rdp, uint16_t utf16, int down) {
    enqueue(rdp, (queued_event){ EV_UNICODE, utf16, 0, (uint16_t)(down != 0) });
}

int rssh_rdp_can_resize(rssh_rdp *rdp) { return rdp->disp != NULL && rdp->disp_ready; }

void rssh_rdp_resize(rssh_rdp *rdp, uint32_t width, uint32_t height) {
    enqueue(rdp, (queued_event){ EV_RESIZE, (uint16_t)(width > 8192 ? 8192 : width),
                                 (uint16_t)(height > 8192 ? 8192 : height), 0 });
}

void rssh_rdp_set_local_text(rssh_rdp *rdp, const char *utf8) {
    if (!rdp->clipboard) return;
    pthread_mutex_lock(&rdp->queue_lock);
    wipe_free(rdp->local_text);
    rdp->local_text = dup_or_null(utf8);
    free_files(&rdp->local_files);
    rdp->offer_changed = 1;
    pthread_mutex_unlock(&rdp->queue_lock);
    SetEvent(rdp->wake);
}

int rssh_rdp_set_local_files(rssh_rdp *rdp, const uint8_t *data, uint32_t length, const int *fds, uint32_t count) {
    if (!rdp->share_files || !count || count > 4096 || length != 4 + count * 592) return 0;
    clipboard_files files = { .data = malloc(length), .length = length, .fds = malloc(count * sizeof(int)) };
    if (!files.data || !files.fds) {
        free_files(&files);
        return 0;
    }
    memcpy(files.data, data, length);
    for (UINT32 i = 0; i < count; i++) {
        files.fds[i] = fds[i] < 0 ? -1 : dup(fds[i]);
        if (fds[i] >= 0 && files.fds[i] < 0) {
            free_files(&files);
            return 0;
        }
        files.count++;
    }
    pthread_mutex_lock(&rdp->queue_lock);
    free_files(&rdp->local_files);
    rdp->local_files = files;
    wipe_free(rdp->local_text);
    rdp->local_text = NULL;
    rdp->offer_changed = 1;
    pthread_mutex_unlock(&rdp->queue_lock);
    SetEvent(rdp->wake);
    return 1;
}

int rssh_rdp_request_file(rssh_rdp *rdp, uint32_t generation, uint32_t stream, uint32_t index,
                         uint64_t offset, uint32_t count) {
    if (!rdp->share_files || !stream || count > FILE_CHUNK_LIMIT || offset > INT64_MAX) return 0;
    pthread_mutex_lock(&rdp->queue_lock);
    int free_slot = rdp->file_request.streamId == 0;
    if (free_slot) {
        rdp->request_generation = generation;
        rdp->file_request = (CLIPRDR_FILE_CONTENTS_REQUEST){
            .streamId = stream, .listIndex = index, .dwFlags = count ? FILECONTENTS_RANGE : FILECONTENTS_SIZE,
            .nPositionLow = (UINT32)offset, .nPositionHigh = (UINT32)(offset >> 32), .cbRequested = count ? count : 8
        };
    }
    pthread_mutex_unlock(&rdp->queue_lock);
    if (free_slot) SetEvent(rdp->wake);
    return free_slot;
}
