pub mod Features.StoreViews.ContentAndAccessStore {
    use Features.StoreViews.ContentAndAccessStore
    use Shared.Domain
    use Shared.Domain.{BlogArticle, BlogComment, ContactInquiry, MarketConfig, NavMenuItem, StorefrontAccess, StorePolicy}
    use weft::Weft.Db
    use weft::Weft.DbError
    use weft::Weft.Row
    use weft::Weft.Sql.Delete
    use weft::Weft.Sql.Insert
    use weft::Weft.Sql.Query
    use weft::Weft.Sql.Update

    ///
    /// Focused domain effect for Online Store Blog & Comments, Navigation Menus,
    /// Legal Store Policies, and Password-Protected Storefront Access.
    ///
    pub eff ContentAndAccessStore {
        def listBlogArticles(includeDrafts: Bool): List[BlogArticle]
        def findBlogArticleBySlug(slug: String, includeDrafts: Bool): Option[BlogArticle]
        def saveBlogArticle(slug: String, title: String, author: String, tags: String, excerpt: String, body: String, published: Bool): Int64
        def listBlogComments(articleId: Int64, includeHidden: Bool): List[BlogComment]
        def addBlogComment(articleId: Int64, authorName: String, authorEmail: String, body: String): Int64
        def setBlogCommentStatus(commentId: Int64, status: String): Bool

        def listNavMenuItems(locationOpt: Option[String]): List[NavMenuItem]
        def addNavMenuItem(location: String, label: String, url: String, position: Int32): Int64
        def deleteNavMenuItem(id: Int64): Bool

        def listPolicies(): List[StorePolicy]
        def findPolicy(kind: String): Option[StorePolicy]
        def savePolicy(kind: String, title: String, body: String): Unit

        def getStorefrontAccess(): StorefrontAccess
        def updateStorefrontAccess(enabled: Bool, passwordHash: String, gateMessage: String): Unit

        def createContactInquiry(name: String, email: String, subject: String, message: String): ContactInquiry
        def listContactInquiries(): List[ContactInquiry]
        def resolveContactInquiry(id: Int64, status: String, replyNote: String): Option[ContactInquiry]

        def listMarkets(): List[MarketConfig]
        def saveMarket(storeViewCode: String, countriesCsv: String, taxInclusive: Bool, dutyRateBps: Int64): MarketConfig
    }

