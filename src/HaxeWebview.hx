

#if hl
    import webview.WebView_hashlink;
    import webview.host.INativeHost;
    import webview.host.INativeHost.ClipRect;
    import webview.host.NativeHost;
#end
#if js
    import haxe.ui.containers.dialogs.MessageBox;
    import js.html.IFrameElement;
    import js.Browser;
    import haxe.ui.backend.html5.HtmlUtils;
#end
import haxe.ui.containers.Box;
import haxe.ui.core.Component;
import haxe.ui.popups.PopupLayer;

class HaxeWebview extends Box {
    #if hl
        /**
         * Components inside the normal view tree that should also draw over webviews
         * (e.g. a floating panel). Popups (menus, dropdowns, dialogs, tooltips) and
         * notifications are picked up by themselves: HaxeUI puts them in roots of their own.
         */
        public static var overlays:Array<Component> = [];

        private var webview:WebView;
        // Per-OS glue (Win32 / Cocoa / GTK) for parenting and positioning the native view
        private var host:INativeHost;
        private var lastClipKey:String = "";
        // False after hideWebView: moving the native view would show it again (on Windows,
        // SetWindowPos with SWP_SHOWWINDOW), so its rect is only applied once it is shown
        private var webViewShown:Bool = true;
        // Whether the component is on show: in a window, and neither it nor what it is in is hidden.
        // The native view goes with it.
        private var onShow:Bool = true;
        private var frameEvent:haxe.MainLoop.MainEvent;
        private var lastRectKey:String = "";
        // Still of the webview, drawn under HaxeUI while holes are cut so popups look like they sit on top of it
        private var snapshot:h2d.Bitmap;
        // Kept so the same closure can be removed again
        private var windowEvent:hxd.Event->Void;
    #end
    
    @:isVar public var url(get, set):String;

    /**
     * HTML shown directly, instead of a page loaded from `url`. Setting `html` replaces
     * whatever `url` was showing and the other way round; the last one set wins. Either may
     * be set before the native webview exists.
     */
    @:isVar public var html(get, set):String;

    /**
     * html5 only: the iframe's `sandbox` attribute (e.g. "allow-popups"). Without it a
     * `srcdoc` frame shares the page's origin. Ignored on the native targets.
     */
    @:isVar public var sandbox(get, set):String;

    // devTools, denyPermissions, userDataFolder, the navigation guard callbacks, notifyHost
    // and initScript are read when the native webview is created, so set them before the
    // component is shown. They do nothing on html5.

    /** Whether the page gets developer tools (right-click, Inspect). */
    public var devTools:Bool = true;

    /** Whether every permission request a page makes (clipboard read, camera, location, ...)
        is denied. On Windows with HashLink; webview.h's own handler allows clipboard reads. */
    public var denyPermissions:Bool = true;

    /** HashLink on Windows: the WebView2 profile folder (cookies, saved grants, cache) to use
        instead of the default one, which every HashLink app shares (%APPDATA%\hl.exe). Set in
        WEBVIEW2_USER_DATA_FOLDER only while the native webview is made, then put back, so
        processes this one starts later do not inherit it. If it cannot be set, no webview is
        made and `guardFailed` is true. */
    public var userDataFolder:String = null;

    /**
     * Navigation guard, on Windows with HashLink. When any of the four is set, the webview
     * reports what a page does by itself, and none of it happens unless allowed here. Set
     * them before the webview exists (the first page is guarded as well).
     *
     * - `onNavigationStarting(uri, isRedirect, userInitiated)`: before every navigation,
     *   including the ones started from `url`; false cancels it. Unset, everything goes.
     * - `onNavigationCompleted(uri, ok)`: a navigation finished (`ok` false: it failed or
     *   was cancelled).
     * - `onNewWindow(uri, userInitiated)`: the page asked for a window. None is ever made.
     * - `onDownload(uri, fileName)`: the page started a download. None ever does.
     */
    public var onNavigationStarting:(uri:String, isRedirect:Bool, userInitiated:Bool)->Bool = null;
    public var onNavigationCompleted:(uri:String, ok:Bool)->Void = null;
    public var onNewWindow:(uri:String, userInitiated:Bool)->Void = null;
    public var onDownload:(uri:String, fileName:String)->Void = null;

