pub mod Features.Catalog.StoreSettingsStore {
    use Features.Catalog.StoreSettingsStore
    use Shared.Domain
    use Shared.Domain.{AdminAuditEntry, CmsPage, StoreSettings}
    use weft::Weft.Db
    use weft::Weft.DbError
    use weft::Weft.DbError.Kind
    use weft::Weft.Row
    use weft::Weft.Sql.Insert
    use weft::Weft.Sql.Query
    use weft::Weft.Sql.Update

    ///
    /// Focused domain effect for white-label store settings, online store CMS pages, and admin audit logs.
    ///
    pub eff StoreSettingsStore {
        def getStoreSettings(): StoreSettings
        def updateStoreSettings(settings: StoreSettings): Unit
        def listCmsPages(includeDrafts: Bool): List[CmsPage]
        def findCmsPage(handle: String): Option[CmsPage]
        def saveCmsPage(handle: String, title: String, body: String, published: Bool): Int64
        def recordAudit(actor: String, action: String, resource: String, detail: String): Unit
        def listAuditLog(limit: Int32): List[AdminAuditEntry]
    }

    pub def runPure(seedPages: List[CmsPage], f: Unit -> a \ ef): a \ (ef - StoreSettingsStore) =
        region rc {
            let pagesRef = Ref.fresh(rc, seedPages);
            let settingsRef = Ref.fresh(rc, Domain.defaultStoreSettings());
            let auditRef = Ref.fresh(rc, Nil);
            let nextPageId = Ref.fresh(rc, 50i64);
            let nextAuditId = Ref.fresh(rc, 1i64);
            run {
                f()
            } with handler StoreSettingsStore {
                def getStoreSettings(k) = k(Ref.get(settingsRef))
                def updateStoreSettings(st, k) = { Ref.put(st, settingsRef); k() }
                def listCmsPages(incDrafts, k) =
                    k(if (incDrafts) Ref.get(pagesRef) else List.filter(p -> p#published, Ref.get(pagesRef)))
                def findCmsPage(h, k) = k(List.find(p -> p#handle == h, Ref.get(pagesRef)))
                def saveCmsPage(handle, title, body, pubF, k) = {
                    match List.find(p -> p#handle == handle, Ref.get(pagesRef)) {
                        case Some(old) =>
                            let upd = { title = title, body = body, published = pubF | old };
                            Ref.transform(xs -> List.map(p -> if (p#id == old#id) upd else p, xs), pagesRef);
                            k(old#id)
                        case None =>
                            let id = Ref.get(nextPageId);
                            Ref.put(id + 1i64, nextPageId);
                            let pg: CmsPage = { id = id, handle = handle, title = title, body = body, published = pubF, updatedAt = "2026-01-01" };
                            Ref.transform(xs -> pg :: xs, pagesRef);
                            k(id)
                    }
                }
                def recordAudit(actor, action, resource, detail, k) = {
                    let id = Ref.get(nextAuditId);
                    Ref.put(id + 1i64, nextAuditId);
                    let entry: AdminAuditEntry = {
                        id = id, actor = actor, action = action, resource = resource,
                        detail = detail, createdAt = "2026-01-01"
                    };
                    Ref.transform(xs -> entry :: xs, auditRef);
                    k()
                }
                def listAuditLog(lim, k) = k(List.take(lim, Ref.get(auditRef)))
            }
        }

    pub def runWithDb(f: Unit -> a \ ef): a \ (ef - StoreSettingsStore) + {Db, DbError} =
        run {
            f()
        } with handler StoreSettingsStore {
            def getStoreSettings(k)         = k(dbGetStoreSettings())
            def updateStoreSettings(st, k)  = { dbUpdateStoreSettings(st); k() }
            def listCmsPages(inc, k)        = k(dbListCmsPages(inc))
            def findCmsPage(h, k)           = k(dbFindCmsPage(h))
            def saveCmsPage(h, t, b, p, k)  = k(dbSaveCmsPage(h, t, b, p))
            def recordAudit(a, act, r, d, k) = { dbRecordAudit(a, act, r, d); k() }
            def listAuditLog(lim, k)        = k(dbListAuditLog(lim))
        }

    def decodeCmsPage(r: Row): CmsPage \ DbError = {
        id        = Row.requireInt64("id", r),
        handle    = Row.requireString("handle", r),
        title     = Row.requireString("title", r),
        body      = Row.requireString("body", r),
        published = Row.requireInt("published", r) != 0,
        updatedAt = Row.requireString("updated_at", r)
    }

    def dbListCmsPages(includeDrafts: Bool): List[CmsPage] \ {Db, DbError} = {
        let q = Query.table("cms_pages") |> Query.columns("id" :: "handle" :: "title" :: "body" :: "published" :: "updated_at" :: Nil);
        let filtered = if (includeDrafts) q else q |> Query.whereEq("published", 1);
        filtered |> Query.orderByAsc("title") |> Query.fetchAllWith(decodeCmsPage)
    }

    def dbFindCmsPage(handle: String): Option[CmsPage] \ {Db, DbError} =
        Query.table("cms_pages") |> Query.columns("id" :: "handle" :: "title" :: "body" :: "published" :: "updated_at" :: Nil)
            |> Query.whereEq("handle", handle) |> Query.fetchOneWith(decodeCmsPage)

    def dbSaveCmsPage(handle: String, title: String, body: String, published: Bool): Int64 \ {Db, DbError} = {
        let pubInt = if (published) 1 else 0;
        match dbFindCmsPage(handle) {
            case Some(existing) =>
                let _ = Update.table("cms_pages")
                    |> Update.set("title", title)
                    |> Update.set("body", body)
                    |> Update.set("published", pubInt)
                    |> Update.setRaw("updated_at", "CURRENT_TIMESTAMP")
                    |> Update.whereEq("id", existing#id)
                    |> Update.execute;
                existing#id
            case None =>
                Insert.table("cms_pages")
                    |> Insert.set("handle", handle)
                    |> Insert.set("title", title)
                    |> Insert.set("body", body)
                    |> Insert.set("published", pubInt)
                    |> Insert.insertAndGetId
        }
    }

    def decodeStoreSettings(r: Row): StoreSettings \ DbError = {
        let res = region rc {
            let errRef = Ref.fresh(rc, None);
            let reqS = col -> match Row.getString(col, r) {
                case Some(v) => v
                case None    => { Ref.put(Some("Expected String in column '${col}'"), errRef); "" }
            };
            let reqI = col -> match Row.getInt(col, r) {
                case Some(v) => v
                case None    => { Ref.put(Some("Expected Int32 in column '${col}'"), errRef); 0 }
            };
            let reqI64 = col -> match Row.getInt64(col, r) {
                case Some(v) => v
                case None    => { Ref.put(Some("Expected Int64 in column '${col}'"), errRef); 0i64 }
            };
            let s = {
                storeName              = reqS("store_name"),
                tagline                = reqS("tagline"),
                announcementText       = reqS("announcement_text"),
                freeShipThresholdCents = reqI64("free_ship_threshold_cents"),
                supportEmail           = reqS("support_email"),
                storeAddress           = reqS("store_address"),
                currencyCode           = reqS("currency_code"),
                currencySymbol         = reqS("currency_symbol"),
                heroKicker             = reqS("hero_kicker"),
                heroTitle              = reqS("hero_title"),
                heroSubtitle           = reqS("hero_subtitle"),
                accentColor            = reqS("accent_color"),
                paymentMode            = reqS("payment_mode"),
                guestCheckoutEnabled   = reqI("guest_checkout_enabled") != 0
            };
            match Ref.get(errRef) {
                case Some(msg) => Err(msg)
                case None      => Ok(s)
            }
        };
        match res {
            case Ok(s)    => s
            case Err(msg) => DbError.raise(Kind.ColumnDecodeError, msg)
        }
    }

    def dbGetStoreSettings(): StoreSettings \ {Db, DbError} =
        Query.table("store_settings")
            |> Query.columns(
                "store_name" :: "tagline" :: "announcement_text" :: "free_ship_threshold_cents" ::
                "support_email" :: "store_address" :: "currency_code" :: "currency_symbol" ::
                "hero_kicker" :: "hero_title" :: "hero_subtitle" :: "accent_color" ::
                "payment_mode" :: "guest_checkout_enabled" :: Nil
            )
            |> Query.whereEq("id", 1i64)
            |> Query.fetchOneWith(decodeStoreSettings)
            |> Option.getWithDefault(Domain.defaultStoreSettings())

    def dbUpdateStoreSettings(s: StoreSettings): Unit \ {Db, DbError} = {
        let exists = Query.table("store_settings") |> Query.whereEq("id", 1i64) |> Query.count > 0i64;
        if (exists) {
            let _ = Update.table("store_settings")
                |> Update.set("store_name", s#storeName)
                |> Update.set("tagline", s#tagline)
                |> Update.set("announcement_text", s#announcementText)
                |> Update.set("free_ship_threshold_cents", Int64.max(0i64, s#freeShipThresholdCents))
                |> Update.set("support_email", s#supportEmail)
                |> Update.set("store_address", s#storeAddress)
                |> Update.set("currency_code", s#currencyCode)
                |> Update.set("currency_symbol", s#currencySymbol)
                |> Update.set("hero_kicker", s#heroKicker)
                |> Update.set("hero_title", s#heroTitle)
                |> Update.set("hero_subtitle", s#heroSubtitle)
                |> Update.set("accent_color", s#accentColor)
                |> Update.set("payment_mode", s#paymentMode)
                |> Update.set("guest_checkout_enabled", if (s#guestCheckoutEnabled) 1 else 0)
                |> Update.whereEq("id", 1i64)
                |> Update.execute;
            ()
        } else {
            let _ = Insert.table("store_settings")
                |> Insert.set("id", 1i64)
                |> Insert.set("store_name", s#storeName)
                |> Insert.set("tagline", s#tagline)
                |> Insert.set("announcement_text", s#announcementText)
                |> Insert.set("free_ship_threshold_cents", Int64.max(0i64, s#freeShipThresholdCents))
                |> Insert.set("support_email", s#supportEmail)
                |> Insert.set("store_address", s#storeAddress)
                |> Insert.set("currency_code", s#currencyCode)
                |> Insert.set("currency_symbol", s#currencySymbol)
                |> Insert.set("hero_kicker", s#heroKicker)
                |> Insert.set("hero_title", s#heroTitle)
                |> Insert.set("hero_subtitle", s#heroSubtitle)
                |> Insert.set("accent_color", s#accentColor)
                |> Insert.set("payment_mode", s#paymentMode)
                |> Insert.set("guest_checkout_enabled", if (s#guestCheckoutEnabled) 1 else 0)
                |> Insert.execute;
            ()
        }
    }

    def dbRecordAudit(actor: String, action: String, resource: String, detail: String): Unit \ {Db, DbError} = {
        let _ = Insert.table("admin_audit_log")
            |> Insert.set("actor", actor)
            |> Insert.set("action", action)
            |> Insert.set("resource", resource)
            |> Insert.set("detail", detail)
            |> Insert.execute;
        ()
    }

    def dbListAuditLog(lim: Int32): List[AdminAuditEntry] \ {Db, DbError} =
        Query.table("admin_audit_log")
            |> Query.columns("id" :: "actor" :: "action" :: "resource" :: "detail" :: "created_at" :: Nil)
            |> Query.orderByDesc("id")
            |> Query.limit(Int32.max(1, lim))
            |> Query.fetchAllWith(r -> {
                id        = Row.requireInt64("id", r),
                actor     = Row.requireString("actor", r),
                action    = Row.requireString("action", r),
                resource  = Row.requireString("resource", r),
                detail    = Row.requireString("detail", r),
                createdAt = Row.requireString("created_at", r)
            })

}
