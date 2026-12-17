mod Integration.TestMagentoSalesDocsDownloadsAndRewrites {
    use Assert.{assertEq, assertTrue}
    use Support.DbHarness
    use weft::Weft.Method
    use weft::Weft.Request
    use weft::Weft.Response
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    @Test
    pub def testSqliteDownloadableProductSalesDocsReorderAndRewrites(): Unit \ {IO, Assert} =
        DbHarness.withTestEnv((db, app) -> region rc {
            let ada = TestSession.make(rc);
            let admin = TestSession.make(rc);
            let _ = DbHarness.loginAs("ada@example.com", "coffee123", app, ada);
            let _ = DbHarness.loginAs("admin@weftroasters.com", "admin123", app, admin);

            // 1. Customer purchases seeded Downloadable Digital Product (#11: master-dial-in-handbook)
            let dlPdp = TestSession.get("/products/master-dial-in-handbook", app, ada);
            TestAssert.ok(dlPdp);
            TestAssert.bodyContains("Instant Digital Download", dlPdp);
            TestAssert.bodyContains("Included Digital Downloads", dlPdp);

            let addRes = TestSession.postFormWithCsrf("/cart/items",
                ("product_id", "11") :: ("quantity", "1") :: Nil, app, ada);
            TestAssert.status(303, addRes);
            let _ = TestSession.get("/checkout", app, ada);
            let chkRes = TestSession.postFormWithCsrf("/checkout",
                ("customer_email", "ada@example.com") ::
                ("shipping_name", "Ada Lovelace") ::
                ("address", "12 Engine Way") ::
                ("city", "Portland") ::
                ("region", "OR") ::
                ("postal_code", "97209") ::
                ("country", "United States") ::
                ("shipping_method", "pickup") ::
                ("payment_method", "card") ::
                ("payment_token", "tok_visa_ok") ::
                Nil, app, ada);
            TestAssert.status(303, chkRes);
            let oid = DbHarness.latestOrderId(db);

            // 2. Customer accesses /account/downloads and consumes digital file up to max_downloads (5)
            let dlPage = TestSession.get("/account/downloads", app, ada);
            TestAssert.ok(dlPage);
            TestAssert.bodyContains("Master Dial-In Handbook", dlPage);
            let dlUrlOpt = extractHref("/downloads/", Response.body(dlPage));
            match dlUrlOpt {
                case None => Assert.fail("Expected /downloads/<token> link on /account/downloads")
                case Some(dlUrl) =>
                    let r1 = TestSession.get(dlUrl, app, ada);
                    TestAssert.ok(r1);
                    TestAssert.bodyContains("Weft Master Dial-In Brewing Handbook", r1);
                    // Exhaust remaining 4 downloads (max_downloads = 5)
                    let _ = TestSession.get(dlUrl, app, ada);
                    let _ = TestSession.get(dlUrl, app, ada);
                    let _ = TestSession.get(dlUrl, app, ada);
                    let r5 = TestSession.get(dlUrl, app, ada);
                    TestAssert.ok(r5);
                    // 6th download is rejected with 403 Forbidden
                    let r6 = TestSession.get(dlUrl, app, ada);
                    TestAssert.status(403, r6)
            };

            // 3. One-Click Customer Reorder puts order items back into /cart
            let reRes = TestSession.postFormWithCsrf("/orders/${oid}/reorder", Nil, app, ada);
            TestAssert.status(303, reRes);
            let cartAfterReorder = TestSession.get("/cart", app, ada);
            TestAssert.ok(cartAfterReorder);
            TestAssert.bodyContains("Master Dial-In Brewing Handbook", cartAfterReorder);

            // 4. Formal Sales Invoice (INV-*) was auto-created & Admin issues Credit Memo (CM-*)
            let invPage = TestSession.get("/admin/invoices", app, admin);
            TestAssert.ok(invPage);
            TestAssert.bodyContains("INV-10001", invPage);

            let cmPost = TestSession.postFormWithCsrf("/admin/credit-memos",
                ("order_id", "${oid}") :: ("subtotal_cents", "1400") ::
                ("adjustment_positive", "0") :: ("adjustment_negative", "100") ::
                ("reason", "Digital duplicate order") :: Nil, app, admin);
            TestAssert.status(303, cmPost);
            let cmPage = TestSession.get("/admin/credit-memos", app, admin);
            TestAssert.ok(cmPage);
            TestAssert.bodyContains("CM-10001", cmPage);
            TestAssert.bodyContains("$13.00", cmPage);

            // 5. Admin creates a 302 URL rewrite and storefront serves live redirect
            let _ = TestSession.get("/admin/url-rewrites", app, admin);
            let rwSave = TestSession.postFormWithCsrf("/admin/url-rewrites",
                ("request_path", "/handbook") :: ("target_path", "/products/master-dial-in-handbook") ::
                ("redirect_code", "302") :: ("description", "Promo link") :: Nil, app, admin);
            TestAssert.status(303, rwSave);
            let rwHit = TestSession.get("/handbook", app, ada);
            TestAssert.status(302, rwHit);
            assertEq(expected = Some("/products/master-dial-in-handbook"), Response.header("Location", rwHit));

            // 6. Storefront GraphQL against live SQLite returns seeded digital product
            let gqlReq = Request.make(Method.Post, "/graphql")
                |> Request.withHeader("Content-Type", "application/json")
                |> Request.withBody("{\"query\":\"{ product(slug: \\\"master-dial-in-handbook\\\") { sku productType taxClass downloadableLinks } }\"}");
            let gqlRes = TestSession.send(gqlReq, app, ada);
            TestAssert.ok(gqlRes);
            TestAssert.bodyContains("DIG-BREW-01", gqlRes);
            TestAssert.bodyContains("downloadable", gqlRes);
            assertTrue(true)
        })

    def extractHref(prefix: String, html: String): Option[String] = {
        let marker = "href=\"${prefix}";
        match String.indexOf({substr = marker}, html) {
            case None => None
            case Some(idx) =>
                let start = idx + 6;
                let rest = String.drop(start, html);
                match String.indexOf({substr = "\""}, rest) {
                    case None    => None
                    case Some(e) => Some(String.slice({start = 0}, {end = e}, rest))
                }
        }
    }
}