    /** What the host asked for to keep the page in check could not be set up: the navigation
        guard could not be fully installed (WebView2 too old, or `forceGuardFailure`), the page's
        permissions could not be denied (`denyPermissions`), or `userDataFolder` could not be
        set. The webview then loads nothing, not even `url`: it is of no use, and the host
        should drop it. Known once the first attempt to make the native webview has run. */
    public var guardFailed(default, null):Bool = false;

    /** For tests: the guard reports failure whatever WebView2 says. */
    public var forceGuardFailure:Bool = false;

    /** Whether pages get the `notifyHost(message)` function. */
    public var notifyHost:Bool = true;

    /** JavaScript run at the start of every page this webview shows. */
    public var initScript:String = null;

    /**
     * When set, a click on a link is handed here with the link's address instead of being
     * followed, so the page never navigates away (e.g. to open it in the default browser).
     */
    public var onLinkClicked:String->Void = null;

    // Capture phase, so the page cannot stop it; covers middle-click (auxclick) too.
    // Every kind of link: <a>, image-map <area>, and SVG <a> (whose href is an object, or xlink:href).
    static inline var LINK_HOOK = "(function(){window.__haxeLinkHook=true;function h(e){var t=e.target;"
        + "var a=t&&t.closest?t.closest('a,area'):null;if(!a)return;var u=a.href;"
        + "if(u&&typeof u==='object')u=u.baseVal;if(!u)u=a.getAttribute('href')||a.getAttribute('xlink:href');"
        + "if(!u)return;e.preventDefault();e.stopPropagation();"
        + "if(window.__haxeOpenLink)window.__haxeOpenLink(String(u));}"
        + "document.addEventListener('click',h,true);document.addEventListener('auxclick',h,true);})();";

    #if js
        private var _iframe:IFrameElement = null;   
    #end
    public function new() {
        super();
        #if hl
            host = NativeHost.create();
            // The webview itself is made in onComponentReady
        #else
            _iframe = Browser.document.createIFrameElement();
            _iframe.frameBorder = "none";
            _iframe.style.display = "block";
        #end
    }
    #if js
        public function getPageObject(exp:String, callback:(value:String)->Void):Void{
            var msg = new MessageBox();
            msg.title = "Alert";
            msg.message = 'Not available in HaxeWebview.  Uncaught DOMException: Permission denied to access property "document"';
            msg.open(this);
        }
    #elseif hl
        /**
        * Gets a JavaScript object/property from the page as a string.
        * 
        * Since eval() is asynchronous, this uses bind() to receive the value back.
        * The JS expression should return a JSON-serializable value (string, number, bool, etc.).
        * 
        * Example:
        * 
        * ```haxe
        * haxewebview.getPageObject("document.title", (value:String) -> {
        *     trace("Title: " + value);
        * });
        * 
        * haxewebview.getPageObject("document.body.innerHTML", (html:String) -> {
        *     trace("Body HTML: " + html);
        * });
        * 
        * haxewebview.getPageObject("document.documentElement.outerHTML", (html:String) -> {
        *     trace("Full DOM: " + html);
        * });
        * ```
        * 
        * @param jsExpression A JavaScript expression to evaluate (e.g., "document.title", "document.body.innerHTML")
        * @param callback Called with the stringified result from the JS expression
        */
        public function getPageObject(jsExpression:String, callback:(value:String)->Void):Void
        {
            if (webview == null || webview.handle == null)
                return;

            var tempName = "__getPageObject_" + Std.random(999999);
            
            webview.bind(tempName, (seq, req, _) -> {
                // req is a JSON array with the value as first element
                var value:Dynamic = haxe.Json.parse(req)[0];
                webview.resolve(seq, 0, '""');
                webview.unbind(tempName);
                // The page decides what it is
                callback(value == null ? null : Std.string(value));
            }, null);

            // Call the temporary binding via bracket access to avoid any identifier edge cases
            webview.eval('window["' + tempName + '"](' + jsExpression + ');');
        }

