# Under the Loom: The Architecture & Internals of Weft

**A Complete 20-Chapter Maintainer's Tome on Algebraic Effects, Virtual Threads, and Single-Truth Web Engineering in Flix** · **[Download Typeset PDF (`weft-internals.pdf`)](weft-internals.pdf)**

> *A framework is an argument about which bugs should be impossible to write, and which chores a human being should never have to do twice.*

---

## Why This Book Exists

If you want to *use* Weft to ship a storefront, a JSON API, or an internal backoffice, read **[Zero to Production with Flix & Weft](../book/README.md)**. That book treats Weft as a finished workbench and walks you through building an application on top of it.

This book takes the workbench apart down to the last bolt, shim, lock, byte array, and SQL savepoint.

It was written under a strict, practical constraint: **assume you are maintaining and evolving `src/Weft/` and `bin/weft` years from now with nothing but a text editor, `flix check`, `flix test`, and your own wits—no LLMs, no guesswork.** Every one of the 131 Flix source files in `src/` (plus `bin/weft`) exists for a concrete engineering reason, and every chapter in this expanded twenty-chapter edition answers four questions without rushing:

1. **What choice did Weft make, and what failed when we tried the obvious simpler thing?**
2. **How does the code actually work, line by line, at the Flix, JVM, XNIO, and SQL wire layers?**
3. **How does it compare to mainstream ecosystems**—Rust (**Axum / Tower / Serde / SQLx**), the JVM (**Spring Boot / Netty / HikariCP / Flyway**), Elixir (**Phoenix / Plug / Ecto / Oban**), Ruby & Python (**Rails / Django / Sidekiq**), TypeScript (**Fastify / Zod / tRPC**), Go (**`net/http` / `chi`**), and Haskell (**Servant / MTL**)?
4. **Where are the landmines?** Which seemingly odd three-line loops, reachability fences, savepoint wrappers, or cast idioms will cause deadlocks, off-heap memory leaks, HTTP request smuggling, or exponential type-inference blowups if a future refactor deletes them?

### Four Recurring Field-Note Callouts

- **Design Choice** — Why a specific representation or effect signature won over the alternatives.
- **Under the Hood** — Exact JVM bytecode, Flix `0.82.3` continuation frames, Undertow/XNIO channels, or SQL catalog mechanics.
- **Mainstream Comparison** — Fair, concrete engineering trade-offs against widely deployed stacks.
- **Maintainer Landmine** — Non-obvious invariants you must preserve when editing `src/Weft/` by hand.

---

## Table of Contents

