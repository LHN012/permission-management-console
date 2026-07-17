(function () {
  "use strict";

  const pageKind = document.body.getAttribute("data-page-kind") || "";
  const search = new URLSearchParams(window.location.search);

  const state = {
    projectKey: search.get("projectKey") || "",
    config: null
  };

  const ui = {
    activeAction: null,
    activeActionPromise: null,
    loadToken: 0,
    editorReady: false,
    baselineSignature: "",
    hasDirtyChanges: false
  };

  const refs = {
    pageSubtitle: document.getElementById("page-subtitle"),
    pageStatus: document.getElementById("page-status"),
    formMessage: document.getElementById("form-message"),
    toast: document.getElementById("toast"),
    toggleDbPassword: document.getElementById("toggle-db-password"),
    backHome: document.getElementById("back-home"),
    openBasicPage: document.getElementById("open-basic-page"),
    openAdvancedPage: document.getElementById("open-advanced-page"),
    summary: {
      projectName: document.getElementById("summary-project-name"),
      appCode: document.getElementById("summary-app-code"),
      appName: document.getElementById("summary-app-name"),
      configPort: document.getElementById("summary-config-port"),
      dbHost: document.getElementById("summary-db-host"),
      updatedAt: document.getElementById("summary-updated-at")
    },
    fields: {
      projectKey: document.getElementById("f-project-key"),
      configFile: document.getElementById("f-config-file"),
      dbName: document.getElementById("f-db-name"),
      dbUsername: document.getElementById("f-db-username"),
      dbDriver: document.getElementById("f-db-driver")
    },
    basic: {
      dbType: document.getElementById("db-type"),
      dbUrl: document.getElementById("db-url"),
      dbUsername: document.getElementById("db-username"),
      dbPassword: document.getElementById("db-password"),
      dbSalt: document.getElementById("db-salt")
    },
    rawEditor: document.getElementById("raw-config-editor")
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

  function formatTime(value) {
    return common.formatTime ? common.formatTime(value) : (value || "-");
  }

  function setPageStatus(message, isError) {
    refs.pageStatus.textContent = message;
    refs.pageStatus.style.color = isError ? "var(--warn)" : "var(--ink)";
  }

  function setFormMessage(message, kind) {
    common.setValidationBox(refs.formMessage, message, kind);
  }

  function setEditorDisabled(disabled) {
    document.querySelectorAll("[data-config-field], [data-action]").forEach((node) => {
      node.disabled = disabled;
    });
  }

  function syncEditorDisabledState() {
    setEditorDisabled(!ui.editorReady || !!ui.activeActionPromise);
  }

  function setPasswordVisibility(visible) {
    if (!refs.basic.dbPassword || !refs.toggleDbPassword) {
      return;
    }

    refs.basic.dbPassword.type = visible ? "text" : "password";
    refs.toggleDbPassword.textContent = visible ? "隐藏" : "显示";
  }

  function ensureDbTypeOption(value) {
    if (!refs.basic.dbType) {
      return;
    }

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

  function syncLinks() {
    const suffix = state.projectKey ? ("?projectKey=" + encodeURIComponent(state.projectKey)) : "";

    if (refs.backHome) {
      refs.backHome.href = "./index.html" + suffix;
    }
    if (refs.openBasicPage) {
      refs.openBasicPage.href = "./basic-config.html" + suffix;
    }
    if (refs.openAdvancedPage) {
      refs.openAdvancedPage.href = "./advanced-config.html" + suffix;
    }
  }

  function getReadyStatusMessage() {
    return "已加载配置，可直接编辑。";
  }

  function getReadyFormMessage() {
    return pageKind === "advanced"
      ? "直接编辑完整配置文件，保存时将按 UTF-8 写回原文件。"
      : "若当前实例密码带有前缀包装，且填写了盐值，保存时会自动保留该前缀。";
  }

  function getDirtyStatusMessage() {
    return "当前有未保存更改。";
  }

  function getDirtyFormMessage() {
    return pageKind === "advanced"
      ? "配置全文已有未保存修改，重新读取或离开页面前请先保存。"
      : "普通配置已有未保存修改，离开页面前请先保存，以免覆盖数据库连接信息。";
  }

  function getNoChangesMessage() {
    return "未检测到配置变更，无需保存。";
  }

  function readEditorState() {
    if (pageKind === "advanced") {
      return refs.rawEditor ? refs.rawEditor.value : "";
    }

    return {
      dbType: refs.basic.dbType ? refs.basic.dbType.value : "",
      dbUrl: refs.basic.dbUrl ? refs.basic.dbUrl.value : "",
      dbUsername: refs.basic.dbUsername ? refs.basic.dbUsername.value : "",
      dbPassword: refs.basic.dbPassword ? refs.basic.dbPassword.value : "",
      dbSalt: refs.basic.dbSalt ? refs.basic.dbSalt.value : ""
    };
  }

  function getEditorSignature() {
    const snapshot = readEditorState();
    return typeof snapshot === "string" ? snapshot : JSON.stringify(snapshot);
  }

  function markEditorClean() {
    ui.baselineSignature = getEditorSignature();
    ui.hasDirtyChanges = false;
  }

  function hasEditorChanges() {
    if (!ui.editorReady) {
      return false;
    }

    return getEditorSignature() !== ui.baselineSignature;
  }

  function syncDirtyState() {
    if (!ui.editorReady || ui.activeActionPromise) {
      return;
    }

    const dirty = hasEditorChanges();
    if (dirty === ui.hasDirtyChanges) {
      return;
    }

    ui.hasDirtyChanges = dirty;
    if (dirty) {
      setPageStatus(getDirtyStatusMessage(), false);
      setFormMessage(getDirtyFormMessage(), "");
      return;
    }

    setPageStatus(getReadyStatusMessage(), false);
    setFormMessage(getReadyFormMessage(), "");
  }

  function renderConfig() {
    const config = state.config;
    const database = config && config.database ? config.database : {};
    const displayName = config ? (config.displayName || config.projectKey || state.projectKey) : state.projectKey;
    const dbHost = [database.host, database.port].filter(Boolean).join(":") || "-";

    refs.pageSubtitle.textContent = config
      ? displayName + " (" + config.projectKey + ")"
      : "未选择项目";

    refs.summary.projectName.textContent = displayName || "-";
    refs.summary.appCode.textContent = config && config.summary ? (config.summary.appCode || "-") : "-";
    refs.summary.appName.textContent = config && config.summary ? (config.summary.appName || "-") : "-";
    refs.summary.configPort.textContent = config && config.summary ? (config.summary.serverPort || "-") : "-";
    refs.summary.dbHost.textContent = dbHost;
    refs.summary.updatedAt.textContent = config ? formatTime(config.updatedAt) : "-";

    refs.fields.projectKey.value = config ? (config.projectKey || "") : state.projectKey;
    refs.fields.configFile.value = config ? (config.configFile || "") : "";
    refs.fields.dbName.value = config ? (database.databaseName || "") : "";
    refs.fields.dbUsername.value = config ? (database.username || "") : "";
    refs.fields.dbDriver.value = config ? (database.driver || "") : "";

    if (pageKind === "basic") {
      ensureDbTypeOption(config ? (database.type || "") : "");
      refs.basic.dbUrl.value = config ? (database.url || "") : "";
      refs.basic.dbUsername.value = config ? (database.username || "") : "";
      refs.basic.dbPassword.value = config ? (database.password || "") : "";
      refs.basic.dbSalt.value = config ? (database.salt || "") : "";
      setPasswordVisibility(false);
    }

    if (pageKind === "advanced" && refs.rawEditor) {
      refs.rawEditor.value = config ? (config.rawContent || "") : "";
    }

    if (config) {
      document.title = (pageKind === "advanced" ? "高级配置编辑" : "普通配置编辑") + " - " + displayName;
    }
  }

  async function runEditorAction(actionKey, task) {
    if (ui.activeActionPromise) {
      return null;
    }

    ui.activeAction = actionKey;
    ui.activeActionPromise = Promise.resolve().then(task);
    syncEditorDisabledState();

    try {
      return await ui.activeActionPromise;
    } finally {
      if (ui.activeAction === actionKey) {
        ui.activeAction = null;
      }
      if (ui.activeActionPromise) {
        ui.activeActionPromise = null;
      }
      syncEditorDisabledState();
    }
  }

  async function loadConfig() {
    if (!state.projectKey) {
      throw new Error("缺少项目标识，请从管理首页进入配置页面。");
    }

    const loadToken = ++ui.loadToken;
    const payload = await request("/api/projects/" + encodeURIComponent(state.projectKey) + "/config");
    if (loadToken !== ui.loadToken) {
      return payload;
    }

    state.config = payload;
    ui.editorReady = true;
    renderConfig();
    markEditorClean();
    syncEditorDisabledState();
    return payload;
  }

  async function saveBasicConfig() {
    if (!hasEditorChanges()) {
      const message = getNoChangesMessage();
      setPageStatus(message, false);
      setFormMessage(message, "ok");
      showToast(message, false);
      return null;
    }

    const body = new URLSearchParams({
      dbType: refs.basic.dbType.value,
      dbUrl: refs.basic.dbUrl.value,
      dbUsername: refs.basic.dbUsername.value,
      dbPassword: refs.basic.dbPassword.value,
      dbSalt: refs.basic.dbSalt.value
    });

    const payload = await request("/api/projects/" + encodeURIComponent(state.projectKey) + "/config/basic", {
      method: "POST",
      headers: {
        "Content-Type": "application/x-www-form-urlencoded; charset=UTF-8"
      },
      body: body.toString()
    });

    state.config = payload.config || state.config;
    renderConfig();
    markEditorClean();
    setPageStatus("普通配置已保存。", false);
    setFormMessage(payload.message || "普通配置已保存。", "ok");
    showToast(payload.message || "普通配置已保存。", false);
  }

  async function saveRawConfig() {
    if (!hasEditorChanges()) {
      const message = getNoChangesMessage();
      setPageStatus(message, false);
      setFormMessage(message, "ok");
      showToast(message, false);
      return null;
    }

    const payload = await request("/api/projects/" + encodeURIComponent(state.projectKey) + "/config/raw", {
      method: "POST",
      headers: {
        "Content-Type": "text/plain; charset=UTF-8"
      },
      body: refs.rawEditor.value
    });

    state.config = payload.config || state.config;
    renderConfig();
    markEditorClean();
    setPageStatus("高级配置已保存。", false);
    setFormMessage(payload.message || "高级配置已保存。", "ok");
    showToast(payload.message || "高级配置已保存。", false);
  }

  async function handleAction(action) {
    if (action === "reload") {
      return runEditorAction("reload", async function () {
        if (ui.hasDirtyChanges && !window.confirm("当前有未保存的修改，重新读取会丢失这些内容。是否继续？")) {
          return null;
        }
        await loadConfig();
        setPageStatus("配置已重新读取。", false);
        setFormMessage(
          pageKind === "advanced"
            ? "配置全文已重新载入。"
            : "普通配置已重新读取，可继续修改数据库连接信息。",
          "ok"
        );
        showToast("配置已重新读取。", false);
      });
    }

    if (action === "save") {
      return runEditorAction("save", async function () {
        if (pageKind === "advanced") {
          await saveRawConfig();
        } else {
          await saveBasicConfig();
        }
      });
    }

    if (action === "toggle-password") {
      if (ui.activeActionPromise) {
        return;
      }
      setPasswordVisibility(refs.basic.dbPassword.type === "password");
    }
  }

  function bindEvents() {
    document.addEventListener("click", async function (event) {
      const actionButton = event.target.closest("[data-action]");
      if (!actionButton) {
        return;
      }

      try {
        await handleAction(actionButton.getAttribute("data-action"));
      } catch (error) {
        setPageStatus("桥接请求失败", true);
        setFormMessage(error.message, "error");
        showToast(error.message, true);
      }
    });

    document.addEventListener("input", function (event) {
      if (!event.target || !event.target.matches("[data-config-field]")) {
        return;
      }
      syncDirtyState();
    });

    document.addEventListener("change", function (event) {
      if (!event.target || !event.target.matches("[data-config-field]")) {
        return;
      }
      syncDirtyState();
    });

    window.addEventListener("beforeunload", function (event) {
      if (!ui.hasDirtyChanges) {
        return;
      }
      event.preventDefault();
      event.returnValue = "";
    });
  }

  async function initialize() {
    syncLinks();
    bindEvents();
    syncEditorDisabledState();

    if (!state.projectKey) {
      setPageStatus("缺少项目标识，请从管理首页进入。", true);
      setFormMessage("当前页面缺少 projectKey 参数，无法确定要编辑哪个项目。", "error");
      return;
    }

    try {
      await loadConfig();
      setPasswordVisibility(false);
      setPageStatus(getReadyStatusMessage(), false);
      setFormMessage(getReadyFormMessage(), "");
    } catch (error) {
      setPageStatus("桥接服务不可用", true);
      setFormMessage(error.message, "error");
      showToast(error.message, true);
    }
  }

  initialize();
})();
