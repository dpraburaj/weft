#!/usr/bin/env python3
"""
Builds the Publication-Grade Typeset PDF (and optional local offline HTML)
edition of "Under the Loom: The Architecture & Internals of Weft"
from `internals/*.md` into:
  - `internals/weft-internals.pdf` (via Typst)
  - optional local HTML preview in `build/internals-html/` (`--html` / `--html-dir`)

Features:
  - Zero third-party Python dependencies (uses standard library + local `typst` binary).
  - Compiles `mermaid` flowcharts (TD/LR, including subgraphs) and sequenceDiagrams
    into crisp vector <svg> figures: theme-adaptive (`var(--...)`) for dark/light Web HTML
    and high-contrast print-palette vector SVGs embedded natively in Typst PDF.
  - Maps GitHub-Flavored Markdown alerts into four maintainer callouts:
      [!NOTE]      -> Design Choice
      [!TIP]       -> Under the Hood
      [!IMPORTANT] -> Mainstream Comparison
      [!WARNING]   -> Maintainer Landmine
  - Validates every relative Markdown link AND every `src/Weft/...` path mentioned in
    prose or code spans so future maintainers know immediately if a file moves.
"""

from __future__ import annotations

import argparse
import html
import json
import math
import re
import shutil
import subprocess
import sys
import tempfile
import textwrap
from dataclasses import dataclass
from pathlib import Path
from typing import Dict, List, Optional, Tuple

REPO_ROOT = Path(__file__).resolve().parent.parent
INTERNALS_SRC = REPO_ROOT / "internals"
INTERNALS_OUT = REPO_ROOT / "build" / "internals-html"
PDF_FILENAME = "weft-internals.pdf"
GITHUB_BLOB_BASE = "https://github.com/dpraburaj/weft/blob/main"
GITHUB_TREE_BASE = "https://github.com/dpraburaj/weft/tree/main"
WEFT_VERSION = "v0.35.0"

BOOK_TITLE = "Under the Loom"
BOOK_SUBTITLE = "The Architecture & Internals of Weft"
BOOK_TAGLINE = (
    "A Maintainer's Field Manual on Algebraic Effects, Virtual Threads, "
    "and Single-Truth Web Engineering in Flix"
)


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
        "01",
        "01-the-physics-of-the-loom",
        "Part I · Bedrock",
        "Language Physics, JVM Bridges & The Network Edge",
        "The Physics of the Loom: Capability Algebra & Virtual Threads",
        "The 23-line core (Handler, App, JobHandler), why IntoResponse + HttpError/ValidationError beat nested Result towers, why Boolean effect rows + JDK 21 virtual threads are multiplicative, the six-layer src/Weft/ dependency DAG, and a detailed trade-off matrix against six mainstream stacks.",
    ),
    ChapterMeta(
        "02",
        "02-speaking-jvm-from-flix",
        "Part I · Bedrock",
        "Language Physics, JVM Bridges & The Network Edge",
        "Speaking JVM from Flix: Representation Patterns, Regions & Escape Hatches",
        "Single-case record enums (Request, Response, Headers, Body, Url), the strict taxonomy of checked_ecast, checked_cast, and unchecked_cast, lexical region rc purity vs. Global refs, SyncCell dual-mode state machines, Java def $run bridges, and the 64 KiB applyFrame bytecode limit.",
    ),
    ChapterMeta(
        "03",
        "03-inside-weft-server",
        "Part I · Bedrock",
        "Language Physics, JVM Bridges & The Network Edge",
        "Inside Weft.Server: Undertow XNIO Event Loops, Slowloris Deadlines & Graceful Drain",
        "Hopping off XNIO selectors onto virtual threads, why MAX_ENTITY_SIZE is -1L, Content-Length fast rejection, monotonic System.nanoTime() Slow-POST channel reads, HTTP/1.1 keep-alive smuggling defense, runWithTimeout (504), mid-stream truncation safety, and the JulLogger WeakReference GC fence.",
    ),
    ChapterMeta(
        "04",
        "04-streaming-multipart-static-and-hot-tls",
        "Part I · Bedrock",
        "Language Physics, JVM Bridges & The Network Edge",
        "Streaming Files, Multipart Boundaries, Byte Ranges & Hot-Reloading TLS",
        "RequestStream path normalization & .tmp cleanup across abandoned continuations, pure binary RFC 7578 Multipart boundary scanning, StaticFiles strong FNV-1a64 vs. zero-byte 304 weak ETags, FileChannel ByteRange (206/416) media seeking, 64 MiB zip-bomb shields, and TlsLoader's ASN.1 DER PKCS#1 wrapper + generation-pinned JSSE hot reload.",
    ),
    ChapterMeta(
        "05",
        "05-realtime-websockets-pubsub-and-sse",
        "Part I · Bedrock",
        "Language Physics, JVM Bridges & The Network Edge",
        "Real-Time Protocols: WebSocket Actor Trampolines, Typed PubSub & Server-Sent Events",
        "Cross-Site WebSocket Hijacking (Origin) defense, UndertowWs's lock-free per-connection actor mailbox, strict onOpen -> onMessage* -> onClose FIFO ordering, XNIO off-heap PooledByteBuffer.free(), zero-socket testExchange, Codec-backed PubSub.Topic[m] with empty-topic GC, and CRLF-hardened SseEvent framing.",
    ),
    ChapterMeta(
        "06",
        "06-effect-accumulating-radix-router",
        "Part II · Request Flow & Wire Contracts",
        "Routing, Unified Codecs, Endpoints & Hypermedia",
        "The Effect-Accumulating Radix Router, Accept Negotiation & Scoped Middleware",
        "Reversed O(1) build lists vs. immutable TrieNode[ef], keeping Boolean effect unification O(1) at 25+ effects with Router.widen + Router.concat, multi-name :param lists & suffix-bearing *wildcards, the 4-state MatchOutcome backtracking lattice (405 Allow), RFC 9110 Accept q=0 exclusions, and strict 3-way Cors preflights.",
    ),
    ChapterMeta(
        "07",
        "07-inside-codec-and-gen",
        "Part II · Request Flow & Wire Contracts",
        "Routing, Unified Codecs, Endpoints & Hypermedia",
        "Ten Projections from One Value: Inside Weft.Codec & Codec.Gen",
        "Why macro-free reified value records beat scattered traits, why wire Codec and storage TableCodec stay separate, curried applicative type-peeling (ObjCodec[whole, ctor]), non-short-circuiting Validate 422 accumulation, SplitMix64 idx * 131 field salting, 25% boundary-biased generators, and one-fault negative splicing.",
    ),
    ChapterMeta(
        "08",
        "08-endpoints-form-pivot-formview-and-openapi",
        "Part II · Request Flow & Wire Contracts",
        "Routing, Unified Codecs, Endpoints & Hypermedia",
        "Typed Endpoints, HTML Form Pivots, Accessible FormView & OpenAPI 3.1",
        "Codec/Form.flix using Json as the universal pivot for URL-encoded forms & query multi-maps, the hidden-false + List.last checkbox protocol, self-filtering invalidFormExamples, WCAG-accessible FormView auto-rendering & password wiping, Endpoint reverse URLs & EndpointMeta type erasure, and OpenApi 3.1 $ref hoisting.",
    ),
    ChapterMeta(
        "09",
        "09-view-engine-and-progressive-htmx",
        "Part II · Request Flow & Wire Contracts",
        "Routing, Unified Codecs, Endpoints & Hypermedia",
        "XSS-Safe Hypermedia (Weft.View) & Progressive Htmx Architecture",
        "Unifying attributes and DOM children in a single Vector[View], two-pass class merging & Frag attribute lifting, four-layer context-sensitive XSS neutralization (javascript:/data: URLs & </script breakouts), Htmx.wantsFragment (HX-Boosted & HX-History-Restore-Request), and Vary: HX-Request cache safety.",
    ),
    ChapterMeta(
        "10",
        "10-cookies-sessions-and-csrf",
        "Part III · Identity & Edge Security",
        "Cryptographic Sessions, Stateless Tokens, Safe Filesystems & Rate Limiting",
        "Cryptographic Cookies, Lazy Sessions, Fixation Rotation & Dual-Layer CSRF",
        "Purpose-prefixed length-delimited HMAC cookies defeating cross-cookie replay, RFC 6265 first-wins cookie parsing defeating subdomain cookie tossing, PBKDF2 600k hashing & 5M-iteration CPU DoS caps, lazy sessions, zero-downtime key rotation, logout anti-resurrection (UPDATE/SET XX), and Sec-Fetch-Site + Origin: null + token CSRF.",
    ),
    ChapterMeta(
        "11",
        "11-jwt-oauth2-safefs-and-ratelimiter",
        "Part III · Identity & Edge Security",
        "Cryptographic Sessions, Stateless Tokens, Safe Filesystems & Rate Limiting",
        "Stateless Identity (Auth, Jwt, OAuth2/OIDC), SafeFs & Anti-Eviction Rate Limiting",
        "Auth vs. OptionalAuth in effect rows, algorithm-pinned Jwt verifiers, strict non-malleable Base64URL pad-bit checks, RSA/Ed25519 JWK hygiene & 30s JWKS cooldowns, OIDC PKCE S256 & multi-audience azp checks, 5-layer SafeFs NOFOLLOW_LINKS ancestor symlink defense, and right-to-left CIDR X-Forwarded-For (::ffff: normalization).",
    ),
    ChapterMeta(
        "12",
        "12-connection-pools-sqlite-wal-and-savepoints",
        "Part IV · Persistence, Schema Truth & Wire Drivers",
        "Connection Pooling, SQL ASTs, Schema Diffing, Outbox Workers & Zero-Jar Drivers",
        "Virtual-Thread Connection Pooling, Dual-Pool SQLite WAL & Savepoint Virtualization",
        "Why eff Db returns Result across the handler boundary and raises DbError at the call site, SQLSTATE classification, Row dual map+positional storage, ConnectionPool fair Semaphore + LIFO hot head / cold tail + 30s isValid caching + idempotent release, SQLite WAL's locked writer + parallel query_only reader pool, and Postgres %3F URL injection defense.",
    ),
    ChapterMeta(
        "13",
        "13-inside-weft-sql-ast-and-pagination",
        "Part IV · Persistence, Schema Truth & Wire Drivers",
        "Connection Pooling, SQL ASTs, Schema Diffing, Outbox Workers & Zero-Jar Drivers",
        "Inside Weft.Sql.*: Injection-Proof Relational ASTs, CTEs, Windows & Keyset Pagination",
        "Co-located Expr(String, List[SqlValue]) parameter alignment, Col.eq(..., None) -> IS NULL, empty IN (), LIKE escaping, tautology-guarded executeSafe, Postgres JSONB jsonb_exists vs. JDBC ? collisions, WITH RECURSIVE CTEs, UNION branch wrapping, SQLite LIMIT -1 OFFSET ?, CTE-lifting toCountSql, and overflow-safe O(1) composite keyset pagination.",
    ),
    ChapterMeta(
        "14",
        "14-tablecodec-schema-diff-and-migrations",
        "Part IV · Persistence, Schema Truth & Wire Drivers",
        "Connection Pooling, SQL ASTs, Schema Diffing, Outbox Workers & Zero-Jar Drivers",
        "TableCodec, Live Catalog Introspection, Schema.diff & Zero-Downtime Migrations",
        "TableCodec curried TableBuilder (encodeAll vs. encodeNew auto-increment filtering), live SQLite (PRAGMA PK nullability & origin == 'c') and PostgreSQL (information_schema & pg_indexes minus pg_constraint) introspection, two-way verifyAllStrict, Kahn BFS FK sorting in Schema.diffSpecs, 6 zero-downtime lints, and Migration's nested BEGIN/CASE lexer.",
    ),
    ChapterMeta(
        "15",
        "15-transactional-outbox-workers-and-scheduler",
        "Part IV · Persistence, Schema Truth & Wire Drivers",
        "Connection Pooling, SQL ASTs, Schema Diffing, Outbox Workers & Zero-Jar Drivers",
        "Transactional Outbox, Attempt-Fenced Workers, JobContract & Cluster Scheduler",
        "Eliminating dual writes over ambient Db savepoints, active-only partial unique index idx_weft_jobs_unique_active + savepoint race recovery, Postgres FOR UPDATE SKIP LOCKED vs. SQLite 16-try CAS, Kleppmann attempt fencing (AND attempts = ?) against zombie workers, JobContract erasure, W3C traceparent stitching, WorkerHandle draining, and POSIX UTC cron.",
    ),
    ChapterMeta(
        "16",
        "16-redis-resp2-sigv4-s3-httpclient-mailer-env",
        "Part IV · Persistence, Schema Truth & Wire Drivers",
        "Connection Pooling, SQL ASTs, Schema Diffing, Outbox Workers & Zero-Jar Drivers",
        "Zero-Dependency Wire Drivers: Hardened Redis RESP2, SigV4 S3, HttpClient, Mailer & Env",
        "Single-syscall UTF-8 RESP2 writes, 5-bound DoS-hardened RESP2 reads (8 KiB chunked bulk payloads & tree-wide remainingNodes budget), SSLSocket HTTPS SAN checks, Lua atomic locks, pure {HttpClient, Clock} AWS SigV4 S3Storage, HttpClient SSRF guards & completed-future stream-leak cleanup, CRLF-validated Email/Mailer, and accumulating Env guards.",
    ),
    ChapterMeta(
        "17",
        "17-living-behaviors-pure-bridge-and-contract-fuzz",
        "Part V · Verification, Admin, CLI & Maintainer Craft",
        "Living Specifications, Sub-2ms Postgres Clusters, Closure Erasure & Solo Maintenance",
        "Living Specifications (Weft.Behavior), Virtual-Thread Pure Bridges & ContractFuzz",
        "Multiplexing story stages and assertions over Flix's Assert effect with zero IO or ThreadLocals, parallel-safe lexical RecordingState & recursive secret redaction, line-by-line anatomy of BehaviorRunner.bridgePureApp's virtual-thread rendezvous queues & 50ms crash polls, zero-JS BehaviorUi, TestSession HTML CSRF lexing, and 3-pass ContractFuzz.",
    ),
    ChapterMeta(
        "18",
        "18-sub-2ms-postgres-testing-pgtestserver-and-dbtest",
        "Part V · Verification, Admin, CLI & Maintainer Craft",
        "Living Specifications, Sub-2ms Postgres Clusters, Closure Erasure & Solo Maintenance",
        "Sub-2ms Real PostgreSQL Testing: Inside PgTestServer & DbTest",
        "Why Testcontainers + TRUNCATE stalls at 150 tests, System.getProperties() per-JVM cluster coordination, macOS 104-byte Unix socket path limits, fsync=off ephemeral pg_ctl tuning, SHA-256 template DBs & STRATEGY = FILE_COPY, lock-free ConcurrentLinkedQueue warm rollback pools, SAVEPOINT _weft_stmt 25P02 shields, and <0.3ms dirty-only pg_sequences resets.",
    ),
    ChapterMeta(
        "19",
        "19-existential-free-admin-tracing-metrics-health",
        "Part V · Verification, Admin, CLI & Maintainer Craft",
        "Living Specifications, Sub-2ms Postgres Clusters, Closure Erasure & Solo Maintenance",
        "Existential-Free Weft.Admin, Zero-Touch Tracing, Bounded Metrics & Health",
        "Four-boundary closure erasure in a language without existentials or trait objects, TableResource quoted SQL & self-excluding facet counts, withRowScope post-write rollback & bulk IDOR defense, dual-layer optimistic locking, redacted audit diffs, DDE-safe CSV export, Ops panels, re-performing Tracing interceptors, CAS-bounded Metrics, and Health draining.",
    ),
    ChapterMeta(
        "20",
        "20-weft-cli-and-solo-maintainer-playbook",
        "Part V · Verification, Admin, CLI & Maintainer Craft",
        "Living Specifications, Sub-2ms Postgres Clusters, Closure Erasure & Solo Maintenance",
        "The bin/weft CLI & The Solo Maintainer's Survival Playbook",
        "Inside bin/weft (new multi-arch scaffolding & parent pub mod synthesis, dev watcher & os.killpg test-gated hot reload, migrate SQL linter, spec verifier), Algebraic Unwinding vs. JVM Throwable, the 4-Ring Middleware Ordering Law, the 25-Item Master Catalog of weird lines you must never delete, the Flix Compiler Error Decoder, and solo extension playbooks.",
    ),
]

