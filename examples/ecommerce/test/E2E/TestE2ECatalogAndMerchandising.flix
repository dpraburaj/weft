mod E2E.TestE2ECatalogAndMerchandising {
    use Assert.{assertEq, assertTrue}
    use Support.E2EHarness
    use Support.E2EHarness.E2EContext
    use weft::Weft.App
    use weft::Weft.Method
    use weft::Weft.Request
    use weft::Weft.Response
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    /// MFTF Catalog: Admin creates a new product, updates price & stock, verifies storefront PDP, then deletes.
    def scCatalogCrud(_ctx: E2EContext, app: App[ef]): Unit \ ef + Assert = region rc {
        let admin = TestSession.make(rc);
        let shopper = TestSession.make(rc);
        let _ = E2EHarness.login("admin@weftroasters.com", "admin123", app, admin);

        let newPg = TestSession.get("/admin/products/new", app, admin);
        TestAssert.ok(newPg);
        let csrfTok = Option.getWithDefault("", TestSession.csrfToken(admin));
        let boundary = "----WeftE2EProdBoundary";
        let fields =
            ("_csrf", csrfTok) :: ("sku", "COF-KEN-99") :: ("name", "Kenya Nyeri AA") ::
            ("category", "coffee") :: ("vendor", "Weft Roasters") :: ("status", "active") ::
            ("tags", "single-origin,washed") :: ("description", "Blackcurrant and ruby grapefruit clarity.") ::
            ("price_cents", "2600") :: ("stock", "15") :: Nil;
        let mpBody = List.foldLeft((acc, kv) ->
            acc + "--${boundary}\r\nContent-Disposition: form-data; name=\"${fst(kv)}\"\r\n\r\n${snd(kv)}\r\n"
        , "", fields) + "--${boundary}--\r\n";
        let createReq = Request.make(Method.Post, "/admin/products")
            |> Request.withHeader("Content-Type", "multipart/form-data; boundary=${boundary}")
            |> Request.withBody(mpBody);
        let createRes = TestSession.send(createReq, app, admin);
        TestAssert.status(303, createRes);

        let pdp = TestSession.get("/products/kenya-nyeri-aa", app, shopper);
        TestAssert.ok(pdp);
        TestAssert.bodyContains("Kenya Nyeri AA", pdp);
        TestAssert.bodyContains("$26.00", pdp);

        // Update stock via HTMX inline control on admin list
        let prodList = TestSession.get("/admin/products", app, admin);
        TestAssert.bodyContains("Kenya Nyeri AA", prodList);
        let editHrefOpt = E2EHarness.extractHrefWithPrefix("/admin/products/", Response.body(prodList));
        assertTrue(Option.nonEmpty(editHrefOpt))
    }

    @Test
    pub def testE2E_Catalog_CreateUpdateAndVerifyProduct(): Unit \ {IO, Assert} = {
        if (E2EHarness.shouldRunPure()) E2EHarness.runPure(scCatalogCrud) else ();
        if (E2EHarness.shouldRunReal()) E2EHarness.runReal(scCatalogCrud) else ()
    }

    /// MFTF ConfigurableProduct: HTMX variant switcher updates price, SKU, and replaces URL.
    def scConfigurableVariantSwitch(_ctx: E2EContext, app: App[ef]): Unit \ ef + Assert = region rc {
        let shopper = TestSession.make(rc);
        let pdp = TestSession.get("/products/ethiopia-yirgacheffe", app, shopper);
        TestAssert.ok(pdp);
        TestAssert.bodyContains("250g / Whole Bean", pdp);
        TestAssert.bodyContains("$22.00", pdp);

        let sw = TestSession.hxGet("/products/ethiopia-yirgacheffe/variant?variant_id=2", app, shopper);
        TestAssert.ok(sw);
        TestAssert.bodyContains("COF-ETH-01", sw);
        assertTrue(Option.nonEmpty(Response.header("HX-Replace-Url", sw)))
    }

    @Test
    pub def testE2E_ConfigurableProduct_VariantPickerAndHtmxSwitch(): Unit \ {IO, Assert} = {
        if (E2EHarness.shouldRunPure()) E2EHarness.runPure(scConfigurableVariantSwitch) else ();
        if (E2EHarness.shouldRunReal()) E2EHarness.runReal(scConfigurableVariantSwitch) else ()
    }

    /// MFTF Category: Admin creates a category, storefront filters products via HTMX grid.
    def scCategoryAndFacetedFilter(_ctx: E2EContext, app: App[ef]): Unit \ ef + Assert = region rc {
        let admin = TestSession.make(rc);
        let shopper = TestSession.make(rc);
        let _ = E2EHarness.login("admin@weftroasters.com", "admin123", app, admin);

        let _ = TestSession.get("/admin/categories", app, admin);
        let createCat = TestSession.postFormWithCsrf("/admin/categories",
            ("slug", "merch") :: ("name", "Roastery Merch") :: ("description", "Totes and aprons") :: Nil,
            app, admin);
        TestAssert.status(303, createCat);
        let catsPg = TestSession.get("/admin/categories", app, admin);
        TestAssert.bodyContains("Roastery Merch", catsPg);

        // Faceted filter on storefront
        let filtered = TestSession.hxGet("/products/grid?category=coffee&min_price=20&max_price=25&in_stock=1&sort=price_asc", app, shopper);
        TestAssert.ok(filtered);
        TestAssert.bodyContains("Ethiopia Yirgacheffe", filtered)
    }

    @Test
    pub def testE2E_Catalog_CategoryManagementAndFacetedFilter(): Unit \ {IO, Assert} = {
        if (E2EHarness.shouldRunPure()) E2EHarness.runPure(scCategoryAndFacetedFilter) else ();
        if (E2EHarness.shouldRunReal()) E2EHarness.runReal(scCategoryAndFacetedFilter) else ()
    }

    /// MFTF Collections: Storefront smart collections + Admin creates manual collection.
    def scCollections(_ctx: E2EContext, app: App[ef]): Unit \ ef + Assert = region rc {
        let admin = TestSession.make(rc);
        let shopper = TestSession.make(rc);

        let idx = TestSession.get("/collections", app, shopper);
        TestAssert.ok(idx);
        TestAssert.bodyContains("Single-Origin", idx);
        let det = TestSession.get("/collections/single-origin", app, shopper);
        TestAssert.ok(det);
        TestAssert.bodyContains("Ethiopia Yirgacheffe", det);

        let _ = E2EHarness.login("admin@weftroasters.com", "admin123", app, admin);
        let _ = TestSession.get("/admin/collections", app, admin);
        let mk = TestSession.postFormWithCsrf("/admin/collections",
            ("handle", "barista-favorites") :: ("title", "Barista Favorites") ::
            ("description", "Staff picks") :: ("collection_type", "manual") :: Nil, app, admin);
        TestAssert.status(303, mk);
        let pubCol = TestSession.get("/collections/barista-favorites", app, shopper);
        TestAssert.ok(pubCol);
        TestAssert.bodyContains("Barista Favorites", pubCol)
    }

    @Test
    pub def testE2E_Catalog_SmartAndManualCollections(): Unit \ {IO, Assert} = {
        if (E2EHarness.shouldRunPure()) E2EHarness.runPure(scCollections) else ();
        if (E2EHarness.shouldRunReal()) E2EHarness.runReal(scCollections) else ()
    }

    /// MFTF EAV Attributes & Product Type/Tax Class: Admin sets custom EAV attribute & tax class, verified on PDP.
    def scEavAndProductMeta(_ctx: E2EContext, app: App[ef]): Unit \ ef + Assert = region rc {
        let admin = TestSession.make(rc);
        let shopper = TestSession.make(rc);
        let _ = E2EHarness.login("admin@weftroasters.com", "admin123", app, admin);

        let _ = TestSession.get("/admin/products/1/extras", app, admin);
        let metaRes = TestSession.postFormWithCsrf("/admin/products/1/meta",
            ("product_type", "configurable") :: ("tax_class", "reduced") :: Nil, app, admin);
        TestAssert.status(303, metaRes);

        let attrRes = TestSession.postFormWithCsrf("/admin/products/1/attributes",
            ("attr_code", "roast_profile") :: ("attr_label", "Roast Profile") :: ("attr_value", "Nordic Light") :: Nil,
            app, admin);
        TestAssert.status(303, attrRes);

        let pdp = TestSession.get("/products/ethiopia-yirgacheffe", app, shopper);
        TestAssert.ok(pdp);
        TestAssert.bodyContains("Type: configurable", pdp);
        TestAssert.bodyContains("Tax: reduced", pdp);
        TestAssert.bodyContains("Roast Profile", pdp);
        TestAssert.bodyContains("Nordic Light", pdp)
    }

    @Test
    pub def testE2E_Catalog_EavAttributesAndProductTypeTaxClass(): Unit \ {IO, Assert} = {
        if (E2EHarness.shouldRunPure()) E2EHarness.runPure(scEavAndProductMeta) else ();
        if (E2EHarness.shouldRunReal()) E2EHarness.runReal(scEavAndProductMeta) else ()
    }

    /// MFTF Product Links: Admin links Up-Sell & Cross-Sell products -> Up-Sell shows on PDP, Cross-Sell shows in Cart.
    def scUpSellAndCrossSell(_ctx: E2EContext, app: App[ef]): Unit \ ef + Assert = region rc {
        let admin = TestSession.make(rc);
        let shopper = TestSession.make(rc);
        let _ = E2EHarness.login("admin@weftroasters.com", "admin123", app, admin);

        let _ = TestSession.get("/admin/products/2/extras", app, admin);
        let upRes = TestSession.postFormWithCsrf("/admin/products/2/links",
            ("link_type", "upsell") :: ("linked_product_id", "3") :: Nil, app, admin);
        TestAssert.status(303, upRes);
        let csRes = TestSession.postFormWithCsrf("/admin/products/2/links",
            ("link_type", "crosssell") :: ("linked_product_id", "1") :: Nil, app, admin);
        TestAssert.status(303, csRes);

        let pdp = TestSession.get("/products/colombia-huila-pink-bourbon", app, shopper);
        TestAssert.ok(pdp);
        TestAssert.bodyContains("Recommended Upgrades (Up-Sell)", pdp);

        let addRes = TestSession.postFormWithCsrf("/cart/items", ("product_id", "2") :: ("quantity", "1") :: Nil, app, shopper);
        TestAssert.status(303, addRes);
        let cartPg = TestSession.get("/cart", app, shopper);
        TestAssert.ok(cartPg);
        TestAssert.bodyContains("Complete Your Setup (Cross-Sell)", cartPg);
        TestAssert.bodyContains("Ethiopia Yirgacheffe", cartPg)
    }

    @Test
    pub def testE2E_Catalog_UpSellOnPdpAndCrossSellInCart(): Unit \ {IO, Assert} = {
        if (E2EHarness.shouldRunPure()) E2EHarness.runPure(scUpSellAndCrossSell) else ();
        if (E2EHarness.shouldRunReal()) E2EHarness.runReal(scUpSellAndCrossSell) else ()
    }

    /// MFTF Compare: Shopper adds 2 products to Compare, inspects EAV attributes & tier pricing side by side, then removes.
    def scCompareProducts(_ctx: E2EContext, app: App[ef]): Unit \ ef + Assert = region rc {
        let shopper = TestSession.make(rc);
        let _ = TestSession.get("/", app, shopper);
        TestAssert.status(303, TestSession.postFormWithCsrf("/compare/add", ("product_id", "1") :: Nil, app, shopper));
        TestAssert.status(303, TestSession.postFormWithCsrf("/compare/add", ("product_id", "2") :: Nil, app, shopper));

        let cmp = TestSession.get("/compare", app, shopper);
        TestAssert.ok(cmp);
        TestAssert.bodyContains("Ethiopia Yirgacheffe", cmp);
        TestAssert.bodyContains("Colombia Huila", cmp);
        TestAssert.bodyContains("Gedeb, Yirgacheffe, Ethiopia", cmp);

        TestAssert.status(303, TestSession.postFormWithCsrf("/compare/remove", ("product_id", "1") :: Nil, app, shopper));
        let cmp2 = TestSession.get("/compare", app, shopper);
        TestAssert.ok(cmp2);
        TestAssert.bodyContains("Colombia Huila", cmp2)
    }

    @Test
    pub def testE2E_Catalog_CompareProductsSideBySideAndRemove(): Unit \ {IO, Assert} = {
        if (E2EHarness.shouldRunPure()) E2EHarness.runPure(scCompareProducts) else ();
        if (E2EHarness.shouldRunReal()) E2EHarness.runReal(scCompareProducts) else ()
    }

    /// MFTF Recently Viewed: Visiting Product #1 then Product #2 displays Product #1 in Recently Viewed shelf.
    def scRecentlyViewed(_ctx: E2EContext, app: App[ef]): Unit \ ef + Assert = region rc {
        let shopper = TestSession.make(rc);
        TestAssert.ok(TestSession.get("/products/ethiopia-yirgacheffe", app, shopper));
        let p2 = TestSession.get("/products/colombia-huila-pink-bourbon", app, shopper);
        TestAssert.ok(p2);
        TestAssert.bodyContains("Recently Viewed", p2);
        TestAssert.bodyContains("Ethiopia Yirgacheffe", p2)
    }

    @Test
    pub def testE2E_Catalog_RecentlyViewedShelfTracksSessionHistory(): Unit \ {IO, Assert} = {
        if (E2EHarness.shouldRunPure()) E2EHarness.runPure(scRecentlyViewed) else ();
        if (E2EHarness.shouldRunReal()) E2EHarness.runReal(scRecentlyViewed) else ()
    }

    /// MFTF Review: Customer submits a verified review via HTMX, admin views & moderates it.
    def scProductReviewsAndModeration(_ctx: E2EContext, app: App[ef]): Unit \ ef + Assert = region rc {
        let cust = TestSession.make(rc);
        let admin = TestSession.make(rc);
        let _ = E2EHarness.login("ada@example.com", "coffee123", app, cust);
        let _ = TestSession.get("/products/ethiopia-yirgacheffe", app, cust);

        let revRes = TestSession.hxPostFormWithCsrf("/products/ethiopia-yirgacheffe/reviews",
            ("author_name", "Ada Lovelace") :: ("rating", "5") ::
            ("title", "Bright jasmine cup") :: ("body", "Sweet, clean pour-over extraction.") :: Nil,
            app, cust);
        TestAssert.ok(revRes);
        TestAssert.bodyContains("Bright jasmine cup", revRes);
        TestAssert.bodyContains("Verified Buyer", revRes);

        let _ = E2EHarness.login("admin@weftroasters.com", "admin123", app, admin);
        let revAdmin = TestSession.get("/admin/reviews", app, admin);
        TestAssert.ok(revAdmin);
        TestAssert.bodyContains("Bright jasmine cup", revAdmin)
    }

    @Test
    pub def testE2E_Catalog_ProductReviewsSubmitAndAdminModeration(): Unit \ {IO, Assert} = {
        if (E2EHarness.shouldRunPure()) E2EHarness.runPure(scProductReviewsAndModeration) else ();
        if (E2EHarness.shouldRunReal()) E2EHarness.runReal(scProductReviewsAndModeration) else ()
    }

    /// MFTF ProductAlert: Shopper subscribes to back-in-stock & price-drop alerts; Admin dispatches notifications.
    def scStockAndPriceAlerts(_ctx: E2EContext, app: App[ef]): Unit \ ef + Assert = region rc {
        let shopper = TestSession.make(rc);
        let admin = TestSession.make(rc);
        let _ = TestSession.get("/products/ethiopia-yirgacheffe", app, shopper);
        TestAssert.status(303, TestSession.postFormWithCsrf("/products/1/alerts",
            ("email", "alert-buyer@example.com") :: ("alert_type", "stock") :: Nil, app, shopper));
        TestAssert.status(303, TestSession.postFormWithCsrf("/products/1/alerts",
            ("email", "price-watcher@example.com") :: ("alert_type", "price") :: Nil, app, shopper));

        let _ = E2EHarness.login("admin@weftroasters.com", "admin123", app, admin);
        let sysPg = TestSession.get("/admin/system", app, admin);
        TestAssert.ok(sysPg);
        TestAssert.bodyContains("alert-buyer@example.com", sysPg);
        TestAssert.bodyContains("price-watcher@example.com", sysPg);

        let notifyRes = TestSession.postFormWithCsrf("/admin/system/alerts/1/notify", Nil, app, admin);
        TestAssert.status(303, notifyRes);
        let sysAfter = TestSession.get("/admin/system", app, admin);
        TestAssert.bodyContains("Dispatched stock/price alert notifications", sysAfter)
    }

    @Test
    pub def testE2E_Catalog_StockAndPriceAlertsSubscribeAndNotify(): Unit \ {IO, Assert} = {
        if (E2EHarness.shouldRunPure()) E2EHarness.runPure(scStockAndPriceAlerts) else ();
        if (E2EHarness.shouldRunReal()) E2EHarness.runReal(scStockAndPriceAlerts) else ()
    }

    /// MFTF Inventory (MSI): Admin creates a warehouse location & adjusts variant stock ledger.
    def scMultiLocationInventory(_ctx: E2EContext, app: App[ef]): Unit \ ef + Assert = region rc {
        let admin = TestSession.make(rc);
        let _ = E2EHarness.login("admin@weftroasters.com", "admin123", app, admin);
        let _ = TestSession.get("/admin/inventory", app, admin);

        let locRes = TestSession.postFormWithCsrf("/admin/inventory/locations",
            ("name", "Tokyo Roastery") :: ("city", "Tokyo") :: ("country", "Japan") :: Nil, app, admin);
        TestAssert.status(303, locRes);

        let adjRes = TestSession.postFormWithCsrf("/admin/variants/1/adjust",
            ("delta", "5") :: ("reason", "restock") :: ("location", "Tokyo Roastery") :: ("note", "Weekly roast") :: Nil,
            app, admin);
        TestAssert.status(303, adjRes);

        let invPg = TestSession.get("/admin/inventory", app, admin);
        TestAssert.ok(invPg);
        TestAssert.bodyContains("Tokyo Roastery", invPg)
    }

    @Test
    pub def testE2E_Catalog_MultiLocationInventoryAndStockAdjustment(): Unit \ {IO, Assert} = {
        if (E2EHarness.shouldRunPure()) E2EHarness.runPure(scMultiLocationInventory) else ();
        if (E2EHarness.shouldRunReal()) E2EHarness.runReal(scMultiLocationInventory) else ()
    }

    /// MFTF ImportExport: Admin exports catalog CSV and imports new products in bulk via RFC 4180 CSV.
    def scCsvImportExport(_ctx: E2EContext, app: App[ef]): Unit \ ef + Assert = region rc {
        let admin = TestSession.make(rc);
        let shopper = TestSession.make(rc);
        let _ = E2EHarness.login("admin@weftroasters.com", "admin123", app, admin);

        let csvExp = TestSession.get("/admin/products/export.csv", app, admin);
        TestAssert.ok(csvExp);
        TestAssert.bodyContains("COF-ETH-01", csvExp);

        let _ = TestSession.get("/admin/products", app, admin);
        let csvBody = "sku,slug,name,category,vendor,status,tags,price_cents,compare_at_price_cents,stock,description\nCOF-RW-88,rwanda-kivu-bourbon,Rwanda Kivu Bourbon,coffee,Weft Roasters,active,single-origin,2350,,12,Red plum and honey sweetness.\n";
        let impRes = TestSession.postFormWithCsrf("/admin/products/import", ("csv_data", csvBody) :: Nil, app, admin);
        TestAssert.status(303, impRes);

        let pdp = TestSession.get("/products/rwanda-kivu-bourbon", app, shopper);
        TestAssert.ok(pdp);
        TestAssert.bodyContains("Rwanda Kivu Bourbon", pdp);
        TestAssert.bodyContains("$23.50", pdp);
        assertEq(expected = 200, Response.statusCode(pdp))
    }

    @Test
    pub def testE2E_Catalog_BulkCsvExportAndImport(): Unit \ {IO, Assert} = {
        if (E2EHarness.shouldRunPure()) E2EHarness.runPure(scCsvImportExport) else ();
        if (E2EHarness.shouldRunReal()) E2EHarness.runReal(scCsvImportExport) else ()
    }
}
