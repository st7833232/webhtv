package okhttp3;

/** Package-private constructors exposed to the host only. Not part of OkHttp's API. */
public final class Bridge {

    private Bridge() {
    }

    public static byte[] bytes(RequestBody body) {
        return body.bytes;
    }

    /** The URL exactly as the spider gave it; the app's URLSession encodes what needs encoding. */
    public static String url(Request request) {
        return request.url;
    }

    public static Headers headers() {
        return new Headers();
    }

    public static void add(Headers headers, String name, String value) {
        headers.add(name, value);
    }

    public static Response response(Request request, int code, Headers headers, byte[] body, String finalUrl) {
        return new Response(request, code, headers, new ResponseBody(body, headers.get("Content-Type")), finalUrl);
    }
}