CHAPTER_BY_MD = {f"{c.slug}.md": c for c in CHAPTERS}

ASIDE_META = {
    "NOTE": ("aside-design", "Design Choice"),
    "TIP": ("aside-hood", "Under the Hood"),
    "IMPORTANT": ("aside-tradeoff", "Key Invariant"),
    "WARNING": ("aside-failure", "Maintainer Landmine"),
    "CAUTION": ("aside-failure", "Maintainer Landmine"),
}

PRINT_SVG_VARS = {
    "var(--bg)": "#ffffff",
    "var(--bg-elevated)": "#ffffff",
    "var(--bg-subtle)": "#f3f5f9",
    "var(--text)": "#18181b",
    "var(--text-muted)": "#52525b",
    "var(--border-strong)": "#94a3b8",
    "var(--accent)": "#1d4ed8",
    "var(--ok)": "#15803d",
    "var(--ok-soft)": "#ecfdf3",
}


def verify_referenced_source_paths() -> None:
    """Ensures every referenced repo path, `.flix:line` range, and `Mod.sym` code reference matches `src/`."""
    pat = re.compile(r"\b((?:src/Weft|test|tools)/[A-Za-z0-9_./-]+\.(?:flix|py|sh))\b")
    line_ref_pat = re.compile(r"([A-Za-z0-9_/]+\.flix):(\d+)(?:-(\d+))?")
    hypothetical_examples = {"src/Weft/Db/Mysql.flix"}

    src_files = sorted((REPO_ROOT / "src").rglob("*.flix"))
    by_rel: Dict[str, int] = {}
    by_base: Dict[str, List[int]] = {}
    mod_defs: Dict[str, set] = {}

    for f in src_files:
        txt = f.read_text(encoding="utf-8")
        line_count = len(txt.splitlines())
        rel_posix = f.relative_to(REPO_ROOT).as_posix()
        by_rel[rel_posix] = line_count
        by_base.setdefault(f.name, []).append(line_count)

        mod_m = re.search(r"pub\s+mod\s+([A-Za-z0-9_.]+)", txt)
        mod_short = mod_m.group(1).split(".")[-1] if mod_m else f.stem
        syms = mod_defs.setdefault(mod_short, set())
        for sm in re.finditer(r"\b(?:def|enum|type\s+alias|eff|trait|case)\s+([A-Za-z0-9_]+)", txt):
            syms.add(sm.group(1))
        # Also index public enum constructors under the enum's own type name (e.g. `Schema.Nullable`)
        for em in re.finditer(r"\b(?:pub\s+)?enum\s+([A-Z][A-Za-z0-9_]*)[^{]*\{([^}]*)\}", txt, re.S):
            enum_name, enum_body = em.group(1), em.group(2)
            esyms = mod_defs.setdefault(enum_name, set())
            for cm in re.finditer(r"\bcase\s+([A-Za-z0-9_]+)", enum_body):
                esyms.add(cm.group(1))

    weft_mods = set(mod_defs.keys()) - {"Weft"}
    skip_mods = {
        "Result", "Option", "List", "Vector", "Map", "Set", "String", "Int32", "Int64",
        "Float64", "Array", "Ref", "Assert", "Clock", "StringBuilder", "RichString",
        "ToJson", "FromJson", "Objects", "Files", "System", "Integer", "JLong",
        "JBoolean", "JDouble", "ByteBuffer", "TimeUnit", "LinkOption", "UndertowOptions",
        "Options",
    }

    for md_file in sorted(INTERNALS_SRC.glob("*.md")):
        txt = md_file.read_text(encoding="utf-8")
        if re.search(r"\bpub\s+let\b", txt):
            raise AssertionError(f"Invalid Flix `pub let` syntax found in {md_file.name}")

        for m in pat.finditer(txt):
            rel = m.group(1)
            if rel == "tools/build-internals-book.py" or rel in hypothetical_examples:
                continue
            full = REPO_ROOT / rel
            if not full.exists():
                raise FileNotFoundError(
                    f"Referenced repo file '{rel}' in {md_file.name} does not exist at {full}"
                )

        for lm in line_ref_pat.finditer(txt):
            fname, s_str, e_str = lm.group(1), lm.group(2), lm.group(3)
            s_line = int(s_str)
            e_line = int(e_str) if e_str else s_line
            cands = [cnt for r, cnt in by_rel.items() if r.endswith(fname)]
            if not cands:
                cands = by_base.get(Path(fname).name, [])
            if not cands:
                raise FileNotFoundError(f"Unknown `.flix` file in line ref '{lm.group(0)}' ({md_file.name})")
            max_lines = max(cands)
            if s_line < 1 or e_line > max_lines or s_line > e_line:
                raise ValueError(
                    f"Out-of-bounds line range '{lm.group(0)}' in {md_file.name} (file has {max_lines} lines)"
                )

        for block in re.findall(r"```flix\n(.*?)```", txt, re.S):
            clean = re.sub(r"//.*", "", block)
            for sm in re.finditer(r"\b([A-Z][A-Za-z0-9_]*)\.([A-Za-z0-9_]+)\b", clean):
                mod_name, sym = sm.group(1), sm.group(2)
                if mod_name in skip_mods or mod_name not in weft_mods:
                    continue
                if sym not in mod_defs[mod_name]:
                    raise AssertionError(
                        f"Flix code block in {md_file.name} references unknown symbol `{mod_name}.{sym}`"
                    )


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


