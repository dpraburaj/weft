mod Tests.Auth.StoreCreditAndSegments {
    use Support.E2EHarness
    use weft::Weft.Behavior
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    /// Admin grants Store Credit to a customer, customer sees it on /account and redeems it at checkout.
    @Test
    pub def testAdminGrantsStoreCreditAndCustomerRedeemsAtCheckout(): Unit \ {IO, Assert} =
        E2EHarness.behavior("07 Pricing & Promotions", "Customer", "07.12 Grant customer store credit and redeem it against checkout balance (builds on 05.01, 06.01)", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let cust = TestSession.make(rc);

            Behavior.action("Admin grants $10.00 store credit to Ada Lovelace", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let custPage = TestSession.get("/admin/customers/1", app, admin);
                TestAssert.ok(custPage);
                let grantRes = TestSession.postFormWithCsrf("/admin/customers/1/store-credit",
                    ("delta_cents", "1000") :: ("kind", "grant") :: ("note", "VIP welcome credit") :: Nil,
                    app, admin);
                TestAssert.status(303, grantRes);
                let afterGrant = TestSession.get("/admin/customers/1", app, admin);
                TestAssert.ok(afterGrant);
                TestAssert.bodyContains("$10.00", afterGrant)
            });

            Behavior.action("Customer sees the $10.00 store credit grant on /account", () -> {
                let _ = E2EHarness.login("ada@example.com", "tech123", app, cust);
                let acct1 = TestSession.get("/account", app, cust);
                TestAssert.ok(acct1);
                TestAssert.bodyContains("$10.00", acct1);
                TestAssert.bodyContains("VIP welcome credit", acct1)
            });

            Behavior.action("Customer applies store credit at checkout and pays $12.00 instead of $22.00", () -> {
                let _ = TestSession.postFormWithCsrf("/cart/items", ("product_id", "1") :: ("quantity", "1") :: Nil, app, cust);
                let applyRes = TestSession.postFormWithCsrf("/cart/store-credit",
                    ("apply", "1") :: ("return_to", "/checkout") :: Nil,
                    app, cust);
                TestAssert.status(303, applyRes);

                let chkPage = TestSession.get("/checkout", app, cust);
                TestAssert.ok(chkPage);
                TestAssert.bodyContains("Store Credit Available: $10.00", chkPage);
                TestAssert.bodyContains("-$10.00", chkPage);

                let placeRes = TestSession.postFormWithCsrf("/checkout",
                    ("customer_email", "ada@example.com") :: ("shipping_name", "Ada Lovelace") ::
                    ("address", "12 Engine Way") :: ("city", "Portland") :: ("region", "OR") ::
                    ("postal_code", "97209") :: ("country", "United States") ::
                    ("shipping_method", "pickup") :: ("payment_method", "card") ::
                    ("payment_token", "tok_visa_ok") :: Nil,
                    app, cust);
                TestAssert.status(303, placeRes);
                let loc = TestAssert.redirectLocation(placeRes);
                let receipt = TestSession.get(loc, app, cust);
                TestAssert.ok(receipt);
                TestAssert.bodyContains("$12.00", receipt)
            });

            Behavior.action("Customer account ledger shows $0.00 remaining balance after redemption", () -> {
                let acct2 = TestSession.get("/account", app, cust);
                TestAssert.ok(acct2);
                TestAssert.bodyContains("Store Credit Balance: $0.00", acct2);
                TestAssert.bodyContains("redemption", acct2)
            })
        })

    /// Admin creates a dynamic Customer Segment and sees live rule evaluation match matching customers.
    @Test
    pub def testAdminCreatesCustomerSegmentAndEvaluatesLiveMembership(): Unit \ {IO, Assert} =
        E2EHarness.behavior("11 Subscriptions & CRM", "Admin", "11.05 Create dynamic customer segments and evaluate live matching members (builds on 11.04)", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);

            Behavior.action("Admin opens Customer Segments and sees default evaluated segments", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let segs1 = TestSession.get("/admin/segments", app, admin);
                TestAssert.ok(segs1);
                TestAssert.bodyContains("Live Customer Segments", segs1);
                TestAssert.bodyContains("ada@example.com", segs1)
            });

            Behavior.action("Admin creates a tag-based Audio Enthusiasts segment and verifies Ada matches", () -> {
                let createRes = TestSession.postFormWithCsrf("/admin/segments",
                    ("name", "Audio Enthusiasts") :: ("code", "audio_fans") ::
                    ("rule_kind", "tag") :: ("rule_value", "audio") ::
                    ("description", "Customers tagged with audio") :: Nil,
                    app, admin);
                TestAssert.status(303, createRes);

                let segs2 = TestSession.get("/admin/segments", app, admin);
                TestAssert.ok(segs2);
                TestAssert.bodyContains("Audio Enthusiasts", segs2);
                TestAssert.bodyContains("tag:audio", segs2);
                TestAssert.bodyContains("ada@example.com", segs2)
            })
        })
}
