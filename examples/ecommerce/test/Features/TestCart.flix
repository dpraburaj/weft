mod Features.TestCart {
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    @Test
    pub def testCsrfRejectionOnForgedCartMutation(): Unit \ {IO, Assert} =
        TestHarness.withTestEnv((_, app) -> region rc {
            let browser = TestSession.make(rc);
            let _ = TestSession.get("/", app, browser);

            // Raw postForm / hxPostForm omit CSRF token and must be rejected with 403 Forbidden
            let forgedForm = TestSession.postForm("/cart/items", ("product_id", "1") :: ("quantity", "1") :: Nil, app, browser);
            TestAssert.forbidden(forgedForm);

            let forgedHx = TestSession.hxPostForm("/cart/items", ("product_id", "1") :: ("quantity", "1") :: Nil, app, browser);
            TestAssert.forbidden(forgedHx)
        })

    @Test
    pub def testHtmxAddUpdateDeleteAndPromoCodes(): Unit \ {IO, Assert} =
        TestHarness.withTestEnv((_, app) -> region rc {
            let browser = TestSession.make(rc);
            let _ = TestSession.get("/", app, browser);

            // 1. HTMX Add to Cart returns live `#cart-badge` partial with count 2
            let addRes = TestSession.hxPostWithCsrf(
                "/cart/items",
                ("product_id", "1") :: ("quantity", "2") :: Nil,
                app,
                browser
            );
            TestAssert.ok(addRes);
            TestAssert.bodyContains("id=\"cart-badge\"", addRes);
            TestAssert.bodyContains(">2<", addRes);

            // 2. Cart page shows subtotal $44.00 + $8.00 shipping = $52.00
            let cartRes = TestSession.get("/cart", app, browser);
            TestAssert.ok(cartRes);
            TestAssert.bodyContains("$44.00", cartRes);
            TestAssert.bodyContains("$8.00", cartRes);
            TestAssert.bodyContains("$52.00", cartRes);

            // 3. HTMX increment quantity to 3 ($66.00) with OOB badge swap
            let qtyRes = TestSession.hxPostWithCsrf("/cart/items/1/qty", ("quantity", "3") :: Nil, app, browser);
            TestAssert.ok(qtyRes);
            TestAssert.bodyContains("hx-swap-oob=\"true\"", qtyRes);
            TestAssert.bodyContains("$66.00", qtyRes);

            // 4. Exceeding stock shows graceful inline error without failing
            let overStockRes = TestSession.hxPostWithCsrf("/cart/items/1/qty", ("quantity", "999") :: Nil, app, browser);
            TestAssert.ok(overStockRes);
            TestAssert.bodyContains("available", overStockRes);

            // 5. Apply WELCOME10 (10% off $66.00 = -$6.60, + $8.00 shipping = $67.40)
            let promoRes = TestSession.hxPostWithCsrf("/cart/promo", ("code", "WELCOME10") :: Nil, app, browser);
            TestAssert.ok(promoRes);
            TestAssert.bodyContains("-$6.60", promoRes);
            TestAssert.bodyContains("$67.40", promoRes);

            // 6. Apply FREESHIP removes shipping ($66.00 total)
            let shipRes = TestSession.hxPostWithCsrf("/cart/promo", ("code", "FREESHIP") :: Nil, app, browser);
            TestAssert.ok(shipRes);
            TestAssert.bodyContains("FREE", shipRes);

            // 7. Unknown promo shows friendly error
            let badPromoRes = TestSession.hxPostWithCsrf("/cart/promo", ("code", "NOPE99") :: Nil, app, browser);
            TestAssert.ok(badPromoRes);
            TestAssert.bodyContains("Unknown promo code", badPromoRes);

            // 8. HTMX DELETE removes item and resets OOB cart badge to 0
            let delRes = TestSession.hxDeleteWithCsrf("/cart/items/1", app, browser);
            TestAssert.ok(delRes);
            TestAssert.bodyContains("Your cart is empty", delRes);
            TestAssert.bodyContains("hx-swap-oob=\"true\"", delRes);
            TestAssert.bodyContains(">0<", delRes)
        })

}
