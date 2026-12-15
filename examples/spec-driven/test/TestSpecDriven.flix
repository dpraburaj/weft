mod TestSpecDriven {
    use Assert.{assertEq, assertTrue}
    use SpecDriven.{CreateTicket, TicketStore}
    use weft::Weft.Codec
    use weft::Weft.ContractRouter
    use weft::Weft.Job
    use weft::Weft.JobQueue
    use weft::Weft.JobStore
    use weft::Weft.Json
    use weft::Weft.Middleware
    use weft::Weft.Router
    use weft::Weft.Spec
    use weft::Weft.SpecUi
    use weft::Weft.TestAssert
    use weft::Weft.TestClient
    use weft::Weft.TestEffects
    use weft::Weft.TestSession

    ///
    /// Runs an isolated, 100% pure E2E journey with fresh `TicketStore` and `JobStore`
    /// handlers so real database/queue outcomes are asserted directly (no effect spies!).
    ///
    def runIsolated(f: Unit -> a \ {TicketStore, JobQueue, JobStore, Time.Clock, Assert}): a \ Assert =
        run { f() }
            with SpecDriven.runPureTicketStore
            with JobQueue.runWithStore
            with JobStore.runPure
            with TestEffects.runStandard(1700000000000i64, 42i64)

    @Test
    def testE2eJourneysAsLivingSpecificationAndHtmlReport(): Unit \ {Assert, IO} = {
        let cr = SpecDriven.buildContractRouter();
        let app = SpecDriven.buildApp();

        // 1. Opening a valid ticket persists it and enqueues a real 'ticket.triage' job
        let jCreate = runIsolated(() ->
            Spec.journeyUnder(
                "Ticket Lifecycle",
                "Authenticated agents can open valid tickets",
                "Opening a ticket persists it and enqueues triage",
                () -> {
                    Spec.tag("smoke");
                    Spec.tag("tickets");
                    region rc {
                        let agent = TestSession.make(rc) |> TestSession.withBearer("agent-token");
                        let payload = Codec.encode(
                            SpecDriven.createTicketCodec(),
                            CreateTicket.CreateTicket({
                                title    = "Checkout latency spike",
                                priority = "high",
                                reporter = "ops@example.com",
                                details  = Some("p99 > 2s on eu-west")
                            })
                        );
                        let res = Spec.whenStep("Agent POSTs a valid ticket payload", agent, () -> {
                            let r = TestSession.postJson("/api/tickets", payload, app, agent);
                            TestAssert.created(r);
                            TestAssert.jsonField("status", Json.str("open"), r);
                            TestAssert.jsonField("assignee", Json.str("Ada Lovelace"), r);
                            r
                        });
                        Spec.check("Response validates against TicketView codec", () -> {
                            let decoded = Codec.decode(SpecDriven.ticketViewCodec(), TestAssert.json(res));
                            assertTrue(Result.isOk(decoded))
                        });
                        Spec.check("TicketStore persisted the ticket and JobStore has 'ticket.triage'", () -> {
                            assertEq(expected = 1, List.length(TicketStore.listAll()));
                            let jobs = JobStore.listJobs(None, None);
                            assertEq(expected = 1, List.length(jobs));
                            assertTrue(List.exists(j -> Job.kind(j) == "ticket.triage", jobs))
                        })
                    }
                }
            )
        );

        // 2. All codec-generated invalid payloads are rejected with 422 without enqueueing jobs
        let jInvalid = runIsolated(() ->
            Spec.journeyUnder(
                "Ticket Lifecycle",
                "Authenticated agents can open valid tickets",
                "Invalid ticket payloads are rejected with 422 without enqueueing jobs",
                () -> {
                    Spec.tag("validation");
                    region rc {
                        let agent = TestSession.make(rc) |> TestSession.withBearer("agent-token");
                        let badPayloads = Codec.invalidExamples(SpecDriven.createTicketCodec());
                        Spec.whenStep("Agent submits every invalid payload derived from CreateTicket codec", agent, () -> {
                            List.forEach(match (_label, p) -> {
                                let r = TestSession.postJson("/api/tickets", p, app, agent);
                                TestAssert.unprocessable(r)
                            }, badPayloads)
                        });
                        Spec.check("Zero tickets created and zero jobs enqueued", () -> {
                            assertEq(expected = 0, List.length(TicketStore.listAll()));
                            assertEq(expected = 0, List.length(JobStore.listJobs(None, None)))
                        })
                    }
                }
            )
        );

        // 3. Unauthenticated callers receive 401 Unauthorized without mutating state
        let jUnauth = runIsolated(() ->
            Spec.journeyUnder(
                "Ticket Lifecycle",
                "Authenticated agents can open valid tickets",
                "Unauthenticated callers receive 401 Unauthorized",
                () -> {
                    Spec.tag("security");
                    region rc {
                        let anon = TestSession.make(rc);
                        let payload = Codec.encode(
                            SpecDriven.createTicketCodec(),
                            CreateTicket.CreateTicket({
                                title    = "Blocked ticket",
                                priority = "low",
                                reporter = "anon@example.com",
                                details  = None
                            })
                        );
                        Spec.whenStep("Anonymous client attempts to POST /api/tickets", anon, () -> {
                            let r = TestSession.postJson("/api/tickets", payload, app, anon);
                            TestAssert.unauthorized(r)
                        });
                        Spec.check("No ticket persisted for unauthenticated request", () -> {
                            assertEq(expected = 0, List.length(TicketStore.listAll()))
                        })
                    }
                }
            )
        );

        // 4. Listing, fetching, and closing a ticket transitions status and enqueues 'ticket.closed'
        let jClose = runIsolated(() ->
            Spec.journeyUnder(
                "Ticket Lifecycle",
                "Agents can query and close existing tickets",
                "Listing, fetching, and closing a created ticket",
                () -> {
                    Spec.tag("smoke");
                    region rc {
                        let agent = TestSession.make(rc) |> TestSession.withBearer("agent-token");
                        let payload = Codec.encode(
                            SpecDriven.createTicketCodec(),
                            CreateTicket.CreateTicket({
                                title    = "Broken invoice PDF",
                                priority = "normal",
                                reporter = "billing@example.com",
                                details  = None
                            })
                        );
                        Spec.givenStep("Agent creates a ticket", agent, () -> {
                            TestAssert.created(TestSession.postJson("/api/tickets", payload, app, agent))
                        });
                        Spec.whenStep("Agent lists and fetches ticket #1", agent, () -> {
                            let listRes = TestSession.getJson("/api/tickets", app, agent);
                            TestAssert.ok(listRes);
                            TestAssert.bodyContains("Broken invoice PDF", listRes);

                            let getRes = TestSession.getJson("/api/tickets/1", app, agent);
                            TestAssert.ok(getRes);
                            TestAssert.jsonField("status", Json.str("open"), getRes)
                        });
                        Spec.whenStep("Agent closes ticket #1", agent, () -> {
                            let closeRes = TestSession.postText("/api/tickets/1/close", "", app, agent);
                            TestAssert.ok(closeRes);
                            TestAssert.jsonField("status", Json.str("closed"), closeRes)
                        });
                        Spec.check("JobStore recorded both 'ticket.triage' and 'ticket.closed' jobs", () -> {
                            let kinds = List.map(Job.kind, JobStore.listJobs(None, None));
                            assertTrue(List.memberOf("ticket.triage", kinds));
                            assertTrue(List.memberOf("ticket.closed", kinds))
                        })
                    }
                }
            )
        );

        // 5. Fetching an unknown ticket returns 404 Not Found
        let jNotFound = runIsolated(() ->
            Spec.journeyUnder(
                "Ticket Lifecycle",
                "Agents can query and close existing tickets",
                "Fetching an unknown ticket returns 404 Not Found",
                () -> {
                    region rc {
                        let agent = TestSession.make(rc) |> TestSession.withBearer("agent-token");
                        Spec.whenStep("Agent requests non-existent ticket #999", agent, () -> {
                            TestAssert.notFound(TestSession.getJson("/api/tickets/999", app, agent))
                        })
                    }
                }
            )
        );

        // Aggregate all real E2E journeys into a living SpecReport with 100% route coverage
        let rep = Spec.report("Support Tickets API", "1.0.0", jCreate :: jInvalid :: jUnauth :: jClose :: jNotFound :: Nil)
            |> Spec.withReportDescription("Real E2E tests verifying Codec validation, ContractRouter routes, TicketStore state, and JobStore outcomes.")
            |> Spec.withContractRouterCoverage(cr);

        Spec.assertAll(rep);
        Spec.assertFullCoverage(rep);
        assertEq(expected = 5, Spec.reportTotalJourneys(rep));
        assertEq(expected = 100, Spec.coveragePercent(rep));

        // Export standalone Editorial Monograph HTML report for PMs, QAs, and Engineers
        let portal = SpecUi.make("Support Tickets API", "1.0.0")
            |> SpecUi.withDescription("Living E2E specifications & OpenAPI 3.1 contracts")
            |> SpecUi.withContractRouter(cr)
            |> SpecUi.withReport(rep);

        match SpecUi.writeHtml("build/spec-report.html", portal) {
            case Ok(())   => ()
            case Err(msg) => Assert.fail("Failed to write build/spec-report.html: ${msg}")
        };

        // Also verify mounted dev portal routes and OpenAPI 3.1 output
        let portalApp = Router.toApp(SpecUi.mountAt("/_specs", portal)) |> Middleware.errorJson;
        let home = TestClient.get("/_specs", portalApp);
        TestAssert.ok(home);
        TestAssert.bodyContains("Support Tickets API", home);
        TestAssert.bodyContains("5/5 journeys passing", home);
        TestAssert.bodyContains("100% route coverage", home);
        TestAssert.bodyContains("Business Guarantees", home);
        TestAssert.bodyContains("seq-svg", home);

        let oa = TestClient.get("/_specs/openapi.json", portalApp);
        TestAssert.ok(oa);
        TestAssert.bodyContains("/api/tickets/{id}/close", oa);
        TestAssert.bodyContains("CreateTicket", oa);

        let md = TestClient.get("/_specs/spec.md", portalApp);
        TestAssert.ok(md);
        TestAssert.bodyContains("# Support Tickets API (v1.0.0)", md);
        TestAssert.bodyContains("POST /api/tickets", md)
    }

}
