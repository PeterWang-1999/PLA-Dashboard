const assert = require("node:assert/strict");
const {readFileSync} = require("node:fs");
const {join} = require("node:path");
const test = require("node:test");
const vm = require("node:vm");

const source = file => readFileSync(join(__dirname, "..", "..", "GMCSafariExtension", file), "utf8");

function background({tabs, pending = true}) {
  let listener;
  let activated;
  let connected;
  let hasPending = pending;
  let currentTabs = tabs;
  const storage = {};
  const calls = [];
  const browser = {
    runtime: {
      onMessage: {addListener(value) { listener = value; }},
      onConnect: {addListener(value) { connected = value; }},
      onInstalled: {addListener() {}},
      onStartup: {addListener() {}},
      connectNative() { return {onMessage: {addListener() {}}, onDisconnect: {addListener() {}}}; },
      async sendNativeMessage(_app, request) {
        calls.push(request);
        if (request.action === "peek") return {pending: hasPending};
        if (request.action === "next") return {active: true, id: "job", mpn: "S123"};
        return {active: true};
      }
    },
    tabs: {
      async query() { return currentTabs; },
      onActivated: {addListener(value) { activated = value; }}, onUpdated: {addListener() {}}
    },
    scripting: {async executeScript(options) { calls.push({injected: options.target.tabId}); }},
    storage: {local: {async get() { return storage; }, async set(value) { Object.assign(storage, value); }}},
    permissions: {async contains() { return true; }},
    alarms: {onAlarm: {addListener() {}}, async get() { return {}; }}
  };
  vm.runInNewContext(source("background.js"), {browser, URL, Set});
  return {calls, setPending(value) { hasPending = value; }, setTabs(value) { currentTabs = value; },
    connectPort(port) { connected(port); },
    activate() { activated(); }, send(message, sender) {
    return new Promise(resolve => {
      assert.equal(listener(message, sender, resolve), true);
    });
  }};
}

test("an alternate GMC product route claims a job from its existing tab", async () => {
  const url = "https://merchants.google.com/mc/products/all?a=14017771";
  const extension = background({tabs: [{id: 3, url, active: true}]});
  const result = await extension.send(
    {checkQueue: true, canExport: true, pageURL: url},
    {frameId: 0, url, tab: {id: 3, url}}
  );
  assert.equal(result.job.mpn, "S123");
  assert.equal(extension.calls.some(call => call.action === "next"), true);
});

test("a GMC tab without product controls cannot claim a job", async () => {
  const url = "https://merchants.google.com/mc/overview?a=14017771";
  const extension = background({tabs: [{id: 3, url, active: true}]});
  await extension.send(
    {checkQueue: true, canExport: false, pageURL: url},
    {frameId: 0, url, tab: {id: 3, url}}
  );
  assert.equal(extension.calls.some(call => call.action === "next"), false);
  assert.equal(extension.calls.some(call => call.stage === "productControlsMissing"), true);
});

test("a single account-less GMC tab can claim a job after its controls appear", async () => {
  const url = "https://merchants.google.com/mc/products/all";
  const extension = background({tabs: [{id: 3, url, active: true}]});
  const result = await extension.send(
    {checkQueue: true, canExport: true, pageURL: url},
    {frameId: 0, url, tab: {id: 3, url}}
  );
  assert.equal(result.job.mpn, "S123");
});

test("the verified tab is reused when Safari hides inactive tab URLs", async () => {
  const url = "https://merchants.google.com/mc/items?a=14017771";
  const extension = background({tabs: [{id: 3, url}], pending: false});
  await extension.send(
    {checkQueue: true, canExport: true, pageURL: url},
    {frameId: 0, url, tab: {id: 3, url}}
  );
  extension.setPending(true);
  extension.setTabs([]);
  extension.activate();
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(extension.calls.some(call => call.injected === 3), true);
  const result = await extension.send(
    {checkQueue: true, canExport: true, pageURL: url},
    {frameId: 0, url, tab: {id: 3, url}}
  );
  assert.equal(result.job.mpn, "S123");
});

test("a live merchant tab takes precedence over a closed cached tab", async () => {
  const url = "https://merchants.google.com/mc/items?a=14017771";
  const extension = background({tabs: [{id: 3, url}], pending: false});
  await extension.send({checkQueue: true, canExport: true, pageURL: url},
    {frameId: 0, url, tab: {id: 3, url}});
  extension.setTabs([{id: 8, url, active: true}]);
  extension.setPending(true);
  extension.activate();
  await new Promise(resolve => setImmediate(resolve));
  assert.deepEqual(extension.calls.filter(call => call.injected).map(call => call.injected), [8]);
});