### Part I · Bedrock: Language Physics, JVM Bridges & The Network Edge
- **[01 · The Physics of the Loom: Capability Algebra & Virtual Threads](01-the-physics-of-the-loom.md)** — The 23-line core (`Handler`, `App`, `JobHandler`), why `IntoResponse` + `HttpError`/`ValidationError` beat nested `Result` towers, why Boolean effect rows + JDK 21 virtual threads are multiplicative, the six-layer `src/Weft/` dependency DAG, and a detailed trade-off comparison against six mainstream stacks.
- **[02 · Speaking JVM from Flix: Representation Patterns, Regions & Escape Hatches](02-speaking-jvm-from-flix.md)** — Single-case record enums (`Request`, `Response`, `Headers`, `Body`, `Url`), the strict taxonomy of `checked_ecast`, `checked_cast`, and the 4 sanctioned `unchecked_cast` patterns, lexical `region rc` purity vs. `Global` refs, `SyncCell[s]` dual-mode state machines, Java `def $run` bridges, `System.getProperties()` process singletons, and the 64 KiB `applyFrame` bytecode limit.
- **[03 · Inside `Weft.Server`: Undertow XNIO Event Loops, Slowloris Deadlines & Graceful Drain](03-inside-weft-server.md)** — Hopping off XNIO selectors onto virtual threads, why `MAX_ENTITY_SIZE` is `-1i64`, `Content-Length` fast rejection, monotonic `System.nanoTime()` Slow-POST channel reads, HTTP/1.1 keep-alive smuggling defense, two-thread `runWithTimeout` (`504`), mid-stream crash truncation (`exchange.getConnection().close()`), reverse-dependency shutdown, and the `JulLogger` `WeakReference` GC fence.
- **[04 · Streaming Files, Multipart Boundaries, Byte Ranges & Hot-Reloading TLS](04-streaming-multipart-static-and-hot-tls.md)** — `RequestStream` path normalization & `.tmp` cleanup across abandoned continuations, pure binary RFC 7578 `Multipart` boundary scanning with part-flood caps, `StaticFiles` strong FNV-1a64 vs. zero-byte `304` weak ETags, `FileChannel` RFC 9110 `ByteRange` (`206`/`416`) media seeking, `Compression` `q`-values & 64 MiB zip-bomb shields, and `TlsLoader`'s ASN.1 DER PKCS#1 wrapper + generation-pinned JSSE hot reload.
- **[05 · Real-Time Protocols: WebSocket Actor Trampolines, Typed `PubSub` & Server-Sent Events](05-realtime-websockets-pubsub-and-sse.md)** — Cross-Site WebSocket Hijacking (`Origin`) defense, `UndertowWs`'s lock-free per-connection actor mailbox (and the post-`set(false)` check-then-act race), strict `onOpen -> onMessage* -> onClose` ordering, XNIO off-heap `PooledByteBuffer.free()`, zero-socket `WebSocket.testExchange`, `Codec`-backed `PubSub.Topic[m]` with empty-topic GC, and CRLF-hardened `SseEvent` framing.

### Part II · Request Flow, Unified Wire Contracts & Hypermedia
- **[06 · The Effect-Accumulating Radix Router, `Accept` Negotiation & Scoped Middleware](06-effect-accumulating-radix-router.md)** — Reversed *O*(1) build lists vs. immutable `TrieNode[ef]`, keeping Boolean effect unification *O*(1) at 25+ effects with `Router.widen` + `Router.concat`, multi-name `:param` lists & suffix-bearing `*wildcard`s, the 4-state `MatchOutcome` backtracking lattice (`405 Allow`), `Res.runCollecting`, RFC 9110 `Accept` specificity/`q=0` exclusions, and strict 3-way `Cors` preflight validation.
- **[07 · Ten Projections from One Value: Inside `Weft.Codec` & `Codec.Gen`](07-inside-codec-and-gen.md)** — Why macro-free reified value records beat scattered traits, why wire `Codec` and storage `TableCodec` stay separate, curried applicative type-peeling (`ObjCodec[whole, ctor]`), non-short-circuiting `Validate` multi-field `422` accumulation, SplitMix64 `idx * 131` field decorrelation, 25% boundary-biased generators, one-fault-at-a-time negative synthesis, and `Codec`'s four honest limits.
- **[08 · Typed `Endpoint`s, HTML Form Pivots, Accessible `FormView` & OpenAPI 3.1](08-endpoints-form-pivot-formview-and-openapi.md)** — `Codec/Form.flix` using `Json` as the universal pivot for URL-encoded forms & query multi-maps, the hidden-`false` + `List.last` checkbox protocol, self-filtering `invalidFormExamples`, WCAG-accessible `FormView` auto-rendering (and password-wiping on `422`), `Endpoint` reverse URLs & `EndpointMeta` type erasure, and `OpenApi` 3.1 `$ref` component hoisting.
- **[09 · XSS-Safe Hypermedia (`Weft.View`) & Progressive `Htmx` Architecture](09-view-engine-and-progressive-htmx.md)** — Unifying attributes and DOM children in a single `Vector[View]`, three-pass `class` merging & `Frag` attribute lifting, four-layer context-sensitive XSS neutralization (`javascript:`/`data:` URLs & `</script` breakouts), `Htmx.wantsFragment` (`HX-Boosted` & `HX-History-Restore-Request` subtleties), `Vary: HX-Request` cache safety, `oob` swaps, and `HX-Redirect` sanitization.

