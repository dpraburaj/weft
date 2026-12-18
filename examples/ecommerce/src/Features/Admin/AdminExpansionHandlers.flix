pub mod Features.Admin.AdminExpansionHandlers {
    use Features.Admin.AdminExpansionViews
    use Features.Auth.StoreCreditAndSegmentStore
    use Features.Auth.UserStore
    use Features.Catalog.CatalogStore
    use Features.Catalog.InventoryStore
    use Features.Catalog.StoreSettingsStore
    use Features.Catalog.TransferAndMetaStore
    use Features.Checkout.OrderStore
    use Features.Checkout.PostPurchaseStore
    use Features.Checkout.ReturnStore
    use Features.Pricing.SubscriptionStore
    use Features.StoreViews.ContentAndAccessStore
    use Shared.Money
    use weft::Weft.Auth
    use weft::Weft.Cache
    use weft::Weft.Crypto
    use weft::Weft.HtmlDoc
    use weft::Weft.HttpError
    use weft::Weft.Random
    use weft::Weft.Req
    use weft::Weft.Response
    use weft::Weft.Router
    use weft::Weft.Session

    ///
    /// Merchant Operations Admin routes: Abandoned Checkouts, Store Credit, Segments,
    /// Return Variant Exchanges, Pre-Fulfillment Order Editing, Transfers/POs, and Selling Plans/Subscriptions.
    ///
    pub def commerceOpsRoutes(): Router[{Req, HttpError, Auth, Session, Random, Cache, CatalogStore, InventoryStore, StoreSettingsStore, OrderStore, ReturnStore, UserStore, StoreCreditAndSegmentStore, PostPurchaseStore, TransferAndMetaStore, SubscriptionStore}] =
        Router.empty()
            |> Router.get("/abandoned-checkouts", abandonedCheckoutsPage)
            |> Router.post("/abandoned-checkouts/:id/recover", sendAbandonedRecovery)
            |> Router.post("/customers/:id/store-credit", adjustCustomerStoreCredit)
            |> Router.get("/segments", segmentsPage)
            |> Router.post("/segments", createSegment)
            |> Router.post("/segments/:id/delete", deleteSegment)
            |> Router.post("/returns/:id/exchange", processReturnExchange)
            |> Router.get("/orders/:id/edit", orderEditPage)
            |> Router.post("/orders/:id/edit/add", orderEditAddItem)
            |> Router.post("/orders/:id/edit/qty", orderEditUpdateQty)
            |> Router.post("/orders/:id/edit/remove", orderEditRemoveItem)
            |> Router.get("/transfers", transfersPage)
            |> Router.post("/transfers", createTransfer)
            |> Router.post("/transfers/:id/in-transit", markTransferInTransit)
            |> Router.post("/transfers/:id/receive", receiveTransfer)
            |> Router.post("/transfers/:id/cancel", cancelTransfer)
            |> Router.get("/selling-plans", sellingPlansPage)
            |> Router.post("/selling-plans", createSellingPlan)
            |> Router.post("/selling-plans/:id/toggle", toggleSellingPlan)
            |> Router.get("/subscriptions", sellingPlansPage)
            |> Router.post("/subscriptions/:id/status", updateSubscriptionStatus)

    ///
    /// Storefront Content, Policies, Password Gate & Custom Data (Metafields / Metaobjects) Admin routes.
    ///
    pub def contentAndDataRoutes(): Router[{Req, HttpError, Auth, Session, Random, Cache, CatalogStore, StoreSettingsStore, OrderStore, TransferAndMetaStore, ContentAndAccessStore}] =
        Router.empty()
            |> Router.get("/blog", blogAdminPage)
            |> Router.post("/blog", saveBlogArticle)
            |> Router.post("/blog/comments/:id/status", moderateBlogComment)
            |> Router.get("/menus", menusAdminPage)
            |> Router.post("/menus", addNavMenuItem)
            |> Router.post("/menus/:id/delete", deleteNavMenuItem)
            |> Router.get("/policies", policiesAdminPage)
            |> Router.post("/policies", savePolicy)
            |> Router.post("/settings/password-gate", updatePasswordGate)
            |> Router.get("/custom-data", customDataPage)
            |> Router.post("/custom-data/defs", createMetaobjectDef)
            |> Router.post("/custom-data/entries", saveMetaobjectEntry)
            |> Router.post("/custom-data/metafields", saveMetafield)
            |> Router.post("/custom-data/metafields/:id/delete", deleteMetafield)

    // =========================================================================
    // 1. Abandoned Checkouts
    // =========================================================================

    def abandonedCheckoutsPage(): HtmlDoc \ {Auth, Session, Random, CatalogStore, StoreSettingsStore, OrderStore, PostPurchaseStore} =
        AdminExpansionViews.abandonedCheckoutsPage(
            StoreSettingsStore.getStoreSettings(), Some(Auth.current()),
            CatalogStore.listAllProducts(), OrderStore.listAllOrders(),
            PostPurchaseStore.listAbandonedCheckouts(),
            Session.takeFlash("ok"), Session.takeFlash("err")
        )

    def sendAbandonedRecovery(): Response \ {Req, HttpError, Auth, Session, StoreSettingsStore, PostPurchaseStore} = {
        let id = Req.requireInt64Param("id");
        match PostPurchaseStore.markRecoverySent(id) {
            case None => HttpError.notFound("Abandoned checkout #${id} not found")
            case Some(rec) =>
                StoreSettingsStore.recordAudit(Auth.userName(), "abandoned.recover", "abandoned:${id}", "Sent recovery link to ${rec#customerEmail}");
                Session.putFlash("ok", "Recovery link sent to ${rec#customerEmail}: /checkout/recover/${rec#recoveryToken}");
                Response.seeOther("/admin/abandoned-checkouts")
        }
    }

    // =========================================================================
    // 2. Customer Store Credit & Dynamic Segments
    // =========================================================================

    def adjustCustomerStoreCredit(): Response \ {Req, HttpError, Auth, Session, StoreSettingsStore, UserStore, StoreCreditAndSegmentStore} = {
        let uid = Req.requireInt64Param("id");
        let _ = UserStore.findById(uid) |> HttpError.orNotFound("Customer #${uid} not found");
        let delta = Req.requireInt64FormField("delta_cents");
        let kind = Req.optionalFormField("kind") |> Option.getWithDefault("grant") |> String.trim;
        let note = Req.optionalFormField("note") |> Option.getWithDefault("Merchant store credit adjustment") |> String.trim;
        match StoreCreditAndSegmentStore.adjustStoreCredit(uid, delta, kind, note, Auth.userName()) {
            case Err(msg) =>
                Session.putFlash("err", msg);
                Response.seeOther("/admin/customers/${uid}")
            case Ok(entry) =>
                StoreSettingsStore.recordAudit(Auth.userName(), "store_credit.adjust", "user:${uid}", "Delta ${delta}c -> balance ${entry#balanceAfterCents}c");
                Session.putFlash("ok", "Store credit updated. New balance: ${Money.formatCents(entry#balanceAfterCents)}.");
                Response.seeOther("/admin/customers/${uid}")
        }
    }

    def segmentsPage(): HtmlDoc \ {Auth, Session, Random, CatalogStore, StoreSettingsStore, OrderStore, UserStore, StoreCreditAndSegmentStore} = {
        let insights = UserStore.listCustomerInsights();
        let segs = StoreCreditAndSegmentStore.listSegments();
        let evaluated = List.map(seg -> (seg, StoreCreditAndSegmentStore.evaluateSegment(seg, insights)), segs);
        AdminExpansionViews.segmentsPage(
            StoreSettingsStore.getStoreSettings(), Some(Auth.current()),
            CatalogStore.listAllProducts(), OrderStore.listAllOrders(),
            evaluated, Session.takeFlash("ok"), Session.takeFlash("err")
        )
    }

    def createSegment(): Response \ {Req, HttpError, Auth, Session, StoreSettingsStore, StoreCreditAndSegmentStore} = {
        let name = Req.requireNonEmptyFormField("name");
        let code = Req.optionalFormField("code") |> Option.getWithDefault(String.toLowerCase(name)) |> String.trim;
        let kind = Req.optionalFormField("rule_kind") |> Option.getWithDefault("min_spent") |> String.trim;
        let rval = Req.optionalFormField("rule_value") |> Option.getWithDefault("") |> String.trim;
        let desc = Req.optionalFormField("description") |> Option.getWithDefault("") |> String.trim;
        let id = StoreCreditAndSegmentStore.createSegment(name, code, kind, rval, desc);
        StoreSettingsStore.recordAudit(Auth.userName(), "segment.create", "segment:${id}", "Created segment '${name}' (${kind}:${rval})");
        Session.putFlash("ok", "Customer segment '${name}' created.");
        Response.seeOther("/admin/segments")
    }

    def deleteSegment(): Response \ {Req, HttpError, Session, StoreCreditAndSegmentStore} = {
        let id = Req.requireInt64Param("id");
        let _ = StoreCreditAndSegmentStore.deleteSegment(id);
        Session.putFlash("ok", "Deleted customer segment #${id}.");
        Response.seeOther("/admin/segments")
    }

    // =========================================================================
    // 3. Return Variant Exchanges
    // =========================================================================

    def processReturnExchange(): Response \ {Req, HttpError, Auth, Session, Cache, InventoryStore, StoreSettingsStore, OrderStore, ReturnStore, StoreCreditAndSegmentStore, PostPurchaseStore} = {
        let rid = Req.requireInt64Param("id");
        let rr = ReturnStore.listReturns() |> List.find(r -> r#id == rid) |> HttpError.orNotFound("Return #${rid} not found");
        let order = OrderStore.findOrderById(rr#orderId) |> HttpError.orNotFound("Order #${rr#orderId} not found");
        let retVid = Req.requireInt64FormField("returned_variant_id");
        let exchVid = Req.requireInt64FormField("exchange_variant_id");
        let qty = Req.optionalIntFormField("quantity") |> Option.getWithDefault(1) |> Int32.max(1);
        let retVar = InventoryStore.findVariantById(retVid) |> HttpError.orNotFound("Returned variant #${retVid} not found");
        let exchVar = InventoryStore.findVariantById(exchVid) |> HttpError.orNotFound("Exchange variant #${exchVid} not found");
        if (exchVar#trackInventory and exchVar#stock < qty)
            HttpError.conflict("Insufficient stock for exchange variant '${exchVar#sku}' (have ${exchVar#stock}, need ${qty})")
        else {
            let _ = InventoryStore.adjustVariantStock(retVid, qty, "return_exchange", "Main Warehouse", "Returned via RMA #${rid}");
            let _ = InventoryStore.adjustVariantStock(exchVid, 0 - qty, "return_exchange", "Main Warehouse", "Exchanged via RMA #${rid}");
            let diffCents = (exchVar#priceCents - retVar#priceCents) * Int32.toInt64(qty);
            let _ = PostPurchaseStore.createOrderExchange(rid, rr#orderId, retVid, exchVid, qty, diffCents);
            let _ = ReturnStore.resolveReturn(rid, "approve", 0i64, false, "Exchanged ${retVar#sku} for ${exchVar#sku} (qty ${qty})", Auth.userName());
            let _ = OrderStore.addOrderNote(rr#orderId, "Processed variant exchange on RMA #${rid}: ${retVar#sku} -> ${exchVar#sku} (diff ${diffCents}c)", Auth.userName());
            // If exchange item costs less, credit the difference to customer's Store Credit
            let creditMsg = match (order#userId, diffCents) {
                case (Some(uid), d) if d < 0i64 =>
                    let creditAmt = 0i64 - d;
                    let _ = StoreCreditAndSegmentStore.adjustStoreCredit(uid, creditAmt, "exchange_credit", "Price difference credit for RMA #${rid} exchange", Auth.userName());
                    " Credited ${Money.formatCents(creditAmt)} to customer Store Credit."
                case _ => ""
            };
            Cache.clear();
            StoreSettingsStore.recordAudit(Auth.userName(), "return.exchange", "return:${rid}", "Exchanged ${retVar#sku} -> ${exchVar#sku}");
            Session.putFlash("ok", "Processed variant exchange for RMA #${rid}: ${retVar#sku} → ${exchVar#sku}.${creditMsg}");
            Response.seeOther("/admin/returns")
        }
    }

    // =========================================================================
    // 4. Pre-Fulfillment Order Editing
    // =========================================================================

    def orderEditPage(): HtmlDoc \ {Req, HttpError, Auth, Session, Random, CatalogStore, InventoryStore, StoreSettingsStore, OrderStore} = {
        let oid = Req.requireInt64Param("id");
        let order = OrderStore.findOrderById(oid) |> HttpError.orNotFound("Order #${oid} not found");
        let items = OrderStore.listOrderItems(oid);
        let prods = CatalogStore.listAllProducts();
        let variants = InventoryStore.listAllVariants()
            |> List.filterMap(v -> List.find(p -> p#id == v#productId, prods) |> Option.map(p -> (p, v)));
        AdminExpansionViews.orderEditPage(
            StoreSettingsStore.getStoreSettings(), Some(Auth.current()),
            prods, OrderStore.listAllOrders(), order, items, variants,
            Session.takeFlash("ok"), Session.takeFlash("err")
        )
    }

    def orderEditAddItem(): Response \ {Req, HttpError, Auth, Session, Cache, CatalogStore, InventoryStore, StoreSettingsStore, OrderStore} = {
        let oid = Req.requireInt64Param("id");
        let vid = Req.requireInt64FormField("variant_id");
        let qty = Req.optionalIntFormField("quantity") |> Option.getWithDefault(1) |> Int32.max(1);
        let v = InventoryStore.findVariantById(vid) |> HttpError.orNotFound("Variant #${vid} not found");
        let prodName = CatalogStore.findById(v#productId) |> Option.map(p -> p#name) |> Option.getWithDefault(v#title);
        match OrderStore.editOrderAddItem(oid, v#productId, v#id, v#title, v#sku, prodName, v#priceCents, qty, Auth.userName()) {
            case Err(msg) => HttpError.conflict(msg)
            case Ok(ord) =>
                Cache.clear();
                StoreSettingsStore.recordAudit(Auth.userName(), "order.edit.add", "order:${oid}", "Added ${qty}x ${v#sku}");
                Session.putFlash("ok", "Added ${qty}× ${prodName} to ${ord#orderNumber}. New total: ${Money.formatCents(ord#totalCents)}.");
                Response.seeOther("/admin/orders/${oid}/edit")
        }
    }

    def orderEditUpdateQty(): Response \ {Req, HttpError, Auth, Session, Cache, StoreSettingsStore, OrderStore} = {
        let oid = Req.requireInt64Param("id");
        let itemId = Req.requireInt64FormField("item_id");
        let newQty = Req.requireIntFormField("quantity");
        match OrderStore.editOrderUpdateItemQty(oid, itemId, newQty, Auth.userName()) {
            case Err(msg) => HttpError.conflict(msg)
            case Ok(ord) =>
                Cache.clear();
                StoreSettingsStore.recordAudit(Auth.userName(), "order.edit.qty", "order:${oid}", "Updated item #${itemId} qty to ${newQty}");
                Session.putFlash("ok", "Updated order ${ord#orderNumber}. New total: ${Money.formatCents(ord#totalCents)}.");
                Response.seeOther("/admin/orders/${oid}/edit")
        }
    }

    def orderEditRemoveItem(): Response \ {Req, HttpError, Auth, Session, Cache, StoreSettingsStore, OrderStore} = {
        let oid = Req.requireInt64Param("id");
        let itemId = Req.requireInt64FormField("item_id");
        match OrderStore.editOrderRemoveItem(oid, itemId, Auth.userName()) {
            case Err(msg) => HttpError.conflict(msg)
            case Ok(ord) =>
                Cache.clear();
                StoreSettingsStore.recordAudit(Auth.userName(), "order.edit.remove", "order:${oid}", "Removed item #${itemId}");
                Session.putFlash("ok", "Removed item from ${ord#orderNumber}. New total: ${Money.formatCents(ord#totalCents)}.");
                Response.seeOther("/admin/orders/${oid}/edit")
        }
    }

    // =========================================================================
    // 5. Inventory Transfers & Purchase Orders
    // =========================================================================

    def transfersPage(): HtmlDoc \ {Auth, Session, Random, CatalogStore, InventoryStore, StoreSettingsStore, OrderStore, TransferAndMetaStore} = {
        let prods = CatalogStore.listAllProducts();
        let variants = InventoryStore.listAllVariants()
            |> List.filterMap(v -> List.find(p -> p#id == v#productId, prods) |> Option.map(p -> (p, v)));
        AdminExpansionViews.transfersPage(
            StoreSettingsStore.getStoreSettings(), Some(Auth.current()),
            prods, OrderStore.listAllOrders(),
            TransferAndMetaStore.listTransfers(), variants,
            Session.takeFlash("ok"), Session.takeFlash("err")
        )
    }

    def createTransfer(): Response \ {Req, HttpError, Auth, Session, StoreSettingsStore, TransferAndMetaStore} = {
        let refCode = Req.requireNonEmptyFormField("reference_code");
        let src = Req.optionalFormField("source_location") |> Option.getWithDefault("Supplier") |> String.trim;
        let dst = Req.optionalFormField("dest_location") |> Option.getWithDefault("Main Warehouse") |> String.trim;
        let supplier = Req.optionalFormField("supplier_name") |> Option.getWithDefault("") |> String.trim;
        let vid = Req.requireInt64FormField("variant_id");
        let qty = Req.optionalIntFormField("qty_ordered") |> Option.getWithDefault(1) |> Int32.max(1);
        let note = Req.optionalFormField("note") |> Option.getWithDefault("") |> String.trim;
        let id = TransferAndMetaStore.createTransfer(refCode, src, dst, supplier, vid, qty, note);
        StoreSettingsStore.recordAudit(Auth.userName(), "transfer.create", "transfer:${id}", "Created ${refCode} (${qty} units)");
        Session.putFlash("ok", "Created transfer '${refCode}' (${qty} units).");
        Response.seeOther("/admin/transfers")
    }

    def markTransferInTransit(): Response \ {Req, HttpError, Session, TransferAndMetaStore} = {
        let id = Req.requireInt64Param("id");
        let _ = TransferAndMetaStore.markTransferInTransit(id) |> HttpError.orNotFound("Transfer #${id} not found");
        Session.putFlash("ok", "Transfer #${id} marked in_transit.");
        Response.seeOther("/admin/transfers")
    }

    def receiveTransfer(): Response \ {Req, HttpError, Auth, Session, Cache, StoreSettingsStore, TransferAndMetaStore} = {
        let id = Req.requireInt64Param("id");
        let qty = Req.optionalIntFormField("qty_received") |> Option.getWithDefault(0);
        match TransferAndMetaStore.receiveTransfer(id, qty) {
            case None => HttpError.notFound("Transfer #${id} not found")
            case Some(trItem) =>
                Cache.clear();
                StoreSettingsStore.recordAudit(Auth.userName(), "transfer.receive", "transfer:${id}", "Received ${trItem#qtyReceived} units into ${trItem#destinationLocation}");
                Session.putFlash("ok", "Received ${trItem#qtyReceived} units for ${trItem#reference} into ${trItem#destinationLocation}.");
                Response.seeOther("/admin/transfers")
        }
    }

    def cancelTransfer(): Response \ {Req, HttpError, Session, TransferAndMetaStore} = {
        let id = Req.requireInt64Param("id");
        let _ = TransferAndMetaStore.cancelTransfer(id) |> HttpError.orNotFound("Transfer #${id} not found");
        Session.putFlash("ok", "Transfer #${id} cancelled.");
        Response.seeOther("/admin/transfers")
    }

    // =========================================================================
    // 6. Selling Plans & Subscriptions
    // =========================================================================

    def sellingPlansPage(): HtmlDoc \ {Auth, Session, Random, CatalogStore, StoreSettingsStore, OrderStore, SubscriptionStore} =
        AdminExpansionViews.sellingPlansPage(
            StoreSettingsStore.getStoreSettings(), Some(Auth.current()),
            CatalogStore.listAllProducts(), OrderStore.listAllOrders(),
            SubscriptionStore.listSellingPlans(false),
            SubscriptionStore.listAllSubscriptions(),
            Session.takeFlash("ok"), Session.takeFlash("err")
        )

    def createSellingPlan(): Response \ {Req, HttpError, Auth, Session, StoreSettingsStore, SubscriptionStore} = {
        let name = Req.requireNonEmptyFormField("name");
        let unit = Req.optionalFormField("interval_unit") |> Option.getWithDefault("month") |> String.trim;
        let cnt = Req.optionalIntFormField("interval_count") |> Option.getWithDefault(1) |> Int32.max(1);
        let disc = Req.optionalIntFormField("discount_pct") |> Option.getWithDefault(10);
        let id = SubscriptionStore.createSellingPlan(name, unit, cnt, disc);
        StoreSettingsStore.recordAudit(Auth.userName(), "selling_plan.create", "plan:${id}", "Created '${name}' (${disc}% off)");
        Session.putFlash("ok", "Created selling plan '${name}' (${disc}% off).");
        Response.seeOther("/admin/selling-plans")
    }

    def toggleSellingPlan(): Response \ {Req, HttpError, Session, SubscriptionStore} = {
        let id = Req.requireInt64Param("id");
        let _ = SubscriptionStore.toggleSellingPlan(id) |> HttpError.orNotFound("Selling plan #${id} not found");
        Session.putFlash("ok", "Toggled selling plan #${id}.");
        Response.seeOther("/admin/selling-plans")
    }

    def updateSubscriptionStatus(): Response \ {Req, HttpError, Session, SubscriptionStore} = {
        let id = Req.requireInt64Param("id");
        let st = Req.optionalFormField("status") |> Option.getWithDefault("active") |> String.trim;
        let _ = SubscriptionStore.updateSubscriptionStatus(id, st) |> HttpError.orNotFound("Subscription #${id} not found");
        Session.putFlash("ok", "Subscription #${id} set to '${st}'.");
        Response.seeOther("/admin/subscriptions")
    }

    // =========================================================================
    // 7. Blog, Menus, Legal Policies & Password Gate
    // =========================================================================

    def blogAdminPage(): HtmlDoc \ {Auth, Session, Random, CatalogStore, StoreSettingsStore, OrderStore, ContentAndAccessStore} = {
        let arts = ContentAndAccessStore.listBlogArticles(true);
        let cmts = List.map(a -> (a, ContentAndAccessStore.listBlogComments(a#id, true)), arts);
        AdminExpansionViews.blogAdminPage(
            StoreSettingsStore.getStoreSettings(), Some(Auth.current()),
            CatalogStore.listAllProducts(), OrderStore.listAllOrders(),
            arts, cmts, Session.takeFlash("ok"), Session.takeFlash("err")
        )
    }

    def saveBlogArticle(): Response \ {Req, HttpError, Auth, Session, StoreSettingsStore, ContentAndAccessStore} = {
        let slug = Req.requireNonEmptyFormField("slug");
        let title = Req.requireNonEmptyFormField("title");
        let author = Req.optionalFormField("author") |> Option.getWithDefault("Editorial Team") |> String.trim;
        let tags = Req.optionalFormField("tags") |> Option.getWithDefault("") |> String.trim;
        let excerpt = Req.optionalFormField("excerpt") |> Option.getWithDefault("") |> String.trim;
        let body = Req.optionalFormField("body") |> Option.getWithDefault("") |> String.trim;
        let published = Req.optionalFormField("published") == Some("1") or Req.optionalFormField("published") == Some("true");
        let _ = ContentAndAccessStore.saveBlogArticle(slug, title, author, tags, excerpt, body, published);
        StoreSettingsStore.recordAudit(Auth.userName(), "blog.save", "blog:${slug}", "Saved '${title}' (published=${published})");
        Session.putFlash("ok", "Saved blog article '${title}'.");
        Response.seeOther("/admin/blog")
    }

    def moderateBlogComment(): Response \ {Req, HttpError, Session, ContentAndAccessStore} = {
        let cid = Req.requireInt64Param("id");
        let st = Req.optionalFormField("status") |> Option.getWithDefault("hidden") |> String.trim;
        let _ = ContentAndAccessStore.setBlogCommentStatus(cid, st);
        Session.putFlash("ok", "Updated comment #${cid} to '${st}'.");
        Response.seeOther("/admin/blog")
    }

    def menusAdminPage(): HtmlDoc \ {Auth, Session, Random, CatalogStore, StoreSettingsStore, OrderStore, ContentAndAccessStore} =
        AdminExpansionViews.menusAdminPage(
            StoreSettingsStore.getStoreSettings(), Some(Auth.current()),
            CatalogStore.listAllProducts(), OrderStore.listAllOrders(),
            ContentAndAccessStore.listNavMenuItems(None),
            Session.takeFlash("ok"), Session.takeFlash("err")
        )

    def addNavMenuItem(): Response \ {Req, HttpError, Session, ContentAndAccessStore} = {
        let loc = Req.optionalFormField("menu_location") |> Option.getWithDefault("header") |> String.trim;
        let lbl = Req.requireNonEmptyFormField("label");
        let url = Req.requireNonEmptyFormField("url");
        let pos = Req.optionalIntFormField("position") |> Option.getWithDefault(10);
        let _ = ContentAndAccessStore.addNavMenuItem(loc, lbl, url, pos);
        Session.putFlash("ok", "Added '${lbl}' to ${loc} menu.");
        Response.seeOther("/admin/menus")
    }

    def deleteNavMenuItem(): Response \ {Req, HttpError, Session, ContentAndAccessStore} = {
        let id = Req.requireInt64Param("id");
        let _ = ContentAndAccessStore.deleteNavMenuItem(id);
        Session.putFlash("ok", "Removed menu item #${id}.");
        Response.seeOther("/admin/menus")
    }

    def policiesAdminPage(): HtmlDoc \ {Auth, Session, Random, CatalogStore, StoreSettingsStore, OrderStore, ContentAndAccessStore} =
        AdminExpansionViews.policiesAdminPage(
            StoreSettingsStore.getStoreSettings(), Some(Auth.current()),
            CatalogStore.listAllProducts(), OrderStore.listAllOrders(),
            ContentAndAccessStore.listPolicies(),
            ContentAndAccessStore.getStorefrontAccess(),
            Session.takeFlash("ok"), Session.takeFlash("err")
        )

    def savePolicy(): Response \ {Req, HttpError, Auth, Session, StoreSettingsStore, ContentAndAccessStore} = {
        let kind = Req.requireNonEmptyFormField("kind");
        let title = Req.requireNonEmptyFormField("title");
        let body = Req.optionalFormField("body") |> Option.getWithDefault("") |> String.trim;
        ContentAndAccessStore.savePolicy(kind, title, body);
        StoreSettingsStore.recordAudit(Auth.userName(), "policy.save", "policy:${kind}", "Updated ${title}");
        Session.putFlash("ok", "Saved '${title}' policy.");
        Response.seeOther("/admin/policies")
    }

    def updatePasswordGate(): Response \ {Req, HttpError, Auth, Session, Random, StoreSettingsStore, ContentAndAccessStore} = {
        let cur = ContentAndAccessStore.getStorefrontAccess();
        let enabled = Req.optionalFormField("password_enabled") == Some("1") or Req.optionalFormField("password_enabled") == Some("true");
        let rawPass = Req.optionalFormField("passphrase") |> Option.getWithDefault("") |> String.trim;
        let msg = Req.optionalFormField("gate_message") |> Option.getWithDefault(cur#gateMessage) |> String.trim;
        let nextHash = if (not String.isEmpty(rawPass)) Crypto.hashPasswordWithIterations(1000, rawPass) else cur#passwordHash;
        ContentAndAccessStore.updateStorefrontAccess(enabled, nextHash, msg);
        StoreSettingsStore.recordAudit(Auth.userName(), "settings.password_gate", "storefront", "Password gate enabled=${enabled}");
        Session.putFlash("ok", if (enabled) "Storefront password gate enabled." else "Storefront password gate disabled.");
        Response.seeOther("/admin/policies")
    }

    // =========================================================================
    // 8. Custom Data: Metafields & Metaobjects
    // =========================================================================

    def customDataPage(): HtmlDoc \ {Auth, Session, Random, CatalogStore, StoreSettingsStore, OrderStore, TransferAndMetaStore} =
        AdminExpansionViews.customDataPage(
            StoreSettingsStore.getStoreSettings(), Some(Auth.current()),
            CatalogStore.listAllProducts(), OrderStore.listAllOrders(),
            TransferAndMetaStore.listMetaobjectDefs(),
            TransferAndMetaStore.listMetaobjectEntries(None, false),
            TransferAndMetaStore.listAllMetafields(),
            Session.takeFlash("ok"), Session.takeFlash("err")
        )

    def createMetaobjectDef(): Response \ {Req, HttpError, Session, TransferAndMetaStore} = {
        let tc = Req.requireNonEmptyFormField("type_code");
        let name = Req.requireNonEmptyFormField("name");
        let fields = Req.optionalFormField("fields_spec") |> Option.getWithDefault("") |> String.trim;
        let _ = TransferAndMetaStore.createMetaobjectDef(tc, name, fields);
        Session.putFlash("ok", "Created metaobject definition '${tc}'.");
        Response.seeOther("/admin/custom-data")
    }

    def saveMetaobjectEntry(): Response \ {Req, HttpError, Session, TransferAndMetaStore} = {
        let tc = Req.requireNonEmptyFormField("type_code");
        let handle = Req.requireNonEmptyFormField("handle");
        let jsonStr = Req.optionalFormField("fields_json") |> Option.getWithDefault("{}") |> String.trim;
        let vis = Req.optionalFormField("storefront_visible") != Some("0");
        let _ = TransferAndMetaStore.saveMetaobjectEntry(tc, handle, jsonStr, vis);
        Session.putFlash("ok", "Saved metaobject entry '${tc}/${handle}'.");
        Response.seeOther("/admin/custom-data")
    }

    def saveMetafield(): Response \ {Req, HttpError, Session, TransferAndMetaStore} = {
        let oType = Req.optionalFormField("owner_type") |> Option.getWithDefault("product") |> String.trim;
        let oId = Req.requireInt64FormField("owner_id");
        let ns = Req.optionalFormField("namespace") |> Option.getWithDefault("custom") |> String.trim;
        let fk = Req.requireNonEmptyFormField("field_key");
        let vt = Req.optionalFormField("value_type") |> Option.getWithDefault("single_line_text") |> String.trim;
        let fv = Req.requireNonEmptyFormField("field_value");
        let vis = Req.optionalFormField("storefront_visible") != Some("0");
        let _ = TransferAndMetaStore.saveMetafield(oType, oId, ns, fk, vt, fv, vis);
        Session.putFlash("ok", "Saved metafield '${ns}.${fk}' on ${oType} #${oId}.");
        Response.seeOther("/admin/custom-data")
    }

    def deleteMetafield(): Response \ {Req, HttpError, Session, TransferAndMetaStore} = {
        let id = Req.requireInt64Param("id");
        let _ = TransferAndMetaStore.deleteMetafield(id);
        Session.putFlash("ok", "Deleted metafield #${id}.");
        Response.seeOther("/admin/custom-data")
    }
}
