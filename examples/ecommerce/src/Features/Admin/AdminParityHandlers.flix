pub mod Features.Admin.AdminParityHandlers {
    use Features.Admin.AdminParityViews
    use Features.Auth.UserStore
    use Features.Catalog.CatalogStore
    use Features.Catalog.InventoryStore
    use Features.Catalog.StoreSettingsStore
    use Features.Catalog.TransferAndMetaStore
    use Features.Checkout.OrderStore
    use Features.Checkout.PostPurchaseStore
    use Features.Pricing.SubscriptionStore
    use Features.StoreViews.ContentAndAccessStore
    use Shared.Csv
    use Shared.Money
    use weft::Weft.Auth
    use weft::Weft.Cache
    use weft::Weft.HtmlDoc
    use weft::Weft.HttpError
    use weft::Weft.Random
    use weft::Weft.Req
    use weft::Weft.Response
    use weft::Weft.Router
    use weft::Weft.Session

    ///
    /// Deep Merchant Operations Parity Routes:
    /// - Printable Packing Slips (`/admin/orders/:id/packing-slip`)
    /// - Bulk Order & Product Actions (`/admin/orders/bulk`, `/admin/products/bulk`)
    /// - Product & Customer CSV Exports (`/admin/products/export.csv`, `/admin/customers/export.csv`)
    /// - Multi-Location Inventory Levels (`/admin/inventory/levels`)
    /// - Live Subscription Billing Renewals (`/admin/subscriptions/:id/renew`, `/admin/subscriptions/run-renewals`)
    /// - Contact Inquiries Inbox (`/admin/inquiries`), Markets (`/admin/markets`), UTM Attribution (`/admin/marketing-attribution`)
    ///
    pub def routes(): Router[{Req, HttpError, Auth, Session, Random, Cache, CatalogStore, InventoryStore, StoreSettingsStore, OrderStore, UserStore, PostPurchaseStore, TransferAndMetaStore, SubscriptionStore, ContentAndAccessStore}] =
        Router.empty()
            |> Router.get("/orders/:id/packing-slip", packingSlipPage)
            |> Router.post("/orders/bulk", bulkOrdersAction)
            |> Router.post("/products/bulk", bulkProductsAction)
            |> Router.get("/products/export.csv", exportProductsCsv)
            |> Router.get("/customers/export.csv", exportCustomersCsv)
            |> Router.get("/inventory/levels", inventoryLevelsPage)
            |> Router.post("/inventory/levels", setInventoryLevel)
            |> Router.post("/subscriptions/:id/renew", renewSingleSubscription)
            |> Router.post("/subscriptions/run-renewals", runAllActiveRenewals)
            |> Router.get("/inquiries", inquiriesPage)
            |> Router.post("/inquiries/:id/resolve", resolveInquiry)
            |> Router.get("/markets", marketsPage)
            |> Router.post("/markets", saveMarket)
            |> Router.get("/marketing-attribution", attributionPage)

    def parseIdCsv(raw: String): List[Int64] =
        String.splitOn({substr = ","}, raw)
            |> List.filterMap(s -> Int64.fromString(String.trim(s)))

    // --- 1. Packing Slip ---

    def packingSlipPage(): HtmlDoc \ {Req, HttpError, StoreSettingsStore, OrderStore} = {
        let oid = Req.requireInt64Param("id");
        let order = OrderStore.findOrderById(oid) |> HttpError.orNotFound("Order #${oid} not found");
        let items = OrderStore.listOrderItems(oid);
        AdminParityViews.packingSlipPage(StoreSettingsStore.getStoreSettings(), order, items)
    }

    // --- 2. Bulk Order & Product Actions ---

    def bulkOrdersAction(): Response \ {Req, HttpError, Auth, Session, Cache, StoreSettingsStore, OrderStore, PostPurchaseStore} = {
        let ids = parseIdCsv(Req.optionalFormField("order_ids") |> Option.getWithDefault(""));
        let act = Req.optionalFormField("bulk_action") |> Option.getWithDefault("tag") |> String.trim;
        let tagVal = Req.optionalFormField("tag_value") |> Option.getWithDefault("priority") |> String.trim;
        let count = List.foldLeft((acc, oid) -> {
            match act {
                case "tag" =>
                    let _ = PostPurchaseStore.addOrderTag(oid, tagVal);
                    acc + 1
                case "hold" =>
                    match OrderStore.updateOrderStatus(oid, "on_hold") {
                        case Some(_) => acc + 1
                        case None    => acc
                    }
                case "mark_paid" =>
                    match OrderStore.updateOrderStatus(oid, "paid") {
                        case Some(_) => acc + 1
                        case None    => acc
                    }
                case "cancel" =>
                    match OrderStore.cancelOrder(oid, true, "Bulk cancelled by ${Auth.userName()}", Auth.userName()) {
                        case Ok(_)  => acc + 1
                        case Err(_) => acc
                    }
                case _ => acc
            }
        }, 0, ids);
        Cache.clear();
        StoreSettingsStore.recordAudit(Auth.userName(), "orders.bulk", "orders", "Bulk '${act}' applied to ${count} order(s)");
        Session.putFlash("ok", "Bulk action '${act}' applied to ${count} order(s).");
        Response.seeOther("/admin/orders")
    }

    def bulkProductsAction(): Response \ {Req, HttpError, Auth, Session, Cache, CatalogStore, StoreSettingsStore} = {
        let ids = parseIdCsv(Req.optionalFormField("product_ids") |> Option.getWithDefault(""));
        let nextStatus = Req.optionalFormField("bulk_status") |> Option.getWithDefault("active") |> String.trim;
        let safeStatus = if (nextStatus == "draft" or nextStatus == "archived") nextStatus else "active";
        let count = List.foldLeft((acc, pid) ->
            if (CatalogStore.updateProductStatus(pid, safeStatus)) acc + 1 else acc
        , 0, ids);
        Cache.clear();
        StoreSettingsStore.recordAudit(Auth.userName(), "products.bulk", "products", "Set ${count} product(s) to '${safeStatus}'");
        Session.putFlash("ok", "Updated ${count} product(s) to '${safeStatus}'.");
        Response.seeOther("/admin/products")
    }

    // --- 3. Product & Customer CSV Exports ---

    def exportProductsCsv(): Response \ {CatalogStore} = {
        let headers = "id" :: "sku" :: "slug" :: "name" :: "category" :: "vendor" :: "status" :: "price_cents" :: "stock" :: "tags" :: Nil;
        let rows = CatalogStore.listAllProducts() |> List.map(p ->
            "${p#id}" :: p#sku :: p#slug :: p#name :: p#category :: p#vendor :: p#status :: "${p#priceCents}" :: "${p#stock}" :: p#tags :: Nil
        );
        Response.text(Csv.encodeTable(headers, rows))
            |> Response.withHeader("Content-Type", "text/csv; charset=utf-8")
            |> Response.withHeader("Content-Disposition", "attachment; filename=\"products.csv\"")
    }

    def exportCustomersCsv(): Response \ {UserStore} = {
        let headers = "user_id" :: "email" :: "name" :: "role" :: "tags" :: "marketing_opt_in" :: "order_count" :: "lifetime_spend_cents" :: "tier" :: Nil;
        let rows = UserStore.listCustomerInsights() |> List.map(c ->
            "${c#userId}" :: c#email :: c#name :: c#role :: c#tags :: (if (c#marketingOptIn) "true" else "false") :: "${c#orderCount}" :: "${c#lifetimeSpendCents}" :: c#tier :: Nil
        );
        Response.text(Csv.encodeTable(headers, rows))
            |> Response.withHeader("Content-Type", "text/csv; charset=utf-8")
            |> Response.withHeader("Content-Disposition", "attachment; filename=\"customers.csv\"")
    }

    // --- 4. Multi-Location Inventory Levels ---

    def inventoryLevelsPage(): HtmlDoc \ {Auth, Session, Random, CatalogStore, InventoryStore, StoreSettingsStore, OrderStore, TransferAndMetaStore} = {
        let prods = CatalogStore.listAllProducts();
        let variants = InventoryStore.listAllVariants()
            |> List.filterMap(v -> List.find(p -> p#id == v#productId, prods) |> Option.map(p -> (p, v)));
        AdminParityViews.inventoryLevelsPage(
            StoreSettingsStore.getStoreSettings(), Some(Auth.current()),
            prods, OrderStore.listAllOrders(),
            variants, InventoryStore.listLocations(), TransferAndMetaStore.listInventoryLevels(None),
            Session.takeFlash("ok"), Session.takeFlash("err")
        )
    }

    def setInventoryLevel(): Response \ {Req, HttpError, Auth, Session, InventoryStore, StoreSettingsStore, TransferAndMetaStore} = {
        let vid = Req.requireInt64FormField("variant_id");
        let lid = Req.requireInt64FormField("location_id");
        let avail = Req.requireIntFormField("available");
        let locName = InventoryStore.listLocations()
            |> List.find(l -> l#id == lid)
            |> Option.map(l -> l#name)
            |> Option.getWithDefault("Warehouse #${lid}");
        let lv = TransferAndMetaStore.setInventoryLevel(vid, lid, locName, avail);
        StoreSettingsStore.recordAudit(Auth.userName(), "inventory.level", "variant:${vid}", "Set ${locName} available=${lv#available}");
        Session.putFlash("ok", "Set Variant #${vid} at ${locName} to ${lv#available} available.");
        Response.seeOther("/admin/inventory/levels")
    }

    // --- 5. Live Subscription Billing Renewals ---

    def executeRenewalForContract(
        sub: Shared.Domain.SubscriptionContract
    ): Option[Shared.Domain.Order] \ {CatalogStore, InventoryStore, OrderStore, SubscriptionStore} = {
        if (sub#status != "active") None
        else {
            let planName = SubscriptionStore.findSellingPlan(sub#sellingPlanId)
                |> Option.map(p -> p#name)
                |> Option.getWithDefault("Plan #${sub#sellingPlanId}");
            let (vt, sku) = InventoryStore.findVariantById(sub#variantId)
                |> Option.map(v -> (v#title, v#sku))
                |> Option.getWithDefault(("Default", "SUB-SKU"));
            let pnm = CatalogStore.findById(sub#productId)
                |> Option.map(p -> p#name)
                |> Option.getWithDefault("Subscribed Product #${sub#productId}");
            let ord = OrderStore.createRenewalOrder(
                sub#userId, sub#customerEmail, sub#productId, sub#variantId,
                vt, sku, pnm, sub#unitCents, sub#quantity, planName
            );
            let _ = SubscriptionStore.skipNextSubscriptionCycle(sub#id);
            Some(ord)
        }
    }

    def renewSingleSubscription(): Response \ {Req, HttpError, Auth, Session, Cache, CatalogStore, InventoryStore, StoreSettingsStore, OrderStore, SubscriptionStore} = {
        let sid = Req.requireInt64Param("id");
        let sub = SubscriptionStore.listAllSubscriptions()
            |> List.find(s -> s#id == sid)
            |> HttpError.orNotFound("Subscription #${sid} not found");
        match executeRenewalForContract(sub) {
            case None =>
                HttpError.conflict("Subscription #${sid} is '${sub#status}' and cannot be renewed")
            case Some(ord) =>
                Cache.clear();
                StoreSettingsStore.recordAudit(Auth.userName(), "subscription.renew", "sub:${sid}", "Generated renewal order ${ord#orderNumber}");
                Session.putFlash("ok", "Generated renewal order ${ord#orderNumber} (${Money.formatCents(ord#totalCents)}) for subscription #${sid}.");
                Response.seeOther("/admin/subscriptions")
        }
    }

    def runAllActiveRenewals(): Response \ {Auth, Session, Cache, CatalogStore, InventoryStore, StoreSettingsStore, OrderStore, SubscriptionStore} = {
        let renewed = SubscriptionStore.listAllSubscriptions()
            |> List.filterMap(executeRenewalForContract);
        Cache.clear();
        StoreSettingsStore.recordAudit(Auth.userName(), "subscription.run_renewals", "subscriptions", "Generated ${List.length(renewed)} renewal order(s)");
        Session.putFlash("ok", "Executed billing run: generated ${List.length(renewed)} renewal order(s).");
        Response.seeOther("/admin/subscriptions")
    }

    // --- 6. Contact Inquiries Inbox ---

    def inquiriesPage(): HtmlDoc \ {Auth, Session, Random, CatalogStore, StoreSettingsStore, OrderStore, ContentAndAccessStore} =
        AdminParityViews.inquiriesPage(
            StoreSettingsStore.getStoreSettings(), Some(Auth.current()),
            CatalogStore.listAllProducts(), OrderStore.listAllOrders(),
            ContentAndAccessStore.listContactInquiries(),
            Session.takeFlash("ok"), Session.takeFlash("err")
        )

    def resolveInquiry(): Response \ {Req, HttpError, Auth, Session, StoreSettingsStore, ContentAndAccessStore} = {
        let id = Req.requireInt64Param("id");
        let st = Req.optionalFormField("status") |> Option.getWithDefault("replied") |> String.trim;
        let note = Req.optionalFormField("reply_note") |> Option.getWithDefault("") |> String.trim;
        let _ = ContentAndAccessStore.resolveContactInquiry(id, st, note) |> HttpError.orNotFound("Inquiry #${id} not found");
        StoreSettingsStore.recordAudit(Auth.userName(), "inquiry.resolve", "inquiry:${id}", "Marked ${st}");
        Session.putFlash("ok", "Inquiry #${id} marked '${st}'.");
        Response.seeOther("/admin/inquiries")
    }

    // --- 7. International Markets ---

    def marketsPage(): HtmlDoc \ {Auth, Session, Random, CatalogStore, StoreSettingsStore, OrderStore, ContentAndAccessStore} =
        AdminParityViews.marketsPage(
            StoreSettingsStore.getStoreSettings(), Some(Auth.current()),
            CatalogStore.listAllProducts(), OrderStore.listAllOrders(),
            ContentAndAccessStore.listMarkets(),
            Session.takeFlash("ok"), Session.takeFlash("err")
        )

    def saveMarket(): Response \ {Req, HttpError, Auth, Session, StoreSettingsStore, ContentAndAccessStore} = {
        let svc = Req.requireNonEmptyFormField("store_view_code");
        let cc = Req.requireNonEmptyFormField("countries_csv");
        let ti = Req.optionalFormField("tax_inclusive") == Some("1");
        let dr = Req.optionalInt64FormField("duty_rate_bps") |> Option.getWithDefault(0i64);
        let _ = ContentAndAccessStore.saveMarket(svc, cc, ti, dr);
        StoreSettingsStore.recordAudit(Auth.userName(), "market.save", "market:${svc}", "Saved market ${svc} (${cc})");
        Session.putFlash("ok", "Saved market configuration for '${svc}'.");
        Response.seeOther("/admin/markets")
    }

    // --- 8. Marketing UTM Attribution Analytics ---

    def attributionPage(): HtmlDoc \ {Auth, Session, Random, CatalogStore, StoreSettingsStore, OrderStore, PostPurchaseStore} =
        AdminParityViews.attributionPage(
            StoreSettingsStore.getStoreSettings(), Some(Auth.current()),
            CatalogStore.listAllProducts(), OrderStore.listAllOrders(),
            PostPurchaseStore.listOrderAttributions(),
            Session.takeFlash("ok"), Session.takeFlash("err")
        )
}
