mod Tests.Api.StorefrontGraphQl {
    use Support.E2EHarness
    use Support.E2EHarness.E2EContext
    use weft::Weft.Behavior
    use Util.Json
    use Util.Json.FromJson
    use Util.Json.Json.{JArray, JString}
    use Util.Json.ToJson
    use weft::Weft.Response
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    def extractFirstLineId(jsonBody: String): Int64 \ Assert =
        match Json.parse(jsonBody) {
            case Ok(j) =>
                match FromJson.getAtKey("data", j)
                    |> Result.flatMap(d -> FromJson.getAtKey("addSimpleProductsToCart", d))
                    |> Result.flatMap(c -> FromJson.getAtKey("items", c)) {
                    case Ok(JArray(xs)) =>
                        match Vector.head(xs) |> Option.flatMap(first -> Result.toOption(FromJson.decodeAtKey("lineId", first))) {
                            case Some(n) => n
                            case None    => 1i64
                        }
                    case _ => 1i64
                }
            case Err(_) => 1i64
        }

    /// Query storeConfig, storeViews, categories, collections, cmsBlocks, cmsPage & searchTerms.
    @Test
    pub def testGraphQlReturnsStoreConfigViewsCategoriesCollectionsAndCms(): Unit \ {IO, Assert} =
        E2EHarness.behavior("14 APIs & Webhooks", "API Client", "14.03 Query store config, views, categories, collections, and CMS via Storefront GraphQL (builds on 01.05, 02.01, 03.01)", (_ctx, app) -> region rc {
            let client = TestSession.make(rc);

            Behavior.action("Query store config, views, categories, collections, CMS blocks, pages, and search terms", () -> {
                let res = E2EHarness.postGraphQl(
                    "{ storeConfig { storeName currencyCode } storeViews { code currencyCode rateBps } categories { slug name } collections { handle title } cmsBlocks(identifier: \"home_promo\") { identifier title } cmsPage(handle: \"our-story\") { handle title } searchTerms { queryText synonymFor } }",
                    app, client
                );
                TestAssert.ok(res);
                TestAssert.bodyContains("currencyCode", res);
                TestAssert.bodyContains("flagship-audio", res);
                TestAssert.bodyContains("home_promo", res);
                TestAssert.bodyContains("our-story", res);
                TestAssert.bodyContains("gan", res)
            });

            Behavior.action("Inspect the GraphQL endpoint schema overview via GET /graphql", () -> {
                let intro = TestSession.get("/graphql", app, client);
                TestAssert.ok(intro);
                TestAssert.jsonPathEq("endpoint", JString("/graphql"), intro)
            })
        })

    /// Query filtered products list & single downloadable product with EAV attributes, tiers & links.
    @Test
    pub def testGraphQlReturnsFilteredProductsWithSpecsTiersAndDownloads(): Unit \ {IO, Assert} =
        E2EHarness.behavior("14 APIs & Webhooks", "API Client", "14.04 Query filtered products with EAV specs, tier prices, and downloads via GraphQL (builds on 02.05, 07.01, 10.05)", (_ctx, app) -> region rc {
            let client = TestSession.make(rc);

            Behavior.action("Query audio category products with attributes, tier prices, and variants", () -> {
                let res1 = E2EHarness.postGraphQl(
                    "{ products(category: \"audio\", pageSize: 5) { sku slug name priceCents } product(slug: \"nova-studio-in-ear-monitors\") { sku attributes tierPrices variants } }",
                    app, client
                );
                TestAssert.ok(res1);
                TestAssert.bodyContains("AUD-DAC-01", res1);
                TestAssert.bodyContains("AUD-IEM-02", res1);
                TestAssert.bodyContains("3.5mm Balanced", res1);
                TestAssert.bodyContains("2100", res1)
            });

            Behavior.action("Query a downloadable digital product and inspect its downloadable links", () -> {
                let res2 = E2EHarness.postGraphQl(
                    "{ product(slug: \"qmk-firmware-dsp-manual\") { sku productType taxClass downloadableLinks } }",
                    app, client
                );
                TestAssert.ok(res2);
                TestAssert.jsonPathEq("data.product.sku", JString("DIG-DSP-01"), res2);
                TestAssert.jsonPathEq("data.product.productType", JString("downloadable"), res2);
                TestAssert.bodyContains("QMK Firmware", res2)
            })
        })

