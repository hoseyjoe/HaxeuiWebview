import haxe.ui.Toolkit;
import haxe.ui.containers.VerticalBox;
import haxe.ui.containers.dialogs.MessageBox;
import haxe.ui.core.Application;
import haxe.ui.locale.LocaleManager;

/**
 * The web view in a browser, where it is an iframe (check-html5.hxml). The page is given as text, and its script must
 * not run: the iframe's sandbox has no "allow-scripts".
 */
@:xml('
<vbox width="100%" height="100%">
    <hbox>
        <button id="dialog" text="Dialog"/>
        <dropdown id="pick" text="Pick"><data><item text="One"/><item text="Two"/><item text="Three"/></data></dropdown>
        <button id="shift" text="Move"/>
        <button id="object" text="Page object"/>
        <button id="address" text="Address"/>
    </hbox>
    <box id="spacer" width="50" height="60" hidden="true"/>
    <haxewebview id="wv" width="100%" height="100%"/>
</vbox>')
class CheckWeb extends VerticalBox {
    static function main() {
        LocaleManager.translateAssigned = false;
        var app = new Application();
        app.onReady = () -> {
            Toolkit.theme = "default";
            app.mainWindow.addComponent(new CheckWeb());
        };
        app.start();
    }

    function new() {
        super();
        wv.sandbox = "allow-popups";
        wv.html = "<style>html{background:#00aa00}</style><p id=p>{{yes}} ${1+1} Café</p><script>p.textContent = 'the script ran'</script>";
        shift.onTrigger = _ -> spacer.hidden = !spacer.hidden;
        object.onTrigger = _ -> wv.getPageObject("document.title", _ -> {});
        address.onTrigger = _ -> wv.url = "check-web-page.html";
        dialog.onTrigger = _ -> {
            var box = new MessageBox();
            box.title = "A dialog";
            box.message = "Over the page";
            box.open(this);
        };
    }
}
