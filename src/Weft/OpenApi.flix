pub mod Weft.OpenApi {
    use Weft.HtmlDoc
    use Weft.Json
    use Weft.OpenApi
    use Weft.OpenApi.Operation
    use Weft.OpenApi.Param
    use Weft.OpenApi.Schema
    use Weft.Response
    use Weft.Router
    use Weft.View

    ///
    /// OpenAPI 3.1.0 specification builder with automatic route scaffolding from `Weft.Router`
    /// and a built-in interactive Swagger UI endpoint (`OpenApi.routes`).
    ///
    pub enum OpenApi {
        case OpenApi({
            title           = String,
            version         = String,
            description     = Option[String],
            servers         = List[(String, String)],
            securitySchemes = Map[String, Json],
            schemas         = Map[String, Schema],
            paths           = Map[String, Map[String, Operation]]
        })
    }

    ///
    /// JSON Schema / OpenAPI 3.1 schema node.
    ///
    pub enum Schema {
        case Prim(String, Option[String])
        case EnumValues(List[String])
        case ArrayOf(Schema)
        case Obj(List[(String, Schema, Bool)])
        case Nullable(Schema)
        case Ref(String)
        case Raw(Json)
    }

    ///
    /// OpenAPI operation parameter (`path`, `query`, or `header`).
    ///
    pub enum Param {
        case Param({
            name        = String,
            location    = String,
            required    = Bool,
            description = String,
            schema      = Schema
        })
    }

    ///
    /// OpenAPI operation metadata for a single `(method, path)` endpoint.
    ///
    pub enum Operation {
        case Operation({
            summary     = String,
            description = Option[String],
            tags        = List[String],
            params      = List[Param],
            requestBody = Option[(String, Schema, Bool)],
            responses   = List[(Int32, String, Option[(String, Schema)])],
            security    = List[String]
        })
    }

    // --- Schema Constructors ---

    pub def stringSchema(): Schema                  = Schema.Prim("string", None)
    pub def emailSchema(): Schema                   = Schema.Prim("string", Some("email"))
    pub def uuidSchema(): Schema                    = Schema.Prim("string", Some("uuid"))
    pub def dateTimeSchema(): Schema                = Schema.Prim("string", Some("date-time"))
    pub def integerSchema(): Schema                 = Schema.Prim("integer", Some("int32"))
    pub def int64Schema(): Schema                   = Schema.Prim("integer", Some("int64"))
    pub def numberSchema(): Schema                  = Schema.Prim("number", Some("double"))
    pub def booleanSchema(): Schema                 = Schema.Prim("boolean", None)
    pub def enumSchema(vals: List[String]): Schema  = Schema.EnumValues(vals)
    pub def arraySchema(item: Schema): Schema       = Schema.ArrayOf(item)
    pub def objectSchema(fields: List[(String, Schema, Bool)]): Schema = Schema.Obj(fields)
    pub def nullableSchema(inner: Schema): Schema   = Schema.Nullable(inner)
    pub def refSchema(componentName: String): Schema = Schema.Ref(componentName)
    pub def rawSchema(j: Json): Schema              = Schema.Raw(j)

    // --- Parameter Constructors ---

    pub def pathParam(name: String, schema: Schema, desc: String): Param =
        Param.Param({ name = name, location = "path", required = true, description = desc, schema = schema })

    pub def queryParam(name: String, schema: Schema, required: Bool, desc: String): Param =
        Param.Param({ name = name, location = "query", required = required, description = desc, schema = schema })

    pub def headerParam(name: String, schema: Schema, required: Bool, desc: String): Param =
        Param.Param({ name = name, location = "header", required = required, description = desc, schema = schema })

    // --- Operation Builders ---

    pub def operation(summary: String): Operation =
        Operation.Operation({
            summary     = summary,
            description = None,
            tags        = Nil,
            params      = Nil,
            requestBody = None,
            responses   = (200, "OK", None) :: Nil,
            security    = Nil
        })

    pub def withOpDescription(desc: String, op: Operation): Operation =
        let Operation.Operation(r) = op;
        Operation.Operation({ description = Some(desc) | r })

    pub def withTag(tag: String, op: Operation): Operation =
        let Operation.Operation(r) = op;
        Operation.Operation({ tags = List.append(r#tags, tag :: Nil) | r })

    pub def withParam(p: Param, op: Operation): Operation =
        let Operation.Operation(r) = op;
        Operation.Operation({ params = List.append(r#params, p :: Nil) | r })

    pub def withJsonRequestBody(schema: Schema, required: Bool, op: Operation): Operation =
        withContentRequestBody("application/json", schema, required, op)

    pub def withFormRequestBody(schema: Schema, required: Bool, op: Operation): Operation =
        withContentRequestBody("application/x-www-form-urlencoded", schema, required, op)

    pub def withContentRequestBody(mediaType: String, schema: Schema, required: Bool, op: Operation): Operation =
        let Operation.Operation(r) = op;
        Operation.Operation({ requestBody = Some((mediaType, schema, required)) | r })

    pub def withJsonResponse(statusCode: Int32, desc: String, schema: Schema, op: Operation): Operation =
        withContentResponse(statusCode, desc, "application/json", schema, op)

    pub def withHtmlResponse(statusCode: Int32, desc: String, op: Operation): Operation =
        withContentResponse(statusCode, desc, "text/html", stringSchema(), op)

    pub def withTextResponse(statusCode: Int32, desc: String, op: Operation): Operation =
        withContentResponse(statusCode, desc, "text/plain", stringSchema(), op)

    pub def withContentResponse(statusCode: Int32, desc: String, mediaType: String, schema: Schema, op: Operation): Operation =
        let Operation.Operation(r) = op;
        let filtered = List.filter(match (c, _, _) -> c != statusCode, r#responses);
        Operation.Operation({ responses = List.append(filtered, (statusCode, desc, Some((mediaType, schema))) :: Nil) | r })

    pub def withEmptyResponse(statusCode: Int32, desc: String, op: Operation): Operation =
        let Operation.Operation(r) = op;
        let filtered = List.filter(match (c, _, _) -> c != statusCode, r#responses);
        Operation.Operation({ responses = List.append(filtered, (statusCode, desc, None) :: Nil) | r })

    pub def withBearerAuth(op: Operation): Operation =
        let Operation.Operation(r) = op;
        Operation.Operation({ security = List.append(r#security, "bearerAuth" :: Nil) | r })

    pub def withSecurityScheme(schemeName: String, op: Operation): Operation =
        let Operation.Operation(r) = op;
        Operation.Operation({ security = List.append(r#security, schemeName :: Nil) | r })

    // --- OpenAPI Document Builders ---

    pub def make(title: String, version: String): OpenApi =
        OpenApi.OpenApi({
            title           = title,
            version         = version,
            description     = None,
            servers         = Nil,
            securitySchemes = Map.empty(),
            schemas         = Map.empty(),
            paths           = Map.empty()
        })

    ///
    /// Automatically scaffolds an OpenAPI 3.1 spec from all routes registered on `router`
    /// (converting `:param` segments into OpenAPI `{param}` templates and auto-adding path parameters).
    /// Enrich individual endpoints further with `OpenApi.withOperation`.
    ///
    pub def fromRouter(title: String, version: String, router: Router[ef]): OpenApi = {
        let described = Router.describe(router);
        List.foldLeft((spec, entry) -> {
            let (methodLabel, pattern) = entry;
            if (methodLabel == "*")
                spec
            else {
                let paramNames = extractPatternParams(pattern);
                let baseOp = operation("${methodLabel} ${pattern}");
                let opWithParams = List.foldLeft(
                    (o, pName) -> withParam(pathParam(pName, stringSchema(), "Path parameter ${pName}"), o),
                    baseOp,
                    paramNames
                );
                withOperation(methodLabel, pattern, opWithParams, spec)
            }
        }, make(title, version), described)
    }

    pub def withDescription(desc: String, spec: OpenApi): OpenApi =
        let OpenApi.OpenApi(r) = spec;
        OpenApi.OpenApi({ description = Some(desc) | r })

    pub def withServer(url: String, desc: String, spec: OpenApi): OpenApi =
        let OpenApi.OpenApi(r) = spec;
        OpenApi.OpenApi({ servers = List.append(r#servers, (url, desc) :: Nil) | r })

    pub def withBearerSecurity(spec: OpenApi): OpenApi =
        let OpenApi.OpenApi(r) = spec;
        let scheme = Json.obj(
            ("type",         Json.str("http")) ::
            ("scheme",       Json.str("bearer")) ::
            ("bearerFormat", Json.str("JWT")) ::
            Nil
        );
        OpenApi.OpenApi({ securitySchemes = Map.insert("bearerAuth", scheme, r#securitySchemes) | r })

    pub def withCookieSecurity(schemeName: String, cookieName: String, spec: OpenApi): OpenApi =
        let OpenApi.OpenApi(r) = spec;
        let scheme = Json.obj(
            ("type", Json.str("apiKey")) ::
            ("in",   Json.str("cookie")) ::
            ("name", Json.str(cookieName)) ::
            Nil
        );
        OpenApi.OpenApi({ securitySchemes = Map.insert(schemeName, scheme, r#securitySchemes) | r })

    pub def withSchema(name: String, schema: Schema, spec: OpenApi): OpenApi =
        let OpenApi.OpenApi(r) = spec;
        OpenApi.OpenApi({ schemas = Map.insert(name, schema, r#schemas) | r })

    ///
    /// Registers or replaces an operation for `(method, path)` (automatically converting
    /// Weft `:param` segments into OpenAPI `{param}` templates).
    ///
    pub def withOperation(method: String, path: String, op: Operation, spec: OpenApi): OpenApi = {
        let OpenApi.OpenApi(r) = spec;
        let oaPath = toOpenApiPath(path);
        let lowerMeth = String.toLowerCase(String.trim(method));
        let pathMap = Map.getWithDefault(oaPath, Map.empty(), r#paths);
        let nextPaths = Map.insert(oaPath, Map.insert(lowerMeth, op, pathMap), r#paths);
        OpenApi.OpenApi({ paths = nextPaths | r })
    }

    // --- OpenAPI 3.1 JSON Serialization ---

    pub def toJson(spec: OpenApi): Json = {
        let OpenApi.OpenApi(r) = spec;
        let infoBase =
            ("title",   Json.str(r#title)) ::
            ("version", Json.str(r#version)) ::
            Nil;
        let infoFields = match r#description {
            case Some(d) => ("description", Json.str(d)) :: infoBase
            case None    => infoBase
        };
        let pathsJson = Map.toList(r#paths)
            |> List.map(match (p, methMap) -> {
                let opsJson = Map.toList(methMap)
                    |> List.map(match (m, op) -> (m, operationToJson(op)))
                    |> Json.obj;
                (p, opsJson)
            })
            |> Json.obj;

        let compSchemas = Map.toList(r#schemas)
            |> List.map(match (k, s) -> (k, schemaToJson(s)))
            |> Json.obj;
        let compFields0 = if (Map.isEmpty(r#schemas)) Nil else ("schemas", compSchemas) :: Nil;
        let compFields1 = if (Map.isEmpty(r#securitySchemes)) compFields0
            else ("securitySchemes", Json.obj(Map.toList(r#securitySchemes))) :: compFields0;

        let root0 =
            ("openapi", Json.str("3.1.0")) ::
            ("info",    Json.obj(infoFields)) ::
            ("paths",   pathsJson) ::
            Nil;
        let root1 = if (List.isEmpty(r#servers)) root0 else {
            let srvArr = List.map(match (u, d) ->
                Json.obj(("url", Json.str(u)) :: ("description", Json.str(d)) :: Nil),
                r#servers
            );
            List.append(root0, ("servers", Json.arr(srvArr)) :: Nil)
        };
        let root2 = if (List.isEmpty(compFields1)) root1
            else List.append(root1, ("components", Json.obj(compFields1)) :: Nil);
        Json.obj(root2)
    }

    ///
    /// Renders an interactive Swagger UI HTML document pointing at `specUrl`.
    ///
    pub def swaggerUiHtml(title: String, specUrl: String): HtmlDoc =
        View.pageWithHead(
            "${title} — API Docs",
            View.frag(Vector#{
                View.stylesheet("https://unpkg.com/swagger-ui-dist@5/swagger-ui.css"),
                View.scriptSrc("https://unpkg.com/swagger-ui-dist@5/swagger-ui-bundle.js")
            }),
            View.frag(Vector#{
                View.div(Vector#{ View.id("swagger-ui") }),
                View.raw(
                    "<script>window.onload=function(){SwaggerUIBundle({url:${Json.encode(Json.str(specUrl))},dom_id:'#swagger-ui'});};</script>"
                )
            })
        )

    ///
    /// Mounts both the OpenAPI 3.1 JSON endpoint (`specPath`, e.g. `"/openapi.json"`) and
    /// the interactive Swagger UI page (`docsPath`, e.g. `"/docs"`) onto a pure `Router[{}]`.
    ///
    pub def routes(specPath: String, docsPath: String, spec: OpenApi): Router[{}] = {
        let OpenApi.OpenApi(r) = spec;
        let specJsonStr = Json.encode(toJson(spec));
        let docsHtml = swaggerUiHtml(r#title, specPath);
        Router.empty()
            |> Router.get(specPath, () ->
                Response.jsonString(specJsonStr)
                    |> Response.withHeader("Cache-Control", "no-cache")
            )
            |> Router.get(docsPath, () -> HtmlDoc.toResponse(docsHtml))
    }

    // --- Schema Serialization ---

    ///
    /// Serializes a `Schema` node to its OpenAPI 3.1 / JSON Schema `Json` representation.
    ///
    pub def schemaToJson(s: Schema): Json = match s {
        case Schema.Prim(t, None) =>
            Json.obj(("type", Json.str(t)) :: Nil)
        case Schema.Prim(t, Some(fmt)) =>
            Json.obj(("type", Json.str(t)) :: ("format", Json.str(fmt)) :: Nil)
        case Schema.EnumValues(vals) =>
            Json.obj(
                ("type", Json.str("string")) ::
                ("enum", Json.arr(List.map(Json.str, vals))) ::
                Nil
            )
        case Schema.ArrayOf(item) =>
            Json.obj(
                ("type",  Json.str("array")) ::
                ("items", schemaToJson(item)) ::
                Nil
            )
        case Schema.Obj(fields) =>
            let props = List.map(match (n, fs, _) -> (n, schemaToJson(fs)), fields) |> Json.obj;
            let reqd = List.filterMap(match (n, _, req) -> if (req) Some(Json.str(n)) else None, fields);
            let base = ("type", Json.str("object")) :: ("properties", props) :: Nil;
            let withReq = if (List.isEmpty(reqd)) base else List.append(base, ("required", Json.arr(reqd)) :: Nil);
            Json.obj(withReq)
        case Schema.Nullable(inner) =>
            Json.obj(
                ("anyOf", Json.arr(schemaToJson(inner) :: Json.obj(("type", Json.str("null")) :: Nil) :: Nil)) ::
                Nil
            )
        case Schema.Ref(name) =>
            Json.obj(("$ref", Json.str("#/components/schemas/${name}")) :: Nil)
        case Schema.Raw(j) =>
            j
    }

    def paramToJson(p: Param): Json = {
        let Param.Param(r) = p;
        Json.obj(
            ("name",        Json.str(r#name)) ::
            ("in",          Json.str(r#location)) ::
            ("required",    Json.bool(r#required)) ::
            ("description", Json.str(r#description)) ::
            ("schema",      schemaToJson(r#schema)) ::
            Nil
        )
    }

    def operationToJson(op: Operation): Json = {
        let Operation.Operation(r) = op;
        let respsJson = List.map(match (code, desc, schemaOpt) -> {
            let base = ("description", Json.str(desc)) :: Nil;
            let fields = match schemaOpt {
                case None => base
                case Some((mediaType, sc)) =>
                    let content = Json.obj(
                        (mediaType, Json.obj(("schema", schemaToJson(sc)) :: Nil)) :: Nil
                    );
                    List.append(base, ("content", content) :: Nil)
            };
            ("${code}", Json.obj(fields))
        }, r#responses) |> Json.obj;

        let f0 = ("summary", Json.str(r#summary)) :: ("responses", respsJson) :: Nil;
        let f1 = match r#description {
            case Some(d) => ("description", Json.str(d)) :: f0
            case None    => f0
        };
        let f2 = if (List.isEmpty(r#tags)) f1
            else ("tags", Json.arr(List.map(Json.str, r#tags))) :: f1;
        let f3 = if (List.isEmpty(r#params)) f2
            else ("parameters", Json.arr(List.map(paramToJson, r#params))) :: f2;
        let f4 = match r#requestBody {
            case None => f3
            case Some((mediaType, sc, reqd)) =>
                let rb = Json.obj(
                    ("required", Json.bool(reqd)) ::
                    ("content", Json.obj(
                        (mediaType, Json.obj(("schema", schemaToJson(sc)) :: Nil)) :: Nil
                    )) ::
                    Nil
                );
                ("requestBody", rb) :: f3
        };
        let f5 = if (List.isEmpty(r#security)) f4
            else {
                let secArr = List.map(s -> Json.obj((s, Json.arr(Nil)) :: Nil), r#security);
                ("security", Json.arr(secArr)) :: f4
            };
        Json.obj(f5)
    }

    def toOpenApiPath(weftPattern: String): String = {
        let segs = String.splitOn({substr = "/"}, weftPattern);
        let mapped = List.map(seg ->
            if (String.startsWith({prefix = ":"}, seg))
                "{${String.sliceRight({start = 1}, seg)}}"
            else if (String.startsWith({prefix = "*"}, seg))
                "{${String.sliceRight({start = 1}, seg)}}"
            else
                seg
        , segs);
        let joined = String.intercalate("/", mapped);
        if (String.startsWith({prefix = "/"}, joined)) joined else "/${joined}"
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

}
