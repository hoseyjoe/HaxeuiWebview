package ;

import haxe.ui.Toolkit;
import haxe.ui.core.Application;
import haxe.ui.locale.LocaleManager;

class Main {
    public static function main() {
        LocaleManager.translateAssigned = false;
        var app = new Application();
        app.onReady = () -> {
            Toolkit.theme = "default";
            app.mainWindow.addComponent(new MainView());
        };
        app.start();
    }
}
