package okhttp3;

import java.io.ByteArrayInputStream;
import java.io.Closeable;
import java.io.InputStream;
import java.nio.charset.Charset;
import java.nio.charset.StandardCharsets;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

public final class ResponseBody implements Closeable {

    private static final Pattern CHARSET = Pattern.compile("charset=\"?([\\w.:-]+)", Pattern.CASE_INSENSITIVE);
    private final byte[] bytes;
    private final String contentType;

    ResponseBody(byte[] bytes, String contentType) {
        this.bytes = bytes;
        this.contentType = contentType;
    }

    public byte[] bytes() {
        return bytes;
    }

    public String string() {
        Charset charset = StandardCharsets.UTF_8;
        Matcher m = contentType == null ? null : CHARSET.matcher(contentType);
        if (m != null && m.find()) {
            try {
                charset = Charset.forName(m.group(1));
            } catch (Exception ignored) {
                // Unknown names fall back to UTF-8, as OkHttp does.
            }
        }
        return new String(bytes, charset);
    }

    public InputStream byteStream() {
        return new ByteArrayInputStream(bytes);
    }

    public long contentLength() {
        return bytes.length;
    }

    public MediaType contentType() {
        return MediaType.parse(contentType);
    }

    @Override
    public void close() {
    }
}
