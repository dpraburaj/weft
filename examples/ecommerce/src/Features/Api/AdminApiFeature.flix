pub mod Features.Api.AdminApiFeature {
    use Features.Auth.UserStore
    use Features.Catalog.CatalogStore
    use Features.Catalog.InventoryStore
    use Features.Checkout.AnalyticsStore
    use Features.Checkout.OrderStore
    use Features.Checkout.WebhookStore
    use Shared.Codecs
    use Shared.Codecs.{
        ApiAdjustInventory, ApiCreateProduct, ApiCreateWebhook, ApiFulfillOrder,
        ApiProductView, ApiRefundOrder, ApiTokenRequest, ApiTokenResponse,
        ApiWebhookView
    }
    use Shared.Domain
    use Shared.Domain.{FulfillError, NewProduct, RefundError}
    use Shared.Money
    use Time.Clock
    use weft::Weft.Auth
    use weft::Weft.Cache
    use weft::Weft.Codec
    use weft::Weft.ContractRouter
    use weft::Weft.Crypto
    use weft::Weft.Endpoint
    use weft::Weft.Endpoint.EndpointMeta
    use weft::Weft.HttpError
    use weft::Weft.Json
    use weft::Weft.Jwt
    use weft::Weft.Middleware
    use weft::Weft.OpenApi
    use weft::Weft.RateLimitConfig
    use weft::Weft.RateLimiter
    use weft::Weft.Req
    use weft::Weft.Router
    use weft::Weft.Sql.KeysetPage
    use weft::Weft.Status
    use weft::Weft.ValidationError

    // =========================================================================
    // Typed Endpoint Contracts (Single Source of Truth -> Runtime + OpenAPI + Fuzzing)
    // =========================================================================

    pub def issueTokenEp(): Endpoint[ApiTokenRequest, ApiTokenResponse] =
        Endpoint.post("/api/auth/token")
            |> Endpoint.summary("Issue an HS256 Admin API JWT token")
            |> Endpoint.tag("Admin API")
            |> Endpoint.jsonBody(Codecs.apiTokenRequestCodec())
            |> Endpoint.jsonResponse(Status.ok(), Codecs.apiTokenResponseCodec())
            |> Endpoint.errorResponse(Status.unauthorized(), "Invalid admin credentials")
            |> Endpoint.invariant("Only accounts with the 'admin' role can mint an Admin API JWT")

    pub def listProductsEp(): Endpoint[Unit, Json] =
        Endpoint.get("/api/admin/v1/products")
            |> Endpoint.summary("List products using O(1) SQL keyset cursor pagination")
            |> Endpoint.tag("Admin API")
            |> Endpoint.bearerAuth
            |> Endpoint.jsonResponse(Status.ok(), Codec.json() |> Codec.withName("KeysetProductPage"))

    pub def createProductEp(): Endpoint[ApiCreateProduct, ApiProductView] =
        Endpoint.post("/api/admin/v1/products")
            |> Endpoint.summary("Create a catalog product with default variant via Admin API")
            |> Endpoint.tag("Admin API")
            |> Endpoint.bearerAuth
            |> Endpoint.jsonBody(Codecs.apiCreateProductCodec())
            |> Endpoint.jsonResponse(Status.created(), Codecs.apiProductViewCodec())
            |> Endpoint.invariant("Invalidates Weft.Cache catalog entries and emits a PubSub product event")

    pub def adjustInventoryEp(): Endpoint[ApiAdjustInventory, Json] =
        Endpoint.post("/api/admin/v1/variants/:id/inventory")
            |> Endpoint.summary("Adjust variant inventory with an auditable ledger entry")
            |> Endpoint.tag("Admin API")
            |> Endpoint.bearerAuth
            |> Endpoint.pathParam("id", OpenApi.int64Schema(), "Variant ID")
            |> Endpoint.jsonBody(Codecs.apiAdjustInventoryCodec())
            |> Endpoint.jsonResponse(Status.ok(), Codec.json() |> Codec.withName("VariantInventory"))
            |> Endpoint.errorResponse(Status.notFound(), "Variant not found")

    pub def listOrdersEp(): Endpoint[Unit, Json] =
        Endpoint.get("/api/admin/v1/orders")
            |> Endpoint.summary("List orders using O(1) SQL keyset cursor pagination")
            |> Endpoint.tag("Admin API")
            |> Endpoint.bearerAuth
            |> Endpoint.jsonResponse(Status.ok(), Codec.json() |> Codec.withName("KeysetOrderPage"))

    pub def fulfillOrderEp(): Endpoint[ApiFulfillOrder, Json] =
        Endpoint.post("/api/admin/v1/orders/:id/fulfill")
            |> Endpoint.summary("Create a split or full shipment fulfillment with tracking")
            |> Endpoint.tag("Admin API")
            |> Endpoint.bearerAuth
            |> Endpoint.pathParam("id", OpenApi.int64Schema(), "Order ID")
            |> Endpoint.jsonBody(Codecs.apiFulfillOrderCodec())
            |> Endpoint.jsonResponse(Status.created(), Codec.json() |> Codec.withName("FulfillmentResult"))
            |> Endpoint.errorResponse(Status.notFound(), "Order not found")
            |> Endpoint.errorResponse(Status.conflict(), "Order already fulfilled or cancelled")

    pub def refundOrderEp(): Endpoint[ApiRefundOrder, Json] =
        Endpoint.post("/api/admin/v1/orders/:id/refund")
            |> Endpoint.summary("Issue a partial or full refund with optional inventory restock")
            |> Endpoint.tag("Admin API")
            |> Endpoint.bearerAuth
            |> Endpoint.pathParam("id", OpenApi.int64Schema(), "Order ID")
            |> Endpoint.jsonBody(Codecs.apiRefundOrderCodec())
            |> Endpoint.jsonResponse(Status.created(), Codec.json() |> Codec.withName("RefundResult"))
            |> Endpoint.errorResponse(Status.notFound(), "Order not found")
            |> Endpoint.errorResponse(Status.conflict(), "Refund exceeds remaining refundable balance")

    pub def analyticsEp(): Endpoint[Unit, Json] =
        Endpoint.get("/api/admin/v1/analytics")
            |> Endpoint.summary("Fetch SQL CTE + Window store revenue analytics")
            |> Endpoint.tag("Admin API")
            |> Endpoint.bearerAuth
            |> Endpoint.jsonResponse(Status.ok(), Codec.json() |> Codec.withName("StoreAnalytics"))

    pub def createWebhookEp(): Endpoint[ApiCreateWebhook, ApiWebhookView] =
        Endpoint.post("/api/admin/v1/webhooks")
            |> Endpoint.summary("Subscribe an HTTPS webhook endpoint for HMAC-SHA256 signed events")
            |> Endpoint.tag("Admin API")
            |> Endpoint.bearerAuth
            |> Endpoint.jsonBody(Codecs.apiCreateWebhookCodec())
            |> Endpoint.jsonResponse(Status.created(), Codecs.apiWebhookViewCodec())

    pub def adminEndpointMetas(): List[EndpointMeta] =
        Endpoint.meta(issueTokenEp()) ::
        Endpoint.meta(listProductsEp()) ::
        Endpoint.meta(createProductEp()) ::
        Endpoint.meta(adjustInventoryEp()) ::
        Endpoint.meta(listOrdersEp()) ::
        Endpoint.meta(fulfillOrderEp()) ::
        Endpoint.meta(refundOrderEp()) ::
        Endpoint.meta(analyticsEp()) ::
        Endpoint.meta(createWebhookEp()) ::
        Nil

    // =========================================================================
    // ContractRouter (Used by BOTH Runtime App & `Spec.fuzzContracts`!)
    // =========================================================================

    pub def protectedContractRouter(
        jwtSecret: String
    ): ContractRouter[{Req, Cache, Clock, CatalogStore, InventoryStore, OrderStore, AnalyticsStore, WebhookStore}] = {
        let jwtValidation = Jwt.defaultValidation() |> Jwt.withExpectedIssuer("weft-electronics");
        let rawCr: ContractRouter[{Req, HttpError, ValidationError, Auth, Cache, CatalogStore, InventoryStore, OrderStore, AnalyticsStore, WebhookStore}] =
            ContractRouter.empty()
                |> ContractRouter.implement(listProductsEp(), _ -> handleListProducts())
                |> ContractRouter.implement(createProductEp(), handleCreateProduct)
                |> ContractRouter.implement(adjustInventoryEp(), handleAdjustInventory)
                |> ContractRouter.implement(listOrdersEp(), _ -> handleListOrders())
                |> ContractRouter.implement(fulfillOrderEp(), handleFulfillOrder)
                |> ContractRouter.implement(refundOrderEp(), handleRefundOrder)
                |> ContractRouter.implement(analyticsEp(), _ -> Domain.analyticsToJson(AnalyticsStore.computeStoreAnalytics()))
                |> ContractRouter.implement(createWebhookEp(), handleCreateWebhook);

        let withRole: ContractRouter[{Req, HttpError, ValidationError, Auth, Cache, CatalogStore, InventoryStore, OrderStore, AnalyticsStore, WebhookStore}] =
            rawCr |> ContractRouter.withMiddleware(Middleware.requireRole("admin"));
        let withJwt: ContractRouter[{Req, HttpError, ValidationError, Clock, Cache, CatalogStore, InventoryStore, OrderStore, AnalyticsStore, WebhookStore}] =
            withRole |> ContractRouter.withMiddleware(Middleware.jwtHs256Auth(jwtSecret, jwtValidation, Jwt.toPrincipal));
        let withValErr: ContractRouter[{Req, HttpError, Clock, Cache, CatalogStore, InventoryStore, OrderStore, AnalyticsStore, WebhookStore}] =
            withJwt |> ContractRouter.withMiddleware(h -> () -> ValidationError.runAsJson(h));
        withValErr |> ContractRouter.withMiddleware(Middleware.routeErrorJson)
    }

    ///
    /// Full Admin API router combining `POST /api/auth/token` (rate-limited) and all JWT-protected `/api/admin/v1/*` routes.
    ///
    pub def routes(
        jwtSecret: String
    ): Router[{Req, Cache, Clock, RateLimiter, CatalogStore, InventoryStore, OrderStore, AnalyticsStore, WebhookStore, UserStore}] = {
        let tokenThrottle = RateLimitConfig.perMinute(20) |> RateLimitConfig.withPrefix("api_token");
        let tokenBase: Router[{Req, HttpError, ValidationError, Clock, UserStore}] =
            Router.empty()
                |> Router.implement(issueTokenEp(), inp -> handleIssueToken(jwtSecret, inp));
        let tokenValErr: Router[{Req, HttpError, Clock, UserStore}] =
            tokenBase |> Router.withMiddleware(h -> () -> ValidationError.runAsJson(h));
        let tokenThrottled: Router[{Req, HttpError, Clock, RateLimiter, UserStore}] =
            tokenValErr |> Router.withMiddleware(Middleware.throttleRoute(tokenThrottle, _ -> Option.getWithDefault("local", Req.header("X-Real-IP"))));
        let tokenRouter: Router[{Req, Clock, RateLimiter, UserStore}] =
            tokenThrottled |> Router.withMiddleware(Middleware.routeErrorJson);

        Router.empty()
            |> Router.merge(tokenRouter)
            |> Router.mergeContract(protectedContractRouter(jwtSecret))
    }

    // =========================================================================
    // Typed Handlers (Zero SQL, Zero Manual JSON Decoding!)
    // =========================================================================

    def handleIssueToken(jwtSecret: String, inp: ApiTokenRequest): ApiTokenResponse \ {HttpError, Clock, UserStore} = {
        let ApiTokenRequest.ApiTokenRequest(r) = inp;
        match UserStore.findByEmail(r#email) {
            case Some(u) if u#role == "admin" and Crypto.verifyPassword(r#password, u#passwordHash) =>
                let nowSec = Clock.now() / 1000i64;
                let ttl = 86400i64;
                let claims = Jwt.claims()
                    |> Jwt.withSubject("${u#id}")
                    |> Jwt.withIssuer("weft-electronics")
                    |> Jwt.withIssuedAt(nowSec)
                    |> Jwt.withExpiresAt(nowSec + ttl)
                    |> Jwt.withClaim("name", Json.str(u#name))
                    |> Jwt.withClaim("roles", Json.arr(Json.str("admin") :: Nil));
                let tok = Jwt.signHs256(jwtSecret, claims);
                ApiTokenResponse.ApiTokenResponse({ token = tok, tokenType = "Bearer", expiresIn = ttl })
            case _ =>
                HttpError.unauthorized("Invalid admin credentials")
        }
    }

    def handleListProducts(): Json \ {Req, HttpError, CatalogStore} = {
        let afterOpt = Req.optionalInt64Query("after");
        let perPage = Req.optionalIntQuery("per_page") |> Option.getWithDefault(10);
        let ksPage = CatalogStore.listProductsKeyset(afterOpt, perPage);
        KeysetPage.toJson(Domain.productToJson, ksPage)
    }

    def handleCreateProduct(inp: ApiCreateProduct): ApiProductView \ {Cache, CatalogStore} = {
        let ApiCreateProduct.ApiCreateProduct(r) = inp;
        let slugBase = Money.slugify(r#name);
        let slug = if (Option.nonEmpty(CatalogStore.findBySlug(slugBase))) "${slugBase}-${String.toLowerCase(r#sku)}" else slugBase;
        let spec: NewProduct = {
            sku = String.toUpperCase(r#sku),
            slug = slug,
            name = r#name,
            category = r#category,
            vendor = Option.getWithDefault("Store Brand", r#vendor),
            status = "active",
            tags = "",
            description = r#description,
            metaTitle = r#name,
            metaDescription = r#description,
            priceCents = r#priceCents,
            compareAtPriceCents = None,
            stock = r#stock,
            image = None
        };
        let newId = CatalogStore.createProduct(spec);
        Cache.clear();
        ApiProductView.ApiProductView({
            id = newId,
            sku = spec#sku,
            slug = spec#slug,
            name = spec#name,
            category = spec#category,
            status = spec#status,
            priceCents = spec#priceCents,
            stock = spec#stock
        })
    }

    def handleAdjustInventory(inp: ApiAdjustInventory): Json \ {Req, HttpError, Cache, InventoryStore} = {
        let ApiAdjustInventory.ApiAdjustInventory(r) = inp;
        let vid = Req.requireInt64Param("id");
        let loc = Option.getWithDefault("", r#location);
        let updated = InventoryStore.adjustVariantStock(vid, r#delta, r#reason, loc, Option.getWithDefault("API adjustment", r#note))
            |> HttpError.orNotFound("Variant #${vid} not found");
        Cache.clear();
        Domain.variantToJson(updated)
    }

    def handleListOrders(): Json \ {Req, HttpError, OrderStore} = {
        let afterOpt = Req.optionalInt64Query("after");
        let perPage = Req.optionalIntQuery("per_page") |> Option.getWithDefault(10);
        let ksPage = OrderStore.listOrdersKeyset(afterOpt, perPage);
        KeysetPage.toJson(Domain.orderToJson, ksPage)
    }

    def handleFulfillOrder(inp: ApiFulfillOrder): Json \ {Req, HttpError, Auth, OrderStore} = {
        let ApiFulfillOrder.ApiFulfillOrder(r) = inp;
        let oid = Req.requireInt64Param("id");
        match OrderStore.createFulfillment(oid, r#carrier, r#trackingNumber, r#quantity, Auth.userName()) {
            case Ok((order, ful)) =>
                Json.obj(
                    ("order",       Domain.orderToJson(order)) ::
                    ("fulfillment", Domain.fulfillmentToJson(ful)) ::
                    Nil
                )
            case Err(FulfillError.OrderNotFound(_))      => HttpError.notFound("Order #${oid} not found")
            case Err(FulfillError.OrderCancelled)        => HttpError.conflict("Order is cancelled")
            case Err(FulfillError.AlreadyFulfilled)      => HttpError.conflict("Order is already fulfilled")
            case Err(FulfillError.InvalidFulfillment(m)) => HttpError.badRequest(m)
        }
    }

    def handleRefundOrder(inp: ApiRefundOrder): Json \ {Req, HttpError, Auth, Cache, OrderStore} = {
        let ApiRefundOrder.ApiRefundOrder(r) = inp;
        let oid = Req.requireInt64Param("id");
        match OrderStore.createRefund(oid, r#amountCents, r#restockType, r#reason, Auth.userName()) {
            case Ok((order, ref)) =>
                Cache.clear();
                Json.obj(
                    ("order",  Domain.orderToJson(order)) ::
                    ("refund", Domain.refundToJson(ref)) ::
                    Nil
                )
            case Err(RefundError.OrderNotFound(_))            => HttpError.notFound("Order #${oid} not found")
            case Err(RefundError.InvalidAmount(m))            => HttpError.badRequest(m)
            case Err(RefundError.ExceedsRefundableBalance(b)) => HttpError.conflict("Refund exceeds refundable balance (${Money.formatCents(b)})")
            case Err(RefundError.AlreadyRefunded)             => HttpError.conflict("Order already fully refunded")
        }
    }

    def handleCreateWebhook(inp: ApiCreateWebhook): ApiWebhookView \ WebhookStore = {
        let ApiCreateWebhook.ApiCreateWebhook(r) = inp;
        let id = WebhookStore.createWebhook(r#topic, r#targetUrl, r#secret);
        ApiWebhookView.ApiWebhookView({
            id = id,
            topic = r#topic,
            targetUrl = r#targetUrl,
            active = true
        })
    }

}