    /// Malformed JSON / syntax returns 400; unknown field returns GraphQL errors array.
    @Test
    pub def testGraphQlRejectsMalformedQueryWith400AndReportsUnknownField(): Unit \ {IO, Assert} =
        E2EHarness.behavior("14 APIs & Webhooks", "API Client", "14.09 Reject malformed GraphQL payloads with 400 and report unknown fields (validates 14.03)", (_ctx, app) -> region rc {
            let client = TestSession.make(rc);

            Behavior.action("Reject malformed JSON and invalid GraphQL syntax with 400 Bad Request", () -> {
                TestAssert.badRequest(E2EHarness.postJson("/graphql", "{not-json", app, client));
                TestAssert.badRequest(E2EHarness.postGraphQl("no braces here", app, client))
            });

            Behavior.action("Query an unknown GraphQL field and return a structured errors array", () -> {
                let unk = E2EHarness.postGraphQl("{ nonExistentField { id } }", app, client);
                TestAssert.ok(unk);
                TestAssert.bodyContains("errors", unk);
                TestAssert.bodyContains("Unknown GraphQL field", unk)
            })
        })

    /// Headless GraphQL cart mutations: createEmptyCart, addSimpleProductsToCart with modifiers, applyCouponToCart.
    @Test
    pub def testGraphQlCartMutationsAddProductWithModifiersAndApplyCoupon(): Unit \ {IO, Assert} =
        E2EHarness.behavior("14 APIs & Webhooks", "API Client", "14.05 Add configured items with modifiers and apply coupons via GraphQL cart mutations (builds on 05.02, 07.05)", (_ctx, app) -> region rc {
            let s = TestSession.make(rc);

            let cartId = Behavior.action("Inspect product modifier groups and create an empty headless cart", () -> {
                let prodQ = E2EHarness.postGraphQl("{ product(slug: \"pulse-usbc-dac-amp\") { name modifierGroups } }", app, s);
                TestAssert.ok(prodQ);
                TestAssert.bodyContains("Connector & Cable Option", prodQ);
                TestAssert.bodyContains("Balanced 4.4mm Pentaconn", prodQ);

                let createR = E2EHarness.postGraphQl("mutation { createEmptyCart }", app, s);
                TestAssert.ok(createR);
                let cid = TestAssert.jsonPathString("data.createEmptyCart", createR);
                Behavior.verify("Created headless cart ID has gql- prefix", String.startsWith({prefix = "gql-"}, cid));
                cid
            });

            Behavior.action("Add a product with connector and travel case modifiers to the cart", () -> {
                let addQ = "mutation { addSimpleProductsToCart(cartId: \"${cartId}\", sku: \"AUD-DAC-01\", quantity: 1, optionIds: \"3,4\") { cartId itemCount subtotalCents items } }";
                let addR = E2EHarness.postGraphQl(addQ, app, s);
                TestAssert.ok(addR);
                TestAssert.jsonPathEq("data.addSimpleProductsToCart.subtotalCents", ToJson.toJson(2700i64), addR);
                TestAssert.bodyContains("Balanced 4.4mm Pentaconn", addR);
                TestAssert.bodyContains("Hardshell Travel Case", addR)
            });

            Behavior.action("Read back the headless cart subtotal", () -> {
                let cartQ = E2EHarness.postGraphQl("{ cart(cartId: \"${cartId}\") { cartId itemCount subtotalCents } }", app, s);
                TestAssert.ok(cartQ);
                TestAssert.jsonPathEq("data.cart.subtotalCents", ToJson.toJson(2700i64), cartQ)
            });

            Behavior.action("Apply WELCOME10 coupon and verify 10% discount calculation", () -> {
                let coupQ = "mutation { applyCouponToCart(cartId: \"${cartId}\", couponCode: \"WELCOME10\") { couponCode discountCents totalCents } }";
                let coupR = E2EHarness.postGraphQl(coupQ, app, s);
                TestAssert.ok(coupR);
                TestAssert.jsonPathEq("data.applyCouponToCart.couponCode", JString("WELCOME10"), coupR);
                TestAssert.jsonPathEq("data.applyCouponToCart.discountCents", ToJson.toJson(270i64), coupR)
            })
        })

