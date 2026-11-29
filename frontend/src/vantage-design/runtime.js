// Copyright (c) 2026-2036 Andrea Bodei — www.andreabodei.com
/* Classic script, also safe to import from client bundles or SSR. No network. */
(function () {
  if (typeof window === "undefined" || typeof document === "undefined" || window.VantageDesign) return;
  var root = document.documentElement;
  // Upgrade saved per-user drafts and appearance before any module reads them.
  // Keep existing canonical values when an older tab has also been open.
  function upgradeStorage(storage) {
    var keys = [];
    for (var i = 0; i < storage.length; i++) keys.push(storage.key(i));
    keys.forEach(function (key) {
      var canonical = "m" + key;
      if (!(canonical.startsWith("muuuui.") || canonical.startsWith("muuuui-"))) return;
      if (storage.getItem(canonical) === null) storage.setItem(canonical, storage.getItem(key));
      storage.removeItem(key);
    });
  }
  try { upgradeStorage(window.localStorage); } catch (_) { /* storage denied */ }
  try { upgradeStorage(window.sessionStorage); } catch (_) { /* storage denied */ }
  function stored(key, fallback) { try { return localStorage.getItem(key) || fallback; } catch (_) { return fallback; } }
  function parentAppearance() {
    try { if (window.parent !== window && window.parent.VantageDesign) return window.parent.VantageDesign.current(); } catch (_) { /* standalone/cross-origin */ }
    return null;
  }
  function current() { return { theme: root.dataset.muuuuiTheme === "dark" ? "dark" : "light", density: root.dataset.vantageDensity === "compact" ? "compact" : "comfortable" }; }
  function apply(value, save) {
    var next = parentAppearance() || value;
    var theme = next.theme === "dark" ? "dark" : "light";
    var density = next.density === "compact" ? "compact" : "comfortable";
    root.dataset.theme = theme; root.dataset.muuuuiTheme = theme;
    root.dataset.vantageDensity = density; root.classList.toggle("dark", theme === "dark"); root.style.colorScheme = theme;
    if (save) { try { localStorage.setItem("muuuui-theme", theme); localStorage.setItem("vantage-density", density); } catch (_) { /* storage denied */ } }
    window.dispatchEvent(new CustomEvent("vantage-appearance", { detail: { theme: theme, density: density } }));
    document.querySelectorAll("iframe").forEach(function (frame) { try { if (frame.contentWindow.VantageDesign) frame.contentWindow.VantageDesign.sync(); } catch (_) { /* sandbox/report */ } });
  }
  window.VantageDesign = {
    current: current,
    setTheme: function (theme) { apply({ theme: theme, density: current().density }, true); },
    setDensity: function (density) { apply({ theme: current().theme, density: density }, true); },
    sync: function () { apply(parentAppearance() || { theme: stored("muuuui-theme", "light"), density: stored("vantage-density", "comfortable") }, false); }
  };
  window.VantageDesign.sync();
  window.addEventListener("storage", function (event) { if (!event.key || event.key === "muuuui-theme" || event.key === "vantage-density") window.VantageDesign.sync(); });
  window.addEventListener("muuuui-theme", function (event) { var state = current(); if (event.detail === "dark" || event.detail === "light") apply({ theme: event.detail, density: state.density }, false); });
})();