test("a persistent page port wakes a tab when Safari exposes no tab IDs", async () => {
  const url = "https://merchants.google.com/mc/items?a=14017771";
  const extension = background({tabs: [], pending: false});
  let onWake;
  extension.connectPort({
    name: "gmc-product-list",
    onDisconnect: {addListener() {}},
    postMessage() { onWake?.(); }
  });
  extension.setPending(true);
  onWake = () => void extension.send(
    {checkQueue: true, canExport: true, pageURL: url},
    {frameId: 0, url, tab: {url}}
  );
  extension.activate();
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(extension.calls.some(call => call.action === "next"), true);
});

test("a stale page port does not block reinjection into the existing tab", async () => {
  const url = "https://merchants.google.com/mc/items?a=14017771";
  const extension = background({tabs: [{id: 3, url, active: true}]});
  extension.connectPort({
    name: "gmc-product-list",
    onDisconnect: {addListener() {}},
    postMessage() {}
  });
  extension.activate();
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(extension.calls.some(call => call.injected === 3), true);
});

test("the content script reports a changed GMC route without user input", async () => {
  const sent = [];
  const browser = {runtime: {async sendMessage(message) { sent.push(message); return {}; },
    connect() { throw new Error("not available in fixture"); }}};
  const location = new URL("https://merchants.google.com/mc/products/all?a=14017771");
  const document = {querySelectorAll() { return []; }};
  vm.runInNewContext(source("product-export.js"), {
    browser, document, location,
    setInterval() { return 1; }, clearInterval() {}
  });
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(sent.length, 1);
  assert.equal(sent[0].checkQueue, true);
  assert.equal(sent[0].pageURL, location.href);
  assert.equal(sent[0].canExport, false);
});

test("a wake received while the page is busy is retried after cleanup", async () => {
  const sent = [];
  let releaseFirst;
  let wake;
  const browser = {runtime: {
    sendMessage(message) {
      sent.push(message);
      return sent.length === 1
        ? new Promise(resolve => { releaseFirst = resolve; })
        : Promise.resolve({});
    },
    connect() { return {
      onMessage: {addListener(listener) { wake = listener; }},
      onDisconnect: {addListener() {}}
    }; }
  }};
  const location = new URL("https://merchants.google.com/mc/items?a=14017771");
  const element = textContent => ({
    textContent,
    getClientRects() { return [1]; },
    getAttribute() { return null; },
    matches() { return false; },
    closest() { return this; }
  });
  const document = {
    querySelectorAll(selector) {
      if (selector === "th, [role=columnheader]") return [element("商品 ID")];
      if (selector.includes("button, [role=button]")) return [element("显示过滤选项")];
      return [];
    },
    getElementById() { return null; }
  };
  vm.runInNewContext(source("product-export.js"), {
    browser, document, location,
    getComputedStyle() { return {visibility: "visible"}; },
    setInterval() { return 1; }, clearInterval() {}
  });
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(sent.length, 1);
  wake();
  releaseFirst({});
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(sent.length, 2);
});

test("the GMC page reconnects its port when Safari drops it", async () => {
  let connections = 0;
  let disconnected;
  const browser = {runtime: {
    async sendMessage() { return {}; },
    connect() {
      connections++;
      return {
        onMessage: {addListener() {}},
        onDisconnect: {addListener(listener) { disconnected = listener; }}
      };
    }
  }};
  vm.runInNewContext(source("product-export.js"), {
    browser,
    document: {querySelectorAll() { return []; }},
    location: new URL("https://merchants.google.com/mc/items?a=14017771"),
    setInterval() { return 1; }, clearInterval() {}
  });
  assert.equal(connections, 1);
  disconnected();
  assert.equal(connections, 2);
});

test("a visible product list and filter control are reported as exportable", async () => {
  const sent = [];
  const browser = {runtime: {async sendMessage(message) { sent.push(message); return {}; },
    connect() { throw new Error("not available in fixture"); }}};
  const location = new URL("https://merchants.google.com/mc/products/all?a=14017771");
  const element = textContent => ({
    textContent,
    getClientRects() { return [1]; },
    getAttribute() { return null; },
    matches() { return false; },
    closest() { return this; }
  });
  const filter = element("显示过滤选项");
  const header = element("商品 ID");
  const document = {
    querySelectorAll(selector) {
      if (selector === "th, [role=columnheader]") return [header];
      if (selector.includes("button, [role=button]")) return [filter];
      return [];
    },
    getElementById() { return null; }
  };
  vm.runInNewContext(source("product-export.js"), {
    browser, document, location,
    getComputedStyle() { return {visibility: "visible"}; },
    setInterval() { return 1; }, clearInterval() {}
  });
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(sent[0].canExport, true);
});