    /// Headless GraphQL newsletter subscription mutation.
    @Test
    pub def testGraphQlSubscribesEmailToNewsletter(): Unit \ {IO, Assert} =
        E2EHarness.behavior("14 APIs & Webhooks", "API Client", "14.08 Subscribe an email address to the newsletter via GraphQL mutation (builds on 03.09)", (_ctx, app) -> region rc {
            let s = TestSession.make(rc);

            Behavior.action("Subscribe headless@example.com via subscribeEmailToNewsletter mutation", () -> {
                let nlR = E2EHarness.postGraphQl("mutation { subscribeEmailToNewsletter(email: \"headless@example.com\") { email status } }", app, s);
                TestAssert.ok(nlR);
                TestAssert.jsonPathEq("data.subscribeEmailToNewsletter.email", JString("headless@example.com"), nlR);
                TestAssert.jsonPathEq("data.subscribeEmailToNewsletter.status", JString("subscribed"), nlR)
            })
        })

    /// Full Headless GraphQL Cart & Checkout: add items, updateCartItems, removeItemFromCart, placeOrder.
    @Test
    pub def testHeadlessGraphQlUpdatesCartRemovesItemAndPlacesOrder(): Unit \ {IO, Assert} =
        E2EHarness.behavior("14 APIs & Webhooks", "API Client", "14.06 Edit cart quantities, remove items, and place a paid order via headless GraphQL (builds on 09.01, 14.05)", (_ctx, app) -> region rc {
            let s = TestSession.make(rc);

            let (cartId, line1Id) = Behavior.action("Create a headless cart and add two audio products", () -> {
                let createR = E2EHarness.postGraphQl("mutation { createEmptyCart }", app, s);
                TestAssert.ok(createR);
                let cid = TestAssert.jsonPathString("data.createEmptyCart", createR);

                let add1 = E2EHarness.postGraphQl(
                    "mutation { addSimpleProductsToCart(cartId: \"${cid}\", sku: \"AUD-DAC-01\", quantity: 1) { cartId itemCount subtotalCents items } }",
                    app, s);
                TestAssert.ok(add1);
                let firstLine = extractFirstLineId(Response.body(add1));

                let add2 = E2EHarness.postGraphQl(
                    "mutation { addSimpleProductsToCart(cartId: \"${cid}\", sku: \"AUD-IEM-02\", quantity: 1) { cartId itemCount subtotalCents items } }",
                    app, s);
                TestAssert.ok(add2);
                TestAssert.jsonPathEq("data.addSimpleProductsToCart.subtotalCents", ToJson.toJson(4600i64), add2);
                (cid, firstLine)
            });

            Behavior.action("Update line 1 quantity to 2 and confirm subtotal increases to $68.00", () -> {
                let updR = E2EHarness.postGraphQl(
                    "mutation { updateCartItems(cartId: \"${cartId}\", lineId: ${line1Id}, quantity: 2) { cartId itemCount subtotalCents } }",
                    app, s);
                TestAssert.ok(updR);
                TestAssert.jsonPathEq("data.updateCartItems.subtotalCents", ToJson.toJson(6800i64), updR)
            });

            Behavior.action("Remove line 1 from the cart and confirm subtotal drops to $24.00", () -> {
                let remR = E2EHarness.postGraphQl(
                    "mutation { removeItemFromCart(cartId: \"${cartId}\", lineId: ${line1Id}) { cartId itemCount subtotalCents } }",
                    app, s);
                TestAssert.ok(remR);
                TestAssert.jsonPathEq("data.removeItemFromCart.subtotalCents", ToJson.toJson(2400i64), remR)
            });

            Behavior.action("Submit placeOrder mutation with a card token and confirm paid order", () -> {
                let placeR = E2EHarness.postGraphQl(
                    "mutation { placeOrder(cartId: \"${cartId}\", email: \"ada@example.com\", name: \"Ada Lovelace\", address: \"12 Engine Way\", city: \"Portland\", region: \"OR\", postalCode: \"97209\", country: \"United States\", paymentToken: \"tok_visa_ok\") { orderId orderNumber status totalCents accessToken } }",
                    app, s);
                TestAssert.ok(placeR);
                TestAssert.jsonPathEq("data.placeOrder.totalCents", ToJson.toJson(2400i64), placeR);
                TestAssert.jsonPathEq("data.placeOrder.status", JString("paid"), placeR)
            })
        })

