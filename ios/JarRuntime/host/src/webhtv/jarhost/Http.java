package webhtv.jarhost;

import java.io.IOException;
import java.util.Base64;
import java.util.Iterator;

import okhttp3.Bridge;
import okhttp3.Headers;
import okhttp3.Request;
import okhttp3.Response;

import org.json.JSONObject;

/** Turns one OkHttp-shell request into the app's HTTP bridge call and back. */
public final class Http {

    private Http() {
    }

    public static Response execute(Request request, long timeoutMillis, boolean followRedirects) throws IOException {
        try {
            JSONObject headers = new JSONObject();
            for (int i = 0; i < request.headers().size(); i++) headers.put(request.headers().name(i), request.headers().value(i));
            JSONObject json = new JSONObject();
            json.put("key", Host.currentKey());
            json.put("url", Bridge.url(request));
            json.put("method", request.method());
            json.put("headers", headers);
            json.put("timeout", timeoutMillis);
            json.put("redirect", followRedirects);
            if (request.body() != null) {
                json.put("bodyBase64", Base64.getEncoder().encodeToString(Bridge.bytes(request.body())));
                if (request.body().contentType() != null && request.header("Content-Type") == null) headers.put("Content-Type", request.body().contentType().toString());
            }
            JSONObject reply = new JSONObject(Native.http(json.toString()));
            if (reply.optInt("status") == 0) throw new IOException(reply.optString("error", "request failed"));
            Headers responseHeaders = Bridge.headers();
            JSONObject h = reply.optJSONObject("headers");
            if (h != null) for (Iterator<String> it = h.keys(); it.hasNext(); ) {
                String name = it.next();
                Bridge.add(responseHeaders, name, h.getString(name));
            }
            byte[] body = Base64.getDecoder().decode(reply.optString("bodyBase64", ""));
            return Bridge.response(request, reply.getInt("status"), responseHeaders, body, reply.optString("url", Bridge.url(request)));
        } catch (IOException e) {
            throw e;
        } catch (Exception e) {
            throw new IOException(e);
        }
    }
}