    pub def runPure(f: Unit -> a \ ef): a \ (ef - ContentAndAccessStore) =
        region rc {
            let artRef  = Ref.fresh(rc, Domain.defaultBlogArticles());
            let comRef  = Ref.fresh(rc, (Nil: List[BlogComment]));
            let menuRef = Ref.fresh(rc, Domain.defaultNavMenuItems());
            let polRef  = Ref.fresh(rc, Domain.defaultStorePolicies());
            let accRef  = Ref.fresh(rc, ({
                passwordEnabled = false,
                passwordHash = "",
                gateMessage = "Store is currently preview-only. Enter the access passphrase to continue.",
                updatedAt = "2026-01-01"
            }: StorefrontAccess));
            let nextArt  = Ref.fresh(rc, 2i64);
            let nextCom  = Ref.fresh(rc, 1i64);
            let nextMenu = Ref.fresh(rc, 6i64);
            let inqRef   = Ref.fresh(rc, (Nil: List[ContactInquiry]));
            let nextInq  = Ref.fresh(rc, 1i64);
            let mktRef   = Ref.fresh(rc, Domain.defaultMarketConfigs());
            let nextMkt  = Ref.fresh(rc, 4i64);

            run {
                f()
            } with handler ContentAndAccessStore {
                def listBlogArticles(incDrafts, k) =
                    k(Ref.get(artRef) |> List.filter(a -> incDrafts or a#published))
                def findBlogArticleBySlug(slug, incDrafts, k) =
                    k(List.find(a -> a#slug == slug and (incDrafts or a#published), Ref.get(artRef)))
                def saveBlogArticle(slug, title, author, tags, excerpt, body, pub_, k) =
                    match List.find(a -> a#slug == slug, Ref.get(artRef)) {
                        case Some(ex) =>
                            let upd = { title = title, author = author, tags = tags, excerpt = excerpt, body = body, published = pub_ | ex };
                            Ref.transform(xs -> List.map(x -> if (x#id == ex#id) upd else x, xs), artRef);
                            k(ex#id)
                        case None =>
                            let id = Ref.get(nextArt);
                            Ref.put(id + 1i64, nextArt);
                            let art: BlogArticle = {
                                id = id, slug = slug, title = title, author = author, tags = tags,
                                excerpt = excerpt, body = body, published = pub_, createdAt = "2026-01-01"
                            };
                            Ref.transform(xs -> art :: xs, artRef);
                            k(id)
                    }
                def listBlogComments(aid, incHidden, k) =
                    k(Ref.get(comRef) |> List.filter(c -> c#articleId == aid and (incHidden or c#status == "published")))
                def addBlogComment(aid, nm, em, bd, k) = {
                    let id = Ref.get(nextCom);
                    Ref.put(id + 1i64, nextCom);
                    let c: BlogComment = {
                        id = id, articleId = aid, authorName = nm, authorEmail = em,
                        body = bd, status = "published", createdAt = "2026-01-01"
                    };
                    Ref.transform(xs -> List.append(xs, c :: Nil), comRef);
                    k(id)
                }
                def setBlogCommentStatus(cid, st, k) = {
                    let exists = List.exists(c -> c#id == cid, Ref.get(comRef));
                    Ref.transform(xs -> List.map(c -> if (c#id == cid) { status = st | c } else c, xs), comRef);
                    k(exists)
                }
                def listNavMenuItems(locOpt, k) = {
                    let xs = Ref.get(menuRef)
                        |> List.filter(m -> match locOpt { case Some(l) => m#location == l case None => true })
                        |> List.sortWith((a, b) -> a#position <=> b#position);
                    k(xs)
                }
                def addNavMenuItem(loc, lbl, u, pos, k) = {
                    let id = Ref.get(nextMenu);
                    Ref.put(id + 1i64, nextMenu);
                    let m: NavMenuItem = { id = id, location = loc, label = lbl, url = u, position = pos, createdAt = "2026-01-01" };
                    Ref.transform(xs -> List.append(xs, m :: Nil), menuRef);
                    k(id)
                }
                def deleteNavMenuItem(id, k) = {
                    let before = List.length(Ref.get(menuRef));
                    Ref.transform(xs -> List.filter(m -> m#id != id, xs), menuRef);
                    k(List.length(Ref.get(menuRef)) < before)
                }
                def listPolicies(k) = k(Ref.get(polRef))
                def findPolicy(kind, k) = k(List.find(p -> p#kind == kind, Ref.get(polRef)))
                def savePolicy(kind, title, body, k) = {
                    let pol: StorePolicy = { kind = kind, title = title, body = body, updatedAt = "2026-01-01" };
                    if (List.exists(p -> p#kind == kind, Ref.get(polRef)))
                        Ref.transform(xs -> List.map(p -> if (p#kind == kind) pol else p, xs), polRef)
                    else
                        Ref.transform(xs -> List.append(xs, pol :: Nil), polRef);
                    k()
                }
                def getStorefrontAccess(k) = k(Ref.get(accRef))
                def updateStorefrontAccess(en, ph, gm, k) = {
                    Ref.put({ passwordEnabled = en, passwordHash = ph, gateMessage = gm, updatedAt = "2026-01-01" }, accRef);
                    k()
                }
                def createContactInquiry(nm, em, sb, ms, k) = {
                    let id = Ref.get(nextInq);
                    Ref.put(id + 1i64, nextInq);
                    let inq: ContactInquiry = {
                        id = id, name = nm, email = em, subject = sb, message = ms,
                        status = "open", replyNote = "", createdAt = "2026-01-01"
                    };
                    Ref.transform(xs -> inq :: xs, inqRef);
                    k(inq)
                }
                def listContactInquiries(k) = k(Ref.get(inqRef))
                def resolveContactInquiry(id, st, rn, k) =
                    match List.find(i -> i#id == id, Ref.get(inqRef)) {
                        case None => k(None)
                        case Some(ex) =>
                            let upd = { status = st, replyNote = rn | ex };
                            Ref.transform(xs -> List.map(x -> if (x#id == id) upd else x, xs), inqRef);
                            k(Some(upd))
                    }
                def listMarkets(k) = k(Ref.get(mktRef))
                def saveMarket(svc, cc, ti, dr, k) =
                    match List.find(m -> m#storeViewCode == svc, Ref.get(mktRef)) {
                        case Some(ex) =>
                            let upd = { countriesCsv = cc, taxInclusive = ti, dutyRateBps = dr | ex };
                            Ref.transform(xs -> List.map(x -> if (x#id == ex#id) upd else x, xs), mktRef);
                            k(upd)
                        case None =>
                            let id = Ref.get(nextMkt);
                            Ref.put(id + 1i64, nextMkt);
                            let mc: MarketConfig = {
                                id = id, storeViewCode = svc, countriesCsv = cc,
                                taxInclusive = ti, dutyRateBps = dr, createdAt = "2026-01-01"
                            };
                            Ref.transform(xs -> List.append(xs, mc :: Nil), mktRef);
                            k(mc)
                    }
            }
        }

    pub def runWithDb(f: Unit -> a \ ef): a \ (ef - ContentAndAccessStore) + {Db, DbError} =
        run {
            f()
        } with handler ContentAndAccessStore {
            def listBlogArticles(d, k)                     = k(dbListArticles(d))
            def findBlogArticleBySlug(s, d, k)             = k(dbFindArticle(s, d))
            def saveBlogArticle(s, t, a, tg, ex, b, p, k)  = k(dbSaveArticle(s, t, a, tg, ex, b, p))
            def listBlogComments(aid, h, k)                = k(dbListComments(aid, h))
            def addBlogComment(aid, nm, em, bd, k)         = k(dbAddComment(aid, nm, em, bd))
            def setBlogCommentStatus(cid, st, k)           = k(dbSetCommentStatus(cid, st))
            def listNavMenuItems(locOpt, k)                = k(dbListMenus(locOpt))
            def addNavMenuItem(loc, lbl, u, pos, k)        = k(dbAddMenu(loc, lbl, u, pos))
            def deleteNavMenuItem(id, k)                   = k(dbDeleteMenu(id))
            def listPolicies(k)                            = k(dbListPolicies())
            def findPolicy(kind, k)                        = k(dbFindPolicy(kind))
            def savePolicy(kind, t, b, k)                  = { dbSavePolicy(kind, t, b); k() }
            def getStorefrontAccess(k)                     = k(dbGetAccess())
            def updateStorefrontAccess(en, ph, gm, k)      = { dbUpdateAccess(en, ph, gm); k() }
            def createContactInquiry(nm, em, sb, ms, k)    = k(dbCreateInquiry(nm, em, sb, ms))
            def listContactInquiries(k)                    = k(dbListInquiries())
            def resolveContactInquiry(id, st, rn, k)       = k(dbResolveInquiry(id, st, rn))
            def listMarkets(k)                             = k(dbListMarkets())
            def saveMarket(svc, cc, ti, dr, k)             = k(dbSaveMarket(svc, cc, ti, dr))
        }

    def artFromRow(r: Row): BlogArticle \ DbError = {
        id = Row.requireInt64("id", r),
        slug = Row.requireString("slug", r),
        title = Row.requireString("title", r),
        author = Row.requireString("author", r),
        tags = Row.requireString("tags", r),
        excerpt = Row.requireString("excerpt", r),
        body = Row.requireString("body", r),
        published = Row.requireInt("published", r) != 0,
        createdAt = Row.requireString("created_at", r)
    }

    def dbListArticles(incDrafts: Bool): List[BlogArticle] \ {Db, DbError} = {
        let q0 = Query.table("blog_articles");
        let q1 = if (incDrafts) q0 else Query.whereEq("published", 1, q0);
        q1 |> Query.orderByDesc("id") |> Query.fetchAllWith(artFromRow)
    }

    def dbFindArticle(slug: String, incDrafts: Bool): Option[BlogArticle] \ {Db, DbError} = {
        let q0 = Query.table("blog_articles") |> Query.whereEq("slug", slug);
        let q1 = if (incDrafts) q0 else Query.whereEq("published", 1, q0);
        q1 |> Query.fetchOneWith(artFromRow)
    }

    def dbSaveArticle(slug: String, title: String, author: String, tags: String, excerpt: String, body: String, pub_: Bool): Int64 \ {Db, DbError} =
        match dbFindArticle(slug, true) {
            case Some(ex) =>
                let _ = Update.table("blog_articles")
                    |> Update.set("title", title)
                    |> Update.set("author", author)
                    |> Update.set("tags", tags)
                    |> Update.set("excerpt", excerpt)
                    |> Update.set("body", body)
                    |> Update.set("published", if (pub_) 1 else 0)
                    |> Update.whereEq("id", ex#id)
                    |> Update.execute;
                ex#id
            case None =>
                Insert.table("blog_articles")
                    |> Insert.set("slug", slug)
                    |> Insert.set("title", title)
                    |> Insert.set("author", author)
                    |> Insert.set("tags", tags)
                    |> Insert.set("excerpt", excerpt)
                    |> Insert.set("body", body)
                    |> Insert.set("published", if (pub_) 1 else 0)
                    |> Insert.insertAndGetId
        }

    def dbListComments(aid: Int64, incHidden: Bool): List[BlogComment] \ {Db, DbError} = {
        let q0 = Query.table("blog_comments") |> Query.whereEq("article_id", aid);
        let q1 = if (incHidden) q0 else Query.whereEq("status", "published", q0);
        q1 |> Query.orderByAsc("id") |> Query.fetchAllWith(r -> {
            id = Row.requireInt64("id", r),
            articleId = Row.requireInt64("article_id", r),
            authorName = Row.requireString("author_name", r),
            authorEmail = Row.requireString("author_email", r),
            body = Row.requireString("body", r),
            status = Row.requireString("status", r),
            createdAt = Row.requireString("created_at", r)
        })
    }

    def dbAddComment(aid: Int64, nm: String, em: String, bd: String): Int64 \ {Db, DbError} =
        Insert.table("blog_comments")
            |> Insert.set("article_id", aid)
            |> Insert.set("author_name", nm)
            |> Insert.set("author_email", em)
            |> Insert.set("body", bd)
            |> Insert.set("status", "published")
            |> Insert.insertAndGetId

    def dbSetCommentStatus(cid: Int64, st: String): Bool \ {Db, DbError} =
        Update.table("blog_comments") |> Update.set("status", st) |> Update.whereEq("id", cid) |> Update.execute > 0

    def dbListMenus(locOpt: Option[String]): List[NavMenuItem] \ {Db, DbError} = {
        let q0 = Query.table("navigation_menus");
        let q1 = match locOpt { case Some(l) => Query.whereEq("location", l, q0) case None => q0 };
        q1 |> Query.orderByAsc("position") |> Query.orderByAsc("id") |> Query.fetchAllWith(r -> {
            id = Row.requireInt64("id", r),
            location = Row.requireString("location", r),
            label = Row.requireString("label", r),
            url = Row.requireString("url", r),
            position = Row.requireInt("position", r),
            createdAt = Row.requireString("created_at", r)
        })
    }

    def dbAddMenu(loc: String, lbl: String, u: String, pos: Int32): Int64 \ {Db, DbError} =
        Insert.table("navigation_menus")
            |> Insert.set("location", loc)
            |> Insert.set("label", lbl)
            |> Insert.set("url", u)
            |> Insert.set("position", pos)
            |> Insert.insertAndGetId

    def dbDeleteMenu(id: Int64): Bool \ {Db, DbError} =
        Delete.table("navigation_menus") |> Delete.whereEq("id", id) |> Delete.execute > 0

    def polFromRow(r: Row): StorePolicy \ DbError = {
        kind = Row.requireString("kind", r),
        title = Row.requireString("title", r),
        body = Row.requireString("body", r),
        updatedAt = Row.requireString("updated_at", r)
    }

    def dbListPolicies(): List[StorePolicy] \ {Db, DbError} =
        Query.table("store_policies") |> Query.orderByAsc("kind") |> Query.fetchAllWith(polFromRow)

    def dbFindPolicy(kind: String): Option[StorePolicy] \ {Db, DbError} =
        Query.table("store_policies") |> Query.whereEq("kind", kind) |> Query.fetchOneWith(polFromRow)

    def dbSavePolicy(kind: String, title: String, body: String): Unit \ {Db, DbError} =
        match dbFindPolicy(kind) {
            case Some(_) =>
                let _ = Update.table("store_policies")
                    |> Update.set("title", title)
                    |> Update.set("body", body)
                    |> Update.whereEq("kind", kind)
                    |> Update.execute;
                ()
            case None =>
                let _ = Insert.table("store_policies")
                    |> Insert.set("kind", kind)
                    |> Insert.set("title", title)
                    |> Insert.set("body", body)
                    |> Insert.execute;
                ()
        }

    def dbGetAccess(): StorefrontAccess \ {Db, DbError} =
        Query.table("storefront_access")
            |> Query.whereEq("id", 1)
            |> Query.fetchOneWith(r -> {
                passwordEnabled = Row.requireInt("password_enabled", r) != 0,
                passwordHash = Row.requireString("password_hash", r),
                gateMessage = Row.requireString("gate_message", r),
                updatedAt = Row.requireString("updated_at", r)
            })
            |> Option.getWithDefault({
                passwordEnabled = false, passwordHash = "",
                gateMessage = "Store is currently preview-only. Enter the access passphrase to continue.",
                updatedAt = "2026-01-01"
            })

    def dbUpdateAccess(en: Bool, ph: String, gm: String): Unit \ {Db, DbError} = {
        let updated = Update.table("storefront_access")
            |> Update.set("password_enabled", if (en) 1 else 0)
            |> Update.set("password_hash", ph)
            |> Update.set("gate_message", gm)
            |> Update.whereEq("id", 1)
            |> Update.execute;
        if (updated == 0) {
            let _ = Insert.table("storefront_access")
                |> Insert.set("id", 1)
                |> Insert.set("password_enabled", if (en) 1 else 0)
                |> Insert.set("password_hash", ph)
                |> Insert.set("gate_message", gm)
                |> Insert.execute;
            ()
        } else ()
    }

    def inqFromRow(r: Row): ContactInquiry \ DbError = {
        id = Row.requireInt64("id", r),
        name = Row.requireString("name", r),
        email = Row.requireString("email", r),
        subject = Row.requireString("subject", r),
        message = Row.requireString("message", r),
        status = Row.requireString("status", r),
        replyNote = Row.requireString("reply_note", r),
        createdAt = Row.requireString("created_at", r)
    }

    def dbCreateInquiry(nm: String, em: String, sb: String, ms: String): ContactInquiry \ {Db, DbError} = {
        let id = Insert.table("contact_inquiries")
            |> Insert.set("name", nm)
            |> Insert.set("email", em)
            |> Insert.set("subject", sb)
            |> Insert.set("message", ms)
            |> Insert.set("status", "open")
            |> Insert.set("reply_note", "")
            |> Insert.insertAndGetId;
        { id = id, name = nm, email = em, subject = sb, message = ms, status = "open", replyNote = "", createdAt = "now" }
    }

    def dbListInquiries(): List[ContactInquiry] \ {Db, DbError} =
        Query.table("contact_inquiries") |> Query.orderByDesc("id") |> Query.fetchAllWith(inqFromRow)

    def dbResolveInquiry(id: Int64, st: String, rn: String): Option[ContactInquiry] \ {Db, DbError} = {
        let _ = Update.table("contact_inquiries")
            |> Update.set("status", st)
            |> Update.set("reply_note", rn)
            |> Update.whereEq("id", id)
            |> Update.execute;
        Query.table("contact_inquiries") |> Query.whereEq("id", id) |> Query.fetchOneWith(inqFromRow)
    }

    def mktFromRow(r: Row): MarketConfig \ DbError = {
        id = Row.requireInt64("id", r),
        storeViewCode = Row.requireString("store_view_code", r),
        countriesCsv = Row.requireString("countries_csv", r),
        taxInclusive = Row.requireInt("tax_inclusive", r) != 0,
        dutyRateBps = Row.requireInt64("duty_rate_bps", r),
        createdAt = Row.requireString("created_at", r)
    }

    def dbListMarkets(): List[MarketConfig] \ {Db, DbError} =
        Query.table("market_configs") |> Query.orderByAsc("id") |> Query.fetchAllWith(mktFromRow)

    def dbSaveMarket(svc: String, cc: String, ti: Bool, dr: Int64): MarketConfig \ {Db, DbError} =
        match Query.table("market_configs") |> Query.whereEq("store_view_code", svc) |> Query.fetchOneWith(mktFromRow) {
            case Some(ex) =>
                let _ = Update.table("market_configs")
                    |> Update.set("countries_csv", cc)
                    |> Update.set("tax_inclusive", if (ti) 1 else 0)
                    |> Update.set("duty_rate_bps", dr)
                    |> Update.whereEq("id", ex#id)
                    |> Update.execute;
                { countriesCsv = cc, taxInclusive = ti, dutyRateBps = dr | ex }
            case None =>
                let id = Insert.table("market_configs")
                    |> Insert.set("store_view_code", svc)
                    |> Insert.set("countries_csv", cc)
                    |> Insert.set("tax_inclusive", if (ti) 1 else 0)
                    |> Insert.set("duty_rate_bps", dr)
                    |> Insert.insertAndGetId;
                { id = id, storeViewCode = svc, countriesCsv = cc, taxInclusive = ti, dutyRateBps = dr, createdAt = "now" }
        }
}
