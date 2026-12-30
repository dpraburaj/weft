[← Previous: Chapter 18](18-sub-2ms-postgres-testing-pgtestserver-and-dbtest.md) · [Table of Contents](README.md) · [Next: Chapter 20 →](20-weft-cli-and-solo-maintainer-playbook.md)

*Part V · Verification Engines, Operator Tooling, CLI & Solo Maintainer Craft · Chapter 19*

# Existential-Free `Weft.Admin`, Zero-Touch `Tracing`, Bounded `Metrics` & `Health`

> *When a language gives you neither runtime reflection nor `Box<dyn Trait>`, you cannot hide behind magic. You are forced to find the exact seam where a polymorphic type stops mattering—and erase it into plain closures.*

Every serious production service eventually needs two operational backbones:
1. **A hardened operator console (`Weft.Admin`, `11` modules, `6,452` lines)**—so support engineers and on-call operators can search customers via `Cmd+K`, inspect master-detail line items, trigger validated refund or fulfillment modals, audit field-level diffs, export formula-safe CSVs, and replay dead-letter jobs *without* SSHing into `psql` and bypassing domain invariants.
2. **Zero-ceremony production observability (`Weft.Tracing` `920` lines, `Weft.Metrics` `602` lines, `Weft.Health` `426` lines, plus `Middleware.requestLoggerJson`)**—so SQL queries, outbound HTTP calls, and async background jobs correlate end-to-end without `-javaagent` bytecode magic, without `ThreadLocal` context leaks across virtual threads, and without crashing Prometheus under high-cardinality URL scans.

Both subsystems solved deep type-system and concurrency engineering problems inside `src/Weft/`. Let's open every module and examine how they work.

---

## 1. Four-Boundary Closure Erasure & Effect Folding in `Weft.Admin`

### The Type-System Puzzle: Heterogeneous Registries Without Existentials

Look at the 11 modules comprising `Weft.Admin`:

| Module | Lines | Role in the Admin Architecture |
|---|---|---|
| [`src/Weft/Admin.flix`](../src/Weft/Admin.flix) | `308` | List-free `AdminSite[ef]` effect folder, RBAC `buildNavGroups`, dashboard, and `/_search` router |
| [`src/Weft/Admin/Types.flix`](../src/Weft/Admin/Types.flix) | `484` | `Perm` RBAC enum, `ListQuery`, `ListResult`, `ActionOutcome`, `SiteContext`, `csvEscapeSafe`, `sanitizeReturnUrl` |
| [`src/Weft/Admin/Action.flix`](../src/Weft/Admin/Action.flix) | `235` | Boundary 1: erasing `Codec[inp]` into `RowAction[row, ef]` plus `BulkAction[id, ef]` |
| [`src/Weft/Admin/Inline.flix`](../src/Weft/Admin/Inline.flix) | `375` | Boundary 2: erasing `(childId, childRow, Codec[childForm])` into HTMX `InlineSection[parentId, ef]` |
| [`src/Weft/Admin/Resource.flix`](../src/Weft/Admin/Resource.flix) | `1,015` | Boundary 3: pre-compiling 15 CRUD/CSV/lookup/action/inline routes into `AdminPanel[ef]` |
| [`src/Weft/Admin/TableResource.flix`](../src/Weft/Admin/TableResource.flix) | `803` | Whitelisted `TableCodec` SQL engine, self-excluding facet `GROUP BY`s, `withRowScope`, and optimistic CAS |
| [`src/Weft/Admin/Field.flix`](../src/Weft/Admin/Field.flix) | `530` | Typed `Column[row]` formatters, 15 `Widget` form overrides (including `FkLookup`), and `Fieldset` layouts |
| [`src/Weft/Admin/Filter.flix`](../src/Weft/Admin/Filter.flix) | `175` | `FilterKind` (`Exact`, `BoolFacet`, `DateRange`, `NumRange`, `TextContains`) and whitelisted `parseListQuery` |
| [`src/Weft/Admin/Audit.flix`](../src/Weft/Admin/Audit.flix) | `363` | `_weft_admin_audit` schema (migration `1008`), secret-redacting `computeDiffJson`, and diff timeline views |
| [`src/Weft/Admin/Ops.flix`](../src/Weft/Admin/Ops.flix) | `597` | Drop-in operational panels: `_jobs`, `_job_contracts`, `_schedules`, `_health`, and `_audit` |
| [`src/Weft/Admin/Ui.flix`](../src/Weft/Admin/Ui.flix) | `1,567` | Zero-build server-rendered HTML/CSS/HTMX workspace, `Cmd+K` search dialog, facet rail, and conflict banners |

Pause and appreciate what happens when an application builds one `AdminSite`:
- Panel 1 (`products`) has `id = Int64`, `row = ProductRow`, `form = ProductInput`, effect `{CatalogStore}`, a `"Restock"` modal taking `Codec[RestockForm]`, a `"Discontinue"` modal taking `Codec[DiscontinueForm]`, and an inline `List[VariantRow]` (`childId = String`, `childForm = VariantForm`).
- Panel 2 (`tenants`) is a `TableResource` with `id = String` (UUID), `row = TenantRow`, `form = TenantForm`, effect `{Db, DbError, Clock}`.
- Panel 3 (`_jobs`) is `Ops.jobsPanelWithContracts(...)` over `{JobStore, Clock}`.

In Django Admin or Rails ActiveAdmin, everything is untyped runtime reflection. In Java (`List<Resource<?, ?, ?>>`), Rust (`Vec<Box<dyn AdminPanel>>`), or Haskell (`forall id r f. AnyResource (Resource id r f)`), you erase differing type parameters behind wildcards, trait objects, or existential types.

**Flix `0.82.3` has NO wildcards, NO trait objects, NO existential `forall` data wrappers, and NO runtime reflection.** You cannot even put `Resource[Int64, ProductRow, ...]` and `Resource[String, TenantRow, ...]` into the same `List`!

