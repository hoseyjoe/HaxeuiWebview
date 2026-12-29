

import haxe.ui.containers.dialogs.Dialog.DialogEvent;
import haxe.ui.containers.dialogs.Dialog.DialogButton;
import haxe.ui.containers.dialogs.MessageBox;
#if (openfl || nme)     
    import openfl.display.Sprite;
    import openfl.Lib;
    import openfl.events.Event;

    import webview.WebView;
    import webview.WebView.WebViewSizeHint;
    import webview.WebView.WebViewNativeHandleKind;
    import webview.host.INativeHost;
    import webview.host.INativeHost.ClipRect;
    import webview.host.NativeHost;
    import cpp.Pointer;
    import cpp.Void as CVoid;
#end
#if hl
    import webview.WebView_hashlink;
    import webview.host.INativeHost;
    import webview.host.INativeHost.ClipRect;
    import webview.host.NativeHost;
#end
#if js
    import js.html.IFrameElement;
    import js.Browser;
    import haxe.ui.backend.html5.HtmlUtils;
#end
import haxe.ui.events.Events;
import haxe.ui.containers.Box;
import haxe.ui.core.Component;
import haxe.ui.core.Screen;
import haxe.ui.Toolkit;

class HaxeWebview extends Box {
    #if (cpp || hl)
        /**
         * Components inside the normal view tree that should also draw over webviews
         * (e.g. a floating panel). Popups (menus, dropdowns, dialogs, tooltips) are
         * picked up automatically since HaxeUI puts them on their own Screen root.
         */
        public static var overlays:Array<Component> = [];

