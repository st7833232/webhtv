package okhttp3;

public final class Request {

    final String url;
    final String method;
    final Headers headers;
    final RequestBody body;

    private Request(Builder b) {
        url = b.url;
        method = b.method;
        headers = b.headers.copy();
        body = b.body;
    }

    public HttpUrl url() {
        return HttpUrl.get(url);
    }

    public String method() {
        return method;
    }

    public String header(String name) {
        return headers.get(name);
    }

    public Headers headers() {
        return headers;
    }

    public RequestBody body() {
        return body;
    }

    public Builder newBuilder() {
        Builder b = new Builder();
        b.url = url;
        b.method = method;
        b.headers = headers.copy();
        b.body = body;
        return b;
    }

    @Override
    public String toString() {
        return "Request{method=" + method + ", url=" + url + "}";
    }

    public static class Builder {

        String url;
        String method = "GET";
        Headers headers = new Headers();
        RequestBody body;

        public Builder url(String url) {
            this.url = url;
            return this;
        }

        public Builder url(java.net.URL url) {
            return url(url.toString());
        }

        public Builder url(HttpUrl url) {
            return url(url.toString());
        }

        public Builder header(String name, String value) {
            headers.set(name, value);
            return this;
        }

        public Builder addHeader(String name, String value) {
            headers.add(name, value);
            return this;
        }

        public Builder removeHeader(String name) {
            headers.removeAll(name);
            return this;
        }

        public Builder get() {
            return method("GET", null);
        }

        public Builder post(RequestBody body) {
            return method("POST", body);
        }

        public Builder method(String method, RequestBody body) {
            this.method = method;
            this.body = body;
            return this;
        }

        public Builder tag(Object tag) {
            return this;
        }

        public Request build() {
            if (url == null) throw new IllegalStateException("url == null");
            return new Request(this);
        }
    }
}
