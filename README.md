# HaxeWebview

A web page as a HaxeUI component: WebView2 on Windows and WKWebView on macOS (HashLink with Heaps), an iframe in a browser.

There are two branches:

- `main`: HaxeUI 3. MDWeb, HaxeuiGmail and the mail client use it, from the folder `HaxeUIWebview-haxeui3`.
- `haxeui1`: HaxeUI 1.7, with a web view of its own. It also has the NME, OpenFL and hxWidgets builds. Nothing uses it now.

On this branch `HaxeWebview` is HaxeUI 3's own `WebView` (`haxe.ui.components.WebView`, tag `<webview>`) under the names
the apps written for this component know. What it can do is described there; `src/HaxeWebview.hx` says where it differs.
A new app needs nothing from here: it can use `<webview>`.

## Building

`native\build.bat` builds HaxeUI 3's `webview.hdll` and puts it in `build\heaps`, where the apps take it from (needs Visual
Studio's C++ tools and the HxWebView haxelib). A program needs that file beside it to show pages. `heaps-hl.hxml` and
`html5.hxml` build the demo in `src/Main.hx`.

On macOS it is `native/build.sh` and `heaps-hl-mac.hxml`, with HaxeUI 3 from the checkout `HAXEUI3_POC` beside this one
(`HAXEUI3` names another for the script). It takes Xcode's command line tools, the `dev-0.1.0` branch of the HxWebView
haxelib, and for `heaps` and `hlsdl` the ones HaxeUI 3 is built with: github.com/hoseyjoe/heaps, and `libs/sdl` of the
HashLink checkout. Then `cd build/heaps && hl main.hl`.

HashLink/C needs `-D haxeui_webview`. A large app's `main.c` can then be too much for `cl`, which says so (C1128) and takes
`/bigobj`.

An app adds `src` to its class path **before** its own, because the demo's `Main` and `MainView` are in there too and
Haxe takes the last one it finds.

HaxeUI 3 comes by class path from `D:\_github\haxeui3-core\core` (`haxeui3*.hxml` and `native\build.bat`), and the
component's tag is `<haxewebview>`. An app has to be built with a HaxeUI 3 that has the web view too.

## Popups over a page

The native view is a window of its own, over everything HaxeUI draws. Where a popup covers it, a hole is cut in it, and
a still picture of the page is drawn under the popup. A panel in the app's own layout that should show over a page goes
in `HaxeWebview.overlays`.

## Checks

    haxe find-window.hxml
    node test/find-window.mjs
    haxe check.hxml
    node test/check.mjs

They need Node, PowerShell 7 and the heaps-drive haxelib. On macOS it is `find-window-mac.hxml` and `check-mac.hxml`, and
no PowerShell: the app tells what is on its own windows (`test/look_mac.m`, which the checks build), since no other program
is told there. heaps-drive is `haxeui-drive` in the HaxeUI 3 checkout (`haxelib dev heaps-drive <that folder>`). The
windows are put past the right edge of the display, where macOS leaves a strip of them showing. Two steps are known not
to pass there: `userDataFolder` is WebView2's, and a page asking for the location is refused without anyone being asked.

`check.mjs` runs small apps with their windows off-screen and
pages from this computer, and takes one to two minutes. `--only <words>` runs some of the steps and `--shots <folder>`
keeps pictures. Steps the component is known not to pass are listed in `CheckMain.KNOWN`. WebView2 draws in software there;
`--gpu` lets it use the graphics card, whose driver can hold the first picture back for many seconds.

On HashLink the native view goes with the component: it is hidden while the component, or anything it is in, is hidden or
taken out of the window, and comes back with it. `hideWebView` and `showWebView` set the component's `hidden`.

The browser build is looked at by hand: `haxe check-html5.hxml`, serve this folder on localhost and open
`test/check-web.html`.

## What the guard doesn't do

A page load that `onNavigationStarting` refuses isn't shown, but WebView2 may have sent its request by then, so the
server can see it. HTML from strangers should have its `<meta http-equiv="refresh">` and scripts taken out first.