        private var webview:WebView;
        // Per-OS glue (Win32 / Cocoa / GTK) for parenting and positioning the native view
        private var host:INativeHost;
        private var lastClipKey:String = "";
        // False after hideWebView: moving the native view would show it again (on Windows,
        // SetWindowPos with SWP_SHOWWINDOW), so its rect is only applied once it is shown
        private var webViewShown:Bool = true;
    #end
    #if hl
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
        #if (cpp || hl)
            host = NativeHost.create();
            // HL/Heaps has no stage events; the webview is created in onReady instead
            #if cpp addEventListener(Event.ADDED_TO_STAGE, onAddedToStage); #end
        #else
            _iframe = Browser.document.createIFrameElement();
            _iframe.frameBorder = "none";
            this.element.append(_iframe);
        #end
        
    }
    #if js
        public function getPageObject(exp:String, callback:(value:String)->Void):Void{
            var msg = new MessageBox();
            msg.title = "Alert";
            msg.text = 'Not available in HaxeWebview.  Uncaught DOMException: Permission denied to access property "document"';
            msg.buttons = DialogButton.OK; // Single OK button
            msg.onDialogClosed = function(event:DialogEvent) {
                if (event.button == DialogButton.OK) {
                    trace("User pressed OK");
                }               
            };
            msg.showDialog();
        }
    #elseif (cpp || hl)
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
            if (webview.handle == null)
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

    #if (cpp || hl)
        private override function validateComponentLayout():Bool {
            var b = super.validateComponentLayout();
            if (width > 0 && height > 0) {
                setWebViewRect(Math.floor(screenLeft), Math.floor(screenTop), pixelWidth(this), pixelHeight(this));
            }
            return b;
        }

        // The native view is placed in window pixels. screenLeft / screenTop already are (haxeui-core
        // multiplies by Toolkit.scale), but width / height are layout units and must be scaled here.
        private static inline function pixelWidth(c:Component):Int {
            return Math.ceil(c.width * Toolkit.scaleX);
        }

        private static inline function pixelHeight(c:Component):Int {
            return Math.ceil(c.height * Toolkit.scaleY);
        }

        #if hl
        private override function onReady():Void {
            super.onReady();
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
            createEmbeddedWebView();
            if (webview == null) {
                if (guardFailed) return; // the profile folder could not be set: no later attempt heals that
                if (attempt + 1 < START_ATTEMPTS) startTimer = haxe.Timer.delay(() -> startWebView(attempt + 1), START_RETRY_MS);
                else trace("HaxeWebview: WebView2 did not start after " + START_ATTEMPTS + " attempts");
                return;
            }
            // Heaps ticks MainLoop once per frame (there's no ENTER_FRAME / stage RESIZE)
            frameEvent = haxe.MainLoop.add(() -> onFrame(null));
            // A press reaching the Heaps window is outside the webview (or in a hole cut for a
            // popup): take keyboard focus back from it, or the field just clicked gets no keys
            windowEvent = function(e:hxd.Event) if (e.kind == EPush && host != null) host.reclaimFocus();
            hxd.Window.getInstance().addEventTarget(windowEvent);
        }

        private override function onDestroy():Void {
            super.onDestroy();
            if (startTimer != null) startTimer.stop();
            startTimer = null;
            if (frameEvent != null) frameEvent.stop();
            frameEvent = null;
            if (windowEvent != null) hxd.Window.getInstance().removeEventTarget(windowEvent);
            windowEvent = null;
            dropSnapshot();
            if (webview != null) webview.destroy();
            webview = null;
        }
        #else
        private override function onAddedToStage(e:Event):Void {
            removeEventListener(Event.ADDED_TO_STAGE, onAddedToStage);
            if (host == null) return;
            createEmbeddedWebView();
            stage.addEventListener(Event.RESIZE, onResize);
            stage.addEventListener(Event.ENTER_FRAME, onFrame);
        }
        #end

        private function createEmbeddedWebView():Void {
            #if (cpp || hl)
            var parent = host.findParentWindow();
            #if hl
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
            #end
            webview = new WebView(devTools, parent);
            #if hl
            if (userDataFolder != null) try Sys.putEnv(USER_DATA_FOLDER, previousFolder) catch (e:Dynamic) {}
            #end
            if (webview.handle == null) {
                webview = null;
                return;
            }
            if (!host.attach(webview)) trace("HaxeWebview: failed to embed webview into the host window");
            #if hl
            // After webview.h's own handler, which allows clipboard reads, and before the first page
            if (denyPermissions && !webview.denyPermissions()) {
                // A page that may be granted what it asks for is not loaded at all
                trace("HaxeWebview: could not deny page permissions");
                guardFailed = true;
                return;
            }
            #end
            // Before the first page, so it is guarded as well. The callbacks are looked up when an
            // event comes, so one set later takes effect.
            #if hl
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
            #end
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
            if (!webViewShown) host.setVisible(false);
            // Initial position (absolute in window pixels)
            setWebViewRect(Math.floor(screenLeft), Math.floor(screenTop), pixelWidth(this), pixelHeight(this));
            #end
        }

        /**
         * Gives keyboard focus to the embedded native webview, as a click in it would.
         */
        public function focusWebView():Bool {
            #if hl
            return host != null && webview != null && host.focus();
            #else
            return false;
            #end
        }

        public function setWebViewRect(x:Int, y:Int, w:Int, h:Int):Void {
            #if (cpp || hl)
            if (webview == null || !webViewShown) return;
            host.setRect(x, y, w, h);
            #end
        }

        /**
         * Hide the embedded native webview so HaxeUI dialogs render on top.
         */
        public function hideWebView():Void {
            #if (cpp || hl)
            webViewShown = false;
            if (webview == null) return;
            host.setVisible(false);
            #end
        }

        /**
         * Show the embedded native webview again after dialogs close.
         */
        public function showWebView():Void {
            #if (cpp || hl)
            if (webViewShown) return;
            webViewShown = true;
            if (webview == null) return;
            host.setVisible(true);
            // Wherever the component moved to while hidden
            setWebViewRect(Math.floor(screenLeft), Math.floor(screenTop), pixelWidth(this), pixelHeight(this));
            #end
        }

        private function onResize(_):Void {
            if (webview == null) return;

            setWebViewRect(Math.floor(screenLeft), Math.floor(screenTop), pixelWidth(this), pixelHeight(this));
        }

        private function onFrame(_):Void {
            if (webview == null) return;
            // Win32: SDL's (or Heaps') message pump already dispatches WebView2's messages, and
            // HxWebView's process() uses a blocking GetMessage that would stall the frame loop until input.
            #if !(windows || hl)
            webview.process(false);
            #end
            #if hl
            // Parents can move us without relayouting this component, so track the rect every frame
            var x = Math.floor(screenLeft), y = Math.floor(screenTop), w = pixelWidth(this), h = pixelHeight(this);
            var rectKey = '$x,$y,$w,$h';
            if (rectKey != lastRectKey && w > 0 && h > 0) {
                lastRectKey = rectKey;
                setWebViewRect(x, y, w, h);
                if (snapshot != null) {
                    // In layout units: the snapshot sits inside this (scaled) component
                    snapshot.width = this.width;
                    snapshot.height = this.height;
                }
            }
            #end
            updateClipHoles();
        }

        /**
         * Native webviews always draw above NME's GL surface, so rather than z-ordering we
         * cut holes in the webview wherever a HaxeUI popup/overlay covers it.
         */
        private function updateClipHoles():Void {
            var left = Math.floor(screenLeft);
            var top = Math.floor(screenTop);
            // All in window pixels, like the native view's region
            var w = pixelWidth(this);
            var h = pixelHeight(this);
            var holes:Array<ClipRect> = [];

            var ownRoot = rootComponent;
            var modals:Array<Component> = [];
            for (c in Screen.instance.rootComponents) {
                if (c == ownRoot) continue;
                if (c.id == "modal-background" || c.id == "sidebar-modal-background") {
                    modals.push(c);
                    continue;
                }
                addClipHole(holes, c, left, top, w, h);
            }
            for (c in overlays) {
                if (Screen.instance.rootComponents.indexOf(c.rootComponent) == -1) continue;
                addClipHole(holes, c, left, top, w, h);
            }

            #if hl
            // Snapshot before the first hole is cut, while the webview is still fully on screen
            var modalHoles:Array<ClipRect> = [];
            for (c in modals) addClipHole(modalHoles, c, left, top, w, h);
            if (holes.length > 0 || modalHoles.length > 0) {
                if (snapshot == null) takeSnapshot(w, h);
            } else {
                dropSnapshot();
            }
            // With a snapshot underneath, modal dimming can cover the webview too;
            // without one, keep the live webview visible (undimmed) behind them
            if (snapshot != null) holes = holes.concat(modalHoles);
            #end

            // Only touch the native region when something actually changed
            var key = '$w,$h';
            for (r in holes) key += '|${r.x},${r.y},${r.w},${r.h}';
            if (key == lastClipKey) return;
            lastClipKey = key;
            host.setClipHoles(holes);
        }

        #if hl
        private function takeSnapshot(w:Int, h:Int):Void {
            var bytes = host.capture(w, h);
            if (bytes == null) return;
            // Captured in window pixels, shown in layout units inside this (scaled) component
            var pixels = new hxd.Pixels(w, h, bytes, hxd.PixelFormat.BGRA);
            snapshot = new h2d.Bitmap(h2d.Tile.fromTexture(h3d.mat.Texture.fromPixels(pixels)));
            snapshot.width = this.width;
            snapshot.height = this.height;
            // Above our style background, below any child components
            @:privateAccess _container.addChild(snapshot);
        }

        private function dropSnapshot():Void {
            if (snapshot == null) return;
            snapshot.remove();
            snapshot.tile.dispose();
            snapshot = null;
        }
        #end

        private function addClipHole(holes:Array<ClipRect>, c:Component, left:Int, top:Int, w:Int, h:Int):Void {
            var p = c;
            while (p != null) {
                if (p.hidden) return;
                p = p.parentComponent;
            }
            if (c.width <= 0 || c.height <= 0) return;

            // Intersect with this webview, in webview-local coordinates
            var x1 = Std.int(Math.max(Math.floor(c.screenLeft) - left, 0));
            var y1 = Std.int(Math.max(Math.floor(c.screenTop) - top, 0));
            var x2 = Std.int(Math.min(Math.ceil(c.screenLeft + c.width * Toolkit.scaleX) - left, w));
            var y2 = Std.int(Math.min(Math.ceil(c.screenTop + c.height * Toolkit.scaleY) - top, h));
            if (x2 <= x1 || y2 <= y1) return;
            holes.push({x: x1, y: y1, w: x2 - x1, h: y2 - y1});
        }
    #elseif js
    
        private override function validateComponentLayout():Bool {
            var b = super.validateComponentLayout();
            
            if (width > 0 && height > 0) {
                _iframe.width = HtmlUtils.px(width);
                _iframe.height = HtmlUtils.px(height);
            }
            
            return b;
        }
    #end
}
