package okhttp3;

import java.io.Closeable;

public final class Response implements Closeable {

    final Request request;
    final int code;
    final Headers headers;
    final ResponseBody body;
    final String finalUrl;

    Response(Request request, int code, Headers headers, ResponseBody body, String finalUrl) {
        this.request = request;
        this.code = code;
        this.headers = headers;
        this.body = body;
        this.finalUrl = finalUrl;
    }

    public int code() {
        return code;
    }

    public boolean isSuccessful() {
        return code >= 200 && code < 300;
    }

    public boolean isRedirect() {
        return code >= 300 && code < 400;
    }

    public String header(String name) {
        return headers.get(name);
    }

    public String header(String name, String defaultValue) {
        String v = headers.get(name);
        return v == null ? defaultValue : v;
    }

    public Headers headers() {
        return headers;
    }

    public ResponseBody body() {
        return body;
    }

    /** The request after redirects, so {@code request().url()} gives the final address. */
    public Request request() {
        return request.newBuilder().url(finalUrl).build();
    }

    public String message() {
        return "";
    }

    @Override
    public void close() {
    }
}
