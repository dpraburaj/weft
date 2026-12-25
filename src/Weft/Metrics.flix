pub mod Weft.Metrics {
    use Time.Clock
    use Weft.App
    use Weft.Db.ConnectionPool
    use Weft.Db.ConnectionPool.PoolStats
    use Weft.Metrics
    use Weft.Metrics.HistEntry
    use Weft.Metrics.Memory
    use Weft.Request
    use Weft.Response
    use Weft.Router
    use Weft.Status

    import java.util.Objects
    import java.lang.{Double => JDouble}
    import java.lang.{Object => JObject}
    import java.lang.Throwable
    import java.util.concurrent.ConcurrentHashMap
    import java.util.concurrent.atomic.AtomicInteger
    import java.util.concurrent.atomic.AtomicLong
    import java.util.concurrent.atomic.DoubleAdder
    import java.util.concurrent.atomic.LongAdder

    ///
    /// Algebraic effect for Prometheus / OpenMetrics telemetry (counters, gauges, histograms).
    ///
    /// Handlers:
    /// - `Metrics.runPure` (100% pure region-scoped registry for zero-IO deterministic tests)
    /// - `Metrics.runInMemory` (lock-free concurrent JDK registry for virtual-thread servers)
    /// - `Metrics.runNoop` (zero-overhead no-op handler)
    ///
    pub eff Metrics {
        def incCounter(name: String, labels: List[(String, String)], delta: Float64): Unit
        def setGauge(name: String, labels: List[(String, String)], value: Float64): Unit
        def addGauge(name: String, labels: List[(String, String)], delta: Float64): Unit
        def observeHistogram(name: String, labels: List[(String, String)], value: Float64, buckets: List[Float64]): Unit
        def renderPrometheus(): String
    }

    ///
    /// Lock-free histogram bucket state (`boundaries`, per-bucket `LongAdder`s, `sum`, `count`).
    ///
    pub enum HistEntry {
        case HistEntry(List[Float64], Array[LongAdder, Global], DoubleAdder, LongAdder)
    }

    ///
    /// Thread-safe, lock-free concurrent metrics registry for virtual-thread production servers.
    /// Backed by JDK `ConcurrentHashMap`, `DoubleAdder`, `LongAdder`, and `AtomicLong` CAS updates,
    /// with a bounded series cardinality limit (`maxSeries`) to protect against label-explosion OOMs.
    ///
    pub enum Memory {
        case Memory(
            Int32,
            AtomicInteger,
            ConcurrentHashMap[String, ConcurrentHashMap[String, DoubleAdder]],
            ConcurrentHashMap[String, ConcurrentHashMap[String, AtomicLong]],
            ConcurrentHashMap[String, ConcurrentHashMap[String, HistEntry]]
        )
    }

    // --- Ergonomic Helpers ---

    ///
    /// Default Prometheus HTTP request duration histogram buckets (in seconds).
    ///
    pub def defaultLatencyBuckets(): List[Float64] =
        0.005 :: 0.01 :: 0.025 :: 0.05 :: 0.1 :: 0.25 :: 0.5 :: 1.0 :: 2.5 :: 5.0 :: 10.0 :: Nil

    ///
    /// Increments counter `name` with `labels` by `1.0`.
    ///
    pub def inc(name: String, labels: List[(String, String)]): Unit \ Metrics =
        Metrics.incCounter(name, labels, 1.0)

    ///
    /// Increments counter `name` with `labels` by `delta` (ignores negative deltas per Prometheus spec).
    ///
    pub def incBy(name: String, labels: List[(String, String)], delta: Float64): Unit \ Metrics =
        if (delta >= 0.0) Metrics.incCounter(name, labels, delta) else ()

    ///
    /// Sets gauge `name` with `labels` to `value`.
    ///
    pub def set(name: String, labels: List[(String, String)], value: Float64): Unit \ Metrics =
        Metrics.setGauge(name, labels, value)

    ///
    /// Increments gauge `name` with `labels` by `1.0`.
    ///
    pub def incGauge(name: String, labels: List[(String, String)]): Unit \ Metrics =
        Metrics.addGauge(name, labels, 1.0)

    ///
    /// Decrements gauge `name` with `labels` by `1.0`.
    ///
    pub def decGauge(name: String, labels: List[(String, String)]): Unit \ Metrics =
        Metrics.addGauge(name, labels, -1.0)

    ///
    /// Observes `value` on histogram `name` using `defaultLatencyBuckets()`.
    ///
    pub def observe(name: String, labels: List[(String, String)], value: Float64): Unit \ Metrics =
        Metrics.observeHistogram(name, labels, value, defaultLatencyBuckets())

    ///
    /// Observes `value` on histogram `name` using explicit upper-bound `buckets`.
    ///
    pub def observeWithBuckets(
        name: String,
        labels: List[(String, String)],
        value: Float64,
        buckets: List[Float64]
    ): Unit \ Metrics =
        Metrics.observeHistogram(name, labels, value, buckets)

    ///
    /// Publishes live `PoolStats` gauges (`weft_db_pool_active`, `weft_db_pool_idle`,
    /// `weft_db_pool_max`, `weft_db_pool_created_total`) tagged with `pool = poolName`.
    ///
    pub def recordPoolStats(poolName: String, stats: PoolStats): Unit \ Metrics = {
        let lbls = ("pool", poolName) :: Nil;
        Metrics.setGauge("weft_db_pool_active", lbls, Int32.toFloat64(ConnectionPool.activeConnections(stats)));
        Metrics.setGauge("weft_db_pool_idle", lbls, Int32.toFloat64(ConnectionPool.idleConnections(stats)));
        Metrics.setGauge("weft_db_pool_max", lbls, Int32.toFloat64(ConnectionPool.statsMaxConnections(stats)));
        Metrics.setGauge("weft_db_pool_created_total", lbls, Int64.toFloat64(ConnectionPool.totalCreated(stats)))
    }

    ///
    /// Renders all recorded metrics as an HTTP `200 OK` Prometheus text exposition response
    /// (`text/plain; version=0.0.4; charset=utf-8`).
    ///
    pub def prometheusResponse(): Response \ Metrics =
        Response.text(Metrics.renderPrometheus())
            |> Response.withHeader("Content-Type", "text/plain; version=0.0.4; charset=utf-8")
            |> Response.withHeader("Cache-Control", "no-store")

    ///
    /// Mounts a Prometheus scrape endpoint at `path` (e.g. `Metrics.routes("/metrics")`).
    ///
    pub def routes(path: String): Router[Metrics] =
        Router.empty()
            |> Router.get(path, () -> prometheusResponse())

    // --- 1. No-op Handler ---

    pub def runNoop(f: Unit -> a \ ef): a \ (ef - Metrics) =
        run {
            f()
        } with handler Metrics {
            def incCounter(_n, _l, _d, k)       = k()
            def setGauge(_n, _l, _v, k)         = k()
            def addGauge(_n, _l, _d, k)         = k()
            def observeHistogram(_n, _l, _v, _b, k) = k()
            def renderPrometheus(k)             = k("")
        }

    // --- 2. Pure Region-Scoped Handler (Zero IO!) ---

    def updateNestedMapWithKey(
        name: String,
        lKey: String,
        f: Option[v] -> v,
        refMap: Ref[Map[String, Map[String, v]], rc]
    ): Unit \ {Read[rc], Write[rc]} = {
        let mName = sanitizeMetricName(name);
        Ref.transform(outer -> {
            let inner = Map.getWithDefault(mName, Map.empty(), outer);
            Map.insert(mName, Map.insert(lKey, f(Map.get(lKey, inner)), inner), outer)
        }, refMap)
    }

    ///
    /// 100% pure region-scoped `Metrics` registry for deterministic zero-IO tests.
    ///
    pub def runPure(f: Unit -> a \ ef): a \ (ef - Metrics) =
        region rc {
            let counters = Ref.fresh(rc, Map.empty());
            let gauges = Ref.fresh(rc, Map.empty());
            let hists = Ref.fresh(rc, Map.empty());
            run {
                f()
            } with handler Metrics {
                def incCounter(name, labels, delta, k) = {
                    if (not Float64.isNan(delta) and delta >= 0.0)
                        updateNestedMapWithKey(name, formatLabelSet(labels), v -> Option.getWithDefault(0.0, v) + delta, counters)
                    else ();
                    k()
                }
                def setGauge(name, labels, value, k) = {
                    if (not Float64.isNan(value))
                        updateNestedMapWithKey(name, formatLabelSet(labels), _ -> value, gauges)
                    else ();
                    k()
                }
                def addGauge(name, labels, delta, k) = {
                    if (not Float64.isNan(delta))
                        updateNestedMapWithKey(name, formatLabelSet(labels), v -> Option.getWithDefault(0.0, v) + delta, gauges)
                    else ();
                    k()
                }
                def observeHistogram(name, labels, value, buckets, k) = {
                    if (not Float64.isNan(value)) {
                        let sortedBuckets = List.sort(buckets);
                        updateNestedMapWithKey(name, formatHistogramLabelSet(labels), existingOpt -> {
                            let (bCounts, sum, cnt) = match existingOpt {
                                case Some(existing) => existing
                                case None           => (List.map(b -> (b, 0i64), sortedBuckets), 0.0, 0i64)
                            };
                            let updatedBuckets = List.map(match (bound, c) ->
                                if (value <= bound) (bound, c + 1i64) else (bound, c)
                            , bCounts);
                            (updatedBuckets, sum + value, cnt + 1i64)
                        }, hists)
                    } else ();
                    k()
                }
                def renderPrometheus(k) = {
                    let out = renderSnapshot(Ref.get(counters), Ref.get(gauges), Ref.get(hists));
                    k(out)
                }
            }
        }

    // --- 3. Lock-Free Concurrent In-Memory Registry (Production) ---

    ///
    /// Creates a thread-safe, lock-free `Metrics.Memory` registry (default cardinality cap: 10,000 series).
    ///
    pub def makeInMemory(): Memory \ IO =
        makeInMemoryWithCapacity(10000)

    ///
    /// Creates a thread-safe, lock-free `Metrics.Memory` registry bounded to at most `maxSeries`
    /// distinct `(metric, labelSet)` time series (existing series always continue updating).
    ///
    pub def makeInMemoryWithCapacity(maxSeries: Int32): Memory \ IO =
        Memory.Memory(
            Int32.max(1, maxSeries),
            new AtomicInteger(0),
            new ConcurrentHashMap(),
            new ConcurrentHashMap(),
            new ConcurrentHashMap()
        )

    ///
    /// Handles `Metrics` against a shared lock-free `Metrics.Memory` registry.
    ///
    pub def runInMemory(store: Memory, f: Unit -> a \ ef): a \ (ef - Metrics) + IO = {
        let Memory.Memory(maxSeries, seriesCount, countersMap, gaugesMap, histsMap) = store;
        run {
            f()
        } with handler Metrics {
            def incCounter(name, labels, delta, k) = {
                if (not Float64.isNan(delta) and delta >= 0.0) {
                    let mName = sanitizeMetricName(name);
                    if (countersMap.containsKey(mName) or seriesCount.get() < maxSeries) {
                        let inner = getOrCreate(countersMap, mName, () -> new ConcurrentHashMap());
                        match getOrCreateBounded(maxSeries, seriesCount, inner, formatLabelSet(labels), () -> new DoubleAdder()) {
                            case Some(adder) => adder.add(delta)
                            case None        => ()
                        }
                    } else ()
                } else ();
                k()
            }
            def setGauge(name, labels, value, k) = {
                if (not Float64.isNan(value)) {
                    let mName = sanitizeMetricName(name);
                    if (gaugesMap.containsKey(mName) or seriesCount.get() < maxSeries) {
                        let inner = getOrCreate(gaugesMap, mName, () -> new ConcurrentHashMap());
                        match getOrCreateBounded(maxSeries, seriesCount, inner, formatLabelSet(labels), () -> new AtomicLong(JDouble.doubleToRawLongBits(0.0))) {
                            case Some(atom) => atom.set(JDouble.doubleToRawLongBits(value))
                            case None       => ()
                        }
                    } else ()
                } else ();
                k()
            }
            def addGauge(name, labels, delta, k) = {
                if (not Float64.isNan(delta)) {
                    let mName = sanitizeMetricName(name);
                    if (gaugesMap.containsKey(mName) or seriesCount.get() < maxSeries) {
                        let inner = getOrCreate(gaugesMap, mName, () -> new ConcurrentHashMap());
                        match getOrCreateBounded(maxSeries, seriesCount, inner, formatLabelSet(labels), () -> new AtomicLong(JDouble.doubleToRawLongBits(0.0))) {
                            case Some(atom) => casAddFloat64(atom, delta)
                            case None       => ()
                        }
                    } else ()
                } else ();
                k()
            }
            def observeHistogram(name, labels, value, buckets, k) = {
                if (not Float64.isNan(value)) {
                    let mName = sanitizeMetricName(name);
                    if (histsMap.containsKey(mName) or seriesCount.get() < maxSeries) {
                        let inner = getOrCreate(histsMap, mName, () -> new ConcurrentHashMap());
                        match getOrCreateBounded(maxSeries, seriesCount, inner, formatHistogramLabelSet(labels), () -> makeHistEntry(List.sort(buckets))) {
                            case None => ()
                            case Some(entry) =>
                                let HistEntry.HistEntry(bounds, bAdders, sumAdder, countAdder) = entry;
                                def incBuckets(idx: Int32, bs: List[Float64]): Unit \ IO = match bs {
                                    case Nil => ()
                                    case bound :: rest =>
                                        if (value <= bound) {
                                            let adder = unsafe Read[Global] as IO { Array.get(idx, bAdders) };
                                            adder.increment()
                                        } else ();
                                        incBuckets(idx + 1, rest)
                                };
                                incBuckets(0, bounds);
                                sumAdder.add(value);
                                countAdder.increment()
                        }
                    } else ()
                } else ();
                k()
            }
            def renderPrometheus(k) = {
                let cSnap = snapshotNested(countersMap, adder -> adder.sum());
                let gSnap = snapshotNested(gaugesMap, atom -> JDouble.longBitsToDouble(atom.get()));
                let hSnap = snapshotNested(histsMap, readHistEntry);
                k(renderSnapshot(cSnap, gSnap, hSnap))
            }
        }
    }

    // --- Concurrent Registry Helpers ---

    def getOrCreateBounded(
        maxSeries: Int32,
        seriesCount: AtomicInteger,
        m: ConcurrentHashMap[String, v],
        key: String,
        mk: Unit -> v \ IO
    ): Option[v] \ IO = {
        let rawMap: ConcurrentHashMap[String, JObject] = unchecked_cast(m as ConcurrentHashMap[String, JObject]);
        let existing = rawMap.get(key);
        if (not Objects.isNull(existing))
            Some(unchecked_cast(existing as v))
        else {
            def tryReserve(): Bool \ IO = {
                let cur = seriesCount.get();
                if (cur >= maxSeries) false
                else if (seriesCount.compareAndSet(cur, cur + 1)) true
                else tryReserve()
            };
            if (not tryReserve())
                None
            else {
                let fresh = mk();
                let prev = rawMap.putIfAbsent(key, unchecked_cast(fresh as JObject));
                if (Objects.isNull(prev)) {
                    Some(fresh)
                } else {
                    let _ = seriesCount.decrementAndGet();
                    Some(unchecked_cast(prev as v))
                }
            }
        }
    }

    def getOrCreate(
        m: ConcurrentHashMap[String, v],
        key: String,
        mk: Unit -> v \ IO
    ): v \ IO = {
        let rawMap: ConcurrentHashMap[String, JObject] = unchecked_cast(m as ConcurrentHashMap[String, JObject]);
        let existing = rawMap.get(key);
        if (not Objects.isNull(existing))
            unchecked_cast(existing as v)
        else {
            let fresh = mk();
            let prev = rawMap.putIfAbsent(key, unchecked_cast(fresh as JObject));
            if (Objects.isNull(prev)) fresh else unchecked_cast(prev as v)
        }
    }

    def casAddFloat64(atom: AtomicLong, delta: Float64): Unit \ IO = {
        def loop(): Unit \ IO = {
            let prevBits = atom.get();
            let prevVal = JDouble.longBitsToDouble(prevBits);
            let nextBits = JDouble.doubleToRawLongBits(prevVal + delta);
            if (atom.compareAndSet(prevBits, nextBits)) () else loop()
        };
        loop()
    }

    def makeHistEntry(sortedBuckets: List[Float64]): HistEntry \ IO = {
        let addersList = List.map(_ -> new LongAdder(), sortedBuckets);
        let addersArr = unsafe Write[Global] as IO { List.toArray(Global, addersList) };
        HistEntry.HistEntry(sortedBuckets, addersArr, new DoubleAdder(), new LongAdder())
    }

    def readHistEntry(entry: HistEntry): (List[(Float64, Int64)], Float64, Int64) \ IO = {
        let HistEntry.HistEntry(bounds, adders, sumAdder, countAdder) = entry;
        def readBuckets(idx: Int32, bs: List[Float64], bAcc: List[(Float64, Int64)]): List[(Float64, Int64)] \ IO =
            match bs {
                case Nil => List.reverse(bAcc)
                case bound :: rest =>
                    let adder = unsafe Read[Global] as IO { Array.get(idx, adders) };
                    readBuckets(idx + 1, rest, (bound, adder.sum()) :: bAcc)
            };
        (readBuckets(0, bounds, Nil), sumAdder.sum(), countAdder.sum())
    }

    def snapshotNested(
        outer: ConcurrentHashMap[String, ConcurrentHashMap[String, v]],
        readVal: v -> r \ IO
    ): Map[String, Map[String, r]] \ IO = {
        let rawOuter: ConcurrentHashMap[String, ConcurrentHashMap[String, JObject]] =
            unchecked_cast(outer as ConcurrentHashMap[String, ConcurrentHashMap[String, JObject]]);
        let iter = rawOuter.keySet().iterator();
        def loopOuter(acc) =
            if (iter.hasNext()) {
                let mName: String = iter.next();
                let inner = rawOuter.get(mName);
                let innerMap = if (Objects.isNull(inner)) Map.empty() else {
                    let iIter = inner.keySet().iterator();
                    def loopInner(iAcc) =
                        if (iIter.hasNext()) {
                            let lKey: String = iIter.next();
                            let rawVal = inner.get(lKey);
                            let nextIAcc = if (Objects.isNull(rawVal)) iAcc
                                else Map.insert(lKey, readVal(unchecked_cast(rawVal as v)), iAcc);
                            loopInner(nextIAcc)
                        } else iAcc;
                    loopInner(Map.empty())
                };
                loopOuter(Map.insert(mName, innerMap, acc))
            } else acc;
        loopOuter(Map.empty())
    }

    // --- Prometheus Text Exposition Format 0.0.4 Renderer ---

    def renderSnapshot(
        counters: Map[String, Map[String, Float64]],
        gauges: Map[String, Map[String, Float64]],
        hists: Map[String, Map[String, (List[(Float64, Int64)], Float64, Int64)]]
    ): String = region rc {
        let sb = StringBuilder.empty(rc);

        def appendSimpleSeries(kind, seriesMap) =
            Map.forEach((mName, series) -> {
                if (not Map.isEmpty(series)) {
                    StringBuilder.appendLine("# TYPE ${mName} ${kind}", sb);
                    Map.forEach((lKey, v) -> {
                        let lblSuffix = if (String.isEmpty(lKey)) "" else "{${lKey}}";
                        StringBuilder.appendLine("${mName}${lblSuffix} ${formatFloat(v)}", sb)
                    }, series)
                } else ()
            }, seriesMap);

        appendSimpleSeries("counter", counters);
        appendSimpleSeries("gauge", gauges);

        Map.forEach((mName, series) -> {
            if (not Map.isEmpty(series)) {
                StringBuilder.appendLine("# TYPE ${mName} histogram", sb);
                Map.forEach((lKey, entry) -> {
                    let (bList, sum, cnt) = entry;
                    List.forEach(match (bound, c) -> {
                        let bLbl = if (String.isEmpty(lKey))
                            "le=\"${formatFloat(bound)}\""
                        else
                            "${lKey},le=\"${formatFloat(bound)}\"";
                        StringBuilder.appendLine("${mName}_bucket{${bLbl}} ${c}", sb)
                    }, bList);
                    let infLbl = if (String.isEmpty(lKey))
                        "le=\"+Inf\""
                    else
                        "${lKey},le=\"+Inf\"";
                    StringBuilder.appendLine("${mName}_bucket{${infLbl}} ${cnt}", sb);
                    let lblSuffix = if (String.isEmpty(lKey)) "" else "{${lKey}}";
                    StringBuilder.appendLine("${mName}_sum${lblSuffix} ${formatFloat(sum)}", sb);
                    StringBuilder.appendLine("${mName}_count${lblSuffix} ${cnt}", sb)
                }, series)
            } else ()
        }, hists);

        StringBuilder.toString(sb)
    }

    def formatFloat(v: Float64): String =
        if (Float64.isNan(v)) "NaN"
        else if (v == Float64.positiveInfinity()) "+Inf"
        else if (v == Float64.negativeInfinity()) "-Inf"
        else "${v}"

    def formatLabelSet(labels: List[(String, String)]): String =
        labels
            |> List.foldLeft((acc, pair) -> {
                let (k, v) = pair;
                Map.insert(sanitizeLabelName(k), v, acc)
            }, Map.empty())
            |> Map.toList
            |> List.sortBy(fst)
            |> List.map(match (k, v) -> "${k}=\"${escapeLabelValue(v)}\"")
            |> String.intercalate(",")

    def formatHistogramLabelSet(labels: List[(String, String)]): String =
        labels
            |> List.foldLeft((acc, pair) -> {
                let (k, v) = pair;
                let clean = sanitizeLabelName(k);
                let safeName = if (clean == "le") "label_le" else clean;
                Map.insert(safeName, v, acc)
            }, Map.empty())
            |> Map.toList
            |> List.sortBy(fst)
            |> List.map(match (k, v) -> "${k}=\"${escapeLabelValue(v)}\"")
            |> String.intercalate(",")

    def escapeLabelValue(s: String): String =
        s
            |> String.replace({src = "\\"}, {dst = "\\\\"})
            |> String.replace({src = "\n"}, {dst = "\\n"})
            |> String.replace({src = "\""}, {dst = "\\\""})

    def isAsciiAlpha(c: Char): Bool = {
        let cp = Char.toBmpCodePoint(c);
        (cp >= 65 and cp <= 90) or (cp >= 97 and cp <= 122)
    }

    def sanitizeIdent(allowColon: Bool, fallback: String, raw: String): String = region rc {
        let sb = StringBuilder.empty(rc);
        let len = String.length(raw);
        def loop(i) =
            if (i >= len) ()
            else {
                let c = String.charAt(i, raw);
                let ok = isAsciiAlpha(c) or c == '_' or (allowColon and c == ':') or (i > 0 and Char.isAsciiDigit(c));
                StringBuilder.append(if (ok) c else '_', sb);
                loop(i + 1)
            };
        if (len == 0) fallback else { loop(0); StringBuilder.toString(sb) }
    }

    def sanitizeMetricName(raw: String): String = sanitizeIdent(true, "weft_metric", raw)

    def sanitizeLabelName(raw: String): String = sanitizeIdent(false, "label", raw)

    // --- HTTP RED Metrics Middleware ---

    def rethrow(ex: Throwable): a =
        unsafe IO { throw ex }

    ///
    /// Records Prometheus HTTP RED metrics via `Weft.Metrics`:
    /// - `weft_http_requests_in_flight` (gauge)
    /// - `weft_http_requests_total{method,status,status_class}` (counter)
    /// - `weft_http_request_duration_seconds{method,status_class}` (histogram)
    ///
    /// Place *outside* `errorJson`/`errorHtml`/`recoverAbort`; unhandled JVM `Throwable`s still
    /// decrement `weft_http_requests_in_flight` and record a `500`/`5xx` sample before rethrowing.
    ///
    pub def middleware(app: App[ef]): App[ef + {Metrics, Clock}] =
        middlewareCore(_ -> None, app)

    ///
    /// Like `middleware`, additionally attaching a normalized `route` label produced by
    /// `normalizePath` (e.g. collapsing numeric/UUID IDs into `:id` to keep cardinality bounded).
    ///
    pub def middlewareWithPathLabel(
        normalizePath: String -> String \ ef2,
        app: App[ef1]
    ): App[ef1 + ef2 + {Metrics, Clock}] =
        middlewareCore(req -> Some(normalizePath(Request.path(req))), app)

    def middlewareCore(
        routeOptFn: Request -> Option[String] \ ef2,
        app: App[ef1]
    ): App[ef1 + ef2 + {Metrics, Clock}] = req -> {
        let m = "${Request.method(req)}";
        let baseLabels = match routeOptFn(req) {
            case Some(routeLbl) => ("method", m) :: ("route", routeLbl) :: Nil
            case None           => ("method", m) :: Nil
        };
        def recordHttp(code: Int32, startMs: Int64): Unit \ {Metrics, Clock} = {
            let elapsedSec = Int64.toFloat64(Int64.max(0i64, Clock.now() - startMs)) / 1000.0;
            let statusClass = "${code / 100}xx";
            decGauge("weft_http_requests_in_flight", Nil);
            inc("weft_http_requests_total",
                List.append(baseLabels, ("status", "${code}") :: ("status_class", statusClass) :: Nil));
            observe("weft_http_request_duration_seconds",
                List.append(baseLabels, ("status_class", statusClass) :: Nil), elapsedSec)
        };
        incGauge("weft_http_requests_in_flight", Nil);
        let startMs = Clock.now();
        let res = try {
            app(req)
        } catch {
            case ex: Throwable =>
                recordHttp(500, startMs);
                rethrow(ex)
        };
        recordHttp(Status.code(Response.status(res)), startMs);
        res
    }

}
