pub mod Specs.PricingAndCartSpecs {
    use Features.Cart.CartStore
    use Shared.Domain
    use Shared.Domain.{CartLine, GiftCard, PromoCode}
    use Shared.Money
    use Shared.Schema
    use Specs.SpecSupport
    use Support.DbHarness
    use Support.Fixtures
    use Time.Clock
    use weft::Weft.Codec
    use weft::Weft.Db.Sqlite
    use weft::Weft.DbError
    use weft::Weft.Health
    use weft::Weft.JobQueue
    use weft::Weft.Random
    use weft::Weft.Response
    use weft::Weft.Spec
    use weft::Weft.Spec.JourneyReport
    use weft::Weft.TestAssert
    use weft::Weft.TestSession

    pub def runners(): List[Unit -> Result[String, JourneyReport] \ IO] =
        pricingPolicyTable ::
        promoReplacementAndStockCapSpec ::
        cartPricingStateMachineJourney ::
        guestCartMergePolicyTable ::
        accountAuthAndMergeSpec ::
        Nil

    // --- 1. Pricing, Discounts, Shipping & Gift Cards Decision Table ---

    def makeSyntheticLine(subtotalCents: Int64): List[CartLine] =
        if (subtotalCents <= 0i64) Nil
        else {
            lineId = 1i64, variantId = 1i64, variantTitle = "250g / Whole Bean", productId = 1i64,
            sku = "COF-ETH-01", slug = "ethiopia-yirgacheffe", name = "Ethiopia Yirgacheffe Washed",
            unitCents = subtotalCents, quantity = 1, stock = 50,
            modifiersSummary = "", modifierDeltaCents = 0i64, lineTotalCents = subtotalCents
        } :: Nil

    def lookupSyntheticPromo(code: String): Option[PromoCode] =
        match code {
            case "WELCOME10" => Some({
                code = "WELCOME10", kind = "percentage", valueCents = 0i64, percentOff = 10,
                freeShip = false, minSubtotalCents = 0i64, usageLimit = None, usageCount = 0,
                expiresAt = None, automatic = false, active = true, description = "10% off"
            })
            case "SAVE15" => Some({
                code = "SAVE15", kind = "fixed_amount", valueCents = 1500i64, percentOff = 0,
                freeShip = false, minSubtotalCents = 6000i64, usageLimit = None, usageCount = 0,
                expiresAt = None, automatic = false, active = true, description = "$15 off $60+"
            })
            case "FREESHIP" => Some({
                code = "FREESHIP", kind = "free_shipping", valueCents = 0i64, percentOff = 0,
                freeShip = true, minSubtotalCents = 0i64, usageLimit = None, usageCount = 0,
                expiresAt = None, automatic = false, active = true, description = "Free shipping"
            })
            case _ => None
        }

    def lookupSyntheticGiftCard(label: String): Option[GiftCard] =
        if (label == "$50 GC")
            Some({
                id = 1i64, code = "GIFT-WR-5000", initialCents = 5000i64, balanceCents = 5000i64,
                recipientEmail = "ada@example.com", note = "", active = true, createdAt = "2026-01-01"
            })
        else None

    def parseDollarsToCents(s: String): Int64 = match s {
        case "$0.00 (empty)" => 0i64
        case "$44.00"        => 4400i64
        case "$60.00"        => 6000i64
        case "$75.00"        => 7500i64
        case "$80.00"        => 8000i64
        case "$88.00"        => 8800i64
        case _               => 0i64
    }

