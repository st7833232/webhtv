package android.util;

/** android.util.Base64 on top of java.util.Base64 (flags: NO_PADDING, NO_WRAP, URL_SAFE honoured). */
public class Base64 {

    public static final int DEFAULT = 0;
    public static final int NO_PADDING = 1;
    public static final int NO_WRAP = 2;
    public static final int CRLF = 4;
    public static final int URL_SAFE = 8;
    public static final int NO_CLOSE = 16;

    public static byte[] decode(String str, int flags) {
        return decode(str.getBytes(java.nio.charset.StandardCharsets.US_ASCII), flags);
    }

    public static byte[] decode(byte[] input, int flags) {
        String s = new String(input, java.nio.charset.StandardCharsets.US_ASCII).replaceAll("\\s", "");
        if ((flags & URL_SAFE) != 0) s = s.replace('-', '+').replace('_', '/');
        return java.util.Base64.getMimeDecoder().decode(s);
    }

    public static String encodeToString(byte[] input, int flags) {
        return new String(encode(input, flags), java.nio.charset.StandardCharsets.US_ASCII);
    }

    public static byte[] encode(byte[] input, int flags) {
        java.util.Base64.Encoder encoder = (flags & URL_SAFE) != 0 ? java.util.Base64.getUrlEncoder() : java.util.Base64.getEncoder();
        if ((flags & NO_PADDING) != 0) encoder = encoder.withoutPadding();
        String s = encoder.encodeToString(input);
        // Android wraps at 76 columns unless NO_WRAP.
        if ((flags & NO_WRAP) == 0) {
            StringBuilder wrapped = new StringBuilder();
            for (int i = 0; i < s.length(); i += 76) wrapped.append(s, i, Math.min(s.length(), i + 76)).append('\n');
            s = wrapped.toString();
        }
        return s.getBytes(java.nio.charset.StandardCharsets.US_ASCII);
    }
}
