pub mod Weft.ContractRouter {
    use Weft.App
    use Weft.Codec
    use Weft.Codec.SchemaMeta
    use Weft.ContractRouter
    use Weft.Endpoint
    use Weft.Endpoint.EndpointMeta
    use Weft.Handler
    use Weft.HttpError
    use Weft.OpenApi
    use Weft.Req
    use Weft.Res
    use Weft.Router
    use Weft.ValidationError

    ///
    /// Single-source-of-truth router pairing a `Weft.Router[ef]` with its declared
    /// `List[EndpointMeta]` contracts. Registering an endpoint via `ContractRouter.implement`
    /// simultaneously wires runtime routing, validation, OpenAPI 3.1 generation, `Weft.Spec`
    /// coverage tracking, and `Weft.SpecUi` documentation.
    ///
    pub enum ContractRouter[ef: Eff] {
        case ContractRouter({
            router    = Router[ef],
            endpoints = List[EndpointMeta]
        })
    }

    ///
    /// Creates an empty pure `ContractRouter[{}]`.
    ///
    pub def empty(): ContractRouter[{}] =
        ContractRouter.ContractRouter({
            router    = Router.empty(),
            endpoints = Nil
        })

    ///
    /// Implements a typed `Endpoint[inp, out]` with `handler: inp -> out \ ef1`,
    /// accumulating its effects and recording its contract metadata automatically.
    ///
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

    ///
    /// Wraps every route handler in `cr` with `mw` (discharging or transforming effects
    /// such as `Auth` or `ValidationError` on a sub-group of contract endpoints).
    ///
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

    ///
    /// Prefixes every route AND every recorded `EndpointMeta` pattern with `p`.
    ///
    pub def prefix(p: String, cr: ContractRouter[ef]): ContractRouter[ef] = {
        let ContractRouter.ContractRouter(r) = cr;
        ContractRouter.ContractRouter({
            router    = Router.prefix(p, r#router),
            endpoints = List.map(Endpoint.prefixMeta(p), r#endpoints)
        })
    }

    ///
    /// Merges `other` onto `base`, combining both routes and contract metadata.
    ///
    pub def merge(other: ContractRouter[ef2], base: ContractRouter[ef1]): ContractRouter[ef1 + ef2] = {
        let ContractRouter.ContractRouter(r1) = base;
        let ContractRouter.ContractRouter(r2) = other;
        ContractRouter.ContractRouter({
            router    = Router.merge(r2#router, r1#router),
            endpoints = List.append(r1#endpoints, r2#endpoints)
        })
    }

    ///
    /// Mounts `sub` under prefix `p` and merges it into `base`.
    ///
    pub def scope(p: String, sub: ContractRouter[ef2], base: ContractRouter[ef1]): ContractRouter[ef1 + ef2] =
        merge(prefix(p, sub), base)

    ///
    /// Merges a plain `Router[ef2]` (such as `/health`, static files, or `/_specs`) without
    /// adding entries to the API contract catalog.
    ///
    pub def mountRouter(raw: Router[ef2], cr: ContractRouter[ef1]): ContractRouter[ef1 + ef2] = {
        let ContractRouter.ContractRouter(r) = cr;
        ContractRouter.ContractRouter({
            router    = Router.merge(raw, r#router),
            endpoints = r#endpoints
        })
    }

    ///
    /// Extracts the underlying `Weft.Router[ef]`.
    ///
    pub def router(cr: ContractRouter[ef]): Router[ef] = {
        let ContractRouter.ContractRouter(r) = cr;
        r#router
    }

    ///
    /// Returns all declared `EndpointMeta` contracts in registration order.
    ///
    pub def endpoints(cr: ContractRouter[ef]): List[EndpointMeta] = {
        let ContractRouter.ContractRouter(r) = cr;
        r#endpoints
    }

    ///
    /// Collects all unique named `SchemaMeta` definitions referenced across all endpoints.
    ///
    pub def schemas(cr: ContractRouter[ef]): List[SchemaMeta] =
        collectSchemas(endpoints(cr))

    ///
    /// Collects all unique named `SchemaMeta` definitions from a list of `EndpointMeta`.
    ///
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

    ///
    /// Compiles the underlying router into an `App[(ef - Req - Res) + HttpError]`.
    ///
    pub def toApp(cr: ContractRouter[ef]): App[(ef - Req - Res) + HttpError] =
        Router.toApp(router(cr))

    ///
    /// Generates a zero-drift OpenAPI 3.1 specification directly from all registered endpoints.
    ///
    pub def toOpenApi(title: String, version: String, cr: ContractRouter[ef]): OpenApi =
        Endpoint.toOpenApi(title, version, endpoints(cr))

}
