pub mod Features.AdminAndApi {
    use Features.Accounts
    use Features.Accounts.UserStore
    use Features.Catalog
    use Features.Catalog.CatalogStore
    use Features.Checkout
    use Features.Checkout.OrderStore
    use Shared.Domain
    use Shared.Domain.{FulfillInput, Order, Product, ProductInput, TokenRequest, TokenResponse}
    use Time.Clock
    use Util.Json.Json
    use Util.Json.Json.{JArray, JObject, JString}
    use Util.Json.ToJson
    use weft::Weft.Admin
    use weft::Weft.Admin.Action
    use weft::Weft.Admin.Field
    use weft::Weft.Admin.Ops
    use weft::Weft.Admin.Resource
    use weft::Weft.Admin.Types
    use weft::Weft.Admin.Types.{ActionOutcome, Tone}
    use weft::Weft.Auth
    use weft::Weft.Codec
    use weft::Weft.Crypto
    use weft::Weft.Endpoint
    use weft::Weft.HttpError
    use weft::Weft.JobStore
    use weft::Weft.Jwt
    use weft::Weft.Middleware
    use weft::Weft.OpenApi
    use weft::Weft.Random
    use weft::Weft.Req
    use weft::Weft.Router
    use weft::Weft.Session
    use weft::Weft.Status
    use weft::Weft.ValidationError

    // =========================================================================
    // 1. Weft.Admin Console (/admin/console) Backed by Domain Effects
    // =========================================================================

    // ANCHOR: admin_console
    def productsResource(): Resource[Int64, Product, ProductInput, CatalogStore] =
        Resource.make(
            "products", "Products", "Product",
            p -> "${p#id}", Int64.fromString,
            (_actor, lq) -> {
                let items = CatalogStore.listActive(Types.querySearch(lq));
                Types.makeListResult(items, Int32.toInt64(List.length(items)), Types.queryPage(lq), Types.queryPerPage(lq))
            },
            (_actor, pid) -> CatalogStore.findById(pid)
        )
            |> Resource.withRowTitle(p -> p#title)
            |> Resource.withSearchable(true)
            |> Resource.withColumns(
                Field.link("title", "Product", p -> p#title) ::
                Field.code("slug", "Slug", p -> p#slug) ::
                Field.text("price", "Price", p -> Domain.formatUsd(p#priceCents)) ::
                Field.text("stock", "Stock", p -> "${p#stock}") ::
                Nil
            )
            |> Resource.withForm(Domain.productInputCodec(), p -> {
                slug = p#slug, title = p#title, priceCents = p#priceCents, stock = p#stock
            })
            |> Resource.onCreate((_actor, inp) ->
                CatalogStore.create(inp) |> Result.map(p -> p#id)
            )
            |> Resource.withCsvExport

    def ordersResource(): Resource[Int64, Order, FulfillInput, OrderStore] = {
        let shipAction = Action.withForm("fulfill", "Ship & Fulfill", Domain.fulfillCodec(), (ord, inp) ->
            match OrderStore.fulfillOrder(ord#id, inp#carrier, inp#trackingNumber) {
                case Ok(updated) => ActionOutcome.OkMessage("Fulfilled ${updated#orderNumber} (${updated#trackingNumber})")
                case Err(msg)    => ActionOutcome.ErrMessage(msg)
            }
        )
            |> Action.withTone(Tone.Primary)
            |> Action.visibleWhen(o -> o#fulfillmentStatus != "fulfilled");

        Resource.make(
            "orders", "Orders", "Order",
            o -> "${o#id}", Int64.fromString,
            (_actor, lq) -> {
                let all = OrderStore.listOrders();
                Types.makeListResult(all, Int32.toInt64(List.length(all)), Types.queryPage(lq), Types.queryPerPage(lq))
            },
            (_actor, oid) -> OrderStore.findOrder(oid)
        )
            |> Resource.withRowTitle(o -> o#orderNumber)
            |> Resource.withColumns(
                Field.link("orderNumber", "Order", o -> o#orderNumber) ::
                Field.text("customerEmail", "Customer", o -> o#customerEmail) ::
                Field.text("total", "Total", o -> Domain.formatUsd(o#totalCents)) ::
                Field.code("financialStatus", "Payment", o -> o#financialStatus) ::
                Field.code("fulfillmentStatus", "Fulfillment", o -> o#fulfillmentStatus) ::
                Nil
            )
            |> Resource.withRowAction(shipAction)
            |> Resource.withCsvExport
    }

    pub def adminRoutes(): Router[{Req, HttpError, Session, Random, Clock, JobStore, CatalogStore, OrderStore, UserStore}] = {
        let site = Admin.make("Weft Desk Console")
            |> Admin.withBasePath("/admin/console")
            |> Admin.withHomeLink("Storefront", "/")
            |> Admin.register("Catalog", Admin.panel(productsResource()))
            |> Admin.register("Commerce", Admin.panel(ordersResource()))
            |> Admin.register("Operations", Ops.jobsPanelWithContracts(Checkout.jobContracts()))
            |> Admin.register("Operations", Ops.jobContractsPanel(Checkout.jobContracts()));

        Router.empty()
            |> Router.get("/admin/products/new", Catalog.newProductPage)
            |> Router.post("/admin/products", Catalog.createProductSubmit)
            |> Router.merge(Admin.toRouter(site))
            |> Router.withMiddleware(Auth.guardRole("admin"))
            |> Router.withMiddleware(Auth.sessionOrRedirect("/login", Accounts.loadPrincipal))
    }
    // ANCHOR_END: admin_console

    // =========================================================================
    // 2. Typed JWT REST API + OpenAPI 3.1 + ContractFuzz Surface
    // =========================================================================

    // ANCHOR: typed_api_endpoints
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

    pub def mintAdminJwt(jwtSecret: String, nowMs: Int64, userId: Int64, email: String): String = {
        let nowSec = nowMs / 1000i64;
        let claims = Jwt.claims()
            |> Jwt.withSubject("${userId}")
            |> Jwt.withIssuer("weft-desk")
            |> Jwt.withIssuedAt(nowSec)
            |> Jwt.withExpiresAt(nowSec + 86400i64)
            |> Jwt.withClaim("name", JString(email))
            |> Jwt.withClaim("roles", JArray(Vector#{JString("admin")}));
        Jwt.signHs256(jwtSecret, claims)
    }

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
    // ANCHOR_END: typed_api_endpoints
}