def resolve_link_html(href: str, source_md: Path) -> str:
    if href.startswith(("http://", "https://", "#", "mailto:")):
        return href
    anchor = ""
    path_part = href
    if "#" in href:
        path_part, frag = href.split("#", 1)
        anchor = f"#{frag}"
    # Strip optional `:line` suffix on source links like `../src/Weft/Server.flix:231`
    path_clean = re.sub(r":\d+(?:-\d+)?$", "", path_part)
    line_Match = re.search(r":(\d+)(?:-(\d+))?$", path_part)
    if line_Match and not anchor:
        if line_Match.group(2):
            anchor = f"#L{line_Match.group(1)}-L{line_Match.group(2)}"
        else:
            anchor = f"#L{line_Match.group(1)}"

    target = (source_md.parent / path_clean).resolve()
    if not target.exists() and not target.is_relative_to(INTERNALS_OUT.resolve()):
        raise FileNotFoundError(
            f"Broken link '{href}' in {source_md.relative_to(REPO_ROOT)} (resolved to {target})"
        )

    if target.parent == INTERNALS_SRC and target.suffix == ".md":
        if target.name == "README.md":
            return f"index.html{anchor}"
        if target.name in CHAPTER_BY_MD:
            return f"{CHAPTER_BY_MD[target.name].slug}.html{anchor}"
    if target in {(INTERNALS_OUT / PDF_FILENAME).resolve(), (INTERNALS_SRC / PDF_FILENAME).resolve()}:
        return PDF_FILENAME

    if target.parent == (REPO_ROOT / "book").resolve() and target.name == "README.md":
        return f"../book/index.html{anchor}"

    docs_dir = (REPO_ROOT / "docs").resolve()
    if target.is_relative_to(docs_dir):
        rel_docs = target.relative_to(docs_dir).as_posix()
        return f"../{rel_docs}{anchor}"

    if target.is_relative_to(REPO_ROOT):
        rel_repo = target.relative_to(REPO_ROOT).as_posix()
        base = GITHUB_TREE_BASE if target.is_dir() else GITHUB_BLOB_BASE
        return f"{base}/{rel_repo}{anchor}"

    return href


def resolve_link_pdf(href: str, source_md: Path) -> Tuple[str, str]:
    """Returns ('label', '<ch-04>') for internal PDF jumps or ('url', 'https://...') for external links."""
    if href.startswith(("http://", "https://", "mailto:")):
        return ("url", href)
    if href.startswith("#"):
        return ("url", f"{GITHUB_TREE_BASE}/internals")

    path_part = href.split("#", 1)[0]
    line_match = re.search(r":(\d+)(?:-(\d+))?$", path_part)
    path_clean = re.sub(r":\d+(?:-\d+)?$", "", path_part)
    line_anchor = ""
    if line_match:
        line_anchor = (
            f"#L{line_match.group(1)}-L{line_match.group(2)}"
            if line_match.group(2)
            else f"#L{line_match.group(1)}"
        )

    target = (source_md.parent / path_clean).resolve()
    if not target.exists() and not target.is_relative_to(INTERNALS_OUT.resolve()):
        raise FileNotFoundError(
            f"Broken link '{href}' in {source_md.relative_to(REPO_ROOT)} (resolved to {target})"
        )

    if target.parent == INTERNALS_SRC and target.suffix == ".md":
        if target.name == "README.md":
            return ("label", "book-toc")
        if target.name in CHAPTER_BY_MD:
            return ("label", f"ch-{CHAPTER_BY_MD[target.name].num}")

    if target.is_relative_to(REPO_ROOT):
        rel_repo = target.relative_to(REPO_ROOT).as_posix()
        base = GITHUB_TREE_BASE if target.is_dir() else GITHUB_BLOB_BASE
        return ("url", f"{base}/{rel_repo}{line_anchor}")

    return ("url", href)


def render_inline_html(text: str, source_md: Path) -> str:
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
        resolved = resolve_link_html(url_raw.strip(), source_md)
        label_html = render_inline_html(label_raw, source_md)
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
# Crash-Proof Markdown Inline -> Typst AST Renderer
# =============================================================================


def typ_str(s: str) -> str:
    """Renders an arbitrary plain string as a Typst string expression with zero markup escaping hazards."""
    if not s:
        return ""
    return f"#({json.dumps(s, ensure_ascii=False)})"


def insert_zwsp(code_str: str) -> str:
    s = re.sub(r"([./_:<(-])", "\\1\u200b", code_str)
    s = re.sub(r"([a-z0-9])([A-Z])", "\\1\u200b\\2", s)
    return s


def render_inline_typst(
    text: str,
    source_md: Path,
    _tokens: Optional[List[str]] = None,
    in_narrow_table: bool = False,
) -> str:
    tokens: List[str] = _tokens if _tokens is not None else []

    def stash(typ_frag: str) -> str:
        idx = len(tokens)
        tokens.append(typ_frag)
        return f"\x01T{idx}\x02"

    def repl_code(m: re.Match) -> str:
        code_body = (m.group(1) if m.group(1) is not None else m.group(2)).strip()
        if in_narrow_table:
            return stash(f"#tablecode({json.dumps(insert_zwsp(code_body), ensure_ascii=False)})")
        if len(code_body) > 34:
            return stash(f"#longinlinecode({json.dumps(insert_zwsp(code_body), ensure_ascii=False)})")
        return stash(f"#inlinecode({json.dumps(code_body, ensure_ascii=False)})")

    work = re.sub(r"``(.+?)``|`([^`]+)`", repl_code, text)

    def repl_link(m: re.Match) -> str:
        label_raw, url_raw = m.group(1), m.group(2)
        kind, dest = resolve_link_pdf(url_raw.strip(), source_md)
        inner = render_inline_typst(label_raw, source_md, tokens, in_narrow_table=in_narrow_table)
        if kind == "label":
            return stash(f"#link(<{dest}>)[#text(fill: rgb(\"#1d4ed8\"))[{inner}]]")
        return stash(f"#link({json.dumps(dest)})[#text(fill: rgb(\"#1d4ed8\"))[{inner}]]")

    work = re.sub(r"\[([^\]]+)\]\(([^)]+)\)", repl_link, work)

    def repl_bold(m: re.Match) -> str:
        return stash(f"#strong[{render_inline_typst_plain_or_tokens(m.group(1))}]")

    def repl_italic(m: re.Match) -> str:
        return stash(f"#emph[{render_inline_typst_plain_or_tokens(m.group(1))}]")

    def render_inline_typst_plain_or_tokens(seg: str) -> str:
        # Recursively handle nested italic inside bold if present
        s2 = re.sub(r"(?<!\*)\*([^*]+)\*(?!\*)", lambda m2: stash(f"#emph[{emit_chunks(m2.group(1))}]"), seg)
        return emit_chunks(s2)

    def emit_chunks(seg: str) -> str:
        parts = re.split(r"(\x01T\d+\x02)", seg)
        out_parts: List[str] = []
        for p in parts:
            if not p:
                continue
            m_tok = re.fullmatch(r"\x01T(\d+)\x02", p)
            if m_tok:
                out_parts.append(tokens[int(m_tok.group(1))])
            else:
                out_parts.append(typ_str(p))
        return "".join(out_parts)

    work = re.sub(r"\*\*(.+?)\*\*", repl_bold, work)
    work = re.sub(r"(?<!\*)\*([^*]+)\*(?!\*)", repl_italic, work)
    return emit_chunks(work)


# =============================================================================
# Vector <svg> Diagram Compiler (HTML Theme-Adaptive & Print-Ready Standalone)
# =============================================================================


def unescape_mermaid_label(s: str) -> str:
    # Protect literal escaped backslashes (\\r, \\n, \\\\) using placeholder \x00
    s = s.replace("\\\\", "\x00")
    s = s.replace('\\"', '"')
    s = s.replace("\\n", "\n")
    return s.replace("\x00", "\\")


def wrap_svg_lines(label: str, width: int = 26, max_lines: int = 5) -> List[str]:
    cleaned = re.sub(r"<br\s*/?>", "\n", label, flags=re.I)
    cleaned = unescape_mermaid_label(cleaned)
    explicit = cleaned.split("\n")
    lines: List[str] = []
    for part in explicit:
        wrapped = textwrap.wrap(part.strip(), width=width, break_long_words=False, break_on_hyphens=False)
        lines.extend(wrapped or [""])
    return lines[:max_lines] if lines else [""]


def unquote_mermaid(s: str) -> str:
    t = s.strip()
    if len(t) >= 2 and t[0] == '"' and t[-1] == '"':
        return t[1:-1].replace('\\"', '"').strip()
    return t


