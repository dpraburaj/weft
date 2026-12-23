mod TestAdmin {
    use Assert.assertEq
    use Assert.assertTrue
    use Time.Clock
    use Weft.Admin
    use Weft.Admin.Action
    use Weft.Admin.Audit
    use Weft.Admin.Field
    use Weft.Admin.Filter
    use Weft.Admin.Inline
    use Weft.Admin.Ops
    use Weft.Admin.Resource
    use Weft.Admin.TableResource
    use Weft.Admin.Types
    use Weft.Admin.Types.ActionOutcome
    use Weft.Admin.Types.Perm
    use Weft.Admin.Types.Tone
    use Weft.App
    use Weft.Auth
    use Weft.Auth.Principal
    use Weft.Codec
    use Weft.Csrf
    use Weft.Db
    use Weft.Db.Jdbc.RollbackSession
    use Weft.Db.Postgres
    use Weft.Db.Sqlite
    use Weft.DbError
    use Weft.DbTest
    use Weft.Health
    use Weft.HttpError
    use Weft.Job
    use Weft.JobStore
    use Util.Json.Json.JObject
    use Util.Json.ToJson
    use Weft.Layer
    use Weft.Middleware
    use Weft.Migration
    use Weft.Random
    use Weft.Req
    use Weft.Request
    use Weft.Response
    use Weft.Router
    use Weft.Schedule
    use Weft.ScheduleStore
    use Weft.Session
    use Weft.SessionStore
    use Weft.Sql.Dialect
    use Weft.Sql.Expr.SortDir
    use Weft.Sql.TableCodec
    use Weft.TestAssert
    use Weft.TestClient
    use Weft.TestEffects
    use Weft.TestSession
    use Weft.ToSql
    use Weft.Url

    // =========================================================================
    // Shared Test Domain Models & Codecs
    // =========================================================================

    type alias CatRow = {
        id       = Int64,
        tenantId = String,
        name     = String,
        slug     = String,
        active   = Bool,
        version  = Int32
    }

    type alias CatForm = {
        tenantId = String,
        name     = String,
        slug     = String,
        active   = Bool,
        version  = Int32
    }

    type alias ItemRow = {
        id         = Int64,
        categoryId = Int64,
        sku        = String,
        title      = String,
        priceCents = Int64,
        status     = String
    }

    type alias VariantForm = {
        sku        = String,
        priceCents = Int64
    }

    type alias RefundForm = {
        amountCents = Int64,
        reason      = String
    }

    def catTableCodec(): TableCodec[CatRow] =
        TableCodec.make("admin_cats", id -> tid -> nm -> sl -> act -> ver ->
            { id = id, tenantId = tid, name = nm, slug = sl, active = act, version = ver }
        )
            |> TableCodec.id64("id", r -> r#id)
            |> TableCodec.textField("tenant_id", r -> r#tenantId)
            |> TableCodec.textField("name", r -> r#name)
            |> TableCodec.textField("slug", r -> r#slug)
            |> TableCodec.boolField("active", r -> r#active)
            |> TableCodec.intField("version", r -> r#version)
            |> TableCodec.finish

    def catFormCodec(): Codec[CatForm] =
        Codec.obj("CatForm", tid -> nm -> sl -> act -> ver ->
            { tenantId = tid, name = nm, slug = sl, active = act, version = ver }
        )
            |> Codec.reqField("tenantId", f -> f#tenantId, Codec.nonEmptyString())
            |> Codec.reqField("name", f -> f#name, Codec.nonEmptyString())
            |> Codec.reqField("slug", f -> f#slug, Codec.nonEmptyString())
            |> Codec.reqField("active", f -> f#active, Codec.bool())
            |> Codec.reqField("version", f -> f#version, Codec.int32())
            |> Codec.finish

    def variantFormCodec(): Codec[VariantForm] =
        Codec.obj("VariantForm", sku -> cents -> { sku = sku, priceCents = cents })
            |> Codec.reqField("sku", f -> f#sku, Codec.nonEmptyString())
            |> Codec.reqField("priceCents", f -> f#priceCents, Codec.int64() |> Codec.minInt64(1i64))
            |> Codec.finish

    def refundFormCodec(): Codec[RefundForm] =
        Codec.obj("RefundForm", amt -> reason -> { amountCents = amt, reason = reason })
            |> Codec.reqField("amountCents", f -> f#amountCents, Codec.int64() |> Codec.minInt64(1i64))
            |> Codec.reqField("reason", f -> f#reason, Codec.nonEmptyString())
            |> Codec.finish

    def schemaMigrationsFor(dialect: Dialect): List[Migration] = {
        let idSql = match dialect {
            case Dialect.Postgres => "BIGSERIAL PRIMARY KEY"
            case _                => "INTEGER PRIMARY KEY AUTOINCREMENT"
        };
        let boolSql = match dialect {
            case Dialect.Postgres => "BOOLEAN NOT NULL DEFAULT TRUE"
            case _                => "INTEGER NOT NULL DEFAULT 1"
        };
        let ddl =
            "CREATE TABLE IF NOT EXISTS admin_cats (" +
            "id ${idSql}, tenant_id TEXT NOT NULL, name TEXT NOT NULL, slug TEXT NOT NULL UNIQUE, " +
            "active ${boolSql}, version INTEGER NOT NULL DEFAULT 1); " +
            "CREATE TABLE IF NOT EXISTS admin_items (" +
            "id ${idSql}, category_id BIGINT NOT NULL, sku TEXT NOT NULL, title TEXT NOT NULL, " +
            "price_cents BIGINT NOT NULL, status TEXT NOT NULL DEFAULT 'paid'); " +
            "CREATE TABLE IF NOT EXISTS admin_variants (" +
            "id ${idSql}, item_id BIGINT NOT NULL, sku TEXT NOT NULL, price_cents BIGINT NOT NULL)";
        Migration.make(1, "admin_test_schema", ddl) :: Nil
    }

    def initTestDb(): Unit \ {Db, DbError} = {
        let _ = Migration.runAll(schemaMigrationsFor(Db.dialect()));
        Audit.initSchema();
        let _ = Db.execute(
            "INSERT INTO admin_cats (tenant_id, name, slug, active, version) VALUES (?, ?, ?, ?, ?)",
            ToSql.toSql("t1") :: ToSql.toSql("Audio Gear") :: ToSql.toSql("audio") ::
            (if (Db.dialect() == Dialect.Postgres) ToSql.toSql(true) else ToSql.toSql(1)) ::
            ToSql.toSql(1) :: Nil
        );
        let _ = Db.execute(
            "INSERT INTO admin_cats (tenant_id, name, slug, active, version) VALUES (?, ?, ?, ?, ?)",
            ToSql.toSql("t1") :: ToSql.toSql("=SUM(A1) Cables") :: ToSql.toSql("cables") ::
            (if (Db.dialect() == Dialect.Postgres) ToSql.toSql(false) else ToSql.toSql(0)) ::
            ToSql.toSql(1) :: Nil
        );
        let _ = Db.execute(
            "INSERT INTO admin_cats (tenant_id, name, slug, active, version) VALUES (?, ?, ?, ?, ?)",
            ToSql.toSql("t2") :: ToSql.toSql("Tenant Two Gear") :: ToSql.toSql("t2-gear") ::
            (if (Db.dialect() == Dialect.Postgres) ToSql.toSql(true) else ToSql.toSql(1)) ::
            ToSql.toSql(1) :: Nil
        );
        let _ = Db.execute(
            "INSERT INTO admin_items (category_id, sku, title, price_cents, status) VALUES (?, ?, ?, ?, ?)",
            ToSql.toSql(1i64) :: ToSql.toSql("DAC-01") :: ToSql.toSql("Pulse DAC") ::
            ToSql.toSql(19900i64) :: ToSql.toSql("paid") :: Nil
        );
        ()
    }

    def categoriesPanel(scoped: Bool): Resource.AdminPanel[{Db, DbError, Clock}] = {
        let base = TableResource.makeId64(
            "categories", "Categories", "Category",
            catTableCodec(), catFormCodec(),
            "id", r -> r#id,
            (id, f) -> { id = id, tenantId = f#tenantId, name = f#name, slug = f#slug, active = f#active, version = f#version + 1 },
            r -> { tenantId = r#tenantId, name = r#name, slug = r#slug, active = r#active, version = r#version }
        )
            |> TableResource.withDescription("Product taxonomy categories")
            |> TableResource.withRowTitle(r -> r#name)
            |> TableResource.withColumns(
                Field.link("name", "Name", r -> r#name) |> Field.sortable ::
                Field.code("slug", "Slug", r -> r#slug) |> Field.sortable ::
                Field.boolBadgeLabeled("active", "Status", "Active", "Archived", r -> r#active) ::
                Field.int("version", "Rev", r -> r#version) ::
                Nil
            )
            |> TableResource.withSearchable("name" :: "slug" :: Nil)
            |> TableResource.withSortable("name" :: "slug" :: "id" :: Nil)
            |> TableResource.withDefaultSort("id", SortDir.Asc)
            |> TableResource.withFilter(Filter.boolFacet("active", "Status", "Active", "Archived"))
            |> TableResource.withFieldsets(
                Field.fieldset("Identity", "tenantId" :: "name" :: "slug" :: Nil) ::
                Field.collapsibleFieldset("Publishing", "active" :: "version" :: Nil) ::
                Nil
            )
            |> TableResource.withOptimisticLock("version", r -> "${r#version}")
            |> TableResource.withChildRef("Items", "admin_items", "category_id")
            |> TableResource.withCsvExport
            |> TableResource.withAudit
            |> TableResource.withBulkDelete;

        let maybeScoped = if (scoped) {
            base |> TableResource.withRowScope(p -> {
                if (Auth.principalHasRole("superadmin", p)) None
                else Some(("tenant_id = ?", ToSql.toSql("t1") :: Nil))
            })
        } else {
            base
        };
        TableResource.toPanel(maybeScoped)
    }

    def itemsPanelWithActionsAndInlines(): Resource.AdminPanel[{Db, DbError, Clock}] = {
        let decodeItem = row -> {
            id         = Weft.Row.requireInt64("id", row),
            categoryId = Weft.Row.requireInt64("category_id", row),
            sku        = Weft.Row.requireString("sku", row),
            title      = Weft.Row.requireString("title", row),
            priceCents = Weft.Row.requireInt64("price_cents", row),
            status     = Weft.Row.requireString("status", row)
        };
        let listFn = (_actor, lq) -> {
            let rows = Db.queryRows("SELECT id, category_id, sku, title, price_cents, status FROM admin_items ORDER BY id ASC", Nil);
            let all = List.map(decodeItem, rows);
            let s = String.toLowerCase(Types.querySearch(lq));
            let filtered = if (String.isEmpty(s)) all
                           else List.filter(it -> String.contains({substr = s}, String.toLowerCase(it#title)), all);
            Types.makeListResult(filtered, Int32.toInt64(List.length(filtered)), 1, 25)
        };
        let getFn = (_actor, id) -> {
            let rows = Db.queryRows("SELECT id, category_id, sku, title, price_cents, status FROM admin_items WHERE id = ?", ToSql.toSql(id) :: Nil);
            match List.head(rows) {
                case Some(r) => Some(decodeItem(r))
                case None    => None
            }
        };

        let refundAct = Action.withForm("refund", "Issue Refund", refundFormCodec(), (item, inp) -> {
            let _ = Db.execute(
                "UPDATE admin_items SET status = ? WHERE id = ?",
                ToSql.toSql("refunded") :: ToSql.toSql(item#id) :: Nil
            );
            ActionOutcome.OkMessage("Refunded ${Types.formatMoneyCents("$", inp#amountCents)} (${inp#reason}) for ${item#title}.")
        })
            |> Action.withTone(Tone.Danger)
            |> Action.visibleWhen(it -> it#status == "paid");

        let variantsInline = Inline.hasMany(
            "variants", "Variants", "Variant",
            variantFormCodec(),
            v -> "${v#id}",
            Int64.fromString,
            itemId -> {
                let rows = Db.queryRows(
                    "SELECT id, sku, price_cents FROM admin_variants WHERE item_id = ? ORDER BY id ASC",
                    ToSql.toSql(itemId) :: Nil
                );
                List.map(r -> {
                    id         = Weft.Row.requireInt64("id", r),
                    sku        = Weft.Row.requireString("sku", r),
                    priceCents = Weft.Row.requireInt64("price_cents", r)
                }, rows)
            }
        )
            |> Inline.toForm(v -> { sku = v#sku, priceCents = v#priceCents })
            |> Inline.columns(
                Field.code("sku", "SKU", v -> v#sku) ::
                Field.money("price", "Price", "$", v -> v#priceCents) ::
                Nil
            )
            |> Inline.onCreate((itemId, vf) -> {
                let _ = Db.execute(
                    "INSERT INTO admin_variants (item_id, sku, price_cents) VALUES (?, ?, ?)",
                    ToSql.toSql(itemId) :: ToSql.toSql(vf#sku) :: ToSql.toSql(vf#priceCents) :: Nil
                );
                Ok("Added variant ${vf#sku}.")
            })
            |> Inline.onUpdate((itemId, vid, vf) -> {
                let _ = Db.execute(
                    "UPDATE admin_variants SET sku = ?, price_cents = ? WHERE id = ? AND item_id = ?",
                    ToSql.toSql(vf#sku) :: ToSql.toSql(vf#priceCents) :: ToSql.toSql(vid) :: ToSql.toSql(itemId) :: Nil
                );
                Ok("Updated variant ${vf#sku}.")
            })
            |> Inline.onDelete((itemId, vid) -> {
                let _ = Db.execute(
                    "DELETE FROM admin_variants WHERE id = ? AND item_id = ?",
                    ToSql.toSql(vid) :: ToSql.toSql(itemId) :: Nil
                );
                Ok("Deleted variant #${vid}.")
            })
            |> Inline.finish;

        let res: Resource[Int64, ItemRow, Unit, {Db, DbError, Clock}] =
            Resource.make("items", "Items", "Item", it -> "${it#id}", Int64.fromString, listFn, getFn)
                |> Resource.withRowTitle(it -> it#title)
                |> Resource.withSearchable(true)
                |> Resource.withColumns(
                    Field.link("title", "Title", it -> it#title) ::
                    Field.code("sku", "SKU", it -> it#sku) ::
                    Field.money("price", "Price", "$", it -> it#priceCents) ::
                    Field.badge("status", "Status", it -> if (it#status == "paid") Tone.Success else Tone.Warning, it -> it#status) ::
                    Nil
                )
                |> Resource.withDetailHeader(it -> Types.detailMetaWithBadge(it#title, Tone.Primary, it#status))
                |> Resource.withDetailCards(it ->
                    Types.detailCardKv("Pricing", ("SKU", it#sku) :: ("Price", Types.formatMoneyCents("$", it#priceCents)) :: Nil) :: Nil
                )
                |> Resource.withRowAction(refundAct)
                |> Resource.withInline(variantsInline)
                |> Resource.withAuditHooks(
                    (actor, rid, act, sum, diff) -> Audit.record(actor, "items", rid, act, sum, diff),
                    rid -> Audit.listForRecord("items", rid, 20)
                );
        Resource.toPanel(res)
    }

    def wireSqliteAdminApp(
        db: Sqlite.Db,
        actor: Principal,
        adminRouter: Router[{Req, HttpError, Session, Random, Auth, Db, DbError, Clock}]
    ): App[IO] \ IO = {
        let sessStore = SessionStore.makeInMemory();
        let sessCfg = Session.config("test-admin-secret-0123456789abcdef");
        let csrfCfg = Csrf.defaultConfig();
        let withAuth = adminRouter
            |> Router.withMiddleware(h -> () -> Auth.runWithPrincipal(actor, h));
        let webApp = withAuth
            |> Router.toApp
            |> Csrf.middleware(csrfCfg)
            |> Middleware.errorHtml
            |> Session.middleware(sessCfg)
            |> Layer.provide(SessionStore.runInMemory(sessStore))
            |> Layer.provide(Random.runDeterministic(42i64));
        webApp
            |> Layer.provide(Sqlite.runWith(db))
            |> Layer.provide(DbError.runToHttpErrorSafe)
            |> Layer.provide(TestEffects.runSilentLogger)
            |> Layer.provide(HttpError.runAsHtml)
            |> Layer.provide(TestEffects.runFixedClock(1735689600000i64))
    }

    def wirePgAdminApp(
        session: RollbackSession,
        actor: Principal,
        adminRouter: Router[{Req, HttpError, Session, Random, Auth, Db, DbError, Clock}]
    ): App[IO] \ IO = {
        let sessStore = SessionStore.makeInMemory();
        let sessCfg = Session.config("test-admin-secret-0123456789abcdef");
        let csrfCfg = Csrf.defaultConfig();
        let withAuth = adminRouter
            |> Router.withMiddleware(h -> () -> Auth.runWithPrincipal(actor, h));
        let webApp = withAuth
            |> Router.toApp
            |> Csrf.middleware(csrfCfg)
            |> Middleware.errorHtml
            |> Session.middleware(sessCfg)
            |> Layer.provide(SessionStore.runInMemory(sessStore))
            |> Layer.provide(Random.runDeterministic(42i64));
        webApp
            |> Layer.provide(Postgres.runOnRollbackSession(session))
            |> Layer.provide(DbError.runToHttpErrorSafe)
            |> Layer.provide(TestEffects.runSilentLogger)
            |> Layer.provide(HttpError.runAsHtml)
            |> Layer.provide(TestEffects.runFixedClock(1735689600000i64))
    }

    def seedSqliteDb(db: Sqlite.Db): Unit \ {IO, Assert} = {
        let res = run { initTestDb() } with Sqlite.runWith(db) with DbError.runToResult;
        assertTrue(Result.isOk(res))
    }

    def buildCatalogSite(): Admin.AdminSite[{Db, DbError, Clock}] =
        Admin.make("Test Console")
            |> Admin.withBasePath("/admin")
            |> Admin.withHomeLink("App", "/")
            |> Admin.withDashboardKpis(() -> Types.kpi("Categories", "3", "Live count") :: Nil)
            |> Admin.withRecentActivity(() -> Audit.listRecent(None, None, 10))
            |> Admin.register("Catalog", categoriesPanel(false))
            |> Admin.register("Operations", Ops.auditPanel())

    def postHtmxForm(
        path: String,
        fields: List[(String, String)],
        app: App[ef],
        s: TestSession[r]
    ): Response \ ef + {Read[r], Write[r]} = {
        let req = Request.post(path)
            |> Request.withBody(Url.encodeQuery(fields))
            |> Request.withHeader("Content-Type", "application/x-www-form-urlencoded")
            |> Request.withHeader("HX-Request", "true");
        TestSession.send(req, app, s)
    }

    // =========================================================================
    // 1. TableResource List, Search, HTMX Swap, SQLi Defense, Facets & CSV
    // =========================================================================

    @Test
    pub def testTableResourceDashboardSearchFacetsSqliAndCsvSqlite(): Unit \ {IO, Assert} =
        DbTest.withMigratedSqlite(Nil, db -> {
            seedSqliteDb(db);
            let adminUser = Auth.makePrincipal("u-1", "Ada Admin", "admin" :: "superadmin" :: Nil);
            let app = wireSqliteAdminApp(db, adminUser, Admin.toRouter(buildCatalogSite()));
            region rc {
                let browser = TestSession.make(rc) |> TestSession.withAutoCsrf(true);

                let dash = TestSession.get("/admin", app, browser);
                TestAssert.ok(dash);
                TestAssert.bodyContainsText("Test Console", dash);
                TestAssert.bodyContainsText("Live count", dash);

                let hxReq = Request.get("/admin/categories?q=audio") |> Request.withHeader("HX-Request", "true");
                let hxRes = TestSession.send(hxReq, app, browser);
                TestAssert.ok(hxRes);
                TestAssert.bodyContainsText("Audio Gear", hxRes);
                TestAssert.bodyNotContains("<!DOCTYPE html>", hxRes);

                let sqliRes = TestSession.get("/admin/categories?sort=name;DROP%20TABLE%20admin_cats--&q=%25_nope", app, browser);
                TestAssert.ok(sqliRes);
                TestAssert.bodyContainsText("No Categories matched", sqliRes);

                let filtRes = TestSession.get("/admin/categories?f_active=false", app, browser);
                TestAssert.ok(filtRes);
                TestAssert.bodyContainsText("Cables", filtRes);
                TestAssert.bodyNotContains("Audio Gear", filtRes);

                let csvRes = TestSession.get("/admin/categories/export.csv", app, browser);
                TestAssert.ok(csvRes);
                TestAssert.bodyContainsText("'=SUM(A1) Cables", csvRes)
            }
        })

    // =========================================================================
    // 2. TableResource CRUD, 422, Optimistic Locking (409), Cascade Impact, Bulk & Audit
    // =========================================================================

    @Test
    pub def testTableResourceCrudOptimisticLockCascadeBulkAndAuditSqlite(): Unit \ {IO, Assert} =
        DbTest.withMigratedSqlite(Nil, db -> {
            seedSqliteDb(db);
            let adminUser = Auth.makePrincipal("u-1", "Ada Admin", "admin" :: "superadmin" :: Nil);
            let app = wireSqliteAdminApp(db, adminUser, Admin.toRouter(buildCatalogSite()));
            region rc {
                let browser = TestSession.make(rc) |> TestSession.withAutoCsrf(true);

                let _ = TestSession.get("/admin/categories/new", app, browser);
                let badCreate = TestSession.postForm(
                    "/admin/categories",
                    ("tenantId", "t1") :: ("name", "") :: ("slug", "bad-slug") :: ("active", "true") :: ("version", "1") :: Nil,
                    app, browser
                );
                TestAssert.status(422, badCreate);
                TestAssert.bodyContainsText("bad-slug", badCreate);

                let okCreate = TestSession.postForm(
                    "/admin/categories",
                    ("tenantId", "t1") :: ("name", "Synthesizers") :: ("slug", "synths") :: ("active", "true") :: ("version", "1") :: Nil,
                    app, browser
                );
                TestAssert.redirectsTo("/admin/categories/4", okCreate);

                let okUpdate = TestSession.postForm(
                    "/admin/categories/1",
                    ("_version", "1") :: ("tenantId", "t1") :: ("name", "Pro Audio Gear") :: ("slug", "audio") :: ("active", "true") :: ("version", "1") :: Nil,
                    app, browser
                );
                TestAssert.redirectsTo("/admin/categories/1", okUpdate);

                let staleUpdate = TestSession.postForm(
                    "/admin/categories/1",
                    ("_version", "1") :: ("tenantId", "t1") :: ("name", "Overwritten") :: ("slug", "audio") :: ("active", "true") :: ("version", "1") :: Nil,
                    app, browser
                );
                TestAssert.status(409, staleUpdate);
                TestAssert.bodyContainsText("modified by another user", staleUpdate);

                let delConfirm = TestSession.get("/admin/categories/1/delete", app, browser);
                TestAssert.ok(delConfirm);
                TestAssert.bodyContainsText("Items: 1 related row(s)", delConfirm);

                let lookupRes = TestSession.get("/admin/categories/_lookup?q=Pro&target=field-cat&results=field-cat-results", app, browser);
                TestAssert.ok(lookupRes);
                TestAssert.bodyContainsText("Pro Audio Gear", lookupRes);

                let bulkDel = TestSession.postForm("/admin/categories/bulk/delete_selected", ("ids", "4") :: Nil, app, browser);
                TestAssert.redirectsTo("/admin/categories", bulkDel);
                TestAssert.status(404, TestSession.get("/admin/categories/4", app, browser));

                let auditPage = TestSession.get("/admin/_audit?resource=categories", app, browser);
                TestAssert.ok(auditPage);
                TestAssert.bodyContainsText("Updated Audio Gear", auditPage);

                let diff = Audit.computeDiffJson(
                    Map#{"password" => "oldpass", "name" => "A"},
                    Map#{"password" => "newpass", "name" => "B"}
                );
                assertTrue(String.contains({substr = "••••••"}, diff));
                assertTrue(not String.contains({substr = "newpass"}, diff))
            }
        })

    // =========================================================================
    // 3. Effect-Backed Resource: Typed Action Modal & HTMX Inlines
    // =========================================================================

    @Test
    pub def testHtmxInlinesCreateUpdateAndDelete(): Unit \ {IO, Assert} =
        DbTest.withMigratedSqlite(Nil, db -> {
            seedSqliteDb(db);
            let adminUser = Auth.makePrincipal("u-1", "Ada Admin", "admin" :: Nil);
            let site = Admin.make("Commerce Admin") |> Admin.register("Commerce", itemsPanelWithActionsAndInlines());
            let app = wireSqliteAdminApp(db, adminUser, Admin.toRouter(site));
            region rc {
                let browser = TestSession.make(rc) |> TestSession.withAutoCsrf(true);

                let detail = TestSession.get("/admin/items/1", app, browser);
                TestAssert.ok(detail);
                TestAssert.bodyContainsText("Variants (0)", detail);

                let badInl = postHtmxForm("/admin/items/1/inlines/variants", ("sku", "") :: ("priceCents", "0") :: Nil, app, browser);
                TestAssert.status(422, badInl);

                let okInl = postHtmxForm("/admin/items/1/inlines/variants", ("sku", "DAC-01-BLK") :: ("priceCents", "21900") :: Nil, app, browser);
                TestAssert.ok(okInl);
                TestAssert.bodyContainsText("Variants (1)", okInl);
                TestAssert.bodyContainsText("$219.00", okInl);

                let updInl = postHtmxForm("/admin/items/1/inlines/variants/1", ("sku", "DAC-01-SLV") :: ("priceCents", "22900") :: Nil, app, browser);
                TestAssert.ok(updInl);
                TestAssert.bodyContainsText("DAC-01-SLV", updInl);

                let delInl = postHtmxForm("/admin/items/1/inlines/variants/1/delete", Nil, app, browser);
                TestAssert.ok(delInl);
                TestAssert.bodyContainsText("Variants (0)", delInl)
            }
        })

    @Test
    pub def testTypedActionModalValidationExecutionAndVisibility(): Unit \ {IO, Assert} =
        DbTest.withMigratedSqlite(Nil, db -> {
            seedSqliteDb(db);
            let adminUser = Auth.makePrincipal("u-1", "Ada Admin", "admin" :: Nil);
            let site = Admin.make("Commerce Admin") |> Admin.register("Commerce", itemsPanelWithActionsAndInlines());
            let app = wireSqliteAdminApp(db, adminUser, Admin.toRouter(site));
            region rc {
                let browser = TestSession.make(rc) |> TestSession.withAutoCsrf(true);

                let actForm = TestSession.get("/admin/items/1/actions/refund", app, browser);
                TestAssert.ok(actForm);
                TestAssert.bodyContainsText("Issue Refund", actForm);

                let badAct = TestSession.postForm("/admin/items/1/actions/refund", ("amountCents", "0") :: ("reason", "") :: Nil, app, browser);
                TestAssert.status(422, badAct);

                let okAct = TestSession.postForm("/admin/items/1/actions/refund", ("amountCents", "5000") :: ("reason", "Damaged box") :: Nil, app, browser);
                TestAssert.redirectsTo("/admin/items/1", okAct);

                let afterRefund = TestSession.get("/admin/items/1", app, browser);
                TestAssert.ok(afterRefund);
                TestAssert.bodyContainsText("Refunded $50.00 (Damaged box)", afterRefund);
                TestAssert.bodyNotContains("/actions/refund", afterRefund)
            }
        })

    // =========================================================================
    // 4. RBAC, Multi-Tenant Row Scoping, CSRF, XSS & Global Search
    // =========================================================================

    def buildScopedSite(): Admin.AdminSite[{Db, DbError, Clock}] =
        Admin.make("Scoped Console")
            |> Admin.withAuthorize((p, slug, perm) ->
                if (Auth.principalHasRole("admin", p)) true
                else slug == "categories" and perm == Perm.View
            )
            |> Admin.register("Catalog", categoriesPanel(true))
            |> Admin.register("Commerce", itemsPanelWithActionsAndInlines())

    @Test
    pub def testRbacRowScopingCsrfAndGlobalSearch(): Unit \ {IO, Assert} =
        DbTest.withMigratedSqlite(Nil, db -> {
            seedSqliteDb(db);
            let viewer = Auth.makePrincipal("u-2", "Viewer Bob", "viewer" :: Nil);
            let app = wireSqliteAdminApp(db, viewer, Admin.toRouter(buildScopedSite()));
            region rc {
                let browser = TestSession.make(rc) |> TestSession.withAutoCsrf(true);

                let dash = TestSession.get("/admin", app, browser);
                TestAssert.ok(dash);
                TestAssert.bodyContainsText("Categories", dash);
                TestAssert.bodyNotContains("href=\"/admin/items\"", dash);

                let listRes = TestSession.get("/admin/categories", app, browser);
                TestAssert.ok(listRes);
                TestAssert.bodyContainsText("Audio Gear", listRes);
                TestAssert.bodyNotContains("Tenant Two Gear", listRes);

                TestAssert.status(404, TestSession.get("/admin/categories/3", app, browser));
                TestAssert.status(403, TestSession.get("/admin/categories/new", app, browser));
                TestAssert.status(403, TestSession.get("/admin/items", app, browser));

                let gSearch = TestSession.get("/admin/_search?q=Audio", app, browser);
                TestAssert.ok(gSearch);
                TestAssert.bodyContainsText("Audio Gear", gSearch);
                TestAssert.bodyNotContains("Pulse DAC", TestSession.get("/admin/_search?q=Pulse", app, browser));

                TestAssert.status(403, TestClient.postForm("/admin/categories", ("name", "X") :: Nil, app))
            }
        })

    @Test
    pub def testXssEscapingInAdminViews(): Unit \ {IO, Assert} =
        DbTest.withMigratedSqlite(Nil, db -> {
            seedSqliteDb(db);
            let adminUser = Auth.makePrincipal("u-1", "Ada Admin", "admin" :: "superadmin" :: Nil);
            let app = wireSqliteAdminApp(db, adminUser, Admin.toRouter(buildScopedSite()));
            region rc {
                let browser = TestSession.make(rc) |> TestSession.withAutoCsrf(true);
                let _ = TestSession.get("/admin/categories/new", app, browser);
                let _ = TestSession.postForm(
                    "/admin/categories",
                    ("tenantId", "t1") :: ("name", "<script>alert(1)</script>") :: ("slug", "xss-cat") :: ("active", "true") :: ("version", "1") :: Nil,
                    app, browser
                );
                let listHtml = TestSession.get("/admin/categories", app, browser);
                TestAssert.ok(listHtml);
                TestAssert.bodyNotContains("<script>alert(1)</script>", listHtml);
                TestAssert.bodyContains("&lt;script&gt;alert(1)&lt;/script&gt;", listHtml)
            }
        })

    // =========================================================================
    // 5. Built-In Ops Panels: Jobs, Schedules, Health
    // =========================================================================

    def wireOpsApp(jobMem: JobStore.Memory, schedMem: ScheduleStore.Memory): App[IO] \ IO = {
        let sessStore = SessionStore.makeInMemory();
        let tasks = Schedule.task("nightly_cleanup", Schedule.everyHours(24), () -> ()) :: Nil;
        let health = Health.empty()
            |> Health.check("database", () -> Ok(()))
            |> Health.check("redis", () -> Err("connection refused"));
        let site = Admin.make("Ops Console")
            |> Admin.register("Operations", Ops.jobsPanel())
            |> Admin.register("Operations", Ops.schedulesPanel(tasks))
            |> Admin.register("Operations", Ops.healthPanel(health));
        let adminUser = Auth.makePrincipal("u-1", "Ops Lead", "admin" :: Nil);
        let sessCfg = Session.config("test-ops-secret-0123456789abcdef");
        let csrfCfg = Csrf.defaultConfig();
        let router = Admin.toRouter(site)
            |> Router.withMiddleware(h -> () -> Auth.runWithPrincipal(adminUser, h));
        router
            |> Router.toApp
            |> Csrf.middleware(csrfCfg)
            |> Middleware.errorHtml
            |> Session.middleware(sessCfg)
            |> Layer.provide(JobStore.runInMemory(jobMem))
            |> Layer.provide(ScheduleStore.runInMemory(schedMem))
            |> Layer.provide(SessionStore.runInMemory(sessStore))
            |> Layer.provide(Random.runDeterministic(99i64))
            |> Layer.provide(TestEffects.runFixedClock(1735689700000i64))
    }

    @Test
    pub def testAdminOpsPanelsJobsSchedulesAndHealth(): Unit \ {IO, Assert} = {
        let jobMem = JobStore.makeInMemory();
        let schedMem = ScheduleStore.makeInMemory();
        let _ = run {
            let j1 = JobStore.insertJob(
                Job.spec("send_receipt", JObject(Map#{"orderId" => ToJson.toJson(42)})) |> Job.withQueue("emails"),
                1735689600000i64
            );
            JobStore.markDead(Job.id(j1), "SMTP timeout", 1735689601000i64);
            ScheduleStore.recordRun("nightly_cleanup", 1735689500000i64)
        } with JobStore.runInMemory(jobMem)
          with ScheduleStore.runInMemory(schedMem);

        let app = wireOpsApp(jobMem, schedMem);
        region rc {
            let browser = TestSession.make(rc) |> TestSession.withAutoCsrf(true);

            let jobsRes = TestSession.get("/admin/_jobs", app, browser);
            TestAssert.ok(jobsRes);
            TestAssert.bodyContainsText("send_receipt", jobsRes);

            let retryRes = TestSession.postForm("/admin/_jobs/1/actions/retry", Nil, app, browser);
            TestAssert.redirectsTo("/admin/_jobs/1", retryRes);
            let afterRetry = run { JobStore.findJob(1i64) } with JobStore.runInMemory(jobMem);
            assertEq(expected = Some(Job.Status.Pending), Option.map(Job.status, afterRetry));

            let schedRes = TestSession.get("/admin/_schedules", app, browser);
            TestAssert.ok(schedRes);
            TestAssert.bodyContainsText("nightly_cleanup", schedRes);
            let resetRes = TestSession.postForm("/admin/_schedules/nightly_cleanup/reset", Nil, app, browser);
            TestAssert.redirectsTo("/admin/_schedules", resetRes);
            let cleared = run { ScheduleStore.getLastRun("nightly_cleanup") } with ScheduleStore.runInMemory(schedMem);
            assertEq(expected = None, cleared);

            let healthRes = TestSession.get("/admin/_health", app, browser);
            TestAssert.ok(healthRes);
            TestAssert.bodyContainsText("Degraded", healthRes);
            TestAssert.bodyContainsText("connection refused", healthRes)
        }
    }

    // =========================================================================
    // 6. Live PostgreSQL Verification (ILIKE, Native BOOLEAN Facets, BIGSERIAL Audit)
    // =========================================================================

    @Test
    pub def testAdminTableResourceAndAuditLivePostgres(): Unit \ {IO, Assert} =
        if (not DbTest.hasPostgresTestSupport()) {
            ()
        } else {
            DbTest.withPostgresRollbackSession(
                "weft_admin_pg_v1",
                pg -> {
                    let res = run { initTestDb() } with Postgres.runWith(pg) with DbError.runToResult;
                    assertTrue(Result.isOk(res))
                },
                (_pg, session) -> {
                    let adminUser = Auth.makePrincipal("u-pg", "PG Admin", "admin" :: "superadmin" :: Nil);
                    let app = wirePgAdminApp(session, adminUser, Admin.toRouter(buildCatalogSite()));
                    region rc {
                        let browser = TestSession.make(rc) |> TestSession.withAutoCsrf(true);

                        let searchRes = TestSession.get("/admin/categories?q=AUDIO", app, browser);
                        TestAssert.ok(searchRes);
                        TestAssert.bodyContainsText("Audio Gear", searchRes);
                        TestAssert.bodyNotContains("Cables", searchRes);

                        let boolRes = TestSession.get("/admin/categories?f_active=true", app, browser);
                        TestAssert.ok(boolRes);
                        TestAssert.bodyContainsText("Audio Gear", boolRes);
                        TestAssert.bodyNotContains("Cables", boolRes);

                        let _ = TestSession.get("/admin/categories/new", app, browser);
                        let created = TestSession.postForm(
                            "/admin/categories",
                            ("tenantId", "t1") :: ("name", "Postgres Synths") :: ("slug", "pg-synths") :: ("active", "true") :: ("version", "1") :: Nil,
                            app, browser
                        );
                        TestAssert.redirectsTo("/admin/categories/4", created);

                        let pgDetail = TestSession.get("/admin/categories/4", app, browser);
                        TestAssert.ok(pgDetail);
                        TestAssert.bodyContainsText("Postgres Synths", pgDetail);
                        TestAssert.bodyContainsText("Change History (1)", pgDetail);

                        let pgAudit = TestSession.get("/admin/_audit?resource=categories", app, browser);
                        TestAssert.ok(pgAudit);
                        TestAssert.bodyContainsText("Created Category", pgAudit)
                    }
                }
            )
        }

}
