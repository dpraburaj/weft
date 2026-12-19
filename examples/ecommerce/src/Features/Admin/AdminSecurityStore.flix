pub mod Features.Admin.AdminSecurityStore {
    use Features.Admin.AdminSecurityStore
    use Shared.Domain
    use Shared.Domain.{AdminRole, AdminTwoFactor, SystemIndexer}
    use Shared.Money
    use weft::Weft.Db
    use weft::Weft.DbError
    use weft::Weft.Row
    use weft::Weft.Sql.Insert
    use weft::Weft.Sql.Query
    use weft::Weft.Sql.Update
    use weft::Weft.ToSql

    ///
    /// Focused domain effect for Enterprise Commerce Enterprise Admin Security & System Ops:
    /// Granular Admin ACL Roles, TOTP Two-Factor Authentication (RFC 6238), and Indexer Management.
    ///
    pub eff AdminSecurityStore {
        def listAdminRoles(): List[AdminRole]
        def findAdminRole(code: String): Option[AdminRole]
        def saveAdminRole(code: String, name: String, permissions: String): Int64
        def getUserAdminRole(userId: Int64): String
        def setUserAdminRole(userId: Int64, roleCode: String): Bool

        def getTwoFactor(userId: Int64): Option[AdminTwoFactor]
        def setupTwoFactor(userId: Int64, secretBase32: String, recoveryCodes: String): AdminTwoFactor
        def enableTwoFactor(userId: Int64): Bool
        def disableTwoFactor(userId: Int64): Bool

        def listIndexers(): List[SystemIndexer]
        def reindexAll(): List[SystemIndexer]
        def reindexOne(code: String): Option[SystemIndexer]
    }

    pub def runPure(f: Unit -> a \ ef): a \ (ef - AdminSecurityStore) =
        region rc {
            let initUserRoles: Map[Int64, String] = Map.empty();
            let initTwoFa: Map[Int64, AdminTwoFactor] = Map.empty();
            let rolesRef     = Ref.fresh(rc, Domain.defaultAdminRoles());
            let userRolesRef = Ref.fresh(rc, initUserRoles);
            let twoFaRef     = Ref.fresh(rc, initTwoFa);
            let indexersRef  = Ref.fresh(rc, Domain.defaultIndexers());
            let nextId       = Ref.fresh(rc, 20i64);
            def freshId(): Int64 \ {Read[rc], Write[rc]} = { let i = Ref.get(nextId); Ref.put(i + 1i64, nextId); i };
            run {
                f()
            } with handler AdminSecurityStore {
                def listAdminRoles(k) = k(Ref.get(rolesRef))
                def findAdminRole(code, k) =
                    k(List.find(r -> r#code == String.toLowerCase(String.trim(code)), Ref.get(rolesRef)))
                def saveAdminRole(code, name, perms, k) = {
                    let norm = String.replace({src = "-"}, {dst = "_"}, Money.slugify(code));
                    match List.find(r -> r#code == norm, Ref.get(rolesRef)) {
                        case Some(old) =>
                            Ref.transform(xs -> List.map(r -> if (r#id == old#id) { name = name, permissions = perms | r } else r, xs), rolesRef);
                            k(old#id)
                        case None =>
                            let id = freshId();
                            let role: AdminRole = { id = id, code = norm, name = name, permissions = perms };
                            Ref.transform(xs -> List.append(xs, role :: Nil), rolesRef);
                            k(id)
                    }
                }
                def getUserAdminRole(uid, k) =
                    k(Map.get(uid, Ref.get(userRolesRef)) |> Option.getWithDefault("super_admin"))
                def setUserAdminRole(uid, roleCode, k) = {
                    Ref.transform(m -> Map.insert(uid, roleCode, m), userRolesRef);
                    k(true)
                }

                def getTwoFactor(uid, k) = k(Map.get(uid, Ref.get(twoFaRef)))
                def setupTwoFactor(uid, secret, rec, k) = {
                    let tf: AdminTwoFactor = {
                        userId = uid, secretBase32 = secret, enabled = false,
                        recoveryCodes = rec, updatedAt = "2026-01-01 00:00:00"
                    };
                    Ref.transform(m -> Map.insert(uid, tf, m), twoFaRef);
                    k(tf)
                }
                def enableTwoFactor(uid, k) =
                    match Map.get(uid, Ref.get(twoFaRef)) {
                        case Some(tf) =>
                            Ref.transform(m -> Map.insert(uid, { enabled = true | tf }, m), twoFaRef);
                            k(true)
                        case None => k(false)
                    }
                def disableTwoFactor(uid, k) =
                    match Map.get(uid, Ref.get(twoFaRef)) {
                        case Some(tf) =>
                            Ref.transform(m -> Map.insert(uid, { enabled = false | tf }, m), twoFaRef);
                            k(true)
                        case None => k(false)
                    }

                def listIndexers(k) = k(Ref.get(indexersRef))
                def reindexAll(k) = {
                    Ref.transform(xs -> List.map(ix -> { status = "ready", lastRunAt = "just now" | ix }, xs), indexersRef);
                    k(Ref.get(indexersRef))
                }
                def reindexOne(code, k) = {
                    Ref.transform(xs -> List.map(ix -> if (ix#code == code) { status = "ready", lastRunAt = "just now" | ix } else ix, xs), indexersRef);
                    k(List.find(ix -> ix#code == code, Ref.get(indexersRef)))
                }
            }
        }

    pub def runWithDb(f: Unit -> a \ ef): a \ (ef - AdminSecurityStore) + {Db, DbError} =
        run {
            f()
        } with handler AdminSecurityStore {
            def listAdminRoles(k) = k(dbListAdminRoles())
            def findAdminRole(code, k) = k(dbFindAdminRole(code))
            def saveAdminRole(code, name, perms, k) = k(dbSaveAdminRole(code, name, perms))
            def getUserAdminRole(uid, k) = k(dbGetUserAdminRole(uid))
            def setUserAdminRole(uid, roleCode, k) = k(dbSetUserAdminRole(uid, roleCode))

            def getTwoFactor(uid, k) = k(dbGetTwoFactor(uid))
            def setupTwoFactor(uid, secret, rec, k) = k(dbSetupTwoFactor(uid, secret, rec))
            def enableTwoFactor(uid, k) = k(dbEnableTwoFactor(uid))
            def disableTwoFactor(uid, k) = k(dbDisableTwoFactor(uid))

            def listIndexers(k) = k(dbListIndexers())
            def reindexAll(k) = k(dbReindexAll())
            def reindexOne(code, k) = k(dbReindexOne(code))
        }

    def rowToAdminRole(r: Row): AdminRole \ DbError = {
        id          = Row.requireInt64("id", r),
        code        = Row.requireString("code", r),
        name        = Row.requireString("name", r),
        permissions = Row.requireString("permissions", r)
    }

    def rowToTwoFactor(r: Row): AdminTwoFactor \ DbError = {
        userId        = Row.requireInt64("user_id", r),
        secretBase32  = Row.requireString("secret_base32", r),
        enabled       = Row.requireInt("enabled", r) != 0,
        recoveryCodes = Row.requireString("recovery_codes", r),
        updatedAt     = Row.requireString("updated_at", r)
    }

    def rowToIndexer(r: Row): SystemIndexer \ DbError = {
        code        = Row.requireString("code", r),
        title       = Row.requireString("title", r),
        status      = Row.requireString("status", r),
        lastRunAt   = Row.requireString("last_run_at", r),
        recordCount = Row.requireInt64("record_count", r)
    }

    def dbListAdminRoles(): List[AdminRole] \ {Db, DbError} =
        Query.table("admin_roles")
            |> Query.orderByAsc("id")
            |> Query.fetchAllWith(rowToAdminRole)

    def dbFindAdminRole(code: String): Option[AdminRole] \ {Db, DbError} =
        Query.table("admin_roles")
            |> Query.whereEq("code", String.toLowerCase(String.trim(code)))
            |> Query.fetchOneWith(rowToAdminRole)

    def dbSaveAdminRole(code: String, name: String, perms: String): Int64 \ {Db, DbError} = {
        let norm = String.replace({src = "-"}, {dst = "_"}, Money.slugify(code));
        match dbFindAdminRole(norm) {
            case Some(old) =>
                let _ = Update.table("admin_roles")
                    |> Update.set("name", name)
                    |> Update.set("permissions", perms)
                    |> Update.whereEq("id", old#id)
                    |> Update.execute;
                old#id
            case None =>
                Insert.table("admin_roles")
                    |> Insert.set("code", norm)
                    |> Insert.set("name", name)
                    |> Insert.set("permissions", perms)
                    |> Insert.insertAndGetId
        }
    }

    def dbGetUserAdminRole(uid: Int64): String \ {Db, DbError} =
        Query.table("users")
            |> Query.columns("admin_role_code" :: Nil)
            |> Query.whereEq("id", uid)
            |> Query.fetchOneWith(Row.requireString("admin_role_code"))
            |> Option.getWithDefault("super_admin")

    def dbSetUserAdminRole(uid: Int64, roleCode: String): Bool \ {Db, DbError} = {
        let n = Update.table("users")
            |> Update.set("admin_role_code", String.toLowerCase(String.trim(roleCode)))
            |> Update.whereEq("id", uid)
            |> Update.execute;
        n > 0
    }

    def dbGetTwoFactor(uid: Int64): Option[AdminTwoFactor] \ {Db, DbError} =
        Query.table("admin_two_factor")
            |> Query.whereEq("user_id", uid)
            |> Query.fetchOneWith(rowToTwoFactor)

    def dbSetupTwoFactor(uid: Int64, secret: String, rec: String): AdminTwoFactor \ {Db, DbError} = {
        match dbGetTwoFactor(uid) {
            case Some(_) =>
                let _ = Update.table("admin_two_factor")
                    |> Update.set("secret_base32", secret)
                    |> Update.set("enabled", 0)
                    |> Update.set("recovery_codes", rec)
                    |> Update.whereEq("user_id", uid)
                    |> Update.execute;
                ()
            case None =>
                let _ = Insert.table("admin_two_factor")
                    |> Insert.set("user_id", uid)
                    |> Insert.set("secret_base32", secret)
                    |> Insert.set("enabled", 0)
                    |> Insert.set("recovery_codes", rec)
                    |> Insert.execute;
                ()
        };
        dbGetTwoFactor(uid) |> Option.getWithDefault({
            userId = uid, secretBase32 = secret, enabled = false, recoveryCodes = rec, updatedAt = ""
        })
    }

    def dbEnableTwoFactor(uid: Int64): Bool \ {Db, DbError} = {
        let n = Update.table("admin_two_factor")
            |> Update.set("enabled", 1)
            |> Update.whereEq("user_id", uid)
            |> Update.execute;
        n > 0
    }

    def dbDisableTwoFactor(uid: Int64): Bool \ {Db, DbError} = {
        let n = Update.table("admin_two_factor")
            |> Update.set("enabled", 0)
            |> Update.whereEq("user_id", uid)
            |> Update.execute;
        n > 0
    }

    def dbListIndexers(): List[SystemIndexer] \ {Db, DbError} =
        Query.table("system_indexers")
            |> Query.orderByAsc("code")
            |> Query.fetchAllWith(rowToIndexer)

    def countForIndexer(code: String): Int64 \ {Db, DbError} =
        match code {
            case "catalog_product_price"   => Query.table("products") |> Query.count
            case "catalog_category_tree"   => Query.table("categories") |> Query.count
            case "catalog_search_fulltext" => (Query.table("products") |> Query.count) + (Query.table("search_terms") |> Query.count)
            case "inventory_stock_ledger"  => Query.table("product_variants") |> Query.count
            case _                         => Query.table("products") |> Query.count
        }

    def dbReindexOne(code: String): Option[SystemIndexer] \ {Db, DbError} = {
        let cnt = countForIndexer(code);
        let _ = Db.execute(
            "UPDATE system_indexers SET status = 'ready', record_count = ?, last_run_at = CURRENT_TIMESTAMP WHERE code = ?",
            ToSql.toSql(cnt) :: ToSql.toSql(code) :: Nil
        );
        Query.table("system_indexers")
            |> Query.whereEq("code", code)
            |> Query.fetchOneWith(rowToIndexer)
    }

    def dbReindexAll(): List[SystemIndexer] \ {Db, DbError} = {
        let current = dbListIndexers();
        List.forEach(ix -> {
            let _ = dbReindexOne(ix#code);
            ()
        }, current);
        dbListIndexers()
    }
}
