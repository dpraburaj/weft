mod ShopSpec {
    use weft::Weft.Codec
    use weft::Weft.Endpoint
    use weft::Weft.Endpoint.EndpointMeta
    use weft::Weft.OpenApi
    use weft::Weft.SpecUi
    use weft::Weft.Status

    pub def portalUi(): SpecUi =
        SpecUi.make("Weft Roasters", "1.0.0")
            |> SpecUi.withDescription("Executable Domain Rules, Decision Tables, State Lifecycles & Verified HTTP Contracts")
            |> SpecUi.withEndpoints(businessEndpointSpecs())

    ///
    /// Declarative OpenAPI & route-coverage contracts for the JSON/SSE Catalog API.
    ///
    pub def apiEndpointSpecs(): List[EndpointMeta] = {
        let listProductsEp = Endpoint.get("/api/products")
            |> Endpoint.summary("List catalog products as JSON")
            |> Endpoint.tag("Catalog API")
            |> Endpoint.jsonResponse(Status.ok(), Codec.json() |> Codec.withName("ProductList"))
            |> Endpoint.invariant("Catalog API responses are cached via Weft.Cache and invalidated on admin edits");
        let getProductEp = Endpoint.get("/api/products/:slug")
            |> Endpoint.summary("Fetch a single product by URL slug")
            |> Endpoint.tag("Catalog API")
            |> Endpoint.pathParam("slug", OpenApi.stringSchema(), "Product slug")
            |> Endpoint.jsonResponse(Status.ok(), Codec.json() |> Codec.withName("Product"))
            |> Endpoint.errorResponse(Status.notFound(), "Product not found");
        let sseEp = Endpoint.get("/api/events/catalog")
            |> Endpoint.summary("Stream live catalog summary events via SSE")
            |> Endpoint.tag("Catalog API")
            |> Endpoint.textResponse(Status.ok())
            |> Endpoint.invariant("Emits text/event-stream frames with event: catalog.summary");
        Endpoint.meta(listProductsEp) :: Endpoint.meta(getProductEp) :: Endpoint.meta(sseEp) :: Nil
    }

    ///
    /// Full storefront, cart, accounts, checkout, merchant admin, and API route contracts
    /// with business guarantees verified by E2E tests in `test/TestShopSpec.flix`.
    ///
    pub def businessEndpointSpecs(): List[EndpointMeta] = {
        let homeEp = Endpoint.get("/")
            |> Endpoint.summary("Browse storefront homepage")
            |> Endpoint.tag("Storefront")
            |> Endpoint.textResponse(Status.ok());
        let gridEp = Endpoint.get("/products/grid")
            |> Endpoint.summary("Filter and paginate catalog products")
            |> Endpoint.tag("Storefront")
            |> Endpoint.textResponse(Status.ok());
        let detailEp = Endpoint.get("/products/:slug")
            |> Endpoint.summary("View product detail and tasting notes")
            |> Endpoint.tag("Storefront")
            |> Endpoint.textResponse(Status.ok());
        let cartViewEp = Endpoint.get("/cart")
            |> Endpoint.summary("Inspect shopping cart and pricing totals")
            |> Endpoint.tag("Cart")
            |> Endpoint.textResponse(Status.ok());
        let cartAddEp = Endpoint.post("/cart/items")
            |> Endpoint.summary("Add product to shopping cart")
            |> Endpoint.tag("Cart")
            |> Endpoint.textResponse(Status.ok())
            |> Endpoint.errorResponse(Status.forbidden(), "Missing or invalid CSRF token")
            |> Endpoint.errorResponse(Status.conflict(), "Requested quantity exceeds available stock")
            |> Endpoint.invariant("All cart mutations require a valid CSRF token (403 on forged requests)")
            |> Endpoint.invariant("Cart quantities cannot exceed available warehouse inventory");
        let cartQtyEp = Endpoint.post("/cart/items/:id/qty")
            |> Endpoint.summary("Update cart item quantity")
            |> Endpoint.tag("Cart")
            |> Endpoint.textResponse(Status.ok());
        let cartDelEp = Endpoint.delete("/cart/items/:id")
            |> Endpoint.summary("Remove an item from the cart")
            |> Endpoint.tag("Cart")
            |> Endpoint.textResponse(Status.ok());
        let promoEp = Endpoint.post("/cart/promo")
            |> Endpoint.summary("Apply promotional discount or free shipping code")
            |> Endpoint.tag("Cart")
            |> Endpoint.textResponse(Status.ok())
            |> Endpoint.invariant("WELCOME10 applies 10% off subtotal; FREESHIP waives the $8.00 shipping fee; orders >= $75 net ship free");
        let registerEp = Endpoint.post("/register")
            |> Endpoint.summary("Register a new customer account")
            |> Endpoint.tag("Accounts")
            |> Endpoint.textResponse(Status.seeOther())
            |> Endpoint.errorResponse(Status.unprocessableEntity(), "Invalid or duplicate account registration")
            |> Endpoint.invariant("Registering or signing in merges any existing guest cart items seamlessly");
        let loginEp = Endpoint.post("/login")
            |> Endpoint.summary("Sign in to a customer or admin account")
            |> Endpoint.tag("Accounts")
            |> Endpoint.textResponse(Status.seeOther())
            |> Endpoint.errorResponse(Status.unprocessableEntity(), "Invalid email or password")
            |> Endpoint.invariant("Successful login rotates the session cookie to prevent session fixation");
        let checkoutGetEp = Endpoint.get("/checkout")
            |> Endpoint.summary("Open checkout form for authenticated shoppers")
            |> Endpoint.tag("Checkout")
            |> Endpoint.htmlResponse(Status.ok())
            |> Endpoint.errorResponse(Status.seeOther(), "Unauthenticated visitors redirected to /login")
            |> Endpoint.invariant("Unauthenticated visitors attempting to check out are redirected to /login");
        let checkoutPostEp = Endpoint.post("/checkout")
            |> Endpoint.summary("Place an order atomically")
            |> Endpoint.tag("Checkout")
            |> Endpoint.seeOtherResponse
            |> Endpoint.errorResponse(Status.unprocessableEntity(), "Invalid shipping address fields")
            |> Endpoint.errorResponse(Status.conflict(), "Insufficient warehouse stock (atomic rollback)")
            |> Endpoint.invariant("Checkout atomically verifies & decrements stock, clears cart, and delivers confirmation email via transactional outbox");
        let adminDashEp = Endpoint.get("/admin")
            |> Endpoint.summary("Open Merchant Console dashboard")
            |> Endpoint.tag("Merchant Admin")
            |> Endpoint.htmlResponse(Status.ok())
            |> Endpoint.errorResponse(Status.seeOther(), "Unauthenticated visitors redirected to /login")
            |> Endpoint.errorResponse(Status.forbidden(), "Non-admin user denied access")
            |> Endpoint.invariant("Merchant Console routes enforce the 'admin' role (403 Forbidden for standard customers)");
        let adminStockEp = Endpoint.post("/admin/products/:id/stock")
            |> Endpoint.summary("Update product warehouse stock")
            |> Endpoint.tag("Merchant Admin")
            |> Endpoint.htmlResponse(Status.ok())
            |> Endpoint.errorResponse(Status.forbidden(), "Non-admin user denied access");
        let adminOrderStatusEp = Endpoint.post("/admin/orders/:id/status")
            |> Endpoint.summary("Transition order fulfillment status")
            |> Endpoint.tag("Merchant Admin")
            |> Endpoint.htmlResponse(Status.ok())
            |> Endpoint.errorResponse(Status.forbidden(), "Non-admin user denied access")
            |> Endpoint.errorResponse(Status.badRequest(), "Undeclared order fulfillment status")
            |> Endpoint.errorResponse(Status.notFound(), "Order ID does not exist")
            |> Endpoint.invariant("Updating order status to 'shipped' delivers a customer shipment notification email");

        List.append(
            apiEndpointSpecs(),
            Endpoint.meta(homeEp) :: Endpoint.meta(gridEp) :: Endpoint.meta(detailEp) ::
            Endpoint.meta(cartViewEp) :: Endpoint.meta(cartAddEp) :: Endpoint.meta(cartQtyEp) ::
            Endpoint.meta(cartDelEp) :: Endpoint.meta(promoEp) :: Endpoint.meta(registerEp) ::
            Endpoint.meta(loginEp) :: Endpoint.meta(checkoutGetEp) :: Endpoint.meta(checkoutPostEp) ::
            Endpoint.meta(adminDashEp) :: Endpoint.meta(adminStockEp) :: Endpoint.meta(adminOrderStatusEp) :: Nil
        )
    }

}
