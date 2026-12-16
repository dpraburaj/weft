pub mod Weft.ContractRouter {
    use Weft.App
    use Weft.Codec
    use Weft.Codec.SchemaMeta
    use Weft.ContractRouter
    use Weft.ContractRouter.FuzzConfig
    use Weft.ContractRouter.FuzzSummary
    use Weft.Endpoint
    use Weft.Endpoint.AuthSpec
    use Weft.Endpoint.EndpointMeta
    use Weft.Handler
    use Weft.HttpError
    use Weft.OpenApi
    use Weft.Req
    use Weft.Request
    use Weft.Res
    use Weft.Response
    use Weft.Router
    use Weft.Status
    use Weft.ValidationError

    ///
    /// Single-source-of-truth router pairing a `Weft.Router[ef]` with its declared
    /// `List[EndpointMeta]` contracts. Registering an endpoint via `ContractRouter.implement`
    /// simultaneously wires runtime routing, validation, OpenAPI 3.1 generation, `Weft.Spec`
    /// coverage tracking, generative boundary fuzzing (`ContractRouter.fuzz`), and `Weft.SpecUi`.
    ///
    pub enum ContractRouter[ef: Eff] {
        case ContractRouter({
            router    = Router[ef],
            endpoints = List[EndpointMeta]
        })
    }

    ///
    /// Configuration for generative & boundary contract fuzzing (`ContractRouter.fuzz` /
    /// `ContractRouter.assertContracts`).
    ///
    pub enum FuzzConfig {
        case FuzzConfig({
            seed               = Int64,
            samplesPerEndpoint = Int32,
            authHeaders        = List[(String, String)],
            pathParams         = List[(String, String)],
            checkAuthGuards    = Bool
        })
    }

    ///
    /// Summary of generative & boundary contract checks executed across a `ContractRouter`.
    ///
    pub enum FuzzSummary {
        case FuzzSummary({
            endpointsChecked = Int32,
            authChecks       = Int32,
            negativeChecks   = Int32,
            validSamples     = Int32,
            totalRequests    = Int32,
            failures         = List[String]
        })
    }

    // --- FuzzConfig Builders ---

    pub def defaultFuzzConfig(): FuzzConfig =
        FuzzConfig.FuzzConfig({
            seed               = 42i64,
            samplesPerEndpoint = 10,
            authHeaders        = Nil,
            pathParams         = Nil,
            checkAuthGuards    = true
        })

    pub def withFuzzSeed(seed: Int64, cfg: FuzzConfig): FuzzConfig = {
        let FuzzConfig.FuzzConfig(r) = cfg;
        FuzzConfig.FuzzConfig({ seed = seed | r })
    }

    pub def withFuzzSamples(count: Int32, cfg: FuzzConfig): FuzzConfig = {
        let FuzzConfig.FuzzConfig(r) = cfg;
        FuzzConfig.FuzzConfig({ samplesPerEndpoint = Int32.max(1, count) | r })
    }

    pub def withFuzzBearer(token: String, cfg: FuzzConfig): FuzzConfig =
        withFuzzHeader("Authorization", "Bearer ${token}", cfg)

    pub def withFuzzHeader(name: String, value: String, cfg: FuzzConfig): FuzzConfig = {
        let FuzzConfig.FuzzConfig(r) = cfg;
        FuzzConfig.FuzzConfig({ authHeaders = List.append(r#authHeaders, (name, value) :: Nil) | r })
    }

    pub def withFuzzPathParam(name: String, value: String, cfg: FuzzConfig): FuzzConfig = {
        let FuzzConfig.FuzzConfig(r) = cfg;
        FuzzConfig.FuzzConfig({ pathParams = List.append(r#pathParams, (name, value) :: Nil) | r })
    }

    pub def withAuthGuardChecks(enabled: Bool, cfg: FuzzConfig): FuzzConfig = {
        let FuzzConfig.FuzzConfig(r) = cfg;
        FuzzConfig.FuzzConfig({ checkAuthGuards = enabled | r })
    }

    // --- Core Router Builders ---

    pub def empty(): ContractRouter[{}] =
        ContractRouter.ContractRouter({
            router    = Router.empty(),
            endpoints = Nil
        })

    pub def implement(
        ep: Endpoint[inp, out],
        h: inp -> out \ ef1,
        cr: ContractRouter[ef2]
    ): ContractRouter[ef1 + ef2 + {Req, HttpError, ValidationError}] = {
        let ContractRouter.ContractRouter(r) = cr;
        let nextRouter = Endpoint.mount(ep, h, r#router);
        let nextEndpoints = List.append(r#endpoints, Endpoint.meta(ep) :: Nil);
        ContractRouter.ContractRouter({
            router    = nextRouter,
            endpoints = nextEndpoints
        })
    }

    pub def withMiddleware(
        mw: Handler[ef1] -> Handler[ef2],
        cr: ContractRouter[ef1]
    ): ContractRouter[ef2] = {
        let ContractRouter.ContractRouter(r) = cr;
        ContractRouter.ContractRouter({
            router    = Router.withMiddleware(mw, r#router),
            endpoints = r#endpoints
        })
    }

    pub def prefix(p: String, cr: ContractRouter[ef]): ContractRouter[ef] = {
        let ContractRouter.ContractRouter(r) = cr;
        ContractRouter.ContractRouter({
            router    = Router.prefix(p, r#router),
            endpoints = List.map(Endpoint.prefixMeta(p), r#endpoints)
        })
    }

    pub def merge(other: ContractRouter[ef2], base: ContractRouter[ef1]): ContractRouter[ef1 + ef2] = {
        let ContractRouter.ContractRouter(r1) = base;
        let ContractRouter.ContractRouter(r2) = other;
        ContractRouter.ContractRouter({
            router    = Router.merge(r2#router, r1#router),
            endpoints = List.append(r1#endpoints, r2#endpoints)
        })
    }

    pub def scope(p: String, sub: ContractRouter[ef2], base: ContractRouter[ef1]): ContractRouter[ef1 + ef2] =
        merge(prefix(p, sub), base)

    pub def mountRouter(raw: Router[ef2], cr: ContractRouter[ef1]): ContractRouter[ef1 + ef2] = {
        let ContractRouter.ContractRouter(r) = cr;
        ContractRouter.ContractRouter({
            router    = Router.merge(raw, r#router),
            endpoints = List.append(r#endpoints, Router.endpoints(raw))
        })
    }

    pub def router(cr: ContractRouter[ef]): Router[ef] = {
        let ContractRouter.ContractRouter(r) = cr;
        r#router
    }

    pub def endpoints(cr: ContractRouter[ef]): List[EndpointMeta] = {
        let ContractRouter.ContractRouter(r) = cr;
        r#endpoints
    }

    pub def schemas(cr: ContractRouter[ef]): List[SchemaMeta] =
        collectSchemas(endpoints(cr))

    pub def collectSchemas(eps: List[EndpointMeta]): List[SchemaMeta] = {
        let rawSchemas = List.flatMap(em -> {
            let reqList = match Endpoint.metaRequestSchema(em) {
                case Some(sm) if Codec.metaName(sm) != "Anonymous" => sm :: Nil
                case _                                             => Nil
            };
            let resList = match Endpoint.metaResponseSchema(em) {
                case Some(sm) if Codec.metaName(sm) != "Anonymous" => sm :: Nil
                case _                                             => Nil
            };
            List.append(reqList, resList)
        }, eps);
        dedupSchemas(rawSchemas, Set.empty(), Nil)
    }

    def dedupSchemas(xs: List[SchemaMeta], seen: Set[String], acc: List[SchemaMeta]): List[SchemaMeta] =
        match xs {
            case Nil => List.reverse(acc)
            case sm :: rest =>
                let n = Codec.metaName(sm);
                if (Set.memberOf(n, seen))
                    dedupSchemas(rest, seen, acc)
                else
                    dedupSchemas(rest, Set.insert(n, seen), sm :: acc)
        }

    pub def toApp(cr: ContractRouter[ef]): App[(ef - Req - Res) + HttpError] =
        Router.toApp(router(cr))

    pub def toOpenApi(title: String, version: String, cr: ContractRouter[ef]): OpenApi =
        Endpoint.toOpenApi(title, version, endpoints(cr))

    // --- Generative & Boundary Contract Fuzzing ---

    ///
    /// Executes automated boundary & generative contract fuzzing across every endpoint in `cr`
    /// using `sendReq` (e.g. `req -> app(req)` or `req -> TestSession.send(req, app, sess)`):
    /// 1. **Auth guard check**: non-public endpoints reject anonymous requests (`401`/`403`/`302`/`303`).
    /// 2. **Negative boundary check**: malformed & Codec-derived invalid payloads return `400` or `422`.
    /// 3. **Generative property check**: `samplesPerEndpoint` random valid payloads never return `5xx`,
    ///    and every success-status response validates against the declared output `Codec` / media contract.
    ///
    pub def fuzzWith(
        cfg: FuzzConfig,
        sendReq: Request -> Response \ ef,
        cr: ContractRouter[efCr]
    ): FuzzSummary \ ef = region rc {
        let FuzzConfig.FuzzConfig(c) = cfg;
        let authCount = Ref.fresh(rc, 0);
        let negCount = Ref.fresh(rc, 0);
        let validCount = Ref.fresh(rc, 0);
        let failures = Ref.fresh(rc, Nil);

        let attachAuth = req ->
            List.foldLeft((acc, pair) -> {
                let (hn, hv) = pair;
                Request.withHeader(hn, hv, acc)
            }, req, c#authHeaders);

        List.forEach(match (epIdx, em) -> {
            let epKey = Endpoint.metaKey(em);
            let epSeed = Codec.mixSeed(c#seed, Int32.toInt64(epIdx + 1));

            // 1. Auth boundary check on protected endpoints
            if (c#checkAuthGuards and Endpoint.metaAuth(em) != AuthSpec.Public) {
                let anonReq = Endpoint.sampleMetaRequest(epSeed, c#pathParams, em);
                let anonRes = sendReq(anonReq);
                let code = Response.statusCode(anonRes);
                Ref.transform(n -> n + 1, authCount);
                if (code == 401 or code == 403 or code == 302 or code == 303)
                    ()
                else
                    Ref.transform(xs ->
                        "${epKey} [auth-guard]: expected 401/403/302/303 for unauthenticated request, got HTTP ${code}" :: xs,
                        failures
                    )
            } else ();

            // 2. Negative / malformed boundary payloads
            List.forEach(match (badLabel, badReq) -> {
                let authedBad = attachAuth(badReq);
                let res = sendReq(authedBad);
                let code = Response.statusCode(res);
                Ref.transform(n -> n + 1, negCount);
                if (code == 400 or code == 422)
                    ()
                else
                    Ref.transform(xs ->
                        "${epKey} [negative: ${badLabel}]: expected HTTP 400 or 422, got HTTP ${code}" :: xs,
                        failures
                    )
            }, Endpoint.invalidMetaRequests(c#pathParams, em));

            // 3. Generative valid payloads: no 5xx + output contract round-trip on declared success status
            let expectedSuccessCode = Status.code(Endpoint.metaResponseStatus(em));
            List.forEach(sampleIdx -> {
                let sSeed = Codec.mixSeed(epSeed, Int32.toInt64(sampleIdx + 100));
                let validReq = attachAuth(Endpoint.sampleMetaRequest(sSeed, c#pathParams, em));
                let res = sendReq(validReq);
                let code = Response.statusCode(res);
                Ref.transform(n -> n + 1, validCount);
                if (code >= 500)
                    Ref.transform(xs ->
                        "${epKey} [sample #${sampleIdx + 1}]: returned server error HTTP ${code}. Body: ${Response.body(res)}" :: xs,
                        failures
                    )
                else if (code == expectedSuccessCode)
                    match Endpoint.verifyMetaResponse(em, res) {
                        case Ok(())   => ()
                        case Err(err) =>
                            Ref.transform(xs ->
                                "${epKey} [sample #${sampleIdx + 1} output contract]: ${err}" :: xs,
                                failures
                            )
                    }
                else ()
            }, List.range(0, c#samplesPerEndpoint))
        }, List.zipWithIndex(endpoints(cr)));

        let aCnt = Ref.get(authCount);
        let nCnt = Ref.get(negCount);
        let vCnt = Ref.get(validCount);
        FuzzSummary.FuzzSummary({
            endpointsChecked = List.length(endpoints(cr)),
            authChecks       = aCnt,
            negativeChecks   = nCnt,
            validSamples     = vCnt,
            totalRequests    = aCnt + nCnt + vCnt,
            failures         = List.reverse(Ref.get(failures))
        })
    }

    ///
    /// Runs generative & boundary contract fuzzing directly against `app`.
    ///
    pub def fuzz(cfg: FuzzConfig, app: App[ef], cr: ContractRouter[efCr]): FuzzSummary \ ef =
        fuzzWith(cfg, app, cr)

    ///
    /// Runs generative & boundary contract fuzzing against `app` and fails `Assert` if any
    /// auth guard, negative boundary, 5xx, or response output codec violation is detected.
    ///
    pub def assertContracts(cfg: FuzzConfig, app: App[ef], cr: ContractRouter[efCr]): FuzzSummary \ ef + Assert = {
        let summary = fuzz(cfg, app, cr);
        let FuzzSummary.FuzzSummary(s) = summary;
        if (List.isEmpty(s#failures))
            summary
        else {
            let details = String.intercalate("\n  - ", s#failures);
            Assert.fail("ContractRouter fuzzing detected ${List.length(s#failures)} violation(s) across ${s#totalRequests} requests:\n  - ${details}");
            summary
        }
    }

    pub def fuzzPassed(s: FuzzSummary): Bool          = let FuzzSummary.FuzzSummary(r) = s; List.isEmpty(r#failures)
    pub def fuzzEndpointsChecked(s: FuzzSummary): Int32 = let FuzzSummary.FuzzSummary(r) = s; r#endpointsChecked
    pub def fuzzAuthChecks(s: FuzzSummary): Int32     = let FuzzSummary.FuzzSummary(r) = s; r#authChecks
    pub def fuzzNegativeChecks(s: FuzzSummary): Int32 = let FuzzSummary.FuzzSummary(r) = s; r#negativeChecks
    pub def fuzzValidSamples(s: FuzzSummary): Int32   = let FuzzSummary.FuzzSummary(r) = s; r#validSamples
    pub def fuzzTotalRequests(s: FuzzSummary): Int32  = let FuzzSummary.FuzzSummary(r) = s; r#totalRequests
    pub def fuzzFailures(s: FuzzSummary): List[String] = let FuzzSummary.FuzzSummary(r) = s; r#failures

}
