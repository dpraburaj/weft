[← Chapter 10](10-outbox-workers-and-cron.md) · [Table of Contents](README.md) · [Next: Chapter 12 →](12-typed-apis-and-contract-fuzzing.md)

*Part III · Async Work, Backoffice & Contracts · Chapter 11*

# Operator Tooling Without Backdoors: `Weft.Admin`

> *An admin console that edits raw database columns behind your domain's back is not an operations tool—it is a bug generator with root credentials.*

Every real business runs on internal tooling. Five minutes after your first paying customer checks out, someone on the team needs to search orders by email, print a CSV for accounting, add a product variant, ship an order with a DHL tracking number, issue a partial goodwill refund, or check whether an outbox job failed.

Historically, engineering teams have faced an unpleasant fork in the road:

1. **Hand-build custom internal pages for every table.** Internal CRUD views, search filters, pagination controls, CSV exporters, and modal forms swallow 30–40% of product engineering time—and still end up half-finished because customer-facing work always wins sprint planning.
2. **Point an off-the-shelf database admin GUI directly at PostgreSQL.** You get instant tables on Tuesday, and corrupted domain state by Friday: a support rep changes `orders.financial_status` from `"paid"` to `"refunded"` in a raw text input without calling `PaymentGateway.refund`, without restocking inventory, without creating a credit memo, and without recording who made the change.

`Weft.Admin` resolves this tension by generating a calm, high-density, zero-JS HTMX backoffice **directly over your existing `Codec`s and domain store effects** (`CatalogStore`, `OrderStore`), complemented by built-in operations panels for your job queue, schedules, health probes, and field-level audit trail.

---

## 1. Choosing the Right Resource Abstraction: `TableResource` vs. `Resource`

`Weft.Admin` intentionally offers two levels of resource binding so you never have to compromise domain boundaries for convenience:

| Builder | Effect Footprint | Right Use Case |
|---|---|---|
| **`Admin.TableResource`** | `\ {Db, DbError}` (derived from `TableCodec[row]` + `Codec[form]`) | Pure configuration or reference tables (tax rates, redirects, feature flags, tags) where direct SQL CRUD + search + CSV export + automatic field-level diff auditing (`_weft_admin_audit`) *is* the entire domain rule. |
| **`Admin.Resource`** | **`\ YourDomainEffects`** (e.g., `\ {CatalogStore}`, `\ {OrderStore}`) | Core domain aggregates where creation, deletion, or lifecycle transitions must flow through domain store invariants—and run unchanged in **both Pure and Real** E2E tests. |

In [`book/app/src/Features/AdminAndApi.flix`](app/src/Features/AdminAndApi.flix), both `productsResource()` and `ordersResource()` use `Admin.Resource` over `CatalogStore` and `OrderStore`. That means our entire `/admin/console` carries **zero raw `Db` coupling** and is verified across both pure memory and real SQLite WAL in `Tests.flix`.

---

## 2. Zero-Duplication Catalog Management

Look at `productsResource()` in `Features/AdminAndApi.flix`:

```flix
def productsResource(): Resource[Int64, Product, ProductInput, CatalogStore] =
    Resource.make(
        "products", "Products", "Product",
        p -> "${p#id}", Int64.fromString,
        (_actor, lq) -> {
            let items = CatalogStore.listActive(Types.querySearch(lq));
            Types.makeListResult(items, Int32.toInt64(List.length(items)), Types.queryPage(lq), Types.queryPerPage(lq))
        },
        (_actor, pid) -> CatalogStore.findById(pid)
    )
        |> Resource.withRowTitle(p -> p#title)
        |> Resource.withSearchable(true)
        |> Resource.withColumns(
            Field.link("title", "Product", p -> p#title) ::
            Field.code("slug", "Slug", p -> p#slug) ::
            Field.text("price", "Price", p -> Domain.formatUsd(p#priceCents)) ::
            Field.text("stock", "Stock", p -> "${p#stock}") ::
            Nil
        )
        |> Resource.withForm(Domain.productInputCodec(), p -> {
            slug = p#slug, title = p#title, priceCents = p#priceCents, stock = p#stock
        })
        |> Resource.onCreate((_actor, inp) ->
            CatalogStore.create(inp) |> Result.map(p -> p#id)
        )
        |> Resource.withCsvExport
```

