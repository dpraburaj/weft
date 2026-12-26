mod TestSchemaDiffAndAsyncContracts {
    use Assert.assertEq
    use Assert.assertFalse
    use Assert.assertTrue
    use Time.Clock
    use Util.Json
    use Util.Json.Json.{JObject, JString}
    use Util.Json.ToJson
    use Weft.Admin
    use Weft.Admin.Ops
    use Weft.App
    use Weft.Auth
    use Weft.Auth.Principal
    use Weft.Body
    use Weft.Codec
    use Weft.ContractFuzz
    use Weft.Csrf
    use Weft.Db
    use Weft.Db.Sqlite
    use Weft.DbError
    use Weft.DbTest
    use Weft.Headers
    use Weft.HttpClient
    use Weft.HttpClient.ClientRequest
    use Weft.HttpError
    use Weft.Job
    use Weft.Job.Status
    use Weft.JobContract
    use Weft.JobError
    use Weft.JobQueue
    use Weft.JobStore
    use Weft.JobWorker
    use Weft.Middleware
    use Weft.Migration
    use Weft.PubSub
    use Weft.Random
    use Weft.Req
    use Weft.Request
    use Weft.Response
    use Weft.Router
    use Weft.Session
    use Weft.SessionStore
    use Weft.Sql.Col
    use Weft.Sql.Dialect
    use Weft.Sql.Dialect.SqlType
    use Weft.Sql.Expr
    use Weft.Sql.Schema
    use Weft.Sql.Schema.DiffOp
    use Weft.Sql.Schema.ForeignKeyAction
    use Weft.Sql.Schema.SafetyLevel
    use Weft.Sql.TableCodec
    use Weft.TestAssert
    use Weft.TestEffects
    use Weft.TestSession
    use Weft.Tracing

    import java.util.concurrent.atomic.AtomicInteger

    // =========================================================================
    // 1. TableCodec Constraints/Indexes & Declarative Schema Diffing
    // =========================================================================

    type alias AccountRow = { id = Int64, email = String, tier = String }
    type alias OrderRow   = { id = Int64, accountId = Int64, totalCents = Int64 }

    def accountsCodec(): TableCodec[AccountRow] =
        TableCodec.make("accounts", id -> email -> tier -> { id = id, email = email, tier = tier })
            |> TableCodec.id64("id", a -> a#id)
            |> TableCodec.field(Col.text("email"), Schema.textCol("email") |> Schema.notNull |> Schema.unique, a -> a#email)
            |> TableCodec.field(Col.text("tier"), Schema.textCol("tier") |> Schema.notNull |> Schema.defaultVal("free"), a -> a#tier)
            |> TableCodec.finish
            |> TableCodec.withIndex("idx_accounts_tier", "tier" :: Nil)
            |> TableCodec.withCheck(Some("chk_tier_nonempty"), Expr.neq("tier", ""))

    def ordersCodec(): TableCodec[OrderRow] =
        TableCodec.make("orders", id -> aid -> total -> { id = id, accountId = aid, totalCents = total })
            |> TableCodec.id64("id", o -> o#id)
            |> TableCodec.field(
                Col.int64("account_id"),
                Schema.bigIntCol("account_id") |> Schema.notNull |> Schema.referencesOnDelete("accounts", "id", ForeignKeyAction.Cascade),
                o -> o#accountId
            )
            |> TableCodec.field(
                Col.int64("total_cents"),
                Schema.bigIntCol("total_cents") |> Schema.notNull |> Schema.check(Expr.gte("total_cents", 0i64)),
                o -> o#totalCents
            )
            |> TableCodec.finish
            |> TableCodec.withIndex("idx_orders_account_id", "account_id" :: Nil)

    @Test
    def testTableCodecExecCreateAndZeroDiffOnSqlite(): Unit \ {IO, Assert} = {
        let specs = TableCodec.toTableSpec(ordersCodec()) :: TableCodec.toTableSpec(accountsCodec()) :: Nil;
        let res = Sqlite.withInMemory(db ->
            run {
                // Intentionally pass orders BEFORE accounts to verify FK dependency ordering!
                let d0 = Schema.diffSpecs(specs, Nil);
                assertFalse(Schema.diffIsEmpty(d0));
                assertFalse(Schema.diffHasWarnings(d0));
                let upSqls = Schema.renderDiffUpSql(d0);
                // accounts must be created before orders
                let firstSql = Option.getWithDefault("", List.head(upSqls));
                assertTrue(String.contains({substr = "CREATE TABLE IF NOT EXISTS accounts"}, firstSql));

                // Synthesize reversible migration from diff and execute it
                let mig = Schema.diffToMigration(1, "init_accounts_orders", d0);
                assertTrue(Option.nonEmpty(Migration.downSql(mig)));
                let applied = Migration.runAll(mig :: Nil);
                assertEq(expected = 1 :: Nil, applied);

                // Live DB now matches TableCodecs with 0 pending changes!
                DbTest.assertNoSpecDiff(specs, Nil);

                // Flix snippet renderer includes safety header and Migration.makeReversible
                let flixCode = Schema.renderDiffMigrationFlix(1, "init_accounts_orders", d0);
                assertTrue(String.contains({substr = "all operations SAFE"}, flixCode));
                assertTrue(String.contains({substr = "Migration.makeReversible("}, flixCode))
            } with Sqlite.runWith(db)
              with DbError.runToResult
        );
        match res {
            case Ok(Ok(()))        => ()
            case Ok(Err((_, msg))) => Assert.fail("DB error: ${msg}")
            case Err(msg)          => Assert.fail("SQLite open error: ${msg}")
        }
    }

    @Test
    def testSchemaDiffDetectsChangesAndZeroDowntimeLints(): Unit \ {IO, Assert} = {
        let res = Sqlite.withInMemory(db ->
            run {
                // Initial DB has `accounts` (with an extra column `legacy_flag` and extra index) plus obsolete `temp_audit` table
                let _ = Db.executeSql(
                    "CREATE TABLE accounts (id INTEGER PRIMARY KEY AUTOINCREMENT, email TEXT NOT NULL UNIQUE, tier TEXT NOT NULL DEFAULT 'free', legacy_flag INTEGER NOT NULL DEFAULT 0)"
                );
                let _ = Db.executeSql("CREATE INDEX idx_accounts_legacy ON accounts (legacy_flag)");
                let _ = Db.executeSql("CREATE TABLE temp_audit (id INTEGER PRIMARY KEY)");

                // Target schema: drops legacy_flag, adds NOT NULL `org_id` without default AND unindexed FK, drops `temp_audit`, drops `idx_accounts_legacy`, adds `idx_accounts_tier`
                let evolvedAccounts =
                    Schema.createTable("accounts")
                        |> Schema.ifNotExists
                        |> Schema.column(Schema.idCol("id"))
                        |> Schema.column(Schema.textCol("email") |> Schema.notNull |> Schema.unique)
                        |> Schema.column(Schema.textCol("tier") |> Schema.notNull |> Schema.defaultVal("free"))
                        |> Schema.column(
                            Schema.bigIntCol("org_id")
                                |> Schema.notNull
                                |> Schema.references("orgs", "id")
                        );
                let newIdx = Schema.createIndex("idx_accounts_tier", "accounts", "tier" :: Nil) |> Schema.indexIfNotExists;

                let d = Schema.diff(evolvedAccounts :: Nil, newIdx :: Nil, Nil);
                assertFalse(Schema.diffIsEmpty(d));
                assertTrue(Schema.diffHasUnsafe(d));

                let lintCodes = Schema.diffLints(d) |> List.map(Schema.lintCode);
                assertTrue(List.memberOf("ADD_NOT_NULL_NO_DEFAULT", lintCodes));
                assertTrue(List.memberOf("UNINDEXED_FOREIGN_KEY", lintCodes));
                assertTrue(List.memberOf("DROP_COLUMN_DESTRUCTIVE", lintCodes));
                assertTrue(List.memberOf("DROP_TABLE_DESTRUCTIVE", lintCodes));

                let report = Schema.formatDiffReport(d);
                assertTrue(String.contains({substr = "ADD COLUMN accounts.org_id"}, report));
                assertTrue(String.contains({substr = "DROP COLUMN accounts.legacy_flag"}, report));
                assertTrue(String.contains({substr = "DROP TABLE temp_audit"}, report));
                assertTrue(String.contains({substr = "[UNSAFE]"}, report))
            } with Sqlite.runWith(db)
              with DbError.runToResult
        );
        match res {
            case Ok(Ok(()))        => ()
            case Ok(Err((_, msg))) => Assert.fail("DB error: ${msg}")
            case Err(msg)          => Assert.fail("SQLite open error: ${msg}")
        }
    }

    @Test
    def testSchemaDiffPurePostgresAlterTypeAndNullability(): Unit \ Assert = {
        let liveCols = Map#{
            "id"    => ("bigint", "BIGINT (INT8)", true),
            "price" => ("integer", "INTEGER (INT4)", false)
        };
        let liveTables = Map#{ "items" => ("items", liveCols) };
        let targetTable =
            Schema.createTable("items")
                |> Schema.column(Schema.idCol("id"))
                |> Schema.column(Schema.bigIntCol("price") |> Schema.notNull);

        let d = Schema.diffPure(Dialect.Postgres, targetTable :: Nil, Nil, liveTables, Map.empty(), Nil);
        let upSqls = Schema.renderDiffUpSql(d);
        let downSqls = Schema.renderDiffDownSql(d);
        let codes = Schema.diffLints(d) |> List.map(Schema.lintCode);

        assertTrue(List.memberOf("ALTER TABLE items ALTER COLUMN price TYPE BIGINT", upSqls));
        assertTrue(List.memberOf("ALTER TABLE items ALTER COLUMN price SET NOT NULL", upSqls));
        assertTrue(List.memberOf("ALTER TABLE items ALTER COLUMN price DROP NOT NULL", downSqls));
        assertTrue(List.memberOf("ALTER TABLE items ALTER COLUMN price TYPE integer", downSqls));
        assertTrue(List.memberOf("ALTER_COLUMN_TYPE_LOCK", codes));
        assertTrue(List.memberOf("SET_NOT_NULL_LOCK", codes));
        assertFalse(Schema.diffHasUnsafe(d))
    }

    // =========================================================================
    // 2. Typed JobContract[p], Coverage Check, PubSub.Topic & ContractFuzz
    // =========================================================================

    type alias OrderEmailPayload = { orderId = Int64, recipient = String }

    def orderEmailCodec(): Codec[OrderEmailPayload] =
        Codec.obj("OrderEmailPayload", oid -> email -> { orderId = oid, recipient = email })
            |> Codec.reqField("order_id", r -> r#orderId, Codec.int64() |> Codec.minInt64(1i64))
            |> Codec.reqField("recipient", r -> r#recipient, Codec.email())
            |> Codec.finish

    def orderEmailJob(): JobContract[OrderEmailPayload] =
        JobContract.make("order.email", orderEmailCodec())
            |> JobContract.withQueue("emails")
            |> JobContract.withMaxAttempts(4)
            |> JobContract.withSummary("Send order confirmation email")

    type alias StockEvent = { sku = String, remaining = Int32 }

    def stockEventCodec(): Codec[StockEvent] =
        Codec.obj("StockEvent", sku -> rem -> { sku = sku, remaining = rem })
            |> Codec.reqField("sku", r -> r#sku, Codec.nonEmptyString())
            |> Codec.reqField("remaining", r -> r#remaining, Codec.int32() |> Codec.minInt(0))
            |> Codec.finish

    def stockTopic(): PubSub.Topic[StockEvent] =
        PubSub.topic("inventory.stock", stockEventCodec())

    @Test
    def testTypedJobContractDispatchImplementCoverageAndFuzz(): Unit \ Assert = region rc {
        let now = Ref.fresh(rc, 5000i64);
        let received = Ref.fresh(rc, Nil);

        let reg = JobWorker.emptyRegistry()
            |> JobWorker.implement(orderEmailJob(), payload -> {
                Ref.transform(xs -> (payload#orderId, payload#recipient) :: xs, received)
            });

        // Coverage passes for registered contract, fails for an unregistered one
        JobWorker.assertCoverage(JobContract.meta(orderEmailJob()) :: Nil, reg);
        let missingContract = JobContract.make("invoice.pdf", orderEmailCodec());
        match JobWorker.verifyCoverage(JobContract.meta(orderEmailJob()) :: JobContract.meta(missingContract) :: Nil, reg) {
            case Err(missing) => assertEq(expected = "invoice.pdf" :: Nil, missing)
            case Ok(())       => Assert.fail("Expected verifyCoverage to detect missing 'invoice.pdf'")
        };

        // Generative ContractFuzz on contract, registry, and typed PubSub topic
        ContractFuzz.assertJobContract(42i64, 8, orderEmailJob());
        ContractFuzz.assertJobRegistryContracts(99i64, 8, reg);
        ContractFuzz.assertTopicContract(7i64, 8, stockTopic());

        let cfg = JobWorker.defaultConfig() |> JobWorker.withQueue("emails");
        let (_, _) = run {
            let j1 = JobQueue.dispatchTyped(orderEmailJob(), { orderId = 101i64, recipient = "ada@example.com" });
            assertEq(expected = "emails", Job.queue(j1));
            assertEq(expected = 4, Job.maxAttempts(j1));

            // Deduplicated typed dispatch returns the same active job
            let jDup1 = JobQueue.dispatchTypedUnique("order-202", orderEmailJob(), { orderId = 202i64, recipient = "grace@example.com" });
            let jDup2 = JobQueue.dispatchTypedUnique("order-202", orderEmailJob(), { orderId = 202i64, recipient = "grace@example.com" });
            assertEq(expected = Job.id(jDup1), Job.id(jDup2));

            // Corrupt raw payload fails validation inside typed JobWorker.implement
            let badJob = JobQueue.enqueue(
                Job.spec("order.email", JObject(Map#{"order_id" => ToJson.toJson(0), "recipient" => JString("not-an-email")}))
                    |> Job.withQueue("emails")
                    |> Job.withMaxAttempts(1)
            );

            let drained = JobWorker.drain(cfg, reg);
            assertEq(expected = 3, drained);
            assertEq(expected = (202i64, "grace@example.com") :: (101i64, "ada@example.com") :: Nil, Ref.get(received));

            let badAfter = JobStore.findJob(Job.id(badJob));
            match badAfter {
                case Some(j) =>
                    assertEq(expected = Status.Dead, Job.status(j));
                    assertTrue(String.contains({substr = "Invalid payload"}, Option.getWithDefault("", Job.lastError(j))))
                case None =>
                    Assert.fail("Expected bad job to be persisted as Dead")
            }
        } with JobQueue.runWithStore
          with JobStore.runPure
          with TestEffects.runManualClock(now)
          with TestEffects.runCollectingLogger;
        ()
    }

    @Test
    def testTypedPubSubTopicRecordingAndLiveBroker(): Unit \ {IO, Assert} = {
        let (_, msgs) = PubSub.runRecordingTyped(stockTopic(), () -> {
            let _ = PubSub.publishTyped(stockTopic(), { sku = "SKU-1", remaining = 12 });
            let _ = PubSub.publish("inventory.stock", "{\"sku\":\"\",\"remaining\":-1}");
            let _ = PubSub.publish("other.topic", "ignored");
            ()
        });
        assertEq(expected = 2, List.length(msgs));
        match msgs {
            case Ok(ev) :: Err(_) :: Nil =>
                assertEq(expected = "SKU-1", ev#sku);
                assertEq(expected = 12, ev#remaining)
            case _ =>
                Assert.fail("Expected [Ok(StockEvent), Err(_)] from PubSub.runRecordingTyped")
        };

        // Live in-memory broker typed subscription
        let broker = PubSub.makeInMemory();
        let gotCount = new AtomicInteger(0);
        let errCount = new AtomicInteger(0);
        let subId = PubSub.subscribeTyped(
            broker,
            stockTopic(),
            ev -> {
                if (ev#sku == "SKU-9" and ev#remaining == 3) {
                    let _ = gotCount.incrementAndGet();
                    ()
                } else ()
            },
            _err -> {
                let _ = errCount.incrementAndGet();
                ()
            }
        );
        let n1 = PubSub.publishTypedTo(broker, stockTopic(), { sku = "SKU-9", remaining = 3 });
        let n2 = PubSub.publishTo(broker, "inventory.stock", "not-json");
        PubSub.unsubscribe(broker, "inventory.stock", subId);
        assertEq(expected = 1, n1);
        assertEq(expected = 1, n2);
        assertEq(expected = 1, gotCount.get());
        assertEq(expected = 1, errCount.get())
    }

    // =========================================================================
    // 3. End-to-End Trace Continuity: HTTP -> Db -> JobQueue -> JobWorker -> HttpClient
    // =========================================================================

    @Test
    def testEndToEndTraceContinuityAcrossHttpDbJobsAndHttpClient(): Unit \ Assert = region rc {
        let now = Ref.fresh(rc, 10000i64);

        let notifyJob = JobContract.make("order.notify", orderEmailCodec());
        let reg = JobWorker.emptyRegistry()
            |> JobWorker.implement(notifyJob, payload -> {
                let _ = HttpClient.postJson(
                    "https://hooks.example.test/orders",
                    JObject(Map#{"order_id" => ToJson.toJson(payload#orderId)})
                );
                ()
            })
            |> JobWorker.withMiddleware(h -> job -> HttpClient.withTracing(() -> h(job)));

        let baseApp: App[{Db, DbError, JobQueue}] =
            Router.empty()
                |> Router.post("/orders", () -> {
                    let _ = Db.executeSql("INSERT INTO orders (id) VALUES (42)");
                    let _ = JobQueue.dispatchTyped(notifyJob, { orderId = 42i64, recipient = "buyer@example.com" });
                    Response.created("ok")
                })
                |> Router.toApp
                |> Middleware.errorJson;

        let tracedApp: App[{Db, DbError, JobQueue, Tracing, Random, Clock}] =
            baseApp
                |> Tracing.dbMiddleware
                |> Tracing.jobQueueMiddleware
                |> Tracing.middleware;

        let mockResp = HttpClient.makeResponse(200, Headers.empty(), Body.text("{\"ok\":true}"));

        let stepWithHttpMock: Unit -> (Response, List[ClientRequest]) \ {Db, DbError, JobQueue, JobStore, Clock, Logger, Tracing, Random} = () ->
            HttpClient.runRecording(_ -> Ok(mockResp), () -> {
                let r = tracedApp(Request.post("/orders"));
                let _ = JobWorker.drainTraced(JobWorker.defaultConfig(), reg);
                r
            });

        let stepWithDb: Unit -> Result[(DbError.Kind, String), (Response, List[ClientRequest])] \ {JobQueue, JobStore, Clock, Logger, Tracing, Random} = () ->
            Db.runMockWithDialect(
                Dialect.Postgres,
                (_, _) -> Nil,
                (_, _) -> 1,
                (_, _) -> 42i64,
                () -> DbError.runToResult(stepWithHttpMock)
            );

        let stepWithJobs: Unit -> Result[(DbError.Kind, String), (Response, List[ClientRequest])] \ {Clock, Logger, Tracing, Random} = () ->
            JobStore.runPure(() -> JobQueue.runWithStore(stepWithDb));

        let stepWithTracing: Unit -> (Result[(DbError.Kind, String), (Response, List[ClientRequest])], List[Tracing.Span]) \ {Clock, Logger, Random} = () ->
            Tracing.runRecording(stepWithJobs);

        let (flowRes, spans) =
            TestEffects.runSilentLogger(() ->
                Random.runDeterministic(777i64, () ->
                    TestEffects.runManualClock(now, stepWithTracing)
                )
            );

        let (res, sentReqs) = match flowRes {
            case Ok(pair)         => pair
            case Err((_, errMsg)) => Assert.fail("Unexpected DbError: ${errMsg}"); unreachable!()
        };

        assertEq(expected = 201, Response.statusCode(res));
        let httpTp = Option.getWithDefault("", Response.header("traceparent", res));
        let rootCtx = match Tracing.parseTraceparent(httpTp) {
            case Some(c) => c
            case None    => Assert.fail("Missing response traceparent"); unreachable!()
        };
        let traceId = Tracing.traceId(rootCtx);

        // Every span emitted across HTTP, Db, JobQueue producer, JobWorker consumer, and HttpClient shares the exact traceId!
        assertTrue(List.length(spans) >= 5);
        List.forEach(sp -> assertEq(expected = traceId, Tracing.spanTraceId(sp)), spans);

        let requireSpan = n -> match List.find(sp -> Tracing.spanName(sp) == n, spans) {
            case Some(sp) => sp
            case None     => Assert.fail("missing span '${n}'"); unreachable!()
        };
        let httpSpan     = requireSpan("HTTP POST /orders");
        let dbSpan       = requireSpan("db.INSERT");
        let producerSpan = requireSpan("job.enqueue order.notify");
        let consumerSpan = requireSpan("job.process order.notify");
        let clientSpan   = requireSpan("HTTP POST");

        // Causal parent chain: HTTP -> db.INSERT & job.enqueue -> job.process -> HTTP POST webhook
        assertEq(expected = Some(Tracing.spanSpanId(httpSpan)), Tracing.spanParentSpanId(dbSpan));
        assertEq(expected = Some(Tracing.spanSpanId(httpSpan)), Tracing.spanParentSpanId(producerSpan));
        assertEq(expected = Some(Tracing.spanSpanId(producerSpan)), Tracing.spanParentSpanId(consumerSpan));
        assertEq(expected = Some(Tracing.spanSpanId(consumerSpan)), Tracing.spanParentSpanId(clientSpan));

        // Outbound webhook HttpClient request received the W3C traceparent header with the exact same traceId!
        match sentReqs {
            case req :: Nil =>
                let outTp = Option.getWithDefault("", Headers.get("traceparent", HttpClient.reqHeaders(req)));
                assertTrue(String.contains({substr = traceId}, outTp))
            case _ =>
                Assert.fail("Expected exactly 1 outbound webhook request")
        }
    }

    @Test
    def testJobStoreSqlitePersistsTraceparentColumn(): Unit \ {IO, Assert} = {
        let res = Sqlite.withInMemory(db ->
            run {
                JobStore.initSchema();
                let tp = "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01";
                let spec = JobContract.toSpec({ orderId = 77i64, recipient = "ops@example.com" }, orderEmailJob())
                    |> Job.withTraceparent(tp);
                let inserted = JobStore.insertJob(spec, 1700000000000i64);
                assertEq(expected = Some(tp), Job.traceparent(inserted));
                let reloaded = JobStore.findJob(Job.id(inserted));
                match reloaded {
                    case Some(j) => assertEq(expected = Some(tp), Job.traceparent(j))
                    case None    => Assert.fail("Expected persisted job to reload")
                }
            } with JobStore.runWithDb
              with Sqlite.runWith(db)
              with DbError.runToResult
        );
        match res {
            case Ok(Ok(()))        => ()
            case Ok(Err((_, msg))) => Assert.fail("DB error: ${msg}")
            case Err(msg)          => Assert.fail("SQLite error: ${msg}")
        }
    }

    // =========================================================================
    // 4. Admin Ops: JobContracts Enqueue UI & Typed Replay
    // =========================================================================

    @Test
    def testAdminOpsJobContractsPanelEnqueueAndReplay(): Unit \ Assert = region rc {
        let now = Ref.fresh(rc, 1700000000000i64);
        let reg = JobWorker.emptyRegistry()
            |> JobWorker.implement(orderEmailJob(), _ -> ());
        let contractMetas = JobWorker.contracts(reg);

        let adminSite = Admin.make("Ops Test")
            |> Admin.register("Ops", Ops.jobsPanelWithContracts(contractMetas))
            |> Admin.register("Ops", Ops.jobContractsPanel(contractMetas));

        let actor = Auth.makePrincipal("1", "ops@example.com", "admin" :: Nil);
        let csrfCfg = Csrf.defaultConfig();
        let sessCfg = Session.config("test-admin-secret-0123456789abcdef");
        let adminRouter: Router[{Req, HttpError, Session, Random, Auth, JobStore, Clock}] =
            Admin.toRouter(adminSite);
        let withAuth: Router[{Req, HttpError, Session, Random, JobStore, Clock}] =
            adminRouter |> Router.withMiddleware(h -> () -> Auth.runWithPrincipal(actor, h));
        let webApp0: App[{HttpError, Session, Random, JobStore, Clock}] =
            Router.toApp(withAuth) |> Csrf.middleware(csrfCfg);
        let webApp1: App[{Session, Random, JobStore, Clock}] =
            Middleware.errorHtml(webApp0);
        let app: App[{JobStore, SessionStore, Clock, Random}] =
            Session.middleware(sessCfg, webApp1);

        let runJourney: Unit -> Unit \ {JobStore, SessionStore, Clock, Random, Read[rc], Write[rc], Assert} = () -> {
            let sess = TestSession.make(rc) |> TestSession.withAutoCsrf(true);

            // 1. List Job Contracts panel
            let listRes = TestSession.get("/admin/_job_contracts", app, sess);
            TestAssert.status(200, listRes);
            TestAssert.bodyContainsText("order.email", listRes);

            // 2. Open enqueue form
            let formRes = TestSession.get("/admin/_job_contracts/order.email/enqueue", app, sess);
            TestAssert.status(200, formRes);
            TestAssert.bodyContainsText("Enqueue: order.email", formRes);

            // 3. Invalid submission returns 422 with validation feedback
            let badPost = TestSession.postForm(
                "/admin/_job_contracts/order.email/enqueue",
                ("order_id", "0") :: ("recipient", "bad-email") :: Nil,
                app,
                sess
            );
            TestAssert.status(422, badPost);

            // 4. Valid submission enqueues typed job and redirects
            let okPost = TestSession.postForm(
                "/admin/_job_contracts/order.email/enqueue",
                ("order_id", "555") :: ("recipient", "customer@example.com") :: Nil,
                app,
                sess
            );
            TestAssert.redirectsTo("/admin/_job_contracts", okPost);
            let jobs1 = JobStore.listJobs(Some("emails"), Some(Status.Pending));
            assertEq(expected = 1, List.length(jobs1));

            // 5. Inspect job detail in jobsPanelWithContracts & invoke Clone & Re-enqueue (replay_typed)
            let firstId = match List.head(jobs1) {
                case Some(j) => Job.id(j)
                case None    => Assert.fail("no job"); unreachable!()
            };
            let detailRes = TestSession.get("/admin/_jobs/${firstId}", app, sess);
            TestAssert.status(200, detailRes);
            TestAssert.bodyContainsText("Traceparent", detailRes);

            let replayRes = TestSession.postForm("/admin/_jobs/${firstId}/actions/replay_typed", Nil, app, sess);
            TestAssert.status(303, replayRes);
            let jobs2 = JobStore.listJobs(Some("emails"), Some(Status.Pending));
            assertEq(expected = 2, List.length(jobs2))
        };

        let s1: Unit -> Unit \ {SessionStore, Clock, Random, Read[rc], Write[rc], Assert} = () ->
            JobStore.runPure(runJourney);
        let s2: Unit -> Unit \ {Clock, Random, Read[rc], Write[rc], Assert} = () ->
            SessionStore.runPure(s1);
        let s3: Unit -> Unit \ {Random, Read[rc], Write[rc], Assert} = () ->
            TestEffects.runManualClock(now, s2);
        Random.runDeterministic(42i64, s3)
    }

}
