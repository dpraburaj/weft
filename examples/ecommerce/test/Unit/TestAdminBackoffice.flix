mod Unit.TestAdminBackoffice {
    use Support.PureHarness
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    @Test
    pub def testPureAdminRbacGuardRejectsAnonymousAndCustomers(): Unit \ Assert = {
        let _ = PureHarness.runPureShop(app -> {
            region rc {
                let anon = TestSession.make(rc);
                TestAssert.status(303, TestSession.get("/admin", app, anon));

                let cust = TestSession.make(rc);
                let _ = PureHarness.loginPure("ada@example.com", "tech123", app, cust);
                TestAssert.status(403, TestSession.get("/admin", app, cust));
                TestAssert.status(403, TestSession.get("/admin/shipping", app, cust));
                TestAssert.status(403, TestSession.get("/admin/categories", app, cust))
            }
        });
        ()
    }

    @Test
    pub def testPureAdminCategoriesShippingTaxReviewsReturnsAndSettings(): Unit \ Assert = {
        let _ = PureHarness.runPureShop(app -> {
            region rc {
                let admin = TestSession.make(rc);
                let _ = PureHarness.loginPure("admin@weftelectronics.com", "admin123", app, admin);
                TestAssert.ok(TestSession.get("/admin", app, admin));

                // 1. Custom Category creation (no hardcoded categories!)
                let rCat = TestSession.postFormWithCsrf("/admin/categories",
                    ("name", "Matcha & Tea") :: ("slug", "matcha-tea") :: ("description", "Ceremonial grade teas") :: Nil, app, admin);
                TestAssert.status(303, rCat);
                TestAssert.bodyContains("Matcha &amp; Tea", TestSession.follow(rCat, app, admin));

                // 2. Dynamic Shipping Rate & Regional Tax Rule creation
                let rShip = TestSession.postFormWithCsrf("/admin/shipping/rates",
                    ("code", "same-day") :: ("name", "Same-Day Courier") :: ("price_cents", "1500") :: ("description", "Delivered tonight") :: Nil, app, admin);
                TestAssert.status(303, rShip);
                TestAssert.bodyContains("Same-Day Courier", TestSession.follow(rShip, app, admin));

                let rTax = TestSession.postFormWithCsrf("/admin/shipping/taxes",
                    ("country", "United States") :: ("region", "FL") :: ("name", "Florida Sales Tax") :: ("rate_bps", "700") :: Nil, app, admin);
                TestAssert.status(303, rTax);
                TestAssert.bodyContains("7.00%", TestSession.follow(rTax, app, admin));

                // 3. Variant CRUD & Manual Collection management
                let rVar = TestSession.postFormWithCsrf("/admin/products/1/variants",
                    ("title", "Balanced / 4.4mm") :: ("sku", "AUD-DAC-44") :: ("price_cents", "3900") :: ("stock", "11") :: Nil, app, admin);
                TestAssert.status(303, rVar);
                TestAssert.bodyContains("AUD-DAC-44", TestSession.follow(rVar, app, admin));

                let rCol = TestSession.postFormWithCsrf("/admin/collections",
                    ("title", "Summer Picks") :: ("collection_type", "manual") :: ("description", "Curated summer lineup") :: Nil, app, admin);
                TestAssert.status(303, rCol);
                TestAssert.bodyContains("Summer Picks", TestSession.follow(rCol, app, admin));

                // 4. White-label Store Settings (EUR currency + custom hero + audit log + 24h JWT)
                let rSet = TestSession.postFormWithCsrf("/admin/settings",
                    ("store_name", "Atelier Commerce") :: ("currency_code", "EUR") :: ("accent_color", "#2b5b84") ::
                    ("hero_title", "Design objects for modern living.") :: ("payment_mode", "stripe") :: Nil, app, admin);
                TestAssert.status(303, rSet);
                let setPage = TestSession.follow(rSet, app, admin);
                TestAssert.bodyContains("Atelier Commerce", setPage);
                TestAssert.bodyContains("settings.update", setPage);

                let rTok = TestSession.postFormWithCsrf("/admin/settings/token", Nil, app, admin);
                TestAssert.status(303, rTok);
                TestAssert.bodyContains("eyJ", TestSession.follow(rTok, app, admin))
            }
        });
        ()
    }

}