Count what we did *not* have to write:
- **No duplicate form schema:** `Resource.withForm(Domain.productInputCodec(), ...)` reuses the exact `Codec[ProductInput]` from Chapter 04. Every constraint (`slug` non-empty, `priceCents >= 100`) renders labeled HTML inputs and returns inline `422` field errors automatically.
- **No bypassed uniqueness rules:** `Resource.onCreate` delegates straight to `CatalogStore.create(inp)`.
- **Formula-injection-safe CSV export:** `|> Resource.withCsvExport` exposes `/admin/console/products/export.csv`, neutralizing spreadsheet formula prefixes (`=`, `+`, `-`, `@`) automatically so exported user strings can never execute macros in Excel or Google Sheets.
- **Global `Cmd+K` search:** Because `withSearchable(true)` is enabled, searching `"Macropad"` in `/admin/console/_search?q=Macropad` finds matching catalog items across every registered panel instantly.

---

## 3. State Transitions Instead of Raw Column Edits (`Action.withForm`)

Now look at how `ordersResource()` handles order fulfillment. Notice we deliberately do **not** attach `Resource.onUpdate` to let staff hand-edit `total_cents` or type `"shipped_ish"` into `fulfillment_status`. An order in `Weft.Admin` is a read-only ledger view equipped with explicit, typed **Domain Action Modals**:

```flix
def ordersResource(): Resource[Int64, Order, FulfillInput, OrderStore] = {
    let shipAction = Action.withForm("fulfill", "Ship & Fulfill", Domain.fulfillCodec(), (ord, inp) ->
        match OrderStore.fulfillOrder(ord#id, inp#carrier, inp#trackingNumber) {
            case Ok(updated) => ActionOutcome.OkMessage("Fulfilled ${updated#orderNumber} (${updated#trackingNumber})")
            case Err(msg)    => ActionOutcome.ErrMessage(msg)
        }
    )
        |> Action.withTone(Tone.Primary)
        |> Action.visibleWhen(o -> o#fulfillmentStatus != "fulfilled");

    Resource.make(
        "orders", "Orders", "Order",
        o -> "${o#id}", Int64.fromString,
        (_actor, lq) -> {
            let all = OrderStore.listOrders();
            Types.makeListResult(all, Int32.toInt64(List.length(all)), Types.queryPage(lq), Types.queryPerPage(lq))
        },
        (_actor, oid) -> OrderStore.findOrder(oid)
    )
        |> Resource.withRowTitle(o -> o#orderNumber)
        |> Resource.withColumns(
            Field.link("orderNumber", "Order", o -> o#orderNumber) ::
            Field.text("customerEmail", "Customer", o -> o#customerEmail) ::
            Field.text("total", "Total", o -> Domain.formatUsd(o#totalCents)) ::
            Field.code("financialStatus", "Payment", o -> o#financialStatus) ::
            Field.code("fulfillmentStatus", "Fulfillment", o -> o#fulfillmentStatus) ::
            Nil
        )
        |> Resource.withRowAction(shipAction)
        |> Resource.withCsvExport
}
```

Trace what `Action.withForm("fulfill", "Ship & Fulfill", Domain.fulfillCodec(), ...)` gives operators and engineers:

1. **Context-sensitive visibility (`Action.visibleWhen`):** On an unfulfilled order (`/admin/console/orders/1`), the primary **Ship & Fulfill** button appears in the header. Once fulfilled, the button disappears automatically—while the underlying `OrderStore.fulfillOrder` *still* enforces the server-side invariant if someone replays the `POST` URL.
2. **Codec-validated modal UI:** Clicking **Ship & Fulfill** opens `/admin/console/orders/1/actions/fulfill` with inputs derived from `Domain.fulfillCodec()` (`carrier` and `trackingNumber`), returning HTTP `422` with inline field errors if either box is submitted blank.
3. **Shared business logic:** Submitting valid tracking data calls `OrderStore.fulfillOrder`—the exact same domain effect operation our REST API will call in Chapter 12.

