import haxe.ui.Toolkit;
import haxe.ui.containers.Absolute;
import haxe.ui.containers.dialogs.Dialog;
import haxe.ui.core.Application;
import haxe.ui.core.Component;
import haxe.ui.components.DropDown;
import haxe.ui.locale.LocaleManager;
import haxe.ui.notifications.NotificationManager;
import haxe.ui.tooltips.ToolTipManager;

/**
 * A small app with a web view, driven by test/check.mjs, which says what to show in the environment:
 *   CHECK_URL or CHECK_HTML   the page
 *   CHECK_DENY=0              permissions are not denied
 *   CHECK_GUARD=1             only CHECK_URL may load, and what the page tries is noted in `seen`
 *   CHECK_GUARD=refuse        not even CHECK_URL may load
 *   CHECK_FAIL=1              the guard says it could not be installed
 *   CHECK_PROFILE             userDataFolder
 *   CHECK_LINKS=1             a clicked link is noted instead of followed
 *   CHECK_MESSAGES=1          the page has notifyHost, and what it says is in the log
 *   CHECK_SCALE               Toolkit.scale from the start
 *   CHECK_EARLY=1             the web view is removed in the frame it was added
 */
@:xml('
<absolute width="100%" height="100%">
    <vbox width="100%" height="100%">
        <menubar id="menus" width="100%">
            <menu id="file" text="File"><menu-item text="New"/><menu-item text="Open"/><menu-item text="Save"/><menu-item text="Close it"/></menu>
        </menubar>
        <hbox id="bar">
            <button id="dialog" text="Dialog"/>
            <dropdown id="pick" text="Pick"><data><item text="One"/><item text="Two"/><item text="Three"/></data></dropdown>
            <button id="inDialog" text="In a dialog"/>
            <button id="shift" text="Move"/>
        </hbox>
        <box id="spacer" width="50" height="60" hidden="true"/>
        <box id="place" width="100%" height="100%"/>
    </vbox>
    <box id="panel" left="301" top="300" width="80" height="80" style="background-color: #0000ff;" hidden="true"/>
</absolute>')
class CheckMain extends Absolute {
    /** Whether Toolkit.scale may change while the app runs. */
    static inline var SCALES_LIVE = true;

    /** Steps of test/check.mjs that this branch's web view fails. */
    public static final KNOWN:Array<String> = Look.here ? [
        // WebKit asks nobody where the app has no say over the user's location, as hl has none: the page is refused at once
        "permission left to the user",
        // userDataFolder is WebView2's: WKWebView keeps what it keeps where macOS puts it
        "profile"
    ] : [];

    public final outer:HaxeWebview;
    public var inner:HaxeWebview = null;
    public final seen:Array<String> = [];
    public final links:Array<String> = [];
    public var answer:String = null;
    public var answers:Int = 0;

    static function main() {
        drive.heaps.OffScreen.install();
        var scale = Sys.getEnv("CHECK_SCALE");
        Toolkit.scale = scale == null ? 1 : Std.parseFloat(scale);
        LocaleManager.translateAssigned = false;
        var app = new Application();
        app.onReady = () -> {
            Toolkit.theme = "default";
            var check = new CheckMain();
            app.mainWindow.addComponent(check);
            if (Sys.getEnv("CHECK_EARLY") == "1") check.takeOut();
            drive.Start.start(new CheckHost(check), [new drive.haxeui3.Targets()], haxe.ui.backend.ApplicationImpl.heapsApp.s2d, hxd.Window.getInstance(), Sys.getEnv("APPDATA"));
        };
        app.start();
    }

    function new() {
        super();
        outer = view("wv");
        place.addComponent(outer);
        shift.onTrigger = _ -> spacer.hidden = !spacer.hidden;
        dialog.onTrigger = _ -> {
            var list = new DropDown();
            list.componentId = "pick2";
            list.text = "Pick two";
            list.items = [for (text in ["Four", "Five", "Six"]) {text: text}];
            openDialog("A dialog", list);
        };
        inDialog.onTrigger = _ -> {
            inner = view("inner");
            inner.componentWidth = 400;
            inner.componentHeight = 250;
            openDialog("A page", inner);
        };
    }

    function openDialog(title:String, what:Component):Void {
        var box = new Dialog();
        box.title = title;
        box.buttons = DialogButton.CLOSE;
        box.addComponent(what);
        box.open(this);
    }

    function view(id:String):HaxeWebview {
        var url = Sys.getEnv("CHECK_URL");
        var v = new HaxeWebview();
        v.componentId = id;
        v.componentWidth = v.componentHeight = "100%";
        v.notifyHost = Sys.getEnv("CHECK_MESSAGES") == "1";
        v.denyPermissions = Sys.getEnv("CHECK_DENY") != "0";
        v.forceGuardFailure = Sys.getEnv("CHECK_FAIL") == "1";
        v.userDataFolder = Sys.getEnv("CHECK_PROFILE");
        if (Sys.getEnv("CHECK_GUARD") == "1") {
            v.onNavigationStarting = (uri, _, _) -> {
                if (uri != url) seen.push("navigation " + uri);
                return uri == url;
            };
            v.onNewWindow = (uri, _) -> seen.push("window " + uri);
            v.onDownload = (_, name) -> seen.push("download " + name);
        }
        if (Sys.getEnv("CHECK_GUARD") == "refuse") {
            v.onNavigationStarting = (uri, _, _) -> {
                seen.push("asked " + uri);
                return false;
            };
            v.onNavigationCompleted = (uri, ok) -> seen.push((ok ? "loaded " : "failed ") + uri);
        }
        if (Sys.getEnv("CHECK_LINKS") == "1") v.onLinkClicked = link -> links.push(link);
        if (url != null) v.url = url else v.html = Sys.getEnv("CHECK_HTML");
        return v;
    }

    public function takeOut():Void
        place.removeComponent(outer);

    public function tip(on:Bool):Void {
        if (on) ToolTipManager.instance.showToolTipAt(300, 300, {tipData: {text: "A tip that is long enough"}});
        else ToolTipManager.instance.hideCurrentToolTip();
    }

    public function notify(on:Bool):Void {
        if (on) NotificationManager.instance.addNotification({title: "Note", body: "A notification", expiryMs: -1});
        else NotificationManager.instance.clearNotifications();
    }

    public function overlay(on:Bool):Void {
        panel.hidden = !on;
        HaxeWebview.overlays = on ? [panel] : [];
    }

    public function scaleTo(scale:Float):Bool {
        if (SCALES_LIVE) Toolkit.scale = scale;
        return SCALES_LIVE;
    }
}

private class CheckHost implements drive.IDriveHost {
    final check:CheckMain;

    public function new(check:CheckMain)
        this.check = check;

    public function condition(cond:Dynamic):Null<{check:Void->Bool, seen:Void->Dynamic}>
        return null;

    /** Does what `args` says, then tells how things stand. `ask` is JavaScript; its answer comes in a later `state`. */
    @:access(haxe.ui.components.WebView)
    @:access(haxe.ui.backend.WebViewFollower)
    public function state(args:Dynamic):Dynamic {
        if (args.look != null) return {look: Look.at(args.look.points, args.look.file)}; // macOS: test/look_mac.m
        var v = args.inner == true ? check.inner : check.outer;
        if (args.remove == true) check.takeOut();
        if (args.hide == true) v.hideWebView();
        if (args.show == true) v.showWebView();
        if (args.tip != null) check.tip(args.tip);
        if (args.notify != null) check.notify(args.notify);
        if (args.overlay != null) check.overlay(args.overlay);
        if (args.keep == false) check.place.removeComponent(check.outer, false);
        if (args.keep == true) check.place.addComponent(check.outer);
        if (args.page != null) check.place.hidden = !args.page;
        if (args.fill == true) check.menus.hidden = check.bar.hidden = true;
        if (args.open == true) @:privateAccess check.openDialog("A dialog", new DropDown());
        if (args.restart == true) {
            v.letGo();
            v.askToStart();
        }
        var scaled = args.scale == null ? null : check.scaleTo(args.scale);
        if (args.listen == true) v.registerJsNotification(message -> check.seen.push("message " + message));
        if (args.ask != null) {
            check.answer = null;
            if (v.state == Ready || args.early == true) v.getPageObject(args.ask, a -> { check.answer = a; check.answers++; });
        }
        return {
            up: v.state == Ready, failed: v.guardFailed, seen: check.seen, links: check.links, answer: check.answer, answers: check.answers,
            holes: v.follower == null || v.follower.holes == "" ? [] : v.follower.holes.split(" "), scaled: scaled, known: CheckMain.KNOWN,
            profile: Sys.getEnv("WEBVIEW2_USER_DATA_FOLDER")
        };
    }

    public function quit():Void
        Sys.exit(0);
}
