mod Unit.TestMagentoPricingAndStoreViews {
    use Assert.{assertEq, assertTrue}
    use Shared.PricingEngine
    use Shared.PricingEngine.{CatalogPriceRule, TableRateRule, TierPrice}
    use Shared.Totp
    use Support.PureHarness
    use weft::Weft.Response
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    @Test
    pub def testTotpRfc6238AndBase32Pure(): Unit \ Assert = {
        // RFC 4648 Base32 roundtrip
        let raw = Vector#{ 72i8, 101i8, 108i8, 108i8, 111i8 };
        let b32 = Totp.base32Encode(raw);
        assertEq(expected = "JBSWY3DP", b32);
        match Totp.base32Decode(b32) {
            case Ok(dec) => assertEq(expected = raw, dec)
            case Err(e)  => Assert.fail("Base32 decode failed: ${e}")
        };

        // RFC 6238 Appendix B official SHA-1 test vector:
        // Secret ASCII "12345678901234567890" = Base32 "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"
        // At T = 59s (59000ms), step = 1 -> 8-digit 94287082 -> 6-digit "287082"
        let rfcSecret = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ";
        match Totp.generateCode(rfcSecret, 59000i64) {
            case Ok(code) => assertEq(expected = "287082", code)
            case Err(e)   => Assert.fail("TOTP RFC 6238 failed: ${e}")
        };
        // Verification within ±1 window passes, wrong code fails
        assertTrue(Totp.verifyCode(rfcSecret, "287082", 59000i64));
        assertTrue(Totp.verifyCode(rfcSecret, "287082", 89000i64));
        assertTrue(not Totp.verifyCode(rfcSecret, "000000", 59000i64));
        assertTrue(String.contains({substr = "otpauth://totp/"}, Totp.otpAuthUri("Weft Store", "admin@weft.test", rfcSecret)))
    }

    @Test
    pub def testPricingEngineTierRulesTableRatesAndTaxPure(): Unit \ Assert = {
        // Multi-currency integer basis-point conversion
        assertEq(expected = 1840i64, PricingEngine.convertCurrencyCents(2000i64, 9200i64));
        assertEq(expected = 2000i64, PricingEngine.convertCurrencyCents(2000i64, 10000i64));

        // Catalog Price Rules (percent + fixed ordered by priority)
        let rules: List[CatalogPriceRule] =
            { id = 1i64, name = "Audio 10% Off", category = Some("audio"), customerGroupId = None, discountKind = "percent", discountValue = 10i64, priority = 1, active = true } ::
            { id = 2i64, name = "VIP Extra $2 Off", category = None, customerGroupId = Some(3i64), discountKind = "fixed", discountValue = 200i64, priority = 2, active = true } ::
            Nil;
        assertEq(expected = 1980i64, PricingEngine.applyCatalogPriceRules(2200i64, "audio", Some(1i64), rules));
        assertEq(expected = 1780i64, PricingEngine.applyCatalogPriceRules(2200i64, "audio", Some(3i64), rules));

        // Volume Tier Pricing
        let tiers: List[TierPrice] =
            { id = 1i64, productId = 1i64, customerGroupId = None, minQty = 3, unitPriceCents = 1950i64 } ::
            { id = 2i64, productId = 1i64, customerGroupId = None, minQty = 6, unitPriceCents = 1750i64 } ::
            { id = 3i64, productId = 1i64, customerGroupId = Some(2i64), minQty = 5, unitPriceCents = 1500i64 } ::
            Nil;
        assertEq(expected = 2200i64, PricingEngine.resolveTierUnitPrice(2200i64, 2, Some(1i64), tiers));
        assertEq(expected = 1950i64, PricingEngine.resolveTierUnitPrice(2200i64, 3, Some(1i64), tiers));
        assertEq(expected = 1750i64, PricingEngine.resolveTierUnitPrice(2200i64, 6, Some(1i64), tiers));
        assertEq(expected = 1500i64, PricingEngine.resolveTierUnitPrice(2200i64, 5, Some(2i64), tiers));

        // Table-Rate Shipping Matrix
        let trs: List[TableRateRule] =
            { id = 1i64, country = "United States", stateRegion = "AK", conditionType = "weight", minCondition = 0i64, maxCondition = None, priceCents = 2400i64, active = true } ::
            { id = 2i64, country = "United States", stateRegion = "*", conditionType = "weight", minCondition = 0i64, maxCondition = Some(1000i64), priceCents = 650i64, active = true } ::
            { id = 3i64, country = "*", stateRegion = "*", conditionType = "weight", minCondition = 0i64, maxCondition = None, priceCents = 1900i64, active = true } ::
            Nil;
        assertEq(expected = Some(2400i64), PricingEngine.resolveTableRateShipping(5000i64, 500i64, "United States", "AK", trs));
        assertEq(expected = Some(650i64),  PricingEngine.resolveTableRateShipping(5000i64, 500i64, "United States", "OR", trs));
        assertEq(expected = Some(1900i64), PricingEngine.resolveTableRateShipping(5000i64, 500i64, "Japan", "", trs));

        // Product Tax Classes & Wholesale Tax Exemption
        assertEq(expected = 800i64, PricingEngine.adjustTaxBpsForClassAndGroup(800i64, "taxable", false));
        assertEq(expected = 400i64, PricingEngine.adjustTaxBpsForClassAndGroup(800i64, "reduced", false));
        assertEq(expected = 0i64,   PricingEngine.adjustTaxBpsForClassAndGroup(800i64, "exempt", false));
        assertEq(expected = 0i64,   PricingEngine.adjustTaxBpsForClassAndGroup(800i64, "taxable", true))
    }

