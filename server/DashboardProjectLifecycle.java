import java.util.ArrayList;
import java.util.List;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;

final class DashboardProjectLifecycle {
    private final DashboardScriptRunner scriptRunner;
    private final Set<String> managedStartedProjects = ConcurrentHashMap.newKeySet();

    DashboardProjectLifecycle(DashboardScriptRunner scriptRunner) {
        this.scriptRunner = scriptRunner;
    }

    String startProject(String projectKey) throws Exception {
        return scriptRunner.startProject(projectKey);
    }

    void markStarted(String projectKey) {
        managedStartedProjects.add(projectKey);
    }

    void unmarkStarted(String projectKey) {
        managedStartedProjects.remove(projectKey);
    }

    void stopManagedStartedProjects() {
        List<String> projectKeys = new ArrayList<>(managedStartedProjects);
        if (projectKeys.isEmpty()) {
            return;
        }

        System.out.println("Stopping projects started by this manager session...");
        for (String projectKey : projectKeys) {
            try {
                System.out.println("Stopping managed project: " + projectKey);
                scriptRunner.runPowerShellAndCapture("stop-project.ps1", "-ProjectKey", projectKey);
            } catch (Exception exception) {
                System.err.println("Failed to stop managed project " + projectKey + ": " + errorMessage(exception));
            } finally {
                managedStartedProjects.remove(projectKey);
            }
        }
    }

    private String errorMessage(Exception exception) {
        return exception.getMessage() == null ? exception.toString() : exception.getMessage();
    }
}
