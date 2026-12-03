"use strict";

(() => {
  // Keep injection idempotent without relying on manifest APIs in a content script.
  const version = 13;
  const installed = globalThis.plaGMCProductExportInstalled;
  if (installed?.version === version) {
    void installed.checkQueue();
    return;
  }
  if (installed?.timer) clearInterval(installed.timer);
  installed?.queuePort?.disconnect();
  let exportFilter;
  let lastDownloadNotice;

  function verifyProductList(filter, triggerDownload, isActive) {
    if (location.origin !== "https://merchants.google.com") {
      return { error: "请打开已登录的 GMC 商品列表。" };
    }

    const visible = element => element.getClientRects().length > 0;
    const normalizedText = element => element.textContent.replace(/\s+/g, " ").trim();
    const idHeading = filter.productType
      ? /^(?:商品类型|產品類型|product type)$/i
      : /^(?:商品\s*ID|产品\s*ID|product\s*id|item\s*id)$/i;
    const tableHeaders = Array.from(document.querySelectorAll(
      "th, [role=columnheader]"
    )).filter(element => visible(element) && idHeading.test(normalizedText(element)));
    if (tableHeaders.length !== 1) {
      return { error: filter.productType ? "请在 GMC 商品列表中显示「商品类型」列。" : "请在 GMC 商品列表中显示「商品 ID」列。" };
    }

    const header = tableHeaders[0];
    const table = header.closest("table, [role=table], [role=grid]");
    if (!table) return { error: "未识别到商品列表。" };

    const headerSelector = "th, [role=columnheader]";
    const headerRow = header.closest("tr, [role=row]") ?? header.parentElement;
    const siblingIndex = Array.from(headerRow.querySelectorAll(
      headerSelector + ", td, [role=cell], [role=gridcell]"
    )).indexOf(header);
    const ariaColumn = Number(header.getAttribute("aria-colindex"));
    const idColumn = header.cellIndex ?? siblingIndex;
    if (ariaColumn < 1 && idColumn < 0) {
      return { error: "未识别到商品 ID 的列位置。" };
    }

    const normalizedType = value => value.replace(/\s*>\s*/g, " > ").trim().toLowerCase();
    const productType = filter.productType && normalizedType(filter.productType);
    const idPrefix = filter.mpn && new RegExp("^" + filter.mpn.replace(/^S/i, "") + "(?:_|$)", "i");
    const dataRows = Array.from(table.querySelectorAll("tr, [role=row]"))
      .filter(row => visible(row) && row !== headerRow &&
        row.closest("table, [role=table], [role=grid]") === table &&
        !row.querySelector("th:not([scope=row]), [role=columnheader]") &&
        row.querySelectorAll("td, [role=cell], [role=gridcell], th, [role=rowheader]").length > idColumn);
    const ids = dataRows.map(row => {
      const cells = Array.from(row.querySelectorAll("td, [role=cell], [role=gridcell], th, [role=rowheader]"));
      const indexedCell = ariaColumn > 0
        ? cells.find(cell => Number(cell.getAttribute("aria-colindex")) === ariaColumn)
        : undefined;
      const idCell = indexedCell ?? cells[idColumn];
      return idCell ? normalizedText(idCell) : "";
    });
    const matchesRow = value => productType
      ? normalizedType(value) === productType || normalizedType(value).startsWith(productType + " > ")
      : idPrefix.test(value.replace(/\s/g, ""));
    if (!ids.length) return {empty: true};
    if (!ids.every(matchesRow)) {
      return { error: "商品列表尚未显示与本次筛选一致的结果。" };
    }

    const exactFilter = filterChipPattern(filter);
    const beforeTable = element =>
      !element.contains(table) &&
      Boolean(element.compareDocumentPosition(table) & Node.DOCUMENT_POSITION_FOLLOWING);
    const filterMatches = element =>
      [element.getAttribute("aria-label"), normalizedText(element)]
        .some(label => label && exactFilter.test(label.trim()));

    let productScope = table.parentElement;
    while (productScope && !Array.from(productScope.querySelectorAll(
      "span, div, button, [role=button], [aria-label]"
    )).some(element => beforeTable(element) && visible(element) && filterMatches(element))) {
      if (productScope === document.body) {
        productScope = null;
        break;
      }
      productScope = productScope.parentElement;
    }
    if (!productScope) {
      return { error: "未找到与本次导出匹配的商品筛选。" };
    }

    const downloadLabel = /^(?:(?:下载|下載|匯出|导出|download|export)(?:\s*(?:商品|产品|列表|商品列表|全部商品|商品数据|products?|product list|all products|table))?|file_download|download_file)$/i;
    const controlLabel = element => [
      element.getAttribute("aria-label"), element.getAttribute("title"),
      element.getAttribute("mattooltip"), element.getAttribute("data-tooltip"),
      normalizedText(element)
    ].some(label => label && downloadLabel.test(label.trim()));
    const downloadControls = Array.from(document.querySelectorAll("button, [role=button]"))
      .filter(button => visible(button) && beforeTable(button) && controlLabel(button));
    let downloadButton;
    for (let scope = productScope; scope && scope !== document.body; scope = scope.parentElement) {
      const controls = downloadControls.filter(button => scope.contains(button));
      if (controls.length > 1) {
        return { visibleCount: ids.length, downloadUnavailable: "找到多个下载按钮。" };
      }
      if (controls.length === 1) {
        downloadButton = controls[0];
        break;
      }
    }
    if (!downloadButton || downloadButton.matches(":disabled, [aria-disabled=true]")) {
      return { visibleCount: ids.length, downloadUnavailable: "未识别到可用的商品列表下载按钮。" };
    }
    if (!triggerDownload) return { visibleCount: ids.length };

    const readyText = /^(?:可以下载了|可以下載了|ready (?:to|for) download|your file is ready)[。.!]?$/i;
    const preparingText = /^(?:正在准备文件|正在準備檔案|preparing (?:your |the )?file)(?:\s*(?:…|\.{3}))?$/i;
    const actionText = /^(?:下载|下載|download)$/i;
    const noticeSelector = "[role=status], [role=alert], [aria-live], span, div";
    const actionSelector = "button, a[href], [role=button], [role=link]";

    function noticeMessages(pattern) {
      return Array.from(document.querySelectorAll(noticeSelector))
        .filter(element => visible(element) && pattern.test(normalizedText(element)));
    }

    function readyDownload() {
      const actions = new Set();
      for (const message of noticeMessages(readyText)) {
        for (let container = message.parentElement;
             container && container !== document.body && !container.contains(table);
             container = container.parentElement) {
          const candidates = Array.from(container.querySelectorAll(actionSelector))
            .filter(action => visible(action) && !action.matches(":disabled, [aria-disabled=true]") &&
              [normalizedText(action), action.getAttribute("aria-label")]
                .some(label => label && actionText.test(label.trim())));
          if (candidates.length) {
            candidates.forEach(action => actions.add(action));
            break;
          }
        }
      }
      return actions.size === 1 ? actions.values().next().value : undefined;
    }

    if (noticeMessages(readyText).length || noticeMessages(preparingText).length) {
      return { error: "页面已有导出任务。请先下载或关闭底部通知，再发起新的导出。" };
    }

    const initialURL = location.href;
    downloadButton.click();

    return new Promise(resolve => {
      const deadline = Date.now() + 180_000;
      const timer = setInterval(async () => {
        function finish(result) {
          clearInterval(timer);
          resolve(result);
        }

        if (!sameProductPage(location.href, initialURL)) {
          finish({ error: "商品页面已切换，已停止等待下载。" });
          return;
        }

        const action = readyDownload();
        if (action) {
          clearInterval(timer);
          if (!await isActive()) {
            finish({error: "GMC 同步已取消。"});
            return;
          }
          const current = verifyProductList(filter, false);
          if (current.error) {
            finish({ error: "商品筛选已变化，未点击下载。" });
            return;
          }
          try {
            const currentAction = readyDownload();
            if (currentAction !== action) {
              finish({error: "GMC 的下载通知已变化。"});
              return;
            }
            currentAction.click();
            lastDownloadNotice = action;
            finish({ downloadClicked: true });
          } catch {
            finish({ error: "无法点击底部下载按钮。请在 GMC 通知中手动点击「下载」。" });
          }
          return;
        }

        // GMC may hide the preparing notice before showing the ready action.
        if (Date.now() >= deadline) {
          finish({ error: "未在 3 分钟内检测到底部下载按钮。请检查 Safari 下载列表和 GMC 网页提示。" });
        }
      }, 400);
    });
  }

  const interactiveSelector = "button, [role=button], [role=option], [role=menuitem], [role=combobox], input";
  const controlSelector = interactiveSelector + ", span, [aria-label], [aria-labelledby], [title], [mattooltip], [data-tooltip]";
  const visible = element => element.getClientRects().length > 0 &&
    getComputedStyle(element).visibility !== "hidden";
  const textOf = element => element.textContent.replace(/\s+/g, " ").trim();

  function controlLabels(element) {
    const references = (element.getAttribute("aria-labelledby") ?? "").split(/\s+/);
    const label = references.map(id => document.getElementById(id)?.textContent ?? "").join(" ");
    return [element.getAttribute("aria-label"), label, element.getAttribute("placeholder"),
      element.getAttribute("title"), element.getAttribute("mattooltip"),
      element.getAttribute("data-tooltip"), textOf(element)];
  }

  function matchingControls(pattern, scope, includeDisabled = false) {
    const matches = [...scope.querySelectorAll(controlSelector)]
      .filter(element => visible(element) && (includeDisabled || !element.matches(":disabled, [aria-disabled=true]")) &&
        controlLabels(element).some(label => label && pattern.test(label.replace(/\s+/g, " ").trim())));
    return [...new Set(matches.map(element => element.closest(interactiveSelector) ?? element))];
  }

  function matchingControl(pattern, scope = document, includeDisabled = false) {
    const controls = matchingControls(pattern, scope, includeDisabled);
    return controls.length === 1 ? controls[0] : undefined;
  }

  async function waitFor(find, message, seconds = 15) {
    const deadline = Date.now() + seconds * 1000;
    do {
      const value = find();
      if (value) return value;
      await new Promise(resolve => setTimeout(resolve, 250));
    } while (Date.now() < deadline);
    throw new Error(message);
  }

  function sameProductPage(left, right) {
    const current = new URL(left);
    const expected = new URL(right);
    return current.origin === expected.origin && current.pathname === expected.pathname &&
      current.searchParams.get("a") === expected.searchParams.get("a");
  }

  function filterChipPattern(filter) {
    if (filter.productType) {
      const prefix = filter.productType.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
      return new RegExp(
        '^(?:商品类型|產品類型|Product Type)\\s*(?:开头为|開頭為|starts? with|begins? with)\\s*["“”‘’\\x27]?\\s*' +
        prefix + '\\s*["“”‘’\\x27]?\\s*(?:[×✕✖]|close|cancel)?$', "i"
      );
    }
    return matchesMPNChip(filter.mpn);
  }

  function matchesMPNChip(mpn) {
    return new RegExp('^MPN\\s*(?:等于|等於|equals?|is equal to|=)\\s*["“”‘’\\x27]?\\s*' +
      mpn + '\\s*["“”‘’\\x27]?\\s*(?:[×✕✖]|close|cancel)?$', "i");
  }

  const addFilterPattern = /^(?:添加过滤条件|添加筛选条件|add (?:a )?filter)$/i;
  const showFilterPattern = /^(?:(?:显示|隐藏)(?:过滤|筛选)选项|(?:show|hide) filter options|filter products)(?:[，,。].*)?$/i;
  const filterBar = () => [...document.querySelectorAll("[aria-label], [aria-labelledby]")]
    .find(element => visible(element) && controlLabels(element)
      .some(label => label && /(?:商品列表.*过滤条件栏|product list.*filter bar)/i.test(label)));
  const filterInput = () => {
    const controls = matchingControls(addFilterPattern, filterBar() ?? document);
    return controls.find(control => control.matches("input") && !control.readOnly) ??
      controls.find(control => control.matches("[role=combobox]")) ?? controls[0];
  };
  const openFilter = () => filterInput() ?? matchingControls(showFilterPattern, document)[0];
  const hasProductList = () => {
    const header = /^(?:商品\s*ID|产品\s*ID|product\s*id|item\s*id|商品类型|產品類型|product type)$/i;
    return Boolean(openFilter()) && [...document.querySelectorAll("th, [role=columnheader]")]
      .some(element => visible(element) && header.test(textOf(element)));
  };

  async function applyFilter(id, filter) {
    if (filterElements(filterChipPattern(filter)).length) {
      throw new Error("当前页面已应用相同筛选。请先清除用户设置的筛选。");
    }
    if (filterElements(/^(?:MPN|商品类型|產品類型|Product Type)\s*(?:等于|开头为|starts? with|equals?)\s*.+/i).length) {
      throw new Error("当前 GMC 商品页包含其他商品筛选。请清除筛选后重试。");
    }
    const optionPattern = filter.productType ? /^(?:商品类型|產品類型|Product Type)$/i : /^MPN$/i;
    const findOption = () => {
      const input = filterInput();
      const controlled = [input, input?.closest("[role=combobox]")].filter(Boolean)
        .flatMap(element => (element.getAttribute("aria-controls") ?? "").split(/\s+/))
        .map(id => document.getElementById(id)).filter(Boolean);
      const menus = new Set([
        ...controlled,
        ...(input?.closest("[role=combobox]") ?? input?.parentElement)?.querySelectorAll(
          "table, [role=table], [role=grid], [role=listbox], [role=menu]"
        ) ?? [],
        ...document.querySelectorAll("[role=listbox], [role=menu], .cdk-overlay-pane table, .cdk-overlay-pane [role=grid]")
      ]);
      for (const menu of menus) {
        if (!visible(menu)) continue;
        const matches = [...menu.querySelectorAll("tr, [role=row], [role=option], [role=menuitem], button")]
          .filter(item => visible(item) && !item.matches(":disabled, [aria-disabled=true]") &&
            (controlLabels(item).some(label => label && optionPattern.test(label.trim())) ||
              [...item.querySelectorAll("td, [role=cell]")].some(cell => visible(cell) && optionPattern.test(textOf(cell)))));
        const option = matches.find(item => !matches.some(other => other !== item && item.contains(other)));
        if (option) return option;
      }
      const options = [...document.querySelectorAll("[role=option], [role=menuitem], td, [role=cell]")]
        .filter(item => visible(item) && !item.matches(":disabled, [aria-disabled=true]") &&
          optionPattern.test(textOf(item)) && !item.closest("table, [role=grid]")?.querySelector("th, [role=columnheader]"));
      return options.length === 1 ? options[0].closest("tr, [role=row]") ?? options[0] : undefined;
    };
    async function openFilterInput(input) {
      input.focus();
      // Some filter controls open asynchronously on focus and close on a second click.
      const opened = await waitFor(() => findOption() || input.getAttribute("aria-expanded") === "true",
        "筛选菜单尚未打开。", 0.5).catch(() => false);
      if (!opened) input.click();
    }
    let option = findOption();
    if (!option) {
      const control = await waitFor(openFilter, "找不到 GMC 商品列表的筛选入口。");
      const input = filterInput();
      if (input) await openFilterInput(input);
      else control.click();
      if (!input) {
        const revealed = await waitFor(filterInput, "未找到 GMC 的「添加过滤条件」输入框。");
        await openFilterInput(revealed);
      }
      const name = filter.productType ? "商品类型" : "MPN";
      option = await waitFor(findOption, `GMC 筛选菜单中未找到「${name}」。`);
    }
    option.click();

    const applyPattern = /^(?:应用|套用|apply)$/i;
    const equalsPattern = /^(?:等于|等於|equals?|is equal to|=)$/i;
    const prefixPattern = /^(?:开头为|開頭為|starts? with|begins? with)$/i;
    const form = await waitFor(() => {
      const apply = matchingControl(applyPattern, document, true);
      for (let scope = apply?.parentElement; scope && scope !== document.body; scope = scope.parentElement) {
        const fields = Array.from(scope.querySelectorAll("input:not([type=hidden])"))
          .filter(field => visible(field) && !field.disabled && !field.readOnly &&
            ["text", "search", "number"].includes(field.type));
        const operator = matchingControl(equalsPattern, scope) ??
          (filter.productType ? matchingControl(prefixPattern, scope) : undefined);
        if (fields.length === 1 && operator) return {scope, field: fields[0], operator};
      }
    }, "未找到本次导出的筛选输入框。");
    if (filter.productType && ![textOf(form.operator), form.operator.getAttribute("aria-label")]
        .some(label => label && prefixPattern.test(label))) {
      form.operator.click();
      const prefix = await waitFor(() => matchingControl(prefixPattern), "商品类型筛选未提供「开头为」。");
      prefix.click();
      form.field = await waitFor(() => {
        const fields = Array.from(form.scope.querySelectorAll("input:not([type=hidden])"))
          .filter(field => visible(field) && !field.disabled && !field.readOnly);
        return fields.length === 1 ? fields[0] : undefined;
      }, "未找到商品类型前缀输入框。");
    }
    form.field.focus();
    const setValue = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value").set;
    setValue.call(form.field, filter.mpn ?? filter.productType);
    form.field.dispatchEvent(new Event("input", {bubbles: true}));
    form.field.dispatchEvent(new Event("change", {bubbles: true}));
    const enabledApply = await waitFor(() => matchingControl(applyPattern, form.scope), "GMC 筛选无法应用。");
    exportFilter = {id, filter, merchant: new URL(location.href).searchParams.get("a")};
    await browser.storage.local.set({activeExportFilter: exportFilter});
    enabledApply.click();
  }

  function filterElements(pattern) {
    return Array.from(document.querySelectorAll("span, div, button, [role=button], [aria-label]"))
      .filter(element => visible(element) &&
        [element.getAttribute("aria-label"), textOf(element)].some(value => value && pattern.test(value)));
  }

  async function dismissPreviousExportNotice() {
    const messagePattern = /^(?:可以下载了|可以下載了|ready (?:to|for) download|your file is ready|正在准备文件|正在準備檔案|preparing (?:your |the )?file)[。.!]?$/i;
    const closePattern = /^(?:关闭(?:通知)?|關閉(?:通知)?|close|dismiss|[×✕✖])$/i;
    const messages = () => [...document.querySelectorAll("[role=status], [role=alert], [aria-live], mat-snack-bar-container, span, div")]
      .filter(element => visible(element) && messagePattern.test(textOf(element)));
    const oldMessages = messages();
    if (!oldMessages.length) return;
    const closeButtons = new Set();
    for (const message of oldMessages) {
      let close;
      let container = message;
      for (let depth = 0; depth < 5 && container && container !== document.body; depth++, container = container.parentElement) {
        close = matchingControl(closePattern, container);
        if (close) break;
      }
      if (!close) throw new Error("GMC 已有导出通知，但无法自动关闭。请检查页面提示。");
      closeButtons.add(close);
    }
    closeButtons.forEach(button => button.click());
    await waitFor(() => messages().length === 0, "GMC 未能关闭之前的导出通知。", 5);
  }

  async function clearExportFilter(id) {
    if (!exportFilter) {
      const stored = await browser.storage.local.get("activeExportFilter").catch(() => ({}));
      if (stored.activeExportFilter?.id === id &&
          stored.activeExportFilter.merchant === new URL(location.href).searchParams.get("a")) {
        exportFilter = stored.activeExportFilter;
      }
    }
    if (exportFilter?.id !== id) return false;
    if (lastDownloadNotice?.isConnected && visible(lastDownloadNotice)) {
      const notice = lastDownloadNotice.closest("[role=status], [role=alert], [aria-live], mat-snack-bar-container");
      const close = notice && matchingControl(/^(?:关闭|關閉|close|dismiss|[×✕✖])$/i, notice);
      close?.click();
    }
    lastDownloadNotice = undefined;
    const pattern = filterChipPattern(exportFilter.filter);
    const matches = filterElements(pattern);
    if (matches.length) {
      const removeLabel = /^(?:移除|删除|清除|关闭|close|cancel|remove|clear|delete)(?:\s*.*筛选.*|\s+(?:filter|MPN)\b.*)?$|^[×✕✖]$/i;
      const removeButtons = new Set();
      for (const match of matches) {
        for (let chip = match; chip && matches.includes(chip); chip = chip.parentElement) {
          for (const button of chip.querySelectorAll("button, [role=button]")) {
            if (visible(button) && [button.getAttribute("aria-label"), button.title, textOf(button)]
              .some(label => label && removeLabel.test(label.trim()))) {
              removeButtons.add(button);
            }
          }
        }
      }
      for (const button of document.querySelectorAll("button[aria-label], [role=button][aria-label]")) {
        const label = button.getAttribute("aria-label").trim();
        const target = label.replace(/^(?:删除|移除|清除|remove|delete)\s*/i, "");
        if (target !== label && pattern.test(target) && visible(button)) {
          removeButtons.add(button);
        }
      }
      const remove = [...removeButtons].find(button => button.getClientRects().length > 0);
      if (!remove) throw new Error("无法移除同步添加的商品筛选。");
      remove.click();
      await waitFor(() => !filterElements(pattern).length, "GMC 未清除同步添加的商品筛选。", 5);
    }
    exportFilter = undefined;
    await browser.storage.local.remove("activeExportFilter");
    return true;
  }

  async function exportProducts(id, filter) {
    const isActive = async () => {
      try {
        return (await browser.runtime.sendMessage({checkJob: id, pageURL: location.href})).active === true;
      } catch {
        return false;
      }
    };
    const stored = await browser.storage.local.get("activeExportFilter").catch(() => ({}));
    const previous = exportFilter ?? stored.activeExportFilter;
    if (previous) await clearExportFilter(previous.id);
    if (!await isActive()) return {error: "GMC 同步已取消。"};
    await dismissPreviousExportNotice();
    await applyFilter(id, filter);
    const appliedFilter = filterChipPattern(filter);
    const filterName = filter.productType ? "商品类型" : "MPN";
    await waitFor(() => filterElements(appliedFilter).length,
      `GMC 未确认已应用「${filterName}」筛选，已停止导出。`, 15);

    let verification;
    let emptySince;
    const checked = await waitFor(() => {
      const result = verifyProductList(filter, false);
      verification = result.error ?? result.downloadUnavailable;
      if (!result.empty && !result.error && !result.downloadUnavailable) return result;
      if (!filterElements(appliedFilter).length) return undefined;
      const emptyMessage = Array.from(document.querySelectorAll("[role=status], td, span, div")).some(element =>
        visible(element) && /^(?:找不到商品|未找到商品|没有找到商品|没有匹配的商品|没有符合条件的商品|未找到符合条件的商品|no products found|no matching products|no products match your filters)[。.!]?$/i.test(textOf(element)));
      if (result.empty || emptyMessage) {
        emptySince ??= Date.now();
        if (Date.now() - emptySince >= (emptyMessage ? 4_000 : 20_000)) return {missing: true};
      } else {
        emptySince = undefined;
      }
      return undefined;
    }, "等待 GMC 筛选结果超时。", 90).catch(error => {
      throw new Error(verification ?? error.message);
    });
    if (checked.missing) return checked;
    if (!await isActive()) return {error: "GMC 同步已取消。"};
    const result = await verifyProductList(filter, true, isActive);
    return result.downloadClicked ? {ready: true} : {error: result.error ?? result.downloadUnavailable};
  }

  let isWorking = false;
  let queuePort;
  let wakeRequested = false;
  function wakeQueue() {
    wakeRequested = true;
    if (!isWorking) void checkQueue();
  }
  function connectQueue() {
    if (queuePort || location.origin !== "https://merchants.google.com") return;
    try {
      queuePort = browser.runtime.connect({name: "gmc-product-list"});
      queuePort.onMessage.addListener(wakeQueue);
      queuePort.onDisconnect.addListener(() => {
        queuePort = undefined;
        connectQueue();
      });
    } catch {
      queuePort = undefined;
    }
  }
  async function checkQueue() {
    if (isWorking || location.origin !== "https://merchants.google.com") return;
    connectQueue();

    isWorking = true;
    wakeRequested = false;
    try {
      const reply = await browser.runtime.sendMessage({
        checkQueue: true, canExport: hasProductList(), pageURL: location.href
      });
      const job = reply?.job;
      if (!job) return;
      const send = (fields = {}) => browser.runtime.sendMessage({checkJob: job.id, pageURL: location.href, ...fields});
      try {
        const result = await exportProducts(job.id, job);
        const status = result.ready ? "ready" : result.missing ? "missing" : "failed";
        await send({status, error: result.error});
        if (result.ready) {
          const deadline = Date.now() + 70_000;
          while (Date.now() < deadline && (await send())?.active) {
            await new Promise(resolve => setTimeout(resolve, 1500));
          }
        }
      } catch (error) {
        await send({status: "failed", error: String(error.message ?? error)}).catch(() => {});
      } finally {
        await clearExportFilter(job.id);
      }
    } catch {
      // A later poll can recover when Safari restarts the background script.
    } finally {
      isWorking = false;
      if (wakeRequested) void checkQueue();
    }
  }

  globalThis.plaGMCProductExportInstalled = {
    version, exportProducts, clearExportFilter, checkQueue,
    get queuePort() { return queuePort; }, timer: setInterval(checkQueue, 2_000)
  };
  browser.runtime.onMessage?.addListener((message, sender, respond) => {
    if (!message?.wakeProductQueue || sender.id !== browser.runtime.id ||
        globalThis.plaGMCProductExportInstalled?.version !== version) return false;
    wakeQueue();
    respond({received: true});
    return false;
  });
  connectQueue();
  void checkQueue();
})();