    def evalPricingRow(subtotalCents: Int64, promoLabel: String, shipAndGc: String): String = {
        let (shipMethod, gcLabel) = match shipAndGc {
            case "Pickup"          => ("pickup", "None")
            case "Express"         => ("express", "None")
            case "Standard+$50 GC" => ("standard", "$50 GC")
            case _                 => ("standard", "None")
        };
        let summary = Domain.summarizeCheckout(
            makeSyntheticLine(subtotalCents), lookupSyntheticPromo(promoLabel), Nil,
            shipMethod, "United States", "OR", lookupSyntheticGiftCard(gcLabel), 7500i64, ""
        );
        let discStr = if (summary#discountCents == 0i64) "$0.00" else "-${Money.formatCents(summary#discountCents)}";
        "${discStr} | ${Money.formatCents(summary#shippingCents)} | ${Money.formatCents(summary#totalCents)}"
    }

    def pricingPolicyTable(): Result[String, JourneyReport] \ IO =
        Ok(Spec.tableUnder(
            "Pricing, Discounts & Gift Cards",
            "WELCOME10 deducts 10%, SAVE15 deducts $15 on $60+ orders, $8 standard shipping is waived on FREESHIP / Pickup / >= $75 post-discount, and Gift Cards deduct remaining total",
            "Promotional Discounts, Shipping Tiers & Gift Card Redemption Policy",
            "Cart Subtotal" :: "Promo Code" :: "Shipping / GC" :: Nil,
            "Discount | Shipping | Net Total",
            Spec.row3("$0.00 (empty)", "None",      "Standard",        "$0.00 | $0.00 | $0.00") ::
            Spec.row3("$44.00",        "None",      "Standard",        "$0.00 | $8.00 | $52.00") ::
            Spec.row3("$44.00",        "WELCOME10", "Standard",        "-$4.40 | $8.00 | $47.60") ::
            Spec.row3("$44.00",        "FREESHIP",  "Standard",        "$0.00 | $0.00 | $44.00") ::
            Spec.row3("$44.00",        "SAVE15",    "Standard",        "$0.00 | $8.00 | $52.00") ::
            Spec.row3("$60.00",        "SAVE15",    "Standard",        "-$15.00 | $8.00 | $53.00") ::
            Spec.row3("$60.00",        "SAVE15",    "Pickup",          "-$15.00 | $0.00 | $45.00") ::
            Spec.row3("$75.00",        "None",      "Standard",        "$0.00 | $0.00 | $75.00") ::
            Spec.row3("$80.00",        "WELCOME10", "Standard",        "-$8.00 | $8.00 | $80.00") ::
            Spec.row3("$88.00",        "WELCOME10", "Standard",        "-$8.80 | $0.00 | $79.20") ::
            Spec.row3("$44.00",        "None",      "Standard+$50 GC", "$0.00 | $8.00 | $2.00") ::
            Nil,
            match (disp, code, sg) -> evalPricingRow(parseDollarsToCents(disp), code, sg)
        ))

    // --- 2. Non-Stacking Promo Replacement & Stock-Cap ---

    def promoReplacementAndStockCapSpec(): Result[String, JourneyReport] \ IO =
        SpecSupport.runShopJourney(
            "Pricing, Discounts & Gift Cards",
            "Promotional codes replace rather than stack, gift cards apply cleanly, and cart additions exceeding variant stock fail with 409 Conflict",
            "Non-Stacking Promo Replacement, Gift Card & Stock-Cap Enforcement",
            (db, app) -> {
                Spec.tag("pricing");
                Spec.tag("cart");
                let stockCap = DbHarness.variantStock(db, 1i64);
                region rc {
                    let guest = TestSession.make(rc);
                    Spec.whenStep("Adding bags beyond variant inventory is rejected with 409 Conflict", guest, () -> {
                        let _ = TestSession.get("/", app, guest);
                        let rOver = TestSession.hxPostFormWithCsrf("/cart/items", ("variant_id", "1") :: ("quantity", "${stockCap + 5}") :: Nil, app, guest);
                        Spec.expectStatus("Over-stock add response", 409, rOver)
                    });
                    Spec.whenStep("Applying FREESHIP replaces WELCOME10, gift card deducts $50, and delete clears cart", guest, () -> {
                        Spec.expectStatus("Add 2x $22.00 bags", 200, TestSession.hxPostFormWithCsrf("/cart/items", ("variant_id", "1") :: ("quantity", "2") :: Nil, app, guest));
                        let r3 = TestSession.hxPostFormWithCsrf("/cart/items/1/qty", ("quantity", "3") :: Nil, app, guest);
                        Spec.expectContains("3x $22.00 subtotal", "$66.00", Response.body(r3));
                        let r10 = TestSession.hxPostFormWithCsrf("/cart/promo", ("code", "WELCOME10") :: Nil, app, guest);
                        Spec.expectContains("WELCOME10 net total", "$67.40", Response.body(r10));
                        let rFree = TestSession.hxPostFormWithCsrf("/cart/promo", ("code", "FREESHIP") :: Nil, app, guest);
                        Spec.expectContains("FREESHIP replaces WELCOME10", "$66.00", Response.body(rFree));
                        let rGc = TestSession.hxPostFormWithCsrf("/cart/gift-card", ("gift_card_code", "GIFT-WR-5000") :: Nil, app, guest);
                        Spec.expectStatus("Apply gift card GIFT-WR-5000", 200, rGc);
                        Spec.expectContains("Gift card reduces total to $16.00", "$16.00", Response.body(rGc));
                        let rDel = TestSession.hxDeleteWithCsrf("/cart/items/1", app, guest);
                        Spec.expectContains("Empty cart state after delete", "Your cart is empty", Response.body(rDel))
                    })
                }
            }
        )

    // --- 3. Stateful HTMX Cart Model Property Spec ---

    enum CartModelAction {
        case AddBags(Int32)
        case SetQuantity(Int32)
        case ApplyWelcome10
        case ApplyFreeShip
        case ClearCart
    }

    instance ToString[CartModelAction] {
        pub def toString(a: CartModelAction): String = match a {
            case CartModelAction.AddBags(n)     => "AddBags(${n})"
            case CartModelAction.SetQuantity(n) => "SetQuantity(${n})"
            case CartModelAction.ApplyWelcome10 => "ApplyWelcome10"
            case CartModelAction.ApplyFreeShip  => "ApplyFreeShip"
            case CartModelAction.ClearCart      => "ClearCart"
        }
    }

    def cartPricingStateMachineJourney(): Result[String, JourneyReport] \ IO =
        Ok(Spec.stateMachine(
            "Pricing, Discounts & Gift Cards",
            "Random HTMX add/qty/promo/clear sequences match pure cart pricing & inventory-cap model",
            777i64,
            5,
            6,
            (_runIdx, runSeed) -> {
                match Sqlite.withInMemory(db -> {
                    let _ = run {
                        Schema.initAndSeed(1000)
                    } with Sqlite.runWith(db) with DbError.runToResult with Random.runWithSecureRandom;
                    let maxStock = DbHarness.variantStock(db, 1i64);
                    let app = ShopApp.buildWithBaseUrl(Fixtures.testSecret(), 1000, Fixtures.testBaseUrl());
                    let wired = DbHarness.wireTestApp(db, Health.makeDrainState(), Fixtures.defaultStaticAssets(), app);
                    region rc {
                        let guest = TestSession.make(rc);
                        let _ = TestSession.get("/", wired, guest);
                        Spec.runModelSteps(
                            runSeed, 6, (0, "none"),
                            (stepSeed, model) -> {
                                let (qty, _) = model;
                                let pick = Codec.randIndex(stepSeed, 5);
                                if (qty == 0 or pick == 0) CartModelAction.AddBags(1 + Codec.randIndex(Codec.mixSeed(stepSeed, 2i64), 3))
                                else if (pick == 1) CartModelAction.SetQuantity(1 + Codec.randIndex(Codec.mixSeed(stepSeed, 3i64), 6))
                                else if (pick == 2) CartModelAction.ApplyWelcome10
                                else if (pick == 3) CartModelAction.ApplyFreeShip
                                else CartModelAction.ClearCart
                            },
                            (act, model) -> {
                                let (qty, promo) = model;
                                match act {
                                    case CartModelAction.AddBags(n) =>
                                        let nextQty = Int32.min(maxStock, qty + n);
                                        TestAssert.ok(TestSession.hxPostFormWithCsrf("/cart/items", ("variant_id", "1") :: ("quantity", "${n}") :: Nil, wired, guest));
                                        let cartRes = TestSession.get("/cart", wired, guest);
                                        TestAssert.ok(cartRes);
                                        TestAssert.bodyContains(Money.formatCents(Int32.toInt64(nextQty * 2200)), cartRes);
                                        (nextQty, promo)
                                    case CartModelAction.SetQuantity(n) =>
                                        let nextQty = Int32.min(maxStock, n);
                                        let r = TestSession.hxPostFormWithCsrf("/cart/items/1/qty", ("quantity", "${n}") :: Nil, wired, guest);
                                        TestAssert.ok(r);
                                        TestAssert.bodyContains(Money.formatCents(Int32.toInt64(nextQty * 2200)), r);
                                        (nextQty, promo)
                                    case CartModelAction.ApplyWelcome10 =>
                                        let r = TestSession.hxPostFormWithCsrf("/cart/promo", ("code", "WELCOME10") :: Nil, wired, guest);
                                        TestAssert.ok(r);
                                        let disc = (qty * 2200) / 10;
                                        if (disc > 0) TestAssert.bodyContains("-${Money.formatCents(Int32.toInt64(disc))}", r) else ();
                                        (qty, "WELCOME10")
                                    case CartModelAction.ApplyFreeShip =>
                                        let r = TestSession.hxPostFormWithCsrf("/cart/promo", ("code", "FREESHIP") :: Nil, wired, guest);
                                        TestAssert.ok(r);
                                        if (qty > 0) TestAssert.bodyContains("FREE", r) else ();
                                        (qty, "FREESHIP")
                                    case CartModelAction.ClearCart =>
                                        let r = TestSession.hxDeleteWithCsrf("/cart/items/1", wired, guest);
                                        TestAssert.ok(r);
                                        TestAssert.bodyContains("Your cart is empty", r);
                                        (0, promo)
                                }
                            }
                        )
                    }
                }) {
                    case Ok(tr) => tr
                    case Err(e) => { Assert.fail("SQLite failed in cart state machine: ${e}"); Nil }
                }
            }
        ))

    // --- 4. Guest Cart Merge Decision Table & Auth Handoff ---

    def evalCartMergeRow(guestSku1: Int32, userSku1: Int32, userSku2: Int32): String \ IO =
        match Sqlite.withInMemory(db -> {
            let res = run {
                Schema.initAndSeed(1000);
                if (guestSku1 > 0) CartStore.addItem("guest:g1", 1i64, guestSku1) else ();
                if (userSku1 > 0)  CartStore.addItem("user:1",   1i64, userSku1)  else ();
                if (userSku2 > 0)  CartStore.addItem("user:1",   2i64, userSku2)  else ();
                CartStore.mergeGuestIntoUser("guest:g1", "user:1");
                (List.length(CartStore.getLines("user:1")), CartStore.countItems("user:1"), CartStore.countItems("guest:g1"))
            } with CartStore.runWithDb with JobQueue.runWithDb with Sqlite.runWith(db) with DbError.runToResult with Clock.runWithIO with Random.runWithSecureRandom;
            match res {
                case Ok((lc, bc, gc)) => "${lc} | ${bc} | ${gc}"
                case Err((_, msg))    => "err:${msg}"
            }
        }) {
            case Ok(s)  => s
            case Err(e) => "sqlite-err:${e}"
        }

    def guestCartMergePolicyTable(): Result[String, JourneyReport] \ IO =
        Ok(Spec.tableUnder(
            "Cart Continuity & Accounts",
            "Signing in or registering atomically sums overlapping SKU quantities into the customer cart, preserves disjoint SKUs, and empties the guest cart",
            "Guest-to-Customer Cart Merge Policy",
            "Guest SKU #1" :: "Customer SKU #1" :: "Customer SKU #2" :: Nil,
            "Merged Lines | Customer Bags | Guest Remaining",
            Spec.row3(0, 1, 0, "1 | 1 | 0") ::
            Spec.row3(2, 0, 0, "1 | 2 | 0") ::
            Spec.row3(2, 3, 0, "1 | 5 | 0") ::
            Spec.row3(2, 1, 1, "2 | 4 | 0") ::
            Nil,
            match (g1, u1, u2) -> evalCartMergeRow(g1, u1, u2)
        ))

    def accountAuthAndMergeSpec(): Result[String, JourneyReport] \ IO =
        SpecSupport.runShopJourney(
            "Cart Continuity & Accounts",
            "Account registration and login reject malformed/duplicate/wrong credentials with 422 while preserving and merging guest carts on 303 success",
            "Registration & Sign-In Validation + Guest Cart Handoff",
            (db, app) -> {
                Spec.tag("accounts");
                Spec.tag("security");
                region rc {
                    let grace = TestSession.make(rc);
                    Spec.whenStep("Registration rejects invalid & duplicate inputs (422), then merges 2 guest bags", grace, () -> {
                        let _ = TestSession.get("/", app, grace);
                        let _ = TestSession.hxPostFormWithCsrf("/cart/items", ("variant_id", "1") :: ("quantity", "2") :: Nil, app, grace);
                        let _ = TestSession.get("/register", app, grace);
                        Spec.expectStatus("Invalid registration fields", 422, TestSession.postFormWithCsrf("/register", ("name", "A") :: ("email", "bad-email") :: ("password", "123") :: Nil, app, grace));
                        Spec.expectStatus("Duplicate email registration", 422, TestSession.postFormWithCsrf("/register", ("name", "Ada Clone") :: ("email", "ada@example.com") :: ("password", "secret123") :: Nil, app, grace));
                        Spec.expectStatus("Valid registration redirect", 303, TestSession.postFormWithCsrf("/register", ("name", "Grace Hopper") :: ("email", "grace@example.com") :: ("password", "compiler42") :: Nil, app, grace));
                        Spec.expectContains("Merged guest subtotal ($44.00)", "$44.00", Response.body(TestSession.get("/cart", app, grace)))
                    });
                    let ada = TestSession.make(rc);
                    Spec.whenStep("Login rejects wrong password (422), then merges 1 guest bag into Ada (user:1)", ada, () -> {
                        let _ = TestSession.get("/", app, ada);
                        let _ = TestSession.hxPostFormWithCsrf("/cart/items", ("variant_id", "1") :: ("quantity", "1") :: Nil, app, ada);
                        let _ = TestSession.get("/login", app, ada);
                        Spec.expectStatus("Wrong password sign-in", 422, TestSession.postFormWithCsrf("/login", ("email", "ada@example.com") :: ("password", "wrong-password") :: Nil, app, ada));
                        Spec.expectStatus("Valid customer sign-in redirect", 303, TestSession.postFormWithCsrf("/login", ("email", "ada@example.com") :: ("password", "coffee123") :: Nil, app, ada));
                        Spec.expectEq("Persisted bags in SQLite for user:1", 1, SpecSupport.cartItemCount(db, "user:1"))
                    })
                }
            }
        )

}
