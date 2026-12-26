mod Tests.Catalog.CategoriesAndCollections {
    use Support.E2EHarness
    use weft::Weft.Behavior
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    /// Admin creates a new product category and verifies it in the admin list.
    @Test
    pub def testAdminCreatesProductCategory(): Unit \ {IO, Assert} =
        E2EHarness.behavior("02 Catalog & Inventory", "Admin", "02.01 Create a top-level product category to organize the catalog (builds on 01.01)", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);

            Behavior.action("Admin signs in and opens the category management page", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let catsPg = TestSession.get("/admin/categories", app, admin);
                TestAssert.ok(catsPg)
            });

            Behavior.action("Admin creates the Desk Merch category", () -> {
                let createCat = TestSession.postFormWithCsrf("/admin/categories",
                    ("slug", "merch") :: ("name", "Desk Merch") :: ("description", "Desk mats and cable ties") :: Nil,
                    app, admin);
                TestAssert.status(303, createCat)
            });

            Behavior.action("Admin confirms Desk Merch appears in the category list", () -> {
                let catsPg = TestSession.get("/admin/categories", app, admin);
                TestAssert.ok(catsPg);
                TestAssert.bodyContains("Desk Merch", catsPg)
            })
        })

    /// Shopper filters products by category, price range, availability, and sort order via HTMX grid.
    @Test
    pub def testShopperFiltersCatalogGridViaHtmx(): Unit \ {IO, Assert} =
        E2EHarness.behavior("04 Discovery & Browsing", "Shopper", "04.01 Filter the storefront catalog by category, price range, and stock via HTMX (builds on 02.01, 02.03)", (_ctx, app) -> region rc {
            let shopper = TestSession.make(rc);

            Behavior.action("Shopper loads the storefront catalog", () -> {
                let home = TestSession.get("/", app, shopper);
                TestAssert.ok(home)
            });

            Behavior.action("Shopper filters the HTMX product grid to in-stock audio items between $20 and $25", () -> {
                let filtered = TestSession.hxGet("/products/grid?category=audio&min_price=20&max_price=25&in_stock=1&sort=price_asc", app, shopper);
                TestAssert.ok(filtered);
                TestAssert.bodyContains("Pulse USB-C DAC", filtered)
            })
        })

    /// Admin creates a hierarchical child sub-category displayed in storefront tree and GraphQL.
    @Test
    pub def testAdminCreatesChildSubCategoryDisplayedInStorefrontTreeAndGraphQl(): Unit \ {IO, Assert} =
        E2EHarness.behavior("02 Catalog & Inventory", "Admin", "02.02 Nest child sub-categories into the storefront tree and GraphQL (extends 02.01)", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let shopper = TestSession.make(rc);

            Behavior.action("Shopper opens storefront home and sees seeded child categories", () -> {
                let home0 = TestSession.get("/", app, shopper);
                TestAssert.ok(home0);
                TestAssert.bodyContains("Studio Monitors &amp; IEMs", home0)
            });

            Behavior.action("Admin signs in and creates child sub-category Macro Pads under parent #2", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let _ = TestSession.get("/admin/categories", app, admin);
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/categories",
                    ("slug", "macro-pads") :: ("name", "Macro Pads") ::
                    ("description", "Programmable wireless macro pads.") :: ("parent_id", "2") :: Nil,
                    app, admin))
            });

            Behavior.action("Shopper reloads the storefront and sees Macro Pads in the category tree", () -> {
                let home1 = TestSession.get("/", app, shopper);
                TestAssert.ok(home1);
                TestAssert.bodyContains("Macro Pads", home1)
            });

            Behavior.action("Headless GraphQL client queries categories and sees macro-pads with parentId", () -> {
                let gql = E2EHarness.postGraphQl("{ categories { slug name parentId } }", app, shopper);
                TestAssert.ok(gql);
                TestAssert.bodyContains("macro-pads", gql);
                TestAssert.bodyContains("parentId", gql)
            })
        })

    /// Parent category rollup filtering includes products assigned to child sub-categories.
    @Test
    pub def testFilteringByParentCategoryIncludesProductsFromChildSubCategories(): Unit \ {IO, Assert} =
        E2EHarness.behavior("04 Discovery & Browsing", "Shopper", "04.02 Roll up child sub-category products when filtering by a parent category (builds on 02.02, 04.01)", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let shopper = TestSession.make(rc);

            Behavior.action("Admin assigns Pulse USB-C DAC to the studio-audio child sub-category", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let _ = TestSession.get("/admin/products/1/edit", app, admin);
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/products/1",
                    ("name", "Pulse USB-C DAC") :: ("category", "studio-audio") ::
                    ("vendor", "Weft Electronics") :: ("status", "active") :: ("tags", "audio,studio") ::
                    ("description", "Balanced studio USB-C DAC amp.") ::
                    ("meta_title", "Pulse USB-C DAC") :: ("meta_description", "Studio USB-C audio DAC") ::
                    ("price_cents", "2200") :: ("compare_at_price_cents", "") :: Nil,
                    app, admin))
            });

            Behavior.action("Shopper filters by the child studio-audio category and sees the product", () -> {
                let childPg = TestSession.get("/?category=studio-audio", app, shopper);
                TestAssert.ok(childPg);
                TestAssert.bodyContains("Pulse USB-C DAC", childPg)
            });

            Behavior.action("Shopper filters by the parent audio category and sees child products rolled up", () -> {
                let parentPg = TestSession.get("/?category=audio", app, shopper);
                TestAssert.ok(parentPg);
                TestAssert.bodyContains("Pulse USB-C DAC", parentPg)
            })
        })

    /// Shopper browses the storefront collections index and opens a smart collection.
    @Test
    pub def testShopperBrowsesSeededSmartCollections(): Unit \ {IO, Assert} =
        E2EHarness.behavior("04 Discovery & Browsing", "Shopper", "04.04 Browse storefront collections directory and dynamic smart collections (builds on 02.08)", (_ctx, app) -> region rc {
            let shopper = TestSession.make(rc);

            Behavior.action("Shopper opens the storefront collections directory", () -> {
                let idx = TestSession.get("/collections", app, shopper);
                TestAssert.ok(idx);
                TestAssert.bodyContains("Flagship Audio", idx)
            });

            Behavior.action("Shopper opens the Flagship Audio smart collection and sees matching products", () -> {
                let det = TestSession.get("/collections/flagship-audio", app, shopper);
                TestAssert.ok(det);
                TestAssert.bodyContains("Pulse USB-C DAC", det)
            })
        })

    /// Admin creates a manual product collection published to the storefront.
    @Test
    pub def testAdminCreatesManualProductCollection(): Unit \ {IO, Assert} =
        E2EHarness.behavior("02 Catalog & Inventory", "Admin", "02.08 Curate and publish a manual product collection to the storefront (builds on 02.03)", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let shopper = TestSession.make(rc);

            Behavior.action("Admin signs in and creates the Engineer Favorites manual collection", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let _ = TestSession.get("/admin/collections", app, admin);
                let mk = TestSession.postFormWithCsrf("/admin/collections",
                    ("handle", "engineer-favorites") :: ("title", "Engineer Favorites") ::
                    ("description", "Staff picks") :: ("collection_type", "manual") :: Nil, app, admin);
                TestAssert.status(303, mk)
            });

            Behavior.action("Shopper opens the published Engineer Favorites collection page", () -> {
                let pubCol = TestSession.get("/collections/engineer-favorites", app, shopper);
                TestAssert.ok(pubCol);
                TestAssert.bodyContains("Engineer Favorites", pubCol)
            })
        })
}
