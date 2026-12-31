/**
 * The app's own windows and what shows in them, on macOS (test/look_mac.m): there the checks ask the app itself what
 * test/window.ps1 tells them on Windows.
 */
class Look {
    public static final here = Sys.systemName() == "Mac";

    /** `{windows, pixels}` as window.ps1 answers; `points` is "x,y;x,y..." and `file` a PNG to write, or "". */
    public static function at(points:String, file:String):Dynamic
        return haxe.Json.parse(@:privateAccess String.fromUTF8(look_at(@:privateAccess points.toUtf8(), @:privateAccess file.toUtf8())));

    /** Whether `window` is one of this app's own. */
    public static function owns(window:haxe.ui.backend.heaps.WebViewNative.WebViewHandle):Bool
        return look_owns(window);

    @:hlNative("?look", "at") static function look_at(points:hl.Bytes, file:hl.Bytes):hl.Bytes
        return null;

    @:hlNative("?look", "owns") static function look_owns(window:haxe.ui.backend.heaps.WebViewNative.WebViewHandle):Bool
        return false;
}
