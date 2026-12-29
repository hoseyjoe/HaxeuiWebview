package webview.host;

#if (hl && !heaps_android)
/** What `webview.hdll` can do on Windows besides web pages. */
class NativeHostWindows {
    /**
     * Colours this process's window title bars (no webview needed): caption and text as 0xRRGGBB,
     * -1 for the system's own; `dark` picks the dark system frame. Colours need Windows 11.
     * Returns how many windows were coloured, 0 while none is shown yet.
     */
    public static function setTitleBar(caption:Int, text:Int, dark:Bool):Int {
        return HostExterns.host_set_title_bar(caption, text, dark);
    }
}

@:hlNative("webview")
private extern class HostExterns {
    public static function host_set_title_bar(caption:Int, text:Int, dark:Bool):Int;
}
#end
