mod TestSpecDriven {
    use Assert.{assertEq, assertTrue}
    use SpecDriven.{CreateTicket, TicketStore, TicketView}
    use Time.Clock
    use weft::Weft.Codec
    use weft::Weft.ContractRouter
    use weft::Weft.Job
    use weft::Weft.JobQueue
    use weft::Weft.JobStore
    use weft::Weft.Json
    use weft::Weft.Middleware
    use weft::Weft.Response
    use weft::Weft.Router
    use weft::Weft.Spec
    use weft::Weft.Spec.Invariant
    use weft::Weft.Spec.JourneyReport
    use weft::Weft.Spec.TransitionOutcome
    use weft::Weft.SpecUi
    use weft::Weft.TestAssert
    use weft::Weft.TestClient
    use weft::Weft.TestEffects
    use weft::Weft.TestSession

    enum TicketAction {
        case OpenTicket(Int64)
        case CloseTicket(Int64)
        case InspectTicket(Int64)
        case ListTickets
    }

    instance ToString[TicketAction] {
        pub def toString(a: TicketAction): String = match a {
            case TicketAction.OpenTicket(s)     => "OpenTicket(seed=${s})"
            case TicketAction.CloseTicket(id)   => "CloseTicket(#${id})"
            case TicketAction.InspectTicket(id) => "InspectTicket(#${id})"
            case TicketAction.ListTickets       => "ListTickets"
        }
    }

    def runIsolated(f: Unit -> a \ ef): a \ (ef - TicketStore - JobQueue - JobStore - Clock) =
        run { f() }
            with SpecDriven.runPureTicketStore
            with JobQueue.runWithStore
            with JobStore.runPure
            with TestEffects.runFixedClock(1700000000000i64)

