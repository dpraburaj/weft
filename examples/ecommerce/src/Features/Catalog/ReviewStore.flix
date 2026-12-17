pub mod Features.Catalog.ReviewStore {
    use Features.Catalog.ReviewStore
    use Shared.Domain.ProductReview
    use weft::Weft.Db
    use weft::Weft.DbError
    use weft::Weft.Row
    use weft::Weft.Sql.Delete
    use weft::Weft.Sql.Insert
    use weft::Weft.Sql.Query
    use weft::Weft.Sql.Update
    use weft::Weft.SqlValue

    ///
    /// Focused domain effect for verified-buyer product reviews and merchant moderation.
    ///
    pub eff ReviewStore {
        def listReviews(pid: Int64): List[ProductReview]
        def listAllReviews(): List[ProductReview]
        def addReview(pid: Int64, userIdOpt: Option[Int64], authorName: String, rating: Int32, title: String, body: String, verifiedBuyer: Bool): Int64
        def setReviewStatus(reviewId: Int64, status: String): Bool
        def deleteReview(reviewId: Int64): Bool
    }

    pub def runPure(f: Unit -> a \ ef): a \ (ef - ReviewStore) =
        region rc {
            let reviewsRef = Ref.fresh(rc, Nil);
            let nextRevId = Ref.fresh(rc, 1i64);
            run {
                f()
            } with handler ReviewStore {
                def listReviews(pid, k) =
                    k(List.filter(r -> r#productId == pid and r#status == "published", Ref.get(reviewsRef)))
                def listAllReviews(k) = k(Ref.get(reviewsRef))
                def addReview(pid, uidOpt, author, rating, title, body, verified, k) = {
                    let id = Ref.get(nextRevId);
                    Ref.put(id + 1i64, nextRevId);
                    let r: ProductReview = {
                        id = id, productId = pid, productName = "Product #${pid}", userId = uidOpt,
                        authorName = author, rating = Int32.min(5, Int32.max(1, rating)),
                        title = title, body = body, verifiedBuyer = verified,
                        status = "published", createdAt = "2026-01-01"
                    };
                    Ref.transform(xs -> r :: xs, reviewsRef);
                    k(id)
                }
                def setReviewStatus(rid, st, k) = {
                    let exists = List.exists(r -> r#id == rid, Ref.get(reviewsRef));
                    Ref.transform(xs -> List.map(r -> if (r#id == rid) { status = st | r } else r, xs), reviewsRef);
                    k(exists)
                }
                def deleteReview(rid, k) = {
                    let before = List.length(Ref.get(reviewsRef));
                    Ref.transform(xs -> List.filter(r -> r#id != rid, xs), reviewsRef);
                    k(List.length(Ref.get(reviewsRef)) < before)
                }
            }
        }

    pub def runWithDb(f: Unit -> a \ ef): a \ (ef - ReviewStore) + {Db, DbError} =
        run {
            f()
        } with handler ReviewStore {
            def listReviews(pid, k) = k(dbListReviews(pid))
            def listAllReviews(k)   = k(dbListAllReviews())
            def addReview(pid, uid, auth, rat, title, body, ver, k) =
                k(dbAddReview(pid, uid, auth, rat, title, body, ver))
            def setReviewStatus(rid, st, k) = k(dbSetReviewStatus(rid, st))
            def deleteReview(rid, k)        = k(dbDeleteReview(rid))
        }

    def decodeReview(r: Row): ProductReview \ DbError = {
        id            = Row.requireInt64("id", r),
        productId     = Row.requireInt64("product_id", r),
        productName   = Row.requireString("product_name", r),
        userId        = Row.optionalInt64("user_id", r),
        authorName    = Row.requireString("author_name", r),
        rating        = Row.requireInt("rating", r),
        title         = Row.requireString("title", r),
        body          = Row.requireString("body", r),
        verifiedBuyer = Row.requireInt("verified_buyer", r) != 0,
        status        = Row.requireString("status", r),
        createdAt     = Row.requireString("created_at", r)
    }

    def dbListReviews(pid: Int64): List[ProductReview] \ {Db, DbError} =
        Query.tableAs("product_reviews", "r")
            |> Query.columns("r.id" :: "r.product_id" :: "p.name AS product_name" :: "r.user_id" :: "r.author_name" :: "r.rating" :: "r.title" :: "r.body" :: "r.verified_buyer" :: "r.status" :: "r.created_at" :: Nil)
            |> Query.innerJoin("products p", "p.id = r.product_id")
            |> Query.whereEq("r.product_id", pid)
            |> Query.whereEq("r.status", "published")
            |> Query.orderByDesc("r.id")
            |> Query.fetchAllWith(decodeReview)

    def dbListAllReviews(): List[ProductReview] \ {Db, DbError} =
        Query.tableAs("product_reviews", "r")
            |> Query.columns("r.id" :: "r.product_id" :: "p.name AS product_name" :: "r.user_id" :: "r.author_name" :: "r.rating" :: "r.title" :: "r.body" :: "r.verified_buyer" :: "r.status" :: "r.created_at" :: Nil)
            |> Query.innerJoin("products p", "p.id = r.product_id")
            |> Query.orderByDesc("r.id")
            |> Query.fetchAllWith(decodeReview)

    def dbAddReview(pid: Int64, userIdOpt: Option[Int64], authorName: String, rating: Int32, title: String, body: String, verifiedBuyer: Bool): Int64 \ {Db, DbError} = {
        let uidVal = match userIdOpt {
            case Some(uid) => SqlValue.int64(uid)
            case None      => SqlValue.nullVal()
        };
        Insert.table("product_reviews")
            |> Insert.set("product_id", pid)
            |> Insert.set("user_id", uidVal)
            |> Insert.set("author_name", authorName)
            |> Insert.set("rating", Int32.min(5, Int32.max(1, rating)))
            |> Insert.set("title", title)
            |> Insert.set("body", body)
            |> Insert.set("verified_buyer", if (verifiedBuyer) 1 else 0)
            |> Insert.set("status", "published")
            |> Insert.insertAndGetId
    }

    def dbSetReviewStatus(rid: Int64, status: String): Bool \ {Db, DbError} =
        Update.table("product_reviews") |> Update.set("status", status) |> Update.whereEq("id", rid) |> Update.execute > 0

    def dbDeleteReview(rid: Int64): Bool \ {Db, DbError} =
        Delete.table("product_reviews") |> Delete.whereEq("id", rid) |> Delete.execute > 0

}