### Part III · Defense-in-Depth Identity & Edge Security
- **[10 · Cryptographic Cookies, Lazy Sessions, Fixation Rotation & Dual-Layer CSRF](10-cookies-sessions-and-csrf.md)** — Purpose-prefixed length-delimited HMAC cookies defeating cross-cookie replay, RFC 6265 first-wins cookie parsing defeating subdomain cookie tossing, PBKDF2 600k hashing & 5M-iteration CPU DoS caps, lazy anonymous sessions, zero-downtime `withPreviousSecrets` key rotation, concurrent logout anti-resurrection (`UPDATE`/`SET XX` vs. `UPSERT`), and `Sec-Fetch-Site` + `Origin: null` + synchronizer-token CSRF.
- **[11 · Stateless Identity (`Auth`, `Jwt`, `OAuth2`/OIDC), `SafeFs` & Anti-Eviction Rate Limiting](11-jwt-oauth2-safefs-and-ratelimiter.md)** — `Auth` vs. `OptionalAuth` in effect rows, algorithm-pinned `Jwt` verifiers, strict non-malleable Base64URL pad-bit checks, RSA/Ed25519 JWK hygiene & 30s JWKS cache-busting cooldowns, OIDC PKCE `S256` & multi-audience `azp` verification, 5-layer `SafeFs` `NOFOLLOW_LINKS` ancestor symlink checks, right-to-left CIDR `X-Forwarded-For` (`::ffff:` normalization), and `RateLimiter` bounded min-heap eviction.

### Part IV · Relational Persistence, Schema Truth & Wire Drivers
- **[12 · Virtual-Thread Connection Pooling, Dual-Pool SQLite WAL & Savepoint Virtualization](12-connection-pools-sqlite-wal-and-savepoints.md)** — Why `eff Db` returns `Result` across the handler boundary and raises `DbError` at the call site, `SQLSTATE` classification, `Row` dual map+positional storage, `hasReturningClause` lexical scanning, `ConnectionPool` fair `Semaphore` + LIFO hot head / cold tail + 30s `isValid` caching + idempotent release, SQLite WAL's locked writer + parallel `query_only` reader pool, nested savepoints + `cleanupLeakedTx`, and Postgres `%3F` URL injection defense.
- **[13 · Inside `Weft.Sql.*`: Injection-Proof Relational ASTs, CTEs, Windows & Keyset Pagination](13-inside-weft-sql-ast-and-pagination.md)** — Co-located `Expr(String, List[SqlValue])` parameter alignment, `Col.eq(..., None) -> IS NULL`, empty `IN ()`, `LIKE` escaping, tautology-guarded `executeSafe`, Postgres JSONB `jsonb_exists` vs. JDBC `?` collisions, `WITH RECURSIVE` CTEs, window frames, `UNION`/`EXCEPT` subquery wrapping, SQLite `LIMIT -1 OFFSET ?`, exact CTE-lifting `toCountSql`, and overflow-safe *O*(1) composite keyset pagination.
- **[14 · `TableCodec`, Live Catalog Introspection, `Schema.diff` & Zero-Downtime Migrations](14-tablecodec-schema-diff-and-migrations.md)** — `TableCodec` curried `TableBuilder` (`encodeAll` vs. `encodeNew` auto-increment filtering), live SQLite (`PRAGMA` PK nullability & `origin == 'c'`) and PostgreSQL (`information_schema` & `pg_indexes` minus `pg_constraint`) introspection, two-way `verifyAllStrict`, Kahn BFS FK sorting in `Schema.diffSpecs`, the 6 zero-downtime rolling-deploy safety lints, reversible Flix migration synthesis, and `Migration`'s advisory locks + nested `BEGIN ... CASE ... END ... END` lexer.
- **[15 · Transactional Outbox, Attempt-Fenced Workers, `JobContract` & Cluster `Scheduler`](15-transactional-outbox-workers-and-scheduler.md)** — Eliminating the dual-write window over ambient `Db` savepoints, active-only partial unique index `idx_weft_jobs_unique_active` + savepoint race recovery, Postgres `FOR UPDATE SKIP LOCKED` vs. SQLite 16-try CAS, Kleppmann attempt fencing (`AND attempts = ?`) against zombie workers, `OutOfMemoryError` pass-through, `JobContract` type erasure, W3C `traceparent` async stitching, `WorkerHandle` interrupt-free draining, and POSIX UTC cron + multi-node CAS `Scheduler`.
- **[16 · Zero-Dependency Wire Drivers: Hardened Redis RESP2, SigV4 S3, `HttpClient`, `Mailer` & `Env`](16-redis-resp2-sigv4-s3-httpclient-mailer-env.md)** — Single-syscall UTF-8 RESP2 writes, 5-bound DoS-hardened RESP2 reads (chunked bulk payloads & tree-wide `remainingNodes` budget), `SSLSocket` `"HTTPS"` SAN checks, Lua atomic locks & fail-open `RateLimiter`, pure `{HttpClient, Clock}` AWS SigV4 `S3Storage`, `HttpClient` SSRF guards & completed-future stream-leak cleanup, CRLF-validated `Email`/`Mailer`, and accumulating `Env` + `.env` startup guards.