How does `Weft.Admin` erase **seven distinct type parameters** (`inp`, `childId`, `childRow`, `childForm`, `id`, `row`, `form`) *and* compose heterogeneous algebraic effect rows (`{CatalogStore}` + `{Db, DbError, Clock}` + `{JobStore, Clock}`) with **100% static type safety and zero `unchecked_cast`s on user data**?

**By erasing each type parameter into plain closures at the exact boundary where its concrete structure stops being needed externally—and folding heterogeneous effects directly into `AdminSite` without ever allocating a `List[AdminPanel]`!**

```mermaid
flowchart TD
    B1["Boundary 1: Action.withFormWidgets\nCloses over Codec[inp] inside renderForm & runRaw"] --> RA["RowAction[row, ef]\n(inp erased!)"]
    B2["Boundary 2: Inline.finish\nCloses over childId, childRow & Codec[childForm]\ninside render, handleCreate, handleUpdate, handleDelete"] --> IS["InlineSection[parentId, ef]\n(childId, childRow, childForm erased!)"]
    RA --> RES["Resource[id, row, form, ef]"]
    IS --> RES
    RES --> B3["Boundary 3: Resource.toPanel\nPre-compiles all 15 CRUD/CSV/lookup/action/inline routes\n& globalSearch -> List[SearchHit]"]
    B3 --> AP["AdminPanel[ef]\n(id, row, form erased! Only ef: Eff remains!)"]
    AP --> B4["Boundary 4: Admin.register(groupName, panel, site)\nFolds mountAll Router & searchAll closure directly\n(NO List[AdminPanel] ever allocated!)"]
    B4 --> SITE["AdminSite[ef1 + ef2 + ...]"]
```

Let's read the actual Flix code at all four closure-erasure boundaries—this pattern is your master blueprint whenever you build extensible plugin systems in Flix.

### Boundary 1: Erasing Modal Form Types in `Action.withFormWidgets` (`Action.flix:99-131`)

A single `Order` detail page may offer three action modals with completely unrelated form schemas: `"Refund"` (`Codec[RefundInput]`), `"Ship"` (`Codec[TrackingInput]`), and `"Reassign"` (`Codec[AssigneeInput]`). Look at [`src/Weft/Admin/Action.flix:99-131`](../src/Weft/Admin/Action.flix):

```flix
pub def withFormWidgets(
    slug: String,
    label: String,
    inputCodec: Codec[inp],
    widgets: Map[String, Widget],
    execFn: (row, inp) -> ActionOutcome \ ef
): RowAction[row, ef] =
    RowAction.RowAction({
        slug           = slug,
        label          = label,
        description    = None,
        tone           = Tone.Primary,
        confirmMessage = None,
        permission     = Some(Perm.RunAction(slug)),
        visibleWhen    = _ -> true,
        hasForm        = true,
        renderForm     = (vals, errs, csrfTok) -> {
            let fv = FormView.fromMap(inputCodec, vals, errs)
                |> FormView.withCsrf(csrfTok)
                |> FormView.withIdPrefix("act-${slug}-");
            View.frag(Vector#{
                FormView.csrfInput(fv),
                FormView.errorSummary(fv),
                Field.renderFormBody(inputCodec, Nil, widgets, fv)
            })
        },
        runRaw         = (r, rawForm) -> {
            match Codec.decodeFormMap(inputCodec, rawForm) {
                case Err(errs) => Err(errs)
                case Ok(inp)   => Ok(execFn(r, inp))
            }
        }
    })
```

Ask yourself: *what does `Resource.toPanel` actually need to do with an action form?* Only two operations:
1. Render HTML inputs from a `Map[String, String]` of submitted values + `ValidationErrors` (`renderForm`), and
2. Decode a submitted `Map[String, String]` and execute the business action against `row` (`runRaw`).

Once `renderForm` and `runRaw` close over `inputCodec: Codec[inp]` and `execFn`, `inp` never needs to appear in `RowAction[row, ef]`'s type signature! Notice also the default RBAC hook: every action automatically defaults to `Some(Perm.RunAction(slug))` unless explicitly relaxed with `Action.allowAll`.

### Boundary 2: Erasing Master-Detail Child Types in `Inline.finish` (`Inline.flix:22-31`, `134-330`)

An `Order` (`parentId = OrderId`) detail view might embed `InlineSection[OrderId, ef]` tables for line items (`childId = Int64`), fulfillment packages (`childId = String`), and support notes (`childId = NoteId`). In [`src/Weft/Admin/Inline.flix:22-31`](../src/Weft/Admin/Inline.flix):

```flix
pub enum InlineSection[parentId: Type, ef: Eff] {
    case InlineSection({
        slug         = String,
        title        = String,
        render       = (String, String, parentId, Option[(Map[String, String], ValidationErrors)], Option[String]) -> View \ ef,
        handleCreate = (parentId, Map[String, String]) -> Result[ValidationErrors, ActionOutcome] \ ef,
        handleUpdate = (parentId, String, Map[String, String]) -> Result[ValidationErrors, ActionOutcome] \ ef,
        handleDelete = (parentId, String) -> ActionOutcome \ ef
    })
}
```

While `InlineBuilder[parentId, childId, childRow, childForm, ef]` is still open, callers attach typed `Inline.columns`, `Inline.toForm`, `Inline.onCreate`, `Inline.onUpdate`, and `Inline.onDelete`. Calling `Inline.finish` (`lines 134-330`) closes over `parseChildId: String -> Option[childId]`, `listFn: parentId -> List[childRow] \ ef`, and `formCodec: Codec[childForm]`, wiring progressive-enhancement HTMX forms (`hx-post`, `hx-target="#wa-inline-${r#slug}"`, `hx-swap="outerHTML"`) that swap the `<section>` fragment in place for HTMX requests *and* degrade cleanly to `303 See Other` flash redirects when JavaScript is disabled!

### Boundary 3: Pre-Compiling the 15-Route Table in `Resource.toPanel` (`Resource.flix:95-107`, `402-1013`)

Inside `Resource.toPanel(res: Resource[id, row, form, ef]): AdminPanel[ef]`, `id`, `row`, and `form` are still statically in scope for one final function body. `toPanel` uses them to construct two closures (`mountRoutes` and `globalSearch`) inside `AdminPanel[ef]`:

