pub mod Support.E2EHarness {
    use Support.DbHarness
    use weft::Weft.App
    use weft::Weft.BehaviorRunner
    use weft::Weft.BehaviorRunner.{Backend, DualRunner, RunContext}
    use weft::Weft.Response
    use weft::Weft.TestSession

    import java.lang.System

    ///
    /// End-to-End test runner backed by real PostgreSQL template-cloned databases
    /// (`Weft.DbTest.withTemplatePostgres`), with pure in-memory mocks strictly at
    /// external I/O edges (`PaymentGateway`, `Storage`, `StaticStore`, `Mailer`).
    ///
    pub type alias E2EBackend = Backend

    pub type alias E2EContext = RunContext

    def standardRunner(): DualRunner =
        BehaviorRunner.makeReal(runReal)

    def freshRunner(): DualRunner =
        BehaviorRunner.makeReal(runFreshReal)

    ///
    /// Primary E2E Behavior entrypoint: runs `scenario` against an isolated cloned PostgreSQL
    /// database and publishes the verified behavior + live HTTP trace to `build/behaviors/*.json`
    /// for the PM / QA / Engineering portal (`/_behaviors`).
    ///
    pub def behavior(
        area: String,
        persona: String,
        title: String,
        scenario: (E2EContext, App[IO]) -> Unit \ {IO, Assert}
    ): Unit \ {IO, Assert} =
        standardRunner() |> BehaviorRunner.record(area, persona, title, scenario)

    ///
    /// E2E Behavior entrypoint for First-Run Setup Wizard tests on an uninitialized PostgreSQL store.
    ///
    pub def behaviorFreshStore(
        area: String,
        persona: String,
        title: String,
        scenario: (E2EContext, App[IO]) -> Unit \ {IO, Assert}
    ): Unit \ {IO, Assert} =
        freshRunner() |> BehaviorRunner.record(area, persona, title, scenario)

    ///
    /// Executes `scenario` against an isolated cloned PostgreSQL database without writing a behavior file.
    ///
    pub def execute(
        scenario: (E2EContext, App[IO]) -> Unit \ {IO, Assert}
    ): Unit \ {IO, Assert} =
        standardRunner() |> BehaviorRunner.execute(scenario)

    ///
    /// Executes a First-Run Setup Wizard scenario against a fresh unseeded PostgreSQL database.
    ///
    pub def executeFreshStore(
        scenario: (E2EContext, App[IO]) -> Unit \ {IO, Assert}
    ): Unit \ {IO, Assert} =
        freshRunner() |> BehaviorRunner.execute(scenario)

    ///
    /// Runs an E2E scenario against an isolated seeded PostgreSQL database and real `runWithDb` handlers.
    ///
    pub def runReal(
        scenario: (E2EContext, App[IO]) -> Unit \ IO + Assert
    ): Unit \ {IO, Assert} =
        DbHarness.withTestEnv((_db, app) -> {
            let ctx: E2EContext = { backend = Backend.Real, nowMs = System.currentTimeMillis() };
            scenario(ctx, app)
        })

    ///
    /// Runs a First-Run Setup Wizard E2E scenario on a fresh, unseeded PostgreSQL database (`Schema.initSchemaOnly`).
    ///
    pub def runFreshReal(
        scenario: (E2EContext, App[IO]) -> Unit \ IO + Assert
    ): Unit \ {IO, Assert} =
        DbHarness.withFreshTestEnv((_db, app) -> {
            let ctx: E2EContext = { backend = Backend.Real, nowMs = System.currentTimeMillis() };
            scenario(ctx, app)
        })

    // =========================================================================
    // Polymorphic E2E HTTP Helpers (delegating to Weft.TestSession)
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