### Part V · Verification Engines, Operator Tooling, CLI & Solo Maintainer Craft
- **[17 · Living Specifications (`Weft.Behavior`), Virtual-Thread Pure Bridges & `ContractFuzz`](17-living-behaviors-pure-bridge-and-contract-fuzz.md)** — Multiplexing story stages and assertions over `Assert` with zero `IO`/`ThreadLocal`s, parallel-safe lexical `RecordingState` & recursive secret redaction, line-by-line anatomy of `BehaviorRunner.bridgePureApp`'s virtual-thread rendezvous queues & 50ms crash polls, zero-JS `BehaviorUi`, `TestSession` RFC 6265 cookie jar & comment-safe HTML CSRF scanner, and 3-pass `ContractFuzz`.
- **[18 · Sub-2ms Real PostgreSQL Testing: Inside `PgTestServer` & `DbTest`](18-sub-2ms-postgres-testing-pgtestserver-and-dbtest.md)** — Why Testcontainers + `TRUNCATE` stalls at 150 tests, `System.getProperties()` per-JVM cluster coordination, macOS 104-byte Unix socket path limits, `fsync=off` ephemeral `pg_ctl` tuning, SHA-256 template DBs & `STRATEGY = FILE_COPY`, lock-free `ConcurrentLinkedQueue` warm rollback pools, `SAVEPOINT _weft_stmt` `25P02` shields, `<0.3ms` dirty-only `pg_sequences` resets, and deterministic outbox draining.
- **[19 · Existential-Free `Weft.Admin`, Zero-Touch `Tracing`, Bounded `Metrics` & `Health`](19-existential-free-admin-tracing-metrics-health.md)** — Four-boundary closure erasure in a language without existentials or trait objects, `TableResource` quoted SQL & interactive facet counts, `withRowScope` post-write rollback & bulk IDOR defense, dual-layer optimistic locking, redacted field-diff auditing, DDE-safe CSV export, `Ops` panels, re-performing `Tracing` interceptors, CAS-bounded `Metrics` (`maxSeries` + `NaN` guards), and deadline-bounded `Health` draining.
- **[20 · The `bin/weft` CLI & The Solo Maintainer's Survival Playbook](20-weft-cli-and-solo-maintainer-playbook.md)** — Inside `bin/weft` (`new` multi-arch scaffolding & parent `pub mod` synthesis, `dev` watcher & `os.killpg` test-gated hot reload, `migrate` SQL linter, `spec` verifier), Algebraic Unwinding vs. JVM `Throwable`, the 4-Ring Middleware Ordering Law, the 25-Item Master Catalog of *"Weird Lines You Must Never Delete"*, the Flix Compiler Error Decoder, and step-by-step playbooks for extending Weft solo.

---

## Rebuilding & Verifying the Typeset PDF Edition

```bash
python3 tools/build-internals-book.py
python3 tools/build-internals-book.py --check
```