```flix
pub enum AdminPanel[ef: Eff] {
    case AdminPanel({
        slug          = String,
        title         = String,
        singularTitle = String,
        description   = Option[String],
        badge         = Option[String],
        searchable    = Bool,
        canCreate     = Bool,
        mountRoutes   = (Unit -> SiteContext \ {Req, Session, Random, Auth}) -> Router[ef + {Req, HttpError, Session, Random, Auth}],
        globalSearch  = (String, Principal, String, Int32) -> List[SearchHit] \ ef
    })
}
```

Look at the complete **15-route REST + HTMX table** pre-compiled onto a `Router` inside `mountFn` (`Resource.flix:965-980`):

| # | HTTP Route | Permission Checked | Behavior (`HTMX` & Full-Page SSR) |
|---|---|---|---|
| `1` | `GET /<slug>` | `Perm.View` | Parses `Filter.parseListQuery`, renders `Ui.tableFragment` on `Htmx.wantsFragment()` or full `Ui.listPage` |
| `2` | `GET /<slug>/export.csv` | `Perm.Export` | Exports up to 200 filtered rows via `Types.csvEscapeSafe` (`text/csv; charset=utf-8`) |
| `3` | `GET /<slug>/_lookup` | `Perm.View` | Foreign-key autocomplete combobox fragment (`LookupOption`, limit 12) |
| `4` | `GET /<slug>/new` | `Perm.Create` | Blank `FormView` create page (`404` if `createFn` or `formCodecOpt` absent) |
| `5` | `POST /<slug>` | `Perm.Create` | Decodes `Codec.decodeFormMap` (`422` on error), runs `createFn`, logs `"create"` audit diff, `303` to detail |
| `6` | `GET /<slug>/:id` | `Perm.View` | Detail cards, visible row actions, `_version` hidden input, inline child tables, and audit history |
| `7` | `POST /<slug>/:id` | `Perm.Edit` | Dual-layer `_version` conflict check (`409`), `decodeFormMap` (`422`), `updateFn`, `"update"` audit diff |
| `8` | `GET /<slug>/:id/delete` | `Perm.Delete` | Delete confirmation page running `impactPreviewFn` (`CascadeImpact` dependent row counts!) |
| `9` | `POST /<slug>/:id/delete` | `Perm.Delete` | Executes `deleteFn`, logs `"delete"` before-snapshot diff to `_weft_admin_audit`, `303` to list |
| `10` | `GET /<slug>/:id/actions/:action` | `actionPerm` (`RunAction(slug)`) | Renders standalone typed `Action.renderActionForm` page |
| `11` | `POST /<slug>/:id/actions/:action` | `actionPerm` (`RunAction(slug)`) | Runs `Action.runRowAction` (`422` re-render on `Codec` error), records `"action:<slug>"` audit entry |
| `12` | `POST /<slug>/bulk/:action` | `bulkPerm` (`RunAction(slug)`) | Filters IDs through `getFn(c#actor, cid)` (IDOR shield!), runs `Action.runBulk`, logs `"bulk:<slug>"` |
| `13` | `POST /<slug>/:id/inlines/:inline` | `Perm.Edit` | Creates inline child row; returns `200`/`422` `<section>` fragment on HTMX or `303` flash redirect |
| `14` | `POST /<slug>/:id/inlines/:inline/:childId` | `Perm.Edit` | Updates inline child row via HTMX fragment swap or `303` redirect |
| `15` | `POST /<slug>/:id/inlines/:inline/:childId/delete` | `Perm.Edit` | Deletes inline child row via HTMX fragment swap or `303` redirect |

Meanwhile, `globalSearchFn` (`Resource.flix:983-1000`) runs `r#listFn(actor, Types.withSearch(qText, Types.emptyQuery(limit)))` on any `searchable` resource and projects every matching `row` into a uniform `SearchHit` record (`resourceSlug`, `resourceTitle`, `id`, `title`, `subtitle`, `href`). Every concrete domain type (`id`, `row`, `form`) has now been completely erased!

### Boundary 4: List-Free Heterogeneous Effect Folding in `Admin.register` (`Admin.flix:34-47`, `155-187`)

One subtle hurdle remains: `productsPanel` has type `AdminPanel[{CatalogStore}]`, while `jobsPanel` has type `AdminPanel[{JobStore, Clock}]`. Even after erasing `id`, `row`, and `form`, their effect parameters `ef1` and `ef2` differ—so you *still* cannot store them in a `List[AdminPanel[ef]]` without forcing callers to manually pre-widen every panel to the final application effect row!

Read `Admin.register` in [`src/Weft/Admin.flix:155-187`](../src/Weft/Admin.flix) verbatim:

```flix
pub def register(
    groupName: String,
    p: AdminPanel[ef1],
    site: AdminSite[ef2]
): AdminSite[ef1 + ef2] = {
    let AdminSite.AdminSite(s) = site;
    let slug = Resource.panelSlug(p);
    let title = Resource.panelTitle(p);
    let badge = Resource.panelBadge(p);
    let canCreate = Resource.panelCanCreate(p);
    let nextNav = List.append(s#navMeta, (groupName, slug, title, badge, canCreate) :: Nil);
    let prevMount = s#mountAll;
    let prevSearch = s#searchAll;
    AdminSite.AdminSite({
        title          = s#title,
        basePath       = s#basePath,
        homeLink       = s#homeLink,
        htmxUrl        = s#htmxUrl,
        authorize      = s#authorize,
        navMeta        = nextNav,
        dashboardKpis  = () -> checked_ecast((s#dashboardKpis)()),
        recentActivity = () -> checked_ecast((s#recentActivity)()),
        mountAll       = getCtx -> Router.merge(Resource.mountPanel(getCtx, p), prevMount(getCtx)),
        searchAll      = (basePath, actor, authFn, qText, limit) -> {
            let prevHits = prevSearch(basePath, actor, authFn, qText, limit);
            if (authFn(actor, slug, Perm.View)) {
                List.append(prevHits, Resource.searchPanel(basePath, actor, qText, limit, p))
            } else {
                prevHits
            }
        }
    })
}
```

