#!/usr/bin/env python3
"""
Builds a local HTML + Print/PDF preview of "Zero to Production with Flix & Weft"
from `book/*.md` into `build/book-html/*.html` (gitignored) and verifies all Markdown
chapters, relative links, Mermaid diagrams, and companion `book/app/` code anchors.

Features:
  - Compiles `mermaid` flowcharts (TD/LR, including subgraphs) and sequenceDiagrams
    into crisp, theme-adaptive inline vector <svg> figures (zero CDN dependencies).
  - Maps GitHub-Flavored Markdown alerts into four semantic engineering asides:
      [!NOTE]      -> Design Note
      [!TIP]       -> Under the Hood
      [!IMPORTANT] -> Trade-offs & Judgement
      [!WARNING]   -> Failure Mode
  - Computes per-chapter reading time, extracts opening epigraphs, validates every
    relative link and companion `book/app/` code anchor, and emits both chapter-by-chapter
    HTML and a single-page `print.html` preview when invoked without `--check`.
"""

from __future__ import annotations

import argparse
import html
import math
import re
import sys
import textwrap
from dataclasses import dataclass
from pathlib import Path
from typing import Dict, List, Optional, Tuple

REPO_ROOT = Path(__file__).resolve().parent.parent
BOOK_SRC = REPO_ROOT / "book"
BOOK_OUT = REPO_ROOT / "build" / "book-html"
GITHUB_BLOB_BASE = "https://github.com/dpraburaj/weft/blob/main"
GITHUB_TREE_BASE = "https://github.com/dpraburaj/weft/tree/main"
WEFT_VERSION = "v0.35.0"


@dataclass(frozen=True)
class ChapterMeta:
    num: str
    slug: str
    part_num: str
    part_title: str
    title: str
    summary: str


CHAPTERS: List[ChapterMeta] = [
    ChapterMeta(
        "01", "01-one-truth-small-effects", "Part 0 · Foundations", "The Case for Effect-Typed Web Systems",
        "One Truth, Small Effects, Real Tests",
        "Why software systems decay through duplicated representations, why mocked tests and slow container suites are two halves of the same compromise, and how algebraic effects + virtual threads change the design space.",
    ),
    ChapterMeta(
        "02", "02-just-enough-flix", "Part 0 · Foundations", "The Case for Effect-Typed Web Systems",
        "Just Enough Flix for Systems & Web Engineers",
        "Structural records, exhaustive sum types, curried pipelines, lexically scoped mutable regions, and the mechanics of algebraic effects and continuations.",
    ),
    ChapterMeta(
        "03", "03-vertical-slices-and-domain-effects", "Part I · The First Vertical Slice", "Boundaries, Hypermedia & Persistence",
        "Vertical Slices, Capability Boundaries & Zero-IO Tests",
        "Organising by feature slice rather than technical layer, modeling domain stores without leaking SQL or IO, and running full HTTP request pipelines in memory in under five milliseconds.",
    ),
    ChapterMeta(
        "04", "04-views-htmx-and-forms", "Part I · The First Vertical Slice", "Boundaries, Hypermedia & Persistence",
        "Hypermedia Without Ceremony: Views, HTMX & Unified Codecs",
        "HTML as an XSS-safe algebraic data type, progressive fragment negotiation, and how one bidirectional Codec drives JSON parsing, HTML forms, inline 422 feedback, and OpenAPI.",
    ),
    ChapterMeta(
        "05", "05-persistence-and-living-behaviors", "Part I · The First Vertical Slice", "Boundaries, Hypermedia & Persistence",
        "Single-Truth Persistence & Living Specifications",
        "Eliminating schema drift with TableCodec, writing dialect-portable migrations across SQLite WAL and PostgreSQL, dual-mode BehaviorRunner parity, and tests that publish a readable product spec.",
    ),
    ChapterMeta(
        "06", "06-setup-sessions-and-auth", "Part II · Identity, State & Money", "Security, Invariants & Transactional Integrity",
        "Day-Zero Bootstrap, Sessions, Auth & Fixation Defense",
        "Self-locking first-run setup state machines, PBKDF2 cost tuning, why login must rotate both session IDs and CSRF secrets, and encoding authorization in the type system.",
    ),
    ChapterMeta(
        "07", "07-carts-pricing-and-guards", "Part II · Identity, State & Money", "Security, Invariants & Transactional Integrity",
        "Functional Core, Effectful Shell: Pricing & HTTP Guards",
        "Keeping financial arithmetic pure in integer cents and basis points, session-backed cart continuity, and the exact semantics of 403, 404, 409, and 422 boundaries.",
    ),
    ChapterMeta(
        "08", "08-atomic-checkout-and-payments", "Part II · Identity, State & Money", "Security, Invariants & Transactional Integrity",
        "Atomic Checkout, Idempotency & Pluggable Payment Effects",
        "Ports and adapters without DI ceremony, ordering stock reservation and external charges inside savepoint-backed transactions, idempotency keys, and proving declined-card rollbacks.",
    ),
    ChapterMeta(
        "09", "09-webhooks-and-reconciliation", "Part II · Identity, State & Money", "Security, Invariants & Transactional Integrity",
        "Asynchronous Truth: Signed Webhooks & Reconciliation",
        "Constant-time HMAC verification over raw wire bytes, why stateless endpoints belong outside cookie CSRF, and normalizing multi-provider events into idempotent state transitions.",
    ),
    ChapterMeta(
        "10", "10-outbox-workers-and-cron", "Part III · Async Work, Backoffice & Contracts", "Outbox Reliability, Operator Tooling & Fuzzing",
        "The Dual-Write Fallacy & the Transactional Outbox",
        "Why fire-and-forget queues lose messages, committing jobs atomically alongside domain rows, SKIP LOCKED worker leases, cron schedules, and deterministic outbox draining in tests.",
    ),
    ChapterMeta(
        "11", "11-admin-console", "Part III · Async Work, Backoffice & Contracts", "Outbox Reliability, Operator Tooling & Fuzzing",
        "Operator Tooling Without Backdoors: Weft.Admin",
        "Why raw database GUIs corrupt domain invariants, deriving CRUD and typed action modals over domain effects, cascade impact previews, and field-level audit trails.",
    ),
    ChapterMeta(
        "12", "12-typed-apis-and-contract-fuzzing", "Part III · Async Work, Backoffice & Contracts", "Outbox Reliability, Operator Tooling & Fuzzing",
        "Executable API Contracts, OpenAPI 3.1 & Generative Fuzzing",
        "Serving stateless Bearer-JWT APIs over the same domain effects as HTML, deriving Swagger UI without YAML drift, and property-testing codecs and endpoints with ContractFuzz.",
    ),
    ChapterMeta(
        "13", "13-scaling-effects-and-living-specs", "Part IV · Architecture at Scale & Production", "Scaling Laws & Operational Craft",
        "Scaling to Twenty-Five Effects & Designing a Living Product Journey",
        "Keeping effect inference O(1) in large routers, when to trade pure fakes for <2ms PostgreSQL savepoint rollback sessions, and structuring 139 behaviors into a dependency DAG.",
    ),
    ChapterMeta(
        "14", "14-production-and-operations", "Part IV · Architecture at Scale & Production", "Scaling Laws & Operational Craft",
        "Production Readiness & Zero-Downtime Operations",
        "Accumulating startup configuration checks, pool lifecycle discipline, liveness vs. draining readiness probes, bounded Prometheus cardinality, W3C tracing, and reverse-dependency shutdown.",
    ),
]

