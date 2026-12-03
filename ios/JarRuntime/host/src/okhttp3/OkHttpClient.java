package okhttp3;

import java.io.IOException;
import java.util.concurrent.TimeUnit;

import webhtv.jarhost.Http;

/**
 * Same-named shell over the app's own HTTP stack (URLSession via the host), so a spider's
 * requests keep the app's proxy, DNS, cookie and timeout rules. There is no Java socket path.
 */
public class OkHttpClient {

    final long timeoutMillis;
    final boolean followRedirects;

    public OkHttpClient() {
        this(new Builder());
    }

    OkHttpClient(Builder b) {
        timeoutMillis = b.timeoutMillis;
        followRedirects = b.followRedirects;
    }

    public Call newCall(final Request request) {
        return new Call() {
            @Override
            public Request request() {
                return request;
            }

            @Override
            public Response execute() throws IOException {
                return Http.execute(request, timeoutMillis, followRedirects);
            }

            @Override
            public void cancel() {
            }
        };
    }

    public Builder newBuilder() {
        Builder b = new Builder();
        b.timeoutMillis = timeoutMillis;
        b.followRedirects = followRedirects;
        return b;
    }

    public boolean followRedirects() {
        return followRedirects;
    }

    public static class Builder {

        long timeoutMillis = 15000;
        boolean followRedirects = true;

        public Builder connectTimeout(long timeout, TimeUnit unit) {
            timeoutMillis = Math.max(timeoutMillis, unit.toMillis(timeout));
            return this;
        }

        public Builder readTimeout(long timeout, TimeUnit unit) {
            timeoutMillis = Math.max(timeoutMillis, unit.toMillis(timeout));
            return this;
        }

        public Builder writeTimeout(long timeout, TimeUnit unit) {
            return this;
        }

        public Builder callTimeout(long timeout, TimeUnit unit) {
            timeoutMillis = unit.toMillis(timeout);
            return this;
        }

        public Builder followRedirects(boolean follow) {
            followRedirects = follow;
            return this;
        }

        public Builder followSslRedirects(boolean follow) {
            return this;
        }

        public Builder retryOnConnectionFailure(boolean retry) {
            return this;
        }

        public OkHttpClient build() {
            return new OkHttpClient(this);
        }
    }
}