def render_sequence_svg_raw(lines: List[str]) -> str:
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
            ensure_p(mp.group(1), unquote_mermaid(mp.group(2)))
            continue
        mm = re.match(r"(\w+)\s*(--?>>\+?)\s*(\w+)\s*:\s*(.+)", ln)
        if mm:
            s_i = ensure_p(mm.group(1))
            d_i = ensure_p(mm.group(3))
            dashed = mm.group(2).startswith("--")
            ops.append(("msg", (s_i, d_i, dashed, unquote_mermaid(mm.group(4)))))
            continue
        mn = re.match(r"Note\s+over\s+([^:]+):\s*(.+)", ln)
        if mn:
            targets = [t.strip() for t in mn.group(1).split(",")]
            idxs = [ensure_p(t) for t in targets]
            ops.append(("note", (min(idxs), max(idxs), unquote_mermaid(mn.group(2)))))
            continue
        ma = re.match(r"(alt|else)\b\s*(.*)", ln)
        if ma:
            ops.append(("branch", (ma.group(1).upper(), unquote_mermaid(ma.group(2)))))
            continue
        if ln == "end":
            continue

    n_p = max(1, len(participants))
    col_w = 178
    pad_x = 104
    base_right = pad_x + (n_p - 1) * col_w + pad_x
    max_right = float(max(540, base_right))
    for kind, data in ops:
        if kind == "msg":
            s_i, d_i, _, msg = data
            if s_i == d_i and s_i < max(1, n_p - 1):
                est_r = pad_x + s_i * col_w + 16 + len(msg) * 6.2 + 24
                if est_r > max_right:
                    max_right = est_r
            elif s_i != d_i:
                est_w = len(msg) * 6.2 + 32
                if est_w > max_right:
                    max_right = est_w
    width = int(math.ceil(max_right))
    head_y = 22
    box_h = 42
    y = head_y + box_h + 28

    body_els: List[str] = []
    for kind, data in ops:
        if kind == "msg":
            s_i, d_i, dashed, msg = data
            x1 = pad_x + s_i * col_w
            x2 = pad_x + d_i * col_w
            dash_attr = ' stroke-dasharray="5,4"' if dashed else ""
            if s_i == d_i:
                loop_w = 38
                loop_h = 18
                if n_p > 1 and s_i == n_p - 1:
                    # Anchor label & loop to the LEFT of the rightmost lifeline so it never clips!
                    body_els.append(
                        f'<text x="{x1 - 8}" y="{y - 5}" text-anchor="end" font-size="10.8" '
                        f'fill="var(--text)">{html.escape(msg)}</text>'
                    )
                    body_els.append(
                        f'<path d="M {x1} {y} L {x1 - loop_w} {y} L {x1 - loop_w} {y + loop_h} L {x1 - 7} {y + loop_h}" '
                        f'fill="none" stroke="var(--accent)" stroke-width="1.6"{dash_attr} marker-end="url(#seq-arrow)" />'
                    )
                else:
                    body_els.append(
                        f'<text x="{x1 + 8}" y="{y - 5}" text-anchor="start" font-size="10.8" '
                        f'fill="var(--text)">{html.escape(msg)}</text>'
                    )
                    body_els.append(
                        f'<path d="M {x1} {y} L {x1 + loop_w} {y} L {x1 + loop_w} {y + loop_h} L {x1 + 7} {y + loop_h}" '
                        f'fill="none" stroke="var(--accent)" stroke-width="1.6"{dash_attr} marker-end="url(#seq-arrow)" />'
                    )
                y += 46
            else:
                mid = (x1 + x2) / 2
                est_half = len(msg) * 3.15
                mid_clamped = max(14.0 + est_half, min(float(width) - 14.0 - est_half, mid))
                dir_sign = 1 if x2 >= x1 else -1
                x2_adj = x2 - dir_sign * 7
                body_els.append(
                    f'<text x="{mid_clamped:.1f}" y="{y - 7}" text-anchor="middle" font-size="11" '
                    f'fill="var(--text)">{html.escape(msg)}</text>'
                )
                body_els.append(
                    f'<line x1="{x1}" y1="{y}" x2="{x2_adj}" y2="{y}" stroke="var(--accent)" '
                    f'stroke-width="1.6"{dash_attr} marker-end="url(#seq-arrow)" />'
                )
                y += 38
        elif kind == "note":
            i_min, i_max, txt = data
            min_w = max(160, int(len(txt) * 6.3 + 28))
            span_cx = (pad_x + i_min * col_w + pad_x + i_max * col_w) / 2
            span_w = max(min_w, (i_max - i_min) * col_w + 116)
            span_w = min(width - 28, span_w)
            nx1 = max(14, min(width - 14 - span_w, span_cx - span_w / 2))
            body_els.append(
                f'<rect x="{nx1:.1f}" y="{y - 14}" width="{span_w:.1f}" height="26" rx="4" '
                f'fill="var(--ok-soft)" stroke="var(--ok)" stroke-width="1" />'
            )
            body_els.append(
                f'<text x="{nx1 + span_w / 2:.1f}" y="{y + 3}" text-anchor="middle" font-size="10.8" '
                f'font-weight="600" fill="var(--ok)">{html.escape(txt)}</text>'
            )
            y += 34
        elif kind == "branch":
            kw, lbl = data
            bx = 18
            bw = width - 36
            tag_w = min(bw, max(180, int((len(kw) + len(lbl) + 5) * 6.5)))
            body_els.append(
                f'<line x1="{bx}" y1="{y - 10}" x2="{bx + bw}" y2="{y - 10}" '
                f'stroke="var(--border-strong)" stroke-dasharray="4,4" stroke-width="1" />'
            )
            body_els.append(
                f'<rect x="{bx}" y="{y - 10}" width="{tag_w}" height="19" rx="3" fill="var(--bg-subtle)" />'
            )
            body_els.append(
                f'<text x="{bx + 8}" y="{y + 3}" font-size="10.5" font-weight="700" '
                f'fill="var(--text-muted)">[{html.escape(kw)}] {html.escape(lbl)}</text>'
            )
            y += 28

    foot_y = y + 8
    height = foot_y + 18

    lifelines: List[str] = []
    boxes: List[str] = []
    for idx, (_, label) in enumerate(participants):
        cx = pad_x + idx * col_w
        lifelines.append(
            f'<line x1="{cx}" y1="{head_y + box_h}" x2="{cx}" y2="{foot_y}" '
            f'stroke="var(--border-strong)" stroke-dasharray="4,4" stroke-width="1.2" />'
        )
        w_lines = wrap_svg_lines(label, 19)
        boxes.append(
            f'<rect x="{cx - 74}" y="{head_y}" width="148" height="{box_h}" rx="6" '
            f'fill="var(--bg-elevated)" stroke="var(--border-strong)" stroke-width="1.3" />'
        )
        if len(w_lines) == 1:
            boxes.append(
                f'<text x="{cx}" y="{head_y + 24}" text-anchor="middle" font-size="11.2" '
                f'font-weight="600" fill="var(--text)">{html.escape(w_lines[0])}</text>'
            )
        else:
            boxes.append(
                f'<text x="{cx}" y="{head_y + 17}" text-anchor="middle" font-size="10.8" '
                f'font-weight="600" fill="var(--text)">{html.escape(w_lines[0])}</text>'
                f'<text x="{cx}" y="{head_y + 31}" text-anchor="middle" font-size="10.2" '
                f'fill="var(--text-muted)">{html.escape(w_lines[1])}</text>'
            )

    return (
        f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {width} {height}" width="{width}" height="{height}" '
        'font-family="Avenir Next, Helvetica Neue, Inter, sans-serif" role="img" aria-label="Sequence diagram">'
        '<defs><marker id="seq-arrow" viewBox="0 0 10 10" refX="8" refY="5" markerWidth="6.5" markerHeight="6.5" orient="auto-start-reverse">'
        '<path d="M 0 1.5 L 9 5 L 0 8.5 z" fill="var(--accent)" /></marker></defs>'
        + "".join(lifelines)
        + "".join(boxes)
        + "".join(body_els)
        + "</svg>"
    )


def render_flowchart_svg_raw(lines: List[str]) -> str:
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

    qstr = r'(?:\\.|[^"\\])+'
    node_decl_re = re.compile(rf'\b([A-Za-z0-9_]+)(?:\["({qstr})"\]|\{{"({qstr})"\}})')
    edge_decl_re = re.compile(
        rf'([A-Za-z0-9_]+)(?:\["{qstr}"\]|\{{"{qstr}"\}})?\s*-->(?:\|"({qstr})"\|)?\s*([A-Za-z0-9_]+)(?:\["{qstr}"\]|\{{"{qstr}"\}})?'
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

    coords: Dict[str, Tuple[float, float]] = {}
    sg_boxes: List[str] = []
    node_w = 228
    node_h = 60
    use_lr = is_lr

    if len(subgraphs) >= 2:
        use_lr = False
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
        depth: Dict[str, int] = {nid: 0 for nid in node_order}
        for _ in range(len(node_order) + 1):
            for a, b, _ in edges:
                if depth[b] <= depth[a]:
                    depth[b] = depth[a] + 1

        layers: Dict[int, List[str]] = {}
        for nid in node_order:
            layers.setdefault(depth[nid], []).append(nid)
        sorted_depths = sorted(layers.keys())
        max_edge_lbl_len = max((len(lbl.replace("\\n", " · ")) for _, _, lbl in edges), default=0)

        # Wide pipelines (>4 stages) or LR graphs with long edge pills read much cleaner as vertical TD pipelines
        if is_lr and (len(sorted_depths) > 4 or max_edge_lbl_len > 16):
            use_lr = False

        if use_lr:
            node_w = 216
            wrap_test = max(20, int(node_w / 6.7))
            max_lns = max((len(wrap_svg_lines(nodes[nid], wrap_test)) for nid in node_order), default=2)
            node_h = 80 if max_lns >= 5 else (68 if max_lns == 4 else 58)
            gap_x = max(56, int(max_edge_lbl_len * 6.4 + 28)) if max_edge_lbl_len > 0 else 44
            gap_y = 24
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
            max_row = max(len(v) for v in layers.values())
            node_w = 344 if max_row == 1 else (256 if max_row == 2 else 224)
            wrap_test = max(20, int(node_w / 6.7))
            max_lns = max((len(wrap_svg_lines(nodes[nid], wrap_test)) for nid in node_order), default=2)
            node_h = 80 if max_lns >= 5 else (68 if max_lns == 4 else 58)
            gap_x = 28
            gap_y = 48 if max_edge_lbl_len > 0 else 36
            width = int(max(500, 24 * 2 + max_row * node_w + (max_row - 1) * gap_x))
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
        # In vertical TD diagrams, connect top/bottom faces whenever rows differ; horizontal only on same row or LR
        horiz_conn = (use_lr and abs(dx) > 8) or (not use_lr and abs(dy) <= 8)
        if horiz_conn:
            if dx >= 0:
                x1, y1 = ax + node_w, acy
                x2, y2 = bx - 6, bcy
            else:
                x1, y1 = ax, acy
                x2, y2 = bx + node_w + 6, bcy
            mx = (x1 + x2) / 2
            path_d = f"M {x1:.1f} {y1:.1f} C {mx:.1f} {y1:.1f}, {mx:.1f} {y2:.1f}, {x2:.1f} {y2:.1f}"
        else:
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
            clean_lbl = edge_lbl.replace("\\n", " · ")
            lx, ly = (x1 + x2) / 2, (y1 + y2) / 2
            pw = max(38, int(len(clean_lbl) * 6.0 + 16))
            # Clamp pill horizontally inside SVG bounds
            lx_clamped = max(10 + pw / 2, min(width - 10 - pw / 2, lx))
            edge_label_els.append(
                f'<rect x="{lx_clamped - pw / 2:.1f}" y="{ly - 9:.1f}" width="{pw}" height="18" rx="9" '
                f'fill="var(--bg)" stroke="var(--accent)" stroke-width="1.1" />'
                f'<text x="{lx_clamped:.1f}" y="{ly + 3.5:.1f}" text-anchor="middle" '
                f'font-size="9.6" font-weight="600" fill="var(--accent)">{html.escape(clean_lbl)}</text>'
            )

    node_els: List[str] = []
    wrap_chars = max(20, int(node_w / 6.7))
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
                f'font-size="11.2" font-weight="600" fill="var(--text)">{html.escape(w_lines[0])}</text>'
            )
        elif len(w_lines) == 2:
            node_els.append(
                f'<text x="{cx:.1f}" y="{ny + node_h / 2 - 4:.1f}" text-anchor="middle" '
                f'font-size="11" font-weight="600" fill="var(--text)">{html.escape(w_lines[0])}</text>'
                f'<text x="{cx:.1f}" y="{ny + node_h / 2 + 12:.1f}" text-anchor="middle" '
                f'font-size="10.2" fill="var(--text-muted)">{html.escape(w_lines[1])}</text>'
            )
        elif len(w_lines) == 3:
            mid_y = ny + node_h / 2
            node_els.append(
                f'<text x="{cx:.1f}" y="{mid_y - 11:.1f}" text-anchor="middle" '
                f'font-size="10.4" font-weight="600" fill="var(--text)">{html.escape(w_lines[0])}</text>'
                f'<text x="{cx:.1f}" y="{mid_y + 3:.1f}" text-anchor="middle" '
                f'font-size="9.9" fill="var(--text-muted)">{html.escape(w_lines[1])}</text>'
                f'<text x="{cx:.1f}" y="{mid_y + 16:.1f}" text-anchor="middle" '
                f'font-size="9.9" fill="var(--text-muted)">{html.escape(w_lines[2])}</text>'
            )
        elif len(w_lines) == 4:
            mid_y = ny + node_h / 2
            node_els.append(
                f'<text x="{cx:.1f}" y="{mid_y - 18:.1f}" text-anchor="middle" '
                f'font-size="10.0" font-weight="600" fill="var(--text)">{html.escape(w_lines[0])}</text>'
                f'<text x="{cx:.1f}" y="{mid_y - 5:.1f}" text-anchor="middle" '
                f'font-size="9.4" fill="var(--text-muted)">{html.escape(w_lines[1])}</text>'
                f'<text x="{cx:.1f}" y="{mid_y + 8:.1f}" text-anchor="middle" '
                f'font-size="9.4" fill="var(--text-muted)">{html.escape(w_lines[2])}</text>'
                f'<text x="{cx:.1f}" y="{mid_y + 21:.1f}" text-anchor="middle" '
                f'font-size="9.4" fill="var(--text-muted)">{html.escape(w_lines[3])}</text>'
            )
        else:
            mid_y = ny + node_h / 2
            node_els.append(
                f'<text x="{cx:.1f}" y="{mid_y - 24:.1f}" text-anchor="middle" '
                f'font-size="9.8" font-weight="600" fill="var(--text)">{html.escape(w_lines[0])}</text>'
                f'<text x="{cx:.1f}" y="{mid_y - 11:.1f}" text-anchor="middle" '
                f'font-size="9.2" fill="var(--text-muted)">{html.escape(w_lines[1])}</text>'
                f'<text x="{cx:.1f}" y="{mid_y + 1:.1f}" text-anchor="middle" '
                f'font-size="9.2" fill="var(--text-muted)">{html.escape(w_lines[2])}</text>'
                f'<text x="{cx:.1f}" y="{mid_y + 13:.1f}" text-anchor="middle" '
                f'font-size="9.2" fill="var(--text-muted)">{html.escape(w_lines[3])}</text>'
                f'<text x="{cx:.1f}" y="{mid_y + 25:.1f}" text-anchor="middle" '
                f'font-size="9.2" fill="var(--text-muted)">{html.escape(w_lines[4])}</text>'
            )

    return (
        f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {width} {height}" width="{width}" height="{height}" '
        'font-family="Avenir Next, Helvetica Neue, Inter, sans-serif" role="img" aria-label="Architecture diagram">'
        '<defs><marker id="flow-arrow" viewBox="0 0 10 10" refX="8" refY="5" markerWidth="6.5" markerHeight="6.5" orient="auto-start-reverse">'
        '<path d="M 0 1.5 L 9 5 L 0 8.5 z" fill="var(--accent)" /></marker></defs>'
        + "".join(sg_boxes)
        + "".join(edge_els)
        + "".join(node_els)
        + "".join(edge_label_els)
        + "</svg>"
    )


