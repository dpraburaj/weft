mod Features.TestAdmin {
    use Assert.assertEq
    use Assert.assertTrue
    use weft::Weft.Email
    use weft::Weft.Response
    use weft::Weft.TestAssert
    use weft::Weft.TestSession
    use weft::Weft.UploadedFile

    @Test
    pub def testCustomerForbiddenOnAdminDashboard(): Unit \ {IO, Assert} =
        TestHarness.withTestEnv((_, app) -> region rc {
            let customer = TestSession.make(rc);
            let _ = TestHarness.loginAs("ada@example.com", "coffee123", app, customer);

            TestAssert.forbidden(TestSession.get("/admin", app, customer))
        })

    @Test
    pub def testAdminMultipartImageUploadAndInlineStockUpdate(): Unit \ {IO, Assert} =
        TestHarness.withTestEnv((db, app) -> region rc {
            let admin = TestSession.make(rc);
            let _ = TestHarness.loginAs("admin@weftroasters.com", "admin123", app, admin);

            TestAssert.ok(TestSession.get("/admin", app, admin));

            // 1. Multipart product creation with binary PNG header bytes
            let pngBytes: Vector[Int8] = Vector#{-119i8, 80i8, 78i8, 71i8, 13i8, 10i8, 26i8, 10i8, 0i8, 1i8, 2i8, 3i8};
            let imgFile = UploadedFile.make("image", "kenya.png", "image/png", pngBytes);
            let createRes = TestSession.postMultipartWithCsrf(
                "/admin/products",
                ("sku", "COF-KEN-05") ::
                ("name", "Kenya AA Nyeri") ::
                ("category", "coffee") ::
                ("description", "Bright blackcurrant and Meyer lemon single origin.") ::
                ("price_cents", "2600") ::
                ("stock", "17") ::
                Nil,
                imgFile :: Nil,
                app,
                admin
            );
            TestAssert.status(303, createRes);

            // 2. Binary media endpoint returns exact PNG bytes stored in SQLite BLOB
            let newPid = TestHarness.latestProductId(db);
            let mediaRes = TestSession.get("/media/products/${newPid}", app, admin);
            TestAssert.ok(mediaRes);
            TestAssert.header("Content-Type", "image/png", mediaRes);
            assertEq(expected = pngBytes, Response.bodyBytes(mediaRes));

            // 3. HTMX inline stock update updates DB and returns refreshed stock form partial
            let stockRes = TestSession.hxPostWithCsrf(
                "/admin/products/${newPid}/stock",
                ("stock", "42") :: Nil,
                app,
                admin
            );
            TestAssert.ok(stockRes);
            TestAssert.inputValue("stock", "42", stockRes);
            assertEq(expected = 42, TestHarness.productStock(db, newPid))
        })

    @Test
    pub def testAdminOrderFulfillmentStatusUpdateDispatchesEmailJob(): Unit \ {IO, Assert} =
        TestHarness.withTestEnv((db, app) -> region rc {
            // 1. Customer places an order
            let cust = TestSession.make(rc);
            let _ = TestHarness.loginAs("ada@example.com", "coffee123", app, cust);
            let _ = TestSession.get("/", app, cust);
            let _ = TestSession.hxPostWithCsrf("/cart/items", ("product_id", "1") :: ("quantity", "1") :: Nil, app, cust);
            let _ = TestSession.get("/checkout", app, cust);
            let _ = TestSession.postFormWithCsrf(
                "/checkout",
                ("shipping_name", "Ada Lovelace") ::
                ("address", "12 Analytical Engine Way") :: ("city", "London") ::
                ("postal_code", "SW1A 1AA") :: ("country", "UK") :: Nil,
                app,
                cust
            );
            let orderId = TestHarness.latestOrderId(db);
            // Clear confirmation email job first so we isolate the status email job
            let _ = TestHarness.drainJobs(db);

            // 2. Admin transitions order status paid -> shipped via HTMX
            let admin = TestSession.make(rc);
            let _ = TestHarness.loginAs("admin@weftroasters.com", "admin123", app, admin);
            let _ = TestSession.get("/admin", app, admin);

            let statusRes = TestSession.hxPostWithCsrf(
                "/admin/orders/${orderId}/status",
                ("status", "shipped") :: Nil,
                app,
                admin
            );
            TestAssert.ok(statusRes);
            TestAssert.bodyContains("status-shipped", statusRes);

            // 3. AdminJobs handler sends rich HTML + text status update email via Weft.Mailer
            let emails = TestHarness.drainJobs(db);
            assertEq(expected = 1, List.length(emails));
            match emails {
                case msg :: Nil =>
                    assertEq(expected = "ada@example.com" :: Nil, Email.to(msg));
                    assertTrue(String.contains({substr = "shipped"}, Email.subject(msg)));
                    assertTrue(Option.nonEmpty(Email.htmlBody(msg)))
                case _ => Assert.fail("Expected exactly 1 status email")
            };

            // 4. Dedicated admin pages render cleanly with active filtering
            let ordersFiltered = TestSession.getQuery("/admin/orders", ("status", "shipped") :: Nil, app, admin);
            TestAssert.ok(ordersFiltered);
            TestAssert.bodyContains("WR-", ordersFiltered);

            let lowStockPage = TestSession.getQuery("/admin/products", ("stock", "low") :: Nil, app, admin);
            TestAssert.ok(lowStockPage);
            TestAssert.bodyContains("Stoneware Tasting Cups", lowStockPage);

            let newProdPage = TestSession.get("/admin/products/new", app, admin);
            TestAssert.ok(newProdPage);
            TestAssert.bodyContains("Create Product", newProdPage)
        })

}
