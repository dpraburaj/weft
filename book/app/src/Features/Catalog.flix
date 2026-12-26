pub mod Features.Catalog {
    use Shared.Domain
    use Shared.Domain.{Product, ProductInput}
    use Shared.Schema
    use weft::Weft.Db
    use weft::Weft.DbError
    use weft::Weft.FormView
    use weft::Weft.Htmx
    use weft::Weft.HttpError
    use weft::Weft.OptionalAuth
    use weft::Weft.Random
    use weft::Weft.Req
    use weft::Weft.Response
    use weft::Weft.Router
    use weft::Weft.Session
    use weft::Weft.Sql.Col
    use weft::Weft.Sql.Insert
    use weft::Weft.Sql.Query
    use weft::Weft.Sql.Table
    use weft::Weft.Sql.TableCodec
    use weft::Weft.Sql.Update
    use weft::Weft.SqlValue
    use weft::Weft.Status
    use weft::Weft.ValidationError
    use weft::Weft.View
    use weft::Weft.View.{
        a, action, article, button, cls, codeText, div, form, h1Text, h2Text,
        header, href, hxGet, hxPost, hxSwap, hxTarget, id, input, li, main_,
        method, name, nav, pText, placeholder, section, span, strongText, text,
        type_, ul, value
    }

    // =========================================================================
    // 1. Focused Domain Effect (Zero Db / SQL / IO coupling!)
    // =========================================================================

    // ANCHOR: catalog_effect
    pub eff CatalogStore {
        def listActive(searchQuery: String): List[Product]
        def findBySlug(slug: String): Option[Product]
        def findById(productId: Int64): Option[Product]
        def create(input: ProductInput): Result[String, Product]
        def deductStock(productId: Int64, qty: Int32): Bool
    }
    // ANCHOR_END: catalog_effect

    // ANCHOR: catalog_pure_handler
    pub def runPure(seedProducts: List[Product], f: Unit -> a \ ef): a \ (ef - CatalogStore) =
        region rc {
            let nextId = Ref.fresh(rc, Int32.toInt64(List.length(seedProducts)) + 1i64);
            let itemsRef = Ref.fresh(rc, seedProducts);
            run {
                f()
            } with handler CatalogStore {
                def listActive(qRaw, k) = {
                    let q = String.toLowerCase(String.trim(qRaw));
                    let matches = Ref.get(itemsRef) |> List.filter(p ->
                        p#active and (
                            String.isEmpty(q) or
                            String.contains({substr = q}, String.toLowerCase(p#title)) or
                            String.contains({substr = q}, String.toLowerCase(p#slug))
                        )
                    );
                    k(matches)
                }
                def findBySlug(sl, k) =
                    k(Ref.get(itemsRef) |> List.find(p -> p#slug == sl))
                def findById(pid, k) =
                    k(Ref.get(itemsRef) |> List.find(p -> p#id == pid))
                def create(inp, k) = {
                    let existing = Ref.get(itemsRef);
                    if (List.exists(p -> p#slug == inp#slug, existing))
                        k(Err("Slug '${inp#slug}' already exists"))
                    else {
                        let pid = Ref.get(nextId);
                        Ref.put(pid + 1i64, nextId);
                        let created: Product = {
                            id         = pid,
                            slug       = inp#slug,
                            title      = inp#title,
                            priceCents = inp#priceCents,
                            stock      = inp#stock,
                            active     = true
                        };
                        Ref.put(List.append(existing, created :: Nil), itemsRef);
                        k(Ok(created))
                    }
                }
                def deductStock(pid, qty, k) = {
                    let cur = Ref.get(itemsRef);
                    match List.find(p -> p#id == pid, cur) {
                        case Some(p) if qty > 0 and p#stock >= qty =>
                            let updated = List.map(x ->
                                if (x#id == pid) { stock = x#stock - qty | x } else x
                            , cur);
                            Ref.put(updated, itemsRef);
                            k(true)
                        case _ => k(false)
                    }
                }
            }
        }
    // ANCHOR_END: catalog_pure_handler

    // ANCHOR: catalog_db_handler
    pub def runWithDb(f: Unit -> a \ ef): a \ (ef - CatalogStore) + {Db, DbError} =
        run {
            f()
        } with handler CatalogStore {
            def listActive(qRaw, k) = {
                let tc = Schema.productsTable();
                let allActive = TableCodec.read(tc)
                    |> Query.whereEq("active", SqlValue.bool(true))
                    |> Query.orderByAsc("id")
                    |> TableCodec.fetchAll(tc);
                let q = String.toLowerCase(String.trim(qRaw));
                let filtered = if (String.isEmpty(q)) allActive
                    else List.filter(p ->
                        String.contains({substr = q}, String.toLowerCase(p#title)) or
                        String.contains({substr = q}, String.toLowerCase(p#slug))
                    , allActive);
                k(filtered)
            }
            def findBySlug(sl, k) = {
                let tc = Schema.productsTable();
                let q = TableCodec.read(tc) |> Query.whereEq("slug", SqlValue.text(sl));
                k(TableCodec.fetchOne(tc, q))
            }
            def findById(pid, k) = {
                let tc = Schema.productsTable();
                let q = TableCodec.read(tc) |> Query.whereEq("id", SqlValue.int64(pid));
                k(TableCodec.fetchOne(tc, q))
            }
            def create(inp, k) = {
                let tc = Schema.productsTable();
                let existing = TableCodec.read(tc)
                    |> Query.whereEq("slug", SqlValue.text(inp#slug))
                    |> TableCodec.fetchOne(tc);
                match existing {
                    case Some(_) => k(Err("Slug '${inp#slug}' already exists"))
                    case None =>
                        let row: Product = {
                            id         = 0i64,
                            slug       = inp#slug,
                            title      = inp#title,
                            priceCents = inp#priceCents,
                            stock      = inp#stock,
                            active     = true
                        };
                        let pid = TableCodec.insertRow(tc, row) |> Insert.insertAndGetId;
                        k(Ok({ id = pid | row }))
                }
            }
            def deductStock(pid, qty, k) = {
                let tc = Schema.productsTable();
                match TableCodec.read(tc) |> Query.whereEq("id", SqlValue.int64(pid)) |> TableCodec.fetchOne(tc) {
                    case Some(p) if qty > 0 and p#stock >= qty =>
                        let affected = Table.update(TableCodec.toTable(tc))
                            |> Col.setUpdate(Col.int("stock"), p#stock - qty)
                            |> Update.whereEq("id", SqlValue.int64(pid))
                            |> Update.execute;
                        k(affected > 0)
                    case _ => k(false)
                }
            }
        }
    // ANCHOR_END: catalog_db_handler

    // =========================================================================
    // 2. Server-Rendered HTML + HTMX Fragments + FormView (Zero Custom JS)
    // =========================================================================

    pub def shell(pageTitle: String, userEmailOpt: Option[String], bodyView: View): View =
        View.page(pageTitle, div(Vector#{
            header(Vector#{
                cls("top-nav"),
                a(Vector#{ href("/"), strongText("Weft Desk") }),
                nav(Vector#{
                    a(Vector#{ href("/"), text("Catalog") }),
                    text(" · "),
                    a(Vector#{ href("/cart"), text("Cart") }),
                    text(" · "),
                    match userEmailOpt {
                        case Some(em) => span(Vector#{ text("Signed in (${em}) · "), a(Vector#{ href("/admin/console"), text("Admin") }) })
                        case None     => a(Vector#{ href("/login"), text("Sign In") })
                    }
                })
            }),
            main_(Vector#{ bodyView })
        }))

    // ANCHOR: htmx_views
    def renderProductGrid(products: List[Product]): View =
        div(Vector#{
            id("catalog-grid"),
            if (List.isEmpty(products))
                pText("No matching products in catalog.")
            else
                ul(Vector#{
                    View.each(products, p ->
                        li(Vector#{
                            id("product-${p#id}"),
                            a(Vector#{ href("/products/${p#slug}"), strongText(p#title) }),
                            text(" — ${Domain.formatUsd(p#priceCents)} "),
                            codeText("(${p#stock} in stock)")
                        })
                    )
                })
        })

    def renderNewProductForm(fv: FormView[ProductInput]): View =
        form(Vector#{
            id("new-product-form"),
            method("post"),
            action("/admin/products"),
            hxPost("/admin/products"),
            hxTarget("#new-product-form"),
            hxSwap("outerHTML"),
            FormView.csrfInput(fv),
            FormView.errorSummary(fv),
            FormView.textField("slug", "URL Slug", fv),
            FormView.textField("title", "Product Title", fv),
            FormView.numberField("priceCents", "Price (cents)", fv),
            FormView.numberField("stock", "Initial Stock", fv),
            button(Vector#{ type_("submit"), text("Publish Product") })
        })
    // ANCHOR_END: htmx_views

    // =========================================================================
    // 3. Feature Routes
    // =========================================================================

    // ANCHOR: catalog_routes
    def homeHandler(hasOwnerFn: Unit -> Bool \ ef): Response \ {Req, OptionalAuth, CatalogStore} + ef =
        if (not hasOwnerFn())
            Response.seeOther("/setup")
        else {
            let q = Req.queryParam("q") |> Option.getWithDefault("");
            let items = CatalogStore.listActive(q);
            let who = OptionalAuth.userName();
            Htmx.pageOrFragment(
                () -> shell("Weft Desk — Catalog", who, section(Vector#{
                    h1Text("Precision Desk Hardware"),
                    form(Vector#{
                        method("get"),
                        action("/"),
                        hxGet("/"),
                        hxTarget("#catalog-grid"),
                        input(Vector#{ type_("search"), name("q"), value(q), placeholder("Filter hardware...") }),
                        button(Vector#{ type_("submit"), text("Filter") })
                    }),
                    renderProductGrid(items)
                })),
                () -> renderProductGrid(items)
            )
        }

    def productDetailHandler(): View \ {Req, HttpError, OptionalAuth, Session, Random, CatalogStore} = {
        let sl = Req.requireParam("slug");
        match CatalogStore.findBySlug(sl) {
            case None => HttpError.notFound("Product '${sl}' not found")
            case Some(p) =>
                let fv = FormView.empty(Domain.productInputCodec()) |> FormView.withSessionCsrf;
                shell(p#title, OptionalAuth.userName(), article(Vector#{
                    h1Text(p#title),
                    pText("Price: ${Domain.formatUsd(p#priceCents)} · Stock: ${p#stock}"),
                    form(Vector#{
                        method("post"),
                        action("/cart/add"),
                        FormView.csrfInput(fv),
                        input(Vector#{ type_("hidden"), name("product_id"), value("${p#id}") }),
                        input(Vector#{ type_("number"), name("quantity"), value("1") }),
                        button(Vector#{ type_("submit"), text("Add to Cart") })
                    })
                }))
        }
    }

    pub def newProductPage(): View \ {Session, Random} = {
        let fv = FormView.empty(Domain.productInputCodec()) |> FormView.withSessionCsrf;
        shell("New Product", Some("admin"), section(Vector#{
            h1Text("Publish Catalog Product"),
            renderNewProductForm(fv)
        }))
    }

    pub def createProductSubmit(): Response \ {Req, HttpError, Session, Random, CatalogStore} = {
        let baseFv = FormView.fromMap(Domain.productInputCodec(), Req.formParams(), ValidationError.empty()) |> FormView.withSessionCsrf;
        match FormView.decode(baseFv) {
            case Err(valErrs) =>
                let errView = renderNewProductForm(FormView.withErrors(valErrs, baseFv));
                if (Htmx.wantsFragment())
                    Htmx.fragmentWithStatus(Status.unprocessableEntity(), errView)
                else
                    View.toResponse(shell("New Product", Some("admin"), errView))
                        |> Response.withStatus(Status.unprocessableEntity())
            case Ok(inp) =>
                match CatalogStore.create(inp) {
                    case Ok(created) => Htmx.redirectOrSeeOther("/products/${created#slug}")
                    case Err(dupMsg) =>
                        Response.text(dupMsg) |> Response.withStatus(Status.conflict())
                }
        }
    }
    // ANCHOR_END: catalog_routes

    pub def publicReadRoutes(
        hasOwnerFn: Unit -> Bool \ ef
    ): Router[{Req, HttpError, OptionalAuth, Session, Random, CatalogStore} + ef] =
        Router.empty()
            |> Router.get("/", () -> homeHandler(hasOwnerFn))
            |> Router.get("/products/:slug", productDetailHandler)
}
