/**
 * Ved chatbot · embed script for vedam.org. One line on the site:
 *
 *   <script src="https://one.vedam.org/ved-embed.js" defer></script>
 *
 * It adds a round "Chat with Ved" button (bottom right). The chat itself is the Vedam One page /ved, shown in a
 * frame that is only created when the button is first pressed, so the site loads nothing extra until then.
 *
 * Safe by design: no cookies or storage are touched here, nothing from the host page is read or sent, the frame
 * address is fixed (same host as this script), and the only message listened for is "ved:close" from that frame.
 * To remove Ved from the site: delete the script line. Plain ES5 on purpose (no build step, old browsers work).
 */
(function () {
  "use strict";
  if (window.__vedEmbed) return; // the script was added twice
  window.__vedEmbed = true;

  var script = document.currentScript;
  var origin;
  try { origin = new URL(script && script.src ? script.src : "").origin; } catch (e) { return; }
  var VIOLET = "#2B135C";
  var Z = 2147483000;
  var frame = null, panel = null, open = false;

  function css(el, rules) { for (var k in rules) if (Object.prototype.hasOwnProperty.call(rules, k)) el.style[k] = rules[k]; }
  function small() { return window.matchMedia("(max-width: 480px)").matches; }

  var btn = document.createElement("button");
  btn.type = "button";
  btn.setAttribute("aria-label", "Chat with Ved, Vedam's admissions assistant");
  btn.setAttribute("aria-expanded", "false");
  css(btn, { position: "fixed", right: "20px", bottom: "20px", width: "60px", height: "60px", borderRadius: "50%", border: "0", padding: "0", cursor: "pointer",
    background: VIOLET, boxShadow: "0 10px 28px rgba(43,19,92,.35)", zIndex: String(Z), display: "grid", placeItems: "center", transition: "transform .2s ease" });
  // Ved's face (same shapes as the character in the chat window)
  btn.innerHTML = '<svg width="38" height="34" viewBox="186 150 268 222" aria-hidden="true" focusable="false">' +
    '<line x1="320" y1="204" x2="320" y2="174" stroke="#fff" stroke-width="6" stroke-linecap="round"/><circle cx="320" cy="164" r="12" fill="#B47BFF"/>' +
    '<rect x="194" y="254" width="24" height="54" rx="11" fill="#F97D03"/><rect x="422" y="254" width="24" height="54" rx="11" fill="#F97D03"/>' +
    '<rect x="210" y="200" width="220" height="160" rx="68" fill="#F7F3FD"/><rect x="234" y="226" width="172" height="108" rx="46" fill="#1D1856"/>' +
    '<rect x="274" y="259" width="22" height="34" rx="11" fill="#F97D03"/><rect x="344" y="259" width="22" height="34" rx="11" fill="#F97D03"/></svg>';
  btn.onmouseenter = function () { btn.style.transform = "scale(1.06)"; };
  btn.onmouseleave = function () { btn.style.transform = "scale(1)"; };

  function layout() {
    if (!panel) return;
    if (small()) css(panel, { right: "0", bottom: "0", width: "100%", height: "100%", borderRadius: "0" });
    else css(panel, { right: "20px", bottom: "92px", width: "392px", height: "min(640px, calc(100vh - 112px))", borderRadius: "18px" });
  }

  function build() {
    panel = document.createElement("div");
    css(panel, { position: "fixed", overflow: "hidden", background: "#FAF8FE", boxShadow: "0 24px 70px rgba(22,10,48,.35)", zIndex: String(Z + 1), display: "none" });
    frame = document.createElement("iframe");
    frame.title = "Chat with Ved";
    frame.src = origin + "/ved?from=vedam_org";
    frame.setAttribute("allow", "clipboard-write");
    frame.setAttribute("referrerpolicy", "strict-origin-when-cross-origin");
    css(frame, { width: "100%", height: "100%", border: "0", display: "block" });
    panel.appendChild(frame);
    document.body.appendChild(panel);
    layout();
  }

  function setOpen(next) {
    open = next;
    if (open && !panel) build();
    if (panel) panel.style.display = open ? "block" : "none";
    btn.setAttribute("aria-expanded", open ? "true" : "false");
    btn.style.display = open && small() ? "none" : "grid";
    if (open) layout(); else btn.focus();
  }

  btn.onclick = function () { setOpen(!open); };
  window.addEventListener("resize", function () { layout(); if (open) btn.style.display = small() ? "none" : "grid"; });
  window.addEventListener("keydown", function (e) { if (open && e.key === "Escape") setOpen(false); });
  window.addEventListener("message", function (e) {
    // only our own frame may close the panel
    if (!frame || e.origin !== origin || e.source !== frame.contentWindow) return;
    if (e.data && e.data.type === "ved:close") setOpen(false);
  });

  function mount() { document.body.appendChild(btn); }
  if (document.body) mount(); else document.addEventListener("DOMContentLoaded", mount);
})();
