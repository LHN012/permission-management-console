import com.sun.net.httpserver.Headers;
import com.sun.net.httpserver.HttpExchange;
import com.sun.net.httpserver.HttpServer;

import java.io.IOException;
import java.io.InputStream;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.URI;
import java.net.URLDecoder;
import java.nio.ByteBuffer;
import java.nio.charset.Charset;
import java.nio.charset.CharacterCodingException;
import java.nio.charset.CharsetDecoder;
import java.nio.charset.CodingErrorAction;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.TimeUnit;
import java.util.function.LongSupplier;
import java.time.Instant;
import java.time.ZoneId;
import java.time.ZonedDateTime;
import java.time.format.DateTimeFormatter;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import java.util.zip.ZipFile;

public class DashboardBridge {
    private static final Charset UTF8 = StandardCharsets.UTF_8;
    private static final Charset LATIN1 = StandardCharsets.ISO_8859_1;
    private static final Charset GB18030 = Charset.forName("GB18030");
    private static final Pattern HOST_PATTERN = Pattern.compile("\"host\"\\s*:\\s*\"([^\"]+)\"");
    private static final Pattern PORT_PATTERN = Pattern.compile("\"port\"\\s*:\\s*(\\d+)");
    private static final Pattern PROJECT_KEY_PATTERN = Pattern.compile("\"projectKey\"\\s*:\\s*\"([^\"]+)\"");
    private static final Pattern CONFIG_FILE_PATTERN = Pattern.compile("\"configFile\"\\s*:\\s*\"([^\"]+)\"");
    private static final Pattern LOG_DIR_PATTERN = Pattern.compile("\"logDir\"\\s*:\\s*\"([^\"]+)\"");
    private static final Pattern START_ROUTE = Pattern.compile("^/api/projects/([^/]+)/start$");
    private static final Pattern STOP_ROUTE = Pattern.compile("^/api/projects/([^/]+)/stop$");
    private static final Pattern CONFIG_ROUTE = Pattern.compile("^/api/projects/([^/]+)/config$");
    private static final Pattern ARTIFACTS_ROUTE = Pattern.compile("^/api/projects/([^/]+)/artifacts$");
    private static final Pattern BASIC_CONFIG_ROUTE = Pattern.compile("^/api/projects/([^/]+)/config/basic$");
    private static final Pattern RAW_CONFIG_ROUTE = Pattern.compile("^/api/projects/([^/]+)/config/raw$");
    private static final Pattern PROJECT_DETAIL_ROUTE = Pattern.compile("^/api/projects/([^/]+)/detail$");
    private static final Pattern LOGS_ROUTE = Pattern.compile("^/api/projects/([^/]+)/logs$");
    private static final Pattern CLEAR_LOGS_ROUTE = Pattern.compile("^/api/projects/([^/]+)/logs/clear$");
    private static final Pattern PROJECT_JAR_ROUTE = Pattern.compile("^/api/projects/([^/]+)/jar$");
    private static final Pattern DELETE_PROJECT_ROUTE = Pattern.compile("^/api/projects/([^/]+)/delete$");
    private static final byte[] MULTIPART_HEADERS_SEPARATOR = "\r\n\r\n".getBytes(LATIN1);
    private static final long PROJECTS_CACHE_MS = 3000;
    private static final long JARS_CACHE_MS = 3000;
    private static final long PROJECT_CONFIG_CACHE_MS = 10000;
    private static final long PROJECT_LOGS_CACHE_MS = 10000;
    private static final long PROJECT_ARTIFACTS_CACHE_MS = 10000;
    private static final long SYSTEM_SNAPSHOT_CACHE_MS = 4000;
    private static final long SYSTEM_SNAPSHOT_REFRESH_MS = 2000;
    private static final String STATIC_CACHE_CONTROL = "public, max-age=0, must-revalidate";
    private static final DateTimeFormatter HTTP_DATE_FORMATTER =
        DateTimeFormatter.RFC_1123_DATE_TIME.withZone(ZoneId.of("GMT"));

    @FunctionalInterface
    private interface ThrowingSupplier<T> {
        T get() throws Exception;
    }

    private static final class UploadedFilePart {
        private final String fieldName;
        private final String fileName;
        private final byte[] content;

        private UploadedFilePart(String fieldName, String fileName, byte[] content) {
            this.fieldName = fieldName;
            this.fileName = fileName;
            this.content = content;
        }

        private boolean hasContent() {
            return content != null && content.length > 0;
        }
    }

    private static final class MultipartFormData {
        private final Map<String, String> fields = new LinkedHashMap<>();
        private final Map<String, UploadedFilePart> files = new LinkedHashMap<>();
    }

    private static final class ExtractedConfigFile {
        private final String fileName;
        private final String content;

        private ExtractedConfigFile(String fileName, String content) {
            this.fileName = fileName;
            this.content = content;
        }
    }

    private static final class CachedJson {
        private final String body;
        private final long expiresAt;
        private final long version;

        private CachedJson(String body, long expiresAt, long version) {
            this.body = body;
            this.expiresAt = expiresAt;
            this.version = version;
        }
    }

    private static final class ProjectPaths {
        private final Path configFile;
        private final Path logDir;

        private ProjectPaths(Path configFile, Path logDir) {
            this.configFile = configFile;
            this.logDir = logDir;
        }
    }

    private final Path projectRoot = Paths.get("").toAbsolutePath().normalize();
    private final Path pagesRoot = projectRoot.resolve("frontend").resolve("pages");
    private final Path assetsRoot = projectRoot.resolve("frontend").resolve("assets");
    private final Path scriptsRoot = projectRoot.resolve("scripts");
    private final Path mappingFile = projectRoot.resolve("project-mapping.json");
    private final DashboardJsonCache responseCache = new DashboardJsonCache();
    private final DashboardScriptRunner scriptRunner = new DashboardScriptRunner(projectRoot, scriptsRoot);
    private final DashboardProjectLifecycle projectLifecycle = new DashboardProjectLifecycle(scriptRunner);
    private final DashboardHttpResponder responder = new DashboardHttpResponder(UTF8, STATIC_CACHE_CONTROL, HTTP_DATE_FORMATTER);
    private final DashboardMultipartParser multipartParser = new DashboardMultipartParser(UTF8, LATIN1);
    private final Map<String, ProjectPaths> projectPathCache = new ConcurrentHashMap<>();
    private final ScheduledExecutorService backgroundExecutor = Executors.newSingleThreadScheduledExecutor();

    private String host = "127.0.0.1";
    private int port = 18600;
    private volatile long projectPathCacheVersion = Long.MIN_VALUE;

    public static void main(String[] args) throws Exception {
        new DashboardBridge().start(args);
    }

    private void start(String[] args) throws Exception {
        loadManagerDefaults();
        parseArgs(args);
        Runtime.getRuntime().addShutdownHook(new Thread(this::stopManagedStartedProjects, "dashboard-managed-project-shutdown"));

        HttpServer server = HttpServer.create(new InetSocketAddress(InetAddress.getByName(host), port), 0);
        server.createContext("/", this::handleRequest);
        server.setExecutor(Executors.newFixedThreadPool(Math.max(4, Runtime.getRuntime().availableProcessors())));
        server.start();

        System.out.println("Dashboard bridge started at: http://" + host + ":" + port + "/");
        System.out.println("Open the URL above in your browser. Press Ctrl+C to stop.");

        new CountDownLatch(1).await();
    }

