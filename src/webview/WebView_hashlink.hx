package webview;

// So this is what the WebView.hx class became now I guess
// Once I figure out how to properly import the webview.h file globally without redefinitions (LNK2005) I will properly rewrite it
// This should not be used when embedding as a widget since it could cause undefined behaviour.
// Since the implementation for each platform is different, WebViewHelper.cpp automatically handles this depending on the platform.
// Bro tf are these comments bruh :sob: :sob:

// I learnt that a void pointer is a data type which acts like a dynamic and you need to cast it in need to retrieve the data 
typedef WindowPtr = hl.Abstract<"webview">;

// Holds the elements of a MAJOR.MINOR.PATCH version number.
typedef WebViewVersion = 
{
    // Major version.
    var major:Int;
    // Minor version.
    var minor:Int;
    // Patch version.
    var patch:Int;
}

// Holds the library's version information.
typedef WebViewInfo = 
{
    // The elements of the version number.
    var version:WebViewVersion;
    // SemVer 2.0.0 version number in MAJOR.MINOR.PATCH format.
    var version_number:String;
    // SemVer 2.0.0 pre-release labels prefixed with "-" if specified, otherwise
    // an empty string.
    var pre_release:String;
    // SemVer 2.0.0 build metadata prefixed with "+", otherwise an empty string.
    var build_metadata:String;
}

// Window size hints
enum abstract WebViewSizeHint(Int) to Int from Int
{
    var NONE = 0;
    var MIN = 1;
    var MAX = 2;
    var FIXED = 3;
}

// Native handle kind. The actual type depends on the backend.
// An integer enum for the cpp fix, check WebViewHelper.cpp.
// @since 0.11
enum abstract WebViewNativeHandleKind(Int) to Int from Int
{
    /**
     * Top-level window. GtkWindow pointer (GTK), NSWindow pointer (Cocoa) or HWND (Win32).
     */
    var WEBVIEW_NATIVE_HANDLE_KIND_UI_WINDOW = 0;

    /**
     * Browser widget. GtkWidget pointer (GTK), NSView pointer (Cocoa) or HWND (Win32).
     */
    var WEBVIEW_NATIVE_HANDLE_KIND_UI_WIDGET = 1;

    /**
     * Browser controller. WebKitWebView pointer (WebKitGTK), WKWebView pointer (Cocoa/WebKit) or
     * ICoreWebView2Controller pointer (Win32/WebView2).
     */
    var WEBVIEW_NATIVE_HANDLE_KIND_BROWSER_CONTROLLER = 2;
}

// Used in webview_dispatch
typedef DispatchFunc = (w:WindowPtr, arg:Dynamic)->Void;

// Used in webview_bind
typedef BindFunc = (seq:String, req:String, arg:Dynamic)->Void;

// Wrapper class for the externs
class WebView
{
    /// Window Properties
    public var handle:Null<WindowPtr> = null;
    public var x:Int = 0;
    public var y:Int = 0;
    public var width:Int = 0;
    public var height:Int = 0;
    public var decorated:Bool = true;
    public var topmost:Bool = false;
    public var shouldAllowDestroy:Bool = true; // Only used in Linux

    // What bind() was given, by name
    private var bound:Map<String, {fn:BindFunc, arg:Dynamic}> = [];

    /// WEBVIEW

    /**
     * Creates a new webview instance.
     * 
     * Depending on the platform, a GtkWindow, NSWindow or HWND pointer can be
     * passed on the window argument. 
     * 
     * If the window handle is non-null, the webview 
     * widget is embedded into the given window, and the
     * caller is expected to assume responsibility for the window as well as
     * application lifecycle
     * 
     * Creation can fail for various reasons
     * such as when required runtime dependencies are missing or when window creation
     * fails.
     * 
     * Remarks:
     * - Win32: The function also accepts a pointer to HWND (Win32) in the window
     * parameter for backward compatibility.
     * - Win32/WebView2: CoInitializeEx should be called with
     * COINIT_APARTMENTTHREADED before attempting to call this function with an
     * existing window. Omitting this step may cause WebView2 initialization to fail.
     * 
     * @param debug If true, developer tools will be enabled (if the platform supports them).
     * @param window [Pointer to the native window handle] If a pointer is passed, then child webview will be embedded into the given parent window, otherwise a new window is created.
     */
    public function new(debug:Bool = false, ?window:WindowPtr)
    {
        handle = Externs.webview_create(debug ? 1 : 0, window);

        if (handle == null)
        {
            trace('Failed to create a WebView');
            return;
        }
    }

