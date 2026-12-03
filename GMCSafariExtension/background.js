const nativeApp = "Peter-Wang.PLADashboard";
let isClaiming = false;
let lastProductTab;

const queueAlarm = "gmc-export-queue";
const injectingTabs = new Set();
const productPorts = new Set();
const playgroundPorts = new Set();

browser.runtime.onConnect.addListener(port => {
  if (port.name === "gmc-playground-page") {
    if (typeof isPlaygroundURL !== "function" ||
        !isPlaygroundURL(port.sender?.url || port.sender?.tab?.url) || (port.sender?.frameId ?? 0) !== 0) return;
    playgroundPorts.add(port);
    port.onDisconnect.addListener(() => playgroundPorts.delete(port));
    wakePlayground();
    return;
  }
  if (port.name !== "gmc-product-list") return;
  productPorts.add(port);
  port.onDisconnect.addListener(() => productPorts.delete(port));
  void checkQueue().catch(() => {});
});

browser.runtime.onMessage.addListener((message, sender, sendResponse) => {
  const senderURL = sender.url || sender.tab?.url;
  if (message?.playgroundBridge === true) {
    if (typeof isPlaygroundURL !== "function" || !isPlaygroundURL(senderURL) ||
        (sender.frameId ?? 0) !== 0 || playgroundPorts.size > 1) return false;
    const request = playgroundPageRequest(message);
    if (!request) return false;
    browser.runtime.sendNativeMessage(nativeApp, request)
      .then(sendResponse, () => sendResponse({active: false}));
    return true;
  }
  const senderMerchant = productPage(senderURL)?.searchParams.get("a");
  const reportedPage = productPage(message?.pageURL);
  if ((sender.frameId ?? 0) !== 0 || !reportedPage ||
      (!senderURL && sender.tab?.id == null) ||
      (senderURL && !senderURL.startsWith("https://merchants.google.com/")) ||
      (senderMerchant && senderMerchant !== reportedPage.searchParams.get("a"))) return false;

  if (typeof message?.checkJob === "string") {
    const request = {id: message.checkJob};
    if (["ready", "missing", "failed"].includes(message.status)) {
      request.status = message.status;
      if (typeof message.error === "string") request.message = message.error;
    }
    browser.runtime.sendNativeMessage(nativeApp, request)
      .then(sendResponse, () => sendResponse({active: false}));
    return true;
  }
  if (message?.checkQueue === true) {
    checkQueue({...sender.tab, url: reportedPage.href, canExport: message.canExport !== false})
      .then(result => sendResponse(result ?? {active: true}), error =>
        sendResponse({active: false, message: error.message}));
    return true;
  }
  return false;
});

browser.alarms?.onAlarm.addListener(alarm => {
  if (alarm.name === queueAlarm) {
    void checkQueue().catch(() => {});
    wakePlayground();
  }
});
browser.tabs.onActivated?.addListener(() => { void checkQueue().catch(() => {}); });
browser.tabs.onUpdated?.addListener((_id, change, tab) => {
  if ((change.status === "complete" || change.url) && productPage(tab.url)) {
    void checkQueue().catch(() => {});
  }
});
browser.runtime.onInstalled.addListener(scheduleQueueCheck);
browser.runtime.onStartup.addListener(scheduleQueueCheck);
void browser.alarms?.get(queueAlarm).then(alarm => {
  if (!alarm) scheduleQueueCheck();
}).catch(() => {});

// The app sends a wake-up after writing a job. Polling also recovers if Safari drops the port.
let nativePort;
function connectNativeQueue() {
  if (nativePort) return;
  try {
    nativePort = browser.runtime.connectNative(nativeApp);
    nativePort.onMessage.addListener(() => {
      void checkQueue().catch(() => {});
      wakePlayground();
    });
    nativePort.onDisconnect.addListener(() => { nativePort = undefined; });
  } catch {
    // Retry on the next alarm or page poll.
  }
}
connectNativeQueue();

function wakePlayground() {
  if (playgroundPorts.size === 1) {
    const port = playgroundPorts.values().next().value;
    try {
      port.postMessage({checkPlayground: true});
      return;
    } catch {
      playgroundPorts.delete(port);
    }
  }
  if (typeof transferPlaygroundToken === "function") {
    void transferPlaygroundToken({multipleConnectedPages: playgroundPorts.size > 1});
  }
}

function scheduleQueueCheck() {
  browser.alarms?.create(queueAlarm, {periodInMinutes: 0.5});
  void checkQueue().catch(() => {});
}

function productPage(rawURL) {
  if (typeof rawURL !== "string") return;
  let url;
  try { url = new URL(rawURL); } catch { return; }
  // Merchant Center is a SPA: its product-list route is not a stable URL.
  // The content script verifies the actual product controls before claiming a job.
  if (url?.origin === "https://merchants.google.com") {
    return url;
  }
}

