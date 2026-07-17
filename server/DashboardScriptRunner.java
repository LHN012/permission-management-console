import java.io.InputStream;
import java.nio.charset.Charset;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.TimeUnit;

final class DashboardScriptRunner {
    private static final Charset UTF8 = StandardCharsets.UTF_8;

    private final Path projectRoot;
    private final Path scriptsRoot;

    DashboardScriptRunner(Path projectRoot, Path scriptsRoot) {
        this.projectRoot = projectRoot;
        this.scriptsRoot = scriptsRoot;
    }

    String runPowerShellAndCapture(String scriptName, String... args) throws Exception {
        Process process = new ProcessBuilder(buildPowerShellCommand(scriptName, args))
            .directory(projectRoot.toFile())
            .redirectErrorStream(true)
            .start();

        String output;
        try (InputStream inputStream = process.getInputStream()) {
            output = new String(inputStream.readAllBytes(), UTF8).trim();
        }

        int exitCode = process.waitFor();
        if (exitCode != 0) {
            throw new IllegalStateException(output.isBlank() ? "Script failed: " + scriptName : output);
        }

        return output.isBlank() ? "{\"ok\":true}" : output;
    }

    String startProject(String projectKey) throws Exception {
        runPowerShellAndCapture("api-helper.ps1", "-Action", "assert-valid", "-ProjectKey", projectKey);

        Process process = new ProcessBuilder(buildPowerShellCommand("start-project.ps1", "-ProjectKey", projectKey, "-Silent"))
            .directory(projectRoot.toFile())
            .redirectErrorStream(true)
            .start();

        boolean finished = process.waitFor(30, TimeUnit.SECONDS);
        if (!finished) {
            return "Start request accepted.";
        }

        String output;
        try (InputStream inputStream = process.getInputStream()) {
            output = new String(inputStream.readAllBytes(), UTF8).trim();
        }

        int exitCode = process.waitFor();
        if (exitCode != 0) {
            throw new IllegalStateException(lastMeaningfulLine(output, "Project failed to start."));
        }

        return lastMeaningfulLine(output, "Start request completed.");
    }

    void spawnPowerShell(String scriptName, String... args) throws Exception {
        new ProcessBuilder(buildPowerShellCommand(scriptName, args))
            .directory(projectRoot.toFile())
            .redirectOutput(ProcessBuilder.Redirect.DISCARD)
            .redirectError(ProcessBuilder.Redirect.DISCARD)
            .start();
    }

    private List<String> buildPowerShellCommand(String scriptName, String... args) {
        Path scriptPath = scriptsRoot.resolve(scriptName);
        if (!Files.exists(scriptPath)) {
            throw new IllegalArgumentException("Script not found: " + scriptPath);
        }

        List<String> command = new ArrayList<>();
        command.add("powershell");
        command.add("-NoProfile");
        command.add("-ExecutionPolicy");
        command.add("Bypass");
        command.add("-File");
        command.add(scriptPath.toString());
        for (String arg : args) {
            command.add(arg);
        }
        return command;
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
}
