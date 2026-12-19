pub mod Features.Checkout.OrderStorePure {
    use Features.Catalog.InventoryStore
    use Features.Catalog.ProductExtrasStore
    use Features.Checkout.OrderStore
    use Features.Payments.PaymentGateway
    use Features.Payments.PaymentGateway.PaymentWebhookEventKind
    use Shared.Domain
    use Shared.Domain.{
        FulfillError, Fulfillment, Order, OrderEvent, OrderItem,
        PaymentTransaction, PlaceOrderError, Refund, RefundError
    }
    use Shared.Money
    use weft::Weft.Page
    use weft::Weft.Page.KeysetPage

    ///
    /// 100% pure region-scoped stateful in-memory `OrderStore` handler for zero-DB, zero-IO vertical-slice unit tests.
    ///
    pub def runPure(
        seedOrders: List[Order],
        seedItems: List[OrderItem],
        f: Unit -> a \ ef
    ): a \ (ef - OrderStore) + {PaymentGateway, ProductExtrasStore, InventoryStore} =
        region rc {
            let ordersRef = Ref.fresh(rc, seedOrders);
            let itemsRef = Ref.fresh(rc, seedItems);
            let txRef = Ref.fresh(rc, Nil);
            let fulsRef = Ref.fresh(rc, Nil);
            let refsRef = Ref.fresh(rc, Nil);
            let eventsRef = Ref.fresh(rc, Nil);

            let nextOrderId = Ref.fresh(rc, Int32.toInt64(List.length(seedOrders)) + 1i64);
            let nextItemId = Ref.fresh(rc, Int32.toInt64(List.length(seedItems)) + 1i64);
            let nextTxId = Ref.fresh(rc, 1i64);
            let nextFulId = Ref.fresh(rc, 1i64);
            let nextRefId = Ref.fresh(rc, 1i64);
            let nextEvId = Ref.fresh(rc, 1i64);

            def pushEvent(oid: Int64, et: String, msg: String, actor: String): Unit \ {Read[rc], Write[rc]} = {
                let eid = Ref.get(nextEvId);
                Ref.put(eid + 1i64, nextEvId);
                let ev: OrderEvent = { id = eid, orderId = oid, eventType = et, message = msg, actor = actor, createdAt = "2026-01-01" };
                Ref.transform(xs -> ev :: xs, eventsRef)
            };

            def pushTx(oid: Int64, kind: String, gw: String, gwRef: String, amt: Int64, cur: String, st: String, err: String): Unit \ {Read[rc], Write[rc]} = {
                let tid = Ref.get(nextTxId);
                Ref.put(tid + 1i64, nextTxId);
                let tx: PaymentTransaction = {
                    id = tid, orderId = oid, kind = kind, gateway = gw, gatewayRef = gwRef,
                    amountCents = amt, currencyCode = cur, status = st, errorMessage = err, createdAt = "2026-01-01"
                };
                Ref.transform(xs -> tx :: xs, txRef)
            };

            run {
                f()
            } with handler OrderStore {
                def placeOrderAtomic(userOpt, _ownerKey, input, promoOpt, gcOpt, settings, shippingRates, taxRules, lines, k) = {
                    // Idempotency check
                    let existingByKey = match input#idempotencyKey {
                        case Some(ik) => List.find(o -> o#idempotencyKey == Some(ik), Ref.get(ordersRef))
                        case None     => None
                    };
                    match existingByKey {
                        case Some(existing) => k(Ok(existing))
                        case None =>
                            if (List.isEmpty(lines))
                                k(Err(PlaceOrderError.EmptyCart))
                            else {
                                let oosOpt = List.find(l -> {
                                    let liveStock = InventoryStore.findVariantById(l#variantId)
                                        |> Option.map(v -> v#stock)
                                        |> Option.getWithDefault(l#stock);
                                    not ProductExtrasStore.getProductMeta(l#productId)#allowBackorders and liveStock < l#quantity
                                }, lines);
                                match oosOpt {
                                    case Some(l) => k(Err(PlaceOrderError.InsufficientStock("${l#name} (${l#variantTitle})", l#quantity)))
                                    case None =>
                                let sum = Domain.summarizeCheckoutWithTaxClasses(
                                    lines, promoOpt, Nil, input#shippingMethod, input#country, input#stateRegion,
                                    gcOpt, settings#freeShipThresholdCents, shippingRates, taxRules, input#customerNote,
                                    pid -> ProductExtrasStore.getProductMeta(pid)#taxClass
                                );
                                let email = match userOpt {
                                    case Some(u) => if (String.isEmpty(String.trim(input#customerEmail))) u#email else String.trim(input#customerEmail)
                                    case None    => String.trim(input#customerEmail)
                                };
                                let chargeRes = PaymentGateway.charge(
                                    sum#totalCents, settings#currencyCode, input#paymentMethod,
                                    input#paymentToken, input#idempotencyKey, "Order for ${email}"
                                );
                                match chargeRes {
                                    case Err(reason) => k(Err(PlaceOrderError.PaymentDeclined(reason)))
                                    case Ok(pay) =>
                                        let oid = Ref.get(nextOrderId);
                                        Ref.put(oid + 1i64, nextOrderId);
                                        let orderNum = "WE-PURE-${oid}";
                                        let accessTok = "tok-pure-${oid}";
                                        let finStatus =
                                            if (pay#status == "succeeded") "paid"
                                            else if (pay#status == "authorized") "authorized"
                                            else "pending";
                                        let ord: Order = {
                                            id = oid, orderNumber = orderNum,
                                            userId = Option.map(u -> u#id, userOpt),
                                            customerEmail = email,
                                            accessToken = accessTok,
                                            idempotencyKey = input#idempotencyKey,
                                            paymentMethod = input#paymentMethod,
                                            currencyCode = settings#currencyCode,
                                            shippingName = input#shippingName, address = input#address,
                                            city = input#city, stateRegion = input#stateRegion,
                                            postalCode = input#postalCode, country = input#country,
                                            shippingMethod = input#shippingMethod,
                                            promoCode = Option.map(p -> p#code, promoOpt),
                                            giftCardCode = sum#giftCardCode,
                                            subtotalCents = sum#subtotalCents, discountCents = sum#discountCents,
                                            shippingCents = sum#shippingCents, taxCents = sum#taxCents,
                                            giftCardCents = sum#giftCardCents, totalCents = sum#totalCents,
                                            refundedCents = 0i64,
                                            status = if (finStatus == "paid") "paid" else "pending",
                                            financialStatus = finStatus, fulfillmentStatus = "unfulfilled",
                                            customerNote = input#customerNote, internalNote = "", createdAt = "2026-01-01"
                                        };
                                        Ref.transform(xs -> ord :: xs, ordersRef);
                                        List.forEach(line -> {
                                            let iid = Ref.get(nextItemId);
                                            Ref.put(iid + 1i64, nextItemId);
                                            let displayVarTitle = if (String.isEmpty(line#modifiersSummary)) line#variantTitle
                                                else "${line#variantTitle} [${line#modifiersSummary}]";
                                            let it: OrderItem = {
                                                id = iid, orderId = oid, productId = line#productId,
                                                variantId = line#variantId, variantTitle = displayVarTitle,
                                                sku = line#sku, productName = line#name, unitCents = line#unitCents,
                                                quantity = line#quantity, fulfilledQuantity = 0, refundedQuantity = 0,
                                                lineTotalCents = line#lineTotalCents
                                            };
                                            Ref.transform(xs -> List.append(xs, it :: Nil), itemsRef)
                                        }, lines);
                                        pushTx(oid, pay#kind, pay#gateway, pay#gatewayRef, sum#totalCents, settings#currencyCode, pay#status, "");
                                        pushEvent(oid, "order_placed", "Order ${orderNum} placed (${finStatus})", email);
                                        k(Ok(ord))
                                }
                                }
                            }
                    }
                }
                def findOrderById(oid, k) = k(List.find(o -> o#id == oid, Ref.get(ordersRef)))
                def findOrderByToken(tok, k) = k(List.find(o -> o#accessToken == tok, Ref.get(ordersRef)))
                def findOrderByNumberAndEmail(num, email, k) = {
                    let n = String.toUpperCase(String.trim(num));
                    let e = String.toLowerCase(String.trim(email));
                    k(List.find(o -> String.toUpperCase(o#orderNumber) == n and String.toLowerCase(o#customerEmail) == e, Ref.get(ordersRef)))
                }
                def listOrderItems(oid, k) = k(List.filter(it -> it#orderId == oid, Ref.get(itemsRef)))
                def listOrdersForUser(uid, k) = k(List.filter(o -> o#userId == Some(uid), Ref.get(ordersRef)))
                def listAllOrders(k) = k(Ref.get(ordersRef))
                def listOrdersKeyset(afterId, perPage, k) = {
                    let limit = Int32.max(1, Int32.min(100, perPage));
                    let sorted = Ref.get(ordersRef) |> List.sortWith((a, b) -> b#id <=> a#id);
                    let filtered = match afterId {
                        case Some(aid) => List.filter(o -> o#id < aid, sorted)
                        case None      => sorted
                    };
                    let hasMore = List.length(filtered) > limit;
                    let pageItems = List.take(limit, filtered);
                    let nextCur = if (hasMore) List.last(pageItems) |> Option.map(o -> "${o#id}") else None;
                    k(Page.keyset(pageItems, limit, hasMore, nextCur))
                }
                def listPaymentTransactions(oid, k) = k(List.filter(t -> t#orderId == oid, Ref.get(txRef)))
                def captureOrderPayment(oid, actor, k) = {
                    match List.find(o -> o#id == oid, Ref.get(ordersRef)) {
                        case None => k(Err("Order #${oid} not found"))
                        case Some(o) if o#financialStatus == "paid" => k(Err("Order is already paid"))
                        case Some(o) =>
                            let origRef = Ref.get(txRef)
                                |> List.find(t -> t#orderId == oid)
                                |> Option.map(t -> t#gatewayRef)
                                |> Option.getWithDefault("pi_manual_${oid}");
                            match PaymentGateway.capture(origRef, o#totalCents) {
                                case Err(e) => k(Err(e))
                                case Ok(cap) =>
                                    let upd = { financialStatus = "paid", status = if (o#status == "pending") "paid" else o#status | o };
                                    Ref.transform(xs -> List.map(x -> if (x#id == oid) upd else x, xs), ordersRef);
                                    pushTx(oid, "capture", cap#gateway, cap#gatewayRef, o#totalCents, o#currencyCode, "succeeded", "");
                                    pushEvent(oid, "payment_captured", "Payment captured (${Money.formatCents(o#totalCents)})", actor);
                                    k(Ok(upd))
                            }
                    }
                }
                def processPaymentWebhook(provider, rawPayload, headers, k) = {
                    match PaymentGateway.verifyAndParseWebhook(provider, rawPayload, headers) {
                        case Err(e) => k(Err(e))
                        case Ok(ev) =>
                            let targetIdOpt = match ev#orderId {
                                case Some(oid) => Some(oid)
                                case None =>
                                    Ref.get(txRef) |> List.find(t -> t#gatewayRef == ev#gatewayRef) |> Option.map(t -> t#orderId)
                            };
                            let applied = match targetIdOpt |> Option.flatMap(oid -> List.find(o -> o#id == oid, Ref.get(ordersRef))) {
                                case None => false
                                case Some(o) =>
                                    match ev#kind {
                                        case PaymentWebhookEventKind.PaymentSucceeded =>
                                            let upd = { financialStatus = "paid", status = if (o#status == "pending") "paid" else o#status | o };
                                            Ref.transform(xs -> List.map(x -> if (x#id == o#id) upd else x, xs), ordersRef);
                                            pushTx(o#id, "capture", ev#provider, ev#gatewayRef, if (ev#amountCents > 0i64) ev#amountCents else o#totalCents, o#currencyCode, "succeeded", "");
                                            pushEvent(o#id, "webhook_payment", "Payment confirmed via ${ev#provider} (${ev#gatewayRef})", ev#provider);
                                            true
                                        case PaymentWebhookEventKind.PaymentAuthorized =>
                                            let upd = { financialStatus = "authorized" | o };
                                            Ref.transform(xs -> List.map(x -> if (x#id == o#id) upd else x, xs), ordersRef);
                                            pushTx(o#id, "authorization", ev#provider, ev#gatewayRef, if (ev#amountCents > 0i64) ev#amountCents else o#totalCents, o#currencyCode, "authorized", "");
                                            pushEvent(o#id, "webhook_payment", "Payment authorized via ${ev#provider} (${ev#gatewayRef})", ev#provider);
                                            true
                                        case PaymentWebhookEventKind.PaymentFailed =>
                                            let upd = { financialStatus = "voided" | o };
                                            Ref.transform(xs -> List.map(x -> if (x#id == o#id) upd else x, xs), ordersRef);
                                            pushTx(o#id, "sale", ev#provider, ev#gatewayRef, ev#amountCents, o#currencyCode, "failed", "Payment failed (${ev#provider})");
                                            pushEvent(o#id, "webhook_payment", "Payment failed via ${ev#provider} (${ev#gatewayRef})", ev#provider);
                                            true
                                        case PaymentWebhookEventKind.PaymentRefunded =>
                                            let refAmt = if (ev#amountCents > 0i64) ev#amountCents else o#totalCents;
                                            let nextRef = Int64.min(o#totalCents, o#refundedCents + refAmt);
                                            let nextFin = if (nextRef >= o#totalCents) "refunded" else "partially_refunded";
                                            let upd = { refundedCents = nextRef, financialStatus = nextFin | o };
                                            Ref.transform(xs -> List.map(x -> if (x#id == o#id) upd else x, xs), ordersRef);
                                            pushTx(o#id, "refund", ev#provider, ev#gatewayRef, refAmt, o#currencyCode, "succeeded", "");
                                            true
                                        case PaymentWebhookEventKind.UnknownEvent(_) => false
                                    }
                            };
                            k(Ok({ provider = ev#provider, eventType = ev#eventType, applied = applied }))
                    }
                }
                def updateOrderStatus(oid, newStatus, k) = {
                    let found = List.find(o -> o#id == oid, Ref.get(ordersRef));
                    match found {
                        case None => k(None)
                        case Some(o) =>
                            let fulStatus = match newStatus {
                                case "shipped"   => "fulfilled"
                                case "delivered" => "fulfilled"
                                case "processing" => "in_progress"
                                case _           => o#fulfillmentStatus
                            };
                            let upd = { status = newStatus, fulfillmentStatus = fulStatus | o };
                            Ref.transform(xs -> List.map(x -> if (x#id == oid) upd else x, xs), ordersRef);
                            pushEvent(oid, "status_changed", "Status updated to ${newStatus}", "admin");
                            k(Some(upd))
                    }
                }
                def createFulfillment(oid, carrier, tracking, qtyOpt, actor, k) = {
                    match List.find(o -> o#id == oid, Ref.get(ordersRef)) {
                        case None => k(Err(FulfillError.OrderNotFound(oid)))
                        case Some(o) if o#fulfillmentStatus == "cancelled" => k(Err(FulfillError.OrderCancelled))
                        case Some(o) =>
                            let items = List.filter(it -> it#orderId == oid, Ref.get(itemsRef));
                            let totalQty = List.foldLeft((a, it) -> a + it#quantity, 0, items);
                            let alreadyFul = List.foldLeft((a, it) -> a + it#fulfilledQuantity, 0, items);
                            let remaining = totalQty - alreadyFul;
                            if (remaining <= 0)
                                k(Err(FulfillError.AlreadyFulfilled))
                            else {
                                let toShip = match qtyOpt {
                                    case Some(q) if q > 0 => Int32.min(remaining, q)
                                    case _                => remaining
                                };
                                let fid = Ref.get(nextFulId);
                                Ref.put(fid + 1i64, nextFulId);
                                let ful: Fulfillment = {
                                    id = fid, orderId = oid, carrier = carrier, trackingNumber = tracking,
                                    status = "success", itemCount = toShip, createdAt = "2026-01-01"
                                };
                                Ref.transform(xs -> ful :: xs, fulsRef);
                                let remRef = Ref.fresh(rc, toShip);
                                Ref.transform(xs -> List.map(it -> {
                                    if (it#orderId != oid) it
                                    else {
                                        let need = it#quantity - it#fulfilledQuantity;
                                        let give = Int32.min(need, Ref.get(remRef));
                                        Ref.put(Ref.get(remRef) - give, remRef);
                                        { fulfilledQuantity = it#fulfilledQuantity + give | it }
                                    }
                                }, xs), itemsRef);
                                let isFull = alreadyFul + toShip >= totalQty;
                                let nextFul = if (isFull) "fulfilled" else "partially_fulfilled";
                                let upd = { fulfillmentStatus = nextFul, status = if (isFull) "shipped" else o#status | o };
                                Ref.transform(xs -> List.map(x -> if (x#id == oid) upd else x, xs), ordersRef);
                                pushEvent(oid, "fulfillment", "Fulfilled ${toShip} item(s) via ${carrier} (${tracking})", actor);
                                k(Ok((upd, ful)))
                            }
                    }
                }
                def listFulfillments(oid, k) = k(List.filter(x -> x#orderId == oid, Ref.get(fulsRef)))
                def createRefund(oid, amtCents, restockType, reason, actor, k) = {
                    match List.find(o -> o#id == oid, Ref.get(ordersRef)) {
                        case None => k(Err(RefundError.OrderNotFound(oid)))
                        case Some(o) =>
                            match Domain.nextFinancialStatus(o#totalCents, o#refundedCents, amtCents) {
                                case Err(_) if amtCents <= 0i64 => k(Err(RefundError.InvalidAmount("Refund amount must be positive")))
                                case Err(_) if o#refundedCents >= o#totalCents => k(Err(RefundError.AlreadyRefunded))
                                case Err(_) => k(Err(RefundError.ExceedsRefundableBalance(o#totalCents - o#refundedCents)))
                                case Ok(nextFin) =>
                                    let origRef = Ref.get(txRef) |> List.find(t -> t#orderId == oid) |> Option.map(t -> t#gatewayRef) |> Option.getWithDefault("pi_order_${oid}");
                                    let _ = PaymentGateway.refund(origRef, amtCents, reason);
                                    let rid = Ref.get(nextRefId);
                                    Ref.put(rid + 1i64, nextRefId);
                                    let refRec: Refund = { id = rid, orderId = oid, amountCents = amtCents, restockType = restockType, reason = reason, createdAt = "2026-01-01" };
                                    Ref.transform(xs -> refRec :: xs, refsRef);
                                    let upd = { refundedCents = o#refundedCents + amtCents, financialStatus = nextFin | o };
                                    Ref.transform(xs -> List.map(x -> if (x#id == oid) upd else x, xs), ordersRef);
                                    pushTx(oid, "refund", "sandbox", "re_${rid}", amtCents, o#currencyCode, "succeeded", "");
                                    pushEvent(oid, "refund", "Refunded ${Money.formatCents(amtCents)} (${restockType}): ${reason}", actor);
                                    k(Ok((upd, refRec)))
                            }
                    }
                }
                def listRefunds(oid, k) = k(List.filter(x -> x#orderId == oid, Ref.get(refsRef)))
                def cancelOrder(oid, restock, reason, actor, k) = {
                    match List.find(o -> o#id == oid, Ref.get(ordersRef)) {
                        case None => k(Err("Order #${oid} not found"))
                        case Some(o) if o#fulfillmentStatus == "fulfilled" => k(Err("Cannot cancel a fully fulfilled order"))
                        case Some(o) =>
                            let upd = { fulfillmentStatus = "cancelled", financialStatus = "voided" | o };
                            Ref.transform(xs -> List.map(x -> if (x#id == oid) upd else x, xs), ordersRef);
                            let note = if (restock) "Cancelled & restocked: ${reason}" else "Cancelled: ${reason}";
                            pushEvent(oid, "cancelled", note, actor);
                            k(Ok(upd))
                    }
                }
                def addOrderNote(oid, note, actor, k) = {
                    match List.find(o -> o#id == oid, Ref.get(ordersRef)) {
                        case None => k(None)
                        case Some(o) =>
                            let upd = { internalNote = note | o };
                            Ref.transform(xs -> List.map(x -> if (x#id == oid) upd else x, xs), ordersRef);
                            pushEvent(oid, "note", note, actor);
                            k(Some(upd))
                    }
                }
                def listOrderEvents(oid, k) = k(List.filter(e -> e#orderId == oid, Ref.get(eventsRef)))
                def editOrderAddItem(oid, pid, vid, vt, sku, pnm, uc, qty, actor, k) = {
                    match List.find(o -> o#id == oid, Ref.get(ordersRef)) {
                        case None => k(Err("Order #${oid} not found"))
                        case Some(o) if o#fulfillmentStatus == "fulfilled" or o#fulfillmentStatus == "cancelled" =>
                            k(Err("Cannot edit a fulfilled or cancelled order"))
                        case Some(o) =>
                            let q = Int32.max(1, qty);
                            let iid = Ref.get(nextItemId);
                            Ref.put(iid + 1i64, nextItemId);
                            let lineTot = uc * Int32.toInt64(q);
                            let it: OrderItem = {
                                id = iid, orderId = oid, productId = pid, variantId = vid,
                                variantTitle = vt, sku = sku, productName = pnm, unitCents = uc,
                                quantity = q, fulfilledQuantity = 0, refundedQuantity = 0, lineTotalCents = lineTot
                            };
                            Ref.transform(xs -> List.append(xs, it :: Nil), itemsRef);
                            let _ = InventoryStore.adjustVariantStock(vid, -q, "order_edit", "Main Warehouse", "Order #${oid} edit add");
                            let newSub = o#subtotalCents + lineTot;
                            let newTot = Int64.max(0i64, newSub - o#discountCents + o#shippingCents + o#taxCents - o#giftCardCents);
                            let upd = { subtotalCents = newSub, totalCents = newTot | o };
                            Ref.transform(xs -> List.map(x -> if (x#id == oid) upd else x, xs), ordersRef);
                            pushEvent(oid, "order_edited", "Added ${q}x ${pnm} (${sku}) to order", actor);
                            k(Ok(upd))
                    }
                }
                def editOrderUpdateItemQty(oid, itemId, newQty, actor, k) = {
                    match List.find(o -> o#id == oid, Ref.get(ordersRef)) {
                        case None => k(Err("Order #${oid} not found"))
                        case Some(o) if o#fulfillmentStatus == "fulfilled" or o#fulfillmentStatus == "cancelled" =>
                            k(Err("Cannot edit a fulfilled or cancelled order"))
                        case Some(o) =>
                            match List.find(it -> it#id == itemId and it#orderId == oid, Ref.get(itemsRef)) {
                                case None => k(Err("Order line #${itemId} not found"))
                                case Some(it) =>
                                    let q = Int32.max(1, newQty);
                                    let delta = q - it#quantity;
                                    let newLineTot = it#unitCents * Int32.toInt64(q);
                                    Ref.transform(xs -> List.map(x ->
                                        if (x#id == itemId) { quantity = q, lineTotalCents = newLineTot | x } else x
                                    , xs), itemsRef);
                                    if (delta != 0) {
                                        let _ = InventoryStore.adjustVariantStock(it#variantId, -delta, "order_edit", "Main Warehouse", "Order #${oid} qty edit");
                                        ()
                                    } else ();
                                    let newSub = List.filter(x -> x#orderId == oid, Ref.get(itemsRef))
                                        |> List.foldLeft((acc, x) -> acc + x#lineTotalCents, 0i64);
                                    let newTot = Int64.max(0i64, newSub - o#discountCents + o#shippingCents + o#taxCents - o#giftCardCents);
                                    let upd = { subtotalCents = newSub, totalCents = newTot | o };
                                    Ref.transform(xs -> List.map(x -> if (x#id == oid) upd else x, xs), ordersRef);
                                    pushEvent(oid, "order_edited", "Updated ${it#productName} qty ${it#quantity} -> ${q}", actor);
                                    k(Ok(upd))
                            }
                    }
                }
                def editOrderRemoveItem(oid, itemId, actor, k) = {
                    match List.find(o -> o#id == oid, Ref.get(ordersRef)) {
                        case None => k(Err("Order #${oid} not found"))
                        case Some(o) if o#fulfillmentStatus == "fulfilled" or o#fulfillmentStatus == "cancelled" =>
                            k(Err("Cannot edit a fulfilled or cancelled order"))
                        case Some(o) =>
                            let ordItems = List.filter(x -> x#orderId == oid, Ref.get(itemsRef));
                            if (List.length(ordItems) <= 1) k(Err("Order must retain at least 1 line item (cancel order instead)"))
                            else match List.find(it -> it#id == itemId, ordItems) {
                                case None => k(Err("Order line #${itemId} not found"))
                                case Some(it) =>
                                    Ref.transform(xs -> List.filter(x -> x#id != itemId, xs), itemsRef);
                                    let _ = InventoryStore.adjustVariantStock(it#variantId, it#quantity, "order_edit", "Main Warehouse", "Order #${oid} item removed");
                                    let newSub = List.filter(x -> x#orderId == oid, Ref.get(itemsRef))
                                        |> List.foldLeft((acc, x) -> acc + x#lineTotalCents, 0i64);
                                    let newTot = Int64.max(0i64, newSub - o#discountCents + o#shippingCents + o#taxCents - o#giftCardCents);
                                    let upd = { subtotalCents = newSub, totalCents = newTot | o };
                                    Ref.transform(xs -> List.map(x -> if (x#id == oid) upd else x, xs), ordersRef);
                                    pushEvent(oid, "order_edited", "Removed ${it#quantity}x ${it#productName} from order", actor);
                                    k(Ok(upd))
                            }
                    }
                }
                def addOrderTip(oid, tipCents, k) =
                    if (tipCents <= 0i64) k(List.find(o -> o#id == oid, Ref.get(ordersRef)))
                    else match List.find(o -> o#id == oid, Ref.get(ordersRef)) {
                        case None => k(None)
                        case Some(o) =>
                            let upd = { totalCents = o#totalCents + tipCents | o };
                            Ref.transform(xs -> List.map(x -> if (x#id == oid) upd else x, xs), ordersRef);
                            Ref.transform(xs -> List.map(tx -> if (tx#orderId == oid) { amountCents = tx#amountCents + tipCents | tx } else tx, xs), txRef);
                            pushEvent(oid, "tip_added", "Customer added checkout tip of ${Money.formatCents(tipCents)}", o#customerEmail);
                            k(Some(upd))
                    }
                def createRenewalOrder(uidOpt, email, pid, vid, vt, sku, pnm, uc, qty, planName, k) = {
                    let q = Int32.max(1, qty);
                    let sub = uc * Int32.toInt64(q);
                    let oid = Ref.get(nextOrderId);
                    Ref.put(oid + 1i64, nextOrderId);
                    let iid = Ref.get(nextItemId);
                    Ref.put(iid + 1i64, nextItemId);
                    let orderNum = "WE-REN-${oid}";
                    let o: Order = {
                        id = oid, orderNumber = orderNum, userId = uidOpt, customerEmail = email,
                        accessToken = "ren-tok-${oid}", idempotencyKey = None, paymentMethod = "subscription_autopay",
                        currencyCode = "USD", shippingName = email, address = "Subscription Address On File",
                        city = "Portland", stateRegion = "OR", postalCode = "97209", country = "United States",
                        shippingMethod = "standard", promoCode = None, giftCardCode = None,
                        subtotalCents = sub, discountCents = 0i64, shippingCents = 0i64, taxCents = 0i64,
                        giftCardCents = 0i64, totalCents = sub, refundedCents = 0i64,
                        status = "paid", financialStatus = "paid", fulfillmentStatus = "unfulfilled",
                        customerNote = "Auto-renewal: ${planName}", internalNote = "", createdAt = "2026-02-01"
                    };
                    let it: OrderItem = {
                        id = iid, orderId = oid, productId = pid, variantId = vid,
                        variantTitle = vt, sku = sku, productName = pnm, unitCents = uc,
                        quantity = q, fulfilledQuantity = 0, refundedQuantity = 0, lineTotalCents = sub
                    };
                    Ref.transform(xs -> o :: xs, ordersRef);
                    Ref.transform(xs -> List.append(xs, it :: Nil), itemsRef);
                    let _ = InventoryStore.adjustVariantStock(vid, -q, "subscription_renewal", "Main Warehouse", "Renewal ${orderNum}");
                    pushEvent(oid, "subscription_renewal", "Subscription auto-renewal order generated for '${planName}'", "system");
                    k(o)
                }
            }
        }

}
