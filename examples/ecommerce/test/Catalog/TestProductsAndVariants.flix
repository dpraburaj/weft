mod Tests.Catalog.ProductsAndVariants {
    use Support.E2EHarness
    use weft::Weft.App
    use weft::Weft.Behavior
    use weft::Weft.Method
    use weft::Weft.Request
    use weft::Weft.Response
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    def submitCheckoutFull(
        fields: List[(String, String)],
        app: App[ef],
        browser: TestSession[r]
    ): String \ ef + {Read[r], Write[r], Assert} = {
        let _ = TestSession.get("/checkout", app, browser);
        let r = TestSession.postFormWithCsrf("/checkout", fields, app, browser);
        TestAssert.status(303, r);
        match Response.header("Location", r) {
            case Some(loc) => loc
            case None      => { Assert.fail("Expected 303 redirect from /checkout"); "" }
        }
    }

    /// Admin creates a new product via multipart form, verifies storefront PDP, and inspects admin catalog list.
    @Test
    pub def testAdminCreatesUpdatesAndPublishesProductToStorefront(): Unit \ {IO, Assert} =
        E2EHarness.behavior("02 Catalog & Inventory", "Admin", "02.03 Create and publish a product to the storefront catalog (builds on 02.01)", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let shopper = TestSession.make(rc);

            Behavior.action("Admin signs in and creates Reference Studio Monitor via multipart form", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let newPg = TestSession.get("/admin/products/new", app, admin);
                TestAssert.ok(newPg);
                let csrfTok = Option.getWithDefault("", TestSession.csrfToken(admin));
                let boundary = "----WeftE2EProdBoundary";
                let fields =
                    ("_csrf", csrfTok) :: ("sku", "AUD-MON-99") :: ("name", "Reference Studio Monitor") ::
                    ("category", "audio") :: ("vendor", "Weft Electronics") :: ("status", "active") ::
                    ("tags", "flagship-audio,studio") :: ("description", "Nearfield balanced studio monitor.") ::
                    ("price_cents", "2600") :: ("stock", "15") :: Nil;
                let mpBody = List.foldLeft((acc, kv) ->
                    acc + "--${boundary}\r\nContent-Disposition: form-data; name=\"${fst(kv)}\"\r\n\r\n${snd(kv)}\r\n"
                , "", fields) + "--${boundary}--\r\n";
                let createReq = Request.make(Method.Post, "/admin/products")
                    |> Request.withHeader("Content-Type", "multipart/form-data; boundary=${boundary}")
                    |> Request.withBody(mpBody);
                let createRes = TestSession.send(createReq, app, admin);
                TestAssert.status(303, createRes)
            });

            Behavior.action("Shopper views the published product detail page on the storefront", () -> {
                let pdp = TestSession.get("/products/reference-studio-monitor", app, shopper);
                TestAssert.ok(pdp);
                TestAssert.bodyContains("Reference Studio Monitor", pdp);
                TestAssert.bodyContains("$26.00", pdp)
            });

            Behavior.action("Admin confirms the product and its edit link appear in the admin catalog list", () -> {
                let prodList = TestSession.get("/admin/products", app, admin);
                TestAssert.ok(prodList);
                TestAssert.bodyContains("Reference Studio Monitor", prodList);
                let editHrefOpt = E2EHarness.extractHrefWithPrefix("/admin/products/", Response.body(prodList));
                Behavior.verify("Admin catalog list includes a product edit link", Option.nonEmpty(editHrefOpt))
            })
        })

    /// HTMX variant switcher updates price, SKU, and replaces URL on product detail page.
    @Test
    pub def testShopperSwitchesProductVariantOnDetailPageViaHtmx(): Unit \ {IO, Assert} =
        E2EHarness.behavior("04 Discovery & Browsing", "Shopper", "04.05 Switch product variants live on the product page via HTMX with URL sync (builds on 02.03)", (_ctx, app) -> region rc {
            let shopper = TestSession.make(rc);

            Behavior.action("Shopper opens Pulse USB-C DAC and sees the default variant and price", () -> {
                let pdp = TestSession.get("/products/pulse-usbc-dac-amp", app, shopper);
                TestAssert.ok(pdp);
                TestAssert.bodyContains("USB-C / Matte Black", pdp);
                TestAssert.bodyContains("$22.00", pdp)
            });

            Behavior.action("Shopper switches to variant #2 via HTMX and receives updated SKU and URL replacement header", () -> {
                let sw = TestSession.hxGet("/products/pulse-usbc-dac-amp/variant?variant_id=2", app, shopper);
                TestAssert.ok(sw);
                TestAssert.bodyContains("AUD-DAC-01", sw);
                let _ = TestAssert.headerPresent("HX-Replace-Url", sw);
                ()
            })
        })

    /// Min/Max Sale Qty policy rejects quantities outside configured bounds with 422.
    @Test
    pub def testProductEnforcesMinAndMaxOrderQuantities(): Unit \ {IO, Assert} =
        E2EHarness.behavior("05 Cart & Configuration", "Shopper", "05.06 Reject cart quantities below minimum or above maximum order limits with 422 (validates 05.01)", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let shopper = TestSession.make(rc);

            Behavior.action("Admin configures minimum (2) and maximum (500) sale quantities on product #1", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let _ = TestSession.get("/admin/products/1/extras", app, admin);
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/products/1/inventory-policy",
                    ("allow_backorders", "1") :: ("min_sale_qty", "2") :: ("max_sale_qty", "500") :: Nil,
                    app, admin))
            });

            Behavior.action("Shopper opens the Pulse USB-C DAC product page", () -> {
                let pdp = TestSession.get("/products/pulse-usbc-dac-amp", app, shopper);
                TestAssert.ok(pdp)
            });

            Behavior.action("Cart rejects quantities below minimum (1) and above maximum (501) with 422", () -> {
                TestAssert.status(422, TestSession.postFormWithCsrf("/cart/items",
                    ("product_id", "1") :: ("quantity", "1") :: Nil, app, shopper));
                TestAssert.status(422, TestSession.postFormWithCsrf("/cart/items",
                    ("product_id", "1") :: ("quantity", "501") :: Nil, app, shopper))
            })
        })

    /// Backorders allowed override permits ordering above available stock through checkout.
    @Test
    pub def testProductAllowsBackorderCheckoutWhenEnabled(): Unit \ {IO, Assert} =
        E2EHarness.behavior("05 Cart & Configuration", "Shopper", "05.05 Allow adding and checking out backordered stock when backorders are enabled (builds on 02.09, 05.01)", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let shopper = TestSession.make(rc);

            Behavior.action("Admin enables backorders with a maximum quantity of 500 on product #1", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let _ = TestSession.get("/admin/products/1/extras", app, admin);
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/products/1/inventory-policy",
                    ("allow_backorders", "1") :: ("min_sale_qty", "2") :: ("max_sale_qty", "500") :: Nil,
                    app, admin))
            });

            Behavior.action("Shopper adds 150 backordered units to the cart", () -> {
                let _ = TestSession.get("/products/pulse-usbc-dac-amp", app, shopper);
                TestAssert.status(303, TestSession.postFormWithCsrf("/cart/items",
                    ("product_id", "1") :: ("quantity", "150") :: Nil, app, shopper))
            });

            Behavior.action("Shopper completes checkout for the backorder and views the order receipt", () -> {
                let loc = submitCheckoutFull(
                    ("customer_email", "bo@example.com") :: ("shipping_name", "Backorder Lab") ::
                    ("address", "10 Circuit St") :: ("city", "Portland") :: ("region", "OR") ::
                    ("postal_code", "97209") :: ("country", "United States") ::
                    ("shipping_method", "pickup") :: ("payment_method", "card") ::
                    ("payment_token", "tok_visa_ok") :: Nil,
                    app, shopper
                );
                let receipt = TestSession.get(loc, app, shopper);
                TestAssert.ok(receipt);
                TestAssert.bodyContains("Pulse USB-C DAC", receipt)
            })
        })
}