> [!NOTE]
> **Advanced `Weft.Admin` Capabilities in `examples/ecommerce`**
> Open [`examples/ecommerce/src/Features/Admin/AdminConsole.flix`](../examples/ecommerce/src/Features/Admin/AdminConsole.flix) to see how `Weft.Admin` scales to complex relational graphs:
> - **HTMX Inline Sub-Tables (`Inline.hasMany`):** Manage `ProductVariant` rows inline directly inside `/admin/console/products/:id` via zero-reload HTMX swaps (`/admin/console/products/1/inlines/variants`).
> - **Live Facet Counts (`Filter.select` + `Types.withFacetCounts`):** One-click status pills (`paid (42)`, `partially_refunded (3)`, `unfulfilled (7)`).
> - **Cascade Impact Previews (`Resource.withImpactPreview`):** Warns operators how many dependent products belong to a category before allowing deletion.
> - **Foreign-Key Autocomplete (`Resource.withLookup` + `Field.fkLookup`):** Replaces 10,000-option `<select>` dropdowns with debounced HTMX search pickers.

---

## 4. Built-In Operations Panels & Granular RBAC

Mounting our resources alongside live operational visibility takes ten lines:

```flix
pub def adminRoutes(): Router[{Req, HttpError, Session, Random, Clock, JobStore, CatalogStore, OrderStore, UserStore}] = {
    let site = Admin.make("Weft Desk Console")
        |> Admin.withBasePath("/admin/console")
        |> Admin.withHomeLink("Storefront", "/")
        |> Admin.register("Catalog", Admin.panel(productsResource()))
        |> Admin.register("Commerce", Admin.panel(ordersResource()))
        |> Admin.register("Operations", Ops.jobsPanelWithContracts(Checkout.jobContracts()))
        |> Admin.register("Operations", Ops.jobContractsPanel(Checkout.jobContracts()));

    Router.empty()
        |> Router.get("/admin/products/new", Catalog.newProductPage)
        |> Router.post("/admin/products", Catalog.createProductSubmit)
        |> Router.merge(Admin.toRouter(site))
        |> Router.withMiddleware(Auth.guardRole("admin"))
        |> Router.withMiddleware(Auth.sessionOrRedirect("/login", Accounts.loadPrincipal))
}
```

Look at the effect row of `adminRoutes()`:
- Because we registered `Ops.jobsPanelWithContracts` and `Ops.jobContractsPanel`, operators get both validated job cloning/re-enqueueing (with W3C `Traceparent` inspection) and `Codec`-validated enqueue forms with inline `422` feedback—and the compiler automatically added **`JobStore` and `Clock`** to `adminRoutes()`'s signature, reminding `Main.flix` and `Tests.flix` to wire `JobStore`. (You can likewise register `Ops.schedulesPanel()`, `Ops.healthPanel(readiness)`, and `Ops.auditPanel()`.)
- Outer `Auth.sessionOrRedirect` + `Auth.guardRole("admin")` lock every console route behind authenticated admin sessions, while per-resource `Resource.requirePermission` lets larger teams restrict `catalog_manager` staff from opening `orders` (`403 Forbidden`, verified in `examples/ecommerce` behavior `13.08`).

We now have two human interfaces—the storefront and the operator console—talking to `CatalogStore` and `OrderStore`. In Chapter 12, we add a third interface for machines: a stateless JWT REST API whose OpenAPI 3.1 docs and property-based fuzz tests derive automatically from the codecs we already wrote.

---

[← Chapter 10](10-outbox-workers-and-cron.md) · [Table of Contents](README.md) · [Next: Chapter 12 →](12-typed-apis-and-contract-fuzzing.md)
