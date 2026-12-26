pub mod Weft.ContractFuzz {
    use Util.Json
    use Weft.App
    use Weft.Codec
    use Weft.ContractFuzz.FuzzConfig
    use Weft.ContractFuzz.FuzzSummary
    use Weft.Endpoint
    use Weft.Endpoint.AuthSpec
    use Weft.Endpoint.EndpointMeta
    use Weft.JobContract
    use Weft.JobContract.JobContractMeta
    use Weft.JobWorker
    use Weft.JobWorker.Registry
    use Weft.PubSub
    use Weft.PubSub.Topic
    use Weft.Request
    use Weft.Response
    use Weft.Router
    use Weft.Status
    use Weft.ValidationError

    ///
    /// Configuration for generative & boundary contract fuzzing (`ContractFuzz.fuzz` /
    /// `ContractFuzz.assertContracts`).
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
    /// Summary of generative & boundary contract checks executed across a `Router` or
    /// `List[EndpointMeta]`.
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

    pub def defaultConfig(): FuzzConfig =
        FuzzConfig.FuzzConfig({
            seed               = 42i64,
            samplesPerEndpoint = 10,
            authHeaders        = Nil,
            pathParams         = Nil,
            checkAuthGuards    = true
        })

    pub def withSeed(seed: Int64, cfg: FuzzConfig): FuzzConfig = {
        let FuzzConfig.FuzzConfig(r) = cfg;
        FuzzConfig.FuzzConfig({ seed = seed | r })
    }

    pub def withSamples(count: Int32, cfg: FuzzConfig): FuzzConfig = {
        let FuzzConfig.FuzzConfig(r) = cfg;
        FuzzConfig.FuzzConfig({ samplesPerEndpoint = Int32.max(1, count) | r })
    }

    pub def withBearer(token: String, cfg: FuzzConfig): FuzzConfig =
        withHeader("Authorization", "Bearer ${token}", cfg)

    pub def withHeader(name: String, value: String, cfg: FuzzConfig): FuzzConfig = {
        let FuzzConfig.FuzzConfig(r) = cfg;
        FuzzConfig.FuzzConfig({ authHeaders = List.append(r#authHeaders, (name, value) :: Nil) | r })
    }

    pub def withPathParam(name: String, value: String, cfg: FuzzConfig): FuzzConfig = {
        let FuzzConfig.FuzzConfig(r) = cfg;
        FuzzConfig.FuzzConfig({ pathParams = List.append(r#pathParams, (name, value) :: Nil) | r })
    }

    pub def withAuthGuardChecks(enabled: Bool, cfg: FuzzConfig): FuzzConfig = {
        let FuzzConfig.FuzzConfig(r) = cfg;
        FuzzConfig.FuzzConfig({ checkAuthGuards = enabled | r })
    }

    // --- Generative & Boundary Contract Fuzzing ---

    ///
    /// Executes automated boundary & generative contract fuzzing across every `EndpointMeta`
    /// in `eps` using `sendReq` (e.g. `req -> app(req)` or `req -> TestSession.send(req, app, sess)`):
    /// 1. **Auth guard check**: non-public endpoints reject anonymous requests (`401`/`403`/`302`/`303`).
    /// 2. **Negative boundary check**: malformed & Codec-derived invalid payloads return `400` or `422`.
    /// 3. **Generative property check**: `samplesPerEndpoint` random valid payloads never return `5xx`,
    ///    and every success-status response validates against the declared output `Codec` / media contract.
    ///
    pub def fuzzEndpointsWith(
        cfg: FuzzConfig,
        sendReq: Request -> Response \ ef,
        eps: List[EndpointMeta]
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

            // 3. Generative valid payloads: no 5xx, no 400/422 rejection of own valid samples,
            //    no undeclared 4xx / mismatched 2xx-3xx, and output contract check on declared success status.
            let expectedSuccessCode = Status.code(Endpoint.metaResponseStatus(em));
            let declaredErrCodes = Endpoint.metaErrors(em)
                |> List.map(e -> Status.code(Endpoint.errorStatus(e)))
                |> List.toSet;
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
                else if (code == 400 or code == 422)
                    Ref.transform(xs ->
                        "${epKey} [sample #${sampleIdx + 1}]: rejected valid generated sample with HTTP ${code}. Body: ${Response.body(res)}" :: xs,
                        failures
                    )
                else if (code >= 200 and code < 400)
                    Ref.transform(xs ->
                        "${epKey} [sample #${sampleIdx + 1}]: expected HTTP ${expectedSuccessCode}, got unexpected success/redirect HTTP ${code}" :: xs,
                        failures
                    )
                else if (Set.memberOf(code, declaredErrCodes))
                    ()
                else
                    Ref.transform(xs ->
                        "${epKey} [sample #${sampleIdx + 1}]: returned undeclared HTTP ${code} (expected ${expectedSuccessCode}). Body: ${Response.body(res)}" :: xs,
                        failures
                    )
            }, List.range(0, c#samplesPerEndpoint))
        }, List.zipWithIndex(eps));

        let aCnt = Ref.get(authCount);
        let nCnt = Ref.get(negCount);
        let vCnt = Ref.get(validCount);
        FuzzSummary.FuzzSummary({
            endpointsChecked = List.length(eps),
            authChecks       = aCnt,
            negativeChecks   = nCnt,
            validSamples     = vCnt,
            totalRequests    = aCnt + nCnt + vCnt,
            failures         = List.reverse(Ref.get(failures))
        })
    }

    pub def fuzzWith(
        cfg: FuzzConfig,
        sendReq: Request -> Response \ ef,
        router: Router[efR]
    ): FuzzSummary \ ef =
        fuzzEndpointsWith(cfg, sendReq, Router.endpoints(router))

    pub def fuzz(cfg: FuzzConfig, app: App[ef], router: Router[efR]): FuzzSummary \ ef =
        fuzzWith(cfg, app, router)

    ///
    /// Runs generative & boundary contract fuzzing against `app` for every endpoint on `router`
    /// and fails `Assert` if any auth guard, negative boundary, 5xx, or response output codec
    /// violation is detected.
    ///
    pub def assertContracts(cfg: FuzzConfig, app: App[ef], router: Router[efR]): FuzzSummary \ ef + Assert = {
        let summary = fuzz(cfg, app, router);
        let FuzzSummary.FuzzSummary(s) = summary;
        if (List.isEmpty(s#failures))
            summary
        else {
            let details = String.intercalate("\n  - ", s#failures);
            Assert.fail("ContractFuzz detected ${List.length(s#failures)} violation(s) across ${s#totalRequests} requests:\n  - ${details}");
            summary
        }
    }

    ///
    /// Property-tests `codec` across `count` generated samples and all synthesized invalid examples:
    /// 1. `Codec.example(codec)` decodes without validation errors.
    /// 2. Every generated sample round-trips cleanly (`Codec.decode(codec, Codec.encode(codec, x))` is `Ok`).
    /// 3. Every `Codec.invalidExamples(codec)` payload is rejected (`Err`).
    ///
    pub def assertCodecLawful(seed: Int64, count: Int32, codec: Codec[a]): Unit \ Assert = {
        let label = Option.getWithDefault("Anonymous", Codec.name(codec));
        match Codec.decode(codec, Codec.example(codec)) {
            case Ok(_)     => ()
            case Err(errs) => Assert.fail("Codec '${label}' example failed validation: ${ValidationError.summary(errs)}")
        };
        List.forEach(match (idx, v) -> {
            let encoded = Codec.encode(codec, v);
            match Codec.decode(codec, encoded) {
                case Ok(_)     => ()
                case Err(errs) =>
                    Assert.fail("Codec '${label}' generated sample #${idx} (${Json.toCompactString(encoded)}) failed round-trip decode: ${ValidationError.summary(errs)}")
            }
        }, List.zipWithIndex(Codec.samples(seed, Int32.max(1, count), codec)));
        List.forEach(match (badLabel, badJson) -> {
            match Codec.decode(codec, badJson) {
                case Err(_) => ()
                case Ok(_)  =>
                    Assert.fail("Codec '${label}' unexpectedly accepted invalid example [${badLabel}]: ${Json.toCompactString(badJson)}")
            }
        }, Codec.invalidExamples(codec))
    }

    ///
    /// Verifies that every synthesized invalid payload for `ep` is rejected with HTTP 400 or 422.
    ///
    pub def assertInvalidPayloadsRejected(
        ep: Endpoint[inp, out],
        pathParams: List[(String, String)],
        transformReq: Request -> Request \ ef2,
        app: App[ef1]
    ): Unit \ ef1 + ef2 + Assert = {
        let m = Endpoint.meta(ep);
        let results = Endpoint.testInvalidPayloads(ep, pathParams, transformReq, app);
        List.forEach(match (label, res) -> {
            let code = Response.statusCode(res);
            if (code == 400 or code == 422) ()
            else Assert.fail("Contract violation on ${Endpoint.metaKey(m)} for invalid payload [${label}]: expected HTTP 400 or 422, got ${code}. Body: ${Response.body(res)}")
        }, results)
    }

    ///
    /// Property-tests a type-erased `JobContractMeta`:
    /// 1. `metaExamplePayload` passes contract verification.
    /// 2. `count` deterministic generated payloads round-trip through JSON serialization and pass verification.
    /// 3. Every Codec-synthesized invalid payload is rejected.
    ///
    pub def assertJobContractMeta(seed: Int64, count: Int32, m: JobContractMeta): Unit \ Assert = {
        let kind = JobContract.metaKind(m);
        let ex = JobContract.metaExamplePayload(m);
        match JobContract.metaVerifyPayload(ex, m) {
            case Ok(())   => ()
            case Err(err) => Assert.fail("JobContract '${kind}' example payload failed verification: ${err}")
        };
        let n = Int32.max(1, count);
        List.forEach(idx -> {
            let sSeed = Codec.mixSeed(seed, Int32.toInt64(idx + 1));
            let sampleJson = JobContract.metaSamplePayload(sSeed, m);
            let wireStr = Json.toCompactString(sampleJson);
            match Json.parse(wireStr) {
                case Err(err) =>
                    Assert.fail("JobContract '${kind}' sample #${idx} failed JSON wire round-trip: ${err}")
                case Ok(parsed) =>
                    match JobContract.metaVerifyPayload(parsed, m) {
                        case Ok(())   => ()
                        case Err(err) =>
                            Assert.fail("JobContract '${kind}' sample #${idx} (${wireStr}) failed decode: ${err}")
                    }
            }
        }, List.range(0, n));
        List.forEach(match (badLabel, badJson) -> {
            match JobContract.metaVerifyPayload(badJson, m) {
                case Err(_) => ()
                case Ok(()) =>
                    Assert.fail("JobContract '${kind}' unexpectedly accepted invalid payload [${badLabel}]: ${Json.toCompactString(badJson)}")
            }
        }, JobContract.metaInvalidPayloads(m))
    }

    ///
    /// Property-tests a typed `Weft.JobContract[p]` across `count` generated samples and
    /// all synthesized invalid payloads.
    ///
    pub def assertJobContract(seed: Int64, count: Int32, contract: JobContract[p]): Unit \ Assert = {
        assertCodecLawful(seed, count, JobContract.codec(contract));
        assertJobContractMeta(seed, count, JobContract.meta(contract))
    }

    ///
    /// Property-tests every `JobContractMeta` registered on a `JobWorker.Registry` via `JobWorker.implement`.
    ///
    pub def assertJobRegistryContracts(seed: Int64, count: Int32, reg: Registry[ef]): Unit \ Assert = {
        List.forEach(match (idx, cm) -> {
            let cSeed = Codec.mixSeed(seed, Int32.toInt64(idx + 1));
            assertJobContractMeta(cSeed, count, cm)
        }, List.zipWithIndex(JobWorker.contracts(reg)))
    }

    ///
    /// Property-tests a typed `PubSub.Topic[m]` across `count` generated messages and
    /// verifies compact JSON wire round-trips and invalid-payload rejection.
    ///
    pub def assertTopicContract(seed: Int64, count: Int32, topic: Topic[m]): Unit \ Assert = {
        let c = PubSub.topicCodec(topic);
        let tName = PubSub.topicName(topic);
        assertCodecLawful(seed, count, c);
        List.forEach(match (idx, v) -> {
            let wire = Json.toCompactString(Codec.encode(c, v));
            match Json.parse(wire) {
                case Err(err) =>
                    Assert.fail("Topic '${tName}' sample #${idx} failed JSON wire round-trip: ${err}")
                case Ok(parsed) =>
                    match Codec.decode(c, parsed) {
                        case Ok(_)     => ()
                        case Err(errs) =>
                            Assert.fail("Topic '${tName}' sample #${idx} failed wire decode: ${ValidationError.summary(errs)}")
                    }
            }
        }, List.zipWithIndex(Codec.samples(seed, Int32.max(1, count), c)))
    }

    // --- FuzzSummary Accessors ---

    pub def passed(s: FuzzSummary): Bool          = let FuzzSummary.FuzzSummary(r) = s; List.isEmpty(r#failures)
    pub def endpointsChecked(s: FuzzSummary): Int32 = let FuzzSummary.FuzzSummary(r) = s; r#endpointsChecked
    pub def authChecks(s: FuzzSummary): Int32     = let FuzzSummary.FuzzSummary(r) = s; r#authChecks
    pub def negativeChecks(s: FuzzSummary): Int32 = let FuzzSummary.FuzzSummary(r) = s; r#negativeChecks
    pub def validSamples(s: FuzzSummary): Int32   = let FuzzSummary.FuzzSummary(r) = s; r#validSamples
    pub def totalRequests(s: FuzzSummary): Int32  = let FuzzSummary.FuzzSummary(r) = s; r#totalRequests
    pub def failures(s: FuzzSummary): List[String] = let FuzzSummary.FuzzSummary(r) = s; r#failures

}
