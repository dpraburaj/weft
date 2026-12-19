pub mod Support.E2EHarness {
    use Shared.Schema
    use Support.DbHarness
    use Support.Fixtures
    use Support.PureHarness
    use weft::Weft.App
    use weft::Weft.Behavior
    use weft::Weft.BehaviorRunner
    use weft::Weft.BehaviorRunner.{Backend, DualRunner, RunContext}
    use weft::Weft.Db.Sqlite
    use weft::Weft.DbError
    use weft::Weft.Health
    use weft::Weft.Response
    use weft::Weft.TestSession

    import java.lang.System

    ///
    /// Execution backend & context aliases for Dual-mode End-to-End tests:
    /// - `Backend.Pure`: 100% pure, zero-IO, zero-SQLite in-memory handlers (`ShopApp.ShopEffects`)
    /// - `Backend.Real`: Real SQLite WAL database + real `runWithDb` handlers + real `IO` clock/storage
    ///
    /// Controlled via `E2E_MODE` environment variable (`pure` | `real` | `both`, default: `both`).
    ///
    pub type alias E2EBackend = Backend

    pub type alias E2EContext = RunContext

    pub def configuredMode(): String \ IO = Behavior.configuredMode()

    pub def shouldRunPure(): Bool \ IO = Behavior.shouldRunPure()

    pub def shouldRunReal(): Bool \ IO = Behavior.shouldRunReal()

    def standardRunner(): DualRunner =
        BehaviorRunner.make(
            sc -> BehaviorRunner.bridgePureApp(
                serve -> PureHarness.runPureShopWithOrdersIO(Nil, Nil, serve),
                1735689600000i64,
                sc
            ),
            runReal
        )

    def freshRunner(): DualRunner =
        BehaviorRunner.make(
            sc -> BehaviorRunner.bridgePureApp(
                serve -> PureHarness.runPureFreshStoreIO(serve),
                1735689600000i64,
                sc
            ),
            runFreshReal
        )

    ///
    /// Primary E2E Behavior entrypoint: runs `scenario` against `E2E_MODE` (`pure` | `real` | `both`)
    /// and automatically publishes the verified behavior + live HTTP trace (including failure snapshots)
    /// to `build/behaviors/*.json` for the PM / QA / Engineering portal (`/_behaviors`).
    ///
    pub def behavior(
        area: String,
        persona: String,
        title: String,
        scenario: (E2EContext, App[IO]) -> Unit \ {IO, Assert}
    ): Unit \ {IO, Assert} =
        standardRunner() |> BehaviorRunner.record(area, persona, title, scenario)

    ///
    /// E2E Behavior entrypoint for First-Run Setup Wizard tests on an uninitialized store.
    ///
    pub def behaviorFreshStore(
        area: String,
        persona: String,
        title: String,
        scenario: (E2EContext, App[IO]) -> Unit \ {IO, Assert}
    ): Unit \ {IO, Assert} =
        freshRunner() |> BehaviorRunner.record(area, persona, title, scenario)

    ///
    /// Single E2E entrypoint: runs `scenario` against the backend(s) configured by `E2E_MODE`
    /// (`pure` = 100% in-memory pure domain handlers, `real` = real SQLite WAL + DB handlers, `both` = default).
    ///
    pub def execute(
        scenario: (E2EContext, App[IO]) -> Unit \ {IO, Assert}
    ): Unit \ {IO, Assert} =
        standardRunner() |> BehaviorRunner.execute(scenario)

    ///
    /// Single E2E entrypoint for First-Run Setup Wizard tests on an uninitialized store.
    ///
    pub def executeFreshStore(
        scenario: (E2EContext, App[IO]) -> Unit \ {IO, Assert}
    ): Unit \ {IO, Assert} =
        freshRunner() |> BehaviorRunner.execute(scenario)

    ///
    /// Runs an E2E scenario 100% purely (zero IO, zero SQLite, deterministic clock `1735689600000ms`).
    ///
    pub def runPure(
        scenario: (E2EContext, App[ShopApp.ShopEffects]) -> Unit \ ShopApp.ShopEffects + Assert
    ): Unit \ Assert = {
        let ctx: E2EContext = { backend = Backend.Pure, nowMs = 1735689600000i64 };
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
            let ctx: E2EContext = { backend = Backend.Real, nowMs = System.currentTimeMillis() };
            scenario(ctx, app)
        })

    ///
    /// Runs a First-Run Setup Wizard E2E scenario on a completely uninitialized store (pure, zero IO).
    ///
    pub def runFreshPure(
        scenario: (E2EContext, App[ShopApp.ShopEffects]) -> Unit \ ShopApp.ShopEffects + Assert
    ): Unit \ Assert = {
        let ctx: E2EContext = { backend = Backend.Pure, nowMs = 1735689600000i64 };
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
                    let ctx: E2EContext = { backend = Backend.Real, nowMs = System.currentTimeMillis() };
                    scenario(ctx, wired)
            }
        }) {
            case Ok(())   => ()
            case Err(msg) => Assert.fail("Failed to open fresh SQLite DB: ${msg}")
        }

    // =========================================================================
    // Backend-Agnostic Polymorphic E2E HTTP Helpers (delegating to Weft.TestSession)
    // =========================================================================

    pub def login(
        email: String,
        password: String,
        app: App[ef],
        browser: TestSession[r]
    ): Response \ ef + {Read[r], Write[r]} =
        TestSession.submitLoginForm("/login", ("email", email) :: ("password", password) :: Nil, app, browser)

    pub def postJson(
        path: String,
        bodyStr: String,
        app: App[ef],
        browser: TestSession[r]
    ): Response \ ef + {Read[r], Write[r]} =
        TestSession.postJsonString(path, bodyStr, app, browser)

    pub def postGraphQl(
        gqlQuery: String,
        app: App[ef],
        browser: TestSession[r]
    ): Response \ ef + {Read[r], Write[r]} =
        TestSession.postGraphQl(gqlQuery, app, browser)

    pub def getBearer(
        path: String,
        token: String,
        app: App[ef],
        browser: TestSession[r]
    ): Response \ ef + {Read[r], Write[r]} =
        TestSession.getBearer(path, token, app, browser)

    pub def postBearer(
        path: String,
        token: String,
        bodyStr: String,
        app: App[ef],
        browser: TestSession[r]
    ): Response \ ef + {Read[r], Write[r]} =
        TestSession.postBearerJson(path, token, bodyStr, app, browser)

    pub def placeQuickCardOrder(
        productId: String,
        qty: String,
        payToken: String,
        shipMethod: String,
        regionStr: String,
        app: App[ef],
        browser: TestSession[r]
    ): Response \ ef + {Read[r], Write[r]} = {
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

    pub def extractHrefWithPrefix(prefix: String, html: String): Option[String] =
        TestSession.extractHref(prefix, Response.html(html))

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