CHAPTER_BY_MD = {f"{c.slug}.md": c for c in CHAPTERS}

REQUIRED_APP_ANCHORS = [
    "domain_types",
    "pricing_engine",
    "product_codecs",
    "table_codecs",
    "catalog_effect",
    "catalog_pure_handler",
    "catalog_db_handler",
    "htmx_views",
    "catalog_routes",
    "user_store_effect",
    "setup_and_login",
    "payment_gateway_effect",
    "order_store_effect",
    "atomic_db_checkout",
    "outbox_worker_registry",
    "webhook_route",
    "admin_console",
    "typed_api_endpoints",
    "app_composition",
    "production_config",
    "wire_live_app",
    "dual_mode_harness",
]

ASIDE_META = {
    "NOTE": ("aside-design", "Design Note"),
    "TIP": ("aside-hood", "Under the Hood"),
    "IMPORTANT": ("aside-tradeoff", "Trade-offs & Judgement"),
    "WARNING": ("aside-failure", "Failure Mode"),
    "CAUTION": ("aside-failure", "Failure Mode"),
}


def verify_companion_app_anchors() -> None:
    app_dir = BOOK_SRC / "app"
    found = set()
    for p in list((app_dir / "src").rglob("*.flix")) + list((app_dir / "test").rglob("*.flix")):
        text = p.read_text(encoding="utf-8")
        for m in re.finditer(r"// ANCHOR:\s*([A-Za-z0-9_]+)", text):
            name = m.group(1)
            assert f"// ANCHOR_END: {name}" in text, f"Missing ANCHOR_END for {name} in {p}"
            found.add(name)
    missing = set(REQUIRED_APP_ANCHORS) - found
    if missing:
        raise RuntimeError(f"Missing companion app anchors in book/app: {sorted(missing)}")


def estimate_reading_minutes(md_text: str) -> int:
    words = len(re.findall(r"\w+", md_text))
    return max(5, round(words / 210))


def split_table_row(line: str) -> List[str]:
    s = line.strip()
    if s.startswith("|"):
        s = s[1:]
    if s.endswith("|") and not s.endswith(r"\|"):
        s = s[:-1]
    cells: List[str] = []
    cur: List[str] = []
    in_code = False
    i = 0
    while i < len(s):
        ch = s[i]
        if ch == "\\" and i + 1 < len(s) and s[i + 1] == "|":
            cur.append("|")
            i += 2
            continue
        if ch == "`":
            in_code = not in_code
            cur.append(ch)
            i += 1
            continue
        if ch == "|" and not in_code:
            cells.append("".join(cur).strip())
            cur = []
            i += 1
            continue
        cur.append(ch)
        i += 1
    cells.append("".join(cur).strip())
    return cells


def slugify_heading(raw: str) -> str:
    clean = re.sub(r"`([^`]+)`", r"\1", raw)
    clean = re.sub(r"<[^>]+>", "", clean)
    clean = re.sub(r"[^a-zA-Z0-9]+", "-", clean.lower()).strip("-")
    return clean or "section"


def resolve_link(href: str, source_md: Path) -> str:
    if href.startswith(("http://", "https://", "#", "mailto:")):
        return href
    anchor = ""
    path_part = href
    if "#" in href:
        path_part, frag = href.split("#", 1)
        anchor = f"#{frag}"

    target = (source_md.parent / path_part).resolve()
    if not target.exists():
        raise FileNotFoundError(f"Broken link '{href}' in {source_md.relative_to(REPO_ROOT)} (resolved to {target})")

    if target.parent == BOOK_SRC and target.suffix == ".md":
        if target.name == "README.md":
            return f"index.html{anchor}"
        if target.name in CHAPTER_BY_MD:
            return f"{CHAPTER_BY_MD[target.name].slug}.html{anchor}"

    docs_dir = (REPO_ROOT / "docs").resolve()
    if target.is_relative_to(docs_dir):
        rel_docs = target.relative_to(docs_dir).as_posix()
        return f"../{rel_docs}{anchor}"

    if target.is_relative_to(REPO_ROOT):
        rel_repo = target.relative_to(REPO_ROOT).as_posix()
        base = GITHUB_TREE_BASE if target.is_dir() else GITHUB_BLOB_BASE
        return f"{base}/{rel_repo}{anchor}"

    return href


def render_inline(text: str, source_md: Path) -> str:
    tokens: List[str] = []

    def stash(html_fragment: str) -> str:
        idx = len(tokens)
        tokens.append(html_fragment)
        return f"@@WEFT_TOK_{idx}@@"

    def repl_code(m: re.Match) -> str:
        code_body = m.group(1) if m.group(1) is not None else m.group(2)
        return stash(f"<code>{html.escape(code_body.strip())}</code>")

    work = re.sub(r"``(.+?)``|`([^`]+)`", repl_code, text)

    def repl_link(m: re.Match) -> str:
        label_raw, url_raw = m.group(1), m.group(2)
        resolved = resolve_link(url_raw.strip(), source_md)
        label_html = render_inline(label_raw, source_md)
        ext_attrs = ' target="_blank" rel="noopener"' if resolved.startswith("http") else ""
        return stash(f'<a href="{html.escape(resolved, quote=True)}"{ext_attrs}>{label_html}</a>')

    work = re.sub(r"\[([^\]]+)\]\(([^)]+)\)", repl_link, work)
    work = html.escape(work)
    work = re.sub(r"\*\*(.+?)\*\*", r"<strong>\1</strong>", work)
    work = re.sub(r"(?<!\*)\*([^*]+)\*(?!\*)", r"<em>\1</em>", work)

    for idx in range(len(tokens) - 1, -1, -1):
        work = work.replace(f"@@WEFT_TOK_{idx}@@", tokens[idx])
    return work


# =============================================================================
# Theme-Adaptive Vector <svg> Diagram Compiler (Flowcharts & Sequence Diagrams)
# =============================================================================


def wrap_svg_lines(label: str, width: int = 26) -> List[str]:
    lines = textwrap.wrap(label.strip(), width=width, break_long_words=False, break_on_hyphens=False)
    return lines[:3] if lines else [""]