Look how clean that fold is:
- **`AdminSite[ef]` stores NO list of panels!** Pure navigation metadata (`(groupName, slug, title, badge, canCreate)`) appends to `navMeta` so `buildNavGroups` (`Admin.flix:219-245`) can filter sidebar links and `"+ New"` buttons dynamically per signed-in `Principal` (`authorize(actor, slug, Perm.View)` and `Perm.Create`).
- `mountAll` folds via effect-accumulating `Router.merge`, `dashboardKpis` and `recentActivity` widen via `checked_ecast`, and `searchAll` chains `prevSearch` with `Resource.searchPanel`—checking `if (authFn(actor, slug, Perm.View))` **before** invoking `searchPanel` so `Cmd+K` global search (`GET /admin/_search?q=...`, `5` hits per panel) never leaks records from panels an operator lacks `Perm.View` to read!

---

## 2. Inside `TableResource`, `Audit`, `Types` & `Ops`: Five Hardened Operator Defenses

Admin consoles hold elevated privileges—meaning an SQL injection, cross-tenant IDOR, silent lost update, secret leak in audit logs, or spreadsheet formula injection in CSV export is a P0 vulnerability. Let's inspect the five defenses built directly into `src/Weft/Admin/`.

### 1. Whitelisted Quoted SQL & Self-Excluding Facet `GROUP BY` Queries (`TableResource.flix:352-536`)

Open [`src/Weft/Admin/TableResource.flix`](../src/Weft/Admin/TableResource.flix). When `TableResource.toResource` (`lines 546-795`) compiles a `TableCodec[row]` (`makeId64` or `makeTextPk`) into SQL handlers:
- **Identifier Whitelisting & Quoting:** It builds `validCols: Set[String]` directly from `TableCodec.columns(tc)` (`line 549`) and quotes every table and column name via `Dialect.quoteIdent` (safely handling SQL reserved words like `"order"`, `"user"`, or `"group"`). Any `?sort=<col>` outside `allowedSortSet` silently falls back to `defaultSortCol` / `pkCol` (`lines 576-583`); any `?f_<key>=` not declared on `FilterSpec` is dropped at the HTTP edge by `Filter.parseListQuery` (`Filter.flix:111-173`).
- **Wildcard-Escaped Dialect Search & Typed Filter Binding:** `escapeLikePattern` (`lines 352-356`) escapes `\`, `%`, and `_` before binding `ILIKE ? ESCAPE '\'` on PostgreSQL or `LOWER(CAST("col" AS TEXT)) LIKE LOWER(?) ESCAPE '\'` on SQLite (`lines 418-425`). `bindTypedFilterValue` (`lines 364-393`) inspects `ColumnDef#sqlType` so boolean facets bind native `Bool` on PostgreSQL and `1`/`0` on SQLite!
- **Interactive Self-Excluding Facet Counts (`computeFacetCounts`, `TableResource.flix:497-536`):**
  Look at lines 519–522 inside `computeFacetCounts`:
  ```flix
  let (whereSql, params) = buildWhere(
      dialect, validCols, colTypes, searchCols, filters, scopeOpt, lq, Some(fk)
  );
  let sql = "SELECT CAST(${qcol} AS TEXT) AS fval, COUNT(*) AS cnt FROM ${tableQuoted} ${whereSql} GROUP BY ${qcol}";
  ```
  Why pass `excludeFilterKey = Some(fk)` to `buildWhere` when counting facet `fk`? Suppose an operator clicks `Status: Pending (12)` in the filter sidebar. If the `GROUP BY "status"` query included `WHERE "status" = 'pending'`, then `Paid (84)` and `Refunded (3)` would suddenly drop to `0` and disappear from the sidebar, preventing the operator from switching statuses in one click! Excluding *only* `fk`'s own filter while keeping active search terms, `scopeOpt` tenant predicates, and all *other* active facets gives e-commerce-grade interactive facet counts.

### 2. Full-Lifecycle Multi-Tenant `withRowScope` Post-Write Rollback & Bulk IDOR Shield

Most admin frameworks filter `SELECT` queries by `tenant_id`, **and then forget that an attacker can POST a forged `tenant_id = 999` in a create/edit form or POST cross-tenant IDs to a bulk action!**

Read `createFn` (`TableResource.flix:620-657`) and `updateFn` (`lines 659-704`) verbatim:

```flix
// Inside createFn's Db.transaction (TableResource.flix:642-649):
match createdRes {
    case Ok(idVal) if Option.nonEmpty(scopeOpt) =>
        if (Option.isEmpty(getFn(actor, idVal)))
            DbError.raise(Kind.ConstraintViolation, "Created ${r#singularTitle} is outside your authorized scope")
        else
            Ok(idVal)
    case other => other
}
```

```flix
// Inside updateFn's Db.transaction (TableResource.flix:689-693):
let affected = Update.execute(u2);
if (affected > 0 and Option.nonEmpty(scopeOpt) and Option.isEmpty(getFn(actor, pid)))
    DbError.raise(Kind.ConstraintViolation, "Updated ${r#singularTitle} cannot be moved outside your authorized scope")
else
    affected
```

Trace what happens if a tenant-scoped admin tampers with an HTML form to create a row belonging to Tenant B—or edits an existing Tenant A row to move its `tenant_id` to Tenant B:
1. Both `createFn` and `updateFn` run inside `Db.transaction`.
2. Immediately after the `INSERT` or `UPDATE` executes, **before `COMMIT`**, `TableResource` re-reads `getFn(actor, id)`—which enforces `WHERE "id" = ? AND (${scopeFrag})`!
3. Because the forged row no longer matches the actor's `withRowScope`, `getFn` returns `None`, `DbError.raise(Kind.ConstraintViolation, ...)` fires inside `Db.transaction`, **PostgreSQL/SQLite rolls back the forged write completely**, and the operator receives an inline `422 Unprocessable Entity` form error!
4. And on `POST /<slug>/bulk/:action` (`Resource.flix:839`), `handleBulkPost` runs `List.filter(cid -> Option.nonEmpty((r#getFn)(c#actor, cid)), parsedIds)` *before* invoking `Action.runBulk`, returning `404` if all submitted IDs belong to another tenant.

