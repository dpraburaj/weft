pub mod Features.StoreViews.StoreViewStore {
    use Features.StoreViews.StoreViewStore
    use Shared.Domain.{CmsBlock, NewsletterSubscriber, SearchTerm, UrlRewrite}
    use Shared.PricingEngine
    use Shared.PricingEngine.StoreView
    use weft::Weft.Db
    use weft::Weft.DbError
    use weft::Weft.Row
    use weft::Weft.Sql.Delete
    use weft::Weft.Sql.Insert
    use weft::Weft.Sql.Query
    use weft::Weft.Sql.Update

    ///
    /// Focused domain effect for Enterprise Commerce Multi-Store Views & Currencies,
    /// CMS Static Blocks, URL Rewrites (301/302), Search Terms/Synonyms & Newsletter Subscriptions.
    ///
    pub eff StoreViewStore {
        def listStoreViews(activeOnly: Bool): List[StoreView]
        def findStoreViewByCode(code: String): Option[StoreView]
        def saveStoreView(code: String, name: String, locale: String, currencyCode: String, rateBps: Int64, active: Bool): Int64

        def listCmsBlocks(activeOnly: Bool): List[CmsBlock]
        def findCmsBlock(identifier: String): Option[CmsBlock]
        def saveCmsBlock(identifier: String, title: String, content: String, active: Bool): Int64
        def deleteCmsBlock(id: Int64): Bool

        def listUrlRewrites(): List[UrlRewrite]
        def findUrlRewrite(requestPath: String): Option[UrlRewrite]
        def saveUrlRewrite(requestPath: String, targetPath: String, redirectCode: Int32, description: String): Int64
        def deleteUrlRewrite(id: Int64): Bool

        def listSearchTerms(): List[SearchTerm]
        def recordSearchQuery(queryText: String): Option[SearchTerm]
        def saveSearchTerm(queryText: String, synonymFor: String, redirectUrl: String): Int64
        def deleteSearchTerm(id: Int64): Bool

        def listNewsletterSubscribers(): List[NewsletterSubscriber]
        def subscribeNewsletter(email: String, name: String, token: String): NewsletterSubscriber
        def unsubscribeNewsletter(token: String): Bool
    }

    pub def runPure(f: Unit -> a \ ef): a \ (ef - StoreViewStore) =
        region rc {
            let viewsRef = Ref.fresh(rc, PricingEngine.defaultStoreViews());
            let blocksRef = Ref.fresh(rc,
                { id = 1i64, identifier = "home_promo", title = "Volume Tier Pricing", content = "Buy 3+ units of Nova Studio In-Ear Monitors for $21.00 each, or 6+ for $19.00 each.", active = true, updatedAt = "2026-01-01" } ::
                { id = 2i64, identifier = "footer_guarantee", title = "Hardware Warranty", content = "Tested & calibrated in San Francisco & Berlin with 30-day self-service RMA returns.", active = true, updatedAt = "2026-01-01" } ::
                Nil
            );
            let rewritesRef = Ref.fresh(rc,
                { id = 1i64, requestPath = "/audio-cable", targetPath = "/products/braided-ofc-audio-cable", redirectCode = 301, description = "Legacy shortcut" } ::
                Nil
            );
            let searchRef = Ref.fresh(rc,
                { id = 1i64, queryText = "gan", synonymFor = "charger", redirectUrl = "", hits = 12, updatedAt = "2026-01-01" } ::
                Nil
            );
            let subsRef = Ref.fresh(rc, Nil);
            let nextId = Ref.fresh(rc, 50i64);
            def freshId(): Int64 \ {Read[rc], Write[rc]} = { let i = Ref.get(nextId); Ref.put(i + 1i64, nextId); i };
            run {
                f()
            } with handler StoreViewStore {
                def listStoreViews(ao, k) = {
                    let all = Ref.get(viewsRef);
                    k(if (ao) List.filter(v -> v#active, all) else all)
                }
                def findStoreViewByCode(code, k) =
                    k(List.find(v -> String.toLowerCase(v#code) == String.toLowerCase(String.trim(code)), Ref.get(viewsRef)))
                def saveStoreView(code, name, locale, curCode, rateBps, active, k) = {
                    let norm = Shared.Money.slugify(code);
                    let sym = Shared.Money.currencySymbolFor(curCode);
                    match List.find(v -> v#code == norm, Ref.get(viewsRef)) {
                        case Some(old) =>
                            Ref.transform(xs -> List.map(v -> if (v#id == old#id) { name = name, locale = locale, currencyCode = curCode, currencySymbol = sym, rateBps = rateBps, active = active | v } else v, xs), viewsRef);
                            k(old#id)
                        case None =>
                            let id = freshId();
                            let sv: StoreView = { id = id, code = norm, name = name, locale = locale, currencyCode = curCode, currencySymbol = sym, rateBps = rateBps, isDefault = false, active = active };
                            Ref.transform(xs -> List.append(xs, sv :: Nil), viewsRef);
                            k(id)
                    }
                }

                def listCmsBlocks(ao, k) = {
                    let all = Ref.get(blocksRef);
                    k(if (ao) List.filter(b -> b#active, all) else all)
                }
                def findCmsBlock(ident, k) =
                    k(List.find(b -> b#identifier == ident and b#active, Ref.get(blocksRef)))
                def saveCmsBlock(ident, title, content, active, k) = {
                    let norm = normalizeBlockIdent(ident);
                    match List.find(b -> b#identifier == norm, Ref.get(blocksRef)) {
                        case Some(old) =>
                            Ref.transform(xs -> List.map(b -> if (b#id == old#id) { title = title, content = content, active = active | b } else b, xs), blocksRef);
                            k(old#id)
                        case None =>
                            let id = freshId();
                            let b: CmsBlock = { id = id, identifier = norm, title = title, content = content, active = active, updatedAt = "2026-01-01" };
                            Ref.transform(xs -> List.append(xs, b :: Nil), blocksRef);
                            k(id)
                    }
                }
                def deleteCmsBlock(id, k) = {
                    let before = List.length(Ref.get(blocksRef));
                    Ref.transform(xs -> List.filter(b -> b#id != id, xs), blocksRef);
                    k(List.length(Ref.get(blocksRef)) < before)
                }

                def listUrlRewrites(k) = k(Ref.get(rewritesRef))
                def findUrlRewrite(reqPath, k) =
                    k(List.find(r -> r#requestPath == reqPath, Ref.get(rewritesRef)))
                def saveUrlRewrite(reqPath, targetPath, code, desc, k) = {
                    let cleanReq = normalizePath(reqPath);
                    match List.find(r -> r#requestPath == cleanReq, Ref.get(rewritesRef)) {
                        case Some(old) =>
                            Ref.transform(xs -> List.map(r -> if (r#id == old#id) { targetPath = targetPath, redirectCode = code, description = desc | r } else r, xs), rewritesRef);
                            k(old#id)
                        case None =>
                            let id = freshId();
                            let rw: UrlRewrite = { id = id, requestPath = cleanReq, targetPath = targetPath, redirectCode = code, description = desc };
                            Ref.transform(xs -> List.append(xs, rw :: Nil), rewritesRef);
                            k(id)
                    }
                }
                def deleteUrlRewrite(id, k) = {
                    let before = List.length(Ref.get(rewritesRef));
                    Ref.transform(xs -> List.filter(r -> r#id != id, xs), rewritesRef);
                    k(List.length(Ref.get(rewritesRef)) < before)
                }

                def listSearchTerms(k) = k(Ref.get(searchRef))
                def recordSearchQuery(q, k) = {
                    let clean = String.toLowerCase(String.trim(q));
                    if (String.isEmpty(clean)) k(None)
                    else match List.find(s -> String.toLowerCase(s#queryText) == clean, Ref.get(searchRef)) {
                        case Some(old) =>
                            let upd = { hits = old#hits + 1 | old };
                            Ref.transform(xs -> List.map(s -> if (s#id == old#id) upd else s, xs), searchRef);
                            k(Some(upd))
                        case None =>
                            let id = freshId();
                            let st: SearchTerm = { id = id, queryText = clean, synonymFor = "", redirectUrl = "", hits = 1, updatedAt = "2026-01-01" };
                            Ref.transform(xs -> st :: xs, searchRef);
                            k(Some(st))
                    }
                }
                def saveSearchTerm(q, syn, redir, k) = {
                    let clean = String.toLowerCase(String.trim(q));
                    match List.find(s -> String.toLowerCase(s#queryText) == clean, Ref.get(searchRef)) {
                        case Some(old) =>
                            Ref.transform(xs -> List.map(s -> if (s#id == old#id) { synonymFor = syn, redirectUrl = redir | s } else s, xs), searchRef);
                            k(old#id)
                        case None =>
                            let id = freshId();
                            let st: SearchTerm = { id = id, queryText = clean, synonymFor = syn, redirectUrl = redir, hits = 0, updatedAt = "2026-01-01" };
                            Ref.transform(xs -> st :: xs, searchRef);
                            k(id)
                    }
                }
                def deleteSearchTerm(id, k) = {
                    let before = List.length(Ref.get(searchRef));
                    Ref.transform(xs -> List.filter(s -> s#id != id, xs), searchRef);
                    k(List.length(Ref.get(searchRef)) < before)
                }

                def listNewsletterSubscribers(k) = k(Ref.get(subsRef))
                def subscribeNewsletter(email, name, tok, k) = {
                    let clean = String.toLowerCase(String.trim(email));
                    match List.find(s -> s#email == clean, Ref.get(subsRef)) {
                        case Some(old) =>
                            let upd = { name = name, status = "subscribed" | old };
                            Ref.transform(xs -> List.map(s -> if (s#id == old#id) upd else s, xs), subsRef);
                            k(upd)
                        case None =>
                            let id = freshId();
                            let sub: NewsletterSubscriber = { id = id, email = clean, name = name, status = "subscribed", token = tok, createdAt = "2026-01-01" };
                            Ref.transform(xs -> sub :: xs, subsRef);
                            k(sub)
                    }
                }
                def unsubscribeNewsletter(tok, k) = {
                    let ex = List.exists(s -> s#token == tok, Ref.get(subsRef));
                    Ref.transform(xs -> List.map(s -> if (s#token == tok) { status = "unsubscribed" | s } else s, xs), subsRef);
                    k(ex)
                }
            }
        }

    pub def runWithDb(f: Unit -> a \ ef): a \ (ef - StoreViewStore) + {Db, DbError} =
        run {
            f()
        } with handler StoreViewStore {
            def listStoreViews(ao, k)                = k(dbListStoreViews(ao))
            def findStoreViewByCode(code, k)         = k(dbFindStoreViewByCode(code))
            def saveStoreView(c, n, l, cur, r, a, k) = k(dbSaveStoreView(c, n, l, cur, r, a))

            def listCmsBlocks(ao, k)                 = k(dbListCmsBlocks(ao))
            def findCmsBlock(ident, k)               = k(dbFindCmsBlock(ident))
            def saveCmsBlock(i, t, c, a, k)          = k(dbSaveCmsBlock(i, t, c, a))
            def deleteCmsBlock(id, k)                = k(dbDeleteCmsBlock(id))

            def listUrlRewrites(k)                   = k(dbListUrlRewrites())
            def findUrlRewrite(rp, k)                = k(dbFindUrlRewrite(rp))
            def saveUrlRewrite(rp, tp, rc, d, k)     = k(dbSaveUrlRewrite(rp, tp, rc, d))
            def deleteUrlRewrite(id, k)              = k(dbDeleteUrlRewrite(id))

            def listSearchTerms(k)                   = k(dbListSearchTerms())
            def recordSearchQuery(q, k)              = k(dbRecordSearchQuery(q))
            def saveSearchTerm(q, s, r, k)           = k(dbSaveSearchTerm(q, s, r))
            def deleteSearchTerm(id, k)              = k(dbDeleteSearchTerm(id))

            def listNewsletterSubscribers(k)         = k(dbListNewsletterSubscribers())
            def subscribeNewsletter(e, n, t, k)      = k(dbSubscribeNewsletter(e, n, t))
            def unsubscribeNewsletter(t, k)          = k(dbUnsubscribeNewsletter(t))
        }

    def normalizePath(p: String): String = {
        let t = String.trim(p);
        if (String.startsWith({prefix = "/"}, t)) t else "/${t}"
    }

    def decodeStoreView(r: Row): StoreView \ DbError = {
        id             = Row.requireInt64("id", r),
        code           = Row.requireString("code", r),
        name           = Row.requireString("name", r),
        locale         = Row.requireString("locale", r),
        currencyCode   = Row.requireString("currency_code", r),
        currencySymbol = Row.requireString("currency_symbol", r),
        rateBps        = Row.requireInt64("rate_bps", r),
        isDefault      = Row.requireInt("is_default", r) != 0,
        active         = Row.requireInt("active", r) != 0
    }

    def dbListStoreViews(ao: Bool): List[StoreView] \ {Db, DbError} = {
        let q = Query.table("store_views") |> Query.columns("id" :: "code" :: "name" :: "locale" :: "currency_code" :: "currency_symbol" :: "rate_bps" :: "is_default" :: "active" :: Nil);
        let q2 = if (ao) q |> Query.whereEq("active", 1) else q;
        q2 |> Query.orderByDesc("is_default") |> Query.orderByAsc("id") |> Query.fetchAllWith(decodeStoreView)
    }

    def dbFindStoreViewByCode(code: String): Option[StoreView] \ {Db, DbError} =
        Query.table("store_views")
            |> Query.columns("id" :: "code" :: "name" :: "locale" :: "currency_code" :: "currency_symbol" :: "rate_bps" :: "is_default" :: "active" :: Nil)
            |> Query.whereEq("code", String.toLowerCase(String.trim(code)))
            |> Query.fetchOneWith(decodeStoreView)

    def dbSaveStoreView(code: String, name: String, locale: String, curCode: String, rateBps: Int64, active: Bool): Int64 \ {Db, DbError} = {
        let norm = Shared.Money.slugify(code);
        let sym = Shared.Money.currencySymbolFor(curCode);
        match dbFindStoreViewByCode(norm) {
            case Some(old) =>
                let _ = Update.table("store_views")
                    |> Update.set("name", name)
                    |> Update.set("locale", locale)
                    |> Update.set("currency_code", curCode)
                    |> Update.set("currency_symbol", sym)
                    |> Update.set("rate_bps", Int64.max(1i64, rateBps))
                    |> Update.set("active", if (active) 1 else 0)
                    |> Update.whereEq("id", old#id)
                    |> Update.execute;
                old#id
            case None =>
                Insert.table("store_views")
                    |> Insert.set("code", norm)
                    |> Insert.set("name", name)
                    |> Insert.set("locale", locale)
                    |> Insert.set("currency_code", curCode)
                    |> Insert.set("currency_symbol", sym)
                    |> Insert.set("rate_bps", Int64.max(1i64, rateBps))
                    |> Insert.set("is_default", 0)
                    |> Insert.set("active", if (active) 1 else 0)
                    |> Insert.insertAndGetId
        }
    }

    def decodeCmsBlock(r: Row): CmsBlock \ DbError = {
        id         = Row.requireInt64("id", r),
        identifier = Row.requireString("identifier", r),
        title      = Row.requireString("title", r),
        content    = Row.requireString("content", r),
        active     = Row.requireInt("active", r) != 0,
        updatedAt  = Row.requireString("updated_at", r)
    }

    def dbListCmsBlocks(ao: Bool): List[CmsBlock] \ {Db, DbError} = {
        let q = Query.table("cms_blocks") |> Query.columns("id" :: "identifier" :: "title" :: "content" :: "active" :: "updated_at" :: Nil);
        let q2 = if (ao) q |> Query.whereEq("active", 1) else q;
        q2 |> Query.orderByAsc("identifier") |> Query.fetchAllWith(decodeCmsBlock)
    }

    def dbFindCmsBlock(ident: String): Option[CmsBlock] \ {Db, DbError} =
        Query.table("cms_blocks") |> Query.columns("id" :: "identifier" :: "title" :: "content" :: "active" :: "updated_at" :: Nil)
            |> Query.whereEq("identifier", ident) |> Query.whereEq("active", 1) |> Query.fetchOneWith(decodeCmsBlock)

    def normalizeBlockIdent(raw: String): String =
        String.replace({src = "-"}, {dst = "_"}, Shared.Money.slugify(raw))

    def dbSaveCmsBlock(ident: String, title: String, content: String, active: Bool): Int64 \ {Db, DbError} = {
        let norm = normalizeBlockIdent(ident);
        let existing = Query.table("cms_blocks") |> Query.columns("id" :: Nil) |> Query.whereEq("identifier", norm) |> Query.fetchOneWith(Row.requireInt64("id"));
        match existing {
            case Some(id) =>
                let _ = Update.table("cms_blocks")
                    |> Update.set("title", title)
                    |> Update.set("content", content)
                    |> Update.set("active", if (active) 1 else 0)
                    |> Update.setRaw("updated_at", "CURRENT_TIMESTAMP")
                    |> Update.whereEq("id", id)
                    |> Update.execute;
                id
            case None =>
                Insert.table("cms_blocks")
                    |> Insert.set("identifier", norm)
                    |> Insert.set("title", title)
                    |> Insert.set("content", content)
                    |> Insert.set("active", if (active) 1 else 0)
                    |> Insert.insertAndGetId
        }
    }

    def dbDeleteCmsBlock(id: Int64): Bool \ {Db, DbError} =
        Delete.table("cms_blocks") |> Delete.whereEq("id", id) |> Delete.execute > 0

    def decodeUrlRewrite(r: Row): UrlRewrite \ DbError = {
        id           = Row.requireInt64("id", r),
        requestPath  = Row.requireString("request_path", r),
        targetPath   = Row.requireString("target_path", r),
        redirectCode = Row.requireInt("redirect_code", r),
        description  = Row.requireString("description", r)
    }

    def dbListUrlRewrites(): List[UrlRewrite] \ {Db, DbError} =
        Query.table("url_rewrites")
            |> Query.columns("id" :: "request_path" :: "target_path" :: "redirect_code" :: "description" :: Nil)
            |> Query.orderByDesc("id")
            |> Query.fetchAllWith(decodeUrlRewrite)

    def dbFindUrlRewrite(rp: String): Option[UrlRewrite] \ {Db, DbError} =
        Query.table("url_rewrites")
            |> Query.columns("id" :: "request_path" :: "target_path" :: "redirect_code" :: "description" :: Nil)
            |> Query.whereEq("request_path", rp)
            |> Query.fetchOneWith(decodeUrlRewrite)

    def dbSaveUrlRewrite(rp: String, tp: String, rc: Int32, desc: String): Int64 \ {Db, DbError} = {
        let cleanReq = normalizePath(rp);
        let code = if (rc == 302) 302 else 301;
        match dbFindUrlRewrite(cleanReq) {
            case Some(old) =>
                let _ = Update.table("url_rewrites")
                    |> Update.set("target_path", String.trim(tp))
                    |> Update.set("redirect_code", code)
                    |> Update.set("description", desc)
                    |> Update.whereEq("id", old#id)
                    |> Update.execute;
                old#id
            case None =>
                Insert.table("url_rewrites")
                    |> Insert.set("request_path", cleanReq)
                    |> Insert.set("target_path", String.trim(tp))
                    |> Insert.set("redirect_code", code)
                    |> Insert.set("description", desc)
                    |> Insert.insertAndGetId
        }
    }

    def dbDeleteUrlRewrite(id: Int64): Bool \ {Db, DbError} =
        Delete.table("url_rewrites") |> Delete.whereEq("id", id) |> Delete.execute > 0

    def decodeSearchTerm(r: Row): SearchTerm \ DbError = {
        id          = Row.requireInt64("id", r),
        queryText   = Row.requireString("query_text", r),
        synonymFor  = Row.requireString("synonym_for", r),
        redirectUrl = Row.requireString("redirect_url", r),
        hits        = Row.requireInt("hits", r),
        updatedAt   = Row.requireString("updated_at", r)
    }

    def dbListSearchTerms(): List[SearchTerm] \ {Db, DbError} =
        Query.table("search_terms")
            |> Query.columns("id" :: "query_text" :: "synonym_for" :: "redirect_url" :: "hits" :: "updated_at" :: Nil)
            |> Query.orderByDesc("hits")
            |> Query.orderByDesc("id")
            |> Query.fetchAllWith(decodeSearchTerm)

    def dbRecordSearchQuery(q: String): Option[SearchTerm] \ {Db, DbError} = {
        let clean = String.toLowerCase(String.trim(q));
        if (String.isEmpty(clean)) None
        else {
            let existing = Query.table("search_terms")
                |> Query.columns("id" :: "query_text" :: "synonym_for" :: "redirect_url" :: "hits" :: "updated_at" :: Nil)
                |> Query.whereEq("query_text", clean)
                |> Query.fetchOneWith(decodeSearchTerm);
            match existing {
                case Some(st) =>
                    let _ = Update.table("search_terms")
                        |> Update.set("hits", st#hits + 1)
                        |> Update.setRaw("updated_at", "CURRENT_TIMESTAMP")
                        |> Update.whereEq("id", st#id)
                        |> Update.execute;
                    Some({ hits = st#hits + 1 | st })
                case None =>
                    let id = Insert.table("search_terms")
                        |> Insert.set("query_text", clean)
                        |> Insert.set("synonym_for", "")
                        |> Insert.set("redirect_url", "")
                        |> Insert.set("hits", 1)
                        |> Insert.insertAndGetId;
                    Some({ id = id, queryText = clean, synonymFor = "", redirectUrl = "", hits = 1, updatedAt = "" })
            }
        }
    }

    def dbSaveSearchTerm(q: String, syn: String, redir: String): Int64 \ {Db, DbError} = {
        let clean = String.toLowerCase(String.trim(q));
        let existing = Query.table("search_terms") |> Query.columns("id" :: Nil) |> Query.whereEq("query_text", clean) |> Query.fetchOneWith(Row.requireInt64("id"));
        match existing {
            case Some(id) =>
                let _ = Update.table("search_terms")
                    |> Update.set("synonym_for", String.trim(syn))
                    |> Update.set("redirect_url", String.trim(redir))
                    |> Update.whereEq("id", id)
                    |> Update.execute;
                id
            case None =>
                Insert.table("search_terms")
                    |> Insert.set("query_text", clean)
                    |> Insert.set("synonym_for", String.trim(syn))
                    |> Insert.set("redirect_url", String.trim(redir))
                    |> Insert.set("hits", 0)
                    |> Insert.insertAndGetId
        }
    }

    def dbDeleteSearchTerm(id: Int64): Bool \ {Db, DbError} =
        Delete.table("search_terms") |> Delete.whereEq("id", id) |> Delete.execute > 0

    def decodeSubscriber(r: Row): NewsletterSubscriber \ DbError = {
        id        = Row.requireInt64("id", r),
        email     = Row.requireString("email", r),
        name      = Row.requireString("name", r),
        status    = Row.requireString("status", r),
        token     = Row.requireString("token", r),
        createdAt = Row.requireString("created_at", r)
    }

    def dbListNewsletterSubscribers(): List[NewsletterSubscriber] \ {Db, DbError} =
        Query.table("newsletter_subscribers")
            |> Query.columns("id" :: "email" :: "name" :: "status" :: "token" :: "created_at" :: Nil)
            |> Query.orderByDesc("id")
            |> Query.fetchAllWith(decodeSubscriber)

    def dbSubscribeNewsletter(email: String, name: String, token: String): NewsletterSubscriber \ {Db, DbError} = {
        let clean = String.toLowerCase(String.trim(email));
        let existing = Query.table("newsletter_subscribers")
            |> Query.columns("id" :: "email" :: "name" :: "status" :: "token" :: "created_at" :: Nil)
            |> Query.whereEq("email", clean)
            |> Query.fetchOneWith(decodeSubscriber);
        match existing {
            case Some(sub) =>
                let _ = Update.table("newsletter_subscribers")
                    |> Update.set("name", name)
                    |> Update.set("status", "subscribed")
                    |> Update.whereEq("id", sub#id)
                    |> Update.execute;
                { name = name, status = "subscribed" | sub }
            case None =>
                let id = Insert.table("newsletter_subscribers")
                    |> Insert.set("email", clean)
                    |> Insert.set("name", name)
                    |> Insert.set("status", "subscribed")
                    |> Insert.set("token", token)
                    |> Insert.insertAndGetId;
                { id = id, email = clean, name = name, status = "subscribed", token = token, createdAt = "" }
        }
    }

    def dbUnsubscribeNewsletter(token: String): Bool \ {Db, DbError} =
        Update.table("newsletter_subscribers") |> Update.set("status", "unsubscribed") |> Update.whereEq("token", token) |> Update.execute > 0

}
