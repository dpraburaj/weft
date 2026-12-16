pub mod Weft.Endpoint {
    use Weft.App
    use Weft.Codec
    use Weft.Codec.SchemaMeta
    use Weft.Endpoint
    use Weft.Endpoint.AuthSpec
    use Weft.Endpoint.EndpointMeta
    use Weft.Endpoint.ErrorSpec
    use Weft.Headers
    use Weft.HtmlDoc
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
    use Weft.ValidationErrors

    ///
    /// First-class typed HTTP endpoint contract uniting JSON APIs, HTML/HTMX forms,
    /// SSR views, and PRG redirects:
    /// - Route method + path pattern
    /// - Typed request decoding (`jsonBody` or `formBody`) with accumulating `ValidationError` (`422`)
    /// - Typed response encoding (`jsonResponse`, `htmlResponse`, `redirectResponse`, `textResponse`, `noContentResponse`, `rawResponse`)
    /// - Zero-drift OpenAPI 3.1 metadata, auth requirements, error statuses, and business invariants
    /// - Deterministic request generation (`sampleRequest`) and automatic negative/fuzz contract verification
    ///
    pub enum Endpoint[inp, out] {
        case Endpoint({
            method                 = Method,
            pattern                = String,
            summary                = String,
            description            = Option[String],
            tags                   = List[String],
            auth                   = AuthSpec,
            params                 = List[Param],
            invariants             = List[String],
            requestMediaType       = Option[String],
            decodeRequest          = Unit -> inp \ {Req, HttpError, ValidationError},
            encodeUrl              = Option[inp -> String],
            encodeRequest          = Option[inp -> Request -> Request],
            sampleInput            = Option[Int64 -> inp],
            sampleUrl              = Option[Int64 -> String],
            sampleRequestBody      = Option[Int64 -> (String, String)],
            requestSchema          = Option[SchemaMeta],
            invalidPayloads        = List[(String, Json)],
            invalidRawPayloads     = List[(String, String, String)],
            responseStatus         = Status,
            responseMediaType      = Option[String],
            encodeResponse         = out -> Response,
            decodeResponse         = Response -> Result[String, out],
            verifyContractResponse = Response -> Result[String, Unit],
            responseSchema         = Option[SchemaMeta],
            errors                 = List[ErrorSpec]
        })
    }

    ///
    /// Declarative authentication / authorization requirement on an `Endpoint`.
    /// Reflected in OpenAPI security schemes, Spec UI, and automatic auth-boundary fuzzing.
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
    /// Type-erased metadata & generative contract verifier snapshot of an `Endpoint[inp, out]`
    /// used by `ContractRouter`, `OpenApi`, `Weft.Spec` coverage tracking, `ContractRouter.fuzz`,
    /// and `Weft.SpecUi`.
    ///
    pub enum EndpointMeta {
        case EndpointMeta({
            method                 = Method,
            pattern                = String,
            summary                = String,
            description            = Option[String],
            tags                   = List[String],
            auth                   = AuthSpec,
            params                 = List[Param],
            invariants             = List[String],
            requestMediaType       = Option[String],
            requestSchema          = Option[SchemaMeta],
            sampleUrl              = Option[Int64 -> String],
            sampleRequestBody      = Option[Int64 -> (String, String)],
            responseStatus         = Status,
            responseMediaType      = Option[String],
            responseSchema         = Option[SchemaMeta],
            verifyContractResponse = Response -> Result[String, Unit],
            errors                 = List[ErrorSpec],
            invalidPayloads        = List[(String, Json)],
            invalidRawPayloads     = List[(String, String, String)]
        })
    }

    // --- Constructors ---

    pub def make(method: Method, pattern: String): Endpoint[Unit, Unit] = {
        let normalized = Url.normalizePath(pattern);
        let autoPathParams = extractPathParams(normalized)
            |> List.map(pName -> OpenApi.pathParam(pName, OpenApi.stringSchema(), "Path parameter ${pName}"));
        Endpoint.Endpoint({
            method                 = method,
            pattern                = normalized,
            summary                = "${method} ${normalized}",
            description            = None,
            tags                   = Nil,
            auth                   = AuthSpec.Public,
            params                 = autoPathParams,
            invariants             = Nil,
            requestMediaType       = None,
            decodeRequest          = () -> (),
            encodeUrl              = None,
            encodeRequest          = None,
            sampleInput            = Some(_ -> ()),
            sampleUrl              = None,
            sampleRequestBody      = None,
            requestSchema          = None,
            invalidPayloads        = Nil,
            invalidRawPayloads     = Nil,
            responseStatus         = Status.ok(),
            responseMediaType      = None,
            encodeResponse         = _ -> Response.noContent(),
            decodeResponse         = _ -> Ok(()),
            verifyContractResponse = _ -> Ok(()),
            responseSchema         = None,
            errors                 = Nil
        })
    }

    pub def get(pattern: String): Endpoint[Unit, Unit]    = make(Method.Get, pattern)
    pub def post(pattern: String): Endpoint[Unit, Unit]   = make(Method.Post, pattern)
    pub def put(pattern: String): Endpoint[Unit, Unit]    = make(Method.Put, pattern)
    pub def patch(pattern: String): Endpoint[Unit, Unit]  = make(Method.Patch, pattern)
    pub def delete(pattern: String): Endpoint[Unit, Unit] = make(Method.Delete, pattern)

    // --- Input Contract Combinators (JSON & HTML/HTMX Forms) ---

    ///
    /// Declares that this endpoint accepts a JSON request body validated by `codec`.
    /// Automatically wires `400`/`422` validation, OpenAPI JSON schema, deterministic
    /// request fuzzing, and synthesized negative payloads.
    ///
    pub def jsonBody(codec: Codec[newInp], ep: Endpoint[oldInp, out]): Endpoint[newInp, out] = {
        let Endpoint.Endpoint(r) = ep;
        let errs1 = addErrorIfAbsent(Status.badRequest(), "Malformed JSON payload", None, r#errors);
        let errs2 = addErrorIfAbsent(Status.unprocessableEntity(), "Validation failed", None, errs1);
        let invalids = Codec.invalidExamples(codec);
        let rawInvalids =
            ("malformed JSON syntax", "application/json", "{malformed_json:") ::
            List.map(match (lbl, j) -> (lbl, "application/json", Json.encode(j)), invalids);
        Endpoint.Endpoint({
            method                 = r#method,
            pattern                = r#pattern,
            summary                = r#summary,
            description            = r#description,
            tags                   = r#tags,
            auth                   = r#auth,
            params                 = r#params,
            invariants             = r#invariants,
            requestMediaType       = Some("application/json"),
            decodeRequest          = () -> Codec.decodeJsonStringOrFail(codec, Req.body()),
            encodeUrl              = None,
            encodeRequest          = Some(v -> req ->
                req
                    |> Request.withHeader("Content-Type", "application/json")
                    |> Request.withBody(Codec.encodeString(codec, v))
            ),
            sampleInput            = Some(seed -> Codec.generate(seed, codec)),
            sampleUrl              = r#sampleUrl,
            sampleRequestBody      = Some(seed -> ("application/json", Codec.encodeString(codec, Codec.generate(seed, codec)))),
            requestSchema          = Some(Codec.schemaMeta(codec)),
            invalidPayloads        = invalids,
            invalidRawPayloads     = rawInvalids,
            responseStatus         = r#responseStatus,
            responseMediaType      = r#responseMediaType,
            encodeResponse         = r#encodeResponse,
            decodeResponse         = r#decodeResponse,
            verifyContractResponse = r#verifyContractResponse,
            responseSchema         = r#responseSchema,
            errors                 = errs2
        })
    }

    ///
    /// Declares that this endpoint accepts an `application/x-www-form-urlencoded` request body
    /// (HTML `<form>` or HTMX `hx-post`) validated by `codec` with accumulating `422` errors.
    /// Eliminates route/schema drift between JSON APIs and SSR/HTMX apps!
    ///
    pub def formBody(codec: Codec[newInp], ep: Endpoint[oldInp, out]): Endpoint[newInp, out] = {
        let Endpoint.Endpoint(r) = ep;
        let errs = addErrorIfAbsent(Status.unprocessableEntity(), "Form validation failed", None, r#errors);
        let formInvalids = Codec.invalidFormExamples(codec)
            |> List.map(match (lbl, rawForm) -> (lbl, "application/x-www-form-urlencoded", rawForm));
        Endpoint.Endpoint({
            method                 = r#method,
            pattern                = r#pattern,
            summary                = r#summary,
            description            = r#description,
            tags                   = r#tags,
            auth                   = r#auth,
            params                 = r#params,
            invariants             = r#invariants,
            requestMediaType       = Some("application/x-www-form-urlencoded"),
            decodeRequest          = () -> Codec.decodeFormStringOrFail(codec, Req.body()),
            encodeUrl              = None,
            encodeRequest          = Some(v -> req ->
                req
                    |> Request.withHeader("Content-Type", "application/x-www-form-urlencoded")
                    |> Request.withBody(Codec.encodeFormString(codec, v))
            ),
            sampleInput            = Some(seed -> Codec.generate(seed, codec)),
            sampleUrl              = r#sampleUrl,
            sampleRequestBody      = Some(seed -> ("application/x-www-form-urlencoded", Codec.encodeFormString(codec, Codec.generate(seed, codec)))),
            requestSchema          = Some(Codec.schemaMeta(codec)),
            invalidPayloads        = Codec.invalidExamples(codec),
            invalidRawPayloads     = formInvalids,
            responseStatus         = r#responseStatus,
            responseMediaType      = r#responseMediaType,
            encodeResponse         = r#encodeResponse,
            decodeResponse         = r#decodeResponse,
            verifyContractResponse = r#verifyContractResponse,
            responseSchema         = r#responseSchema,
            errors                 = errs
        })
    }

    // --- Typed Path & Query Parameter Codecs + Combined Body Combinators ---

    ///
    /// Binds a typed `Codec[p]` to a URL path parameter `:paramName` (e.g. `"/orders/:id"`).
    /// - Decodes and validates `:paramName` into `p` at runtime (`400 Bad Request` on invalid segment)
    /// - Registers the typed OpenAPI path parameter schema
    /// - Enables compile-time reverse URL generation via `Endpoint.url(ep, id)`
    ///
    pub def pathCodec(
        paramNameStr: String,
        codec: Codec[p],
        desc: String,
        ep: Endpoint[Unit, out]
    ): Endpoint[p, out] = {
        let Endpoint.Endpoint(r) = ep;
        let filtered = List.filter(p -> paramName(p) != paramNameStr, r#params);
        let oaParam = OpenApi.pathParam(paramNameStr, Codec.schema(codec), desc);
        let errs = addErrorIfAbsent(Status.badRequest(), "Invalid path parameter '${paramNameStr}'", None, r#errors);
        let urlFn = (v: p) -> resolvePath(r#pattern, (paramNameStr, Codec.encodeText(codec, v)) :: Nil);
        Endpoint.Endpoint({
            method                 = r#method,
            pattern                = r#pattern,
            summary                = r#summary,
            description            = r#description,
            tags                   = r#tags,
            auth                   = r#auth,
            params                 = List.append(filtered, oaParam :: Nil),
            invariants             = r#invariants,
            requestMediaType       = r#requestMediaType,
            decodeRequest          = () -> decodePathSegment(paramNameStr, codec),
            encodeUrl              = Some(urlFn),
            encodeRequest          = None,
            sampleInput            = Some(seed -> Codec.generate(seed, codec)),
            sampleUrl              = Some(seed -> urlFn(Codec.generate(seed, codec))),
            sampleRequestBody      = r#sampleRequestBody,
            requestSchema          = r#requestSchema,
            invalidPayloads        = r#invalidPayloads,
            invalidRawPayloads     = r#invalidRawPayloads,
            responseStatus         = r#responseStatus,
            responseMediaType      = r#responseMediaType,
            encodeResponse         = r#encodeResponse,
            decodeResponse         = r#decodeResponse,
            verifyContractResponse = r#verifyContractResponse,
            responseSchema         = r#responseSchema,
            errors                 = errs
        })
    }

    ///
    /// Binds two typed path parameters (`(p1, p2)`) on an endpoint such as `"/orgs/:org/orders/:id"`.
    ///
    pub def pathCodec2(
        name1: String,
        codec1: Codec[p1],
        desc1: String,
        name2: String,
        codec2: Codec[p2],
        desc2: String,
        ep: Endpoint[Unit, out]
    ): Endpoint[(p1, p2), out] = {
        let Endpoint.Endpoint(r) = ep;
        let filtered = List.filter(p -> paramName(p) != name1 and paramName(p) != name2, r#params);
        let pA = OpenApi.pathParam(name1, Codec.schema(codec1), desc1);
        let pB = OpenApi.pathParam(name2, Codec.schema(codec2), desc2);
        let errs = addErrorIfAbsent(Status.badRequest(), "Invalid path parameters", None, r#errors);
        let urlFn = (pair: (p1, p2)) -> {
            let (v1, v2) = pair;
            resolvePath(r#pattern, (name1, Codec.encodeText(codec1, v1)) :: (name2, Codec.encodeText(codec2, v2)) :: Nil)
        };
        Endpoint.Endpoint({
            method                 = r#method,
            pattern                = r#pattern,
            summary                = r#summary,
            description            = r#description,
            tags                   = r#tags,
            auth                   = r#auth,
            params                 = List.append(filtered, pA :: pB :: Nil),
            invariants             = r#invariants,
            requestMediaType       = r#requestMediaType,
            decodeRequest          = () -> (decodePathSegment(name1, codec1), decodePathSegment(name2, codec2)),
            encodeUrl              = Some(urlFn),
            encodeRequest          = None,
            sampleInput            = Some(seed -> (Codec.generate(seed, codec1), Codec.generate(Codec.mixSeed(seed, 7i64), codec2))),
            sampleUrl              = Some(seed -> urlFn((Codec.generate(seed, codec1), Codec.generate(Codec.mixSeed(seed, 7i64), codec2)))),
            sampleRequestBody      = r#sampleRequestBody,
            requestSchema          = r#requestSchema,
            invalidPayloads        = r#invalidPayloads,
            invalidRawPayloads     = r#invalidRawPayloads,
            responseStatus         = r#responseStatus,
            responseMediaType      = r#responseMediaType,
            encodeResponse         = r#encodeResponse,
            decodeResponse         = r#decodeResponse,
            verifyContractResponse = r#verifyContractResponse,
            responseSchema         = r#responseSchema,
            errors                 = errs
        })
    }

    ///
    /// Binds an object `Codec[q]` to the URL query string (`?field1=...&field2=...`).
    /// - Validates `Req.queryParams()` with accumulating `422` `ValidationError`s
    /// - Derives OpenAPI query parameters from `qCodec`'s fields
    /// - Enables typed reverse URL generation (`Endpoint.url(ep, filter)` -> `"/products?page=2"`)
    ///
    pub def queryCodec(qCodec: Codec[q], ep: Endpoint[Unit, out]): Endpoint[q, out] = {
        let Endpoint.Endpoint(r) = ep;
        let qParams = List.map(fm ->
            OpenApi.queryParam(
                Codec.fieldName(fm),
                Codec.fieldSchema(fm),
                Codec.fieldRequired(fm),
                Option.getWithDefault("Query parameter ${Codec.fieldName(fm)}", Codec.fieldDescription(fm))
            )
        , Codec.fields(qCodec));
        let errs = addErrorIfAbsent(Status.unprocessableEntity(), "Invalid query parameters", None, r#errors);
        let urlFn = (qVal: q) -> {
            let qs = Codec.encodeFormString(qCodec, qVal);
            if (String.isEmpty(qs)) r#pattern else "${r#pattern}?${qs}"
        };
        Endpoint.Endpoint({
            method                 = r#method,
            pattern                = r#pattern,
            summary                = r#summary,
            description            = r#description,
            tags                   = r#tags,
            auth                   = r#auth,
            params                 = List.append(r#params, qParams),
            invariants             = r#invariants,
            requestMediaType       = r#requestMediaType,
            decodeRequest          = () -> Codec.decodeFormMapOrFail(qCodec, Req.queryParams()),
            encodeUrl              = Some(urlFn),
            encodeRequest          = None,
            sampleInput            = Some(seed -> Codec.generate(seed, qCodec)),
            sampleUrl              = Some(seed -> urlFn(Codec.generate(seed, qCodec))),
            sampleRequestBody      = r#sampleRequestBody,
            requestSchema          = r#requestSchema,
            invalidPayloads        = r#invalidPayloads,
            invalidRawPayloads     = r#invalidRawPayloads,
            responseStatus         = r#responseStatus,
            responseMediaType      = r#responseMediaType,
            encodeResponse         = r#encodeResponse,
            decodeResponse         = r#decodeResponse,
            verifyContractResponse = r#verifyContractResponse,
            responseSchema         = r#responseSchema,
            errors                 = errs
        })
    }

    ///
    /// Pairs an existing typed path/query input `p` with a validated JSON request body `b`,
    /// producing `Endpoint[(p, b), out]`.
    ///
    pub def withJsonBody(bCodec: Codec[b], ep: Endpoint[p, out]): Endpoint[(p, b), out] = {
        let Endpoint.Endpoint(r) = ep;
        let errs1 = addErrorIfAbsent(Status.badRequest(), "Malformed JSON payload", None, r#errors);
        let errs2 = addErrorIfAbsent(Status.unprocessableEntity(), "Validation failed", None, errs1);
        let invalids = Codec.invalidExamples(bCodec);
        let rawInvalids =
            ("malformed JSON syntax", "application/json", "{malformed_json:") ::
            List.map(match (lbl, j) -> (lbl, "application/json", Json.encode(j)), invalids);
        let combinedUrl = Option.map(uFn -> (pair: (p, b)) -> uFn(fst(pair)), r#encodeUrl);
        let combinedSample = Option.map(pGen -> (seed: Int64) -> (pGen(seed), Codec.generate(Codec.mixSeed(seed, 13i64), bCodec)), r#sampleInput);
        Endpoint.Endpoint({
            method                 = r#method,
            pattern                = r#pattern,
            summary                = r#summary,
            description            = r#description,
            tags                   = r#tags,
            auth                   = r#auth,
            params                 = r#params,
            invariants             = r#invariants,
            requestMediaType       = Some("application/json"),
            decodeRequest          = () -> {
                let pVal = (r#decodeRequest)();
                let bVal = Codec.decodeJsonStringOrFail(bCodec, Req.body());
                (pVal, bVal)
            },
            encodeUrl              = combinedUrl,
            encodeRequest          = Some(pair -> req -> {
                let (_, bVal) = pair;
                req
                    |> Request.withHeader("Content-Type", "application/json")
                    |> Request.withBody(Codec.encodeString(bCodec, bVal))
            }),
            sampleInput            = combinedSample,
            sampleUrl              = r#sampleUrl,
            sampleRequestBody      = Some(seed -> ("application/json", Codec.encodeString(bCodec, Codec.generate(seed, bCodec)))),
            requestSchema          = Some(Codec.schemaMeta(bCodec)),
            invalidPayloads        = invalids,
            invalidRawPayloads     = rawInvalids,
            responseStatus         = r#responseStatus,
            responseMediaType      = r#responseMediaType,
            encodeResponse         = r#encodeResponse,
            decodeResponse         = r#decodeResponse,
            verifyContractResponse = r#verifyContractResponse,
            responseSchema         = r#responseSchema,
            errors                 = errs2
        })
    }

    ///
    /// Pairs an existing typed path/query input `p` with a validated HTML form body `b`,
    /// producing `Endpoint[(p, b), out]` (e.g. `POST /admin/orders/:id/status`).
    ///
    pub def withFormBody(bCodec: Codec[b], ep: Endpoint[p, out]): Endpoint[(p, b), out] = {
        let Endpoint.Endpoint(r) = ep;
        let errs = addErrorIfAbsent(Status.unprocessableEntity(), "Form validation failed", None, r#errors);
        let formInvalids = Codec.invalidFormExamples(bCodec)
            |> List.map(match (lbl, rawForm) -> (lbl, "application/x-www-form-urlencoded", rawForm));
        let combinedUrl = Option.map(uFn -> (pair: (p, b)) -> uFn(fst(pair)), r#encodeUrl);
        let combinedSample = Option.map(pGen -> (seed: Int64) -> (pGen(seed), Codec.generate(Codec.mixSeed(seed, 17i64), bCodec)), r#sampleInput);
        Endpoint.Endpoint({
            method                 = r#method,
            pattern                = r#pattern,
            summary                = r#summary,
            description            = r#description,
            tags                   = r#tags,
            auth                   = r#auth,
            params                 = r#params,
            invariants             = r#invariants,
            requestMediaType       = Some("application/x-www-form-urlencoded"),
            decodeRequest          = () -> {
                let pVal = (r#decodeRequest)();
                let bVal = Codec.decodeFormStringOrFail(bCodec, Req.body());
                (pVal, bVal)
            },
            encodeUrl              = combinedUrl,
            encodeRequest          = Some(pair -> req -> {
                let (_, bVal) = pair;
                req
                    |> Request.withHeader("Content-Type", "application/x-www-form-urlencoded")
                    |> Request.withBody(Codec.encodeFormString(bCodec, bVal))
            }),
            sampleInput            = combinedSample,
            sampleUrl              = r#sampleUrl,
            sampleRequestBody      = Some(seed -> ("application/x-www-form-urlencoded", Codec.encodeFormString(bCodec, Codec.generate(seed, bCodec)))),
            requestSchema          = Some(Codec.schemaMeta(bCodec)),
            invalidPayloads        = Codec.invalidExamples(bCodec),
            invalidRawPayloads     = formInvalids,
            responseStatus         = r#responseStatus,
            responseMediaType      = r#responseMediaType,
            encodeResponse         = r#encodeResponse,
            decodeResponse         = r#decodeResponse,
            verifyContractResponse = r#verifyContractResponse,
            responseSchema         = r#responseSchema,
            errors                 = errs
        })
    }

    def decodePathSegment(paramNameStr: String, codec: Codec[p]): p \ {Req, HttpError} =
        match Req.param(paramNameStr) {
            case None =>
                HttpError.badRequest("Missing path parameter '${paramNameStr}'")
            case Some(rawVal) =>
                match Codec.decodeText(paramNameStr, codec, rawVal) {
                    case Ok(v)     => v
                    case Err(errs) => HttpError.badRequest("Invalid path parameter '${paramNameStr}': ${ValidationErrors.summary(errs)}")
                }
        }

    // --- Output Contract Combinators (JSON, HTML/SSR, Redirect, Text, Raw) ---

    ///
    /// Declares that this endpoint returns a JSON response with HTTP `status` encoded by `codec`.
    ///
    pub def jsonResponse(status: Status, codec: Codec[newOut], ep: Endpoint[inp, oldOut]): Endpoint[inp, newOut] = {
        let Endpoint.Endpoint(r) = ep;
        let decoder = res -> match Json.parse(Response.body(res)) {
            case Err(e) => Err("Response is not valid JSON: ${e}")
            case Ok(j)  => match Codec.decode(codec, j) {
                case Ok(v)     => Ok(v)
                case Err(errs) => Err("Response violated output codec: ${Weft.ValidationErrors.summary(errs)}")
            }
        };
        Endpoint.Endpoint({
            method                 = r#method,
            pattern                = r#pattern,
            summary                = r#summary,
            description            = r#description,
            tags                   = r#tags,
            auth                   = r#auth,
            params                 = r#params,
            invariants             = r#invariants,
            requestMediaType       = r#requestMediaType,
            decodeRequest          = r#decodeRequest,
            encodeUrl              = r#encodeUrl,
            encodeRequest          = r#encodeRequest,
            sampleInput            = r#sampleInput,
            sampleUrl              = r#sampleUrl,
            sampleRequestBody      = r#sampleRequestBody,
            requestSchema          = r#requestSchema,
            invalidPayloads        = r#invalidPayloads,
            invalidRawPayloads     = r#invalidRawPayloads,
            responseStatus         = status,
            responseMediaType      = Some("application/json"),
            encodeResponse         = v -> Json.toResponseWithStatus(status, Codec.encode(codec, v)),
            decodeResponse         = decoder,
            verifyContractResponse = res -> Result.map(_ -> (), decoder(res)),
            responseSchema         = Some(Codec.schemaMeta(codec)),
            errors                 = r#errors
        })
    }

    ///
    /// Declares that this endpoint returns an SSR or HTMX `HtmlDoc` (`text/html; charset=utf-8`)
    /// with HTTP `status`.
    ///
    pub def htmlResponse(status: Status, ep: Endpoint[inp, oldOut]): Endpoint[inp, HtmlDoc] = {
        let Endpoint.Endpoint(r) = ep;
        let decoder = res -> {
            let ct = Option.getWithDefault("", Headers.get("Content-Type", Response.headers(res)));
            if (String.contains({substr = "text/html"}, String.toLowerCase(ct)))
                Ok(HtmlDoc.HtmlDoc(Response.body(res)))
            else
                Err("Expected Content-Type containing 'text/html', got '${ct}'")
        };
        Endpoint.Endpoint({
            method                 = r#method,
            pattern                = r#pattern,
            summary                = r#summary,
            description            = r#description,
            tags                   = r#tags,
            auth                   = r#auth,
            params                 = r#params,
            invariants             = r#invariants,
            requestMediaType       = r#requestMediaType,
            decodeRequest          = r#decodeRequest,
            encodeUrl              = r#encodeUrl,
            encodeRequest          = r#encodeRequest,
            sampleInput            = r#sampleInput,
            sampleUrl              = r#sampleUrl,
            sampleRequestBody      = r#sampleRequestBody,
            requestSchema          = r#requestSchema,
            invalidPayloads        = r#invalidPayloads,
            invalidRawPayloads     = r#invalidRawPayloads,
            responseStatus         = status,
            responseMediaType      = Some("text/html"),
            encodeResponse         = doc -> HtmlDoc.toResponseWithStatus(status, doc),
            decodeResponse         = decoder,
            verifyContractResponse = res -> Result.map(_ -> (), decoder(res)),
            responseSchema         = None,
            errors                 = r#errors
        })
    }

    ///
    /// Declares that this endpoint responds with an HTTP redirect (`status`, e.g. `Status.seeOther()`
    /// or `Status.found()`) whose `Location` header is returned by the handler as a `String`.
    ///
    pub def redirectResponse(status: Status, ep: Endpoint[inp, oldOut]): Endpoint[inp, String] = {
        let Endpoint.Endpoint(r) = ep;
        let decoder = res -> match Headers.get("Location", Response.headers(res)) {
            case Some(loc) if not String.isEmpty(loc) => Ok(loc)
            case _ => Err("Expected non-empty redirect 'Location' header")
        };
        Endpoint.Endpoint({
            method                 = r#method,
            pattern                = r#pattern,
            summary                = r#summary,
            description            = r#description,
            tags                   = r#tags,
            auth                   = r#auth,
            params                 = r#params,
            invariants             = r#invariants,
            requestMediaType       = r#requestMediaType,
            decodeRequest          = r#decodeRequest,
            encodeUrl              = r#encodeUrl,
            encodeRequest          = r#encodeRequest,
            sampleInput            = r#sampleInput,
            sampleUrl              = r#sampleUrl,
            sampleRequestBody      = r#sampleRequestBody,
            requestSchema          = r#requestSchema,
            invalidPayloads        = r#invalidPayloads,
            invalidRawPayloads     = r#invalidRawPayloads,
            responseStatus         = status,
            responseMediaType      = None,
            encodeResponse         = loc -> Response.redirect(loc) |> Response.withStatus(status),
            decodeResponse         = decoder,
            verifyContractResponse = res -> Result.map(_ -> (), decoder(res)),
            responseSchema         = None,
            errors                 = r#errors
        })
    }

    ///
    /// Convenience shorthand for `Endpoint.redirectResponse(Status.seeOther())` (`303 See Other` PRG).
    ///
    pub def seeOtherResponse(ep: Endpoint[inp, oldOut]): Endpoint[inp, String] =
        redirectResponse(Status.seeOther(), ep)

    ///
    /// Declares that this endpoint returns `204 No Content`.
    ///
    pub def noContentResponse(ep: Endpoint[inp, oldOut]): Endpoint[inp, Unit] = {
        let Endpoint.Endpoint(r) = ep;
        Endpoint.Endpoint({
            method                 = r#method,
            pattern                = r#pattern,
            summary                = r#summary,
            description            = r#description,
            tags                   = r#tags,
            auth                   = r#auth,
            params                 = r#params,
            invariants             = r#invariants,
            requestMediaType       = r#requestMediaType,
            decodeRequest          = r#decodeRequest,
            encodeUrl              = r#encodeUrl,
            encodeRequest          = r#encodeRequest,
            sampleInput            = r#sampleInput,
            sampleUrl              = r#sampleUrl,
            sampleRequestBody      = r#sampleRequestBody,
            requestSchema          = r#requestSchema,
            invalidPayloads        = r#invalidPayloads,
            invalidRawPayloads     = r#invalidRawPayloads,
            responseStatus         = Status.noContent(),
            responseMediaType      = None,
            encodeResponse         = _ -> Response.noContent(),
            decodeResponse         = _ -> Ok(()),
            verifyContractResponse = _ -> Ok(()),
            responseSchema         = None,
            errors                 = r#errors
        })
    }

    ///
    /// Declares that this endpoint returns a plain-text response with HTTP `status`.
    ///
    pub def textResponse(status: Status, ep: Endpoint[inp, oldOut]): Endpoint[inp, String] = {
        let Endpoint.Endpoint(r) = ep;
        Endpoint.Endpoint({
            method                 = r#method,
            pattern                = r#pattern,
            summary                = r#summary,
            description            = r#description,
            tags                   = r#tags,
            auth                   = r#auth,
            params                 = r#params,
            invariants             = r#invariants,
            requestMediaType       = r#requestMediaType,
            decodeRequest          = r#decodeRequest,
            encodeUrl              = r#encodeUrl,
            encodeRequest          = r#encodeRequest,
            sampleInput            = r#sampleInput,
            sampleUrl              = r#sampleUrl,
            sampleRequestBody      = r#sampleRequestBody,
            requestSchema          = r#requestSchema,
            invalidPayloads        = r#invalidPayloads,
            invalidRawPayloads     = r#invalidRawPayloads,
            responseStatus         = status,
            responseMediaType      = Some("text/plain"),
            encodeResponse         = s -> Response.text(s) |> Response.withStatus(status),
            decodeResponse         = res -> Ok(Response.body(res)),
            verifyContractResponse = _ -> Ok(()),
            responseSchema         = Some(Codec.schemaMeta(Codec.string() |> Codec.withName("PlainText"))),
            errors                 = r#errors
        })
    }

    ///
    /// Declares that this endpoint returns a raw `Weft.Response` directly (useful for mixed
    /// HTMX partial/redirect handlers, custom headers, or SSE streams mounted in `ContractRouter`).
    ///
    pub def rawResponse(status: Status, ep: Endpoint[inp, oldOut]): Endpoint[inp, Response] = {
        let Endpoint.Endpoint(r) = ep;
        Endpoint.Endpoint({
            method                 = r#method,
            pattern                = r#pattern,
            summary                = r#summary,
            description            = r#description,
            tags                   = r#tags,
            auth                   = r#auth,
            params                 = r#params,
            invariants             = r#invariants,
            requestMediaType       = r#requestMediaType,
            decodeRequest          = r#decodeRequest,
            encodeUrl              = r#encodeUrl,
            encodeRequest          = r#encodeRequest,
            sampleInput            = r#sampleInput,
            sampleUrl              = r#sampleUrl,
            sampleRequestBody      = r#sampleRequestBody,
            requestSchema          = r#requestSchema,
            invalidPayloads        = r#invalidPayloads,
            invalidRawPayloads     = r#invalidRawPayloads,
            responseStatus         = status,
            responseMediaType      = None,
            encodeResponse         = res -> res,
            decodeResponse         = res -> Ok(res),
            verifyContractResponse = _ -> Ok(()),
            responseSchema         = None,
            errors                 = r#errors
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

    // --- Router Mounting & Compile-Time Reverse URLs ---

    pub def mount(
        ep: Endpoint[inp, out],
        h: inp -> out \ ef1,
        router: Router[ef2]
    ): Router[ef1 + ef2 + {Req, HttpError, ValidationError}] = {
        let Endpoint.Endpoint(r) = ep;
        Router.routeWithMeta(r#method, r#pattern, meta(ep), () -> {
            let input = (r#decodeRequest)();
            let output = h(input);
            (r#encodeResponse)(output)
        }, router)
    }

    ///
    /// Type-safe reverse URL generator for `ep` given its typed input `input`
    /// (path parameter, query object, `(path, body)` tuple, or `()`).
    ///
    /// Example:
    /// ```flix
    /// Endpoint.url(orderDetailEp, 42i64) // "/orders/42"
    /// Endpoint.url(gridEp, filter)       // "/products/grid?category=coffee&page=2"
    /// ```
    ///
    pub def url(ep: Endpoint[inp, out], input: inp): String = {
        let Endpoint.Endpoint(r) = ep;
        match r#encodeUrl {
            case Some(uFn) => uFn(input)
            case None      => r#pattern
        }
    }

    ///
    /// Type-safe reverse URL generator for zero-parameter endpoints (`Endpoint[Unit, out]`).
    /// Fails at compile time if `ep` requires a typed path or query parameter!
    ///
    pub def url0(ep: Endpoint[Unit, out]): String =
        url(ep, ())

    ///
    /// Type-safe reverse URL generator appending extra `(key, value)` query parameters.
    ///
    pub def urlWithQuery(ep: Endpoint[inp, out], input: inp, extraQuery: List[(String, String)]): String = {
        let base = url(ep, input);
        if (List.isEmpty(extraQuery)) base
        else {
            let qs = Url.encodeQuery(extraQuery);
            if (String.contains({substr = "?"}, base)) "${base}&${qs}"
            else "${base}?${qs}"
        }
    }

    // --- Typed Request Construction, Sampling & Testing ---

    pub def resolvePath(pattern: String, pathParams: List[(String, String)]): String = {
        let paramMap = List.toMap(pathParams);
        let segs = String.splitOn({substr = "/"}, pattern);
        let resolved = List.map(seg ->
            if (String.startsWith({prefix = ":"}, seg)) {
                let pName = String.sliceRight({start = 1}, seg);
                Map.getWithDefault(pName, "1", paramMap)
            } else seg
        , segs);
        let joined = String.intercalate("/", resolved);
        if (String.startsWith({prefix = "/"}, joined)) joined else "/${joined}"
    }

    pub def toRequest(ep: Endpoint[inp, out], pathParams: List[(String, String)], input: inp): Request = {
        let Endpoint.Endpoint(r) = ep;
        let resolved = match (pathParams, r#encodeUrl) {
            case (Nil, Some(uFn)) => uFn(input)
            case _                => resolvePath(r#pattern, pathParams)
        };
        let baseReq = Request.make(r#method, resolved);
        match r#encodeRequest {
            case None      => baseReq
            case Some(enc) => enc(input)(baseReq)
        }
    }

    ///
    /// Deterministically generates a valid typed input for `ep` from `seed` (if `ep` has a body or `Unit` input).
    ///
    pub def sampleInput(seed: Int64, ep: Endpoint[inp, out]): Option[inp] = {
        let Endpoint.Endpoint(r) = ep;
        Option.map(gen -> gen(seed), r#sampleInput)
    }

    ///
    /// Builds a valid randomized `Request` for `m` (`EndpointMeta`) from `seed` and `pathParams`.
    ///
    pub def sampleMetaRequest(seed: Int64, pathParams: List[(String, String)], m: EndpointMeta): Request = {
        let EndpointMeta.EndpointMeta(r) = m;
        let resolved = match (pathParams, r#sampleUrl) {
            case (Nil, Some(uGen)) => uGen(seed)
            case _                 => resolvePath(r#pattern, pathParams)
        };
        let baseReq = Request.make(r#method, resolved);
        match r#sampleRequestBody {
            case None => baseReq
            case Some(gen) =>
                let (ct, body) = gen(seed);
                baseReq
                    |> Request.withHeader("Content-Type", ct)
                    |> Request.withBody(body)
        }
    }

    ///
    /// Builds all synthesized negative/invalid `Request`s for `m` (`EndpointMeta`).
    ///
    pub def invalidMetaRequests(pathParams: List[(String, String)], m: EndpointMeta): List[(String, Request)] = {
        let EndpointMeta.EndpointMeta(r) = m;
        let resolved = resolvePath(r#pattern, pathParams);
        List.map(match (lbl, ct, rawBody) -> {
            let req = Request.make(r#method, resolved)
                |> Request.withHeader("Content-Type", ct)
                |> Request.withBody(rawBody);
            (lbl, req)
        }, r#invalidRawPayloads)
    }

    ///
    /// Verifies that `res` conforms to `m`'s output contract whenever `res` has `m`'s declared success status.
    ///
    pub def verifyMetaResponse(m: EndpointMeta, res: Response): Result[String, Unit] = {
        let EndpointMeta.EndpointMeta(r) = m;
        (r#verifyContractResponse)(res)
    }

    pub def testCall(ep: Endpoint[inp, out], input: inp, app: App[ef]): Response \ ef =
        app(toRequest(ep, Nil, input))

    pub def testCallWithParams(
        ep: Endpoint[inp, out],
        pathParams: List[(String, String)],
        input: inp,
        app: App[ef]
    ): Response \ ef =
        app(toRequest(ep, pathParams, input))

    pub def decodeResponse(ep: Endpoint[inp, out], res: Response): Result[String, out] = {
        let Endpoint.Endpoint(r) = ep;
        let expectedCode = Status.code(r#responseStatus);
        let actualCode = Response.statusCode(res);
        if (actualCode != expectedCode)
            Err("Expected HTTP ${expectedCode} for ${r#method} ${r#pattern}, got ${actualCode}. Body: ${Response.body(res)}")
        else
            (r#decodeResponse)(res)
    }

    pub def testCallDecoded(ep: Endpoint[inp, out], input: inp, app: App[ef]): Result[String, out] \ ef =
        decodeResponse(ep, testCall(ep, input, app))

    pub def testInvalidPayloads(
        ep: Endpoint[inp, out],
        pathParams: List[(String, String)],
        transformReq: Request -> Request \ ef2,
        app: App[ef1]
    ): List[(String, Response)] \ ef1 + ef2 = {
        let m = meta(ep);
        List.map(match (label, req) -> (label, app(transformReq(req))), invalidMetaRequests(pathParams, m))
    }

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

    pub def meta(ep: Endpoint[inp, out]): EndpointMeta = {
        let Endpoint.Endpoint(r) = ep;
        EndpointMeta.EndpointMeta({
            method                 = r#method,
            pattern                = r#pattern,
            summary                = r#summary,
            description            = r#description,
            tags                   = r#tags,
            auth                   = r#auth,
            params                 = r#params,
            invariants             = r#invariants,
            requestMediaType       = r#requestMediaType,
            requestSchema          = r#requestSchema,
            sampleUrl              = r#sampleUrl,
            sampleRequestBody      = r#sampleRequestBody,
            responseStatus         = r#responseStatus,
            responseMediaType      = r#responseMediaType,
            responseSchema         = r#responseSchema,
            verifyContractResponse = r#verifyContractResponse,
            errors                 = r#errors,
            invalidPayloads        = r#invalidPayloads,
            invalidRawPayloads     = r#invalidRawPayloads
        })
    }

    pub def prefixMeta(p: String, m: EndpointMeta): EndpointMeta = {
        let EndpointMeta.EndpointMeta(r) = m;
        EndpointMeta.EndpointMeta({
            pattern   = Url.joinPaths(p, r#pattern),
            sampleUrl = Option.map(uGen -> seed -> Url.joinPaths(p, uGen(seed)), r#sampleUrl)
            | r
        })
    }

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
                    let mediaType = Option.getWithDefault("application/json", r#requestMediaType);
                    OpenApi.withContentRequestBody(mediaType, refOrInline, true, op3)
            };
            let statusCode = Status.code(r#responseStatus);
            let statusReason = Status.reason(r#responseStatus);
            let op5 = match (r#responseMediaType, r#responseSchema) {
                case (Some("text/html"), _) =>
                    OpenApi.withHtmlResponse(statusCode, statusReason, op4)
                case (Some(mt), Some(sm)) =>
                    let refOrInline = if (Codec.metaName(sm) != "Anonymous")
                        OpenApi.refSchema(Codec.metaName(sm))
                    else
                        Codec.metaSchema(sm);
                    OpenApi.withContentResponse(statusCode, statusReason, mt, refOrInline, op4)
                case (_, Some(sm)) =>
                    let refOrInline = if (Codec.metaName(sm) != "Anonymous")
                        OpenApi.refSchema(Codec.metaName(sm))
                    else
                        Codec.metaSchema(sm);
                    OpenApi.withJsonResponse(statusCode, statusReason, refOrInline, op4)
                case _ =>
                    OpenApi.withEmptyResponse(statusCode, statusReason, op4)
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
    pub def metaRequestMediaType(m: EndpointMeta): Option[String] = let EndpointMeta.EndpointMeta(r) = m; r#requestMediaType
    pub def metaRequestSchema(m: EndpointMeta): Option[SchemaMeta] = let EndpointMeta.EndpointMeta(r) = m; r#requestSchema
    pub def metaResponseStatus(m: EndpointMeta): Status          = let EndpointMeta.EndpointMeta(r) = m; r#responseStatus
    pub def metaResponseMediaType(m: EndpointMeta): Option[String] = let EndpointMeta.EndpointMeta(r) = m; r#responseMediaType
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