    private void loadManagerDefaults() {
        try {
            if (!Files.exists(mappingFile)) {
                return;
            }

            String raw = Files.readString(mappingFile, UTF8);
            Matcher hostMatcher = HOST_PATTERN.matcher(raw);
            if (hostMatcher.find()) {
                host = hostMatcher.group(1);
            }

            Matcher portMatcher = PORT_PATTERN.matcher(raw);
            if (portMatcher.find()) {
                port = Integer.parseInt(portMatcher.group(1));
            }
        } catch (Exception ignored) {
        }
    }

    private void parseArgs(String[] args) {
        for (int index = 0; index < args.length; index++) {
            String arg = args[index];
            if (arg.startsWith("--host=")) {
                host = arg.substring("--host=".length());
            } else if (arg.equals("--host")) {
                host = nextArg(args, ++index, "host");
            } else if (arg.startsWith("--port=")) {
                port = Integer.parseInt(arg.substring("--port=".length()));
            } else if (arg.equals("--port")) {
                port = Integer.parseInt(nextArg(args, ++index, "port"));
            }
        }
    }

    private String nextArg(String[] args, int index, String name) {
        if (index >= args.length) {
            throw new IllegalArgumentException("Missing value for " + name);
        }
        return args[index];
    }

    private void handleRequest(HttpExchange exchange) throws IOException {
        try {
            String method = exchange.getRequestMethod().toUpperCase(Locale.ROOT);
            URI uri = exchange.getRequestURI();
            String path = uri.getPath();

            if ("/".equals(path) || "/index.html".equals(path) || "/pages/index.html".equals(path)) {
                sendFile(exchange, pagesRoot.resolve("index.html"), "text/html; charset=utf-8");
                return;
            }

            if ("/favicon.ico".equals(path)) {
                sendText(exchange, "", "text/plain; charset=utf-8", 204);
                return;
            }

            if ("/project-mapping.json".equals(path)) {
                sendFile(exchange, mappingFile, "application/json; charset=utf-8");
                return;
            }

            if (path.startsWith("/pages/")) {
                Path page = pagesRoot.resolve(path.substring("/pages/".length())).normalize();
                if (!page.startsWith(pagesRoot) || !Files.exists(page)) {
                    throw new IllegalArgumentException("Static page not found: " + page);
                }
                sendFile(exchange, page, contentType(page));
                return;
            }

            if (path.startsWith("/assets/")) {
                Path asset = assetsRoot.resolve(path.substring("/assets/".length())).normalize();
                if (!asset.startsWith(assetsRoot) || !Files.exists(asset)) {
                    throw new IllegalArgumentException("Static file not found: " + asset);
                }
                sendFile(exchange, asset, contentType(asset));
                return;
            }

            if ("GET".equals(method) && "/api/health".equals(path)) {
                sendJson(exchange, "{\"ok\":true,\"host\":\"" + escapeJson(host) + "\",\"port\":" + port + "}");
                return;
            }

            if ("GET".equals(method) && "/api/projects".equals(path)) {
                sendJson(exchange, readProjectsJson());
                return;
            }

            if ("GET".equals(method) && "/api/jars".equals(path)) {
                sendJson(exchange, readJarsJson());
                return;
            }

            if ("POST".equals(method) && "/api/jars/import".equals(path)) {
                Path tempJarFile = null;
                try {
                    String jarSourceFile = "";
                    String jarTargetFileName = "";

                    if (isMultipartForm(exchange)) {
                        MultipartFormData multipart = parseMultipartForm(exchange);
                        UploadedFilePart jarFile = multipart.files.get("jarFile");
                        if (jarFile == null || !jarFile.hasContent()) {
                            throw new IllegalArgumentException("请先选择要导入的 Jar 包。");
                        }

                        tempJarFile = writeTempUploadedFile("dashboard-import-jar-", jarFile.fileName, jarFile.content);
                        jarSourceFile = tempJarFile.toString();
                        jarTargetFileName = defaultFileName(jarFile.fileName, "imported.jar");
                    } else {
                        Map<String, String> form = parseQuery(readRequestBody(exchange));
                        jarSourceFile = form.getOrDefault("jarSourceFile", "");
                        jarTargetFileName = defaultFileName(form.get("jarTargetFileName"), defaultFileName(jarSourceFile, "imported.jar"));
                    }

                    if (jarSourceFile.isBlank()) {
                        throw new IllegalArgumentException("请先选择要导入的 Jar 包。");
                    }

                    List<String> args = new ArrayList<>();
                    args.add("-Action");
                    args.add("import-jar");
                    args.add("-JarSourceFile");
                    args.add(jarSourceFile);
                    if (!jarTargetFileName.isBlank()) {
                        args.add("-JarTargetFileName");
                        args.add(jarTargetFileName);
                    }
                    String response = runPowerShellAndCapture("api-helper.ps1", args.toArray(String[]::new));
                    invalidateCache("jars");
                    sendJson(exchange, response);
                } finally {
                    if (tempJarFile != null) {
                        Files.deleteIfExists(tempJarFile);
                    }
                }
                return;
            }

            if ("POST".equals(method) && "/api/jars/delete".equals(path)) {
                Map<String, String> form = parseQuery(readRequestBody(exchange));
                List<String> args = new ArrayList<>();
                args.add("-Action");
                args.add("delete-jar");
                addFormArg(args, form, "-JarSourceFile", "jarSourceFile");
                String response = runPowerShellAndCapture("api-helper.ps1", args.toArray(String[]::new));
                invalidateCache("jars");
                sendJson(exchange, response);
                return;
            }

            if ("GET".equals(method) && "/api/system-snapshot".equals(path)) {
                Map<String, String> query = parseQuery(uri.getRawQuery());
                boolean forceRefresh = isTruthyQueryValue(query.get("force"));
                boolean cacheOnly = isTruthyQueryValue(query.get("cacheOnly"));
                sendJson(exchange, readSystemSnapshotJson(forceRefresh, cacheOnly));
                return;
            }

            if ("GET".equals(method) && "/api/runtime".equals(path)) {
                sendJson(exchange, readLegacyRuntimeJson());
                return;
            }

            if ("GET".equals(method) && "/api/ports".equals(path)) {
                sendJson(exchange, readLegacyPortsJson());
                return;
            }

            if ("POST".equals(method) && "/api/ports/close".equals(path)) {
                Map<String, String> form = parseQuery(readRequestBody(exchange));
                int targetPid = parsePositiveInt(form.get("pid"), 0);
                if (targetPid == (int) ProcessHandle.current().pid()) {
                    sendJson(
                        exchange,
                        "{\"ok\":false,\"message\":\"Cannot close the current dashboard bridge process.\"}",
                        400
                    );
                    return;
                }
                List<String> args = new ArrayList<>();
                args.add("-Action");
                args.add("close-port-process");
                addFormArg(args, form, "-TargetPid", "pid");
                addFormArg(args, form, "-Port", "port");
                addFormArg(args, form, "-ProcessName", "processName");
                String response = runPowerShellAndCapture("api-helper.ps1", args.toArray(String[]::new));
                invalidateCache("system-snapshot");
                sendJson(exchange, response);
                return;
            }

            if ("GET".equals(method) && "/api/validate".equals(path)) {
                Map<String, String> query = parseQuery(uri.getRawQuery());
                List<String> args = new ArrayList<>();
                args.add("-Action");
                args.add("validate");
                if (query.containsKey("projectKey") && !query.get("projectKey").isBlank()) {
                    args.add("-ProjectKey");
                    args.add(query.get("projectKey"));
                }
                sendJson(exchange, runPowerShellAndCapture("api-helper.ps1", args.toArray(String[]::new)));
                return;
            }

            Matcher configMatcher = CONFIG_ROUTE.matcher(path);
            if ("GET".equals(method) && configMatcher.matches()) {
                String projectKey = URLDecoder.decode(configMatcher.group(1), UTF8);
                sendJson(exchange, readProjectConfigJson(projectKey));
                return;
            }

            Matcher artifactsMatcher = ARTIFACTS_ROUTE.matcher(path);
            if ("GET".equals(method) && artifactsMatcher.matches()) {
                String projectKey = URLDecoder.decode(artifactsMatcher.group(1), UTF8);
                Map<String, String> query = parseQuery(uri.getRawQuery());
                int tail = parsePositiveInt(query.get("tail"), 160);
                sendJson(exchange, readProjectArtifactsJson(projectKey, tail));
                return;
            }

            Matcher basicConfigMatcher = BASIC_CONFIG_ROUTE.matcher(path);
            if ("POST".equals(method) && basicConfigMatcher.matches()) {
                String projectKey = URLDecoder.decode(basicConfigMatcher.group(1), UTF8);
                Map<String, String> form = parseQuery(readRequestBody(exchange));
                List<String> args = new ArrayList<>();
                args.add("-Action");
                args.add("save-basic-config");
                args.add("-ProjectKey");
                args.add(projectKey);
                addFormArg(args, form, "-DbType", "dbType");
                addFormArg(args, form, "-DbUrl", "dbUrl");
                addFormArg(args, form, "-DbUsername", "dbUsername");
                addFormArg(args, form, "-DbPassword", "dbPassword");
                addFormArg(args, form, "-DbSalt", "dbSalt");
                String response = runPowerShellAndCapture("api-helper.ps1", args.toArray(String[]::new));
                invalidateProjectReadCache(projectKey);
                sendJson(exchange, response);
                return;
            }

            Matcher rawConfigMatcher = RAW_CONFIG_ROUTE.matcher(path);
            if ("POST".equals(method) && rawConfigMatcher.matches()) {
                String projectKey = URLDecoder.decode(rawConfigMatcher.group(1), UTF8);
                Path tempFile = Files.createTempFile("dashboard-config-", ".txt");
                try {
                    Files.writeString(tempFile, readRequestBody(exchange), UTF8);
                    String response = runPowerShellAndCapture(
                        "api-helper.ps1",
                        "-Action",
                        "save-raw-config",
                        "-ProjectKey",
                        projectKey,
                        "-ContentFile",
                        tempFile.toString()
                    );
                    invalidateProjectReadCache(projectKey);
                    sendJson(exchange, response);
                } finally {
                    Files.deleteIfExists(tempFile);
                }
                return;
            }

            Matcher logsMatcher = LOGS_ROUTE.matcher(path);
            if ("GET".equals(method) && logsMatcher.matches()) {
                String projectKey = URLDecoder.decode(logsMatcher.group(1), UTF8);
                Map<String, String> query = parseQuery(uri.getRawQuery());
                int tail = parsePositiveInt(query.get("tail"), 120);
                sendJson(exchange, readProjectLogsJson(projectKey, tail));
                return;
            }

            Matcher clearLogsMatcher = CLEAR_LOGS_ROUTE.matcher(path);
            if ("POST".equals(method) && clearLogsMatcher.matches()) {
                String projectKey = URLDecoder.decode(clearLogsMatcher.group(1), UTF8);
                String response = runPowerShellAndCapture("api-helper.ps1", "-Action", "clear-logs", "-ProjectKey", projectKey);
                invalidateProjectLogsCache(projectKey);
                sendJson(exchange, response);
                return;
            }

            if ("POST".equals(method) && "/api/logs/clear-all".equals(path)) {
                String response = runPowerShellAndCapture("api-helper.ps1", "-Action", "clear-all-logs");
                invalidateAllProjectReadCaches();
                sendJson(exchange, response);
                return;
            }

            Matcher deleteProjectMatcher = DELETE_PROJECT_ROUTE.matcher(path);
            if ("POST".equals(method) && deleteProjectMatcher.matches()) {
                String projectKey = URLDecoder.decode(deleteProjectMatcher.group(1), UTF8);
                String response = runPowerShellAndCapture("api-helper.ps1", "-Action", "delete-project", "-ProjectKey", projectKey);
                projectLifecycle.unmarkStarted(projectKey);
                invalidateProjectReadCache(projectKey);
                invalidateMappingReadCaches();
                sendJson(exchange, response);
                return;
            }

            if ("POST".equals(method) && "/api/projects/copy".equals(path)) {
                Map<String, String> form = parseQuery(readRequestBody(exchange));
                List<String> args = new ArrayList<>();
                args.add("-Action");
                args.add("copy-project");
                addFormArg(args, form, "-ProjectKey", "projectKey");
                addFormArg(args, form, "-NewProjectKey", "newProjectKey");
                addFormArg(args, form, "-NewDisplayName", "newDisplayName");
                addFormArg(args, form, "-NewServerPort", "newServerPort");
                addFormArg(args, form, "-JarSourceFile", "jarSourceFile");
                String response = runPowerShellAndCapture("api-helper.ps1", args.toArray(String[]::new));
                invalidateAllProjectReadCaches();
                invalidateMappingReadCaches();
                sendJson(exchange, response);
                return;
            }

            if ("POST".equals(method) && "/api/projects/import".equals(path)) {
                Path tempConfigFile = null;
                Path tempJarFile = null;
                Path tempStartScriptFile = null;
                Path tempStopScriptFile = null;
                try {
                    Map<String, String> form;
                    String jarSourceFile = "";
                    String configFileName = "";
                    String jarTargetFileName = "";
                    String startScriptTargetFileName = "";
                    String stopScriptTargetFileName = "";

                    if (isMultipartForm(exchange)) {
                        MultipartFormData multipart = parseMultipartForm(exchange);
                        form = multipart.fields;

                        UploadedFilePart jarFile = multipart.files.get("jarFile");
                        jarSourceFile = form.getOrDefault("jarSourceFile", "");
                        if (jarFile != null && jarFile.hasContent()) {
                            tempJarFile = writeTempUploadedFile("dashboard-import-jar-", jarFile.fileName, jarFile.content);
                            jarSourceFile = tempJarFile.toString();
                            jarTargetFileName = defaultFileName(jarFile.fileName, "project.jar");
                        }

                        UploadedFilePart configFile = multipart.files.get("configFile");
                        if (configFile != null && configFile.hasContent()) {
                            tempConfigFile = writeTempUploadedFile("dashboard-import-config-", configFile.fileName, configFile.content);
                            configFileName = defaultFileName(configFile.fileName, "application.properties");
                        }

                        UploadedFilePart startScriptFile = multipart.files.get("startScriptFile");
                        if (startScriptFile != null && startScriptFile.hasContent()) {
                            tempStartScriptFile = writeTempUploadedFile("dashboard-start-script-", startScriptFile.fileName, startScriptFile.content);
                            startScriptTargetFileName = defaultFileName(startScriptFile.fileName, "start.ps1");
                        }
                        UploadedFilePart stopScriptFile = multipart.files.get("stopScriptFile");
                        if (stopScriptFile != null && stopScriptFile.hasContent()) {
                            tempStopScriptFile = writeTempUploadedFile("dashboard-stop-script-", stopScriptFile.fileName, stopScriptFile.content);
                            stopScriptTargetFileName = defaultFileName(stopScriptFile.fileName, "stop.ps1");
                        }
                    } else {
                        form = parseQuery(readRequestBody(exchange));
                        jarSourceFile = form.getOrDefault("jarSourceFile", "");
                        jarTargetFileName = defaultFileName(form.get("jarTargetFileName"), "");

                        String configContent = form.getOrDefault("configContent", "");
                        if (!configContent.isBlank()) {
                            tempConfigFile = Files.createTempFile("dashboard-import-config-", ".txt");
                            Files.writeString(tempConfigFile, configContent, UTF8);
                            configFileName = defaultFileName(form.get("configFileName"), "application.properties");
                        }
                    }

                    List<String> args = new ArrayList<>();
                    args.add("-Action");
                    args.add("import-project");
                    addFormArg(args, form, "-NewProjectKey", "newProjectKey");
                    addFormArg(args, form, "-NewDisplayName", "newDisplayName");
                    addFormArg(args, form, "-NewServerPort", "newServerPort");
                    addFormArg(args, form, "-LaunchMode", "launchMode");
                    addFormArg(args, form, "-ResourceMode", "resourceMode");
                    addFormArg(args, form, "-ReadinessMode", "readinessMode");
                    addFormArg(args, form, "-StartScriptPath", "startScriptPath");
                    addFormArg(args, form, "-StopScriptPath", "stopScriptPath");
                    addFormArg(args, form, "-ConfigExternalPath", "configExternalPath");
                    if (jarSourceFile != null && !jarSourceFile.isBlank()) {
                        args.add("-JarSourceFile");
                        args.add(jarSourceFile);
                    }
                    if (jarTargetFileName != null && !jarTargetFileName.isBlank()) {
                        args.add("-JarTargetFileName");
                        args.add(jarTargetFileName);
                    }
                    if (tempConfigFile != null) {
                        args.add("-ContentFile");
                        args.add(tempConfigFile.toString());
                        args.add("-ConfigFileName");
                        args.add(configFileName);
                    }
                    if (tempStartScriptFile != null) {
                        args.add("-StartScriptSourceFile");
                        args.add(tempStartScriptFile.toString());
                        args.add("-StartScriptTargetFileName");
                        args.add(startScriptTargetFileName);
                    }
                    if (tempStopScriptFile != null) {
                        args.add("-StopScriptSourceFile");
                        args.add(tempStopScriptFile.toString());
                        args.add("-StopScriptTargetFileName");
                        args.add(stopScriptTargetFileName);
                    }
                    String response = runPowerShellAndCapture("api-helper.ps1", args.toArray(String[]::new));
                    invalidateAllProjectReadCaches();
                    invalidateMappingReadCaches();
                    sendJson(exchange, response);
                } finally {
                    if (tempConfigFile != null) {
                        Files.deleteIfExists(tempConfigFile);
                    }
                    if (tempJarFile != null) {
                        Files.deleteIfExists(tempJarFile);
                    }
                    if (tempStartScriptFile != null) {
                        Files.deleteIfExists(tempStartScriptFile);
                    }
                    if (tempStopScriptFile != null) {
                        Files.deleteIfExists(tempStopScriptFile);
                    }
                }
                return;
            }

            Matcher projectDetailMatcher = PROJECT_DETAIL_ROUTE.matcher(path);
            if ("POST".equals(method) && projectDetailMatcher.matches()) {
                String projectKey = URLDecoder.decode(projectDetailMatcher.group(1), UTF8);
                Map<String, String> form = parseQuery(readRequestBody(exchange));
                List<String> args = new ArrayList<>();
                args.add("-Action");
                args.add("save-project-detail");
                args.add("-ProjectKey");
                args.add(projectKey);
                addFormArg(args, form, "-JarSourceFile", "jarSourceFile");
                addFormArg(args, form, "-NewServerPort", "newServerPort");
                String response = runPowerShellAndCapture("api-helper.ps1", args.toArray(String[]::new));
                invalidateProjectReadCache(projectKey);
                invalidateMappingReadCaches();
                sendJson(exchange, response);
                return;
            }

            Matcher projectJarMatcher = PROJECT_JAR_ROUTE.matcher(path);
            if ("POST".equals(method) && projectJarMatcher.matches()) {
                String projectKey = URLDecoder.decode(projectJarMatcher.group(1), UTF8);
                Map<String, String> form = parseQuery(readRequestBody(exchange));
                List<String> args = new ArrayList<>();
                args.add("-Action");
                args.add("save-project-jar");
                args.add("-ProjectKey");
                args.add(projectKey);
                addFormArg(args, form, "-JarSourceFile", "jarSourceFile");
                String response = runPowerShellAndCapture("api-helper.ps1", args.toArray(String[]::new));
                invalidateProjectReadCache(projectKey);
                invalidateMappingReadCaches();
                sendJson(exchange, response);
                return;
            }

            Matcher startMatcher = START_ROUTE.matcher(path);
            if ("POST".equals(method) && startMatcher.matches()) {
                String projectKey = URLDecoder.decode(startMatcher.group(1), UTF8);
                String message = startProject(projectKey);
                projectLifecycle.markStarted(projectKey);
                invalidateCache("system-snapshot");
                invalidateProjectReadCache(projectKey);
                sendJson(exchange, "{\"ok\":true,\"projectKey\":\"" + escapeJson(projectKey) + "\",\"message\":\"" + escapeJson(message) + "\"}");
                return;
            }

            Matcher stopMatcher = STOP_ROUTE.matcher(path);
            if ("POST".equals(method) && stopMatcher.matches()) {
                String projectKey = URLDecoder.decode(stopMatcher.group(1), UTF8);
                runPowerShellAndCapture("stop-project.ps1", "-ProjectKey", projectKey);
                projectLifecycle.unmarkStarted(projectKey);
                invalidateCache("system-snapshot");
                invalidateProjectReadCache(projectKey);
                sendJson(exchange, "{\"ok\":true,\"projectKey\":\"" + escapeJson(projectKey) + "\",\"message\":\"Stop requested.\"}");
                return;
            }

            sendJson(exchange, "{\"ok\":false,\"message\":\"Not found\"}", 404);
        } catch (Exception exception) {
            sendJson(
                exchange,
                "{\"ok\":false,\"message\":\"" + escapeJson(errorMessage(exception)) + "\"}",
                500
            );
        }
    }

