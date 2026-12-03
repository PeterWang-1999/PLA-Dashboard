"use strict";

function isPlaygroundURL(rawURL) {
  try {
    const url = new URL(rawURL);
    return url.origin === "https://developers.google.com" &&
      (url.pathname === "/oauthplayground/" || url.pathname === "/oauthplayground");
  } catch {
    return false;
  }
}

async function readPlaygroundAccessToken(rejectedFingerprint, requestID) {
  // Executed in the extension's isolated world. Recheck after tab navigation.
  if (location.origin !== "https://developers.google.com" ||
      !["/oauthplayground", "/oauthplayground/"].includes(location.pathname)) {
    return {status: "wrong-page"};
  }

  const scopes = new URL(location.href).searchParams.get("scope");
  if (scopes && !scopes.split(/\s+/).includes("https://www.googleapis.com/auth/content")) {
    return {status: "wrong-scope"};
  }
  const token = document.getElementById("access_token_field")?.value?.trim();
  const remaining = document.getElementById("countDownValue")?.textContent?.trim();
  const usable = token && /^[A-Za-z0-9._~+/=-]{20,4096}$/.test(token) && !(remaining && Number(remaining) <= 5);
  if (usable) {
    if (!rejectedFingerprint) return {status: "ready", token};
    const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(token));
    const fingerprint = Array.from(new Uint8Array(digest), byte => byte.toString(16).padStart(2, "0")).join("");
    if (fingerprint !== rejectedFingerprint) return {status: "ready", token};
  }
  if (!rejectedFingerprint || !requestID) return {status: "no-token"};

  // Let Playground exchange its own refresh token. The extension never reads that field.
  const previousAttempt = globalThis.plaGMCPlaygroundRefresh;
  if (previousAttempt?.id === requestID) {
    return {status: Date.now() - previousAttempt.time < 12_000 ? "refreshing" : "no-token"};
  }
  const button = document.getElementById("refreshAccessToken");
  if (!button || button.disabled || button.classList.contains("disabled")) return {status: "no-token"};
  globalThis.plaGMCPlaygroundRefresh = {id: requestID, time: Date.now()};
  button.click();
  return {status: "refreshing"};
}

let playgroundTransferActive = false;
function playgroundPageRequest(message) {
  if (message.action === "playgroundRequest") return {action: "playgroundRequest"};
  if (typeof message.id !== "string") return;
  if (message.action === "playgroundStatus" && ["no-token", "wrong-scope", "refreshing"].includes(message.status)) {
    return {action: "playgroundStatus", id: message.id, status: message.status};
  }
  if (message.action === "playgroundToken" && typeof message.accessToken === "string") {
    return {action: "playgroundToken", id: message.id, accessToken: message.accessToken};
  }
}

async function transferPlaygroundToken({activeOnly = false, multipleConnectedPages = false} = {}) {
  if (playgroundTransferActive) return "busy";
  playgroundTransferActive = true;
  const target = "Peter-Wang.PLADashboard";
  let id;
  async function report(status) {
    if (id) await browser.runtime.sendNativeMessage(target, {action: "playgroundStatus", id, status}).catch(() => {});
    return status;
  }
  try {
    const pending = await browser.runtime.sendNativeMessage(target, {action: "playgroundRequest"});
    if (!pending?.id) return "no-request";
    id = pending.id;

    if (multipleConnectedPages) return await report("multiple-tabs");
    const query = activeOnly ? {active: true, lastFocusedWindow: true} : {};
    const eligible = (await browser.tabs.query(query)).filter(item => isPlaygroundURL(item.url) && item.id != null);
    if (eligible.length > 1) return await report("multiple-tabs");
    const [tab] = eligible;
    if (!tab || tab.id == null) return await report("no-tab");

    const [injection] = await browser.scripting.executeScript({
      target: {tabId: tab.id, frameIds: [0]}, func: readPlaygroundAccessToken,
      args: [pending.rejectedFingerprint ?? null, pending.id]
    });
    const result = injection?.result;
    if (result?.status !== "ready") return await report(result?.status ?? "no-token");
    const reply = await browser.runtime.sendNativeMessage(target, {
      action: "playgroundToken", id: pending.id, accessToken: result.token
    });
    return reply?.active ? "sent" : "no-request";
  } catch {
    return await report("unavailable");
  } finally {
    playgroundTransferActive = false;
  }
}
