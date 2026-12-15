mod SpecDriven {
    use Time.Clock
    use weft::Weft.App
    use weft::Weft.Auth
    use weft::Weft.Codec
    use weft::Weft.ContractRouter
    use weft::Weft.Endpoint
    use weft::Weft.HttpError
    use weft::Weft.JobQueue
    use weft::Weft.JobStore
    use weft::Weft.Json
    use weft::Weft.Middleware
    use weft::Weft.OpenApi
    use weft::Weft.Principal
    use weft::Weft.Req
    use weft::Weft.Router
    use weft::Weft.Server
    use weft::Weft.ServerConfig
    use weft::Weft.Spec
    use weft::Weft.Spec.SpecReport
    use weft::Weft.SpecTrace
    use weft::Weft.SpecUi
    use weft::Weft.Status
    use weft::Weft.TestEffects
    use weft::Weft.ValidationError

    import java.util.concurrent.ConcurrentHashMap
    import java.util.concurrent.atomic.AtomicLong

    // =========================================================================
    // 1. Domain Models & Bidirectional Codec Specifications
    // =========================================================================

    pub enum CreateTicket {
        case CreateTicket({
            title    = String,
            priority = String,
            reporter = String,
            details  = Option[String]
        })
    }

    pub enum TicketView {
        case TicketView({
            id       = Int64,
            title    = String,
            priority = String,
            status   = String,
            reporter = String,
            assignee = String
        })
    }

    pub def createTicketCodec(): Codec[CreateTicket] =
        Codec.obj(
            "CreateTicket",
            title -> priority -> reporter -> details -> CreateTicket.CreateTicket({
                title    = title,
                priority = priority,
                reporter = reporter,
                details  = details
            })
        )
            |> Codec.objDescription("Payload for opening a new support ticket")
            |> Codec.reqFieldDoc("title", "Short summary of the issue", t -> { let CreateTicket.CreateTicket(r) = t; r#title }, Codec.nonEmptyString() |> Codec.minLength(4) |> Codec.maxLength(120))
            |> Codec.reqFieldDoc("priority", "Urgency level", t -> { let CreateTicket.CreateTicket(r) = t; r#priority }, Codec.oneOf("low" :: "normal" :: "high" :: "urgent" :: Nil))
            |> Codec.reqFieldDoc("reporter", "Reporter email address", t -> { let CreateTicket.CreateTicket(r) = t; r#reporter }, Codec.email())
            |> Codec.optFieldDoc("details", "Optional detailed description", t -> { let CreateTicket.CreateTicket(r) = t; r#details }, Codec.string() |> Codec.maxLength(2000))
            |> Codec.finish

    pub def ticketViewCodec(): Codec[TicketView] =
        Codec.obj(
            "TicketView",
            id -> title -> priority -> status -> reporter -> assignee -> TicketView.TicketView({
                id       = id,
                title    = title,
                priority = priority,
                status   = status,
                reporter = reporter,
                assignee = assignee
            })
        )
            |> Codec.objDescription("Canonical support ticket representation")
            |> Codec.reqField("id",       t -> { let TicketView.TicketView(r) = t; r#id },       Codec.int64() |> Codec.positiveInt64)
            |> Codec.reqField("title",    t -> { let TicketView.TicketView(r) = t; r#title },    Codec.nonEmptyString())
            |> Codec.reqField("priority", t -> { let TicketView.TicketView(r) = t; r#priority }, Codec.oneOf("low" :: "normal" :: "high" :: "urgent" :: Nil))
            |> Codec.reqField("status",   t -> { let TicketView.TicketView(r) = t; r#status },   Codec.oneOf("open" :: "closed" :: Nil))
            |> Codec.reqField("reporter", t -> { let TicketView.TicketView(r) = t; r#reporter }, Codec.email())
            |> Codec.reqField("assignee", t -> { let TicketView.TicketView(r) = t; r#assignee }, Codec.nonEmptyString())
            |> Codec.finish

    // =========================================================================
    // 2. Typed Endpoint Contracts (Single Source of Truth)
    // =========================================================================

    pub def createTicketEp(): Endpoint[CreateTicket, TicketView] =
        Endpoint.post("/api/tickets")
            |> Endpoint.summary("Open a new support ticket")
            |> Endpoint.description("Validates input via CreateTicket codec, persists the ticket, and enqueues an async triage job.")
            |> Endpoint.tag("Tickets")
            |> Endpoint.bearerAuth
            |> Endpoint.jsonBody(createTicketCodec())
            |> Endpoint.jsonResponse(Status.created(), ticketViewCodec())
            |> Endpoint.invariant("Ticket starts in 'open' status assigned to the authenticated agent")
            |> Endpoint.invariant("Enqueues a 'ticket.triage' background job for every created ticket")

    pub def listTicketsEp(): Endpoint[Unit, List[TicketView]] =
        Endpoint.get("/api/tickets")
            |> Endpoint.summary("List all support tickets")
            |> Endpoint.tag("Tickets")
            |> Endpoint.bearerAuth
            |> Endpoint.jsonResponse(Status.ok(), Codec.list(ticketViewCodec()) |> Codec.withName("TicketList"))

    pub def getTicketEp(): Endpoint[Unit, TicketView] =
        Endpoint.get("/api/tickets/:id")
            |> Endpoint.summary("Get a support ticket by ID")
            |> Endpoint.tag("Tickets")
            |> Endpoint.bearerAuth
            |> Endpoint.pathParam("id", OpenApi.int64Schema(), "Numeric ticket ID")
            |> Endpoint.jsonResponse(Status.ok(), ticketViewCodec())
            |> Endpoint.errorResponse(Status.notFound(), "Ticket not found")

    pub def closeTicketEp(): Endpoint[Unit, TicketView] =
        Endpoint.post("/api/tickets/:id/close")
            |> Endpoint.summary("Close an open support ticket")
            |> Endpoint.tag("Tickets")
            |> Endpoint.bearerAuth
            |> Endpoint.pathParam("id", OpenApi.int64Schema(), "Numeric ticket ID")
            |> Endpoint.jsonResponse(Status.ok(), ticketViewCodec())
            |> Endpoint.errorResponse(Status.notFound(), "Ticket not found")
            |> Endpoint.invariant("Transitions ticket status to 'closed' and enqueues 'ticket.closed' notification")

    // =========================================================================
    // 3. Domain Effect (`TicketStore`) — Pure In-Memory + Live IO Handlers
    // =========================================================================

    pub eff TicketStore {
        def create(title: String, priority: String, reporter: String, assignee: String): TicketView
        def findById(id: Int64): Option[TicketView]
        def listAll(): List[TicketView]
        def close(id: Int64): Option[TicketView]
    }

    pub def runPureTicketStore(f: Unit -> a \ ef): a \ (ef - TicketStore) =
        region rc {
            let nextId = Ref.fresh(rc, 1i64);
            let store: Ref[Map[Int64, TicketView], rc] = Ref.fresh(rc, Map.empty());
            run {
                f()
            } with handler TicketStore {
                def create(title, priority, reporter, assignee, k) = {
                    let id = Ref.get(nextId);
                    Ref.put(id + 1i64, nextId);
                    let tv = TicketView.TicketView({
                        id = id, title = title, priority = priority,
                        status = "open", reporter = reporter, assignee = assignee
                    });
                    Ref.transform(m -> Map.insert(id, tv, m), store);
                    k(tv)
                }
                def findById(id, k) = k(Map.get(id, Ref.get(store)))
                def listAll(k) = k(Map.valuesOf(Ref.get(store)))
                def close(id, k) = {
                    match Map.get(id, Ref.get(store)) {
                        case None => k(None)
                        case Some(TicketView.TicketView(r)) =>
                            let updated = TicketView.TicketView({ status = "closed" | r });
                            Ref.transform(m -> Map.insert(id, updated, m), store);
                            k(Some(updated))
                    }
                }
            }
        }

    // =========================================================================
    // 4. ContractRouter Wiring (Implements Contracts Once)
    // =========================================================================

    def verifyToken(tok: String): Option[Principal] =
        if (tok == "agent-token")
            Some(Principal.make("agent-1", "Ada Lovelace", "agent" :: Nil))
        else
            None

    pub def buildContractRouter(): ContractRouter[{TicketStore, JobQueue, SpecTrace, HttpError, ValidationError, Req}] =
        ContractRouter.empty()
            |> ContractRouter.implement(createTicketEp(), inp -> {
                let CreateTicket.CreateTicket(r) = inp;
                let assignee = Auth.userName();
                let tv = TicketStore.create(r#title, r#priority, r#reporter, assignee);
                let TicketView.TicketView(created) = tv;
                SpecTrace.record("TicketStore", "create", "id=${created#id} priority=${r#priority}");
                let _ = JobQueue.dispatch("ticket.triage", Json.obj(("ticketId", Json.int64(created#id)) :: Nil));
                tv
            })
            |> ContractRouter.implement(listTicketsEp(), _ -> {
                let _ = Auth.userId();
                TicketStore.listAll()
            })
            |> ContractRouter.implement(getTicketEp(), _ -> {
                let _ = Auth.userId();
                let id = Req.requireInt64Param("id");
                TicketStore.findById(id) |> HttpError.orNotFound("Ticket #${id} not found")
            })
            |> ContractRouter.implement(closeTicketEp(), _ -> {
                let _ = Auth.userId();
                let id = Req.requireInt64Param("id");
                let closed = TicketStore.close(id) |> HttpError.orNotFound("Ticket #${id} not found");
                SpecTrace.record("TicketStore", "close", "id=${id}");
                let _ = JobQueue.dispatch("ticket.closed", Json.obj(("ticketId", Json.int64(id)) :: Nil));
                closed
            })
            |> ContractRouter.withMiddleware(Middleware.bearerAuth(verifyToken))

    // =========================================================================
    // 5. Executable Behavioral Specifications (`Weft.Spec`)
    // =========================================================================

    pub def buildBehavioralSpec(): Spec =
        Spec.suite("Support Tickets API",
            Spec.featureDesc(
                "Ticket Lifecycle",
                "End-to-end opening, querying, validation, and closing of support tickets",
                Spec.rule("Authenticated agents can open valid tickets",
                    Spec.scenario("Opening a ticket persists it and enqueues triage", () -> {
                        Spec.givenBearer("agent-token");
                        let _ = Spec.whenCall(createTicketEp(), CreateTicket.CreateTicket({
                            title    = "Checkout latency spike",
                            priority = "high",
                            reporter = "ops@example.com",
                            details  = Some("p99 > 2s on eu-west")
                        }));
                        Spec.thenStatus(201);
                        Spec.thenResponseMatches(createTicketEp());
                        Spec.thenJsonField("status", Json.str("open"));
                        Spec.thenEffect("TicketStore", "create");
                        Spec.thenEffectContaining("JobQueue", "enqueue", "kind=ticket.triage")
                    }) ::
                    Spec.scenario("All invalid ticket payloads are rejected without queueing jobs", () -> {
                        Spec.givenBearer("agent-token");
                        Spec.thenInvalidPayloadsRejected(createTicketEp(), Nil);
                        Spec.thenNoEffect("JobQueue", "enqueue")
                    }) ::
                    Spec.scenario("Unauthenticated callers receive 401 Unauthorized", () -> {
                        let _ = Spec.whenCall(createTicketEp(), CreateTicket.CreateTicket({
                            title    = "Blocked ticket",
                            priority = "low",
                            reporter = "anon@example.com",
                            details  = None
                        }));
                        Spec.thenStatus(401);
                        Spec.thenNoEffect("TicketStore", "create")
                    }) ::
                    Nil
                ) ::
                Spec.rule("Agents can query and close existing tickets",
                    Spec.scenario("Listing, fetching, and closing a created ticket", () -> {
                        Spec.givenBearer("agent-token");
                        let _ = Spec.whenCall(createTicketEp(), CreateTicket.CreateTicket({
                            title    = "Broken invoice PDF",
                            priority = "normal",
                            reporter = "billing@example.com",
                            details  = None
                        }));
                        Spec.thenStatus(201);
                        let _ = Spec.whenCall(listTicketsEp(), ());
                        Spec.thenStatus(200);
                        Spec.thenBodyContains("Broken invoice PDF");
                        let _ = Spec.whenCallWithParams(getTicketEp(), ("id", "1") :: Nil, ());
                        Spec.thenStatus(200);
                        Spec.thenResponseMatches(getTicketEp());
                        let _ = Spec.whenCallWithParams(closeTicketEp(), ("id", "1") :: Nil, ());
                        Spec.thenStatus(200);
                        Spec.thenJsonField("status", Json.str("closed"));
                        Spec.thenEffect("TicketStore", "close");
                        Spec.thenEffectContaining("JobQueue", "enqueue", "kind=ticket.closed")
                    }) ::
                    Spec.scenario("Fetching an unknown ticket returns 404 Not Found", () -> {
                        Spec.givenBearer("agent-token");
                        let _ = Spec.whenCallWithParams(getTicketEp(), ("id", "999") :: Nil, ());
                        Spec.thenStatus(404)
                    }) ::
                    Nil
                ) ::
                Nil
            ) :: Nil
        )
            |> Spec.withVersion("1.0.0")
            |> Spec.withDescription("Executable contracts, effect traces, and behavioral specifications for the Support Tickets API.")
            |> Spec.withContractRouter(buildContractRouter())

    ///
    /// Executes the entire behavioral spec suite 100% purely in-memory with per-scenario
    /// isolation — used both in `flix test` AND live inside `Weft.SpecUi`!
    ///
    pub def runLiveSpecsPure(): SpecReport = {
        let cr = buildContractRouter();
        let baseApp = ContractRouter.toApp(cr)
            |> Middleware.validationErrorJson
            |> Middleware.errorJson;
        let tracedApp = req ->
            run { baseApp(req) }
                with SpecTrace.watchJobQueue;

        Spec.executeIsolated(
            execOne ->
                run { execOne() }
                    with runPureTicketStore
                    with JobQueue.runWithStore
                    with JobStore.runPure
                    with TestEffects.runStandard(1700000000000i64, 42i64),
            tracedApp,
            buildBehavioralSpec()
        )
    }

    // =========================================================================
    // 6. Unified Spec Dev Portal (`/_specs`) + Full Application
    // =========================================================================

    pub def buildSpecPortal(): SpecUi =
        SpecUi.make("Support Tickets API", "1.0.0")
            |> SpecUi.withDescription("Unified Codecs, Endpoint Contracts, Live Behavioral Specs, and OpenAPI 3.1")
            |> SpecUi.withContractRouter(buildContractRouter())
            |> SpecUi.withLiveRunner(runLiveSpecsPure)

    pub def buildApp(): App[{TicketStore, JobQueue, SpecTrace}] = {
        let cr = buildContractRouter();
        let portalRoutes = SpecUi.mountAt("/_specs", buildSpecPortal());
        let fullRouter = Router.empty()
            |> Router.get("/health", () -> "ok")
            |> Router.merge(ContractRouter.router(cr))
            |> Router.merge(portalRoutes);
        Router.toApp(fullRouter)
            |> Middleware.validationErrorJson
            |> Middleware.errorJson
    }

    pub def runLiveTicketStore(
        nextId: AtomicLong,
        map: ConcurrentHashMap[Int64, TicketView],
        f: Unit -> a \ ef
    ): a \ (ef - TicketStore) + IO =
        run {
            f()
        } with handler TicketStore {
            def create(title, priority, reporter, assignee, k) = {
                let id = nextId.getAndIncrement();
                let tv = TicketView.TicketView({
                    id = id, title = title, priority = priority,
                    status = "open", reporter = reporter, assignee = assignee
                });
                let _ = map.put(id, tv);
                k(tv)
            }
            def findById(id, k) = {
                let raw = map.get(id);
                let res = if (Object.isNull(raw)) None else Some(raw);
                k(res)
            }
            def listAll(k) = {
                let iter = map.values().iterator();
                def collect(acc) =
                    if (iter.hasNext()) collect(iter.next() :: acc)
                    else List.reverse(acc);
                k(collect(Nil))
            }
            def close(id, k) = {
                let raw = map.get(id);
                if (Object.isNull(raw)) k(None)
                else {
                    let TicketView.TicketView(r) = raw;
                    let updated = TicketView.TicketView({ status = "closed" | r });
                    let _ = map.put(id, updated);
                    k(Some(updated))
                }
            }
        }

    pub def serve(): Unit \ IO = {
        let nextId = new AtomicLong(1i64);
        let storeMap = new ConcurrentHashMap();
        let app = buildApp();

        let ioApp: App[IO] = req ->
            run { app(req) }
                with SpecTrace.runSilent
                with runLiveTicketStore(nextId, storeMap)
                with JobQueue.runWithStore
                with JobStore.runPure
                with Clock.runWithIO;

        println("Weft Spec-Driven API listening on http://127.0.0.1:8080");
        println("  Spec Dev UI:   http://127.0.0.1:8080/_specs");
        println("  Swagger UI:    http://127.0.0.1:8080/_specs/swagger");
        println("  OpenAPI JSON:  http://127.0.0.1:8080/_specs/openapi.json");
        println("  Living Docs:   http://127.0.0.1:8080/_specs/spec.md");
        match Server.serve(ServerConfig.local(8080), ioApp) {
            case Ok(())   => ()
            case Err(msg) => println("Server error: ${msg}")
        }
    }

}

def main(): Unit \ IO = SpecDriven.serve()