    /// Headless GraphQL Customer Auth: generateCustomerToken and fetch authenticated customer profile & order history.
    @Test
    pub def testHeadlessGraphQlAuthenticatesCustomerAndFetchesOrders(): Unit \ {IO, Assert} =
        E2EHarness.behavior("14 APIs & Webhooks", "API Client", "14.07 Mint a customer JWT and query profile and order history via GraphQL (builds on 06.01, 14.06)", (_ctx, app) -> region rc {
            let s = TestSession.make(rc);

            Behavior.action("Place a headless order for Ada Lovelace so order history is populated", () -> {
                let createR = E2EHarness.postGraphQl("mutation { createEmptyCart }", app, s);
                TestAssert.ok(createR);
                let cid = TestAssert.jsonPathString("data.createEmptyCart", createR);

                let addR = E2EHarness.postGraphQl(
                    "mutation { addSimpleProductsToCart(cartId: \"${cid}\", sku: \"AUD-IEM-02\", quantity: 1) { cartId itemCount subtotalCents } }",
                    app, s);
                TestAssert.ok(addR);

                let placeR = E2EHarness.postGraphQl(
                    "mutation { placeOrder(cartId: \"${cid}\", email: \"ada@example.com\", name: \"Ada Lovelace\", address: \"12 Engine Way\", city: \"Portland\", region: \"OR\", postalCode: \"97209\", country: \"United States\", paymentToken: \"tok_visa_ok\") { orderId orderNumber status totalCents accessToken } }",
                    app, s);
                TestAssert.ok(placeR);
                TestAssert.jsonPathEq("data.placeOrder.totalCents", ToJson.toJson(2400i64), placeR);
                TestAssert.jsonPathEq("data.placeOrder.status", JString("paid"), placeR)
            });

            let custTok = Behavior.action("Mint a customer JWT via generateCustomerToken mutation", () -> {
                let tokR = E2EHarness.postGraphQl(
                    "mutation { generateCustomerToken(email: \"ada@example.com\", password: \"tech123\") { token userId email name } }",
                    app, s);
                TestAssert.ok(tokR);
                let issued = TestAssert.jsonPathString("data.generateCustomerToken.token", tokR);
                Behavior.verify("Customer JWT token length exceeds 20 characters", String.length(issued) > 20);
                issued
            });

            Behavior.action("Query authenticated customer profile and confirm order history is returned", () -> {
                let custQ = E2EHarness.postGraphQl(
                    "{ customer(token: \"${custTok}\") { id email name orders } }",
                    app, s);
                TestAssert.ok(custQ);
                TestAssert.jsonPathEq("data.customer.email", JString("ada@example.com"), custQ);
                TestAssert.bodyContains("2400", custQ)
            })
        })
}
