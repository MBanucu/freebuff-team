package org.freebuff.board;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.util.HashMap;
import java.util.Map;

/**
 * The read-only GitHub calls, and nothing else.
 *
 * The app holds no token on purpose: a person's board should show the same
 * public state the website does, and a token is a thing to store, leak and
 * expire. Without one GitHub allows 60 requests an hour per address, so every
 * URL remembers its ETag and a {@code 304} costs nothing.
 */
public final class GitHub {
    private static final String API = "https://api.github.com";
    private static final int TIMEOUT_MS = 15000;

    private final Map<String, String> etags = new HashMap<>();
    private final Map<String, String> bodies = new HashMap<>();

    public String get(String path) throws IOException {
        HttpURLConnection connection =
                (HttpURLConnection) new URL(API + path).openConnection();
        try {
            connection.setConnectTimeout(TIMEOUT_MS);
            connection.setReadTimeout(TIMEOUT_MS);
            connection.setRequestProperty("Accept", "application/vnd.github+json");
            connection.setRequestProperty("X-GitHub-Api-Version", "2022-11-28");
            connection.setRequestProperty("User-Agent", "fb-team-board");
            String etag = etags.get(path);
            if (etag != null) {
                connection.setRequestProperty("If-None-Match", etag);
            }
            int status = connection.getResponseCode();
            if (status == HttpURLConnection.HTTP_NOT_MODIFIED && bodies.containsKey(path)) {
                return bodies.get(path);
            }
            String body = read(status >= 400
                    ? connection.getErrorStream()
                    : connection.getInputStream());
            if (status < 200 || status >= 300) {
                throw new IOException(problem(status, body));
            }
            String fresh = connection.getHeaderField("ETag");
            if (fresh != null) {
                etags.put(path, fresh);
                bodies.put(path, body);
            }
            return body;
        } finally {
            connection.disconnect();
        }
    }

    private static String read(InputStream stream) throws IOException {
        if (stream == null) {
            return "";
        }
        try {
            ByteArrayOutputStream out = new ByteArrayOutputStream();
            byte[] buffer = new byte[8192];
            int read;
            while ((read = stream.read(buffer)) > 0) {
                out.write(buffer, 0, read);
            }
            return new String(out.toByteArray(), "UTF-8");
        } finally {
            stream.close();
        }
    }

    private static String problem(int status, String body) {
        String message = "";
        try {
            message = Json.string(Json.object(Json.parse(body)), "message");
        } catch (RuntimeException ignored) {
            // A proxy or a captive portal can answer with HTML; the status is
            // still the useful part of the message.
        }
        return message.isEmpty() ? "HTTP " + status : "HTTP " + status + ": " + message;
    }
}
