mod Tests.Catalog.TransfersAndCustomData {
    use Support.E2EHarness
    use weft::Weft.Behavior
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    /// Admin creates an Inventory Transfer / PO, marks it in-transit, receives units, and sees variant stock increment.
    @Test
    pub def testAdminCreatesReceivesAndTracksInventoryTransferPurchaseOrder(): Unit \ {IO, Assert} =
        E2EHarness.behavior("02 Catalog & Inventory", "Admin", "02.10 Create, track in-transit, and receive a supplier purchase order transfer (extends 02.09)", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);

            Behavior.action("Admin creates purchase order PO-2026-DAC for 15 units of variant #1", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let page1 = TestSession.get("/admin/transfers", app, admin);
                TestAssert.ok(page1);
                TestAssert.bodyContains("Stock: 24", page1);

                let createRes = TestSession.postFormWithCsrf("/admin/transfers",
                    ("reference_code", "PO-2026-DAC") :: ("supplier_name", "Shenzhen Audio Lab") ::
                    ("source_location", "Factory") :: ("dest_location", "Main Warehouse") ::
                    ("variant_id", "1") :: ("qty_ordered", "15") :: ("note", "Q2 restock") :: Nil,
                    app, admin);
                TestAssert.status(303, createRes);

                let page2 = TestSession.get("/admin/transfers", app, admin);
                TestAssert.ok(page2);
                TestAssert.bodyContains("PO-2026-DAC", page2);
                TestAssert.bodyContains("draft", page2)
            });

            Behavior.action("Admin marks PO-2026-DAC as in-transit", () -> {
                let transitRes = TestSession.postFormWithCsrf("/admin/transfers/1/in-transit", Nil, app, admin);
                TestAssert.status(303, transitRes);
                let pageTransit = TestSession.get("/admin/transfers", app, admin);
                TestAssert.ok(pageTransit);
                TestAssert.bodyContains("in_transit", pageTransit)
            });

            Behavior.action("Admin receives all 15 units and confirms stock increments to 39", () -> {
                let recRes = TestSession.postFormWithCsrf("/admin/transfers/1/receive",
                    ("qty_received", "15") :: Nil,
                    app, admin);
                TestAssert.status(303, recRes);
                let pageDone = TestSession.get("/admin/transfers", app, admin);
                TestAssert.ok(pageDone);
                TestAssert.bodyContains("received", pageDone);
                TestAssert.bodyContains("Stock: 39", pageDone)
            })
        })

    /// Admin manages Metaobjects and Product Metafields and verifies visibility on PDP and Storefront GraphQL.
    @Test
    pub def testAdminManagesMetaobjectsAndProductMetafieldsExposedOnPdpAndGraphQl(): Unit \ {IO, Assert} =
        E2EHarness.behavior("02 Catalog & Inventory", "Admin", "02.07 Define custom metaobjects and product metafields exposed on PDP and GraphQL (extends 02.03)", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let shopper = TestSession.make(rc);

            Behavior.action("Admin signs in and creates the audio_engineer metaobject definition and entry", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let _ = TestSession.get("/admin/custom-data", app, admin);

                let defRes = TestSession.postFormWithCsrf("/admin/custom-data/defs",
                    ("type_code", "audio_engineer") :: ("name", "Audio Engineer") :: ("fields_spec", "name,specialty") :: Nil,
                    app, admin);
                TestAssert.status(303, defRes);

                let entryRes = TestSession.postFormWithCsrf("/admin/custom-data/entries",
                    ("type_code", "audio_engineer") :: ("handle", "linus-lab") ::
                    ("fields_json", "{\"name\":\"Linus\",\"specialty\":\"Balanced DACs\"}") ::
                    ("storefront_visible", "1") :: Nil,
                    app, admin);
                TestAssert.status(303, entryRes)
            });

            Behavior.action("Admin attaches a storefront-visible warranty metafield to Pulse USB-C DAC", () -> {
                let mfRes = TestSession.postFormWithCsrf("/admin/custom-data/metafields",
                    ("owner_type", "product") :: ("owner_id", "1") ::
                    ("namespace", "warranty") :: ("field_key", "coverage") ::
                    ("value_type", "single_line_text") :: ("field_value", "5-Year Studio Warranty") ::
                    ("storefront_visible", "1") :: Nil,
                    app, admin);
                TestAssert.status(303, mfRes);

                let page = TestSession.get("/admin/custom-data", app, admin);
                TestAssert.ok(page);
                TestAssert.bodyContains("linus-lab", page);
                TestAssert.bodyContains("5-Year Studio Warranty", page)
            });

            Behavior.action("Shopper sees the storefront-visible metafield on the product detail page", () -> {
                let pdp = TestSession.get("/products/pulse-usbc-dac-amp", app, shopper);
                TestAssert.ok(pdp);
                TestAssert.bodyContains("warranty.coverage", pdp);
                TestAssert.bodyContains("5-Year Studio Warranty", pdp)
            });

            Behavior.action("Headless GraphQL client queries metaobjects and product metafields", () -> {
                let resp = E2EHarness.postGraphQl(
                    "{ metaobjects(type: \"audio_engineer\") { typeCode handle fieldsJson } product(slug: \"pulse-usbc-dac-amp\") { slug metafields sellingPlans } }",
                    app, shopper
                );
                TestAssert.ok(resp);
                TestAssert.bodyContains("linus-lab", resp);
                TestAssert.bodyContains("5-Year Studio Warranty", resp)
            })
        })

    /// Admin sets per-location stock levels and transfers inventory between San Francisco Hub and Berlin Logistics.
    @Test
    pub def testAdminSetsPerLocationLevelsAndTransfersStockBetweenWarehouses(): Unit \ {IO, Assert} =
        E2EHarness.behavior("02 Catalog & Inventory", "Admin", "02.11 Allocate per-location stock levels and rebalance units between warehouses (extends 02.09, 02.10)", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);

            Behavior.action("Admin allocates 20 units at San Francisco Hub and 5 units at Berlin Logistics", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let _ = TestSession.get("/admin/inventory/levels", app, admin);
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/inventory/levels",
                    ("variant_id", "1") :: ("location_id", "1") :: ("available", "20") :: Nil,
                    app, admin));
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/inventory/levels",
                    ("variant_id", "1") :: ("location_id", "2") :: ("available", "5") :: Nil,
                    app, admin));
                let lvPage = TestSession.get("/admin/inventory/levels", app, admin);
                TestAssert.ok(lvPage);
                TestAssert.bodyContains("San Francisco Hub", lvPage);
                TestAssert.bodyContains("Berlin Logistics", lvPage)
            });

            Behavior.action("Admin creates and receives a 6-unit transfer from San Francisco Hub to Berlin Logistics", () -> {
                let _ = TestSession.get("/admin/transfers", app, admin);
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/transfers",
                    ("reference_code", "XFER-SF-BER") :: ("source_location", "San Francisco Hub") ::
                    ("dest_location", "Berlin Logistics") :: ("variant_id", "1") :: ("qty_ordered", "6") :: Nil,
                    app, admin));
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/transfers/1/receive",
                    ("qty_received", "6") :: Nil,
                    app, admin))
            });

            Behavior.action("Admin checks per-location inventory levels to confirm updated warehouse counts", () -> {
                let lvAfter = TestSession.get("/admin/inventory/levels", app, admin);
                TestAssert.ok(lvAfter);
                TestAssert.bodyContains("<td>14</td>", lvAfter);
                TestAssert.bodyContains("<td>11</td>", lvAfter)
            })
        })
}