def compile_mermaid_svg_pair(src: str) -> Tuple[str, str, str]:
    """Returns (figure_kind_label, theme_adaptive_html_svg, standalone_print_svg)."""
    lines = [ln.strip() for ln in src.strip().splitlines() if ln.strip()]
    if not lines:
        return ("Architecture Figure", "", "")
    if lines[0].startswith("sequenceDiagram"):
        lbl = "Sequence Diagram"
        raw_svg = render_sequence_svg_raw(lines)
    else:
        lbl = "Architecture Figure"
        raw_svg = render_flowchart_svg_raw(lines)
    print_svg = raw_svg
    for css_var, hex_col in PRINT_SVG_VARS.items():
        print_svg = print_svg.replace(css_var, hex_col)
    return (lbl, raw_svg, print_svg)


def lang_label(lang: str) -> str:
    return {
        "flix": "Flix",
        "bash": "Terminal",
        "sh": "Terminal",
        "text": "Stack / Trace",
        "toml": "flix.toml",
        "sql": "SQL",
        "html": "HTML",
        "json": "JSON",
    }.get(lang.lower(), lang or "Code")


# =============================================================================
# Unified Block Parser -> HTML + Typst
# =============================================================================


@dataclass
class ParsedChapter:
    meta: ChapterMeta
    read_mins: int
    epigraph_raw: Optional[str]
    epigraph_html: Optional[str]
    body_html: str
    toc: List[Tuple[str, str]]
    typst_body: str


def parse_chapter_dual(
    ch: ChapterMeta, md_path: Path, svg_assets: Dict[str, str]
) -> ParsedChapter:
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

    out_html: List[str] = []
    out_typ: List[str] = []
    toc: List[Tuple[str, str]] = []
    used_ids: Dict[str, int] = {}
    epigraph_raw: Optional[str] = None
    epigraph_html: Optional[str] = None
    seen_h1 = False
    seen_body_after_h1 = False
    first_h2 = True
    fig_counter = 0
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

        if seen_h1 and not seen_body_after_h1 and stripped.startswith(">") and not re.match(r"^>\s*\[!", stripped):
            eq_lines: List[str] = []
            while i < n and filtered[i].strip().startswith(">"):
                eq_lines.append(re.sub(r"^>\s?", "", filtered[i].strip()))
                i += 1
            raw_eq = " ".join(s for s in eq_lines if s)
            if raw_eq.startswith("*") and raw_eq.endswith("*") and not raw_eq.startswith("**"):
                raw_eq = raw_eq[1:-1]
            epigraph_raw = raw_eq
            epigraph_html = render_inline_html(raw_eq, md_path)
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
            out_html.append(f'<h2 id="{hid}"{style}>{render_inline_html(raw_h2, md_path)}</h2>')
            out_typ.append(f"\n== {render_inline_typst(raw_h2, md_path)}\n")
            i += 1
            continue

        if stripped.startswith("### "):
            raw_h3 = stripped[4:].strip()
            out_html.append(f"<h3>{render_inline_html(raw_h3, md_path)}</h3>")
            out_typ.append(f"\n=== {render_inline_typst(raw_h3, md_path)}\n")
            i += 1
            continue

        if stripped.startswith("#### "):
            raw_h4 = stripped[5:].strip()
            out_html.append(f"<h4>{render_inline_html(raw_h4, md_path)}</h4>")
            out_typ.append(f"\n==== {render_inline_typst(raw_h4, md_path)}\n")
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
            raw_joined = "\n".join(code_lines)
            code_raw = textwrap.dedent(raw_joined) if line.startswith("  ") else raw_joined
            if lang == "mermaid":
                fig_counter += 1
                fig_lbl, html_svg, print_svg = compile_mermaid_svg_pair(code_raw)
                out_html.append(
                    f'<figure class="svg-figure"><div class="code-bar"><span>{html.escape(fig_lbl)}</span></div>'
                    f'<div class="svg-wrap">{html_svg}</div></figure>'
                )
                svg_name = f"fig-{ch.num}-{fig_counter}.svg"
                svg_assets[svg_name] = print_svg
                out_typ.append(f'#diagramcard({json.dumps(fig_lbl)}, {json.dumps(svg_name)})')
            else:
                cls_attr = ' class="language-flix"' if lang == "flix" else ""
                lbl = lang_label(lang)
                out_html.append(
                    f'<div class="code-card"><div class="code-bar"><span>{html.escape(lbl)}</span></div>'
                    f"<pre><code{cls_attr}>{html.escape(code_raw)}</code></pre></div>"
                )
                typ_lang = "rust" if lang == "flix" else (lang.lower() if lang else "text")
                out_typ.append(
                    f"#codecard({json.dumps(lbl)}, {json.dumps(typ_lang)}, {json.dumps(code_raw, ensure_ascii=False)})"
                )
            continue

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
                aside_html_parts: List[str] = []
                aside_typ_parts: List[str] = []
                cur_p: List[str] = []
                ri = 0
                # If the opening line is a standalone **Bold Lead Title**, render it cleanly on its own line
                if rest_lines:
                    m_lead = re.fullmatch(r"\*\*(.+?)\*\*", rest_lines[0].strip())
                    if m_lead:
                        lead_txt = m_lead.group(1).strip()
                        lead_txt = re.sub(
                            r"^(?:Maintainer Landmine(?:\s*#\d+)?|Under the Hood|Design Choice|Mainstream Comparison)\s*:\s*",
                            "",
                            lead_txt,
                        )
                        aside_html_parts.append(f"<p><strong>{render_inline_html(lead_txt, md_path)}</strong></p>")
                        aside_typ_parts.append(f"#block(below: 3pt)[#strong[{render_inline_typst(lead_txt, md_path)}]]")
                        ri = 1
                while ri < len(rest_lines):
                    rl = rest_lines[ri]
                    rls = rl.strip()
                    if rls.startswith("```"):
                        if cur_p:
                            aside_html_parts.append(f"<p>{render_inline_html(' '.join(cur_p), md_path)}</p>")
                            aside_typ_parts.append(render_inline_typst(" ".join(cur_p), md_path))
                            cur_p = []
                        alang = rls[3:].strip()
                        acode: List[str] = []
                        ri += 1
                        while ri < len(rest_lines) and not rest_lines[ri].strip().startswith("```"):
                            acode.append(rest_lines[ri])
                            ri += 1
                        ri += 1
                        acode_raw = "\n".join(acode)
                        albl = lang_label(alang)
                        acls = ' class="language-flix"' if alang == "flix" else ""
                        aside_html_parts.append(
                            f'<div class="code-card"><div class="code-bar"><span>{html.escape(albl)}</span></div>'
                            f"<pre><code{acls}>{html.escape(acode_raw)}</code></pre></div>"
                        )
                        atyp_lang = "rust" if alang == "flix" else (alang.lower() if alang else "text")
                        aside_typ_parts.append(
                            f"#codecard({json.dumps(albl)}, {json.dumps(atyp_lang)}, {json.dumps(acode_raw, ensure_ascii=False)})"
                        )
                        continue
                    if not rls:
                        if cur_p:
                            aside_html_parts.append(f"<p>{render_inline_html(' '.join(cur_p), md_path)}</p>")
                            aside_typ_parts.append(render_inline_typst(" ".join(cur_p), md_path))
                            cur_p = []
                    else:
                        cur_p.append(rls)
                    ri += 1
                if cur_p:
                    aside_html_parts.append(f"<p>{render_inline_html(' '.join(cur_p), md_path)}</p>")
                    aside_typ_parts.append(render_inline_typst(" ".join(cur_p), md_path))
                p_html = "".join(aside_html_parts)
                out_html.append(
                    f'<aside class="aside-box {aside_cls}"><span class="aside-label">{html.escape(aside_lbl)}</span>'
                    f"{p_html}</aside>"
                )
                p_typ = "\n\n".join(aside_typ_parts)
                out_typ.append(f'#callout({json.dumps(kind)}, {json.dumps(aside_lbl)})[\n{p_typ}\n]')
            else:
                body_txt = " ".join(s for s in q_lines if s)
                out_html.append(f'<blockquote class="book-epigraph">{render_inline_html(body_txt, md_path)}</blockquote>')
                out_typ.append(f"#epigraph[{render_inline_typst(body_txt, md_path)}]")
            continue

        if stripped.startswith("|") and i + 1 < n and re.match(r"^\|\s*[-:]+", filtered[i + 1].strip()):
            headers = split_table_row(stripped)
            i += 2
            rows_raw: List[List[str]] = []
            while i < n and filtered[i].strip().startswith("|"):
                cells = split_table_row(filtered[i])
                # Normalize cell count to len(headers)
                if len(cells) < len(headers):
                    cells.extend([""] * (len(headers) - len(cells)))
                elif len(cells) > len(headers):
                    cells = cells[: len(headers)]
                rows_raw.append(cells)
                i += 1
            ths = "".join(f"<th>{render_inline_html(h, md_path)}</th>" for h in headers)
            rows_html = "".join(
                "<tr>" + "".join(f"<td>{render_inline_html(c, md_path)}</td>" for c in row) + "</tr>"
                for row in rows_raw
            )
            out_html.append(
                f'<table class="data-table"><thead><tr>{ths}</tr></thead><tbody>{rows_html}</tbody></table>'
            )

            ncol = len(headers)
            narrow_tbl = ncol >= 3
            font_pt = "6.7pt" if ncol >= 6 else ("7.3pt" if ncol == 5 else ("7.8pt" if ncol == 4 else "8.5pt"))
            pad_pt = "4.2pt" if ncol >= 6 else ("5.0pt" if ncol == 5 else "5.8pt")
            typ_headers = ", ".join(
                f"table.cell(fill: rgb(\"#eef2f7\"))[#strong[{render_inline_typst(h, md_path, in_narrow_table=narrow_tbl)}]]"
                for h in headers
            )
            typ_cells: List[str] = []
            for r_idx, row in enumerate(rows_raw):
                bg = 'rgb("#fafbfd")' if r_idx % 2 == 1 else 'rgb("#ffffff")'
                for c in row:
                    typ_cells.append(
                        f"table.cell(fill: {bg})[{render_inline_typst(c, md_path, in_narrow_table=narrow_tbl)}]"
                    )
            if ncol == 2:
                cols_spec = "(1.15fr, 1.35fr)"
            elif ncol == 3:
                cols_spec = "(1.05fr, 0.85fr, 1.45fr)"
            elif ncol == 4:
                cols_spec = "(0.85fr, 1fr, 1fr, 1.15fr)"
            elif ncol == 5:
                cols_spec = "(0.82fr, 0.98fr, 0.98fr, 0.98fr, 1.24fr)"
            else:
                cols_spec = f"({', '.join(['1fr'] * ncol)})"
            out_typ.append(
                f"""#block(above: 1.1em, below: 1.25em)[
  #set text(font: "Avenir Next", size: {font_pt})
  #set par(justify: false, leading: 0.52em)
  #table(
    columns: {cols_spec},
    inset: {pad_pt},
    stroke: 0.45pt + rgb("#d8dee9"),
    table.header({typ_headers}),
    {", ".join(typ_cells)}
  )
]"""
            )
            continue

        if re.match(r"^[-*]\s+", stripped):
            items_html: List[str] = []
            items_typ: List[str] = []
            while i < n and re.match(r"^\s*[-*]\s+", filtered[i]):
                indent = len(filtered[i]) - len(filtered[i].lstrip(" "))
                item_txt = re.sub(r"^\s*[-*]\s+", "", filtered[i]).strip()
                i += 1
                while i < n and filtered[i].startswith("  ") and not re.match(r"^\s*(?:[-*]|\d+\.)\s+", filtered[i]):
                    nxt_s = filtered[i].strip()
                    if not nxt_s or nxt_s.startswith("```"):
                        break
                    item_txt += " " + nxt_s
                    i += 1
                items_html.append(f"<li>{render_inline_html(item_txt, md_path)}</li>")
                typ_pad = "  " if indent >= 2 else ""
                items_typ.append(f"{typ_pad}- {render_inline_typst(item_txt, md_path)}")
            out_html.append(f'<ul>{"".join(items_html)}</ul>')
            out_typ.append("\n".join(items_typ) + "\n")
            continue

        m_ol_first = re.match(r"^(\d+)\.\s+", stripped)
        if m_ol_first:
            first_num = int(m_ol_first.group(1))
            items_html = []
            items_typ = []
            while i < n and re.match(r"^\s*\d+\.\s+", filtered[i]):
                m_num = re.match(r"^(\s*)(\d+)\.\s+(.*)$", filtered[i])
                assert m_num is not None
                indent = len(m_num.group(1))
                cur_num = int(m_num.group(2))
                item_txt = m_num.group(3).strip()
                i += 1
                while i < n and filtered[i].startswith("  ") and not re.match(r"^\s*(?:[-*]|\d+\.)\s+", filtered[i]):
                    nxt_s = filtered[i].strip()
                    if not nxt_s or nxt_s.startswith("```"):
                        break
                    item_txt += " " + nxt_s
                    i += 1
                items_html.append(f"<li>{render_inline_html(item_txt, md_path)}</li>")
                typ_pad = "  " if indent >= 2 else ""
                items_typ.append(f"{typ_pad}{cur_num}. {render_inline_typst(item_txt, md_path)}")
            start_attr = f' start="{first_num}"' if first_num != 1 else ""
            out_html.append(f'<ol{start_attr}>{"".join(items_html)}</ol>')
            out_typ.append("\n".join(items_typ) + "\n")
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
        joined = " ".join(para_lines)
        out_html.append(f"<p>{render_inline_html(joined, md_path)}</p>")
        out_typ.append(f"{render_inline_typst(joined, md_path)}\n")

    return ParsedChapter(
        meta=ch,
        read_mins=read_mins,
        epigraph_raw=epigraph_raw,
        epigraph_html=epigraph_html,
        body_html="\n        ".join(out_html),
        toc=toc,
        typst_body="\n".join(out_typ),
    )


