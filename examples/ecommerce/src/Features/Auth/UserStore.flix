pub mod Features.Auth.UserStore {
    use Features.Auth.UserStore
    use Shared.Domain.User
    use weft::Weft.Db
    use weft::Weft.DbError
    use weft::Weft.Row
    use weft::Weft.Sql.Col
    use weft::Weft.Sql.Insert
    use weft::Weft.Sql.Query
    use weft::Weft.Sql.Table
    use weft::Weft.ToSql

    ///
    /// High-level persistence store for customer and admin accounts.
    ///
    pub eff UserStore {
        def findByEmail(email: String): Option[User]
        def findById(uid: Int64): Option[User]
        def createUser(email: String, name: String, passwordHash: String): Int64
    }

    ///
    /// SQLite/SQL implementation of `UserStore` backed by Weft's `Db` effect.
    ///
    pub def runWithDb(f: Unit -> a \ ef): a \ (ef - UserStore) + {Db, DbError} =
        run {
            f()
        } with handler UserStore {
            def findByEmail(email, k)       = k(dbFindByEmail(email))
            def findById(uid, k)            = k(dbFindById(uid))
            def createUser(e, n, hash, k)   = k(dbCreateUser(e, n, hash))
        }

    // --- SQLite Repository Queries (Private to UserStore) ---

    def colId(): Col[Int64]            = Col.int64("id")
    def colEmail(): Col[String]        = Col.text("email")
    def colName(): Col[String]         = Col.text("name")
    def colPasswordHash(): Col[String] = Col.text("password_hash")
    def colRole(): Col[String]         = Col.text("role")

    def usersTable(): Table[User] =
        Table.make("users", "id" :: "email" :: "name" :: "password_hash" :: "role" :: Nil, decodeUser)

    def decodeUser(r: Row): User \ DbError = {
        id           = Col.read(colId(), r),
        email        = Col.read(colEmail(), r),
        name         = Col.read(colName(), r),
        passwordHash = Col.read(colPasswordHash(), r),
        role         = Col.read(colRole(), r)
    }

    def dbFindByEmail(email: String): Option[User] \ {Db, DbError} =
        Table.read(usersTable())
            |> Query.whereRaw("LOWER(email) = LOWER(?)", ToSql.toSql(String.trim(email)) :: Nil)
            |> Table.fetchOne(usersTable())

    def dbFindById(uid: Int64): Option[User] \ {Db, DbError} =
        Table.findBy(usersTable(), colId(), uid)

    def dbCreateUser(email: String, name: String, passwordHash: String): Int64 \ {Db, DbError} =
        Table.insert(usersTable())
            |> Col.setInsert(colEmail(), String.toLowerCase(String.trim(email)))
            |> Col.setInsert(colName(), String.trim(name))
            |> Col.setInsert(colPasswordHash(), passwordHash)
            |> Col.setInsert(colRole(), "customer")
            |> Insert.insertAndGetId

}
