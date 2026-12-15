# Weft Examples

Each directory below is a standalone Flix project demonstrating a different slice of **Weft**. Every example includes a runnable virtual-thread HTTP server (`flix run`), a test suite (`flix test`), executable **`Weft.Spec`** behavioral specifications with 100% route coverage, and the editorial **`Weft.SpecUi`** portal mounted at `http://127.0.0.1:8080/_specs` (plus Swagger UI at `/_specs/swagger`).

## Index

| Example | Highlights |
|---|---|
| [`hello-world`](hello-world/) | Routing (`:param`, query params), JSON decoding/validation, ambient cookies/headers via `Res`, `timingHeader` + `requestLogger`, and 100% pure tests with `TestClient` & `TestEffects`. |
| [`custom-effects`](custom-effects/) | Defining your own domain algebraic effects (`BookmarkStore`, `Notifier`), Bearer auth & role checks on a protected sub-router, thread-safe live IO handlers, and **zero-IO pure end-to-end HTTP tests**. |
| [`sqlite-notes`](sqlite-notes/) | Persistent REST API backed by embedded SQLite and typed `Weft.Sql.*` (`Col`/`Table`/`Query`/`Insert`/`Update`), `Migration.runAll`, `Db.transactionHttp` atomic batch rollback on `HttpError`/`DbError`, `Middleware.dbErrorToHttp` (`409 Conflict`), CORS, security headers, RBAC, and `Sqlite.withInMemory` + `TestAssert` tests. |
| [`background-jobs`](background-jobs/) | HTTP API dispatching immediate & delayed jobs via `JobQueue`, Java 21 virtual-thread `JobWorker` pool, exponential backoff retries via `JobError`, and deterministic zero-sleep pure worker tests with `JobStore.runPure` & `TestEffects.runManualClock`. |
| [`html-ssr`](html-ssr/) | Ergonomic server-rendered HTML with the pure `Weft.View` builder (`View.pageWithHead`, `clsIf`, `each`, `whenSome`), form handling, `Middleware.errorHtml`, and pure zero-IO SSR tests. |
| [`spec-driven`](spec-driven/) | Specifications in code: bidirectional `Codec`, typed `Endpoint` + `ContractRouter`, executable `Spec` + `SpecTrace` algebraic effect assertions, 100% endpoint coverage, and live `/_specs` `SpecUi` dev portal. |
| [`ecommerce`](ecommerce/) | Full real-world **Weft Roasters** e-commerce store: SSR HTML + HTMX live catalog search/filter/pagination (`Weft.Sql.*`/`Page`), HTMX cart + promo codes, SQLite sessions/CSRF/PBKDF2 auth + guest cart merge, `Validate` checkout, atomic stock decrement + transactional outbox `JobWorker`, admin RBAC + multipart binary image uploads, static assets, JSON/SSE API, and `TestSession` + `TestAssert` E2E tests. |

## Running Any Example

```bash
cd examples/hello-world

# Run tests
flix test

# Start the HTTP server on http://127.0.0.1:8080
flix run
```

## Quick `curl` Recipes

### `hello-world`

```bash
curl http://127.0.0.1:8080/health
curl 'http://127.0.0.1:8080/hello/Flix?loud=true'
curl -X POST http://127.0.0.1:8080/echo \
  -H 'Content-Type: application/json' \
  -d '{"text":"hi weft"}'
curl -i http://127.0.0.1:8080/theme/dark
```

### `custom-effects`

```bash
curl http://127.0.0.1:8080/bookmarks
curl -X POST http://127.0.0.1:8080/bookmarks \
  -H 'Authorization: Bearer editor-token' \
  -H 'Content-Type: application/json' \
  -d '{"title":"Weft","url":"https://github.com/dpraburaj/weft"}'
```

### `sqlite-notes`

```bash
curl -X POST http://127.0.0.1:8080/api/notes \
  -H 'Authorization: Bearer writer-token' \
  -H 'Content-Type: application/json' \
  -d '{"slug":"welcome","title":"Welcome","body":"Hello SQLite!"}'

curl http://127.0.0.1:8080/api/notes
```

### `background-jobs`

```bash
curl -X POST http://127.0.0.1:8080/orders \
  -H 'Content-Type: application/json' \
  -d '{"orderId":"ORD-42","email":"ada@example.com"}'

curl -X POST http://127.0.0.1:8080/orders/ORD-42/webhook
curl http://127.0.0.1:8080/jobs
```