    ///
    /// Executable domain invariants verified automatically after EVERY step and clause!
    ///
    def ticketDomainInvariants(): List[Invariant[{TicketStore, JobStore, Assert}]] =
        Spec.invariant(
            "Every persisted ticket has a positive ID and valid open/closed status",
            () -> List.forEach(tv -> {
                let TicketView.TicketView(r) = tv;
                assertTrue(r#id >= 1i64);
                assertTrue(r#status == "open" or r#status == "closed")
            }, TicketStore.listAll())
        ) ::
        Spec.invariant(
            "Every created ticket has a corresponding 'ticket.triage' job in JobStore",
            () -> {
                let ticketCount = List.length(TicketStore.listAll());
                let triageJobs = List.count(j -> Job.kind(j) == "ticket.triage", JobStore.listJobs(None, None));
                assertEq(expected = ticketCount, triageJobs)
            }
        ) ::
        Nil

    // =========================================================================
    // 1. Declarative Validation & Bearer Auth Decision Table (`Spec.tableUnder`)
    // =========================================================================

    def evalTicketIntakeRow(token: String, title: String, priority: String, reporter: String): String = {
        let app = SpecDriven.buildApp();
        runIsolated(() -> region rc {
            let sess = if (String.isEmpty(token)) TestSession.make(rc)
                       else TestSession.make(rc) |> TestSession.withBearer(token);
            let body = Json.obj(
                ("title",    Json.str(title)) ::
                ("priority", Json.str(priority)) ::
                ("reporter", Json.str(reporter)) ::
                Nil
            );
            let res = TestSession.postJson("/api/tickets", body, app, sess);
            "HTTP ${Response.statusCode(res)} | ${List.length(TicketStore.listAll())}"
        })
    }

    def ticketValidationPolicyTable(): JourneyReport =
        Spec.tableUnder(
            "Ticket Intake & Access Policy",
            "POST /api/tickets enforces bearer auth (401) and accumulating CreateTicket constraints (title >= 4 chars, declared priority enum, valid reporter email -> 422)",
            "Bearer Auth & CreateTicket Constraint Policy",
            "Bearer Token" :: "Title" :: "Priority" :: "Reporter Email" :: Nil,
            "HTTP Status | Persisted Tickets",
            Spec.row4("(none)",      "Checkout outage", "high",     "ops@example.com", "HTTP 401 | 0") ::
            Spec.row4("wrong-token", "Checkout outage", "high",     "ops@example.com", "HTTP 401 | 0") ::
            Spec.row4("agent-token", "Bug",             "high",     "ops@example.com", "HTTP 422 | 0") ::
            Spec.row4("agent-token", "Checkout outage", "critical", "ops@example.com", "HTTP 422 | 0") ::
            Spec.row4("agent-token", "Checkout outage", "high",     "not-an-email",    "HTTP 422 | 0") ::
            Spec.row4("agent-token", "Checkout outage", "urgent",   "ops@example.com", "HTTP 201 | 1") ::
            Nil,
            match (tok, ttl, prio, rep) -> evalTicketIntakeRow(if (tok == "(none)") "" else tok, ttl, prio, rep)
        )

    // =========================================================================
    // 2. Explicit Ticket State Lifecycle (`Spec.transitionsUnder` + Native SVG)
    // =========================================================================

    def stepTicketLifecycle(fromState: String, cmd: String): TransitionOutcome[String] =
        runIsolated(() -> {
            let targetId =
                if (fromState == "missing") 999i64
                else {
                    let TicketView.TicketView(created) = TicketStore.create("Invoice bug", "normal", "billing@example.com", "Ada Lovelace");
                    if (fromState == "closed") {
                        let _ = TicketStore.close(created#id);
                        ()
                    } else ();
                    created#id
                };
            match cmd {
                case "inspect" =>
                    match TicketStore.findById(targetId) {
                        case Some(TicketView.TicketView(tv)) => TransitionOutcome.Transitioned(tv#status)
                        case None                            => TransitionOutcome.Rejected("not found")
                    }
                case "close" =>
                    match TicketStore.close(targetId) {
                        case Some(TicketView.TicketView(tv)) => TransitionOutcome.Transitioned(tv#status)
                        case None                            => TransitionOutcome.Rejected("not found")
                    }
                case _ => TransitionOutcome.Rejected("unsupported command")
            }
        })

    def ticketLifecycleStateMachineSpec(): JourneyReport =
        Spec.transitionsUnder(
            "Ticket Lifecycle",
            "Tickets open in 'open' status, transition to 'closed' idempotently, and reject operations on non-existent ticket IDs",
            "Ticket Store Lifecycle State Machine",
            Spec.allowed("open",      "inspect", "open") ::
            Spec.allowed("open",      "close",   "closed") ::
            Spec.allowed("closed",    "close",   "closed") ::
            Spec.allowed("closed",    "inspect", "closed") ::
            Spec.forbidden("missing", "inspect", "not found") ::
            Spec.forbidden("missing", "close",   "not found") ::
            Nil,
            (st, cmd) -> stepTicketLifecycle(st, cmd)
        )

    // =========================================================================
    // 3. Self-Describing Fact Sheets & Wire Journeys
    // =========================================================================

    def createAndCloseTicketSpec(): JourneyReport = {
        let app = SpecDriven.buildApp();
        runIsolated(() ->
            Spec.captureJourneyUnder(
                "Ticket Lifecycle",
                "Authenticated agents open tickets (auto-assigned + triage job) and close tickets (closed status + notification job, 404 on unknown ID)",
                "Ticket Intake, Auto-Assignment, Triage Outbox & Closure Fact Sheet",
                () -> Spec.withInvariants(ticketDomainInvariants(), () -> {
                    Spec.tag("smoke");
                    Spec.tag("tickets");
                    region rc {
                        let agent = TestSession.make(rc) |> TestSession.withBearer("agent-token");
                        let ticketsBefore = List.length(TicketStore.listAll());
                        let jobsBefore = List.length(JobStore.listJobs(None, None));
                        let payload = Codec.encode(
                            SpecDriven.createTicketCodec(),
                            CreateTicket.CreateTicket({
                                title    = "Checkout latency spike",
                                priority = "high",
                                reporter = "ops@example.com",
                                details  = Some("p99 > 2s on eu-west")
                            })
                        );

                        let createdRes = Spec.whenStep("Agent opens ticket #1 via POST /api/tickets", agent, () -> {
                            let r = TestSession.postJson("/api/tickets", payload, app, agent);
                            Spec.expectStatus("Create ticket status", 201, r);
                            r
                        });

                        Spec.check("Created ticket satisfies TicketView contract, assigns Ada Lovelace, and enqueues 'ticket.triage'", () -> {
                            let decodedRes = Codec.decode(SpecDriven.ticketViewCodec(), TestAssert.json(createdRes));
                            Spec.expectTrue("TicketView codec decode", Result.isOk(decodedRes));
                            match decodedRes {
                                case Err(_) => Assert.fail("Failed to decode TicketView")
                                case Ok(TicketView.TicketView(tv)) =>
                                    Spec.expectEq("Initial ticket status", "open", tv#status);
                                    Spec.expectEq("Assigned support agent", "Ada Lovelace", tv#assignee)
                            };
                            Spec.expectDelta("Persisted tickets in TicketStore", ticketsBefore, List.length(TicketStore.listAll()), 1);
                            Spec.expectDelta("Enqueued triage jobs", jobsBefore, List.length(JobStore.listJobs(None, None)), 1)
                        });

                        Spec.whenStep("Agent lists, fetches, closes ticket #1, and verifies 404 on unknown ID #999", agent, () -> {
                            let listRes = TestSession.getJson("/api/tickets", app, agent);
                            Spec.expectStatus("GET /api/tickets", 200, listRes);

                            let getRes = TestSession.getJson("/api/tickets/1", app, agent);
                            Spec.expectStatus("GET /api/tickets/1 (found)", 200, getRes);

                            let missingGet = TestSession.getJson("/api/tickets/999", app, agent);
                            Spec.expectStatus("GET /api/tickets/999 (missing)", 404, missingGet);

                            let closeRes = TestSession.postText("/api/tickets/1/close", "", app, agent);
                            Spec.expectStatus("POST /api/tickets/1/close", 200, closeRes);

                            let missingClose = TestSession.postText("/api/tickets/999/close", "", app, agent);
                            Spec.expectStatus("POST /api/tickets/999/close (missing)", 404, missingClose)
                        });

                        Spec.check("JobStore holds both 'ticket.triage' and 'ticket.closed' events", () -> {
                            let kinds = List.map(Job.kind, JobStore.listJobs(None, None));
                            Spec.expectTrue("ticket.triage enqueued", List.memberOf("ticket.triage", kinds));
                            Spec.expectTrue("ticket.closed enqueued", List.memberOf("ticket.closed", kinds))
                        })
                    }
                })
            )
        )
    }

    // =========================================================================
    // 4. Generative Contract Fuzzing & Stateful Property Spec
    // =========================================================================

    def fuzzBoundaryJourney(): JourneyReport = {
        let cr = SpecDriven.buildContractRouter();
        let app = SpecDriven.buildApp();
        runIsolated(() -> {
            let _ = TicketStore.create("Seeded ticket", "normal", "seed@example.com", "Ada Lovelace");
            let _ = JobQueue.dispatch("ticket.triage", Json.obj(("ticketId", Json.int64(1i64)) :: Nil));
            let cfg = ContractRouter.defaultFuzzConfig()
                |> ContractRouter.withFuzzSamples(12)
                |> ContractRouter.withFuzzBearer("agent-token")
                |> ContractRouter.withFuzzPathParam("id", "1");
            Spec.fuzzContracts(cfg, app, cr)
        })
    }

    def ticketStateMachineJourney(): JourneyReport = {
        let app = SpecDriven.buildApp();
        let createCodec = SpecDriven.createTicketCodec();
        Spec.stateMachine(
            "Ticket State Machine",
            "Random open/close/fetch/list sequences match pure Map[Int64, String] reference model",
            2026i64,
            10,
            8,
            (_runIdx, runSeed) -> runIsolated(() ->
                Spec.withInvariants(ticketDomainInvariants(), () -> {
                    let out: List[String] = region rc {
                        let agent = TestSession.make(rc) |> TestSession.withBearer("agent-token");
                        let initStatuses: Map[Int64, String] = Map.empty();
                        Spec.runModelSteps(
                            runSeed,
                            8,
                            (1i64, initStatuses),
                            (stepSeed, model) -> {
                                let (_nextId, statuses) = model;
                                let count = Map.size(statuses);
                                let pick = Codec.randIndex(stepSeed, 4);
                                if (count == 0 or pick == 0)
                                    TicketAction.OpenTicket(stepSeed)
                                else if (pick == 1) {
                                    let targetId = 1i64 + Int32.toInt64(Codec.randIndex(Codec.mixSeed(stepSeed, 3i64), Int32.max(1, count + 1)));
                                    TicketAction.CloseTicket(targetId)
                                } else if (pick == 2) {
                                    let targetId = 1i64 + Int32.toInt64(Codec.randIndex(Codec.mixSeed(stepSeed, 5i64), Int32.max(1, count + 1)));
                                    TicketAction.InspectTicket(targetId)
                                } else
                                    TicketAction.ListTickets
                            },
                            (act, model) -> {
                                let (nextId, statuses) = model;
                                let nextModel = match act {
                                    case TicketAction.OpenTicket(s) =>
                                        let generated = Codec.generateJson(s, createCodec);
                                        let res = TestSession.postJson("/api/tickets", generated, app, agent);
                                        TestAssert.created(res);
                                        TestAssert.jsonField("id", Json.int64(nextId), res);
                                        TestAssert.jsonField("status", Json.str("open"), res);
                                        (nextId + 1i64, Map.insert(nextId, "open", statuses))
                                    case TicketAction.CloseTicket(id) =>
                                        let res = TestSession.postText("/api/tickets/${id}/close", "", app, agent);
                                        match Map.get(id, statuses) {
                                            case None =>
                                                TestAssert.notFound(res);
                                                model
                                            case Some(_) =>
                                                TestAssert.ok(res);
                                                TestAssert.jsonField("status", Json.str("closed"), res);
                                                (nextId, Map.insert(id, "closed", statuses))
                                        }
                                    case TicketAction.InspectTicket(id) =>
                                        let res = TestSession.getJson("/api/tickets/${id}", app, agent);
                                        match Map.get(id, statuses) {
                                            case None =>
                                                TestAssert.notFound(res);
                                                model
                                            case Some(expStatus) =>
                                                TestAssert.ok(res);
                                                TestAssert.jsonField("status", Json.str(expStatus), res);
                                                model
                                        }
                                    case TicketAction.ListTickets =>
                                        let res = TestSession.getJson("/api/tickets", app, agent);
                                        TestAssert.ok(res);
                                        assertEq(expected = Map.size(statuses), List.length(TicketStore.listAll()));
                                        model
                                };
                                Spec.checkInvariants("${act}", ticketDomainInvariants());
                                nextModel
                            }
                        )
                    };
                    out
                })
            )
        )
    }

    @Test
    def testSweetSpotSpecificationSuite(): Unit \ {Assert, IO} = {
        // 0. Bidirectional Codec round-trip + negative boundary lawfulness across 30 generated samples
        Codec.assertLawful(42i64, 30, SpecDriven.createTicketCodec());
        Codec.assertLawful(99i64, 30, SpecDriven.ticketViewCodec());

        let cr = SpecDriven.buildContractRouter();
        let journeys =
            ticketValidationPolicyTable() ::
            ticketLifecycleStateMachineSpec() ::
            createAndCloseTicketSpec() ::
            fuzzBoundaryJourney() ::
            ticketStateMachineJourney() ::
            Nil;

        let rep = Spec.report("Support Tickets API", "1.0.0", journeys)
            |> Spec.withReportDescription("Decision tables, state-machine lifecycles, self-describing fact sheets, generative contract fuzzing, runtime domain invariants, and 100% status-branch coverage.")
            |> Spec.withContractRouterCoverage(cr);

        Spec.assertAll(rep);
        Spec.assertFullCoverage(rep);
        Spec.assertFullOutcomeCoverage(rep);
        assertEq(expected = 5, Spec.reportTotalJourneys(rep));
        assertEq(expected = 100, Spec.coveragePercent(rep));
        assertEq(expected = 100, Spec.outcomeCoveragePercent(rep));
        assertEq(expected = 2, List.length(Spec.reportInvariants(rep)));
        assertTrue(Spec.reportTotalChecks(rep) >= 20);
        assertTrue(Spec.reportTotalInvariantChecks(rep) >= 10);

        let portal = SpecDriven.portalUi()
            |> SpecUi.withReport(rep);

        match SpecUi.writeArtifacts("build", portal) {
            case Ok(())   => ()
            case Err(msg) => Assert.fail("Failed to write build spec artifacts: ${msg}")
        };

        let portalApp = Router.toApp(SpecUi.mountAt("/_specs", portal)) |> Middleware.errorJson;
        let home = TestClient.get("/_specs", portalApp);
        TestAssert.ok(home);
        TestAssert.bodyContains("Support Tickets API", home);
        TestAssert.bodyContains("5/5 passing", home);
        TestAssert.bodyContains("state-svg", home);
        TestAssert.bodyContains("Bearer Auth &amp; CreateTicket Constraint Policy", home);
        TestAssert.bodyContains("Invariant Checks", home);
        TestAssert.bodyContains("VERIFIED", home);
        TestAssert.bodyContains("100% route coverage", home)
    }

}
