pub mod Features.Admin.AdminConsole {
    use Features.Catalog.CatalogStore
    use Features.Catalog.InventoryStore
    use Features.Catalog.StoreSettingsStore
    use Features.Checkout.OrderStore
    use Shared.Domain.{
        AdminAuditEntry, Category, FulfillError, NewProduct, NewVariant,
        Order, Product, ProductVariant, RefundError, UpdateProductInput, UpdateVariantInput
    }
    use Shared.Money
    use weft::Weft.Admin
    use weft::Weft.Admin.Action
    use weft::Weft.Admin.AdminSite
    use weft::Weft.Admin.Audit.AuditEntry
    use weft::Weft.Admin.Field
    use weft::Weft.Admin.Filter
    use weft::Weft.Admin.Inline
    use weft::Weft.Admin.Resource
    use weft::Weft.Admin.Resource.AdminPanel
    use weft::Weft.Admin.Types
    use weft::Weft.Admin.Types.ActionOutcome
    use weft::Weft.Admin.Types.CascadeImpact
    use weft::Weft.Admin.Types.ListQuery
    use weft::Weft.Admin.Types.LookupOption
    use weft::Weft.Admin.Types.Tone
    use weft::Weft.Auth
    use weft::Weft.Codec
    use weft::Weft.HttpError
    use weft::Weft.Random
    use weft::Weft.Req
    use weft::Weft.Router
    use weft::Weft.Session

    // =========================================================================
    // Typed Form Codecs for Admin Console Resources & Actions
    // =========================================================================

    type alias CategoryForm = {
        slug        = String,
        name        = String,
        description = String
    }

    type alias ProductForm = {
        name            = String,
        sku             = String,
        slug            = String,
        category        = String,
        vendor          = String,
        status          = String,
        tags            = String,
        priceCents      = Int64,
        stock           = Int32,
        description     = String,
        metaTitle       = String,
        metaDescription = String
    }

    type alias VariantForm = {
        title       = String,
        sku         = String,
        priceCents  = Int64,
        stock       = Int32,
        weightGrams = Int32
    }

    type alias RefundActionInput = {
        amountCents = Int64,
        reason      = String
    }

    type alias FulfillActionInput = {
        carrier        = String,
        trackingNumber = String
    }

