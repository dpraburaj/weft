[← Chapter 11](11-admin-console.md) · [Table of Contents](README.md) · [Next: Chapter 13 →](13-scaling-effects-and-living-specs.md)

*Part III · Async Work, Backoffice & Contracts · Chapter 12*

# Executable API Contracts, OpenAPI 3.1 & Generative Fuzzing

> *Documentation that is not in the execution path will eventually lie; example tests only check the inputs you remembered to fear.*

When teams add a REST API alongside a web application, two forms of rot usually set in within a quarter.

First, **documentation drift**: someone maintains an `openapi.yaml` file by hand (or decorates controllers with stringly typed Swagger comments that the compiler never checks against actual response encoders). Second, **happy-path blindness**: engineers write three integration tests with polite JSON inputs (`{"priceCents": 4500}`), never testing what happens when a client sends `{"priceCents": -1}`, `{"priceCents": "forty-five"}`, `{"slug": ""}`, a truncated JSON string, or a request missing its `Authorization: Bearer` header. One unexpected shape triggers an unhandled `500` page in the middle of the night.

In Weft, an API specification is **not** a passive document sitting beside your router. An **`Endpoint[req, res]`** is an executable value constructed from your `Codec`s. Mounting it onto a `Router` makes one declaration do three jobs simultaneously:

1. **Drive runtime parsing, validation (`422`), and serialization**—your handler receives an already-decoded `req` value and returns `res` directly.
2. **Emit live OpenAPI 3.1 JSON (`/_docs/openapi.json`) and Swagger UI (`/_docs/swagger`)** guaranteed to match the wire types.
3. **Feed `Weft.ContractFuzz`**—a deterministic property-based fuzzer that tests codec round-trip laws, auth guards, malformed payloads, constraint boundaries, and response schema conformance in pure memory in milliseconds.

---

## 1. Declaring `Endpoint` Contracts Over Existing `Codec`s

Open [`book/app/src/Features/AdminAndApi.flix`](app/src/Features/AdminAndApi.flix). Notice that **every single payload `Codec` already exists** in `Shared.Domain` (`tokenRequestCodec`, `tokenResponseCodec`, `productInputCodec`, `productCodec`, `fulfillCodec`):

```flix
pub def issueTokenEp(): Endpoint[TokenRequest, TokenResponse] =
    Endpoint.post("/api/auth/token")
        |> Endpoint.summary("Mint an HS256 Admin API Bearer JWT")
        |> Endpoint.tag("Auth")
        |> Endpoint.jsonBody(Domain.tokenRequestCodec())
        |> Endpoint.jsonResponse(Status.ok(), Domain.tokenResponseCodec())
        |> Endpoint.errorResponse(Status.unauthorized(), "Invalid admin credentials")

pub def listProductsEp(): Endpoint[Unit, List[Product]] =
    Endpoint.get("/api/admin/products")
        |> Endpoint.summary("List active catalog products")
        |> Endpoint.tag("Catalog")
        |> Endpoint.bearerAuth
        |> Endpoint.jsonResponse(Status.ok(), Codec.list(Domain.productCodec()) |> Codec.withName("ProductList"))

pub def createProductEp(): Endpoint[ProductInput, Product] =
    Endpoint.post("/api/admin/products")
        |> Endpoint.summary("Publish a new catalog product")
        |> Endpoint.tag("Catalog")
        |> Endpoint.bearerAuth
        |> Endpoint.jsonBody(Domain.productInputCodec())
        |> Endpoint.jsonResponse(Status.created(), Domain.productCodec())
        |> Endpoint.errorResponse(Status.conflict(), "Duplicate product slug")

pub def fulfillOrderEp(): Endpoint[FulfillInput, Json] =
    Endpoint.post("/api/admin/orders/:id/fulfill")
        |> Endpoint.summary("Fulfill an order with carrier tracking")
        |> Endpoint.tag("Orders")
        |> Endpoint.bearerAuth
        |> Endpoint.pathParam("id", OpenApi.int64Schema(), "Order ID")
        |> Endpoint.jsonBody(Domain.fulfillCodec())
        |> Endpoint.jsonResponse(Status.ok(), Codec.json() |> Codec.withName("FulfillReceipt"))
        |> Endpoint.errorResponse(Status.notFound(), "Order not found")
        |> Endpoint.errorResponse(Status.conflict(), "Order already fulfilled")
```

