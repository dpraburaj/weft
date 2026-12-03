mod Features.TestCheckout {
    use Assert.assertEq
    use Assert.assertTrue
    use weft::Weft.Email
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    @Test
    pub def testCheckoutAuthGuardAndValidationAndAtomicSuccess(): Unit \ {IO, Assert} =
        TestHarness.withTestEnv((db, app) -> region rc {
            let browser = TestSession.make(rc);

            // 1. Unauthenticated /checkout redirects to /login
            let unauthRes = TestSession.get("/checkout", app, browser);
            TestAssert.redirectsTo("/login", unauthRes);

            // 2. Sign in as Ada and add 2× Ethiopia Yirgacheffe (initial stock 24) + WELCOME10
            let _ = TestHarness.loginAs("ada@example.com", "coffee123", app, browser);
            let _ = TestSession.get("/", app, browser);
            let _ = TestSession.hxPostWithCsrf("/cart/items", ("product_id", "1") :: ("quantity", "2") :: Nil, app, browser);
            let _ = TestSession.hxPostWithCsrf("/cart/promo", ("code", "WELCOME10") :: Nil, app, browser);

            // 3. Invalid checkout form returns 422 with inline field errors
            let checkoutGet = TestSession.get("/checkout", app, browser);
            TestAssert.ok(checkoutGet);

            let badCk = TestSession.postFormWithCsrf(
                "/checkout",
                ("shipping_name", "") :: ("address", "1") ::
                ("city", "") :: ("postal_code", "") :: ("country", "") :: Nil,
                app,
                browser
            );
            TestAssert.unprocessable(badCk);
            TestAssert.bodyContains("field-error", badCk);
            assertEq(expected = 0i64, TestHarness.orderCount(db));

            // 4. Valid checkout places order atomically, decrements stock 24 -> 22, clears cart
            let okCk = TestSession.postFormWithCsrf(
                "/checkout",
                ("shipping_name", "Ada Lovelace") ::
                ("address", "12 Analytical Engine Way") :: ("city", "London") ::
                ("postal_code", "SW1A 1AA") :: ("country", "United Kingdom") :: Nil,
                app,
                browser
            );
            let receiptLoc = TestAssert.redirectsPrefix("/orders/", okCk);
            assertEq(expected = 22, TestHarness.productStock(db, 1i64));
            assertEq(expected = 1i64, TestHarness.orderCount(db));

            // 5. Follow PRG redirect to receipt page -> shows order number & confirmation
            let receiptRes = TestSession.follow(okCk, app, browser);
            TestAssert.ok(receiptRes);
            assertEq(expected = Some(receiptLoc), TestSession.lastUrl(browser));
            TestAssert.bodyContains("WR-", receiptRes);
            TestAssert.bodyContains("Ethiopia Yirgacheffe Washed", receiptRes);

            // 6. Transactional outbox job sends rich HTML + text confirmation email via Weft.Mailer
            let emails = TestHarness.drainJobs(db);
            assertEq(expected = 1, List.length(emails));
            match emails {
                case msg :: Nil =>
                    assertEq(expected = "ada@example.com" :: Nil, Email.to(msg));
                    assertTrue(String.contains({substr = "Confirmed"}, Email.subject(msg)));
                    assertTrue(Option.nonEmpty(Email.htmlBody(msg)))
                case _ => Assert.fail("Expected exactly 1 confirmation email")
            }
        })

    @Test
    pub def testInsufficientStockAtomicRollback(): Unit \ {IO, Assert} =
        TestHarness.withTestEnv((db, app) -> region rc {
            let browser = TestSession.make(rc);
            let _ = TestHarness.loginAs("ada@example.com", "coffee123", app, browser);
            let _ = TestSession.get("/", app, browser);

            // Add 2 units of product #1 while stock is 24
            let _ = TestSession.hxPostWithCsrf("/cart/items", ("product_id", "1") :: ("quantity", "2") :: Nil, app, browser);

            // Simulate concurrent buyer exhausting inventory down to 1 before checkout
            TestHarness.forceProductStock(db, 1i64, 1);

            let _ = TestSession.get("/checkout", app, browser);
            let conflictRes = TestSession.postFormWithCsrf(
                "/checkout",
                ("shipping_name", "Ada Lovelace") ::
                ("address", "12 Analytical Engine Way") :: ("city", "London") ::
                ("postal_code", "SW1A 1AA") :: ("country", "UK") :: Nil,
                app,
                browser
            );
            TestAssert.conflict(conflictRes);
            TestAssert.bodyContains("Insufficient stock", conflictRes);

            // Verify complete rollback: stock remains 1, 0 orders created, 0 emails queued
            assertEq(expected = 1, TestHarness.productStock(db, 1i64));
            assertEq(expected = 0i64, TestHarness.orderCount(db));
            assertEq(expected = 0, List.length(TestHarness.drainJobs(db)))
        })

    @Test
    pub def testOrderOwnershipEnforced(): Unit \ {IO, Assert} =
        TestHarness.withTestEnv((db, app) -> region rc {
            // 1. Ada places an order
            let ada = TestSession.make(rc);
            let _ = TestHarness.loginAs("ada@example.com", "coffee123", app, ada);
            let _ = TestSession.get("/", app, ada);
            let _ = TestSession.hxPostWithCsrf("/cart/items", ("product_id", "1") :: ("quantity", "1") :: Nil, app, ada);
            let _ = TestSession.get("/checkout", app, ada);
            let _ = TestSession.postFormWithCsrf(
                "/checkout",
                ("shipping_name", "Ada Lovelace") ::
                ("address", "12 Analytical Engine Way") :: ("city", "London") ::
                ("postal_code", "SW1A 1AA") :: ("country", "UK") :: Nil,
                app,
                ada
            );
            let orderId = TestHarness.latestOrderId(db);

            // 2. A second registered customer cannot view Ada's order receipt (403 Forbidden)
            let bob = TestSession.make(rc);
            let _ = TestSession.get("/register", app, bob);
            let _ = TestSession.postFormWithCsrf(
                "/register",
                ("name", "Bob") :: ("email", "bob@example.com") :: ("password", "password123") :: Nil,
                app,
                bob
            );
            let forbiddenRes = TestSession.get("/orders/${orderId}", app, bob);
            TestAssert.forbidden(forbiddenRes);

            // 3. Admin CAN view any order receipt
            let admin = TestSession.make(rc);
            let _ = TestHarness.loginAs("admin@weftroasters.com", "admin123", app, admin);
            let adminOrderRes = TestSession.get("/orders/${orderId}", app, admin);
            TestAssert.ok(adminOrderRes)
        })

}
