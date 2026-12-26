mod Tests.Pricing.SellingPlansAndSubscriptions {
    use Support.E2EHarness
    use weft::Weft.Behavior
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    /// Admin creates a Subscribe & Save selling plan, shopper checks out with discount, and manages the subscription lifecycle.
    @Test
    pub def testShopperSubscribesWithSellingPlanDiscountAndManagesContract(): Unit \ {IO, Assert} =
        E2EHarness.behavior("11 Subscriptions & CRM", "Customer", "11.02 Subscribe via a selling plan discount and pause, resume, skip, or cancel contract (builds on 06.01, 09.01)", (_ctx, app) -> region rc {
            let admin = TestSession.make(rc);
            let cust = TestSession.make(rc);

            Behavior.action("Admin creates a 20% off Monthly Studio Pack selling plan", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let _ = TestSession.get("/admin/selling-plans", app, admin);
                let createRes = TestSession.postFormWithCsrf("/admin/selling-plans",
                    ("name", "Monthly Studio Pack") :: ("interval_unit", "month") ::
                    ("interval_count", "1") :: ("discount_pct", "20") :: Nil,
                    app, admin);
                TestAssert.status(303, createRes);
                let plansPage = TestSession.get("/admin/selling-plans", app, admin);
                TestAssert.ok(plansPage);
                TestAssert.bodyContains("Monthly Studio Pack", plansPage);
                TestAssert.bodyContains("20% off", plansPage)
            });

            Behavior.action("Shopper selects Monthly Studio Pack on PDP, checks out with 20% discount, and sees active contract", () -> {
                let _ = E2EHarness.login("ada@example.com", "tech123", app, cust);
                let pdp = TestSession.get("/products/pulse-usbc-dac-amp", app, cust);
                TestAssert.ok(pdp);
                TestAssert.bodyContainsText("Subscribe & Save", pdp);
                TestAssert.bodyContains("Monthly Studio Pack", pdp);

                let selRes = TestSession.postFormWithCsrf("/cart/selling-plan",
                    ("selling_plan_id", "3") :: ("return_to", "/products/pulse-usbc-dac-amp") :: Nil,
                    app, cust);
                TestAssert.status(303, selRes);

                let _ = TestSession.postFormWithCsrf("/cart/items", ("product_id", "1") :: ("quantity", "1") :: Nil, app, cust);
                let chkPage = TestSession.get("/checkout", app, cust);
                TestAssert.ok(chkPage);
                TestAssert.bodyContains("Monthly Studio Pack", chkPage);
                TestAssert.bodyContains("$17.60", chkPage);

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
                TestAssert.bodyContains("$17.60", receipt);

                let sub1 = TestSession.get("/account/subscriptions", app, cust);
                TestAssert.ok(sub1);
                TestAssert.bodyContains("Monthly Studio Pack", sub1);
                TestAssert.bodyContains("active", sub1)
            });

            Behavior.action("Customer pauses the subscription in the Account portal", () -> {
                let pauseRes = TestSession.postFormWithCsrf("/account/subscriptions/1/pause", Nil, app, cust);
                TestAssert.status(303, pauseRes);
                let sub2 = TestSession.get("/account/subscriptions", app, cust);
                TestAssert.ok(sub2);
                TestAssert.bodyContains("paused", sub2)
            });

            Behavior.action("Customer resumes the subscription and skips the next billing cycle", () -> {
                let resumeRes = TestSession.postFormWithCsrf("/account/subscriptions/1/resume", Nil, app, cust);
                TestAssert.status(303, resumeRes);
                let skipRes = TestSession.postFormWithCsrf("/account/subscriptions/1/skip", Nil, app, cust);
                TestAssert.status(303, skipRes);
                let sub3 = TestSession.get("/account/subscriptions", app, cust);
                TestAssert.ok(sub3);
                TestAssert.bodyContains("Skipped cycles: 1", sub3)
            });

            Behavior.action("Customer cancels the subscription in the Account portal", () -> {
                let cancelRes = TestSession.postFormWithCsrf("/account/subscriptions/1/cancel", Nil, app, cust);
                TestAssert.status(303, cancelRes);
                let sub4 = TestSession.get("/account/subscriptions", app, cust);
                TestAssert.ok(sub4);
                TestAssert.bodyContains("cancelled", sub4)
            })
        })

    /// Admin triggers live subscription billing renewal, generating a paid renewal order and rejecting paused contracts.
    @Test
    pub def testAdminRunsSubscriptionBillingRenewalAndGeneratesRenewalOrder(): Unit \ {IO, Assert} =
        E2EHarness.behavior("11 Subscriptions & CRM", "Admin", "11.03 Execute subscription billing renewal into a paid order and block paused contracts with 409 (extends 11.02)", (_ctx, app) -> region rc {
            let cust = TestSession.make(rc);
            let admin = TestSession.make(rc);

            Behavior.action("Customer subscribes to the default Monthly Auto-Refill (15% off) plan", () -> {
                let _ = E2EHarness.login("ada@example.com", "tech123", app, cust);
                let _ = TestSession.get("/products/pulse-usbc-dac-amp", app, cust);
                TestAssert.status(303, TestSession.postFormWithCsrf("/cart/selling-plan",
                    ("selling_plan_id", "1") :: ("return_to", "/cart") :: Nil,
                    app, cust));
                let _ = TestSession.postFormWithCsrf("/cart/items", ("product_id", "1") :: ("quantity", "1") :: Nil, app, cust);
                let _ = TestSession.get("/checkout", app, cust);
                TestAssert.status(303, TestSession.postFormWithCsrf("/checkout",
                    ("customer_email", "ada@example.com") :: ("shipping_name", "Ada Lovelace") ::
                    ("address", "12 Engine Way") :: ("city", "Portland") :: ("region", "OR") ::
                    ("postal_code", "97209") :: ("country", "United States") ::
                    ("shipping_method", "pickup") :: ("payment_method", "card") ::
                    ("payment_token", "tok_visa_ok") :: Nil,
                    app, cust))
            });

            Behavior.action("Admin executes subscription renewal and sees generated WE-REN renewal order", () -> {
                let _ = E2EHarness.login("admin@weftelectronics.com", "admin123", app, admin);
                let _ = TestSession.get("/admin/subscriptions", app, admin);
                let renRes = TestSession.postFormWithCsrf("/admin/subscriptions/1/renew", Nil, app, admin);
                TestAssert.status(303, renRes);
                let subPage = TestSession.get("/admin/subscriptions", app, admin);
                TestAssert.ok(subPage);
                TestAssert.bodyContains("Generated renewal order WE-REN-", subPage);
                let ordersPage = TestSession.get("/admin/orders", app, admin);
                TestAssert.ok(ordersPage);
                TestAssert.bodyContains("WE-REN-", ordersPage)
            });

            Behavior.action("Admin pauses the subscription contract", () -> {
                TestAssert.status(303, TestSession.postFormWithCsrf("/admin/subscriptions/1/status",
                    ("status", "paused") :: Nil,
                    app, admin))
            });

            Behavior.action("Admin confirms renewal of the paused subscription is rejected with 409 Conflict", () -> {
                let blockedRen = TestSession.postFormWithCsrf("/admin/subscriptions/1/renew", Nil, app, admin);
                TestAssert.status(409, blockedRen)
            })
        })
}
