[← Chapter 04](04-views-htmx-and-forms.md) · [Table of Contents](README.md) · [Next: Chapter 06 →](06-setup-sessions-and-auth.md)

*Part I · The First Vertical Slice · Chapter 05*

# Single-Truth Persistence & Living Specifications

> *An untested assumption about your database schema is a bug waiting for traffic; an unread specification is a lie waiting for a release.*

Two quiet divergences haunt relational web applications as they age.

The first is **schema drift**. Migration `001` creates a table; migration `014` alters a column in staging; a developer tweaks a query mapper in Flix or Kotlin; and a slight mismatch in column nullability or integer width goes unnoticed until a production query hits a row that triggers a runtime decode failure.

The second is **specification drift**. Product managers, QA engineers, and backend developers all care deeply about user journeys, yet they typically record those journeys in separate worlds—a Markdown PRD, a QA regression checklist, and an HTTP test file full of opaque assertions. Within weeks of launch, only the test code tells the truth about what the software actually does, and non-engineers cannot read the test code.

In this chapter we close Part I by solving both divergences at once:
1. We bind our relational tables with **`Weft.Sql.TableCodec`** so typed queries, dialect-portable SQLite/PostgreSQL migrations, and strict two-way live schema verification (`DbTest.assertSchemaStrict`) derive from a single definition.
2. We pair our pure and SQLite WAL handlers inside **`Weft.BehaviorRunner`**, turning ordinary `@Test` functions into a **Living Behavior Portal (`/_behaviors`)** that Product, QA, and Engineering share from one source of truth.

---

## 1. One Table Definition, Four Jobs (`Weft.Sql.TableCodec`)

Open [`book/app/src/Shared/Schema.flix`](app/src/Shared/Schema.flix) and inspect `productsTable()`:

```flix
pub def productsTable(): TableCodec[Product] =
    TableCodec.make("products", id -> slug -> title -> price -> stock -> active -> {
        id = id, slug = slug, title = title, priceCents = price, stock = stock, active = active
    })
        |> TableCodec.id64("id", p -> p#id)
        |> TableCodec.textField("slug", p -> p#slug)
        |> TableCodec.textField("title", p -> p#title)
        |> TableCodec.int64Field("price_cents", p -> p#priceCents)
        |> TableCodec.intField("stock", p -> p#stock)
        |> TableCodec.boolField("active", p -> p#active)
        |> TableCodec.finish
```

Look familiar? `TableCodec.make` uses the exact same curried arity-tracking pattern as `Codec.obj` from Chapter 02. Every column in `"products"` is bound once—pairing its SQL column name (`"price_cents"`), its SQL/JDBC type (`BIGINT` / `Int64`), its record projection (`p -> p#priceCents`), and its positional decoder.

From that single value, Weft derives:

1. **Type-safe `SELECT` queries (`TableCodec.read` + `TableCodec.fetchAll` / `fetchOne`):** Every column in the `SELECT` list is projected in exact decoder order—no `SELECT *` breakage when column order differs across environments.
2. **Primary-key-aware `INSERT`s (`TableCodec.insertRow`):** Automatically binds all non-`id64` columns as parameterized `?` placeholders and retrieves the database-generated `Int64` primary key via `Insert.insertAndGetId`.
3. **Dialect-portable DDL migrations (`TableCodec.withUnique` / `withIndex` / `toTableSpec` + `Schema.diffSpecs`):**

```flix
pub def allTableSpecs(): List[(TableDef, List[IndexDef])] =
    TableCodec.toTableSpec(productsTable()) ::
    TableCodec.toTableSpec(usersTable()) ::
    TableCodec.toTableSpec(ordersTable()) ::
    Nil

pub def migrations(dialect: Dialect): List[Migration] = {
    let specs = allTableSpecs();
    Schema.toMigration(1, "init_shop_schema", dialect, List.map(fst, specs), List.flatMap(snd, specs)) :: Nil
}
```

