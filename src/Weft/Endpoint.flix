pub mod Weft.Endpoint {
    use Util.Json
    use Weft.App
    use Weft.Codec
    use Weft.Codec.SchemaMeta
    use Weft.Endpoint
    use Weft.Endpoint.AuthSpec
    use Weft.Endpoint.EndpointMeta
    use Weft.Endpoint.ErrorSpec
    use Weft.Headers
    use Weft.HttpError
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
    use Weft.View

    ///
    /// First-class typed HTTP endpoint contract uniting JSON APIs, HTML/HTMX forms,
    /// SSR views, and PRG redirects:
    /// - Route method + path pattern (stored in embedded `EndpointMeta`)
    /// - Typed request decoding (`jsonBody`, `formBody`, `pathCodec`, `queryCodec`, `withJsonBody`, `withFormBody`)
    /// - Typed response encoding (`jsonResponse`, `htmlResponse`, `redirectResponse`, `textResponse`, `noContentResponse`, `rawResponse`)
    /// - Zero-drift OpenAPI 3.1 metadata, auth requirements, error statuses, and business invariants
    /// - Compile-time reverse URLs (`Endpoint.url`) and deterministic contract fuzzing
    ///
    pub enum Endpoint[inp, out] {
        case Endpoint({
            meta           = EndpointMeta,
            decodeRequest  = Unit -> inp \ {Req, HttpError, ValidationError},
            encodeUrl      = Option[inp -> String],
            encodeRequest  = Option[inp -> Request -> Request],
            sampleInput    = Option[Int64 -> inp],
            encodeResponse = out -> Response,
            decodeResponse = Response -> Result[String, out]
        })
    }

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

    pub enum ErrorSpec {
        case ErrorSpec({
            status      = Status,
            description = String,
            schema      = Option[Schema]
        })
    }

    ///
    /// Type-erased metadata & generative contract verifier snapshot embedded in every `Endpoint[inp, out]`.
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
        let m = EndpointMeta.EndpointMeta({
            method                 = method,
            pattern                = normalized,
            summary                = "${method} ${normalized}",
            description            = None,
            tags                   = Nil,
            auth                   = AuthSpec.Public,
            params                 = autoPathParams,
            invariants             = Nil,
            requestMediaType       = None,
            requestSchema          = None,
            sampleUrl              = None,
            sampleRequestBody      = None,
            responseStatus         = Status.noContent(),
            responseMediaType      = None,
            responseSchema         = None,
            verifyContractResponse = _ -> Ok(()),
            errors                 = Nil,
            invalidPayloads        = Nil,
            invalidRawPayloads     = Nil
        });
        Endpoint.Endpoint({
            meta           = m,
            decodeRequest  = () -> (),
            encodeUrl      = None,
            encodeRequest  = None,
            sampleInput    = Some(_ -> ()),
            encodeResponse = _ -> Response.noContent(),
            decodeResponse = _ -> Ok(())
        })
    }

    pub def get(pattern: String): Endpoint[Unit, Unit]    = make(Method.Get, pattern)
    pub def post(pattern: String): Endpoint[Unit, Unit]   = make(Method.Post, pattern)
    pub def put(pattern: String): Endpoint[Unit, Unit]    = make(Method.Put, pattern)
    pub def patch(pattern: String): Endpoint[Unit, Unit]  = make(Method.Patch, pattern)
    pub def delete(pattern: String): Endpoint[Unit, Unit] = make(Method.Delete, pattern)

    // --- Internal Structural Updaters ---

    def mapMeta(f: EndpointMeta -> EndpointMeta, ep: Endpoint[inp, out]): Endpoint[inp, out] = {
        let Endpoint.Endpoint(r) = ep;
        Endpoint.Endpoint({ meta = f(r#meta) | r })
    }

    def withInput(
        nextMeta: EndpointMeta,
        decodeReq: Unit -> newInp \ {Req, HttpError, ValidationError},
        encUrl: Option[newInp -> String],
        encReq: Option[newInp -> Request -> Request],
        genInp: Option[Int64 -> newInp],
        ep: Endpoint[oldInp, out]
    ): Endpoint[newInp, out] = {
        let Endpoint.Endpoint(r) = ep;
        Endpoint.Endpoint({
            meta           = nextMeta,
            decodeRequest  = decodeReq,
            encodeUrl      = encUrl,
            encodeRequest  = encReq,
            sampleInput    = genInp,
            encodeResponse = r#encodeResponse,
            decodeResponse = r#decodeResponse
        })
    }

    def withOutput(
        nextMeta: EndpointMeta,
        encRes: newOut -> Response,
        decRes: Response -> Result[String, newOut],
        ep: Endpoint[inp, oldOut]
    ): Endpoint[inp, newOut] = {
        let Endpoint.Endpoint(r) = ep;
        Endpoint.Endpoint({
            meta           = nextMeta,
            decodeRequest  = r#decodeRequest,
            encodeUrl      = r#encodeUrl,
            encodeRequest  = r#encodeRequest,
            sampleInput    = r#sampleInput,
            encodeResponse = encRes,
            decodeResponse = decRes
        })
    }

    // --- Input Contract Combinators (JSON & HTML/HTMX Forms) ---

    pub def jsonBody(codec: Codec[newInp], ep: Endpoint[oldInp, out]): Endpoint[newInp, out] = {
        let Endpoint.Endpoint(r) = ep;
        let EndpointMeta.EndpointMeta(m) = r#meta;
        let errs2 = m#errors
            |> addErrorIfAbsent(Status.badRequest(), "Malformed JSON payload", None)
            |> addErrorIfAbsent(Status.unprocessableEntity(), "Validation failed", None);
        let invalids = Codec.invalidExamples(codec);
        let rawInvalids =
            ("malformed JSON syntax", "application/json", "{malformed_json:") ::
            List.map(match (lbl, j) -> (lbl, "application/json", Json.toCompactString(j)), invalids);
        let nextMeta = EndpointMeta.EndpointMeta({
            requestMediaType   = Some("application/json"),
            requestSchema      = Some(Codec.schemaMeta(codec)),
            sampleRequestBody  = Some(seed -> ("application/json", Codec.encodeString(codec, Codec.generate(seed, codec)))),
            invalidPayloads    = invalids,
            invalidRawPayloads = rawInvalids,
            errors             = errs2
            | m
        });
        withInput(
            nextMeta,
            () -> Codec.decodeJsonStringOrFail(codec, Req.body()),
            None,
            Some(v -> req -> req |> Request.withHeader("Content-Type", "application/json") |> Request.withBody(Codec.encodeString(codec, v))),
            Some(seed -> Codec.generate(seed, codec)),
            ep
        )
    }

    pub def formBody(codec: Codec[newInp], ep: Endpoint[oldInp, out]): Endpoint[newInp, out] = {
        let Endpoint.Endpoint(r) = ep;
        let EndpointMeta.EndpointMeta(m) = r#meta;
        let errs = addErrorIfAbsent(Status.unprocessableEntity(), "Form validation failed", None, m#errors);
        let formInvalids = Codec.invalidFormExamples(codec)
            |> List.map(match (lbl, rawForm) -> (lbl, "application/x-www-form-urlencoded", rawForm));
        let nextMeta = EndpointMeta.EndpointMeta({
            requestMediaType   = Some("application/x-www-form-urlencoded"),
            requestSchema      = Some(Codec.schemaMeta(codec)),
            sampleRequestBody  = Some(seed -> ("application/x-www-form-urlencoded", Codec.encodeFormString(codec, Codec.generate(seed, codec)))),
            invalidPayloads    = Codec.invalidExamples(codec),
            invalidRawPayloads = formInvalids,
            errors             = errs
            | m
        });
        withInput(
            nextMeta,
            () -> Codec.decodeFormStringOrFail(codec, Req.body()),
            None,
            Some(v -> req -> req |> Request.withHeader("Content-Type", "application/x-www-form-urlencoded") |> Request.withBody(Codec.encodeFormString(codec, v))),
            Some(seed -> Codec.generate(seed, codec)),
            ep
        )
    }

    // --- Typed Path & Query Parameter Codecs + Combined Body Combinators ---

    pub def pathCodec(
        paramNameStr: String,
        codec: Codec[p],
        desc: String,
        ep: Endpoint[Unit, out]
    ): Endpoint[p, out] = {
        let Endpoint.Endpoint(r) = ep;
        let EndpointMeta.EndpointMeta(m) = r#meta;
        let filtered = List.filter(p -> paramName(p) != paramNameStr, m#params);
        let oaParam = OpenApi.pathParam(paramNameStr, Codec.schema(codec), desc);
        let errs = addErrorIfAbsent(Status.badRequest(), "Invalid path parameter '${paramNameStr}'", None, m#errors);
        let urlFn = (v: p) -> resolvePath(m#pattern, (paramNameStr, Codec.encodeText(codec, v)) :: Nil);
        let nextMeta = EndpointMeta.EndpointMeta({
            params    = List.append(filtered, oaParam :: Nil),
            sampleUrl = Some(seed -> urlFn(Codec.generate(seed, codec))),
            errors    = errs
            | m
        });
        withInput(
            nextMeta,
            () -> decodePathSegment(paramNameStr, codec),
            Some(urlFn),
            None,
            Some(seed -> Codec.generate(seed, codec)),
            ep
        )
    }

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
        let EndpointMeta.EndpointMeta(m) = r#meta;
        let filtered = List.filter(p -> paramName(p) != name1 and paramName(p) != name2, m#params);
        let pA = OpenApi.pathParam(name1, Codec.schema(codec1), desc1);
        let pB = OpenApi.pathParam(name2, Codec.schema(codec2), desc2);
        let errs = addErrorIfAbsent(Status.badRequest(), "Invalid path parameters", None, m#errors);
        let urlFn = (pair: (p1, p2)) -> {
            let (v1, v2) = pair;
            resolvePath(m#pattern, (name1, Codec.encodeText(codec1, v1)) :: (name2, Codec.encodeText(codec2, v2)) :: Nil)
        };
        let genPair = (seed: Int64) -> (Codec.generate(seed, codec1), Codec.generate(Codec.mixSeed(seed, 7i64), codec2));
        let nextMeta = EndpointMeta.EndpointMeta({
            params    = List.append(filtered, pA :: pB :: Nil),
            sampleUrl = Some(seed -> urlFn(genPair(seed))),
            errors    = errs
            | m
        });
        withInput(
            nextMeta,
            () -> (decodePathSegment(name1, codec1), decodePathSegment(name2, codec2)),
            Some(urlFn),
            None,
            Some(genPair),
            ep
        )
    }

    pub def queryCodec(qCodec: Codec[q], ep: Endpoint[Unit, out]): Endpoint[q, out] = {
        let Endpoint.Endpoint(r) = ep;
        let EndpointMeta.EndpointMeta(m) = r#meta;
        let qParams = List.map(fm ->
            OpenApi.queryParam(
                Codec.fieldName(fm),
                Codec.fieldSchema(fm),
                Codec.fieldRequired(fm),
                Option.getWithDefault("Query parameter ${Codec.fieldName(fm)}", Codec.fieldDescription(fm))
            )
        , Codec.fields(qCodec));
        let errs = addErrorIfAbsent(Status.unprocessableEntity(), "Invalid query parameters", None, m#errors);
        let urlFn = (qVal: q) -> {
            let qs = Codec.encodeFormString(qCodec, qVal);
            if (String.isEmpty(qs)) m#pattern else "${m#pattern}?${qs}"
        };
        let nextMeta = EndpointMeta.EndpointMeta({
            params    = List.append(m#params, qParams),
            sampleUrl = Some(seed -> urlFn(Codec.generate(seed, qCodec))),
            errors    = errs
            | m
        });
        withInput(
            nextMeta,
            () -> Codec.decodeFormMultiMapOrFail(qCodec, Req.queryParamsAll()),
            Some(urlFn),
            None,
            Some(seed -> Codec.generate(seed, qCodec)),
            ep
        )
    }

    pub def withJsonBody(bCodec: Codec[b], ep: Endpoint[p, out]): Endpoint[(p, b), out] = {
        let Endpoint.Endpoint(r) = ep;
        let EndpointMeta.EndpointMeta(m) = r#meta;
        let errs2 = m#errors
            |> addErrorIfAbsent(Status.badRequest(), "Malformed JSON payload", None)
            |> addErrorIfAbsent(Status.unprocessableEntity(), "Validation failed", None);
        let invalids = Codec.invalidExamples(bCodec);
        let rawInvalids =
            ("malformed JSON syntax", "application/json", "{malformed_json:") ::
            List.map(match (lbl, j) -> (lbl, "application/json", Json.toCompactString(j)), invalids);
        let nextMeta = EndpointMeta.EndpointMeta({
            requestMediaType   = Some("application/json"),
            requestSchema      = Some(Codec.schemaMeta(bCodec)),
            sampleRequestBody  = Some(seed -> ("application/json", Codec.encodeString(bCodec, Codec.generate(seed, bCodec)))),
            invalidPayloads    = invalids,
            invalidRawPayloads = rawInvalids,
            errors             = errs2
            | m
        });
        withInput(
            nextMeta,
            () -> { let pVal = (r#decodeRequest)(); let bVal = Codec.decodeJsonStringOrFail(bCodec, Req.body()); (pVal, bVal) },
            Option.map(uFn -> (pair: (p, b)) -> uFn(fst(pair)), r#encodeUrl),
            Some(pair -> req -> req |> Request.withHeader("Content-Type", "application/json") |> Request.withBody(Codec.encodeString(bCodec, snd(pair)))),
            Option.map(pGen -> (seed: Int64) -> (pGen(seed), Codec.generate(Codec.mixSeed(seed, 13i64), bCodec)), r#sampleInput),
            ep
        )
    }

    pub def withFormBody(bCodec: Codec[b], ep: Endpoint[p, out]): Endpoint[(p, b), out] = {
        let Endpoint.Endpoint(r) = ep;
        let EndpointMeta.EndpointMeta(m) = r#meta;
        let errs = addErrorIfAbsent(Status.unprocessableEntity(), "Form validation failed", None, m#errors);
        let formInvalids = Codec.invalidFormExamples(bCodec)
            |> List.map(match (lbl, rawForm) -> (lbl, "application/x-www-form-urlencoded", rawForm));
        let nextMeta = EndpointMeta.EndpointMeta({
            requestMediaType   = Some("application/x-www-form-urlencoded"),
            requestSchema      = Some(Codec.schemaMeta(bCodec)),
            sampleRequestBody  = Some(seed -> ("application/x-www-form-urlencoded", Codec.encodeFormString(bCodec, Codec.generate(seed, bCodec)))),
            invalidPayloads    = Codec.invalidExamples(bCodec),
            invalidRawPayloads = formInvalids,
            errors             = errs
            | m
        });
        withInput(
            nextMeta,
            () -> { let pVal = (r#decodeRequest)(); let bVal = Codec.decodeFormStringOrFail(bCodec, Req.body()); (pVal, bVal) },
            Option.map(uFn -> (pair: (p, b)) -> uFn(fst(pair)), r#encodeUrl),
            Some(pair -> req -> req |> Request.withHeader("Content-Type", "application/x-www-form-urlencoded") |> Request.withBody(Codec.encodeFormString(bCodec, snd(pair)))),
            Option.map(pGen -> (seed: Int64) -> (pGen(seed), Codec.generate(Codec.mixSeed(seed, 17i64), bCodec)), r#sampleInput),
            ep
        )
    }

    def decodePathSegment(paramNameStr: String, codec: Codec[p]): p \ {Req, HttpError} =
        match Req.param(paramNameStr) {
            case None => HttpError.badRequest("Missing path parameter '${paramNameStr}'")
            case Some(rawVal) =>
                match Codec.decodeText(paramNameStr, codec, rawVal) {
                    case Ok(v)     => v
                    case Err(errs) => HttpError.badRequest("Invalid path parameter '${paramNameStr}': ${ValidationError.summary(errs)}")
                }
        }

    // --- Output Contract Combinators (JSON, HTML/SSR, Redirect, Text, Raw) ---

    pub def jsonResponse(status: Status, codec: Codec[newOut], ep: Endpoint[inp, oldOut]): Endpoint[inp, newOut] = {
        let Endpoint.Endpoint(r) = ep;
        let EndpointMeta.EndpointMeta(m) = r#meta;
        let decoder = res -> match Json.parse(Response.body(res)) {
            case Err(e) => Err("Response is not valid JSON: ${e}")
            case Ok(j)  => match Codec.decode(codec, j) {
                case Ok(v)     => Ok(v)
                case Err(errs) => Err("Response violated output codec: ${ValidationError.summary(errs)}")
            }
        };
        let nextMeta = EndpointMeta.EndpointMeta({
            responseStatus         = status,
            responseMediaType      = Some("application/json"),
            responseSchema         = Some(Codec.schemaMeta(codec)),
            verifyContractResponse = res -> Result.map(_ -> (), decoder(res))
            | m
        });
        withOutput(nextMeta, v -> Response.encodeJsonWithStatus(status, Codec.encode(codec, v)), decoder, ep)
    }

    pub def htmlResponse(status: Status, ep: Endpoint[inp, oldOut]): Endpoint[inp, View] = {
        let Endpoint.Endpoint(r) = ep;
        let EndpointMeta.EndpointMeta(m) = r#meta;
        let decoder = res -> {
            let ct = Option.getWithDefault("", Headers.get("Content-Type", Response.headers(res)));
            if (String.contains({substr = "text/html"}, String.toLowerCase(ct)))
                Ok(View.raw(Response.body(res)))
            else
                Err("Expected Content-Type containing 'text/html', got '${ct}'")
        };
        let nextMeta = EndpointMeta.EndpointMeta({
            responseStatus         = status,
            responseMediaType      = Some("text/html"),
            responseSchema         = None,
            verifyContractResponse = res -> Result.map(_ -> (), decoder(res))
            | m
        });
        withOutput(nextMeta, doc -> View.toResponseWithStatus(status, doc), decoder, ep)
    }

    pub def redirectResponse(status: Status, ep: Endpoint[inp, oldOut]): Endpoint[inp, String] = {
        let Endpoint.Endpoint(r) = ep;
        let EndpointMeta.EndpointMeta(m) = r#meta;
        let decoder = res -> match Headers.get("Location", Response.headers(res)) {
            case Some(loc) if not String.isEmpty(loc) => Ok(loc)
            case _ => Err("Expected non-empty redirect 'Location' header")
        };
        let nextMeta = EndpointMeta.EndpointMeta({
            responseStatus         = status,
            responseMediaType      = None,
            responseSchema         = None,
            verifyContractResponse = res -> Result.map(_ -> (), decoder(res))
            | m
        });
        withOutput(nextMeta, loc -> Response.redirect(loc) |> Response.withStatus(status), decoder, ep)
    }

    pub def seeOtherResponse(ep: Endpoint[inp, oldOut]): Endpoint[inp, String] =
        redirectResponse(Status.seeOther(), ep)

    pub def noContentResponse(ep: Endpoint[inp, oldOut]): Endpoint[inp, Unit] = {
        let Endpoint.Endpoint(r) = ep;
        let EndpointMeta.EndpointMeta(m) = r#meta;
        let nextMeta = EndpointMeta.EndpointMeta({
            responseStatus         = Status.noContent(),
            responseMediaType      = None,
            responseSchema         = None,
            verifyContractResponse = _ -> Ok(())
            | m
        });
        withOutput(nextMeta, _ -> Response.noContent(), _ -> Ok(()), ep)
    }

    pub def textResponse(status: Status, ep: Endpoint[inp, oldOut]): Endpoint[inp, String] = {
        let Endpoint.Endpoint(r) = ep;
        let EndpointMeta.EndpointMeta(m) = r#meta;
        let nextMeta = EndpointMeta.EndpointMeta({
            responseStatus         = status,
            responseMediaType      = Some("text/plain"),
            responseSchema         = Some(Codec.schemaMeta(Codec.string())),
            verifyContractResponse = _ -> Ok(())
            | m
        });
        withOutput(nextMeta, s -> Response.text(s) |> Response.withStatus(status), res -> Ok(Response.body(res)), ep)
    }

    pub def rawResponse(status: Status, ep: Endpoint[inp, oldOut]): Endpoint[inp, Response] = {
        let Endpoint.Endpoint(r) = ep;
        let EndpointMeta.EndpointMeta(m) = r#meta;
        let nextMeta = EndpointMeta.EndpointMeta({
            responseStatus         = status,
            responseMediaType      = None,
            responseSchema         = None,
            verifyContractResponse = _ -> Ok(())
            | m
        });
        withOutput(nextMeta, res -> res, res -> Ok(res), ep)
    }

    // --- Metadata & Documentation Combinators ---

    pub def summary(s: String, ep: Endpoint[inp, out]): Endpoint[inp, out] =
        mapMeta(m -> { let EndpointMeta.EndpointMeta(r) = m; EndpointMeta.EndpointMeta({ summary = s | r }) }, ep)

    pub def description(d: String, ep: Endpoint[inp, out]): Endpoint[inp, out] =
        mapMeta(m -> { let EndpointMeta.EndpointMeta(r) = m; EndpointMeta.EndpointMeta({ description = Some(d) | r }) }, ep)

    pub def tag(t: String, ep: Endpoint[inp, out]): Endpoint[inp, out] =
        mapMeta(m -> { let EndpointMeta.EndpointMeta(r) = m; EndpointMeta.EndpointMeta({ tags = List.append(r#tags, t :: Nil) | r }) }, ep)

    pub def requireAuth(a: AuthSpec, ep: Endpoint[inp, out]): Endpoint[inp, out] =
        mapMeta(m -> {
            let EndpointMeta.EndpointMeta(r) = m;
            let errs = match a {
                case AuthSpec.Public => r#errors
                case AuthSpec.Role(_) =>
                    r#errors
                        |> addErrorIfAbsent(Status.unauthorized(), "Authentication required", None)
                        |> addErrorIfAbsent(Status.forbidden(), "Insufficient permissions", None)
                case _ =>
                    addErrorIfAbsent(Status.unauthorized(), "Authentication required", None, r#errors)
            };
            EndpointMeta.EndpointMeta({ auth = a, errors = errs | r })
        }, ep)

    pub def bearerAuth(ep: Endpoint[inp, out]): Endpoint[inp, out]       = requireAuth(AuthSpec.Bearer, ep)
    pub def sessionAuth(ep: Endpoint[inp, out]): Endpoint[inp, out]      = requireAuth(AuthSpec.Session, ep)
    pub def requireRole(role: String, ep: Endpoint[inp, out]): Endpoint[inp, out] = requireAuth(AuthSpec.Role(role), ep)

    pub def pathParam(name: String, schema: Schema, desc: String, ep: Endpoint[inp, out]): Endpoint[inp, out] =
        mapMeta(m -> {
            let EndpointMeta.EndpointMeta(r) = m;
            let filtered = List.filter(p -> paramName(p) != name, r#params);
            EndpointMeta.EndpointMeta({ params = List.append(filtered, OpenApi.pathParam(name, schema, desc) :: Nil) | r })
        }, ep)

    pub def queryParam(name: String, schema: Schema, required: Bool, desc: String, ep: Endpoint[inp, out]): Endpoint[inp, out] =
        mapMeta(m -> {
            let EndpointMeta.EndpointMeta(r) = m;
            EndpointMeta.EndpointMeta({ params = List.append(r#params, OpenApi.queryParam(name, schema, required, desc) :: Nil) | r })
        }, ep)

    pub def headerParam(name: String, schema: Schema, required: Bool, desc: String, ep: Endpoint[inp, out]): Endpoint[inp, out] =
        mapMeta(m -> {
            let EndpointMeta.EndpointMeta(r) = m;
            EndpointMeta.EndpointMeta({ params = List.append(r#params, OpenApi.headerParam(name, schema, required, desc) :: Nil) | r })
        }, ep)

    pub def errorResponse(status: Status, desc: String, ep: Endpoint[inp, out]): Endpoint[inp, out] =
        mapMeta(m -> {
            let EndpointMeta.EndpointMeta(r) = m;
            EndpointMeta.EndpointMeta({ errors = upsertError(status, desc, None, r#errors) | r })
        }, ep)

    pub def errorJsonResponse(status: Status, desc: String, codec: Codec[e], ep: Endpoint[inp, out]): Endpoint[inp, out] =
        mapMeta(m -> {
            let EndpointMeta.EndpointMeta(r) = m;
            EndpointMeta.EndpointMeta({ errors = upsertError(status, desc, Some(Codec.schema(codec)), r#errors) | r })
        }, ep)

    pub def invariant(rule: String, ep: Endpoint[inp, out]): Endpoint[inp, out] =
        mapMeta(m -> {
            let EndpointMeta.EndpointMeta(r) = m;
            EndpointMeta.EndpointMeta({ invariants = List.append(r#invariants, rule :: Nil) | r })
        }, ep)

    // --- Router Mounting & Compile-Time Reverse URLs ---

    pub def mount(
        ep: Endpoint[inp, out],
        h: inp -> out \ ef1,
        router: Router[ef2]
    ): Router[ef1 + ef2 + {Req, HttpError, ValidationError}] = {
        let Endpoint.Endpoint(r) = ep;
        let EndpointMeta.EndpointMeta(m) = r#meta;
        Router.routeWithMeta(m#method, m#pattern, r#meta, () -> {
            let input = (r#decodeRequest)();
            let output = h(input);
            (r#encodeResponse)(output)
        }, router)
    }

    pub def url(ep: Endpoint[inp, out], input: inp): String = {
        let Endpoint.Endpoint(r) = ep;
        match r#encodeUrl {
            case Some(uFn) => uFn(input)
            case None      => metaPattern(r#meta)
        }
    }

    pub def url0(ep: Endpoint[Unit, out]): String =
        url(ep, ())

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
                Url.encodePathSegment(Map.getWithDefault(pName, "1", paramMap))
            } else seg
        , segs);
        let joined = String.intercalate("/", resolved);
        if (String.startsWith({prefix = "/"}, joined)) joined else "/${joined}"
    }

    pub def toRequest(ep: Endpoint[inp, out], pathParams: List[(String, String)], input: inp): Request = {
        let Endpoint.Endpoint(r) = ep;
        let EndpointMeta.EndpointMeta(m) = r#meta;
        let resolved = match (pathParams, r#encodeUrl) {
            case (Nil, Some(uFn)) => uFn(input)
            case _                => resolvePath(m#pattern, pathParams)
        };
        let baseReq = Request.make(m#method, resolved);
        match r#encodeRequest {
            case None      => baseReq
            case Some(enc) => enc(input)(baseReq)
        }
    }

    pub def sampleInput(seed: Int64, ep: Endpoint[inp, out]): Option[inp] = {
        let Endpoint.Endpoint(r) = ep;
        Option.map(gen -> gen(seed), r#sampleInput)
    }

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
                baseReq |> Request.withHeader("Content-Type", ct) |> Request.withBody(body)
        }
    }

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
        let EndpointMeta.EndpointMeta(m) = r#meta;
        let expectedCode = Status.code(m#responseStatus);
        let actualCode = Response.statusCode(res);
        if (actualCode != expectedCode)
            Err("Expected HTTP ${expectedCode} for ${m#method} ${m#pattern}, got ${actualCode}. Body: ${Response.body(res)}")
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

    // --- Metadata Extraction & OpenAPI Generation ---

    ///
    /// Collects all distinct named `SchemaMeta` values referenced by `eps`.
    ///
    pub def collectSchemas(eps: List[EndpointMeta]): List[SchemaMeta] = {
        let rawSchemas = List.flatMap(em -> {
            let reqList = match metaRequestSchema(em) {
                case Some(sm) if Codec.metaName(sm) != "Anonymous" => sm :: Nil
                case _                                             => Nil
            };
            let resList = match metaResponseSchema(em) {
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

    def extractPatternParams(weftPattern: String): List[String] =
        String.splitOn({substr = "/"}, weftPattern)
            |> List.filterMap(seg ->
                if (String.startsWith({prefix = ":"}, seg))
                    Some(String.sliceRight({start = 1}, seg))
                else if (String.startsWith({prefix = "*"}, seg)) {
                    let n = String.sliceRight({start = 1}, seg);
                    if (String.isEmpty(n)) None else Some(n)
                } else
                    None
            )

    pub def meta(ep: Endpoint[inp, out]): EndpointMeta = {
        let Endpoint.Endpoint(r) = ep;
        r#meta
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
        if (r#method != reqMethod) false
        else {
            let cleanPath = match String.indexOfLeft({substr = "?"}, reqPath) {
                case Some(idx) => String.sliceLeft({end = idx}, reqPath)
                case None      => reqPath
            };
            matchSegments(Url.splitPattern(r#pattern), Url.splitPath(cleanPath))
        }
    }

    def matchSegments(pat: List[String], req: List[String]): Bool = match (pat, req) {
        case (Nil, Nil) => true
        case (p :: _, _) if String.startsWith({prefix = "*"}, p) => true
        case (p :: pt, _ :: rt) if String.startsWith({prefix = ":"}, p) => matchSegments(pt, rt)
        case (p :: pt, r :: rt) if p == r => matchSegments(pt, rt)
        case _ => false
    }

    def schemaRefOrInline(sm: SchemaMeta): Schema =
        if (Codec.metaName(sm) != "Anonymous") OpenApi.refSchema(Codec.metaName(sm))
        else Codec.metaSchema(sm)

    def registerNamedSchema(smOpt: Option[SchemaMeta], spec: OpenApi): OpenApi =
        match smOpt {
            case Some(sm) if Codec.metaName(sm) != "Anonymous" =>
                OpenApi.withSchema(Codec.metaName(sm), Codec.metaSchema(sm), spec)
            case _ => spec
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
            let spec3 = spec1
                |> registerNamedSchema(r#requestSchema)
                |> registerNamedSchema(r#responseSchema);

            let op0 = OpenApi.emptyOperation(r#summary);
            let op1 = match r#description {
                case Some(d) => OpenApi.withOpDescription(d, op0)
                case None    => op0
            };
            let op2 = List.foldLeft((o, t) -> OpenApi.withTag(t, o), op1, r#tags);
            let declaredParamNames = List.foldLeft((s, p) -> Set.insert(OpenApi.paramName(p), s), Set.empty(), r#params);
            let autoPathParams = extractPatternParams(r#pattern)
                |> List.filter(pName -> not Set.memberOf(pName, declaredParamNames))
                |> List.map(pName -> OpenApi.pathParam(pName, OpenApi.stringSchema(), "Path parameter ${pName}"));
            let op3 = List.foldLeft((o, p) -> OpenApi.withParam(p, o), op2, List.append(autoPathParams, r#params));
            let op4 = match r#requestSchema {
                case None     => op3
                case Some(sm) =>
                    let mediaType = Option.getWithDefault("application/json", r#requestMediaType);
                    OpenApi.withContentRequestBody(mediaType, schemaRefOrInline(sm), true, op3)
            };
            let statusCode = Status.code(r#responseStatus);
            let statusReason = Status.reason(r#responseStatus);
            let op5 = match (r#responseMediaType, r#responseSchema) {
                case (Some("text/html"), _) =>
                    OpenApi.withHtmlResponse(statusCode, statusReason, op4)
                case (Some(mt), Some(sm)) =>
                    OpenApi.withContentResponse(statusCode, statusReason, mt, schemaRefOrInline(sm), op4)
                case (_, Some(sm)) =>
                    OpenApi.withJsonResponse(statusCode, statusReason, schemaRefOrInline(sm), op4)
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

    pub def metaMethod(m: EndpointMeta): Method                    = let EndpointMeta.EndpointMeta(r) = m; r#method
    pub def metaPattern(m: EndpointMeta): String                   = let EndpointMeta.EndpointMeta(r) = m; r#pattern
    pub def metaSummary(m: EndpointMeta): String                   = let EndpointMeta.EndpointMeta(r) = m; r#summary
    pub def metaDescription(m: EndpointMeta): Option[String]       = let EndpointMeta.EndpointMeta(r) = m; r#description
    pub def metaTags(m: EndpointMeta): List[String]                = let EndpointMeta.EndpointMeta(r) = m; r#tags
    pub def metaAuth(m: EndpointMeta): AuthSpec                    = let EndpointMeta.EndpointMeta(r) = m; r#auth
    pub def metaParams(m: EndpointMeta): List[Param]               = let EndpointMeta.EndpointMeta(r) = m; r#params
    pub def metaInvariants(m: EndpointMeta): List[String]          = let EndpointMeta.EndpointMeta(r) = m; r#invariants
    pub def metaRequestMediaType(m: EndpointMeta): Option[String]  = let EndpointMeta.EndpointMeta(r) = m; r#requestMediaType
    pub def metaRequestSchema(m: EndpointMeta): Option[SchemaMeta] = let EndpointMeta.EndpointMeta(r) = m; r#requestSchema
    pub def metaResponseStatus(m: EndpointMeta): Status            = let EndpointMeta.EndpointMeta(r) = m; r#responseStatus
    pub def metaResponseMediaType(m: EndpointMeta): Option[String] = let EndpointMeta.EndpointMeta(r) = m; r#responseMediaType
    pub def metaResponseSchema(m: EndpointMeta): Option[SchemaMeta]= let EndpointMeta.EndpointMeta(r) = m; r#responseSchema
    pub def metaErrors(m: EndpointMeta): List[ErrorSpec]           = let EndpointMeta.EndpointMeta(r) = m; r#errors
    pub def metaInvalidPayloads(m: EndpointMeta): List[(String, Json)] = let EndpointMeta.EndpointMeta(r) = m; r#invalidPayloads

    pub def errorStatus(e: ErrorSpec): Status                      = let ErrorSpec.ErrorSpec(r) = e; r#status
    pub def errorDescription(e: ErrorSpec): String                 = let ErrorSpec.ErrorSpec(r) = e; r#description
    pub def errorSchema(e: ErrorSpec): Option[Schema]              = let ErrorSpec.ErrorSpec(r) = e; r#schema

    pub def metaKey(m: EndpointMeta): String =
        "${metaMethod(m)} ${metaPattern(m)}"

    // --- Internal Helpers ---

    def addErrorIfAbsent(status: Status, desc: String, sc: Option[Schema], xs: List[ErrorSpec]): List[ErrorSpec] = {
        let code = Status.code(status);
        if (List.exists(e -> Status.code(errorStatus(e)) == code, xs)) xs
        else List.append(xs, ErrorSpec.ErrorSpec({ status = status, description = desc, schema = sc }) :: Nil)
    }

    def upsertError(status: Status, desc: String, sc: Option[Schema], xs: List[ErrorSpec]): List[ErrorSpec] = {
        let code = Status.code(status);
        let filtered = List.filter(e -> Status.code(errorStatus(e)) != code, xs);
        List.append(filtered, ErrorSpec.ErrorSpec({ status = status, description = desc, schema = sc }) :: Nil)
    }

    def paramName(p: Param): String = {
        let Param.Param(r) = p;
        r#name
    }

    def extractPathParams(pattern: String): List[String] =
        String.splitOn({substr = "/"}, pattern)
            |> List.filterMap(seg ->
                if (String.startsWith({prefix = ":"}, seg)) Some(String.sliceRight({start = 1}, seg))
                else None
            )

}
