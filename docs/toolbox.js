(async () => {
  "use strict";
  const $ = (id) => document.getElementById(id);
  // The three Pages sites share the markup and data published alongside this script.
  const source = new URL(".", document.currentScript.src);
  if (source.origin !== location.origin) {
    try {
      const response = await fetch(source);
      if (!response.ok) throw new Error("Site returned " + response.status);
      const page = new DOMParser().parseFromString(await response.text(), "text/html");
      if (!page.getElementById("panel-overview")) throw new Error("Missing Toolbox content");
      document.body.replaceWith(page.body);
    } catch (error) {
      console.error(error);
      $("loading").textContent = "The site could not be loaded. Reload the page to try again.";
      return;
    }
  }

  const tabs = [...document.querySelectorAll(".tab")];
  const pages = new Map(tabs.map((tab) => [tab.id.slice(4), new URL(tab.href)]));
  const byHost = new Map([...pages].map(([name, url]) => [url.hostname, name]));
  const current = byHost.get(location.hostname);
  const preview = !current;

  // Preserve old #functions and #status bookmarks, including their filters.
  function legacyRoute() {
    return /^#(overview|functions|status)(\?.*)?$/.exec(location.hash);
  }
  function redirect() {
    if (preview) return false;
    const route = legacyRoute();
    // Older GitHub Pages redirects can still send visitors to HTTP.
    if (!route && location.protocol === "https:") return false;
    const target = new URL(pages.get(route?.[1] || current));
    target.search = route ? route[2] || "" : location.search;
    if (!route) target.hash = location.hash;
    if (target.origin === location.origin && target.search === location.search) {
      history.replaceState(null, "", target.pathname + target.search);
      return false;
    }
    location.replace(target);
    return true;
  }
  if (redirect()) return;

  // A local HTTP server can still preview all sections without DNS or a build.
  function pageURL(name, search) {
    return (preview ? "#" + name : pages.get(name).href) + search;
  }
  if (preview) {
    for (const link of document.querySelectorAll("a[href]")) {
      const name = byHost.get(link.hostname);
      if (name) link.href = pageURL(name, link.search);
    }
  }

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

  const lists = new Map();
  let active;
  let search;
  function activate() {
    const route = legacyRoute();
    active = current || route?.[1] || "overview";
    search = preview ? route?.[2] || "" : location.search;
    for (const tab of tabs) {
      const name = tab.id.slice(4);
      if (name === active) tab.setAttribute("aria-current", "page");
      else tab.removeAttribute("aria-current");
      $("panel-" + name).hidden = name !== active;
    }
    lists.get(active)?.(new URLSearchParams(search));
  }
  function showLinkedResults() {
    if (active === "status" && search && lists.has("status") && location.hash !== "#main") {
      const heading = $("status-results");
      heading.focus({ preventScroll: true });
      heading.scrollIntoView();
    }
  }
  addEventListener("hashchange", () => {
    if (redirect() || !preview || (location.hash && !legacyRoute())) return;
    activate();
    showLinkedResults();
  });
  activate();
  if (location.hash === "#main") $("main").focus();

  function functionLink(tool, commit) {
    const link = make("a", "", tool.command);
    link.href = "https://github.com/ryroeu/PowerShell-Toolbox/blob/" + commit + "/AdminToolbox.ps1#L" + tool.line;
    return link;
  }

  // Keep the filters in the URL so a category, risk or search can be bookmarked.
  function list(name, tools, body, extra, { views = {}, onFilter } = {}) {
    const panel = name === "function" ? "functions" : "status";
    const inputs = [...$(name + "-filters").querySelectorAll("[data-filter]")];
    const clear = $(name + "-clear");
    const categories = [...new Set(tools.map((tool) => tool.category))];
    const select = inputs.find((input) => input.dataset.filter === "category");
    select.append(...categories.map((category) => new Option(category, category)));
    const records = new Map();
    for (const [run, items] of Object.entries({ "": tools, ...views })) {
      records.set(run, items.map((tool) => ({
        tool, text: [tool.title, tool.command, tool.category, extra(tool)].join(" ").toLowerCase()
      })));
    }
    function filterURL() {
      const query = new URLSearchParams();
      for (const input of inputs) {
        if (input.value) query.set(input.dataset.filter, input.value);
      }
      // replaceState must stay on the current origin, including during local preview.
      return (preview ? "#" + panel : "/") + (query.size ? "?" + query : "");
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
    lists.set(panel, apply);
    apply(new URLSearchParams(active === panel ? search : ""));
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

    $("categories").replaceChildren(...[...new Set(tools.map((tool) => tool.category))].map((category) => {
      const own = tools.filter((tool) => tool.category === category);
      const link = make("a", "", category);
      link.href = pageURL("functions", "?" + new URLSearchParams({ category }));
      return make("tr", "", make("td", "", link), make("td", "num", String(own.length)),
        make("td", "", [...new Set(own.map((tool) => tool.group))].join(", ")));
    }));
    $("catalog-message").hidden = true;
  }

  function renderFunctions(catalog) {
    list("function", catalog.tools, (own) => make("ul", "", ...own.map((tool) => {
      const side = make("div", "tool-side", make("strong", tool.risk, tool.risk), " " + tool.platform.map(platformName).join(", "));
      const needs = [...tool.module];
      if (tool.admin) needs.unshift(tool.platform.length > 1 ? "administrator or root" : "administrator");
      if (needs.length) side.append(make("br"), "Needs " + needs.join(", "));
      const detail = make("div", "", make("div", "tool-name", tool.title, " ", functionLink(tool, catalog.commit)),
        make("p", "", tool.about));
      if (tool.warning) detail.append(make("p", "warning " + tool.risk, tool.warning));
      return make("li", "tool", detail, side);
    })), (tool) => [tool.about, tool.keywords, tool.group, ...tool.module].join(" "));
  }

  function renderTotals(found) {
    const counts = new Map();
    for (const tool of found) counts.set(tool.status, (counts.get(tool.status) || 0) + 1);
    $("totals").replaceChildren(...Object.keys(statuses).filter((key) => counts.has(key)).map((key) =>
      make("li", "", make("strong", key, String(counts.get(key))), statuses[key])));
  }

  function renderHistory(history, server, titles) {
    // Historical records keep their pinned source lines. Links to main use the current catalog.
    const snapshot = (data, date) => Object.entries(data.functions).map(([command, record]) => ({
      command, category: titles.get(command)?.category || "Archived", title: titles.get(command)?.title || command,
      commit: data.commit, date, ...record,
      line: data.commit === "main" ? titles.get(command)?.line ?? record.line : record.line
    }));
    const earlier = snapshot(history, "Dec 24–25, 2026");
    const serverRun = (data) => snapshot(data, new Date(data.date).toLocaleDateString("en-US",
      { month: "short", day: "numeric", year: "numeric", timeZone: "UTC" }));
    const tested = serverRun(server);
    const archive = serverRun(server.archive);
    const latest = [...new Map([...earlier, ...tested].map((tool) => [tool.command, tool])).values()];
    const exceptions = (notes) => earlier.filter((tool) => notes[tool.command]).map((tool) => ({
      ...tool, note: notes[tool.command]
    }));
    const gaps = exceptions(server.gaps);
    const skipped = exceptions(server.skipped);
    const about = {
      "": "The expanded server results link to the current source on main. Earlier Windows, Debian and macOS results link to the versions tested.",
      server: "Each row summarizes one command on " + server.platform + " with PowerShell " + server.powerShell + ". Source links open main. The expanded run used a working copy.",
      gaps: "These commands still lack a live check from the original server list. Nine were skipped. Leaving the domain was outside the plan. Status and date show the earlier record.",
      skipped: "The lab skipped these checks, including Azure DNS, which falls outside the original server list. Status and date show the earlier record.",
      archive: "The earlier Windows Server 2025 run passed 75 checks across 73 commands. Each link opens that tested revision.",
      earlier: history.about
    };
    const used = Object.keys(statuses).filter((status) => latest.some((tool) => tool.status === status) ||
      earlier.some((tool) => tool.status === status));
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
        make("td", "", tool.note)));
      return make("div", "table-wrap", make("table", "", make("thead", "", head), make("tbody", "", ...rows)));
    }, (tool) => tool.note + (tool.commit === history.commit ? "" : " " + server.platform), {
      views: { server: tested, earlier, gaps, skipped, archive },
      onFilter(found, run) {
        $("status-about").textContent = about[run];
        renderTotals(found);
      }
    });
    showLinkedResults();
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
    if (preview || active === "overview") renderOverview(data.tools);
    if (preview || active === "functions") renderFunctions(data);
    return new Map(data.tools.map((tool) => [tool.command, tool]));
  }).catch((error) => {
    const message = "The catalog could not be loaded. Reload the page to try again.";
    $("catalog-message").textContent = message;
    unavailable("function", message, error);
    return new Map();
  });
  if (!preview && active !== "status") return;
  Promise.all([read("status.json"), read("server-2025.json"), catalog])
    .then(([history, server, titles]) => renderHistory(history, server, titles))
    .catch((error) => unavailable("status", "Test history could not be loaded. Reload the page to try again.", error));
})();
