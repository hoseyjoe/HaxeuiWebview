import haxe.ui.components.WebView;
import haxe.ui.constants.WebViewState;
import haxe.ui.core.Component;

#if (hlc && !haxeui_webview)
    #error "HaxeWebview on HashLink/C needs -D haxeui_webview, or HaxeUI leaves its web view out"
#end

/**
 * HaxeUI 3's own web view (`haxe.ui.components.WebView`, tag `<webview>`) under the names this component has always had,
 * for the apps written for it. What it can do, and on which backends, is described there. A new app can use `<webview>`
 * itself.
 *
 * Where it differs from `WebView`:
 *
 * - `devTools` and `denyPermissions` are on unless turned off.
 * - `notifyHost` is on unless turned off: pages then have `window.notifyHost(text)`, and what they send is traced until
 *   `registerJsNotification` or `onMessage` takes it.
 * - `onNavigationStarting` is also asked about the `url` the app sets, when it is told to load. The answer false means
 *   that nothing is loaded, and `onNavigationCompleted` hears that it failed.
 */
class HaxeWebview extends WebView {
    /**
     * Components inside the normal view tree that should also draw over webviews (e.g. a floating panel): `WebView.overlays`.
     */
    public static var overlays(get, set):Array<Component>;
    private static function get_overlays():Array<Component> return WebView.overlays;
    private static function set_overlays(value:Array<Component>):Array<Component> return WebView.overlays = value;

    /** Whether pages get the `notifyHost(message)` function. Set it before the component is shown. */
    public var notifyHost:Bool = true;

    /** For tests: the guard reports failure whatever WebView2 says. */
    public var forceGuardFailure:Bool = false;

    /**
     * There will be no page: WebView2 did not start in 20 attempts, what the app asked for to keep the page in check
     * could not be set up, or this backend has no web view. Nothing was loaded, and the host should drop the component.
     * `failure` says why.
     */
    public var guardFailed(get, never):Bool;
    private function get_guardFailed():Bool return state == Failed || state == Unsupported;

    public function new() {
        super();
        devTools = true;
        denyPermissions = true;
    }

    /**
     * Gets a JavaScript value from the page as text. The answer comes later, and always: null when there is no page, or
     * the script fails. In a browser only a page given as `html`, with scripts allowed, can answer.
     *
     *     haxewebview.getPageObject("document.title", (value:String) -> trace("Title: " + value));
     */
    public function getPageObject(jsExpression:String, callback:(value:String)->Void):Void {
        // The page decides what it is
        evaluate(jsExpression, value -> callback(value == null ? null : Std.string(value)));
    }

    /**
     * Takes what pages send by `window.notifyHost(text)`, in place of whoever took it before. The page has that function
     * only when `notifyHost` was on as the component was shown.
     */
    public function registerJsNotification(handler:(msg:String)->Void):Void {
        onMessage = handler;
    }

    /** Gives keyboard focus to the page, as a click in it would. */
    public function focusWebView():Bool {
        return focusPage();
    }

    /** The same as `hidden = true`. */
    public function hideWebView():Void {
        hidden = true;
    }

    /** The same as `hidden = false`. */
    public function showWebView():Void {
        hidden = false;
    }

    // WebView reads what the app set here, on the tick after the component is in a window
    private override function start():Void {
        if (notifyHost && onMessage == null) onMessage = message -> trace("Message from JS: " + message);
        super.start();
    }

    private override function onStarted():Void {
        if (forceGuardFailure) onFailed("the guard was told to fail", false);
        else super.onStarted();
    }

    // WebView asks only where the page itself wants to go
    private override function loadNow():Void {
        var address = url;
        if (address != null && onNavigationStarting != null) {
            var may = false;
            callOut(() -> may = onNavigationStarting(address, false, false));
            // The app may have done anything meanwhile: what it set then loads by itself, on the next tick
            if (state != Ready || url != address) return;
            if (!may) {
                if (onNavigationCompleted != null) callOut(() -> onNavigationCompleted(address, false));
                return;
            }
        }
        super.loadNow();
    }
}
