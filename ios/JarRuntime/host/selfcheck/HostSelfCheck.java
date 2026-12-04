import android.util.Base64;

import java.nio.charset.StandardCharsets;

import okhttp3.Bridge;
import okhttp3.Headers;
import okhttp3.HttpUrl;
import okhttp3.Request;

/** W-338: checks the hand-written shells without the JVM bridge. Run by sample/build-sample.sh. */
public class HostSelfCheck {

    private static void check(boolean ok, String what) {
        if (!ok) throw new AssertionError(what);
    }

    public static void main(String[] args) {
        byte[] bytes57 = new byte[57]; // encodes to exactly 76 characters
        check(Base64.encodeToString(bytes57, Base64.DEFAULT).endsWith("A\n") && !Base64.encodeToString(bytes57, Base64.DEFAULT).endsWith("\n\n"), "76 chars wrap once");
        check(!Base64.encodeToString(new byte[100], Base64.NO_WRAP).contains("\n"), "NO_WRAP");
        check(new String(Base64.decode("aGk_\n", Base64.URL_SAFE), StandardCharsets.UTF_8).startsWith("hi"), "URL_SAFE decode");

        Request r = new Request.Builder().url("https://h/s?wd=海 賊&x=1").addHeader("A", "1").addHeader("a", "2").header("B", "3").removeHeader("A").build();
        check(r.header("a") == null && "3".equals(r.header("b")), "header removal is case-insensitive");
        check("https://h/s?wd=海 賊&x=1".equals(Bridge.url(r)), "raw URL goes to the app untouched");
        check("1".equals(r.url().queryParameter("x")) && "h".equals(r.url().host()), "HttpUrl tolerates spaces");
        check(HttpUrl.parse("not a url") == null, "garbage is null, not a throw");

        Headers h = Bridge.headers();
        Bridge.add(h, "Set-Cookie", "a=1");
        Bridge.add(h, "set-cookie", "b=2");
        check(h.values("SET-COOKIE").size() == 2, "multi-valued headers");
        System.out.println("HostSelfCheck OK");
    }
}
