mod Unit.TestCartAndPricing {
    use Assert.assertEq
    use Shared.Domain
    use Shared.Domain.{CartLine, GiftCard, PromoCode, ShippingRate, TaxRule}
    use Support.PureHarness
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    @Test
    pub def testPurePricingDiscountsDynamicShippingTaxAndGiftCard(): Unit \ Assert = {
        let lines: List[CartLine] =
            {
                lineId = 1i64, variantId = 1i64, variantTitle = "250g / Whole Bean", productId = 1i64,
                sku = "COF-ETH-01", slug = "ethiopia-yirgacheffe", name = "Ethiopia Yirgacheffe",
                unitCents = 3000i64, quantity = 2, stock = 24,
                modifiersSummary = "", modifierDeltaCents = 0i64, lineTotalCents = 6000i64
            } :: Nil;
        let save15: PromoCode = {
            code = "SAVE15", kind = "fixed_amount", valueCents = 1500i64, percentOff = 0,
            freeShip = false, minSubtotalCents = 6000i64, usageLimit = Some(10), usageCount = 0,
            expiresAt = None, automatic = false, active = true, description = "$15 off $60+"
        };
        let gc: GiftCard = {
            id = 1i64, code = "GIFT-WR-5000", initialCents = 5000i64, balanceCents = 2000i64,
            recipientEmail = "ada@example.com", note = "", active = true, createdAt = "2026-01-01"
        };
        let customRates: List[ShippingRate] =
            { id = 1i64, code = "overnight", name = "Overnight", description = "Next day", priceCents = 2500i64, freeOverCents = None, active = true, position = 1 } :: Nil;
        let customTaxes: List[TaxRule] =
            { id = 1i64, country = "United States", stateRegion = "FL", name = "Florida Tax", rateBps = 700i64, active = true } :: Nil;

        // Subtotal $60.00 - $15.00 = $45.00; Overnight $25.00; FL Tax 7% of $45.00 = $3.15; GC -$20.00 => $53.15
        let sum = Domain.summarizeCheckoutWithRates(
            lines, Some(save15), Nil, "overnight", "United States", "FL",
            Some(gc), 7500i64, customRates, customTaxes, "Leave at porch"
        );
        assertEq(expected = 6000i64, sum#subtotalCents);
        assertEq(expected = 1500i64, sum#discountCents);
        assertEq(expected = 2500i64, sum#shippingCents);
        assertEq(expected = 315i64,  sum#taxCents);
        assertEq(expected = 2000i64, sum#giftCardCents);
        assertEq(expected = 5315i64, sum#totalCents)
    }

    @Test
    pub def testPureHtmxCartPromoGiftCardShippingNoteAndCsrf(): Unit \ Assert = {
        let _ = PureHarness.runPureShop(app -> {
            region rc {
                let s = TestSession.make(rc);
                let _ = TestSession.get("/", app, s);

                // Forged POST without CSRF -> 403
                let rForged = TestSession.postForm("/cart/items", ("variant_id", "1") :: ("quantity", "1") :: Nil, app, s);
                TestAssert.status(403, rForged);

                // Add variant 2 ($72.00)
                let rAdd = TestSession.hxPostFormWithCsrf("/cart/items", ("variant_id", "2") :: ("quantity", "1") :: Nil, app, s);
                TestAssert.ok(rAdd);
                TestAssert.header("HX-Trigger", "cart:updated", rAdd);

                // Apply SAVE15 ($72 - $15 = $57, shipping $8 => $65)
                let rPromo = TestSession.hxPostFormWithCsrf("/cart/promo", ("code", "SAVE15") :: Nil, app, s);
                TestAssert.ok(rPromo);
                TestAssert.bodyContains("-$15.00", rPromo);
                TestAssert.bodyContains("$65.00", rPromo);

                // Switch to pickup ($0 shipping => $57)
                let rShip = TestSession.hxPostFormWithCsrf("/cart/shipping", ("shipping_method", "pickup") :: Nil, app, s);
                TestAssert.ok(rShip);
                TestAssert.bodyContains("$57.00", rShip);

                // Apply $50 gift card => $7.00 net
                let rGc = TestSession.hxPostFormWithCsrf("/cart/gift-card", ("gift_card_code", "GIFT-WR-5000") :: Nil, app, s);
                TestAssert.ok(rGc);
                TestAssert.bodyContains("-$50.00", rGc);
                TestAssert.bodyContains("$7.00", rGc);

                // Save note & delete item
                let rNote = TestSession.hxPostFormWithCsrf("/cart/note", ("note", "Gift wrap please") :: Nil, app, s);
                TestAssert.ok(rNote);
                TestAssert.bodyContains("Gift wrap please", rNote);

                let rDel = TestSession.hxDeleteWithCsrf("/cart/items/2", app, s);
                TestAssert.ok(rDel);
                TestAssert.bodyContains("Your cart is empty", rDel)
            }
        });
        ()
    }

}