# =============================================================================
# Optional Local Offline HTML & Browser-Print Renderers (`build/internals-html/*.html`)
# =============================================================================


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
        <a href="{rel_prefix}book/index.html">Book</a>
        <a class="active" href="index.html">Internals</a>
        <a href="{rel_prefix}examples.html">Examples</a>
      </nav>
      <div class="nav-actions">
        <a class="icon-btn" href="{PDF_FILENAME}" download>PDF</a>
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
        <a href="{rel_prefix}guides.html">Guides</a>
        <a href="{rel_prefix}book/index.html">App Book</a>
        <a href="index.html">Internals Book</a>
        <a href="{PDF_FILENAME}">Internals PDF</a>
        <a href="https://github.com/dpraburaj/weft" target="_blank" rel="noopener">GitHub</a>
      </div>
    </div>
  </footer>"""


def render_chapter_html(idx: int, parsed: ParsedChapter) -> str:
    ch = parsed.meta
    total_ch = len(CHAPTERS)
    prev_ch: Optional[ChapterMeta] = CHAPTERS[idx - 1] if idx > 0 else None
    next_ch: Optional[ChapterMeta] = CHAPTERS[idx + 1] if idx + 1 < total_ch else None

    toc_items = "\n".join(f'          <li><a href="#{hid}">{html.escape(lbl)}</a></li>' for hid, lbl in parsed.toc)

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

    if prev_ch:
        prev_link = f"""          <a id="book-prev" href="{prev_ch.slug}.html">
            <small>← Previous · Chapter {prev_ch.num}</small>
            <span>{html.escape(prev_ch.title)}</span>
          </a>"""
    else:
        prev_link = """          <a id="book-prev" href="index.html">
            <small>← Internals Overview</small>
            <span>Table of Contents</span>
          </a>"""

    if next_ch:
        next_link = f"""          <a id="book-next" class="pager-next" href="{next_ch.slug}.html">
            <small>Next · Chapter {next_ch.num} →</small>
            <span>{html.escape(next_ch.title)}</span>
          </a>"""
    else:
        next_link = f"""          <a id="book-next" class="pager-next" href="index.html">
            <small>Completed · All {total_ch} Chapters →</small>
            <span>Back to Internals Overview</span>
          </a>"""

    epigraph_block = (
        f'\n      <blockquote class="book-epigraph">{parsed.epigraph_html}</blockquote>'
        if parsed.epigraph_html
        else ""
    )

    return f"""<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="UTF-8">
  <meta name="viewport" content="width=device-width, initial-scale=1.0">
  <title>{ch.num} · {html.escape(ch.title)} | {BOOK_TITLE}: {BOOK_SUBTITLE}</title>
  <meta name="description" content="{html.escape(ch.summary, quote=True)}">
  <link rel="icon" type="image/png" href="../favicon.png">
  <link rel="stylesheet" href="../styles.css">
  <script src="../site.js" defer></script>
</head>
<body class="book-chapter">
{render_shell_header("../")}

  <main class="container">
    <div class="book-layout">
      <aside class="docs-toc book-sidebar guide-series" aria-label="Internals chapters" style="margin-top:0;padding-top:0;border-top:none">
        <div class="book-nav-top">
          <a href="index.html">← Overview</a>
          <span>·</span>
          <a href="{PDF_FILENAME}" download>PDF Book</a>
          <span>·</span>
          <a href="print.html">Print</a>
        </div>
{grouped_series_html}
      </aside>

      <article class="book-prose">
        <div class="book-header">
          <div class="book-meta-bar">
            <span class="guide-kicker" style="margin-bottom:0">{html.escape(ch.part_num)} · Chapter {ch.num} of {total_ch}</span>
            <span class="book-read-time">· ~{parsed.read_mins} min read</span>
          </div>
          <h1>{html.escape(ch.title)}</h1>
          <p class="lead" style="margin-bottom:0">{html.escape(ch.summary)}</p>{epigraph_block}
        </div>

        {parsed.body_html}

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


def render_index_html(parsed_list: List[ParsedChapter]) -> str:
    read_times = {p.meta.num: p.read_mins for p in parsed_list}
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
  <title>{BOOK_TITLE}: {BOOK_SUBTITLE} | Weft Maintainer's Manual</title>
  <meta name="description" content="{BOOK_TAGLINE} ({WEFT_VERSION}, Flix 0.82.3+).">
  <link rel="icon" type="image/png" href="../favicon.png">
  <link rel="stylesheet" href="../styles.css">
  <script src="../site.js" defer></script>
</head>
<body>
{render_shell_header("../")}

  <main class="container">
    <div class="book-header">
      <div class="book-meta-bar">
        <span class="guide-kicker" style="margin-bottom:0">Weft Internals &amp; Maintainer's Manual · {len(CHAPTERS)} Chapters · ~{total_mins} Min Total</span>
      </div>
      <h1>{BOOK_TITLE}: {BOOK_SUBTITLE}</h1>
      <p class="lead" style="margin-bottom:0">
        {html.escape(BOOK_TAGLINE)}—written for engineers who want to know every choice made under the hood, how it compares to mainstream stacks, and how to maintain <code>src/Weft/</code> solo for years without an LLM.
      </p>
      <blockquote class="book-epigraph">
        A framework is an argument about which bugs should be impossible to write, and which chores a human being should never have to do twice.
      </blockquote>
    </div>

    <div class="meta-row">
      <span>Flix 0.82.3+</span>
      <span>Weft {WEFT_VERSION}</span>
      <span>JDK 21 Virtual Threads</span>
      <span>100 Framework Modules</span>
      <span>Typeset PDF Included</span>
    </div>

    <aside class="aside-box aside-design">
      <span class="aside-label">Read Online, Download the Typeset PDF, or Browse Markdown</span>
      <p>
        Download the publication-grade <a href="{PDF_FILENAME}" download><strong>Typeset PDF Book (<code>{PDF_FILENAME}</code>)</strong></a>, read chapter by chapter below (use <code>←</code> and <code>→</code> arrow keys to turn pages), open the <a href="print.html">Single-Page Browser Print View</a>, or read the Markdown directly in <code>internals/</code> alongside <code>src/Weft/</code>. Looking to build applications <em>on top</em> of Weft rather than hacking on framework internals? Read <a href="../book/index.html">Zero to Production with Flix &amp; Weft</a>.
      </p>
    </aside>

