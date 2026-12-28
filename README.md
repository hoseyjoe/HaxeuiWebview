# HaxeWebview

A web page as a HaxeUI component: WebView2 on Windows (HashLink with Heaps), an iframe in a browser. What it can do is
described in `src/HaxeWebview.hx`.

There are two branches, with the same `native/` and `src/webview/`:

- `main`: HaxeUI 1.7. MDWeb uses it. It also has the NME, OpenFL and hxWidgets builds.
- `haxeui3`: HaxeUI 3, for HashLink and browsers. HaxeuiGmail uses it.

## Building

`native\build.bat` makes `build\heaps\webview.hdll` (needs Visual Studio's C++ tools and the HxWebView haxelib). A program
that uses the component needs that file beside it. `heaps-hl.hxml` and `html5.hxml` build the demo in `src/Main.hx`.

An app adds `src` to its class path **before** its own, because the demo's `Main` and `MainView` are in there too and
Haxe takes the last one it finds.

## Popups over a page

The native view is a window of its own, over everything HaxeUI draws. Where a popup covers it, a hole is cut in it, and
a still picture of the page is drawn under the popup. A panel in the app's own layout that should show over a page goes
in `HaxeWebview.overlays`.

## Checks

    haxe find-window.hxml
    node test/find-window.mjs
    haxe check.hxml
    node test/check.mjs

They need Node, PowerShell 7 and the heaps-drive haxelib. `check.mjs` runs small apps with their windows off-screen and
pages from this computer, and takes one to two minutes. `--only <words>` runs some of the steps and `--shots <folder>`
keeps pictures. Steps the component is known not to pass are listed in `CheckMain.KNOWN`. WebView2 draws in software there;
`--gpu` lets it use the graphics card, whose driver can hold the first picture back for many seconds.

The native view does not go with what it is in: when that is hidden, or taken out without being destroyed, call
`hideWebView`, or the page stays on screen. (On the `haxeui3` branch it goes by itself.)

## What the guard doesn't do

A page load that `onNavigationStarting` refuses isn't shown, but WebView2 may have sent its request by then, so the
server can see it. HTML from strangers should have its `<meta http-equiv="refresh">` and scripts taken out first.