def render_sequence_svg(lines: List[str]) -> str:
    participants: List[Tuple[str, str]] = []
    part_idx: Dict[str, int] = {}

    def ensure_p(pid: str, label: Optional[str] = None) -> int:
        if pid not in part_idx:
            part_idx[pid] = len(participants)
            participants.append((pid, label or pid))
        return part_idx[pid]

    ops: List[Tuple[str, Tuple]] = []
    for ln in lines[1:]:
        mp = re.match(r"participant\s+(\w+)\s+as\s+(.+)", ln)
        if mp:
            ensure_p(mp.group(1), mp.group(2).strip())
            continue
        mm = re.match(r"(\w+)\s*(--?>>\+?)\s*(\w+)\s*:\s*(.+)", ln)
        if mm:
            s_i = ensure_p(mm.group(1))
            d_i = ensure_p(mm.group(3))
            dashed = mm.group(2).startswith("--")
            ops.append(("msg", (s_i, d_i, dashed, mm.group(4).strip())))
            continue
        mn = re.match(r"Note\s+over\s+([^:]+):\s*(.+)", ln)
        if mn:
            targets = [t.strip() for t in mn.group(1).split(",")]
            idxs = [ensure_p(t) for t in targets]
            ops.append(("note", (min(idxs), max(idxs), mn.group(2).strip())))
            continue
        ma = re.match(r"(alt|else)\b\s*(.*)", ln)
        if ma:
            ops.append(("branch", (ma.group(1).upper(), ma.group(2).strip())))
            continue

    n_p = max(1, len(participants))
    col_w = 156
    pad_x = 84
    width = pad_x * 2 + (n_p - 1) * col_w
    head_y = 22
    box_h = 38
    y = head_y + box_h + 26

    body_els: List[str] = []
    for kind, data in ops:
        if kind == "msg":
            s_i, d_i, dashed, msg = data
            x1 = pad_x + s_i * col_w
            x2 = pad_x + d_i * col_w
            mid = (x1 + x2) / 2
            dash_attr = ' stroke-dasharray="5,4"' if dashed else ""
            dir_sign = 1 if x2 >= x1 else -1
            x2_adj = x2 - dir_sign * 7
            body_els.append(
                f'<text x="{mid:.1f}" y="{y - 7}" text-anchor="middle" font-size="11.5" '
                f'fill="var(--text)">{html.escape(msg)}</text>'
            )
            body_els.append(
                f'<line x1="{x1}" y1="{y}" x2="{x2_adj}" y2="{y}" stroke="var(--accent)" '
                f'stroke-width="1.6"{dash_attr} marker-end="url(#seq-arrow)" />'
            )
            y += 38
        elif kind == "note":
            i_min, i_max, txt = data
            nx1 = pad_x + i_min * col_w - 54
            nx2 = pad_x + i_max * col_w + 54
            nw = max(120, nx2 - nx1)
            body_els.append(
                f'<rect x="{nx1}" y="{y - 14}" width="{nw}" height="26" rx="4" '
                f'fill="var(--ok-soft)" stroke="var(--ok)" stroke-width="1" />'
            )
            body_els.append(
                f'<text x="{nx1 + nw / 2:.1f}" y="{y + 3}" text-anchor="middle" font-size="11" '
                f'font-weight="600" fill="var(--ok)">{html.escape(txt)}</text>'
            )
            y += 34
        elif kind == "branch":
            kw, lbl = data
            bx = 18
            bw = width - 36
            body_els.append(
                f'<line x1="{bx}" y1="{y - 10}" x2="{bx + bw}" y2="{y - 10}" '
                f'stroke="var(--border-strong)" stroke-dasharray="4,4" stroke-width="1" />'
            )
            body_els.append(
                f'<rect x="{bx}" y="{y - 10}" width="{min(bw, 250)}" height="19" rx="3" fill="var(--bg-subtle)" />'
            )
            body_els.append(
                f'<text x="{bx + 8}" y="{y + 3}" font-size="10.5" font-weight="700" '
                f'fill="var(--text-muted)">[{html.escape(kw)}] {html.escape(lbl)}</text>'
            )
            y += 28

    foot_y = y + 6
    height = foot_y + 18

    lifelines: List[str] = []
    boxes: List[str] = []
    for idx, (_, label) in enumerate(participants):
        cx = pad_x + idx * col_w
        lifelines.append(
            f'<line x1="{cx}" y1="{head_y + box_h}" x2="{cx}" y2="{foot_y}" '
            f'stroke="var(--border-strong)" stroke-dasharray="4,4" stroke-width="1.2" />'
        )
        w_lines = wrap_svg_lines(label, 17)
        boxes.append(
            f'<rect x="{cx - 66}" y="{head_y}" width="132" height="{box_h}" rx="6" '
            f'fill="var(--bg-elevated)" stroke="var(--border-strong)" stroke-width="1.3" />'
        )
        if len(w_lines) == 1:
            boxes.append(
                f'<text x="{cx}" y="{head_y + 23}" text-anchor="middle" font-size="11.5" '
                f'font-weight="600" fill="var(--text)">{html.escape(w_lines[0])}</text>'
            )
        else:
            boxes.append(
                f'<text x="{cx}" y="{head_y + 16}" text-anchor="middle" font-size="11" '
                f'font-weight="600" fill="var(--text)">{html.escape(w_lines[0])}</text>'
                f'<text x="{cx}" y="{head_y + 30}" text-anchor="middle" font-size="10.5" '
                f'fill="var(--text-muted)">{html.escape(w_lines[1])}</text>'
            )

    svg = (
        f'<svg viewBox="0 0 {width} {height}" width="{width}" height="{height}" role="img" aria-label="Sequence diagram">'
        '<defs><marker id="seq-arrow" viewBox="0 0 10 10" refX="8" refY="5" markerWidth="6.5" markerHeight="6.5" orient="auto-start-reverse">'
        '<path d="M 0 1.5 L 9 5 L 0 8.5 z" fill="var(--accent)" /></marker></defs>'
        + "".join(lifelines)
        + "".join(boxes)
        + "".join(body_els)
        + "</svg>"
    )
    return f'<figure class="svg-figure"><div class="code-bar"><span>Sequence Diagram</span></div><div class="svg-wrap">{svg}</div></figure>'


