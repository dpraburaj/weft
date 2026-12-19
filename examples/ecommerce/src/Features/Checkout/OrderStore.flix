pub mod Features.Checkout.OrderStore {
    use Features.Checkout.OrderStore
    use Features.Checkout.OrderStorePure
    use Features.Payments.PaymentGateway
    use Features.Payments.PaymentGateway.{
        NormalizedPaymentEvent, PaymentChargeResult, PaymentWebhookError, PaymentWebhookEventKind, PaymentWebhookReceipt
    }
    use Shared.Domain
    use Shared.Domain.{
        CartLine, CartSummary, CheckoutInput, FulfillError, Fulfillment, GiftCard, Order,
        OrderEvent, OrderItem, PaymentTransaction, PlaceOrderError, PromoCode,
        Refund, RefundError, ShippingRate, StoreSettings, TaxRule, User
    }
    use Shared.Money
    use Time.Clock
    use weft::Weft.Db
    use weft::Weft.DbError
    use weft::Weft.DbError.Kind
    use weft::Weft.JobQueue
    use weft::Weft.Json
    use weft::Weft.Metrics
    use weft::Weft.Page.KeysetPage
    use weft::Weft.PubSub
    use weft::Weft.Random
    use weft::Weft.Row
    use weft::Weft.Sql.Delete
    use weft::Weft.Sql.Expr.SortDir
    use weft::Weft.Sql.Insert
    use weft::Weft.Sql.Query
    use weft::Weft.Sql.Update
    use weft::Weft.SqlValue
    use weft::Weft.ToSql
    use weft::Weft.Tracing

    ///
    /// Focused domain effect for core order lifecycle & payment ledger:
    /// - Guest & authenticated atomic order placement with Idempotency Keys & `PaymentGateway`
    /// - Payment transaction ledger, capture & gateway-agnostic webhook sync
    /// - Split fulfillments, partial/full refunds with restock, cancellations & timeline
    /// (Returns/RMA -> `ReturnStore`, Draft Orders -> `DraftOrderStore`,
    /// Analytics -> `AnalyticsStore`, Outgoing Webhooks -> `WebhookStore`.)
    ///
    pub eff OrderStore {
        def placeOrderAtomic(
            userOpt: Option[User],
            ownerKey: String,
            input: CheckoutInput,
            promoOpt: Option[PromoCode],
            giftCardOpt: Option[GiftCard],
            settings: StoreSettings,
            shippingRates: List[ShippingRate],
            taxRules: List[TaxRule],
            cartLines: List[CartLine]
        ): Result[PlaceOrderError, Order]
        def findOrderById(orderId: Int64): Option[Order]
        def findOrderByToken(accessToken: String): Option[Order]
        def findOrderByNumberAndEmail(orderNumber: String, email: String): Option[Order]
        def listOrderItems(orderId: Int64): List[OrderItem]
        def listOrdersForUser(userId: Int64): List[Order]
        def listAllOrders(): List[Order]
        def listOrdersKeyset(afterId: Option[Int64], perPage: Int32): KeysetPage[Order]
        def updateOrderStatus(orderId: Int64, newStatus: String): Option[Order]

        // Payment Transactions, Capture & Gateway-Agnostic Inbound Payment Webhook Sync
        def listPaymentTransactions(orderId: Int64): List[PaymentTransaction]
        def captureOrderPayment(orderId: Int64, actor: String): Result[String, Order]
        def processPaymentWebhook(provider: String, rawPayload: String, headers: List[(String, String)]): Result[PaymentWebhookError, PaymentWebhookReceipt]

        // Fulfillments, Refunds, Cancellations & Timeline
        def createFulfillment(orderId: Int64, carrier: String, trackingNumber: String, qtyOpt: Option[Int32], actor: String): Result[FulfillError, (Order, Fulfillment)]
        def listFulfillments(orderId: Int64): List[Fulfillment]
        def createRefund(orderId: Int64, amountCents: Int64, restockType: String, reason: String, actor: String): Result[RefundError, (Order, Refund)]
        def listRefunds(orderId: Int64): List[Refund]
        def cancelOrder(orderId: Int64, restock: Bool, reason: String, actor: String): Result[String, Order]
        def addOrderNote(orderId: Int64, note: String, actor: String): Option[Order]
        def listOrderEvents(orderId: Int64): List[OrderEvent]

        // Pre-fulfillment Order Editing, Tipping & Subscription Renewals
        def editOrderAddItem(orderId: Int64, productId: Int64, variantId: Int64, variantTitle: String, sku: String, productName: String, unitCents: Int64, qty: Int32, actor: String): Result[String, Order]
        def editOrderUpdateItemQty(orderId: Int64, itemId: Int64, newQty: Int32, actor: String): Result[String, Order]
        def editOrderRemoveItem(orderId: Int64, itemId: Int64, actor: String): Result[String, Order]
        def addOrderTip(orderId: Int64, tipCents: Int64): Option[Order]
        def createRenewalOrder(userIdOpt: Option[Int64], email: String, productId: Int64, variantId: Int64, variantTitle: String, sku: String, productName: String, unitCents: Int64, qty: Int32, planName: String): Order
    }

    pub def runPure(
        seedOrders: List[Order],
        seedItems: List[OrderItem],
        f: Unit -> a \ ef
    ): a \ (ef - OrderStore) + {PaymentGateway, Features.Catalog.ProductExtrasStore, Features.Catalog.InventoryStore} =
        OrderStorePure.runPure(seedOrders, seedItems, f)

    pub def runWithDb(
        f: Unit -> a \ ef
    ): a \ (ef - OrderStore) + {Db, DbError, PaymentGateway, JobQueue, PubSub, Metrics, Tracing, Clock, Random} =
        run {
            f()
        } with handler OrderStore {
            def placeOrderAtomic(uOpt, owner, inp, promo, gc, settings, rates, taxes, pricedLines, k) =
                k(dbPlaceOrderAtomic(uOpt, owner, inp, promo, gc, settings, rates, taxes, pricedLines))
            def findOrderById(oid, k)          = k(dbFindOrderById(oid))
            def findOrderByToken(tok, k)       = k(dbFindOrderByToken(tok))
            def findOrderByNumberAndEmail(n, e, k) = k(dbFindOrderByNumberAndEmail(n, e))
            def listOrderItems(oid, k)         = k(dbListOrderItems(oid))
            def listOrdersForUser(uid, k)      = k(dbListOrdersForUser(uid))
            def listAllOrders(k)               = k(dbListAllOrders())
            def listOrdersKeyset(afterId, pp, k) = k(dbListOrdersKeyset(afterId, pp))
            def updateOrderStatus(oid, st, k)  = k(dbUpdateOrderStatus(oid, st))

            def listPaymentTransactions(oid, k) = k(dbListPaymentTransactions(oid))
            def captureOrderPayment(oid, act, k) = k(dbCaptureOrderPayment(oid, act))
            def processPaymentWebhook(prov, raw, hdrs, k) = k(dbProcessPaymentWebhook(prov, raw, hdrs))

            def createFulfillment(oid, car, trk, qOpt, act, k) = k(dbCreateFulfillment(oid, car, trk, qOpt, act))
            def listFulfillments(oid, k)       = k(dbListFulfillments(oid))
            def createRefund(oid, amt, rst, rsn, act, k) = k(dbCreateRefund(oid, amt, rst, rsn, act))
            def listRefunds(oid, k)            = k(dbListRefunds(oid))
            def cancelOrder(oid, rst, rsn, act, k) = k(dbCancelOrder(oid, rst, rsn, act))
            def addOrderNote(oid, n, act, k)   = k(dbAddOrderNote(oid, n, act))
            def listOrderEvents(oid, k)        = k(dbListOrderEvents(oid))

            def editOrderAddItem(oid, pid, vid, vt, sku, pnm, uc, q, act, k) =
                k(dbEditOrderAddItem(oid, pid, vid, vt, sku, pnm, uc, q, act))
            def editOrderUpdateItemQty(oid, iid, nq, act, k) =
                k(dbEditOrderUpdateItemQty(oid, iid, nq, act))
            def editOrderRemoveItem(oid, iid, act, k) =
                k(dbEditOrderRemoveItem(oid, iid, act))
            def addOrderTip(oid, tip, k) =
                k(dbAddOrderTip(oid, tip))
            def createRenewalOrder(uidOpt, em, pid, vid, vt, sku, pnm, uc, q, pl, k) =
                k(dbCreateRenewalOrder(uidOpt, em, pid, vid, vt, sku, pnm, uc, q, pl))
        }

    // =========================================================================
    // SQLite Decoders & Helpers
    // =========================================================================

    def orderSelectCols(): List[String] =
        "o.id" :: "o.order_number" :: "o.user_id" :: "o.customer_email" ::
        "o.access_token" :: "o.idempotency_key" :: "o.payment_method" :: "o.currency_code" ::
        "o.shipping_name" :: "o.address" :: "o.city" :: "o.region" :: "o.postal_code" ::
        "o.country" :: "o.shipping_method" :: "o.promo_code" :: "o.gift_card_code" ::
        "o.subtotal_cents" :: "o.discount_cents" :: "o.shipping_cents" :: "o.tax_cents" ::
        "o.gift_card_cents" :: "o.total_cents" :: "o.refunded_cents" ::
        "o.status" :: "o.financial_status" :: "o.fulfillment_status" ::
        "o.customer_note" :: "o.internal_note" :: "o.created_at" :: Nil

    def decodeOrder(r: Row): Order \ DbError = {
        let res = region rc {
            let errRef = Ref.fresh(rc, None);
            let reqS = col -> match Row.getString(col, r) {
                case Some(v) => v
                case None    => { Ref.put(Some("Expected String in column '${col}'"), errRef); "" }
            };
            let reqI64 = col -> match Row.getInt64(col, r) {
                case Some(v) => v
                case None    => { Ref.put(Some("Expected Int64 in column '${col}'"), errRef); 0i64 }
            };
            let optS = col -> if (Row.isNull(col, r)) None else match Row.getString(col, r) {
                case Some(v) => Some(v)
                case None    => { Ref.put(Some("Expected nullable String in column '${col}'"), errRef); None }
            };
            let optI64 = col -> if (Row.isNull(col, r)) None else match Row.getInt64(col, r) {
                case Some(v) => Some(v)
                case None    => { Ref.put(Some("Expected nullable Int64 in column '${col}'"), errRef); None }
            };
            let ord = {
                id                = reqI64("id"),
                orderNumber       = reqS("order_number"),
                userId            = optI64("user_id"),
                customerEmail     = reqS("customer_email"),
                accessToken       = reqS("access_token"),
                idempotencyKey    = optS("idempotency_key"),
                paymentMethod     = reqS("payment_method"),
                currencyCode      = reqS("currency_code"),
                shippingName      = reqS("shipping_name"),
                address           = reqS("address"),
                city              = reqS("city"),
                stateRegion       = reqS("region"),
                postalCode        = reqS("postal_code"),
                country           = reqS("country"),
                shippingMethod    = reqS("shipping_method"),
                promoCode         = optS("promo_code"),
                giftCardCode      = optS("gift_card_code"),
                subtotalCents     = reqI64("subtotal_cents"),
                discountCents     = reqI64("discount_cents"),
                shippingCents     = reqI64("shipping_cents"),
                taxCents          = reqI64("tax_cents"),
                giftCardCents     = reqI64("gift_card_cents"),
                totalCents        = reqI64("total_cents"),
                refundedCents     = reqI64("refunded_cents"),
                status            = reqS("status"),
                financialStatus   = reqS("financial_status"),
                fulfillmentStatus = reqS("fulfillment_status"),
                customerNote      = reqS("customer_note"),
                internalNote      = reqS("internal_note"),
                createdAt         = reqS("created_at")
            };
            match Ref.get(errRef) {
                case Some(msg) => Err(msg)
                case None      => Ok(ord)
            }
        };
        match res {
            case Ok(ord)  => ord
            case Err(msg) => DbError.raise(Kind.ColumnDecodeError, msg)
        }
    }

    def dbDefaultLocationName(): String \ {Db, DbError} =
        Query.table("inventory_locations")
            |> Query.columns("name" :: Nil)
            |> Query.orderByDesc("is_default")
            |> Query.orderByAsc("id")
            |> Query.limit(1)
            |> Query.fetchOneWith(Row.requireString("name"))
            |> Option.getWithDefault("Main Warehouse")

    pub def dbLogEvent(orderId: Int64, eventType: String, msg: String, actor: String): Unit \ {Db, DbError} = {
        let _ = Insert.table("order_events")
            |> Insert.set("order_id", orderId)
            |> Insert.set("event_type", eventType)
            |> Insert.set("message", msg)
            |> Insert.set("actor", actor)
            |> Insert.execute;
        ()
    }

    pub def dbInsertPaymentTx(
        orderId: Int64,
        kind: String,
        gateway: String,
        gatewayRef: String,
        amountCents: Int64,
        currencyCode: String,
        status: String,
        errorMessage: String
    ): Unit \ {Db, DbError} = {
        let _ = Insert.table("payment_transactions")
            |> Insert.set("order_id", orderId)
            |> Insert.set("kind", kind)
            |> Insert.set("gateway", gateway)
            |> Insert.set("gateway_ref", gatewayRef)
            |> Insert.set("amount_cents", amountCents)
            |> Insert.set("currency_code", currencyCode)
            |> Insert.set("status", status)
            |> Insert.set("error_message", errorMessage)
            |> Insert.execute;
        ()
    }

    pub def dbEnqueueWebhooksForTopic(topic: String, bodyJson: Json): Unit \ {Db, DbError, JobQueue} = {
        let subs = Query.table("webhooks")
            |> Query.columns("id" :: "topic" :: "target_url" :: "secret" :: Nil)
            |> Query.whereEq("topic", topic)
            |> Query.whereEq("active", 1)
            |> Query.fetchAllWith(r -> (
                Row.requireInt64("id", r),
                Row.requireString("topic", r),
                Row.requireString("target_url", r),
                Row.requireString("secret", r)
            ));
        List.forEach(match (sid, tp, url, sec) -> {
            let payload = Json.obj(
                ("subscriptionId", Json.int64(sid)) ::
                ("topic",          Json.str(tp)) ::
                ("targetUrl",      Json.str(url)) ::
                ("secret",         Json.str(sec)) ::
                ("body",           bodyJson) ::
                Nil
            );
            let _ = JobQueue.dispatch("webhook.deliver", payload);
            ()
        }, subs)
    }

    // =========================================================================
    // Atomic Order Placement (Guest + Auth, Idempotency, PaymentGateway, Outbox)
    // =========================================================================

    def dbLoadCartLines(ownerKey: String): List[CartLine] \ {Db, DbError} =
        Query.tableAs("cart_items", "c")
            |> Query.columns(
                "c.id AS line_id" :: "c.variant_id" :: "v.title AS variant_title" :: "c.product_id" ::
                "v.sku" :: "p.slug" :: "p.name" :: "v.price_cents" :: "c.quantity" :: "v.stock" ::
                "c.modifiers_summary" :: "c.modifier_delta_cents" :: Nil
            )
            |> Query.innerJoin("product_variants v", "v.id = c.variant_id")
            |> Query.innerJoin("products p", "p.id = c.product_id")
            |> Query.whereEq("c.owner_key", ownerKey)
            |> Query.orderByAsc("c.id")
            |> Query.fetchAllWith(r -> {
                let baseUnit = Row.requireInt64("price_cents", r);
                let modDelta = Row.requireInt64("modifier_delta_cents", r);
                let unit = baseUnit + modDelta;
                let qty = Row.requireInt("quantity", r);
                {
                    lineId = Row.requireInt64("line_id", r),
                    variantId = Row.requireInt64("variant_id", r), variantTitle = Row.requireString("variant_title", r),
                    productId = Row.requireInt64("product_id", r), sku = Row.requireString("sku", r),
                    slug = Row.requireString("slug", r), name = Row.requireString("name", r),
                    unitCents = unit, quantity = qty, stock = Row.requireInt("stock", r),
                    modifiersSummary = Row.requireString("modifiers_summary", r),
                    modifierDeltaCents = modDelta,
                    lineTotalCents = unit * Int32.toInt64(qty)
                }
            })

    def dbLoadAutoDiscounts(): List[PromoCode] \ {Db, DbError} =
        Query.table("promo_codes")
            |> Query.columns("code" :: "kind" :: "value_cents" :: "percent_off" :: "free_ship" :: "min_subtotal_cents" :: "usage_limit" :: "usage_count" :: "expires_at" :: "automatic" :: "active" :: "description" :: Nil)
            |> Query.whereEq("automatic", 1)
            |> Query.whereEq("active", 1)
            |> Query.fetchAllWith(r -> {
                code = Row.requireString("code", r), kind = Row.requireString("kind", r),
                valueCents = Row.requireInt64("value_cents", r), percentOff = Row.requireInt("percent_off", r),
                freeShip = Row.requireBool("free_ship", r), minSubtotalCents = Row.requireInt64("min_subtotal_cents", r),
                usageLimit = Row.optionalInt("usage_limit", r), usageCount = Row.requireInt("usage_count", r),
                expiresAt = Row.optionalString("expires_at", r), automatic = Row.requireBool("automatic", r),
                active = Row.requireBool("active", r), description = Row.requireString("description", r)
            })

    def dbSyncProductDefaultStock(pid: Int64): Unit \ {Db, DbError} = {
        let stOpt = Query.table("product_variants")
            |> Query.columns("stock" :: Nil)
            |> Query.whereEq("product_id", pid)
            |> Query.orderByAsc("position")
            |> Query.orderByAsc("id")
            |> Query.limit(1)
            |> Query.fetchOneWith(Row.requireInt("stock"));
        Option.forEach(st -> {
            let _ = Update.table("products") |> Update.set("stock", st) |> Update.whereEq("id", pid) |> Update.execute;
            ()
        }, stOpt)
    }

    pub def dbReserveAllStock(lines: List[CartLine], orderRef: String): Option[PlaceOrderError] \ {Db, DbError} = {
        let loc = dbDefaultLocationName();
        def loop(rem: List[CartLine]): Option[PlaceOrderError] \ {Db, DbError} =
            match rem {
                case Nil => None
                case line :: rest =>
                    let trackOpt = Query.table("product_variants")
                        |> Query.columns("track_inventory" :: Nil)
                        |> Query.whereEq("id", line#variantId)
                        |> Query.fetchOneWith(Row.requireInt("track_inventory"));
                    let tracks = Option.getWithDefault(1, trackOpt) != 0;
                    let allowBoOpt = Query.table("products")
                        |> Query.columns("allow_backorders" :: Nil)
                        |> Query.whereEq("id", line#productId)
                        |> Query.fetchOneWith(Row.requireInt("allow_backorders"));
                    let allowBo = Option.getWithDefault(0, allowBoOpt) != 0;
                    if (not tracks) {
                        loop(rest)
                    } else {
                        let affected = if (allowBo) {
                            Db.execute(
                                "UPDATE product_variants SET stock = MAX(0, stock - ?), committed = committed + ? WHERE id = ?",
                                SqlValue.int(line#quantity) :: SqlValue.int(line#quantity) ::
                                SqlValue.int64(line#variantId) :: Nil
                            )
                        } else {
                            Db.execute(
                                "UPDATE product_variants SET stock = stock - ?, committed = committed + ? WHERE id = ? AND stock >= ?",
                                SqlValue.int(line#quantity) :: SqlValue.int(line#quantity) ::
                                SqlValue.int64(line#variantId) :: SqlValue.int(line#quantity) :: Nil
                            )
                        };
                        if (affected == 0)
                            Some(PlaceOrderError.InsufficientStock("${line#name} (${line#variantTitle})", line#quantity))
                        else {
                            let newQty = Query.table("product_variants")
                                |> Query.columns("stock" :: Nil)
                                |> Query.whereEq("id", line#variantId)
                                |> Query.fetchOneWith(Row.requireInt("stock"))
                                |> Option.getWithDefault(0);
                            let _ = Insert.table("inventory_adjustments")
                                |> Insert.set("variant_id", line#variantId)
                                |> Insert.set("location_name", loc)
                                |> Insert.set("delta", 0 - line#quantity)
                                |> Insert.set("new_qty", newQty)
                                |> Insert.set("reason", "order_placed")
                                |> Insert.set("note", "Reserved for ${orderRef}")
                                |> Insert.execute;
                            dbSyncProductDefaultStock(line#productId);
                            loop(rest)
                        }
                    }
            };
        loop(lines)
    }

    pub def dbInsertOrderAndItems(
        orderNum: String,
        userOpt: Option[User],
        customerEmail: String,
        accessToken: String,
        input: CheckoutInput,
        currencyCode: String,
        promoOpt: Option[PromoCode],
        summary: Domain.CartSummary,
        ordStatus: String,
        finStatus: String,
        lines: List[CartLine]
    ): Int64 \ {Db, DbError} =
        if (String.length(orderNum) < 0)
            dbInsertOrderAndItems(orderNum, userOpt, customerEmail, accessToken, input, currencyCode, promoOpt, summary, ordStatus, finStatus, lines)
        else {
            let uidSql = match userOpt {
                case Some(u) => SqlValue.int64(u#id)
                case None    => SqlValue.nullVal()
            };
            let idemSql = match input#idempotencyKey {
                case Some(ik) => SqlValue.text(ik)
                case None     => SqlValue.nullVal()
            };
            let promoVal = match promoOpt {
                case Some(p) => SqlValue.text(p#code)
                case None    => SqlValue.nullVal()
            };
            let gcVal = match summary#giftCardCode {
                case Some(c) => SqlValue.text(c)
                case None    => SqlValue.nullVal()
            };
            let orderId = Insert.table("orders")
                |> Insert.set("order_number", orderNum)
                |> Insert.set("user_id", uidSql)
                |> Insert.set("customer_email", customerEmail)
                |> Insert.set("access_token", accessToken)
                |> Insert.set("idempotency_key", idemSql)
                |> Insert.set("payment_method", input#paymentMethod)
                |> Insert.set("currency_code", currencyCode)
                |> Insert.set("shipping_name", input#shippingName)
                |> Insert.set("address", input#address)
                |> Insert.set("city", input#city)
                |> Insert.set("region", input#stateRegion)
                |> Insert.set("postal_code", input#postalCode)
                |> Insert.set("country", input#country)
                |> Insert.set("shipping_method", input#shippingMethod)
                |> Insert.set("promo_code", promoVal)
                |> Insert.set("gift_card_code", gcVal)
                |> Insert.set("subtotal_cents", summary#subtotalCents)
                |> Insert.set("discount_cents", summary#discountCents)
                |> Insert.set("shipping_cents", summary#shippingCents)
                |> Insert.set("tax_cents", summary#taxCents)
                |> Insert.set("gift_card_cents", summary#giftCardCents)
                |> Insert.set("total_cents", summary#totalCents)
                |> Insert.set("refunded_cents", 0i64)
                |> Insert.set("status", ordStatus)
                |> Insert.set("financial_status", finStatus)
                |> Insert.set("fulfillment_status", "unfulfilled")
                |> Insert.set("customer_note", input#customerNote)
                |> Insert.set("internal_note", "")
                |> Insert.insertAndGetId;
            List.forEach(line -> {
                let displayVarTitle = if (String.isEmpty(line#modifiersSummary)) line#variantTitle
                    else "${line#variantTitle} [${line#modifiersSummary}]";
                let _ = Insert.table("order_items")
                    |> Insert.set("order_id", orderId)
                    |> Insert.set("product_id", line#productId)
                    |> Insert.set("variant_id", line#variantId)
                    |> Insert.set("variant_title", displayVarTitle)
                    |> Insert.set("sku", line#sku)
                    |> Insert.set("product_name", line#name)
                    |> Insert.set("unit_cents", line#unitCents)
                    |> Insert.set("quantity", line#quantity)
                    |> Insert.set("fulfilled_quantity", 0)
                    |> Insert.set("refunded_quantity", 0)
                    |> Insert.set("line_total_cents", line#lineTotalCents)
                    |> Insert.set("modifiers_summary", line#modifiersSummary)
                    |> Insert.set("modifier_delta_cents", line#modifierDeltaCents)
                    |> Insert.execute;
                ()
            }, lines);
            orderId
        }

    def dbReloadActiveGiftCard(giftCardOpt: Option[GiftCard]): Option[GiftCard] \ {Db, DbError} =
        Option.flatMap(gc ->
            Query.table("gift_cards")
                |> Query.columns("id" :: "code" :: "initial_cents" :: "balance_cents" :: "recipient_email" :: "note" :: "active" :: "created_at" :: Nil)
                |> Query.whereEq("id", gc#id)
                |> Query.whereEq("active", 1)
                |> Query.fetchOneWith(r -> {
                    id = Row.requireInt64("id", r), code = Row.requireString("code", r),
                    initialCents = Row.requireInt64("initial_cents", r), balanceCents = Row.requireInt64("balance_cents", r),
                    recipientEmail = Row.requireString("recipient_email", r), note = Row.requireString("note", r),
                    active = Row.requireInt("active", r) != 0, createdAt = Row.requireString("created_at", r)
                })
        , giftCardOpt)

    def dbFinalizePlacedOrder(
        d: Int32,
        ownerKey: String,
        orderNum: String,
        userOpt: Option[User],
        customerEmail: String,
        accessToken: String,
        input: CheckoutInput,
        settings: StoreSettings,
        promoOpt: Option[PromoCode],
        summary: CartSummary,
        lines: List[CartLine],
        payRes: PaymentChargeResult
    ): Result[PlaceOrderError, Order] \ {Db, DbError, JobQueue, Clock} =
        if (d < 0)
            dbFinalizePlacedOrder(d + 1, ownerKey, orderNum, userOpt, customerEmail, accessToken, input, settings, promoOpt, summary, lines, payRes)
        else {
            // 5. Increment promo usage counter if applied
            Option.forEach(p -> {
                let _ = Db.execute(
                    "UPDATE promo_codes SET usage_count = usage_count + 1 WHERE code = ?",
                    SqlValue.text(p#code) :: Nil
                );
                ()
            }, promoOpt);

            let finStatus =
                if (payRes#status == "succeeded") "paid"
                else if (payRes#status == "authorized") "authorized"
                else "pending";
            let ordStatus = if (finStatus == "paid") "paid" else "pending";
            let orderId = dbInsertOrderAndItems(
                orderNum, userOpt, customerEmail, accessToken, input,
                settings#currencyCode, promoOpt, summary, ordStatus, finStatus, lines
            );

            dbInsertPaymentTx(
                orderId, payRes#kind, payRes#gateway, payRes#gatewayRef,
                summary#totalCents, settings#currencyCode, payRes#status, ""
            );

            let _ = Delete.table("cart_items")
                |> Delete.whereEq("owner_key", ownerKey)
                |> Delete.execute;

            let sym = settings#currencySymbol;
            dbLogEvent(orderId, "order_placed", "Order ${orderNum} placed (${Money.formatCentsIn(sym, summary#totalCents)} via ${payRes#gateway})", customerEmail);

            let emailPayload = Json.obj(
                ("orderId",      Json.int64(orderId)) ::
                ("orderNumber",  Json.str(orderNum)) ::
                ("email",        Json.str(customerEmail)) ::
                ("customerName", Json.str(input#shippingName)) ::
                ("totalDisplay", Json.str(Money.formatCentsIn(sym, summary#totalCents))) ::
                ("storeName",    Json.str(settings#storeName)) ::
                ("accessToken",  Json.str(accessToken)) ::
                Nil
            );
            let _ = JobQueue.dispatchUnique("order:${orderId}:confirm", "order.confirmation_email", emailPayload);

            match dbFindOrderById(orderId) {
                case Some(ord) =>
                    dbEnqueueWebhooksForTopic("orders/create", Domain.orderToJson(ord));
                    Ok(ord)
                case None => Err(PlaceOrderError.OrderReloadFailed(orderId))
            }
        }

    pub def dbPlaceOrderAtomic(
        userOpt: Option[User],
        ownerKey: String,
        input: CheckoutInput,
        promoOpt: Option[PromoCode],
        giftCardOpt: Option[GiftCard],
        settings: StoreSettings,
        shippingRates: List[ShippingRate],
        taxRules: List[TaxRule],
        pricedLines: List[CartLine]
    ): Result[PlaceOrderError, Order] \ {Db, DbError, PaymentGateway, JobQueue, PubSub, Metrics, Tracing, Clock, Random} =
        if (String.length(ownerKey) < 0) dbPlaceOrderAtomic(userOpt, ownerKey, input, promoOpt, giftCardOpt, settings, shippingRates, taxRules, pricedLines)
        else Tracing.inSpan("checkout.place_order", "internal", Nil, () -> {
            // 1. Check idempotency key first before charging or mutating!
            let idemHit = match input#idempotencyKey {
                case Some(ik) =>
                    Query.tableAs("orders", "o")
                        |> Query.columns(orderSelectCols())
                        |> Query.whereEq("o.idempotency_key", ik)
                        |> Query.fetchOneWith(decodeOrder)
                case None => None
            };
            match idemHit {
                case Some(existing) => Ok(existing)
                case None =>
                    let result = Db.transactionResult(() -> {
                        let rawLines = dbLoadCartLines(ownerKey);
                        let lines = List.map(raw ->
                            match List.find(pl -> pl#lineId == raw#lineId or (pl#variantId == raw#variantId and pl#modifiersSummary == raw#modifiersSummary), pricedLines) {
                                case Some(pl) if pl#unitCents > 0i64 and pl#unitCents != raw#unitCents =>
                                    { unitCents = pl#unitCents, lineTotalCents = pl#unitCents * Int32.toInt64(raw#quantity) | raw }
                                case _ => raw
                            }
                        , rawLines);
                        if (List.isEmpty(lines))
                            Err(PlaceOrderError.EmptyCart)
                        else {
                            let autoDiscounts = dbLoadAutoDiscounts();
                            let freshGc = dbReloadActiveGiftCard(giftCardOpt);
                            let summary = Domain.summarizeCheckoutWithTaxClasses(
                                lines, promoOpt, autoDiscounts, input#shippingMethod, input#country, input#stateRegion,
                                freshGc, settings#freeShipThresholdCents, shippingRates, taxRules, input#customerNote,
                                pid -> dbProductTaxClass(pid)
                            );
                            let orderNum = "WE-" + String.toUpperCase(Random.tokenHex(4));
                            let accessToken = Random.tokenHex(16);
                            let customerEmail = match userOpt {
                                case Some(u) => if (String.isEmpty(String.trim(input#customerEmail))) u#email else String.trim(input#customerEmail)
                                case None    => String.trim(input#customerEmail)
                            };

                            // 2. Reserve stock atomically first (rollback cleanly if insufficient or payment declined!)
                            match dbReserveAllStock(lines, orderNum) {
                                case Some(stockErr) => Err(stockErr)
                                case None =>
                                    // 3. Deduct gift card atomically if applied
                                    let gcErr = match (freshGc, summary#giftCardCents) {
                                        case (Some(gc), usedCents) if usedCents > 0i64 =>
                                            let upd = Db.execute(
                                                "UPDATE gift_cards SET balance_cents = balance_cents - ? WHERE id = ? AND active = 1 AND balance_cents >= ?",
                                                SqlValue.int64(usedCents) :: SqlValue.int64(gc#id) :: SqlValue.int64(usedCents) :: Nil
                                            );
                                            if (upd == 0) Some(PlaceOrderError.InsufficientGiftCardBalance(gc#code)) else None
                                        case _ => None
                                    };
                                    match gcErr {
                                        case Some(e) => Err(e)
                                        case None =>
                                            // 4. Charge / Authorize via PaymentGateway
                                            match PaymentGateway.charge(
                                                summary#totalCents, settings#currencyCode, input#paymentMethod,
                                                input#paymentToken, input#idempotencyKey, "Order ${orderNum} (${customerEmail})"
                                            ) {
                                                case Err(payErr) =>
                                                    Err(PlaceOrderError.PaymentDeclined(payErr))
                                                case Ok(payRes) =>
                                                    dbFinalizePlacedOrder(
                                                        0, ownerKey, orderNum, userOpt, customerEmail, accessToken,
                                                        input, settings, promoOpt, summary, lines, payRes
                                                    )
                                            }
                                    }
                            }
                        }
                    });
                    match result {
                        case Ok(ord) =>
                            Metrics.inc("shop_orders_placed_total", ("shipping_method", ord#shippingMethod) :: Nil);
                            Metrics.observe("shop_order_value_cents", Nil, Int64.toFloat64(ord#totalCents));
                            let _ = PubSub.publish("orders.events", "order.placed:${ord#orderNumber}:${ord#totalCents}");
                            Ok(ord)
                        case Err(e) => Err(e)
                    }
            }
        })

    // =========================================================================
    // Order Queries, Payment Capture & Stripe Webhook Sync
    // =========================================================================

    pub def dbFindOrderById(orderId: Int64): Option[Order] \ {Db, DbError} =
        Query.tableAs("orders", "o")
            |> Query.columns(orderSelectCols())
            |> Query.whereEq("o.id", orderId)
            |> Query.fetchOneWith(decodeOrder)

    def dbFindOrderByToken(accessToken: String): Option[Order] \ {Db, DbError} =
        Query.tableAs("orders", "o")
            |> Query.columns(orderSelectCols())
            |> Query.whereEq("o.access_token", String.trim(accessToken))
            |> Query.fetchOneWith(decodeOrder)

    def dbFindOrderByNumberAndEmail(orderNumber: String, email: String): Option[Order] \ {Db, DbError} =
        Query.tableAs("orders", "o")
            |> Query.columns(orderSelectCols())
            |> Query.whereRaw("UPPER(o.order_number) = UPPER(?) AND LOWER(o.customer_email) = LOWER(?)", ToSql.toSql(String.trim(orderNumber)) :: ToSql.toSql(String.trim(email)) :: Nil)
            |> Query.fetchOneWith(decodeOrder)

    def dbListOrderItems(orderId: Int64): List[OrderItem] \ {Db, DbError} =
        Query.table("order_items")
            |> Query.columns("id" :: "order_id" :: "product_id" :: "variant_id" :: "variant_title" :: "sku" :: "product_name" :: "unit_cents" :: "quantity" :: "fulfilled_quantity" :: "refunded_quantity" :: "line_total_cents" :: Nil)
            |> Query.whereEq("order_id", orderId)
            |> Query.orderByAsc("id")
            |> Query.fetchAllWith(r -> {
                id = Row.requireInt64("id", r), orderId = Row.requireInt64("order_id", r),
                productId = Row.requireInt64("product_id", r), variantId = Row.requireInt64("variant_id", r),
                variantTitle = Row.requireString("variant_title", r), sku = Row.requireString("sku", r),
                productName = Row.requireString("product_name", r), unitCents = Row.requireInt64("unit_cents", r),
                quantity = Row.requireInt("quantity", r), fulfilledQuantity = Row.requireInt("fulfilled_quantity", r),
                refundedQuantity = Row.requireInt("refunded_quantity", r), lineTotalCents = Row.requireInt64("line_total_cents", r)
            })

    def dbListOrdersForUser(userId: Int64): List[Order] \ {Db, DbError} =
        Query.tableAs("orders", "o")
            |> Query.columns(orderSelectCols())
            |> Query.whereEq("o.user_id", userId)
            |> Query.orderByDesc("o.id")
            |> Query.fetchAllWith(decodeOrder)

    def dbListAllOrders(): List[Order] \ {Db, DbError} =
        Query.tableAs("orders", "o")
            |> Query.columns(orderSelectCols())
            |> Query.orderByDesc("o.id")
            |> Query.fetchAllWith(decodeOrder)

    def dbListOrdersKeyset(afterId: Option[Int64], perPage: Int32): KeysetPage[Order] \ {Db, DbError} = {
        let limit = Int32.max(1, Int32.min(100, perPage));
        Query.tableAs("orders", "o")
            |> Query.columns(orderSelectCols())
            |> Query.keysetPaginateWith("o.id", SortDir.Desc, limit, afterId, o -> "${o#id}", decodeOrder)
    }

    def dbListPaymentTransactions(orderId: Int64): List[PaymentTransaction] \ {Db, DbError} =
        Query.table("payment_transactions")
            |> Query.columns("id" :: "order_id" :: "kind" :: "gateway" :: "gateway_ref" :: "amount_cents" :: "currency_code" :: "status" :: "error_message" :: "created_at" :: Nil)
            |> Query.whereEq("order_id", orderId)
            |> Query.orderByDesc("id")
            |> Query.fetchAllWith(r -> {
                id = Row.requireInt64("id", r), orderId = Row.requireInt64("order_id", r),
                kind = Row.requireString("kind", r), gateway = Row.requireString("gateway", r),
                gatewayRef = Row.requireString("gateway_ref", r), amountCents = Row.requireInt64("amount_cents", r),
                currencyCode = Row.requireString("currency_code", r), status = Row.requireString("status", r),
                errorMessage = Row.requireString("error_message", r), createdAt = Row.requireString("created_at", r)
            })

    pub def dbCaptureOrderPayment(orderId: Int64, actor: String): Result[String, Order] \ {Db, DbError, PaymentGateway, JobQueue} =
        Db.transactionResult(() -> {
            match dbFindOrderById(orderId) {
                case None => Err("Order #${orderId} not found")
                case Some(o) if o#financialStatus == "paid" => Err("Order is already paid")
                case Some(o) =>
                    let origRef = dbListPaymentTransactions(orderId)
                        |> List.head
                        |> Option.map(t -> t#gatewayRef)
                        |> Option.getWithDefault("manual_${orderId}");
                    match PaymentGateway.capture(origRef, o#totalCents) {
                        case Err(e) => Err(e)
                        case Ok(cap) =>
                            let nextStatus = if (o#status == "pending") "paid" else o#status;
                            let _ = Update.table("orders")
                                |> Update.set("financial_status", "paid")
                                |> Update.set("status", nextStatus)
                                |> Update.whereEq("id", orderId)
                                |> Update.execute;
                            dbInsertPaymentTx(orderId, "capture", cap#gateway, cap#gatewayRef, o#totalCents, o#currencyCode, "succeeded", "");
                            dbLogEvent(orderId, "payment_captured", "Payment captured (${Money.formatCentsIn(Money.currencySymbolFor(o#currencyCode), o#totalCents)})", actor);
                            match dbFindOrderById(orderId) {
                                case Some(upd) =>
                                    dbEnqueueWebhooksForTopic("orders/paid", Domain.orderToJson(upd));
                                    Ok(upd)
                                case None => Err("Failed to reload order")
                            }
                    }
            }
        })

    pub def dbProcessPaymentWebhook(
        provider: String,
        rawPayload: String,
        headers: List[(String, String)]
    ): Result[PaymentWebhookError, PaymentWebhookReceipt] \ {Db, DbError, PaymentGateway, JobQueue} =
        match PaymentGateway.verifyAndParseWebhook(provider, rawPayload, headers) {
            case Err(e) => Err(e)
            case Ok(ev) =>
                let applied = dbApplyNormalizedPaymentEvent(ev);
                Ok({ provider = ev#provider, eventType = ev#eventType, applied = applied })
        }

    def dbApplyNormalizedPaymentEvent(ev: NormalizedPaymentEvent): Bool \ {Db, DbError, JobQueue} =
        Db.transaction(() -> {
            let oidOpt = match ev#orderId {
                case Some(oid) => Some(oid)
                case None =>
                    Query.table("payment_transactions")
                        |> Query.columns("order_id" :: Nil)
                        |> Query.whereEq("gateway_ref", ev#gatewayRef)
                        |> Query.limit(1)
                        |> Query.fetchOneWith(Row.requireInt64("order_id"))
            };
            match oidOpt |> Option.flatMap(dbFindOrderById) {
                case None => false
                case Some(o) =>
                    match ev#kind {
                        case PaymentWebhookEventKind.PaymentSucceeded =>
                            let nextSt = if (o#status == "pending") "paid" else o#status;
                            let _ = Update.table("orders")
                                |> Update.set("financial_status", "paid")
                                |> Update.set("status", nextSt)
                                |> Update.whereEq("id", o#id)
                                |> Update.execute;
                            dbInsertPaymentTx(o#id, "capture", ev#provider, ev#gatewayRef, if (ev#amountCents > 0i64) ev#amountCents else o#totalCents, o#currencyCode, "succeeded", "");
                            dbLogEvent(o#id, "webhook_payment", "Payment confirmed via ${ev#provider} (${ev#gatewayRef})", ev#provider);
                            Option.forEach(upd -> dbEnqueueWebhooksForTopic("orders/paid", Domain.orderToJson(upd)), dbFindOrderById(o#id));
                            true
                        case PaymentWebhookEventKind.PaymentAuthorized =>
                            let _ = Update.table("orders")
                                |> Update.set("financial_status", "authorized")
                                |> Update.whereEq("id", o#id)
                                |> Update.execute;
                            dbInsertPaymentTx(o#id, "authorization", ev#provider, ev#gatewayRef, if (ev#amountCents > 0i64) ev#amountCents else o#totalCents, o#currencyCode, "authorized", "");
                            dbLogEvent(o#id, "webhook_payment", "Payment authorized via ${ev#provider} (${ev#gatewayRef})", ev#provider);
                            true
                        case PaymentWebhookEventKind.PaymentFailed =>
                            let _ = Update.table("orders")
                                |> Update.set("financial_status", "voided")
                                |> Update.whereEq("id", o#id)
                                |> Update.execute;
                            dbInsertPaymentTx(o#id, "sale", ev#provider, ev#gatewayRef, ev#amountCents, o#currencyCode, "failed", "Payment failed (${ev#provider})");
                            dbLogEvent(o#id, "webhook_payment", "Payment failed via ${ev#provider} (${ev#gatewayRef})", ev#provider);
                            true
                        case PaymentWebhookEventKind.PaymentRefunded =>
                            let refAmt = if (ev#amountCents > 0i64) ev#amountCents else o#totalCents;
                            let nextRef = Int64.min(o#totalCents, o#refundedCents + refAmt);
                            let nextFin = if (nextRef >= o#totalCents) "refunded" else "partially_refunded";
                            let _ = Update.table("orders")
                                |> Update.set("refunded_cents", nextRef)
                                |> Update.set("financial_status", nextFin)
                                |> Update.whereEq("id", o#id)
                                |> Update.execute;
                            dbInsertPaymentTx(o#id, "refund", ev#provider, ev#gatewayRef, refAmt, o#currencyCode, "succeeded", "");
                            dbLogEvent(o#id, "webhook_refund", "Synced refund via ${ev#provider} (${ev#gatewayRef})", ev#provider);
                            true
                        case PaymentWebhookEventKind.UnknownEvent(_) => false
                    }
            }
        })

    // =========================================================================
    // Status Updates, Split Fulfillments, Refunds, Cancellations & Returns/RMA
    // =========================================================================

    def dbUpdateOrderStatus(orderId: Int64, newStatus: String): Option[Order] \ {Db, DbError, JobQueue, PubSub} = {
        let updatedOpt = Db.transaction(() -> {
            match dbFindOrderById(orderId) {
                case None => None
                case Some(ord) =>
                    let fulStatus = match newStatus {
                        case "shipped"   => "fulfilled"
                        case "delivered" => "fulfilled"
                        case "processing" => "in_progress"
                        case _           => ord#fulfillmentStatus
                    };
                    let _ = Update.table("orders")
                        |> Update.set("status", newStatus)
                        |> Update.set("fulfillment_status", fulStatus)
                        |> Update.whereEq("id", orderId)
                        |> Update.execute;
                    dbLogEvent(orderId, "status_changed", "Order status changed to ${newStatus}", "admin");
                    if (newStatus == "shipped" or newStatus == "delivered") {
                        let payload = Json.obj(
                            ("orderId",      Json.int64(ord#id)) ::
                            ("orderNumber",  Json.str(ord#orderNumber)) ::
                            ("email",        Json.str(ord#customerEmail)) ::
                            ("customerName", Json.str(ord#shippingName)) ::
                            ("status",       Json.str(newStatus)) ::
                            Nil
                        );
                        let _ = JobQueue.dispatchUnique("order:${ord#id}:status:${newStatus}", "order.status_email", payload);
                        ()
                    } else ();
                    dbFindOrderById(orderId)
            }
        });
        Option.forEach(o -> { let _ = PubSub.publish("orders.events", "order.status:${o#orderNumber}:${o#status}"); () }, updatedOpt);
        updatedOpt
    }

    pub def dbCreateFulfillment(
        orderId: Int64,
        carrier: String,
        trackingNumber: String,
        qtyOpt: Option[Int32],
        actor: String
    ): Result[FulfillError, (Order, Fulfillment)] \ {Db, DbError, JobQueue, PubSub} = {
        let res = Db.transactionResult(() -> {
            match dbFindOrderById(orderId) {
                case None => Err(FulfillError.OrderNotFound(orderId))
                case Some(ord) if ord#fulfillmentStatus == "cancelled" => Err(FulfillError.OrderCancelled)
                case Some(ord) =>
                    let items = dbListOrderItems(orderId);
                    let totalQty = List.foldLeft((a, it) -> a + it#quantity, 0, items);
                    let alreadyFul = List.foldLeft((a, it) -> a + it#fulfilledQuantity, 0, items);
                    let remaining = totalQty - alreadyFul;
                    if (remaining <= 0)
                        Err(FulfillError.AlreadyFulfilled)
                    else {
                        let toShip = match qtyOpt {
                            case Some(q) if q <= 0 => 0
                            case Some(q)           => Int32.min(remaining, q)
                            case None              => remaining
                        };
                        if (toShip <= 0)
                            Err(FulfillError.InvalidFulfillment("Fulfillment quantity must be positive"))
                        else {
                            def allocate(remItems: List[OrderItem], left: Int32): Unit \ {Db, DbError} =
                                if (left <= 0) ()
                                else match remItems {
                                    case Nil => ()
                                    case it :: rest =>
                                        let need = it#quantity - it#fulfilledQuantity;
                                        let take = Int32.min(need, left);
                                        if (take > 0) {
                                            let _ = Db.execute(
                                                "UPDATE order_items SET fulfilled_quantity = fulfilled_quantity + ? WHERE id = ?",
                                                SqlValue.int(take) :: SqlValue.int64(it#id) :: Nil
                                            );
                                            let _ = Db.execute(
                                                "UPDATE product_variants SET committed = MAX(0, committed - ?) WHERE id = ?",
                                                SqlValue.int(take) :: SqlValue.int64(it#variantId) :: Nil
                                            );
                                            ()
                                        } else ();
                                        allocate(rest, left - take)
                                };
                            allocate(items, toShip);

                            let fulId = Insert.table("fulfillments")
                                |> Insert.set("order_id", orderId)
                                |> Insert.set("carrier", carrier)
                                |> Insert.set("tracking_number", trackingNumber)
                                |> Insert.set("status", "success")
                                |> Insert.set("item_count", toShip)
                                |> Insert.insertAndGetId;

                            let isFull = alreadyFul + toShip >= totalQty;
                            let nextFulStatus = if (isFull) "fulfilled" else "partially_fulfilled";
                            let nextLegacy = if (isFull) "shipped" else ord#status;
                            let _ = Update.table("orders")
                                |> Update.set("fulfillment_status", nextFulStatus)
                                |> Update.set("status", nextLegacy)
                                |> Update.whereEq("id", orderId)
                                |> Update.execute;

                            dbLogEvent(orderId, "fulfillment", "Fulfilled ${toShip} unit(s) via ${carrier} (Tracking: ${trackingNumber})", actor);

                            let emailPayload = Json.obj(
                                ("orderId",        Json.int64(ord#id)) ::
                                ("orderNumber",    Json.str(ord#orderNumber)) ::
                                ("email",          Json.str(ord#customerEmail)) ::
                                ("customerName",   Json.str(ord#shippingName)) ::
                                ("carrier",        Json.str(carrier)) ::
                                ("trackingNumber", Json.str(trackingNumber)) ::
                                Nil
                            );
                            let _ = JobQueue.dispatch("order.fulfillment_email", emailPayload);

                            match (dbFindOrderById(orderId), dbFindFulfillmentById(fulId)) {
                                case (Some(updOrd), Some(ful)) =>
                                    dbEnqueueWebhooksForTopic("orders/fulfilled", Json.obj(
                                        ("order", Domain.orderToJson(updOrd)) ::
                                        ("fulfillment", Domain.fulfillmentToJson(ful)) ::
                                        Nil
                                    ));
                                    Ok((updOrd, ful))
                                case _ => Err(FulfillError.OrderNotFound(orderId))
                            }
                        }
                    }
            }
        });
        match res {
            case Ok((o, f)) =>
                let _ = PubSub.publish("orders.events", "order.fulfilled:${o#orderNumber}:${f#trackingNumber}");
                Ok((o, f))
            case Err(e) => Err(e)
        }
    }

    def decodeFulfillment(r: Row): Fulfillment \ DbError = {
        id = Row.requireInt64("id", r), orderId = Row.requireInt64("order_id", r),
        carrier = Row.requireString("carrier", r), trackingNumber = Row.requireString("tracking_number", r),
        status = Row.requireString("status", r), itemCount = Row.requireInt("item_count", r),
        createdAt = Row.requireString("created_at", r)
    }

    def dbFindFulfillmentById(fid: Int64): Option[Fulfillment] \ {Db, DbError} =
        Query.table("fulfillments")
            |> Query.columns("id" :: "order_id" :: "carrier" :: "tracking_number" :: "status" :: "item_count" :: "created_at" :: Nil)
            |> Query.whereEq("id", fid)
            |> Query.fetchOneWith(decodeFulfillment)

    def dbListFulfillments(orderId: Int64): List[Fulfillment] \ {Db, DbError} =
        Query.table("fulfillments")
            |> Query.columns("id" :: "order_id" :: "carrier" :: "tracking_number" :: "status" :: "item_count" :: "created_at" :: Nil)
            |> Query.whereEq("order_id", orderId)
            |> Query.orderByDesc("id")
            |> Query.fetchAllWith(decodeFulfillment)

    pub def dbCreateRefund(
        orderId: Int64,
        amountCents: Int64,
        restockType: String,
        reason: String,
        actor: String
    ): Result[RefundError, (Order, Refund)] \ {Db, DbError, PaymentGateway, JobQueue, PubSub, Metrics} = {
        let res = Db.transactionResult(() -> {
            match dbFindOrderById(orderId) {
                case None => Err(RefundError.OrderNotFound(orderId))
                case Some(ord) =>
                    match Domain.nextFinancialStatus(ord#totalCents, ord#refundedCents, amountCents) {
                        case Err(_) if amountCents <= 0i64 => Err(RefundError.InvalidAmount("Refund amount must be positive"))
                        case Err(_) if ord#refundedCents >= ord#totalCents => Err(RefundError.AlreadyRefunded)
                        case Err(_) => Err(RefundError.ExceedsRefundableBalance(ord#totalCents - ord#refundedCents))
                        case Ok(nextFin) =>
                            let origRef = dbListPaymentTransactions(orderId)
                                |> List.head
                                |> Option.map(t -> t#gatewayRef)
                                |> Option.getWithDefault("order_${orderId}");
                            let gwRef = match PaymentGateway.refund(origRef, amountCents, reason) {
                                case Ok(pr) => pr#gatewayRef
                                case Err(_) => "manual_refund_${orderId}"
                            };
                            let loc = dbDefaultLocationName();
                            if (restockType == "cancel" or restockType == "return") {
                                let items = dbListOrderItems(orderId);
                                List.forEach(it -> {
                                    let restockQty = Domain.restockDelta(restockType, it#quantity - it#refundedQuantity);
                                    if (restockQty > 0) {
                                        let _ = Db.execute(
                                            "UPDATE product_variants SET stock = stock + ?, committed = MAX(0, committed - ?) WHERE id = ?",
                                            SqlValue.int(restockQty) :: SqlValue.int(restockQty) :: SqlValue.int64(it#variantId) :: Nil
                                        );
                                        let _ = Db.execute(
                                            "UPDATE order_items SET refunded_quantity = refunded_quantity + ? WHERE id = ?",
                                            SqlValue.int(restockQty) :: SqlValue.int64(it#id) :: Nil
                                        );
                                        let newQty = Query.table("product_variants") |> Query.columns("stock" :: Nil)
                                            |> Query.whereEq("id", it#variantId) |> Query.fetchOneWith(Row.requireInt("stock")) |> Option.getWithDefault(0);
                                        let _ = Insert.table("inventory_adjustments")
                                            |> Insert.set("variant_id", it#variantId)
                                            |> Insert.set("location_name", loc)
                                            |> Insert.set("delta", restockQty)
                                            |> Insert.set("new_qty", newQty)
                                            |> Insert.set("reason", restockType)
                                            |> Insert.set("note", "Restocked from refund on ${ord#orderNumber}")
                                            |> Insert.execute;
                                        dbSyncProductDefaultStock(it#productId)
                                    } else ()
                                }, items)
                            } else ();

                            let refId = Insert.table("refunds")
                                |> Insert.set("order_id", orderId)
                                |> Insert.set("amount_cents", amountCents)
                                |> Insert.set("restock_type", restockType)
                                |> Insert.set("reason", reason)
                                |> Insert.insertAndGetId;

                            let _ = Update.table("orders")
                                |> Update.set("refunded_cents", ord#refundedCents + amountCents)
                                |> Update.set("financial_status", nextFin)
                                |> Update.whereEq("id", orderId)
                                |> Update.execute;

                            dbInsertPaymentTx(orderId, "refund", "gateway", gwRef, amountCents, ord#currencyCode, "succeeded", "");
                            let sym = Money.currencySymbolFor(ord#currencyCode);
                            dbLogEvent(orderId, "refund", "Refunded ${Money.formatCentsIn(sym, amountCents)} (${restockType}): ${reason}", actor);

                            let emailPayload = Json.obj(
                                ("orderId",       Json.int64(ord#id)) ::
                                ("orderNumber",   Json.str(ord#orderNumber)) ::
                                ("email",         Json.str(ord#customerEmail)) ::
                                ("customerName",  Json.str(ord#shippingName)) ::
                                ("amountDisplay", Json.str(Money.formatCentsIn(sym, amountCents))) ::
                                ("reason",        Json.str(reason)) ::
                                Nil
                            );
                            let _ = JobQueue.dispatch("order.refund_email", emailPayload);

                            match (dbFindOrderById(orderId), dbFindRefundById(refId)) {
                                case (Some(updOrd), Some(refRec)) =>
                                    dbEnqueueWebhooksForTopic("refunds/create", Json.obj(
                                        ("order", Domain.orderToJson(updOrd)) ::
                                        ("refund", Domain.refundToJson(refRec)) ::
                                        Nil
                                    ));
                                    Ok((updOrd, refRec))
                                case _ => Err(RefundError.OrderNotFound(orderId))
                            }
                    }
            }
        });
        match res {
            case Ok((o, r)) =>
                Metrics.inc("shop_refunds_total", ("restock_type", r#restockType) :: Nil);
                let _ = PubSub.publish("orders.events", "order.refunded:${o#orderNumber}:${r#amountCents}");
                Ok((o, r))
            case Err(e) => Err(e)
        }
    }

    def decodeRefund(r: Row): Refund \ DbError = {
        id = Row.requireInt64("id", r), orderId = Row.requireInt64("order_id", r),
        amountCents = Row.requireInt64("amount_cents", r), restockType = Row.requireString("restock_type", r),
        reason = Row.requireString("reason", r), createdAt = Row.requireString("created_at", r)
    }

    def dbFindRefundById(rid: Int64): Option[Refund] \ {Db, DbError} =
        Query.table("refunds")
            |> Query.columns("id" :: "order_id" :: "amount_cents" :: "restock_type" :: "reason" :: "created_at" :: Nil)
            |> Query.whereEq("id", rid)
            |> Query.fetchOneWith(decodeRefund)

    def dbListRefunds(orderId: Int64): List[Refund] \ {Db, DbError} =
        Query.table("refunds")
            |> Query.columns("id" :: "order_id" :: "amount_cents" :: "restock_type" :: "reason" :: "created_at" :: Nil)
            |> Query.whereEq("order_id", orderId)
            |> Query.orderByDesc("id")
            |> Query.fetchAllWith(decodeRefund)

    pub def dbCancelOrder(orderId: Int64, restock: Bool, reason: String, actor: String): Result[String, Order] \ {Db, DbError, JobQueue, PubSub} =
        Db.transactionResult(() -> {
            match dbFindOrderById(orderId) {
                case None => Err("Order #${orderId} not found")
                case Some(ord) if ord#fulfillmentStatus == "fulfilled" => Err("Cannot cancel an already fulfilled order")
                case Some(ord) =>
                    let loc = dbDefaultLocationName();
                    if (restock) {
                        let items = dbListOrderItems(orderId);
                        List.forEach(it -> {
                            let unfulfilled = Int32.max(0, it#quantity - it#fulfilledQuantity);
                            if (unfulfilled > 0) {
                                let _ = Db.execute(
                                    "UPDATE product_variants SET stock = stock + ?, committed = MAX(0, committed - ?) WHERE id = ?",
                                    SqlValue.int(unfulfilled) :: SqlValue.int(unfulfilled) :: SqlValue.int64(it#variantId) :: Nil
                                );
                                let newQty = Query.table("product_variants") |> Query.columns("stock" :: Nil)
                                    |> Query.whereEq("id", it#variantId) |> Query.fetchOneWith(Row.requireInt("stock")) |> Option.getWithDefault(0);
                                let _ = Insert.table("inventory_adjustments")
                                    |> Insert.set("variant_id", it#variantId)
                                    |> Insert.set("location_name", loc)
                                    |> Insert.set("delta", unfulfilled)
                                    |> Insert.set("new_qty", newQty)
                                    |> Insert.set("reason", "cancel")
                                    |> Insert.set("note", "Order ${ord#orderNumber} cancelled")
                                    |> Insert.execute;
                                dbSyncProductDefaultStock(it#productId)
                            } else ()
                        }, items)
                    } else ();
                    let _ = Update.table("orders")
                        |> Update.set("fulfillment_status", "cancelled")
                        |> Update.set("financial_status", "voided")
                        |> Update.whereEq("id", orderId)
                        |> Update.execute;
                    dbLogEvent(orderId, "cancelled", "Order cancelled (${if (restock) "restocked" else "no restock"}): ${reason}", actor);
                    match dbFindOrderById(orderId) {
                        case Some(upd) =>
                            dbEnqueueWebhooksForTopic("orders/cancelled", Domain.orderToJson(upd));
                            let _ = PubSub.publish("orders.events", "order.cancelled:${upd#orderNumber}");
                            Ok(upd)
                        case None => Err("Order #${orderId} reload failed")
                    }
            }
        })

    def dbAddOrderNote(orderId: Int64, note: String, actor: String): Option[Order] \ {Db, DbError} =
        Db.transaction(() -> {
            match dbFindOrderById(orderId) {
                case None => None
                case Some(_) =>
                    let _ = Update.table("orders")
                        |> Update.set("internal_note", note)
                        |> Update.whereEq("id", orderId)
                        |> Update.execute;
                    dbLogEvent(orderId, "note", note, actor);
                    dbFindOrderById(orderId)
            }
        })

    def dbListOrderEvents(orderId: Int64): List[OrderEvent] \ {Db, DbError} =
        Query.table("order_events")
            |> Query.columns("id" :: "order_id" :: "event_type" :: "message" :: "actor" :: "created_at" :: Nil)
            |> Query.whereEq("order_id", orderId)
            |> Query.orderByDesc("id")
            |> Query.fetchAllWith(r -> {
                id = Row.requireInt64("id", r), orderId = Row.requireInt64("order_id", r),
                eventType = Row.requireString("event_type", r), message = Row.requireString("message", r),
                actor = Row.requireString("actor", r), createdAt = Row.requireString("created_at", r)
            })

    def dbProductTaxClass(pid: Int64): String \ {Db, DbError} =
        Query.table("products")
            |> Query.columns("tax_class" :: Nil)
            |> Query.whereEq("id", pid)
            |> Query.fetchOneWith(Row.requireString("tax_class"))
            |> Option.getWithDefault("taxable")

    def dbRecalculateEditedOrder(oid: Int64): Option[Order] \ {Db, DbError} =
        match dbFindOrderById(oid) {
            case None => None
            case Some(o) =>
                let items = dbListOrderItems(oid);
                let newSub = List.foldLeft((acc, it) -> acc + it#lineTotalCents, 0i64, items);
                let newTot = Int64.max(0i64, newSub - o#discountCents + o#shippingCents + o#taxCents - o#giftCardCents);
                let _ = Update.table("orders")
                    |> Update.set("subtotal_cents", newSub)
                    |> Update.set("total_cents", newTot)
                    |> Update.whereEq("id", oid)
                    |> Update.execute;
                dbFindOrderById(oid)
        }

    def dbEditOrderAddItem(
        oid: Int64, pid: Int64, vid: Int64, vt: String, sku: String, pnm: String, uc: Int64, qty: Int32, actor: String
    ): Result[String, Order] \ {Db, DbError} =
        Db.transaction(() -> {
            match dbFindOrderById(oid) {
                case None => Err("Order #${oid} not found")
                case Some(o) if o#fulfillmentStatus == "fulfilled" or o#fulfillmentStatus == "cancelled" =>
                    Err("Cannot edit a fulfilled or cancelled order")
                case Some(_) =>
                    let q = Int32.max(1, qty);
                    let lineTot = uc * Int32.toInt64(q);
                    let _ = Insert.table("order_items")
                        |> Insert.set("order_id", oid)
                        |> Insert.set("product_id", pid)
                        |> Insert.set("variant_id", vid)
                        |> Insert.set("variant_title", vt)
                        |> Insert.set("sku", sku)
                        |> Insert.set("product_name", pnm)
                        |> Insert.set("unit_cents", uc)
                        |> Insert.set("quantity", q)
                        |> Insert.set("line_total_cents", lineTot)
                        |> Insert.execute;
                    let _ = Db.execute("UPDATE product_variants SET stock = MAX(0, stock - ?) WHERE id = ?", SqlValue.int(q) :: SqlValue.int64(vid) :: Nil);
                    dbLogEvent(oid, "order_edited", "Added ${q}x ${pnm} (${sku}) to order", actor);
                    match dbRecalculateEditedOrder(oid) {
                        case Some(upd) => Ok(upd)
                        case None      => Err("Order reload failed")
                    }
            }
        })

    def dbEditOrderUpdateItemQty(oid: Int64, itemId: Int64, newQty: Int32, actor: String): Result[String, Order] \ {Db, DbError} =
        Db.transaction(() -> {
            match dbFindOrderById(oid) {
                case None => Err("Order #${oid} not found")
                case Some(o) if o#fulfillmentStatus == "fulfilled" or o#fulfillmentStatus == "cancelled" =>
                    Err("Cannot edit a fulfilled or cancelled order")
                case Some(_) =>
                    let items = dbListOrderItems(oid);
                    match List.find(it -> it#id == itemId, items) {
                        case None => Err("Order line #${itemId} not found")
                        case Some(it) =>
                            let q = Int32.max(1, newQty);
                            let delta = q - it#quantity;
                            let newLineTot = it#unitCents * Int32.toInt64(q);
                            let _ = Update.table("order_items")
                                |> Update.set("quantity", q)
                                |> Update.set("line_total_cents", newLineTot)
                                |> Update.whereEq("id", itemId)
                                |> Update.execute;
                            if (delta != 0) {
                                let _ = Db.execute("UPDATE product_variants SET stock = MAX(0, stock - ?) WHERE id = ?", SqlValue.int(delta) :: SqlValue.int64(it#variantId) :: Nil);
                                ()
                            } else ();
                            dbLogEvent(oid, "order_edited", "Updated ${it#productName} qty ${it#quantity} -> ${q}", actor);
                            match dbRecalculateEditedOrder(oid) {
                                case Some(upd) => Ok(upd)
                                case None      => Err("Order reload failed")
                            }
                    }
            }
        })

    def dbEditOrderRemoveItem(oid: Int64, itemId: Int64, actor: String): Result[String, Order] \ {Db, DbError} =
        Db.transaction(() -> {
            match dbFindOrderById(oid) {
                case None => Err("Order #${oid} not found")
                case Some(o) if o#fulfillmentStatus == "fulfilled" or o#fulfillmentStatus == "cancelled" =>
                    Err("Cannot edit a fulfilled or cancelled order")
                case Some(_) =>
                    let items = dbListOrderItems(oid);
                    if (List.length(items) <= 1) Err("Order must retain at least 1 line item (cancel order instead)")
                    else match List.find(it -> it#id == itemId, items) {
                        case None => Err("Order line #${itemId} not found")
                        case Some(it) =>
                            let _ = Delete.table("order_items") |> Delete.whereEq("id", itemId) |> Delete.execute;
                            let _ = Db.execute("UPDATE product_variants SET stock = stock + ? WHERE id = ?", SqlValue.int(it#quantity) :: SqlValue.int64(it#variantId) :: Nil);
                            dbLogEvent(oid, "order_edited", "Removed ${it#quantity}x ${it#productName} from order", actor);
                            match dbRecalculateEditedOrder(oid) {
                                case Some(upd) => Ok(upd)
                                case None      => Err("Order reload failed")
                            }
                    }
            }
        })

    def dbAddOrderTip(oid: Int64, tipCents: Int64): Option[Order] \ {Db, DbError} =
        if (tipCents <= 0i64) dbFindOrderById(oid)
        else match dbFindOrderById(oid) {
            case None => None
            case Some(o) =>
                let _ = Update.table("orders")
                    |> Update.set("total_cents", o#totalCents + tipCents)
                    |> Update.whereEq("id", oid)
                    |> Update.execute;
                let _ = Db.execute(
                    "UPDATE payment_transactions SET amount_cents = amount_cents + ? WHERE order_id = ?",
                    SqlValue.int64(tipCents) :: SqlValue.int64(oid) :: Nil
                );
                dbLogEvent(oid, "tip_added", "Customer added checkout tip of ${Money.formatCents(tipCents)}", o#customerEmail);
                dbFindOrderById(oid)
        }

    def dbCreateRenewalOrder(
        uidOpt: Option[Int64], email: String, pid: Int64, vid: Int64, vt: String,
        sku: String, pnm: String, uc: Int64, qty: Int32, planName: String
    ): Order \ {Db, DbError, Random} = {
        let q = Int32.max(1, qty);
        let sub = uc * Int32.toInt64(q);
        let orderNum = "WE-REN-" + String.toUpperCase(Random.tokenHex(3));
        let accessToken = Random.tokenHex(16);
        let uidVal = match uidOpt { case Some(u) => SqlValue.int64(u) case None => SqlValue.nullVal() };
        let oid = Insert.table("orders")
            |> Insert.set("order_number", orderNum)
            |> Insert.set("user_id", uidVal)
            |> Insert.set("customer_email", email)
            |> Insert.set("access_token", accessToken)
            |> Insert.set("payment_method", "subscription_autopay")
            |> Insert.set("currency_code", "USD")
            |> Insert.set("shipping_name", email)
            |> Insert.set("address", "Subscription Address On File")
            |> Insert.set("city", "Portland")
            |> Insert.set("region", "OR")
            |> Insert.set("postal_code", "97209")
            |> Insert.set("country", "United States")
            |> Insert.set("shipping_method", "standard")
            |> Insert.set("subtotal_cents", sub)
            |> Insert.set("discount_cents", 0i64)
            |> Insert.set("shipping_cents", 0i64)
            |> Insert.set("tax_cents", 0i64)
            |> Insert.set("gift_card_cents", 0i64)
            |> Insert.set("total_cents", sub)
            |> Insert.set("refunded_cents", 0i64)
            |> Insert.set("status", "paid")
            |> Insert.set("financial_status", "paid")
            |> Insert.set("fulfillment_status", "unfulfilled")
            |> Insert.set("customer_note", "Auto-renewal: ${planName}")
            |> Insert.insertAndGetId;
        let _ = Insert.table("order_items")
            |> Insert.set("order_id", oid)
            |> Insert.set("product_id", pid)
            |> Insert.set("variant_id", vid)
            |> Insert.set("variant_title", vt)
            |> Insert.set("sku", sku)
            |> Insert.set("product_name", pnm)
            |> Insert.set("unit_cents", uc)
            |> Insert.set("quantity", q)
            |> Insert.set("line_total_cents", sub)
            |> Insert.execute;
        let _ = Db.execute("UPDATE product_variants SET stock = MAX(0, stock - ?) WHERE id = ?", SqlValue.int(q) :: SqlValue.int64(vid) :: Nil);
        dbLogEvent(oid, "subscription_renewal", "Subscription auto-renewal order generated for '${planName}'", "system");
        match dbFindOrderById(oid) {
            case Some(o) => o
            case None => {
                id = oid, orderNumber = orderNum, userId = uidOpt, customerEmail = email,
                accessToken = accessToken, idempotencyKey = None, paymentMethod = "subscription_autopay",
                currencyCode = "USD", shippingName = email, address = "Subscription Address On File",
                city = "Portland", stateRegion = "OR", postalCode = "97209", country = "United States",
                shippingMethod = "standard", promoCode = None, giftCardCode = None,
                subtotalCents = sub, discountCents = 0i64, shippingCents = 0i64, taxCents = 0i64,
                giftCardCents = 0i64, totalCents = sub, refundedCents = 0i64,
                status = "paid", financialStatus = "paid", fulfillmentStatus = "unfulfilled",
                customerNote = "Auto-renewal: ${planName}", internalNote = "", createdAt = "now"
            }
        }
    }

}
