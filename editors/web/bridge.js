window.acquireVsCodeApi = () => ({
  postMessage(message) {
    if (message.type === "ready")
      parent.postMessage({ type: "ready" }, location.origin);
    if (message.type === "source") parent.postMessage(message, location.origin);
    if (message.type === "rendered" && !document.body.dataset.initialized) {
      document.body.dataset.initialized = "true";
      for (const button of document.querySelectorAll(".datum-tools button"))
        if (
          button.textContent === "Levels" &&
          button.getAttribute("aria-pressed") === "false"
        )
          button.click();
    }
  },
});
