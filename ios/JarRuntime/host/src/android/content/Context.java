package android.content;

import java.io.File;

/** The few Context methods spiders use; files stay inside the app sandbox folder the host gives (W-338). */
public abstract class Context {

    public abstract File getFilesDir();

    public abstract File getCacheDir();

    public abstract SharedPreferences getSharedPreferences(String name, int mode);

    public Context getApplicationContext() {
        return this;
    }

    public String getPackageName() {
        return "com.webhtv.ios";
    }
}
