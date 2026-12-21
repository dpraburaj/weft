pub mod Features.Admin.AdminFeature {
    use Features.Admin.AdminCatalogHandlers
    use Features.Admin.AdminCommerceHandlers
    use Features.Admin.AdminCommerceOpsHandlers
    use Features.Admin.AdminConsole
    use Features.Admin.AdminExpansionHandlers
    use Features.Admin.AdminParityHandlers
    use Features.Admin.AdminSecurityStore
    use Features.Admin.AdminViews
    use Features.Auth.StoreCreditAndSegmentStore
    use Features.Auth.UserStore
    use Features.Cart.CartStore
    use Features.Catalog.CatalogStore
    use Features.Catalog.CollectionStore
    use Features.Catalog.InventoryStore
    use Features.Catalog.ModifierStore
    use Features.Catalog.ProductExtrasStore
    use Features.Catalog.ReviewStore
    use Features.Catalog.ShippingTaxStore
    use Features.Catalog.StoreSettingsStore
    use Features.Catalog.TransferAndMetaStore
    use Features.Checkout.AnalyticsStore
    use Features.Checkout.DraftOrderStore
    use Features.Checkout.OrderStore
    use Features.Checkout.PostPurchaseStore
    use Features.Checkout.ReturnStore
    use Features.Checkout.SalesDocStore
    use Features.Checkout.WebhookStore
    use Features.Pricing.PricingRuleStore
    use Features.Pricing.SubscriptionStore
    use Features.StoreViews.ContentAndAccessStore
    use Features.StoreViews.StoreViewStore
    use Shared.Csv
    use Shared.Domain
    use Shared.Domain.{DraftOrderError, FulfillError, RefundError}
    use Shared.Money
    use Time.Clock
    use weft::Weft.Auth
    use weft::Weft.Cache
    use weft::Weft.Csrf
    use weft::Weft.Csrf.{Config => CsrfConfig}
    use weft::Weft.Handler
    use weft::Weft.View
    use weft::Weft.Htmx
    use weft::Weft.HttpError
    use weft::Weft.Random
    use weft::Weft.Req
    use weft::Weft.Response
    use weft::Weft.Router
    use weft::Weft.Session

    // --- Full Production Merchant Admin Routes (mounted under `/admin`) ---

    pub def ordersRoutes(): Router[{Req, HttpError, Auth, Session, Random, Cache, CatalogStore, InventoryStore, StoreSettingsStore, OrderStore, ReturnStore, DraftOrderStore, SalesDocStore, StoreCreditAndSegmentStore}] =
        Router.empty()
            |> Router.get("/", overviewPage)
            |> Router.get("/orders", ordersPage)
            |> Router.get("/orders/export.csv", exportOrdersCsv)
            |> Router.get("/orders/:id", orderDetailPage)
            |> Router.post("/orders/:id/status", updateOrderStatus)
            |> Router.post("/orders/:id/capture", captureOrderPayment)
            |> Router.post("/orders/:id/fulfill", fulfillOrder)
            |> Router.post("/orders/:id/refund", refundOrder)
            |> Router.post("/orders/:id/cancel", cancelOrder)
            |> Router.post("/orders/:id/hold", holdOrder)
            |> Router.post("/orders/:id/unhold", unholdOrder)
            |> Router.post("/orders/:id/note", addOrderNote)
            |> Router.get("/returns", returnsPage)
            |> Router.post("/returns/:id/resolve", resolveReturn)
            |> Router.get("/draft-orders", draftOrdersPage)
            |> Router.post("/draft-orders", createDraftOrder)
            |> Router.post("/draft-orders/:id/invoice", sendDraftInvoice)
            |> Router.post("/draft-orders/:id/complete", completeDraftOrder)

    pub def routes(
        csrfCfg: CsrfConfig,
        jwtSecret: String
    ): Router[{Req, HttpError, Session, Random, Clock, Cache, CatalogStore, InventoryStore, CollectionStore, ReviewStore, ShippingTaxStore, StoreSettingsStore, OrderStore, ReturnStore, DraftOrderStore, AnalyticsStore, WebhookStore, CartStore, UserStore, PricingRuleStore, StoreViewStore, ProductExtrasStore, SalesDocStore, AdminSecurityStore, ModifierStore, StoreCreditAndSegmentStore, PostPurchaseStore, TransferAndMetaStore, SubscriptionStore, ContentAndAccessStore}] = {
        let coreAdmin: Router[{Req, HttpError, Auth, Session, Random, Clock, Cache, CatalogStore, InventoryStore, CollectionStore, ReviewStore, ShippingTaxStore, StoreSettingsStore, OrderStore, ReturnStore, DraftOrderStore, AnalyticsStore, WebhookStore, CartStore, UserStore, SalesDocStore, StoreCreditAndSegmentStore}] =
            Router.empty()
                |> Router.merge(ordersRoutes())
                |> Router.merge(AdminCatalogHandlers.routes())
                |> Router.merge(AdminCommerceHandlers.routes(jwtSecret));
        let enterpriseAdmin: Router[{Req, HttpError, Auth, Session, Random, Clock, Cache, CatalogStore, StoreSettingsStore, OrderStore, UserStore, PricingRuleStore, StoreViewStore, ProductExtrasStore, SalesDocStore, AdminSecurityStore, ModifierStore}] =
            Router.empty()
                |> Router.merge(AdminCommerceOpsHandlers.pricingAndContentRoutes())
                |> Router.merge(AdminCommerceOpsHandlers.salesAndSecurityRoutes());
        let expansionAdmin: Router[{Req, HttpError, Auth, Session, Random, Cache, CatalogStore, InventoryStore, StoreSettingsStore, OrderStore, ReturnStore, UserStore, StoreCreditAndSegmentStore, PostPurchaseStore, TransferAndMetaStore, SubscriptionStore, ContentAndAccessStore}] =
            Router.empty()
                |> Router.merge(AdminExpansionHandlers.commerceOpsRoutes())
                |> Router.merge(AdminExpansionHandlers.contentAndDataRoutes())
                |> Router.merge(AdminParityHandlers.routes());
        let base1: Router[{Req, HttpError, Auth, Session, Random, Clock, Cache, CatalogStore, InventoryStore, CollectionStore, ReviewStore, ShippingTaxStore, StoreSettingsStore, OrderStore, ReturnStore, DraftOrderStore, AnalyticsStore, WebhookStore, CartStore, UserStore, PricingRuleStore, StoreViewStore, ProductExtrasStore, SalesDocStore, AdminSecurityStore, ModifierStore, StoreCreditAndSegmentStore}] =
            Router.merge(enterpriseAdmin, coreAdmin);
        let base: Router[{Req, HttpError, Auth, Session, Random, Clock, Cache, CatalogStore, InventoryStore, CollectionStore, ReviewStore, ShippingTaxStore, StoreSettingsStore, OrderStore, ReturnStore, DraftOrderStore, AnalyticsStore, WebhookStore, CartStore, UserStore, PricingRuleStore, StoreViewStore, ProductExtrasStore, SalesDocStore, AdminSecurityStore, ModifierStore, StoreCreditAndSegmentStore, PostPurchaseStore, TransferAndMetaStore, SubscriptionStore, ContentAndAccessStore}] =
            Router.merge(expansionAdmin, base1);

        let withAcl: Router[{Req, HttpError, Auth, Session, Random, Clock, Cache, CatalogStore, InventoryStore, CollectionStore, ReviewStore, ShippingTaxStore, StoreSettingsStore, OrderStore, ReturnStore, DraftOrderStore, AnalyticsStore, WebhookStore, CartStore, UserStore, PricingRuleStore, StoreViewStore, ProductExtrasStore, SalesDocStore, AdminSecurityStore, ModifierStore, StoreCreditAndSegmentStore, PostPurchaseStore, TransferAndMetaStore, SubscriptionStore, ContentAndAccessStore}] =
            base |> Router.withMiddleware(enforceAdminAclMiddleware);
        let withRole: Router[{Req, HttpError, Auth, Session, Random, Clock, Cache, CatalogStore, InventoryStore, CollectionStore, ReviewStore, ShippingTaxStore, StoreSettingsStore, OrderStore, ReturnStore, DraftOrderStore, AnalyticsStore, WebhookStore, CartStore, UserStore, PricingRuleStore, StoreViewStore, ProductExtrasStore, SalesDocStore, AdminSecurityStore, ModifierStore, StoreCreditAndSegmentStore, PostPurchaseStore, TransferAndMetaStore, SubscriptionStore, ContentAndAccessStore}] =
            withAcl |> Router.withMiddleware(Auth.guardRole("admin"));
        let withCsrf: Router[{Req, HttpError, Auth, Session, Random, Clock, Cache, CatalogStore, InventoryStore, CollectionStore, ReviewStore, ShippingTaxStore, StoreSettingsStore, OrderStore, ReturnStore, DraftOrderStore, AnalyticsStore, WebhookStore, CartStore, UserStore, PricingRuleStore, StoreViewStore, ProductExtrasStore, SalesDocStore, AdminSecurityStore, ModifierStore, StoreCreditAndSegmentStore, PostPurchaseStore, TransferAndMetaStore, SubscriptionStore, ContentAndAccessStore}] =
            withRole |> Router.withMiddleware(Csrf.routeMiddleware(csrfCfg));
        withCsrf |> Router.withMiddleware(Auth.sessionOrRedirect("/login", Features.Auth.loadPrincipalByIdStr))
    }

    pub def consoleRoutes(
        csrfCfg: CsrfConfig
    ): Router[{Req, HttpError, Session, Random, CatalogStore, InventoryStore, StoreSettingsStore, OrderStore, UserStore, AdminSecurityStore}] =
        AdminConsole.routes()
            |> Router.withMiddleware(enforceAdminAclMiddleware)
            |> Router.withMiddleware(Auth.guardRole("admin"))
            |> Router.withMiddleware(Csrf.routeMiddleware(csrfCfg))
            |> Router.withMiddleware(Auth.sessionOrRedirect("/login", Features.Auth.loadPrincipalByIdStr))

    def requiredPermissionForAdminPath(path: String): Option[String] = {
        let p0 = String.stripPrefix({substr = "/admin"}, path) |> Option.getWithDefault(path);
        let p = String.stripPrefix({substr = "/console"}, p0) |> Option.getWithDefault(p0);
        if (String.startsWith({prefix = "/products"}, p) or
            String.startsWith({prefix = "/variants"}, p) or
            String.startsWith({prefix = "/categories"}, p) or
            String.startsWith({prefix = "/collections"}, p) or
            String.startsWith({prefix = "/inventory"}, p) or
            String.startsWith({prefix = "/transfers"}, p) or
            String.startsWith({prefix = "/custom-data"}, p) or
            String.startsWith({prefix = "/reviews"}, p))
            Some("catalog")
        else if (String.startsWith({prefix = "/orders"}, p) or
                 String.startsWith({prefix = "/invoices"}, p) or
                 String.startsWith({prefix = "/credit-memos"}, p) or
                 String.startsWith({prefix = "/returns"}, p) or
                 String.startsWith({prefix = "/abandoned-checkouts"}, p) or
                 String.startsWith({prefix = "/draft-orders"}, p))
            Some("sales")
        else if (String.startsWith({prefix = "/customers"}, p) or
                 String.startsWith({prefix = "/segments"}, p) or
                 String.startsWith({prefix = "/inquiries"}, p))
            Some("customers")
        else if (String.startsWith({prefix = "/pricing"}, p) or
                 String.startsWith({prefix = "/discounts"}, p) or
                 String.startsWith({prefix = "/gift-cards"}, p) or
                 String.startsWith({prefix = "/selling-plans"}, p) or
                 String.startsWith({prefix = "/subscriptions"}, p) or
                 String.startsWith({prefix = "/marketing-attribution"}, p) or
                 String.startsWith({prefix = "/search"}, p) or
                 String.startsWith({prefix = "/newsletter"}, p))
            Some("marketing")
        else if (String.startsWith({prefix = "/pages"}, p) or
                 String.startsWith({prefix = "/cms-blocks"}, p) or
                 String.startsWith({prefix = "/blog"}, p) or
                 String.startsWith({prefix = "/menus"}, p) or
                 String.startsWith({prefix = "/policies"}, p) or
                 String.startsWith({prefix = "/url-rewrites"}, p))
            Some("content")
        else if (String.startsWith({prefix = "/stores"}, p) or
                 String.startsWith({prefix = "/markets"}, p) or
                 String.startsWith({prefix = "/shipping"}, p) or
                 String.startsWith({prefix = "/settings"}, p))
            Some("stores")
        else if (String.startsWith({prefix = "/security"}, p) or
                 String.startsWith({prefix = "/2fa"}, p) or
                 String.startsWith({prefix = "/system"}, p) or
                 String.startsWith({prefix = "/activity"}, p) or
                 String.startsWith({prefix = "/webhooks"}, p))
            Some("system")
        else
            None
    }

    def enforceAdminAclMiddleware(next: Handler[ef]): Handler[ef + {Req, HttpError, Auth, AdminSecurityStore}] = () ->
        match requiredPermissionForAdminPath(Req.path()) {
            case None => next()
            case Some(perm) =>
                let uid = Int64.fromString(Auth.userId()) |> Option.getWithDefault(0i64);
                let roleCode = AdminSecurityStore.getUserAdminRole(uid);
                let allowed = match AdminSecurityStore.findAdminRole(roleCode) {
                    case Some(role) => Domain.roleHasPermission(perm, role)
                    case None       => roleCode == "super_admin"
                };
                if (allowed) next()
                else HttpError.forbidden("Admin role '${roleCode}' lacks required '${perm}' permission")
        }

    // =========================================================================
    // Overview, Orders, Payments, Fulfillments, Refunds, Returns & Drafts
    // =========================================================================

    pub def overviewPage(): View \ {Auth, Session, Random, CatalogStore, StoreSettingsStore, OrderStore, DraftOrderStore} = {
        let settings = StoreSettingsStore.getStoreSettings();
        let prods = CatalogStore.listAllProducts();
        let orders = OrderStore.listAllOrders();
        let drafts = DraftOrderStore.listDraftOrders();
        AdminViews.overviewPage(settings, Some(Auth.current()), prods, orders, drafts, Session.takeFlash("ok"), Session.takeFlash("err"))
    }

    pub def ordersPage(): View \ {Req, Auth, Session, Random, CatalogStore, StoreSettingsStore, OrderStore} = {
        let settings = StoreSettingsStore.getStoreSettings();
        let prods = CatalogStore.listAllProducts();
        let orders = OrderStore.listAllOrders();
        let statusFilter = Req.queryParam("status") |> Option.filter(s -> not String.isEmpty(String.trim(s)));
        AdminViews.ordersPage(settings, Some(Auth.current()), prods, orders, statusFilter, Session.takeFlash("ok"), Session.takeFlash("err"))
    }

    pub def exportOrdersCsv(): Response \ {OrderStore} = {
        let orders = OrderStore.listAllOrders();
        let headers = "order_number" :: "created_at" :: "customer_email" :: "shipping_name" ::
            "city" :: "region" :: "country" :: "currency" :: "payment_method" ::
            "financial_status" :: "fulfillment_status" :: "subtotal_cents" ::
            "discount_cents" :: "shipping_cents" :: "tax_cents" :: "gift_card_cents" ::
            "total_cents" :: "refunded_cents" :: Nil;
        let rows = List.map(o ->
            o#orderNumber :: o#createdAt :: o#customerEmail :: o#shippingName ::
            o#city :: o#stateRegion :: o#country :: o#currencyCode :: o#paymentMethod ::
            o#financialStatus :: o#fulfillmentStatus :: "${o#subtotalCents}" ::
            "${o#discountCents}" :: "${o#shippingCents}" :: "${o#taxCents}" :: "${o#giftCardCents}" ::
            "${o#totalCents}" :: "${o#refundedCents}" :: Nil
        , orders);
        Response.text(Csv.encodeTable(headers, rows))
            |> Response.withHeader("Content-Type", "text/csv; charset=utf-8")
            |> Response.withHeader("Content-Disposition", "attachment; filename=\"orders-export.csv\"")
    }

    pub def orderDetailPage(): View \ {Req, HttpError, Auth, Session, Random, CatalogStore, StoreSettingsStore, OrderStore, ReturnStore} = {
        let oid = Req.requireInt64Param("id");
        let order = OrderStore.findOrderById(oid) |> HttpError.orNotFound("Order #${oid} not found");
        let settings = StoreSettingsStore.getStoreSettings();
        let prods = CatalogStore.listAllProducts();
        let orders = OrderStore.listAllOrders();
        let items = OrderStore.listOrderItems(oid);
        let txs = OrderStore.listPaymentTransactions(oid);
        let fuls = OrderStore.listFulfillments(oid);
        let refs = OrderStore.listRefunds(oid);
        let evs = OrderStore.listOrderEvents(oid);
        AdminViews.orderDetailPage(settings, Some(Auth.current()), prods, orders, order, items, txs, fuls, refs, evs, Session.takeFlash("ok"), Session.takeFlash("err"))
    }

    pub def updateOrderStatus(): Response \ {Req, HttpError, Session, Random, OrderStore} = {
        let orderId = Req.requireInt64Param("id");
        let newStatus = Req.requireNonEmptyFormField("status");
        if (not List.memberOf(newStatus, Money.orderStatuses()))
            HttpError.badRequest("Invalid order status '${newStatus}'")
        else {
            let updated = OrderStore.updateOrderStatus(orderId, newStatus)
                |> HttpError.orNotFound("Order #${orderId} not found");
            if (Htmx.wantsFragment())
                Htmx.fragment(AdminViews.orderRowPartial(updated))
            else {
                Session.putFlash("ok", "Updated order ${updated#orderNumber} to '${updated#status}'.");
                Response.seeOther("/admin/orders")
            }
        }
    }

    pub def captureOrderPayment(): Response \ {Req, HttpError, Auth, Session, StoreSettingsStore, OrderStore} = {
        let oid = Req.requireInt64Param("id");
        match OrderStore.captureOrderPayment(oid, Auth.userName()) {
            case Ok(order) =>
                StoreSettingsStore.recordAudit(Auth.userName(), "order.capture", "order:${oid}", "Captured payment for ${order#orderNumber}");
                Session.putFlash("ok", "Payment captured for ${order#orderNumber}!");
                Response.seeOther("/admin/orders/${oid}")
            case Err(msg) =>
                Session.putFlash("err", msg);
                Response.seeOther("/admin/orders/${oid}")
        }
    }

    pub def fulfillOrder(): Response \ {Req, HttpError, Auth, Session, OrderStore} = {
        let oid = Req.requireInt64Param("id");
        let carrier = Req.optionalFormField("carrier") |> Option.getWithDefault("UPS") |> String.trim;
        let tracking = Req.optionalFormField("tracking_number") |> Option.getWithDefault("") |> String.trim;
        let qtyOpt = Req.optionalIntFormField("quantity");
        if (String.length(tracking) < 3) {
            Session.putFlash("err", "Tracking number must be at least 3 characters.");
            Response.seeOther("/admin/orders/${oid}")
        } else {
            match OrderStore.createFulfillment(oid, carrier, tracking, qtyOpt, Auth.userName()) {
                case Ok((order, ful)) =>
                    Session.putFlash("ok", "Fulfilled ${ful#itemCount} unit(s) for ${order#orderNumber} via ${ful#carrier} (${ful#trackingNumber}).");
                    Response.seeOther("/admin/orders/${oid}")
                case Err(FulfillError.OrderNotFound(_))      => HttpError.notFound("Order #${oid} not found")
                case Err(FulfillError.OrderCancelled)        => HttpError.conflict("Cannot fulfill a cancelled order")
                case Err(FulfillError.AlreadyFulfilled)      => HttpError.conflict("Order is already fully fulfilled")
                case Err(FulfillError.InvalidFulfillment(m)) => HttpError.badRequest(m)
            }
        }
    }

    pub def refundOrder(): Response \ {Req, HttpError, Auth, Session, Cache, StoreSettingsStore, OrderStore} = {
        let oid = Req.requireInt64Param("id");
        let amt = Req.requireInt64FormField("amount_cents");
        let restockType = Req.optionalFormField("restock_type") |> Option.getWithDefault("no_restock");
        let reason = Req.optionalFormField("reason") |> Option.getWithDefault("Merchant refund") |> String.trim;
        let safeReason = if (String.isEmpty(reason)) "Merchant refund" else reason;
        match OrderStore.createRefund(oid, amt, restockType, safeReason, Auth.userName()) {
            case Ok((order, ref)) =>
                Cache.clear();
                StoreSettingsStore.recordAudit(Auth.userName(), "order.refund", "order:${oid}", "Refunded ${Money.formatCents(ref#amountCents)} (${ref#restockType})");
                Session.putFlash("ok", "Refunded ${Money.formatCents(ref#amountCents)} on ${order#orderNumber} (${ref#restockType}).");
                Response.seeOther("/admin/orders/${oid}")
            case Err(RefundError.OrderNotFound(_))            => HttpError.notFound("Order #${oid} not found")
            case Err(RefundError.InvalidAmount(m))            => HttpError.badRequest(m)
            case Err(RefundError.ExceedsRefundableBalance(r)) => HttpError.conflict("Refund exceeds remaining refundable balance (${Money.formatCents(r)})")
            case Err(RefundError.AlreadyRefunded)             => HttpError.conflict("Order is already fully refunded")
        }
    }

    pub def cancelOrder(): Response \ {Req, HttpError, Auth, Session, Cache, StoreSettingsStore, OrderStore} = {
        let oid = Req.requireInt64Param("id");
        let restock = Req.optionalFormField("restock") != Some("0");
        let reason = Req.optionalFormField("reason") |> Option.getWithDefault("Cancelled by merchant");
        match OrderStore.cancelOrder(oid, restock, reason, Auth.userName()) {
            case Ok(order) =>
                Cache.clear();
                StoreSettingsStore.recordAudit(Auth.userName(), "order.cancel", "order:${oid}", "Cancelled ${order#orderNumber}");
                Session.putFlash("ok", "Order ${order#orderNumber} cancelled.");
                Response.seeOther("/admin/orders/${oid}")
            case Err(msg) => HttpError.conflict(msg)
        }
    }

    pub def holdOrder(): Response \ {Req, HttpError, Auth, Session, StoreSettingsStore, OrderStore} = {
        let oid = Req.requireInt64Param("id");
        let ord = OrderStore.findOrderById(oid) |> HttpError.orNotFound("Order #${oid} not found");
        if (ord#fulfillmentStatus == "cancelled" or ord#fulfillmentStatus == "fulfilled")
            HttpError.conflict("Cannot put a ${ord#fulfillmentStatus} order on hold")
        else {
            let _ = OrderStore.updateOrderStatus(oid, "on_hold");
            let _ = OrderStore.addOrderNote(oid, "Order placed on hold by ${Auth.userName()}", Auth.userName());
            StoreSettingsStore.recordAudit(Auth.userName(), "order.hold", "order:${oid}", "Placed ${ord#orderNumber} on hold");
            Session.putFlash("ok", "Order ${ord#orderNumber} placed on hold.");
            Response.seeOther("/admin/orders/${oid}")
        }
    }

    pub def unholdOrder(): Response \ {Req, HttpError, Auth, Session, StoreSettingsStore, OrderStore} = {
        let oid = Req.requireInt64Param("id");
        let ord = OrderStore.findOrderById(oid) |> HttpError.orNotFound("Order #${oid} not found");
        let restored = if (ord#financialStatus == "paid") "paid" else "pending";
        let _ = OrderStore.updateOrderStatus(oid, restored);
        let _ = OrderStore.addOrderNote(oid, "Order released from hold by ${Auth.userName()}", Auth.userName());
        StoreSettingsStore.recordAudit(Auth.userName(), "order.unhold", "order:${oid}", "Released ${ord#orderNumber} from hold");
        Session.putFlash("ok", "Order ${ord#orderNumber} released from hold.");
        Response.seeOther("/admin/orders/${oid}")
    }

    pub def addOrderNote(): Response \ {Req, HttpError, Auth, Session, OrderStore, SalesDocStore} = {
        let oid = Req.requireInt64Param("id");
        let note = Req.optionalFormField("note") |> Option.getWithDefault("") |> String.trim;
        let visToCust = Req.optionalFormField("visible_to_customer") == Some("1");
        if (not String.isEmpty(note)) {
            if (visToCust) {
                let _ = OrderStore.findOrderById(oid) |> HttpError.orNotFound("Order #${oid} not found");
                SalesDocStore.addCustomerOrderComment(oid, Auth.userName(), note, true);
                Session.putFlash("ok", "Customer-visible order update posted.")
            } else {
                let _ = OrderStore.addOrderNote(oid, note, Auth.userName())
                    |> HttpError.orNotFound("Order #${oid} not found");
                Session.putFlash("ok", "Timeline note posted.")
            }
        } else ();
        Response.seeOther("/admin/orders/${oid}")
    }

    // --- Returns / RMA ---

    pub def returnsPage(): View \ {Auth, Session, Random, CatalogStore, StoreSettingsStore, OrderStore, ReturnStore} = {
        let settings = StoreSettingsStore.getStoreSettings();
        let prods = CatalogStore.listAllProducts();
        let orders = OrderStore.listAllOrders();
        let returns = ReturnStore.listReturns();
        AdminViews.returnsPage(settings, Some(Auth.current()), prods, orders, returns, Session.takeFlash("ok"), Session.takeFlash("err"))
    }

    pub def resolveReturn(): Response \ {Req, HttpError, Auth, Session, Cache, StoreSettingsStore, OrderStore, ReturnStore, StoreCreditAndSegmentStore} = {
        let rid = Req.requireInt64Param("id");
        let decision = Req.optionalFormField("decision") |> Option.getWithDefault("approve");
        let refundCents = Req.optionalInt64FormField("refund_cents") |> Option.getWithDefault(0i64);
        let restock = Req.optionalFormField("restock") != Some("0");
        let toStoreCredit = Req.optionalFormField("refund_to_store_credit") == Some("1");
        let note = Req.optionalFormField("resolution_note") |> Option.getWithDefault("Processed by merchant");
        let cashRefundCents = if (toStoreCredit) 0i64 else Int64.max(0i64, refundCents);
        match ReturnStore.resolveReturn(rid, decision, cashRefundCents, restock, note, Auth.userName()) {
            case Ok(rr) =>
                let creditNote = if (toStoreCredit and decision == "approve" and refundCents > 0i64) {
                    match OrderStore.findOrderById(rr#orderId) |> Option.flatMap(o -> o#userId) {
                        case Some(uid) =>
                            let _ = StoreCreditAndSegmentStore.adjustStoreCredit(uid, refundCents, "return_credit", "Return #${rid} refunded to store credit", Auth.userName());
                            " Credited ${Money.formatCents(refundCents)} to customer Store Credit."
                        case None => ""
                    }
                } else "";
                Cache.clear();
                StoreSettingsStore.recordAudit(Auth.userName(), "return.resolve", "return:${rid}", "Return #${rid} -> ${rr#status}");
                Session.putFlash("ok", "Return #${rid} updated to '${rr#status}'.${creditNote}");
                Response.seeOther("/admin/returns")
            case Err(msg) =>
                Session.putFlash("err", msg);
                Response.seeOther("/admin/returns")
        }
    }

    // --- Draft Orders ---

    pub def draftOrdersPage(): View \ {Auth, Session, Random, CatalogStore, InventoryStore, StoreSettingsStore, OrderStore, DraftOrderStore} = {
        let settings = StoreSettingsStore.getStoreSettings();
        let prods = CatalogStore.listAllProducts();
        let orders = OrderStore.listAllOrders();
        let drafts = DraftOrderStore.listDraftOrders();
        let variants = InventoryStore.listAllVariants()
            |> List.filterMap(v -> List.find(p -> p#id == v#productId, prods) |> Option.map(p -> (p, v)));
        AdminViews.draftOrdersPage(settings, Some(Auth.current()), prods, orders, drafts, variants, Session.takeFlash("ok"), Session.takeFlash("err"))
    }

    pub def createDraftOrder(): Response \ {Req, HttpError, Session, DraftOrderStore} = {
        let name = Req.optionalFormField("customer_name") |> Option.getWithDefault("") |> String.trim;
        let email = Req.optionalFormField("customer_email") |> Option.getWithDefault("") |> String.trim;
        let vid = Req.requireInt64FormField("variant_id");
        let qty = Req.optionalIntFormField("quantity") |> Option.getWithDefault(1) |> Int32.max(1);
        let note = Req.optionalFormField("note") |> Option.getWithDefault("") |> String.trim;
        if (String.isEmpty(name) or String.isEmpty(email)) {
            Session.putFlash("err", "Customer name and email are required.");
            Response.seeOther("/admin/draft-orders")
        } else {
            match DraftOrderStore.createDraftOrder(email, name, vid, qty, note) {
                case Ok(d) =>
                    Session.putFlash("ok", "Created draft order ${d#draftNumber} (${Money.formatCents(d#totalCents)}).");
                    Response.seeOther("/admin/draft-orders")
                case Err(e) =>
                    Session.putFlash("err", e);
                    Response.seeOther("/admin/draft-orders")
            }
        }
    }

    pub def sendDraftInvoice(): Response \ {Req, HttpError, Session, DraftOrderStore} = {
        let did = Req.requireInt64Param("id");
        let d = DraftOrderStore.sendDraftInvoice(did) |> HttpError.orNotFound("Draft order #${did} not found");
        Session.putFlash("ok", "Invoice email queued for ${d#draftNumber} (${d#customerEmail}).");
        Response.seeOther("/admin/draft-orders")
    }

    pub def completeDraftOrder(): Response \ {Req, HttpError, Auth, Session, Cache, DraftOrderStore} = {
        let did = Req.requireInt64Param("id");
        match DraftOrderStore.completeDraftOrderAtomic(did, Auth.userName()) {
            case Ok(order) =>
                Cache.clear();
                Session.putFlash("ok", "Draft converted to Order ${order#orderNumber}!");
                Response.seeOther("/admin/orders/${order#id}")
            case Err(DraftOrderError.DraftNotFound(_))         => HttpError.notFound("Draft order #${did} not found")
            case Err(DraftOrderError.AlreadyCompleted)         => HttpError.conflict("Draft order already completed")
            case Err(DraftOrderError.EmptyDraft)               => HttpError.badRequest("Draft order has no line items")
            case Err(DraftOrderError.InsufficientStock(nm, q)) => HttpError.conflict("Insufficient stock for '${nm}' (requested ${q})")
        }
    }

}
