pub mod Features.Admin.AdminCatalogHandlers {
    use Features.Admin.AdminCatalogViews
    use Features.Catalog.CatalogStore
    use Features.Catalog.CollectionStore
    use Features.Catalog.InventoryStore
    use Features.Catalog.ReviewStore
    use Features.Catalog.StoreSettingsStore
    use Features.Checkout.OrderStore
    use Shared.Csv
    use Shared.Domain.{NewCollection, NewProduct, NewVariant, ProductImage, UpdateProductInput, UpdateVariantInput}
    use Shared.Money
    use weft::Weft.Auth
    use weft::Weft.Cache
    use weft::Weft.HtmlDoc
    use weft::Weft.Htmx
    use weft::Weft.HttpError
    use weft::Weft.MultipartForm
    use weft::Weft.Random
    use weft::Weft.Req
    use weft::Weft.Response
    use weft::Weft.Router
    use weft::Weft.Session
    use weft::Weft.UploadedFile
    use weft::Weft.Validate
    use weft::Weft.ValidationErrors

    pub def routes(): Router[{Req, HttpError, Auth, Session, Random, Cache, CatalogStore, InventoryStore, CollectionStore, ReviewStore, StoreSettingsStore, OrderStore}] =
        Router.empty()
            |> Router.get("/products", productsPage)
            |> Router.get("/products/export.csv", exportProductsCsv)
            |> Router.post("/products/import", importProductsCsv)
            |> Router.get("/products/new", newProductPage)
            |> Router.post("/products", createProduct)
            |> Router.get("/products/:id/edit", editProductPage)
            |> Router.post("/products/:id", updateProduct)
            |> Router.post("/products/:id/delete", deleteProduct)
            |> Router.post("/products/:id/stock", updateStock)
            |> Router.post("/products/:id/images", uploadProductImage)
            |> Router.post("/products/:id/images/:imgId/delete", deleteProductImage)
            |> Router.post("/products/:id/variants", createVariant)
            |> Router.post("/variants/:id/update", updateVariant)
            |> Router.post("/variants/:id/delete", deleteVariant)
            |> Router.post("/variants/:id/adjust", adjustVariantStock)
            |> Router.get("/categories", categoriesPage)
            |> Router.post("/categories", createCategory)
            |> Router.post("/categories/:id/delete", deleteCategory)
            |> Router.get("/inventory", inventoryPage)
            |> Router.post("/inventory/locations", createLocation)
            |> Router.get("/collections", collectionsPage)
            |> Router.post("/collections", createCollection)
            |> Router.get("/collections/:id", collectionEditPage)
            |> Router.post("/collections/:id", updateCollection)
            |> Router.post("/collections/:id/products/add", addCollectionProduct)
            |> Router.post("/collections/:id/products/:pid/remove", removeCollectionProduct)
            |> Router.get("/reviews", reviewsPage)
            |> Router.post("/reviews/:id/status", setReviewStatus)
            |> Router.post("/reviews/:id/delete", deleteReview)

    // =========================================================================
    // Products, Multi-Image Gallery, Variants & CSV Import/Export
    // =========================================================================

    pub def productsPage(): HtmlDoc \ {Req, Auth, Session, Random, CatalogStore, StoreSettingsStore, OrderStore} = {
        let settings = StoreSettingsStore.getStoreSettings();
        let prods = CatalogStore.listAllProducts();
        let cats = CatalogStore.listCategories();
        let orders = OrderStore.listAllOrders();
        let catFilter = Req.queryParam("category") |> Option.filter(s -> not String.isEmpty(String.trim(s)));
        let stockFilter = Req.queryParam("stock") |> Option.filter(s -> not String.isEmpty(String.trim(s)));
        AdminCatalogViews.productsPage(settings, Some(Auth.current()), prods, cats, orders, catFilter, stockFilter, Session.takeFlash("ok"), Session.takeFlash("err"))
    }