def render_flowchart_svg(src: str, lines: List[str]) -> str:
    is_lr = "LR" in lines[0]
    nodes: Dict[str, str] = {}
    node_order: List[str] = []
    subgraphs: List[Tuple[str, List[str]]] = []
    cur_sg: Optional[Tuple[str, List[str]]] = None
    edges: List[Tuple[str, str, str]] = []

    def reg_node(nid: str, lbl: Optional[str] = None) -> None:
        if nid not in nodes:
            nodes[nid] = lbl or nid
            node_order.append(nid)
        elif lbl:
            nodes[nid] = lbl
        if cur_sg is not None and nid not in cur_sg[1]:
            cur_sg[1].append(nid)

    node_decl_re = re.compile(r'\b([A-Za-z0-9_]+)(?:\["([^"]+)"\]|\{"([^"]+)"\})')
    edge_decl_re = re.compile(
        r'([A-Za-z0-9_]+)(?:\["[^"]+"\]|\{"[^"]+"\})?\s*-->(?:\|"([^"]+)"\|)?\s*([A-Za-z0-9_]+)(?:\["[^"]+"\]|\{"[^"]+"\})?'
    )

    for ln in lines[1:]:
        msg = re.match(r'subgraph\s+\w+(?:\["([^"]+)"\])?', ln)
        if msg:
            cur_sg = (msg.group(1) or "Group", [])
            subgraphs.append(cur_sg)
            continue
        if ln == "end":
            cur_sg = None
            continue
        for m in node_decl_re.finditer(ln):
            reg_node(m.group(1), m.group(2) or m.group(3))
        me = edge_decl_re.match(ln)
        if me:
            a, edge_lbl, b = me.group(1), (me.group(2) or ""), me.group(3)
            reg_node(a)
            reg_node(b)
            edges.append((a, b, edge_lbl))

    # Layout Strategy A: Two or more subgraphs side-by-side (e.g. Traditional vs Weft)
    coords: Dict[str, Tuple[float, float]] = {}
    sg_boxes: List[str] = []
    node_w = 216
    node_h = 54

    if len(subgraphs) >= 2:
        col_gap = 56
        sg_pad = 18
        sg_w = node_w + sg_pad * 2
        width = int(28 * 2 + len(subgraphs) * sg_w + (len(subgraphs) - 1) * col_gap)
        max_rows = max(len(ns) for _, ns in subgraphs)
        row_step = node_h + 30
        sg_h = 40 + max_rows * row_step
        height = int(sg_h + 36)
        for s_idx, (sg_title, sg_nodes) in enumerate(subgraphs):
            sx = 28 + s_idx * (sg_w + col_gap)
            sy = 18
            sg_boxes.append(
                f'<rect x="{sx}" y="{sy}" width="{sg_w}" height="{sg_h}" rx="8" '
                f'fill="var(--bg-subtle)" stroke="var(--border-strong)" stroke-dasharray="5,4" stroke-width="1.2" />'
                f'<text x="{sx + 14}" y="{sy + 22}" font-size="11" font-weight="700" '
                f'fill="var(--text-muted)">{html.escape(sg_title.upper())}</text>'
            )
            for r_idx, nid in enumerate(sg_nodes):
                nx = sx + sg_pad
                ny = sy + 36 + r_idx * row_step
                coords[nid] = (nx, ny)
    else:
        # Compute topological DAG depth for clean layered diagram
        depth: Dict[str, int] = {nid: 0 for nid in node_order}
        for _ in range(len(node_order) + 1):
            for a, b, _ in edges:
                if depth[b] <= depth[a]:
                    depth[b] = depth[a] + 1

        layers: Dict[int, List[str]] = {}
        for nid in node_order:
            layers.setdefault(depth[nid], []).append(nid)
        sorted_depths = sorted(layers.keys())

        # If a horizontal chain is very wide (>5 layers), wrap cleanly into a multi-row serpentine grid
        if is_lr and len(sorted_depths) > 5:
            cols_per_row = 4
            flat = [nid for d in sorted_depths for nid in layers[d]]
            node_w = 178
            node_h = 48
            gap_x = 34
            gap_y = 34
            n_rows = math.ceil(len(flat) / cols_per_row)
            width = int(28 * 2 + cols_per_row * node_w + (cols_per_row - 1) * gap_x)
            height = int(24 * 2 + n_rows * node_h + (n_rows - 1) * gap_y)
            for idx, nid in enumerate(flat):
                r = idx // cols_per_row
                c = idx % cols_per_row
                coords[nid] = (28 + c * (node_w + gap_x), 24 + r * (node_h + gap_y))
        elif is_lr:
            node_w = 166
            node_h = 54
            gap_x = 54 if any(lbl for _, _, lbl in edges) else 40
            gap_y = 22
            max_col = max(len(v) for v in layers.values())
            width = int(24 * 2 + len(sorted_depths) * node_w + (len(sorted_depths) - 1) * gap_x)
            height = int(24 * 2 + max_col * node_h + (max_col - 1) * gap_y)
            for c_idx, d in enumerate(sorted_depths):
                col_nodes = layers[d]
                col_total_h = len(col_nodes) * node_h + (len(col_nodes) - 1) * gap_y
                start_y = (height - col_total_h) / 2
                for r_idx, nid in enumerate(col_nodes):
                    coords[nid] = (24 + c_idx * (node_w + gap_x), start_y + r_idx * (node_h + gap_y))
        else:
            node_w = 220
            node_h = 52
            gap_x = 24
            gap_y = 34
            max_row = max(len(v) for v in layers.values())
            width = int(max(460, 24 * 2 + max_row * node_w + (max_row - 1) * gap_x))
            height = int(24 * 2 + len(sorted_depths) * node_h + (len(sorted_depths) - 1) * gap_y)
            for r_idx, d in enumerate(sorted_depths):
                row_nodes = layers[d]
                row_total_w = len(row_nodes) * node_w + (len(row_nodes) - 1) * gap_x
                start_x = (width - row_total_w) / 2
                for c_idx, nid in enumerate(row_nodes):
                    coords[nid] = (start_x + c_idx * (node_w + gap_x), 24 + r_idx * (node_h + gap_y))

    edge_els: List[str] = []
    edge_label_els: List[str] = []
    for a, b, edge_lbl in edges:
        if a not in coords or b not in coords:
            continue
        ax, ay = coords[a]
        bx, by = coords[b]
        acx, acy = ax + node_w / 2, ay + node_h / 2
        bcx, bcy = bx + node_w / 2, by + node_h / 2
        dx, dy = bcx - acx, bcy - acy
        if abs(dx) > abs(dy) * 1.15:
            # Horizontal connection
            if dx >= 0:
                x1, y1 = ax + node_w, acy
                x2, y2 = bx - 6, bcy
            else:
                x1, y1 = ax, acy
                x2, y2 = bx + node_w + 6, bcy
            mx = (x1 + x2) / 2
            path_d = f"M {x1:.1f} {y1:.1f} C {mx:.1f} {y1:.1f}, {mx:.1f} {y2:.1f}, {x2:.1f} {y2:.1f}"
        else:
            # Vertical connection
            if dy >= 0:
                x1, y1 = acx, ay + node_h
                x2, y2 = bcx, by - 6
            else:
                x1, y1 = acx, ay
                x2, y2 = bcx, by + node_h + 6
            my = (y1 + y2) / 2
            path_d = f"M {x1:.1f} {y1:.1f} C {x1:.1f} {my:.1f}, {x2:.1f} {my:.1f}, {x2:.1f} {y2:.1f}"
        edge_els.append(
            f'<path d="{path_d}" fill="none" stroke="var(--accent)" stroke-width="1.6" marker-end="url(#flow-arrow)" />'
        )
        if edge_lbl:
            lx, ly = (x1 + x2) / 2, (y1 + y2) / 2
            pw = max(34, int(len(edge_lbl) * 6.8 + 14))
            edge_label_els.append(
                f'<rect x="{lx - pw / 2:.1f}" y="{ly - 9:.1f}" width="{pw}" height="18" rx="9" '
                f'fill="var(--bg)" stroke="var(--accent)" stroke-width="1.1" />'
                f'<text x="{lx:.1f}" y="{ly + 3.5:.1f}" text-anchor="middle" '
                f'font-size="10" font-weight="600" fill="var(--accent)">{html.escape(edge_lbl)}</text>'
            )

    node_els: List[str] = []
    wrap_chars = max(18, int(node_w / 7.4))
    for nid in node_order:
        if nid not in coords:
            continue
        nx, ny = coords[nid]
        w_lines = wrap_svg_lines(nodes[nid], wrap_chars)
        node_els.append(
            f'<rect x="{nx:.1f}" y="{ny:.1f}" width="{node_w}" height="{node_h}" rx="7" '
            f'fill="var(--bg-elevated)" stroke="var(--border-strong)" stroke-width="1.3" />'
        )
        cx = nx + node_w / 2
        if len(w_lines) == 1:
            node_els.append(
                f'<text x="{cx:.1f}" y="{ny + node_h / 2 + 4:.1f}" text-anchor="middle" '
                f'font-size="11.5" font-weight="600" fill="var(--text)">{html.escape(w_lines[0])}</text>'
            )
        elif len(w_lines) == 2:
            node_els.append(
                f'<text x="{cx:.1f}" y="{ny + node_h / 2 - 4:.1f}" text-anchor="middle" '
                f'font-size="11.2" font-weight="600" fill="var(--text)">{html.escape(w_lines[0])}</text>'
                f'<text x="{cx:.1f}" y="{ny + node_h / 2 + 12:.1f}" text-anchor="middle" '
                f'font-size="10.6" fill="var(--text-muted)">{html.escape(w_lines[1])}</text>'
            )
        else:
            node_els.append(
                f'<text x="{cx:.1f}" y="{ny + 16:.1f}" text-anchor="middle" '
                f'font-size="10.5" font-weight="600" fill="var(--text)">{html.escape(w_lines[0])}</text>'
                f'<text x="{cx:.1f}" y="{ny + 30:.1f}" text-anchor="middle" '
                f'font-size="10.2" fill="var(--text-muted)">{html.escape(w_lines[1])}</text>'
                f'<text x="{cx:.1f}" y="{ny + 43:.1f}" text-anchor="middle" '
                f'font-size="10.2" fill="var(--text-muted)">{html.escape(w_lines[2])}</text>'
            )

    svg = (
        f'<svg viewBox="0 0 {width} {height}" width="{width}" height="{height}" role="img" aria-label="Architecture diagram">'
        '<defs><marker id="flow-arrow" viewBox="0 0 10 10" refX="8" refY="5" markerWidth="6.5" markerHeight="6.5" orient="auto-start-reverse">'
        '<path d="M 0 1.5 L 9 5 L 0 8.5 z" fill="var(--accent)" /></marker></defs>'
        + "".join(sg_boxes)
        + "".join(edge_els)
        + "".join(node_els)
        + "".join(edge_label_els)
        + "</svg>"
    )
    return f'<figure class="svg-figure"><div class="code-bar"><span>Architecture Figure</span></div><div class="svg-wrap">{svg}</div></figure>'