        /**
        * Registers a JavaScript notification function that the page can call to send messages to the host.
        * 
        * Example:
        * 
        * ```haxe
        * haxewebview.registerJsNotification("notifyHost", (msg:String) -> {
        *     trace("Received message from JS: " + msg);
        * });
        * Send a message to Haxe; returns a Promise
        *  window.notifyHost("hello from JS").then(() => console.log("delivered"));
        * ```
        * 
        * @param name The name of the JavaScript function to register (default: "notifyHost")
        * @param handler Called when the JS function is invoked, with the message string
        */
        // Call this after webview is created
        public function registerJsNotification(name:String = "notifyHost", handler:(msg:String)->Void):Void {
            if (webview == null || webview.handle == null) return;
            webview.bind(name, (seq, req, _) -> {
                // req is JSON array of args; take first element as message
                var msg = haxe.Json.parse(req)[0];
                handler(Std.string(msg));
                webview.resolve(seq, 0, '""'); // resolve JS promise
            }, null);
        }
    #end
    private function get_url():String {
        #if js
        return _iframe.src;
        #else
        return url;
        #end
    }
    private function set_url(value:String):String {
        #if js
            if (value != null) {
                // srcdoc wins over src, so it has to go before a URL can show
                _iframe.removeAttribute("srcdoc");
                _iframe.src = value;
            }
        #else
            if (webview != null && value != null && !guardFailed) {
                try webview.navigate(value) catch (e:Dynamic) {};
            }
        #end
        if (value != null) @:bypassAccessor html = null;
        url=value;
        return url;
    }

    private function get_html():String {
        return html;
    }
    private function set_html(value:String):String {
        #if js
            if (value != null) _iframe.srcdoc = value;
        #else
            if (webview != null && value != null && !guardFailed) {
                try webview.setHTML(value) catch (e:Dynamic) {};
            }
        #end
        if (value != null) @:bypassAccessor url = null;
        html = value;
        return html;
    }

    private function get_sandbox():String {
        return sandbox;
    }
    private function set_sandbox(value:String):String {
        #if js
            if (value == null) _iframe.removeAttribute("sandbox") else _iframe.setAttribute("sandbox", value);
            // The attribute only applies to documents loaded after it is set
            if (html != null) _iframe.srcdoc = html;
        #end
        sandbox = value;
        return sandbox;
    }

    #if hl
        // The native view is placed in window pixels, and a component is laid out in units that the
        // window draws `scale` times larger.
        private function pixelRect(c:Component):{x:Int, y:Int, w:Int, h:Int, right:Int, bottom:Int} {
            var window = applicationWindow.instance;
            var scale = window == null ? 1 : window.scale;
            var at = c.localToGlobalPosition(0, 0);
            return {
                x: Math.floor(at.x * scale), y: Math.floor(at.y * scale),
                w: Math.ceil(c.actualWidth * scale), h: Math.ceil(c.actualHeight * scale),
                // The last pixels it is drawn on: a place between two pixels adds one
                right: Math.ceil((at.x + c.actualWidth) * scale), bottom: Math.ceil((at.y + c.actualHeight) * scale)
            };
        }

        private override function onComponentReady():Void {
            super.onComponentReady();
            if (host == null || webview != null) return;
            startWebView(0);
        }

        /** Tries after a WebView2 that did not start; it heals once the cause has passed. */
        // A killed run's browser process was seen to hold on for about 6 seconds
        static inline var START_ATTEMPTS = 20;
        static inline var START_RETRY_MS = 1000;
        private var startTimer:haxe.Timer;
        static inline var USER_DATA_FOLDER = "WEBVIEW2_USER_DATA_FOLDER";

