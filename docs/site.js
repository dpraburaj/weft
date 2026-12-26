(() => {
  // 1. Theme toggle (persisted)
  const root = document.documentElement;
  const saved = localStorage.getItem("weft-theme");
  const prefersDark = window.matchMedia && window.matchMedia("(prefers-color-scheme: dark)").matches;
  const initialTheme = saved || (prefersDark ? "dark" : "light");
  root.setAttribute("data-theme", initialTheme);

  function updateThemeLabel(btn) {
    if (!btn) return;
    const isDark = root.getAttribute("data-theme") === "dark";
    btn.textContent = isDark ? "Light" : "Dark";
    btn.setAttribute("aria-label", isDark ? "Switch to light mode" : "Switch to dark mode");
  }

  document.addEventListener("DOMContentLoaded", () => {
    const themeBtn = document.getElementById("theme-toggle");
    updateThemeLabel(themeBtn);
    if (themeBtn) {
      themeBtn.addEventListener("click", () => {
        const next = root.getAttribute("data-theme") === "dark" ? "light" : "dark";
        root.setAttribute("data-theme", next);
        localStorage.setItem("weft-theme", next);
        updateThemeLabel(themeBtn);
      });
    }

    // 2. Mobile menu toggle
    const menuBtn = document.getElementById("mobile-menu-btn");
    const navLinks = document.getElementById("nav-links");
    if (menuBtn && navLinks) {
      menuBtn.addEventListener("click", () => {
        navLinks.classList.toggle("open");
      });
    }

    // 3. Interactive code tabs
    document.querySelectorAll("[data-tab-group]").forEach((group) => {
      const buttons = group.querySelectorAll(".tab-btn");
      const panels = group.querySelectorAll(".tab-panel");
      buttons.forEach((btn) => {
        btn.addEventListener("click", () => {
          const target = btn.getAttribute("data-tab");
          buttons.forEach((b) => {
            const active = b === btn;
            b.classList.toggle("active", active);
            b.setAttribute("aria-selected", active ? "true" : "false");
          });
          panels.forEach((p) => {
            p.classList.toggle("active", p.getAttribute("data-panel") === target);
          });
        });
      });
    });

    // 4. Copy buttons (both inline install box & code cards)
    document.querySelectorAll("[data-copy]").forEach((btn) => {
      btn.addEventListener("click", async () => {
        const text = btn.getAttribute("data-copy");
        try {
          await navigator.clipboard.writeText(text);
          const orig = btn.textContent;
          btn.textContent = "Copied!";
          setTimeout(() => (btn.textContent = orig), 1400);
        } catch {
          btn.textContent = "Copy failed";
        }
      });
    });

    document.querySelectorAll(".code-card").forEach((card) => {
      const bar = card.querySelector(".code-bar");
      const codeEl = card.querySelector("pre code");
      if (!bar || !codeEl || bar.querySelector(".copy-inline-btn")) return;
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = "copy-inline-btn";
      btn.textContent = "Copy";
      btn.addEventListener("click", async () => {
        try {
          await navigator.clipboard.writeText(codeEl.textContent);
          btn.textContent = "Copied!";
          setTimeout(() => (btn.textContent = "Copy"), 1400);
        } catch {
          btn.textContent = "Failed";
        }
      });
      bar.appendChild(btn);
    });

    // 5. Lightweight Flix syntax highlighter (zero external CDN deps)
    const FLIX_KW = new Set([
      "pub", "def", "mod", "eff", "use", "let", "run", "with", "handler",
      "region", "match", "case", "if", "else", "and", "or", "not",
      "type", "alias", "enum", "import", "true", "false"
    ]);

    function escapeHtml(s) {
      return s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
    }

    function highlightFlix(raw) {
      const tokenRe = /\/\/[^\n]*|"(?:\\.|[^"\\])*"|@[A-Za-z_]\w*|\b\d+(?:i64|i32|f64)?\b|\b[A-Z][A-Za-z0-9_]*\b|\b[a-z_][A-Za-z0-9_]*\b|\|>|->/g;
      let out = "";
      let last = 0;
      let m;
      while ((m = tokenRe.exec(raw)) !== null) {
        if (m.index > last) out += escapeHtml(raw.slice(last, m.index));
        const tok = m[0];
        if (tok.startsWith("//")) {
          out += `<span class="tok-cmt">${escapeHtml(tok)}</span>`;
        } else if (tok.startsWith('"')) {
          out += `<span class="tok-str">${escapeHtml(tok)}</span>`;
        } else if (tok.startsWith("@")) {
          out += `<span class="tok-ann">${escapeHtml(tok)}</span>`;
        } else if (/^\d/.test(tok)) {
          out += `<span class="tok-num">${escapeHtml(tok)}</span>`;
        } else if (tok === "|>" || tok === "->") {
          out += `<span class="tok-op">${escapeHtml(tok)}</span>`;
        } else if (/^[A-Z]/.test(tok)) {
          out += `<span class="tok-type">${escapeHtml(tok)}</span>`;
        } else if (FLIX_KW.has(tok)) {
          out += `<span class="tok-kw">${escapeHtml(tok)}</span>`;
        } else {
          out += escapeHtml(tok);
        }
        last = tokenRe.lastIndex;
      }
      if (last < raw.length) out += escapeHtml(raw.slice(last));
      return out;
    }

    document.querySelectorAll("code.language-flix").forEach((el) => {
      el.innerHTML = highlightFlix(el.textContent);
    });

    // 6. Scroll active chapter into view in left sidebar & live scroll-spy for "On this page"
    const currentNav = document.querySelector(".book-sidebar a.current, .guide-series a.current");
    if (currentNav) {
      currentNav.scrollIntoView({ block: "nearest" });
    }

    const tocLinks = Array.from(document.querySelectorAll('.book-outline a[href^="#"], .docs-toc > ul a[href^="#"]'));
    if (tocLinks.length > 0) {
      const targets = tocLinks
        .map((a) => ({ link: a, el: document.getElementById(a.getAttribute("href").slice(1)) }))
        .filter((x) => x.el);
      const updateActiveToc = () => {
        let activeIdx = 0;
        for (let i = 0; i < targets.length; i++) {
          if (targets[i].el.getBoundingClientRect().top <= 120) {
            activeIdx = i;
          }
        }
        targets.forEach((t, idx) => t.link.classList.toggle("toc-active", idx === activeIdx));
      };
      window.addEventListener("scroll", updateActiveToc, { passive: true });
      updateActiveToc();
    }
  });
})();