    private void addFormArg(List<String> args, Map<String, String> form, String parameterName, String formKey) {
        args.add(parameterName);
        args.add(form.getOrDefault(formKey, ""));
    }

    private boolean isMultipartForm(HttpExchange exchange) {
        return multipartParser.isMultipartForm(exchange);
    }

    private MultipartFormData parseMultipartForm(HttpExchange exchange) throws IOException {
        DashboardMultipartParser.MultipartFormData parsed = multipartParser.parseMultipartForm(exchange);
        MultipartFormData result = new MultipartFormData();
        result.fields.putAll(parsed.fields());
        for (Map.Entry<String, DashboardMultipartParser.UploadedFilePart> entry : parsed.files().entrySet()) {
            DashboardMultipartParser.UploadedFilePart file = entry.getValue();
            result.files.put(entry.getKey(), new UploadedFilePart(file.fieldName(), file.fileName(), file.content()));
        }
        return result;
    }

    private String extractMultipartBoundary(String contentType) {
        if (contentType == null || contentType.isBlank()) {
            throw new IllegalArgumentException("Missing multipart content type.");
        }

        for (String part : contentType.split(";")) {
            String trimmed = part.trim();
            if (!trimmed.startsWith("boundary=")) {
                continue;
            }

            String boundary = trimmed.substring("boundary=".length());
            if (boundary.startsWith("\"") && boundary.endsWith("\"") && boundary.length() >= 2) {
                boundary = boundary.substring(1, boundary.length() - 1);
            }
            if (!boundary.isBlank()) {
                return boundary;
            }
        }

        throw new IllegalArgumentException("Missing multipart boundary.");
    }