def render_mermaid_svg(src: str) -> str:
    lines = [ln.strip() for ln in src.strip().splitlines() if ln.strip()]
    if not lines:
        return ""
    if lines[0].startswith("sequenceDiagram"):
        return render_sequence_svg(lines)
    return render_flowchart_svg(src, lines)


def lang_label(lang: str) -> str:
    return {
        "flix": "Flix",
        "bash": "Terminal",
        "sh": "Terminal",
        "text": "Architecture / Layout",
        "toml": "flix.toml",
        "sql": "SQL",
        "json": "JSON",
    }.get(lang.lower(), lang or "Code")


def parse_markdown_chapter(md_path: Path) -> Tuple[str, Optional[str], int, List[Tuple[str, str]]]:
    """Returns (rendered_body_html, epigraph_html, read_minutes, [(anchor_id, h2_plain_title), ...])."""
    full_text = md_path.read_text(encoding="utf-8")
    read_mins = estimate_reading_minutes(full_text)
    raw_lines = full_text.splitlines()

    filtered: List[str] = []
    for idx, ln in enumerate(raw_lines):
        stripped = ln.strip()
        if (idx <= 3 or idx >= len(raw_lines) - 4) and (
            "Table of Contents](README.md)" in stripped
            or (stripped.startswith("*Part ") and stripped.endswith("*"))
        ):
            continue
        filtered.append(ln)

    out: List[str] = []
    toc: List[Tuple[str, str]] = []
    used_ids: Dict[str, int] = {}
    epigraph_html: Optional[str] = None
    seen_h1 = False
    seen_body_after_h1 = False
    first_h2 = True
    i = 0
    n = len(filtered)

    while i < n:
        line = filtered[i]
        stripped = line.strip()

        if not stripped:
            i += 1
            continue

        if re.fullmatch(r"-{3,}", stripped):
            i += 1
            continue

        if stripped.startswith("# "):
            seen_h1 = True
            i += 1
            continue

        # Opening epigraph blockquote immediately after # H1 (not a [!...] alert)
        if seen_h1 and not seen_body_after_h1 and stripped.startswith(">") and not re.match(r"^>\s*\[!", stripped):
            eq_lines: List[str] = []
            while i < n and filtered[i].strip().startswith(">"):
                eq_lines.append(re.sub(r"^>\s?", "", filtered[i].strip()))
                i += 1
            raw_eq = " ".join(s for s in eq_lines if s)
            # Strip outer italic asterisks if the entire epigraph was italicized in Markdown
            if raw_eq.startswith("*") and raw_eq.endswith("*") and not raw_eq.startswith("**"):
                raw_eq = raw_eq[1:-1]
            epigraph_html = render_inline(raw_eq, md_path)
            seen_body_after_h1 = True
            continue

        seen_body_after_h1 = True

        if stripped.startswith("## "):
            raw_h2 = stripped[3:].strip()
            base_id = slugify_heading(raw_h2)
            cnt = used_ids.get(base_id, 0)
            used_ids[base_id] = cnt + 1
            hid = base_id if cnt == 0 else f"{base_id}-{cnt + 1}"
            plain_toc = re.sub(r"`([^`]+)`", r"\1", raw_h2)
            toc.append((hid, plain_toc))
            style = ' style="margin-top:0;border-top:none;padding-top:0;"' if first_h2 else ""
            first_h2 = False
            out.append(f'<h2 id="{hid}"{style}>{render_inline(raw_h2, md_path)}</h2>')
            i += 1
            continue

        if stripped.startswith("### "):
            raw_h3 = stripped[4:].strip()
            out.append(f"<h3>{render_inline(raw_h3, md_path)}</h3>")
            i += 1
            continue

        if stripped.startswith("```"):
            lang = stripped[3:].strip()
            code_lines: List[str] = []
            i += 1
            while i < n and not filtered[i].strip().startswith("```"):
                code_lines.append(filtered[i])
                i += 1
            i += 1
            code_raw = "\n".join(code_lines)
            if lang == "mermaid":
                out.append(render_mermaid_svg(code_raw))
            else:
                cls_attr = ' class="language-flix"' if lang == "flix" else ""
                out.append(
                    f'<div class="code-card"><div class="code-bar"><span>{html.escape(lang_label(lang))}</span></div>'
                    f"<pre><code{cls_attr}>{html.escape(code_raw)}</code></pre></div>"
                )
            continue

        # Blockquote / Semantic Engineering Aside
        if stripped.startswith(">"):
            q_lines: List[str] = []
            while i < n and filtered[i].strip().startswith(">"):
                q_lines.append(re.sub(r"^>\s?", "", filtered[i].strip()))
                i += 1
            first_q = q_lines[0] if q_lines else ""
            m_alert = re.match(r"^\[!(NOTE|TIP|IMPORTANT|WARNING|CAUTION)\]\s*(.*)$", first_q)
            if m_alert:
                kind = m_alert.group(1)
                aside_cls, aside_lbl = ASIDE_META[kind]
                rest_lines = ([m_alert.group(2)] if m_alert.group(2) else []) + q_lines[1:]
                # Split paragraphs on blank lines inside the aside
                paras: List[List[str]] = []
                cur_p: List[str] = []
                for rl in rest_lines:
                    if not rl.strip():
                        if cur_p:
                            paras.append(cur_p)
                            cur_p = []
                    else:
                        cur_p.append(rl.strip())
                if cur_p:
                    paras.append(cur_p)
                p_html = "".join(f"<p>{render_inline(' '.join(p), md_path)}</p>" for p in paras)
                out.append(
                    f'<aside class="aside-box {aside_cls}"><span class="aside-label">{html.escape(aside_lbl)}</span>'
                    f"{p_html}</aside>"
                )
            else:
                body_txt = " ".join(s for s in q_lines if s)
                out.append(f'<blockquote class="book-epigraph">{render_inline(body_txt, md_path)}</blockquote>')
            continue

        if stripped.startswith("|") and i + 1 < n and re.match(r"^\|\s*[-:]+", filtered[i + 1].strip()):
            headers = split_table_row(stripped)
            i += 2
            rows_html: List[str] = []
            while i < n and filtered[i].strip().startswith("|"):
                cells = split_table_row(filtered[i])
                tds = "".join(f"<td>{render_inline(c, md_path)}</td>" for c in cells)
                rows_html.append(f"<tr>{tds}</tr>")
                i += 1
            ths = "".join(f"<th>{render_inline(h, md_path)}</th>" for h in headers)
            out.append(
                f'<table class="data-table"><thead><tr>{ths}</tr></thead>'
                f'<tbody>{"".join(rows_html)}</tbody></table>'
            )
            continue

        if re.match(r"^[-*]\s+", stripped):
            items: List[str] = []
            while i < n and re.match(r"^\s*[-*]\s+", filtered[i]):
                item_txt = re.sub(r"^\s*[-*]\s+", "", filtered[i]).strip()
                i += 1
                while i < n and filtered[i].startswith("  ") and not re.match(r"^\s*[-*]\s+", filtered[i]):
                    item_txt += " " + filtered[i].strip()
                    i += 1
                items.append(f"<li>{render_inline(item_txt, md_path)}</li>")
            out.append(f'<ul>{"".join(items)}</ul>')
            continue

        if re.match(r"^\d+\.\s+", stripped):
            items = []
            while i < n and re.match(r"^\s*\d+\.\s+", filtered[i]):
                item_txt = re.sub(r"^\s*\d+\.\s+", "", filtered[i]).strip()
                i += 1
                while i < n and filtered[i].startswith("   ") and not re.match(r"^\s*\d+\.\s+", filtered[i]):
                    item_txt += " " + filtered[i].strip()
                    i += 1
                items.append(f"<li>{render_inline(item_txt, md_path)}</li>")
            out.append(f'<ol>{"".join(items)}</ol>')
            continue

        para_lines = [stripped]
        i += 1
        while i < n:
            nxt = filtered[i].strip()
            if (
                not nxt
                or nxt.startswith(("#", "```", ">", "|"))
                or re.fullmatch(r"-{3,}", nxt)
                or re.match(r"^([-*]|\d+\.)\s+", nxt)
            ):
                break
            para_lines.append(nxt)
            i += 1
        out.append(f'<p>{render_inline(" ".join(para_lines), md_path)}</p>')

    return "\n        ".join(out), epigraph_html, read_mins, toc


