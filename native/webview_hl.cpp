// webview_hl.cpp - HashLink native extension (webview.hdll) for the Heaps target.
//
// Wraps the same webview/webview header HxWebView uses on hxcpp, plus the Win32
// host glue that NativeHostWindows does with __cpp__ on hxcpp.
//
// @:hlNative("webview") maps a Haxe extern `foo` to the export `hlp_foo`, which
// DEFINE_PRIM generates and points at HL_NAME(foo) = webview_foo.
//
// Strings cross the boundary as NUL-terminated UTF-8 hl.Bytes; the Haxe side
// converts with String.toUtf8() / String.fromUTF8().

#define HL_NAME(n) webview_##n

#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <objbase.h>
#include <string>
#include <map>

#include <hl.h>
#include <WebView2.h>

// webview.h takes every message of a page for text, and one that is none (postMessage({}))
// ends the program. So what it adds to listen to them is put behind text_messages_handler.
static ICoreWebView2WebMessageReceivedEventHandler* only_text(ICoreWebView2WebMessageReceivedEventHandler* handler);
#define add_WebMessageReceived(handler, token) add_WebMessageReceived(only_text(handler), token)
#include <webview.h>
#undef add_WebMessageReceived

#include <dwmapi.h>

#pragma comment(lib, "gdi32.lib")
#pragma comment(lib, "user32.lib")
#pragma comment(lib, "dwmapi.lib")

#define _WEBVIEW _ABSTRACT(webview)

static bool g_is_destroyed = false;

// Copies a std::string into GC memory as NUL-terminated UTF-8
static vbyte* to_hl_bytes(const std::string& s)
{
    return hl_copy_bytes((const vbyte*)s.c_str(), (int)s.size() + 1);
}

// Closures handed to bind/dispatch must stay alive while native code holds them
struct Callback
{
    vclosure* fn;
    vdynamic* arg;
};

static Callback* callback_create(vclosure* fn, vdynamic* arg)
{
    Callback* cb = (Callback*)malloc(sizeof(Callback));
    cb->fn = fn;
    cb->arg = arg;
    hl_add_root(&cb->fn);
    hl_add_root(&cb->arg);
    return cb;
}

static void callback_free(Callback* cb)
{
    if (!cb) return;
    hl_remove_root(&cb->fn);
    hl_remove_root(&cb->arg);
    free(cb);
}

// Keyed by webview + binding name so several webviews can bind the same JS name
static std::map<std::pair<void*, std::string>, Callback*> g_binds;

