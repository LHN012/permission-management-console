(function () {
  "use strict";

  const search = new URLSearchParams(window.location.search);
  const validPanels = ["detail", "basic", "advanced"];
  const AUTO_SYNC_STORAGE_KEY = "permission-dashboard.auto-sync-interval-ms";
  const DEFAULT_AUTO_SYNC_INTERVAL_MS = 60000;
  const AUTO_SYNC_INTERVALS = new Set([0, 30000, 60000, 300000, 1800000, 3600000]);
  const AUTO_SYNC_LABELS = {
    0: "--",
    30000: "30s",
    60000: "60s",
    300000: "5min",
    1800000: "30min",
    3600000: "1h"
  };

  const state = {
    projects: [],
    runtime: [],
    ports: [],
    manager: null,
    availableJars: [],
    selectedKey: search.get("projectKey") || null,
    config: null,
    logs: null,
    activePanel: validPanels.includes(search.get("type")) ? search.get("type") : "detail",
    dialogMode: null,
    dialogLaunchMode: "standard-permission",
    bridgeOk: false,
    autoSyncIntervalMs: DEFAULT_AUTO_SYNC_INTERVAL_MS
  };

  const refs = {
    projectList: document.getElementById("project-list"),
    projectEmpty: document.getElementById("project-empty"),
    projectCountNote: document.getElementById("project-count-note"),
    runtimeBody: document.getElementById("runtime-body"),
    portsBody: document.getElementById("ports-body"),
    metricProjects: document.getElementById("metric-projects"),
    metricRunning: document.getElementById("metric-running"),
    metricPorts: document.getElementById("metric-ports"),
    metricRefresh: document.getElementById("metric-refresh"),
    metricRefreshNote: document.getElementById("metric-refresh-note"),
    autoSyncInterval: document.getElementById("auto-sync-interval"),
    bridgeStatus: document.getElementById("bridge-status"),
    bridgeStatusChip: document.getElementById("bridge-status-chip"),
    selectedProjectLabel: document.getElementById("selected-project-label"),
    validationBox: document.getElementById("validation-box"),
    toast: document.getElementById("toast"),
    logsCard: document.getElementById("logs-card"),
    logsProjectLabel: document.getElementById("logs-project-label"),
    logFileName: document.getElementById("log-file-name"),
    logUpdatedAt: document.getElementById("log-updated-at"),
    logContent: document.getElementById("log-content"),
    logDialog: {
      backdrop: document.getElementById("log-dialog"),
      projectLabel: document.getElementById("log-dialog-project-label"),
      fileName: document.getElementById("log-dialog-file-name"),
      updatedAt: document.getElementById("log-dialog-updated-at"),
      syncNote: document.getElementById("log-dialog-sync-note"),
      content: document.getElementById("log-dialog-content")
    },
    toggleDbPassword: document.getElementById("toggle-db-password"),
    rawConfigEditor: document.getElementById("raw-config-editor"),
    projectJarSelect: document.getElementById("project-jar-select"),
    jarManager: {
      backdrop: document.getElementById("jar-dialog"),
      count: document.getElementById("jar-dialog-count"),
      list: document.getElementById("jar-list"),
      empty: document.getElementById("jar-empty"),
      message: document.getElementById("jar-dialog-message"),
      file: document.getElementById("managed-jar-file")
    },
    summary: {
      projectKey: document.getElementById("summary-project-key"),
      projectName: document.getElementById("summary-project-name"),
      appCode: document.getElementById("summary-app-code"),
      dbType: document.getElementById("summary-db-type"),
      dbHost: document.getElementById("summary-db-host")
    },
    fields: {
      serverPort: document.getElementById("f-server-port"),
      configFile: document.getElementById("f-config-file"),
      logDir: document.getElementById("f-log-dir"),
      dbName: document.getElementById("f-db-name"),
      dbUsername: document.getElementById("f-db-username"),
      dbUrl: document.getElementById("f-db-url"),
      jarPathNote: document.getElementById("project-jar-note")
    },
    basic: {
      dbType: document.getElementById("db-type"),
      dbUrl: document.getElementById("db-url"),
      dbUsername: document.getElementById("db-username"),
      dbPassword: document.getElementById("db-password"),
      dbSalt: document.getElementById("db-salt")
    },
    dialog: {
      backdrop: document.getElementById("project-dialog"),
      title: document.getElementById("dialog-title"),
      subtitle: document.getElementById("dialog-subtitle"),
      sourceRow: document.getElementById("dialog-source-row"),
      sourceProject: document.getElementById("dialog-source-project"),
      projectKey: document.getElementById("dialog-project-key"),
      displayName: document.getElementById("dialog-display-name"),
      serverPort: document.getElementById("dialog-server-port"),
      launchModeRow: document.getElementById("dialog-launch-mode-row"),
      launchModeInputs: Array.from(document.querySelectorAll("[data-launch-mode]")),
      jarSelectRow: document.getElementById("dialog-jar-select-row"),
      jarSelectLabel: document.getElementById("dialog-jar-select-label"),
      jarSelect: document.getElementById("dialog-jar-select"),
      jarFileRow: document.getElementById("dialog-jar-file-row"),
      jarFile: document.getElementById("dialog-jar-file"),
      jarFileName: document.getElementById("dialog-jar-file-name"),
      fileRow: document.getElementById("dialog-file-row"),
      configFileLabel: document.getElementById("dialog-config-file-label"),
      configFile: document.getElementById("dialog-config-file"),
      configFileName: document.getElementById("dialog-config-file-name"),
      customExternal: document.getElementById("dialog-custom-external"),
      startScriptPath: document.getElementById("dialog-start-script-path"),
      stopScriptPath: document.getElementById("dialog-stop-script-path"),
      message: document.getElementById("dialog-message"),
      submit: document.querySelector("[data-action='submit-project-dialog']")
    },
    actions: {
      startSelected: document.querySelector("[data-action='start-selected']"),
      stopSelected: document.querySelector("[data-action='stop-selected']"),
      saveProjectDetail: document.querySelector("[data-action='save-project-detail']")
    }
  };

  const ui = {
    refreshAllPromise: null,
    pendingActionPromise: null,
    autoSyncTimer: null,
    logDialogTimer: null,
    logDialogProjectKey: null,
    logDialogLoading: false
  };

  const common = window.DashboardCommon || {};
  const request = common.createRequestClient ? common.createRequestClient() : null;

  function showToast(message, isError) {
    if (common.showToast) {
      common.showToast(refs.toast, message, isError);
      return;
    }

    throw new Error("DashboardCommon is not loaded.");
  }

  function toArray(value) {
    if (Array.isArray(value)) {
      return value;
    }
    if (!value) {
      return [];
    }
    return [value];
  }

  function normalizeAutoSyncInterval(value) {
    if (value === null || value === undefined || value === "") {
      return DEFAULT_AUTO_SYNC_INTERVAL_MS;
    }

    const interval = Number(value);
    return AUTO_SYNC_INTERVALS.has(interval) ? interval : DEFAULT_AUTO_SYNC_INTERVAL_MS;
  }

  function readAutoSyncInterval() {
    try {
      return normalizeAutoSyncInterval(window.localStorage.getItem(AUTO_SYNC_STORAGE_KEY));
    } catch (error) {
      return DEFAULT_AUTO_SYNC_INTERVAL_MS;
    }
  }

  function saveAutoSyncInterval(interval) {
    try {
      window.localStorage.setItem(AUTO_SYNC_STORAGE_KEY, String(interval));
    } catch (error) {
    }
  }

  function getAutoSyncLabel(interval) {
    return AUTO_SYNC_LABELS[interval] || AUTO_SYNC_LABELS[DEFAULT_AUTO_SYNC_INTERVAL_MS];
  }

  function syncAutoSyncControl() {
    if (refs.autoSyncInterval) {
      refs.autoSyncInterval.value = String(state.autoSyncIntervalMs);
    }
  }

  function renderAutoSyncNote() {
    if (!refs.metricRefreshNote) {
      return;
    }

    if (!state.bridgeOk) {
      refs.metricRefreshNote.textContent = "桥接服务不可用";
      return;
    }

    refs.metricRefreshNote.textContent = state.autoSyncIntervalMs > 0
      ? ("已连接 · " + getAutoSyncLabel(state.autoSyncIntervalMs) + " 轻量自动同步")
      : "已连接 · 自动同步关闭";
  }

  function normalizeItemsForNewestFirst(items) {
    return toArray(items).map((item, index) => {
      return Object.assign({}, item, { __orderIndex: index });
    });
  }

  function getNewestFirstTimeValue(item) {
    const fields = ["createdAt", "updatedAt", "startedAt", "startTime", "lastUpdatedAt", "importedAt"];
    for (let index = 0; index < fields.length; index += 1) {
      const value = item && item[fields[index]];
      if (!value) {
        continue;
      }
      const time = Date.parse(value);
      if (!Number.isNaN(time)) {
        return time;
      }
    }
    return null;
  }

  function newestFirst(items) {
    return normalizeItemsForNewestFirst(items).sort((left, right) => {
      const leftTime = getNewestFirstTimeValue(left);
      const rightTime = getNewestFirstTimeValue(right);
      if (leftTime !== null || rightTime !== null) {
        return (rightTime || 0) - (leftTime || 0);
      }
      return right.__orderIndex - left.__orderIndex;
    });
  }

  function escapeHtml(value) {
    return String(value == null ? "" : value)
      .replaceAll("&", "&amp;")
      .replaceAll("<", "&lt;")
      .replaceAll(">", "&gt;")
      .replaceAll("\"", "&quot;")
      .replaceAll("'", "&#39;");
  }

  function delay(ms) {
    return new Promise((resolve) => {
      window.setTimeout(resolve, ms);
    });
  }

  function getRuntimeConfirmPlan(action) {
    const label = action === "start" ? "启动" : "停止";
    return [
      { wait: 1000, message: "正在确认项目" + label + "状态..." },
      { wait: 2000, message: "项目" + label + "需要一点时间，继续确认状态..." },
      { wait: 4000, message: "仍在等待运行状态同步..." },
      { wait: 6000, message: "最后一次确认项目" + label + "状态..." }
    ];
  }

  function isExpectedRuntimeStatus(status, action) {
    const occupied = status === "port-occupied"
      || status === "project-port-occupied"
      || status === "external-port-occupied";

    if (action === "start") {
      return status === "running" || occupied;
    }

    return status === "stopped" || occupied;
  }

  function describeRuntimeConfirmTimeout(projectKey, action, status) {
    const project = getProjectByKey(projectKey);
    const actionLabel = action === "start" ? "启动" : "停止";
    const projectLabel = project ? formatProjectLabel(project) : projectKey;
    return "已发送" + actionLabel + "请求，但暂未确认到最终状态：" + projectLabel + " 当前显示为“" + statusLabel(status) + "”。可稍后刷新运行状态或查看日志。";
  }

  function formatTime(value) {
    return common.formatTime ? common.formatTime(value) : (value || "-");
  }

  function formatProjectName(project) {
    return project ? (project.displayName || project.projectKey) : "";
  }

  function formatProjectLabel(project) {
    return project ? (formatProjectName(project) + " (" + project.projectKey + ")") : "未选择项目";
  }

  function statusLabel(status) {
    if (status === "running") {
      return "运行中";
    }
    if (status === "port-occupied") {
      return "端口被占用";
    }
    if (status === "project-port-occupied") {
      return "其他项目占用";
    }
    if (status === "external-port-occupied") {
      return "外部进程占用";
    }
    return "已停止";
  }

  function portTypeLabel(type) {
    if (type === "VUE") {
      return "Vue";
    }
    if (type === "Python") {
      return "Python";
    }
    return type || "-";
  }

  function getManagerPortText(manager) {
    const configuredPort = manager && manager.port ? Number(manager.port) : 0;
    const pagePort = window.location.port ? Number(window.location.port) : 0;
    const port = Number.isInteger(configuredPort) && configuredPort > 0
      ? configuredPort
      : pagePort;
    return Number.isInteger(port) && port > 0 ? ("管理端口：" + port) : "管理端口：-";
  }

  function setBridgeStatus(message, isOk) {
    state.bridgeOk = !!isOk;
    refs.bridgeStatus.textContent = message;
    refs.bridgeStatus.style.color = isOk ? "var(--ink)" : "var(--warn)";
    if (refs.bridgeStatusChip) {
      refs.bridgeStatusChip.classList.toggle("is-ok", !!isOk);
      refs.bridgeStatusChip.setAttribute("title", message);
    }
    renderAutoSyncNote();
  }

  function clearAutoSyncTimer() {
    if (!ui.autoSyncTimer) {
      return;
    }

    window.clearTimeout(ui.autoSyncTimer);
    ui.autoSyncTimer = null;
  }

  function scheduleAutoSync() {
    clearAutoSyncTimer();
    if (state.autoSyncIntervalMs <= 0) {
      renderAutoSyncNote();
      return;
    }

    ui.autoSyncTimer = window.setTimeout(runAutoSync, state.autoSyncIntervalMs);
    renderAutoSyncNote();
  }

  async function runAutoSync() {
    ui.autoSyncTimer = null;
    if (state.autoSyncIntervalMs <= 0) {
      renderAutoSyncNote();
      return;
    }

    try {
      if (!ui.pendingActionPromise && !state.dialogMode) {
        await refreshAll({ source: "auto" });
      }
    } catch (error) {
      setBridgeStatus("自动同步失败：" + (error && error.message ? error.message : String(error || "请求失败")), false);
    } finally {
      scheduleAutoSync();
    }
  }

  function setAutoSyncInterval(interval) {
    state.autoSyncIntervalMs = normalizeAutoSyncInterval(interval);
    saveAutoSyncInterval(state.autoSyncIntervalMs);
    syncAutoSyncControl();
    scheduleAutoSync();
  }

  function setPasswordVisibility(visible) {
    refs.basic.dbPassword.type = visible ? "text" : "password";
    refs.toggleDbPassword.textContent = visible ? "隐藏" : "显示";
  }

  function setStatusBox(message, kind) {
    common.setValidationBox(refs.validationBox, message, kind);
  }

  function setDialogMessage(message, kind) {
    common.setValidationBox(refs.dialog.message, message, kind);
  }

  function setJarDialogMessage(message, kind) {
    common.setValidationBox(refs.jarManager.message, message, kind);
  }

  function syncDialogFieldActionState() {
    document.querySelectorAll("[data-action='clear-dialog-field']").forEach((button) => {
      const targetId = button.getAttribute("data-target-id");
      const input = targetId ? document.getElementById(targetId) : null;
      const hasValue = !!(input && String(input.value || "").length);
      button.disabled = !!ui.pendingActionPromise || !state.dialogMode || !hasValue;
    });
  }

  function clearDialogField(fieldId) {
    const input = fieldId ? document.getElementById(fieldId) : null;
    if (!input || input.disabled || input.readOnly) {
      return;
    }

    input.value = "";
    input.dispatchEvent(new Event("input", { bubbles: true }));
    input.focus();
    syncDialogFieldActionState();
  }

  function getFileInputName(input) {
    return input && input.files && input.files[0] ? input.files[0].name : "未选择文件";
  }

  function syncDialogFileNames() {
    refs.dialog.jarFileName.textContent = getFileInputName(refs.dialog.jarFile);
    refs.dialog.configFileName.textContent = getFileInputName(refs.dialog.configFile);
  }

  function chooseDialogFile(fieldId) {
    const input = fieldId ? document.getElementById(fieldId) : null;
    if (!input || input.disabled) {
      return;
    }
    input.click();
  }

  function setBusyButton(button, busy, busyText) {
    common.setBusyButton(button, busy, busyText);
  }

  function getBusyInteractiveNodes() {
    return Array.from(document.querySelectorAll([
      "[data-action]",
      "[data-runtime-action]",
      "[data-port-action]",
      "[data-panel-tab]",
      "[data-edit-field]",
      "#managed-jar-file",
      "#dialog-project-key",
      "#dialog-display-name",
      "#dialog-server-port",
      "[data-launch-mode]",
      "#dialog-jar-select",
      "#dialog-jar-file",
      "#dialog-config-file",
      "#dialog-start-script-path",
      "#dialog-stop-script-path"
    ].join(","))).filter((node) => typeof node.disabled === "boolean");
  }

  function syncBusyUiState() {
    const busy = !!ui.pendingActionPromise;
    document.body.classList.toggle("is-busy", busy);

    getBusyInteractiveNodes().forEach((node) => {
      if (busy) {
        if (!node.hasAttribute("data-busy-prev-disabled")) {
          node.setAttribute("data-busy-prev-disabled", node.disabled ? "1" : "0");
        }
        node.disabled = true;
        return;
      }

      if (node.hasAttribute("data-busy-prev-disabled")) {
        node.disabled = node.getAttribute("data-busy-prev-disabled") === "1";
        node.removeAttribute("data-busy-prev-disabled");
      }
    });

    if (!busy) {
      syncSelectedProjectLabel();
      syncSelectionControlsState();
    }

    syncDialogFieldActionState();
  }

  async function runBusyAction(options, task) {
    if (ui.pendingActionPromise) {
      return null;
    }

    const settings = options || {};
    const promise = Promise.resolve().then(task);
    ui.pendingActionPromise = promise;

    setBusyButton(settings.triggerNode, true, settings.busyText || "处理中...");
    if (settings.statusMessage) {
      setStatusBox(settings.statusMessage, "busy");
    }
    if (settings.dialogMessage && state.dialogMode) {
      setDialogMessage(settings.dialogMessage, "busy");
    }
    syncBusyUiState();

    try {
      return await promise;
    } finally {
      if (ui.pendingActionPromise === promise) {
        ui.pendingActionPromise = null;
      }
      setBusyButton(settings.triggerNode, false);
      syncBusyUiState();
    }
  }

  function handleUiError(error) {
    const message = error && error.message ? error.message : String(error || "请求失败");
    setBridgeStatus("桥接请求失败", false);
    setStatusBox(message, "error");
    if (state.dialogMode) {
      setDialogMessage(message, "error");
    }
    showToast(message, true);
  }

  function getPanelHint(panel) {
    if (!state.selectedKey) {
      return "请选择左侧项目后，再进行详情查看或配置编辑。";
    }
    if (panel === "basic") {
      return "当前为普通配置编辑，只会修改数据库类型、URL、用户名、密码和盐值。";
    }
    if (panel === "advanced") {
      return "当前为高级配置编辑，可直接修改整个配置文件内容，请保存前再次确认。";
    }
    return "当前为项目详情页，可查看项目映射、数据库摘要和配置路径。";
  }

  function resetStatusBox() {
    setStatusBox(getPanelHint(state.activePanel), "");
  }

  function getSelectedProject() {
    return state.projects.find((item) => item.projectKey === state.selectedKey) || null;
  }

  function getProjectByKey(projectKey) {
    return state.projects.find((item) => item.projectKey === projectKey) || null;
  }

  function getRuntimeByKey(projectKey) {
    return state.runtime.find((item) => item.projectKey === projectKey) || null;
  }

  function getSelectedRuntime() {
    return getRuntimeByKey(state.selectedKey);
  }

  function getProjectStatus(projectKey) {
    const runtimeItem = getRuntimeByKey(projectKey);
    return runtimeItem ? runtimeItem.status : "stopped";
  }

  function syncSelectedProjectLabel() {
    const project = getSelectedProject();
    refs.selectedProjectLabel.textContent = project
      ? (formatProjectLabel(project) + " · " + statusLabel(getProjectStatus(project.projectKey)))
      : formatProjectLabel(project);
  }

  function getConfigDatabase() {
    return state.config && state.config.database ? state.config.database : {};
  }

  function syncPageQuery() {
    const url = new URL(window.location.href);
    if (state.selectedKey) {
      url.searchParams.set("projectKey", state.selectedKey);
    } else {
      url.searchParams.delete("projectKey");
    }
    url.searchParams.set("type", state.activePanel);
    window.history.replaceState(null, "", url.pathname + url.search);
  }

  function updatePanelSwitch() {
    document.querySelectorAll("[data-panel-tab]").forEach((button) => {
      const active = button.getAttribute("data-panel-tab") === state.activePanel;
      button.classList.toggle("is-active", active);
      button.classList.toggle("btn-primary", active);
      button.classList.toggle("btn-muted", !active);
    });

    document.querySelectorAll("[data-panel]").forEach((panel) => {
      panel.classList.toggle("is-active", panel.getAttribute("data-panel") === state.activePanel);
    });
  }

  function setActivePanel(panel) {
    state.activePanel = validPanels.includes(panel) ? panel : "detail";
    updatePanelSwitch();
    syncPageQuery();
    resetStatusBox();
  }

  function setSelectionControlsDisabled(disabled) {
    document.querySelectorAll("[data-requires-selection='true']").forEach((button) => {
      button.disabled = disabled;
    });

    document.querySelectorAll("[data-edit-field]").forEach((field) => {
      field.disabled = disabled;
    });
  }

  function syncSelectionControlsState() {
    const project = getSelectedProject();
    const hasProject = !!project;
    const hasConfig = !!(project && project.configFile);
    const launchMode = project ? (project.launchMode || "standard-permission") : "";
    const status = hasProject ? getProjectStatus(state.selectedKey) : "";
    const serverPort = Number(refs.fields.serverPort.value);
    const hasValidServerPort = Number.isInteger(serverPort) && serverPort > 0 && serverPort <= 65535;

    document.querySelectorAll("[data-requires-selection='true']").forEach((button) => {
      const action = button.getAttribute("data-action") || "";
      let disabled = !hasProject;

      if (!disabled) {
        if (action === "start-selected") {
          disabled = status === "running" || status === "port-occupied" || status === "project-port-occupied" || status === "external-port-occupied";
        } else if (action === "stop-selected") {
          disabled = status !== "running";
        } else if (action === "save-project-detail") {
          disabled = !hasValidServerPort || (launchMode === "standard-permission" && !refs.projectJarSelect.value);
        } else if (["reload-config", "reload-raw-config", "save-basic-config", "save-raw-config", "toggle-db-password"].includes(action)) {
          disabled = !hasConfig;
        } else if (action === "open-copy-dialog") {
          disabled = launchMode !== "standard-permission";
        }
      }

      button.disabled = disabled;
    });

    document.querySelectorAll("[data-edit-field]").forEach((field) => {
      const fieldType = field.getAttribute("data-edit-field");
      if (fieldType === "basic" || fieldType === "advanced") {
        field.disabled = !hasConfig;
      } else if (field === refs.projectJarSelect) {
        field.disabled = !hasProject || launchMode !== "standard-permission";
      } else {
        field.disabled = !hasProject;
      }
    });
  }

  function updateSelectedActionState() {
    syncSelectionControlsState();
  }

  function ensureDbTypeOption(value) {
    if (!value) {
      refs.basic.dbType.value = "";
      return;
    }

    const exists = Array.from(refs.basic.dbType.options).some((option) => option.value === value);
    if (!exists) {
      const option = document.createElement("option");
      option.value = value;
      option.textContent = value;
      refs.basic.dbType.appendChild(option);
    }
    refs.basic.dbType.value = value;
  }

  function renderJarOptions(select, selectedValue, emptyText) {
    const items = state.availableJars.slice();
    const existingValues = new Set(items.map((item) => item.relativePath));
    const fileNameCounts = new Map();
    const preferredValue = selectedValue || "";
    select.innerHTML = "";

    items.forEach((item) => {
      fileNameCounts.set(item.fileName, (fileNameCounts.get(item.fileName) || 0) + 1);
    });

    if (preferredValue && !existingValues.has(preferredValue)) {
      const preferredMeta = getJarMeta(preferredValue);
      const currentOption = document.createElement("option");
      currentOption.value = preferredValue;
      currentOption.textContent = formatJarOptionLabel(preferredMeta, fileNameCounts);
      currentOption.title = preferredValue;
      select.appendChild(currentOption);
    }

    items.forEach((item) => {
      const option = document.createElement("option");
      option.value = item.relativePath;
      option.textContent = formatJarOptionLabel(item, fileNameCounts);
      option.title = item.relativePath;
      select.appendChild(option);
    });

    if (!select.options.length) {
      const option = document.createElement("option");
      option.value = "";
      option.textContent = emptyText;
      select.appendChild(option);
      select.value = "";
      select.disabled = true;
      return;
    }

    select.disabled = false;
    if (preferredValue) {
      select.value = preferredValue;
    }
    if (!select.value) {
      select.selectedIndex = 0;
    }
  }

  function getJarMeta(relativePath) {
    const normalized = String(relativePath || "").replaceAll("\\", "/");
    const segments = normalized.split("/").filter(Boolean);
    return {
      relativePath: normalized,
      fileName: segments.length ? segments[segments.length - 1] : normalized,
      directory: segments.length > 1 ? segments.slice(0, -1).join("/") : ""
    };
  }

  function formatJarOptionLabel(item, fileNameCounts) {
    const meta = item.fileName ? item : getJarMeta(item.relativePath || item);
    if ((fileNameCounts.get(meta.fileName) || 0) > 1) {
      return meta.fileName + " | " + (meta.directory || "/");
    }
    return meta.fileName || meta.relativePath || "-";
  }

  function getJarReferences(relativePath) {
    return state.projects.filter((project) => {
      return String(project.jarFile || "").replaceAll("\\", "/") === String(relativePath || "").replaceAll("\\", "/");
    });
  }

  function formatJarReferenceLabel(projects) {
    if (!projects.length) {
      return "未被项目使用";
    }
    return "使用中：" + projects.map((project) => formatProjectName(project) + " (" + project.projectKey + ")").join("、");
  }

  function renderJarManager() {
    if (!refs.jarManager.backdrop) {
      return;
    }

    const items = state.availableJars.slice();
    refs.jarManager.count.textContent = items.length + " 个 Jar";
    refs.jarManager.list.innerHTML = "";
    refs.jarManager.list.style.display = items.length ? "grid" : "none";
    refs.jarManager.empty.style.display = items.length ? "none" : "block";

    items.forEach((item) => {
      const references = getJarReferences(item.relativePath);
      const canDelete = references.length === 0;
      const node = document.createElement("article");
      node.className = "jar-item";
      node.innerHTML = [
        "<div class=\"jar-item-main\">",
        "<strong>" + escapeHtml(item.fileName || item.relativePath || "-") + "</strong>",
        "<p>" + escapeHtml(item.relativePath || "-") + "</p>",
        "<div class=\"jar-item-meta\">",
        "<span class=\"pill " + (canDelete ? "pill-stopped" : "pill-running") + "\">" + escapeHtml(formatJarReferenceLabel(references)) + "</span>",
        "</div>",
        "</div>",
        "<button type=\"button\" class=\"btn btn-sm btn-warn\" data-action=\"delete-managed-jar\" data-jar-source=\"" + escapeHtml(item.relativePath || "") + "\"" + (canDelete ? "" : " disabled") + ">删除</button>"
      ].join("");
      refs.jarManager.list.appendChild(node);
    });
  }

  function findNextAvailablePort(basePort) {
    const used = new Set(state.projects.map((item) => Number(item.serverPort)).filter((item) => Number.isInteger(item) && item > 0));
    let candidate = Number(basePort);

    if (!Number.isInteger(candidate) || candidate <= 0) {
      candidate = 9002;
    }

    while (used.has(candidate) && candidate < 65535) {
      candidate += 1;
    }

    return candidate;
  }

  function sanitizeProjectKey(value) {
    return String(value || "")
      .trim()
      .replace(/\s+/g, "-")
      .replace(/[^A-Za-z0-9._-]/g, "-")
      .replace(/-+/g, "-")
      .replace(/^-+|-+$/g, "");
  }

  function findNextProjectKey(baseKey) {
    const safeBase = sanitizeProjectKey(baseKey) || "new-project";
    const existing = new Set(state.projects.map((item) => item.projectKey));
    if (!existing.has(safeBase)) {
      return safeBase;
    }

    let index = 2;
    while (existing.has(safeBase + "-" + index)) {
      index += 1;
    }
    return safeBase + "-" + index;
  }

  function getPreferredDialogJar() {
    const selectedProject = getSelectedProject();
    if (selectedProject && selectedProject.jarFile) {
      return selectedProject.jarFile;
    }
    return state.availableJars[0] ? state.availableJars[0].relativePath : "";
  }

  function renderProjects() {
    refs.projectList.innerHTML = "";
    refs.projectCountNote.textContent = state.projects.length + " 个项目";
    refs.projectList.style.display = state.projects.length ? "grid" : "none";
    refs.projectEmpty.style.display = state.projects.length ? "none" : "block";

    newestFirst(state.projects).forEach((project) => {
      const node = document.createElement("li");
      node.className = "project-item" + (project.projectKey === state.selectedKey ? " is-active" : "");
      node.setAttribute("data-project-key", project.projectKey);
      node.innerHTML = [
        "<div class=\"project-item-head\">",
        "<div class=\"project-item-main\">",
        "<strong>" + escapeHtml(formatProjectName(project)) + "</strong>",
        "<p>" + escapeHtml(project.projectKey) + "</p>",
        "</div>",
        "<button type=\"button\" class=\"btn btn-sm btn-warn project-item-delete\" data-action=\"delete-project-item\" data-project-key=\"" + escapeHtml(project.projectKey) + "\">删除</button>",
        "</div>"
      ].join("");
      refs.projectList.appendChild(node);
    });

    syncBusyUiState();
  }

  function renderProjectDetails() {
    const project = getSelectedProject();
    const config = state.config;
    const database = getConfigDatabase();
    const hasProject = !!project;
    const launchMode = project ? (project.launchMode || "standard-permission") : "";
    const databaseHostLabel = config ? ([database.host, database.port].filter(Boolean).join(":") || "-") : "-";
    const appCode = config && config.summary
      ? (config.summary.appCode || config.summary.appName || "-")
      : "-";

    syncSelectedProjectLabel();
    refs.fields.serverPort.value = hasProject ? String(project.serverPort || "") : "";
    refs.fields.configFile.value = hasProject ? (project.configFile || "") : "";
    refs.fields.logDir.value = hasProject ? (project.logDir || "") : "";
    refs.fields.dbName.value = config ? (database.databaseName || "-") : "";
    refs.fields.dbUsername.value = config ? (database.username || "") : "";
    refs.fields.dbUrl.value = config ? (database.url || "") : "";

    refs.summary.projectKey.textContent = hasProject ? project.projectKey : "-";
    refs.summary.projectName.textContent = hasProject ? (project.displayName || project.projectKey) : "-";
    refs.summary.appCode.textContent = appCode;
    refs.summary.dbType.textContent = config ? (database.type || "-") : "-";
    refs.summary.dbHost.textContent = databaseHostLabel;

    ensureDbTypeOption(config ? (database.type || "") : "");
    refs.basic.dbUrl.value = config ? (database.url || "") : "";
    refs.basic.dbUsername.value = config ? (database.username || "") : "";
    refs.basic.dbPassword.value = config ? (database.password || "") : "";
    refs.basic.dbSalt.value = config ? (database.salt || "") : "";
    refs.rawConfigEditor.value = config ? (config.rawContent || "") : "";
    setPasswordVisibility(false);

    setSelectionControlsDisabled(!hasProject);
    if (hasProject && launchMode !== "standard-permission") {
      refs.projectJarSelect.innerHTML = "";
      const option = document.createElement("option");
      option.value = "";
      option.textContent = launchMode === "standalone-jar" ? (project.jarFile || "独立 JAR") : "自定义脚本模式不使用运行模板";
      refs.projectJarSelect.appendChild(option);
      refs.fields.jarPathNote.textContent = launchMode === "standalone-jar"
        ? ("独立 JAR：" + (project.jarFile || "-"))
        : ("启动脚本：" + (project.startScript || "-"));
    } else {
      renderJarOptions(refs.projectJarSelect, hasProject ? project.jarFile : "", "未发现可用 Jar");
    }
    if (!hasProject) {
      refs.projectJarSelect.value = "";
    }
    if (launchMode === "standard-permission" || !hasProject) {
      syncProjectJarPreview();
    }
    updateSelectedActionState();
    syncBusyUiState();
  }

  function renderRuntime() {
    refs.runtimeBody.innerHTML = "";

    if (!state.runtime.length) {
      refs.runtimeBody.innerHTML = "<tr><td colspan=\"5\" class=\"muted-cell\">暂无运行状态数据。</td></tr>";
      syncSelectedProjectLabel();
      updateSelectedActionState();
      syncBusyUiState();
      return;
    }

    newestFirst(state.runtime).forEach((item) => {
      const canStart = item.status === "stopped";
      const canStop = item.status === "running";
      const tr = document.createElement("tr");
      tr.innerHTML = [
        "<td>" + escapeHtml(formatProjectName(item)) + "<div class=\"muted-cell\">" + escapeHtml(item.projectKey) + "</div></td>",
        "<td><span class=\"pill pill-" + escapeHtml(item.status) + "\">" + escapeHtml(statusLabel(item.status)) + "</span></td>",
        "<td>" + escapeHtml(String(item.pid || "-")) + "</td>",
        "<td>" + escapeHtml(String(item.serverPort || "-")) + "</td>",
        "<td><div class=\"table-actions\">"
          + "<button class=\"btn btn-sm btn-primary\" data-runtime-action=\"start\" data-project-key=\"" + escapeHtml(item.projectKey) + "\"" + (canStart ? "" : " disabled") + ">启动</button>"
          + "<button class=\"btn btn-sm btn-muted\" data-runtime-action=\"stop\" data-project-key=\"" + escapeHtml(item.projectKey) + "\"" + (canStop ? "" : " disabled") + ">停止</button>"
          + "<button class=\"btn btn-sm btn-muted\" data-runtime-action=\"logs\" data-project-key=\"" + escapeHtml(item.projectKey) + "\">日志</button>"
          + "<button class=\"btn btn-sm btn-muted\" data-runtime-action=\"refresh\" data-project-key=\"" + escapeHtml(item.projectKey) + "\">刷新</button>"
          + "</div></td>"
      ].join("");
      refs.runtimeBody.appendChild(tr);
    });

    syncSelectedProjectLabel();
    updateSelectedActionState();
    syncBusyUiState();
  }

  function renderPorts() {
    refs.portsBody.innerHTML = "";

    if (!state.ports.length) {
      refs.portsBody.innerHTML = "<tr><td colspan=\"6\" class=\"muted-cell\">未发现 Java、Vue 或 Python 监听进程。</td></tr>";
      return;
    }

    state.ports.forEach((item) => {
      const tr = document.createElement("tr");
      const pid = Number(item.pid || 0);
      const port = Number(item.port || 0);
      const canClose = pid > 0 && port > 0;
      tr.innerHTML = [
        "<td>" + escapeHtml(portTypeLabel(item.type)) + "</td>",
        "<td>" + escapeHtml(item.process) + "</td>",
        "<td>" + escapeHtml(String(item.pid)) + "</td>",
        "<td>" + escapeHtml(String(item.port)) + "</td>",
        "<td>" + escapeHtml(item.host) + "</td>",
        "<td>"
          + "<button type=\"button\" class=\"btn btn-sm btn-warn\" data-port-action=\"close\""
          + " data-pid=\"" + escapeHtml(String(item.pid || "")) + "\""
          + " data-port=\"" + escapeHtml(String(item.port || "")) + "\""
          + " data-process=\"" + escapeHtml(item.process || "") + "\""
          + " data-host=\"" + escapeHtml(item.host || "") + "\""
          + (canClose ? "" : " disabled")
          + ">关闭</button>"
          + "</td>"
      ].join("");
      refs.portsBody.appendChild(tr);
    });
  }

  function getLogDisplayModel(logs) {
    const current = logs ? logs.stdout : null;
    const errorLog = logs ? logs.stderr : null;
    if (!current || !current.exists) {
      return {
        fileName: "-",
        updatedAt: "-",
        content: errorLog && errorLog.exists
          ? "标准输出日志尚未生成。已发现错误日志，可在项目日志目录中查看：" + (errorLog.fileName || "-")
          : "暂无标准输出日志。项目可能尚未启动，或启动后还没有输出内容。"
      };
    }

    return {
      fileName: current.fileName || "-",
      updatedAt: formatTime(current.updatedAt),
      content: current.content || (errorLog && errorLog.exists && errorLog.size > 0
        ? "标准输出日志为空，但错误日志已有内容。若刚启动失败，请查看错误日志：" + (errorLog.fileName || "-")
        : "标准输出日志文件为空。项目可能刚启动，还没有写出日志。")
    };
  }

  function renderLogTarget(target, project, logs) {
    const model = getLogDisplayModel(logs);
    target.projectLabel.textContent = formatProjectLabel(project);
    target.fileName.textContent = "当前文件：" + model.fileName;
    target.updatedAt.textContent = "更新时间：" + model.updatedAt;
    target.content.textContent = model.content;
  }

  function renderLogs() {
    renderLogTarget({
      projectLabel: refs.logsProjectLabel,
      fileName: refs.logFileName,
      updatedAt: refs.logUpdatedAt,
      content: refs.logContent
    }, getSelectedProject(), state.logs);
  }

  function renderLogDialog(logs) {
    const project = getProjectByKey(ui.logDialogProjectKey);
    renderLogTarget(refs.logDialog, project, logs);
  }

  function syncMappedPortPreview() {
    updateSelectedActionState();
  }

  function syncProjectJarPreview() {
    const value = refs.projectJarSelect.value.trim();
    refs.fields.jarPathNote.textContent = value ? ("当前路径：" + value) : "当前路径：-";
    updateSelectedActionState();
  }

  function isAnyDialogOpen() {
    return state.dialogMode === "copy"
      || state.dialogMode === "import"
      || state.dialogMode === "jar-manager"
      || state.dialogMode === "log";
  }

  function syncDialogBackdropState() {
    document.body.classList.toggle("has-dialog", isAnyDialogOpen());
  }

  function renderDialog() {
    const isOpen = state.dialogMode === "copy" || state.dialogMode === "import";
    refs.dialog.backdrop.hidden = !isOpen;
    syncDialogBackdropState();

    if (!isOpen) {
      return;
    }

    const isCopy = state.dialogMode === "copy";
    const launchMode = state.dialogLaunchMode;
    refs.dialog.title.textContent = isCopy ? "复制项目" : "新增项目";
    refs.dialog.subtitle.textContent = isCopy
      ? "复制当前项目的配置和 Jar，生成一个新的项目目录。"
      : "先选择运行方式，再提供该方式需要的启动资源。";
    refs.dialog.sourceRow.hidden = !isCopy;
    refs.dialog.launchModeRow.hidden = isCopy;
    refs.dialog.launchModeInputs.forEach((input) => {
      const active = input.getAttribute("data-launch-mode") === launchMode;
      input.classList.toggle("is-active", active);
      input.setAttribute("aria-pressed", active ? "true" : "false");
    });
    refs.dialog.jarSelectRow.hidden = !isCopy && launchMode !== "standard-permission";
    refs.dialog.jarSelectLabel.textContent = isCopy ? "复制使用的运行模板 JAR" : "运行模板 JAR";
    refs.dialog.jarFileRow.hidden = isCopy || launchMode !== "standalone-jar";
    refs.dialog.fileRow.hidden = isCopy || launchMode !== "standard-permission";
    refs.dialog.configFileLabel.textContent = "外部配置文件";
    refs.dialog.customExternal.hidden = isCopy || launchMode !== "custom-script";
    renderJarOptions(
      refs.dialog.jarSelect,
      refs.dialog.jarSelect.dataset.preferred || refs.dialog.jarSelect.value,
      "未发现可用 Jar"
    );
    syncBusyUiState();
    syncDialogFieldActionState();
  }

  function setDialogLaunchMode(launchMode) {
    const allowed = new Set(["standard-permission", "standalone-jar", "custom-script"]);
    state.dialogLaunchMode = allowed.has(launchMode) ? launchMode : "standard-permission";
    renderDialog();

    const messages = {
      "standard-permission": "选择运行模板并导入 application.properties，模板与配置都会复制到项目目录。",
      "standalone-jar": "导入一个包含自身配置的可执行 JAR，启动时直接执行 java -jar。",
      "custom-script": "直接执行外部启动脚本，并以服务端口是否开始监听确认启动结果。"
    };
    setDialogMessage(messages[state.dialogLaunchMode], "");
  }

  function updateMetrics() {
    const runningCount = state.runtime.filter((item) => item.status === "running").length;
    refs.metricProjects.textContent = String(state.projects.length);
    refs.metricRunning.textContent = String(runningCount);
    refs.metricPorts.textContent = String(state.ports.length);
    refs.metricRefresh.textContent = new Date().toLocaleTimeString("zh-CN", { hour12: false });
  }

  function syncSelectedProjectKey() {
    const previousKey = state.selectedKey;
    if (!state.selectedKey || !state.projects.some((item) => item.projectKey === state.selectedKey)) {
      const newestProject = newestFirst(state.projects)[0] || null;
      state.selectedKey = newestProject ? newestProject.projectKey : null;
    }

    if (previousKey !== state.selectedKey) {
      state.config = null;
      state.logs = null;
    }
  }

  async function loadProjects(options) {
    const payload = await request("/api/projects");
    state.manager = payload.manager || null;
    state.projects = normalizeItemsForNewestFirst(payload.projects);
    syncSelectedProjectKey();
    syncPageQuery();
    if (!options || options.render !== false) {
      renderProjects();
    }
    return payload;
  }

  async function loadJars(options) {
    const payload = await request("/api/jars");
    state.availableJars = toArray(payload.items);
    if (!options || options.render !== false) {
      renderProjectDetails();
      renderDialog();
      renderJarManager();
    }
    return payload;
  }

  async function loadSystemSnapshot(options) {
    const settings = options || {};
    const query = new URLSearchParams();
    if (settings.force) {
      query.set("force", "1");
    }
    if (settings.cacheOnly) {
      query.set("cacheOnly", "1");
    }
    const queryString = query.toString();
    const path = "/api/system-snapshot" + (queryString ? ("?" + queryString) : "");
    const payload = await request(path);
    if (settings.keepExistingOnEmptyCache && payload && payload.cacheOnly && payload.empty) {
      return payload;
    }
    state.runtime = normalizeItemsForNewestFirst(payload.runtime && payload.runtime.items);
    state.ports = toArray(payload.ports && payload.ports.items);
    if (settings.render !== false) {
      renderRuntime();
      renderPorts();
      updateMetrics();
    }
    return payload;
  }

  async function loadRuntime(options) {
    return loadSystemSnapshot(options);
  }

  async function loadPorts(options) {
    return loadSystemSnapshot(options);
  }

  async function waitForProjectRuntimeSync(projectKey, action) {
    const confirmPlan = getRuntimeConfirmPlan(action);

    for (let attempt = 0; attempt < confirmPlan.length; attempt += 1) {
      const step = confirmPlan[attempt];
      setStatusBox(step.message, "busy");
      await delay(step.wait);
      await loadSystemSnapshot({ force: true });

      const status = getProjectStatus(projectKey);
      if (isExpectedRuntimeStatus(status, action)) {
        return status;
      }
    }

    return getProjectStatus(projectKey);
  }

  async function loadProjectConfig() {
    const project = getSelectedProject();
    if (!project) {
      state.config = null;
      renderProjectDetails();
      return;
    }
    if (!project.configFile) {
      state.config = null;
      renderProjectDetails();
      return null;
    }

    const projectKey = project.projectKey;
    const payload = await request("/api/projects/" + encodeURIComponent(projectKey) + "/config");
    if (projectKey !== state.selectedKey) {
      return payload;
    }
    state.config = payload;
    renderProjectDetails();
    return payload;
  }

  async function loadProjectLogs() {
    const project = getSelectedProject();
    if (!project) {
      state.logs = null;
      renderLogs();
      return;
    }

    const projectKey = project.projectKey;
    const payload = await loadLogsForProject(projectKey);
    if (projectKey !== state.selectedKey) {
      return payload;
    }
    state.logs = payload;
    renderLogs();
    return payload;
  }

  async function loadSelectedArtifacts(options) {
    const project = getSelectedProject();
    if (!project) {
      state.config = null;
      state.logs = null;
      if (!options || options.render !== false) {
        renderProjectDetails();
        renderLogs();
        setSelectionControlsDisabled(true);
      }
      return null;
    }

    const projectKey = project.projectKey;
    let payload;
    try {
      payload = await request("/api/projects/" + encodeURIComponent(projectKey) + "/artifacts?tail=160");
    } catch (error) {
      if (projectKey !== state.selectedKey) {
        return null;
      }
      throw error;
    }

    if (projectKey !== state.selectedKey) {
      return payload;
    }

    state.config = payload.config || null;
    state.logs = payload.logs || null;

    if (!options || options.render !== false) {
      renderProjectDetails();
      renderLogs();
    }
    return payload;
  }

  async function refreshAll(options) {
    if (ui.refreshAllPromise) {
      return ui.refreshAllPromise;
    }

    const settings = options || {};
    ui.refreshAllPromise = (async function () {
      if (settings.source === "auto") {
        await Promise.all([
          loadProjects({ render: false }),
          loadSystemSnapshot({ render: false, cacheOnly: true, keepExistingOnEmptyCache: true })
        ]);

      renderProjects();
      renderJarManager();
      renderRuntime();
      renderPorts();
      await loadProjectLogs();
        updateMetrics();
        setBridgeStatus(getManagerPortText(state.manager), true);
        return;
      }

      await Promise.all([
        loadProjects({ render: false }),
        loadJars({ render: false }),
        loadSystemSnapshot({ render: false, force: !!settings.forceSystemSnapshot })
      ]);

      renderProjects();
      renderProjectDetails();
      renderRuntime();
      renderPorts();
      renderLogs();
      renderDialog();
      renderJarManager();

      await loadSelectedArtifacts({ render: false });
      renderProjectDetails();
      renderLogs();
      updateMetrics();
      setBridgeStatus(getManagerPortText(state.manager), true);
    })();

    try {
      return await ui.refreshAllPromise;
    } finally {
      ui.refreshAllPromise = null;
      if (settings.source !== "auto") {
        scheduleAutoSync();
      }
    }
  }

  async function validateSelected() {
    const project = getSelectedProject();
    if (!project) {
      return;
    }

    const payload = await request("/api/validate?projectKey=" + encodeURIComponent(project.projectKey));
    const item = toArray(payload.items)[0] || null;
    if (!item) {
      setStatusBox("没有返回校验结果。", "error");
      return;
    }

    const checks = item.checks || {};
    const lines = [
      "运行方式：" + (item.launchMode || "standard-permission"),
      "Jar 包：" + (checks.jarFile ? "正常或不需要" : "缺失"),
      "配置文件：" + (checks.configFile ? "正常或不需要" : "缺失"),
      "启动脚本：" + (checks.startScript ? "正常或不需要" : "缺失"),
      "日志目录：" + (checks.logDir ? "正常" : "缺失"),
      "工作目录：" + (checks.workDir ? "正常" : "缺失"),
      "Java 路径：" + (checks.javaPath ? "正常" : "缺失")
    ];

    setStatusBox(lines.join(" | "), item.ok ? "ok" : "error");
    showToast(item.ok ? "校验通过。" : "校验存在问题。", !item.ok);
  }

  async function saveBasicConfig() {
    const project = getSelectedProject();
    if (!project) {
      return;
    }

    const body = new URLSearchParams({
      dbType: refs.basic.dbType.value,
      dbUrl: refs.basic.dbUrl.value,
      dbUsername: refs.basic.dbUsername.value,
      dbPassword: refs.basic.dbPassword.value,
      dbSalt: refs.basic.dbSalt.value
    });

    const payload = await request("/api/projects/" + encodeURIComponent(project.projectKey) + "/config/basic", {
      method: "POST",
      headers: {
        "Content-Type": "application/x-www-form-urlencoded; charset=UTF-8"
      },
      body: body.toString()
    });

    state.config = payload.config || state.config;
    renderProjectDetails();

    const message = payload.prefixApplied
      ? "普通配置已保存，已自动保留当前密码前缀。"
      : "普通配置已保存。";
    setStatusBox(message, "ok");
    showToast(message, false);
  }

  async function saveRawConfig() {
    const project = getSelectedProject();
    if (!project) {
      return;
    }

    const payload = await request("/api/projects/" + encodeURIComponent(project.projectKey) + "/config/raw", {
      method: "POST",
      headers: {
        "Content-Type": "text/plain; charset=UTF-8"
      },
      body: refs.rawConfigEditor.value
    });

    state.config = payload.config || state.config;
    renderProjectDetails();
    setStatusBox("高级配置已保存。", "ok");
    showToast("高级配置已保存。", false);
  }

  async function saveProjectDetail(triggerNode) {
    const project = getSelectedProject();
    const launchMode = project ? (project.launchMode || "standard-permission") : "";
    const jarSourceFile = launchMode === "standard-permission" ? refs.projectJarSelect.value : "";
    const newServerPort = refs.fields.serverPort.value.trim();
    if (!project) {
      return;
    }
    if ((project.launchMode || "standard-permission") === "standard-permission" && !jarSourceFile) {
      throw new Error("请先选择要启动的 Jar。");
    }
    if (!newServerPort) {
      throw new Error("请填写映射端口。");
    }

    return runBusyAction({
      triggerNode: triggerNode,
      busyText: "保存中...",
      statusMessage: "正在保存项目详情，请稍候..."
    }, async function () {
      await request("/api/projects/" + encodeURIComponent(project.projectKey) + "/detail", {
        method: "POST",
        headers: {
          "Content-Type": "application/x-www-form-urlencoded; charset=UTF-8"
        },
        body: new URLSearchParams({
          jarSourceFile: jarSourceFile,
          newServerPort: newServerPort
        }).toString()
      });

      await refreshAll();
      setStatusBox("项目详情已保存。", "ok");
      showToast("项目详情已保存。", false);
    });
  }

  async function triggerProjectAction(action, projectKey, triggerNode) {
    const project = getProjectByKey(projectKey);
    const actionLabel = action === "start" ? "启动" : "停止";
    const projectLabel = project ? formatProjectLabel(project) : projectKey;

    return runBusyAction({
      triggerNode: triggerNode,
      busyText: action === "start" ? "启动中..." : "停止中...",
      statusMessage: "正在" + actionLabel + "项目 " + projectLabel + "，请稍候..."
    }, async function () {
      const payload = await request("/api/projects/" + encodeURIComponent(projectKey) + "/" + action, {
        method: "POST"
      });

      const message = payload.message || ("已发送" + actionLabel + "请求。");
      setStatusBox(message, "ok");
      showToast(message, false);
      const finalStatus = await waitForProjectRuntimeSync(projectKey, action);
      if (isExpectedRuntimeStatus(finalStatus, action)) {
        setStatusBox(actionLabel + "状态已确认：" + statusLabel(finalStatus), "ok");
      } else {
        const timeoutMessage = describeRuntimeConfirmTimeout(projectKey, action, finalStatus);
        setStatusBox(timeoutMessage, "error");
        showToast(timeoutMessage, true);
      }

      if (projectKey === state.selectedKey) {
        await loadProjectLogs();
      }
    });
  }

  async function copySelectedProjectDirectly(triggerNode) {
    const sourceProject = getSelectedProject();
    if (!sourceProject) {
      throw new Error("请先选择要复制的项目。");
    }

    const sourceLabel = formatProjectLabel(sourceProject);
    const confirmed = window.confirm("是否要复制 " + sourceLabel + " 项目？");
    if (!confirmed) {
      return;
    }

    const newProjectKey = findNextProjectKey(sourceProject.projectKey + "-copy");
    const newDisplayName = formatProjectName(sourceProject) + " 副本";
    const sourcePort = String(sourceProject.serverPort || "");
    const jarSourceFile = sourceProject.jarFile || getPreferredDialogJar();
    if (!sourcePort) {
      throw new Error("来源项目缺少映射端口，无法复制。");
    }
    if (!jarSourceFile) {
      throw new Error("来源项目缺少启动 Jar，无法复制。");
    }

    return runBusyAction({
      triggerNode: triggerNode,
      busyText: "复制中...",
      statusMessage: "正在复制项目 " + sourceLabel + "，请稍候..."
    }, async function () {
      const payload = await request("/api/projects/copy", {
        method: "POST",
        headers: {
          "Content-Type": "application/x-www-form-urlencoded; charset=UTF-8"
        },
        body: new URLSearchParams({
          projectKey: sourceProject.projectKey,
          newProjectKey: newProjectKey,
          newDisplayName: newDisplayName,
          newServerPort: sourcePort,
          jarSourceFile: jarSourceFile
        }).toString()
      });

      state.selectedKey = payload.projectKey || newProjectKey;
      setActivePanel("detail");
      await refreshAll();

      const message = "项目复制完成：" + newDisplayName + "，端口保持为 " + sourcePort + "。";
      setStatusBox(message, "ok");
      showToast(message, false);
    });
  }

  async function selectProject(projectKey) {
    state.selectedKey = projectKey;
    state.config = null;
    state.logs = null;
    syncPageQuery();
    renderProjects();
    renderProjectDetails();
    renderLogs();
    resetStatusBox();
    await loadSelectedArtifacts();
  }

  function openProjectDialog(mode) {
    if (mode === "copy" && !getSelectedProject()) {
      throw new Error("请先选择要复制的项目。");
    }
    if (mode === "copy" && (getSelectedProject().launchMode || "standard-permission") !== "standard-permission") {
      throw new Error("当前只支持复制标准权限项目；独立 JAR 和自定义脚本项目请使用新增项目。 ");
    }

    if (state.dialogMode === "log") {
      closeLogDialog();
    }
    state.dialogMode = mode;
    state.dialogLaunchMode = "standard-permission";

    const selectedProject = getSelectedProject();
    const defaultJar = getPreferredDialogJar();
    const basePort = selectedProject ? Number(selectedProject.serverPort || 9002) + 1 : 9002;

    refs.dialog.jarSelect.dataset.preferred = defaultJar;
    refs.dialog.projectKey.value = findNextProjectKey(
      mode === "copy" && selectedProject
        ? (selectedProject.projectKey + "-copy")
        : (selectedProject ? selectedProject.projectKey + "-import" : "import-project")
    );
    refs.dialog.displayName.value = mode === "copy" && selectedProject
      ? (formatProjectName(selectedProject) + " 副本")
      : (selectedProject ? (formatProjectName(selectedProject) + " 新增") : "新增项目");
    refs.dialog.serverPort.value = String(findNextAvailablePort(basePort));
    refs.dialog.sourceProject.value = mode === "copy" ? formatProjectLabel(selectedProject) : "";
    refs.dialog.jarFile.value = "";
    refs.dialog.configFile.value = "";
    refs.dialog.startScriptPath.value = "";
    refs.dialog.stopScriptPath.value = "";
    syncDialogFileNames();

    if (mode === "copy") {
      setDialogMessage("会复制当前项目的配置文件、Jar 目录和日志目录映射，并同步写入 project-mapping.json。", "");
    } else {
      setDialogMessage("选择运行模板并导入 application.properties，模板与配置都会复制到项目目录。", "");
    }

    renderDialog();
    window.setTimeout(() => {
      refs.dialog.projectKey.focus();
      refs.dialog.projectKey.select();
    }, 0);
  }

  function closeProjectDialog() {
    state.dialogMode = null;
    refs.dialog.jarSelect.dataset.preferred = "";
    refs.dialog.jarFile.value = "";
    refs.dialog.configFile.value = "";
    syncDialogFileNames();
    renderDialog();
  }

  async function openJarManager() {
    if (state.dialogMode === "log") {
      closeLogDialog();
    }
    state.dialogMode = "jar-manager";
    renderJarManager();
    setJarDialogMessage("已被项目使用的 Jar 不能直接删除，请先在项目详情中切换为其他 Jar。", "");
    refs.jarManager.backdrop.hidden = false;
    syncDialogBackdropState();
    await loadJars();
  }

  function closeJarManager() {
    if (state.dialogMode === "jar-manager") {
      state.dialogMode = null;
    }
    refs.jarManager.file.value = "";
    refs.jarManager.backdrop.hidden = true;
    syncDialogBackdropState();
  }

  function getDialogJarFile() {
    return refs.dialog.jarFile.files && refs.dialog.jarFile.files[0]
      ? refs.dialog.jarFile.files[0]
      : null;
  }

  function getDialogConfigFile() {
    return refs.dialog.configFile.files && refs.dialog.configFile.files[0]
      ? refs.dialog.configFile.files[0]
      : null;
  }

  function getManagedJarFile() {
    return refs.jarManager.file.files && refs.jarManager.file.files[0]
      ? refs.jarManager.file.files[0]
      : null;
  }

  async function importManagedJar(triggerNode) {
    const jarFile = getManagedJarFile();
    if (!jarFile) {
      return;
    }

    const formData = new FormData();
    formData.append("jarFile", jarFile, jarFile.name || "project.jar");

    try {
      await runBusyAction({
        triggerNode: triggerNode,
        busyText: "导入中...",
        statusMessage: "正在导入启动 Jar，请稍候..."
      }, async function () {
        const payload = await request("/api/jars/import", {
          method: "POST",
          body: formData
        });

        const importedJarPath = payload && payload.item ? (payload.item.relativePath || "") : "";
        await loadJars();

        if (importedJarPath && refs.projectJarSelect.options.length) {
          refs.projectJarSelect.value = importedJarPath;
          syncProjectJarPreview();
        }

        const message = importedJarPath && getSelectedProject()
          ? "启动 Jar 已导入，并已切换为当前待选 Jar。"
          : "启动 Jar 已导入，已加入启动 Jar 列表。";
        setStatusBox(message, "ok");
        setJarDialogMessage(message, "ok");
        showToast(message, false);
      });
    } finally {
      refs.jarManager.file.value = "";
    }
  }

  async function deleteManagedJar(jarSourceFile, triggerNode) {
    const jar = state.availableJars.find((item) => item.relativePath === jarSourceFile) || null;
    if (!jarSourceFile || !jar) {
      throw new Error("未找到要删除的 Jar。");
    }

    const references = getJarReferences(jarSourceFile);
    if (references.length) {
      throw new Error("该 Jar 正在被项目使用，请先切换项目启动 Jar 后再删除。");
    }

    const confirmed = window.confirm("确定删除启动 Jar 吗？\n" + (jar.fileName || jarSourceFile) + "\n删除后不可恢复。");
    if (!confirmed) {
      return;
    }

    return runBusyAction({
      triggerNode: triggerNode,
      busyText: "删除中...",
      statusMessage: "正在删除启动 Jar，请稍候...",
      dialogMessage: "正在删除启动 Jar，请稍候..."
    }, async function () {
      await request("/api/jars/delete", {
        method: "POST",
        headers: {
          "Content-Type": "application/x-www-form-urlencoded; charset=UTF-8"
        },
        body: new URLSearchParams({
          jarSourceFile: jarSourceFile
        }).toString()
      });

      await loadJars();
      renderProjectDetails();
      setStatusBox("启动 Jar 已删除。", "ok");
      setJarDialogMessage("启动 Jar 已删除。", "ok");
      showToast("启动 Jar 已删除。", false);
    });
  }

  async function submitProjectDialog(triggerNode) {
    return submitProjectDialogV2(triggerNode);
  }

  async function submitProjectDialogV2(triggerNode) {
    const mode = state.dialogMode;
    const newProjectKey = refs.dialog.projectKey.value.trim();
    const newDisplayName = refs.dialog.displayName.value.trim();
    const newServerPort = refs.dialog.serverPort.value.trim();
    const jarSourceFile = refs.dialog.jarSelect.value.trim();
    const uploadedJarFile = getDialogJarFile();
    const importedConfigFile = getDialogConfigFile();
    const launchMode = state.dialogLaunchMode;

    if (!mode) {
      return;
    }
    if (!newProjectKey) {
      throw new Error("请填写新项目标识。");
    }
    if (!newDisplayName) {
      throw new Error("请填写项目名称。");
    }
    if (!newServerPort) {
      throw new Error("请填写映射端口。");
    }
    if (mode === "copy" && !jarSourceFile) {
      throw new Error("请选择启动 Jar。");
    }
    if (mode === "import" && launchMode === "standard-permission" && !jarSourceFile) {
      throw new Error("请选择标准权限项目使用的运行模板 JAR。");
    }
    if (mode === "import" && launchMode === "standard-permission" && !importedConfigFile) {
      throw new Error("标准权限项目必须选择外部配置文件。");
    }
    if (mode === "import" && launchMode === "standalone-jar" && !uploadedJarFile) {
      throw new Error("独立 JAR 项目必须选择要导入的 JAR 文件。");
    }
    if (mode === "import" && launchMode === "custom-script" && !refs.dialog.startScriptPath.value.trim()) {
      throw new Error("自定义脚本项目必须填写外部启动脚本路径。");
    }

    return runBusyAction({
      triggerNode: triggerNode || refs.dialog.submit,
      busyText: mode === "copy" ? "复制中..." : "导入中...",
      statusMessage: mode === "copy" ? "正在复制项目，请稍候..." : "正在新增项目，请稍候...",
      dialogMessage: mode === "copy" ? "正在复制项目，请稍候..." : "正在新增项目，请稍候..."
    }, async function () {
      let payload;
      if (mode === "copy") {
        const sourceProject = getSelectedProject();
        if (!sourceProject) {
          throw new Error("复制前请先选择来源项目。");
        }

        setDialogMessage("正在复制配置文件并写入项目映射...", "busy");
        payload = await request("/api/projects/copy", {
          method: "POST",
          headers: {
            "Content-Type": "application/x-www-form-urlencoded; charset=UTF-8"
          },
          body: new URLSearchParams({
            projectKey: sourceProject.projectKey,
            newProjectKey: newProjectKey,
            newDisplayName: newDisplayName,
            newServerPort: newServerPort,
            jarSourceFile: jarSourceFile
          }).toString()
        });
      } else {
        const formData = new FormData();
        formData.append("newProjectKey", newProjectKey);
        formData.append("newDisplayName", newDisplayName);
        formData.append("newServerPort", newServerPort);
        formData.append("launchMode", launchMode);
        formData.append("resourceMode", launchMode === "custom-script" ? "external" : "managed");
        formData.append("readinessMode", "port");

        if (launchMode === "standard-permission") {
          formData.append("jarSourceFile", jarSourceFile);
          formData.append("configFile", importedConfigFile, importedConfigFile.name || "application.properties");
          setDialogMessage("正在复制运行模板并导入外部配置...", "busy");
        } else if (launchMode === "standalone-jar") {
          formData.append("jarFile", uploadedJarFile, uploadedJarFile.name || "project.jar");
          setDialogMessage("正在导入独立 JAR...", "busy");
        } else {
          formData.append("startScriptPath", refs.dialog.startScriptPath.value.trim());
          formData.append("stopScriptPath", refs.dialog.stopScriptPath.value.trim());
          setDialogMessage("正在校验外部路径并写入项目映射...", "busy");
        }
        payload = await request("/api/projects/import", {
          method: "POST",
          body: formData
        });
      }

      setStatusBox("项目已写入映射，正在刷新管理台数据...", "busy");
      setDialogMessage("项目已写入映射，正在刷新管理台数据...", "busy");
      state.selectedKey = payload.projectKey || newProjectKey;
      closeProjectDialog();
      setActivePanel("detail");
      await refreshAll();

      const successMessage = mode === "copy" ? "项目复制完成。" : "项目新增完成。";
      setStatusBox(successMessage, "ok");
      showToast(successMessage, false);
    });
  }

  function scrollLogsIntoView() {
    refs.logsCard.scrollIntoView({ behavior: "smooth", block: "start" });
  }

  function clearLogDialogTimer() {
    if (!ui.logDialogTimer) {
      return;
    }

    window.clearTimeout(ui.logDialogTimer);
    ui.logDialogTimer = null;
  }

  function scheduleLogDialogRefresh() {
    clearLogDialogTimer();
    if (state.dialogMode !== "log" || !ui.logDialogProjectKey) {
      return;
    }

    ui.logDialogTimer = window.setTimeout(refreshLogDialogOnly, 5000);
  }

  async function loadLogsForProject(projectKey) {
    return request("/api/projects/" + encodeURIComponent(projectKey) + "/logs?tail=160");
  }

  async function refreshLogDialogOnly(options) {
    const settings = options || {};
    if (state.dialogMode !== "log" || !ui.logDialogProjectKey || ui.logDialogLoading) {
      return;
    }

    const projectKey = ui.logDialogProjectKey;
    ui.logDialogLoading = true;
    if (refs.logDialog.syncNote) {
      refs.logDialog.syncNote.textContent = settings.manual ? "正在刷新日志..." : "自动更新中...";
    }

    try {
      const payload = await loadLogsForProject(projectKey);
      if (state.dialogMode !== "log" || projectKey !== ui.logDialogProjectKey) {
        return;
      }
      if (projectKey === state.selectedKey) {
        state.logs = payload;
        renderLogs();
      }
      renderLogDialog(payload);
      if (refs.logDialog.syncNote) {
        refs.logDialog.syncNote.textContent = "每 5s 自动更新";
      }
    } catch (error) {
      if (state.dialogMode === "log" && projectKey === ui.logDialogProjectKey && refs.logDialog.syncNote) {
        refs.logDialog.syncNote.textContent = "日志更新失败：" + (error && error.message ? error.message : "请求失败");
      }
    } finally {
      ui.logDialogLoading = false;
      scheduleLogDialogRefresh();
    }
  }

  async function openLogDialog(projectKey) {
    const project = getProjectByKey(projectKey || state.selectedKey);
    if (!project) {
      throw new Error("请先选择要查看日志的项目。");
    }

    ui.logDialogProjectKey = project.projectKey;
    state.dialogMode = "log";
    refs.logDialog.backdrop.hidden = false;
    renderLogDialog(project.projectKey === state.selectedKey ? state.logs : null);
    syncDialogBackdropState();
    await refreshLogDialogOnly({ manual: true });
  }

  function closeLogDialog() {
    clearLogDialogTimer();
    ui.logDialogProjectKey = null;
    ui.logDialogLoading = false;
    if (state.dialogMode === "log") {
      state.dialogMode = null;
    }
    refs.logDialog.backdrop.hidden = true;
    syncDialogBackdropState();
  }

  async function clearLogs(triggerNode) {
    const project = getSelectedProject();
    if (!project) {
      return;
    }

    if (!window.confirm("确定清理当前项目的全部日志吗？此操作会删除该项目日志目录下的所有文件。")) {
      return;
    }

    return runBusyAction({
      triggerNode: triggerNode,
      busyText: "清理中...",
      statusMessage: "正在清理项目日志，请稍候..."
    }, async function () {
      const payload = await request("/api/projects/" + encodeURIComponent(project.projectKey) + "/logs/clear", {
        method: "POST"
      });

      await loadProjectLogs();
      const message = payload.deletedCount > 0
        ? ("已清理 " + payload.deletedCount + " 个日志项。")
        : "当前没有可清理的日志。";
      setStatusBox(message, "ok");
      showToast(message, false);
    });
  }

  async function clearAllLogs(triggerNode) {
    if (!window.confirm("确定清理全部项目的日志吗？此操作会删除所有已登记项目日志目录下的文件。")) {
      return;
    }

    return runBusyAction({
      triggerNode: triggerNode,
      busyText: "清理中...",
      statusMessage: "正在清理全部项目日志，请稍候..."
    }, async function () {
      const payload = await request("/api/logs/clear-all", {
        method: "POST"
      });

      if (getSelectedProject()) {
        await loadProjectLogs();
      }

      const message = payload.deletedCount > 0
        ? ("已清理全部日志，共 " + payload.deletedCount + " 个日志项。")
        : "当前没有可清理的日志。";
      setStatusBox(message, "ok");
      showToast(message, false);
    });
  }

  async function closePortProcess(triggerNode) {
    const pid = Number(triggerNode.getAttribute("data-pid") || 0);
    const port = Number(triggerNode.getAttribute("data-port") || 0);
    const processName = triggerNode.getAttribute("data-process") || "";
    const host = triggerNode.getAttribute("data-host") || "";

    if (!pid || !port) {
      throw new Error("缺少端口进程信息，无法关闭。");
    }

    const confirmed = window.confirm(
      "确定关闭该端口占用进程吗？\n"
      + "进程：" + (processName || "-") + "\n"
      + "PID：" + pid + "\n"
      + "端口：" + (host || "*") + ":" + port + "\n"
      + "关闭后该进程会被终止。"
    );
    if (!confirmed) {
      return;
    }

    const finalConfirmed = window.confirm(
      "二次确认：确实要终止该进程吗？\n"
      + "PID：" + pid + "\n"
      + "端口：" + (host || "*") + ":" + port + "\n"
      + "此操作会立即关闭进程，可能中断正在运行的服务。"
    );
    if (!finalConfirmed) {
      return;
    }

    return runBusyAction({
      triggerNode: triggerNode,
      busyText: "关闭中...",
      statusMessage: "正在关闭端口 " + port + " 的进程 PID " + pid + "，请稍候..."
    }, async function () {
      const payload = await request("/api/ports/close", {
        method: "POST",
        headers: {
          "Content-Type": "application/x-www-form-urlencoded; charset=UTF-8"
        },
        body: new URLSearchParams({
          pid: String(pid),
          port: String(port),
          processName: processName
        }).toString()
      });

      await loadSystemSnapshot({ force: true });
      const message = payload.closed === false
        ? ("已发送关闭请求：端口 " + port + " 的进程 PID " + pid + "。")
        : ("已关闭端口 " + port + " 的进程 PID " + pid + "。");
      setStatusBox(message, "ok");
      showToast(message, false);
    });
  }

  async function deleteProject(projectKey, triggerNode) {
    const project = getProjectByKey(projectKey || state.selectedKey);
    if (!project) {
      return;
    }

    const confirmed = window.confirm(
      "确定删除项目“" + formatProjectName(project) + "”吗？\n将删除：项目映射、外部配置目录、日志目录。\n不会删除：共用 Jar 文件。"
    );
    if (!confirmed) {
      return;
    }

    return runBusyAction({
      triggerNode: triggerNode,
      busyText: "删除中...",
      statusMessage: "正在删除项目 " + formatProjectLabel(project) + "，请稍候..."
    }, async function () {
      await request("/api/projects/" + encodeURIComponent(project.projectKey) + "/delete", {
        method: "POST"
      });

      if (project.projectKey === state.selectedKey) {
        const fallbackProject = state.projects.find((item) => item.projectKey !== project.projectKey) || null;
        state.selectedKey = fallbackProject ? fallbackProject.projectKey : null;
        state.config = null;
        state.logs = null;
      }

      await refreshAll();

      const message = "项目已删除：" + formatProjectLabel(project);
      setStatusBox(message, "ok");
      showToast(message, false);
    });
  }

  async function deleteSelectedProject(triggerNode) {
    const project = getSelectedProject();
    if (!project) {
      return;
    }

    const confirmed = window.confirm(
      "确定删除当前项目吗？\n将删除：项目映射、外部配置目录、日志目录。\n不会删除：共用 Jar 文件。"
    );
    if (!confirmed) {
      return;
    }

    return runBusyAction({
      triggerNode: triggerNode,
      busyText: "删除中...",
      statusMessage: "正在删除项目 " + formatProjectLabel(project) + "，请稍候..."
    }, async function () {
      await request("/api/projects/" + encodeURIComponent(project.projectKey) + "/delete", {
        method: "POST"
      });

      state.config = null;
      state.logs = null;

      await refreshAll();

      const message = "\u9879\u76ee\u5df2\u5220\u9664\uff1a" + formatProjectLabel(project);
      setStatusBox(message, "ok");
      showToast(message, false);
    });
  }

  async function handleRuntimeAction(action, projectKey, triggerNode) {
    if (action === "logs") {
      await openLogDialog(projectKey);
      return;
    }

    const selectionChanged = state.selectedKey !== projectKey;
    if (selectionChanged) {
      await selectProject(projectKey);
    }

    if (action === "start" || action === "stop") {
      await triggerProjectAction(action, projectKey, triggerNode);
      return;
    }

    if (action === "refresh") {
      await runBusyAction({
        triggerNode: triggerNode,
        busyText: "刷新中...",
        statusMessage: "正在刷新运行状态，请稍候..."
      }, async function () {
        await loadSystemSnapshot({ force: true });
        if (projectKey === state.selectedKey) {
          await loadProjectLogs();
        }
        setStatusBox("运行状态已刷新。", "ok");
        showToast("运行状态已刷新。", false);
      });
      return;
    }

  }

  async function handleActionClick(action, triggerNode) {
    if (action === "reload-projects") {
      await runBusyAction({
        triggerNode: triggerNode,
        busyText: "加载中...",
        statusMessage: "正在重新加载项目映射，请稍候..."
      }, async function () {
        await refreshAll({ forceSystemSnapshot: true });
        setStatusBox("映射已重新加载。", "ok");
        showToast("映射已重新加载。", false);
      });
      return;
    }
    if (action === "refresh-all") {
      await runBusyAction({
        triggerNode: triggerNode,
        busyText: "刷新中...",
        statusMessage: "正在刷新全部内容，请稍候..."
      }, async function () {
        await refreshAll({ forceSystemSnapshot: true });
        setStatusBox("全部内容已刷新。", "ok");
        showToast("全部内容已刷新。", false);
      });
      return;
    }
    if (action === "refresh-runtime") {
      await runBusyAction({
        triggerNode: triggerNode,
        busyText: "刷新中...",
        statusMessage: "正在刷新运行状态，请稍候..."
      }, async function () {
        await loadSystemSnapshot({ force: true });
        setStatusBox("运行状态已刷新。", "ok");
        showToast("运行状态已刷新。", false);
      });
      return;
    }
    if (action === "refresh-ports") {
      await runBusyAction({
        triggerNode: triggerNode,
        busyText: "刷新中...",
        statusMessage: "正在刷新端口占用，请稍候..."
      }, async function () {
        await loadSystemSnapshot({ force: true });
        setStatusBox("端口占用已刷新。", "ok");
        showToast("端口占用已刷新。", false);
      });
      return;
    }
    if (action === "validate-selected") {
      await runBusyAction({
        triggerNode: triggerNode,
        busyText: "校验中...",
        statusMessage: "正在校验当前项目配置，请稍候..."
      }, async function () {
        await validateSelected();
      });
      return;
    }
    if (action === "reload-config" || action === "reload-raw-config") {
      await runBusyAction({
        triggerNode: triggerNode,
        busyText: "读取中...",
        statusMessage: "正在重新读取配置，请稍候..."
      }, async function () {
        await loadProjectConfig();
        setStatusBox("配置已重新读取。", "ok");
        showToast("配置已重新读取。", false);
      });
      return;
    }
    if (action === "save-basic-config") {
      await runBusyAction({
        triggerNode: triggerNode,
        busyText: "保存中...",
        statusMessage: "正在保存普通配置，请稍候..."
      }, async function () {
        await saveBasicConfig();
      });
      return;
    }
    if (action === "save-raw-config") {
      await runBusyAction({
        triggerNode: triggerNode,
        busyText: "保存中...",
        statusMessage: "正在保存高级配置，请稍候..."
      }, async function () {
        await saveRawConfig();
      });
      return;
    }
    if (action === "toggle-db-password") {
      setPasswordVisibility(refs.basic.dbPassword.type === "password");
      return;
    }
    if (action === "clear-dialog-field") {
      clearDialogField(triggerNode ? triggerNode.getAttribute("data-target-id") : "");
      return;
    }
    if (action === "choose-dialog-file") {
      chooseDialogFile(triggerNode ? triggerNode.getAttribute("data-target-id") : "");
      return;
    }
    if (action === "refresh-logs") {
      await runBusyAction({
        triggerNode: triggerNode,
        busyText: "刷新中...",
        statusMessage: "正在刷新日志，请稍候..."
      }, async function () {
        await loadProjectLogs();
        setStatusBox("日志已刷新。", "ok");
        showToast("日志已刷新。", false);
      });
      return;
    }
    if (action === "refresh-log-dialog") {
      await refreshLogDialogOnly({ manual: true });
      return;
    }
    if (action === "close-log-dialog") {
      closeLogDialog();
      return;
    }
    if (action === "clear-logs") {
      await clearLogs(triggerNode);
      return;
    }
    if (action === "clear-all-logs") {
      await clearAllLogs(triggerNode);
      return;
    }
    if (action === "delete-selected-project") {
      await deleteSelectedProject(triggerNode);
      return;
    }
    if (action === "view-selected-logs") {
      await openLogDialog(state.selectedKey);
      return;
    }
    if (action === "start-selected") {
      const project = getSelectedProject();
      if (project) {
        await triggerProjectAction("start", project.projectKey, triggerNode);
      }
      return;
    }
    if (action === "stop-selected") {
      const project = getSelectedProject();
      if (project) {
        await triggerProjectAction("stop", project.projectKey, triggerNode);
      }
      return;
    }
    if (action === "open-copy-dialog") {
      await copySelectedProjectDirectly(triggerNode);
      return;
    }
    if (action === "open-jar-manager") {
      await openJarManager();
      return;
    }
    if (action === "close-jar-manager") {
      closeJarManager();
      return;
    }
    if (action === "choose-managed-jar-file") {
      refs.jarManager.file.click();
      return;
    }
    if (action === "delete-managed-jar") {
      await deleteManagedJar(triggerNode ? triggerNode.getAttribute("data-jar-source") : "", triggerNode);
      return;
    }
    if (action === "open-import-dialog") {
      openProjectDialog("import");
      return;
    }
    if (action === "close-project-dialog") {
      closeProjectDialog();
      return;
    }
    if (action === "submit-project-dialog") {
      await submitProjectDialogV2(triggerNode);
      return;
    }
    if (action === "save-project-detail") {
      await saveProjectDetail(triggerNode);
      return;
    }

    showToast("当前阶段暂未实现该操作。", true);
  }

  function bindEvents() {
    document.addEventListener("click", async function (event) {
      const projectNode = event.target.closest(".project-item");
      const runtimeButton = event.target.closest("[data-runtime-action]");
      const portButton = event.target.closest("[data-port-action]");
      const actionButton = event.target.closest("[data-action]");
      const panelTabButton = event.target.closest("[data-panel-tab]");

      try {
        if (ui.pendingActionPromise) {
          return;
        }

        if (panelTabButton) {
          setActivePanel(panelTabButton.getAttribute("data-panel-tab"));
          return;
        }

        if (runtimeButton) {
          await handleRuntimeAction(
            runtimeButton.getAttribute("data-runtime-action"),
            runtimeButton.getAttribute("data-project-key"),
            runtimeButton
          );
          return;
        }

        if (portButton) {
          if (portButton.getAttribute("data-port-action") === "close") {
            await closePortProcess(portButton);
          }
          return;
        }

        if (actionButton) {
          if (actionButton.getAttribute("data-action") === "delete-project-item") {
            await deleteProject(actionButton.getAttribute("data-project-key"), actionButton);
            return;
          }

          await handleActionClick(actionButton.getAttribute("data-action"), actionButton);
          return;
        }

        if (projectNode) {
          await selectProject(projectNode.getAttribute("data-project-key"));
        }
      } catch (error) {
        handleUiError(error);
      }
    });

    refs.projectJarSelect.addEventListener("change", syncProjectJarPreview);
    refs.fields.serverPort.addEventListener("input", syncMappedPortPreview);
    refs.fields.serverPort.addEventListener("change", syncMappedPortPreview);
    if (refs.autoSyncInterval) {
      refs.autoSyncInterval.addEventListener("change", function () {
        setAutoSyncInterval(refs.autoSyncInterval.value);
      });
    }
    refs.dialog.jarSelect.addEventListener("change", function () {
      if (state.dialogMode) {
        refs.dialog.jarSelect.dataset.preferred = refs.dialog.jarSelect.value;
      }
    });
    refs.dialog.launchModeInputs.forEach((input) => {
      input.addEventListener("click", function () {
        setDialogLaunchMode(input.getAttribute("data-launch-mode"));
      });
    });
    refs.dialog.projectKey.addEventListener("input", syncDialogFieldActionState);
    refs.dialog.displayName.addEventListener("input", syncDialogFieldActionState);

    refs.dialog.configFile.addEventListener("change", function () {
      syncDialogFileNames();
      const file = getDialogConfigFile();
      if (!file) {
        return;
      }
      setDialogMessage("已选择配置文件：" + file.name, "");
    });
    refs.dialog.jarFile.addEventListener("change", function () {
      syncDialogFileNames();
      const file = getDialogJarFile();
      if (!file) {
        return;
      }
      setDialogMessage("已选择独立运行 JAR：" + file.name, "");
    });
    refs.jarManager.file.addEventListener("change", async function () {
      if (!getManagedJarFile()) {
        return;
      }

      try {
        await importManagedJar(document.querySelector("[data-action='choose-managed-jar-file']"));
      } catch (error) {
        handleUiError(error);
      }
    });
  }

  async function initialize() {
    state.autoSyncIntervalMs = readAutoSyncInterval();
    syncAutoSyncControl();
    bindEvents();
    updatePanelSwitch();
    setSelectionControlsDisabled(true);
    renderProjectDetails();
    renderRuntime();
    renderPorts();
    renderLogs();
    renderDialog();
    renderJarManager();
    resetStatusBox();

    try {
      await refreshAll();
    } catch (error) {
      setBridgeStatus("桥接服务不可用：" + error.message, false);
      showToast(error.message, true);
    }
  }

  initialize();
})();
