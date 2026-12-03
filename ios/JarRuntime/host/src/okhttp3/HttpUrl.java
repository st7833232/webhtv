package okhttp3;

import java.net.URI;
import java.net.URLDecoder;
import java.nio.charset.StandardCharsets;

/** Read-only view of a URL; enough for spiders that inspect host, path or a query parameter. */
public final class HttpUrl {

    private final String url;
    private final URI uri;

    private HttpUrl(String url, URI uri) {
        this.url = url;
        this.uri = uri;
    }

    public static HttpUrl parse(String url) {
        try {
            // OkHttp accepts and encodes spaces; java.net.URI refuses them.
            URI uri = URI.create(url.replace(" ", "%20"));
            return uri.getScheme() == null || uri.getHost() == null ? null : new HttpUrl(url, uri);
        } catch (IllegalArgumentException e) {
            return null;
        }
    }

    public static HttpUrl get(String url) {
        HttpUrl parsed = parse(url);
        if (parsed == null) throw new IllegalArgumentException("Invalid URL: " + url);
        return parsed;
    }

    public String scheme() {
        return uri.getScheme();
    }

    public String host() {
        return uri.getHost();
    }

    public int port() {
        return uri.getPort() != -1 ? uri.getPort() : "https".equalsIgnoreCase(uri.getScheme()) ? 443 : 80;
    }

    public String encodedPath() {
        return uri.getRawPath() == null || uri.getRawPath().isEmpty() ? "/" : uri.getRawPath();
    }

    public String encodedQuery() {
        return uri.getRawQuery();
    }

    public String queryParameter(String name) {
        String query = uri.getRawQuery();
        if (query == null) return null;
        for (String pair : query.split("&")) {
            int eq = pair.indexOf('=');
            String key = eq < 0 ? pair : pair.substring(0, eq);
            if (decode(key).equals(name)) return eq < 0 ? "" : decode(pair.substring(eq + 1));
        }
        return null;
    }

    public URI uri() {
        return uri;
    }

    private static String decode(String s) {
        try {
            return URLDecoder.decode(s, StandardCharsets.UTF_8.name());
        } catch (Exception e) {
            return s;
        }
    }

    @Override
    public String toString() {
        return url;
    }
}
