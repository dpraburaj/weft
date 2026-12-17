pub mod Features.Checkout.AnalyticsStore {
    use Features.Checkout.AnalyticsStore
    use Features.Checkout.OrderStore
    use Shared.Domain.StoreAnalytics
    use weft::Weft.Db
    use weft::Weft.DbError
    use weft::Weft.Row
    use weft::Weft.Sql.Cte
    use weft::Weft.Sql.Expr
    use weft::Weft.Sql.Func
    use weft::Weft.Sql.Query
    use weft::Weft.Sql.Window

    ///
    /// Focused domain effect for store revenue, AOV, category breakdown, and CTE + Window product rankings.
    ///
    pub eff AnalyticsStore {
        def computeStoreAnalytics(): StoreAnalytics
    }

    pub def runPure(f: Unit -> a \ ef): a \ (ef - AnalyticsStore) + OrderStore =
        run {
            f()
        } with handler AnalyticsStore {
            def computeStoreAnalytics(k) = {
                let os = OrderStore.listAllOrders();
                let gross = List.foldLeft((a, o) -> a + o#subtotalCents, 0i64, os);
                let disc = List.foldLeft((a, o) -> a + o#discountCents, 0i64, os);
                let refs = List.foldLeft((a, o) -> a + o#refundedCents, 0i64, os);
                let tax = List.foldLeft((a, o) -> a + o#taxCents, 0i64, os);
                let net = Int64.max(0i64, List.foldLeft((a, o) -> a + o#totalCents, 0i64, os) - refs);
                let cnt = Int32.toInt64(List.length(os));
                let aov = if (cnt == 0i64) 0i64 else net / cnt;
                let activeOrders = List.filter(o -> o#financialStatus != "voided", os);
                let allItems = List.flatMap(o -> OrderStore.listOrderItems(o#id), activeOrders);
                let grouped = List.foldLeft((acc, it) ->
                    match Map.get(it#productId, acc) {
                        case Some((nm, u, rev)) => Map.insert(it#productId, (nm, u + Int32.toInt64(it#quantity), rev + it#lineTotalCents), acc)
                        case None              => Map.insert(it#productId, (it#productName, Int32.toInt64(it#quantity), it#lineTotalCents), acc)
                    }
                , Map.empty(), allItems);
                let sortedProds = Map.toList(grouped)
                    |> List.sortWith((a, b) -> {
                        let (_, (_, _, revA)) = a;
                        let (_, (_, _, revB)) = b;
                        revB <=> revA
                    })
                    |> List.take(8);
                let (topProductsRev, _, _) = List.foldLeft((st, entry) -> {
                    let (acc, rank, runTot) = st;
                    let (pid, (nm, units, rev)) = entry;
                    let nextRun = runTot + rev;
                    let rec = {
                        rank = rank, productId = pid, productName = nm, category = "",
                        unitsSold = units, revenueCents = rev, runningTotal = nextRun
                    };
                    (rec :: acc, rank + 1i64, nextRun)
                }, (Nil, 1i64, 0i64), sortedProds);
                k({
                    grossSalesCents = gross, discountsCents = disc, refundsCents = refs,
                    netSalesCents = net, taxCollectedCents = tax, orderCount = cnt,
                    aovCents = aov, customerCount = 1i64, returningCustomers = 0i64,
                    topProducts = List.reverse(topProductsRev), byCategory = Nil
                })
            }
        }

    pub def runWithDb(f: Unit -> a \ ef): a \ (ef - AnalyticsStore) + {Db, DbError} =
        run {
            f()
        } with handler AnalyticsStore {
            def computeStoreAnalytics(k) = k(dbComputeStoreAnalytics())
        }

    def dbComputeStoreAnalytics(): StoreAnalytics \ {Db, DbError} = {
        let totalsOpt = Query.table("orders")
            |> Query.columns(
                "COALESCE(SUM(subtotal_cents), 0) AS gross_sales" ::
                "COALESCE(SUM(discount_cents), 0) AS discounts" ::
                "COALESCE(SUM(refunded_cents), 0) AS refunds" ::
                "COALESCE(SUM(tax_cents), 0) AS tax_total" ::
                "COALESCE(SUM(CASE WHEN financial_status != 'voided' THEN total_cents - refunded_cents ELSE 0 END), 0) AS net_sales" ::
                "COUNT(*) AS order_cnt" ::
                Nil
            )
            |> Query.fetchOneWith(r -> (
                Row.requireInt64("gross_sales", r), Row.requireInt64("discounts", r),
                Row.requireInt64("refunds", r), Row.requireInt64("tax_total", r),
                Row.requireInt64("net_sales", r), Row.requireInt64("order_cnt", r)
            ));
        let (gross, disc, refunds, taxTot, netSales, ordCnt) =
            Option.getWithDefault((0i64, 0i64, 0i64, 0i64, 0i64, 0i64), totalsOpt);
        let aov = if (ordCnt == 0i64) 0i64 else netSales / ordCnt;

        let custCount = Query.table("users") |> Query.whereEq("role", "customer") |> Query.count;
        let returningCusts = Query.table("orders")
            |> Query.columns("customer_email" :: Nil)
            |> Query.groupBy("customer_email" :: Nil)
            |> Query.having(Expr.raw("COUNT(*) >= 2", Nil))
            |> Query.fetchAllWith(Row.requireString("customer_email"))
            |> List.length |> Int32.toInt64;

        let prodSalesCteQuery = Query.tableAs("order_items", "oi")
            |> Query.columns("oi.product_id" :: "p.name AS product_name" :: "p.category" :: "SUM(oi.quantity) AS units_sold" :: "SUM(oi.line_total_cents) AS revenue_cents" :: Nil)
            |> Query.innerJoin("products p", "p.id = oi.product_id")
            |> Query.innerJoin("orders o", "o.id = oi.order_id")
            |> Query.whereRaw("o.financial_status != 'voided'", Nil)
            |> Query.groupBy("oi.product_id" :: "p.name" :: "p.category" :: Nil);

        let prodSalesCte = Cte.make("product_sales", prodSalesCteQuery);
        let rankWindow = Window.spec() |> Window.orderByDesc("revenue_cents") |> Window.orderByAsc("product_id");
        let rankExpr = Window.over(rankWindow, Window.rank());
        let runningRevExpr = Window.over(rankWindow, Func.sum(Expr.col("revenue_cents")));

        let topProducts = Query.table("product_sales")
            |> Query.withCteDef(prodSalesCte)
            |> Query.selectCols(
                Expr.label("rev_rank", rankExpr) :: Expr.col("product_id") :: Expr.col("product_name") ::
                Expr.col("category") :: Expr.col("units_sold") :: Expr.col("revenue_cents") ::
                Expr.label("running_total", runningRevExpr) :: Nil
            )
            |> Query.orderByDesc("revenue_cents")
            |> Query.limit(8)
            |> Query.fetchAllWith(r -> {
                rank = Row.requireInt64("rev_rank", r), productId = Row.requireInt64("product_id", r),
                productName = Row.requireString("product_name", r), category = Row.requireString("category", r),
                unitsSold = Row.requireInt64("units_sold", r), revenueCents = Row.requireInt64("revenue_cents", r),
                runningTotal = Row.requireInt64("running_total", r)
            });

        let byCategory = Query.tableAs("order_items", "oi")
            |> Query.columns("p.category" :: "COUNT(DISTINCT oi.order_id) AS order_cnt" :: "SUM(oi.quantity) AS units_sold" :: "SUM(oi.line_total_cents) AS revenue_cents" :: Nil)
            |> Query.innerJoin("products p", "p.id = oi.product_id")
            |> Query.innerJoin("orders o", "o.id = oi.order_id")
            |> Query.whereRaw("o.financial_status != 'voided'", Nil)
            |> Query.groupBy("p.category" :: Nil)
            |> Query.orderByDesc("revenue_cents")
            |> Query.fetchAllWith(r -> {
                category = Row.requireString("category", r), orderCount = Row.requireInt64("order_cnt", r),
                unitsSold = Row.requireInt64("units_sold", r), revenueCents = Row.requireInt64("revenue_cents", r)
            });

        {
            grossSalesCents = gross, discountsCents = disc, refundsCents = refunds,
            netSalesCents = netSales, taxCollectedCents = taxTot, orderCount = ordCnt,
            aovCents = aov, customerCount = custCount, returningCustomers = returningCusts,
            topProducts = topProducts, byCategory = byCategory
        }
    }

}
