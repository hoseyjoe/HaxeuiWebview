package webview.host;

#if (cpp || hl)
#if hl
import webview.WebView_hashlink;
#else
import webview.WebView;
import webview.WebView.WindowPtr;
#end

// A rectangle in stage pixels, relative to the webview's top-left corner
typedef ClipRect = {x:Int, y:Int, w:Int, h:Int}

// The per-OS glue that puts a webview/webview instance *inside* the NME window.
// webview/webview already picks the right engine (WebView2 / WKWebView / WebKitGTK),
// this only deals with parenting, positioning and visibility of the native view.
interface INativeHost
{
    /**
     * Native parent handed to `new WebView(debug, parent)`.
     * HWND on Windows, NSWindow on macOS, null on Linux (webview owns a GtkWindow there).
     */
    function findParentWindow():WindowPtr;

    /**
     * Called once, right after the WebView has been created.
     * Returns false if the webview could not be embedded.
     */
    function attach(webview:WebView):Bool;

    /**
     * Positions the webview in NME window coordinates (stage pixels, top-left origin).
     */
    function setRect(x:Int, y:Int, w:Int, h:Int):Void;

    function setVisible(visible:Bool):Void;

    /**
     * Native views always draw above NME's GL surface, so HaxeUI popups can't be
     * z-ordered over them. Instead we cut these holes out of the webview so the GL
     * content (and its mouse input) shows through. An empty array removes all holes.
     */
    function setClipHoles(holes:Array<ClipRect>):Void;

    #if hl
    /**
     * Grabs what the webview currently shows as w*h top-down BGRA pixels, or null.
     * Taken before cutting holes so HaxeUI can draw the webview under its popups.
     */
    function capture(w:Int, h:Int):Null<haxe.io.Bytes>;

    /**
     * Gives keyboard focus back to the host window if the webview has it. A click in the
     * webview hands its native view the OS focus, and a click on the host window afterwards
     * does not take it back, so keys typed into HaxeUI fields would go to the page instead.
     * True when focus moved.
     */
    function reclaimFocus():Bool;

    /** Gives keyboard focus to the webview, as a click in it would. True when it was set. */
    function focus():Bool;
    #end
}
#end