    @Test
    pub def testStoreViewCurrencySwitcherRewritesSynonymsAndTierCartPure(): Unit \ Assert = {
        let _ = PureHarness.runPureShop(app -> region rc {
            let client = TestSession.make(rc);

            // 1. Homepage renders CMS static block & Store View bar
            let homeRes = TestSession.get("/", app, client);
            TestAssert.ok(homeRes);
            TestAssert.bodyContains("Volume Tier Pricing", homeRes);
            TestAssert.bodyContains("STORE VIEW", homeRes);

            // 2. Switch Store View to EU (EUR) -> currency updates on storefront
            let swRes = TestSession.postFormWithCsrf("/store/switch",
                ("store_view", "eu") :: ("return_to", "/") :: Nil, app, client);
            TestAssert.status(303, swRes);
            let euHome = TestSession.get("/", app, client);
            TestAssert.ok(euHome);
            TestAssert.bodyContains("EUR", euHome);
            TestAssert.bodyContains("€", euHome);

            // 3. URL Rewrite 301 redirect (/audio-cable -> /products/braided-ofc-audio-cable)
            let rwRes = TestSession.get("/audio-cable", app, client);
            TestAssert.status(301, rwRes);
            assertEq(expected = Some("/products/braided-ofc-audio-cable"), Response.header("Location", rwRes));

            // 4. Search Synonym ("gan" -> "charger")
            let synRes = TestSession.get("/?q=gan", app, client);
            TestAssert.ok(synRes);
            TestAssert.bodyContains("OLED USB-C Power Meter", synRes);

            // 5. Newsletter Subscribe
            let subRes = TestSession.postFormWithCsrf("/newsletter/subscribe",
                ("email", "audio.fan@example.com") :: ("name", "Audio Fan") :: ("return_to", "/") :: Nil, app, client);
            TestAssert.status(303, subRes);

            // 6. Volume Tier Pricing auto-applied in Cart (3x Nova Studio #2 @ $21.00 = $63.00 instead of $72.00)
            let addRes = TestSession.postFormWithCsrf("/cart/items",
                ("product_id", "2") :: ("quantity", "3") :: Nil, app, client);
            TestAssert.status(303, addRes);
            let cartRes = TestSession.get("/cart", app, client);
            TestAssert.ok(cartRes);
            TestAssert.bodyContains("$63.00", cartRes)
        });
        ()
    }
}
