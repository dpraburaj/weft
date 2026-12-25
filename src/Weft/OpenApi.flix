pub mod Weft.OpenApi {
    use Util.Json
    use Util.Json.Json.{JArray, JBool, JObject, JString}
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
        case Annotated(Schema, List[(String, Json)])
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

    ///
    /// Attaches JSON Schema / OpenAPI 3.1 validation or metadata keywords (such as
    /// `"minLength"`, `"maxLength"`, `"minimum"`, `"maximum"`, `"minItems"`, `"description"`)
    /// onto `inner`.
    ///
    pub def withSchemaKeywords(kws: List[(String, Json)], inner: Schema): Schema =
        if (List.isEmpty(kws)) inner
        else match inner {
            case Schema.Annotated(base, prev) => Schema.Annotated(base, List.append(prev, kws))
            case _                            => Schema.Annotated(inner, kws)
        }

    pub def withSchemaDescription(desc: String, inner: Schema): Schema =
        withSchemaKeywords(("description", JString(desc)) :: Nil, inner)

    // --- Parameter Constructors ---

    pub def pathParam(name: String, schema: Schema, desc: String): Param =
        Param.Param({ name = name, location = "path", required = true, description = desc, schema = schema })

    pub def queryParam(name: String, schema: Schema, required: Bool, desc: String): Param =
        Param.Param({ name = name, location = "query", required = required, description = desc, schema = schema })

    pub def headerParam(name: String, schema: Schema, required: Bool, desc: String): Param =
        Param.Param({ name = name, location = "header", required = required, description = desc, schema = schema })

    pub def paramName(p: Param): String =
        let Param.Param(r) = p;
        r#name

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

    ///
    /// Creates an `Operation` with no pre-seeded `200 OK` response (used by `Endpoint.toOpenApi`
    /// so `201`, `204`, and `3xx` endpoints only declare their actual response status codes).
    ///
    pub def emptyOperation(summary: String): Operation =
        Operation.Operation({
            summary     = summary,
            description = None,
            tags        = Nil,
            params      = Nil,
            requestBody = None,
            responses   = Nil,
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

    pub def withDescription(desc: String, spec: OpenApi): OpenApi =
        let OpenApi.OpenApi(r) = spec;
        OpenApi.OpenApi({ description = Some(desc) | r })

    pub def withServer(url: String, desc: String, spec: OpenApi): OpenApi =
        let OpenApi.OpenApi(r) = spec;
        OpenApi.OpenApi({ servers = List.append(r#servers, (url, desc) :: Nil) | r })

    pub def withBearerSecurity(spec: OpenApi): OpenApi =
        let OpenApi.OpenApi(r) = spec;
        let scheme = JObject(Map#{
            "type"         => JString("http"),
            "scheme"       => JString("bearer"),
            "bearerFormat" => JString("JWT")
        });
        OpenApi.OpenApi({ securitySchemes = Map.insert("bearerAuth", scheme, r#securitySchemes) | r })

    pub def withCookieSecurity(schemeName: String, cookieName: String, spec: OpenApi): OpenApi =
        let OpenApi.OpenApi(r) = spec;
        let scheme = JObject(Map#{
            "type" => JString("apiKey"),
            "in"   => JString("cookie"),
            "name" => JString(cookieName)
        });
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
            ("title",   JString(r#title)) ::
            ("version", JString(r#version)) ::
            Nil;
        let infoFields = match r#description {
            case Some(d) => ("description", JString(d)) :: infoBase
            case None    => infoBase
        };
        let pathsJson = Map.toList(r#paths)
            |> List.map(match (p, methMap) -> {
                let opsJson = Map.toList(methMap)
                    |> List.map(match (m, op) -> (m, operationToJson(op)))
                    |> List.toMap
                    |> JObject;
                (p, opsJson)
            })
            |> List.toMap
            |> JObject;

        let compSchemas = Map.toList(r#schemas)
            |> List.map(match (k, s) -> (k, schemaToJson(s)))
            |> List.toMap
            |> JObject;
        let compFields0 = if (Map.isEmpty(r#schemas)) Nil else ("schemas", compSchemas) :: Nil;
        let compFields1 = if (Map.isEmpty(r#securitySchemes)) compFields0
            else ("securitySchemes", JObject(r#securitySchemes)) :: compFields0;

        let root0 =
            ("openapi", JString("3.1.0")) ::
            ("info",    JObject(List.toMap(infoFields))) ::
            ("paths",   pathsJson) ::
            Nil;
        let root1 = if (List.isEmpty(r#servers)) root0 else {
            let srvArr = List.map(match (u, d) ->
                JObject(Map#{"url" => JString(u), "description" => JString(d)}),
                r#servers
            );
            List.append(root0, ("servers", JArray(List.toVector(srvArr))) :: Nil)
        };
        let root2 = if (List.isEmpty(compFields1)) root1
            else List.append(root1, ("components", JObject(List.toMap(compFields1))) :: Nil);
        JObject(List.toMap(root2))
    }

    ///
    /// Renders an interactive Swagger UI HTML document pointing at `specUrl`.
    /// Passes `specUrl` via an HTML-escaped `data-spec-url` attribute so arbitrary URL
    /// strings can never break out of the inline `<script>` tag.
    ///
    pub def swaggerUiHtml(title: String, specUrl: String): View =
        View.pageWithHead(
            "${title} — API Docs",
            View.frag(Vector#{
                View.stylesheet("https://unpkg.com/swagger-ui-dist@5/swagger-ui.css"),
                View.scriptSrc("https://unpkg.com/swagger-ui-dist@5/swagger-ui-bundle.js")
            }),
            View.frag(Vector#{
                View.div(Vector#{
                    View.id("swagger-ui"),
                    View.data("spec-url", specUrl)
                }),
                View.raw(
                    "<script>window.onload=function(){var el=document.getElementById('swagger-ui');SwaggerUIBundle({url:el?el.getAttribute('data-spec-url'):'',dom_id:'#swagger-ui'});};</script>"
                )
            })
        )

    ///
    /// Mounts both the OpenAPI 3.1 JSON endpoint (`specPath`, e.g. `"/openapi.json"`) and
    /// the interactive Swagger UI page (`docsPath`, e.g. `"/docs"`) onto a pure `Router[{}]`.
    ///
    pub def routes(specPath: String, docsPath: String, spec: OpenApi): Router[{}] = {
        let OpenApi.OpenApi(r) = spec;
        let specJsonStr = Json.toCompactString(toJson(spec));
        let docsHtml = swaggerUiHtml(r#title, specPath);
        Router.empty()
            |> Router.get(specPath, () ->
                Response.jsonString(specJsonStr)
                    |> Response.withHeader("Cache-Control", "no-cache")
            )
            |> Router.get(docsPath, () -> View.toResponse(docsHtml))
    }

    // --- Schema Serialization ---

    ///
    /// Serializes a `Schema` node to its OpenAPI 3.1 / JSON Schema `Json` representation.
    ///
    pub def schemaToJson(s: Schema): Json = match s {
        case Schema.Prim(t, None) =>
            JObject(Map#{"type" => JString(t)})
        case Schema.Prim(t, Some(fmt)) =>
            JObject(Map#{"type" => JString(t), "format" => JString(fmt)})
        case Schema.EnumValues(vals) =>
            JObject(Map#{
                "type" => JString("string"),
                "enum" => JArray(List.toVector(List.map(JString, vals)))
            })
        case Schema.ArrayOf(item) =>
            JObject(Map#{
                "type"  => JString("array"),
                "items" => schemaToJson(item)
            })
        case Schema.Obj(fields) =>
            let props = List.map(match (n, fs, _) -> (n, schemaToJson(fs)), fields) |> List.toMap |> JObject;
            let reqd = List.filterMap(match (n, _, req) -> if (req) Some(JString(n)) else None, fields);
            let base = ("type", JString("object")) :: ("properties", props) :: Nil;
            let withReq = if (List.isEmpty(reqd)) base else List.append(base, ("required", JArray(List.toVector(reqd))) :: Nil);
            JObject(List.toMap(withReq))
        case Schema.Nullable(inner) =>
            JObject(Map#{
                "anyOf" => JArray(Vector#{schemaToJson(inner), JObject(Map#{"type" => JString("null")})})
            })
        case Schema.Ref(name) =>
            JObject(Map#{"$ref" => JString("#/components/schemas/${name}")})
        case Schema.Raw(j) =>
            j
        case Schema.Annotated(inner, kws) =>
            match schemaToJson(inner) {
                case JObject(m) =>
                    let merged = List.foldLeft((acc, pair) -> {
                        let (k, v) = pair;
                        Map.insert(k, v, acc)
                    }, m, kws);
                    JObject(merged)
                case other => other
            }
    }

    def paramToJson(p: Param): Json = {
        let Param.Param(r) = p;
        JObject(Map#{
            "name"        => JString(r#name),
            "in"          => JString(r#location),
            "required"    => JBool(r#required),
            "description" => JString(r#description),
            "schema"      => schemaToJson(r#schema)
        })
    }

    def operationToJson(op: Operation): Json = {
        let Operation.Operation(r) = op;
        let respsJson = List.map(match (code, desc, schemaOpt) -> {
            let base = ("description", JString(desc)) :: Nil;
            let fields = match schemaOpt {
                case None => base
                case Some((mediaType, sc)) =>
                    let content = JObject(Map#{
                        mediaType => JObject(Map#{"schema" => schemaToJson(sc)})
                    });
                    List.append(base, ("content", content) :: Nil)
            };
            ("${code}", JObject(List.toMap(fields)))
        }, r#responses) |> List.toMap |> JObject;

        let f0 = ("summary", JString(r#summary)) :: ("responses", respsJson) :: Nil;
        let f1 = match r#description {
            case Some(d) => ("description", JString(d)) :: f0
            case None    => f0
        };
        let f2 = if (List.isEmpty(r#tags)) f1
            else ("tags", JArray(List.toVector(List.map(JString, r#tags)))) :: f1;
        let f3 = if (List.isEmpty(r#params)) f2
            else ("parameters", JArray(List.toVector(List.map(paramToJson, r#params)))) :: f2;
        let f4 = match r#requestBody {
            case None => f3
            case Some((mediaType, sc, reqd)) =>
                let rb = JObject(Map#{
                    "required" => JBool(reqd),
                    "content"  => JObject(Map#{
                        mediaType => JObject(Map#{"schema" => schemaToJson(sc)})
                    })
                });
                ("requestBody", rb) :: f3
        };
        let f5 = if (List.isEmpty(r#security)) f4
            else {
                let secArr = List.map(s -> JObject(Map#{s => JArray(Vector.empty())}), r#security);
                ("security", JArray(List.toVector(secArr))) :: f4
            };
        JObject(List.toMap(f5))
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

}
