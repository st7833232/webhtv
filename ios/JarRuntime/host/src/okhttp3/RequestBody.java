package okhttp3;

import java.nio.charset.StandardCharsets;

public class RequestBody {

    final MediaType contentType;
    final byte[] bytes;

    RequestBody(MediaType contentType, byte[] bytes) {
        this.contentType = contentType;
        this.bytes = bytes;
    }

    public MediaType contentType() {
        return contentType;
    }

    public static RequestBody create(MediaType contentType, String content) {
        return new RequestBody(contentType, content.getBytes(StandardCharsets.UTF_8));
    }

    public static RequestBody create(MediaType contentType, byte[] content) {
        return new RequestBody(contentType, content);
    }

    public static RequestBody create(String content, MediaType contentType) {
        return create(contentType, content);
    }

    public static RequestBody create(byte[] content, MediaType contentType) {
        return create(contentType, content);
    }
}