    private String extractDispositionParameter(String headersText, String parameterName) {
        Matcher matcher = Pattern.compile(parameterName + "=\"([^\"]*)\"").matcher(headersText);
        return matcher.find() ? matcher.group(1) : "";
    }

    private int indexOf(byte[] source, byte[] target, int fromIndex) {
        if (target.length == 0) {
            return fromIndex;
        }

        for (int index = Math.max(0, fromIndex); index <= source.length - target.length; index++) {
            boolean matched = true;
            for (int offset = 0; offset < target.length; offset++) {
                if (source[index + offset] != target[offset]) {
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

    private Path writeTempUploadedFile(String prefix, String originalFileName, byte[] content) throws IOException {
        Path tempFile = Files.createTempFile(prefix, fileSuffix(originalFileName, ".tmp"));
        Files.write(tempFile, content);
        return tempFile;
    }

    private String fileSuffix(String fileName, String fallback) {
        String normalized = defaultFileName(fileName, "");
        int dotIndex = normalized.lastIndexOf('.');
        if (dotIndex >= 0 && dotIndex < normalized.length() - 1) {
            return normalized.substring(dotIndex);
        }
        return fallback;
    }

    private String defaultFileName(String fileName, String fallback) {
        if (fileName == null || fileName.isBlank()) {
            return fallback;
        }

        String normalized = fileName.replace('\\', '/');
        int slashIndex = normalized.lastIndexOf('/');
        String baseName = slashIndex >= 0 ? normalized.substring(slashIndex + 1) : normalized;
        return baseName.isBlank() ? fallback : baseName;
    }

    private Path resolveImportJarPath(String jarSourceFile) {
        if (jarSourceFile == null || jarSourceFile.isBlank()) {
            throw new IllegalArgumentException("请选择已有 Jar 或上传新的 Jar 包。");
        }

        Path path = Paths.get(jarSourceFile);
        if (!path.isAbsolute()) {
            path = projectRoot.resolve(jarSourceFile);
        }
        path = path.normalize();

        if (!Files.exists(path)) {
            throw new IllegalArgumentException("Jar file not found: " + path);
        }
        return path;
    }

    private String readProjectsJson() throws Exception {
        return getCachedJson(
            "projects",
            PROJECTS_CACHE_MS,
            this::mappingFingerprint,
            () -> runPowerShellAndCapture("api-helper.ps1", "-Action", "projects")
        );
    }

    private String readJarsJson() throws Exception {
        return getCachedJson(
            "jars",
            JARS_CACHE_MS,
            this::mappingFingerprint,
            () -> runPowerShellAndCapture("api-helper.ps1", "-Action", "jars")
        );
    }

    private String readSystemSnapshotJson() throws Exception {
        return readSystemSnapshotJson(false, false);
    }

    private String readSystemSnapshotJson(boolean forceRefresh) throws Exception {
        return readSystemSnapshotJson(forceRefresh, false);
    }

    private String readSystemSnapshotJson(boolean forceRefresh, boolean cacheOnly) throws Exception {
        if (forceRefresh) {
            return refreshSystemSnapshotCacheNow();
        }

        long version = mappingFingerprint();
        if (cacheOnly) {
            String cached = responseCache.getIfPresent("system-snapshot", version);
            if (cached != null) {
                return cached;
            }
            return createEmptySystemSnapshotJson();
        }

        long now = System.currentTimeMillis();
        String cached = responseCache.getIfFresh("system-snapshot", version, now);
        if (cached != null) {
            return cached;
        }
        return getCachedJson("system-snapshot", SYSTEM_SNAPSHOT_CACHE_MS, this::mappingFingerprint, this::refreshSystemSnapshotCacheNow);
    }

    private String createEmptySystemSnapshotJson() {
        String updatedAt = Instant.now().toString();
        return "{"
            + "\"ok\":true,"
            + "\"runtime\":{\"items\":[]},"
            + "\"ports\":{\"items\":[],\"javaCount\":0,\"vueCount\":0,\"pythonCount\":0,\"total\":0},"
            + "\"updatedAt\":\"" + escapeJson(updatedAt) + "\","
            + "\"cacheOnly\":true,"
            + "\"empty\":true"
            + "}";
    }

    private String readLegacyRuntimeJson() throws Exception {
        String snapshot = readSystemSnapshotJson();
        String runtime = extractTopLevelJsonValue(snapshot, "runtime");
        if (runtime == null || runtime.isBlank()) {
            return runPowerShellAndCapture("api-helper.ps1", "-Action", "runtime");
        }

        String items = defaultJsonValue(extractTopLevelJsonValue(runtime, "items"), "[]");
        String updatedAt = defaultJsonValue(extractTopLevelJsonValue(snapshot, "updatedAt"), "\"\"");
        return "{\"ok\":true,\"items\":" + items + ",\"updatedAt\":" + updatedAt + "}";
    }

    private String readLegacyPortsJson() throws Exception {
        String snapshot = readSystemSnapshotJson();
        String ports = extractTopLevelJsonValue(snapshot, "ports");
        if (ports == null || ports.isBlank()) {
            return runPowerShellAndCapture("api-helper.ps1", "-Action", "ports");
        }

        String items = defaultJsonValue(extractTopLevelJsonValue(ports, "items"), "[]");
        String javaCount = defaultJsonValue(extractTopLevelJsonValue(ports, "javaCount"), "0");
        String vueCount = defaultJsonValue(extractTopLevelJsonValue(ports, "vueCount"), "0");
        String pythonCount = defaultJsonValue(extractTopLevelJsonValue(ports, "pythonCount"), "0");
        String total = defaultJsonValue(extractTopLevelJsonValue(ports, "total"), "0");
        String updatedAt = defaultJsonValue(extractTopLevelJsonValue(snapshot, "updatedAt"), "\"\"");

        return "{"
            + "\"ok\":true,"
            + "\"items\":" + items + ","
            + "\"javaCount\":" + javaCount + ","
            + "\"vueCount\":" + vueCount + ","
            + "\"pythonCount\":" + pythonCount + ","
            + "\"total\":" + total + ","
            + "\"updatedAt\":" + updatedAt
            + "}";
    }

    private String readProjectConfigJson(String projectKey) throws Exception {
        return getCachedJson(
            "project-config:" + projectKey,
            PROJECT_CONFIG_CACHE_MS,
            () -> projectConfigFingerprint(projectKey),
            () -> runPowerShellAndCapture("api-helper.ps1", "-Action", "project-config", "-ProjectKey", projectKey)
        );
    }

    private String readProjectLogsJson(String projectKey, int tail) throws Exception {
        return getCachedJson(
            "project-logs:" + projectKey + ":" + tail,
            PROJECT_LOGS_CACHE_MS,
            () -> projectLogsFingerprint(projectKey),
            () -> runPowerShellAndCapture("api-helper.ps1", "-Action", "logs", "-ProjectKey", projectKey, "-Tail", String.valueOf(tail))
        );
    }

    private String readProjectArtifactsJson(String projectKey, int tail) throws Exception {
        return getCachedJson(
            "project-artifacts:" + projectKey + ":" + tail,
            PROJECT_ARTIFACTS_CACHE_MS,
            () -> projectArtifactsFingerprint(projectKey),
            () -> runPowerShellAndCapture("api-helper.ps1", "-Action", "project-artifacts", "-ProjectKey", projectKey, "-Tail", String.valueOf(tail))
        );
    }

    private String refreshSystemSnapshotCacheNow() throws Exception {
        String body = runPowerShellAndCapture("api-helper.ps1", "-Action", "system-snapshot");
        long now = System.currentTimeMillis();
        responseCache.put("system-snapshot", body, now + SYSTEM_SNAPSHOT_CACHE_MS, mappingFingerprint());
        return body;
    }

    private String getCachedJson(
        String cacheKey,
        long ttlMs,
        LongSupplier versionSupplier,
        ThrowingSupplier<String> loader
    ) throws Exception {
        return responseCache.getCachedJson(cacheKey, ttlMs, versionSupplier, loader::get);
    }

    private void invalidateMappingReadCaches() {
        invalidateCache("projects", "jars", "system-snapshot");
        projectPathCache.clear();
        projectPathCacheVersion = Long.MIN_VALUE;
    }

    private void invalidateProjectReadCache(String projectKey) {
        invalidateCache("system-snapshot");
        invalidateCachePrefix("project-config:" + projectKey);
        invalidateProjectLogsCache(projectKey);
        invalidateCachePrefix("project-artifacts:" + projectKey + ":");
    }

    private void invalidateProjectLogsCache(String projectKey) {
        invalidateCachePrefix("project-logs:" + projectKey + ":");
        invalidateCachePrefix("project-artifacts:" + projectKey + ":");
    }

    private void invalidateAllProjectReadCaches() {
        invalidateCachePrefix("project-config:");
        invalidateCachePrefix("project-logs:");
        invalidateCachePrefix("project-artifacts:");
    }

    private void invalidateCache(String... cacheKeys) {
        responseCache.invalidate(cacheKeys);
    }

    private void invalidateCachePrefix(String prefix) {
        responseCache.invalidatePrefix(prefix);
    }

    private void invalidateCacheEntry(String cacheKey) {
        responseCache.invalidate(cacheKey);
    }

    private long mappingFingerprint() {
        try {
            if (!Files.exists(mappingFile)) {
                return 0L;
            }
            return Files.getLastModifiedTime(mappingFile).toMillis();
        } catch (IOException ignored) {
            return 0L;
        }
    }

    private long projectConfigFingerprint(String projectKey) {
        ProjectPaths projectPaths = getProjectPaths(projectKey);
        if (projectPaths == null) {
            return mappingFingerprint();
        }
        return mixFingerprint(mappingFingerprint(), fileFingerprint(projectPaths.configFile));
    }

    private long projectLogsFingerprint(String projectKey) {
        ProjectPaths projectPaths = getProjectPaths(projectKey);
        if (projectPaths == null) {
            return mappingFingerprint();
        }
        return mixFingerprint(mappingFingerprint(), logDirectoryFingerprint(projectPaths.logDir));
    }

    private long projectArtifactsFingerprint(String projectKey) {
        return mixFingerprint(projectConfigFingerprint(projectKey), projectLogsFingerprint(projectKey));
    }

    private ProjectPaths getProjectPaths(String projectKey) {
        long version = mappingFingerprint();
        if (projectPathCacheVersion != version) {
            synchronized (projectPathCache) {
                if (projectPathCacheVersion != version) {
                    projectPathCache.clear();
                    projectPathCache.putAll(loadProjectPaths());
                    projectPathCacheVersion = version;
                }
            }
        }
        return projectPathCache.get(projectKey);
    }

    private Map<String, ProjectPaths> loadProjectPaths() {
        Map<String, ProjectPaths> result = new HashMap<>();
        try {
            if (!Files.exists(mappingFile)) {
                return result;
            }

            String raw = Files.readString(mappingFile, UTF8);
            int projectsIndex = raw.indexOf("\"projects\"");
            if (projectsIndex < 0) {
                return result;
            }

            int arrayStart = raw.indexOf('[', projectsIndex);
            if (arrayStart < 0) {
                return result;
            }

            int depth = 0;
            int objectStart = -1;
            for (int index = arrayStart + 1; index < raw.length(); index++) {
                char current = raw.charAt(index);
                if (current == '{') {
                    if (depth == 0) {
                        objectStart = index;
                    }
                    depth += 1;
                } else if (current == '}') {
                    if (depth <= 0) {
                        continue;
                    }
                    depth -= 1;
                    if (depth == 0 && objectStart >= 0) {
                        String block = raw.substring(objectStart, index + 1);
                        String projectKey = extractJsonField(block, PROJECT_KEY_PATTERN);
                        if (projectKey != null && !projectKey.isBlank()) {
                            Path configFile = resolveProjectPath(extractJsonField(block, CONFIG_FILE_PATTERN));
                            Path logDir = resolveProjectPath(extractJsonField(block, LOG_DIR_PATTERN));
                            result.put(projectKey, new ProjectPaths(configFile, logDir));
                        }
                        objectStart = -1;
                    }
                } else if (current == ']' && depth == 0) {
                    break;
                }
            }
        } catch (Exception ignored) {
            return result;
        }
        return result;
    }

    private Path resolveProjectPath(String value) {
        if (value == null || value.isBlank()) {
            return null;
        }
        Path path = Paths.get(value);
        if (!path.isAbsolute()) {
            path = projectRoot.resolve(value);
        }
        return path.normalize();
    }

    private String extractJsonField(String text, Pattern pattern) {
        Matcher matcher = pattern.matcher(text);
        if (!matcher.find()) {
            return "";
        }
        return unescapeJsonString(matcher.group(1));
    }

    private String unescapeJsonString(String value) {
        StringBuilder builder = new StringBuilder(value.length());
        for (int index = 0; index < value.length(); index++) {
            char current = value.charAt(index);
            if (current == '\\' && index + 1 < value.length()) {
                char next = value.charAt(index + 1);
                switch (next) {
                    case '\\', '/', '"' -> {
                        builder.append(next);
                        index += 1;
                        continue;
                    }
                    case 'b' -> {
                        builder.append('\b');
                        index += 1;
                        continue;
                    }
                    case 'f' -> {
                        builder.append('\f');
                        index += 1;
                        continue;
                    }
                    case 'n' -> {
                        builder.append('\n');
                        index += 1;
                        continue;
                    }
                    case 'r' -> {
                        builder.append('\r');
                        index += 1;
                        continue;
                    }
                    case 't' -> {
                        builder.append('\t');
                        index += 1;
                        continue;
                    }
                    case 'u' -> {
                        if (index + 5 < value.length()) {
                            String hex = value.substring(index + 2, index + 6);
                            if (isHexValue(hex)) {
                                builder.append((char) Integer.parseInt(hex, 16));
                                index += 5;
                                continue;
                            }
                        }
                    }
                    default -> {
                    }
                }
            }
            builder.append(current);
        }
        return builder.toString();
    }

    private long fileFingerprint(Path path) {
        if (path == null || !Files.exists(path)) {
            return 0L;
        }
        try {
            return mixFingerprint(Files.getLastModifiedTime(path).toMillis(), Files.size(path));
        } catch (IOException ignored) {
            return 0L;
        }
    }

    private long logDirectoryFingerprint(Path logDir) {
        if (logDir == null || !Files.isDirectory(logDir)) {
            return 0L;
        }

        long fingerprint = 0L;
        fingerprint = mixFingerprint(fingerprint, latestFileFingerprint(logDir, ".out.log"));
        fingerprint = mixFingerprint(fingerprint, latestFileFingerprint(logDir, ".err.log"));
        return fingerprint;
    }

    private long latestFileFingerprint(Path directory, String suffix) {
        long latestModified = 0L;
        long latestSize = 0L;
        try (var stream = Files.list(directory)) {
            for (Path path : stream.filter(Files::isRegularFile).toList()) {
                String fileName = path.getFileName().toString().toLowerCase(Locale.ROOT);
                if (!fileName.endsWith(suffix)) {
                    continue;
                }

                long modified = Files.getLastModifiedTime(path).toMillis();
                long size = Files.size(path);
                if (modified > latestModified || (modified == latestModified && size > latestSize)) {
                    latestModified = modified;
                    latestSize = size;
                }
            }
        } catch (IOException ignored) {
            return 0L;
        }
        return mixFingerprint(latestModified, latestSize);
    }

    private long mixFingerprint(long left, long right) {
        return (left * 31L) ^ right;
    }

    private String defaultJsonValue(String value, String fallback) {
        return value == null || value.isBlank() ? fallback : value;
    }

    private String extractTopLevelJsonValue(String json, String fieldName) {
        if (json == null || json.isBlank() || fieldName == null || fieldName.isBlank()) {
            return null;
        }

        String quotedFieldName = "\"" + fieldName + "\"";
        boolean inString = false;
        boolean escaping = false;
        int objectDepth = 0;

        for (int index = 0; index < json.length(); index++) {
            char current = json.charAt(index);
            if (inString) {
                if (escaping) {
                    escaping = false;
                } else if (current == '\\') {
                    escaping = true;
                } else if (current == '"') {
                    inString = false;
                }
                continue;
            }

            if (current == '"') {
                if (objectDepth == 1 && json.startsWith(quotedFieldName, index)) {
                    int cursor = index + quotedFieldName.length();
                    while (cursor < json.length() && Character.isWhitespace(json.charAt(cursor))) {
                        cursor++;
                    }
                    if (cursor < json.length() && json.charAt(cursor) == ':') {
                        cursor++;
                        while (cursor < json.length() && Character.isWhitespace(json.charAt(cursor))) {
                            cursor++;
                        }
                        if (cursor >= json.length()) {
                            return null;
                        }

                        int valueEnd = findJsonValueEnd(json, cursor);
                        return valueEnd > cursor ? json.substring(cursor, valueEnd) : null;
                    }
                }

                inString = true;
                continue;
            }

            if (current == '{') {
                objectDepth++;
            } else if (current == '}') {
                objectDepth--;
            }
        }

        return null;
    }

    private int findJsonValueEnd(String json, int start) {
        char first = json.charAt(start);
        if (first == '"') {
            boolean escaping = false;
            for (int index = start + 1; index < json.length(); index++) {
                char current = json.charAt(index);
                if (escaping) {
                    escaping = false;
                    continue;
                }
                if (current == '\\') {
                    escaping = true;
                    continue;
                }
                if (current == '"') {
                    return index + 1;
                }
            }
            return json.length();
        }

        if (first == '{' || first == '[') {
            int depth = 0;
            boolean inString = false;
            boolean escaping = false;
            for (int index = start; index < json.length(); index++) {
                char current = json.charAt(index);
                if (inString) {
                    if (escaping) {
                        escaping = false;
                    } else if (current == '\\') {
                        escaping = true;
                    } else if (current == '"') {
                        inString = false;
                    }
                    continue;
                }

                if (current == '"') {
                    inString = true;
                    continue;
                }

                if (current == '{' || current == '[') {
                    depth++;
                } else if (current == '}' || current == ']') {
                    depth--;
                    if (depth == 0) {
                        return index + 1;
                    }
                }
            }
            return json.length();
        }

        for (int index = start; index < json.length(); index++) {
            char current = json.charAt(index);
            if (current == ',' || current == '}') {
                return index;
            }
        }
        return json.length();
    }

    private int parsePositiveInt(String value, int fallback) {
        if (value == null || value.isBlank()) {
            return fallback;
        }

        try {
            int parsed = Integer.parseInt(value.trim());
            return parsed > 0 ? parsed : fallback;
        } catch (NumberFormatException ignored) {
            return fallback;
        }
    }

    private boolean isTruthyQueryValue(String value) {
        if (value == null || value.isBlank()) {
            return false;
        }

        String normalized = value.trim().toLowerCase(Locale.ROOT);
        return "1".equals(normalized)
            || "true".equals(normalized)
            || "yes".equals(normalized)
            || "on".equals(normalized);
    }

    private ExtractedConfigFile extractConfigFromJar(Path jarPath) throws IOException {
        try (ZipFile zipFile = new ZipFile(jarPath.toFile())) {
            String bootstrap = firstNonBlank(
                readZipEntryText(zipFile, "BOOT-INF/classes/bootstrap.properties"),
                readZipEntryText(zipFile, "bootstrap.properties")
            );
            String application = firstNonBlank(
                readZipEntryText(zipFile, "BOOT-INF/classes/application.properties"),
                readZipEntryText(zipFile, "application.properties")
            );

            if ((bootstrap == null || bootstrap.isBlank()) && (application == null || application.isBlank())) {
                throw new IllegalArgumentException("Jar 中未找到内置 application.properties 或 bootstrap.properties，请手动导入外部配置文件。");
            }

            List<String> sections = new ArrayList<>();
            if (bootstrap != null && !bootstrap.isBlank()) {
                sections.add(trimTrailingLineBreaks(bootstrap));
            }
            if (application != null && !application.isBlank()) {
                if (!sections.isEmpty()) {
                    sections.add("");
                }
                sections.add(trimTrailingLineBreaks(application));
            }

            String content = String.join(System.lineSeparator(), sections);
            if (!content.endsWith(System.lineSeparator())) {
                content += System.lineSeparator();
            }

            return new ExtractedConfigFile("application.properties", content);
        }
    }

    private String readZipEntryText(ZipFile zipFile, String entryName) throws IOException {
        java.util.zip.ZipEntry entry = zipFile.getEntry(entryName);
        if (entry == null) {
            return "";
        }

        try (InputStream inputStream = zipFile.getInputStream(entry)) {
            return normalizeImportedProperties(decodeZipEntryText(inputStream.readAllBytes()));
        }
    }

    private String decodeZipEntryText(byte[] content) {
        Charset[] candidates = new Charset[] { UTF8, GB18030 };
        for (Charset charset : candidates) {
            try {
                return decodeTextStrict(content, charset);
            } catch (CharacterCodingException ignored) {
            }
        }

        return new String(content, UTF8);
    }

    private String decodeTextStrict(byte[] content, Charset charset) throws CharacterCodingException {
        CharsetDecoder decoder = charset.newDecoder();
        decoder.onMalformedInput(CodingErrorAction.REPORT);
        decoder.onUnmappableCharacter(CodingErrorAction.REPORT);
        return decoder.decode(ByteBuffer.wrap(content)).toString();
    }

    private String normalizeImportedProperties(String content) {
        if (content == null || content.isEmpty()) {
            return "";
        }

        return decodeJavaUnicodeEscapes(content).replace("\uFEFF", "");
    }

    private String decodeJavaUnicodeEscapes(String value) {
        StringBuilder builder = new StringBuilder(value.length());
        for (int index = 0; index < value.length(); index++) {
            char current = value.charAt(index);
            if (current == '\\' && index + 5 < value.length() && value.charAt(index + 1) == 'u') {
                String hex = value.substring(index + 2, index + 6);
                if (isHexValue(hex)) {
                    builder.append((char) Integer.parseInt(hex, 16));
                    index += 5;
                    continue;
                }
            }

            builder.append(current);
        }
        return builder.toString();
    }

    private boolean isHexValue(String value) {
        for (int index = 0; index < value.length(); index++) {
            char current = value.charAt(index);
            boolean digit = current >= '0' && current <= '9';
            boolean lower = current >= 'a' && current <= 'f';
            boolean upper = current >= 'A' && current <= 'F';
            if (!digit && !lower && !upper) {
                return false;
            }
        }
        return true;
    }

    private String firstNonBlank(String... values) {
        for (String value : values) {
            if (value != null && !value.isBlank()) {
                return value;
            }
        }
        return "";
    }

    private String trimTrailingLineBreaks(String value) {
        int end = value.length();
        while (end > 0) {
            char current = value.charAt(end - 1);
            if (current != '\n' && current != '\r') {
                break;
            }
            end--;
        }
        return value.substring(0, end);
    }

    private String runPowerShellAndCapture(String scriptName, String... args) throws Exception {
        return scriptRunner.runPowerShellAndCapture(scriptName, args);
    }

    private void stopManagedStartedProjects() {
        backgroundExecutor.shutdownNow();
        projectLifecycle.stopManagedStartedProjects();
    }

    private byte[] readRequestBodyBytes(HttpExchange exchange) throws IOException {
        try (InputStream inputStream = exchange.getRequestBody()) {
            return inputStream.readAllBytes();
        }
    }

    private String readRequestBody(HttpExchange exchange) throws IOException {
        return new String(readRequestBodyBytes(exchange), UTF8);
    }

    private String startProject(String projectKey) throws Exception {
        return projectLifecycle.startProject(projectKey);
    }

    private void spawnPowerShell(String scriptName, String... args) throws Exception {
        scriptRunner.spawnPowerShell(scriptName, args);
    }

    private Map<String, String> parseQuery(String rawQuery) {
        Map<String, String> values = new LinkedHashMap<>();
        if (rawQuery == null || rawQuery.isBlank()) {
            return values;
        }

        for (String pair : rawQuery.split("&")) {
            if (pair.isBlank()) {
                continue;
            }

            String[] parts = pair.split("=", 2);
            String key = URLDecoder.decode(parts[0], UTF8);
            String value = parts.length > 1 ? URLDecoder.decode(parts[1], UTF8) : "";
            values.put(key, value);
        }
        return values;
    }

    private void sendFile(HttpExchange exchange, Path file, String contentType) throws IOException {
        responder.sendFile(exchange, file, contentType);
    }

    private void sendJson(HttpExchange exchange, String json) throws IOException {
        responder.sendJson(exchange, json);
    }

    private void sendJson(HttpExchange exchange, String json, int statusCode) throws IOException {
        responder.sendJson(exchange, json, statusCode);
    }

    private void sendText(HttpExchange exchange, String text, String contentType, int statusCode) throws IOException {
        responder.sendText(exchange, text, contentType, statusCode);
    }

    private void sendBytes(HttpExchange exchange, byte[] payload, String contentType, int statusCode) throws IOException {
        responder.sendBytes(exchange, payload, contentType, statusCode);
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
            long requestedTime = ZonedDateTime.parse(ifModifiedSince, HTTP_DATE_FORMATTER).toInstant().toEpochMilli();
            return (lastModified / 1000L) <= (requestedTime / 1000L);
        } catch (Exception ignored) {
            return false;
        }
    }

    private String buildFileEtag(Path file, long lastModified) throws IOException {
        return "\"" + Long.toHexString(lastModified) + "-" + Long.toHexString(Files.size(file)) + "-" + escapeJson(file.getFileName().toString()) + "\"";
    }

    private String formatHttpDate(long epochMillis) {
        return HTTP_DATE_FORMATTER.format(Instant.ofEpochMilli(epochMillis));
    }

    private String contentType(Path file) {
        return responder.contentType(file);
    }

    private String errorMessage(Exception exception) {
        return exception.getMessage() == null ? exception.toString() : exception.getMessage();
    }

    private String lastMeaningfulLine(String value, String fallback) {
        if (value == null || value.isBlank()) {
            return fallback;
        }

        String[] lines = value.split("\\R");
        for (int index = lines.length - 1; index >= 0; index--) {
            String candidate = lines[index].trim();
            if (!candidate.isEmpty()) {
                return candidate;
            }
        }
        return fallback;
    }

    private String escapeJson(String value) {
        StringBuilder builder = new StringBuilder();
        for (int index = 0; index < value.length(); index++) {
            char ch = value.charAt(index);
            switch (ch) {
                case '"' -> builder.append("\\\"");
                case '\\' -> builder.append("\\\\");
                case '\n' -> builder.append("\\n");
                case '\r' -> builder.append("\\r");
                case '\t' -> builder.append("\\t");
                default -> builder.append(ch);
            }
        }
        return builder.toString();
    }
}