Look closely at `Endpoint.bearerAuth` on the three `/api/admin/*` endpoints. That call is **not** decorative documentation. It simultaneously:
- Emits `security: [{"bearerAuth": []}]` in the generated OpenAPI 3.1 document so Swagger UI attaches `Authorization: Bearer <jwt>` headers interactively.
- Instructs `ContractFuzz.assertContracts` that an unauthenticated request to this endpoint **must** be rejected with `401 Unauthorized` or `403 Forbidden`—turning a forgotten JWT middleware into an immediate test failure.

---

## 2. Stateless JWT Middleware & Multi-Protocol Reuse

Now look at how `apiRoutes(jwtSecret)` implements those four contracts over `UserStore`, `CatalogStore`, and `OrderStore`:

```flix
pub def apiRoutes(jwtSecret: String): Router[{Req, Clock, CatalogStore, OrderStore, UserStore}] = {
    let jwtVal = Jwt.defaultValidation() |> Jwt.withExpectedIssuer("weft-desk");

    let tokenRouter: Router[{Req, Clock, UserStore}] =
        Router.empty()
            |> Router.implement(issueTokenEp(), inp ->
                match UserStore.findByEmail(inp#email) {
                    case Some(u) if u#role == "admin" and Crypto.verifyPassword(inp#password, u#passwordHash) =>
                        let tok = mintAdminJwt(jwtSecret, Clock.now(), u#id, u#email);
                        { token = tok, tokenType = "Bearer", expiresIn = 86400i64 }
                    case _ =>
                        HttpError.unauthorized("Invalid admin credentials")
                }
            )
            |> Router.withMiddleware(Middleware.routeValidationErrorJson)
            |> Router.withMiddleware(Middleware.routeErrorJson);

    let protectedBase =
        Router.empty()
            |> Router.implement(listProductsEp(), _ -> CatalogStore.listActive(""))
            |> Router.implement(createProductEp(), inp ->
                match CatalogStore.create(inp) {
                    case Ok(p)    => p
                    case Err(msg) => HttpError.conflict(msg)
                }
            )
            |> Router.implement(fulfillOrderEp(), inp -> {
                let oid = Req.requireInt64Param("id");
                match OrderStore.fulfillOrder(oid, inp#carrier, inp#trackingNumber) {
                    case Ok(ord) =>
                        JObject(Map#{
                            "orderId"           => ToJson.toJson(ord#id),
                            "orderNumber"       => JString(ord#orderNumber),
                            "fulfillmentStatus" => JString(ord#fulfillmentStatus),
                            "trackingNumber"    => JString(ord#trackingNumber)
                        })
                    case Err(msg) =>
                        if (String.contains({substr = "not found"}, msg)) HttpError.notFound(msg)
                        else HttpError.conflict(msg)
                }
            });

    let protectedApi: Router[{Req, Clock, CatalogStore, OrderStore}] =
        protectedBase
            |> Router.withMiddleware(Auth.guardRole("admin"))
            |> Router.withMiddleware(Jwt.hs256Auth(jwtSecret, jwtVal, Jwt.toPrincipal))
            |> Router.withMiddleware(Middleware.routeValidationErrorJson)
            |> Router.withMiddleware(Middleware.routeErrorJson);

    Router.empty()
        |> Router.merge(tokenRouter)
        |> Router.merge(protectedApi)
}
```

Pause and admire how `Router.implement` and the four route middlewares compose:

1. **Zero manual JSON decoding:** Inside `Router.implement(createProductEp(), inp -> ...)`, Weft parses the raw request body as JSON (raising `400 Bad Request` on broken syntax), runs `Domain.productInputCodec()` (raising `ValidationError` on invalid fields), invokes your lambda with a typed `ProductInput`, and serializes the returned `Product` with HTTP `201 Created` (`Endpoint.jsonResponse(Status.created(), ...)`).
2. **Scoped JSON error boundaries:** Wrapping `protectedApi` with `Middleware.routeValidationErrorJson` and `Middleware.routeErrorJson` discharges `ValidationError` (into structured `422` field error JSON) and `HttpError` (into structured error JSON) *right at the API router boundary*—so API clients always receive JSON even if they forget to send `Accept: application/json`.
3. **Time-checked JWT verification (`\ Clock`):** Notice `Jwt.hs256Auth` adds `Clock` to `protectedApi`. Why? Because verifying a JWT's `exp` and `nbf` claims depends on the current epoch time. Making that clock read explicit via `Clock` means your pure unit tests control token expiration deterministically without waiting 24 hours.
4. **Live Swagger UI in one line:** Passing `|> BehaviorUi.withRouter(AdminAndApi.apiRoutes("docs-schema-only"))` in `DeskApp.behaviorPortal()` extracts every `EndpointMeta` from the router and serves `/_docs/openapi.json` and `/_docs/swagger` automatically.

---