    pub def exportProductsCsv(): Response \ {CatalogStore} = {
        let prods = CatalogStore.listAllProducts();
        let headers = "sku" :: "slug" :: "name" :: "category" :: "vendor" :: "status" :: "tags" :: "price_cents" :: "compare_at_price_cents" :: "stock" :: "description" :: Nil;
        let rows = List.map(p ->
            p#sku :: p#slug :: p#name :: p#category :: p#vendor :: p#status :: p#tags ::
            "${p#priceCents}" :: (Option.map(c -> "${c}", p#compareAtPriceCents) |> Option.getWithDefault("")) ::
            "${p#stock}" :: p#description :: Nil
        , prods);
        Response.text(Csv.encodeTable(headers, rows))
            |> Response.withHeader("Content-Type", "text/csv; charset=utf-8")
            |> Response.withHeader("Content-Disposition", "attachment; filename=\"products-export.csv\"")
    }

    pub def importProductsCsv(): Response \ {Req, HttpError, Auth, Session, Cache, CatalogStore, StoreSettingsStore} = {
        let csvText = Req.optionalFormField("csv_data") |> Option.getWithDefault("");
        let rows = Csv.parseWithHeaders(csvText);
        if (List.isEmpty(rows)) {
            Session.putFlash("err", "CSV import requires a header row and at least one product row.");
            Response.seeOther("/admin/products")
        } else {
            let (created, updated, errs) = List.foldLeft((acc, row) -> {
                let (cCnt, uCnt, errList) = acc;
                let sku = Map.getWithDefault("sku", "", row) |> String.trim |> String.toUpperCase;
                let name = Map.getWithDefault("name", "", row) |> String.trim;
                let cat = Map.getWithDefault("category", "featured", row) |> String.trim;
                let vendor = Map.getWithDefault("vendor", "Store Brand", row) |> String.trim;
                let status = Map.getWithDefault("status", "active", row) |> String.trim;
                let tags = Map.getWithDefault("tags", "", row) |> String.trim;
                let desc = Map.getWithDefault("description", name, row) |> String.trim;
                let priceOpt = Map.get("price_cents", row) |> Option.flatMap(Int64.fromString) |> Option.filter(p -> p > 0i64);
                let cmpOpt = Map.get("compare_at_price_cents", row) |> Option.flatMap(Int64.fromString) |> Option.filter(p -> p > 0i64);
                let stock = Map.get("stock", row) |> Option.flatMap(Int32.fromString) |> Option.getWithDefault(0) |> Int32.max(0);
                match priceOpt {
                    case None => (cCnt, uCnt, "Skipped '${sku}': invalid price_cents" :: errList)
                    case Some(_) if String.isEmpty(sku) or String.isEmpty(name) =>
                        (cCnt, uCnt, "Skipped row with blank SKU or name" :: errList)
                    case Some(priceCents) =>
                        let slugRaw = Map.getWithDefault("slug", "", row) |> String.trim;
                        let slug = if (String.isEmpty(slugRaw)) Money.slugify(name) else Money.slugify(slugRaw);
                        match CatalogStore.findBySlug(slug) {
                            case Some(existing) =>
                                let _ = CatalogStore.updateProduct(existing#id, {
                                    name = name, category = cat, vendor = vendor, status = status, tags = tags,
                                    description = desc, metaTitle = name, metaDescription = desc,
                                    priceCents = priceCents, compareAtPriceCents = cmpOpt
                                });
                                let _ = CatalogStore.updateStock(existing#id, stock);
                                (cCnt, uCnt + 1, errList)
                            case None =>
                                let _ = CatalogStore.createProduct({
                                    sku = sku, slug = slug, name = name, category = cat, vendor = vendor,
                                    status = status, tags = tags, description = desc,
                                    metaTitle = name, metaDescription = desc,
                                    priceCents = priceCents, compareAtPriceCents = cmpOpt, stock = stock, image = None
                                });
                                (cCnt + 1, uCnt, errList)
                        }
                }
            }, (0, 0, Nil), rows);
            Cache.clear();
            StoreSettingsStore.recordAudit(Auth.userName(), "catalog.csv_import", "products", "Created ${created}, updated ${updated}, errors ${List.length(errs)}");
            if (List.isEmpty(errs))
                Session.putFlash("ok", "CSV imported: ${created} created, ${updated} updated.")
            else
                Session.putFlash("ok", "CSV imported: ${created} created, ${updated} updated (${List.length(errs)} row(s) skipped).");
            Response.seeOther("/admin/products")
        }
    }

    pub def newProductPage(): HtmlDoc \ {Auth, Session, Random, CatalogStore, StoreSettingsStore, OrderStore} = {
        let settings = StoreSettingsStore.getStoreSettings();
        let prods = CatalogStore.listAllProducts();
        let cats = CatalogStore.listCategories();
        let orders = OrderStore.listAllOrders();
        AdminCatalogViews.newProductPage(settings, Some(Auth.current()), prods, cats, orders, Session.takeFlash("ok"), Session.takeFlash("err"))
    }

    pub def editProductPage(): HtmlDoc \ {Req, HttpError, Auth, Session, Random, CatalogStore, InventoryStore, StoreSettingsStore, OrderStore} = {
        let pid = Req.requireInt64Param("id");
        let prod = CatalogStore.findById(pid) |> HttpError.orNotFound("Product #${pid} not found");
        let settings = StoreSettingsStore.getStoreSettings();
        let variants = InventoryStore.listVariants(pid);
        let gallery = CatalogStore.listProductImages(pid);
        let cats = CatalogStore.listCategories();
        let prods = CatalogStore.listAllProducts();
        let orders = OrderStore.listAllOrders();
        AdminCatalogViews.editProductPage(settings, Some(Auth.current()), prods, cats, orders, prod, variants, gallery, Session.takeFlash("ok"), Session.takeFlash("err"))
    }

    pub def createProduct(): Response \ {Req, HttpError, Auth, Session, Cache, CatalogStore, StoreSettingsStore} = {
        let mp = Req.multipartForm();
        let res = Validate.toResult(() -> {
            let sku = Validate.requireNonEmpty("sku", MultipartForm.field("sku", mp)) |> String.toUpperCase;
            let name = Validate.requireNonEmpty("name", MultipartForm.field("name", mp)) |> Validate.minLength("name", 2);
            let cat = Validate.requireNonEmpty("category", MultipartForm.field("category", mp));
            let desc = Validate.requireNonEmpty("description", MultipartForm.field("description", mp));
            let price = Validate.requireInt64("price_cents", MultipartForm.field("price_cents", mp)) |> Validate.positiveInt64("price_cents");
            let stock = Validate.requireInt("stock", MultipartForm.field("stock", mp)) |> Validate.minInt("stock", 0);
            (sku, name, cat, desc, price, stock)
        });
        match res {
            case Err(errs) =>
                Session.putFlash("err", "Product validation failed: ${ValidationErrors.summary(errs)}");
                Response.seeOther("/admin/products/new")
            case Ok((sku, name, cat, desc, price, stock)) =>
                let settings = StoreSettingsStore.getStoreSettings();
                let vendor = MultipartForm.field("vendor", mp) |> Option.getWithDefault(settings#storeName) |> String.trim;
                let tags = MultipartForm.field("tags", mp) |> Option.getWithDefault("") |> String.trim;
                let metaTitle = MultipartForm.field("meta_title", mp) |> Option.getWithDefault(name) |> String.trim;
                let metaDesc = MultipartForm.field("meta_description", mp) |> Option.getWithDefault(desc) |> String.trim;
                let imgOpt: Option[ProductImage] = MultipartForm.file("image", mp)
                    |> Option.filter(f -> UploadedFile.size(f) > 0)
                    |> Option.map(f -> { mime = UploadedFile.contentType(f), data = UploadedFile.data(f) });
                let spec: NewProduct = {
                    sku = sku, slug = Money.slugify(name), name = name, category = cat,
                    vendor = vendor, status = "active", tags = tags, description = desc,
                    metaTitle = metaTitle, metaDescription = metaDesc,
                    priceCents = price, compareAtPriceCents = None, stock = stock, image = imgOpt
                };
                let newId = CatalogStore.createProduct(spec);
                Cache.clear();
                StoreSettingsStore.recordAudit(Auth.userName(), "product.create", "product:${newId}", "Created '${name}' (${sku})");
                Session.putFlash("ok", "Created product #${newId} (${name}).");
                Response.seeOther("/admin/products")
        }
    }

    pub def updateProduct(): Response \ {Req, HttpError, Auth, Session, Cache, CatalogStore, StoreSettingsStore} = {
        let pid = Req.requireInt64Param("id");
        let form = Req.formParams();
        let name = Map.getWithDefault("name", "", form) |> String.trim;
        let cat = Map.getWithDefault("category", "coffee", form) |> String.trim;
        let vendor = Map.getWithDefault("vendor", "Store Brand", form) |> String.trim;
        let status = Map.getWithDefault("status", "active", form) |> String.trim;
        let tags = Map.getWithDefault("tags", "", form) |> String.trim;
        let desc = Map.getWithDefault("description", "", form) |> String.trim;
        let metaTitle = Map.getWithDefault("meta_title", name, form) |> String.trim;
        let metaDesc = Map.getWithDefault("meta_description", desc, form) |> String.trim;
        let price = Map.getWithDefault("price_cents", "0", form) |> Int64.fromString |> Option.getWithDefault(0i64);
        let cmpOpt = Map.get("compare_at_price_cents", form)
            |> Option.flatMap(s -> Int64.fromString(String.trim(s)))
            |> Option.filter(c -> c > 0i64);
        if (String.length(name) < 2 or price <= 0i64) {
            Session.putFlash("err", "Product title and positive price are required.");
            Response.seeOther("/admin/products/${pid}/edit")
        } else {
            let inp: UpdateProductInput = {
                name = name, category = cat, vendor = vendor, status = status,
                tags = tags, description = desc, metaTitle = metaTitle, metaDescription = metaDesc,
                priceCents = price, compareAtPriceCents = cmpOpt
            };
            let _ = CatalogStore.updateProduct(pid, inp) |> HttpError.orNotFound("Product #${pid} not found");
            Cache.clear();
            StoreSettingsStore.recordAudit(Auth.userName(), "product.update", "product:${pid}", "Updated '${name}'");
            Session.putFlash("ok", "Saved changes to '${name}'.");
            Response.seeOther("/admin/products/${pid}/edit")
        }
    }

    pub def deleteProduct(): Response \ {Req, HttpError, Auth, Session, Cache, CatalogStore, StoreSettingsStore} = {
        let pid = Req.requireInt64Param("id");
        let _ = CatalogStore.deleteProduct(pid);
        Cache.clear();
        StoreSettingsStore.recordAudit(Auth.userName(), "product.delete", "product:${pid}", "Deleted product #${pid}");
        Session.putFlash("ok", "Deleted product #${pid}.");
        Response.seeOther("/admin/products")
    }

    pub def updateStock(): Response \ {Req, HttpError, Session, Random, Cache, CatalogStore} = {
        let pid = Req.requireInt64Param("id");
        let newStock = Req.requireIntFormField("stock");
        let _ = CatalogStore.updateStock(pid, newStock);
        Cache.clear();
        let prod = CatalogStore.findById(pid) |> HttpError.orNotFound("Product #${pid} not found");
        if (Htmx.wantsFragment())
            Htmx.fragment(AdminCatalogViews.stockFormPartial(prod))
        else {
            Session.putFlash("ok", "Updated stock for ${prod#name} to ${prod#stock}.");
            Response.seeOther("/admin/products")
        }
    }

    pub def uploadProductImage(): Response \ {Req, HttpError, Session, Cache, CatalogStore} = {
        let pid = Req.requireInt64Param("id");
        let _ = CatalogStore.findById(pid) |> HttpError.orNotFound("Product #${pid} not found");
        let mp = Req.multipartForm();
        let alt = MultipartForm.field("alt_text", mp) |> Option.getWithDefault("") |> String.trim;
        match MultipartForm.file("image", mp) |> Option.filter(f -> UploadedFile.size(f) > 0) {
            case None =>
                Session.putFlash("err", "Please choose an image file to upload.");
                Response.seeOther("/admin/products/${pid}/edit")
            case Some(f) =>
                let _ = CatalogStore.addProductImage(pid, UploadedFile.contentType(f), UploadedFile.data(f), alt);
                Cache.clear();
                Session.putFlash("ok", "Uploaded gallery photo.");
                Response.seeOther("/admin/products/${pid}/edit")
        }
    }

    pub def deleteProductImage(): Response \ {Req, HttpError, Session, Cache, CatalogStore} = {
        let pid = Req.requireInt64Param("id");
        let imgId = Req.requireInt64Param("imgId");
        let _ = CatalogStore.deleteProductImage(imgId);
        Cache.clear();
        Session.putFlash("ok", "Removed gallery image.");
        Response.seeOther("/admin/products/${pid}/edit")
    }

    pub def createVariant(): Response \ {Req, HttpError, Session, Cache, CatalogStore, InventoryStore} = {
        let pid = Req.requireInt64Param("id");
        let _ = CatalogStore.findById(pid) |> HttpError.orNotFound("Product #${pid} not found");
        let title = Req.requireNonEmptyFormField("title");
        let sku = Req.requireNonEmptyFormField("sku") |> String.toUpperCase;
        let price = Req.requireInt64FormField("price_cents");
        let cost = Req.optionalInt64FormField("cost_cents") |> Option.getWithDefault(price / 2i64);
        let stock = Req.optionalIntFormField("stock") |> Option.getWithDefault(0);
        let trackInv = Req.optionalFormField("track_inventory") != Some("0");
        let wt = Req.optionalIntFormField("weight_grams") |> Option.getWithDefault(250);
        let spec: NewVariant = {
            productId = pid, title = title, sku = sku, option1 = title, option2 = "",
            priceCents = Int64.max(1i64, price), compareAtPriceCents = None,
            costCents = Int64.max(0i64, cost), stock = Int32.max(0, stock),
            trackInventory = trackInv, weightGrams = Int32.max(1, wt)
        };
        let _ = InventoryStore.createVariant(spec);
        Cache.clear();
        Session.putFlash("ok", "Added variant '${title}' (${sku}).");
        Response.seeOther("/admin/products/${pid}/edit")
    }

    pub def updateVariant(): Response \ {Req, HttpError, Session, Cache, InventoryStore} = {
        let vid = Req.requireInt64Param("id");
        let v = InventoryStore.findVariantById(vid) |> HttpError.orNotFound("Variant #${vid} not found");
        let title = Req.optionalFormField("title") |> Option.getWithDefault(v#title) |> String.trim;
        let sku = Req.optionalFormField("sku") |> Option.getWithDefault(v#sku) |> String.trim |> String.toUpperCase;
        let price = Req.optionalInt64FormField("price_cents") |> Option.getWithDefault(v#priceCents);
        let cost = Req.optionalInt64FormField("cost_cents") |> Option.getWithDefault(v#costCents);
        let stock = Req.optionalIntFormField("stock") |> Option.getWithDefault(v#stock);
        let wt = Req.optionalIntFormField("weight_grams") |> Option.getWithDefault(v#weightGrams);
        let trackInv = Req.optionalFormField("track_inventory") != Some("0");
        let inp: UpdateVariantInput = {
            title = title, sku = sku, priceCents = Int64.max(1i64, price),
            compareAtPriceCents = v#compareAtPriceCents, costCents = Int64.max(0i64, cost),
            stock = Int32.max(0, stock), trackInventory = trackInv, weightGrams = Int32.max(1, wt)
        };
        let _ = InventoryStore.updateVariant(vid, inp);
        Cache.clear();
        Session.putFlash("ok", "Updated variant '${title}'.");
        Response.seeOther("/admin/products/${v#productId}/edit")
    }

    pub def deleteVariant(): Response \ {Req, HttpError, Session, Cache, InventoryStore} = {
        let vid = Req.requireInt64Param("id");
        let v = InventoryStore.findVariantById(vid) |> HttpError.orNotFound("Variant #${vid} not found");
        if (InventoryStore.deleteVariant(vid)) {
            Cache.clear();
            Session.putFlash("ok", "Deleted variant '${v#title}'.")
        } else {
            Session.putFlash("err", "Cannot delete the last remaining variant on a product.")
        };
        Response.seeOther("/admin/products/${v#productId}/edit")
    }

    // =========================================================================
    // Categories, Multi-Location Inventory, Collections & Review Moderation
    // =========================================================================

    pub def categoriesPage(): HtmlDoc \ {Auth, Session, Random, CatalogStore, StoreSettingsStore, OrderStore} = {
        let settings = StoreSettingsStore.getStoreSettings();
        let prods = CatalogStore.listAllProducts();
        let orders = OrderStore.listAllOrders();
        let cats = CatalogStore.listCategories();
        AdminCatalogViews.categoriesPage(settings, Some(Auth.current()), prods, orders, cats, Session.takeFlash("ok"), Session.takeFlash("err"))
    }

    pub def createCategory(): Response \ {Req, HttpError, Session, Cache, CatalogStore} = {
        let name = Req.requireNonEmptyFormField("name") |> String.trim;
        let rawSlug = Req.optionalFormField("slug") |> Option.getWithDefault("") |> String.trim;
        let slug = if (String.isEmpty(rawSlug)) Money.slugify(name) else Money.slugify(rawSlug);
        let desc = Req.optionalFormField("description") |> Option.getWithDefault("") |> String.trim;
        let parentIdOpt = Req.optionalFormField("parent_id") |> Option.flatMap(s -> Int64.fromString(String.trim(s)));
        let _ = CatalogStore.createSubCategory(slug, name, desc, parentIdOpt);
        Cache.clear();
        Session.putFlash("ok", "Created category '${name}' (${slug}).");
        Response.seeOther("/admin/categories")
    }

    pub def deleteCategory(): Response \ {Req, HttpError, Session, Cache, CatalogStore} = {
        let id = Req.requireInt64Param("id");
        let _ = CatalogStore.deleteCategory(id);
        Cache.clear();
        Session.putFlash("ok", "Deleted category.");
        Response.seeOther("/admin/categories")
    }

    pub def inventoryPage(): HtmlDoc \ {Auth, Session, Random, CatalogStore, InventoryStore, StoreSettingsStore, OrderStore} = {
        let settings = StoreSettingsStore.getStoreSettings();
        let prods = CatalogStore.listAllProducts();
        let orders = OrderStore.listAllOrders();
        let allVars = InventoryStore.listAllVariants()
            |> List.filterMap(v -> List.find(p -> p#id == v#productId, prods) |> Option.map(p -> (p, v)));
        let locs = InventoryStore.listLocations();
        let adjs = InventoryStore.listRecentAdjustments(30);
        AdminCatalogViews.inventoryPage(settings, Some(Auth.current()), prods, orders, allVars, locs, adjs, Session.takeFlash("ok"), Session.takeFlash("err"))
    }

    pub def createLocation(): Response \ {Req, HttpError, Session, InventoryStore} = {
        let name = Req.requireNonEmptyFormField("name");
        let city = Req.optionalFormField("city") |> Option.getWithDefault("");
        let country = Req.optionalFormField("country") |> Option.getWithDefault("");
        let _ = InventoryStore.createLocation(name, city, country);
        Session.putFlash("ok", "Added warehouse location '${name}'.");
        Response.seeOther("/admin/inventory")
    }

    pub def adjustVariantStock(): Response \ {Req, HttpError, Session, Random, Cache, CatalogStore, InventoryStore} = {
        let vid = Req.requireInt64Param("id");
        let delta = Req.requireIntFormField("delta");
        let reason = Req.optionalFormField("reason") |> Option.getWithDefault("correction");
        let loc = Req.optionalFormField("location_name") |> Option.getWithDefault("");
        let updated = InventoryStore.adjustVariantStock(vid, delta, reason, loc, "Admin inventory adjustment")
            |> HttpError.orNotFound("Variant #${vid} not found");
        Cache.clear();
        let prod = CatalogStore.findById(updated#productId) |> HttpError.orNotFound("Product not found");
        let locs = InventoryStore.listLocations();
        if (Htmx.wantsFragment())
            Htmx.fragment(AdminCatalogViews.variantInventoryRowPartial(prod, updated, locs))
        else {
            Session.putFlash("ok", "Adjusted ${updated#sku} by ${delta} -> ${updated#stock} available.");
            Response.seeOther("/admin/inventory")
        }
    }

    pub def collectionsPage(): HtmlDoc \ {Auth, Session, Random, CatalogStore, CollectionStore, StoreSettingsStore, OrderStore} = {
        let settings = StoreSettingsStore.getStoreSettings();
        let prods = CatalogStore.listAllProducts();
        let orders = OrderStore.listAllOrders();
        let cols = CollectionStore.listCollections();
        AdminCatalogViews.collectionsPage(settings, Some(Auth.current()), prods, orders, cols, Session.takeFlash("ok"), Session.takeFlash("err"))
    }

    pub def createCollection(): Response \ {Req, HttpError, Session, CollectionStore} = {
        let title = Req.requireNonEmptyFormField("title");
        let desc = Req.optionalFormField("description") |> Option.getWithDefault("");
        let ctype = Req.optionalFormField("collection_type") |> Option.getWithDefault("smart");
        let rf = Req.optionalFormField("rule_field") |> Option.filter(s -> not String.isEmpty(String.trim(s)));
        let rv = Req.optionalFormField("rule_value") |> Option.filter(s -> not String.isEmpty(String.trim(s)));
        let spec: NewCollection = {
            handle = Money.slugify(title), title = title, description = desc,
            collectionType = ctype, ruleField = if (ctype == "smart") rf else None,
            ruleValue = if (ctype == "smart") rv else None
        };
        let _ = CollectionStore.createCollection(spec);
        Session.putFlash("ok", "Created collection '${title}'.");
        Response.seeOther("/admin/collections")
    }

    pub def collectionEditPage(): HtmlDoc \ {Req, HttpError, Auth, Session, Random, CatalogStore, CollectionStore, StoreSettingsStore, OrderStore} = {
        let cid = Req.requireInt64Param("id");
        let col = CollectionStore.findCollectionById(cid) |> HttpError.orNotFound("Collection #${cid} not found");
        let settings = StoreSettingsStore.getStoreSettings();
        let prods = CatalogStore.listAllProducts();
        let orders = OrderStore.listAllOrders();
        let members = CollectionStore.listProductsInCollection(col);
        AdminCatalogViews.collectionEditPage(settings, Some(Auth.current()), prods, orders, col, members, Session.takeFlash("ok"), Session.takeFlash("err"))
    }

    pub def updateCollection(): Response \ {Req, HttpError, Session, CollectionStore} = {
        let cid = Req.requireInt64Param("id");
        let title = Req.requireNonEmptyFormField("title");
        let desc = Req.optionalFormField("description") |> Option.getWithDefault("");
        let rf = Req.optionalFormField("rule_field") |> Option.filter(s -> not String.isEmpty(String.trim(s)));
        let rv = Req.optionalFormField("rule_value") |> Option.filter(s -> not String.isEmpty(String.trim(s)));
        let _ = CollectionStore.updateCollection(cid, title, desc, rf, rv);
        Session.putFlash("ok", "Updated collection '${title}'.");
        Response.seeOther("/admin/collections/${cid}")
    }

    pub def addCollectionProduct(): Response \ {Req, HttpError, Session, CollectionStore} = {
        let cid = Req.requireInt64Param("id");
        let pid = Req.requireInt64FormField("product_id");
        CollectionStore.addProductToCollection(cid, pid);
        Session.putFlash("ok", "Added product to collection.");
        Response.seeOther("/admin/collections/${cid}")
    }

    pub def removeCollectionProduct(): Response \ {Req, HttpError, Session, CollectionStore} = {
        let cid = Req.requireInt64Param("id");
        let pid = Req.requireInt64Param("pid");
        CollectionStore.removeProductFromCollection(cid, pid);
        Session.putFlash("ok", "Removed product from collection.");
        Response.seeOther("/admin/collections/${cid}")
    }

    pub def reviewsPage(): HtmlDoc \ {Auth, Session, Random, CatalogStore, ReviewStore, StoreSettingsStore, OrderStore} = {
        let settings = StoreSettingsStore.getStoreSettings();
        let prods = CatalogStore.listAllProducts();
        let orders = OrderStore.listAllOrders();
        let reviews = ReviewStore.listAllReviews();
        AdminCatalogViews.reviewsPage(settings, Some(Auth.current()), prods, orders, reviews, Session.takeFlash("ok"), Session.takeFlash("err"))
    }

    pub def setReviewStatus(): Response \ {Req, HttpError, Session, ReviewStore} = {
        let rid = Req.requireInt64Param("id");
        let st = Req.optionalFormField("status") |> Option.getWithDefault("hidden");
        let _ = ReviewStore.setReviewStatus(rid, if (st == "published") "published" else "hidden");
        Session.putFlash("ok", "Updated review visibility to '${st}'.");
        Response.seeOther("/admin/reviews")
    }

    pub def deleteReview(): Response \ {Req, HttpError, Session, ReviewStore} = {
        let rid = Req.requireInt64Param("id");
        let _ = ReviewStore.deleteReview(rid);
        Session.putFlash("ok", "Deleted review #${rid}.");
        Response.seeOther("/admin/reviews")
    }

}
