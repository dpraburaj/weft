mod Unit.TestAdminCsvAndImport {
    use Assert.assertEq
    use Shared.Csv
    use Support.PureHarness
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    @Test
    pub def testPureRfc4180CsvEncodeAndParseRoundtrip(): Unit \ Assert = {
        let encoded = Csv.encodeTable(
            "sku" :: "name" :: "description" :: Nil,
            ("SKU-1" :: "Mug, \"Large\"" :: "Glazed, handmade" :: Nil) :: Nil
        );
        let parsed = Csv.parseWithHeaders(encoded);
        assertEq(expected = 1, List.length(parsed));
        match parsed {
            case row :: _ =>
                assertEq(expected = Some("SKU-1"), Map.get("sku", row));
                assertEq(expected = Some("Mug, \"Large\""), Map.get("name", row));
                assertEq(expected = Some("Glazed, handmade"), Map.get("description", row))
            case Nil => Assert.fail("Expected 1 parsed CSV row")
        }
    }

    @Test
    pub def testPureAdminCsvProductImportExportAndOrderExport(): Unit \ Assert = {
        let _ = PureHarness.runPureShop(app -> {
            region rc {
                let admin = TestSession.make(rc);
                let _ = PureHarness.loginPure("admin@weftelectronics.com", "admin123", app, admin);
                let _ = TestSession.get("/admin/products", app, admin);

                // Export products CSV
                let expRes = TestSession.get("/admin/products/export.csv", app, admin);
                TestAssert.ok(expRes);
                TestAssert.bodyContains("sku,slug,name,category", expRes);
                TestAssert.bodyContains("AUD-DAC-01", expRes);

                // Import 1 new product + update 1 existing product via CSV
                let csvPayload =
                    "sku,slug,name,category,vendor,price_cents,stock,description\n" +
                    "CSV-NEW-01,usbc-audio-splitter,USB-C Audio Splitter,displays,VoltWorks,4200,19,\"Dual-output, braided splitter\"\n" +
                    "AUD-DAC-01,pulse-usbc-dac-amp,Pulse USB-C DAC Pro,audio,Weft Electronics,2500,30,Updated pro revision\n";
                let impRes = TestSession.postFormWithCsrf("/admin/products/import", ("csv_data", csvPayload) :: Nil, app, admin);
                TestAssert.status(303, impRes);
                let afterImp = TestSession.follow(impRes, app, admin);
                TestAssert.ok(afterImp);
                TestAssert.bodyContains("1 created, 1 updated", afterImp);
                TestAssert.bodyContains("USB-C Audio Splitter", afterImp);
                TestAssert.bodyContains("Pulse USB-C DAC Pro", afterImp);

                // Export orders CSV
                let ordCsv = TestSession.get("/admin/orders/export.csv", app, admin);
                TestAssert.ok(ordCsv);
                TestAssert.bodyContains("order_number,created_at,customer_email", ordCsv)
            }
        });
        ()
    }

}