def render_shell_header(rel_prefix: str = "../") -> str:
    return f"""  <header class="site-header">
    <div class="container nav-inner">
      <a class="brand" href="{rel_prefix}index.html">
        <span>Weft</span>
        <span class="brand-version">{WEFT_VERSION}</span>
      </a>
      <nav id="nav-links" class="nav-links" aria-label="Main navigation">
        <a href="{rel_prefix}rationale.html">Rationale</a>
        <a href="{rel_prefix}getting-started.html">Getting Started</a>
        <a href="{rel_prefix}guides.html">Guides</a>
        <a class="active" href="index.html">Book</a>
        <a href="{rel_prefix}examples.html">Examples</a>
      </nav>
      <div class="nav-actions">
        <button id="theme-toggle" class="icon-btn" type="button">Dark</button>
        <a class="icon-btn" href="https://github.com/dpraburaj/weft" target="_blank" rel="noopener">GitHub</a>
        <button id="mobile-menu-btn" class="icon-btn mobile-menu-btn" type="button" aria-label="Toggle menu">Menu</button>
      </div>
    </div>
  </header>"""


def render_shell_footer(rel_prefix: str = "../") -> str:
    return f"""  <footer class="site-footer">
    <div class="container footer-inner">
      <div>Weft {WEFT_VERSION} · Apache 2.0</div>
      <div class="footer-links">
        <a href="{rel_prefix}index.html">Home</a>
        <a href="{rel_prefix}rationale.html">Rationale</a>
        <a href="{rel_prefix}getting-started.html">Getting Started</a>
        <a href="{rel_prefix}guides.html">Guides</a>
        <a href="index.html">Book</a>
        <a href="{rel_prefix}examples.html">Examples</a>
        <a href="https://github.com/dpraburaj/weft" target="_blank" rel="noopener">GitHub</a>
      </div>
    </div>
  </footer>"""


