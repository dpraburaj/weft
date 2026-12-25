mod TestBugFixSweep {
    use Assert.assertEq
    use Assert.assertFalse
    use Assert.assertTrue
    use Time.Clock
    use Util.Json
    use Util.Json.FromJson
    use Util.Json.Json.JObject
    use Weft.Admin
    use Weft.Admin.Audit
    use Weft.Admin.Audit.AuditEntry
    use Weft.Admin.Field
    use Weft.Admin.TableResource
    use Weft.App
    use Weft.Auth
    use Weft.Behavior
    use Weft.Body
    use Weft.Cache
    use Weft.Codec
    use Weft.Compression
    use Weft.Csrf
    use Weft.Db
    use Weft.Db.Jdbc
    use Weft.Db.Postgres
    use Weft.Db.Sqlite
    use Weft.DbError
    use Weft.DbError.Kind
    use Weft.DbTest
    use Weft.Endpoint
    use Weft.Headers
    use Weft.Htmx
    use Weft.HttpError
    use Weft.Internal.SafeFs
    use Weft.JobStore
    use Weft.Metrics
    use Weft.Middleware
    use Weft.Migration
    use Weft.Multipart
    use Weft.OpenApi
    use Weft.Random
    use Weft.RateLimiter
    use Weft.RateLimiter.Decision
    use Weft.Redis
    use Weft.Redis.Protocol
    use Weft.Redis.RespValue
    use Weft.Req
    use Weft.Request
    use Weft.Response
    use Weft.Router
    use Weft.Row
    use Weft.ScheduleStore
    use Weft.Session
    use Weft.SessionStore
    use Weft.Sql.TableCodec
    use Weft.SqlValue
    use Weft.Status
    use Weft.TestAssert
    use Weft.TestClient
    use Weft.TestEffects
    use Weft.TestSession
    use Weft.View

    import java.io.BufferedInputStream
    import java.lang.Exception
    import java.lang.{Object => JObjectJava}
    import java.lang.Runnable
    import java.lang.Thread
    import java.lang.Throwable
    import java.net.ServerSocket
    import java.nio.file.Files
    import java.nio.file.LinkOption
    import java.nio.file.Path
    import java.nio.file.attribute.FileAttribute
    import java.sql.SQLException
    import java.util.ArrayList
    import java.util.concurrent.ConcurrentLinkedQueue
    import java.util.concurrent.CountDownLatch
    import java.util.concurrent.atomic.AtomicBoolean
    import java.util.concurrent.atomic.AtomicInteger

    // =========================================================================
    // 1. Built-In Schema Migrations & Duplicate Version Guard
    // =========================================================================

    @Test
    pub def testBuiltInMigrationsNoVersionCollisionAndDuplicateGuard(): Unit \ {IO, Assert} =
        DbTest.withMigratedSqlite(Nil, db -> {
            let res = run {
                JobStore.initSchema();
                SessionStore.initSchema();
                Cache.initSchema();
                ScheduleStore.initSchema();
                RateLimiter.initSchema();
                Audit.initSchema();

                // Both _weft_rate_limits (1006) and _weft_admin_audit (1008) must exist!
                let rlRows = Db.querySql("SELECT COUNT(*) AS cnt FROM _weft_rate_limits");
                let auRows = Db.querySql("SELECT COUNT(*) AS cnt FROM _weft_admin_audit");
                assertEq(expected = 1, List.length(rlRows));
                assertEq(expected = 1, List.length(auRows));

                let allBuiltIn = List.flatten(
                    JobStore.migrations() ::
                    SessionStore.migrations() ::
                    Cache.migrations() ::
                    ScheduleStore.migrations() ::
                    RateLimiter.migrations() ::
                    Audit.migrations() ::
                    Nil
                );
                assertEq(expected = Ok(()), Migration.verifyChecksums(allBuiltIn))
            } with Sqlite.runWith(db)
              with DbError.runToResult;
            assertEq(expected = Ok(()), res);

            // Duplicate version numbers in a single runAll batch must fail with MigrationFailed
            let dupRes = run {
                Migration.runAll(
                    Migration.make(50, "first_table", "CREATE TABLE t_dup_a (id INTEGER PRIMARY KEY)") ::
                    Migration.make(50, "second_table", "CREATE TABLE t_dup_b (id INTEGER PRIMARY KEY)") ::
                    Nil
                )
            } with Sqlite.runWith(db)
              with DbError.runToResult;
            match dupRes {
                case Err((Kind.MigrationFailed, _)) => ()
                case other => Assert.fail("Expected MigrationFailed on duplicate version, got ${other}")
            }
        })

    // =========================================================================
    // 2. Admin TableResource Row-Scope IDOR, Optimistic Lock & Reserved Cols
    // =========================================================================

    type alias ScopedOrderRow = {
        id        = Int64,
        tenantId  = String,
        title     = String,
        orderRank = Int32,
        version   = Int64
    }

    type alias ScopedOrderForm = {
        tenantId  = String,
        title     = String,
        orderRank = Int32,
        version   = Int64
    }

    def scopedOrderTable(): TableCodec[ScopedOrderRow] =
        TableCodec.make("scoped_orders", id -> tenantId -> title -> orderRank -> version -> {
            id = id, tenantId = tenantId, title = title, orderRank = orderRank, version = version
        })
            |> TableCodec.id64("id", r -> r#id)
            |> TableCodec.textField("tenant_id", r -> r#tenantId)
            |> TableCodec.textField("title", r -> r#title)
            |> TableCodec.intField("order", r -> r#orderRank)
            |> TableCodec.int64Field("version", r -> r#version)
            |> TableCodec.finish

    def scopedOrderFormCodec(): Codec[ScopedOrderForm] =
        Codec.obj("ScopedOrderForm", tenantId -> title -> orderRank -> version -> {
            tenantId = tenantId, title = title, orderRank = orderRank, version = version
        })
            |> Codec.reqField("tenantId", r -> r#tenantId, Codec.nonEmptyString())
            |> Codec.reqField("title", r -> r#title, Codec.nonEmptyString())
            |> Codec.reqField("orderRank", r -> r#orderRank, Codec.int32())
            |> Codec.reqField("version", r -> r#version, Codec.int64())
            |> Codec.finish

    @Test
    pub def testAdminRowScopeIdorOptimisticLockOmissionAndReservedColumn(): Unit \ {IO, Assert} =
        DbTest.withMigratedSqlite(Nil, db -> {
            let _ = run {
                let _ = Db.executeSql(
                    "CREATE TABLE scoped_orders (" +
                    "id INTEGER PRIMARY KEY AUTOINCREMENT, " +
                    "tenant_id TEXT NOT NULL, " +
                    "title TEXT NOT NULL, " +
                    "\"order\" INTEGER NOT NULL, " +
                    "version BIGINT NOT NULL DEFAULT 1)"
                );
                let _ = Db.executeSql("INSERT INTO scoped_orders (tenant_id, title, \"order\", version) VALUES ('t1', 'T1 First', 10, 1)");
                let _ = Db.executeSql("INSERT INTO scoped_orders (tenant_id, title, \"order\", version) VALUES ('t2', 'T2 Secret', 20, 1)");
                Audit.initSchema()
            } with Sqlite.runWith(db)
              with DbError.runToResult;

            let panel = TableResource.makeId64(
                "scoped_orders", "Orders", "Order",
                scopedOrderTable(), scopedOrderFormCodec(),
                "id", r -> r#id,
                (pid, f) -> { id = pid, tenantId = f#tenantId, title = f#title, orderRank = f#orderRank, version = f#version + 1i64 },
                r -> { tenantId = r#tenantId, title = r#title, orderRank = r#orderRank, version = r#version }
            )
                |> TableResource.withRowTitle(r -> r#title)
                |> TableResource.withColumns(Field.text("title", "Title", r -> r#title) :: Nil)
                |> TableResource.withOptimisticLock("version", r -> "${r#version}")
                |> TableResource.withRowScope(_ -> Some(("tenant_id = ?", SqlValue.text("t1") :: Nil)))
                |> TableResource.withBulkDelete
                |> TableResource.toPanel;

            let site = Admin.make("Console")
                |> Admin.withBasePath("/admin")
                |> Admin.register("Orders", panel);
            let actor = Auth.makePrincipal("u-t1", "Tenant1 Admin", "admin" :: Nil);
            let sessStore = SessionStore.makeInMemory();
            let sessionCfg = Session.config("admin-row-scope-test-secret-key-32b");
            let adminRouter: Router[{Req, HttpError, Session, Random, Auth, Db, DbError, Clock}] =
                Admin.toRouter(site);
            let withAuth = adminRouter
                |> Router.withMiddleware(h -> () -> Auth.runWithPrincipal(actor, h));
            let webApp = withAuth
                |> Router.toApp
                |> Csrf.middleware(Csrf.defaultConfig())
                |> Middleware.errorHtml
                |> Session.middleware(sessionCfg);

            let app: App[IO] = req ->
                run { webApp(req) }
                    with SessionStore.runInMemory(sessStore)
                    with Random.runDeterministic(42i64)
                    with Sqlite.runWith(db)
                    with DbError.runToHttpErrorSafe
                    with TestEffects.runSilentLogger
                    with HttpError.runAsHtml
                    with TestEffects.runFixedClock(1735689600000i64);

            region rc {
                let browser = TestSession.make(rc) |> TestSession.withAutoCsrf(true);
                let _ = TestSession.get("/admin/scoped_orders/new", app, browser);

                // 1. Cross-tenant bulk delete of T2's row (id=2) must be rejected (404) & keep id=2 intact
                let crossBulk = TestSession.postForm("/admin/scoped_orders/bulk/delete_selected", ("ids", "2") :: Nil, app, browser);
                TestAssert.status(404, crossBulk);

                // 2. Cross-tenant create (tenantId = t2) must fail & roll back
                let crossCreate = TestSession.postForm(
                    "/admin/scoped_orders",
                    ("tenantId", "t2") :: ("title", "Forged T2") :: ("orderRank", "99") :: ("version", "0") :: Nil,
                    app, browser
                );
                TestAssert.status(422, crossCreate);

                // 3. Valid T1 create with SQL reserved word column "order" succeeds
                let okCreate = TestSession.sendNoRedirect(
                    Request.post("/admin/scoped_orders")
                        |> Request.withHeader("Content-Type", "application/x-www-form-urlencoded")
                        |> Request.withBody("tenantId=t1&title=T1+Second&orderRank=30&version=0"),
                    app, browser
                );
                assertEq(expected = Status.seeOther(), Response.status(okCreate));

                // 4. Omitting `_version` on an optimistic-locked resource must return 409 Conflict!
                let missingVer = TestSession.postForm(
                    "/admin/scoped_orders/1",
                    ("tenantId", "t1") :: ("title", "Bypass Lock") :: ("orderRank", "15") :: ("version", "1") :: Nil,
                    app, browser
                );
                TestAssert.status(409, missingVer);

                // 5. Updating T1's record to move it into T2's tenant_id must fail & roll back
                let moveTenant = TestSession.postForm(
                    "/admin/scoped_orders/1",
                    ("_version", "1") :: ("tenantId", "t2") :: ("title", "Moved") :: ("orderRank", "15") :: ("version", "1") :: Nil,
                    app, browser
                );
                TestAssert.status(422, moveTenant)
            };

            // Verify T2 has exactly its original 1 row untouched in SQLite
            let t2CountRes = run {
                Db.queryOneMap("SELECT COUNT(*) AS cnt FROM scoped_orders WHERE tenant_id = 't2'", Nil, Row.requireInt("cnt"))
            } with Sqlite.runWith(db)
              with DbError.runToResult;
            assertEq(expected = Ok(Some(1)), t2CountRes);

            // 6. Audit link URL-encodes slash/query characters in text primary keys
            let entry = AuditEntry.AuditEntry({
                id = 1i64, occurredAtMs = 1000i64, actorId = "u1", actorName = "Ada",
                resourceSlug = "items", recordId = "a/../../logout?x=1", action = "update",
                summary = "Edited item", diffJson = "[]"
            });
            let html = View.render(Audit.renderHistoryList("/admin", entry :: Nil));
            assertTrue(String.contains({substr = "/admin/items/a%2F..%2F..%2Flogout%3Fx%3D1"}, html))
        })

    // =========================================================================
    // 3. SafeFs Symlink Ancestor Traversal Protection
    // =========================================================================

    @Test
    pub def testSafeFsBlocksDirectoryCreationThroughAncestorSymlink(): Unit \ {IO, Assert} =
        region rc {
            let attrs: Array[FileAttribute[JObjectJava], rc] = Array#{} @ rc;
            let noFollow: Array[LinkOption, rc] = Array#{LinkOption.NOFOLLOW_LINKS} @ rc;
            let rootDir: Path = Files.createTempDirectory("weft-safefs-root-", attrs);
            let outsideDir: Path = Files.createTempDirectory("weft-safefs-outside-", attrs);
            let symlinkInRoot = rootDir.resolve("escape_link");
            let _ = Files.createSymbolicLink(symlinkInRoot, outsideDir, attrs);
            let danglingLink = rootDir.resolve("dangling_file");
            let _ = Files.createSymbolicLink(danglingLink, outsideDir.resolve("nonexistent.txt"), attrs);

            let res1 = SafeFs.prepareWriteTarget(rootDir.toString(), "escape_link/created_outside/evil.txt");
            match res1 {
                case Err(_) => ()
                case Ok(_)  => Assert.fail("Expected SafeFs.prepareWriteTarget to reject symlink ancestor")
            };
            // Verify directory was NOT created inside outsideDir!
            assertFalse(Files.exists(outsideDir.resolve("created_outside"), noFollow));

            let res2 = SafeFs.prepareWriteTarget(rootDir.toString(), "dangling_file");
            match res2 {
                case Err(_) => ()
                case Ok(_)  => Assert.fail("Expected SafeFs.prepareWriteTarget to reject dangling target symlink")
            };

            let _ = Files.deleteIfExists(danglingLink);
            let _ = Files.deleteIfExists(symlinkInRoot);
            let _ = Files.deleteIfExists(outsideDir);
            let _ = Files.deleteIfExists(rootDir);
            ()
        }

    // =========================================================================
    // 4. Codec.Gen, Endpoint.queryCodec Multi-Value & OpenApi Status Codes
    // =========================================================================

    @Test
    pub def testCodecGenShortMaxLengthNegativeMaxIntAndExtrema(): Unit \ Assert = {
        let iso2 = Codec.nonEmptyString() |> Codec.maxLength(2);
        match Codec.decode(iso2, Codec.example(iso2)) {
            case Ok(s)     => assertTrue(String.length(s) >= 1 and String.length(s) <= 2)
            case Err(errs) => Assert.fail("Expected valid iso2 example, got: ${errs}")
        };
        List.forEach(seed -> {
            let s = Codec.generate(Int32.toInt64(seed), iso2);
            assertTrue(String.length(s) >= 1 and String.length(s) <= 2)
        }, List.range(1, 25));

        let negInt = Codec.int32() |> Codec.maxInt(-1000);
        List.forEach(seed -> {
            assertTrue(Codec.generate(Int32.toInt64(seed), negInt) <= -1000)
        }, List.range(1, 25));

        let negInt64 = Codec.int64() |> Codec.maxInt64(-20000i64);
        List.forEach(seed -> {
            assertTrue(Codec.generate(Int32.toInt64(seed), negInt64) <= -20000i64)
        }, List.range(1, 25));

        let minZero = Codec.string() |> Codec.minLength(0);
        assertTrue(List.forAll(match (_, bad) -> Result.isErr(Codec.decode(minZero, bad)), Codec.invalidExamples(minZero)));

        let extMin = Codec.int32() |> Codec.minInt(Int32.minValue());
        let extMax = Codec.int32() |> Codec.maxInt(Int32.maxValue());
        assertTrue(List.forAll(match (_, bad) -> Result.isErr(Codec.decode(extMin, bad)), Codec.invalidExamples(extMin)));
        assertTrue(List.forAll(match (_, bad) -> Result.isErr(Codec.decode(extMax, bad)), Codec.invalidExamples(extMax)))
    }

    @Test
    pub def testEndpointQueryCodecRepeatedParamsAndOpenApiNoPhantom200(): Unit \ Assert = {
        let filterCodec = Codec.obj("TagFilter", tags -> tags)
            |> Codec.reqField("tag", xs -> xs, Codec.list(Codec.nonEmptyString()))
            |> Codec.finish;

        let searchEp = Endpoint.get("/items")
            |> Endpoint.queryCodec(filterCodec)
            |> Endpoint.jsonResponse(Status.ok(), Codec.list(Codec.string()));

        let createEp = Endpoint.post("/items")
            |> Endpoint.jsonBody(Codec.nonEmptyString())
            |> Endpoint.jsonResponse(Status.created(), Codec.nonEmptyString());

        let router = Router.empty()
            |> Router.implement(searchEp, tags -> tags)
            |> Router.implement(createEp, name -> name);

        let app = router
            |> Router.toApp
            |> Middleware.validationErrorJson
            |> Middleware.errorJson;

        let res = TestClient.get("/items?tag=alpha&tag=beta", app);
        assertEq(expected = Status.ok(), Response.status(res));
        assertEq(expected = "[\"alpha\",\"beta\"]", Response.body(res));

        let specJson = OpenApi.toJson(Router.toOpenApi("Items API", "1.0.0", router));
        let specStr = Json.toCompactString(specJson);
        match Json.parse(specStr) {
            case Err(e) => Assert.fail("Invalid OpenAPI JSON: ${e}")
            case Ok(root) =>
                let postResps = root
                    |> FromJson.getAtKey("paths")
                    |> Result.flatMap(FromJson.getAtKey("/items"))
                    |> Result.flatMap(FromJson.getAtKey("post"))
                    |> Result.flatMap(FromJson.getAtKey("responses"));
                match postResps {
                    case Ok(JObject(m)) =>
                        assertTrue(Map.memberOf("201", m));
                        assertFalse(Map.memberOf("200", m))
                    case other => Assert.fail("Expected responses object on POST /items, got ${other}")
                }
        }
    }

    // =========================================================================
    // 5. Headers CRLF, Htmx URL Sanitization, Gunzip Cap & Multipart Boundary
    // =========================================================================

    @Test
    pub def testHeadersCrlfHtmxSanitizeGunzipCapAndQuotedMultipartBoundary(): Unit \ Assert = {
        let h = Headers.empty() |> Headers.set("X-Custom", "ok\r\nX-Injected: evil\u0000");
        assertEq(expected = Some("okX-Injected: evil"), Headers.get("X-Custom", h));

        let hx1 = Htmx.redirect("javascript:alert(1)");
        assertEq(expected = Some("about:blank"), Response.header("HX-Redirect", hx1));
        let hx2 = Htmx.location("  java\tscript:evil()");
        assertEq(expected = Some("about:blank"), Response.header("HX-Location", hx2));
        let hxOk = Htmx.redirect("/orders/42");
        assertEq(expected = Some("/orders/42"), Response.header("HX-Redirect", hxOk));

        let payload = Body.utf8Bytes(String.repeat(2048, "Z"));
        let gz = Compression.gzip(payload);
        assertEq(expected = Ok(payload), Compression.gunzipBounded(4096, gz));
        match Compression.gunzipBounded(512, gz) {
            case Err(_) => ()
            case Ok(_)  => Assert.fail("Expected gunzipBounded to reject payload exceeding cap")
        };

        assertEq(
            expected = Some("part;boundary=1"),
            Multipart.extractBoundary("multipart/form-data; boundary=\"part;boundary=1\"; charset=utf-8")
        )
    }

    // =========================================================================
    // 6. Cache Lock Preservation, Session Regenerate & RateLimiter Eviction
    // =========================================================================

    @Test
    pub def testCacheClearPreservesActiveLocksAcrossBackends(): Unit \ {IO, Assert} = {
        let pureHeld = run {
            let ok1 = Cache.acquireLock("deploy", "node-a", 5000i64, 1000i64);
            Cache.putForever("k", "v");
            Cache.clear();
            let ok2 = Cache.acquireLock("deploy", "node-b", 5000i64, 1000i64);
            ok1 and not ok2
        } with Cache.runPure;
        assertTrue(pureHeld);

        let mem = Cache.makeInMemory();
        let memHeld = run {
            let ok1 = Cache.acquireLock("deploy", "node-a", 5000i64, 1000i64);
            Cache.putForever("k", "v");
            Cache.clear();
            let ok2 = Cache.acquireLock("deploy", "node-b", 5000i64, 1000i64);
            ok1 and not ok2
        } with Cache.runInMemory(mem);
        assertTrue(memHeld);

        DbTest.withMigratedSqlite(Cache.migrations(), db -> {
            let dbHeld = run {
                let ok1 = Cache.acquireLock("deploy", "node-a", 5000i64, 1000i64);
                Cache.putForever("k", "v");
                Cache.clear();
                let ok2 = Cache.acquireLock("deploy", "node-b", 5000i64, 1000i64);
                ok1 and not ok2
            } with Cache.runWithDb
              with Sqlite.runWith(db)
              with DbError.runToResult;
            assertEq(expected = Ok(true), dbHeld)
        })
    }

    def extractSignedSessionCookie(res: Response): (String, String) = {
        let signed = Option.getWithDefault("", Response.header("Set-Cookie", res))
            |> String.splitOn({substr = ";"})
            |> List.head
            |> Option.getWithDefault("")
            |> String.replace({src = "weft_session="}, {dst = ""});
        let rawSid = signed |> String.splitOn({substr = "."}) |> List.head |> Option.getWithDefault("");
        (signed, rawSid)
    }

    @Test
    pub def testSessionRegeneratePreservesMaxLifetimeAndEagerlyDeletesOldId(): Unit \ {IO, Assert} = {
        let store = SessionStore.makeInMemory();
        let cfg = Session.config("session-regenerate-lifetime-secret")
            |> Session.withTtlSeconds(3600)
            |> Session.withMaxLifetimeSeconds(100);

        let failAfterRegen: Unit -> String \ {Session, HttpError} = () -> {
            let _ = Session.regenerate();
            HttpError.badRequest("abort after regenerate")
        };

        let app: App[{SessionStore, Random, Clock}] = Router.empty()
            |> Router.post("/start", () -> { Session.put("k", "v"); "started" })
            |> Router.post("/regen-then-fail", failAfterRegen)
            |> Router.post("/regen-ok", () -> { let _ = Session.regenerate(); "rotated" })
            |> Router.get("/read", () -> Session.getOrDefault("k", "missing"))
            |> Router.toApp
            |> Session.middleware(cfg)
            |> Middleware.errorText;

        let sendAt = (tMs: Int64, req: Request) ->
            run { app(req) }
                with SessionStore.runInMemory(store)
                with Random.runDeterministic(tMs)
                with TestEffects.runFixedClock(tMs);

        let r1 = sendAt(1000000i64, Request.post("/start"));
        let (signed1, rawSid1) = extractSignedSessionCookie(r1);

        // Rotate at t + 60s -> must NOT reset the 100s maxLifetime cap!
        let r2 = sendAt(1060000i64, Request.post("/regen-ok") |> Request.withCookie("weft_session", signed1));
        let (signed2, _) = extractSignedSessionCookie(r2);

        // At t + 110s (> 100s from initial creation, though only 50s since regenerate), session must be expired!
        let rExpired = sendAt(1110000i64, Request.get("/read") |> Request.withCookie("weft_session", signed2));
        assertEq(expected = "missing", Response.body(rExpired));

        let oldLoaded = run {
            SessionStore.loadSession(rawSid1, 1060000i64)
        } with SessionStore.runInMemory(store);
        assertTrue(Option.isEmpty(oldLoaded));

        // Even when HttpError unwinds past Session.middleware, regenerate eagerly deletes old session ID
        let r3 = sendAt(2000000i64, Request.post("/start"));
        let (signed3, rawSid3) = extractSignedSessionCookie(r3);
        let _ = sendAt(2001000i64, Request.post("/regen-then-fail") |> Request.withCookie("weft_session", signed3));
        let leakedLoaded = run {
            SessionStore.loadSession(rawSid3, 2001000i64)
        } with SessionStore.runInMemory(store);
        assertTrue(Option.isEmpty(leakedLoaded))
    }

    @Test
    pub def testRateLimiterProtectsLockoutAgainstDummyHeapPrefixAttack(): Unit \ {IO, Assert} = {
        let rlStore = RateLimiter.makeInMemoryWithCapacity(15);
        run {
            List.forEach(i -> {
                let _ = RateLimiter.hit("dummy-${i}", 2, 60000i64, 1000i64);
                let _ = RateLimiter.hit("dummy-${i}", 2, 60000i64, 1000i64);
                ()
            }, List.range(0, 10));
            let _ = RateLimiter.hit("victim", 2, 60000i64, 1005i64);
            let Decision.Decision(d2) = RateLimiter.hit("victim", 2, 60000i64, 1005i64);
            assertTrue(d2#allowed);
            let Decision.Decision(d3) = RateLimiter.hit("victim", 2, 60000i64, 1006i64);
            assertFalse(d3#allowed);

            // Flood 40 fresh single-hit keys at t=2000
            List.forEach(i -> {
                let _ = RateLimiter.hit("flood-${i}", 2, 60000i64, 2000i64);
                ()
            }, List.range(0, 40));

            // Victim MUST remain blocked!
            let Decision.Decision(dAfter) = RateLimiter.hit("victim", 2, 60000i64, 2001i64);
            assertFalse(dAfter#allowed)
        } with RateLimiter.runInMemory(rlStore)
    }

    // =========================================================================
    // 7. Metrics NaN Guard, Random.runFixedSequence & Behavior Location Redaction
    // =========================================================================

    @Test
    pub def testMetricsNanGuardRandomFixedSequenceAndBehaviorLocationRedaction(): Unit \ {IO, Assert} = {
        let prom = run {
            Metrics.observeHistogram("req_ms", Nil, 12.5, 10.0 :: 50.0 :: Nil);
            Metrics.observeHistogram("req_ms", Nil, Float64.nan(), 10.0 :: 50.0 :: Nil);
            Metrics.setGauge("queue_depth", Nil, 4.0);
            Metrics.setGauge("queue_depth", Nil, Float64.nan());
            Metrics.addGauge("queue_depth", Nil, Float64.nan());
            Metrics.renderPrometheus()
        } with Metrics.runPure;
        assertFalse(String.contains({substr = "NaN"}, prom));
        assertTrue(String.contains({substr = "req_ms_sum 12.5"}, prom));
        assertTrue(String.contains({substr = "queue_depth 4.0"}, prom));

        let uuid = run {
            Random.uuidV4()
        } with Random.runFixedSequence(Vector#{1i8, 2i8, 3i8} :: Nil);
        assertEq(expected = 36, String.length(uuid));

        let (pgShutdownKind, _) = Jdbc.classifySqlException(new SQLException("terminating connection", "57P01"));
        assertEq(expected = Kind.ConnectionFailed, pgShutdownKind);
        let (pgDdlKind, _) = Jdbc.classifySqlException(new SQLException("constraint \"foo\" does not exist", "42704"));
        assertEq(expected = Kind.QueryFailed, pgDdlKind);

        let stepsList: ArrayList[JObjectJava] = new ArrayList();
        let redirectApp: App[{}] = _ -> Response.seeOther("/auth/reset?token=topsecret123&mode=1#form");
        Behavior.withRecording(stepsList, redirectApp, recordedApp -> {
            let _ = TestClient.get("/trigger", recordedApp);
            ()
        });
        let steps = Behavior.collectSteps(stepsList);
        match steps {
            case step :: Nil =>
                assertFalse(String.contains({substr = "topsecret123"}, step#resLocation));
                assertTrue(String.contains({substr = "[REDACTED]"}, step#resLocation))
            case _ => Assert.fail("Expected 1 recorded BehaviorStep")
        }
    }

    // =========================================================================
    // 8. PostgreSQL UUID/JSONB Text Bind & Parallel RollbackSession Isolation
    // =========================================================================

    @Test
    pub def testPostgresNativeUuidJsonbBindAndParallelRollbackSessions(): Unit \ {IO, Assert} = {
        let workerCount = 6;
        let ready = new CountDownLatch(workerCount);
        let startGate = new CountDownLatch(1);
        let done = new CountDownLatch(workerCount);
        let errors: ConcurrentLinkedQueue[String] = new ConcurrentLinkedQueue();

        let setupFn = db -> {
            let initRes = run {
                Db.executeSql(
                    "CREATE TABLE pg_parallel_items (" +
                    "id BIGSERIAL PRIMARY KEY, " +
                    "ext_id UUID NOT NULL, " +
                    "meta JSONB NOT NULL, " +
                    "counter INTEGER NOT NULL DEFAULT 0); " +
                    "INSERT INTO pg_parallel_items (ext_id, meta, counter) VALUES " +
                    "('00000000-0000-4000-8000-000000000001', '{\"seed\":true}', 10)"
                )
            } with Postgres.runWith(db)
              with DbError.runToResult;
            match initRes {
                case Ok(_)         => ()
                case Err((_, msg)) => Assert.fail("Setup failed: ${msg}")
            }
        };

        DbTest.withPostgresRollbackSession("pg-parallel-uuid-jsonb-v1", setupFn, (_db, session) -> {
            let r = run {
                Db.queryOneMap("SELECT COUNT(*) AS cnt FROM pg_parallel_items", Nil, Row.requireInt("cnt"))
            } with Postgres.runOnRollbackSession(session)
              with DbError.runToResult;
            assertEq(expected = Ok(Some(1)), r)
        });

        List.forEach(idx -> {
            let runnable = new Runnable {
                def $run(_this: Runnable): Unit \ IO = {
                    ready.countDown();
                    let _ = startGate.await();
                    try {
                        let _ = run {
                            DbTest.withPostgresRollbackSession("pg-parallel-uuid-jsonb-v1", setupFn, (_db, session) -> {
                                let txRes = run {
                                    let _ = Db.execute(
                                        "UPDATE pg_parallel_items SET counter = counter + 1 WHERE id = 1",
                                        Nil
                                    );
                                    let idA = Db.insertAndGetId(
                                        "INSERT INTO pg_parallel_items (ext_id, meta, counter) VALUES (?, ?, ?)",
                                        SqlValue.text("550e8400-e29b-41d4-a716-446655440000") ::
                                        SqlValue.text("{\"worker\":${idx},\"step\":1}") ::
                                        SqlValue.int(idx) :: Nil
                                    );
                                    let idB = Db.insertAndGetId(
                                        "INSERT INTO pg_parallel_items (ext_id, meta, counter) VALUES (?, ?, ?)",
                                        SqlValue.text("550e8400-e29b-41d4-a716-446655440001") ::
                                        SqlValue.text("{\"worker\":${idx},\"step\":2}") ::
                                        SqlValue.int(idx) :: Nil
                                    );
                                    (idA, idB)
                                } with Postgres.runOnRollbackSession(session)
                                  with DbError.runToResult;
                                match txRes {
                                    case Ok((2i64, 3i64)) => ()
                                    case other =>
                                        let _ = errors.add("Worker ${idx} expected deterministic sequence IDs (2, 3), got ${other}");
                                        ()
                                }
                            })
                        } with handler Assert {
                            def assert(cond, msg, k) = {
                                if (not cond) {
                                    let _ = errors.add("Worker ${idx} assertion failed: ${RichString.toString(msg)}");
                                    ()
                                } else ();
                                k()
                            }
                        };
                        ()
                    } catch {
                        case ex: Throwable =>
                            let _ = errors.add("Worker ${idx} threw: ${ex.getMessage()}");
                            ()
                    };
                    done.countDown()
                }
            };
            let _ = Thread.ofVirtual().start(runnable);
            ()
        }, List.range(0, workerCount));

        let _ = ready.await();
        startGate.countDown();
        let _ = done.await();
        if (not errors.isEmpty()) {
            let firstErr = errors.poll();
            Assert.fail("Parallel RollbackSession test failed: ${firstErr}")
        } else ()
    }

    // =========================================================================
    // 9. Redis Stale Idle Socket Reconnect & Relative PX Cache Expiration
    // =========================================================================

    @Test
    pub def testRedisStaleIdleKeepAliveReconnectAndRelativePxCache(): Unit \ {IO, Assert} = {
        let ss = new ServerSocket(0);
        let port = ss.getLocalPort();
        let connCount = new AtomicInteger(0);
        let sawPx = new AtomicBoolean(false);
        let running = new AtomicBoolean(true);

        let _ = Thread.ofVirtual().start(new Runnable {
            def $run(_r: Runnable): Unit \ IO = {
                def acceptLoop(): Unit \ IO =
                    if (running.get()) {
                        try {
                            let sock = ss.accept();
                            let cIdx = connCount.incrementAndGet();
                            let _ = Thread.ofVirtual().start(new Runnable {
                                def $run(_c: Runnable): Unit \ IO = {
                                    try {
                                        let bin = new BufferedInputStream(sock.getInputStream());
                                        let out = sock.getOutputStream();
                                        def send(s: String): Unit \ IO = {
                                            region rc { out.write(Vector.toArray(rc, Body.utf8Bytes(s))) };
                                            out.flush()
                                        };
                                        if (cIdx == 1) {
                                            // Connection #1: answer initial PING, then immediately close remotely while idle!
                                            let _ = Protocol.readResp(bin);
                                            send("+PONG\r\n");
                                            sock.close()
                                        } else {
                                            def serveLoop(): Unit \ IO =
                                                match Protocol.readResp(bin) {
                                                    case Err(_) => ()
                                                    case Ok(cmdVal) =>
                                                        let tokens = match cmdVal {
                                                            case RespValue.Array(xs) =>
                                                                List.filterMap(v -> match v {
                                                                    case RespValue.BulkString(s)   => Some(String.toUpperCase(s))
                                                                    case RespValue.SimpleString(s) => Some(String.toUpperCase(s))
                                                                    case _                         => None
                                                                }, xs)
                                                            case _ => Nil
                                                        };
                                                        if (List.memberOf("PING", tokens)) {
                                                            send("+PONG\r\n");
                                                            serveLoop()
                                                        } else if (List.memberOf("GET", tokens)) {
                                                            send("$9\r\nrecovered\r\n");
                                                            serveLoop()
                                                        } else if (List.memberOf("PX", tokens) and not List.memberOf("PXAT", tokens)) {
                                                            sawPx.set(true);
                                                            send("+OK\r\n");
                                                            serveLoop()
                                                        } else {
                                                            send("+OK\r\n");
                                                            serveLoop()
                                                        }
                                                };
                                            serveLoop();
                                            sock.close()
                                        }
                                    } catch {
                                        case _: Exception => try { sock.close() } catch { case _: Exception => () }
                                    }
                                }
                            });
                            acceptLoop()
                        } catch {
                            case _: Exception => ()
                        }
                    } else ();
                acceptLoop()
            }
        });

        try {
            let cfg = Redis.local(port) |> Redis.withMaxConnections(1) |> Redis.withTimeouts(1000, 1000);
            match Redis.open(cfg) {
                case Err(e) => Assert.fail("Expected Redis.open to succeed: ${e}")
                case Ok(client) =>
                    // Brief pause so connection #1's FIN arrives while sitting idle in pool
                    Thread.sleep(30i64);
                    assertEq(expected = Ok(Some("recovered")), Redis.get(client, "session:1"));

                    // Cache.put under mocked 1970 clock sends relative PX (not PXAT 1970!)
                    run {
                        Cache.put("token", "abc", 60000i64)
                    } with Redis.runCache(client, "app")
                      with TestEffects.runFixedClock(1000i64);
                    assertTrue(sawPx.get());
                    Redis.close(client)
            }
        } catch {
            case ex: Throwable =>
                running.set(false);
                try { ss.close() } catch { case _: Exception => () };
                throw ex
        };
        running.set(false);
        try { ss.close() } catch { case _: Exception => () }
    }

}
