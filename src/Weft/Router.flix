pub mod Weft.Router {
    use Weft.App
    use Weft.Body
    use Weft.Codec.SchemaMeta
    use Weft.Endpoint
    use Weft.Endpoint.EndpointMeta
    use Weft.Handler
    use Weft.HttpError
    use Weft.IntoResponse
    use Weft.Method
    use Weft.OpenApi
    use Weft.Req
    use Weft.Request
    use Weft.Res
    use Weft.Response
    use Weft.Router
    use Weft.Status
    use Weft.Url
    use Weft.ValidationError

    ///
    /// An immutable, effect-polymorphic HTTP router.
    ///
    /// Adding routes automatically accumulates their effects via Boolean effect union
    /// (`ef1 + ef2`). Attaching effect-discharging middleware via `Router.withMiddleware`
    /// removes discharged effects from the router's type!
    ///
    pub enum Router[ef: Eff] {
        case Router(List[Route[ef]])
    }

    ///
    /// Compiled path pattern segment.
    ///
    enum PathSegment {
        case Literal(String)
        case Param(String)
        case Wildcard(String)
    }

    ///
    /// A single route entry carrying its compiled pattern, optional/synthesized `EndpointMeta`
    /// contract, and effect-polymorphic handler. `None` for method matches any HTTP method.
    ///
    enum Route[ef: Eff] {
        case Route(Option[Method], String, List[PathSegment], Option[EndpointMeta], Handler[ef])
    }

    // --- Construction ---

    ///
    /// Returns an empty pure router (`Router[{}]`).
    ///
    pub def empty(): Router[{}] = Router.Router(Nil)

    ///
    /// Registers a route for a specific HTTP `method` and `pattern`.
    /// The handler may return any type implementing `IntoResponse` (`Response`, `Json`,
    /// `String`, `View`, `WithStatus[a]`, `Unit`).
    ///
    /// The resulting router's effect set is `ef1 + ef2`.
    ///
    pub def route(method: Method, pattern: String, h: Unit -> a \ ef1, router: Router[ef2]): Router[ef1 + ef2] with IntoResponse[a] = {
        let normalized = Url.normalizePath(pattern);
        let autoMeta = if (String.contains({substr = "*"}, normalized)) None
                       else Some(Endpoint.meta(Endpoint.make(method, normalized) |> Endpoint.rawResponse(Status.ok())));
        addEntry(Some(method), normalized, autoMeta, () -> IntoResponse.intoResponse(h()), router)
    }

    ///
    /// Registers a route carrying explicit `EndpointMeta` contract metadata.
    ///
    pub def routeWithMeta(
        method: Method,
        pattern: String,
        metaVal: EndpointMeta,
        h: Unit -> a \ ef1,
        router: Router[ef2]
    ): Router[ef1 + ef2] with IntoResponse[a] = {
        let normalized = Url.normalizePath(pattern);
        addEntry(Some(method), normalized, Some(metaVal), () -> IntoResponse.intoResponse(h()), router)
    }

    ///
    /// Implements a typed `Endpoint[inp, out]` directly on `Router` (decoding typed path/query/body
    /// inputs, encoding typed responses, and recording `EndpointMeta` for OpenAPI, coverage & `/_specs`).
    ///
    pub def implement(
        ep: Endpoint[inp, out],
        h: inp -> out \ ef1,
        router: Router[ef2]
    ): Router[ef1 + ef2 + {Req, HttpError, ValidationError}] =
        Endpoint.mount(ep, h, router)

    ///
    /// Attaches rich `Endpoint` metadata (summary, tags, error statuses, invariants) onto a
    /// standard zero-argument route handler `Unit -> a` without requiring a parallel spec file.
    ///
    pub def routeSpec(
        ep: Endpoint[inp, out],
        h: Unit -> a \ ef1,
        router: Router[ef2]
    ): Router[ef1 + ef2] with IntoResponse[a] = {
        let m = Endpoint.meta(ep);
        routeWithMeta(Endpoint.metaMethod(m), Endpoint.metaPattern(m), m, h, router)
    }

    ///
    /// Registers a route matching any HTTP method.
    ///
    pub def any(pattern: String, h: Unit -> a \ ef1, router: Router[ef2]): Router[ef1 + ef2] with IntoResponse[a] =
        addEntry(None, Url.normalizePath(pattern), None, () -> IntoResponse.intoResponse(h()), router)

    pub def get(pattern: String, h: Unit -> a \ ef1, r: Router[ef2]): Router[ef1 + ef2] with IntoResponse[a] =
        route(Method.Get, pattern, h, r)

    pub def post(pattern: String, h: Unit -> a \ ef1, r: Router[ef2]): Router[ef1 + ef2] with IntoResponse[a] =
        route(Method.Post, pattern, h, r)

    pub def put(pattern: String, h: Unit -> a \ ef1, r: Router[ef2]): Router[ef1 + ef2] with IntoResponse[a] =
        route(Method.Put, pattern, h, r)

    pub def patch(pattern: String, h: Unit -> a \ ef1, r: Router[ef2]): Router[ef1 + ef2] with IntoResponse[a] =
        route(Method.Patch, pattern, h, r)

    pub def delete(pattern: String, h: Unit -> a \ ef1, r: Router[ef2]): Router[ef1 + ef2] with IntoResponse[a] =
        route(Method.Delete, pattern, h, r)

    pub def options(pattern: String, h: Unit -> a \ ef1, r: Router[ef2]): Router[ef1 + ef2] with IntoResponse[a] =
        route(Method.Options, pattern, h, r)

    pub def head(pattern: String, h: Unit -> a \ ef1, r: Router[ef2]): Router[ef1 + ef2] with IntoResponse[a] =
        route(Method.Head, pattern, h, r)

    // --- Composition & Scoping ---

    ///
    /// Merges `other` onto `base`. Routes in `base` are matched before routes in `other`.
    /// Effects of both routers are combined (`ef1 + ef2`).
    ///
    pub def merge(other: Router[ef2], base: Router[ef1]): Router[ef1 + ef2] =
        let Router.Router(revBase) = base;
        let Router.Router(revOther) = other;
        let wBase: List[Route[ef1 + ef2]] = unchecked_cast(revBase as List[Route[ef1 + ef2]]);
        let wOther: List[Route[ef1 + ef2]] = unchecked_cast(revOther as List[Route[ef1 + ef2]]);
        Router.Router(List.append(wOther, wBase))

    ///
    /// Widens a router's effect row (`Router[ef1] -> Router[ef1 + ef2]`), useful before
    /// passing heterogeneous sub-routers into homogeneous `Router.concat`.
    ///
    pub def widen(router: Router[ef1]): Router[ef1 + ef2] =
        unchecked_cast(router as Router[ef1 + ef2])

    ///
    /// Concatenates a list of homogeneous routers (`List[Router[ef]] -> Router[ef]`) in order
    /// without stacking nested effect-widening closures or boolean unification constraints.
    ///
    pub def concat(routers: List[Router[ef]]): Router[ef] = {
        let revCombined = List.foldLeft((acc, router) -> {
            let Router.Router(revRs) = router;
            List.append(revRs, acc)
        }, Nil, routers);
        Router.Router(revCombined)
    }

    ///
    /// Prefixes every route (and its `EndpointMeta`) in `sub` with `prefix` (e.g. `"/api/v1"`).
    ///
    pub def prefix(p: String, sub: Router[ef]): Router[ef] =
        let Router.Router(rs) = sub;
        let prefixed = List.map(r -> {
            let Route.Route(m, pat, _, metaOpt, h) = r;
            let full = Url.joinPaths(p, pat);
            let nextMeta = Option.map(Endpoint.prefixMeta(p), metaOpt);
            Route.Route(m, full, compilePattern(full), nextMeta, h)
        }, rs);
        Router.Router(prefixed)

    ///
    /// Mounts `sub` under `p` and merges it into `base`.
    ///
    /// Example:
    /// ```
    /// Router.empty()
    ///     |> Router.get("/health", _ -> "ok")
    ///     |> Router.scope("/api/v1", apiRouter)
    /// ```
    ///
    pub def scope(p: String, sub: Router[ef2], base: Router[ef1]): Router[ef1 + ef2] =
        merge(prefix(p, sub), base)

    ///
    /// Wraps every route handler in `router` with `mw`.
    ///
    /// Because `mw` transforms `Handler[ef1] -> Handler[ef2]`, this can discharge
    /// effects (such as `Auth`) on a specific sub-router before mounting it!
    ///
    pub def withMiddleware(mw: Handler[ef1] -> Handler[ef2], router: Router[ef1]): Router[ef2] =
        let Router.Router(rs) = router;
        let mapped = List.map(r -> {
            let Route.Route(m, pat, segs, metaOpt, h) = r;
            Route.Route(m, pat, segs, metaOpt, mw(h))
        }, rs);
        Router.Router(mapped)

    ///
    /// Returns the list of registered `(methodLabel, pattern)` route descriptions
    /// (useful for debugging or startup banners).
    ///
    pub def describe(router: Router[ef]): List[(String, String)] =
        let Router.Router(revRs) = router;
        List.map(r -> {
            let Route.Route(m, pat, _, _, _) = r;
            let label = match m {
                case Some(meth) => "${meth}"
                case None       => "*"
            };
            (label, pat)
        }, List.reverse(revRs))

    ///
    /// Extracts all `EndpointMeta` contracts registered on `router` (including routes implemented
    /// via `Router.implement` / `Router.routeSpec` and synthesized metadata for plain `Router.get`/`post`
    /// routes, with all `Router.prefix` and `Router.scope` prefixes automatically applied).
    ///
    pub def endpoints(router: Router[ef]): List[EndpointMeta] = {
        let Router.Router(revRs) = router;
        List.filterMap(r -> {
            let Route.Route(_, _, _, metaOpt, _) = r;
            metaOpt
        }, List.reverse(revRs))
    }

    ///
    /// Collects all distinct named `SchemaMeta` contracts referenced by routes on `router`.
    ///
    pub def schemas(router: Router[ef]): List[SchemaMeta] =
        Endpoint.collectSchemas(endpoints(router))

    ///
    /// Derives an OpenAPI 3.1 specification directly from `router`.
    ///
    pub def toOpenApi(title: String, version: String, router: Router[ef]): OpenApi =
        Endpoint.toOpenApi(title, version, endpoints(router))

    // --- Compiled Prefix / Radix Trie ---

    enum TrieNode[ef: Eff] {
        case TrieNode({
            literals  = Map[String, TrieNode[ef]],
            params    = List[(String, TrieNode[ef])],
            wildcards = List[(String, List[PathSegment], Option[Method], Handler[ef])],
            handlers  = List[(Option[Method], Handler[ef])]
        })
    }

    def emptyNode(): TrieNode[ef] =
        TrieNode.TrieNode({
            literals  = Map.empty(),
            params    = Nil,
            wildcards = Nil,
            handlers  = Nil
        })

    def insertIntoTrie(
        segs: List[PathSegment],
        mOpt: Option[Method],
        h: Handler[ef],
        node: TrieNode[ef]
    ): TrieNode[ef] = {
        let TrieNode.TrieNode(n) = node;
        match segs {
            case Nil =>
                TrieNode.TrieNode({ handlers = List.append(n#handlers, (mOpt, h) :: Nil) | n })
            case PathSegment.Wildcard(name) :: suffixSegs =>
                TrieNode.TrieNode({ wildcards = List.append(n#wildcards, (name, suffixSegs, mOpt, h) :: Nil) | n })
            case PathSegment.Literal(lit) :: rest =>
                let child = Map.getWithDefault(lit, emptyNode(), n#literals);
                let updated = insertIntoTrie(rest, mOpt, h, child);
                TrieNode.TrieNode({ literals = Map.insert(lit, updated, n#literals) | n })
            case PathSegment.Param(pName) :: rest =>
                def updateParam(ps: List[(String, TrieNode[ef])], found: Bool, acc: List[(String, TrieNode[ef])]): List[(String, TrieNode[ef])] =
                    match ps {
                        case Nil =>
                            if (found) List.reverse(acc)
                            else List.reverse((pName, insertIntoTrie(rest, mOpt, h, emptyNode())) :: acc)
                        case (k, child) :: tail =>
                            if (k == pName and not found)
                                updateParam(tail, true, (k, insertIntoTrie(rest, mOpt, h, child)) :: acc)
                            else
                                updateParam(tail, found, (k, child) :: acc)
                    };
                TrieNode.TrieNode({ params = updateParam(n#params, false, Nil) | n })
        }
    }

    def buildTrie(routes: List[Route[ef]]): TrieNode[ef] =
        List.foldLeft((acc, r) -> {
            let Route.Route(mOpt, _, segs, _, h) = r;
            insertIntoTrie(segs, mOpt, h, acc)
        }, emptyNode(), routes)

    // --- Dispatching ---

    enum MatchOutcome[ef: Eff] {
        case ExactMatch(Handler[ef], Map[String, String])
        case HeadFallback(Handler[ef], Map[String, String])
        case WrongMethod(List[Method])
        case NoMatch
    }

    ///
    /// Compiles a `Router[ef]` into an `App[(ef - Req - Res) + HttpError]` backed by a
    /// pre-compiled prefix/radix trie for O(path-depth) route dispatch.
    ///
    /// - Automatically handles `Req` (populated with matched `:param` / `*wildcard` values)
    ///   and `Res` (applying any ambient headers/cookies/status set during the handler).
    /// - Automatically supports `HEAD` fallback for `GET` routes (stripping body).
    /// - Returns `405 Method Not Allowed` with an RFC-compliant `Allow` header when a path
    ///   matches a different HTTP method.
    /// - Raises `HttpError.notFound` when no route matches so your chosen error middleware
    ///   renders 404 responses consistently with all other errors.
    ///
    pub def toApp(router: Router[ef]): App[(ef - Req - Res) + HttpError] = {
        let Router.Router(revRoutes) = router;
        let compiledTrie = buildTrie(List.reverse(revRoutes));
        req -> {
            let reqMethod = Request.method(req);
            let reqSegs = Url.splitPath(Request.path(req));
            match lookupTrie(reqMethod, reqSegs, compiledTrie) {
                case MatchOutcome.ExactMatch(h, params) =>
                    let matchedReq = Request.withParams(params, req);
                    run {
                        checked_ecast(h())
                    } with Res.runCollecting
                      with Req.runWith(matchedReq)
                case MatchOutcome.HeadFallback(h, params) =>
                    let matchedReq = Request.withParams(params, req);
                    let res = run {
                        checked_ecast(h())
                    } with Res.runCollecting
                      with Req.runWith(matchedReq);
                    let withLen =
                        if (Option.isEmpty(Response.header("Content-Length", res)) and not Response.isStream(res))
                            Response.withHeader("Content-Length", "${Body.byteLength(Response.bodyValue(res))}", res)
                        else
                            res;
                    Response.withBodyValue(Body.empty(), withLen)
                case MatchOutcome.WrongMethod(allowed) =>
                    let withHead = if (List.memberOf(Method.Get, allowed) and not List.memberOf(Method.Head, allowed))
                        List.append(allowed, Method.Head :: Nil)
                    else
                        allowed;
                    let allowHeader = withHead
                        |> List.distinct
                        |> List.map(m -> "${m}")
                        |> String.intercalate(", ");
                    Response.text("Method ${reqMethod} not allowed for ${Request.path(req)}")
                        |> Response.withStatus(Status.methodNotAllowed())
                        |> Response.withHeader("Allow", allowHeader)
                case MatchOutcome.NoMatch =>
                    HttpError.notFound("Route not found: ${reqMethod} ${Request.path(req)}")
            }
        }
    }

    // --- Internal Helpers ---

    def addEntry(
        m: Option[Method],
        normalized: String,
        metaOpt: Option[EndpointMeta],
        h: Handler[ef1],
        router: Router[ef2]
    ): Router[ef1 + ef2] =
        let Router.Router(existing) = router;
        let segs = compilePattern(normalized);
        let newRoute: Route[ef1 + ef2] = Route.Route(m, normalized, segs, metaOpt, unchecked_cast(h as Handler[ef1 + ef2]));
        let widened: List[Route[ef1 + ef2]] = unchecked_cast(existing as List[Route[ef1 + ef2]]);
        Router.Router(newRoute :: widened)

    def compilePattern(pattern: String): List[PathSegment] =
        Url.splitPattern(pattern) |> List.map(seg -> {
            if (String.startsWith({prefix = ":"}, seg))
                PathSegment.Param(String.sliceRight({start = 1}, seg))
            else if (String.startsWith({prefix = "*"}, seg))
                PathSegment.Wildcard(String.sliceRight({start = 1}, seg))
            else
                PathSegment.Literal(seg)
        })

    def mergeOutcome(primary: MatchOutcome[ef], fallback: MatchOutcome[ef]): MatchOutcome[ef] =
        match primary {
            case MatchOutcome.ExactMatch(_, _) => primary
            case MatchOutcome.HeadFallback(h, ps) =>
                match fallback {
                    case MatchOutcome.ExactMatch(_, _) => fallback
                    case _                             => MatchOutcome.HeadFallback(h, ps)
                }
            case MatchOutcome.WrongMethod(ms1) =>
                match fallback {
                    case MatchOutcome.ExactMatch(_, _)   => fallback
                    case MatchOutcome.HeadFallback(_, _) => fallback
                    case MatchOutcome.WrongMethod(ms2)   => MatchOutcome.WrongMethod(List.append(ms1, ms2))
                    case MatchOutcome.NoMatch            => MatchOutcome.WrongMethod(ms1)
                }
            case MatchOutcome.NoMatch => fallback
        }

    def evalHandlers(
        reqMethod: Method,
        params: Map[String, String],
        hs: List[(Option[Method], Handler[ef])]
    ): MatchOutcome[ef] = {
        def loop(xs, headCand, allowed) = match xs {
            case Nil =>
                match headCand {
                    case Some((h, ps)) => MatchOutcome.HeadFallback(h, ps)
                    case None => match allowed {
                        case Nil => MatchOutcome.NoMatch
                        case ms  => MatchOutcome.WrongMethod(List.reverse(ms))
                    }
                }
            case (mOpt, h) :: rest =>
                match mOpt {
                    case None =>
                        MatchOutcome.ExactMatch(h, params)
                    case Some(m) if m == reqMethod =>
                        MatchOutcome.ExactMatch(h, params)
                    case Some(Method.Get) if reqMethod == Method.Head =>
                        let nextHead = match headCand {
                            case Some(_) => headCand
                            case None    => Some((h, params))
                        };
                        loop(rest, nextHead, Method.Get :: allowed)
                    case Some(m) =>
                        loop(rest, headCand, m :: allowed)
                }
        };
        loop(hs, None, Nil)
    }

    def matchSuffixSegments(
        tailSegs: List[String],
        suffixPat: List[PathSegment],
        params: Map[String, String]
    ): Option[Map[String, String]] =
        match (tailSegs, suffixPat) {
            case (Nil, Nil) => Some(params)
            case (s :: sRest, PathSegment.Literal(lit) :: pRest) =>
                if (s == lit) matchSuffixSegments(sRest, pRest, params) else None
            case (s :: sRest, PathSegment.Param(pName) :: pRest) =>
                matchSuffixSegments(sRest, pRest, Map.insert(pName, s, params))
            case (rem, PathSegment.Wildcard(wName) :: Nil) =>
                let nextP = if (String.isEmpty(wName)) params else Map.insert(wName, String.intercalate("/", rem), params);
                Some(nextP)
            case _ => None
        }

    def evalWildcards(
        reqMethod: Method,
        restSegs: List[String],
        params: Map[String, String],
        ws: List[(String, List[PathSegment], Option[Method], Handler[ef])]
    ): MatchOutcome[ef] = {
        let restLen = List.length(restSegs);
        def loop(xs, accOutcome) = match xs {
            case Nil => accOutcome
            case (wName, suffixSegs, mOpt, h) :: tail =>
                let matchedParamsOpt = match suffixSegs {
                    case Nil =>
                        let joined = String.intercalate("/", restSegs);
                        Some(if (String.isEmpty(wName)) params else Map.insert(wName, joined, params))
                    case _ =>
                        let sufLen = List.length(suffixSegs);
                        if (restLen < sufLen)
                            None
                        else {
                            let wildCount = restLen - sufLen;
                            let wildSegs = List.take(wildCount, restSegs);
                            let tailSegs = List.drop(wildCount, restSegs);
                            let baseP = if (String.isEmpty(wName)) params else Map.insert(wName, String.intercalate("/", wildSegs), params);
                            matchSuffixSegments(tailSegs, suffixSegs, baseP)
                        }
                };
                match matchedParamsOpt {
                    case None => loop(tail, accOutcome)
                    case Some(nextParams) =>
                        let out = evalHandlers(reqMethod, nextParams, (mOpt, h) :: Nil);
                        let merged = mergeOutcome(accOutcome, out);
                        match merged {
                            case MatchOutcome.ExactMatch(_, _) => merged
                            case _                             => loop(tail, merged)
                        }
                }
        };
        loop(ws, MatchOutcome.NoMatch)
    }

    def lookupTrie(reqMethod: Method, reqSegs: List[String], root: TrieNode[ef]): MatchOutcome[ef] = {
        def walk(segs: List[String], node: TrieNode[ef], params: Map[String, String]): MatchOutcome[ef] = {
            let TrieNode.TrieNode(n) = node;
            match segs {
                case Nil =>
                    let exact = evalHandlers(reqMethod, params, n#handlers);
                    match exact {
                        case MatchOutcome.ExactMatch(_, _) => exact
                        case _ =>
                            if (List.isEmpty(n#wildcards)) exact
                            else mergeOutcome(exact, evalWildcards(reqMethod, Nil, params, n#wildcards))
                    }
                case seg :: tail =>
                    // 1. Literal child (O(log k) map lookup — highest precedence)
                    let litOut = match Map.get(seg, n#literals) {
                        case Some(child) => walk(tail, child, params)
                        case None        => MatchOutcome.NoMatch
                    };
                    match litOut {
                        case MatchOutcome.ExactMatch(_, _) => litOut
                        case _ =>
                            // 2. Parameter children (`:param`)
                            def tryParams(ps, acc) = match ps {
                                case Nil => acc
                                case (pName, child) :: pRest =>
                                    let pOut = walk(tail, child, Map.insert(pName, seg, params));
                                    let merged = mergeOutcome(acc, pOut);
                                    match merged {
                                        case MatchOutcome.ExactMatch(_, _) => merged
                                        case _                             => tryParams(pRest, merged)
                                    }
                            };
                            let afterParams = tryParams(n#params, litOut);
                            match afterParams {
                                case MatchOutcome.ExactMatch(_, _) => afterParams
                                case _ =>
                                    // 3. Wildcard fallback (`*rest`)
                                    if (List.isEmpty(n#wildcards)) afterParams
                                    else mergeOutcome(afterParams, evalWildcards(reqMethod, segs, params, n#wildcards))
                            }
                    }
            }
        };
        walk(reqSegs, root, Map.empty())
    }

}
