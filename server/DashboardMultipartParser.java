import com.sun.net.httpserver.HttpExchange;

import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.Charset;
import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.Map;

final class DashboardMultipartParser {
    static final class UploadedFilePart {
        private final String fieldName;
        private final String fileName;
        private final byte[] content;

        private UploadedFilePart(String fieldName, String fileName, byte[] content) {
            this.fieldName = fieldName;
            this.fileName = fileName;
            this.content = content;
        }

        String fieldName() {
            return fieldName;
        }

        String fileName() {
            return fileName;
        }

        byte[] content() {
            return content;
        }
    }

    static final class MultipartFormData {
        private final Map<String, String> fields = new LinkedHashMap<>();
        private final Map<String, UploadedFilePart> files = new LinkedHashMap<>();

        Map<String, String> fields() {
            return fields;
        }

        Map<String, UploadedFilePart> files() {
            return files;
        }
    }

    private final Charset utf8;
    private final Charset latin1;
    private final byte[] multipartHeadersSeparator;

    DashboardMultipartParser(Charset utf8, Charset latin1) {
        this.utf8 = utf8;
        this.latin1 = latin1;
        this.multipartHeadersSeparator = "\r\n\r\n".getBytes(latin1);
    }

    boolean isMultipartForm(HttpExchange exchange) {
        String contentType = exchange.getRequestHeaders().getFirst("Content-Type");
        return contentType != null && contentType.toLowerCase().startsWith("multipart/form-data");
    }

    MultipartFormData parseMultipartForm(HttpExchange exchange) throws IOException {
        String contentType = exchange.getRequestHeaders().getFirst("Content-Type");
        String boundary = extractMultipartBoundary(contentType);
        byte[] body = readRequestBodyBytes(exchange);
        byte[] boundaryBytes = ("--" + boundary).getBytes(latin1);
        MultipartFormData result = new MultipartFormData();

        int position = indexOf(body, boundaryBytes, 0);
        while (position >= 0) {
            int cursor = position + boundaryBytes.length;
            if (cursor + 2 <= body.length && body[cursor] == '-' && body[cursor + 1] == '-') {
                break;
            }
            if (cursor + 2 <= body.length && body[cursor] == '\r' && body[cursor + 1] == '\n') {
                cursor += 2;
            }

            int headerEnd = indexOf(body, multipartHeadersSeparator, cursor);
            if (headerEnd < 0) {
                break;
            }

            int contentStart = headerEnd + multipartHeadersSeparator.length;
            int nextBoundary = indexOf(body, boundaryBytes, contentStart);
            if (nextBoundary < 0) {
                break;
            }

            int contentEnd = nextBoundary;
            if (contentEnd >= 2 && body[contentEnd - 2] == '\r' && body[contentEnd - 1] == '\n') {
                contentEnd -= 2;
            }

            String headersText = new String(body, cursor, headerEnd - cursor, latin1);
            String fieldName = extractDispositionParameter(headersText, "name");
            if (fieldName != null && !fieldName.isBlank()) {
                byte[] content = Arrays.copyOfRange(body, contentStart, Math.max(contentStart, contentEnd));
                String fileName = extractDispositionParameter(headersText, "filename");
                if (fileName != null && !fileName.isBlank()) {
                    result.files.put(fieldName, new UploadedFilePart(fieldName, defaultFileName(fileName, "upload.bin"), content));
                } else {
                    result.fields.put(fieldName, new String(content, utf8));
                }
            }

            position = nextBoundary;
        }

        return result;
    }

    private byte[] readRequestBodyBytes(HttpExchange exchange) throws IOException {
        try (InputStream inputStream = exchange.getRequestBody()) {
            return inputStream.readAllBytes();
        }
    }

    private String extractMultipartBoundary(String contentType) {
        if (contentType == null || contentType.isBlank()) {
            throw new IllegalArgumentException("Missing multipart boundary.");
        }

        for (String segment : contentType.split(";")) {
            String trimmed = segment.trim();
            if (trimmed.toLowerCase().startsWith("boundary=")) {
                String value = trimmed.substring("boundary=".length()).trim();
                if (value.startsWith("\"") && value.endsWith("\"") && value.length() >= 2) {
                    value = value.substring(1, value.length() - 1);
                }
                if (!value.isBlank()) {
                    return value;
                }
            }
        }

        throw new IllegalArgumentException("Missing multipart boundary.");
    }

    private String extractDispositionParameter(String headersText, String parameterName) {
        String pattern = "(?i)(?:^|;)\\s*" + parameterName + "\\s*=\\s*\"([^\"]*)\"";
        java.util.regex.Matcher matcher = java.util.regex.Pattern.compile(pattern).matcher(headersText);
        return matcher.find() ? matcher.group(1) : null;
    }

    private int indexOf(byte[] source, byte[] target, int fromIndex) {
        if (target.length == 0) {
            return fromIndex;
        }

        int max = source.length - target.length;
        for (int index = Math.max(0, fromIndex); index <= max; index++) {
            boolean matched = true;
            for (int targetIndex = 0; targetIndex < target.length; targetIndex++) {
                if (source[index + targetIndex] != target[targetIndex]) {
                    matched = false;
                    break;
                }
            }
            if (matched) {
                return index;
            }
        }
        return -1;
    }

    private String defaultFileName(String fileName, String fallback) {
        if (fileName == null || fileName.isBlank()) {
            return fallback;
        }

        String normalized = fileName.replace("\\", "/");
        int slash = normalized.lastIndexOf('/');
        if (slash >= 0) {
            normalized = normalized.substring(slash + 1);
        }
        return normalized.isBlank() ? fallback : normalized;
    }
}