> [!WARNING]
> **The SQLite `AUTOINCREMENT` Portability Trap**
> Hand-written SQL migrations frequently include `id INTEGER PRIMARY KEY AUTOINCREMENT` (valid on SQLite, syntax error on PostgreSQL) or `id BIGSERIAL PRIMARY KEY` with `BOOLEAN` literals `TRUE`/`FALSE` (valid on PostgreSQL, subtly different storage affinity on SQLite).
>
> Passing `Db.dialect()` into `Schema.migrations(Db.dialect())` resolves those dialect differences mechanically: `TableCodec.id64` emits `INTEGER PRIMARY KEY` on SQLite and `BIGSERIAL PRIMARY KEY` on PostgreSQL, `TableCodec.boolField` handles `0`/`1` ↔ `Bool` on SQLite and native `BOOLEAN` on PostgreSQL, and `Migration.runAll` records SHA-256 migration checksums so tampered historical migrations fail fast on startup.

4. **Strict two-way schema drift & declarative diff verification (`DbTest.assertSchemaStrict` + `DbTest.assertNoSpecDiff`):**

```flix
DbTest.assertSchemaStrict(Schema.allTableDefs());
DbTest.assertNoSpecDiff(Schema.allTableSpecs(), Nil)
```

Unlike one-way checks that only test whether a query happens to succeed on three test rows, `assertSchemaStrict` and `assertNoSpecDiff` introspect the live database metadata (`PRAGMA table_info` / `index_list` on SQLite; `information_schema.columns` / `pg_indexes` on PostgreSQL) in **both directions**:
- Every table, column, type affinity, `NOT NULL` constraint, and index declared in `allTableSpecs()` must exist in the live database.
- Every application table present in the live database (ignoring Weft's internal `_weft_*` tables) must have a corresponding `TableCodec`. When drift exists, `Schema.diffSpecs` synthesizes the exact reversible `Migration.makeReversible(...)` snippet and flags zero-downtime hazards (`ADD_NOT_NULL_NO_DEFAULT`, `UNINDEXED_FOREIGN_KEY`, `DROP_TABLE_DESTRUCTIVE`), and `./bin/weft migrate status|lint|make` brings the same workflow to the CLI.

---

## 2. Implementing `Catalog.runWithDb`

With `Schema.productsTable()` in place, our database handler in [`book/app/src/Features/Catalog.flix`](app/src/Features/Catalog.flix) is straightforward, parameterized SQL builder code:

```flix
pub def runWithDb(f: Unit -> a \ ef): a \ (ef - CatalogStore) + {Db, DbError} =
    run {
        f()
    } with handler CatalogStore {
        def listActive(qRaw, k) = {
            let tc = Schema.productsTable();
            let allActive = TableCodec.read(tc)
                |> Query.whereEq("active", SqlValue.bool(true))
                |> Query.orderByAsc("id")
                |> TableCodec.fetchAll(tc);
            let q = String.toLowerCase(String.trim(qRaw));
            let filtered = if (String.isEmpty(q)) allActive
                else List.filter(p ->
                    String.contains({substr = q}, String.toLowerCase(p#title)) or
                    String.contains({substr = q}, String.toLowerCase(p#slug))
                , allActive);
            k(filtered)
        }
        def findBySlug(sl, k) = {
            let tc = Schema.productsTable();
            k(TableCodec.read(tc) |> Query.whereEq("slug", SqlValue.text(sl)) |> TableCodec.fetchOne(tc))
        }
        def findById(pid, k) = {
            let tc = Schema.productsTable();
            k(TableCodec.read(tc) |> Query.whereEq("id", SqlValue.int64(pid)) |> TableCodec.fetchOne(tc))
        }
        def create(inp, k) = ...
        def deductStock(pid, qty, k) = ...
    }
```

Look at the outer effect delta: `(ef - CatalogStore) + {Db, DbError}`. Notice `Catalog.runWithDb` still does **not** mention `Sqlite` or `Postgres`. `Db` itself is an algebraic effect. Swapping from an embedded SQLite WAL file (`Sqlite.runWith(db)`) to a 20-connection PostgreSQL pool (`Postgres.runWith(pool)`) happens one layer further out in `Main.flix`—zero lines of `Catalog.runWithDb` change.

> [!IMPORTANT]
> **SQLite WAL vs. PostgreSQL: Choosing Your Production Engine**
> Because `Weft.Db` supports both engines cleanly, pick based on deployment topology rather than framework limitations:
> - **SQLite WAL (`Weft.Db.Sqlite` with `withReadPoolSize(4)`):** Single-binary deployment, zero external database daemon, concurrent readers alongside a serialized writer, easily handling thousands of reads/sec and hundreds of transactional writes/sec on modern NVMe SSDs. Ideal for self-hosted appliances, single-node SaaS apps, edge deployments, and `book/app/`.
> - **Pooled PostgreSQL (`Weft.Db.Postgres`):** True multi-writer row-level concurrency, `FOR UPDATE SKIP LOCKED` multi-node job workers, rich CTE/window analytics, and zero-downtime horizontal app scaling across multiple machines. Ideal for multi-node production systems like `examples/ecommerce/`.

---

## 3. Dual-Mode Verification & the Lifetime Subtlety of `bridgePureApp`

Now open [`book/app/test/Tests.flix`](app/test/Tests.flix) and look at how `makeRunner` pairs our pure handler stack and our real SQLite WAL stack into a single `DualRunner`:

```flix
def makeRunner(withOwner: Bool): DualRunner = {
    let users = if (withOwner) seededOwner() :: Nil else Nil;
    let runPure = sc ->
        BehaviorRunner.bridgePureApp(
            serve -> {
                let app = DeskApp.build(testSecret(), 1000);
                let _ = TestEffects.runWebInfra(fixedNowMs(), 42i64, Map.empty(), () ->
                    run { serve(app) }
                        with Checkout.runPure
                        with Catalog.runPure(seedProducts())
                        with Accounts.runPure(users)
                        with Checkout.runSandboxGateway(testWebhookSecret())
                        with JobQueue.runWithStore
                        with JobStore.runPure
                );
                ()
            },
            fixedNowMs(),
            sc
        );

    let runReal = sc ->
        DbTest.withTempWalDb("weft-desk", 4, db -> {
            // Run migrations, seed catalog, wire LiveEdge.wireSqliteApp(db, ...)
            ...
            sc(ctx, ioApp)
        });

    BehaviorRunner.make(runPure, runReal)
}
```

Pause and study the placement of `run { serve(app) } with Catalog.runPure(...)` inside `bridgePureApp`. There is a profound lesson about stateful effect handlers right there.

> [!TIP]
> **Why `bridgePureApp` Runs Your Pure Stack on a Virtual Thread**
> A multi-step E2E scenario makes *several* sequential HTTP requests (`POST /login`, `GET /admin/products/new`, `POST /admin/products`, `GET /products/desk-mat-wool`) and expects state created in request #3 to still exist in request #4.
>
> In SQLite or PostgreSQL (`runReal`), durability across requests comes from the database `db` allocated outside `req -> ...`. In pure mode (`runPure`), state lives inside the `region rc { let itemsRef = Ref.fresh(...); ... }` block of `Catalog.runPure` and `TestEffects.runWebInfra`.
>
> If you mistakenly installed `Catalog.runPure` *inside* a per-request function (`req -> run { app(req) } with Catalog.runPure(...)`), each HTTP request would enter and exit its own `region rc`, wiping `itemsRef` clean after every response. `BehaviorRunner.bridgePureApp` solves this cleanly: it enters your pure `run { ... } with ...` handler stack **once** on a lightweight virtual thread, hands the test scenario a standard `App[IO]` handle over a synchronous handoff queue, and keeps all pure `Ref` state alive across the entire user journey until the scenario finishes.

When you run `flix test`:
- Default (`E2E_MODE=both`) runs every scenario against **Pure** first, then **Real SQLite WAL**, recording both timings (`Pure ✓ 2ms`, `Real ✓ 9ms`) and failing immediately if the two backends ever disagree.
- `E2E_MODE=pure flix test` runs only the zero-IO pass.
- `E2E_MODE=real flix test` runs only the database pass.

---

## 4. Tests That Double as Product Onboarding (`/_behaviors`)

Let's look at how a single test in `Tests.flix` reads—both in Flix source and in the rendered `/_behaviors` portal:

```flix
@Test
pub def test0201HtmxCatalogSearchAndInline422FormValidation(): Unit \ {IO, Assert} =
    behavior(
        "02 Catalog & Discovery",
        "Admin",
        "02.01 Filter catalog via HTMX and validate new product form with inline 422 errors (builds on 01.01)",
        (_ctx, app) -> region rc {
            let shopper = TestSession.make(rc) |> TestSession.withAutoCsrf(true);
            let admin = TestSession.make(rc) |> TestSession.withAutoCsrf(true);

            Behavior.action("Shopper filters catalog fragment via HX-Request", () -> {
                let fragReq = Request.get("/?q=Macropad") |> Request.withHeader("HX-Request", "true");
                let frag = TestSession.send(fragReq, app, shopper);
                TestAssert.ok(frag);
                TestAssert.bodyContainsText("CNC Rotary Macropad", frag);
                TestAssert.bodyNotContains("Studio USB-C DAC", frag)
            });

            Behavior.action("Admin receives inline 422 validation errors on invalid product form", () -> {
                let _ = TestSession.submitLoginForm("/login",
                    ("email", "owner@weftdesk.dev") :: ("password", "admin1234") :: Nil, app, admin);
                let _ = TestSession.get("/admin/products/new", app, admin);
                let bad = TestSession.postForm("/admin/products",
                    ("slug", "") :: ("title", "") :: ("priceCents", "10") :: ("stock", "5") :: Nil,
                    app, admin
                );
                TestAssert.status(422, bad)
            });

            Behavior.action("Admin publishes a valid product and shopper views its detail page", () -> {
                let ok = TestSession.postForm("/admin/products",
                    ("slug", "desk-mat-wool") :: ("title", "Merino Studio Desk Mat") ::
                    ("priceCents", "4500") :: ("stock", "8") :: Nil,
                    app, admin
                );
                TestAssert.redirectsTo("/products/desk-mat-wool", ok);
                let pdp = TestSession.get("/products/desk-mat-wool", app, shopper);
                TestAssert.ok(pdp);
                TestAssert.bodyContainsText("Merino Studio Desk Mat", pdp);
                TestAssert.bodyContainsText("$45.00", pdp)
            })
        }
    )
```

Notice how `Behavior.action` and `TestAssert.*` work together without global mutable state:
- Both `Behavior.action` and `TestAssert` carry only `\ Assert` (zero `IO`, zero thread-unsafe globals), so parallel test execution never tangles steps from concurrent tests.
- Every sensitive form field or JSON key (`password`, `token`, `_csrf`, `secret`, `authorization`) is automatically redacted (`••••` / `[REDACTED]`) by `Weft.Behavior.redactPayload` before writing `build/behaviors/*.json`.
- Mounting `BehaviorUi.serve(DeskApp.behaviorPortal(), coreIo)` in `Main.flix` serves the zero-JS specification portal at `/_behaviors`, a PR-diffable Markdown specification at `/_behaviors/spec.md`, and a machine-readable summary at `/_behaviors/report.json`.

### Three Rules for Crisp Living Specifications

1. **One user journey per behavior card; one state outcome per `Behavior.action`.** Never combine `200 OK` creation and a subsequent `404 Not Found` deletion check inside the same `Behavior.action`—give each step its own narrative headline so its verified checklist never looks self-contradictory.
2. **Order behaviors as a numbered product journey (`01`, `01.01`, `02`, `02.01`).** Prefixing areas and titles with zero-padded hierarchical numbers keeps `/_behaviors` and `/_behaviors/spec.md` in natural onboarding order rather than alphabetical chaos.
3. **Prune stale JSON files when renaming titles:** `Weft.Behavior` writes one file per slugged `<area>-<title>`, so run `rm -rf build/behaviors && flix test` whenever you reorganise behavior titles.

### Summary of Part I
We have taken our first vertical slice all the way from a pure domain effect (`CatalogStore`) through XSS-safe HTMX hypermedia (`View`, `Htmx`, `Codec`, `FormView`) to dialect-portable SQL persistence (`TableCodec`, `assertSchemaStrict`) and dual-mode Living Behaviors (`BehaviorRunner`).

In **Part II**, we tackle the state machines where subtle bugs cost real money and security: Day-0 store bootstrap and session/CSRF fixation defense, pure integer-cent pricing, atomic checkout transactions with pluggable payment effects, and signed asynchronous webhooks.

---

[← Chapter 04](04-views-htmx-and-forms.md) · [Table of Contents](README.md) · [Next: Chapter 06 →](06-setup-sessions-and-auth.md)