## 3. Property-Based Verification with `Weft.ContractFuzz`

Example-based E2E tests (`test0501`) prove that a valid admin token fulfills order `#2` and returns `409 Conflict` on a duplicate fulfillment attempt. Now let's prove **universal properties** across all codecs and endpoints using `Weft.ContractFuzz` in [`book/app/test/Tests.flix`](app/test/Tests.flix):

```flix
@Test
pub def testCodecLawsAndApiContractFuzzing(): Unit \ Assert = {
    ContractFuzz.assertCodecLawful(42i64, 25, Domain.productInputCodec());
    ContractFuzz.assertCodecLawful(43i64, 25, Domain.fulfillCodec());

    let apiRouter = AdminAndApi.apiRoutes(testSecret());
    let app = DeskApp.build(testSecret(), 1000);
    let jwt = AdminAndApi.mintAdminJwt(testSecret(), fixedNowMs(), 1i64, "owner@weftdesk.dev");
    let fuzzCfg = ContractFuzz.defaultConfig()
        |> ContractFuzz.withSamples(12)
        |> ContractFuzz.withBearer(jwt)
        |> ContractFuzz.withPathParam("id", "1");

    let _ = TestEffects.runWebInfra(fixedNowMs(), 99i64, Map.empty(), () -> {
        let pureApp = req ->
            run { app(req) }
                with Checkout.runPure
                with Catalog.runPure(seedProducts())
                with Accounts.runPure(seededOwner() :: Nil)
                with Checkout.runSandboxGateway(testWebhookSecret())
                with JobQueue.runWithStore
                with JobStore.runPure;
        let _ = ContractFuzz.assertContracts(fuzzCfg, pureApp, apiRouter);
        ()
    });
    ()
}
```

> [!TIP]
> **What `assertCodecLawful` and `assertContracts` Actually Prove**
> Notice the test signature: **`Unit \ Assert` (zero `IO`)**—running dozens of generated HTTP calls in **~58 milliseconds** with a deterministic PRNG seed (`42i64`, `99i64`) so any failure reproduces identically on every machine:
>
> 1. **`ContractFuzz.assertCodecLawful(seed, count, codec)`** walks the constraint tree of `codec` (`nonEmptyString`, `maxLength(64)`, `minInt64(100i64)`, `minInt(0)`) to synthesize `count` valid domain values `x`, verifying **both** the JSON round-trip law (`decode(encode(x)) == Ok(x)`) and the HTML form round-trip law (`decodeFormMap(encodeFormMap(x)) == Ok(x)`), plus verifying that synthesized constraint-violating payloads (`priceCents = 99`, `slug = ""`) are always rejected with `Err(...)`.
> 2. **`ContractFuzz.assertContracts(fuzzCfg, pureApp, apiRouter)`** inspects every `Endpoint` registered on `apiRouter` and runs four automated sweeps against `pureApp`:
>    - **Unauthenticated sweep:** Strips `Authorization` on every `Endpoint.bearerAuth` route and asserts HTTP `401` or `403`.
>    - **Malformed syntax sweep:** Sends broken JSON (`"{bad"`) and wrong root types (`"[]"`) to `jsonBody` routes and asserts HTTP `400` or `422` (never `500`).
>    - **Boundary-violation sweep:** Mutates each required field to violate its declared `Codec` constraints and asserts HTTP `422`.
>    - **Valid-sample sweep:** Sends `count` valid generated payloads with the configured Bearer JWT, asserts no `5xx` status ever occurs, and whenever the endpoint returns its declared success status (`200`/`201`), decodes the response body back through the endpoint's response `Codec` to prove the handler never emits undocumented or mistyped JSON.

### Summary of Part III
Our companion **Weft Desk** application is now feature-complete:
- Outbound emails and signed ERP webhooks commit atomically via the SQL **Transactional Outbox** (`JobQueue` + `JobWorker`) and drain deterministically in tests.
- Operators manage products, orders, and job queues through **`Weft.Admin`** (`/admin/console`) without bypassing `CatalogStore` or `OrderStore`.
- External integrations call a **Bearer-JWT REST API** (`/api/*`) whose runtime validation, OpenAPI 3.1 docs (`/_docs/swagger`), and generative `ContractFuzz` suite all derive from the exact same `Codec`s.

In **Part IV**, we step back from our 4-slice companion app to examine what happens when you scale this architecture 10×—to 25+ effects, 58 PostgreSQL tables, 139 living behaviors, and zero-downtime production deployments.

---

[← Chapter 11](11-admin-console.md) · [Table of Contents](README.md) · [Next: Chapter 13 →](13-scaling-effects-and-living-specs.md)
