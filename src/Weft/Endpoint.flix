pub mod Weft.Endpoint {
    use Weft.App
    use Weft.Codec
    use Weft.Codec.SchemaMeta
    use Weft.Endpoint
    use Weft.Endpoint.AuthSpec
    use Weft.Endpoint.EndpointMeta
    use Weft.Endpoint.ErrorSpec
    use Weft.HttpError
    use Weft.Json
    use Weft.Method
    use Weft.OpenApi
    use Weft.OpenApi.Param
    use Weft.OpenApi.Schema
    use Weft.Req
    use Weft.Request
    use Weft.Response
    use Weft.Router
    use Weft.Status
    use Weft.Url
    use Weft.ValidationError

    ///
    /// First-class typed HTTP endpoint contract uniting:
    /// - Route method + path pattern
    /// - Typed request decoding & accumulating `ValidationError` via `Weft.Codec`
    /// - Typed response encoding & status code via `Weft.Codec`
    /// - Zero-drift OpenAPI 3.1 metadata, auth requirements, error statuses, and business invariants
    /// - Typed `TestClient` invocation and automatic negative contract testing
    ///
    pub enum Endpoint[inp, out] {
        case Endpoint({
            method          = Method,
            pattern         = String,
            summary         = String,
            description     = Option[String],
            tags            = List[String],
            auth            = AuthSpec,
            params          = List[Param],
            invariants      = List[String],
            decodeRequest   = Unit -> inp \ {Req, HttpError, ValidationError},
            encodeRequest   = Option[inp -> Request -> Request],
            requestSchema   = Option[SchemaMeta],
            invalidPayloads = List[(String, Json)],
            responseStatus  = Status,
            encodeResponse  = out -> Response,
            decodeResponse  = Response -> Result[String, out],
            responseSchema  = Option[SchemaMeta],
            errors          = List[ErrorSpec]
        })
    }

    ///
    /// Declarative authentication / authorization requirement on an `Endpoint`.
    /// Reflected in OpenAPI security schemes and rendered as badges in `Weft.SpecUi`.
    ///
    pub enum AuthSpec with Eq {
        case Public
        case Bearer
        case Session
        case Role(String)
        case Custom(String)
    }

    instance ToString[AuthSpec] {
        pub def toString(a: AuthSpec): String = match a {
            case AuthSpec.Public    => "Public"
            case AuthSpec.Bearer    => "Bearer Auth"
            case AuthSpec.Session   => "Session Auth"
            case AuthSpec.Role(r)   => "Role: ${r}"
            case AuthSpec.Custom(s) => s
        }
    }

    ///
    /// Documented error response status and optional JSON error schema for an `Endpoint`.
    ///
    pub enum ErrorSpec {
        case ErrorSpec({
            status      = Status,
            description = String,
            schema      = Option[Schema]
        })
    }

    ///
    /// Type-erased metadata snapshot of an `Endpoint[inp, out]` used by `ContractRouter`,
    /// `OpenApi`, `Weft.Spec` coverage tracking, and `Weft.SpecUi`.
    ///
    pub enum EndpointMeta {
        case EndpointMeta({
            method          = Method,
            pattern         = String,
            summary         = String,
            description     = Option[String],
            tags            = List[String],
            auth            = AuthSpec,
            params          = List[Param],
            invariants      = List[String],
            requestSchema   = Option[SchemaMeta],
            responseStatus  = Status,
            responseSchema  = Option[SchemaMeta],
            errors          = List[ErrorSpec],
            invalidPayloads = List[(String, Json)]
        })
    }

    // --- Constructors ---

    pub def make(method: Method, pattern: String): Endpoint[Unit, Unit] = {
        let normalized = Url.normalizePath(pattern);
        let autoPathParams = extractPathParams(normalized)
            |> List.map(pName -> OpenApi.pathParam(pName, OpenApi.stringSchema(), "Path parameter ${pName}"));
        Endpoint.Endpoint({
            method          = method,
            pattern         = normalized,
            summary         = "${method} ${normalized}",
            description     = None,
            tags            = Nil,
            auth            = AuthSpec.Public,
            params          = autoPathParams,
            invariants      = Nil,
            decodeRequest   = () -> (),
            encodeRequest   = None,
            requestSchema   = None,
            invalidPayloads = Nil,
            responseStatus  = Status.ok(),
            encodeResponse  = _ -> Response.noContent(),
            decodeResponse  = _ -> Ok(()),
            responseSchema  = None,
            errors          = Nil
        })
    }

    pub def get(pattern: String): Endpoint[Unit, Unit]    = make(Method.Get, pattern)
    pub def post(pattern: String): Endpoint[Unit, Unit]   = make(Method.Post, pattern)
    pub def put(pattern: String): Endpoint[Unit, Unit]    = make(Method.Put, pattern)
    pub def patch(pattern: String): Endpoint[Unit, Unit]  = make(Method.Patch, pattern)
    pub def delete(pattern: String): Endpoint[Unit, Unit] = make(Method.Delete, pattern)

    // --- Input / Output Contract Combinators ---

    ///
    /// Declares that this endpoint accepts a JSON request body validated by `codec`.
    /// Automatically registers `400 Bad Request` and `422 Unprocessable Entity` error contracts
    /// and captures generated invalid payloads for negative contract tests.
    ///
    pub def jsonBody(codec: Codec[newInp], ep: Endpoint[oldInp, out]): Endpoint[newInp, out] = {
        let Endpoint.Endpoint(r) = ep;
        let errs1 = addErrorIfAbsent(Status.badRequest(), "Malformed JSON payload", None, r#errors);
        let errs2 = addErrorIfAbsent(Status.unprocessableEntity(), "Validation failed", None, errs1);
        Endpoint.Endpoint({
            method          = r#method,
            pattern         = r#pattern,
            summary         = r#summary,
            description     = r#description,
            tags            = r#tags,
            auth            = r#auth,
            params          = r#params,
            invariants      = r#invariants,
            decodeRequest   = () -> Codec.decodeJsonStringOrFail(codec, Req.body()),
            encodeRequest   = Some(v -> req ->
                req
                    |> Request.withHeader("Content-Type", "application/json")
                    |> Request.withBody(Codec.encodeString(codec, v))
            ),
            requestSchema   = Some(Codec.schemaMeta(codec)),
            invalidPayloads = Codec.invalidExamples(codec),
            responseStatus  = r#responseStatus,
            encodeResponse  = r#encodeResponse,
            decodeResponse  = r#decodeResponse,
            responseSchema  = r#responseSchema,
            errors          = errs2
        })
    }

    ///
    /// Declares that this endpoint returns a JSON response with HTTP `status` encoded by `codec`.
    ///
    pub def jsonResponse(status: Status, codec: Codec[newOut], ep: Endpoint[inp, oldOut]): Endpoint[inp, newOut] = {
        let Endpoint.Endpoint(r) = ep;
        Endpoint.Endpoint({
            method          = r#method,
            pattern         = r#pattern,
            summary         = r#summary,
            description     = r#description,
            tags            = r#tags,
            auth            = r#auth,
            params          = r#params,
            invariants      = r#invariants,
            decodeRequest   = r#decodeRequest,
            encodeRequest   = r#encodeRequest,
            requestSchema   = r#requestSchema,
            invalidPayloads = r#invalidPayloads,
            responseStatus  = status,
            encodeResponse  = v -> Json.toResponseWithStatus(status, Codec.encode(codec, v)),
            decodeResponse  = res -> match Json.parse(Response.body(res)) {
                case Err(e) => Err("Response is not valid JSON: ${e}")
                case Ok(j)  => match Codec.decode(codec, j) {
                    case Ok(v)     => Ok(v)
                    case Err(errs) => Err("Response violated output codec: ${Weft.ValidationErrors.summary(errs)}")
                }
            },
            responseSchema  = Some(Codec.schemaMeta(codec)),
            errors          = r#errors
        })
    }

    ///
    /// Declares that this endpoint returns `204 No Content`.
    ///
    pub def noContentResponse(ep: Endpoint[inp, oldOut]): Endpoint[inp, Unit] = {
        let Endpoint.Endpoint(r) = ep;
        Endpoint.Endpoint({
            method          = r#method,
            pattern         = r#pattern,
            summary         = r#summary,
            description     = r#description,
            tags            = r#tags,
            auth            = r#auth,
            params          = r#params,
            invariants      = r#invariants,
            decodeRequest   = r#decodeRequest,
            encodeRequest   = r#encodeRequest,
            requestSchema   = r#requestSchema,
            invalidPayloads = r#invalidPayloads,
            responseStatus  = Status.noContent(),
            encodeResponse  = _ -> Response.noContent(),
            decodeResponse  = _ -> Ok(()),
            responseSchema  = None,
            errors          = r#errors
        })
    }

    ///
    /// Declares that this endpoint returns a plain-text response with HTTP `status`.
    ///
    pub def textResponse(status: Status, ep: Endpoint[inp, oldOut]): Endpoint[inp, String] = {
        let Endpoint.Endpoint(r) = ep;
        Endpoint.Endpoint({
            method          = r#method,
            pattern         = r#pattern,
            summary         = r#summary,
            description     = r#description,
            tags            = r#tags,
            auth            = r#auth,
            params          = r#params,
            invariants      = r#invariants,
            decodeRequest   = r#decodeRequest,
            encodeRequest   = r#encodeRequest,
            requestSchema   = r#requestSchema,
            invalidPayloads = r#invalidPayloads,
            responseStatus  = status,
            encodeResponse  = s -> Response.text(s) |> Response.withStatus(status),
            decodeResponse  = res -> Ok(Response.body(res)),
            responseSchema  = Some(Codec.schemaMeta(Codec.string() |> Codec.withName("PlainText"))),
            errors          = r#errors
        })
    }

    // --- Metadata & Documentation Combinators ---

    pub def summary(s: String, ep: Endpoint[inp, out]): Endpoint[inp, out] = {
        let Endpoint.Endpoint(r) = ep;
        Endpoint.Endpoint({ summary = s | r })
    }

    pub def description(d: String, ep: Endpoint[inp, out]): Endpoint[inp, out] = {
        let Endpoint.Endpoint(r) = ep;
        Endpoint.Endpoint({ description = Some(d) | r })
    }

    pub def tag(t: String, ep: Endpoint[inp, out]): Endpoint[inp, out] = {
        let Endpoint.Endpoint(r) = ep;
        Endpoint.Endpoint({ tags = List.append(r#tags, t :: Nil) | r })
    }

    pub def requireAuth(a: AuthSpec, ep: Endpoint[inp, out]): Endpoint[inp, out] = {
        let Endpoint.Endpoint(r) = ep;
        let errs = match a {
            case AuthSpec.Public => r#errors
            case AuthSpec.Role(_) =>
                r#errors
                    |> addErrorIfAbsent(Status.unauthorized(), "Authentication required", None)
                    |> addErrorIfAbsent(Status.forbidden(), "Insufficient permissions", None)
            case _ =>
                addErrorIfAbsent(Status.unauthorized(), "Authentication required", None, r#errors)
        };
        Endpoint.Endpoint({ auth = a, errors = errs | r })
    }

    pub def bearerAuth(ep: Endpoint[inp, out]): Endpoint[inp, out] =
        requireAuth(AuthSpec.Bearer, ep)

    pub def sessionAuth(ep: Endpoint[inp, out]): Endpoint[inp, out] =
        requireAuth(AuthSpec.Session, ep)

    pub def requireRole(role: String, ep: Endpoint[inp, out]): Endpoint[inp, out] =
        requireAuth(AuthSpec.Role(role), ep)

    pub def pathParam(name: String, schema: Schema, desc: String, ep: Endpoint[inp, out]): Endpoint[inp, out] = {
        let Endpoint.Endpoint(r) = ep;
        let filtered = List.filter(p -> paramName(p) != name, r#params);
        let p = OpenApi.pathParam(name, schema, desc);
        Endpoint.Endpoint({ params = List.append(filtered, p :: Nil) | r })
    }

    pub def queryParam(name: String, schema: Schema, required: Bool, desc: String, ep: Endpoint[inp, out]): Endpoint[inp, out] = {
        let Endpoint.Endpoint(r) = ep;
        let p = OpenApi.queryParam(name, schema, required, desc);
        Endpoint.Endpoint({ params = List.append(r#params, p :: Nil) | r })
    }

    pub def headerParam(name: String, schema: Schema, required: Bool, desc: String, ep: Endpoint[inp, out]): Endpoint[inp, out] = {
        let Endpoint.Endpoint(r) = ep;
        let p = OpenApi.headerParam(name, schema, required, desc);
        Endpoint.Endpoint({ params = List.append(r#params, p :: Nil) | r })
    }

    pub def errorResponse(status: Status, desc: String, ep: Endpoint[inp, out]): Endpoint[inp, out] = {
        let Endpoint.Endpoint(r) = ep;
        Endpoint.Endpoint({ errors = addErrorIfAbsent(status, desc, None, r#errors) | r })
    }

    pub def errorJsonResponse(status: Status, desc: String, codec: Codec[e], ep: Endpoint[inp, out]): Endpoint[inp, out] = {
        let Endpoint.Endpoint(r) = ep;
        Endpoint.Endpoint({ errors = addErrorIfAbsent(status, desc, Some(Codec.schema(codec)), r#errors) | r })
    }

    ///
    /// Attaches a human-readable business invariant or contract rule directly to the endpoint spec.
    ///
    pub def invariant(rule: String, ep: Endpoint[inp, out]): Endpoint[inp, out] = {
        let Endpoint.Endpoint(r) = ep;
        Endpoint.Endpoint({ invariants = List.append(r#invariants, rule :: Nil) | r })
    }

    // --- Router Mounting ---

    ///
    /// Mounts `ep` onto `router` using a strongly-typed `handler: inp -> out \ ef1`.
    /// Automatically decodes and validates the request via the endpoint's input `Codec`
    /// and encodes the return value with the endpoint's declared response status and output `Codec`.
    ///
    pub def mount(
        ep: Endpoint[inp, out],
        h: inp -> out \ ef1,
        router: Router[ef2]
    ): Router[ef1 + ef2 + {Req, HttpError, ValidationError}] = {
        let Endpoint.Endpoint(r) = ep;
        Router.route(r#method, r#pattern, () -> {
            let input = (r#decodeRequest)();
            let output = h(input);
            (r#encodeResponse)(output)
        }, router)
    }

    // --- Typed Request Construction & Testing ---

    ///
    /// Substitutes `:param` placeholders in `pattern` using `pathParams`.
    ///
    pub def resolvePath(pattern: String, pathParams: List[(String, String)]): String = {
        let paramMap = List.toMap(pathParams);
        let segs = String.splitOn({substr = "/"}, pattern);
        let resolved = List.map(seg ->
            if (String.startsWith({prefix = ":"}, seg)) {
                let pName = String.sliceRight({start = 1}, seg);
                Map.getWithDefault(pName, seg, paramMap)
            } else seg
        , segs);
        let joined = String.intercalate("/", resolved);
        if (String.startsWith({prefix = "/"}, joined)) joined else "/${joined}"
    }

    ///
    /// Builds a typed `Request` matching `ep`'s method, resolved path, and encoded body.
    ///
    pub def toRequest(ep: Endpoint[inp, out], pathParams: List[(String, String)], input: inp): Request = {
        let Endpoint.Endpoint(r) = ep;
        let resolved = resolvePath(r#pattern, pathParams);
        let baseReq = Request.make(r#method, resolved);
        match r#encodeRequest {
            case None      => baseReq
            case Some(enc) => enc(input)(baseReq)
        }
    }

    ///
    /// Executes `ep` directly against an in-memory `App[ef]` with zero IO.
    ///
    pub def testCall(ep: Endpoint[inp, out], input: inp, app: App[ef]): Response \ ef =
        app(toRequest(ep, Nil, input))

    ///
    /// Executes `ep` with path parameters directly against an in-memory `App[ef]`.
    ///
    pub def testCallWithParams(
        ep: Endpoint[inp, out],
        pathParams: List[(String, String)],
        input: inp,
        app: App[ef]
    ): Response \ ef =
        app(toRequest(ep, pathParams, input))

    ///
    /// Decodes a `Response` using `ep`'s declared output `Codec`, verifying status and schema.
    ///
    pub def decodeResponse(ep: Endpoint[inp, out], res: Response): Result[String, out] = {
        let Endpoint.Endpoint(r) = ep;
        let expectedCode = Status.code(r#responseStatus);
        let actualCode = Response.statusCode(res);
        if (actualCode != expectedCode)
            Err("Expected HTTP ${expectedCode} for ${r#method} ${r#pattern}, got ${actualCode}. Body: ${Response.body(res)}")
        else
            (r#decodeResponse)(res)
    }

    ///
    /// Calls `ep` against `app` and immediately decodes + verifies the response against `ep`'s output contract.
    ///
    pub def testCallDecoded(ep: Endpoint[inp, out], input: inp, app: App[ef]): Result[String, out] \ ef =
        decodeResponse(ep, testCall(ep, input, app))

    ///
    /// Sends every automatically synthesized invalid JSON payload from `ep`'s input `Codec`
    /// through `app`, applying `transformReq` (e.g. to attach auth headers) to each request.
    ///
    pub def testInvalidPayloads(
        ep: Endpoint[inp, out],
        pathParams: List[(String, String)],
        transformReq: Request -> Request \ ef2,
        app: App[ef1]
    ): List[(String, Response)] \ ef1 + ef2 = {
        let Endpoint.Endpoint(r) = ep;
        let resolved = resolvePath(r#pattern, pathParams);
        List.map(match (label, badJson) -> {
            let req = Request.make(r#method, resolved)
                |> Request.withHeader("Content-Type", "application/json")
                |> Request.withBody(Json.encode(badJson))
                |> transformReq;
            (label, app(req))
        }, r#invalidPayloads)
    }

    ///
    /// Automatically asserts that every synthesized invalid payload from `ep`'s input `Codec`
    /// is rejected with `400 Bad Request` or `422 Unprocessable Entity`.
    ///
    pub def assertInvalidPayloadsRejected(
        ep: Endpoint[inp, out],
        pathParams: List[(String, String)],
        transformReq: Request -> Request \ ef2,
        app: App[ef1]
    ): Unit \ ef1 + ef2 + Assert = {
        let Endpoint.Endpoint(r) = ep;
        let results = testInvalidPayloads(ep, pathParams, transformReq, app);
        List.forEach(match (label, res) -> {
            let code = Response.statusCode(res);
            if (code == 400 or code == 422)
                ()
            else
                Assert.fail(
                    "Contract violation on ${r#method} ${r#pattern} for invalid payload [${label}]: expected HTTP 400 or 422, got ${code}. Body: ${Response.body(res)}"
                )
        }, results)
    }

    // --- Metadata Extraction & OpenAPI Generation ---

    ///
    /// Extracts type-erased `EndpointMeta` from a typed `Endpoint[inp, out]`.
    ///
    pub def meta(ep: Endpoint[inp, out]): EndpointMeta = {
        let Endpoint.Endpoint(r) = ep;
        EndpointMeta.EndpointMeta({
            method          = r#method,
            pattern         = r#pattern,
            summary         = r#summary,
            description     = r#description,
            tags            = r#tags,
            auth            = r#auth,
            params          = r#params,
            invariants      = r#invariants,
            requestSchema   = r#requestSchema,
            responseStatus  = r#responseStatus,
            responseSchema  = r#responseSchema,
            errors          = r#errors,
            invalidPayloads = r#invalidPayloads
        })
    }

    ///
    /// Prefixes an `EndpointMeta`'s pattern with `prefix` (used by `ContractRouter.prefix`/`scope`).
    ///
    pub def prefixMeta(p: String, m: EndpointMeta): EndpointMeta = {
        let EndpointMeta.EndpointMeta(r) = m;
        EndpointMeta.EndpointMeta({ pattern = Url.joinPaths(p, r#pattern) | r })
    }

    ///
    /// Checks whether a concrete HTTP request `(reqMethod, reqPath)` matches an `EndpointMeta`
    /// pattern (handling `:param` and `*wildcard` segments and stripping any query string).
    ///
    pub def matchesRequest(reqMethod: Method, reqPath: String, m: EndpointMeta): Bool = {
        let EndpointMeta.EndpointMeta(r) = m;
        if (r#method != reqMethod)
            false
        else {
            let cleanPath = match String.indexOfLeft({substr = "?"}, reqPath) {
                case Some(idx) => String.sliceLeft({end = idx}, reqPath)
                case None      => reqPath
            };
            let patSegs = Url.splitPattern(r#pattern);
            let reqSegs = Url.splitPath(cleanPath);
            matchSegments(patSegs, reqSegs)
        }
    }

    def matchSegments(pat: List[String], req: List[String]): Bool = match (pat, req) {
        case (Nil, Nil) => true
        case (p :: _, _) if String.startsWith({prefix = "*"}, p) => true
        case (p :: pt, _ :: rt) if String.startsWith({prefix = ":"}, p) => matchSegments(pt, rt)
        case (p :: pt, r :: rt) if p == r => matchSegments(pt, rt)
        case _ => false
    }

    ///
    /// Builds a zero-drift OpenAPI 3.1 document from a list of `EndpointMeta` specs,
    /// automatically registering all named component schemas and auth security schemes.
    ///
    pub def toOpenApi(title: String, version: String, endpoints: List[EndpointMeta]): OpenApi = {
        let base = OpenApi.make(title, version);
        List.foldLeft((spec, em) -> {
            let EndpointMeta.EndpointMeta(r) = em;
            let spec1 = match r#auth {
                case AuthSpec.Bearer    => OpenApi.withBearerSecurity(spec)
                case AuthSpec.Role(_)   => OpenApi.withBearerSecurity(spec)
                case AuthSpec.Session   => OpenApi.withCookieSecurity("sessionAuth", "weft_session", spec)
                case _                  => spec
            };
            let spec2 = match r#requestSchema {
                case Some(sm) if Codec.metaName(sm) != "Anonymous" =>
                    OpenApi.withSchema(Codec.metaName(sm), Codec.metaSchema(sm), spec1)
                case _ => spec1
            };
            let spec3 = match r#responseSchema {
                case Some(sm) if Codec.metaName(sm) != "Anonymous" =>
                    OpenApi.withSchema(Codec.metaName(sm), Codec.metaSchema(sm), spec2)
                case _ => spec2
            };

            let op0 = OpenApi.operation(r#summary);
            let op1 = match r#description {
                case Some(d) => OpenApi.withOpDescription(d, op0)
                case None    => op0
            };
            let op2 = List.foldLeft((o, t) -> OpenApi.withTag(t, o), op1, r#tags);
            let op3 = List.foldLeft((o, p) -> OpenApi.withParam(p, o), op2, r#params);
            let op4 = match r#requestSchema {
                case None => op3
                case Some(sm) =>
                    let refOrInline = if (Codec.metaName(sm) != "Anonymous")
                        OpenApi.refSchema(Codec.metaName(sm))
                    else
                        Codec.metaSchema(sm);
                    OpenApi.withJsonRequestBody(refOrInline, true, op3)
            };
            let op5 = match r#responseSchema {
                case None =>
                    OpenApi.withEmptyResponse(Status.code(r#responseStatus), Status.reason(r#responseStatus), op4)
                case Some(sm) =>
                    let refOrInline = if (Codec.metaName(sm) != "Anonymous")
                        OpenApi.refSchema(Codec.metaName(sm))
                    else
                        Codec.metaSchema(sm);
                    OpenApi.withJsonResponse(Status.code(r#responseStatus), Status.reason(r#responseStatus), refOrInline, op4)
            };
            let op6 = List.foldLeft((o, errSpec) -> {
                let ErrorSpec.ErrorSpec(es) = errSpec;
                match es#schema {
                    case Some(sc) => OpenApi.withJsonResponse(Status.code(es#status), es#description, sc, o)
                    case None     => OpenApi.withEmptyResponse(Status.code(es#status), es#description, o)
                }
            }, op5, r#errors);
            let op7 = match r#auth {
                case AuthSpec.Bearer    => OpenApi.withBearerAuth(op6)
                case AuthSpec.Role(_)   => OpenApi.withBearerAuth(op6)
                case AuthSpec.Session   => OpenApi.withSecurityScheme("sessionAuth", op6)
                case AuthSpec.Custom(s) => OpenApi.withSecurityScheme(s, op6)
                case AuthSpec.Public    => op6
            };
            OpenApi.withOperation("${r#method}", r#pattern, op7, spec3)
        }, base, endpoints)
    }

    // --- Accessors ---

    pub def metaMethod(m: EndpointMeta): Method                  = let EndpointMeta.EndpointMeta(r) = m; r#method
    pub def metaPattern(m: EndpointMeta): String                 = let EndpointMeta.EndpointMeta(r) = m; r#pattern
    pub def metaSummary(m: EndpointMeta): String                 = let EndpointMeta.EndpointMeta(r) = m; r#summary
    pub def metaDescription(m: EndpointMeta): Option[String]     = let EndpointMeta.EndpointMeta(r) = m; r#description
    pub def metaTags(m: EndpointMeta): List[String]              = let EndpointMeta.EndpointMeta(r) = m; r#tags
    pub def metaAuth(m: EndpointMeta): AuthSpec                  = let EndpointMeta.EndpointMeta(r) = m; r#auth
    pub def metaParams(m: EndpointMeta): List[Param]             = let EndpointMeta.EndpointMeta(r) = m; r#params
    pub def metaInvariants(m: EndpointMeta): List[String]        = let EndpointMeta.EndpointMeta(r) = m; r#invariants
    pub def metaRequestSchema(m: EndpointMeta): Option[SchemaMeta] = let EndpointMeta.EndpointMeta(r) = m; r#requestSchema
    pub def metaResponseStatus(m: EndpointMeta): Status          = let EndpointMeta.EndpointMeta(r) = m; r#responseStatus
    pub def metaResponseSchema(m: EndpointMeta): Option[SchemaMeta] = let EndpointMeta.EndpointMeta(r) = m; r#responseSchema
    pub def metaErrors(m: EndpointMeta): List[ErrorSpec]         = let EndpointMeta.EndpointMeta(r) = m; r#errors
    pub def metaInvalidPayloads(m: EndpointMeta): List[(String, Json)] = let EndpointMeta.EndpointMeta(r) = m; r#invalidPayloads

    pub def errorStatus(e: ErrorSpec): Status                    = let ErrorSpec.ErrorSpec(r) = e; r#status
    pub def errorDescription(e: ErrorSpec): String               = let ErrorSpec.ErrorSpec(r) = e; r#description
    pub def errorSchema(e: ErrorSpec): Option[Schema]            = let ErrorSpec.ErrorSpec(r) = e; r#schema

    pub def metaKey(m: EndpointMeta): String =
        "${metaMethod(m)} ${metaPattern(m)}"

    // --- Internal Helpers ---

    def addErrorIfAbsent(status: Status, desc: String, sc: Option[Schema], xs: List[ErrorSpec]): List[ErrorSpec] = {
        let code = Status.code(status);
        let exists = List.exists(e -> Status.code(errorStatus(e)) == code, xs);
        if (exists) xs
        else List.append(xs, ErrorSpec.ErrorSpec({ status = status, description = desc, schema = sc }) :: Nil)
    }

    def paramName(p: Param): String = {
        let Param.Param(r) = p;
        r#name
    }

    def extractPathParams(pattern: String): List[String] =
        String.splitOn({substr = "/"}, pattern)
            |> List.filterMap(seg ->
                if (String.startsWith({prefix = ":"}, seg))
                    Some(String.sliceRight({start = 1}, seg))
                else
                    None
            )

}