        /**
         * WebView2 can fail to start for a while, e.g. just after this app closed, while the
         * previous run's browser process still holds the shared data folder. The page shows
         * once a later attempt succeeds; what html / url were set meanwhile is kept.
         */
        private function startWebView(attempt:Int):Void {
            startTimer = null;
            // Taken out of its window since the last attempt: it waits until it is in one again
            if (applicationWindow.instance == null) {
                startTimer = haxe.Timer.delay(() -> startWebView(attempt), START_RETRY_MS);
                return;
            }
            createEmbeddedWebView();
            if (webview == null) {
                if (guardFailed) return; // the profile folder could not be set: no later attempt heals that
                if (attempt + 1 < START_ATTEMPTS) startTimer = haxe.Timer.delay(() -> startWebView(attempt + 1), START_RETRY_MS);
                else trace("HaxeWebview: WebView2 did not start after " + START_ATTEMPTS + " attempts");
                return;
            }
            // Heaps ticks MainLoop once per frame
            frameEvent = haxe.MainLoop.add(() -> onFrame(null));
            // A press reaching the Heaps window is outside the webview (or in a hole cut for a
            // popup): take keyboard focus back from it, or the field just clicked gets no keys
            windowEvent = function(e:hxd.Event) if (e.kind == EPush && host != null) host.reclaimFocus();
            hxd.Window.getInstance().addEventTarget(windowEvent);
        }

        public override function destroyComponent():Void {
            if (startTimer != null) startTimer.stop();
            startTimer = null;
            if (frameEvent != null) frameEvent.stop();
            frameEvent = null;
            if (windowEvent != null) hxd.Window.getInstance().removeEventTarget(windowEvent);
            windowEvent = null;
            dropSnapshot();
            if (webview != null) webview.destroy();
            webview = null;
            super.destroyComponent();
        }

        private function createEmbeddedWebView():Void {
            var parent = host.findParentWindow();
            // No window of this app's yet. Without a parent, webview.h would open a window of its own.
            if (parent == null) return;
            // WebView2 reads the folder when the webview makes its environment, inside new WebView
            var previousFolder:String = null;
            if (userDataFolder != null) {
                previousFolder = Sys.getEnv(USER_DATA_FOLDER);
                try Sys.putEnv(USER_DATA_FOLDER, userDataFolder) catch (e:Dynamic) {
                    // The default profile is not what was asked for: no webview at all
                    trace("HaxeWebview: could not set the WebView2 profile folder");
                    guardFailed = true;
                    return;
                }
            }
            webview = new WebView(devTools, parent);
            if (userDataFolder != null) try Sys.putEnv(USER_DATA_FOLDER, previousFolder) catch (e:Dynamic) {}
            if (webview.handle == null) {
                webview = null;
                return;
            }
            if (!host.attach(webview)) trace("HaxeWebview: failed to embed webview into the host window");
            // After webview.h's own handler, which allows clipboard reads, and before the first page
            if (denyPermissions && !webview.denyPermissions()) {
                // A page that may be granted what it asks for is not loaded at all
                trace("HaxeWebview: could not deny page permissions");
                guardFailed = true;
                return;
            }
            // Before the first page, so it is guarded as well. The callbacks are looked up when an
            // event comes, so one set later takes effect.
            if (onNavigationStarting != null || onNavigationCompleted != null || onNewWindow != null || onDownload != null) {
                var guarded = webview.guard(
                    (uri, redirect, user) -> onNavigationStarting == null ? true : onNavigationStarting(uri, redirect, user),
                    (uri, ok) -> if (onNavigationCompleted != null) onNavigationCompleted(uri, ok),
                    (uri, user) -> if (onNewWindow != null) onNewWindow(uri, user),
                    (uri, name) -> if (onDownload != null) onDownload(uri, name));
                if (!guarded || forceGuardFailure) {
                    // A page that cannot be held to its guard is not loaded at all
                    trace("HaxeWebview: could not guard navigation");
                    guardFailed = true;
                    return;
                }
            }
            // Before the first page, so they apply to it as well
            if (onLinkClicked != null) {
                webview.bind("__haxeOpenLink", (seq, req, _) -> {
                    var address = haxe.Json.parse(req)[0];
                    if (onLinkClicked != null && address != null) onLinkClicked(Std.string(address));
                    webview.resolve(seq, 0, '""');
                }, null);
                webview.init(LINK_HOOK);
            }
            if (initScript != null) webview.init(initScript);
            // Show whichever of html / url was set before the webview existed
            if (html != null) {
                try webview.setHTML(html) catch (e:Dynamic) {};
            } else if (url != null) {
                try webview.navigate(url) catch (e:Dynamic) {};
            }
            // Register JS notification handler after webview is created
            if (notifyHost) registerJsNotification("notifyHost", (msg:String) -> {
                trace("Message from JS: " + msg);
                // Handle the notification here or dispatch a HaxeUI event
                // e.g., dispatch(new haxe.ui.events.UIEvent("webviewMessage", msg));
            });

            // Hidden before it existed: it stays hidden, and is placed when shown
            onShow = isShown();
            if (!webViewShown || !onShow) host.setVisible(false);
            placeWebView();
        }