### 3. Dual-Layer Optimistic Locking (`_version` Omission Guard + Atomic SQL CAS)

When `TableResource.withOptimisticLock("version", r -> "${r#version}")` (or `Resource.onUpdateVersioned`) is enabled, two layers work in tandem so two support reps editing the same order never silently overwrite each other:
- **Layer 1 — Form Omission & Stale-Read Check (`Resource.flix:654-665`):**
  ```flix
  let submittedVer = Map.get("_version", rawForm);
  let conflictDetected = match (r#versionOf, submittedVer) {
      case (Some(vf), Some(sv)) => vf(existingRow) != sv
      case (Some(_), None)      => true
      case (None, _)            => false
  };
  ```
  Notice `case (Some(_), None) => true`: **deleting the hidden `<input name="_version">` field from the POST request is treated as an immediate `409 Conflict`**, never as "skip version checking"! And when `409 Conflict` triggers, `buildDetailResponse` passes `Some(rawForm)` back into `FormView.fromMap`, preserving every character the operator typed beneath the conflict warning banner!
- **Layer 2 — Atomic SQL `WHERE` CAS (`TableResource.flix:660-662`, `682-703`):**
  Even if two operators passed Layer 1 simultaneously on the same microsecond, `TableResource` appends `AND "version" = ?` directly onto the SQL `UPDATE`. Only one transaction gets `affected == 1`; the loser gets `Ok(0)` → `Err("CONFLICT: ...")` → `409 Conflict`!

### 4. Redacted Field-Level Audit Diffs (`Audit.flix`) & Formula-Safe CSVs (`Types.flix`)

- **Field-Level Before/After Diffs (`Audit.flix:52-130`):** Migration `1008` creates `_weft_admin_audit` (`id`, `occurred_at_ms`, `actor_id`, `actor_name`, `resource_slug`, `record_id`, `action`, `summary`, `diff_json`) indexed by `(resource_slug, record_id, id DESC)` and `(occurred_at_ms DESC)`. `Audit.computeDiffJson(beforeMap, afterMap)` unions keys from both `Codec.encodeFormMap` snapshots, **strips every `"_"`-prefixed internal field (`_csrf`, `_version`)**, sorts keys deterministically, and masks any non-empty value whose field name contains `password`, `secret`, `token`, `hash`, `apikey`, `api_key`, or `private_key` as `"••••••"`.
- **CSV Formula / DDE Injection Neutralization (`Types.csvEscapeSafe`, `Types.flix:440-462`) & Open-Redirect Sanitization (`Types.sanitizeReturnUrl`, `lines 372-387`):**
  If a malicious user registers with name `=CMD|' /C calc'!A0` or `@SUM(1+1)` and an operator opens `/admin/users/export.csv` in Excel or Google Sheets, unguarded CSV cells execute formulas! `Types.csvEscapeSafe` prefixes any cell starting with `=`, `+`, `-`, `@`, `\t`, or `\r` with a leading single quote (`'`) *before* RFC 4180 quote-doubling. Meanwhile, `Types.sanitizeReturnUrl` rejects `//evil.com`, schemes, `\`, `\r`, and `\n`, permitting only paths equal to `basePath` or rooted under `${basePath}/`.

### 5. Built-In `Weft.Admin.Ops` Panels & `traceparent`-Preserving Job Replay (`Ops.flix`)

[`src/Weft/Admin/Ops.flix`](../src/Weft/Admin/Ops.flix) (`597` lines) ships five zero-boilerplate operational panels ready to register onto any `AdminSite`:
1. **`Ops.jobsPanelWithContracts(contracts)` (`lines 74-214`):** Full `Resource` over `JobStore` with live status facet counts (`pending`, `running`, `completed`, `dead`), `"Retry Now"`, `"Mark Dead"` confirmation, bulk `"Retry Selected"`, and **`"Clone & Re-enqueue"` (`"replay_typed"`, `lines 117-138`)**—which validates `Job.payload(j)` against its `JobContractMeta` `Codec` *before* inserting a fresh job and **preserves `Job.traceparent(j)`** so the replayed worker span links back to the original incident trace!
2. **`Ops.jobContractsPanel(contracts)` (`lines 221-367`):** Lists every registered `JobContractMeta` and auto-renders a `Codec`-validated HTML form (`GET/POST /_job_contracts/:kind/enqueue`, pre-populated from `JobContract.metaExamplePayload(cm)`!) so operators can manually dispatch background jobs with full `422` field validation.
3. **`Ops.schedulesPanel(tasks)` (`lines 377-459`):** Displays recurring UTC cron/interval tasks from `ScheduleStore` with one-click `"Reset Last Run"` triggers (`Perm.RunAction("reset")`).
4. **`Ops.healthPanel(health)` (`lines 469-526`) & `Ops.auditPanel()` (`lines 536-595`):** Live dependency probe latency tables (`Health.evaluate`) and global filterable `_weft_admin_audit` diff timelines.

---

## 3. Zero-Touch Distributed `Tracing` (`src/Weft/Tracing.flix`)

Why attach a 50 MiB OpenTelemetry `-javaagent` bytecode rewriter (and fight `ThreadLocal` context propagation bugs across virtual threads) when Flix's algebraic effects intercept every capability boundary natively in `920` lines of pure, readable code?

### 1. Strict W3C `traceparent` Validation & CSPRNG Non-Zero IDs (`Tracing.flix:107-220`)

Read `parseTraceparent` (`Tracing.flix:150-173`) and `isSampled` (`lines 107-116`):

```flix
pub def parseTraceparent(raw: String): Option[TraceContext] = {
    let trimmed = String.toLowerCase(String.trim(raw));
    let parts = String.splitOn({substr = "-"}, trimmed);
    match parts {
        case ver :: tid :: sid :: flg :: extra =>
            let extraOk =
                if (ver == "00") List.isEmpty(extra)
                else not List.exists(String.isEmpty, extra);
            if (extraOk and
                isValidHex(2, ver) and ver != "ff" and
                isValidHex(32, tid) and not isAllZero(tid) and
                isValidHex(16, sid) and not isAllZero(sid) and
                isValidHex(2, flg))
                Some(TraceContext.TraceContext({
                    traceId = tid,
                    spanId  = sid,
                    flags   = flg
                }))
            else
                None
        case _ =>
            None
    }
}
```

Look at the **four W3C Trace Context Level 1 specification rules** enforced in 24 lines:
1. Version `"ff"` is explicitly forbidden by the W3C spec (`ver != "ff"`).
2. Version `"00"` forbids trailing `-extra` fields (`List.isEmpty(extra)`), whereas future versions `01`..`fe` **must** be accepted with trailing dash-delimited fields (`not List.exists(String.isEmpty, extra)`) while extracting `tid`, `sid`, and `flg`!
3. All-zero 32-hex `traceId` (`00000000000000000000000000000000`) and all-zero 16-hex `spanId` (`0000000000000000`) are rejected (`not isAllZero(...)`)—and on generation, `nonZeroHex` (`lines 182-190`) patches the final nibble to `"1"` if `Random.tokenHex` ever drew all zeroes.
4. `isSampled(ctx)` (`lines 107-116`) checks bit 0 of the 2-hex `flags` byte (`Int32.bitwiseAnd(n, 1) == 1`), and `finishSpan` (`lines 332-358`) only emits spans when `isSampled(childCtx)` is `true`—honoring upstream head-sampling decisions automatically!

### 2. Lexical `withContext` & Abortive-Effect Span Combinators (`Tracing.flix:312-494`)

How does `Tracing` propagate context from `Tracing.middleware` down into SQL queries, HTTP client calls, and job enqueues with **zero `ThreadLocal`s**? Look at `Tracing.withContext` (`lines 312-321`):

```flix
pub def withContext(ctx: TraceContext, f: Unit -> a \ ef): a \ ef + Tracing =
    run {
        f()
    } with handler Tracing {
        def currentContext(k) = k(Some(ctx))
        def recordSpan(span, k) = {
            Tracing.recordSpan(span);
            k()
        }
    }
