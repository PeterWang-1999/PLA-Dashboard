"use strict";

const transferButton = document.getElementById("transfer-playground-token");
const feedback = document.getElementById("token-transfer-feedback");
transferButton.addEventListener("click", async () => {
  transferButton.disabled = true;
  const status = await transferPlaygroundToken({activeOnly: true});
  const messages = {
    sent: "已填入。可以返回 PLA Dashboard。",
    "no-request": "请先在 PLA Dashboard 点击「从 Safari 获取令牌」。",
    "no-tab": "请切换到 Safari 的 Google OAuth Playground 页面，并允许扩展访问该网站。",
    "wrong-page": "请在 Google OAuth Playground 页面操作。",
    "no-token": "请在 Playground 第 2 步获取或刷新 Access token。",
    "wrong-scope": "请在 Playground 授权 Merchant Center 的 content 范围。",
    refreshing: "正在刷新 Access token。收到新令牌后会自动填入。",
    busy: "正在传递，请稍后。",
    unavailable: "无法读取页面。请确认 Safari 已允许扩展访问该网站。"
  };
  feedback.textContent = messages[status] ?? messages.unavailable;
  transferButton.disabled = false;
});