        /**
         * Gives keyboard focus to the embedded native webview, as a click in it would.
         */
        public function focusWebView():Bool {
            return host != null && webview != null && host.focus();
        }

        public function setWebViewRect(x:Int, y:Int, w:Int, h:Int):Void {
            if (webview == null || !webViewShown || !onShow) return;
            host.setRect(x, y, w, h);
        }

        /**
         * Hide the embedded native webview so HaxeUI dialogs render on top.
         */
        public function hideWebView():Void {
            webViewShown = false;
            if (webview == null) return;
            host.setVisible(false);
        }

        /**
         * Show the embedded native webview again after dialogs close.
         */
        public function showWebView():Void {
            if (webViewShown) return;
            webViewShown = true;
            if (webview == null || !onShow) return;
            host.setVisible(true);
            // Wherever the component moved to while hidden
            placeWebView();
        }

        private function placeWebView():Void {
            var r = pixelRect(this);
            setWebViewRect(r.x, r.y, r.w, r.h);
        }

        private function onFrame(_):Void {
            if (webview == null) return;
            // Heaps' message pump dispatches WebView2's messages. HxWebView's process() isn't for here: it
            // uses a blocking GetMessage that would stall the frame loop until input.

            if (isShown() != onShow) {
                onShow = !onShow;
                if (webViewShown) {
                    host.setVisible(onShow);
                    placeWebView();
                }
            }
            if (!onShow) return;

            // Parents can move us without relayouting this component, so track the rect every frame
            var r = pixelRect(this);
            var rectKey = '${r.x},${r.y},${r.w},${r.h}';
            if (rectKey != lastRectKey && r.w > 0 && r.h > 0) {
                lastRectKey = rectKey;
                setWebViewRect(r.x, r.y, r.w, r.h);
            }
            // In layout units, which a change of scale changes while the pixels stay: the snapshot sits
            // inside this (scaled) component
            if (snapshot != null && (snapshot.width != actualWidth || snapshot.height != actualHeight)) {
                snapshot.width = actualWidth;
                snapshot.height = actualHeight;
            }
            updateClipHoles();
        }

