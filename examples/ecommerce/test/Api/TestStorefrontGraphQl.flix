mod Tests.Api.StorefrontGraphQl {
    use Assert.assertTrue
    use Support.E2EHarness
    use Support.E2EHarness.E2EContext
    use weft::Weft.Json
    use weft::Weft.Response
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    def extractFirstLineId(jsonBody: String): Int64 \ Assert =
        match Json.parse(jsonBody) {
            case Ok(j) =>
                match Json.getField("data", j)
                    |> Option.flatMap(d -> Json.getField("addSimpleProductsToCart", d))
                    |> Option.flatMap(c -> Json.getField("items", c)) {
                    case Some(Json.JArray(first :: _)) =>
                        match Json.getField("lineId", first) {
                            case Some(Json.JInt(n)) => n
                            case _ => 1i64
                        }
                    case _ => 1i64
                }
            case Err(_) => 1i64
        }

    /// Query storeConfig, storeViews, categories, collections, cmsBlocks, cmsPage & searchTerms.
    @Test
    pub def testGraphQlReturnsStoreConfigViewsCategoriesCollectionsAndCms(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Storefront GraphQL & API", "API Client", "GraphQL returns store config views categories collections and CMS", (_ctx, app) -> region rc {
            let client = TestSession.make(rc);
            let res = E2EHarness.postGraphQl(
                "{ storeConfig { storeName currencyCode } storeViews { code currencyCode rateBps } categories { slug name } collections { handle title } cmsBlocks(identifier: \"home_promo\") { identifier title } cmsPage(handle: \"our-story\") { handle title } searchTerms { queryText synonymFor } }",
                app, client
            );
            TestAssert.ok(res);
            TestAssert.bodyContains("currencyCode", res);
            TestAssert.bodyContains("flagship-audio", res);
            TestAssert.bodyContains("home_promo", res);
            TestAssert.bodyContains("our-story", res);
            TestAssert.bodyContains("gan", res);

            let intro = TestSession.get("/graphql", app, client);
            TestAssert.ok(intro);
            TestAssert.bodyContains("/graphql", intro)
        })

    /// Query filtered products list & single downloadable product with EAV attributes, tiers & links.
    @Test
    pub def testGraphQlReturnsFilteredProductsWithSpecsTiersAndDownloads(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Storefront GraphQL & API", "API Client", "GraphQL returns filtered products with specs tiers and downloads", (_ctx, app) -> region rc {
            let client = TestSession.make(rc);
            let res1 = E2EHarness.postGraphQl(
                "{ products(category: \"audio\", pageSize: 5) { sku slug name priceCents } product(slug: \"nova-studio-in-ear-monitors\") { sku attributes tierPrices variants } }",
                app, client
            );
            TestAssert.ok(res1);
            TestAssert.bodyContains("AUD-DAC-01", res1);
            TestAssert.bodyContains("AUD-IEM-02", res1);
            TestAssert.bodyContains("3.5mm Balanced", res1);
            TestAssert.bodyContains("2100", res1);

            let res2 = E2EHarness.postGraphQl(
                "{ product(slug: \"qmk-firmware-dsp-manual\") { sku productType taxClass downloadableLinks } }",
                app, client
            );
            TestAssert.ok(res2);
            TestAssert.bodyContains("DIG-DSP-01", res2);
            TestAssert.bodyContains("downloadable", res2);
            TestAssert.bodyContains("QMK Firmware", res2)
        })

    /// Malformed JSON / syntax returns 400; unknown field returns GraphQL errors array.
    @Test
    pub def testGraphQlRejectsMalformedQueryWith400AndReportsUnknownField(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Storefront GraphQL & API", "API Client", "GraphQL rejects malformed query with 400 and reports unknown field", (_ctx, app) -> region rc {
            let client = TestSession.make(rc);
            TestAssert.status(400, E2EHarness.postJson("/graphql", "{not-json", app, client));
            TestAssert.status(400, E2EHarness.postGraphQl("no braces here", app, client));

            let unk = E2EHarness.postGraphQl("{ nonExistentField { id } }", app, client);
            TestAssert.ok(unk);
            TestAssert.bodyContains("errors", unk);
            TestAssert.bodyContains("Unknown GraphQL field", unk);
            assertTrue(true)
        })

    /// Headless GraphQL mutations: createEmptyCart, addSimpleProductsToCart with modifiers, applyCouponToCart, newsletter.
    @Test
    pub def testGraphQlMutationsCreateCartAddWithModifiersApplyCouponAndSubscribeNewsletter(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Storefront GraphQL & API", "API Client", "GraphQL mutations create cart add with modifiers apply coupon and subscribe newsletter", (_ctx, app) -> region rc {
            let s = TestSession.make(rc);

            let prodQ = E2EHarness.postGraphQl("{ product(slug: \"pulse-usbc-dac-amp\") { name modifierGroups } }", app, s);
            TestAssert.ok(prodQ);
            TestAssert.bodyContains("Connector & Cable Option", prodQ);
            TestAssert.bodyContains("Balanced 4.4mm Pentaconn", prodQ);

            let createR = E2EHarness.postGraphQl("mutation { createEmptyCart }", app, s);
            TestAssert.ok(createR);
            let cartId = match Json.parse(Response.body(createR)) {
                case Ok(j) =>
                    match Json.getField("data", j) |> Option.flatMap(d -> Json.getField("createEmptyCart", d)) {
                        case Some(Json.JString(cid)) => cid
                        case _ => { Assert.fail("Expected string data.createEmptyCart in: ${Response.body(createR)}"); "" }
                    }
                case Err(e) => { Assert.fail("Invalid JSON: ${e}"); "" }
            };
            assertTrue(String.startsWith({prefix = "gql-"}, cartId));

            let addQ = "mutation { addSimpleProductsToCart(cartId: \"${cartId}\", sku: \"AUD-DAC-01\", quantity: 1, optionIds: \"3,4\") { cartId itemCount subtotalCents items } }";
            let addR = E2EHarness.postGraphQl(addQ, app, s);
            TestAssert.ok(addR);
            TestAssert.bodyContains("2700", addR);
            TestAssert.bodyContains("Balanced 4.4mm Pentaconn", addR);
            TestAssert.bodyContains("Hardshell Travel Case", addR);

            let cartQ = E2EHarness.postGraphQl("{ cart(cartId: \"${cartId}\") { cartId itemCount subtotalCents } }", app, s);
            TestAssert.ok(cartQ);
            TestAssert.bodyContains("2700", cartQ);

            let coupQ = "mutation { applyCouponToCart(cartId: \"${cartId}\", couponCode: \"WELCOME10\") { couponCode discountCents totalCents } }";
            let coupR = E2EHarness.postGraphQl(coupQ, app, s);
            TestAssert.ok(coupR);
            TestAssert.bodyContains("WELCOME10", coupR);
            TestAssert.bodyContains("270", coupR);

            let nlR = E2EHarness.postGraphQl("mutation { subscribeEmailToNewsletter(email: \"headless@example.com\") { email status } }", app, s);
            TestAssert.ok(nlR);
            TestAssert.bodyContains("headless@example.com", nlR);
            TestAssert.bodyContains("subscribed", nlR)
        })

    /// Full Headless GraphQL Checkout: updateCartItems, removeItemFromCart, placeOrder, generateCustomerToken, customer.
    @Test
    pub def testHeadlessGraphQlUpdatesCartRemovesItemPlacesOrderAndAuthenticatesCustomer(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Storefront GraphQL & API", "API Client", "Headless GraphQL updates cart removes item places order and authenticates customer", (_ctx, app) -> region rc {
            let s = TestSession.make(rc);

            let createR = E2EHarness.postGraphQl("mutation { createEmptyCart }", app, s);
            let cartId = match Json.parse(Response.body(createR)) {
                case Ok(j) =>
                    match Json.getField("data", j) |> Option.flatMap(d -> Json.getField("createEmptyCart", d)) {
                        case Some(Json.JString(cid)) => cid
                        case _ => { Assert.fail("Expected data.createEmptyCart"); "" }
                    }
                case Err(e) => { Assert.fail("Invalid JSON: ${e}"); "" }
            };

            let add1 = E2EHarness.postGraphQl(
                "mutation { addSimpleProductsToCart(cartId: \"${cartId}\", sku: \"AUD-DAC-01\", quantity: 1) { cartId itemCount subtotalCents items } }",
                app, s);
            TestAssert.ok(add1);
            let line1Id = extractFirstLineId(Response.body(add1));

            let add2 = E2EHarness.postGraphQl(
                "mutation { addSimpleProductsToCart(cartId: \"${cartId}\", sku: \"AUD-IEM-02\", quantity: 1) { cartId itemCount subtotalCents items } }",
                app, s);
            TestAssert.ok(add2);
            TestAssert.bodyContains("4600", add2);

            let updR = E2EHarness.postGraphQl(
                "mutation { updateCartItems(cartId: \"${cartId}\", lineId: ${line1Id}, quantity: 2) { cartId itemCount subtotalCents } }",
                app, s);
            TestAssert.ok(updR);
            TestAssert.bodyContains("6800", updR);

            let remR = E2EHarness.postGraphQl(
                "mutation { removeItemFromCart(cartId: \"${cartId}\", lineId: ${line1Id}) { cartId itemCount subtotalCents } }",
                app, s);
            TestAssert.ok(remR);
            TestAssert.bodyContains("2400", remR);

            let placeR = E2EHarness.postGraphQl(
                "mutation { placeOrder(cartId: \"${cartId}\", email: \"ada@example.com\", name: \"Ada Lovelace\", address: \"12 Engine Way\", city: \"Portland\", region: \"OR\", postalCode: \"97209\", country: \"United States\", paymentToken: \"tok_visa_ok\") { orderId orderNumber status totalCents accessToken } }",
                app, s);
            TestAssert.ok(placeR);
            TestAssert.bodyContains("2400", placeR);
            TestAssert.bodyContains("paid", placeR);

            let tokR = E2EHarness.postGraphQl(
                "mutation { generateCustomerToken(email: \"ada@example.com\", password: \"tech123\") { token userId email name } }",
                app, s);
            TestAssert.ok(tokR);
            let custTok = match Json.parse(Response.body(tokR)) {
                case Ok(j) =>
                    match Json.getField("data", j)
                        |> Option.flatMap(d -> Json.getField("generateCustomerToken", d))
                        |> Option.flatMap(m -> Json.getField("token", m)) {
                        case Some(Json.JString(t)) => t
                        case _ => { Assert.fail("Expected customer JWT token in: ${Response.body(tokR)}"); "" }
                    }
                case Err(e) => { Assert.fail("Invalid JSON: ${e}"); "" }
            };
            assertTrue(String.length(custTok) > 20);

            let custQ = E2EHarness.postGraphQl(
                "{ customer(token: \"${custTok}\") { id email name orders } }",
                app, s);
            TestAssert.ok(custQ);
            TestAssert.bodyContains("ada@example.com", custQ);
            TestAssert.bodyContains("2400", custQ)
        })
}
