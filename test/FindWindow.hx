/**
 * Says which window the native code would put a web view in, without making one: its address, or "none".
 * With "window" as argument it opens an off-screen window of its own first. test/find-window.mjs reads it.
 * On macOS it says after the address whether the window is its own, which no other program can tell there.
 */
class FindWindow extends hxd.App {
    static function main() {
        if (Sys.args().indexOf("window") < 0) {
            say();
            return;
        }
        drive.heaps.OffScreen.install();
        new FindWindow();
    }

    static function say():Void {
        var window = haxe.ui.backend.heaps.WebViewNative.host_find_parent_window();
        Sys.println("window " + (window == null ? "none" : Std.string((window : Dynamic)) + (!Look.here ? "" : Look.owns(window) ? " own" : " foreign")));
    }

    var frames = 0;

    // Then stays open: the test asks Windows whose window it was, and ends the program
    override function update(dt:Float):Void {
        if (++frames == 10) say();
    }
}
