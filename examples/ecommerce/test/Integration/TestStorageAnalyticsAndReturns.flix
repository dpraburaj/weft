mod Integration.TestStorageAnalyticsAndReturns {
    use Assert.{assertEq, assertTrue}
    use Support.DbHarness
    use weft::Weft.Body
    use weft::Weft.Method
    use weft::Weft.Request
    use weft::Weft.Response
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    @Test
    pub def testStorageMultipartGalleryUploadRmaReturnRestockAndCteWindowAnalytics(): Unit \ {IO, Assert} =
        DbHarness.withTestEnv((db, app) -> {
            region rc {
                let admin = TestSession.make(rc);
                let _ = DbHarness.loginAs("admin@weftelectronics.com", "admin123", app, admin);
                let _ = TestSession.get("/admin/products/1/edit", app, admin);
                let csrfTok = Option.getWithDefault("", TestSession.csrfToken(admin));

                // 1. Upload gallery photo via Weft.Storage multipart/form-data
                let boundary = "----WeftGalleryBoundary";
                let pngBytes = "<svg xmlns=\"http://www.w3.org/2000/svg\"></svg>";
                let mpBody =
                    "--${boundary}\r\nContent-Disposition: form-data; name=\"_csrf\"\r\n\r\n${csrfTok}\r\n" +
                    "--${boundary}\r\nContent-Disposition: form-data; name=\"alt_text\"\r\n\r\nClose-up anodized chassis\r\n" +
                    "--${boundary}\r\nContent-Disposition: form-data; name=\"image\"; filename=\"chassis.svg\"\r\nContent-Type: image/svg+xml\r\n\r\n${pngBytes}\r\n" +
                    "--${boundary}--\r\n";
                let upReq = Request.make(Method.Post, "/admin/products/1/images")
                    |> Request.withHeader("Content-Type", "multipart/form-data; boundary=${boundary}")
                    |> Request.withBody(mpBody);
                let upRes = TestSession.send(upReq, app, admin);
                TestAssert.status(303, upRes);

                let imgRes = TestSession.get("/media/images/1", app, admin);
                TestAssert.ok(imgRes);
                TestAssert.bodyContains("<svg", imgRes);

                // 2. Customer places order -> requests return (RMA) -> admin approves with refund & restock!
                let ada = TestSession.make(rc);
                let _ = DbHarness.loginAs("ada@example.com", "tech123", app, ada);
                let stockBefore = DbHarness.variantStock(db, 1i64);
                let _ = TestSession.get("/", app, ada);
                let _ = TestSession.hxPostFormWithCsrf("/cart/items", ("variant_id", "1") :: ("quantity", "2") :: Nil, app, ada);
                let _ = TestSession.get("/checkout", app, ada);
                let rPlace = TestSession.postFormWithCsrf("/checkout",
                    ("shipping_name", "Ada") :: ("address", "12 Engine Way") :: ("city", "Portland") ::
                    ("region", "OR") :: ("postal_code", "97209") :: ("country", "United States") :: Nil, app, ada);
                TestAssert.status(303, rPlace);
                let oid = DbHarness.latestOrderId(db);
                assertEq(expected = stockBefore - 2, DbHarness.variantStock(db, 1i64));

                let rRetReq = TestSession.postFormWithCsrf("/orders/${oid}/return",
                    ("reason", "Bag seal damaged in transit") :: Nil, app, ada);
                TestAssert.status(303, rRetReq);

                // Admin approves RMA #1 with $44.00 refund & restock = 1
                let _ = TestSession.get("/admin/returns", app, admin);
                let rResolve = TestSession.postFormWithCsrf("/admin/returns/1/resolve",
                    ("decision", "approve") :: ("refund_cents", "4400") :: ("restock", "1") ::
                    ("resolution_note", "Approved full merchandise refund") :: Nil, app, admin);
                TestAssert.status(303, rResolve);
                assertEq(expected = stockBefore, DbHarness.variantStock(db, 1i64));

                // 3. CTE + Window Analytics & Customers CRM render cleanly on live SQLite
                let ana = TestSession.get("/admin/analytics", app, admin);
                TestAssert.ok(ana);
                TestAssert.bodyContains("Pulse USB-C DAC &amp; Headphone Amp", ana);
                let crm = TestSession.get("/admin/customers", app, admin);
                TestAssert.ok(crm);
                TestAssert.bodyContains("Ada Lovelace", crm);
                let _ = Body.utf8Bytes;
                assertTrue(true)
            }
        })

}