{joined_sections}
  </main>

{render_shell_footer("../")}
</body>
</html>
"""


def render_print_html(parsed_list: List[ParsedChapter]) -> str:
    total_ch = len(parsed_list)
    toc_links = "\n".join(
        f'      <li><a href="#chapter-{p.meta.num}"><strong>{p.meta.num}</strong> · {html.escape(p.meta.title)}</a></li>'
        for p in parsed_list
    )
    articles = "\n\n".join(
        f"""    <article id="chapter-{p.meta.num}" class="print-chapter book-prose">
      <span class="guide-kicker">{html.escape(p.meta.part_num)} · Chapter {p.meta.num} of {total_ch}</span>
      <h1>{p.meta.num} · {html.escape(p.meta.title)}</h1>
      <p class="lead">{html.escape(p.meta.summary)}</p>
      {f'<blockquote class="book-epigraph">{p.epigraph_html}</blockquote>' if p.epigraph_html else ''}
      <div style="margin-top:26px">
      {p.body_html}
      </div>
    </article>"""
        for p in parsed_list
    )
    return f"""<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="UTF-8">
  <meta name="viewport" content="width=device-width, initial-scale=1.0">
  <title>Print Edition — {BOOK_TITLE}: {BOOK_SUBTITLE}</title>
  <link rel="icon" type="image/png" href="../favicon.png">
  <link rel="stylesheet" href="../styles.css">
  <script src="../site.js" defer></script>
</head>
<body>
{render_shell_header("../")}

  <main class="container">
    <aside class="aside-box aside-design no-print">
      <span class="aside-label">Typeset PDF &amp; Browser Print Edition</span>
      <p>Download the pre-built book-grade <a href="{PDF_FILENAME}" download><strong>Typeset PDF (<code>{PDF_FILENAME}</code>)</strong></a>, use <strong>Print → Save as PDF</strong>, or <a href="index.html">return to the chapter-by-chapter web edition</a>.</p>
    </aside>

    <h1>{BOOK_TITLE}: {BOOK_SUBTITLE}</h1>
    <p class="lead">Complete {total_ch}-Chapter Maintainer's Edition · Weft {WEFT_VERSION} · Flix 0.82.3+</p>
    <ol>
{toc_links}
    </ol>

{articles}
  </main>

{render_shell_footer("../")}
</body>
</html>
"""


# =============================================================================
# Publication-Grade Typst Book Compiler -> `weft-internals.pdf`
# =============================================================================


def build_typst_document(parsed_list: List[ParsedChapter], has_mascot: bool) -> str:
    mascot_block = (
        '#image("mascot.png", width: 1.35in)'
        if has_mascot
        else ""
    )

    preamble = f"""// Auto-generated by tools/build-internals-book.py — DO NOT EDIT BY HAND
#set document(
  title: "{BOOK_TITLE}: {BOOK_SUBTITLE}",
  author: "Weft Engineering",
)

#set page(
  width: 8.0in,
  height: 10.2in,
  margin: (top: 0.88in, bottom: 0.86in, inside: 0.88in, outside: 0.78in),
  header: context {{
    let p = here().page()
    let has_opener = query(selector(heading.where(level: 1))).any(h => h.location().page() == p) or query(<part-divider>).any(el => el.location().page() == p)
    if p > 2 and not has_opener {{
      let before_h1 = query(selector(heading.where(level: 1)).before(here()))
      let ch_label = if before_h1.len() > 0 {{ before_h1.last().body }} else {{ [] }}
      set text(font: "Avenir Next", size: 7.8pt, fill: rgb("#64748b"))
      grid(
        columns: (auto, 1fr),
        column-gutter: 16pt,
        align: (left, right),
        [{BOOK_TITLE} · Weft {WEFT_VERSION} Internals],
        ch_label,
      )
      v(-4pt)
      line(length: 100%, stroke: 0.4pt + rgb("#e2e8f0"))
    }}
  }},
  footer: context {{
    let p = here().page()
    if p > 1 {{
      set text(font: "Avenir Next", size: 8.2pt, fill: rgb("#64748b"))
      line(length: 100%, stroke: 0.4pt + rgb("#e2e8f0"))
      v(3pt)
      grid(
        columns: (1fr, auto),
        align: (left, right),
        [Solo-Maintainer's Field Manual · Flix 0.82.3 & JDK 21],
        [#strong[#p]],
      )
    }}
  }},
)

#set text(
  font: ("Charter", "Georgia"),
  size: 10.2pt,
  fill: rgb("#1f242d"),
  lang: "en",
)

#set par(
  justify: true,
  leading: 0.68em,
  spacing: 1.08em,
)

#set list(indent: 0.5em, body-indent: 0.55em, spacing: 0.72em)
#set enum(indent: 0.5em, body-indent: 0.55em, spacing: 0.72em)

// Section headings (H2 & H3 inside chapters; H1 is reserved for Chapter titles)
#show heading.where(level: 1): it => {{
  set par(justify: false)
  block(above: 0pt, below: 12pt, sticky: true)[
    #text(font: "Avenir Next", size: 20pt, weight: "bold", fill: rgb("#0f172a"))[#it.body]
  ]
}}

#show heading.where(level: 2): it => {{
  set par(justify: false)
  block(above: 22pt, below: 9pt, sticky: true)[
    #line(length: 100%, stroke: 0.5pt + rgb("#e2e8f0"))
    #v(6pt)
    #text(font: "Avenir Next", size: 13.2pt, weight: "bold", fill: rgb("#0f172a"))[#it.body]
  ]
}}

#show heading.where(level: 3): it => {{
  set par(justify: false)
  block(above: 15pt, below: 6pt, sticky: true)[
    #text(font: "Avenir Next", size: 10.8pt, weight: "semibold", fill: rgb("#1e293b"))[#it.body]
  ]
}}

#show heading.where(level: 4): it => {{
  set par(justify: false)
  block(above: 12pt, below: 5pt, sticky: true)[
    #text(font: "Avenir Next", size: 9.8pt, weight: "semibold", fill: rgb("#334155"))[#it.body]
  ]
}}

#let inlinecode(s) = box(
  fill: rgb("#f1f4f9"),
  stroke: 0.4pt + rgb("#dde3ee"),
  inset: (x: 3.2pt, y: 0pt),
  outset: (y: 1.8pt),
  radius: 2.5pt,
)[#text(font: ("JetBrains Mono", "Menlo"), size: 8.5pt, fill: rgb("#0f172a"))[#raw(s, block: false)]]

#let longinlinecode(s) = highlight(
  fill: rgb("#f1f4f9"),
  stroke: 0.4pt + rgb("#dde3ee"),
  radius: 2.5pt,
  extent: 1.4pt,
)[#text(font: ("JetBrains Mono", "Menlo"), size: 8.5pt, fill: rgb("#0f172a"))[#s]]

#let tablecode(s) = text(font: ("JetBrains Mono", "Menlo"), size: 0.91em, fill: rgb("#1e3a8a"))[#s]

#let codecard(label, lang, src) = block(
  width: 100%,
  above: 11pt,
  below: 13pt,
  radius: 4.5pt,
  stroke: 0.55pt + rgb("#d5dce8"),
  fill: rgb("#f7f9fc"),
  clip: true,
  breakable: true,
)[
  #block(
    width: 100%,
    fill: rgb("#eaeff7"),
    inset: (x: 10pt, y: 5pt),
    stroke: (bottom: 0.5pt + rgb("#d5dce8")),
    sticky: true,
  )[
    #text(font: "Avenir Next", size: 7.5pt, weight: "bold", tracking: 0.5pt, fill: rgb("#475569"))[#upper(label)]
  ]
  #block(width: 100%, inset: (x: 10.5pt, y: 8.5pt))[
    #set par(justify: false, leading: 0.54em)
    #set text(font: ("JetBrains Mono", "Menlo"), size: 7.9pt, fill: rgb("#0f172a"))
    #raw(src, lang: lang, block: true)
  ]
]

#let diagramcard(label, filename) = block(
  width: 100%,
  above: 12pt,
  below: 14pt,
  radius: 4.5pt,
  stroke: 0.55pt + rgb("#d5dce8"),
  fill: rgb("#ffffff"),
  breakable: false,
)[
  #block(
    width: 100%,
    fill: rgb("#eaeff7"),
    inset: (x: 10pt, y: 5pt),
    stroke: (bottom: 0.5pt + rgb("#d5dce8")),
  )[
    #text(font: "Avenir Next", size: 7.5pt, weight: "bold", tracking: 0.5pt, fill: rgb("#475569"))[#upper(label)]
  ]
  #align(center)[
    #block(inset: 11pt)[
      #image(filename, width: 96%)
    ]
  ]
]

#let epigraph(body) = block(
  width: 100%,
  above: 10pt,
  below: 14pt,
  inset: (left: 12pt, y: 4pt),
  stroke: (left: 2pt + rgb("#94a3b8")),
)[
  #set text(style: "italic", size: 9.8pt, fill: rgb("#475569"))
  #body
]

#let callout(kind, label, body) = {{
  let accent = if kind == "TIP" {{
    rgb("#7c3aed")
  }} else if kind == "IMPORTANT" {{
    rgb("#15803d")
  }} else if kind == "WARNING" or kind == "CAUTION" {{
    rgb("#d97706")
  }} else {{
    rgb("#2563eb")
  }}
  let bg = if kind == "TIP" {{
    rgb("#f8f5ff")
  }} else if kind == "IMPORTANT" {{
    rgb("#f1fbf4")
  }} else if kind == "WARNING" or kind == "CAUTION" {{
    rgb("#fffbeb")
  }} else {{
    rgb("#f3f7ff")
  }}
  block(
    width: 100%,
    above: 12pt,
    below: 13pt,
    fill: bg,
    stroke: (left: 3pt + accent, top: 0.45pt + rgb("#e2e8f0"), right: 0.45pt + rgb("#e2e8f0"), bottom: 0.45pt + rgb("#e2e8f0")),
    radius: (right: 4pt),
    inset: (x: 12pt, y: 9.5pt),
    breakable: true,
  )[
    #block(below: 4pt, sticky: true)[
      #text(font: "Avenir Next", size: 7.6pt, weight: "bold", tracking: 0.6pt, fill: accent)[#upper(label)]
    ]
    #set text(size: 9.5pt, fill: rgb("#1e293b"))
    #body
  ]
}}

