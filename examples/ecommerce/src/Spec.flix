mod ShopSpec {
    use Features.Auth.UserStore
    use Features.Cart.CartStore
    use Features.Catalog.CatalogFeature
    use Features.Catalog.CatalogStore
    use Features.Checkout.OrderStore
    use Shared.Domain.Product
    use Shared.Schema
    use Time.Clock
    use weft::Weft.App
    use weft::Weft.Body
    use weft::Weft.Cache
    use weft::Weft.Codec
    use weft::Weft.Db
    use weft::Weft.Db.Sqlite
    use weft::Weft.Db.SqliteDb
    use weft::Weft.DbError
    use weft::Weft.Endpoint
    use weft::Weft.Endpoint.EndpointMeta
    use weft::Weft.HttpError
    use weft::Weft.JobQueue
    use weft::Weft.Middleware
    use weft::Weft.OpenApi
    use weft::Weft.Random
    use weft::Weft.RateLimiter
    use weft::Weft.Request
    use weft::Weft.Response
    use weft::Weft.Router
    use weft::Weft.SessionStore
    use weft::Weft.Spec
    use weft::Weft.Spec.SpecCtx
    use weft::Weft.Spec.SpecReport
    use weft::Weft.SpecTrace
    use weft::Weft.SpecUi
    use weft::Weft.StaticStore
    use weft::Weft.Status
    use weft::Weft.TestClient
    use weft::Weft.TestEffects
    use weft::Weft.Url

    // =========================================================================
    // 1. Domain Contracts & Business Guarantees
    // =========================================================================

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
            |> Endpoint.invariant("WELCOME10 applies 10% off subtotal; FREESHIP waives the $8.00 shipping fee");
        let registerEp = Endpoint.post("/register")
            |> Endpoint.summary("Register a new customer account")
            |> Endpoint.tag("Accounts")
            |> Endpoint.textResponse(Status.seeOther())
            |> Endpoint.invariant("Registering or signing in merges any existing guest cart items seamlessly");
        let loginEp = Endpoint.post("/login")
            |> Endpoint.summary("Sign in to a customer or admin account")
            |> Endpoint.tag("Accounts")
            |> Endpoint.textResponse(Status.seeOther())
            |> Endpoint.invariant("Successful login rotates the session cookie to prevent session fixation");
        let checkoutGetEp = Endpoint.get("/checkout")
            |> Endpoint.summary("Open checkout form for authenticated shoppers")
            |> Endpoint.tag("Checkout")
            |> Endpoint.sessionAuth
            |> Endpoint.textResponse(Status.ok())
            |> Endpoint.invariant("Unauthenticated visitors attempting to check out are redirected to /login");
        let checkoutPostEp = Endpoint.post("/checkout")
            |> Endpoint.summary("Place an order atomically")
            |> Endpoint.tag("Checkout")
            |> Endpoint.sessionAuth
            |> Endpoint.textResponse(Status.seeOther())
            |> Endpoint.invariant("Checkout atomically verifies & decrements stock, clears cart, and queues confirmation email via transactional outbox");
        let adminDashEp = Endpoint.get("/admin")
            |> Endpoint.summary("Open Merchant Console dashboard")
            |> Endpoint.tag("Merchant Admin")
            |> Endpoint.requireRole("admin")
            |> Endpoint.textResponse(Status.ok())
            |> Endpoint.invariant("Merchant Console routes enforce the 'admin' role (403 Forbidden for standard customers)");
        let adminStockEp = Endpoint.post("/admin/products/:id/stock")
            |> Endpoint.summary("Update product warehouse stock")
            |> Endpoint.tag("Merchant Admin")
            |> Endpoint.requireRole("admin")
            |> Endpoint.textResponse(Status.ok());
        let adminOrderStatusEp = Endpoint.post("/admin/orders/:id/status")
            |> Endpoint.summary("Transition order fulfillment status")
            |> Endpoint.tag("Merchant Admin")
            |> Endpoint.requireRole("admin")
            |> Endpoint.textResponse(Status.ok())
            |> Endpoint.invariant("Updating order status to 'shipped' enqueues a customer shipment notification email");

        List.append(
            apiEndpointSpecs(),
            Endpoint.meta(homeEp) :: Endpoint.meta(gridEp) :: Endpoint.meta(detailEp) ::
            Endpoint.meta(cartViewEp) :: Endpoint.meta(cartAddEp) :: Endpoint.meta(cartQtyEp) ::
            Endpoint.meta(cartDelEp) :: Endpoint.meta(promoEp) :: Endpoint.meta(registerEp) ::
            Endpoint.meta(loginEp) :: Endpoint.meta(checkoutGetEp) :: Endpoint.meta(checkoutPostEp) ::
            Endpoint.meta(adminDashEp) :: Endpoint.meta(adminStockEp) :: Endpoint.meta(adminOrderStatusEp) :: Nil
        )
    }

    // =========================================================================
    // 2. Domain-Language Scenario Helpers (Screenplay Pattern)
    // =========================================================================

    def currentCsrfToken(): String \ SpecCtx =
        match Spec.lastResponse() {
            case Some(res) => Option.getWithDefault("", TestClient.extractCsrfToken(res))
            case None      => ""
        }

    def fetchCsrfFrom(path: String): String \ SpecCtx = {
        let res = Spec.send(Request.get(path));
        Option.getWithDefault("", TestClient.extractCsrfToken(res))
    }

    def postFormCsrf(label: String, path: String, fields: List[(String, String)], token: String): Response \ SpecCtx = {
        let allFields = ("_csrf", token) :: fields;
        let req = Request.post(path)
            |> Request.withHeader("Content-Type", "application/x-www-form-urlencoded")
            |> Request.withBody(Url.encodeQuery(allFields));
        Spec.whenRequest(label, req)
    }

    def hxPostCsrf(label: String, path: String, fields: List[(String, String)], token: String): Response \ SpecCtx = {
        let req = Request.post(path)
            |> Request.withHeader("HX-Request", "true")
            |> Request.withHeader("X-CSRF-Token", token)
            |> Request.withHeader("Content-Type", "application/x-www-form-urlencoded")
            |> Request.withBody(Url.encodeQuery(fields));
        Spec.whenRequest(label, req)
    }

    def hxDeleteCsrf(label: String, path: String, token: String): Response \ SpecCtx = {
        let req = Request.delete(path)
            |> Request.withHeader("HX-Request", "true")
            |> Request.withHeader("X-CSRF-Token", token);
        Spec.whenRequest(label, req)
    }

    def signInSilently(email: String, password: String): Unit \ SpecCtx = {
        let tok = fetchCsrfFrom("/login");
        let req = Request.post("/login")
            |> Request.withHeader("Content-Type", "application/x-www-form-urlencoded")
            |> Request.withBody(Url.encodeQuery(("_csrf", tok) :: ("email", email) :: ("password", password) :: Nil));
        let _ = Spec.send(req);
        ()
    }

    def addToCartSilently(productId: String, qty: String): Unit \ SpecCtx = {
        let tok = fetchCsrfFrom("/");
        let req = Request.post("/cart/items")
            |> Request.withHeader("HX-Request", "true")
            |> Request.withHeader("X-CSRF-Token", tok)
            |> Request.withHeader("Content-Type", "application/x-www-form-urlencoded")
            |> Request.withBody(Url.encodeQuery(("product_id", productId) :: ("quantity", qty) :: Nil));
        let _ = Spec.send(req);
        ()
    }

    def thenOutcome(label: String, expectedStatus: Int32, requiredSubstr: String): Unit \ SpecCtx =
        match Spec.lastResponse() {
            case None =>
                Spec.thenCheck(label, false, "No HTTP interaction recorded")
            case Some(res) =>
                let code = Response.statusCode(res);
                let body = Response.body(res);
                let ok = code == expectedStatus and String.contains({substr = requiredSubstr}, body);
                Spec.thenCheck(
                    label,
                    ok,
                    "Expected HTTP ${expectedStatus} containing '${requiredSubstr}', got HTTP ${code}"
                )
        }

    def thenBodyIncludes(label: String, substr: String): Unit \ SpecCtx =
        match Spec.lastResponse() {
            case None =>
                Spec.thenCheck(label, false, "No HTTP interaction recorded")
            case Some(res) =>
                let ok = String.contains({substr = substr}, Response.body(res));
                Spec.thenCheck(label, ok, "Response did not include '${substr}' (HTTP ${Response.statusCode(res)})")
        }

    def thenRedirectsTo(label: String, location: String): Unit \ SpecCtx =
        match Spec.lastResponse() {
            case None =>
                Spec.thenCheck(label, false, "No HTTP interaction recorded")
            case Some(res) =>
                let code = Response.statusCode(res);
                let loc = Response.header("Location", res);
                let ok = (code == 302 or code == 303) and loc == Some(location);
                Spec.thenCheck(
                    label,
                    ok,
                    "Expected redirect to '${location}', got HTTP ${code} Location=${Option.getWithDefault("(none)", loc)}"
                )
        }

    // =========================================================================
    // 3. Complete Business Specification Suite (5 Vertical Features)
    // =========================================================================

    pub def businessSpec(): Spec =
        Spec.suite("Weft Roasters E-Commerce Specification",

            // --- Feature 1: Storefront & Product Discovery ---
            Spec.featureDesc(
                "Storefront & Product Discovery",
                "Shoppers discover specialty coffees, filter the catalog by category, view product details, and consume real-time catalog feeds.",
                Spec.rule("Shoppers can browse the storefront, filter by category, and view product details",
                    Spec.scenario("Shopper discovers featured coffees, filters the catalog, and views tasting notes", () -> {
                        let _ = Spec.whenRequest("Shopper opens the Weft Roasters storefront", Request.get("/"));
                        thenOutcome("Storefront displays Ethiopia Yirgacheffe Washed", 200, "Ethiopia Yirgacheffe Washed");
                        let _ = Spec.whenRequest("Shopper filters the catalog grid to the coffee category", Request.get("/products/grid?category=coffee"));
                        thenOutcome("Coffee offerings are displayed", 200, "Ethiopia Yirgacheffe Washed");
                        let _ = Spec.whenRequest("Shopper opens the Ethiopia Yirgacheffe product page", Request.get("/products/ethiopia-yirgacheffe"));
                        thenOutcome("Product detail page shows the $22.00 bag price", 200, "$22.00")
                    }) ::
                    Nil
                ) ::
                Spec.rule("Headless clients can read the cached JSON catalog API and SSE stream",
                    Spec.scenario("Catalog API lists products, looks up by slug, handles 404, and streams SSE updates", () -> {
                        let _ = Spec.whenRequest("Client fetches the JSON product catalog", Request.get("/api/products"));
                        thenOutcome("Catalog JSON includes Ethiopia Yirgacheffe Washed", 200, "Ethiopia Yirgacheffe Washed");
                        let _ = Spec.whenRequest("Client fetches Ethiopia Yirgacheffe by slug", Request.get("/api/products/ethiopia-yirgacheffe"));
                        thenOutcome("Single product JSON returns SKU and pricing", 200, "$22.00");
                        let _ = Spec.whenRequest("Client requests a nonexistent product slug", Request.get("/api/products/unknown-roast"));
                        Spec.thenStatus(404);
                        let _ = Spec.whenRequest("Client subscribes to the catalog SSE event stream", Request.get("/api/events/catalog"));
                        Spec.thenStatus(200);
                        Spec.thenHeader("Content-Type", "text/event-stream; charset=utf-8");
                        thenBodyIncludes("SSE stream emits a catalog.summary event frame", "event: catalog.summary")
                    }) ::
                    Nil
                ) ::
                Nil
            ) ::

            // --- Feature 2: Shopping Cart & Promotional Pricing ---
            Spec.featureDesc(
                "Shopping Cart & Promotional Pricing",
                "Guests and customers manage cart quantities within available stock, apply promotional codes, and are protected against forged CSRF requests.",
                Spec.rule("Shoppers can add bags, adjust quantities, and cannot exceed warehouse inventory",
                    Spec.scenario("Adding bags, updating quantity, and enforcing available stock limits", () -> {
                        Spec.given("a guest shopper browsing the storefront", () -> { let _ = fetchCsrfFrom("/"); () });
                        let tok = currentCsrfToken();
                        let _ = hxPostCsrf("Shopper adds 2 bags of Ethiopia Yirgacheffe ($22.00 each) to the cart", "/cart/items", ("product_id", "1") :: ("quantity", "2") :: Nil, tok);
                        thenOutcome("Cart badge updates to 2 items", 200, ">2<");
                        let _ = Spec.whenRequest("Shopper opens the shopping cart", Request.get("/cart"));
                        thenOutcome("Cart shows $44.00 subtotal", 200, "$44.00");
                        thenBodyIncludes("Standard $8.00 shipping is calculated", "$8.00");
                        thenBodyIncludes("Order total equals $52.00", "$52.00");
                        let _ = hxPostCsrf("Shopper increases quantity to 3 bags", "/cart/items/1/qty", ("quantity", "3") :: Nil, tok);
                        thenOutcome("Cart subtotal updates live to $66.00", 200, "$66.00");
                        let _ = hxPostCsrf("Shopper attempts to order 999 bags exceeding warehouse stock", "/cart/items/1/qty", ("quantity", "999") :: Nil, tok);
                        thenOutcome("Storefront displays an inline stock availability warning", 200, "available")
                    }) ::
                    Spec.scenario("Shopper removes an item and returns to an empty cart", () -> {
                        Spec.given("a shopper with 2 bags of Ethiopia Yirgacheffe in their cart", () -> {
                            addToCartSilently("1", "2")
                        });
                        let tok = fetchCsrfFrom("/cart");
                        let _ = hxDeleteCsrf("Shopper removes Ethiopia Yirgacheffe from the cart", "/cart/items/1", tok);
                        thenOutcome("Cart confirms it is now empty", 200, "Your cart is empty");
                        thenBodyIncludes("Navbar cart badge resets to 0", ">0<")
                    }) ::
                    Nil
                ) ::
                Spec.rule("Promotional codes apply percentage discounts or free shipping and reject unknown codes",
                    Spec.scenario("Applying WELCOME10 (10% off), switching to FREESHIP, and rejecting an invalid code", () -> {
                        Spec.given("a shopper with 3 bags ($66.00) in their cart", () -> {
                            addToCartSilently("1", "3")
                        });
                        let tok = fetchCsrfFrom("/cart");
                        let _ = hxPostCsrf("Shopper applies promo code WELCOME10", "/cart/promo", ("code", "WELCOME10") :: Nil, tok);
                        thenOutcome("Order applies a -$6.60 (10%) discount", 200, "-$6.60");
                        thenBodyIncludes("Discounted total with shipping is $67.40", "$67.40");
                        let _ = hxPostCsrf("Shopper switches promo code to FREESHIP", "/cart/promo", ("code", "FREESHIP") :: Nil, tok);
                        thenOutcome("Shipping fee drops to FREE", 200, "FREE");
                        let _ = hxPostCsrf("Shopper submits an unrecognized promo code NOPE99", "/cart/promo", ("code", "NOPE99") :: Nil, tok);
                        thenOutcome("Storefront informs the shopper the promo code is unknown", 200, "Unknown promo code")
                    }) ::
                    Nil
                ) ::
                Spec.rule("Cart mutations require CSRF protection",
                    Spec.scenario("Forged cart submission without a CSRF token is rejected with 403 Forbidden", () -> {
                        Spec.given("a visitor with an active storefront session", () -> { let _ = fetchCsrfFrom("/"); () });
                        let forged = Request.post("/cart/items")
                            |> Request.withHeader("Content-Type", "application/x-www-form-urlencoded")
                            |> Request.withBody(Url.encodeQuery(("product_id", "1") :: ("quantity", "1") :: Nil));
                        let _ = Spec.whenRequest("Third-party site submits a forged cart mutation without CSRF token", forged);
                        Spec.thenStatus(403)
                    }) ::
                    Nil
                ) ::
                Nil
            ) ::

            // --- Feature 3: Customer Accounts & Guest Cart Continuity ---
            Spec.featureDesc(
                "Customer Accounts & Guest Cart Continuity",
                "Shoppers can register or sign in without losing items added as a guest, while invalid inputs and duplicate accounts are rejected cleanly.",
                Spec.rule("New customers keep their guest cart items upon registration",
                    Spec.scenario("Invalid or duplicate registrations are rejected; valid registration merges the guest cart", () -> {
                        Spec.given("a guest with 2 bags of Ethiopia Yirgacheffe ($44.00) in their cart", () -> {
                            addToCartSilently("1", "2")
                        });
                        let tok = fetchCsrfFrom("/register");
                        let _ = postFormCsrf(
                            "Guest submits an invalid registration form",
                            "/register",
                            ("name", "A") :: ("email", "not-an-email") :: ("password", "123") :: Nil,
                            tok
                        );
                        thenOutcome("Registration returns 422 with inline field errors", 422, "field-error");
                        let _ = postFormCsrf(
                            "Guest attempts to register with an existing customer email (ada@example.com)",
                            "/register",
                            ("name", "Ada Clone") :: ("email", "ada@example.com") :: ("password", "secret123") :: Nil,
                            tok
                        );
                        thenOutcome("Registration rejects duplicate email with a helpful message", 422, "already exists");
                        let _ = postFormCsrf(
                            "Grace Hopper completes registration with valid credentials",
                            "/register",
                            ("name", "Grace Hopper") :: ("email", "grace@example.com") :: ("password", "compiler42") :: Nil,
                            tok
                        );
                        thenRedirectsTo("Grace is signed in and redirected to the storefront", "/");
                        let _ = Spec.whenRequest("Grace opens her cart after registration", Request.get("/cart"));
                        thenOutcome("Cart greets Grace Hopper by name", 200, "Hi, Grace Hopper");
                        thenBodyIncludes("Guest cart item (Ethiopia Yirgacheffe Washed) was merged", "Ethiopia Yirgacheffe Washed");
                        thenBodyIncludes("Merged cart subtotal remains $44.00", "$44.00")
                    }) ::
                    Nil
                ) ::
                Spec.rule("Returning customers sign in securely and retain guest cart items",
                    Spec.scenario("Wrong password is rejected; valid sign-in merges guest cart", () -> {
                        Spec.given("a guest with 1 bag of Ethiopia Yirgacheffe in their cart", () -> {
                            addToCartSilently("1", "1")
                        });
                        let tok = fetchCsrfFrom("/login");
                        let _ = postFormCsrf(
                            "Customer attempts to sign in with an incorrect password",
                            "/login",
                            ("email", "ada@example.com") :: ("password", "wrong-password") :: Nil,
                            tok
                        );
                        thenOutcome("Login rejects invalid credentials with 422", 422, "Invalid email or password");
                        let _ = postFormCsrf(
                            "Ada Lovelace signs in with valid credentials",
                            "/login",
                            ("email", "ada@example.com") :: ("password", "coffee123") :: Nil,
                            tok
                        );
                        thenRedirectsTo("Ada is redirected to the storefront after signing in", "/");
                        let _ = Spec.whenRequest("Ada inspects her cart after signing in", Request.get("/cart"));
                        thenOutcome("Cart welcomes Ada Lovelace", 200, "Hi, Ada Lovelace");
                        thenBodyIncludes("Guest item was carried into Ada's account cart", "Ethiopia Yirgacheffe Washed")
                    }) ::
                    Nil
                ) ::
                Nil
            ) ::

            // --- Feature 4: Atomic Checkout & Order Confirmation ---
            Spec.featureDesc(
                "Atomic Checkout & Order Confirmation",
                "Authenticated shoppers validate shipping addresses, place orders atomically with inventory deduction, view a receipt, and trigger a transactional confirmation email.",
                Spec.rule("Checkout requires authentication and valid shipping details",
                    Spec.scenario("Unauthenticated visitor is redirected to sign in before checkout", () -> {
                        let _ = Spec.whenRequest("Anonymous visitor navigates to checkout", Request.get("/checkout"));
                        thenRedirectsTo("Visitor is redirected to /login", "/login")
                    }) ::
                    Spec.scenario("Incomplete shipping address is rejected with 422 without placing an order", () -> {
                        Spec.given("Ada Lovelace is signed in with 2 bags of Ethiopia Yirgacheffe", () -> {
                            signInSilently("ada@example.com", "coffee123");
                            addToCartSilently("1", "2")
                        });
                        let _ = Spec.whenRequest("Ada opens the checkout page", Request.get("/checkout"));
                        Spec.thenStatus(200);
                        let tok = currentCsrfToken();
                        let _ = postFormCsrf(
                            "Ada submits checkout with blank shipping fields",
                            "/checkout",
                            ("shipping_name", "") :: ("address", "1") :: ("city", "") :: ("postal_code", "") :: ("country", "") :: Nil,
                            tok
                        );
                        thenOutcome("Checkout returns 422 with inline validation errors", 422, "field-error");
                        Spec.thenNoEffect("JobQueue", "enqueue")
                    }) ::
                    Nil
                ) ::
                Spec.rule("Valid checkout creates an order atomically and queues confirmation email",
                    Spec.scenario("Ada completes checkout, receives an order receipt, and queues confirmation email", () -> {
                        Spec.given("Ada Lovelace is signed in with 2 bags of Ethiopia Yirgacheffe", () -> {
                            signInSilently("ada@example.com", "coffee123");
                            addToCartSilently("1", "2")
                        });
                        let tok = fetchCsrfFrom("/checkout");
                        Spec.givenFollowRedirects(true);
                        let _ = postFormCsrf(
                            "Ada submits valid London shipping details to place her order",
                            "/checkout",
                            ("shipping_name", "Ada Lovelace") ::
                            ("address", "12 Analytical Engine Way") ::
                            ("city", "London") ::
                            ("postal_code", "SW1A 1AA") ::
                            ("country", "United Kingdom") :: Nil,
                            tok
                        );
                        thenOutcome("Receipt page displays a Weft Roasters order number (WR-)", 200, "WR-");
                        thenBodyIncludes("Receipt lists Ethiopia Yirgacheffe Washed", "Ethiopia Yirgacheffe Washed");
                        Spec.thenEffectContaining("JobQueue", "enqueue", "kind=order.confirmation_email")
                    }) ::
                    Nil
                ) ::
                Nil
            ) ::

            // --- Feature 5: Merchant Administration & Fulfillment ---
            Spec.featureDesc(
                "Merchant Administration & Order Fulfillment",
                "Store administrators manage warehouse stock levels and transition customer orders through fulfillment, automatically notifying buyers.",
                Spec.rule("Merchant Console is restricted to administrators",
                    Spec.scenario("Standard customer is denied access to /admin with 403 Forbidden", () -> {
                        Spec.given("Ada Lovelace is signed in as a standard customer", () -> {
                            signInSilently("ada@example.com", "coffee123")
                        });
                        let _ = Spec.whenRequest("Customer navigates to the Merchant Console", Request.get("/admin"));
                        Spec.thenStatus(403)
                    }) ::
                    Nil
                ) ::
                Spec.rule("Administrators manage inventory and fulfill orders with automated email updates",
                    Spec.scenario("Administrator updates product stock level live", () -> {
                        Spec.given("Store administrator is signed in", () -> {
                            signInSilently("admin@weftroasters.com", "admin123")
                        });
                        let _ = Spec.whenRequest("Administrator opens the Merchant Console dashboard", Request.get("/admin"));
                        Spec.thenStatus(200);
                        let tok = currentCsrfToken();
                        let _ = hxPostCsrf(
                            "Administrator updates Ethiopia Yirgacheffe stock to 42 bags",
                            "/admin/products/1/stock",
                            ("stock", "42") :: Nil,
                            tok
                        );
                        thenOutcome("Updated stock input reflects 42 bags", 200, "value=\"42\"")
                    }) ::
                    Spec.scenario("Administrator marks a customer order as shipped and queues a shipment email", () -> {
                        Spec.given("a paid customer order exists in the store", () -> {
                            signInSilently("ada@example.com", "coffee123");
                            addToCartSilently("1", "1");
                            let ckTok = fetchCsrfFrom("/checkout");
                            let placeReq = Request.post("/checkout")
                                |> Request.withHeader("Content-Type", "application/x-www-form-urlencoded")
                                |> Request.withBody(Url.encodeQuery(
                                    ("_csrf", ckTok) :: ("shipping_name", "Ada Lovelace") ::
                                    ("address", "12 Analytical Engine Way") :: ("city", "London") ::
                                    ("postal_code", "SW1A 1AA") :: ("country", "UK") :: Nil
                                ));
                            let _ = Spec.send(placeReq);
                            signInSilently("admin@weftroasters.com", "admin123")
                        });
                        let tok = fetchCsrfFrom("/admin");
                        let _ = hxPostCsrf(
                            "Administrator marks order #1 as shipped",
                            "/admin/orders/1/status",
                            ("status", "shipped") :: Nil,
                            tok
                        );
                        thenOutcome("Order status badge updates to shipped", 200, "status-shipped");
                        Spec.thenEffectContaining("JobQueue", "enqueue", "kind=order.status_email")
                    }) ::
                    Nil
                ) ::
                Nil
            ) ::
            Nil
        )
            |> Spec.withVersion("1.0.0")
            |> Spec.withDescription("Living product, QA, and engineering specification for the Weft Roasters specialty coffee storefront.")
            |> Spec.withEndpoints(businessEndpointSpecs())

    // =========================================================================
    // 4. Isolated In-Memory SQLite Business Spec Runner (Zero Production Impact)
    // =========================================================================

    def specStaticAssets(): Map[String, Vector[Int8]] =
        Map#{
            "styles.css"     => Body.utf8Bytes("body { margin: 0; }"),
            "brand-mark.svg" => Body.utf8Bytes("<svg xmlns=\"http://www.w3.org/2000/svg\"></svg>")
        }

    def wireTracedSpecApp(db: SqliteDb, app: App[ShopApp.ShopEffects]): App[{SpecTrace, IO}] = req -> {
        let s1: Unit -> Response \ {UserStore, OrderStore, SessionStore, Cache, RateLimiter, Db, DbError, Random, Clock, StaticStore, Logger} = () ->
            run {
                app(req)
            } with CatalogStore.runWithDb
              with CartStore.runWithDb;

        let s2: Unit -> Response \ {SessionStore, JobQueue, Cache, RateLimiter, Db, DbError, Random, Clock, StaticStore, Logger} = () ->
            run {
                s1()
            } with UserStore.runWithDb
              with OrderStore.runWithDb;

        let s2Watched: Unit -> Response \ {SpecTrace, SessionStore, JobQueue, Cache, RateLimiter, Db, DbError, Random, Clock, StaticStore, Logger} = () ->
            SpecTrace.watchJobQueue(s2);

        let s3: Unit -> Response \ {SpecTrace, Db, DbError, Random, Clock, StaticStore, Logger} = () ->
            run {
                s2Watched()
            } with SessionStore.runWithDb
              with JobQueue.runWithDb
              with Cache.runWithDb
              with RateLimiter.runWithDb;

        let s4: Unit -> Response \ {SpecTrace, Random, Clock, Logger, IO} = () ->
            run {
                s3()
            } with StaticStore.runPure(specStaticAssets())
              with Sqlite.runWith(db)
              with DbError.runToHttpErrorSafe
              with HttpError.runAsHtml;

        run {
            s4()
        } with Random.runWithSecureRandom
          with Clock.runWithIO
          with TestEffects.runSilentLogger
    }

    ///
    /// Executes the entire 5-feature Weft Roasters business specification against
    /// isolated, freshly seeded in-memory SQLite databases (fast 1000-iter PBKDF2),
    /// capturing real transactional outbox `JobQueue` traces with zero side effects on disk.
    ///
    pub def runFullBusinessSpec(): SpecReport \ IO = {
        let baseApp = ShopApp.buildCore("spec-session-secret-0123456789", 1000);
        let Spec.Spec(sr) = businessSpec();
        let featureReports = List.map(f -> {
            let Spec.Feature.Feature(fr) = f;
            let ruleReports = List.map(ru -> {
                let Spec.Rule.Rule(rr) = ru;
                let scReports = List.map(sc ->
                    match Sqlite.withInMemory(db -> {
                        let _ = run {
                            Schema.initAndSeed(1000)
                        } with Sqlite.runWith(db)
                          with DbError.runToResult
                          with Random.runWithSecureRandom;
                        let tracedApp = wireTracedSpecApp(db, baseApp);
                        Spec.executeScenario(tracedApp, sc)
                    }) {
                        case Ok(rep)  => rep
                        case Err(msg) => bug!("Spec in-memory SQLite failed: ${msg}")
                    },
                    rr#scenarios
                );
                let rulePassed = List.forAll(r -> { let Spec.ScenarioReport.ScenarioReport(x) = r; x#passed }, scReports);
                Spec.RuleReport.RuleReport({
                    title       = rr#title,
                    description = rr#description,
                    passed      = rulePassed,
                    scenarios   = scReports
                })
            }, fr#rules);
            let featPassed = List.forAll(r -> { let Spec.RuleReport.RuleReport(x) = r; x#passed }, ruleReports);
            Spec.FeatureReport.FeatureReport({
                title       = fr#title,
                description = fr#description,
                tags        = fr#tags,
                passed      = featPassed,
                rules       = ruleReports
            })
        }, sr#features);

        // Compute summary & route coverage directly via SpecReport construction
        assembleReport(sr#title, sr#version, sr#description, sr#endpoints, featureReports)
    }

    def assembleReport(
        title: String,
        version: String,
        desc: Option[String],
        endpoints: List[EndpointMeta],
        features: List[Spec.FeatureReport]
    ): SpecReport = {
        let allScenarios = List.flatMap(f -> {
            let Spec.FeatureReport.FeatureReport(fr) = f;
            List.flatMap(ru -> {
                let Spec.RuleReport.RuleReport(rr) = ru;
                rr#scenarios
            }, fr#rules)
        }, features);
        let totalScenarios = List.length(allScenarios);
        let passedScenarios = List.count(r -> { let Spec.ScenarioReport.ScenarioReport(x) = r; x#passed }, allScenarios);
        let failedScenarios = totalScenarios - passedScenarios;
        let allSteps = List.flatMap(r -> { let Spec.ScenarioReport.ScenarioReport(x) = r; x#steps }, allScenarios);
        let totalSteps = List.length(allSteps);
        let passedSteps = List.count(s -> { let Spec.StepResult.StepResult(x) = s; x#passed }, allSteps);
        let failedSteps = totalSteps - passedSteps;
        let coverage = List.map(em -> {
            let covering = List.filterMap(sc -> {
                let Spec.ScenarioReport.ScenarioReport(x) = sc;
                let exchanges = SpecTrace.httpExchanges(x#trace);
                let hit = List.exists(match (m, p, _) -> Endpoint.matchesRequest(m, p, em), exchanges);
                if (hit) Some(x#title) else None
            }, allScenarios);
            Spec.EndpointCoverage.EndpointCoverage({
                endpoint  = em,
                covered   = not List.isEmpty(covering),
                scenarios = covering
            })
        }, endpoints);
        Spec.SpecReport.SpecReport({
            title           = title,
            version         = version,
            description     = desc,
            features        = features,
            coverage        = coverage,
            totalScenarios  = totalScenarios,
            passedScenarios = passedScenarios,
            failedScenarios = failedScenarios,
            totalSteps      = totalSteps,
            passedSteps     = passedSteps,
            failedSteps     = failedSteps
        })
    }

    // --- Pure Catalog API Spec (Zero SQLite, Zero IO) ---

    pub def catalogApiSpec(): Spec =
        Spec.suite("Weft Roasters Catalog API",
            Spec.featureDesc(
                "Catalog JSON & SSE API",
                "Pure, zero-IO behavioral specification of the cached Catalog JSON & SSE endpoints",
                Spec.rule("Headless clients can browse products, look up by slug, and stream live catalog snapshots",
                    Spec.scenario("Lists catalog products and fetches a product by slug", () -> {
                        let _ = Spec.whenRequest("Client lists catalog products", Request.get("/api/products"));
                        thenOutcome("Response lists Panama Geisha Pure", 200, "COF-PURE-01");
                        let _ = Spec.whenRequest("Client looks up Panama Geisha by slug", Request.get("/api/products/pure-geisha"));
                        thenOutcome("Product detail shows $42.00 price", 200, "$42.00")
                    }) ::
                    Spec.scenario("Unknown product slug returns 404 Not Found", () -> {
                        let _ = Spec.whenRequest("Client requests an unknown slug", Request.get("/api/products/does-not-exist"));
                        Spec.thenStatus(404)
                    }) ::
                    Spec.scenario("SSE endpoint streams catalog.summary event frames", () -> {
                        let _ = Spec.whenRequest("Client subscribes to catalog SSE stream", Request.get("/api/events/catalog"));
                        Spec.thenStatus(200);
                        Spec.thenHeader("Content-Type", "text/event-stream; charset=utf-8");
                        thenBodyIncludes("Stream emits catalog.summary event", "event: catalog.summary")
                    }) ::
                    Nil
                ) ::
                Nil
            ) :: Nil
        )
            |> Spec.withVersion("1.0.0")
            |> Spec.withDescription("Pure in-memory executable specification for Weft Roasters' Catalog API.")
            |> Spec.withEndpoints(apiEndpointSpecs())

    pub def runCatalogApiSpecsPure(): SpecReport = {
        let sample: Product = {
            id          = 99i64,
            sku         = "COF-PURE-01",
            slug        = "pure-geisha",
            name        = "Panama Geisha Pure",
            category    = "coffee",
            description = "Jasmine & bergamot verified purely with zero database I/O.",
            priceCents  = 4200i64,
            stock       = 5,
            hasImage    = false
        };
        let apiApp = Router.empty()
            |> Router.scope("/api", CatalogFeature.apiRoutes())
            |> Router.toApp
            |> Middleware.errorJson;

        Spec.executeIsolated(
            execOne ->
                run { execOne() }
                    with CatalogStore.runPureReadOnly(sample :: Nil)
                    with Cache.runPure
                    with TestEffects.runFixedClock(1000i64),
            apiApp,
            catalogApiSpec()
        )
    }

    pub def portal(reportOpt: Option[SpecReport]): SpecUi = {
        let base = SpecUi.make("Weft Roasters", "1.0.0")
            |> SpecUi.withDescription("Specialty Coffee E-Commerce — Living Product, QA & Engineering Specification")
            |> SpecUi.withEndpoints(businessEndpointSpecs());
        match reportOpt {
            case Some(rep) => SpecUi.withReport(rep, base)
            case None      => SpecUi.withLiveRunner(runCatalogApiSpecsPure, base)
        }
    }

}
