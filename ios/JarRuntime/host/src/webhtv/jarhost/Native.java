package webhtv.jarhost;

/** Calls into the app. Registered with RegisterNatives by the bridge before the host is used. */
final class Native {

    private Native() {
    }

    /** One HTTP exchange through the app's URLSession: JSON in, JSON out. */
    static native String http(String request);
}
