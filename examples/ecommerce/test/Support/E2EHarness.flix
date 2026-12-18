pub mod Support.E2EHarness {
    use Shared.Schema
    use Support.DbHarness
    use Support.Fixtures
    use Support.PureHarness
    use weft::Weft.App
    use weft::Weft.Behavior
    use weft::Weft.Behavior.BehaviorRecord
    use weft::Weft.Db.Sqlite
    use weft::Weft.DbError
    use weft::Weft.Health
    use weft::Weft.Method
    use weft::Weft.Random
    use weft::Weft.Request
    use weft::Weft.Response
    use weft::Weft.Status
    use weft::Weft.TestSession

    import java.lang.{Object => JObject}
    import java.lang.Runnable
    import java.lang.System
    import java.lang.Thread
    import java.util.ArrayList
    import java.util.concurrent.ArrayBlockingQueue

    ///
    /// Execution backend for Dual-mode End-to-End tests:
    /// - `Pure`: 100% pure, zero-IO, zero-SQLite in-memory handlers (`ShopApp.ShopEffects`)
    /// - `RealDb`: Real SQLite WAL database + real `runWithDb` handlers + real `IO` clock/storage
    ///
    /// Controlled via `E2E_MODE` environment variable (`pure` | `real` | `both`, default: `both`).
    ///
    pub enum E2EBackend with Eq, ToString {
        case Pure
        case RealDb
    }

    pub type alias E2EContext = {
        backend = E2EBackend,
        nowMs   = Int64
    }

    pub def configuredMode(): String \ IO = {
        let raw = System.getenv("E2E_MODE");
        if (Object.isNull(raw)) "both"
        else String.toLowerCase(String.trim(raw))
    }

    pub def shouldRunPure(): Bool \ IO = {
        let m = configuredMode();
        m == "pure" or m == "both"
    }

    pub def shouldRunReal(): Bool \ IO = {
        let m = configuredMode();
        m == "real" or m == "both"
    }

    def executeRec(
        freshStore: Bool,
        scenario: (E2EContext, App[IO]) -> Unit \ {IO, Assert}
    ): Unit \ {IO, Assert} =
        if (System.nanoTime() == 0i64) executeRec(freshStore, scenario)
        else {
            if (shouldRunPure()) runPureAsIoApp(freshStore, scenario) else ();
            if (shouldRunReal()) {
                if (freshStore) runFreshReal(scenario) else runReal(scenario)
            } else ()
        }

    def behaviorRec(
        freshStore: Bool,
        area: String,
        persona: String,
        title: String,
        scenario: (E2EContext, App[IO]) -> Unit \ {IO, Assert}
    ): Unit \ {IO, Assert} =
        if (System.nanoTime() == 0i64) behaviorRec(freshStore, area, persona, title, scenario)
        else {
            let runP = shouldRunPure();
            let runR = shouldRunReal();
            let stepsList: ArrayList[JObject] = new ArrayList();
            let pureMs = if (runP) {
                let t0 = System.currentTimeMillis();
                runPureAsIoApp(freshStore, (ctx, app) ->
                    if (runR) scenario(ctx, app)
                    else Behavior.withRecording(stepsList, app, recordedApp -> scenario(ctx, recordedApp))
                );
                Int64.max(0i64, System.currentTimeMillis() - t0)
            } else 0i64;
            let realMs = if (runR) {
                let t0 = System.currentTimeMillis();
                let runner = if (freshStore) runFreshReal else runReal;
                runner((ctx, app) ->
                    Behavior.withRecording(stepsList, app, recordedApp -> scenario(ctx, recordedApp))
                );
                Int64.max(0i64, System.currentTimeMillis() - t0)
            } else 0i64;
            let rec: BehaviorRecord = {
                id          = Behavior.slugify("${area}-${title}"),
                area        = area,
                persona     = persona,
                title       = title,
                pureRan     = runP,
                purePassed  = runP,
                pureMs      = pureMs,
                realRan     = runR,
                realPassed  = runR,
                realMs      = realMs,
                steps       = Behavior.collectSteps(stepsList),
                updatedAtMs = System.currentTimeMillis()
            };
            Behavior.writeBehavior(Behavior.defaultDir(), rec)
        }

    ///
    /// Primary E2E Behavior entrypoint: runs `scenario` against `E2E_MODE` (`pure` | `real` | `both`)
    /// and automatically publishes the verified behavior + live HTTP trace to `build/behaviors/*.json`
    /// for the PM / QA / Engineering portal (`/_behaviors`).
    ///
    pub def behavior(
        area: String,
        persona: String,
        title: String,
        scenario: (E2EContext, App[IO]) -> Unit \ {IO, Assert}
    ): Unit \ {IO, Assert} =
        behaviorRec(false, area, persona, title, scenario)

    ///
    /// E2E Behavior entrypoint for First-Run Setup Wizard tests on an uninitialized store.
    ///
    pub def behaviorFreshStore(
        area: String,
        persona: String,
        title: String,
        scenario: (E2EContext, App[IO]) -> Unit \ {IO, Assert}
    ): Unit \ {IO, Assert} =
        behaviorRec(true, area, persona, title, scenario)

    ///
    /// Single E2E entrypoint: runs `scenario` against the backend(s) configured by `E2E_MODE`
    /// (`pure` = 100% in-memory pure domain handlers, `real` = real SQLite WAL + DB handlers, `both` = default).
    ///
    pub def execute(
        scenario: (E2EContext, App[IO]) -> Unit \ {IO, Assert}
    ): Unit \ {IO, Assert} =
        executeRec(false, scenario)

    ///
    /// Single E2E entrypoint for First-Run Setup Wizard tests on an uninitialized store.
    ///
    pub def executeFreshStore(
        scenario: (E2EContext, App[IO]) -> Unit \ {IO, Assert}
    ): Unit \ {IO, Assert} =
        executeRec(true, scenario)

    def runPureAsIoApp(
        freshStore: Bool,
        scenario: (E2EContext, App[IO]) -> Unit \ {IO, Assert}
    ): Unit \ {IO, Assert} = {
        let reqQ = new ArrayBlockingQueue(1);
        let resQ = new ArrayBlockingQueue(1);
        let task = new Runnable {
            def $run(_this: Runnable): Unit \ IO = {
                let serve: App[ShopApp.ShopEffects] -> Unit \ ShopApp.ShopEffects + IO = pureApp -> {
                    def loop(): Unit \ ShopApp.ShopEffects + IO = {
                        let raw = reqQ.take();
                        let reqOpt: Option[Request] = unchecked_cast(raw as Option[Request]);
                        match reqOpt {
                            case None => ()
                            case Some(req) =>
                                let resp = pureApp(req);
                                resQ.put(unchecked_cast(resp as JObject));
                                loop()
                        }
                    };
                    loop()
                };
                let _ = if (freshStore) PureHarness.runPureFreshStoreIO(serve)
                        else PureHarness.runPureShopWithOrdersIO(Nil, Nil, serve);
                ()
            }
        };
        let worker = Thread.ofVirtual().name("e2e-pure").start(task);
        let app: App[IO] = req -> {
            reqQ.put(unchecked_cast(Some(req) as JObject));
            unchecked_cast(resQ.take() as Response)
        };
        let ctx: E2EContext = { backend = E2EBackend.Pure, nowMs = 1735689600000i64 };
        scenario(ctx, app);
        let stop: Option[Request] = None;
        reqQ.put(unchecked_cast(stop as JObject));
        worker.join(1000i64)
    }

    ///
    /// Runs an E2E scenario 100% purely (zero IO, zero SQLite, deterministic clock `1735689600000ms`).
    ///
    pub def runPure(
        scenario: (E2EContext, App[ShopApp.ShopEffects]) -> Unit \ ShopApp.ShopEffects + Assert
    ): Unit \ Assert = {
        let ctx: E2EContext = { backend = E2EBackend.Pure, nowMs = 1735689600000i64 };
        let _ = PureHarness.runPureShop(app -> scenario(ctx, app));
        ()
    }

    ///
    /// Runs an E2E scenario against the real SQLite database and real `runWithDb` handlers.
    ///
    pub def runReal(
        scenario: (E2EContext, App[IO]) -> Unit \ IO + Assert
    ): Unit \ {IO, Assert} =
        DbHarness.withTestEnv((_db, app) -> {
            let ctx: E2EContext = { backend = E2EBackend.RealDb, nowMs = System.currentTimeMillis() };
            scenario(ctx, app)
        })

    ///
    /// Runs a First-Run Setup Wizard E2E scenario on a completely uninitialized store (pure, zero IO).
    ///
    pub def runFreshPure(
        scenario: (E2EContext, App[ShopApp.ShopEffects]) -> Unit \ ShopApp.ShopEffects + Assert
    ): Unit \ Assert = {
        let ctx: E2EContext = { backend = E2EBackend.Pure, nowMs = 1735689600000i64 };
        let _ = PureHarness.runPureFreshStore(app -> scenario(ctx, app));
        ()
    }

    ///
    /// Runs a First-Run Setup Wizard E2E scenario on a fresh, unseeded SQLite database (`Schema.initSchemaOnly`).
    ///
    pub def runFreshReal(
        scenario: (E2EContext, App[IO]) -> Unit \ IO + Assert
    ): Unit \ {IO, Assert} =
        match Sqlite.withInMemory(db -> {
            let initRes = run {
                Schema.initSchemaOnly()
            } with Sqlite.runWith(db)
              with DbError.runToResult;
            match initRes {
                case Err((k, msg)) => Assert.fail("Fresh schema init failed (${k}): ${msg}")
                case Ok(()) =>
                    let drainState = Health.makeDrainState();
                    let app = ShopApp.buildWithBaseUrl(Fixtures.testSecret(), 1000, Fixtures.testBaseUrl());
                    let wired = DbHarness.wireTestApp(db, drainState, Fixtures.defaultStaticAssets(), app);
                    let ctx: E2EContext = { backend = E2EBackend.RealDb, nowMs = System.currentTimeMillis() };
                    scenario(ctx, wired)
            }
        }) {
            case Ok(())   => ()
            case Err(msg) => Assert.fail("Failed to open fresh SQLite DB: ${msg}")
        }

    // =========================================================================
    // Backend-Agnostic Polymorphic E2E HTTP Helpers (work in Pure & RealDb!)
    // =========================================================================

    pub def login(
        email: String,
        password: String,
        app: App[ef],
        browser: TestSession[r]
    ): Response \ ef + r = {
        let _ = TestSession.get("/login", app, browser);
        TestSession.postFormWithCsrf(
            "/login",
            ("email", email) :: ("password", password) :: Nil,
            app,
            browser
        )
    }

    pub def postJson(
        path: String,
        bodyStr: String,
        app: App[ef],
        browser: TestSession[r]
    ): Response \ ef + r = {
        let req = Request.make(Method.Post, path)
            |> Request.withHeader("Content-Type", "application/json")
            |> Request.withBody(bodyStr);
        TestSession.send(req, app, browser)
    }

    pub def postGraphQl(
        gqlQuery: String,
        app: App[ef],
        browser: TestSession[r]
    ): Response \ ef + r = {
        let escaped = gqlQuery |> String.replace({src = "\""}, {dst = "\\\""});
        postJson("/graphql", "{\"query\":\"${escaped}\"}", app, browser)
    }

    pub def getBearer(
        path: String,
        token: String,
        app: App[ef],
        browser: TestSession[r]
    ): Response \ ef + r = {
        let req = Request.make(Method.Get, path)
            |> Request.withHeader("Authorization", "Bearer ${token}");
        TestSession.send(req, app, browser)
    }

    pub def postBearer(
        path: String,
        token: String,
        bodyStr: String,
        app: App[ef],
        browser: TestSession[r]
    ): Response \ ef + r = {
        let req = Request.make(Method.Post, path)
            |> Request.withHeader("Authorization", "Bearer ${token}")
            |> Request.withHeader("Content-Type", "application/json")
            |> Request.withBody(bodyStr);
        TestSession.send(req, app, browser)
    }

    pub def placeQuickCardOrder(
        productId: String,
        qty: String,
        payToken: String,
        shipMethod: String,
        regionStr: String,
        app: App[ef],
        browser: TestSession[r]
    ): Response \ ef + r = {
        let _ = TestSession.get("/", app, browser);
        let _ = TestSession.postFormWithCsrf("/cart/items",
            ("product_id", productId) :: ("quantity", qty) :: Nil, app, browser);
        let _ = TestSession.get("/checkout", app, browser);
        TestSession.postFormWithCsrf("/checkout",
            ("customer_email", "ada@example.com") ::
            ("shipping_name", "Ada Lovelace") ::
            ("address", "12 Engine Way") ::
            ("city", "Portland") ::
            ("region", regionStr) ::
            ("postal_code", "97209") ::
            ("country", "United States") ::
            ("shipping_method", shipMethod) ::
            ("payment_method", "card") ::
            ("payment_token", payToken) ::
            Nil, app, browser)
    }

    pub def extractHrefWithPrefix(prefix: String, html: String): Option[String] = {
        let marker = "href=\"${prefix}";
        match String.indexOf({substr = marker}, html) {
            case None => None
            case Some(idx) =>
                let rest = String.drop(idx + 6, html);
                match String.indexOf({substr = "\""}, rest) {
                    case None    => None
                    case Some(e) => Some(String.slice({start = 0}, {end = e}, rest))
                }
        }
    }

    pub def extractOrderIdFromLocation(res: Response): Option[Int64] =
        match Response.header("Location", res) {
            case Some(loc) if String.startsWith({prefix = "/orders/"}, loc) =>
                Int64.fromString(String.drop(8, loc))
            case _ => None
        }

    pub def extractOrderNumberFromHtml(html: String): Option[String] =
        match String.indexOf({substr = "WE-"}, html) {
            case None => None
            case Some(idx) =>
                let rest = String.drop(idx, html);
                let len = String.length(rest);
                def stopIdx(i: Int32): Int32 =
                    if (i >= len) i
                    else {
                        let c = String.charAt(i, rest);
                        if ((c >= 'A' and c <= 'Z') or (c >= '0' and c <= '9') or c == '-') stopIdx(i + 1)
                        else i
                    };
                Some(String.slice({start = 0}, {end = stopIdx(0)}, rest))
        }

    pub def extractTotpSecret(html: String): Option[String] = {
        let marker = "secret=";
        match String.indexOf({substr = marker}, html) {
            case None => None
            case Some(idx) =>
                let rest = String.drop(idx + String.length(marker), html);
                match String.indexOf({substr = "&"}, rest) {
                    case None    => None
                    case Some(e) => Some(String.slice({start = 0}, {end = e}, rest))
                }
        }
    }

}