```

Whenever `withContext(childCtx, f)` wraps a scope, any `Tracing.currentContext()` performed inside `f` intercepts at the innermost `handler Tracing` frame and receives `Some(childCtx)`, while `recordSpan(span)` forwards outward up the stack to the root exporter (`Tracing.runRecording` in pure tests, `Tracing.runLogging` emitting `spanToJson` over `Logger`, `Tracing.runNoop`, or `Tracing.runWithExporter(exporter, f)` for custom OTLP/HTTP batch collectors over `Weft.HttpClient`)!

And notice how `withSpanCore` (`lines 370-390`) plus `inSpanAbort`, `inSpanHttp`, and `inSpanDb` (`lines 425-494`) obey the Algebraic Unwinding Law:
- `withSpanCore` catches JVM `Throwable`s, calls `finishSpan(..., statusOk = false, Some(throwableMessage(ex)))`, and rethrows `ex`.
- `inSpanHttp` (`lines 450-469`) intercepts abortive `HttpError.raise(st, msg, _k)` into `Err((st, msg))` so `withSpanCore` records `statusOk = false` (`"HTTP 404: ..."`), and then **re-raises `HttpError.raise(st, msg)`**! Without that local handler conversion, an `HttpError` inside `inSpan` would abandon `k` and drop the span completely!

### 3. Re-Performing Zero-Touch Interceptors: Verbatim Walkthrough of `traceDb` (`Tracing.flix:652-918`)

Read `Tracing.traceDb` (`Tracing.flix:652-764`, wrapped as `Db.withTracing` and `Tracing.dbMiddleware`):

```flix
pub def traceDb(f: Unit -> a \ ef): a \ ef + {Db, Tracing, Clock, Random} =
    run {
        f()
    } with handler Db {
        def rawDialect(k) =
            k(Db.rawDialect())

        def rawQueryRows(sql, params, k) = {
            let sys = dbSystemLabel(Db.rawDialect());
            let op = sqlOperationWord(sql);
            let attrs =
                ("db.system", sys) ::
                ("db.operation", op) ::
                ("db.statement", truncateAttr(240, sql)) ::
                Nil;
            let res = withSpanCore(
                "db.${op}",
                "client",
                attrs,
                match (kind, msg) -> "${kind}: ${msg}",
                () -> Db.rawQueryRows(sql, params)
            );
            k(res)
        }
        // ... rawWriteQueryRows, rawExecute, rawInsertAndGetId, rawBeginTx, rawCommitTx, rawRollbackTx ...
    }
