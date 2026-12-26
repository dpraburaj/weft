mod Tests.Catalog.InventoryMediaAndCsv {
    use Assert.assertEq
    use Shared.Csv
    use Support.E2EHarness
    use weft::Weft.Behavior
    use weft::Weft.Method
    use weft::Weft.Request
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    /// Multi-location inventory: Admin creates a warehouse location and adjusts variant stock ledger.
    @Test
    pub def testAdminAddsWarehouseLocationAndAdjustsVariantInventory(): Unit \ {IO, Assert} =
        E2EHarness.behavior("02 Catalog & Inventory", "Admin", "02.09 Add warehouse locations and record variant stock adjustments (builds on 02.03)", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);

            Behavior.action("Admin signs in and adds Tokyo Warehouse as an inventory location", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let _ = TestSession.get("/admin/inventory", app, admin);
                let locRes = TestSession.postFormWithCsrf("/admin/inventory/locations",
                    ("name", "Tokyo Warehouse") :: ("city", "Tokyo") :: ("country", "Japan") :: Nil, app, admin);
                TestAssert.status(303, locRes)
            });

            Behavior.action("Admin records a +5 restock adjustment for variant #1 at Tokyo Warehouse", () -> {
                let adjRes = TestSession.postFormWithCsrf("/admin/variants/1/adjust",
                    ("delta", "5") :: ("reason", "restock") :: ("location", "Tokyo Warehouse") :: ("note", "Weekly restock") :: Nil,
                    app, admin);
                TestAssert.status(303, adjRes)
            });

            Behavior.action("Admin inspects the inventory ledger and confirms Tokyo Warehouse appears", () -> {
                let invPg = TestSession.get("/admin/inventory", app, admin);
                TestAssert.ok(invPg);
                TestAssert.bodyContains("Tokyo Warehouse", invPg)
            })
        })

    /// Admin uploads a multipart gallery image to a product, serves it via /media/images/:id, and deletes it.
    @Test
    pub def testAdminUploadsServesAndDeletesProductGalleryImage(): Unit \ {IO, Assert} =
        E2EHarness.behavior("02 Catalog & Inventory", "Admin", "02.04 Upload, serve, and delete product gallery media with 404 after removal (extends 02.03)", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let shopper = TestSession.make(rc);

            Behavior.action("Admin signs in and uploads an SVG gallery image to product #1", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let _ = TestSession.get("/admin/products/1/edit", app, admin);
                let csrfTok = Option.getWithDefault("", TestSession.csrfToken(admin));

                let boundary = "----WeftGalleryBoundary";
                let svgBytes = "<svg xmlns=\"http://www.w3.org/2000/svg\"><rect width=\"10\" height=\"10\"/></svg>";
                let mpBody =
                    "--${boundary}\r\nContent-Disposition: form-data; name=\"_csrf\"\r\n\r\n${csrfTok}\r\n" +
                    "--${boundary}\r\nContent-Disposition: form-data; name=\"alt_text\"\r\n\r\nClose-up anodized chassis\r\n" +
                    "--${boundary}\r\nContent-Disposition: form-data; name=\"image\"; filename=\"chassis.svg\"\r\nContent-Type: image/svg+xml\r\n\r\n${svgBytes}\r\n" +
                    "--${boundary}--\r\n";
                let upReq = Request.make(Method.Post, "/admin/products/1/images")
                    |> Request.withHeader("Content-Type", "multipart/form-data; boundary=${boundary}")
                    |> Request.withBody(mpBody);
                TestAssert.status(303, TestSession.send(upReq, app, admin))
            });

            Behavior.action("Shopper fetches the uploaded gallery image from /media/images/1", () -> {
                let imgRes = TestSession.get("/media/images/1", app, shopper);
                TestAssert.ok(imgRes);
                TestAssert.bodyContains("<svg", imgRes)
            });

            Behavior.action("Admin deletes the uploaded gallery image", () -> {
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/products/1/images/1/delete", Nil, app, admin))
            });

            Behavior.action("Confirm the deleted gallery image returns 404 Not Found", () -> {
                TestAssert.status(404, TestSession.get("/media/images/1", app, shopper))
            })
        })

    /// Admin exports the catalog to an RFC 4180 CSV file.
    @Test
    pub def testAdminExportsCatalogToCsv(): Unit \ {IO, Assert} =
        E2EHarness.behavior("02 Catalog & Inventory", "Admin", "02.13 Export the product catalog to RFC 4180 CSV (builds on 02.03)", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);

            Behavior.action("Admin signs in to the management console", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let prodPg = TestSession.get("/admin/products", app, admin);
                TestAssert.ok(prodPg)
            });

            Behavior.action("Admin downloads the catalog CSV export containing seeded SKUs", () -> {
                let csvExp = TestSession.get("/admin/products/export.csv", app, admin);
                TestAssert.ok(csvExp);
                TestAssert.bodyContains("AUD-DAC-01", csvExp)
            })
        })

    /// Admin bulk imports new products via RFC 4180 CSV and verifies storefront visibility.
    @Test
    pub def testAdminBulkImportsProductsViaCsv(): Unit \ {IO, Assert} =
        E2EHarness.behavior("02 Catalog & Inventory", "Admin", "02.12 Bulk-import new catalog products from RFC 4180 CSV (extends 02.03)", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let shopper = TestSession.make(rc);

            Behavior.action("Admin signs in and submits a CSV import with a new product row", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let _ = TestSession.get("/admin/products", app, admin);
                let csvBody = "sku,slug,name,category,vendor,status,tags,price_cents,compare_at_price_cents,stock,description\nAUD-AMP-88,mini-desktop-headphone-amp,Mini Desktop Headphone Amp,audio,Weft Electronics,active,flagship-audio,2350,,12,Low-noise Class-A desktop amp.\n";
                let impRes = TestSession.postFormWithCsrf("/admin/products/import", ("csv_data", csvBody) :: Nil, app, admin);
                TestAssert.status(303, impRes)
            });

            Behavior.action("Shopper opens the newly imported product page and sees its name and price", () -> {
                let pdp = TestSession.get("/products/mini-desktop-headphone-amp", app, shopper);
                TestAssert.ok(pdp);
                TestAssert.bodyContains("Mini Desktop Headphone Amp", pdp);
                TestAssert.bodyContains("$23.50", pdp)
            })
        })

    /// Pure RFC 4180 CSV quoting, escaping, and roundtrip parser check.
    @Test
    pub def testPureRfc4180CsvEncodeAndParseRoundtrip(): Unit \ Assert = {
        let encoded = Csv.encodeTable(
            "sku" :: "name" :: "description" :: Nil,
            ("SKU-1" :: "DAC, \"Reference\"" :: "Anodized, milled chassis" :: Nil) :: Nil
        );
        let parsed = Csv.parseWithHeaders(encoded);
        assertEq(expected = 1, List.length(parsed));
        match parsed {
            case row :: _ =>
                assertEq(expected = Some("SKU-1"), Map.get("sku", row));
                assertEq(expected = Some("DAC, \"Reference\""), Map.get("name", row));
                assertEq(expected = Some("Anodized, milled chassis"), Map.get("description", row))
            case Nil => Assert.fail("Expected 1 parsed CSV row")
        }
    }
}
