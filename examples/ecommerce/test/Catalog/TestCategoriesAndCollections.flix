mod Tests.Catalog.CategoriesAndCollections {
    use Support.E2EHarness
    use Support.E2EHarness.E2EContext
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    /// Admin creates a category and shopper filters products via HTMX grid.
    @Test
    pub def testAdminManagesCategoriesAndShopperFiltersCatalog(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Catalog & Merchandising", "Admin", "Admin manages categories and shopper filters catalog", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let shopper = TestSession.make(rc);
            let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);

            let _ = TestSession.get("/admin/categories", app, admin);
            let createCat = TestSession.postFormWithCsrf("/admin/categories",
                ("slug", "merch") :: ("name", "Desk Merch") :: ("description", "Desk mats and cable ties") :: Nil,
                app, admin);
            TestAssert.status(303, createCat);
            let catsPg = TestSession.get("/admin/categories", app, admin);
            TestAssert.bodyContains("Desk Merch", catsPg);

            let filtered = TestSession.hxGet("/products/grid?category=audio&min_price=20&max_price=25&in_stock=1&sort=price_asc", app, shopper);
            TestAssert.ok(filtered);
            TestAssert.bodyContains("Pulse USB-C DAC", filtered)
        })

    /// Admin creates a hierarchical child sub-category displayed in storefront tree and GraphQL.
    @Test
    pub def testAdminCreatesChildSubCategoryDisplayedInStorefrontTreeAndGraphQl(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Catalog & Merchandising", "Admin", "Admin creates child sub category displayed in storefront tree and GraphQL", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let shopper = TestSession.make(rc);

            let home0 = TestSession.get("/", app, shopper);
            TestAssert.ok(home0);
            TestAssert.bodyContains("Studio Monitors &amp; IEMs", home0);

            let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
            let _ = TestSession.get("/admin/categories", app, admin);
            TestAssert.status(303, TestSession.postFormWithCsrf("/admin/categories",
                ("slug", "macro-pads") :: ("name", "Macro Pads") ::
                ("description", "Programmable wireless macro pads.") :: ("parent_id", "2") :: Nil,
                app, admin));

            let home1 = TestSession.get("/", app, shopper);
            TestAssert.ok(home1);
            TestAssert.bodyContains("Macro Pads", home1);

            let gql = E2EHarness.postGraphQl("{ categories { slug name parentId } }", app, shopper);
            TestAssert.ok(gql);
            TestAssert.bodyContains("macro-pads", gql);
            TestAssert.bodyContains("parentId", gql)
        })

    /// Parent category rollup filtering includes products assigned to child sub-categories.
    @Test
    pub def testFilteringByParentCategoryIncludesProductsFromChildSubCategories(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Catalog & Merchandising", "Shopper", "Filtering by parent category includes products from child sub categories", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let shopper = TestSession.make(rc);
            let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
            let _ = TestSession.get("/admin/products/1/edit", app, admin);

            TestAssert.status(303, TestSession.postFormWithCsrf("/admin/products/1",
                ("name", "Pulse USB-C DAC") :: ("category", "studio-audio") ::
                ("vendor", "Weft Electronics") :: ("status", "active") :: ("tags", "audio,studio") ::
                ("description", "Balanced studio USB-C DAC amp.") ::
                ("meta_title", "Pulse USB-C DAC") :: ("meta_description", "Studio USB-C audio DAC") ::
                ("price_cents", "2200") :: ("compare_at_price_cents", "") :: Nil,
                app, admin));

            let childPg = TestSession.get("/?category=studio-audio", app, shopper);
            TestAssert.ok(childPg);
            TestAssert.bodyContains("Pulse USB-C DAC", childPg);

            let parentPg = TestSession.get("/?category=audio", app, shopper);
            TestAssert.ok(parentPg);
            TestAssert.bodyContains("Pulse USB-C DAC", parentPg)
        })

    /// Storefront smart collections and admin-created manual product collections.
    @Test
    pub def testAdminCreatesSmartAndManualProductCollections(): Unit \ {IO, Assert} =
        E2EHarness.behavior("Catalog & Merchandising", "Admin", "Admin creates smart and manual product collections", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let shopper = TestSession.make(rc);

            let idx = TestSession.get("/collections", app, shopper);
            TestAssert.ok(idx);
            TestAssert.bodyContains("Flagship Audio", idx);
            let det = TestSession.get("/collections/flagship-audio", app, shopper);
            TestAssert.ok(det);
            TestAssert.bodyContains("Pulse USB-C DAC", det);

            let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
            let _ = TestSession.get("/admin/collections", app, admin);
            let mk = TestSession.postFormWithCsrf("/admin/collections",
                ("handle", "engineer-favorites") :: ("title", "Engineer Favorites") ::
                ("description", "Staff picks") :: ("collection_type", "manual") :: Nil, app, admin);
            TestAssert.status(303, mk);
            let pubCol = TestSession.get("/collections/engineer-favorites", app, shopper);
            TestAssert.ok(pubCol);
            TestAssert.bodyContains("Engineer Favorites", pubCol)
        })
}
