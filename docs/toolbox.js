(() => {
  "use strict";
  const $ = (id) => document.getElementById(id);
  const source = new URL(".", document.currentScript.src);

  // Keep bookmarked tab links and their filters working on the new paths.
  function followBookmark() {
    const route = /^#(overview|functions|status|log)(\?.*)?$/.exec(location.hash);
    const upgrade = location.hostname === "pwshtoolbox.com" && location.protocol === "http:";
    if (!route && !upgrade) return false;
    const target = new URL(route ? $("tab-" + route[1]).href : location.href);
    if (route) target.search = route[2] || "";
    if (upgrade) target.protocol = "https:";
    if (target.origin === location.origin && target.pathname === location.pathname && target.search === location.search) {
      history.replaceState(null, "", target.pathname + target.search);
      return false;
    }
    location.replace(target);
    return true;
  }
  if (followBookmark()) return;
  addEventListener("hashchange", followBookmark);

  const make = (tag, className, ...children) => {
    const element = document.createElement(tag);
    if (className) element.className = className;
    element.append(...children);
    return element;
  };
  const plural = (number, word) => number + " " + word + (number === 1 ? "" : "s");
  const platformName = (name) => name === "MacOS" ? "macOS" : name;
  const statuses = {
    working: "System run", partial: "Partial test", simulated: "Simulation only",
    untested: "No verified run", failing: "Failed"
  };

  if (navigator.clipboard?.writeText) {
    for (const code of document.querySelectorAll("pre code")) {
      const copy = make("button", "copy", "Copy");
      copy.type = "button";
      copy.setAttribute("aria-live", "polite");
      let reset;
      copy.addEventListener("click", async () => {
        try {
          await navigator.clipboard.writeText(code.textContent);
          copy.textContent = "Copied";
        } catch {
          const selection = getSelection();
          selection.selectAllChildren(code);
          copy.textContent = "Selected";
        }
        clearTimeout(reset);
        reset = setTimeout(() => { copy.textContent = "Copy"; }, 2000);
      });
      code.after(copy);
    }
  }

  function functionLink(tool, commit) {
    const link = make("a", "", tool.command);
    link.href = "https://github.com/ryroeu/PowerShell-Toolbox/blob/" + commit + "/AdminToolbox.ps1#L" + tool.line;
    return link;
  }

  const compare = new Intl.Collator("en", { sensitivity: "base" }).compare;
  function sortedCategories(tools) {
    return [...new Set(tools.map((tool) => tool.category))].sort(compare);
  }

  // Keep the filters in the URL so a category, risk or search can be bookmarked.
  function list(name, tools, body, extra, { views = {}, onFilter } = {}) {
    const inputs = [...$(name + "-filters").querySelectorAll("[data-filter]")];
    const clear = $(name + "-clear");
    const categories = sortedCategories(tools);
    const select = inputs.find((input) => input.dataset.filter === "category");
    select.append(...categories.map((category) => new Option(category, category)));
    const records = new Map();
    for (const [run, items] of Object.entries({ "": tools, ...views })) {
      const sorted = [...items].sort((a, b) => compare(a.title, b.title) || compare(a.command, b.command));
      records.set(run, sorted.map((tool) => ({
        tool, text: [tool.title, tool.command, tool.category, extra(tool)].join(" ").toLowerCase()
      })));
    }
    function filterURL() {
      const query = new URLSearchParams();
      for (const input of inputs) {
        if (input.value) query.set(input.dataset.filter, input.value);
      }
      return location.pathname + (query.size ? "?" + query : "");
    }
    function render() {
      const value = Object.fromEntries(inputs.map((input) => [input.dataset.filter, input.value]));
      const rows = records.get(value.run || "");
      const words = value.text.toLowerCase().split(/\s+/).filter(Boolean);
      const found = rows.filter(({ tool, text }) =>
        (!value.category || tool.category === value.category) &&
        (!value.platform || tool.platform.includes(value.platform)) &&
        (!value.risk || tool.risk === value.risk) &&
        (!value.status || tool.status === value.status) &&
        words.every((word) => text.includes(word))).map(({ tool }) => tool);
      onFilter?.(found, value.run);
      clear.disabled = !inputs.some((input) => input.value);
      $(name + "-count").textContent = found.length ? plural(found.length, "function") +
        (found.length === rows.length ? "" : " of " + rows.length) : "No functions match. Try another word or clear the filters.";
      $(name + "-list").replaceChildren(...categories.flatMap((category) => {
        const own = found.filter((tool) => tool.category === category);
        if (!own.length) return [];
        return [make("section", "group", make("h3", "", category, make("span", "", String(own.length))), body(own))];
      }));
    }
    function apply(query) {
      for (const input of inputs) {
        input.value = query.get(input.dataset.filter) || "";
        if (input.selectedIndex === -1) input.selectedIndex = 0;
      }
      render();
    }
    inputs.forEach((input) => input.addEventListener("input", () => {
      history.replaceState(null, "", filterURL());
      render();
    }));
    clear.addEventListener("click", () => {
      apply(new URLSearchParams());
      history.replaceState(null, "", filterURL());
      inputs[0].focus();
    });
    apply(new URLSearchParams(location.search));
  }

  function renderOverview(tools) {
    for (const cell of document.querySelectorAll("[data-risk]")) {
      cell.textContent = tools.filter((tool) => tool.risk === cell.dataset.risk).length;
    }
    const countFor = (platform) => tools.filter((tool) => tool.platform.includes(platform)).length;
    $("platform-counts").textContent = countFor("Windows") + " tools for Windows, " +
      countFor("Linux") + " for Linux and " + countFor("MacOS") + " for macOS";
    $("admin-count").textContent = tools.filter((tool) => tool.admin && tool.platform.includes("Windows")).length;
    $("root-count").textContent = tools.filter((tool) => tool.admin &&
      tool.platform.includes("Linux") && tool.platform.includes("MacOS")).length;

    $("categories").replaceChildren(...sortedCategories(tools).map((category) => {
      const own = tools.filter((tool) => tool.category === category);
      const link = make("a", "", category);
      link.href = $("tab-functions").href + "?" + new URLSearchParams({ category });
      return make("tr", "", make("td", "", link), make("td", "num", String(own.length)),
        make("td", "", [...new Set(own.map((tool) => tool.group))].join(", ")));
    }));
    $("catalog-message").hidden = true;
  }

  function renderFunctions(catalog) {
    list("function", catalog.tools, (own) => make("ul", "", ...own.map((tool) => {
      const side = make("div", "tool-side", make("strong", tool.risk, tool.risk), " " + tool.platform.map(platformName).join(", "));
      if (tool.admin) side.append(make("br"), tool.platform.length > 1 ? "Admin access via UAC or sudo" : "Admin access via UAC");
      if (tool.module.length) side.append(make("br"), "Needs " + tool.module.join(", "));
      if (tool.library?.length) side.append(make("br"), "Needs " + tool.library.join(", "));
      const detail = make("div", "", make("div", "tool-name", tool.title, " ", functionLink(tool, catalog.commit)),
        make("p", "", tool.about));
      if (tool.warning) detail.append(make("p", "warning " + tool.risk, tool.warning));
      return make("li", "tool", detail, side);
    })), (tool) => [tool.about, tool.keywords, tool.group, ...tool.module, ...(tool.library || [])].join(" "));
  }

  function renderTotals(found) {
    const counts = new Map();
    for (const tool of found) counts.set(tool.status, (counts.get(tool.status) || 0) + 1);
    $("totals").replaceChildren(...Object.keys(statuses).filter((key) => counts.has(key)).map((key) =>
      make("li", "", make("strong", key, String(counts.get(key))), statuses[key])));
  }

  function renderHistory(history, server, azure, capabilities, time, azureMac, m365Mac, sharePointMac, exchangeMac, titles) {
    // Historical records keep their pinned source lines. Links to main use the current catalog.
    const snapshot = (data, date) => Object.entries(data.functions).map(([command, record]) => ({
      command, category: titles.get(command)?.category || "Archived", title: titles.get(command)?.title || command,
      commit: data.commit, date, platform: data.platform, ...record,
      line: data.commit === "main" ? titles.get(command)?.line ?? record.line : record.line
    }));
    const earlier = snapshot(history, "Dec 24–25, 2026");
    const datedRun = (data) => snapshot(data, new Date(data.date).toLocaleDateString("en-US",
      { month: "short", day: "numeric", year: "numeric", timeZone: "UTC" }));
    const tested = datedRun(server);
    const followUp = datedRun(azure);
    const capabilityRun = datedRun(capabilities);
    const timeRun = datedRun(time);
    const azureMacRun = datedRun(azureMac);
    const m365MacRun = datedRun(m365Mac);
    const sharePointMacRun = datedRun(sharePointMac);
    const exchangeMacRun = datedRun(exchangeMac);
    const archive = datedRun(server.archive);
    // Only the combined result belongs in Latest. Individual platforms can have different coverage.
    const runs = [...earlier, ...tested, ...followUp, ...capabilityRun, ...timeRun, ...azureMacRun, ...m365MacRun,
      ...sharePointMacRun, ...exchangeMacRun];
    const results = new Map(runs.map((tool) => [tool.command, tool]));
    // Include new commands in Latest without adding them to a historical run.
    for (const [command, tool] of titles) {
      if (!results.has(command)) {
        results.set(command, { ...tool, status: "untested", date: "", note: "No test record has been published for this command." });
      }
    }
    const latest = [...results.values()];
    const exceptions = (notes) => earlier.filter((tool) => notes[tool.command]).map((tool) => ({
      ...tool, note: notes[tool.command]
    }));
    const gaps = exceptions(server.gaps);
    const skipped = exceptions(server.skipped);
    const views = {
      "exchange-macos": exchangeMacRun,
      "sharepoint-macos": sharePointMacRun,
      "m365-macos": m365MacRun,
      "azure-macos": azureMacRun, time: timeRun, capabilities: capabilityRun, azure: followUp,
      server: tested, earlier, gaps, skipped, archive
    };
    const about = {
      "": "Each function shows its latest result. A system run covers the platform and options described in the test record.",
      "exchange-macos": "We retried both reports on " + exchangeMac.platform + " with PowerShell " + exchangeMac.powerShell + " and ExchangeOnlineManagement " + exchangeMac.exchangeOnlineManagement + ". The mailbox audit report passed. The inbox rule report still needs a live event.",
      "sharepoint-macos": "All nine SharePoint functions passed live checks on " + sharePointMac.platform + " with PowerShell " + sharePointMac.powerShell + ". Changes were limited to one test site and one file. Bulk actions and multi-page results were not tested live.",
      "m365-macos": "Five Microsoft Graph reports ran on " + m365Mac.platform + " with PowerShell " + m365Mac.powerShell + ". An HTTP 500 error blocked both Exchange Online reports on the first attempt. Select Exchange Online · macOS for the retry.",
      "azure-macos": "Azure checks on " + azureMac.platform + " with PowerShell " + azureMac.powerShell + ". Source links open the tested version.",
      time: "Each command counts once. Select a platform under Network time in Test records to see its live checks and simulations.",
      capabilities: "These checks ran on " + capabilities.platform + " with PowerShell " + capabilities.powerShell + ". Source links open the tested version.",
      azure: "These 19 commands passed on " + azure.platform + " in Azure with PowerShell " + azure.powerShell + ". Source links open the tested version.",
      server: "Each row summarizes one command on " + server.platform + " with PowerShell " + server.powerShell + ". Source links open main. The expanded run used a working copy.",
      gaps: "These commands still lack a live check from the original server list. The lab omitted nine checks. Leaving the domain was outside the plan. Status and date show the earlier record.",
      skipped: "The lab did not run these checks, including Azure DNS, which falls outside the original server list. Status and date show the earlier record.",
      archive: "The earlier Windows Server 2025 run passed 75 checks across 73 commands. Each link opens that tested revision.",
      earlier: history.about
    };
    for (const [key, run] of Object.entries(time.platforms)) {
      views["time-" + key] = timeRun.map((tool) => ({
        ...tool, platform: run.platform, ...run.functions[tool.command]
      }));
      about["time-" + key] = run.about;
    }
    const used = Object.keys(statuses).filter((status) =>
      [latest, ...Object.values(views)].some((rows) => rows.some((tool) => tool.status === status)));
    $("status-filters").querySelector('[data-filter="status"]').append(...used.map((status) =>
      new Option(statuses[status], status)));
    list("status", latest, (own) => {
      const head = make("tr", "", ...["Function", "Status", "Test record"].map((text) => {
        const th = make("th", "", text);
        th.scope = "col";
        return th;
      }));
      const rows = own.map((tool) => make("tr", "",
        make("td", "", make("span", "name", tool.title), make("code", "", functionLink(tool, tool.commit))),
        make("td", "", make("span", "status " + tool.status, statuses[tool.status]), make("span", "record-date", tool.date)),
        make("td", "", (tool.retry ? "Passed on retry. " : "") + tool.note)));
      return make("div", "table-wrap", make("table", "", make("thead", "", head), make("tbody", "", ...rows)));
    }, (tool) => [tool.note, tool.platform, tool.retry ? "Passed on retry" : ""].join(" "), {
      views,
      onFilter(found, run) {
        $("status-about").textContent = about[run];
        renderTotals(found);
      }
    });
    if (location.search && !location.hash) {
      const heading = $("status-results");
      heading.focus({ preventScroll: true });
      heading.scrollIntoView();
    }
  }

  async function read(file) {
    const response = await fetch(new URL(file, source), { cache: "no-cache" });
    if (!response.ok) throw new Error(file + " returned " + response.status);
    return response.json();
  }
  function unavailable(name, message, error) {
    console.error(error);
    $(name + "-filters").hidden = true;
    $(name + "-count").textContent = message;
  }
  const catalog = read("catalog.json").then((data) => {
    $("tool-total").textContent = data.tools.length;
    if ($("panel-overview")) renderOverview(data.tools);
    if ($("panel-functions")) renderFunctions(data);
    return new Map(data.tools.map((tool) => [tool.command, { ...tool, commit: data.commit }]));
  }).catch((error) => {
    const message = "The catalog could not be loaded. Reload the page to try again.";
    if ($("catalog-message")) $("catalog-message").textContent = message;
    if ($("panel-functions")) unavailable("function", message, error);
    return new Map();
  });
  if (!$("panel-status")) return;
  Promise.all([read("status.json"), read("server-2025.json"), read("azure-follow-up.json"),
    read("windows-capabilities.json"), read("network-time.json"), read("azure-macos.json"), read("m365-macos.json"),
    read("sharepoint-macos.json"), read("exchange-macos.json"), catalog])
    .then((datasets) => renderHistory(...datasets))
    .catch((error) => unavailable("status", "Test history could not be loaded. Reload the page to try again.", error));
})();
