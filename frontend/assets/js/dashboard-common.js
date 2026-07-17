(function () {
  "use strict";

  function showToast(toastElement, message, isError) {
    if (!toastElement) {
      return;
    }

    toastElement.textContent = message;
    toastElement.style.background = isError ? "rgba(120, 40, 18, 0.95)" : "rgba(35, 28, 19, 0.92)";
    toastElement.classList.add("is-visible");
    clearTimeout(toastElement.__dashboardToastTimer);
    toastElement.__dashboardToastTimer = window.setTimeout(function () {
      toastElement.classList.remove("is-visible");
    }, 3200);
  }

  async function performRequest(path, options) {
    const response = await fetch(path, options || {});
    const text = await response.text();
    let payload = {};

    try {
      payload = text ? JSON.parse(text) : {};
    } catch (error) {
      payload = { message: text || "返回内容不是有效的 JSON" };
    }

    if (!response.ok || payload.ok === false) {
      throw new Error(payload.message || ("请求失败: " + response.status));
    }

    return payload;
  }

  function createRequestClient() {
    const pendingReads = new Map();

    return function request(path, options) {
      const normalized = options || {};
      const method = String(normalized.method || "GET").toUpperCase();
      if (method !== "GET") {
        return performRequest(path, normalized);
      }

      const requestKey = method + ":" + path;
      const pending = pendingReads.get(requestKey);
      if (pending) {
        return pending;
      }

      const promise = performRequest(path, normalized).finally(function () {
        if (pendingReads.get(requestKey) === promise) {
          pendingReads.delete(requestKey);
        }
      });
      pendingReads.set(requestKey, promise);
      return promise;
    };
  }

  function setValidationBox(element, message, kind) {
    if (!element) {
      return;
    }

    element.className = "validation-box";
    if (kind === "ok") {
      element.classList.add("is-ok");
    }
    if (kind === "busy") {
      element.classList.add("is-busy");
    }
    if (kind === "error") {
      element.classList.add("is-error");
    }
    element.textContent = message;
  }

  function setBusyButton(button, busy, busyText) {
    if (!button || !button.classList) {
      return;
    }

    if (busy) {
      if (!button.dataset.busyLabel) {
        button.dataset.busyLabel = button.textContent;
      }
      if (busyText) {
        button.textContent = busyText;
      }
      button.classList.add("is-busy");
      button.setAttribute("aria-busy", "true");
      return;
    }

    if (button.dataset.busyLabel) {
      button.textContent = button.dataset.busyLabel;
      delete button.dataset.busyLabel;
    }
    button.classList.remove("is-busy");
    button.removeAttribute("aria-busy");
  }

  function formatTime(value) {
    if (!value) {
      return "-";
    }

    const date = new Date(value);
    if (Number.isNaN(date.getTime())) {
      return value;
    }

    return date.toLocaleString("zh-CN", {
      hour12: false,
      year: "numeric",
      month: "2-digit",
      day: "2-digit",
      hour: "2-digit",
      minute: "2-digit",
      second: "2-digit"
    });
  }

  window.DashboardCommon = {
    createRequestClient: createRequestClient,
    performRequest: performRequest,
    formatTime: formatTime,
    setBusyButton: setBusyButton,
    setValidationBox: setValidationBox,
    showToast: showToast
  };
})();