```

Look at why **Golden Law #2** (`eff Db` returning `Result[(Kind, String), a]` instead of raising `DbError` inside the outer driver!) pays a huge dividend here too:
- Inside `rawQueryRows`, `traceDb` handles `Db`, starts a child `"client"` span (`db.SELECT`, `db.INSERT`, `db.BEGIN`, `db.COMMIT`, `db.ROLLBACK`) under the HTTP request's `TraceContext`, and **re-performs `Db.rawQueryRows(sql, params)`** to the outer `Postgres.runWith` or `Sqlite.runWith` driver!
- Because `Db.rawQueryRows` returns `Result[(Kind, String), List[Row]]` (and catches any driver `Throwable` inside `withSpanCore`), SQL constraint violations (`Err((ConstraintViolation, ...))`) cleanly record `statusOk = false` and `errorMessage = Some("ConstraintViolation: ...")` on the `db.INSERT` span before `k(res)` resumes `Db.unwrapDb` at the call site!
- Notice also **zero SQL bind parameters (`params`) are ever attached to `db.statement`**—only the parameterized SQL template (`SELECT ... WHERE email = ?`, truncated to `240` chars), so PII and passwords in query parameters never leak into trace spans!
- Companion `Tracing.traceHttpClient` (`lines 772-841`) creates child `"client"` spans on `send` / `await` and **automatically injects `traceparent: 00-<traceId>-<childSpanId>-<flags>` onto outbound `ClientRequest` headers** (including `sendAsync`!), while `Tracing.traceJobQueue` (`lines 850-894`) wraps `JobQueue.enqueue` in a `"producer"` span (`job.enqueue <kind>`) and stamps `traceparent` onto `Job.Spec` so async `JobWorker.runNextTraced` spans connect seamlessly into one distributed trace waterfall!

---

## 4. Lock-Free Bounded `Metrics`, Deadline `Health` Probes & JSON `Logger`

### 1. Inside `Weft.Metrics`: `DoubleAdder`, IEEE-754 Bit-CAS, `maxSeries` & `label_le` (`Metrics.flix`)

Open [`src/Weft/Metrics.flix`](../src/Weft/Metrics.flix) (`602` lines). Production telemetry registries die in two ways: lock contention across thousands of virtual threads, or unbounded memory growth when internet scanners hit `/random-path-1`..`/random-path-500000` (`404`). Look at the five engineering mechanisms inside `Metrics.flix`:

1. **Zero Raw URL Paths by Default (`Metrics.middleware`, `lines 558-600`):**
   Emits `weft_http_requests_in_flight` (1 gauge series), `weft_http_requests_total{method,status,status_class}` (~40 counter series), and `weft_http_request_duration_seconds{method,status_class}` across `11` finite latency buckets (`0.005`s to `10.0`s in `defaultLatencyBuckets()`, `lines 67-68`) + `+Inf`—intentionally omitting exact `status` from histogram labels (cutting histogram series by 5×) and requiring explicit route normalization via `Metrics.middlewareWithPathLabel(normalizePath, app)` before attaching a `route` label! Notice `try / catch (ex: Throwable)` at lines 591–597: even an uncaught JVM exception decrements `weft_http_requests_in_flight` and records a `500` / `5xx` observation before rethrowing.
2. **Striped Adders + Lock-Free IEEE-754 `AtomicLong` Gauge CAS (`casAddFloat64`, `lines 249-326`, `379-387`):**
   - Counters use JDK `DoubleAdder` (cell-striped across CPU cores for contention-free `adder.add(delta)`).
   - Histograms (`HistEntry`, `lines 43-45`, `389-405`) store sorted `List[Float64]` boundaries, an `Array[LongAdder, Global]` of cumulative bucket counters (`if (value <= bound) adder.increment()`), a `DoubleAdder` for `_sum`, and a `LongAdder` for `_count`.
   - Gauges must support *both* arbitrary `setGauge(value)` overwrite *and* concurrent `addGauge(delta)` (`incGauge`/`decGauge` on `in_flight`!). `DoubleAdder` has no atomic `set(v)`, so `Metrics.Memory` stores gauges in `AtomicLong` holding raw IEEE-754 bits (`JDouble.doubleToRawLongBits`), using `atom.set(bits)` for `setGauge` and a lock-free bit-CAS loop for `addGauge`:
     ```flix
     def casAddFloat64(atom: AtomicLong, delta: Float64): Unit \ IO = {
         def loop(): Unit \ IO = {
             let prevBits = atom.get();
             let prevVal = JDouble.longBitsToDouble(prevBits);
             let nextBits = JDouble.doubleToRawLongBits(prevVal + delta);
             if (atom.compareAndSet(prevBits, nextBits)) () else loop()
         };
         loop()
     }
     ```
3. **`NaN` Poison Guard:** Every handler (`runPure` and `runInMemory`) rejects `Float64.isNan` at entry (and negative deltas on counters). Why? Because in IEEE-754 arithmetic, `x + NaN == NaN`—a single `NaN` observation added to a `DoubleAdder` counter or histogram `_sum` **permanently poisons that metric to `NaN` until server restart**!
4. **Lock-Free `maxSeries` Slot Reservation (`getOrCreateBounded`, `Metrics.flix:330-361`):**
   ```flix
   let rawMap: ConcurrentHashMap[String, JObject] = unchecked_cast(m as ConcurrentHashMap[String, JObject]);
   let existing = rawMap.get(key);
   if (not Objects.isNull(existing))
       Some(unchecked_cast(existing as v))
   else {
       def tryReserve(): Bool \ IO = {
           let cur = seriesCount.get();
           if (cur >= maxSeries) false
           else if (seriesCount.compareAndSet(cur, cur + 1)) true
           else tryReserve()
       };
       if (not tryReserve())
           None
       else {
           let fresh = mk();
           let prev = rawMap.putIfAbsent(key, unchecked_cast(fresh as JObject));
           if (Objects.isNull(prev)) {
               Some(fresh)
           } else {
               let _ = seriesCount.decrementAndGet();
               Some(unchecked_cast(prev as v))
           }
       }
   }
   ```
   On the hot path (`99.999%` of calls), `rawMap.get(key)` hits in *O*(1) with **zero CAS and zero allocation**. When a brand-new `(metric, canonicalSortedLabels)` pair arrives, `tryReserve()` reserves one slot below `maxSeries` (default `10,000`). If full, unseen series drop silently while all `10,000` existing series keep updating accurately! And if 200 virtual threads race `putIfAbsent` on the *same* new series at cold startup, the 199 `putIfAbsent` losers immediately execute `seriesCount.decrementAndGet()` (`line 356`) so capacity slots never leak!
5. **Prometheus Text Exposition 0.0.4 Escaping & `label_le` Guard (`Metrics.flix:437-542`):**
   `sanitizeIdent` enforces Prometheus identifier grammar (`[a-zA-Z_:][a-zA-Z0-9_:]*` for metric names, disallowing `:` in label names); `formatLabelSet` deduplicates and sorts labels alphabetically by sanitized key so `("b","2") :: ("a","1")` and `("a","1") :: ("b","2")` map to the **exact same series key**; `escapeLabelValue` escapes `\`, `\n`, and `"` in that exact order (`lines 515-519`); and `formatHistogramLabelSet` (`line 507`) renames any user label named `"le"` to `"label_le"` so user labels can never collide with Prometheus's synthetic `le="<bound>"` / `le="+Inf"` bucket label and corrupt scrape parsing!