async function checkQueue(reportingTab) {
  connectNativeQueue();
  const pending = await browser.runtime.sendNativeMessage(nativeApp, {action: "peek"});
  if (reportingTab?.canExport && reportingTab.id != null) {
    lastProductTab = {id: reportingTab.id, url: reportingTab.url};
    await browser.storage.local.set({productTab: {
      id: reportingTab.id, url: reportingTab.url
    }}).catch(() => {});
  }
  if (!pending?.pending) return;
  const diagnose = stage => browser.runtime.sendNativeMessage(nativeApp, {
    action: "diagnose", stage
  }).catch(() => {});

  if (!reportingTab && productPorts.size) {
    let woken = 0;
    for (const port of productPorts) {
      try { port.postMessage({checkQueue: true}); woken++; }
      catch { productPorts.delete(port); }
    }
    if (woken) await diagnose(`wakingContentScript:ports=${woken}`);
  }

  const {productPage: previousPage, productTab: storedTab} = await browser.storage.local.get([
    "productPage", "productTab"
  ]).catch(() => ({}));
  const savedTab = lastProductTab ?? storedTab;
  const previousMerchant = productPage(previousPage)?.searchParams.get("a");
  // Safari can retain a port whose page has already navigated. Always inspect
  // tabs as well, so a stale port cannot prevent reinjection indefinitely.
  const tabs = await browser.tabs.query({}).catch(() => []);
  const candidates = tabs.filter(tab => tab.id != null && productPage(tab.url));
  if (savedTab?.id != null && productPage(savedTab.url) &&
      !candidates.length && !tabs.some(tab => tab.id === savedTab.id && tab.url)) {
    // Safari may omit URLs for inactive tabs. Reinject the last verified tab;
    // its content script will recheck the live origin and product controls.
    candidates.push(savedTab);
  }
  if (reportingTab) {
    // A navigation can leave Safari's tab snapshot behind the content script.
    const index = candidates.findIndex(tab => tab.id === reportingTab.id);
    if (index < 0) candidates.push(reportingTab);
    else candidates[index] = reportingTab;
  }
  const merchantOf = tab => productPage(tab.url)?.searchParams.get("a");
  const merchants = new Set(candidates.map(merchantOf).filter(Boolean));
  const merchant = merchants.size === 1 ? merchants.values().next().value :
    merchants.has(previousMerchant) ? previousMerchant : undefined;
  // An account-less URL is usable only when Safari exposes a single GMC tab.
  const matching = merchant ? candidates.filter(tab => merchantOf(tab) === merchant) :
    merchants.size === 0 && candidates.length === 1 ? candidates : [];
  const tab = matching.find(tab => tab.id === reportingTab?.id && reportingTab.canExport) ??
    matching.find(tab => tab.id === savedTab?.id) ?? matching.find(tab => tab.active) ?? matching[0];
  if (!tab) {
    const hasSiteAccess = await browser.permissions.contains({
      origins: ["https://merchants.google.com/*"]
    }).catch(() => undefined);
    await diagnose(candidates.length ? "ambiguousMerchant" :
      hasSiteAccess === false ? "siteAccessMissing" :
      `noProductTab:stored=${storedTab?.id ?? "none"},local=${lastProductTab?.id ?? "none"},tabs=${tabs.length},ports=${productPorts.size}`);
    return;
  }

  if (!reportingTab || tab.id !== reportingTab.id) {
    if (injectingTabs.has(tab.id)) return;
    injectingTabs.add(tab.id);
    try {
      const response = await browser.tabs.sendMessage?.(tab.id, {wakeProductQueue: true}, {frameId: 0}).catch(() => undefined);
      if (response?.received === true) return;
      await browser.scripting.executeScript({
        target: {tabId: tab.id}, files: ["product-export.js"]
      });
    } catch (error) {
      if (savedTab?.id === tab.id && !tabs.some(live => live.id === tab.id && productPage(live.url))) {
        lastProductTab = undefined;
        await browser.storage.local.remove("productTab").catch(() => {});
      }
      console.warn("GMC content script injection failed", tab.id, error?.message);
      await diagnose("scriptInjectionFailed");
    } finally {
      injectingTabs.delete(tab.id);
    }
    return;
  }

  if (!reportingTab.canExport) {
    await diagnose("productControlsMissing");
    return;
  }
  if (isClaiming) return;
  isClaiming = true;
  let request;
  try {
    request = await browser.runtime.sendNativeMessage(nativeApp, {action: "next"});
  } finally {
    isClaiming = false;
  }
  if (request?.active && typeof request.id === "string" && (request.mpn || request.productType)) {
    const address = productPage(tab.url);
    address.search = "";
    if (merchant) address.searchParams.set("a", merchant);
    void browser.storage.local.set({productPage: address.href}).catch(() => {});
    return {job: request};
  }
}
