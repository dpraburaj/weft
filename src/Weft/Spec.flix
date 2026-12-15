pub mod Weft.Spec {
    use Weft.App
    use Weft.Codec
    use Weft.ContractRouter
    use Weft.Endpoint
    use Weft.Endpoint.EndpointMeta
    use Weft.Json
    use Weft.Method
    use Weft.Request
    use Weft.Response
    use Weft.Spec
    use Weft.Spec.EndpointCoverage
    use Weft.Spec.Feature
    use Weft.Spec.FeatureReport
    use Weft.Spec.Rule
    use Weft.Spec.RuleReport
    use Weft.Spec.Scenario
    use Weft.Spec.ScenarioReport
    use Weft.Spec.SpecCtx
    use Weft.Spec.SpecReport
    use Weft.Spec.StepKind
    use Weft.Spec.StepResult
    use Weft.SpecTrace
    use Weft.SpecTrace.TraceEvent
    use Weft.TestSession
    use Weft.ValidationErrors

    ///
    /// Top-level executable behavioral specification suite uniting features, rules,
    /// scenarios, and optional endpoint contracts for automatic route coverage tracking.
    ///
    pub enum Spec {
        case Spec({
            title       = String,
            version     = String,
            description = Option[String],
            endpoints   = List[EndpointMeta],
            features    = List[Feature]
        })
    }

    ///
    /// Ambient algebraic effect available inside `Spec.scenario` bodies, providing
    /// stateful `TestSession` HTTP execution, Given/When/Then step recording, and
    /// algebraic effect trace assertions without leaking region parameters.
    ///
    pub eff SpecCtx {
        def recordStep(kind: StepKind, label: String, passed: Bool, detail: Option[String]): Unit
        def sendRequest(req: Request): Response
        def lastResponse(): Option[Response]
        def setHeader(name: String, value: String): Unit
        def setBearer(token: String): Unit
        def clearHeaders(): Unit
        def setFollowRedirects(enabled: Bool): Unit
        def traceEvents(): List[TraceEvent]
        def emitTrace(ev: TraceEvent): Unit
    }

    pub enum StepKind with Eq {
        case Given
        case When
        case Then
    }

    instance ToString[StepKind] {
        pub def toString(k: StepKind): String = match k {
            case StepKind.Given => "Given"
            case StepKind.When  => "When"
            case StepKind.Then  => "Then"
        }
    }

    pub enum Scenario {
        case Scenario({
            title       = String,
            description = Option[String],
            tags        = List[String],
            body        = Unit -> Unit \ SpecCtx
        })
    }

    pub enum Rule {
        case Rule({
            title       = String,
            description = Option[String],
            scenarios   = List[Scenario]
        })
    }

    pub enum Feature {
        case Feature({
            title       = String,
            description = Option[String],
            tags        = List[String],
            rules       = List[Rule]
        })
    }

    pub enum StepResult {
        case StepResult({
            kind   = StepKind,
            label  = String,
            passed = Bool,
            detail = Option[String]
        })
    }

    pub enum ScenarioReport {
        case ScenarioReport({
            title          = String,
            description    = Option[String],
            tags           = List[String],
            passed         = Bool,
            steps          = List[StepResult],
            trace          = List[TraceEvent],
            failureSummary = Option[String]
        })
    }

    pub enum RuleReport {
        case RuleReport({
            title       = String,
            description = Option[String],
            passed      = Bool,
            scenarios   = List[ScenarioReport]
        })
    }

    pub enum FeatureReport {
        case FeatureReport({
            title       = String,
            description = Option[String],
            tags        = List[String],
            passed      = Bool,
            rules       = List[RuleReport]
        })
    }

    pub enum EndpointCoverage {
        case EndpointCoverage({
            endpoint  = EndpointMeta,
            covered   = Bool,
            scenarios = List[String]
        })
    }

    pub enum SpecReport {
        case SpecReport({
            title           = String,
            version         = String,
            description     = Option[String],
            features        = List[FeatureReport],
            coverage        = List[EndpointCoverage],
            totalScenarios  = Int32,
            passedScenarios = Int32,
            failedScenarios = Int32,
            totalSteps      = Int32,
            passedSteps     = Int32,
            failedSteps     = Int32
        })
    }

    // --- Suite / Feature / Rule / Scenario Builders ---

    pub def suite(title: String, features: List[Feature]): Spec =
        Spec.Spec({
            title       = title,
            version     = "1.0.0",
            description = None,
            endpoints   = Nil,
            features    = features
        })

    pub def withVersion(v: String, s: Spec): Spec = {
        let Spec.Spec(r) = s;
        Spec.Spec({ version = v | r })
    }

    pub def withDescription(d: String, s: Spec): Spec = {
        let Spec.Spec(r) = s;
        Spec.Spec({ description = Some(d) | r })
    }

    pub def withEndpoints(eps: List[EndpointMeta], s: Spec): Spec = {
        let Spec.Spec(r) = s;
        Spec.Spec({ endpoints = List.append(r#endpoints, eps) | r })
    }

    pub def withContractRouter(cr: ContractRouter[ef], s: Spec): Spec =
        withEndpoints(ContractRouter.endpoints(cr), s)

    pub def feature(title: String, rules: List[Rule]): Feature =
        Feature.Feature({
            title       = title,
            description = None,
            tags        = Nil,
            rules       = rules
        })

    pub def featureDesc(title: String, desc: String, rules: List[Rule]): Feature =
        Feature.Feature({
            title       = title,
            description = Some(desc),
            tags        = Nil,
            rules       = rules
        })

    pub def featureScenarios(title: String, scenarios: List[Scenario]): Feature =
        feature(title, rule("Default", scenarios) :: Nil)

    pub def withFeatureTag(t: String, f: Feature): Feature = {
        let Feature.Feature(r) = f;
        Feature.Feature({ tags = List.append(r#tags, t :: Nil) | r })
    }

    pub def rule(title: String, scenarios: List[Scenario]): Rule =
        Rule.Rule({
            title       = title,
            description = None,
            scenarios   = scenarios
        })

    pub def ruleDesc(title: String, desc: String, scenarios: List[Scenario]): Rule =
        Rule.Rule({
            title       = title,
            description = Some(desc),
            scenarios   = scenarios
        })

    pub def scenario(title: String, body: Unit -> Unit \ SpecCtx): Scenario =
        Scenario.Scenario({
            title       = title,
            description = None,
            tags        = Nil,
            body        = body
        })

    pub def scenarioDesc(title: String, desc: String, body: Unit -> Unit \ SpecCtx): Scenario =
        Scenario.Scenario({
            title       = title,
            description = Some(desc),
            tags        = Nil,
            body        = body
        })

    pub def withScenarioTag(t: String, sc: Scenario): Scenario = {
        let Scenario.Scenario(r) = sc;
        Scenario.Scenario({ tags = List.append(r#tags, t :: Nil) | r })
    }

    // --- Given / When / Then DSL ---

    pub def given(label: String, setup: Unit -> Unit \ SpecCtx): Unit \ SpecCtx = {
        setup();
        SpecCtx.recordStep(StepKind.Given, label, true, None)
    }

    pub def givenNote(label: String): Unit \ SpecCtx =
        SpecCtx.recordStep(StepKind.Given, label, true, None)

    pub def givenBearer(token: String): Unit \ SpecCtx = {
        SpecCtx.setBearer(token);
        SpecCtx.recordStep(StepKind.Given, "authenticated with Bearer token", true, None)
    }

    pub def givenHeader(name: String, value: String): Unit \ SpecCtx = {
        SpecCtx.setHeader(name, value);
        SpecCtx.recordStep(StepKind.Given, "header '${name}: ${value}'", true, None)
    }

    pub def givenFollowRedirects(enabled: Bool): Unit \ SpecCtx = {
        SpecCtx.setFollowRedirects(enabled);
        let state = if (enabled) "enabled" else "disabled";
        SpecCtx.recordStep(StepKind.Given, "redirect following ${state}", true, None)
    }

    pub def withBearer(token: String): Unit \ SpecCtx             = SpecCtx.setBearer(token)
    pub def withHeader(name: String, value: String): Unit \ SpecCtx = SpecCtx.setHeader(name, value)
    pub def clearHeaders(): Unit \ SpecCtx                         = SpecCtx.clearHeaders()
    pub def lastResponse(): Option[Response] \ SpecCtx             = SpecCtx.lastResponse()

    pub def send(req: Request): Response \ SpecCtx =
        SpecCtx.sendRequest(req)

    pub def whenRequest(label: String, req: Request): Response \ SpecCtx = {
        let res = SpecCtx.sendRequest(req);
        let code = Response.statusCode(res);
        let sig = "${Request.method(req)} ${Request.path(req)}";
        let detail = if (label == sig) "HTTP ${code}" else "${sig} -> HTTP ${code}";
        SpecCtx.recordStep(StepKind.When, label, true, Some(detail));
        res
    }

    pub def whenGet(path: String): Response \ SpecCtx =
        whenRequest("GET ${path}", Request.get(path))

    pub def whenDelete(path: String): Response \ SpecCtx =
        whenRequest("DELETE ${path}", Request.delete(path))

    pub def whenPostJson(path: String, payload: Json): Response \ SpecCtx = {
        let req = Request.post(path)
            |> Request.withHeader("Content-Type", "application/json")
            |> Request.withBody(Json.encode(payload));
        whenRequest("POST ${path}", req)
    }

    pub def whenPutJson(path: String, payload: Json): Response \ SpecCtx = {
        let req = Request.put(path)
            |> Request.withHeader("Content-Type", "application/json")
            |> Request.withBody(Json.encode(payload));
        whenRequest("PUT ${path}", req)
    }

    pub def whenPatchJson(path: String, payload: Json): Response \ SpecCtx = {
        let req = Request.patch(path)
            |> Request.withHeader("Content-Type", "application/json")
            |> Request.withBody(Json.encode(payload));
        whenRequest("PATCH ${path}", req)
    }

    pub def whenCall(ep: Endpoint[inp, out], input: inp): Response \ SpecCtx =
        whenCallWithParams(ep, Nil, input)

    pub def whenCallAs(label: String, ep: Endpoint[inp, out], input: inp): Response \ SpecCtx = {
        let req = Endpoint.toRequest(ep, Nil, input);
        whenRequest(label, req)
    }

    pub def whenCallWithParams(
        ep: Endpoint[inp, out],
        pathParams: List[(String, String)],
        input: inp
    ): Response \ SpecCtx = {
        let req = Endpoint.toRequest(ep, pathParams, input);
        let label = Endpoint.metaSummary(Endpoint.meta(ep));
        whenRequest(label, req)
    }

    // --- Assertions (`Then`) ---

    pub def thenCheck(label: String, ok: Bool, failureDetail: String): Unit \ SpecCtx =
        if (ok) SpecCtx.recordStep(StepKind.Then, label, true, None)
        else    SpecCtx.recordStep(StepKind.Then, label, false, Some(failureDetail))

    pub def thenStatus(expectedCode: Int32): Unit \ SpecCtx =
        match SpecCtx.lastResponse() {
            case None =>
                SpecCtx.recordStep(StepKind.Then, "response status is ${expectedCode}", false, Some("No HTTP request has been executed yet"))
            case Some(res) =>
                let actual = Response.statusCode(res);
                if (actual == expectedCode)
                    SpecCtx.recordStep(StepKind.Then, "response status is ${expectedCode}", true, None)
                else
                    SpecCtx.recordStep(
                        StepKind.Then,
                        "response status is ${expectedCode}",
                        false,
                        Some("Expected HTTP ${expectedCode}, got ${actual}. Body: ${previewBody(res)}")
                    )
        }

    pub def thenHeader(name: String, expectedValue: String): Unit \ SpecCtx =
        match SpecCtx.lastResponse() {
            case None =>
                SpecCtx.recordStep(StepKind.Then, "header '${name}' equals '${expectedValue}'", false, Some("No HTTP request has been executed yet"))
            case Some(res) =>
                match Response.header(name, res) {
                    case Some(actual) if actual == expectedValue =>
                        SpecCtx.recordStep(StepKind.Then, "header '${name}' equals '${expectedValue}'", true, None)
                    case Some(actual) =>
                        SpecCtx.recordStep(StepKind.Then, "header '${name}' equals '${expectedValue}'", false, Some("Got '${actual}'"))
                    case None =>
                        SpecCtx.recordStep(StepKind.Then, "header '${name}' equals '${expectedValue}'", false, Some("Header '${name}' was absent"))
                }
        }

    pub def thenBodyContains(substr: String): Unit \ SpecCtx =
        match SpecCtx.lastResponse() {
            case None =>
                SpecCtx.recordStep(StepKind.Then, "response body contains '${substr}'", false, Some("No HTTP request has been executed yet"))
            case Some(res) =>
                let body = Response.body(res);
                if (String.contains({substr = substr}, body))
                    SpecCtx.recordStep(StepKind.Then, "response body contains '${substr}'", true, None)
                else
                    SpecCtx.recordStep(
                        StepKind.Then,
                        "response body contains '${substr}'",
                        false,
                        Some("Body did not contain '${substr}'. Body: ${previewBody(res)}")
                    )
        }

    pub def thenBodyNotContains(substr: String): Unit \ SpecCtx =
        match SpecCtx.lastResponse() {
            case None =>
                SpecCtx.recordStep(StepKind.Then, "response body does not contain '${substr}'", false, Some("No HTTP request has been executed yet"))
            case Some(res) =>
                let body = Response.body(res);
                if (not String.contains({substr = substr}, body))
                    SpecCtx.recordStep(StepKind.Then, "response body does not contain '${substr}'", true, None)
                else
                    SpecCtx.recordStep(
                        StepKind.Then,
                        "response body does not contain '${substr}'",
                        false,
                        Some("Body unexpectedly contained '${substr}'. Body: ${previewBody(res)}")
                    )
        }

    pub def thenJsonField(field: String, expected: Json): Unit \ SpecCtx =
        match SpecCtx.lastResponse() {
            case None =>
                SpecCtx.recordStep(StepKind.Then, "JSON field '${field}' == ${Json.encode(expected)}", false, Some("No HTTP request has been executed yet"))
            case Some(res) =>
                match Json.parse(Response.body(res)) {
                    case Err(e) =>
                        SpecCtx.recordStep(StepKind.Then, "JSON field '${field}' == ${Json.encode(expected)}", false, Some("Invalid JSON: ${e}"))
                    case Ok(j) =>
                        match Json.getField(field, j) {
                            case Some(actual) if actual == expected =>
                                SpecCtx.recordStep(StepKind.Then, "JSON field '${field}' == ${Json.encode(expected)}", true, None)
                            case Some(actual) =>
                                SpecCtx.recordStep(
                                    StepKind.Then,
                                    "JSON field '${field}' == ${Json.encode(expected)}",
                                    false,
                                    Some("Expected ${Json.encode(expected)}, got ${Json.encode(actual)}")
                                )
                            case None =>
                                SpecCtx.recordStep(
                                    StepKind.Then,
                                    "JSON field '${field}' == ${Json.encode(expected)}",
                                    false,
                                    Some("Field '${field}' missing in ${previewBody(res)}")
                                )
                        }
                }
        }

    pub def thenBodyMatches(label: String, codec: Codec[a]): Unit \ SpecCtx =
        match SpecCtx.lastResponse() {
            case None =>
                SpecCtx.recordStep(StepKind.Then, label, false, Some("No HTTP request has been executed yet"))
            case Some(res) =>
                match Json.parse(Response.body(res)) {
                    case Err(e) =>
                        SpecCtx.recordStep(StepKind.Then, label, false, Some("Invalid JSON: ${e}"))
                    case Ok(j) =>
                        match Codec.decode(codec, j) {
                            case Ok(_) =>
                                SpecCtx.recordStep(StepKind.Then, label, true, None)
                            case Err(errs) =>
                                SpecCtx.recordStep(StepKind.Then, label, false, Some("Schema mismatch: ${ValidationErrors.summary(errs)}"))
                        }
                }
        }

    pub def thenResponseMatches(ep: Endpoint[inp, out]): Unit \ SpecCtx = {
        let m = Endpoint.meta(ep);
        let label = "response satisfies contract for ${Endpoint.metaKey(m)}";
        match SpecCtx.lastResponse() {
            case None =>
                SpecCtx.recordStep(StepKind.Then, label, false, Some("No HTTP request has been executed yet"))
            case Some(res) =>
                match Endpoint.decodeResponse(ep, res) {
                    case Ok(_)    => SpecCtx.recordStep(StepKind.Then, label, true, None)
                    case Err(msg) => SpecCtx.recordStep(StepKind.Then, label, false, Some(msg))
                }
        }
    }

    pub def thenEffect(domain: String, action: String): Unit \ SpecCtx = {
        let events = SpecCtx.traceEvents();
        let ok = SpecTrace.hasEffect(domain, action, events);
        let label = "effect ${domain}.${action} occurred";
        if (ok) SpecCtx.recordStep(StepKind.Then, label, true, None)
        else    SpecCtx.recordStep(StepKind.Then, label, false, Some("Effect ${domain}.${action} was never recorded. Observed: ${summarizeEffects(events)}"))
    }

    pub def thenEffectContaining(domain: String, action: String, detailSubstr: String): Unit \ SpecCtx = {
        let events = SpecCtx.traceEvents();
        let ok = SpecTrace.hasEffectContaining(domain, action, detailSubstr, events);
        let label = "effect ${domain}.${action} contains '${detailSubstr}'";
        if (ok) SpecCtx.recordStep(StepKind.Then, label, true, None)
        else    SpecCtx.recordStep(StepKind.Then, label, false, Some("No matching ${domain}.${action} containing '${detailSubstr}'. Observed: ${summarizeEffects(events)}"))
    }

    pub def thenNoEffect(domain: String, action: String): Unit \ SpecCtx = {
        let events = SpecCtx.traceEvents();
        let count = SpecTrace.countEffects(domain, action, events);
        let label = "effect ${domain}.${action} did NOT occur";
        if (count == 0) SpecCtx.recordStep(StepKind.Then, label, true, None)
        else            SpecCtx.recordStep(StepKind.Then, label, false, Some("Expected 0 occurrences of ${domain}.${action}, observed ${count}"))
    }

    pub def thenEffectCount(domain: String, action: String, expectedCount: Int32): Unit \ SpecCtx = {
        let events = SpecCtx.traceEvents();
        let actual = SpecTrace.countEffects(domain, action, events);
        let label = "effect ${domain}.${action} occurred ${expectedCount} time(s)";
        if (actual == expectedCount) SpecCtx.recordStep(StepKind.Then, label, true, None)
        else                         SpecCtx.recordStep(StepKind.Then, label, false, Some("Expected ${expectedCount}, observed ${actual}"))
    }

    ///
    /// Automatically exercises every synthesized invalid payload from `ep`'s input `Codec`
    /// through the active scenario session and verifies every one is rejected with HTTP 400 or 422.
    ///
    pub def thenInvalidPayloadsRejected(
        ep: Endpoint[inp, out],
        pathParams: List[(String, String)]
    ): Unit \ SpecCtx = {
        let m = Endpoint.meta(ep);
        let resolved = Endpoint.resolvePath(Endpoint.metaPattern(m), pathParams);
        let invalids = Endpoint.metaInvalidPayloads(m);
        let failures = List.filterMap(match (reason, badJson) -> {
            let req = Request.make(Endpoint.metaMethod(m), resolved)
                |> Request.withHeader("Content-Type", "application/json")
                |> Request.withBody(Json.encode(badJson));
            let res = SpecCtx.sendRequest(req);
            let code = Response.statusCode(res);
            if (code == 400 or code == 422) None
            else Some("[${reason}] -> HTTP ${code}")
        }, invalids);
        let count = List.length(invalids);
        let label = "all ${count} synthesized invalid payload(s) for ${Endpoint.metaKey(m)} rejected (400/422)";
        if (List.isEmpty(failures))
            SpecCtx.recordStep(StepKind.Then, label, true, None)
        else
            SpecCtx.recordStep(StepKind.Then, label, false, Some("Unexpectedly accepted: " + String.intercalate(", ", failures)))
    }

    // --- Runners ---

    ///
    /// Executes a single `Scenario` against `app`, discharging `SpecTrace` into the
    /// scenario's recorded timeline.
    ///
    pub def executeScenario(app: App[ef], sc: Scenario): ScenarioReport \ (ef - SpecTrace) =
        region rc {
            let Scenario.Scenario(sr) = sc;
            let session = TestSession.make(rc);
            let stepsRef: Ref[List[StepResult], rc] = Ref.fresh(rc, Nil);
            let traceRef: Ref[List[TraceEvent], rc] = Ref.fresh(rc, Nil);
            let lastResRef: Ref[Option[Response], rc] = Ref.fresh(rc, None);

            run {
                (sr#body)()
            } with handler SpecCtx {
                def recordStep(kind, label, passed, detail, k) = {
                    let step = StepResult.StepResult({
                        kind   = kind,
                        label  = label,
                        passed = passed,
                        detail = detail
                    });
                    Ref.transform(xs -> step :: xs, stepsRef);
                    k()
                }
                def sendRequest(req, k) = {
                    let reqPreview = {
                        let b = Request.body(req);
                        if (String.isEmpty(b)) None else Some(truncate(240, b))
                    };
                    let innerRef: Ref[List[TraceEvent], rc] = Ref.fresh(rc, Nil);
                    let res = SpecTrace.runInto(innerRef, () -> TestSession.send(req, app, session));
                    let innerEvents = List.reverse(Ref.get(innerRef));
                    let resPreview = {
                        let b = Response.body(res);
                        if (String.isEmpty(b)) None else Some(truncate(240, b))
                    };
                    let httpEv = TraceEvent.HttpExchange({
                        method     = Request.method(req),
                        path       = Request.path(req),
                        status     = Response.statusCode(res),
                        reqPreview = reqPreview,
                        resPreview = resPreview,
                        effects    = SpecTrace.effectCalls(innerEvents)
                    });
                    Ref.transform(xs -> httpEv :: xs, traceRef);
                    Ref.put(Some(res), lastResRef);
                    k(res)
                }
                def lastResponse(k) = k(Ref.get(lastResRef))
                def setHeader(name, value, k) = {
                    let _ = TestSession.withHeader(name, value, session);
                    k()
                }
                def setBearer(token, k) = {
                    let _ = TestSession.withBearer(token, session);
                    k()
                }
                def clearHeaders(k) = {
                    TestSession.clearHeaders(session);
                    k()
                }
                def setFollowRedirects(enabled, k) = {
                    let _ = TestSession.withFollowRedirects(enabled, session);
                    k()
                }
                def traceEvents(k) = k(List.reverse(Ref.get(traceRef)))
                def emitTrace(ev, k) = {
                    Ref.transform(xs -> ev :: xs, traceRef);
                    k()
                }
            };

            let steps = List.reverse(Ref.get(stepsRef));
            let trace = List.reverse(Ref.get(traceRef));
            let failedSteps = List.filter(s -> { let StepResult.StepResult(r) = s; not r#passed }, steps);
            let passed = List.isEmpty(failedSteps);
            let failureSummary = if (passed) None else {
                let msgs = List.map(s -> {
                    let StepResult.StepResult(r) = s;
                    match r#detail {
                        case Some(d) => "${r#kind} ${r#label}: ${d}"
                        case None    => "${r#kind} ${r#label}"
                    }
                }, failedSteps);
                Some(String.intercalate(" | ", msgs))
            };
            ScenarioReport.ScenarioReport({
                title          = sr#title,
                description    = sr#description,
                tags           = sr#tags,
                passed         = passed,
                steps          = steps,
                trace          = trace,
                failureSummary = failureSummary
            })
        }

    ///
    /// Executes an entire `Spec` suite against a shared `app: App[ef]`, capturing
    /// HTTP exchanges, algebraic effect traces, and automatic endpoint coverage.
    ///
    pub def execute(app: App[ef], spec: Spec): SpecReport \ (ef - SpecTrace) =
        executeIsolated(execOne -> execOne(), app, spec)

    ///
    /// Executes an entire `Spec` suite against a completely pure `App[{}]`.
    ///
    pub def executePure(app: App[{}], spec: Spec): SpecReport = {
        let tracedApp: App[SpecTrace] = req -> checked_ecast(app(req));
        execute(tracedApp, spec)
    }

    ///
    /// Executes each `Scenario` inside a fresh `harness` invocation (e.g. fresh in-memory
    /// domain store, `JobStore`, `Clock`, or SQLite in-memory DB) so scenarios never leak
    /// state into each other while remaining 100% pure when `harness` discharges all effects.
    ///
    pub def executeIsolated(
        harness: (Unit -> ScenarioReport \ (ef1 - SpecTrace)) -> ScenarioReport \ ef2,
        app: App[ef1],
        spec: Spec
    ): SpecReport \ ef2 = {
        let Spec.Spec(sr) = spec;
        let featureReports = List.map(f -> {
            let Feature.Feature(fr) = f;
            let ruleReports = List.map(ru -> {
                let Rule.Rule(rr) = ru;
                let scReports = List.map(sc -> harness(() -> executeScenario(app, sc)), rr#scenarios);
                let rulePassed = List.forAll(r -> { let ScenarioReport.ScenarioReport(x) = r; x#passed }, scReports);
                RuleReport.RuleReport({
                    title       = rr#title,
                    description = rr#description,
                    passed      = rulePassed,
                    scenarios   = scReports
                })
            }, fr#rules);
            let featPassed = List.forAll(r -> { let RuleReport.RuleReport(x) = r; x#passed }, ruleReports);
            FeatureReport.FeatureReport({
                title       = fr#title,
                description = fr#description,
                tags        = fr#tags,
                passed      = featPassed,
                rules       = ruleReports
            })
        }, sr#features);
        buildSpecReport(sr#title, sr#version, sr#description, sr#endpoints, featureReports)
    }

    def buildSpecReport(
        title: String,
        version: String,
        desc: Option[String],
        endpoints: List[EndpointMeta],
        features: List[FeatureReport]
    ): SpecReport = {
        let allScenarios = allScenarioReports(features);
        let totalScenarios = List.length(allScenarios);
        let passedScenarios = List.count(r -> { let ScenarioReport.ScenarioReport(x) = r; x#passed }, allScenarios);
        let failedScenarios = totalScenarios - passedScenarios;

        let allSteps = List.flatMap(r -> { let ScenarioReport.ScenarioReport(x) = r; x#steps }, allScenarios);
        let totalSteps = List.length(allSteps);
        let passedSteps = List.count(s -> { let StepResult.StepResult(x) = s; x#passed }, allSteps);
        let failedSteps = totalSteps - passedSteps;

        let coverage = List.map(em -> {
            let covering = List.filterMap(sc -> {
                let ScenarioReport.ScenarioReport(x) = sc;
                let exchanges = SpecTrace.httpExchanges(x#trace);
                let hit = List.exists(match (m, p, _) -> Endpoint.matchesRequest(m, p, em), exchanges);
                if (hit) Some(x#title) else None
            }, allScenarios);
            EndpointCoverage.EndpointCoverage({
                endpoint  = em,
                covered   = not List.isEmpty(covering),
                scenarios = covering
            })
        }, endpoints);

        SpecReport.SpecReport({
            title           = title,
            version         = version,
            description     = desc,
            features        = features,
            coverage        = coverage,
            totalScenarios  = totalScenarios,
            passedScenarios = passedScenarios,
            failedScenarios = failedScenarios,
            totalSteps      = totalSteps,
            passedSteps     = passedSteps,
            failedSteps     = failedSteps
        })
    }

    // --- Test Assertions ---

    ///
    /// Asserts that every scenario in `report` passed, failing with a detailed breakdown otherwise.
    ///
    pub def assertAll(report: SpecReport): Unit \ Assert = {
        let SpecReport.SpecReport(r) = report;
        if (r#failedScenarios == 0)
            ()
        else {
            let failures = allScenarioReports(r#features)
                |> List.filterMap(sc -> {
                    let ScenarioReport.ScenarioReport(x) = sc;
                    if (x#passed) None
                    else Some("  - ${x#title}: ${Option.getWithDefault("failed", x#failureSummary)}")
                })
                |> String.intercalate("\n");
            Assert.fail("Spec '${r#title}' failed (${r#failedScenarios}/${r#totalScenarios} scenarios failed):\n${failures}")
        }
    }

    ///
    /// Asserts that 100% of registered endpoints in `report` were exercised by at least one scenario.
    ///
    pub def assertFullCoverage(report: SpecReport): Unit \ Assert = {
        let SpecReport.SpecReport(r) = report;
        let uncovered = List.filterMap(c -> {
            let EndpointCoverage.EndpointCoverage(x) = c;
            if (x#covered) None else Some(Endpoint.metaKey(x#endpoint))
        }, r#coverage);
        if (List.isEmpty(uncovered))
            ()
        else
            Assert.fail(
                "Spec '${r#title}' has uncovered endpoint(s): " + String.intercalate(", ", uncovered)
            )
    }

    ///
    /// Returns endpoint coverage percentage (`0..100`). Returns `100` when no endpoints are attached.
    ///
    pub def coveragePercent(report: SpecReport): Int32 = {
        let SpecReport.SpecReport(r) = report;
        let total = List.length(r#coverage);
        if (total == 0) 100
        else {
            let covered = List.count(c -> { let EndpointCoverage.EndpointCoverage(x) = c; x#covered }, r#coverage);
            (covered * 100) / total
        }
    }

    pub def isPassing(report: SpecReport): Bool = {
        let SpecReport.SpecReport(r) = report;
        r#failedScenarios == 0
    }

    // --- Living Documentation Exporters (Markdown + JSON) ---

    ///
    /// Renders a complete living Markdown specification document including summary metrics,
    /// endpoint coverage table, Given/When/Then steps, and Mermaid sequence diagrams for
    /// every scenario's captured HTTP + effect trace.
    ///
    pub def toMarkdown(report: SpecReport): String = region rc {
        let SpecReport.SpecReport(r) = report;
        let sb = StringBuilder.empty(rc);
        StringBuilder.appendLine("# ${r#title} (v${r#version})", sb);
        StringBuilder.appendLine("", sb);
        match r#description {
            case Some(d) =>
                StringBuilder.appendLine(d, sb);
                StringBuilder.appendLine("", sb)
            case None => ()
        };
        let statusLabel = if (r#failedScenarios == 0) "PASSING" else "FAILING";
        StringBuilder.appendLine(
            "**Status:** ${statusLabel} | **Scenarios:** ${r#passedScenarios}/${r#totalScenarios} passed | **Steps:** ${r#passedSteps}/${r#totalSteps} passed | **Endpoint Coverage:** ${coveragePercent(report)}%",
            sb
        );
        StringBuilder.appendLine("", sb);

        if (not List.isEmpty(r#coverage)) {
            StringBuilder.appendLine("## Endpoint Coverage", sb);
            StringBuilder.appendLine("", sb);
            StringBuilder.appendLine("| Method | Path | Auth | Covered | Scenarios |", sb);
            StringBuilder.appendLine("|---|---|---|---|---|", sb);
            List.forEach(c -> {
                let EndpointCoverage.EndpointCoverage(x) = c;
                let badge = if (x#covered) "YES" else "NO";
                let scList = if (List.isEmpty(x#scenarios)) "-" else String.intercalate(", ", x#scenarios);
                StringBuilder.appendLine(
                    "| `${Endpoint.metaMethod(x#endpoint)}` | `${Endpoint.metaPattern(x#endpoint)}` | ${Endpoint.metaAuth(x#endpoint)} | ${badge} | ${scList} |",
                    sb
                )
            }, r#coverage);
            StringBuilder.appendLine("", sb)
        } else ();

        List.forEach(f -> {
            let FeatureReport.FeatureReport(fr) = f;
            StringBuilder.appendLine("## Feature: ${fr#title}", sb);
            StringBuilder.appendLine("", sb);
            match fr#description {
                case Some(d) =>
                    StringBuilder.appendLine(d, sb);
                    StringBuilder.appendLine("", sb)
                case None => ()
            };
            List.forEach(ru -> {
                let RuleReport.RuleReport(rr) = ru;
                if (rr#title != "Default") {
                    StringBuilder.appendLine("### Rule: ${rr#title}", sb);
                    StringBuilder.appendLine("", sb)
                } else ();
                List.forEach(sc -> {
                    let ScenarioReport.ScenarioReport(sr) = sc;
                    let mark = if (sr#passed) "[PASS]" else "[FAIL]";
                    StringBuilder.appendLine("#### ${mark} ${sr#title}", sb);
                    StringBuilder.appendLine("", sb);
                    List.forEach(st -> {
                        let StepResult.StepResult(x) = st;
                        let icon = if (x#passed) "[x]" else "[ ]";
                        let suffix = match x#detail {
                            case Some(d) => " — `${d}`"
                            case None    => ""
                        };
                        StringBuilder.appendLine("- ${icon} **${x#kind}** ${x#label}${suffix}", sb)
                    }, sr#steps);
                    StringBuilder.appendLine("", sb);
                    if (not List.isEmpty(sr#trace)) {
                        StringBuilder.appendLine("```mermaid", sb);
                        StringBuilder.appendString(SpecTrace.toMermaid(sr#trace), sb);
                        StringBuilder.appendLine("```", sb);
                        StringBuilder.appendLine("", sb)
                    } else ()
                }, rr#scenarios)
            }, fr#rules)
        }, r#features);

        StringBuilder.toString(sb)
    }

    ///
    /// Serializes a `SpecReport` into machine-readable JSON for CI snapshots and tooling.
    ///
    pub def toJson(report: SpecReport): Json = {
        let SpecReport.SpecReport(r) = report;
        let featuresJson = List.map(featureReportToJson, r#features);
        let covJson = List.map(c -> {
            let EndpointCoverage.EndpointCoverage(x) = c;
            Json.obj(
                ("method",    Json.str("${Endpoint.metaMethod(x#endpoint)}")) ::
                ("pattern",   Json.str(Endpoint.metaPattern(x#endpoint))) ::
                ("summary",   Json.str(Endpoint.metaSummary(x#endpoint))) ::
                ("covered",   Json.bool(x#covered)) ::
                ("scenarios", Json.arr(List.map(Json.str, x#scenarios))) ::
                Nil
            )
        }, r#coverage);
        Json.obj(
            ("title",           Json.str(r#title)) ::
            ("version",         Json.str(r#version)) ::
            ("passed",          Json.bool(r#failedScenarios == 0)) ::
            ("totalScenarios",  Json.int(r#totalScenarios)) ::
            ("passedScenarios", Json.int(r#passedScenarios)) ::
            ("failedScenarios", Json.int(r#failedScenarios)) ::
            ("totalSteps",      Json.int(r#totalSteps)) ::
            ("passedSteps",     Json.int(r#passedSteps)) ::
            ("failedSteps",     Json.int(r#failedSteps)) ::
            ("coveragePercent", Json.int(coveragePercent(report))) ::
            ("coverage",        Json.arr(covJson)) ::
            ("features",        Json.arr(featuresJson)) ::
            Nil
        )
    }

    def featureReportToJson(f: FeatureReport): Json = {
        let FeatureReport.FeatureReport(fr) = f;
        Json.obj(
            ("title",  Json.str(fr#title)) ::
            ("passed", Json.bool(fr#passed)) ::
            ("tags",   Json.arr(List.map(Json.str, fr#tags))) ::
            ("rules",  Json.arr(List.map(ruleReportToJson, fr#rules))) ::
            Nil
        )
    }

    def ruleReportToJson(ru: RuleReport): Json = {
        let RuleReport.RuleReport(rr) = ru;
        Json.obj(
            ("title",     Json.str(rr#title)) ::
            ("passed",    Json.bool(rr#passed)) ::
            ("scenarios", Json.arr(List.map(scenarioReportToJson, rr#scenarios))) ::
            Nil
        )
    }

    def scenarioReportToJson(sc: ScenarioReport): Json = {
        let ScenarioReport.ScenarioReport(sr) = sc;
        let stepsJson = List.map(st -> {
            let StepResult.StepResult(x) = st;
            let base =
                ("kind",   Json.str("${x#kind}")) ::
                ("label",  Json.str(x#label)) ::
                ("passed", Json.bool(x#passed)) ::
                Nil;
            let withDetail = match x#detail {
                case Some(d) => List.append(base, ("detail", Json.str(d)) :: Nil)
                case None    => base
            };
            Json.obj(withDetail)
        }, sr#steps);
        Json.obj(
            ("title",  Json.str(sr#title)) ::
            ("passed", Json.bool(sr#passed)) ::
            ("tags",   Json.arr(List.map(Json.str, sr#tags))) ::
            ("steps",  Json.arr(stepsJson)) ::
            ("trace",  Json.arr(List.map(SpecTrace.eventToJson, sr#trace))) ::
            Nil
        )
    }

    // --- Report Accessors (used by SpecUi & custom reporters) ---

    pub def reportTitle(r: SpecReport): String                     = let SpecReport.SpecReport(x) = r; x#title
    pub def reportVersion(r: SpecReport): String                   = let SpecReport.SpecReport(x) = r; x#version
    pub def reportDescription(r: SpecReport): Option[String]       = let SpecReport.SpecReport(x) = r; x#description
    pub def reportFeatures(r: SpecReport): List[FeatureReport]     = let SpecReport.SpecReport(x) = r; x#features
    pub def reportCoverage(r: SpecReport): List[EndpointCoverage]  = let SpecReport.SpecReport(x) = r; x#coverage
    pub def reportTotalScenarios(r: SpecReport): Int32             = let SpecReport.SpecReport(x) = r; x#totalScenarios
    pub def reportPassedScenarios(r: SpecReport): Int32            = let SpecReport.SpecReport(x) = r; x#passedScenarios
    pub def reportFailedScenarios(r: SpecReport): Int32            = let SpecReport.SpecReport(x) = r; x#failedScenarios
    pub def reportTotalSteps(r: SpecReport): Int32                 = let SpecReport.SpecReport(x) = r; x#totalSteps
    pub def reportPassedSteps(r: SpecReport): Int32                = let SpecReport.SpecReport(x) = r; x#passedSteps
    pub def reportFailedSteps(r: SpecReport): Int32                = let SpecReport.SpecReport(x) = r; x#failedSteps

    // --- Internal Helpers ---

    def allScenarioReports(features: List[FeatureReport]): List[ScenarioReport] =
        List.flatMap(f -> {
            let FeatureReport.FeatureReport(fr) = f;
            List.flatMap(ru -> {
                let RuleReport.RuleReport(rr) = ru;
                rr#scenarios
            }, fr#rules)
        }, features)

    def summarizeEffects(events: List[TraceEvent]): String = {
        let effs = SpecTrace.effectCalls(events);
        if (List.isEmpty(effs)) "(none)"
        else List.map(match (d, a, det) -> "${d}.${a}(${det})", effs) |> String.intercalate(", ")
    }

    def previewBody(res: Response): String =
        truncate(180, Response.body(res))

    def truncate(maxLen: Int32, s: String): String =
        if (String.length(s) <= maxLen) s
        else String.sliceLeft({end = maxLen}, s) + "..."

}