### 2. Shared-Deadline Virtual-Thread `Health` Probes, `DrainState` & Structured JSON `Logger`

Now open [`src/Weft/Health.flix`](../src/Weft/Health.flix) (`426` lines) and [`src/Weft/Middleware.flix:174-234`](../src/Weft/Middleware.flix):

- **Concurrent Shared-Deadline Readiness Evaluation (`Health.evaluateWithTimeout`, `Health.flix:289-338`):**
  Suppose `/readyz` checks Postgres, Redis, and S3 with `timeoutMs = 1500i64`, and all three network dependencies hang simultaneously during a VPC partition. If you ran probes sequentially with a 1.5s timeout each, `/readyz` would stall for `4.5s` and fail Kubernetes's 2s kubelet timeout!
  Look at `evaluateWithTimeout` (`lines 289-338`):
  1. Spawns one virtual thread `"weft-health-${name}"` **concurrently for every probe up front**, each catching any `Throwable`, writing its `CheckOutcome` into an `AtomicReference[JObject]`, and calling `latch.countDown()` on its `CountDownLatch(1)`.
  2. Computes **one shared wall-clock deadline** (`let deadline = System.currentTimeMillis() + safeTimeout`, `line 315`).
  3. Awaits each latch for `rem = Int64.max(0i64, deadline - System.currentTimeMillis())` milliseconds, interrupting any still-running probe virtual thread (`worker.interrupt()`) once the shared deadline expires! Total `/readyz` wall time across 10 hung probes is bounded strictly by **one `timeoutMs` budget**, never `10 × timeoutMs`!
- **Failure-Sticky Deduplication, Public Error Redaction & Graceful `DrainState` (`Health.flix:122-204`, `344-424`):**
  - Inside `serializeReportJson` (`lines 130-136`), if two checks were registered with the same name, `if not prev#healthy and c#healthy => acc` guarantees a `"down"` check can never be masked by a duplicate `"up"` check.
  - `reportToPublicResponse` / `publicReadinessRoute*` / `readinessRouteWithTimeout(..., publicMode = true, ...)` omit raw `"error"` fields so unauthenticated `/readyz` endpoints never expose internal JDBC URLs or IP addresses while authenticated `Ops.healthPanel` (`Weft.Admin.Ops`) still shows full error strings to operators!
  - Calling `Health.markDraining(drainState)` before `ServerHandle.stop` immediately flips `readinessRouteWithDrain` / `readinessRouteWithTimeout` to `503 Service Unavailable` (`{"checks":{},"status":"draining"}`, skipping DB ping traffic while load balancers drain!).
- **Trace-Correlated RFC 8259 JSON Request Logging (`Middleware.requestLoggerJson`, `Middleware.flix:174-234`):**
  Weft uses Flix's built-in `Logger` algebraic effect (`Logger.info`, `Logger.warn`, `Logger.fatal`—testable purely via `TestEffects.runCollectingLogger` or `runSilentLogger`, and handled in `Main.flix` via `Logger.runWithIO`). Wrapping Ring 4 with `Middleware.requestLoggerJson` (or `requestLoggerJsonWith(extraFields, app)`) emits a single-line JSON log record (`ts`, `level`, `event = "http.request"`, `method`, `path`, `status`, `duration_ms`, `response_bytes`) that automatically extracts `request_id` from `X-Request-Id` and parses W3C `traceparent` via `Tracing.parseTraceparent` to attach `"trace_id"` and `"span_id"`—giving instant one-click log-to-trace correlation in Grafana Loki, Datadog, or CloudWatch without any logging SDK!

---

## 5. Mainstream Backoffice & Observability Comparison

| Subsystem | Django Admin / Rails ActiveAdmin | Rust / Go Custom Admin + OTel | Spring Boot Actuator + Micrometer + OTel Agent | **Weft (`Weft.Admin`, `Tracing`, `Metrics`, `Health`)** |
|---|---|---|---|---|
| **Heterogeneous Admin Typing** | Untyped runtime ORM reflection (easy to bypass domain service state machines!) | Usually requires maintaining a separate React/Next SPA + internal REST API | No built-in CRUD resource console | **4-boundary closure erasure unites 5-line `TableResource`s, domain-effect `Resource`s & `Ops` panels with 0 reflection** |
| **Multi-Tenant IDOR & Optimistic Locks** | Manual `get_queryset` overrides (easy to miss on bulk actions or creates!) | Hand-rolled per-endpoint SQL checks | Manual `@Version` + Spring Security ACLs | **`withRowScope` post-write tx rollback + bulk IDOR filter + dual-layer `_version` omission-proof CAS** |
| **Audit Logs & CSV Safety** | Coarse `"Changed fields: x"` strings; raw CSV export vulnerable to `=CMD` formulas | Custom | Hibernate Envers (heavy schema) | **Secret-redacting `Audit.computeDiffJson` (`_weft_admin_audit`) + `Types.csvEscapeSafe` formula shield** |
| **Distributed Tracing** | Monkey-patched Python/Ruby imports | Explicit `.instrument(span)` on every `async` call | 50 MiB `-javaagent` bytecode rewriter + `ThreadLocal` bridges | **920-line lexical `Tracing.withContext` + zero-touch re-performing `traceDb` / `traceHttpClient` / `traceJobQueue`** |
| **Metrics Cardinality & NaN Safety** | Unbounded `prometheus_client` dicts by default | `metrics` crate (unbounded unless filter layer wired) | Micrometer `maximumAllowableTags` (opt-in) | **Zero raw paths by default + lock-free `maxSeries = 10,000` CAS cap + `NaN` & `label_le` guards** |

Now turn to our capstone chapter—Chapter 20—where we open `bin/weft` (`3,392` lines) and assemble the complete **Solo Maintainer's Survival Playbook** for maintaining, debugging, and extending every layer of Weft years from now without an LLM.

---

[← Previous: Chapter 18](18-sub-2ms-postgres-testing-pgtestserver-and-dbtest.md) · [Table of Contents](README.md) · [Next: Chapter 20 →](20-weft-cli-and-solo-maintainer-playbook.md)