    def categoryFormCodec(): Codec[CategoryForm] =
        Codec.obj("CategoryForm", sl -> nm -> descOpt -> { slug = sl, name = nm, description = Option.getWithDefault("", descOpt) })
            |> Codec.reqField("slug", f -> f#slug, Codec.nonEmptyString())
            |> Codec.reqField("name", f -> f#name, Codec.nonEmptyString())
            |> Codec.optField("description", f -> Some(f#description), Codec.string())
            |> Codec.finish

    def productFormCodec(): Codec[ProductForm] =
        Codec.obj("ProductForm", nm -> sku -> sl -> cat -> venOpt -> st -> tgsOpt -> pr -> stk -> descOpt -> mtOpt -> mdOpt -> {
            name            = nm,
            sku             = sku,
            slug            = sl,
            category        = cat,
            vendor          = Option.getWithDefault("Weft Electronics", venOpt),
            status          = st,
            tags            = Option.getWithDefault("", tgsOpt),
            priceCents      = pr,
            stock           = stk,
            description     = Option.getWithDefault("", descOpt),
            metaTitle       = Option.getWithDefault("", mtOpt),
            metaDescription = Option.getWithDefault("", mdOpt)
        })
            |> Codec.reqField("name", f -> f#name, Codec.nonEmptyString())
            |> Codec.reqField("sku", f -> f#sku, Codec.nonEmptyString())
            |> Codec.reqField("slug", f -> f#slug, Codec.nonEmptyString())
            |> Codec.reqField("category", f -> f#category, Codec.nonEmptyString())
            |> Codec.optField("vendor", f -> Some(f#vendor), Codec.string())
            |> Codec.reqField("status", f -> f#status, Codec.oneOf("active" :: "draft" :: "archived" :: Nil))
            |> Codec.optField("tags", f -> Some(f#tags), Codec.string())
            |> Codec.reqField("priceCents", f -> f#priceCents, Codec.int64() |> Codec.minInt64(1i64))
            |> Codec.reqField("stock", f -> f#stock, Codec.int32() |> Codec.minInt(0))
            |> Codec.optField("description", f -> Some(f#description), Codec.string())
            |> Codec.optField("metaTitle", f -> Some(f#metaTitle), Codec.string())
            |> Codec.optField("metaDescription", f -> Some(f#metaDescription), Codec.string())
            |> Codec.finish

    def variantFormCodec(): Codec[VariantForm] =
        Codec.obj("VariantForm", ti -> sku -> pr -> stk -> wtOpt -> {
            title = ti, sku = sku, priceCents = pr, stock = stk, weightGrams = Option.getWithDefault(250, wtOpt)
        })
            |> Codec.reqField("title", f -> f#title, Codec.nonEmptyString())
            |> Codec.reqField("sku", f -> f#sku, Codec.nonEmptyString())
            |> Codec.reqField("priceCents", f -> f#priceCents, Codec.int64() |> Codec.minInt64(1i64))
            |> Codec.reqField("stock", f -> f#stock, Codec.int32() |> Codec.minInt(0))
            |> Codec.optField("weightGrams", f -> Some(f#weightGrams), Codec.int32())
            |> Codec.finish

    def refundInputCodec(): Codec[RefundActionInput] =
        Codec.obj("RefundActionInput", amt -> rsn -> { amountCents = amt, reason = rsn })
            |> Codec.reqField("amountCents", f -> f#amountCents, Codec.int64() |> Codec.minInt64(1i64))
            |> Codec.reqField("reason", f -> f#reason, Codec.nonEmptyString())
            |> Codec.finish

    def fulfillInputCodec(): Codec[FulfillActionInput] =
        Codec.obj("FulfillActionInput", car -> trk -> { carrier = car, trackingNumber = trk })
            |> Codec.reqField("carrier", f -> f#carrier, Codec.nonEmptyString())
            |> Codec.reqField("trackingNumber", f -> f#trackingNumber, Codec.nonEmptyString())
            |> Codec.finish

    def paginateList(items: List[a], lq: ListQuery): (List[a], Int64) = {
        let total = Int32.toInt64(List.length(items));
        let lim = Types.queryPerPage(lq);
        let off = (Types.queryPage(lq) - 1) * lim;
        (items |> List.drop(off) |> List.take(lim), total)
    }

    def statusTone(st: String): Tone = match st {
        case "active"              => Tone.Success
        case "paid"                => Tone.Success
        case "fulfilled"           => Tone.Success
        case "authorized"          => Tone.Info
        case "partially_fulfilled" => Tone.Info
        case "partially_refunded"  => Tone.Warning
        case "draft"               => Tone.Warning
        case "on_hold"             => Tone.Warning
        case "unfulfilled"         => Tone.Neutral
        case "refunded"            => Tone.Danger
        case "cancelled"           => Tone.Danger
        case "voided"              => Tone.Danger
        case "archived"            => Tone.Neutral
        case _                     => Tone.Neutral
    }

    // =========================================================================
    // 1. Categories Panel (`CatalogStore` + `StoreSettingsStore`)
    // =========================================================================

    def categoriesPanel(): AdminPanel[{CatalogStore, StoreSettingsStore}] = {
        let listFn = (_actor, lq) -> {
            let all = CatalogStore.listCategories();
            let q = String.toLowerCase(Types.querySearch(lq));
            let filtered = if (String.isEmpty(q)) all
                           else List.filter(c ->
                               String.contains({substr = q}, String.toLowerCase(c#name)) or
                               String.contains({substr = q}, String.toLowerCase(c#slug)),
                               all
                           );
            let (slice, total) = paginateList(filtered, lq);
            Types.makeListResult(slice, total, Types.queryPage(lq), Types.queryPerPage(lq))
        };
        let getFn = (_actor, id) ->
            CatalogStore.listCategories() |> List.find(c -> c#id == id);
        let createFn = (actor, f) -> {
            let cid = CatalogStore.createCategory(Money.slugify(f#slug), f#name, f#description);
            StoreSettingsStore.recordAudit(Auth.principalName(actor), "console.category.create", "categories/${cid}", f#name);
            Ok(cid)
        };
        let deleteFn = (actor, id) -> {
            if (CatalogStore.deleteCategory(id)) {
                StoreSettingsStore.recordAudit(Auth.principalName(actor), "console.category.delete", "categories/${id}", "Deleted category #${id}");
                Ok(())
            } else {
                Err("Category #${id} could not be deleted.")
            }
        };
        let impactFn = id -> {
            match CatalogStore.listCategories() |> List.find(c -> c#id == id) {
                case None => Nil
                case Some(cat) =>
                    let count = CatalogStore.listAllProducts()
                        |> List.count(p -> String.toLowerCase(p#category) == String.toLowerCase(cat#name) or String.toLowerCase(p#category) == String.toLowerCase(cat#slug));
                    if (count > 0)
                        CascadeImpact.CascadeImpact({ tableLabel = "Products in category", count = Int32.toInt64(count) }) :: Nil
                    else
                        Nil
            }
        };
        let lookupFn = (_actor, qText, lim) -> {
            let q = String.toLowerCase(String.trim(qText));
            CatalogStore.listCategories()
                |> List.filter(c -> String.isEmpty(q) or String.contains({substr = q}, String.toLowerCase(c#name)))
                |> List.take(lim)
                |> List.map(c -> LookupOption.LookupOption({
                    value = c#name,
                    label = c#name,
                    hint  = Some(c#slug)
                }))
        };

        let res: Resource[Int64, Category, CategoryForm, {CatalogStore, StoreSettingsStore}] =
            Resource.make("categories", "Categories", "Category", c -> "${c#id}", Int64.fromString, listFn, getFn)
                |> Resource.withDescription("Storefront taxonomy categories with FK lookup and product impact preview.")
                |> Resource.withRowTitle(c -> c#name)
                |> Resource.withSearchable(true)
                |> Resource.withColumns(
                    Field.link("name", "Category", c -> c#name) ::
                    Field.code("slug", "Slug", c -> c#slug) ::
                    Field.truncate("description", "Description", 56, c -> c#description) ::
                    Nil
                )
                |> Resource.withForm(categoryFormCodec(), c -> { slug = c#slug, name = c#name, description = c#description })
                |> Resource.withWidget("description", Field.textarea(3))
                |> Resource.onCreate(createFn)
                |> Resource.onDelete(deleteFn)
                |> Resource.withImpactPreview(impactFn)
                |> Resource.withLookup(lookupFn)
                |> Resource.withCsvExport;

        Admin.panel(res)
    }

    // =========================================================================
    // 2. Products + HTMX Variants Inline (`CatalogStore` + `InventoryStore`)
    // =========================================================================

    def productsPanel(): AdminPanel[{CatalogStore, InventoryStore, StoreSettingsStore}] = {
        let listFn = (_actor, lq) -> {
            let all = CatalogStore.listAllProducts();
            let q = String.toLowerCase(Types.querySearch(lq));
            let matchedSearch = if (String.isEmpty(q)) all
                else List.filter(p ->
                    String.contains({substr = q}, String.toLowerCase(p#name)) or
                    String.contains({substr = q}, String.toLowerCase(p#sku)) or
                    String.contains({substr = q}, String.toLowerCase(p#category)),
                    all
                );
            let stCounts = List.foldLeft((m, p) ->
                Map.insert(p#status, Map.getWithDefault(p#status, 0i64, m) + 1i64, m),
                Map.empty(), matchedSearch
            );
            let filtered = match Types.queryFilter("status", lq) {
                case Some(st) => List.filter(p -> p#status == st, matchedSearch)
                case None     => matchedSearch
            };
            let (slice, total) = paginateList(filtered, lq);
            Types.makeListResult(slice, total, Types.queryPage(lq), Types.queryPerPage(lq))
                |> Types.withFacetCounts(Map.singleton("status", stCounts))
        };

        let getFn = (_actor, pid) -> CatalogStore.findById(pid);

        let createFn = (actor, f) -> {
            let spec: NewProduct = {
                sku                 = f#sku,
                slug                = Money.slugify(f#slug),
                name                = f#name,
                category            = f#category,
                vendor              = f#vendor,
                status              = f#status,
                tags                = f#tags,
                description         = f#description,
                metaTitle           = f#metaTitle,
                metaDescription     = f#metaDescription,
                priceCents          = f#priceCents,
                compareAtPriceCents = None,
                stock               = f#stock,
                image               = None
            };
            let pid = CatalogStore.createProduct(spec);
            StoreSettingsStore.recordAudit(Auth.principalName(actor), "console.product.create", "products/${pid}", f#name);
            Ok(pid)
        };

        let updateFn = (actor, pid, f) -> {
            let inp: UpdateProductInput = {
                name                = f#name,
                category            = f#category,
                vendor              = f#vendor,
                status              = f#status,
                tags                = f#tags,
                description         = f#description,
                metaTitle           = f#metaTitle,
                metaDescription     = f#metaDescription,
                priceCents          = f#priceCents,
                compareAtPriceCents = None
            };
            match CatalogStore.updateProduct(pid, inp) {
                case Some(_) =>
                    let _ = CatalogStore.updateStock(pid, f#stock);
                    StoreSettingsStore.recordAudit(Auth.principalName(actor), "console.product.update", "products/${pid}", f#name);
                    Ok(())
                case None =>
                    Err("Product #${pid} not found.")
            }
        };

        let deleteFn = (actor, pid) -> {
            if (CatalogStore.deleteProduct(pid)) {
                StoreSettingsStore.recordAudit(Auth.principalName(actor), "console.product.delete", "products/${pid}", "Deleted product #${pid}");
                Ok(())
            } else {
                Err("Product #${pid} could not be deleted.")
            }
        };

        let archiveAct = Action.make("archive", "Archive Product", p -> {
            let _ = CatalogStore.updateProductStatus(p#id, "archived");
            StoreSettingsStore.recordAudit("console", "console.product.archive", "products/${p#id}", p#name);
            ActionOutcome.OkMessage("Archived ${p#name}.")
        }) |> Action.visibleWhen(p -> p#status != "archived");

        let activateAct = Action.make("activate", "Set Active", p -> {
            let _ = CatalogStore.updateProductStatus(p#id, "active");
            StoreSettingsStore.recordAudit("console", "console.product.activate", "products/${p#id}", p#name);
            ActionOutcome.OkMessage("Activated ${p#name}.")
        }) |> Action.withTone(Tone.Primary) |> Action.visibleWhen(p -> p#status != "active");

        let variantsInline = Inline.hasMany(
            "variants", "Product Variants", "Variant",
            variantFormCodec(),
            v -> "${v#id}",
            Int64.fromString,
            pid -> InventoryStore.listVariants(pid)
        )
            |> Inline.toForm(v -> { title = v#title, sku = v#sku, priceCents = v#priceCents, stock = v#stock, weightGrams = v#weightGrams })
            |> Inline.columns(
                Field.text("title", "Title", v -> v#title) ::
                Field.code("sku", "SKU", v -> v#sku) ::
                Field.money("price", "Price", "$", v -> v#priceCents) ::
                Field.int("stock", "Stock", v -> v#stock) ::
                Nil
            )
            |> Inline.widget("priceCents", Field.moneyCents("$"))
            |> Inline.onCreate((pid, vf) -> {
                let nv: NewVariant = {
                    productId           = pid,
                    title               = vf#title,
                    sku                 = vf#sku,
                    option1             = vf#title,
                    option2             = "",
                    priceCents          = vf#priceCents,
                    compareAtPriceCents = None,
                    costCents           = 0i64,
                    stock               = vf#stock,
                    trackInventory      = true,
                    weightGrams         = vf#weightGrams
                };
                let vid = InventoryStore.createVariant(nv);
                Ok("Added variant #${vid} (${vf#sku}).")
            })
            |> Inline.onUpdate((_pid, vid, vf) -> {
                let inp: UpdateVariantInput = {
                    title               = vf#title,
                    sku                 = vf#sku,
                    priceCents          = vf#priceCents,
                    compareAtPriceCents = None,
                    costCents           = 0i64,
                    stock               = vf#stock,
                    trackInventory      = true,
                    weightGrams         = vf#weightGrams
                };
                match InventoryStore.updateVariant(vid, inp) {
                    case Some(_) => Ok("Updated variant ${vf#sku}.")
                    case None    => Err("Variant #${vid} not found.")
                }
            })
            |> Inline.onDelete((_pid, vid) -> {
                if (InventoryStore.deleteVariant(vid)) Ok("Removed variant #${vid}.")
                else Err("Variant #${vid} could not be removed.")
            })
            |> Inline.finish;

        let res: Resource[Int64, Product, ProductForm, {CatalogStore, InventoryStore, StoreSettingsStore}] =
            Resource.make("products", "Products", "Product", p -> "${p#id}", Int64.fromString, listFn, getFn)
                |> Resource.withDescription("Catalog products with fieldsets, category FK lookup, and HTMX variant inlines.")
                |> Resource.withRowTitle(p -> p#name)
                |> Resource.withSearchable(true)
                |> Resource.withColumns(
                    Field.thumb("image", "", p -> if (p#hasImage) "/media/products/${p#id}" else "") ::
                    Field.link("name", "Product", p -> p#name) ::
                    Field.code("sku", "SKU", p -> p#sku) ::
                    Field.text("category", "Category", p -> p#category) ::
                    Field.money("price", "Price", "$", p -> p#priceCents) ::
                    Field.int("stock", "Stock", p -> p#stock) ::
                    Field.badge("status", "Status", p -> statusTone(p#status), p -> p#status) ::
                    Nil
                )
                |> Resource.withFilter(Filter.enumFacet("status", "Status", "active" :: "draft" :: "archived" :: Nil))
                |> Resource.withForm(productFormCodec(), p -> {
                    name = p#name, sku = p#sku, slug = p#slug, category = p#category,
                    vendor = p#vendor, status = p#status, tags = p#tags, priceCents = p#priceCents,
                    stock = p#stock, description = p#description, metaTitle = p#metaTitle, metaDescription = p#metaDescription
                })
                |> Resource.withFieldsets(
                    Field.fieldset("Catalog Identity", "name" :: "sku" :: "slug" :: "category" :: "vendor" :: "status" :: "tags" :: Nil) ::
                    Field.fieldset("Pricing & Inventory", "priceCents" :: "stock" :: "description" :: Nil) ::
                    Field.collapsibleFieldset("SEO Metadata", "metaTitle" :: "metaDescription" :: Nil) ::
                    Nil
                )
                |> Resource.withWidget("category", Field.fkLookup("/admin/console/categories/_lookup", c -> c))
                |> Resource.withWidget("priceCents", Field.moneyCents("$"))
                |> Resource.withWidget("description", Field.textarea(4))
                |> Resource.onCreate(createFn)
                |> Resource.onUpdate(updateFn)
                |> Resource.onDelete(deleteFn)
                |> Resource.withRowAction(activateAct)
                |> Resource.withRowAction(archiveAct)
                |> Resource.withInline(variantsInline)
                |> Resource.withCsvExport;

        Admin.panel(res)
    }

    // =========================================================================
    // 3. Orders Panel — Read-Only Raw Table + Domain Action Modals (`OrderStore`)
    // =========================================================================

    def ordersPanel(): AdminPanel[{OrderStore, StoreSettingsStore}] = {
        let listFn = (_actor, lq) -> {
            let all = OrderStore.listAllOrders();
            let q = String.toLowerCase(Types.querySearch(lq));
            let matchedSearch = if (String.isEmpty(q)) all
                else List.filter(o ->
                    String.contains({substr = q}, String.toLowerCase(o#orderNumber)) or
                    String.contains({substr = q}, String.toLowerCase(o#customerEmail)) or
                    String.contains({substr = q}, String.toLowerCase(o#shippingName)),
                    all
                );
            let finCounts = List.foldLeft((m, o) ->
                Map.insert(o#financialStatus, Map.getWithDefault(o#financialStatus, 0i64, m) + 1i64, m),
                Map.empty(), matchedSearch
            );
            let fulCounts = List.foldLeft((m, o) ->
                Map.insert(o#fulfillmentStatus, Map.getWithDefault(o#fulfillmentStatus, 0i64, m) + 1i64, m),
                Map.empty(), matchedSearch
            );
            let f1 = match Types.queryFilter("financial", lq) {
                case Some(st) => List.filter(o -> o#financialStatus == st, matchedSearch)
                case None     => matchedSearch
            };
            let f2 = match Types.queryFilter("fulfillment", lq) {
                case Some(st) => List.filter(o -> o#fulfillmentStatus == st, f1)
                case None     => f1
            };
            let (slice, total) = paginateList(f2, lq);
            Types.makeListResult(slice, total, Types.queryPage(lq), Types.queryPerPage(lq))
                |> Types.withFacetCounts(Map#{"financial" => finCounts, "fulfillment" => fulCounts})
        };

        let getFn = (_actor, oid) -> OrderStore.findOrderById(oid);

        let captureAct = Action.confirm("capture", "Capture Payment", "Capture authorized funds for this order?", o ->
            match OrderStore.captureOrderPayment(o#id, "admin-console") {
                case Ok(_)    =>
                    StoreSettingsStore.recordAudit("admin-console", "console.order.capture", "orders/${o#id}", o#orderNumber);
                    ActionOutcome.OkMessage("Captured payment for ${o#orderNumber}.")
                case Err(msg) => ActionOutcome.ErrMessage(msg)
            }
        ) |> Action.withTone(Tone.Primary) |> Action.visibleWhen(o -> o#financialStatus == "authorized");

        let refundAct = Action.withForm("refund", "Issue Refund", refundInputCodec(), (o, inp) ->
            match OrderStore.createRefund(o#id, inp#amountCents, "no_restock", inp#reason, "admin-console") {
                case Ok(_) =>
                    StoreSettingsStore.recordAudit("admin-console", "console.order.refund", "orders/${o#id}", "${o#orderNumber} (${Money.formatCents(inp#amountCents)})");
                    ActionOutcome.OkMessage("Issued refund of ${Money.formatCents(inp#amountCents)} for ${o#orderNumber}.")
                case Err(RefundError.OrderNotFound(_))            => ActionOutcome.ErrMessage("Order not found.")
                case Err(RefundError.InvalidAmount(m))            => ActionOutcome.ErrMessage(m)
                case Err(RefundError.ExceedsRefundableBalance(r)) => ActionOutcome.ErrMessage("Exceeds refundable balance (${Money.formatCents(r)} remaining).")
                case Err(RefundError.AlreadyRefunded)             => ActionOutcome.ErrMessage("Order is already fully refunded.")
            }
        )
            |> Action.withTone(Tone.Danger)
            |> Action.withDescription("Refunds through the active PaymentGateway and updates the order ledger.")
            |> Action.visibleWhen(o -> o#financialStatus == "paid" or o#financialStatus == "partially_refunded");

        let fulfillAct = Action.withForm("fulfill", "Ship & Fulfill", fulfillInputCodec(), (o, inp) ->
            match OrderStore.createFulfillment(o#id, inp#carrier, inp#trackingNumber, None, "admin-console") {
                case Ok(_) =>
                    StoreSettingsStore.recordAudit("admin-console", "console.order.fulfill", "orders/${o#id}", "${inp#carrier} ${inp#trackingNumber}");
                    ActionOutcome.OkMessage("Created shipment (${inp#carrier} · ${inp#trackingNumber}) for ${o#orderNumber}.")
                case Err(FulfillError.OrderNotFound(_))         => ActionOutcome.ErrMessage("Order not found.")
                case Err(FulfillError.AlreadyFulfilled)         => ActionOutcome.ErrMessage("Order is already fulfilled.")
                case Err(FulfillError.InvalidFulfillment(m))    => ActionOutcome.ErrMessage(m)
                case Err(FulfillError.OrderCancelled)           => ActionOutcome.ErrMessage("Order is cancelled.")
            }
        )
            |> Action.withTone(Tone.Primary)
            |> Action.visibleWhen(o -> o#fulfillmentStatus == "unfulfilled" or o#fulfillmentStatus == "partially_fulfilled");

        let cancelAct = Action.confirm("cancel", "Cancel Order", "Cancel this order and restock items?", o ->
            match OrderStore.cancelOrder(o#id, true, "Cancelled via Admin Console", "admin-console") {
                case Ok(_)    => ActionOutcome.OkMessage("Cancelled ${o#orderNumber}.")
                case Err(msg) => ActionOutcome.ErrMessage(msg)
            }
        ) |> Action.withTone(Tone.Danger) |> Action.visibleWhen(o -> o#status != "cancelled");

        let bulkHold = Action.bulk("hold", "Place on Hold", ids -> {
            List.forEach(oid -> { let _ = OrderStore.updateOrderStatus(oid, "on_hold"); () }, ids);
            ActionOutcome.OkMessage("Placed ${List.length(ids)} order(s) on hold.")
        });

        let res: Resource[Int64, Order, Unit, {OrderStore, StoreSettingsStore}] =
            Resource.make("orders", "Orders", "Order", o -> "${o#id}", Int64.fromString, listFn, getFn)
                |> Resource.withDescription("Effect-backed order console: mutations execute real PaymentGateway & Fulfillment workflows.")
                |> Resource.withRowTitle(o -> o#orderNumber)
                |> Resource.withSearchable(true)
                |> Resource.withColumns(
                    Field.link("order_number", "Order", o -> o#orderNumber) ::
                    Field.text("email", "Customer", o -> o#customerEmail) ::
                    Field.money("total", "Total", "$", o -> o#totalCents) ::
                    Field.badge("financial", "Payment", o -> statusTone(o#financialStatus), o -> o#financialStatus) ::
                    Field.badge("fulfillment", "Fulfillment", o -> statusTone(o#fulfillmentStatus), o -> o#fulfillmentStatus) ::
                    Nil
                )
                |> Resource.withFilter(Filter.enumFacet("financial", "Payment Status", "authorized" :: "paid" :: "partially_refunded" :: "refunded" :: "voided" :: Nil))
                |> Resource.withFilter(Filter.enumFacet("fulfillment", "Fulfillment", "unfulfilled" :: "partially_fulfilled" :: "fulfilled" :: Nil))
                |> Resource.withDetailHeader(o ->
                    Types.detailMetaWithBadge(o#orderNumber, statusTone(o#financialStatus), o#financialStatus)
                        |> Types.withDetailSubtitle("${o#customerEmail} · Status: ${o#status} · Fulfillment: ${o#fulfillmentStatus}")
                )
                |> Resource.withDetailCards(o ->
                    let sym = Money.currencySymbolFor(o#currencyCode);
                    Types.detailCardKv("Order Totals",
                        ("Subtotal", Money.formatCentsIn(sym, o#subtotalCents)) ::
                        ("Discount", Money.formatCentsIn(sym, o#discountCents)) ::
                        ("Shipping", Money.formatCentsIn(sym, o#shippingCents)) ::
                        ("Tax", Money.formatCentsIn(sym, o#taxCents)) ::
                        ("Refunded", Money.formatCentsIn(sym, o#refundedCents)) ::
                        ("Total", Money.formatCentsIn(sym, o#totalCents)) ::
                        Nil
                    ) ::
                    Types.detailCardKv("Customer & Shipping",
                        ("Email", o#customerEmail) ::
                        ("Recipient", o#shippingName) ::
                        ("Address", "${o#address}, ${o#city} ${o#postalCode}, ${o#country}") ::
                        ("Method", o#shippingMethod) ::
                        ("Payment", o#paymentMethod) ::
                        Nil
                    ) ::
                    Nil
                )
                |> Resource.withRowAction(captureAct)
                |> Resource.withRowAction(fulfillAct)
                |> Resource.withRowAction(refundAct)
                |> Resource.withRowAction(cancelAct)
                |> Resource.withBulkAction(bulkHold)
                |> Resource.withCsvExport;

        Admin.panel(res)
    }

    // =========================================================================
    // 4. Merchant Activity Log Panel (`StoreSettingsStore`)
    // =========================================================================

    def activityPanel(): AdminPanel[{StoreSettingsStore}] = {
        let listFn = (_actor, lq) -> {
            let all = StoreSettingsStore.listAuditLog(200);
            let q = String.toLowerCase(Types.querySearch(lq));
            let filtered = if (String.isEmpty(q)) all
                else List.filter(e ->
                    String.contains({substr = q}, String.toLowerCase(e#action)) or
                    String.contains({substr = q}, String.toLowerCase(e#resource)) or
                    String.contains({substr = q}, String.toLowerCase(e#detail)),
                    all
                );
            let (slice, total) = paginateList(filtered, lq);
            Types.makeListResult(slice, total, Types.queryPage(lq), Types.queryPerPage(lq))
        };
        let getFn = (_actor, id) ->
            StoreSettingsStore.listAuditLog(200) |> List.find(e -> e#id == id);

        let res: Resource[Int64, AdminAuditEntry, Unit, {StoreSettingsStore}] =
            Resource.make("activity", "Activity Log", "Event", e -> "${e#id}", Int64.fromString, listFn, getFn)
                |> Resource.withDescription("Audit log of merchant administrative actions.")
                |> Resource.withBadge("Audit")
                |> Resource.withRowTitle(e -> "${e#action} · ${e#resource}")
                |> Resource.withSearchable(true)
                |> Resource.withColumns(
                    Field.code("action", "Action", e -> e#action) ::
                    Field.text("actor", "Actor", e -> e#actor) ::
                    Field.code("resource", "Resource", e -> e#resource) ::
                    Field.truncate("detail", "Detail", 64, e -> e#detail) ::
                    Field.text("created_at", "Timestamp", e -> e#createdAt) ::
                    Nil
                );
        Admin.panel(res)
    }

    // =========================================================================
    // Composed `Weft.Admin` Console Router (`/admin/console`)
    // =========================================================================

    pub def site(): AdminSite[{CatalogStore, InventoryStore, StoreSettingsStore, OrderStore}] =
        Admin.make("Weft Electronics Console")
            |> Admin.withBasePath("/admin/console")
            |> Admin.withHomeLink("Classic Admin", "/admin")
            |> Admin.withHtmxUrl(None)
            |> Admin.withDashboardKpis(() -> {
                let orders = OrderStore.listAllOrders();
                let products = CatalogStore.listAllProducts();
                let cats = CatalogStore.listCategories();
                let netRev = List.foldLeft(
                    (acc, o) -> acc + (if (o#financialStatus != "voided") o#totalCents - o#refundedCents else 0i64),
                    0i64, orders
                );
                Types.kpi("Net Revenue", Money.formatCents(netRev), "${List.length(orders)} order(s)") |> Types.kpiWithLink("/admin/console/orders") ::
                Types.kpi("Products", "${List.length(products)}", "With HTMX variant inlines") |> Types.kpiWithLink("/admin/console/products") ::
                Types.kpi("Categories", "${List.length(cats)}", "Taxonomy & FK lookups") |> Types.kpiWithLink("/admin/console/categories") ::
                Nil
            })
            |> Admin.withRecentActivity(() ->
                StoreSettingsStore.listAuditLog(8) |> List.map(e -> {
                    let parts = String.splitOn({substr = "/"}, e#resource);
                    let (rSlug, rId) = match parts {
                        case s :: idStr :: _ => (s, idStr)
                        case _               => (e#resource, "")
                    };
                    AuditEntry.AuditEntry({
                        id           = e#id,
                        occurredAtMs = 0i64,
                        actorId      = e#actor,
                        actorName    = e#actor,
                        resourceSlug = rSlug,
                        recordId     = rId,
                        action       = e#action,
                        summary      = if (String.isEmpty(e#detail)) e#action else e#detail,
                        diffJson     = "[]"
                    })
                })
            )
            |> Admin.register("Catalog", categoriesPanel())
            |> Admin.register("Catalog", productsPanel())
            |> Admin.register("Commerce", ordersPanel())
            |> Admin.register("Operations", activityPanel())

    pub def routes(): Router[{Req, HttpError, Session, Random, Auth, CatalogStore, InventoryStore, StoreSettingsStore, OrderStore}] =
        Admin.toRouter(site())

}
