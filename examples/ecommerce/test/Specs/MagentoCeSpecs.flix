pub mod Specs.MagentoCeSpecs {
    use Specs.SpecSupport
    use Support.DbHarness
    use weft::Weft.Method
    use weft::Weft.Request
    use weft::Weft.Response
    use weft::Weft.Spec
    use weft::Weft.Spec.JourneyReport
    use weft::Weft.TestSession

    pub def runners(): List[Unit -> Result[String, JourneyReport] \ IO] =
        magentoCeEnterpriseJourneySpec ::
        Nil

    def magentoCeEnterpriseJourneySpec(): Result[String, JourneyReport] \ IO =
        SpecSupport.runShopJourney(
            "Magento CE 2.4.x Enterprise Features (GraphQL, Compare, Multi-Store, Downloads, Invoices, ACL & Indexers)",
            "Verifies Storefront GraphQL API, Product Comparison, Store View Currency Switcher, Newsletter, Digital Downloads Portal, and Magento Admin backoffice modules",
            "End-to-End Magento CE 2.4.x Enterprise Feature Verification",
            (_db, app) -> {
                Spec.tag("magento");
                Spec.tag("api");
                region rc {
                    let shopper = TestSession.make(rc);
                    let admin = TestSession.make(rc);

                    Spec.whenStep("Shopper executes Storefront GraphQL queries (200 & 400), compares products, switches store view & subscribes to newsletter", shopper, () -> {
                        let gqlOk = Request.make(Method.Post, "/graphql")
                            |> Request.withHeader("Content-Type", "application/json")
                            |> Request.withBody("{\"query\":\"{ storeConfig { storeName currencyCode } storeViews { code } products(category: \\\"coffee\\\") { sku name } }\"}");
                        let resOk = TestSession.send(gqlOk, app, shopper);
                        Spec.expectStatus("POST /graphql valid query", 200, resOk);
                        Spec.expectContains("GraphQL returns storeConfig", "Weft Roasters", Response.body(resOk));

                        let gqlBad = Request.make(Method.Post, "/graphql")
                            |> Request.withHeader("Content-Type", "application/json")
                            |> Request.withBody("{\"query\":\"broken\"}");
                        Spec.expectStatus("POST /graphql malformed query rejected", 400, TestSession.send(gqlBad, app, shopper));

                        let _ = TestSession.get("/", app, shopper);
                        Spec.expectStatus("POST /store/switch to EUR", 303, TestSession.postFormWithCsrf("/store/switch", ("store_view", "eu") :: ("return_to", "/") :: Nil, app, shopper));
                        Spec.expectStatus("GET /compare", 200, TestSession.get("/compare", app, shopper));
                        Spec.expectStatus("POST /newsletter/subscribe", 303, TestSession.postFormWithCsrf("/newsletter/subscribe", ("email", "spec-sub@example.com") :: ("return_to", "/") :: Nil, app, shopper))
                    });

                    Spec.whenStep("Authenticated customer visits My Digital Downloads portal", shopper, () -> {
                        let _ = DbHarness.loginAs("ada@example.com", "coffee123", app, shopper);
                        Spec.expectStatus("GET /account/downloads", 200, TestSession.get("/account/downloads", app, shopper))
                    });

                    Spec.whenStep("Merchant admin manages Pricing, Invoices, Credit Memos, ACL/2FA & System Indexers", admin, () -> {
                        let _ = DbHarness.loginAs("admin@weftroasters.com", "admin123", app, admin);
                        Spec.expectStatus("GET /admin/pricing", 200, TestSession.get("/admin/pricing", app, admin));
                        Spec.expectStatus("GET /admin/invoices", 200, TestSession.get("/admin/invoices", app, admin));
                        Spec.expectStatus("GET /admin/credit-memos", 200, TestSession.get("/admin/credit-memos", app, admin));
                        Spec.expectStatus("GET /admin/security", 200, TestSession.get("/admin/security", app, admin));
                        Spec.expectStatus("GET /admin/system", 200, TestSession.get("/admin/system", app, admin))
                    })
                }
            }
        )
}
