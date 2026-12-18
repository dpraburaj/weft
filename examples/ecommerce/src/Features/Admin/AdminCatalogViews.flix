mod Features.Admin.AdminCatalogViews {
    use Features.Admin.AdminViews.{countLowStock, countPendingOrders}
    use Shared.Domain.{
        Category, Collection, InventoryAdjustment, InventoryLocation, Order,
        Product, ProductImageMeta, ProductReview, ProductVariant, StoreSettings
    }
    use Shared.Money
    use weft::Weft.Csrf
    use weft::Weft.HtmlDoc
    use weft::Weft.Principal
    use weft::Weft.Random
    use weft::Weft.Session
    use weft::Weft.View
    use weft::Weft.View.{
        a, action, attr, button, cls, clsIf, div, each, for_, form, frag,
        h1Text, h2Text, h3Text, href, hxPost, hxSwap, hxTarget, id, img, input,
        label, link, method, name, option, p, placeholder, select_, selected,
        span, spanText, strongText, table, tbody, td, tdText, text, textarea,
        thText, thead, tr, type_, value, when
    }

    // =========================================================================
    // 1. Products List + CSV Export & Bulk CSV Import
    // =========================================================================

    pub def productsPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        allProducts: List[Product],
        categories: List[Category],
        orders: List[Order],
        catFilter: Option[String],
        stockFilter: Option[String],
        flashOk: Option[String],
        flashErr: Option[String]
    ): HtmlDoc \ {Session, Random} = {
        let csrfTok = Csrf.token();
        let sym = settings#currencySymbol;
        let filtered1 = match catFilter {
            case Some(c) => List.filter(p -> p#category == c, allProducts)
            case None    => allProducts
        };
        let shown = match stockFilter {
            case Some("low") => List.filter(p -> p#stock <= 5, filtered1)
            case _           => filtered1
        };
        let bodyView = frag(Vector#{
            div(Vector#{
                cls("admin-page-head"),
                div(Vector#{ h1Text("Products"), p(Vector#{ cls("muted"), text("Manage catalog items, variants, stock, SEO metadata, and bulk CSV import/export.") }) }),
                div(Vector#{
                    cls("admin-head-actions"),
                    a(Vector#{ cls("admin-btn-ghost"), href("/admin/products/export.csv"), text("Export CSV") }),
                    a(Vector#{ cls("admin-btn-primary"), href("/admin/products/new"), text("Add product") })
                })
            }),
            div(Vector#{
                cls("admin-filter-pills"),
                a(Vector#{ cls("filter-pill"), clsIf(Option.isEmpty(catFilter) and Option.isEmpty(stockFilter), "active"), href("/admin/products"), text("All (${List.length(allProducts)})") }),
                each(categories, c ->
                    a(Vector#{ cls("filter-pill"), clsIf(catFilter == Some(c#slug), "active"), href("/admin/products?category=${c#slug}"), text(c#name) })
                ),
                a(Vector#{ cls("filter-pill"), clsIf(stockFilter == Some("low"), "active"), href("/admin/products?stock=low"), text("Low Stock") })
            }),
            div(Vector#{
                cls("admin-card"),
                table(Vector#{
                    thead(Vector#{ tr(Vector#{ thText("Product"), thText("Category"), thText("Status"), thText("Price"), thText("Quick Stock"), thText("Actions") }) }),
                    tbody(Vector#{
                        each(shown, prod ->
                            tr(Vector#{
                                td(Vector#{ strongText(prod#name), div(Vector#{ cls("mono-meta"), text("${prod#sku} · ${prod#variantCount} variant(s)") }) }),
                                tdText(prod#category),
                                td(Vector#{ Shared.Layout.statusChip(prod#status) }),
                                td(Vector#{ cls("tabular"), text(Money.formatCentsIn(sym, prod#priceCents)) }),
                                td(Vector#{ renderStockForm(csrfTok, prod) }),
                                td(Vector#{
                                    a(Vector#{ cls("btn btn-secondary btn-sm"), href("/admin/products/${prod#id}/edit"), text("Edit") })
                                })
                            })
                        )
                    })
                })
            }),
            div(Vector#{
                cls("admin-card"),
                attr("style", "margin-top:1rem"),
                h2Text("Bulk Product Status Update"),
                form(Vector#{
                    cls("inline-form"),
                    method("post"),
                    action("/admin/products/bulk"),
                    Shared.Layout.csrfInput(csrfTok),
                    input(Vector#{ type_("text"), name("product_ids"), placeholder("Product IDs (e.g. 2,3)"), attr("style", "width:180px") }),
                    select_(Vector#{
                        name("bulk_status"),
                        option(Vector#{ value("active"), text("Active") }),
                        option(Vector#{ value("draft"), text("Draft") }),
                        option(Vector#{ value("archived"), text("Archived") })
                    }),
                    button(Vector#{ cls("btn-secondary btn-sm"), type_("submit"), text("Update Status") })
                })
            }),
            div(Vector#{
                cls("admin-card"),
                attr("style", "margin-top:1rem"),
                h2Text("Bulk Product CSV Import"),
                p(Vector#{ cls("muted"), text("Paste RFC 4180 CSV with headers: sku,name,category,vendor,price_cents,stock,description (existing slugs are updated, new ones created).") }),
                form(Vector#{
                    method("post"),
                    action("/admin/products/import"),
                    Shared.Layout.csrfInput(csrfTok),
                    div(Vector#{
                        cls("form-group"),
                        textarea(Vector#{
                            name("csv_data"),
                            attr("rows", "4"),
                            placeholder("sku,name,category,vendor,price_cents,stock,description\nSKU-NEW-01,Artisan Mug,accessories,Kuro Studio,2800,15,Handcrafted stoneware mug.")
                        })
                    }),
                    button(Vector#{ cls("btn-secondary btn-sm"), type_("submit"), text("Import CSV") })
                })
            })
        });
        Shared.Layout.renderAdminShellWithSettings(settings, "Products", "products", csrfTok, userOpt, List.length(allProducts), countPendingOrders(orders), countLowStock(allProducts), flashOk, flashErr, bodyView)
    }

    pub def stockFormPartial(prod: Product): View \ {Session, Random} =
        renderStockForm(Csrf.token(), prod)

    def renderStockForm(csrfTok: String, prod: Product): View =
        form(Vector#{
            id("stock-form-${prod#id}"),
            cls("inline-form"),
            method("post"),
            action("/admin/products/${prod#id}/stock"),
            hxPost("/admin/products/${prod#id}/stock"),
            hxTarget("#stock-form-${prod#id}"),
            hxSwap("outerHTML"),
            Shared.Layout.csrfInput(csrfTok),
            input(Vector#{ type_("number"), name("stock"), value("${prod#stock}"), attr("min", "0"), attr("style", "width:74px") }),
            button(Vector#{ cls("btn-secondary btn-sm"), type_("submit"), text("Set") })
        })

    // =========================================================================
    // 2. New Product & Edit Product (SEO, Multi-Image Gallery, Variant CRUD, Delete)
    // =========================================================================

    pub def newProductPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        products: List[Product],
        categories: List[Category],
        orders: List[Order],
        flashOk: Option[String],
        flashErr: Option[String]
    ): HtmlDoc \ {Session, Random} = {
        let csrfTok = Csrf.token();
        let bodyView = div(Vector#{
            cls("admin-card"),
            attr("style", "max-width:720px"),
            h1Text("Add New Product"),
            form(Vector#{
                method("post"),
                action("/admin/products"),
                attr("enctype", "multipart/form-data"),
                Shared.Layout.csrfInput(csrfTok),
                div(Vector#{
                    cls("form-row"),
                    div(Vector#{ cls("form-group"), label(Vector#{ for_("np-sku"), text("SKU") }), input(Vector#{ id("np-sku"), type_("text"), name("sku"), placeholder("SKU-001"), attr("required", "required") }) }),
                    div(Vector#{ cls("form-group"), label(Vector#{ for_("np-name"), text("Product Name") }), input(Vector#{ id("np-name"), type_("text"), name("name"), attr("required", "required") }) })
                }),
                div(Vector#{
                    cls("form-row"),
                    div(Vector#{
                        cls("form-group"),
                        label(Vector#{ for_("np-cat"), text("Category") }),
                        select_(Vector#{
                            id("np-cat"), name("category"),
                            each(categories, c -> option(Vector#{ value(c#slug), text(c#name) }))
                        })
                    }),
                    div(Vector#{ cls("form-group"), label(Vector#{ for_("np-vendor"), text("Vendor / Brand") }), input(Vector#{ id("np-vendor"), type_("text"), name("vendor"), value(settings#storeName) }) })
                }),
                div(Vector#{
                    cls("form-row"),
                    div(Vector#{ cls("form-group"), label(Vector#{ for_("np-price"), text("Price (cents)") }), input(Vector#{ id("np-price"), type_("number"), name("price_cents"), value("2500"), attr("min", "1") }) }),
                    div(Vector#{ cls("form-group"), label(Vector#{ for_("np-stock"), text("Opening Stock") }), input(Vector#{ id("np-stock"), type_("number"), name("stock"), value("10"), attr("min", "0") }) })
                }),
                div(Vector#{ cls("form-group"), label(Vector#{ for_("np-tags"), text("Tags (comma-separated)") }), input(Vector#{ id("np-tags"), type_("text"), name("tags"), placeholder("featured, seasonal") }) }),
                div(Vector#{ cls("form-group"), label(Vector#{ for_("np-desc"), text("Description") }), textarea(Vector#{ id("np-desc"), name("description"), attr("rows", "3"), attr("required", "required") }) }),
                div(Vector#{ cls("form-group"), label(Vector#{ for_("np-img"), text("Primary Photo (optional, stored in Weft.Storage)") }), input(Vector#{ id("np-img"), type_("file"), name("image"), attr("accept", "image/*") }) }),
                button(Vector#{ cls("admin-btn-primary"), type_("submit"), text("Create Product") })
            })
        });
        Shared.Layout.renderAdminShellWithSettings(settings, "Add Product", "products", csrfTok, userOpt, List.length(products), countPendingOrders(orders), countLowStock(products), flashOk, flashErr, bodyView)
    }

    pub def editProductPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        products: List[Product],
        categories: List[Category],
        orders: List[Order],
        prod: Product,
        variants: List[ProductVariant],
        gallery: List[ProductImageMeta],
        flashOk: Option[String],
        flashErr: Option[String]
    ): HtmlDoc \ {Session, Random} = {
        let csrfTok = Csrf.token();
        let cmpStr = Option.map(c -> "${c}", prod#compareAtPriceCents) |> Option.getWithDefault("");
        let bodyView = frag(Vector#{
            div(Vector#{
                cls("admin-page-head"),
                div(Vector#{
                    div(Vector#{ cls("mono-meta"), link("/admin/products", "← Products") }),
                    h1Text("Edit: ${prod#name}")
                }),
                div(Vector#{
                    cls("admin-head-actions"),
                    a(Vector#{ cls("admin-btn-ghost"), href("/admin/products/${prod#id}/extras"), text("Attributes, Links & Downloads") }),
                    a(Vector#{ cls("admin-btn-ghost"), href("/products/${prod#slug}"), text("View on Storefront") }),
                    form(Vector#{
                        method("post"), action("/admin/products/${prod#id}/delete"),
                        Shared.Layout.csrfInput(csrfTok),
                        button(Vector#{ cls("btn-danger btn-sm"), type_("submit"), text("Delete Product") })
                    })
                })
            }),
            div(Vector#{
                cls("admin-grid-2"),
                div(Vector#{
                    cls("admin-card"),
                    h2Text("Product Details & SEO"),
                    form(Vector#{
                        method("post"),
                        action("/admin/products/${prod#id}"),
                        Shared.Layout.csrfInput(csrfTok),
                        div(Vector#{ cls("form-group"), label(Vector#{ for_("ep-name"), text("Name") }), input(Vector#{ id("ep-name"), type_("text"), name("name"), value(prod#name) }) }),
                        div(Vector#{
                            cls("form-row"),
                            div(Vector#{
                                cls("form-group"),
                                label(Vector#{ for_("ep-cat"), text("Category") }),
                                select_(Vector#{
                                    id("ep-cat"), name("category"),
                                    each(categories, c -> option(Vector#{ value(c#slug), when(prod#category == c#slug, selected()), text(c#name) }))
                                })
                            }),
                            div(Vector#{
                                cls("form-group"),
                                label(Vector#{ for_("ep-st"), text("Status") }),
                                select_(Vector#{
                                    id("ep-st"), name("status"),
                                    each(Money.productStatuses(), st -> option(Vector#{ value(st), when(prod#status == st, selected()), text(st) }))
                                })
                            })
                        }),
                        div(Vector#{
                            cls("form-row"),
                            div(Vector#{ cls("form-group"), label(Vector#{ for_("ep-price"), text("Price (cents)") }), input(Vector#{ id("ep-price"), type_("number"), name("price_cents"), value("${prod#priceCents}") }) }),
                            div(Vector#{ cls("form-group"), label(Vector#{ for_("ep-cmp"), text("Compare-at Price (cents)") }), input(Vector#{ id("ep-cmp"), type_("number"), name("compare_at_price_cents"), value(cmpStr) }) })
                        }),
                        div(Vector#{
                            cls("form-row"),
                            div(Vector#{ cls("form-group"), label(Vector#{ for_("ep-vendor"), text("Vendor") }), input(Vector#{ id("ep-vendor"), type_("text"), name("vendor"), value(prod#vendor) }) }),
                            div(Vector#{ cls("form-group"), label(Vector#{ for_("ep-tags"), text("Tags") }), input(Vector#{ id("ep-tags"), type_("text"), name("tags"), value(prod#tags) }) })
                        }),
                        div(Vector#{ cls("form-group"), label(Vector#{ for_("ep-desc"), text("Description") }), textarea(Vector#{ id("ep-desc"), name("description"), attr("rows", "3"), text(prod#description) }) }),
                        h3Text("Search Engine Optimization (SEO)"),
                        div(Vector#{ cls("form-group"), label(Vector#{ for_("ep-mt"), text("Meta Title") }), input(Vector#{ id("ep-mt"), type_("text"), name("meta_title"), value(prod#metaTitle) }) }),
                        div(Vector#{ cls("form-group"), label(Vector#{ for_("ep-md"), text("Meta Description") }), textarea(Vector#{ id("ep-md"), name("meta_description"), attr("rows", "2"), text(prod#metaDescription) }) }),
                        button(Vector#{ cls("admin-btn-primary"), type_("submit"), text("Save Product") })
                    })
                }),
                div(Vector#{
                    div(Vector#{
                        cls("admin-card"),
                        h2Text("Product Image Gallery"),
                        when(not List.isEmpty(gallery),
                            div(Vector#{
                                cls("gallery-admin-grid"),
                                each(gallery, g ->
                                    div(Vector#{
                                        cls("gallery-admin-item"),
                                        img("/media/images/${g#id}", g#altText),
                                        form(Vector#{
                                            method("post"), action("/admin/products/${prod#id}/images/${g#id}/delete"),
                                            Shared.Layout.csrfInput(csrfTok),
                                            button(Vector#{ cls("btn-danger btn-sm"), type_("submit"), text("Remove") })
                                        })
                                    })
                                )
                            })
                        ),
                        form(Vector#{
                            method("post"),
                            action("/admin/products/${prod#id}/images"),
                            attr("enctype", "multipart/form-data"),
                            attr("style", "margin-top:0.75rem"),
                            Shared.Layout.csrfInput(csrfTok),
                            div(Vector#{ cls("form-group"), label(Vector#{ for_("gi-file"), text("Upload Additional Photo") }), input(Vector#{ id("gi-file"), type_("file"), name("image"), attr("accept", "image/*"), attr("required", "required") }) }),
                            div(Vector#{ cls("form-group"), label(Vector#{ for_("gi-alt"), text("Alt Text") }), input(Vector#{ id("gi-alt"), type_("text"), name("alt_text"), placeholder("Side angle view") }) }),
                            button(Vector#{ cls("btn-secondary btn-sm"), type_("submit"), text("Upload to Gallery") })
                        })
                    }),
                    div(Vector#{
                        cls("admin-card"),
                        attr("style", "margin-top:1rem"),
                        h2Text("Variants (${List.length(variants)})"),
                        table(Vector#{
                            thead(Vector#{ tr(Vector#{ thText("Title / SKU"), thText("Price / Cost"), thText("Stock"), thText("Actions") }) }),
                            tbody(Vector#{
                                each(variants, v ->
                                    tr(Vector#{
                                        td(Vector#{ strongText(v#title), div(Vector#{ cls("mono-meta"), text(v#sku) }) }),
                                        td(Vector#{
                                            form(Vector#{
                                                cls("inline-form"),
                                                method("post"), action("/admin/variants/${v#id}/update"),
                                                Shared.Layout.csrfInput(csrfTok),
                                                input(Vector#{ type_("hidden"), name("title"), value(v#title) }),
                                                input(Vector#{ type_("hidden"), name("sku"), value(v#sku) }),
                                                input(Vector#{ type_("number"), name("price_cents"), value("${v#priceCents}"), attr("style", "width:76px") }),
                                                input(Vector#{ type_("number"), name("stock"), value("${v#stock}"), attr("style", "width:58px") }),
                                                button(Vector#{ cls("btn-secondary btn-sm"), type_("submit"), text("Save") })
                                            })
                                        }),
                                        tdText("${v#stock} avail / ${v#committed} comm"),
                                        td(Vector#{
                                            when(List.length(variants) > 1,
                                                form(Vector#{
                                                    method("post"), action("/admin/variants/${v#id}/delete"),
                                                    Shared.Layout.csrfInput(csrfTok),
                                                    button(Vector#{ cls("btn-danger btn-sm"), type_("submit"), text("Delete") })
                                                })
                                            )
                                        })
                                    })
                                )
                            })
                        }),
                        h3Text("Add Variant"),
                        form(Vector#{
                            method("post"),
                            action("/admin/products/${prod#id}/variants"),
                            Shared.Layout.csrfInput(csrfTok),
                            div(Vector#{
                                cls("form-row"),
                                div(Vector#{ cls("form-group"), label(Vector#{ for_("nv-t"), text("Option Title") }), input(Vector#{ id("nv-t"), type_("text"), name("title"), placeholder("USB-C / Space Gray"), attr("required", "required") }) }),
                                div(Vector#{ cls("form-group"), label(Vector#{ for_("nv-sku"), text("SKU") }), input(Vector#{ id("nv-sku"), type_("text"), name("sku"), placeholder("SKU-500G"), attr("required", "required") }) })
                            }),
                            div(Vector#{
                                cls("form-row"),
                                div(Vector#{ cls("form-group"), label(Vector#{ for_("nv-p"), text("Price (cents)") }), input(Vector#{ id("nv-p"), type_("number"), name("price_cents"), value("${prod#priceCents}") }) }),
                                div(Vector#{ cls("form-group"), label(Vector#{ for_("nv-s"), text("Stock") }), input(Vector#{ id("nv-s"), type_("number"), name("stock"), value("10") }) }),
                                div(Vector#{ cls("form-group"), label(Vector#{ for_("nv-w"), text("Weight (g)") }), input(Vector#{ id("nv-w"), type_("number"), name("weight_grams"), value("250") }) })
                            }),
                            button(Vector#{ cls("btn-sm"), type_("submit"), text("Add Variant") })
                        })
                    })
                })
            })
        });
        Shared.Layout.renderAdminShellWithSettings(settings, "Edit Product", "products", csrfTok, userOpt, List.length(products), countPendingOrders(orders), countLowStock(products), flashOk, flashErr, bodyView)
    }

    // =========================================================================
    // 3. Categories Manager
    // =========================================================================

    pub def categoriesPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        products: List[Product],
        orders: List[Order],
        categories: List[Category],
        flashOk: Option[String],
        flashErr: Option[String]
    ): HtmlDoc \ {Session, Random} = {
        let csrfTok = Csrf.token();
        let bodyView = frag(Vector#{
            div(Vector#{ cls("admin-page-head"), div(Vector#{ h1Text("Categories"), p(Vector#{ cls("muted"), text("Define your own storefront product taxonomy (no hardcoded categories).") }) }) }),
            div(Vector#{
                cls("admin-grid-2"),
                div(Vector#{
                    cls("admin-card"),
                    h2Text("Active Categories"),
                    table(Vector#{
                        thead(Vector#{ tr(Vector#{ thText("Name"), thText("Parent"), thText("Slug"), thText("Description"), thText("") }) }),
                        tbody(Vector#{
                            each(categories, c -> {
                                let parentName = match c#parentId {
                                    case None => "— (Root)"
                                    case Some(pid) => List.find(p -> p#id == pid, categories) |> Option.map(p -> p#name) |> Option.getWithDefault("#${pid}")
                                };
                                tr(Vector#{
                                    td(Vector#{ strongText(if (Option.nonEmpty(c#parentId)) "↳ ${c#name}" else c#name) }),
                                    tdText(parentName),
                                    td(Vector#{ cls("mono-meta"), text(c#slug) }),
                                    tdText(c#description),
                                    td(Vector#{
                                        form(Vector#{
                                            method("post"), action("/admin/categories/${c#id}/delete"),
                                            Shared.Layout.csrfInput(csrfTok),
                                            button(Vector#{ cls("btn-danger btn-sm"), type_("submit"), text("Delete") })
                                        })
                                    })
                                })
                            })
                        })
                    })
                }),
                div(Vector#{
                    cls("admin-card"),
                    h2Text("Add Category"),
                    form(Vector#{
                        method("post"), action("/admin/categories"),
                        Shared.Layout.csrfInput(csrfTok),
                        div(Vector#{ cls("form-group"), label(Vector#{ for_("cat-name"), text("Category Name") }), input(Vector#{ id("cat-name"), type_("text"), name("name"), placeholder("Outerwear"), attr("required", "required") }) }),
                        div(Vector#{
                            cls("form-group"),
                            label(Vector#{ for_("cat-parent"), text("Parent Category (Hierarchy)") }),
                            select_(Vector#{
                                id("cat-parent"), name("parent_id"),
                                option(Vector#{ value(""), text("None (Top-Level Root)") }),
                                each(categories, p -> option(Vector#{ value("${p#id}"), text(p#name) }))
                            })
                        }),
                        div(Vector#{ cls("form-group"), label(Vector#{ for_("cat-slug"), text("URL Slug (auto if blank)") }), input(Vector#{ id("cat-slug"), type_("text"), name("slug"), placeholder("outerwear") }) }),
                        div(Vector#{ cls("form-group"), label(Vector#{ for_("cat-desc"), text("Description") }), textarea(Vector#{ id("cat-desc"), name("description"), attr("rows", "2") }) }),
                        button(Vector#{ cls("btn-sm"), type_("submit"), text("Create Category") })
                    })
                })
            })
        });
        Shared.Layout.renderAdminShellWithSettings(settings, "Categories", "categories", csrfTok, userOpt, List.length(products), countPendingOrders(orders), countLowStock(products), flashOk, flashErr, bodyView)
    }

    // =========================================================================
    // 4. Collections & Manual Collection Product Assignment
    // =========================================================================

    pub def collectionsPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        products: List[Product],
        orders: List[Order],
        collections: List[Collection],
        flashOk: Option[String],
        flashErr: Option[String]
    ): HtmlDoc \ {Session, Random} = {
        let csrfTok = Csrf.token();
        let bodyView = frag(Vector#{
            div(Vector#{ cls("admin-page-head"), div(Vector#{ h1Text("Collections"), p(Vector#{ cls("muted"), text("Automated smart collections and manually curated product groups.") }) }) }),
            div(Vector#{
                cls("admin-grid-2"),
                div(Vector#{
                    cls("admin-card"),
                    h2Text("Collections"),
                    table(Vector#{
                        thead(Vector#{ tr(Vector#{ thText("Title"), thText("Type"), thText("Items"), thText("Actions") }) }),
                        tbody(Vector#{
                            each(collections, c ->
                                tr(Vector#{
                                    td(Vector#{ strongText(c#title), div(Vector#{ cls("mono-meta"), text("/collections/${c#handle}") }) }),
                                    tdText(c#collectionType),
                                    tdText("${c#productCount}"),
                                    td(Vector#{ a(Vector#{ cls("btn btn-secondary btn-sm"), href("/admin/collections/${c#id}"), text("Manage") }) })
                                })
                            )
                        })
                    })
                }),
                div(Vector#{
                    cls("admin-card"),
                    h2Text("Create Collection"),
                    form(Vector#{
                        method("post"), action("/admin/collections"),
                        Shared.Layout.csrfInput(csrfTok),
                        div(Vector#{ cls("form-group"), label(Vector#{ for_("col-t"), text("Title") }), input(Vector#{ id("col-t"), type_("text"), name("title"), attr("required", "required") }) }),
                        div(Vector#{ cls("form-group"), label(Vector#{ for_("col-d"), text("Description") }), textarea(Vector#{ id("col-d"), name("description"), attr("rows", "2") }) }),
                        div(Vector#{
                            cls("form-group"),
                            label(Vector#{ for_("col-type"), text("Collection Type") }),
                            select_(Vector#{ id("col-type"), name("collection_type"), option(Vector#{ value("smart"), text("Automated (Smart Rule)") }), option(Vector#{ value("manual"), text("Manual (Hand-picked)") }) })
                        }),
                        div(Vector#{
                            cls("form-row"),
                            div(Vector#{
                                cls("form-group"),
                                label(Vector#{ for_("col-rf"), text("Smart Rule Field") }),
                                select_(Vector#{
                                    id("col-rf"), name("rule_field"),
                                    option(Vector#{ value("tag"), text("Tag contains") }),
                                    option(Vector#{ value("category"), text("Category equals") }),
                                    option(Vector#{ value("on_sale"), text("On Sale (compare-at)") }),
                                    option(Vector#{ value("price_under"), text("Price under (cents)") })
                                })
                            }),
                            div(Vector#{ cls("form-group"), label(Vector#{ for_("col-rv"), text("Rule Value") }), input(Vector#{ id("col-rv"), type_("text"), name("rule_value"), placeholder("featured") }) })
                        }),
                        button(Vector#{ cls("btn-sm"), type_("submit"), text("Create Collection") })
                    })
                })
            })
        });
        Shared.Layout.renderAdminShellWithSettings(settings, "Collections", "collections", csrfTok, userOpt, List.length(products), countPendingOrders(orders), countLowStock(products), flashOk, flashErr, bodyView)
    }

    pub def collectionEditPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        allProducts: List[Product],
        orders: List[Order],
        col: Collection,
        members: List[Product],
        flashOk: Option[String],
        flashErr: Option[String]
    ): HtmlDoc \ {Session, Random} = {
        let csrfTok = Csrf.token();
        let bodyView = frag(Vector#{
            div(Vector#{
                cls("admin-page-head"),
                div(Vector#{ div(Vector#{ cls("mono-meta"), link("/admin/collections", "← Collections") }), h1Text("Manage: ${col#title}") })
            }),
            div(Vector#{
                cls("admin-grid-2"),
                div(Vector#{
                    cls("admin-card"),
                    h2Text("Collection Settings"),
                    form(Vector#{
                        method("post"), action("/admin/collections/${col#id}"),
                        Shared.Layout.csrfInput(csrfTok),
                        div(Vector#{ cls("form-group"), label(Vector#{ for_("ce-t"), text("Title") }), input(Vector#{ id("ce-t"), type_("text"), name("title"), value(col#title) }) }),
                        div(Vector#{ cls("form-group"), label(Vector#{ for_("ce-d"), text("Description") }), textarea(Vector#{ id("ce-d"), name("description"), attr("rows", "3"), text(col#description) }) }),
                        when(col#collectionType == "smart",
                            div(Vector#{
                                cls("form-row"),
                                div(Vector#{ cls("form-group"), label(Vector#{ for_("ce-rf"), text("Rule Field") }), input(Vector#{ id("ce-rf"), type_("text"), name("rule_field"), value(Option.getWithDefault("", col#ruleField)) }) }),
                                div(Vector#{ cls("form-group"), label(Vector#{ for_("ce-rv"), text("Rule Value") }), input(Vector#{ id("ce-rv"), type_("text"), name("rule_value"), value(Option.getWithDefault("", col#ruleValue)) }) })
                            })
                        ),
                        button(Vector#{ cls("btn-sm"), type_("submit"), text("Save Changes") })
                    })
                }),
                div(Vector#{
                    cls("admin-card"),
                    h2Text("Products in Collection (${List.length(members)})"),
                    when(col#collectionType == "manual",
                        form(Vector#{
                            cls("inline-form"),
                            method("post"), action("/admin/collections/${col#id}/products/add"),
                            attr("style", "margin-bottom:0.85rem"),
                            Shared.Layout.csrfInput(csrfTok),
                            select_(Vector#{
                                name("product_id"),
                                attr("style", "flex:1"),
                                each(allProducts, p -> option(Vector#{ value("${p#id}"), text("${p#name} (${p#sku})") }))
                            }),
                            button(Vector#{ cls("btn-sm"), type_("submit"), text("Add Product") })
                        })
                    ),
                    table(Vector#{
                        thead(Vector#{ tr(Vector#{ thText("Product"), thText("SKU"), thText("") }) }),
                        tbody(Vector#{
                            each(members, m ->
                                tr(Vector#{
                                    tdText(m#name),
                                    td(Vector#{ cls("mono-meta"), text(m#sku) }),
                                    td(Vector#{
                                        when(col#collectionType == "manual",
                                            form(Vector#{
                                                method("post"), action("/admin/collections/${col#id}/products/${m#id}/remove"),
                                                Shared.Layout.csrfInput(csrfTok),
                                                button(Vector#{ cls("btn-danger btn-sm"), type_("submit"), text("Remove") })
                                            })
                                        )
                                    })
                                })
                            )
                        })
                    })
                })
            })
        });
        Shared.Layout.renderAdminShellWithSettings(settings, "Edit Collection", "collections", csrfTok, userOpt, List.length(allProducts), countPendingOrders(orders), countLowStock(allProducts), flashOk, flashErr, bodyView)
    }

    // =========================================================================
    // 5. Multi-Location Inventory Ledger
    // =========================================================================

    pub def inventoryPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        products: List[Product],
        orders: List[Order],
        variants: List[(Product, ProductVariant)],
        locations: List[InventoryLocation],
        adjustments: List[InventoryAdjustment],
        flashOk: Option[String],
        flashErr: Option[String]
    ): HtmlDoc \ {Session, Random} = {
        let csrfTok = Csrf.token();
        let bodyView = frag(Vector#{
            div(Vector#{ cls("admin-page-head"), div(Vector#{ h1Text("Inventory & Warehouses"), p(Vector#{ cls("muted"), text("Adjust stock across locations with a full immutable audit trail.") }) }) }),
            div(Vector#{
                cls("admin-card"),
                h2Text("Variant Stock Levels"),
                table(Vector#{
                    thead(Vector#{ tr(Vector#{ thText("Product / Variant"), thText("SKU"), thText("Available"), thText("Committed"), thText("Adjust Stock") }) }),
                    tbody(Vector#{ each(variants, match (p, v) -> renderVariantInvRow(csrfTok, p, v, locations)) })
                })
            }),
            div(Vector#{
                cls("admin-grid-2"),
                attr("style", "margin-top:1rem"),
                div(Vector#{
                    cls("admin-card"),
                    h2Text("Recent Inventory Ledger"),
                    table(Vector#{
                        thead(Vector#{ tr(Vector#{ thText("SKU"), thText("Location"), thText("Delta"), thText("New Qty"), thText("Reason") }) }),
                        tbody(Vector#{
                            each(adjustments, a ->
                                tr(Vector#{
                                    td(Vector#{ cls("mono-meta"), text(a#sku) }),
                                    tdText(a#locationName),
                                    td(Vector#{ strongText(if (a#delta >= 0) "+${a#delta}" else "${a#delta}") }),
                                    tdText("${a#newQty}"),
                                    tdText("${a#reason}: ${a#note}")
                                })
                            )
                        })
                    })
                }),
                div(Vector#{
                    cls("admin-card"),
                    h2Text("Warehouse & Store Locations"),
                    each(locations, loc ->
                        div(Vector#{ cls("shipment-row"), strongText(loc#name), span(Vector#{ cls("muted"), text("${loc#city}, ${loc#country}") }) })
                    ),
                    h3Text("Add Location"),
                    form(Vector#{
                        method("post"), action("/admin/inventory/locations"),
                        Shared.Layout.csrfInput(csrfTok),
                        div(Vector#{ cls("form-group"), label(Vector#{ for_("loc-n"), text("Location Name") }), input(Vector#{ id("loc-n"), type_("text"), name("name"), placeholder("Austin Fulfillment"), attr("required", "required") }) }),
                        div(Vector#{
                            cls("form-row"),
                            div(Vector#{ cls("form-group"), label(Vector#{ for_("loc-c"), text("City") }), input(Vector#{ id("loc-c"), type_("text"), name("city"), placeholder("Austin, TX") }) }),
                            div(Vector#{ cls("form-group"), label(Vector#{ for_("loc-co"), text("Country") }), input(Vector#{ id("loc-co"), type_("text"), name("country"), placeholder("United States") }) })
                        }),
                        button(Vector#{ cls("btn-sm"), type_("submit"), text("Add Location") })
                    })
                })
            })
        });
        Shared.Layout.renderAdminShellWithSettings(settings, "Inventory", "inventory", csrfTok, userOpt, List.length(products), countPendingOrders(orders), countLowStock(products), flashOk, flashErr, bodyView)
    }

    pub def variantInventoryRowPartial(prod: Product, v: ProductVariant, locs: List[InventoryLocation]): View \ {Session, Random} =
        renderVariantInvRow(Csrf.token(), prod, v, locs)

    def renderVariantInvRow(csrfTok: String, prod: Product, v: ProductVariant, locs: List[InventoryLocation]): View =
        tr(Vector#{
            id("inv-row-${v#id}"),
            td(Vector#{ strongText(prod#name), div(Vector#{ cls("mono-meta"), text(v#title) }) }),
            td(Vector#{ cls("mono-meta"), text(v#sku) }),
            td(Vector#{ strongText("${v#stock}") }),
            tdText("${v#committed}"),
            td(Vector#{
                form(Vector#{
                    cls("inline-form"),
                    method("post"), action("/admin/variants/${v#id}/adjust"),
                    hxPost("/admin/variants/${v#id}/adjust"),
                    hxTarget("#inv-row-${v#id}"),
                    hxSwap("outerHTML"),
                    Shared.Layout.csrfInput(csrfTok),
                    input(Vector#{ type_("number"), name("delta"), value("5"), attr("style", "width:64px") }),
                    select_(Vector#{
                        name("location_name"),
                        each(locs, l -> option(Vector#{ value(l#name), text(l#name) }))
                    }),
                    select_(Vector#{
                        name("reason"),
                        option(Vector#{ value("restock"), text("Restock") }),
                        option(Vector#{ value("correction"), text("Correction") }),
                        option(Vector#{ value("damaged"), text("Damaged") })
                    }),
                    button(Vector#{ cls("btn-secondary btn-sm"), type_("submit"), text("Apply") })
                })
            })
        })

    // =========================================================================
    // 6. Review Moderation
    // =========================================================================

    pub def reviewsPage(
        settings: StoreSettings,
        userOpt: Option[Principal],
        products: List[Product],
        orders: List[Order],
        reviews: List[ProductReview],
        flashOk: Option[String],
        flashErr: Option[String]
    ): HtmlDoc \ {Session, Random} = {
        let csrfTok = Csrf.token();
        let bodyView = frag(Vector#{
            div(Vector#{ cls("admin-page-head"), div(Vector#{ h1Text("Product Reviews Moderation"), p(Vector#{ cls("muted"), text("Publish, hide, or delete customer reviews.") }) }) }),
            div(Vector#{
                cls("admin-card"),
                if (List.isEmpty(reviews)) {
                    p(Vector#{ cls("muted"), text("No customer reviews yet.") })
                } else {
                    table(Vector#{
                        thead(Vector#{ tr(Vector#{ thText("Product"), thText("Author & Rating"), thText("Review"), thText("Status"), thText("Actions") }) }),
                        tbody(Vector#{
                            each(reviews, r ->
                                tr(Vector#{
                                    tdText(r#productName),
                                    td(Vector#{ strongText(r#authorName), div(Vector#{ Shared.Layout.starsView(r#rating) }) }),
                                    td(Vector#{ strongText(r#title), div(Vector#{ cls("muted"), text(r#body) }) }),
                                    td(Vector#{ Shared.Layout.statusChip(r#status) }),
                                    td(Vector#{
                                        div(Vector#{
                                            cls("inline-form"),
                                            form(Vector#{
                                                method("post"), action("/admin/reviews/${r#id}/status"),
                                                Shared.Layout.csrfInput(csrfTok),
                                                input(Vector#{ type_("hidden"), name("status"), value(if (r#status == "published") "hidden" else "published") }),
                                                button(Vector#{ cls("btn-secondary btn-sm"), type_("submit"), text(if (r#status == "published") "Hide" else "Publish") })
                                            }),
                                            form(Vector#{
                                                method("post"), action("/admin/reviews/${r#id}/delete"),
                                                Shared.Layout.csrfInput(csrfTok),
                                                button(Vector#{ cls("btn-danger btn-sm"), type_("submit"), text("Delete") })
                                            })
                                        })
                                    })
                                })
                            )
                        })
                    })
                }
            })
        });
        Shared.Layout.renderAdminShellWithSettings(settings, "Reviews", "reviews", csrfTok, userOpt, List.length(products), countPendingOrders(orders), countLowStock(products), flashOk, flashErr, bodyView)
    }

}
