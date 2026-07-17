# Startup Scripts

Use `start-project.cmd` to launch a project by `projectKey` from `project-mapping.json`.
Use `..\launch-manager.cmd` or `server\run-dashboard.cmd` to start the local management console and open the frontend.

## Usage

```bat
scripts\start-project.cmd authm-center
```

```bat
launch-manager.cmd
```

## Notes

- The script reads the normalized launch model: `launchMode`, Jar/config/script paths, logs, Java, work directory, and port. Legacy `resourceMode` and `readinessMode` values remain supported.
- Supported launch modes are `standard-permission`, `standalone-jar`, and `custom-script`.
- New custom-script projects reference external `.ps1`, `.cmd`, or `.bat` files and always use their configured service port for readiness. A launcher script may exit after spawning Tomcat, Nginx, or another daemon; the listener PID is persisted when the port opens.
- Runtime ownership is persisted under `logs/.runtime` using PID plus process start time so stop operations do not depend on Jar equality.
- Run `test-import-modes.ps1` to exercise all import modes, legacy compatibility, and a daemonizing custom-script start/stop lifecycle in an isolated temporary workspace directory.
- Logs are written to the project's `logDir` with timestamped `.out.log` and `.err.log` files.
- The dashboard launcher reads `manager.host` and `manager.port` from `project-mapping.json`, compiles `DashboardBridge.java` when needed, starts the bridge, waits for `/api/health`, and then opens the browser.
