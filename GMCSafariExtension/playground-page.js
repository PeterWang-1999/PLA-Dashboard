(() => {
  "use strict";
  if (window.top !== window || !isPlaygroundURL(location.href)) return;
  let isChecking = false;
  let port;

  function connect() {
    if (port) return;
    try {
      const connection = browser.runtime.connect({name: "gmc-playground-page"});
      port = connection;
      connection.onMessage.addListener(message => {
        if (message?.checkPlayground === true) void check();
      });
      connection.onDisconnect.addListener(() => { if (port === connection) port = undefined; });
    } catch {
      // A normal runtime message can still reach the extension without this port.
    }
  }

  async function check() {
    if (isChecking) return;
    isChecking = true;
    connect();
    const send = request => browser.runtime.sendMessage({playgroundBridge: true, ...request});
    try {
      const pending = await send({action: "playgroundRequest"});
      if (!pending?.id) return;
      const result = await readPlaygroundAccessToken(pending.rejectedFingerprint, pending.id);
      if (result.status === "ready") {
        await send({action: "playgroundToken", id: pending.id, accessToken: result.token});
      } else if (["no-token", "wrong-scope", "refreshing"].includes(result.status)) {
        await send({action: "playgroundStatus", id: pending.id, status: result.status});
      }
    } catch {
      // Safari may suspend the background page. The extension wake-up or next check retries.
    } finally {
      isChecking = false;
    }
  }

  document.addEventListener("visibilitychange", check);
  window.addEventListener("focus", check);
  setInterval(check, 3_000);
  void check();
})();