    /**
     * Destroys a webview and closes the native window.
     */
    public function destroy():Void
    {
        if (handle == null #if linux || !shouldAllowDestroy #end)
            return;

        Externs.webview_destroy(handle);
        // Calls that wait (see bind) find it gone
        handle = null;
    }

    /**
     * Runs the main loop until it's terminated.
     * 
     * After this function exits you must destroy the webview.
     */
    public function run():Void
    {
        if (handle == null)
            return;

        Externs.webview_run(handle);
    }

    /**
     * Stops the main loop.
     * 
     * It is safe to call this function from another thread.
     */
    public function terminate():Void
    {
        if (handle == null)
            return;

        Externs.webview_terminate(handle);
    }

    /**
     * Posts a function to be executed on the main thread.
     * 
     * You normally do not need to call this function, unless you want to tweak the native window.
     */
    public function dispatch(fn:DispatchFunc, arg:Dynamic):Void
    {
        if (handle == null)
            return;

        Externs.hx_webview_dispatch(handle, fn, arg);
    }

    /**
     * Returns the native handle of the window associated with the webview instance.
     * 
     * When using a GTK backend the pointer is a GtkWindow handle.
     * 
     * When using a Cocoa backend the pointer is a NSWindow handle.
     * 
     * When using a Win32 backend the pointer is a HWND handle.
     */
    public function getWindow():WindowPtr
    {
        if (handle == null)
            return null;

        return Externs.webview_get_window(handle);
    }

    /**
     * Makes the webview deny every permission request a page makes (clipboard, camera,
     * location, ...), whatever webview.h's own handler allows. False when WebView2 could not
     * be reached.
     */
    public function denyPermissions():Bool
    {
        return handle != null && Externs.hx_webview_deny_permissions(handle);
    }

    /**
     * Reports what the page loads, opens and downloads by itself, on Windows (WebView2):
     *
     * - `onStarting(uri, isRedirect, userInitiated)` for every navigation, before it
     *   happens; false cancels it.
     * - `onCompleted(uri, ok)` when a navigation has finished (`ok` false: it failed or was
     *   cancelled).
     * - `onNewWindow(uri, userInitiated)` when the page asks for a window; none is ever made.
     * - `onDownload(uri, fileName)` when the page starts a download; none is ever made.
     *
     * Exceptions in a callback do not reach WebView2: a failing `onStarting` cancels. False
     * when WebView2 could not be reached, the guard is already installed, or any of the four
     * hooks could not be added (downloads need a runtime with ICoreWebView2_4); the hooks that
     * were added stay. Frames that launch an external app (mailto:, ...) are also stopped, where
     * the runtime has ICoreWebView2_18; without it that is skipped and does not make this false.
     */
    public function guard(onStarting:(uri:String, isRedirect:Bool, userInitiated:Bool)->Bool,
        onCompleted:(uri:String, ok:Bool)->Void, onNewWindow:(uri:String, userInitiated:Bool)->Void,
        onDownload:(uri:String, fileName:String)->Void):Bool
    {
        if (handle == null)
            return false;

        return Externs.hx_webview_guard(handle,
            (uri, redirect, user) ->
            {
                try return onStarting(fromUtf8(uri), redirect, user) catch (e:Dynamic) trace('WebView onStarting threw: $e');
                return false;
            },
            (uri, ok) -> { try onCompleted(fromUtf8(uri), ok) catch (e:Dynamic) trace('WebView onCompleted threw: $e'); },
            (uri, user) -> { try onNewWindow(fromUtf8(uri), user) catch (e:Dynamic) trace('WebView onNewWindow threw: $e'); },
            (uri, name) -> { try onDownload(fromUtf8(uri), fromUtf8(name)) catch (e:Dynamic) trace('WebView onDownload threw: $e'); });
    }

    /**
     * Returns the native handle of choice
     * 
     * @since 0.11
     */
    public function getNativeHandle(kind:WebViewNativeHandleKind):WindowPtr
    {
        if (handle == null)
            return null;

        return Externs.hx_get_native_handle(handle, kind);
    }

    /**
     * Updates the title of the native window.
     * 
     * Must be called from the UI thread.
     */
    public function setTitle(title:String):Void
    {
        if (handle == null)
            return;

        Externs.webview_set_title(handle, utf8(title));
    }

    /**
     * Updates the size of the native window.
     * 
     * See WebViewSizeHint enum.
     */
    public function setSize(width:Int, height:Int, hints:WebViewSizeHint):Void
    {
        if (handle == null || width <= 0 && height <= 0)
            return;

        this.width = width;
        this.height = height;

        Externs.hx_set_size(handle, width, height, hints);
    }

    /**
     * Navigates webview to the given URL.
     * 
     * URL may be a properly encoded data URI.
     * 
     * Example:
     * 
     * ```haxe
     * var webview:WebView = new WebView();
     * webview.navigate("https://github.com/webview/webview");
     * webview.navigate("data:text/html,%3Ch1%3EHello%3C%2Fh1%3E");
     * webview.navigate("data:text/html;base64,PGgxPkhlbGxvPC9oMT4=");
     * ```
     */
    public function navigate(url:String):Void
    {
        if (handle == null)
            return;

        Externs.webview_navigate(handle, utf8(url));
    }

    /**
     * Set webview HTML directly.
     * 
     * Example:
     * 
     * ```haxe
     * var webview:WebView = new WebView();
     * webview.setHTML("<h1>Hello</h1>");
     * ```
     */
    public function setHTML(html:String):Void
    {
        if (handle == null)
            return;

        Externs.webview_set_html(handle, utf8(html));
    }

    /**
     * Injects JavaScript code at the initialization of the new page.
     * 
     * Every time the webview will open a new page, this initialization code will be executed.
     * 
     * It is guaranteed that the code is executed before window.onload.
     */
    public function init(js:String):Void
    {
        if (handle == null)
            return;

        Externs.webview_init(handle, utf8(js));
    }

    /**
     * Evaluates arbitrary JavaScript code.
     * 
     * Evaluation happens asynchronously, also the result of the expression is ignored.
     * 
     * Use RPC bindings if you want to receive notifications about the results of the evaluation.
     */
    public function eval(js:String):Void
    {
        if (handle == null)
            return;

        Externs.webview_eval(handle, utf8(js));
    }

    /**
     * Binds a native Haxe callback so that it will appear under the given name as a global JavaScript function.
     * 
     * Internally it uses webview.init().
     * 
     * The callback receives a sequential request id, a request string and a user-provided argument pointer.
     * 
     * The request string is a JSON array of all the arguments passed to the JavaScript function, or anything
     * else: a page can send a call without that function, with an id and arguments of its own making.
     *
     * The callback runs with the next turn of the main loop, on the same thread. One that fails is traced.
     * Arguments nested deeper than MAX_NESTING are not handed over: reading them could overflow the stack,
     * which nothing catches.
     *
     * A name that is bound already gets the new callback in place of the old one.
     */
    public function bind(name:String, fn:BindFunc, arg:Dynamic):Void
    {
        if (handle == null)
            return;

        var known = bound.exists(name);
        bound.set(name, {fn: fn, arg: arg});
        // webview.h keeps the first function a name is given
        if (known)
            return;
        // Nothing is done here that could throw: it must not get past WebView2's callback, and a `try` right
        // in a function that native code calls ends the program in HashLink builds up to December 2026.
        Externs.hx_webview_bind(handle, utf8(name), (seq, req, _) ->
        {
            var seq = fromUtf8(seq), req = fromUtf8(req);
            haxe.MainLoop.runInMainThread(() -> called(name, seq, req));
        }, null);
    }

    private function called(name:String, seq:String, req:String):Void
    {
        var to = bound.get(name);
        // Destroyed or unbound since
        if (handle == null || to == null)
            return;
        if (isNestedTooDeep(req))
        {
            trace('WebView bind "$name": arguments nested too deep');
            return;
        }
        try to.fn(seq, req, to.arg) catch (e:Dynamic) trace('WebView bind "$name" threw: $e');
    }

    static inline var MAX_NESTING = 500;

    private static function isNestedTooDeep(json:String):Bool
    {
        var depth = 0, inText = false, i = 0;
        while (i < json.length)
        {
            switch (StringTools.fastCodeAt(json, i++))
            {
                case '\\'.code if (inText): i++;
                case '"'.code: inText = !inText;
                case '['.code, '{'.code if (!inText): if (++depth > MAX_NESTING) return true;
                case ']'.code, '}'.code if (!inText): depth--;
                default:
            }
        }
        return false;
    }

    /**
     * Removes a native Haxe callback that was previously set by webview.bind
     */
    public function unbind(name:String):Void
    {
        if (handle == null)
            return;

        bound.remove(name);
        Externs.webview_unbind(handle, utf8(name));
    }

    /**
     * Responds to a binding call from the JavaScript side.
     * 
     * The ID/sequence number must match the value passed to the binding handler
     * in order to respond to the call and complete the promise on the JavaScript side.
     * One that is no number is ignored: it was not webview.h's own function that made the call.
     * 
     * A status of zero resolves the promise, and any other value rejects it.
     * 
     * The result must either be a valid JSON value or an empty string for the primitive JS value "undefined".
     */
    public function resolve(seq:String, status:Int, result:String):Void
    {
        if (handle == null)
            return;

        Externs.webview_return(handle, utf8(seq), status, utf8(result));
    }

    /**
     * Get the library's version information.
     * @since 0.10
     */
    public static function version():WebViewInfo
    {
        var number = fromUtf8(Externs.hx_webview_version_string(0));
        var parts = number.split(".").map(Std.parseInt);
        return {
            version: {major: parts[0], minor: parts[1], patch: parts[2]},
            version_number: number,
            pre_release: fromUtf8(Externs.hx_webview_version_string(1)),
            build_metadata: fromUtf8(Externs.hx_webview_version_string(2))
        };
    }

    // The natives take and return NUL-terminated UTF-8
    private static inline function utf8(s:String):hl.Bytes
        return s == null ? null : @:privateAccess s.toUtf8();

    private static inline function fromUtf8(b:hl.Bytes):String
        return @:privateAccess String.fromUTF8(b);

    /// WINDOW UTILS

    /**
     * Used to get the WebView Window Position.
     * 
     * Win32 API and GTK API - Fully working
     * 
     * Cocoa API - Not Implemented
     */
    public function getWindowPosition():{x:Int, y:Int}
    {
        var x = 0, y = 0;
        Externs.get_window_position(handle, x, y);
        return {x: x, y: y};
    }

    /**
     * Used to set the WebView Window Position.
     * 
     * Win32 API and GTK API - Fully working (Windows pending DPI Awareness)
     * 
     * Cocoa API - Not Implemented
     */
    public function setWindowPosition(newX:Int, newY:Int):Void
    {
        Externs.set_window_position(handle, newX, newY);
    }

    /**
     * Used to set the WebView Window Decoration.
     * 
     * Win32 API and GTK API - Fully working 
     * 
     * Cocoa API - Not Implemented
     */
    public function setWindowDecoration(state:Bool):Void
    {
        decorated = state;
        Externs.set_window_decoration(handle, state);
    }

    /**
     * Used to set the WebView Window TopMost.
     * 
     * Win32 API and GTK API - Fully working
     * 
     * Cocoa API - Not Implemented
     */
    public function setWindowTopmost(state:Bool):Void
    {
        topmost = state;
        Externs.set_window_topmost(handle, state);
    }

    /**
     * Used to add a destroy signal and set the WebView Window internal destroyed flag.
     * 
     * Win32 API - Not needed
     * 
     * Gtk API - Fully working
     * 
     * Cocoa API - Not Implemented
     */
    public function addDestroySignal():Void
    {
        shouldAllowDestroy = false;
        Externs.add_destroy_signal(handle);
    }

    /**
     * Used to get if there are pending events.
     * 
     * Win32 API and GTK API - Fully working
     * 
     * Cocoa API - Not Implemented
     */
    public function eventsPending():Bool
    {
        return Externs.events_pending(handle);
    }

    /**
     * Used to run a Main Loop Iteration to process events and more.
     * 
     * State should be true if you want GTK+ to block if no events are pending. (Not taken into account on Win32)
     * 
     * This will run at 60FPS on Win32 and around 12FPS on GTK, pending fix for Linux.
     * 
     * Win32 API and GTK API - Fully working
     * 
     * Cocoa API - Not Implemented
     */
    public function process(state:Bool = false):Void
    {
        Externs.run_main_iteration(state);
    }

    /**
     * Used to check if the WebView Window is still open.
     * 
     * It uses the same variable behind the scenes, it just the checks that are different for each platform.
     */
    public function isOpen():Bool
    {
        return Externs.is_open();
    }
}

/// RAW EXTERNS

@:hlNative("webview")
private extern class Externs
{
    /// WEBVIEW.H EXTERNS

    public static function webview_create(debug:Int, ?window:WindowPtr):WindowPtr;

    public static function webview_destroy(w:WindowPtr):Void;

    public static function webview_run(w:WindowPtr):Void;

    public static function webview_terminate(w:WindowPtr):Void;

    // Can be found in native/webview_hl.cpp
    public static function hx_webview_dispatch(w:WindowPtr, fn:(w:WindowPtr, arg:Dynamic)->Void, arg:Dynamic):Void;

    public static function webview_get_window(w:WindowPtr):WindowPtr;

    // Can be found in native/webview_hl.cpp
    // Returns a native handle of choice.
    // @since 0.11
    public static function hx_get_native_handle(w:WindowPtr, kind:WebViewNativeHandleKind):WindowPtr;

    // Can be found in native/webview_hl.cpp
    public static function hx_webview_deny_permissions(w:WindowPtr):Bool;

    // Can be found in native/webview_hl.cpp
    public static function hx_webview_guard(w:WindowPtr,
        onStarting:(uri:hl.Bytes, isRedirect:Bool, userInitiated:Bool)->Bool,
        onCompleted:(uri:hl.Bytes, ok:Bool)->Void,
        onNewWindow:(uri:hl.Bytes, userInitiated:Bool)->Void,
        onDownload:(uri:hl.Bytes, fileName:hl.Bytes)->Void):Bool;

    public static function webview_set_title(w:WindowPtr, title:hl.Bytes):Void;

    // Can be found in native/webview_hl.cpp
    public static function hx_set_size(w:WindowPtr, width:Int, height:Int, hints:WebViewSizeHint):Void;

    public static function webview_navigate(w:WindowPtr, url:hl.Bytes):Void;

    public static function webview_set_html(w:WindowPtr, html:hl.Bytes):Void;

    public static function webview_init(w:WindowPtr, js:hl.Bytes):Void;

    public static function webview_eval(w:WindowPtr, js:hl.Bytes):Void;

    // Can be found in native/webview_hl.cpp
    public static function hx_webview_bind(w:WindowPtr, name:hl.Bytes, fn:(seq:hl.Bytes, req:hl.Bytes, arg:Dynamic)->Void, arg:Dynamic):Void;

    public static function webview_unbind(w:WindowPtr, name:hl.Bytes):Void;

    public static function webview_return(w:WindowPtr, seq:hl.Bytes, status:Int, result:hl.Bytes):Void;

    // Get the library's version strings (0 = number, 1 = pre-release, 2 = build metadata).
    // @since 0.10
    public static function hx_webview_version_string(which:Int):hl.Bytes;

    /// END OF WEBVIEW.H EXTERNS

    /// WINDOWUTILS.H

    public static function get_window_position(w:WindowPtr, x:hl.Ref<Int>, y:hl.Ref<Int>):Void;

    public static function set_window_position(w:WindowPtr, newX:Int, newY:Int):Void;

    public static function set_window_decoration(w:WindowPtr, state:Bool):Void;

    public static function set_window_topmost(w:WindowPtr, state:Bool):Void;

    public static function add_destroy_signal(w:WindowPtr):Void;

    public static function events_pending(w:WindowPtr):Bool;

    public static function run_main_iteration(state:Bool):Void;

    public static function is_open():Bool;

    /// END OF WINDOWUTILS.H EXTERNS
}