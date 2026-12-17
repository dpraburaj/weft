pub mod Features.Auth.UserStore {
    use Features.Auth.UserStore
    use Shared.Domain.{CustomerAddress, CustomerInsight, User}
    use Time.Clock
    use weft::Weft.Crypto
    use weft::Weft.Db
    use weft::Weft.DbError
    use weft::Weft.JobQueue
    use weft::Weft.Json
    use weft::Weft.Row
    use weft::Weft.Sql.Col
    use weft::Weft.Sql.Cte
    use weft::Weft.Sql.Delete
    use weft::Weft.Sql.Expr
    use weft::Weft.Sql.Insert
    use weft::Weft.Sql.Query
    use weft::Weft.Sql.Table
    use weft::Weft.Sql.Update
    use weft::Weft.Sql.Window
    use weft::Weft.ToSql

    ///
    /// High-level persistence store for accounts, Setup Wizard owner creation, password resets,
    /// saved shipping addresses, customer wishlist, staff roles, and CTE + Window Customer CRM.
    ///
    pub eff UserStore {
        def findByEmail(email: String): Option[User]
        def findById(uid: Int64): Option[User]
        def hasAnyAdmin(): Bool
        def createUser(email: String, name: String, passwordHash: String): Int64
        def createAdminUser(email: String, name: String, passwordHash: String): Int64
        def updateProfile(uid: Int64, name: String, phone: String, marketingOptIn: Bool): Bool
        def updateCustomerCrm(uid: Int64, tags: String, notes: String): Bool
        def updateUserRole(uid: Int64, role: String): Bool
        def updatePasswordHash(uid: Int64, newHash: String): Bool

        // Password Reset Tokens (SHA-256 hashed, single-use, time-limited)
        def createPasswordReset(uid: Int64, email: String, name: String, rawToken: String, expiresAtMs: Int64): Unit
        def consumePasswordReset(rawToken: String, nowMs: Int64): Option[Int64]

        // Saved Addresses
        def listAddresses(uid: Int64): List[CustomerAddress]
        def findDefaultAddress(uid: Int64): Option[CustomerAddress]
        def addAddress(uid: Int64, label: String, shippingName: String, address: String, city: String, stateRegion: String, postalCode: String, country: String, makeDefault: Bool): Int64
        def deleteAddress(uid: Int64, addrId: Int64): Bool
        def setDefaultAddress(uid: Int64, addrId: Int64): Bool

        // Customer Wishlist
        def listWishlistProductIds(uid: Int64): List[Int64]
        def toggleWishlist(uid: Int64, productId: Int64): Bool

        // CRM Customer Insights (CTE + Window Rank)
        def listCustomerInsights(): List[CustomerInsight]
    }

    pub def runWithDb(f: Unit -> a \ ef): a \ (ef - UserStore) + {Db, DbError, JobQueue} =
        run {
            f()
        } with handler UserStore {
            def findByEmail(email, k)             = k(dbFindByEmail(email))
            def findById(uid, k)                  = k(dbFindById(uid))
            def hasAnyAdmin(k)                    = k(dbHasAnyAdmin())
            def createUser(e, n, hash, k)         = k(dbCreateUser(e, n, hash, "customer"))
            def createAdminUser(e, n, hash, k)    = k(dbCreateUser(e, n, hash, "admin"))
            def updateProfile(uid, n, ph, mkt, k) = k(dbUpdateProfile(uid, n, ph, mkt))
            def updateCustomerCrm(uid, t, n, k)   = k(dbUpdateCustomerCrm(uid, t, n))
            def updateUserRole(uid, role, k)      = k(dbUpdateUserRole(uid, role))
            def updatePasswordHash(uid, h, k)     = k(dbUpdatePasswordHash(uid, h))

            def createPasswordReset(uid, em, nm, tok, exp, k) = {
                dbCreatePasswordReset(uid, em, nm, tok, exp);
                k()
            }
            def consumePasswordReset(tok, nowMs, k) = k(dbConsumePasswordReset(tok, nowMs))

            def listAddresses(uid, k)             = k(dbListAddresses(uid))
            def findDefaultAddress(uid, k)        = k(dbFindDefaultAddress(uid))
            def addAddress(uid, lbl, sn, addr, c, reg, pc, ctry, defF, k) =
                k(dbAddAddress(uid, lbl, sn, addr, c, reg, pc, ctry, defF))
            def deleteAddress(uid, aid, k)        = k(dbDeleteAddress(uid, aid))
            def setDefaultAddress(uid, aid, k)    = k(dbSetDefaultAddress(uid, aid))

            def listWishlistProductIds(uid, k)    = k(dbListWishlistProductIds(uid))
            def toggleWishlist(uid, pid, k)       = k(dbToggleWishlist(uid, pid))

            def listCustomerInsights(k)           = k(dbListCustomerInsights())
        }

    ///
    /// 100% pure region-scoped in-memory `UserStore` for zero-DB, zero-IO vertical-slice unit tests.
    ///
    pub def runPure(seedUsers: List[User], f: Unit -> a \ ef): a \ (ef - UserStore) =
        region rc {
            let usersRef = Ref.fresh(rc, seedUsers);
            let addrsRef = Ref.fresh(rc, Nil);
            let resetsRef = Ref.fresh(rc, Nil);
            let wishlistRef = Ref.fresh(rc, Set.empty());
            let nextUid = Ref.fresh(rc, Int32.toInt64(List.length(seedUsers)) + 1i64);
            let nextAid = Ref.fresh(rc, 1i64);
            run {
                f()
            } with handler UserStore {
                def findByEmail(email, k) = {
                    let needle = String.toLowerCase(String.trim(email));
                    k(List.find(u -> String.toLowerCase(u#email) == needle, Ref.get(usersRef)))
                }
                def findById(uid, k) =
                    k(List.find(u -> u#id == uid, Ref.get(usersRef)))
                def hasAnyAdmin(k) =
                    k(List.exists(u -> u#role == "admin", Ref.get(usersRef)))
                def createUser(email, name, pwHash, k) = {
                    let id = Ref.get(nextUid);
                    Ref.put(id + 1i64, nextUid);
                    let u: User = {
                        id = id, email = String.toLowerCase(String.trim(email)),
                        name = String.trim(name), passwordHash = pwHash, role = "customer",
                        phone = "", tags = "", marketingOptIn = false, notes = "", createdAt = "2026-01-01"
                    };
                    Ref.transform(xs -> List.append(xs, u :: Nil), usersRef);
                    k(id)
                }
                def createAdminUser(email, name, pwHash, k) = {
                    let id = Ref.get(nextUid);
                    Ref.put(id + 1i64, nextUid);
                    let u: User = {
                        id = id, email = String.toLowerCase(String.trim(email)),
                        name = String.trim(name), passwordHash = pwHash, role = "admin",
                        phone = "", tags = "staff", marketingOptIn = false, notes = "", createdAt = "2026-01-01"
                    };
                    Ref.transform(xs -> List.append(xs, u :: Nil), usersRef);
                    k(id)
                }
                def updateProfile(uid, name, phone, mkt, k) = {
                    let exists = List.exists(u -> u#id == uid, Ref.get(usersRef));
                    Ref.transform(xs -> List.map(u ->
                        if (u#id == uid) { name = String.trim(name), phone = String.trim(phone), marketingOptIn = mkt | u }
                        else u
                    , xs), usersRef);
                    k(exists)
                }
                def updateCustomerCrm(uid, tags, notes, k) = {
                    let exists = List.exists(u -> u#id == uid, Ref.get(usersRef));
                    Ref.transform(xs -> List.map(u ->
                        if (u#id == uid) { tags = tags, notes = notes | u } else u
                    , xs), usersRef);
                    k(exists)
                }
                def updateUserRole(uid, role, k) = {
                    let exists = List.exists(u -> u#id == uid, Ref.get(usersRef));
                    Ref.transform(xs -> List.map(u ->
                        if (u#id == uid) { role = role | u } else u
                    , xs), usersRef);
                    k(exists)
                }
                def updatePasswordHash(uid, newHash, k) = {
                    let exists = List.exists(u -> u#id == uid, Ref.get(usersRef));
                    Ref.transform(xs -> List.map(u ->
                        if (u#id == uid) { passwordHash = newHash | u } else u
                    , xs), usersRef);
                    k(exists)
                }
                def createPasswordReset(uid, _em, _nm, rawTok, expMs, k) = {
                    let hash = Crypto.sha256Hex(rawTok);
                    Ref.transform(xs -> (uid, hash, expMs, false) :: xs, resetsRef);
                    k()
                }
                def consumePasswordReset(rawTok, nowMs, k) = {
                    let hash = Crypto.sha256Hex(rawTok);
                    match List.find(match (_, h, exp, used) -> h == hash and not used and exp >= nowMs, Ref.get(resetsRef)) {
                        case None => k(None)
                        case Some((uid, _, _, _)) =>
                            Ref.transform(xs -> List.map(match (u, h, exp, used) ->
                                if (h == hash) (u, h, exp, true) else (u, h, exp, used)
                            , xs), resetsRef);
                            k(Some(uid))
                    }
                }
                def listAddresses(uid, k) =
                    k(List.filter(a -> a#userId == uid, Ref.get(addrsRef)))
                def findDefaultAddress(uid, k) = {
                    let mine = List.filter(a -> a#userId == uid, Ref.get(addrsRef));
                    k(match List.find(a -> a#isDefault, mine) {
                        case Some(a) => Some(a)
                        case None    => List.head(mine)
                    })
                }
                def addAddress(uid, lbl, sn, addr, city, reg, pc, ctry, mkDef, k) = {
                    let aid = Ref.get(nextAid);
                    Ref.put(aid + 1i64, nextAid);
                    let mine = List.filter(a -> a#userId == uid, Ref.get(addrsRef));
                    let isDef = mkDef or List.isEmpty(mine);
                    if (isDef) {
                        Ref.transform(xs -> List.map(a -> if (a#userId == uid) { isDefault = false | a } else a, xs), addrsRef)
                    } else ();
                    let rec: CustomerAddress = {
                        id = aid, userId = uid, label = lbl, shippingName = sn,
                        address = addr, city = city, stateRegion = reg, postalCode = pc,
                        country = ctry, isDefault = isDef
                    };
                    Ref.transform(xs -> rec :: xs, addrsRef);
                    k(aid)
                }
                def deleteAddress(uid, aid, k) = {
                    let before = List.length(Ref.get(addrsRef));
                    Ref.transform(xs -> List.filter(a -> not (a#userId == uid and a#id == aid), xs), addrsRef);
                    k(List.length(Ref.get(addrsRef)) < before)
                }
                def setDefaultAddress(uid, aid, k) = {
                    let exists = List.exists(a -> a#userId == uid and a#id == aid, Ref.get(addrsRef));
                    if (exists) {
                        Ref.transform(xs -> List.map(a ->
                            if (a#userId == uid) { isDefault = (a#id == aid) | a } else a
                        , xs), addrsRef)
                    } else ();
                    k(exists)
                }
                def listWishlistProductIds(uid, k) = {
                    let ids = Set.toList(Ref.get(wishlistRef))
                        |> List.filterMap(match (u, p) -> if (u == uid) Some(p) else None);
                    k(ids)
                }
                def toggleWishlist(uid, pid, k) = {
                    let cur = Ref.get(wishlistRef);
                    if (Set.memberOf((uid, pid), cur)) {
                        Ref.put(Set.remove((uid, pid), cur), wishlistRef);
                        k(false)
                    } else {
                        Ref.put(Set.insert((uid, pid), cur), wishlistRef);
                        k(true)
                    }
                }
                def listCustomerInsights(k) = {
                    let insights = List.zipWithIndex(Ref.get(usersRef)) |> List.map(match (idx, u) -> {
                        userId = u#id, email = u#email, name = u#name, role = u#role,
                        tags = u#tags, marketingOptIn = u#marketingOptIn, orderCount = 0i64,
                        lifetimeSpendCents = 0i64, aovCents = 0i64, spendRank = Int32.toInt64(idx + 1),
                        tier = "Prospect", createdAt = u#createdAt
                    });
                    k(insights)
                }
            }
        }

    // --- SQLite Repository Queries ---

    def colId(): Col[Int64]            = Col.int64("id")
    def colEmail(): Col[String]        = Col.text("email")
    def colName(): Col[String]         = Col.text("name")
    def colPasswordHash(): Col[String] = Col.text("password_hash")
    def colRole(): Col[String]         = Col.text("role")

    def usersTable(): Table[User] =
        Table.make(
            "users",
            "id" :: "email" :: "name" :: "password_hash" :: "role" :: "phone" :: "tags" :: "marketing_opt_in" :: "notes" :: "created_at" :: Nil,
            decodeUser
        )

    def decodeUser(r: Row): User \ DbError = {
        id             = Col.read(colId(), r),
        email          = Col.read(colEmail(), r),
        name           = Col.read(colName(), r),
        passwordHash   = Col.read(colPasswordHash(), r),
        role           = Col.read(colRole(), r),
        phone          = Row.requireString("phone", r),
        tags           = Row.requireString("tags", r),
        marketingOptIn = Row.requireInt("marketing_opt_in", r) != 0,
        notes          = Row.requireString("notes", r),
        createdAt      = Row.requireString("created_at", r)
    }

    def dbFindByEmail(email: String): Option[User] \ {Db, DbError} =
        Table.read(usersTable())
            |> Query.whereRaw("LOWER(email) = LOWER(?)", ToSql.toSql(String.trim(email)) :: Nil)
            |> Table.fetchOne(usersTable())

    def dbFindById(uid: Int64): Option[User] \ {Db, DbError} =
        Table.findBy(usersTable(), colId(), uid)

    def dbHasAnyAdmin(): Bool \ {Db, DbError} =
        Query.table("users")
            |> Query.whereEq("role", "admin")
            |> Query.count > 0i64

    def dbCreateUser(email: String, name: String, passwordHash: String, role: String): Int64 \ {Db, DbError} =
        Table.insert(usersTable())
            |> Col.setInsert(colEmail(), String.toLowerCase(String.trim(email)))
            |> Col.setInsert(colName(), String.trim(name))
            |> Col.setInsert(colPasswordHash(), passwordHash)
            |> Col.setInsert(colRole(), role)
            |> Insert.insertAndGetId

    def dbUpdateProfile(uid: Int64, name: String, phone: String, marketingOptIn: Bool): Bool \ {Db, DbError} =
        Update.table("users")
            |> Update.set("name", String.trim(name))
            |> Update.set("phone", String.trim(phone))
            |> Update.set("marketing_opt_in", if (marketingOptIn) 1 else 0)
            |> Update.whereEq("id", uid)
            |> Update.execute > 0

    def dbUpdateCustomerCrm(uid: Int64, tags: String, notes: String): Bool \ {Db, DbError} =
        Update.table("users")
            |> Update.set("tags", String.trim(tags))
            |> Update.set("notes", String.trim(notes))
            |> Update.whereEq("id", uid)
            |> Update.execute > 0

    def dbUpdateUserRole(uid: Int64, role: String): Bool \ {Db, DbError} =
        Update.table("users")
            |> Update.set("role", role)
            |> Update.whereEq("id", uid)
            |> Update.execute > 0

    def dbUpdatePasswordHash(uid: Int64, newHash: String): Bool \ {Db, DbError} =
        Update.table("users")
            |> Update.set("password_hash", newHash)
            |> Update.whereEq("id", uid)
            |> Update.execute > 0

    def dbCreatePasswordReset(uid: Int64, email: String, name: String, rawToken: String, expiresAtMs: Int64): Unit \ {Db, DbError, JobQueue} = {
        let hash = Crypto.sha256Hex(rawToken);
        let _ = Insert.table("password_resets")
            |> Insert.set("user_id", uid)
            |> Insert.set("token_hash", hash)
            |> Insert.set("expires_at_ms", expiresAtMs)
            |> Insert.set("used", 0)
            |> Insert.execute;
        let _ = JobQueue.dispatch(
            "auth.password_reset_email",
            Json.obj(
                ("email", Json.str(email)) ::
                ("name",  Json.str(name)) ::
                ("token", Json.str(rawToken)) ::
                Nil
            )
        );
        ()
    }

    def dbConsumePasswordReset(rawToken: String, nowMs: Int64): Option[Int64] \ {Db, DbError} = {
        let hash = Crypto.sha256Hex(rawToken);
        Db.transaction(() -> {
            let found = Query.table("password_resets")
                |> Query.columns("id" :: "user_id" :: "expires_at_ms" :: "used" :: Nil)
                |> Query.whereEq("token_hash", hash)
                |> Query.fetchOneWith(r -> (
                    Row.requireInt64("id", r),
                    Row.requireInt64("user_id", r),
                    Row.requireInt64("expires_at_ms", r),
                    Row.requireInt("used", r) != 0
                ));
            match found {
                case Some((rid, uid, expMs, used)) if not used and expMs >= nowMs =>
                    let _ = Update.table("password_resets")
                        |> Update.set("used", 1)
                        |> Update.whereEq("id", rid)
                        |> Update.execute;
                    Some(uid)
                case _ => None
            }
        })
    }

    // --- Saved Shipping Addresses ---

    def decodeAddress(r: Row): CustomerAddress \ DbError = {
        id           = Row.requireInt64("id", r),
        userId       = Row.requireInt64("user_id", r),
        label        = Row.requireString("label", r),
        shippingName = Row.requireString("shipping_name", r),
        address      = Row.requireString("address", r),
        city         = Row.requireString("city", r),
        stateRegion  = Row.requireString("region", r),
        postalCode   = Row.requireString("postal_code", r),
        country      = Row.requireString("country", r),
        isDefault    = Row.requireInt("is_default", r) != 0
    }

    def dbListAddresses(uid: Int64): List[CustomerAddress] \ {Db, DbError} =
        Query.table("customer_addresses")
            |> Query.columns("id" :: "user_id" :: "label" :: "shipping_name" :: "address" :: "city" :: "region" :: "postal_code" :: "country" :: "is_default" :: Nil)
            |> Query.whereEq("user_id", uid)
            |> Query.orderByDesc("is_default")
            |> Query.orderByDesc("id")
            |> Query.fetchAllWith(decodeAddress)

    def dbFindDefaultAddress(uid: Int64): Option[CustomerAddress] \ {Db, DbError} =
        Query.table("customer_addresses")
            |> Query.columns("id" :: "user_id" :: "label" :: "shipping_name" :: "address" :: "city" :: "region" :: "postal_code" :: "country" :: "is_default" :: Nil)
            |> Query.whereEq("user_id", uid)
            |> Query.orderByDesc("is_default")
            |> Query.orderByAsc("id")
            |> Query.limit(1)
            |> Query.fetchOneWith(decodeAddress)

    def dbAddAddress(
        uid: Int64,
        label: String,
        shippingName: String,
        address: String,
        city: String,
        stateRegion: String,
        postalCode: String,
        country: String,
        makeDefault: Bool
    ): Int64 \ {Db, DbError} =
        Db.transaction(() -> {
            let existingCnt = Query.table("customer_addresses") |> Query.whereEq("user_id", uid) |> Query.count;
            let shouldBeDefault = makeDefault or existingCnt == 0i64;
            if (shouldBeDefault) {
                let _ = Update.table("customer_addresses")
                    |> Update.set("is_default", 0)
                    |> Update.whereEq("user_id", uid)
                    |> Update.execute;
                ()
            } else ();
            Insert.table("customer_addresses")
                |> Insert.set("user_id", uid)
                |> Insert.set("label", label)
                |> Insert.set("shipping_name", shippingName)
                |> Insert.set("address", address)
                |> Insert.set("city", city)
                |> Insert.set("region", stateRegion)
                |> Insert.set("postal_code", postalCode)
                |> Insert.set("country", country)
                |> Insert.set("is_default", if (shouldBeDefault) 1 else 0)
                |> Insert.insertAndGetId
        })

    def dbDeleteAddress(uid: Int64, addrId: Int64): Bool \ {Db, DbError} =
        Delete.table("customer_addresses")
            |> Delete.whereEq("id", addrId)
            |> Delete.whereEq("user_id", uid)
            |> Delete.execute > 0

    def dbSetDefaultAddress(uid: Int64, addrId: Int64): Bool \ {Db, DbError} =
        Db.transaction(() -> {
            let _ = Update.table("customer_addresses")
                |> Update.set("is_default", 0)
                |> Update.whereEq("user_id", uid)
                |> Update.execute;
            Update.table("customer_addresses")
                |> Update.set("is_default", 1)
                |> Update.whereEq("id", addrId)
                |> Update.whereEq("user_id", uid)
                |> Update.execute > 0
        })

    // --- Wishlist ---

    def dbListWishlistProductIds(uid: Int64): List[Int64] \ {Db, DbError} =
        Query.table("wishlist_items")
            |> Query.columns("product_id" :: Nil)
            |> Query.whereEq("user_id", uid)
            |> Query.orderByDesc("created_at")
            |> Query.fetchAllWith(r -> Row.requireInt64("product_id", r))

    def dbToggleWishlist(uid: Int64, productId: Int64): Bool \ {Db, DbError} = {
        let deleted = Delete.table("wishlist_items")
            |> Delete.whereEq("user_id", uid)
            |> Delete.whereEq("product_id", productId)
            |> Delete.execute;
        if (deleted > 0) false
        else {
            let _ = Insert.batch("wishlist_items", "user_id" :: "product_id" :: Nil)
                |> Insert.addRow(ToSql.toSql(uid) :: ToSql.toSql(productId) :: Nil)
                |> Insert.onConflictDoNothing("user_id" :: "product_id" :: Nil)
                |> Insert.execute;
            true
        }
    }

    // --- Customer CRM Insights (CTE + Window Rank) ---

    def dbListCustomerInsights(): List[CustomerInsight] \ {Db, DbError} = {
        let spendCteQuery = Query.tableAs("users", "u")
            |> Query.columns(
                "u.id AS user_id" ::
                "u.email" ::
                "u.name" ::
                "u.role" ::
                "u.tags" ::
                "u.marketing_opt_in" ::
                "u.created_at" ::
                "COUNT(o.id) AS order_count" ::
                "COALESCE(SUM(CASE WHEN o.financial_status != 'voided' THEN o.total_cents - o.refunded_cents ELSE 0 END), 0) AS lifetime_spend_cents" ::
                Nil
            )
            |> Query.leftJoin("orders o", "o.user_id = u.id")
            |> Query.groupBy("u.id" :: "u.email" :: "u.name" :: "u.role" :: "u.tags" :: "u.marketing_opt_in" :: "u.created_at" :: Nil);

        let spendCte = Cte.make("customer_ltv", spendCteQuery);
        let rankExpr = Window.over(
            Window.spec() |> Window.orderByDesc("lifetime_spend_cents") |> Window.orderByAsc("user_id"),
            Window.rank()
        );

        Query.table("customer_ltv")
            |> Query.withCteDef(spendCte)
            |> Query.selectCols(
                Expr.col("user_id") ::
                Expr.col("email") ::
                Expr.col("name") ::
                Expr.col("role") ::
                Expr.col("tags") ::
                Expr.col("marketing_opt_in") ::
                Expr.col("created_at") ::
                Expr.col("order_count") ::
                Expr.col("lifetime_spend_cents") ::
                Expr.label("spend_rank", rankExpr) ::
                Nil
            )
            |> Query.orderByDesc("lifetime_spend_cents")
            |> Query.orderByAsc("user_id")
            |> Query.fetchAllWith(r -> {
                let ordCnt = Row.requireInt64("order_count", r);
                let ltv = Row.requireInt64("lifetime_spend_cents", r);
                let aov = if (ordCnt == 0i64) 0i64 else ltv / ordCnt;
                let tier = if (ltv >= 15000i64) "VIP" else if (ordCnt >= 2i64) "Repeat" else if (ordCnt == 1i64) "Active" else "Prospect";
                {
                    userId             = Row.requireInt64("user_id", r),
                    email              = Row.requireString("email", r),
                    name               = Row.requireString("name", r),
                    role               = Row.requireString("role", r),
                    tags               = Row.requireString("tags", r),
                    marketingOptIn     = Row.requireInt("marketing_opt_in", r) != 0,
                    orderCount         = ordCnt,
                    lifetimeSpendCents = ltv,
                    aovCents           = aov,
                    spendRank          = Row.requireInt64("spend_rank", r),
                    tier               = tier,
                    createdAt          = Row.requireString("created_at", r)
                }
            })
    }

}