// Hands a page's messages on to webview.h's own handler, but only those that are text.
// WebView2 holds the only reference: add_WebMessageReceived takes it, and it goes with the webview.
class text_messages_handler : public ICoreWebView2WebMessageReceivedEventHandler
{
public:
    explicit text_messages_handler(ICoreWebView2WebMessageReceivedEventHandler* inner) : m_inner(inner) { m_inner->AddRef(); }
    virtual ~text_messages_handler() { m_inner->Release(); }
    ULONG STDMETHODCALLTYPE AddRef() { return ++m_ref_count; }
    ULONG STDMETHODCALLTYPE Release()
    {
        if (m_ref_count > 1) return --m_ref_count;
        delete this;
        return 0;
    }
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, LPVOID* ppv)
    {
        if (!ppv) return E_POINTER;
        if (IsEqualIID(riid, IID_IUnknown) || IsEqualIID(riid, __uuidof(ICoreWebView2WebMessageReceivedEventHandler)))
        {
            *ppv = static_cast<ICoreWebView2WebMessageReceivedEventHandler*>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    HRESULT STDMETHODCALLTYPE Invoke(ICoreWebView2* sender, ICoreWebView2WebMessageReceivedEventArgs* args)
    {
        LPWSTR text = nullptr;
        if (FAILED(args->TryGetWebMessageAsString(&text)) || !text) return S_OK;
        CoTaskMemFree(text);
        return m_inner->Invoke(sender, args);
    }

private:
    ICoreWebView2WebMessageReceivedEventHandler* m_inner;
    ULONG m_ref_count = 0;
};

static ICoreWebView2WebMessageReceivedEventHandler* only_text(ICoreWebView2WebMessageReceivedEventHandler* handler)
{
    return new text_messages_handler(handler);
}

// The Haxe callbacks of a webview's navigation guard (hx_webview_guard), rooted while its
// handlers can run. Types are checked by DEFINE_PRIM, so hl_call can call them directly.
struct Guard
{
    vclosure* on_starting;   // (uri:Bytes, isRedirect:Bool, userInitiated:Bool) -> Bool
    vclosure* on_completed;  // (uri:Bytes, ok:Bool) -> Void
    vclosure* on_new_window; // (uri:Bytes, userInitiated:Bool) -> Void
    vclosure* on_download;   // (uri:Bytes, fileName:Bytes) -> Void
};

static std::map<void*, Guard*> g_guards;

// -----------------------------------------------------------------------
// webview.h
// -----------------------------------------------------------------------

HL_PRIM void* HL_NAME(webview_create)(int debug, void* window)
{
    // WebView2 needs an STA thread before embedding into an existing window
    CoInitializeEx(NULL, COINIT_APARTMENTTHREADED);
    g_is_destroyed = false;
    webview_t w = webview_create(debug, window);
    // Embedded in a window it already has, webview.h hands back a webview even when WebView2
    // failed to start (it ignores embed()'s result), and the first bind or navigate then
    // dereferences its missing ICoreWebView2. No controller means it never started.
    if (w && !webview_get_native_handle(w, WEBVIEW_NATIVE_HANDLE_KIND_BROWSER_CONTROLLER))
    {
        fprintf(stderr, "webview: WebView2 did not start\n");
        webview_destroy(w);
        return NULL;
    }
    return w;
}
DEFINE_PRIM(_WEBVIEW, webview_create, _I32 _WEBVIEW);

HL_PRIM void HL_NAME(webview_destroy)(void* w)
{
    if (!w) return;
    for (auto it = g_binds.begin(); it != g_binds.end();)
    {
        if (it->first.first == w) { callback_free(it->second); it = g_binds.erase(it); }
        else ++it;
    }
    webview_destroy((webview_t)w);
    // The handlers died with the webview, so the closures they called may go
    auto g = g_guards.find(w);
    if (g != g_guards.end())
    {
        hl_remove_root(&g->second->on_starting);
        hl_remove_root(&g->second->on_completed);
        hl_remove_root(&g->second->on_new_window);
        hl_remove_root(&g->second->on_download);
        delete g->second;
        g_guards.erase(g);
    }
}
DEFINE_PRIM(_VOID, webview_destroy, _WEBVIEW);

HL_PRIM void HL_NAME(webview_run)(void* w)
{
    if (w) webview_run((webview_t)w);
}
DEFINE_PRIM(_VOID, webview_run, _WEBVIEW);

HL_PRIM void HL_NAME(webview_terminate)(void* w)
{
    if (w) webview_terminate((webview_t)w);
}
DEFINE_PRIM(_VOID, webview_terminate, _WEBVIEW);

static void dispatch_trampoline(webview_t w, void* arg)
{
    Callback* cb = (Callback*)arg;
    hl_call2(void, cb->fn, void*, w, vdynamic*, cb->arg);
    callback_free(cb);
}

HL_PRIM void HL_NAME(hx_webview_dispatch)(void* w, vclosure* fn, vdynamic* arg)
{
    if (!w || !fn) return;
    webview_dispatch((webview_t)w, dispatch_trampoline, callback_create(fn, arg));
}
DEFINE_PRIM(_VOID, hx_webview_dispatch, _WEBVIEW _FUN(_VOID, _WEBVIEW _DYN) _DYN);

HL_PRIM void* HL_NAME(webview_get_window)(void* w)
{
    return w ? webview_get_window((webview_t)w) : NULL;
}
DEFINE_PRIM(_WEBVIEW, webview_get_window, _WEBVIEW);

HL_PRIM void* HL_NAME(hx_get_native_handle)(void* w, int kind)
{
    if (!w || kind < 0 || kind > 2) return NULL;
    return webview_get_native_handle((webview_t)w, (webview_native_handle_kind_t)kind);
}
DEFINE_PRIM(_WEBVIEW, hx_get_native_handle, _WEBVIEW _I32);

HL_PRIM void HL_NAME(webview_set_title)(void* w, vbyte* title)
{
    if (w && title) webview_set_title((webview_t)w, (const char*)title);
}
DEFINE_PRIM(_VOID, webview_set_title, _WEBVIEW _BYTES);

HL_PRIM void HL_NAME(hx_set_size)(void* w, int width, int height, int hints)
{
    if (w) webview_set_size((webview_t)w, width, height, (webview_hint_t)hints);
}
DEFINE_PRIM(_VOID, hx_set_size, _WEBVIEW _I32 _I32 _I32);

HL_PRIM void HL_NAME(webview_navigate)(void* w, vbyte* url)
{
    if (w && url) webview_navigate((webview_t)w, (const char*)url);
}
DEFINE_PRIM(_VOID, webview_navigate, _WEBVIEW _BYTES);

HL_PRIM void HL_NAME(webview_set_html)(void* w, vbyte* html)
{
    if (w && html) webview_set_html((webview_t)w, (const char*)html);
}
DEFINE_PRIM(_VOID, webview_set_html, _WEBVIEW _BYTES);

HL_PRIM void HL_NAME(webview_init)(void* w, vbyte* js)
{
    if (w && js) webview_init((webview_t)w, (const char*)js);
}
DEFINE_PRIM(_VOID, webview_init, _WEBVIEW _BYTES);

HL_PRIM void HL_NAME(webview_eval)(void* w, vbyte* js)
{
    if (w && js) webview_eval((webview_t)w, (const char*)js);
}
DEFINE_PRIM(_VOID, webview_eval, _WEBVIEW _BYTES);

// BindFunc on the Haxe side is (seq:hl.Bytes, req:hl.Bytes, arg:Dynamic)->Void.
// The closure is type checked by DEFINE_PRIM, so hl_call3 can call it directly. It must not
// throw: see WebView.bind.
HL_PRIM void HL_NAME(hx_webview_bind)(void* w, vbyte* name, vclosure* fn, vdynamic* arg)
{
    if (!w || !name || !fn) return;
    auto key = std::make_pair(w, std::string((const char*)name));
    auto it = g_binds.find(key);
    if (it != g_binds.end()) callback_free(it->second);
    Callback* cb = callback_create(fn, arg);
    g_binds[key] = cb;

    static_cast<webview::webview*>(w)->bind(key.second,
        [cb](const std::string& seq, const std::string& req, void*) {
            hl_call3(void, cb->fn, vbyte*, to_hl_bytes(seq), vbyte*, to_hl_bytes(req), vdynamic*, cb->arg);
        },
        nullptr);
}
DEFINE_PRIM(_VOID, hx_webview_bind, _WEBVIEW _BYTES _FUN(_VOID, _BYTES _BYTES _DYN) _DYN);

HL_PRIM void HL_NAME(webview_unbind)(void* w, vbyte* name)
{
    if (!w || !name) return;
    auto key = std::make_pair(w, std::string((const char*)name));
    webview_unbind((webview_t)w, key.second.c_str());
    auto it = g_binds.find(key);
    if (it != g_binds.end())
    {
        callback_free(it->second);
        g_binds.erase(it);
    }
}
DEFINE_PRIM(_VOID, webview_unbind, _WEBVIEW _BYTES);

// webview.h pastes the call's number into a script, which runs in whatever page is there by then.
// The page chose it, so only a number goes in, as webview.h's own calls have: with anything else a
// page could run a script of its own in the next site.
HL_PRIM void HL_NAME(webview_return)(void* w, vbyte* seq, int status, vbyte* result)
{
    if (!w || !seq || !*seq) return;
    for (const vbyte* c = seq; *c; c++) if (*c < '0' || *c > '9') return;
    webview_return((webview_t)w, (const char*)seq, status, result ? (const char*)result : "");
}
DEFINE_PRIM(_VOID, webview_return, _WEBVIEW _BYTES _I32 _BYTES);

// 0 = version_number, 1 = pre_release, 2 = build_metadata
HL_PRIM vbyte* HL_NAME(hx_webview_version_string)(int which)
{
    const webview_version_info_t* info = webview_version();
    const char* s = which == 1 ? info->pre_release : which == 2 ? info->build_metadata : info->version_number;
    return to_hl_bytes(s);
}
DEFINE_PRIM(_BYTES, hx_webview_version_string, _I32);

// -----------------------------------------------------------------------
// WindowUtils (Win32 versions of HxWebView's WindowUtils.cpp)
// -----------------------------------------------------------------------

HL_PRIM void HL_NAME(get_window_position)(void* w, int* x, int* y)
{
    RECT r{};
    if (w) GetWindowRect((HWND)webview_get_window((webview_t)w), &r);
    *x = r.left;
    *y = r.top;
}
DEFINE_PRIM(_VOID, get_window_position, _WEBVIEW _REF(_I32) _REF(_I32));

HL_PRIM void HL_NAME(set_window_position)(void* w, int x, int y)
{
    if (!w) return;
    SetWindowPos((HWND)webview_get_window((webview_t)w), NULL, x, y, 0, 0, SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
}
DEFINE_PRIM(_VOID, set_window_position, _WEBVIEW _I32 _I32);

HL_PRIM void HL_NAME(set_window_decoration)(void* w, bool state)
{
    if (!w) return;
    HWND hwnd = (HWND)webview_get_window((webview_t)w);
    LONG style = GetWindowLong(hwnd, GWL_STYLE);
    const LONG frame = WS_CAPTION | WS_THICKFRAME | WS_SYSMENU;
    SetWindowLong(hwnd, GWL_STYLE, state ? (style | frame) : (style & ~frame));
    SetWindowPos(hwnd, NULL, 0, 0, 0, 0, SWP_FRAMECHANGED | SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
}
DEFINE_PRIM(_VOID, set_window_decoration, _WEBVIEW _BOOL);

HL_PRIM void HL_NAME(set_window_topmost)(void* w, bool state)
{
    if (!w) return;
    SetWindowPos((HWND)webview_get_window((webview_t)w), state ? HWND_TOPMOST : HWND_NOTOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE);
}
DEFINE_PRIM(_VOID, set_window_topmost, _WEBVIEW _BOOL);

// Win32 doesn't need a destroy signal; webview posts WM_QUIT when its own window closes
HL_PRIM void HL_NAME(add_destroy_signal)(void*) {}
DEFINE_PRIM(_VOID, add_destroy_signal, _WEBVIEW);

HL_PRIM bool HL_NAME(events_pending)(void*)
{
    MSG msg;
    return PeekMessageW(&msg, NULL, 0, 0, PM_NOREMOVE) != 0;
}
DEFINE_PRIM(_BOOL, events_pending, _WEBVIEW);

// Non-blocking, unlike HxWebView's GetMessage loop. Only needed for a standalone
// webview window; when embedded, Heaps' own message pump already drives WebView2.
HL_PRIM void HL_NAME(run_main_iteration)(bool)
{
    MSG msg;
    while (PeekMessageW(&msg, NULL, 0, 0, PM_REMOVE))
    {
        if (msg.message == WM_QUIT)
        {
            g_is_destroyed = true;
            return;
        }
        TranslateMessage(&msg);
        DispatchMessageW(&msg);
    }
}
DEFINE_PRIM(_VOID, run_main_iteration, _BOOL);

HL_PRIM bool HL_NAME(is_open)()
{
    return !g_is_destroyed;
}
DEFINE_PRIM(_BOOL, is_open, _NO_ARG);

// -----------------------------------------------------------------------
// NativeHostWindows (HL side of webview/host/NativeHostWindows.hx)
// -----------------------------------------------------------------------

// Heaps doesn't hand out its HWND, so take this process's visible top-level window: one without
// an owner first (which skips dialogs), else one whose owner is not shown: SDL gives a utility
// window, as an app driven off-screen has, a hidden owner to keep it off the taskbar. NULL when
// there is none: never another program's window, and the caller makes no webview then.
HL_PRIM void* HL_NAME(host_find_parent_window)()
{
    DWORD pid = GetCurrentProcessId();
    HWND owned = NULL;
    for (HWND h = GetTopWindow(NULL); h != NULL; h = GetWindow(h, GW_HWNDNEXT))
    {
        if (!IsWindowVisible(h)) continue;
        DWORD p = 0;
        GetWindowThreadProcessId(h, &p);
        if (p != pid) continue;
        HWND owner = GetWindow(h, GW_OWNER);
        if (owner == NULL) return h;
        if (owned == NULL && !IsWindowVisible(owner)) owned = h;
    }
    return owned;
}
DEFINE_PRIM(_WEBVIEW, host_find_parent_window, _NO_ARG);

// Older SDKs lack the Windows 11 attributes
#ifndef DWMWA_USE_IMMERSIVE_DARK_MODE
#define DWMWA_USE_IMMERSIVE_DARK_MODE 20
#endif
#ifndef DWMWA_CAPTION_COLOR
#define DWMWA_CAPTION_COLOR 35
#endif
#ifndef DWMWA_TEXT_COLOR
#define DWMWA_TEXT_COLOR 36
#endif

// 0xRRGGBB as a COLORREF (0x00BBGGRR); -1 is the system's own colour
static COLORREF to_colorref(int rgb)
{
    if (rgb < 0) return 0xFFFFFFFF; // DWMWA_COLOR_DEFAULT
    return RGB((rgb >> 16) & 0xFF, (rgb >> 8) & 0xFF, rgb & 0xFF);
}

// Colours the title bar of every visible, unowned top-level window of this process (never
// another's, so no foreground-window fallback here). `dark` picks the dark system frame (Windows
// 10 20H1 and later); caption and text, 0xRRGGBB or -1, take Windows 11 (22000) and are ignored
// before it. Returns how many windows were found: 0 while the window is not yet shown.
HL_PRIM int HL_NAME(host_set_title_bar)(int caption, int text, bool dark)
{
    DWORD pid = GetCurrentProcessId();
    BOOL useDark = dark ? TRUE : FALSE;
    COLORREF cap = to_colorref(caption), txt = to_colorref(text);
    int found = 0;
    for (HWND h = GetTopWindow(NULL); h != NULL; h = GetWindow(h, GW_HWNDNEXT))
    {
        if (GetParent(h) != NULL || GetWindow(h, GW_OWNER) != NULL || !IsWindowVisible(h)) continue;
        DWORD p = 0;
        GetWindowThreadProcessId(h, &p);
        if (p != pid) continue;
        DwmSetWindowAttribute(h, DWMWA_USE_IMMERSIVE_DARK_MODE, &useDark, sizeof(useDark));
        DwmSetWindowAttribute(h, DWMWA_CAPTION_COLOR, &cap, sizeof(cap));
        DwmSetWindowAttribute(h, DWMWA_TEXT_COLOR, &txt, sizeof(txt));
        found++;
    }
    return found;
}
DEFINE_PRIM(_I32, host_set_title_bar, _I32 _I32 _BOOL);

HL_PRIM void HL_NAME(host_set_rect)(void* widget, int x, int y, int w, int h)
{
    HWND hwnd = (HWND)widget;
    if (!hwnd) return;
    SetWindowPos(hwnd, NULL, x, y, w, h, SWP_NOZORDER | SWP_NOACTIVATE | SWP_SHOWWINDOW);
}
DEFINE_PRIM(_VOID, host_set_rect, _WEBVIEW _I32 _I32 _I32 _I32);

HL_PRIM void HL_NAME(host_set_visible)(void* widget, bool visible)
{
    HWND hwnd = (HWND)widget;
    if (!hwnd) return;
    ShowWindow(hwnd, visible ? SW_SHOW : SW_HIDE);
    if (visible) UpdateWindow(hwnd);
}
DEFINE_PRIM(_VOID, host_set_visible, _WEBVIEW _BOOL);

// A click in the webview gives its child window Windows' keyboard focus, and a later click on
// the host window does not take it back (SDL never calls SetFocus), so keys kept going to the
// webview. Call on a press anywhere outside it: hands focus back to the host window, if the
// webview has it. GetFocus can see WebView2's own windows (another process), since a child
// window's input queue is attached to its parent's. True when focus moved.
HL_PRIM bool HL_NAME(host_reclaim_focus)(void* widget)
{
    HWND hwnd = (HWND)widget;
    if (!hwnd) return false;
    HWND parent = GetParent(hwnd);
    HWND focus = GetFocus();
    if (!parent || !focus || (focus != hwnd && !IsChild(hwnd, focus))) return false;
    SetFocus(parent);
    return true;
}
DEFINE_PRIM(_BOOL, host_reclaim_focus, _WEBVIEW);

// The webview's ICoreWebView2, reference added (the caller releases it); null if WebView2 is not up
static ICoreWebView2* core_webview(void* w)
{
    if (!w) return nullptr;
    auto controller = (ICoreWebView2Controller*)webview_get_native_handle((webview_t)w, WEBVIEW_NATIVE_HANDLE_KIND_BROWSER_CONTROLLER);
    if (!controller) return nullptr;
    ICoreWebView2* core = nullptr;
    if (FAILED(controller->get_CoreWebView2(&core)) || !core) return nullptr;
    return core;
}

// Sets every permission request to DENY. webview.h's own handler allows clipboard reads, and
// WebView2 runs handlers in the order they were added, the last put_State winning: this one is
// added after webview.h's, so it has the last word. Written like webview.h's COM handlers.
class deny_permissions_handler : public ICoreWebView2PermissionRequestedEventHandler
{
public:
    ULONG STDMETHODCALLTYPE AddRef() { return ++m_ref_count; }
    ULONG STDMETHODCALLTYPE Release()
    {
        if (m_ref_count > 1) return --m_ref_count;
        delete this;
        return 0;
    }
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, LPVOID* ppv)
    {
        if (!ppv) return E_POINTER;
        if (IsEqualIID(riid, IID_IUnknown) || IsEqualIID(riid, __uuidof(ICoreWebView2PermissionRequestedEventHandler)))
        {
            *ppv = static_cast<ICoreWebView2PermissionRequestedEventHandler*>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    HRESULT STDMETHODCALLTYPE Invoke(ICoreWebView2*, ICoreWebView2PermissionRequestedEventArgs* args)
    {
        args->put_State(COREWEBVIEW2_PERMISSION_STATE_DENY);
        return S_OK;
    }

private:
    ULONG m_ref_count = 1;
};

// A grant WebView2 saved in the profile (webview.h's handler saves its clipboard ALLOW there)
// is applied without raising PermissionRequested, so the handler above never sees it. This
// turns every saved grant into DENY, once the profile has listed them.
class deny_saved_permissions_handler : public ICoreWebView2GetNonDefaultPermissionSettingsCompletedHandler
{
public:
    explicit deny_saved_permissions_handler(ICoreWebView2Profile4* profile) : m_profile(profile) { m_profile->AddRef(); }
    // Never invoked (the call failed, or WebView2 dropped it): the profile is still held
    ~deny_saved_permissions_handler() { if (m_profile) m_profile->Release(); }
    ULONG STDMETHODCALLTYPE AddRef() { return ++m_ref_count; }
    ULONG STDMETHODCALLTYPE Release()
    {
        if (m_ref_count > 1) return --m_ref_count;
        delete this;
        return 0;
    }
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, LPVOID* ppv)
    {
        if (!ppv) return E_POINTER;
        if (IsEqualIID(riid, IID_IUnknown) || IsEqualIID(riid, __uuidof(ICoreWebView2GetNonDefaultPermissionSettingsCompletedHandler)))
        {
            *ppv = static_cast<ICoreWebView2GetNonDefaultPermissionSettingsCompletedHandler*>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    HRESULT STDMETHODCALLTYPE Invoke(HRESULT result, ICoreWebView2PermissionSettingCollectionView* settings)
    {
        UINT count = 0;
        if (SUCCEEDED(result) && settings && SUCCEEDED(settings->get_Count(&count)))
        {
            for (UINT i = 0; i < count; i++)
            {
                ICoreWebView2PermissionSetting* setting = nullptr;
                if (FAILED(settings->GetValueAtIndex(i, &setting)) || !setting) continue;
                COREWEBVIEW2_PERMISSION_KIND kind;
                COREWEBVIEW2_PERMISSION_STATE state;
                LPWSTR origin = nullptr;
                if (SUCCEEDED(setting->get_PermissionKind(&kind)) && SUCCEEDED(setting->get_PermissionState(&state))
                    && state != COREWEBVIEW2_PERMISSION_STATE_DENY && SUCCEEDED(setting->get_PermissionOrigin(&origin)))
                    m_profile->SetPermissionState(kind, origin, COREWEBVIEW2_PERMISSION_STATE_DENY, nullptr);
                if (origin) CoTaskMemFree(origin);
                setting->Release();
            }
        }
        m_profile->Release();
        m_profile = nullptr;
        return S_OK;
    }

private:
    ICoreWebView2Profile4* m_profile;
    ULONG m_ref_count = 1;
};

// Denies every permission request the page makes (clipboard, camera, location, ...).
// False when no ICoreWebView2 could be reached.
HL_PRIM bool HL_NAME(hx_webview_deny_permissions)(void* w)
{
    ICoreWebView2* core = core_webview(w);
    if (!core) return false;
    auto handler = new deny_permissions_handler();
    EventRegistrationToken token;
    HRESULT hr = core->add_PermissionRequested(handler, &token);
    handler->Release();
    // Best effort: a WebView2 runtime without the profile API only misses the saved grants
    ICoreWebView2_13* core13 = nullptr;
    if (SUCCEEDED(core->QueryInterface(__uuidof(ICoreWebView2_13), (void**)&core13)) && core13)
    {
        ICoreWebView2Profile* profile = nullptr;
        ICoreWebView2Profile4* profile4 = nullptr;
        if (SUCCEEDED(core13->get_Profile(&profile)) && profile
            && SUCCEEDED(profile->QueryInterface(__uuidof(ICoreWebView2Profile4), (void**)&profile4)) && profile4)
        {
            auto saved = new deny_saved_permissions_handler(profile4);
            // Failed: the handler is never called, and the destructor lets the profile go
            if (FAILED(profile4->GetNonDefaultPermissionSettings(saved)))
                fprintf(stderr, "webview: could not list saved permission grants\n");
            saved->Release();
            profile4->Release();
        }
        if (profile) profile->Release();
        core13->Release();
    }
    core->Release();
    return SUCCEEDED(hr);
}
DEFINE_PRIM(_BOOL, hx_webview_deny_permissions, _WEBVIEW);

// -----------------------------------------------------------------------
// Navigation guard: what the page loads, opens or downloads by itself
// -----------------------------------------------------------------------

static std::string wide_to_utf8(LPCWSTR ws)
{
    if (!ws || !*ws) return std::string();
    int n = WideCharToMultiByte(CP_UTF8, 0, ws, -1, nullptr, 0, nullptr, nullptr);
    if (n <= 1) return std::string();
    std::string out((size_t)n - 1, '\0');
    WideCharToMultiByte(CP_UTF8, 0, ws, -1, &out[0], n, nullptr, nullptr);
    return out;
}

// The IUnknown half of a WebView2 event handler; Invoke is written by each subclass, as
// webview.h's own handlers do.
template <class Handler>
class guard_handler_base : public Handler
{
public:
    ULONG STDMETHODCALLTYPE AddRef() { return ++m_ref_count; }
    ULONG STDMETHODCALLTYPE Release()
    {
        if (m_ref_count > 1) return --m_ref_count;
        delete this;
        return 0;
    }
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, LPVOID* ppv)
    {
        if (!ppv) return E_POINTER;
        if (IsEqualIID(riid, IID_IUnknown) || IsEqualIID(riid, __uuidof(Handler)))
        {
            *ppv = static_cast<Handler*>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }

protected:
    explicit guard_handler_base(Guard* guard) : m_guard(guard) {}
    Guard* m_guard;

private:
    ULONG m_ref_count = 1;
};

// A navigation the page (or MDWeb) starts. The Haxe side answers false to cancel it.
class guard_starting_handler : public guard_handler_base<ICoreWebView2NavigationStartingEventHandler>
{
public:
    explicit guard_starting_handler(Guard* guard) : guard_handler_base(guard) {}
    HRESULT STDMETHODCALLTYPE Invoke(ICoreWebView2*, ICoreWebView2NavigationStartingEventArgs* args)
    {
        LPWSTR uri = nullptr;
        BOOL redirected = FALSE, user = FALSE;
        args->get_Uri(&uri);
        args->get_IsRedirected(&redirected);
        args->get_IsUserInitiated(&user);
        std::string u = wide_to_utf8(uri);
        if (uri) CoTaskMemFree(uri);
        bool allow = hl_call3(bool, m_guard->on_starting, vbyte*, to_hl_bytes(u), bool, redirected != FALSE, bool, user != FALSE);
        if (!allow) args->put_Cancel(TRUE);
        return S_OK;
    }
};

// Only a navigation that finished tells the host a page arrived
class guard_completed_handler : public guard_handler_base<ICoreWebView2NavigationCompletedEventHandler>
{
public:
    explicit guard_completed_handler(Guard* guard) : guard_handler_base(guard) {}
    HRESULT STDMETHODCALLTYPE Invoke(ICoreWebView2* sender, ICoreWebView2NavigationCompletedEventArgs* args)
    {
        BOOL ok = FALSE;
        args->get_IsSuccess(&ok);
        LPWSTR uri = nullptr;
        sender->get_Source(&uri);
        std::string u = wide_to_utf8(uri);
        if (uri) CoTaskMemFree(uri);
        hl_call2(void, m_guard->on_completed, vbyte*, to_hl_bytes(u), bool, ok != FALSE);
        return S_OK;
    }
};

// A window the page asks for is never made: the host is told, and decides what to do
class guard_new_window_handler : public guard_handler_base<ICoreWebView2NewWindowRequestedEventHandler>
{
public:
    explicit guard_new_window_handler(Guard* guard) : guard_handler_base(guard) {}
    HRESULT STDMETHODCALLTYPE Invoke(ICoreWebView2*, ICoreWebView2NewWindowRequestedEventArgs* args)
    {
        args->put_Handled(TRUE);
        LPWSTR uri = nullptr;
        BOOL user = FALSE;
        args->get_Uri(&uri);
        args->get_IsUserInitiated(&user);
        std::string u = wide_to_utf8(uri);
        if (uri) CoTaskMemFree(uri);
        hl_call2(void, m_guard->on_new_window, vbyte*, to_hl_bytes(u), bool, user != FALSE);
        return S_OK;
    }
};

// A download is never allowed to start (so no file reaches the disk, nor the download
// dialog): the host is told its address and file name.
class guard_download_handler : public guard_handler_base<ICoreWebView2DownloadStartingEventHandler>
{
public:
    explicit guard_download_handler(Guard* guard) : guard_handler_base(guard) {}
    HRESULT STDMETHODCALLTYPE Invoke(ICoreWebView2*, ICoreWebView2DownloadStartingEventArgs* args)
    {
        args->put_Cancel(TRUE);
        args->put_Handled(TRUE);
        std::string uri, path;
        ICoreWebView2DownloadOperation* op = nullptr;
        if (SUCCEEDED(args->get_DownloadOperation(&op)) && op)
        {
            LPWSTR s = nullptr;
            if (SUCCEEDED(op->get_Uri(&s))) uri = wide_to_utf8(s);
            if (s) CoTaskMemFree(s);
            s = nullptr;
            if (SUCCEEDED(op->get_ResultFilePath(&s))) path = wide_to_utf8(s);
            if (s) CoTaskMemFree(s);
            op->Release();
        }
        size_t slash = path.find_last_of("\\/");
        std::string name = slash == std::string::npos ? path : path.substr(slash + 1);
        hl_call2(void, m_guard->on_download, vbyte*, to_hl_bytes(uri), vbyte*, to_hl_bytes(name));
        return S_OK;
    }
};

// A page (or a frame in it) launching an app for an external scheme (mailto:, ms-settings:,
// ...): never. Top-level navigations to such schemes are already cancelled by the Haxe side
// in NavigationStarting; this catches what frames start, which that hook does not see.
class guard_external_scheme_handler : public guard_handler_base<ICoreWebView2LaunchingExternalUriSchemeEventHandler>
{
public:
    explicit guard_external_scheme_handler(Guard* guard) : guard_handler_base(guard) {}
    HRESULT STDMETHODCALLTYPE Invoke(ICoreWebView2*, ICoreWebView2LaunchingExternalUriSchemeEventArgs* args)
    {
        args->put_Cancel(TRUE);
        return S_OK;
    }
};

// Hooks NavigationStarting, NavigationCompleted, NewWindowRequested and DownloadStarting to
// the four closures. Once per webview. False when no ICoreWebView2 could be reached or any hook
// (the download one included) could not be added.
HL_PRIM bool HL_NAME(hx_webview_guard)(void* w, vclosure* on_starting, vclosure* on_completed, vclosure* on_new_window, vclosure* on_download)
{
    if (!w || !on_starting || !on_completed || !on_new_window || !on_download) return false;
    if (g_guards.find(w) != g_guards.end()) return false;
    ICoreWebView2* core = core_webview(w);
    if (!core) return false;
    Guard* g = new Guard{on_starting, on_completed, on_new_window, on_download};
    hl_add_root(&g->on_starting);
    hl_add_root(&g->on_completed);
    hl_add_root(&g->on_new_window);
    hl_add_root(&g->on_download);
    // Kept even when a hook below fails: the handlers that did get added still call these
    // closures, so they stay rooted until the webview is destroyed. The host sees false and
    // must not show the page (a partly installed guard is no guard).
    g_guards[w] = g;

    EventRegistrationToken token;
    auto starting = new guard_starting_handler(g);
    auto completed = new guard_completed_handler(g);
    auto new_window = new guard_new_window_handler(g);
    auto download = new guard_download_handler(g);
    // Every hook is tried, whatever the others did; the navigation, completion and window
    // hooks do not need ICoreWebView2_4. Only downloads do.
    // Only the top-level document's navigations are hooked: frames get FrameNavigationStarting,
    // which is not hooked here. A frame cannot move the page or MDWeb's address bar, so its own
    // loads are left to it; what it could do beyond its box (open a window, download a file,
    // launch an external app) is caught by NewWindowRequested and DownloadStarting, which
    // cover frames too, and by LaunchingExternalUriScheme below.
    bool ok = SUCCEEDED(core->add_NavigationStarting(starting, &token));
    ok = SUCCEEDED(core->add_NavigationCompleted(completed, &token)) && ok;
    ok = SUCCEEDED(core->add_NewWindowRequested(new_window, &token)) && ok;
    ICoreWebView2_4* core4 = nullptr;
    if (SUCCEEDED(core->QueryInterface(__uuidof(ICoreWebView2_4), (void**)&core4)) && core4)
    {
        ok = SUCCEEDED(core4->add_DownloadStarting(download, &token)) && ok;
        core4->Release();
    }
    else ok = false;
    // Best effort, and not part of `ok`: ICoreWebView2_18 is newer than the other hooks.
    // On an older runtime it is skipped; frames can then still ask the system to launch an
    // external scheme, behind WebView2's own "open this app?" prompt.
    ICoreWebView2_18* core18 = nullptr;
    if (SUCCEEDED(core->QueryInterface(__uuidof(ICoreWebView2_18), (void**)&core18)) && core18)
    {
        auto external = new guard_external_scheme_handler(g);
        if (FAILED(core18->add_LaunchingExternalUriScheme(external, &token)))
            fprintf(stderr, "webview: could not hook external scheme launches\n");
        external->Release();
        core18->Release();
    }
    else fprintf(stderr, "webview: no ICoreWebView2_18, external scheme launches from frames are not hooked\n");
    starting->Release();
    completed->Release();
    new_window->Release();
    download->Release();
    core->Release();
    return ok;
}
DEFINE_PRIM(_BOOL, hx_webview_guard, _WEBVIEW
    _FUN(_BOOL, _BYTES _BOOL _BOOL)
    _FUN(_VOID, _BYTES _BOOL)
    _FUN(_VOID, _BYTES _BOOL)
    _FUN(_VOID, _BYTES _BYTES));

// Gives keyboard focus to the page, as a click in it would: the controller's MoveFocus, since
// SetFocus on the child window alone leaves document.hasFocus() false
HL_PRIM bool HL_NAME(host_focus)(void* widget, void* w)
{
    HWND hwnd = (HWND)widget;
    if (!hwnd || !w) return false;
    HWND top = GetAncestor(hwnd, GA_ROOT);
    if (top) SetForegroundWindow(top);
    auto controller = (ICoreWebView2Controller*)webview_get_native_handle((webview_t)w, WEBVIEW_NATIVE_HANDLE_KIND_BROWSER_CONTROLLER);
    if (!controller) return false;
    return SUCCEEDED(controller->MoveFocus(COREWEBVIEW2_MOVE_FOCUS_REASON_PROGRAMMATIC));
}
DEFINE_PRIM(_BOOL, host_focus, _WEBVIEW _WEBVIEW);

// rects holds `count` x,y,w,h int32 quads in widget-local pixels
HL_PRIM void HL_NAME(host_set_clip_holes)(void* widget, int width, int height, vbyte* rects, int count)
{
    HWND hwnd = (HWND)widget;
    if (!hwnd) return;
    if (count == 0)
    {
        SetWindowRgn(hwnd, NULL, TRUE);
        return;
    }
    // Window regions also clip the WebView2 child HWNDs and hit-testing
    HRGN rgn = CreateRectRgn(0, 0, width, height);
    const int* r = (const int*)rects;
    for (int i = 0; i < count; i++, r += 4)
    {
        HRGN hole = CreateRectRgn(r[0], r[1], r[0] + r[2], r[1] + r[3]);
        CombineRgn(rgn, rgn, hole, RGN_DIFF);
        DeleteObject(hole);
    }
    // The system owns the region after SetWindowRgn
    SetWindowRgn(hwnd, rgn, TRUE);
}
DEFINE_PRIM(_VOID, host_set_clip_holes, _WEBVIEW _I32 _I32 _BYTES _I32);

#ifndef PW_RENDERFULLCONTENT
#define PW_RENDERFULLCONTENT 0x00000002
#endif

// Copies what the widget currently shows into `out` as w*h top-down BGRA pixels,
// so the Haxe side can draw it under HaxeUI before holes are cut into the widget
HL_PRIM bool HL_NAME(host_capture)(void* widget, int w, int h, vbyte* out)
{
    HWND hwnd = (HWND)widget;
    if (!hwnd || !out || w <= 0 || h <= 0) return false;

    HDC screen = GetDC(NULL);
    HDC mem = CreateCompatibleDC(screen);
    BITMAPINFO bmi = {};
    bmi.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
    bmi.bmiHeader.biWidth = w;
    bmi.bmiHeader.biHeight = -h; // top-down
    bmi.bmiHeader.biPlanes = 1;
    bmi.bmiHeader.biBitCount = 32;
    bmi.bmiHeader.biCompression = BI_RGB;
    void* bits = NULL;
    HBITMAP dib = CreateDIBSection(screen, &bmi, DIB_RGB_COLORS, &bits, NULL, 0);
    bool ok = false;
    if (dib && bits)
    {
        HGDIOBJ old = SelectObject(mem, dib);
        unsigned int* px = (unsigned int*)bits;
        int count = w * h;

        // WebView2 draws through DirectComposition, which only PW_RENDERFULLCONTENT picks up
        if (PrintWindow(hwnd, mem, PW_RENDERFULLCONTENT))
        {
            GdiFlush();
            for (int i = 0; i < count && !ok; i++) ok = (px[i] & 0xFFFFFF) != 0;
        }
        // Otherwise grab it off the screen; fine while nothing overlaps our window
        if (!ok)
        {
            POINT origin = {0, 0};
            ClientToScreen(hwnd, &origin);
            ok = BitBlt(mem, 0, 0, w, h, screen, origin.x, origin.y, SRCCOPY) != 0;
            GdiFlush();
        }
        if (ok)
        {
            // GDI leaves alpha at 0
            unsigned int* dst = (unsigned int*)out;
            for (int i = 0; i < count; i++) dst[i] = px[i] | 0xFF000000;
        }
        SelectObject(mem, old);
        DeleteObject(dib);
    }
    DeleteDC(mem);
    ReleaseDC(NULL, screen);
    return ok;
}
DEFINE_PRIM(_BOOL, host_capture, _WEBVIEW _I32 _I32 _BYTES);
