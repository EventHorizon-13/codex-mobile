/* Local trusted renderer. Payload is data, never executable source. */
(async function () {
  "use strict";
  const target = document.getElementById("output");
  try {
    const bytes = Uint8Array.from(atob(target.dataset.payload), c => c.charCodeAt(0));
    const payload = JSON.parse(new TextDecoder().decode(bytes));
    target.replaceChildren();
    if (payload.kind === "latex") {
      if (!window.katex) throw new Error("KaTeX is unavailable.");
      for (const formula of payload.sources) {
        const block = document.createElement("div");
        block.className = "formula";
        target.appendChild(block);
        try {
          window.katex.render(formula, block, { displayMode: true, throwOnError: true, trust: false, maxExpand: 2000, maxSize: 20 });
        } catch (_) {
          block.textContent = formula;
          const error = document.createElement("p");
          error.textContent = "This formula could not be rendered.";
          block.appendChild(error);
        }
      }
    } else if (payload.kind === "mermaid") {
      const source = payload.sources[0] || "";
      if (source.length > 65536) throw new Error("Diagram exceeds size limit.");
      // Diagram-local config must not override security, resource or execution limits.
      if (/^\s*---/m.test(source) || /%%\s*\{/.test(source)) {
        throw new Error("Diagram configuration directives are disabled in offline previews.");
      }
      const mermaid = window.mermaid && (window.mermaid.default || window.mermaid);
      if (!mermaid) throw new Error("Mermaid is unavailable on this system.");
      mermaid.initialize({
        startOnLoad: false, securityLevel: "strict", htmlLabels: false,
        maxTextSize: 65536, maxEdges: 500,
        theme: payload.dark ? "dark" : "default",
        flowchart: { htmlLabels: false }
      });
      const result = await mermaid.render("codex-diagram", source);
      target.innerHTML = result.svg; // Mermaid's strict-mode sanitized SVG; no bindFunctions.
    } else {
      throw new Error("Unsupported preview type.");
    }
  } catch (error) {
    target.textContent = "Preview unavailable: " + (error instanceof Error ? error.message : String(error)) + " Use Source to view the original.";
  }
})();
