mod TestSpec {
    use Assert.{assertEq, assertFalse, assertTrue}
    use Weft.App
    use Weft.Codec
    use Weft.ContractRouter
    use Weft.Email
    use Weft.Endpoint
    use Weft.HttpError
    use Weft.JobSpec
    use Weft.JobStore
    use Weft.Json
    use Weft.Mailer
    use Weft.Middleware
    use Weft.Req
    use Weft.Response
    use Weft.Router
    use Weft.Spec
    use Weft.Spec.TransitionOutcome
    use Weft.SpecUi
    use Weft.Status
    use Weft.TestAssert
    use Weft.TestSession
    use Weft.ValidationError

    import java.io.File
    import java.lang.System
    import java.nio.charset.StandardCharsets
    import java.nio.file.Files

    enum CreateTask {
        case CreateTask({ title = String, priority = String })
    }

    enum TaskView {
        case TaskView({ id = Int64, title = String, priority = String })
    }

    def createTaskCodec(): Codec[CreateTask] =
        Codec.obj("CreateTask", t -> p -> CreateTask.CreateTask({ title = t, priority = p }))
            |> Codec.reqField("title",    x -> { let CreateTask.CreateTask(r) = x; r#title },    Codec.nonEmptyString() |> Codec.maxLength(80))
            |> Codec.reqField("priority", x -> { let CreateTask.CreateTask(r) = x; r#priority }, Codec.oneOf("low" :: "normal" :: "high" :: Nil))
            |> Codec.finish

    def taskViewCodec(): Codec[TaskView] =
        Codec.obj("TaskView", id -> t -> p -> TaskView.TaskView({ id = id, title = t, priority = p }))
            |> Codec.reqField("id",       x -> { let TaskView.TaskView(r) = x; r#id },       Codec.int64() |> Codec.positiveInt64)
            |> Codec.reqField("title",    x -> { let TaskView.TaskView(r) = x; r#title },    Codec.nonEmptyString())
            |> Codec.reqField("priority", x -> { let TaskView.TaskView(r) = x; r#priority }, Codec.nonEmptyString())
            |> Codec.finish

    def createTaskEp(): Endpoint[CreateTask, TaskView] =
        Endpoint.post("/api/tasks")
            |> Endpoint.summary("Create a support task")
            |> Endpoint.tag("Tasks")
            |> Endpoint.jsonBody(createTaskCodec())
            |> Endpoint.jsonResponse(Status.created(), taskViewCodec())
            |> Endpoint.invariant("Task title must be non-empty")

    def healthEp(): Endpoint[Unit, String] =
        Endpoint.get("/health")
            |> Endpoint.summary("Health check")
            |> Endpoint.tag("Ops")
            |> Endpoint.textResponse(Status.ok())

    def buildRouter(): ContractRouter[JobStore + Mailer + Req + HttpError + ValidationError] =
        ContractRouter.empty()
            |> ContractRouter.implement(healthEp(), _ -> "ok")
            |> ContractRouter.implement(createTaskEp(), inp -> {
                let CreateTask.CreateTask(r) = inp;
                let _ = JobStore.insertJob(JobSpec.make("task.triage", Json.str(r#title)), 1000i64);
                let _ = Mailer.rawSend(
                    Email.make("noreply@example.com", "ops@example.com", "New task: ${r#title}")
                        |> Email.withText("Priority: ${r#priority}")
                );
                TaskView.TaskView({ id = 1i64, title = r#title, priority = r#priority })
            })

    @Test
    def testTestSessionRecordingExchangesMermaidAndSvg(): Unit \ Assert = {
        let app: App[{}] = Router.empty()
            |> Router.get("/hello", _ -> Response.ok("world"))
            |> Router.post("/echo", _ -> Response.created("echo:${Req.body()}"))
            |> Router.toApp
            |> Middleware.errorJson;

        region rc {
            let sess = TestSession.make(rc) |> TestSession.withRecording(true);
            let r1 = TestSession.get("/hello", app, sess);
            TestAssert.ok(r1);
            let r2 = TestSession.postJson("/echo", Json.obj(("ok", Json.bool(true)) :: Nil), app, sess);
            TestAssert.created(r2);

            let recorded = TestSession.drainExchanges(sess);
            assertEq(expected = 2, List.length(recorded));

            let mermaid = TestSession.exchangesToMermaid(recorded);
            assertTrue(String.contains({substr = "sequenceDiagram"}, mermaid));
            assertTrue(String.contains({substr = "GET /hello"}, mermaid));
            assertTrue(String.contains({substr = "POST /echo"}, mermaid));
            assertTrue(String.contains({substr = "HTTP 201"}, mermaid));

            let svg = TestSession.exchangesToSvg(recorded);
            assertTrue(String.contains({substr = "<svg"}, svg));
            assertTrue(String.contains({substr = "seq-svg"}, svg));
            assertTrue(String.contains({substr = "GET /hello"}, svg));
            assertTrue(String.contains({substr = "201"}, svg));

            // After turning recording off, no new exchanges are recorded
            let _ = TestSession.withRecording(false, sess);
            let _ = TestSession.get("/hello", app, sess);
            assertEq(expected = 0, List.length(TestSession.exchanges(sess)))
        }
    }

    @Test
    def testE2eJourneyAssertsRealPureHandlerOutcomesAndCoverage(): Unit \ Assert = {
        let cr = buildRouter();
        let app: App[JobStore + Mailer] = ContractRouter.toApp(cr)
            |> Middleware.validationErrorJson
            |> Middleware.errorJson;

        let ((j1, j2), sentEmails) = Mailer.runRecording(() -> {
            let j1Out = JobStore.runPure(() -> {
                Spec.journeyUnder("Tasks", "Task intake triggers triage & alert", "Customer submits a high-priority task", () -> {
                    Spec.describe("Verifies real HTTP validation, JobStore persistence, and Mailer delivery.");
                    Spec.tag("smoke");
                    Spec.tag("tasks");

                    region rc {
                        let sess = TestSession.make(rc);
                        let res = Spec.whenStep("Customer POSTs a valid task", sess, () -> {
                            let body = Json.obj(("title", Json.str("Checkout broken")) :: ("priority", Json.str("high")) :: Nil);
                            let r = TestSession.postJson("/api/tasks", body, app, sess);
                            TestAssert.created(r);
                            TestAssert.bodyContains("Checkout broken", r);
                            r
                        });

                        Spec.thenStep("Response matches TaskView contract", sess, () -> {
                            TestAssert.status(201, res);
                            TestAssert.bodyContains("\"priority\":\"high\"", res)
                        });

                        Spec.check("Triage job was enqueued in JobStore", () -> {
                            let jobs = JobStore.listJobs(None, None);
                            assertEq(expected = 1, List.length(jobs))
                        })
                    }
                })
            });

            let j2Out = JobStore.runPure(() -> {
                Spec.journey("Operations", "Health endpoint responds 200 OK", () -> {
                    region rc {
                        let sess = TestSession.make(rc);
                        Spec.step("GET /health returns ok", sess, () -> {
                            let r = TestSession.get("/health", app, sess);
                            TestAssert.ok(r);
                            TestAssert.bodyContains("ok", r)
                        })
                    }
                })
            });

            (j1Out, j2Out)
        });

        // Assert on real observable outcome from Mailer.runRecording (no effect spy!)
        assertEq(expected = 1, List.length(sentEmails));
        match sentEmails {
            case e :: _ =>
                assertEq(expected = "ops@example.com" :: Nil, Email.to(e));
                assertTrue(String.contains({substr = "Checkout broken"}, Email.subject(e)))
            case Nil => Assert.fail("Expected 1 email to be recorded")
        };

        let rep = Spec.report("Support Desk API", "1.0.0", j1 :: j2 :: Nil)
            |> Spec.withReportDescription("Real E2E journeys verifying API contracts and pure effect outcomes.")
            |> Spec.withContractRouterCoverage(cr);

        assertTrue(Spec.isPassing(rep));
        assertEq(expected = 2, Spec.reportTotalJourneys(rep));
        assertEq(expected = 2, Spec.reportPassedJourneys(rep));
        assertEq(expected = 4, Spec.reportTotalSteps(rep));
        assertEq(expected = 100, Spec.coveragePercent(rep));
        Spec.assertAll(rep);
        Spec.assertFullCoverage(rep);

        let md = Spec.toMarkdown(rep);
        assertTrue(String.contains({substr = "# Support Desk API (v1.0.0)"}, md));
        assertTrue(String.contains({substr = "Customer submits a high-priority task"}, md));
        assertTrue(String.contains({substr = "Triage job was enqueued in JobStore"}, md));
        assertTrue(String.contains({substr = "POST /api/tasks"}, md));

        let js = Json.encode(Spec.toJson(rep));
        assertTrue(String.contains({substr = "\"coveragePercent\":100"}, js));
        assertTrue(String.contains({substr = "\"passed\":true"}, js))
    }

    @Test
    def testCaptureJourneyRecordsAssertFailuresWithoutAbortingReport(): Unit \ Assert = {
        let app: App[{}] = Router.empty()
            |> Router.get("/ping", _ -> Response.ok("pong"))
            |> Router.toApp
            |> Middleware.errorJson;

        let failingJourney = Spec.captureJourney("Diagnostics", "Detects status mismatch", () -> {
            region rc {
                let sess = TestSession.make(rc);
                Spec.step("GET /ping expects 500", sess, () -> {
                    let r = TestSession.get("/ping", app, sess);
                    TestAssert.status(500, r)
                })
            }
        });

        assertFalse(Spec.journeyPassed(failingJourney));
        let rep = Spec.report("Diag", "1.0.0", failingJourney :: Nil);
        assertFalse(Spec.isPassing(rep));
        assertEq(expected = 0, Spec.reportPassedJourneys(rep));
        assertEq(expected = 1, Spec.reportTotalJourneys(rep));

        let md = Spec.toMarkdown(rep);
        assertTrue(String.contains({substr = "Expected HTTP 500, got 200"}, md))
    }

    enum WalletAction {
        case Deposit(Int32)
        case Withdraw(Int32)
        case CheckBalance
    }

    instance ToString[WalletAction] {
        pub def toString(a: WalletAction): String = match a {
            case WalletAction.Deposit(n)  => "Deposit(${n})"
            case WalletAction.Withdraw(n) => "Withdraw(${n})"
            case WalletAction.CheckBalance => "CheckBalance"
        }
    }

    eff WalletStore {
        def getState(): (Int32, Int32)
        def deposit(amt: Int32): (Int32, Int32)
        def withdraw(amt: Int32): Option[(Int32, Int32)]
    }

    def runWalletStore(initialBalance: Int32, f: Unit -> a \ ef): a \ (ef - WalletStore) = region rc {
        let balRef = Ref.fresh(rc, initialBalance);
        let txRef = Ref.fresh(rc, 0);
        run {
            f()
        } with handler WalletStore {
            def getState(k) = k((Ref.get(balRef), Ref.get(txRef)))
            def deposit(amt, k) = {
                Ref.transform(b -> b + amt, balRef);
                Ref.transform(n -> n + 1, txRef);
                k((Ref.get(balRef), Ref.get(txRef)))
            }
            def withdraw(amt, k) = {
                let cur = Ref.get(balRef);
                if (amt > cur) k(None)
                else {
                    Ref.put(cur - amt, balRef);
                    Ref.transform(n -> n + 1, txRef);
                    k(Some((Ref.get(balRef), Ref.get(txRef))))
                }
            }
        }
    }

    def buildWalletRouter(): ContractRouter[{WalletStore, Req, HttpError, ValidationError}] = {
        let amountCodec = Codec.obj("AmountInput", amt -> amt)
            |> Codec.reqField("amount", x -> x, Codec.int32() |> Codec.minInt(1) |> Codec.maxInt(500))
            |> Codec.finish;
        let balCodec = Codec.obj("BalanceView", bal -> txCount -> (bal, txCount))
            |> Codec.reqField("balance", p -> fst(p), Codec.int32() |> Codec.minInt(0))
            |> Codec.reqField("txCount", p -> snd(p), Codec.int32() |> Codec.minInt(0))
            |> Codec.finish;

        let getBalEp = Endpoint.get("/wallet")
            |> Endpoint.summary("Inspect wallet balance")
            |> Endpoint.jsonResponse(Status.ok(), balCodec);
        let depositEp = Endpoint.post("/wallet/deposit")
            |> Endpoint.summary("Deposit funds")
            |> Endpoint.jsonBody(amountCodec)
            |> Endpoint.jsonResponse(Status.ok(), balCodec);
        let withdrawEp = Endpoint.post("/wallet/withdraw")
            |> Endpoint.summary("Withdraw available funds")
            |> Endpoint.jsonBody(amountCodec)
            |> Endpoint.jsonResponse(Status.ok(), balCodec)
            |> Endpoint.errorResponse(Status.conflict(), "Insufficient funds");

        ContractRouter.empty()
            |> ContractRouter.implement(getBalEp, _ -> WalletStore.getState())
            |> ContractRouter.implement(depositEp, amt -> WalletStore.deposit(amt))
            |> ContractRouter.implement(withdrawEp, amt -> match WalletStore.withdraw(amt) {
                case Some(st) => st
                case None     => HttpError.conflict("Insufficient balance")
            })
    }

    @Test
    def testExecutableInvariantsFuzzJourneyAndStateMachineSpecs(): Unit \ Assert = {
        let cr = buildWalletRouter();
        let app: App[WalletStore] = ContractRouter.toApp(cr)
            |> Middleware.validationErrorJson
            |> Middleware.errorJson;
        let crMeta = ContractRouter.endpoints(cr);

        // 1. Narrative journey with live executable invariants checked after EVERY step
        let jNarrative = runWalletStore(100, () -> {
            let invs =
                Spec.invariant("Wallet balance is never negative", () -> {
                    let (b, _) = WalletStore.getState();
                    assertTrue(b >= 0)
                }) ::
                Spec.invariant("Transaction counter is monotonic non-negative", () -> {
                    let (_, tx) = WalletStore.getState();
                    assertTrue(tx >= 0)
                }) ::
                Nil;

            Spec.journey("Wallet Ledger", "Deposits and overdraft-protected withdrawals preserve invariants", () ->
                Spec.withInvariants(invs, () -> region rc {
                    let sess = TestSession.make(rc);
                    Spec.whenStep("Deposit 50 credits", sess, () -> {
                        let r = TestSession.postJson("/wallet/deposit", Json.obj(("amount", Json.int(50)) :: Nil), app, sess);
                        TestAssert.ok(r);
                        TestAssert.jsonField("balance", Json.int(150), r)
                    });
                    Spec.whenStep("Attempt overdraft of 300 credits -> 409 Conflict", sess, () -> {
                        let r = TestSession.postJson("/wallet/withdraw", Json.obj(("amount", Json.int(300)) :: Nil), app, sess);
                        TestAssert.conflict(r)
                    });
                    Spec.whenStep("Withdraw 90 credits -> balance 60", sess, () -> {
                        let r = TestSession.postJson("/wallet/withdraw", Json.obj(("amount", Json.int(90)) :: Nil), app, sess);
                        TestAssert.ok(r);
                        TestAssert.jsonField("balance", Json.int(60), r)
                    })
                })
            )
        });

        // 2. Boundary & generative contract fuzzing journey
        let jFuzz = runWalletStore(500, () -> {
            let fuzzCfg = ContractRouter.defaultFuzzConfig() |> ContractRouter.withFuzzSamples(12);
            Spec.fuzzContracts(fuzzCfg, app, cr)
        });

        // 3. Deterministic stateful model-based property spec (12 runs x 10 random transitions = 120 actions!)
        let jStateMachine = Spec.stateMachine(
            "Wallet Ledger",
            "Random deposit/withdraw/query sequences match pure ledger model",
            42i64,
            12,
            10,
            (_runIdx, runSeed) -> runWalletStore(100, () -> region rc {
                let sess = TestSession.make(rc);
                let invs =
                    Spec.invariant("Wallet balance is never negative", () -> {
                        let (b, _) = WalletStore.getState();
                        assertTrue(b >= 0)
                    }) ::
                    Nil;
                Spec.withInvariants(invs, () ->
                    Spec.runModelSteps(
                        runSeed,
                        10,
                        (100, 0),
                        (stepSeed, _model) -> {
                            let kind = Codec.randIndex(stepSeed, 5);
                            let amt = 1 + Codec.randIndex(Codec.mixSeed(stepSeed, 9i64), 180);
                            if (kind == 0 or kind == 1) WalletAction.Deposit(amt)
                            else if (kind == 2 or kind == 3) WalletAction.Withdraw(amt)
                            else WalletAction.CheckBalance
                        },
                        (act, model) -> {
                            let (expBal, expTx) = model;
                            match act {
                                case WalletAction.Deposit(amt) =>
                                    let nextBal = expBal + amt;
                                    let nextTx = expTx + 1;
                                    let r = TestSession.postJson("/wallet/deposit", Json.obj(("amount", Json.int(amt)) :: Nil), app, sess);
                                    TestAssert.ok(r);
                                    TestAssert.jsonField("balance", Json.int(nextBal), r);
                                    let (actualBal, _) = WalletStore.getState();
                                    assertEq(expected = nextBal, actualBal);
                                    (nextBal, nextTx)
                                case WalletAction.Withdraw(amt) =>
                                    let r = TestSession.postJson("/wallet/withdraw", Json.obj(("amount", Json.int(amt)) :: Nil), app, sess);
                                    let (actualBal, _) = WalletStore.getState();
                                    if (amt > expBal) {
                                        TestAssert.conflict(r);
                                        assertEq(expected = expBal, actualBal);
                                        (expBal, expTx)
                                    } else {
                                        let nextBal = expBal - amt;
                                        let nextTx = expTx + 1;
                                        TestAssert.ok(r);
                                        TestAssert.jsonField("balance", Json.int(nextBal), r);
                                        assertEq(expected = nextBal, actualBal);
                                        (nextBal, nextTx)
                                    }
                                case WalletAction.CheckBalance =>
                                    let r = TestSession.get("/wallet", app, sess);
                                    TestAssert.ok(r);
                                    TestAssert.jsonField("balance", Json.int(expBal), r);
                                    TestAssert.jsonField("txCount", Json.int(expTx), r);
                                    (expBal, expTx)
                            }
                        }
                    )
                )
            })
        );

        let rep = Spec.report("Wallet Sweet-Spot Spec", "1.0.0", jNarrative :: jFuzz :: jStateMachine :: Nil)
            |> Spec.withRouteCoverage(crMeta);

        Spec.assertAll(rep);
        Spec.assertFullCoverage(rep);
        assertEq(expected = 3, Spec.reportTotalJourneys(rep));
        assertEq(expected = 2, List.length(Spec.reportInvariants(rep)));
        assertTrue(Spec.reportTotalInvariantChecks(rep) >= 6);

        let html = Weft.HtmlDoc.toHtmlString(
            SpecUi.make("Wallet Sweet-Spot Spec", "1.0.0")
                |> SpecUi.withEndpoints(crMeta)
                |> SpecUi.withReport(rep)
                |> SpecUi.renderHtml
        );
        assertTrue(String.contains({substr = "Invariant Checks"}, html));
        assertTrue(String.contains({substr = "VERIFIED"}, html));
        assertTrue(String.contains({substr = "Wallet balance is never negative"}, html));

        // 4. Verify a violated executable invariant is caught and attributed to the offending step!
        let brokenInvJourney = region rc {
            let brokenBal = Ref.fresh(rc, 10);
            let dummyApp: App[{}] = _ -> Response.ok("ok");
            let sess = TestSession.make(rc);
            Spec.captureJourney("Broken Ledger", "Detects negative balance invariant breach", () ->
                Spec.withInvariants(
                    Spec.invariant("Balance >= 0", () -> assertTrue(Ref.get(brokenBal) >= 0)) :: Nil,
                    () -> {
                        Spec.whenStep("Corrupt step drops balance below zero", sess, () -> {
                            Ref.put(-5, brokenBal);
                            let _ = TestSession.get("/ok", dummyApp, sess);
                            ()
                        })
                    }
                )
            )
        };
        assertFalse(Spec.journeyPassed(brokenInvJourney));
        let brokenMd = Spec.toMarkdown(Spec.report("Broken", "1.0.0", brokenInvJourney :: Nil));
        assertTrue(String.contains({substr = "VIOLATED"}, brokenMd));
        assertTrue(String.contains({substr = "Balance >= 0"}, brokenMd))
    }

    def calcShippingCents(subtotalCents: Int32, promo: String): Int32 =
        if (subtotalCents <= 0) 0
        else if (promo == "FREESHIP" or subtotalCents >= 5000) 0
        else 800

    def stepOrderLifecycle(state: String, cmd: String): TransitionOutcome[String] =
        match (state, cmd) {
            case ("Pending", "Pay")     => TransitionOutcome.Transitioned("Paid")
            case ("Pending", "Cancel")  => TransitionOutcome.Transitioned("Cancelled")
            case ("Paid",    "Ship")    => TransitionOutcome.Transitioned("Shipped")
            case ("Paid",    "Cancel")  => TransitionOutcome.Rejected("paid order requires refund")
            case ("Shipped", "Cancel")  => TransitionOutcome.Rejected("already shipped")
            case ("Cancelled", "Ship")  => TransitionOutcome.Rejected("order is cancelled")
            case _                      => TransitionOutcome.Rejected("illegal transition")
        }

    def buildFactClause(): Weft.Spec.JourneyReport =
        Spec.captureClauseUnder(
            "Pricing & Inventory",
            "Checkout deducts stock and records exact total",
            "Two $22 bags with $8 flat shipping settle at $52",
            () -> {
                let stockBefore = 15;
                let qty = 2;
                let subtotal = qty * 2200;
                let total = subtotal + calcShippingCents(subtotal, "");
                let stockAfter = stockBefore - qty;
                Spec.expectDelta("Roast inventory bags", stockBefore, stockAfter, -2);
                Spec.expectEq("Settled order total (cents)", 5200, total)
            }
        )

    def buildShippingTable(): Weft.Spec.JourneyReport =
        Spec.tableUnder(
            "Pricing & Inventory",
            "Flat $8 shipping waived for empty carts, orders >= $50, or FREESHIP promo",
            "Shipping Fee Policy Matrix",
            "Subtotal (cents)" :: "Promo Code" :: Nil,
            "Shipping (cents)",
            Spec.row2(0,    "",         0) ::
            Spec.row2(2200, "",         800) ::
            Spec.row2(2200, "FREESHIP", 0) ::
            Spec.row2(5000, "",         0) ::
            Nil,
            match (sub, promo) -> calcShippingCents(sub, promo)
        )

    def buildOrderLifecycle(): Weft.Spec.JourneyReport =
        Spec.transitionsUnder(
            "Order Fulfillment",
            "Orders progress Pending -> Paid -> Shipped and reject illegal cancellations",
            "Order Fulfillment State Machine",
            Spec.allowed("Pending",   "Pay",    "Paid") ::
            Spec.allowed("Pending",   "Cancel", "Cancelled") ::
            Spec.allowed("Paid",      "Ship",   "Shipped") ::
            Spec.forbidden("Paid",    "Cancel", "refund") ::
            Spec.forbidden("Shipped", "Cancel", "already shipped") ::
            Spec.forbidden("Cancelled", "Ship", "cancelled") ::
            Nil,
            (st, cmd) -> stepOrderLifecycle(st, cmd)
        )

    @Test
    def testTruthfulFactsAndAntiLyingProseGuard(): Unit \ Assert = {
        let factClause = buildFactClause();
        assertTrue(Spec.journeyPassed(factClause));
        assertEq(expected = 2, Spec.journeyVerifiedCount(factClause));
        assertEq(expected = 2, List.length(Spec.journeyFacts(factClause)));

        // Anti-Lying-Prose Guard: a clause with zero `Spec.expect*` facts AUTOMATICALLY FAILS!
        let hollowClause = Spec.captureClause(
            "Pricing & Inventory",
            "User adds two products (unverified lying prose)",
            () -> ()
        );
        assertFalse(Spec.journeyPassed(hollowClause));
        let hollowMd = Spec.toMarkdown(Spec.report("Hollow", "1.0.0", hollowClause :: Nil));
        assertTrue(String.contains({substr = "FAIL"}, hollowMd))
    }

    @Test
    def testDeclarativeDecisionTables(): Unit \ Assert = {
        let shippingTable = buildShippingTable();
        assertTrue(Spec.journeyPassed(shippingTable));
        assertEq(expected = 4, Spec.journeyVerifiedCount(shippingTable));

        let badTable = Spec.table(
            "Pricing & Inventory",
            "Broken Shipping Table",
            "Subtotal" :: "Promo" :: Nil,
            "Shipping",
            Spec.row2(2200, "", 999) :: Nil,
            match (sub, promo) -> calcShippingCents(sub, promo)
        );
        assertFalse(Spec.journeyPassed(badTable))
    }

    @Test
    def testStateLifecyclesHtmlRenderingAndWriteMarkdown(): Unit \ {Assert, IO} = {
        let rep = Spec.report(
            "Domain Specification Suite",
            "1.0.0",
            buildFactClause() :: buildShippingTable() :: buildOrderLifecycle() :: Nil
        );
        Spec.assertAll(rep);
        assertEq(expected = 12, Spec.reportTotalChecks(rep));

        let html = Weft.HtmlDoc.toHtmlString(
            SpecUi.make("Domain Specification Suite", "1.0.0")
                |> SpecUi.withReport(rep)
                |> SpecUi.renderHtml
        );
        assertTrue(String.contains({substr = "Shipping Fee Policy Matrix"}, html));
        assertTrue(String.contains({substr = "state-svg"}, html));
        assertTrue(String.contains({substr = "State Lifecycle"}, html));
        assertTrue(String.contains({substr = "Specification Fact"}, html));

        let tmpRoot = System.getProperty("java.io.tmpdir");
        let mdFile = new File(tmpRoot, "weft-spec-md-${System.nanoTime()}/SPEC.md");
        match Spec.writeMarkdown(mdFile.getAbsolutePath(), rep) {
            case Err(e) => Assert.fail("writeMarkdown failed: ${e}")
            case Ok(()) =>
                let mdTxt = Files.readString(mdFile.toPath(), StandardCharsets.UTF_8);
                assertTrue(String.contains({substr = "stateDiagram-v2"}, mdTxt));
                assertTrue(String.contains({substr = "| Subtotal (cents) | Promo Code | Shipping (cents) | Status |"}, mdTxt));
                let _ = mdFile.delete();
                let parent = mdFile.getParentFile();
                if (not Object.isNull(parent)) { let _ = parent.delete(); () } else ()
        }
    }

    @Test
    def testStatusBranchOutcomeCoverageDetectsMissingErrorBranches(): Unit \ Assert = {
        let cr = buildWalletRouter();
        let app: App[WalletStore] = ContractRouter.toApp(cr)
            |> Middleware.validationErrorJson
            |> Middleware.errorJson;
        let eps = ContractRouter.endpoints(cr);

        // Hit all 3 routes with happy-path 200s ONLY (omitting declared 409 Conflict on /wallet/withdraw!)
        let happyOnly = runWalletStore(200, () ->
            Spec.journey("Wallet", "Happy paths only", () -> region rc {
                let sess = TestSession.make(rc);
                Spec.step("GET /wallet -> 200", sess, () -> {
                    let r = TestSession.get("/wallet", app, sess);
                    Spec.expectStatus("Balance query", 200, r)
                });
                Spec.step("POST /wallet/deposit -> 200", sess, () -> {
                    let r = TestSession.postJson("/wallet/deposit", Json.obj(("amount", Json.int(25)) :: Nil), app, sess);
                    Spec.expectStatus("Deposit", 200, r)
                });
                Spec.step("POST /wallet/withdraw -> 200", sess, () -> {
                    let r = TestSession.postJson("/wallet/withdraw", Json.obj(("amount", Json.int(50)) :: Nil), app, sess);
                    Spec.expectStatus("Withdraw", 200, r)
                })
            })
        );

        let partialRep = Spec.report("Wallet Partial Branch Spec", "1.0.0", happyOnly :: Nil)
            |> Spec.withRouteCoverage(eps);

        // Route coverage is 100% (3/3 URLs hit), BUT status-branch coverage is only 37% (3/8 declared statuses:
        // missing 400/422 on deposit & withdraw and 409 Conflict on withdraw)!
        assertEq(expected = 100, Spec.coveragePercent(partialRep));
        assertEq(expected = 37, Spec.outcomeCoveragePercent(partialRep));

        // Combine generative boundary fuzzing (exercises 400 & 422) + explicit 409 overdraft branch spec -> 100%!
        let fuzzSpec = runWalletStore(200, () ->
            Spec.fuzzContracts(ContractRouter.defaultFuzzConfig() |> ContractRouter.withFuzzSamples(6), app, cr)
        );
        let overdraftSpec = runWalletStore(20, () ->
            Spec.journey("Wallet", "Overdraft rejected with 409 Conflict", () -> region rc {
                let sess = TestSession.make(rc);
                Spec.step("POST /wallet/withdraw > balance -> 409", sess, () -> {
                    let r = TestSession.postJson("/wallet/withdraw", Json.obj(("amount", Json.int(100)) :: Nil), app, sess);
                    Spec.expectStatus("Overdraft rejected", 409, r)
                })
            })
        );

        let fullRep = Spec.report("Wallet Full Branch Spec", "1.0.0", happyOnly :: fuzzSpec :: overdraftSpec :: Nil)
            |> Spec.withRouteCoverage(eps);

        assertEq(expected = 100, Spec.coveragePercent(fullRep));
        assertEq(expected = 100, Spec.outcomeCoveragePercent(fullRep));
        Spec.assertFullCoverage(fullRep);
        Spec.assertFullOutcomeCoverage(fullRep)
    }

}