// ============================================================================
// Cover Page
// ============================================================================
#page(header: none, footer: none)[
  #v(0.3in)
  #block(width: 100%, height: 4pt, fill: rgb("#1d4ed8"), radius: 2pt)
  #v(0.35in)
  #text(font: "Avenir Next", size: 9pt, weight: "bold", tracking: 1.4pt, fill: rgb("#1d4ed8"))[
    WEFT FRAMEWORK · ARCHITECTURE & MAINTAINER'S FIELD MANUAL
  ]
  #v(0.18in)
  #text(font: "Avenir Next", size: 31pt, weight: "bold", fill: rgb("#0f172a"))[
    {BOOK_TITLE}
  ]
  #v(0.06in)
  #text(font: "Avenir Next", size: 16.5pt, weight: "medium", fill: rgb("#334155"))[
    {BOOK_SUBTITLE}
  ]
  #v(0.24in)
  #line(length: 2.4in, stroke: 1.5pt + rgb("#cbd5e1"))
  #v(0.22in)
  #block(width: 92%)[
    #set par(justify: false, leading: 0.72em)
    #text(font: ("Charter", "Georgia"), size: 11.5pt, fill: rgb("#334155"))[
      {BOOK_TAGLINE}. How every subsystem works under the hood, why each trade-off was chosen, how it compares to mainstream frameworks, and how to maintain the entire loom solo without LLMs.
    ]
  ]
  #v(0.45in)
  #block(
    width: 100%,
    fill: rgb("#f8fafc"),
    stroke: (left: 3pt + rgb("#1d4ed8"), rest: 0.5pt + rgb("#e2e8f0")),
    radius: (right: 5pt),
    inset: (x: 16pt, y: 14pt),
  )[
    #set par(justify: false)
    #text(style: "italic", size: 10.4pt, fill: rgb("#334155"))[
      "A framework is an argument about which bugs should be impossible to write, and which chores a human being should never have to do twice."
    ]
  ]
  #v(1fr)
  #grid(
    columns: (1fr, auto),
    align: (bottom + left, bottom + right),
    [
      #set text(font: "Avenir Next", size: 8.8pt, fill: rgb("#475569"))
      #set par(justify: false, leading: 0.65em)
      #strong[Edition Metadata]\\
      Weft {WEFT_VERSION} · Flix 0.82.3+ · JDK 21+ Virtual Threads\\
      Undertow XNIO · SQLite WAL · PostgreSQL · Zero Bloat\\
      {len(parsed_list)} Chapters · Complete Internals & Survival Reference
    ],
    [{mascot_block}],
  )
  #v(0.15in)
]

// ============================================================================
// Table of Contents
// ============================================================================
#pagebreak()
#block[#text(font: "Avenir Next", size: 20pt, weight: "bold", fill: rgb("#0f172a"))[Table of Contents]] <book-toc>
#v(6pt)
#block(below: 14pt)[
  #set text(size: 9.6pt, fill: rgb("#475569"))
  Five parts and twenty chapters walking from the 23-line core and Flix-to-JVM escape hatches up through Undertow virtual threads, streaming files & hot TLS, WebSocket actor trampolines, the 4-state radix router, 10-projection codecs, dual-pool SQLite WAL, two-way schema diffing, attempt-fenced outbox workers, zero-dependency Redis/S3 drivers, pure #inlinecode("\\ Assert") living behaviors, sub-2ms PostgreSQL clusters, existential-free admin erasure, and solo-maintainer survival laws.
]
#line(length: 100%, stroke: 0.5pt + rgb("#cbd5e1"))
#v(8pt)
#[
  #set text(font: "Avenir Next", size: 9.2pt)
  #outline(title: none, depth: 2, indent: 1.2em)
]
"""

    chapters_typ: List[str] = []
    current_part: Optional[str] = None
    total_ch = len(parsed_list)

    for parsed in parsed_list:
        ch = parsed.meta
        part_banner = ""
        if ch.part_num != current_part:
            current_part = ch.part_num
            part_banner = f"""
#pagebreak()
#block[] <part-divider>
#v(1.4in)
#text(font: "Avenir Next", size: 10pt, weight: "bold", tracking: 1.5pt, fill: rgb("#1d4ed8"))[
  {typ_str(ch.part_num.upper())}
]
#v(8pt)
#text(font: "Avenir Next", size: 25pt, weight: "bold", fill: rgb("#0f172a"))[
  {typ_str(ch.part_title)}
]
#v(14pt)
#line(length: 2.2in, stroke: 1.6pt + rgb("#1d4ed8"))
"""

        eq_typ = (
            f"\n#epigraph[{render_inline_typst(parsed.epigraph_raw, INTERNALS_SRC / (ch.slug + '.md'))}]\n"
            if parsed.epigraph_raw
            else ""
        )

        chapters_typ.append(
            f"""{part_banner}
#pagebreak()
#block(below: 4pt)[
  #text(font: "Avenir Next", size: 8.5pt, weight: "bold", tracking: 0.9pt, fill: rgb("#1d4ed8"))[
    {typ_str(f"{ch.part_num.upper()} · CHAPTER {ch.num} OF {total_ch} · ~{parsed.read_mins} MIN READ")}
  ]
]
= {typ_str(f"{ch.num} · {ch.title}")} <ch-{ch.num}>
#block(above: 2pt, below: 10pt)[
  #set par(justify: false, leading: 0.62em)
  #text(font: "Avenir Next", size: 10.2pt, fill: rgb("#475569"))[{typ_str(ch.summary)}]
]
#line(length: 100%, stroke: 0.6pt + rgb("#cbd5e1"))
{eq_typ}
{parsed.typst_body}
"""
        )

    return preamble + "\n".join(chapters_typ)


def compile_pdf_via_typst(parsed_list: List[ParsedChapter], svg_assets: Dict[str, str]) -> bytes:
    typst_bin = shutil.which("typst")
    if not typst_bin:
        raise RuntimeError("`typst` binary not found on PATH; cannot compile weft-internals.pdf")

    with tempfile.TemporaryDirectory(prefix="weft-internals-typst-") as tmp:
        tmp_dir = Path(tmp)
        for name, content in svg_assets.items():
            (tmp_dir / name).write_text(content, encoding="utf-8")

        mascot_src = REPO_ROOT / "docs" / "mascot.png"
        has_mascot = mascot_src.is_file()
        if has_mascot:
            shutil.copy2(mascot_src, tmp_dir / "mascot.png")

        typ_src = build_typst_document(parsed_list, has_mascot)
        typ_path = tmp_dir / "book.typ"
        pdf_path = tmp_dir / PDF_FILENAME
        typ_path.write_text(typ_src, encoding="utf-8")

        proc = subprocess.run(
            [typst_bin, "compile", str(typ_path), str(pdf_path)],
            capture_output=True,
            text=True,
        )
        if proc.returncode != 0:
            # Save debug .typ to /tmp on error for immediate inspection
            dbg = Path("/tmp/weft-internals-failed.typ")
            shutil.copy2(typ_path, dbg)
            raise RuntimeError(
                f"Typst compilation failed (exit {proc.returncode}; saved {dbg}):\n{proc.stderr}"
            )
        return pdf_path.read_bytes()


def build_all() -> Tuple[Dict[Path, str], List[ParsedChapter], Dict[str, str]]:
    verify_referenced_source_paths()
    outputs: Dict[Path, str] = {}
    parsed_list: List[ParsedChapter] = []
    svg_assets: Dict[str, str] = {}

    for ch in CHAPTERS:
        md_file = INTERNALS_SRC / f"{ch.slug}.md"
        if not md_file.is_file():
            raise FileNotFoundError(f"Missing internals chapter Markdown file: {md_file}")
        parsed_list.append(parse_chapter_dual(ch, md_file, svg_assets))

    # Also verify all links in internals/README.md resolve cleanly
    readme_md = INTERNALS_SRC / "README.md"
    if not readme_md.is_file():
        raise FileNotFoundError(f"Missing {readme_md}")
    for m in re.finditer(r"\[([^\]]+)\]\(([^)]+)\)", readme_md.read_text(encoding="utf-8")):
        href = m.group(2).strip()
        if not href.endswith(PDF_FILENAME):
            resolve_link_html(href, readme_md)

    for idx, parsed in enumerate(parsed_list):
        outputs[INTERNALS_OUT / f"{parsed.meta.slug}.html"] = render_chapter_html(idx, parsed)

    outputs[INTERNALS_OUT / "index.html"] = render_index_html(parsed_list)
    outputs[INTERNALS_OUT / "print.html"] = render_print_html(parsed_list)

    for out_path, html_content in outputs.items():
        if "\x00" in html_content or "@@WEFT_TOK_" in html_content:
            raise AssertionError(f"Unexpanded placeholder token in {out_path.name}")
        if 'href=\\"' in html_content or 'src=\\"' in html_content:
            raise AssertionError(f"Escaped HTML attribute quote in {out_path.name}")
        prose_only = re.sub(r"<(pre|code|script|style|svg)\b[^>]*>.*?</\1>", " ", html_content, flags=re.S)
        prose_text = re.sub(r"<[^>]+>", " ", prose_only)
        if "`" in prose_text:
            raise AssertionError(f"Unrendered backtick in prose of {out_path.name}")
        if "**" in prose_text:
            raise AssertionError(f"Unrendered ** in prose of {out_path.name}")
        if re.search(r"\\(?:mathcal|text|frac|rightarrow|ge|le)\b", prose_text):
            raise AssertionError(f"Unrendered LaTeX command in prose of {out_path.name}")

    return outputs, parsed_list, svg_assets


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Build or verify internals/weft-internals.pdf (and optional local HTML) from internals/*.md"
    )
    parser.add_argument(
        "--check",
        action="store_true",
        help="Verify Markdown chapters, links, vector diagrams, referenced src/Weft/ paths, and internals/weft-internals.pdf",
    )
    parser.add_argument(
        "--html",
        action="store_true",
        help="Also emit local offline HTML + print.html into build/internals-html/ (gitignored)",
    )
    parser.add_argument(
        "--html-dir",
        type=Path,
        default=None,
        help="Custom output directory for optional local HTML preview",
    )
    args = parser.parse_args()

    outputs, parsed_list, svg_assets = build_all()

    if args.check:
        pdf_loc = INTERNALS_SRC / PDF_FILENAME
        if not pdf_loc.is_file() or pdf_loc.stat().st_size < 10_000:
            print(
                f"{pdf_loc.relative_to(REPO_ROOT)} is missing or invalid. Run `python3 tools/build-internals-book.py`.",
                file=sys.stderr,
            )
            return 1
        print(
            f"Internals book check OK: {len(CHAPTERS)} chapters, {len(svg_assets)} vector diagrams, "
            f"all src/Weft/ references, and {pdf_loc.relative_to(REPO_ROOT)} verified."
        )
        return 0

    pdf_bytes = compile_pdf_via_typst(parsed_list, svg_assets)
    pdf_dest = INTERNALS_SRC / PDF_FILENAME
    pdf_dest.write_bytes(pdf_bytes)

    if args.html or args.html_dir is not None:
        html_dir = (args.html_dir or INTERNALS_OUT).resolve()
        html_dir.mkdir(parents=True, exist_ok=True)
        for path, content in sorted(outputs.items()):
            (html_dir / path.name).write_text(content, encoding="utf-8")
        (html_dir / PDF_FILENAME).write_bytes(pdf_bytes)
        print(
            f"Built typeset PDF ({len(pdf_bytes) // 1024} KiB) at {pdf_dest.relative_to(REPO_ROOT)} "
            f"and {len(outputs)} local HTML pages in {html_dir}"
        )
    else:
        print(
            f"Built typeset PDF ({len(pdf_bytes) // 1024} KiB) at {pdf_dest.relative_to(REPO_ROOT)}"
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