        /**
         * Native webviews always draw above Heaps' surface, so rather than z-ordering we
         * cut holes in the webview wherever a HaxeUI popup/overlay covers it.
         */
        private function updateClipHoles():Void {
            var window = applicationWindow.instance;
            if (window == null) return;
            // All in window pixels, like the native view's region
            var own = pixelRect(this);
            var holes:Array<ClipRect> = [];
            // The dimming under a modal popup, as big as the window
            var modalHoles:Array<ClipRect> = [];

            // The window's roots, lowest first: a webview in a dialog is over the ones below it
            var roots = @:privateAccess window.rootComponents;
            for (i in roots.indexOf(rootComponent)...roots.length) {
                var root = roots[i];
                var layer = Std.downcast(root, PopupLayer);
                if (layer == null) {
                    if (root != rootComponent) addClipHole(holes, root, own);
                    continue;
                }
                // The layer covers the window; what is drawn is the popups in it. This webview can be
                // in one of them, and then only those opened over that one are over it.
                var popups = layer.openPopups;
                var first = popups.indexOf(popupOf(layer)) + 1;
                for (i in first...popups.length) addClipHole(holes, popups[i], own);
                if (popups.indexOf(layer.modalPopup) >= first && layer.veil != null) addClipHole(modalHoles, layer.veil, own);
            }
            for (c in overlays) if (c.applicationWindow.instance == window) addClipHole(holes, c, own);

            // Snapshot before the first hole is cut, while the webview is still fully on screen
            if (holes.length > 0 || modalHoles.length > 0) {
                if (snapshot == null) takeSnapshot(own.w, own.h);
            } else {
                dropSnapshot();
            }
            // With a snapshot underneath, modal dimming can cover the webview too;
            // without one, keep the live webview visible (undimmed) behind them
            if (snapshot != null) holes = holes.concat(modalHoles);

            // Only touch the native region when something actually changed
            var key = '${own.w},${own.h}';
            for (r in holes) key += '|${r.x},${r.y},${r.w},${r.h}';
            if (key == lastClipKey) return;
            lastClipKey = key;
            host.setClipHoles(holes);
        }

        /** The popup of `layer` that this webview is in, or null. */
        private function popupOf(layer:PopupLayer):Component {
            var c:Component = this;
            while (c != null && c.parentComponent != layer) c = c.parentComponent;
            return c;
        }

        private function takeSnapshot(w:Int, h:Int):Void {
            var bytes = host.capture(w, h);
            if (bytes == null) return;
            // Captured in window pixels, shown in layout units inside this (scaled) component
            var pixels = new hxd.Pixels(w, h, bytes, hxd.PixelFormat.BGRA);
            snapshot = new h2d.Bitmap(h2d.Tile.fromTexture(h3d.mat.Texture.fromPixels(pixels)));
            snapshot.width = actualWidth;
            snapshot.height = actualHeight;
            // Above our style background, below any child components
            addNativeChild(snapshot);
        }

        private function dropSnapshot():Void {
            if (snapshot == null) return;
            removeNativeChild(snapshot);
            snapshot.tile.dispose();
            snapshot = null;
        }

        private function addClipHole(holes:Array<ClipRect>, c:Component, own:{x:Int, y:Int, w:Int, h:Int}):Void {
            if (!c.isShown()) return;
            // Intersect with this webview, in webview-local coordinates
            var r = pixelRect(c);
            var x1 = Std.int(Math.max(r.x - own.x, 0));
            var y1 = Std.int(Math.max(r.y - own.y, 0));
            var x2 = Std.int(Math.min(r.right - own.x, own.w));
            var y2 = Std.int(Math.min(r.bottom - own.y, own.h));
            if (x2 <= x1 || y2 <= y1) return;
            holes.push({x: x1, y: y1, w: x2 - x1, h: y2 - y1});
        }
    #elseif js
        // A component has its element from here on
        private override function onComponentCreated():Void {
            super.onComponentCreated();
            element.appendChild(_iframe);
        }

        private override function onComponentLayoutChanged():Void {
            super.onComponentLayoutChanged();
            if (actualWidth > 0 && actualHeight > 0) {
                _iframe.width = HtmlUtils.px(actualWidth);
                _iframe.height = HtmlUtils.px(actualHeight);
            }
        }
    #end
}