def render_chapter_html(
    idx: int,
    ch: ChapterMeta,
    body_html: str,
    epigraph_html: Optional[str],
    read_mins: int,
    toc: List[Tuple[str, str]],
) -> str:
    prev_ch: Optional[ChapterMeta] = CHAPTERS[idx - 1] if idx > 0 else None
    next_ch: Optional[ChapterMeta] = CHAPTERS[idx + 1] if idx + 1 < len(CHAPTERS) else None

    toc_items = "\n".join(f'          <li><a href="#{hid}">{html.escape(lbl)}</a></li>' for hid, lbl in toc)

    part_groups: List[str] = []
    seen_parts: List[str] = []
    for c in CHAPTERS:
        if c.part_num not in seen_parts:
            seen_parts.append(c.part_num)
    for p_num in seen_parts:
        p_items = "\n".join(
            f'            <li><a{" class=\"current\"" if c.slug == ch.slug else ""} href="{c.slug}.html">{c.num} · {html.escape(c.title)}</a></li>'
            for c in CHAPTERS
            if c.part_num == p_num
        )
        part_groups.append(
            f"""        <div class="book-nav-group">
          <span class="book-nav-part">{html.escape(p_num)}</span>
          <ul>
{p_items}
          </ul>
        </div>"""
        )
    grouped_series_html = "\n".join(part_groups)

    prev_href = f"{prev_ch.slug}.html" if prev_ch else "index.html"
    next_href = f"{next_ch.slug}.html" if next_ch else "index.html"

    if prev_ch:
        prev_link = f"""          <a id="book-prev" href="{prev_href}">
            <small>← Previous · Chapter {prev_ch.num}</small>
            <span>{html.escape(prev_ch.title)}</span>
          </a>"""
    else:
        prev_link = """          <a id="book-prev" href="index.html">
            <small>← Book Overview</small>
            <span>Table of Contents</span>
          </a>"""

    if next_ch:
        next_link = f"""          <a id="book-next" class="pager-next" href="{next_href}">
            <small>Next · Chapter {next_ch.num} →</small>
            <span>{html.escape(next_ch.title)}</span>
          </a>"""
    else:
        next_link = """          <a id="book-next" class="pager-next" href="index.html">
            <small>Completed · All 14 Chapters →</small>
            <span>Back to Book Overview</span>
          </a>"""

    epigraph_block = (
        f'\n      <blockquote class="book-epigraph">{epigraph_html}</blockquote>' if epigraph_html else ""
    )

    return f"""<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="UTF-8">
  <meta name="viewport" content="width=device-width, initial-scale=1.0">
  <title>{ch.num} · {html.escape(ch.title)} | Zero to Production with Flix &amp; Weft</title>
  <meta name="description" content="{html.escape(ch.summary, quote=True)}">
  <link rel="icon" type="image/png" href="../favicon.png">
  <link rel="stylesheet" href="../styles.css">
  <script src="../site.js" defer></script>
</head>
<body class="book-chapter">
{render_shell_header("../")}

  <main class="container">
    <div class="book-layout">
      <aside class="docs-toc book-sidebar guide-series" aria-label="Book chapters" style="margin-top:0;padding-top:0;border-top:none">
        <div class="book-nav-top">
          <a href="index.html">← Book Overview</a>
          <span>·</span>
          <a href="print.html">Print / PDF</a>
        </div>
{grouped_series_html}
      </aside>

      <article class="book-prose">
        <div class="book-header">
          <div class="book-meta-bar">
            <span class="guide-kicker" style="margin-bottom:0">{html.escape(ch.part_num)} · Chapter {ch.num} of 14</span>
            <span class="book-read-time">· ~{read_mins} min read</span>
          </div>
          <h1>{html.escape(ch.title)}</h1>
          <p class="lead" style="margin-bottom:0">{html.escape(ch.summary)}</p>{epigraph_block}
        </div>

        {body_html}

        <nav class="guide-pager" aria-label="Chapter navigation">
{prev_link}
{next_link}
        </nav>
      </article>

      <aside class="docs-toc book-outline" aria-label="On this page">
        <h4>On this page</h4>
        <ul>
{toc_items}
        </ul>
      </aside>
    </div>
  </main>

{render_shell_footer("../")}
  <script>
    document.addEventListener("keydown", (e) => {{
      if (e.altKey || e.ctrlKey || e.metaKey || e.shiftKey) return;
      const tag = (e.target && e.target.tagName) || "";
      if (tag === "INPUT" || tag === "TEXTAREA" || tag === "SELECT") return;
      if (e.key === "ArrowLeft") {{ const a = document.getElementById("book-prev"); if (a) window.location.href = a.href; }}
      if (e.key === "ArrowRight") {{ const a = document.getElementById("book-next"); if (a) window.location.href = a.href; }}
    }});
  </script>
</body>
</html>
"""


def render_index_html(read_times: Dict[str, int]) -> str:
    parts_order: List[Tuple[str, str]] = []
    for ch in CHAPTERS:
        key = (ch.part_num, ch.part_title)
        if key not in parts_order:
            parts_order.append(key)

    total_mins = sum(read_times.values())
    sections: List[str] = []
    for p_label, p_title in parts_order:
        rows = "\n".join(
            f"""        <a class="guide-row" href="{c.slug}.html">
          <span class="guide-num">{c.num}</span>
          <div>
            <h3>{html.escape(c.title)} <span class="book-read-time" style="font-weight:400">· {read_times.get(c.num, 8)} min</span></h3>
            <p>{html.escape(c.summary)}</p>
          </div>
        </a>"""
            for c in CHAPTERS
            if c.part_num == p_label
        )
        sections.append(
            f"""    <section class="guide-part">
      <div class="guide-part-head">
        <span class="guide-part-label">{html.escape(p_label)}</span>
        <h2>{html.escape(p_title)}</h2>
      </div>
      <div class="book-list-grid">
{rows}
      </div>
    </section>"""
        )

    joined_sections = "\n\n".join(sections)
    return f"""<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="UTF-8">
  <meta name="viewport" content="width=device-width, initial-scale=1.0">
  <title>Zero to Production with Flix &amp; Weft | The Weft Book</title>
  <meta name="description" content="A 14-chapter software engineering book on building, verifying, and operating algebraic-effect web systems in Flix 0.82.3 and Weft {WEFT_VERSION}.">
  <link rel="icon" type="image/png" href="../favicon.png">
  <link rel="stylesheet" href="../styles.css">
  <script src="../site.js" defer></script>
</head>
<body>
{render_shell_header("../")}

  <main class="container">
    <div class="book-header">
      <div class="book-meta-bar">
        <span class="guide-kicker" style="margin-bottom:0">The Weft Book · 14 Chapters · ~{total_mins} Min Total</span>
      </div>
      <h1>Zero to Production with Flix &amp; Weft</h1>
      <p class="lead" style="margin-bottom:0">
        A first-principles engineering book on designing, verifying, and operating web systems with algebraic effects and virtual threads—walking from an empty directory to a multi-slice commerce platform whose end-to-end tests write the product specification.
      </p>
      <blockquote class="book-epigraph">
        Complexity in web software rarely comes from the problem domain itself. It comes from maintaining five drifted descriptions of the same boundary—and trusting tests that never touch the real seams.
      </blockquote>
    </div>

    <div class="meta-row">
      <span>Flix 0.82.3+</span>
      <span>Weft {WEFT_VERSION}</span>
      <span>JDK 21 Virtual Threads</span>
      <span>Companion App: book/app/</span>
      <span>58-Table Reference: examples/ecommerce/</span>
    </div>

    <aside class="aside-box aside-design">
      <span class="aside-label">Three Ways to Read</span>
      <p>
        Read chapter by chapter below (use <code>←</code> and <code>→</code> arrow keys to turn pages), open the <a href="print.html">Single-Page Print &amp; PDF Edition</a> for offline reading, or browse the Markdown source directly on <a href="{GITHUB_TREE_BASE}/book" target="_blank" rel="noopener">GitHub (<code>book/</code>)</a> alongside the CI-verified companion project in <a href="{GITHUB_TREE_BASE}/book/app" target="_blank" rel="noopener"><code>book/app/</code></a>. Need a quick single-file recipe instead? See the <a href="../guides.html">9-Guide Handbook</a>.
      </p>
    </aside>

{joined_sections}
  </main>

{render_shell_footer("../")}
</body>
</html>
"""


