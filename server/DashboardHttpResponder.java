import com.sun.net.httpserver.Headers;
import com.sun.net.httpserver.HttpExchange;

import java.io.IOException;
import java.nio.charset.Charset;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Instant;
import java.time.ZonedDateTime;
import java.time.format.DateTimeFormatter;
import java.util.Locale;

final class DashboardHttpResponder {
    private final Charset utf8;
    private final String staticCacheControl;
    private final DateTimeFormatter httpDateFormatter;

    DashboardHttpResponder(Charset utf8, String staticCacheControl, DateTimeFormatter httpDateFormatter) {
        this.utf8 = utf8;
        this.staticCacheControl = staticCacheControl;
        this.httpDateFormatter = httpDateFormatter;
    }

    void sendFile(HttpExchange exchange, Path file, String contentType) throws IOException {
        long lastModified = Files.getLastModifiedTime(file).toMillis();
        String etag = buildFileEtag(file, lastModified);
        if (isNotModified(exchange, etag, lastModified)) {
            Headers headers = exchange.getResponseHeaders();
            headers.set("Cache-Control", staticCacheControl);
            headers.set("ETag", etag);
            headers.set("Last-Modified", formatHttpDate(lastModified));
            exchange.sendResponseHeaders(304, -1);
            exchange.close();
            return;
        }

        byte[] payload = Files.readAllBytes(file);
        Headers headers = exchange.getResponseHeaders();
        headers.set("Content-Type", contentType);
        headers.set("Cache-Control", staticCacheControl);
        headers.set("ETag", etag);
        headers.set("Last-Modified", formatHttpDate(lastModified));
        exchange.sendResponseHeaders(200, payload.length);
        exchange.getResponseBody().write(payload);
        exchange.close();
    }

    void sendJson(HttpExchange exchange, String json) throws IOException {
        sendJson(exchange, json, 200);
    }

    void sendJson(HttpExchange exchange, String json, int statusCode) throws IOException {
        sendBytes(exchange, json.getBytes(utf8), "application/json; charset=utf-8", statusCode);
    }

    void sendText(HttpExchange exchange, String text, String contentType, int statusCode) throws IOException {
        sendBytes(exchange, text.getBytes(utf8), contentType, statusCode);
    }

    void sendBytes(HttpExchange exchange, byte[] payload, String contentType, int statusCode) throws IOException {
        Headers headers = exchange.getResponseHeaders();
        headers.set("Content-Type", contentType);
        headers.set("Cache-Control", "no-store");
        if (statusCode == 204 || statusCode == 304) {
            exchange.sendResponseHeaders(statusCode, -1);
            exchange.close();
            return;
        }
        exchange.sendResponseHeaders(statusCode, payload.length);
        exchange.getResponseBody().write(payload);
        exchange.close();
    }

    String contentType(Path file) {
        String name = file.getFileName().toString().toLowerCase(Locale.ROOT);
        if (name.endsWith(".css")) {
            return "text/css; charset=utf-8";
        }
        if (name.endsWith(".js")) {
            return "application/javascript; charset=utf-8";
        }
        if (name.endsWith(".json")) {
            return "application/json; charset=utf-8";
        }
        if (name.endsWith(".html")) {
            return "text/html; charset=utf-8";
        }
        return "application/octet-stream";
    }

    private boolean isNotModified(HttpExchange exchange, String etag, long lastModified) {
        String ifNoneMatch = exchange.getRequestHeaders().getFirst("If-None-Match");
        if (ifNoneMatch != null && ifNoneMatch.trim().equals(etag)) {
            return true;
        }

        String ifModifiedSince = exchange.getRequestHeaders().getFirst("If-Modified-Since");
        if (ifModifiedSince == null || ifModifiedSince.isBlank()) {
            return false;
        }

        try {
            long requestedTime = ZonedDateTime.parse(ifModifiedSince, httpDateFormatter).toInstant().toEpochMilli();
            return (lastModified / 1000L) <= (requestedTime / 1000L);
        } catch (Exception ignored) {
            return false;
        }
    }

    private String buildFileEtag(Path file, long lastModified) throws IOException {
        return "\"" + Long.toHexString(lastModified) + "-" + Long.toHexString(Files.size(file)) + "-" + escapeJson(file.getFileName().toString()) + "\"";
    }

    private String formatHttpDate(long epochMillis) {
        return httpDateFormatter.format(Instant.ofEpochMilli(epochMillis));
    }

    private String escapeJson(String value) {
        return value.replace("\\", "\\\\").replace("\"", "\\\"");
    }
}
