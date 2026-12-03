const assert = require("node:assert/strict");
const {createHash, webcrypto} = require("node:crypto");
const fs = require("node:fs");
const path = require("node:path");
const test = require("node:test");
const vm = require("node:vm");

const bridge = fs.readFileSync(path.join(__dirname, "../../GMCSafariExtension/playground-bridge.js"), "utf8");
const playground = "https://developers.google.com/oauthplayground/";
const sample = "test-access-token-stays-local";

function environment({pending = true, tabs = [{id: 3, active: true, url: playground}]} = {}) {
  const messages = [];
  const injections = [];
  const context = vm.createContext({
    URL,
    crypto: webcrypto,
    TextEncoder,
    location: new URL(playground),
    document: {getElementById: id => {
      if (id === "access_token_field") return {value: sample};
      if (id === "countDownValue") return {textContent: "90"};
      throw new Error("Attempted to read an unrelated field");
    }},
    browser: {
      runtime: {
        sendNativeMessage: async (_application, message) => {
          messages.push(message);
          if (message.action === "playgroundRequest") return pending ? {id: "test-id"} : {};
          return {active: true};
        }
      },
      tabs: {query: async query => query.active ? tabs.filter(tab => tab.active) : tabs},
      scripting: {
        executeScript: async ({target, func, args}) => {
          injections.push(target.tabId);
          context.location = new URL(tabs.find(t => t.id === target.tabId).url);
          return [{result: await func(...args)}];
        }
      }
    }
  });
  vm.runInContext(bridge, context);
  return {context, messages, injections};
}

test("the bridge only reads a token for a pending app request", async () => {
  const waiting = environment({pending: false});
  assert.equal(await waiting.context.transferPlaygroundToken(), "no-request");
  assert.deepEqual(waiting.injections, []);

  const running = environment();
  assert.equal(await running.context.transferPlaygroundToken(), "sent");
  assert.deepEqual(running.injections, [3]);
  assert.equal(running.messages[1].id, "test-id");
  assert.equal(running.messages[1].accessToken, sample);
});

test("an expired app token triggers one Playground refresh and rejects the old token", async () => {
  const {context} = environment();
  let token = sample;
  let clicks = 0;
  context.document.getElementById = id => {
    if (id === "access_token_field") return {value: token};
    if (id === "countDownValue") return {textContent: "90"};
    assert.equal(id, "refreshAccessToken");
    return {classList: {contains: () => false}, click: () => { clicks++; }};
  };
  const fingerprint = createHash("sha256").update(sample).digest("hex");
  assert.equal((await context.readPlaygroundAccessToken(fingerprint, "renewal-id")).status, "refreshing");
  assert.equal((await context.readPlaygroundAccessToken(fingerprint, "renewal-id")).status, "refreshing");
  assert.equal(clicks, 1);
  token = "fresh-access-token-for-local-test";
  const result = await context.readPlaygroundAccessToken(fingerprint, "renewal-id");
  assert.equal(result.status, "ready");
  assert.equal(result.token, token);
});

test("origin, route, OAuth scope, token lifetime and ambiguous Safari tabs are checked", async () => {
  for (const [url, result] of [
    ["https://developers.google.com/oauthplayground-other/", "no-tab"],
    ["https://example.com/oauthplayground/", "no-tab"],
    [playground + "?scope=openid", "wrong-scope"],
  ]) {
    const session = environment({tabs: [{id: 3, active: true, url}]});
    assert.equal(await session.context.transferPlaygroundToken(), result);
    assert.equal(session.messages.some(message => message.action === "playgroundToken"), false);
    assert.equal(session.messages[1]?.status, result);
  }

  const expired = environment();
  expired.context.document.getElementById = id => id === "access_token_field" ? {value: sample} : {textContent: "4"};
  assert.equal(await expired.context.transferPlaygroundToken(), "no-token");
  assert.equal(expired.messages.some(message => message.action === "playgroundToken"), false);
  assert.equal(expired.messages[1]?.status, "no-token");

  const ambiguous = environment({tabs: [{id: 2, url: playground}, {id: 3, url: playground}]});
  assert.equal(await ambiguous.context.transferPlaygroundToken(), "multiple-tabs");
  assert.deepEqual(ambiguous.injections, []);
});

test("a hidden Playground page responds to a pending app request without a native wake-up", async () => {
  const messages = [];
  const context = vm.createContext({
    location: new URL(playground),
    window: {addEventListener() {}},
    document: {visibilityState: "hidden", addEventListener() {}},
    isPlaygroundURL: () => true,
    readPlaygroundAccessToken: () => ({status: "ready", token: sample}),
    browser: {runtime: {sendMessage: async message => {
      messages.push(message);
      return message.action === "playgroundRequest" ? {id: "test-id"} : {active: true};
    }}},
    setInterval() {},
  });
  context.window.top = context.window;
  const script = fs.readFileSync(path.join(__dirname, "../../GMCSafariExtension/playground-page.js"), "utf8");
  vm.runInContext(script, context);
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(messages.length, 2);
  assert.equal(messages[0].action, "playgroundRequest");
  assert.equal(messages[1].action, "playgroundToken");
  assert.equal(messages[1].id, "test-id");
  assert.equal(messages[1].accessToken, sample);
});