def render_print_html(rendered_chapters: List[Tuple[ChapterMeta, Optional[str], str]]) -> str:
    toc_links = "\n".join(
        f'      <li><a href="#chapter-{c.num}"><strong>{c.num}</strong> · {html.escape(c.title)}</a></li>'
        for c, _, _ in rendered_chapters
    )
    articles = "\n\n".join(
        f"""    <article id="chapter-{c.num}" class="print-chapter book-prose">
      <span class="guide-kicker">{html.escape(c.part_num)} · Chapter {c.num} of 14</span>
      <h1>{c.num} · {html.escape(c.title)}</h1>
      <p class="lead">{html.escape(c.summary)}</p>
      {f'<blockquote class="book-epigraph">{eq}</blockquote>' if eq else ''}
      <div style="margin-top:26px">
      {body}
      </div>
    </article>"""
        for c, eq, body in rendered_chapters
    )
    return f"""<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="UTF-8">
  <meta name="viewport" content="width=device-width, initial-scale=1.0">
  <title>Print Edition — Zero to Production with Flix &amp; Weft</title>
  <link rel="icon" type="image/png" href="../favicon.png">
  <link rel="stylesheet" href="../styles.css">
  <script src="../site.js" defer></script>
</head>
<body>
{render_shell_header("../")}

  <main class="container">
    <aside class="aside-box aside-design no-print">
      <span class="aside-label">Single-Page &amp; PDF Edition</span>
      <p>Use your browser's <strong>Print → Save as PDF</strong> (<code>Cmd+P</code> / <code>Ctrl+P</code>) for a cleanly paginated offline book, or <a href="index.html">return to the chapter-by-chapter web edition</a>.</p>
    </aside>

    <h1>Zero to Production with Flix &amp; Weft</h1>
    <p class="lead">Complete 14-Chapter Print Edition · Weft {WEFT_VERSION} · Flix 0.82.3</p>
    <ol>
{toc_links}
    </ol>

{articles}
  </main>

{render_shell_footer("../")}
</body>
</html>
"""


def build_all() -> Dict[Path, str]:
    verify_companion_app_anchors()
    outputs: Dict[Path, str] = {}
    rendered_for_print: List[Tuple[ChapterMeta, Optional[str], str]] = []
    read_times: Dict[str, int] = {}

    for idx, ch in enumerate(CHAPTERS):
        md_file = BOOK_SRC / f"{ch.slug}.md"
        if not md_file.is_file():
            raise FileNotFoundError(f"Missing chapter Markdown file: {md_file}")
        body_html, epigraph_html, read_mins, toc = parse_markdown_chapter(md_file)
        read_times[ch.num] = read_mins
        outputs[BOOK_OUT / f"{ch.slug}.html"] = render_chapter_html(
            idx, ch, body_html, epigraph_html, read_mins, toc
        )
        rendered_for_print.append((ch, epigraph_html, body_html))

    outputs[BOOK_OUT / "index.html"] = render_index_html(read_times)
    outputs[BOOK_OUT / "print.html"] = render_print_html(rendered_for_print)
    for out_path, html_content in outputs.items():
        if "\x00" in html_content or "@@WEFT_TOK_" in html_content:
            raise AssertionError(f"Unexpanded inline placeholder token in {out_path.name}")
        if 'href=\\"' in html_content or 'src=\\"' in html_content:
            raise AssertionError(f"Escaped HTML attribute quote in {out_path.name}")
        prose_only = re.sub(r"<(pre|code|script|style|svg)\b[^>]*>.*?</\1>", " ", html_content, flags=re.S)
        prose_text = re.sub(r"<[^>]+>", " ", prose_only)
        if "`" in prose_text:
            raise AssertionError(f"Unrendered backtick in prose of {out_path.name}")
        if "**" in prose_text:
            raise AssertionError(f"Unrendered ** in prose of {out_path.name}")
        if re.search(r"\\(?:mathcal|text|frac)\b", prose_text):
            raise AssertionError(f"Unrendered LaTeX command in prose of {out_path.name}")
    for top_doc in sorted((REPO_ROOT / "docs").glob("*.html")):
        top_html = top_doc.read_text(encoding="utf-8")
        if 'href=\\"' in top_html or 'src=\\"' in top_html:
            raise AssertionError(f"Escaped HTML attribute quote in docs/{top_doc.name}")
    return outputs


def main() -> int:
    global BOOK_OUT
    parser = argparse.ArgumentParser(
        description="Verify book/*.md links/anchors or build a local HTML preview in build/book-html/"
    )
    parser.add_argument(
        "--check",
        action="store_true",
        help="Verify all book/*.md chapters, links, Mermaid diagrams, and book/app/ anchors without writing HTML",
    )
    parser.add_argument(
        "--out-dir",
        type=Path,
        default=BOOK_OUT,
        help="Output directory for local HTML preview (default: build/book-html)",
    )
    args = parser.parse_args()
    BOOK_OUT = args.out_dir.resolve()

    outputs = build_all()
    if args.check:
        print(
            f"Book check OK: {len(CHAPTERS)} Markdown chapters in book/, {len(outputs)} rendered views, "
            "and all companion book/app/ anchors & links resolved."
        )
        return 0

    BOOK_OUT.mkdir(parents=True, exist_ok=True)
    for path, content in sorted(outputs.items()):
        path.write_text(content, encoding="utf-8")
    print(f"Generated {len(outputs)} HTML preview pages in {BOOK_OUT}/")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
