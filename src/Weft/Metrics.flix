pub mod Weft.Metrics {
    use Weft.Db.PoolStats
    use Weft.InMemoryMetrics
    use Weft.InMemoryMetrics.HistEntry
    use Weft.Metrics
    use Weft.Response
    use Weft.Router

    import java.util.Objects
    import java.lang.{Double => JDouble}
    import java.util.concurrent.ConcurrentHashMap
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
        Metrics.setGauge("weft_db_pool_active", lbls, Int32.toFloat64(PoolStats.activeConnections(stats)));
        Metrics.setGauge("weft_db_pool_idle", lbls, Int32.toFloat64(PoolStats.idleConnections(stats)));
        Metrics.setGauge("weft_db_pool_max", lbls, Int32.toFloat64(PoolStats.maxConnections(stats)));
        Metrics.setGauge("weft_db_pool_created_total", lbls, Int64.toFloat64(PoolStats.totalCreated(stats)))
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
                    if (delta >= 0.0) {
                        let mName = sanitizeMetricName(name);
                        let lKey = formatLabelSet(labels);
                        Ref.transform(outer -> {
                            let inner = Map.getWithDefault(mName, Map.empty(), outer);
                            let prev = Map.getWithDefault(lKey, 0.0, inner);
                            Map.insert(mName, Map.insert(lKey, prev + delta, inner), outer)
                        }, counters)
                    } else ();
                    k()
                }
                def setGauge(name, labels, value, k) = {
                    let mName = sanitizeMetricName(name);
                    let lKey = formatLabelSet(labels);
                    Ref.transform(outer -> {
                        let inner = Map.getWithDefault(mName, Map.empty(), outer);
                        Map.insert(mName, Map.insert(lKey, value, inner), outer)
                    }, gauges);
                    k()
                }
                def addGauge(name, labels, delta, k) = {
                    let mName = sanitizeMetricName(name);
                    let lKey = formatLabelSet(labels);
                    Ref.transform(outer -> {
                        let inner = Map.getWithDefault(mName, Map.empty(), outer);
                        let prev = Map.getWithDefault(lKey, 0.0, inner);
                        Map.insert(mName, Map.insert(lKey, prev + delta, inner), outer)
                    }, gauges);
                    k()
                }
                def observeHistogram(name, labels, value, buckets, k) = {
                    let mName = sanitizeMetricName(name);
                    let lKey = formatLabelSet(labels);
                    let sortedBuckets = List.sort(buckets);
                    Ref.transform(outer -> {
                        let inner = Map.getWithDefault(mName, Map.empty(), outer);
                        let (bCounts, sum, cnt) = match Map.get(lKey, inner) {
                            case Some(existing) => existing
                            case None           => (List.map(b -> (b, 0i64), sortedBuckets), 0.0, 0i64)
                        };
                        let updatedBuckets = List.map(match (bound, c) ->
                            if (value <= bound) (bound, c + 1i64) else (bound, c)
                        , bCounts);
                        Map.insert(mName, Map.insert(lKey, (updatedBuckets, sum + value, cnt + 1i64), inner), outer)
                    }, hists);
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
    /// Creates a thread-safe, lock-free `InMemoryMetrics` registry for virtual-thread servers.
    ///
    pub def makeInMemory(): InMemoryMetrics \ IO =
        InMemoryMetrics.InMemoryMetrics(
            new ConcurrentHashMap(),
            new ConcurrentHashMap(),
            new ConcurrentHashMap()
        )

    ///
    /// Handles `Metrics` against a shared lock-free `InMemoryMetrics` registry.
    ///
    pub def runInMemory(store: InMemoryMetrics, f: Unit -> a \ ef): a \ (ef - Metrics) + IO = {
        let InMemoryMetrics.InMemoryMetrics(countersMap, gaugesMap, histsMap) = store;
        run {
            f()
        } with handler Metrics {
            def incCounter(name, labels, delta, k) = {
                if (delta >= 0.0) {
                    let mName = sanitizeMetricName(name);
                    let lKey = formatLabelSet(labels);
                    let inner = getOrCreateSubMap(countersMap, mName);
                    let adder = getOrCreateDoubleAdder(inner, lKey);
                    adder.add(delta)
                } else ();
                k()
            }
            def setGauge(name, labels, value, k) = {
                let mName = sanitizeMetricName(name);
                let lKey = formatLabelSet(labels);
                let inner = getOrCreateSubMap(gaugesMap, mName);
                let atom = getOrCreateAtomicLong(inner, lKey);
                atom.set(JDouble.doubleToRawLongBits(value));
                k()
            }
            def addGauge(name, labels, delta, k) = {
                let mName = sanitizeMetricName(name);
                let lKey = formatLabelSet(labels);
                let inner = getOrCreateSubMap(gaugesMap, mName);
                let atom = getOrCreateAtomicLong(inner, lKey);
                casAddFloat64(atom, delta);
                k()
            }
            def observeHistogram(name, labels, value, buckets, k) = {
                let mName = sanitizeMetricName(name);
                let lKey = formatLabelSet(labels);
                let inner = getOrCreateSubMap(histsMap, mName);
                let entry = getOrCreateHistEntry(inner, lKey, List.sort(buckets));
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
                countAdder.increment();
                k()
            }
            def renderPrometheus(k) = {
                let cSnap = snapshotCounters(countersMap);
                let gSnap = snapshotGauges(gaugesMap);
                let hSnap = snapshotHists(histsMap);
                k(renderSnapshot(cSnap, gSnap, hSnap))
            }
        }
    }

    // --- Concurrent Registry Helpers ---

    def getOrCreateSubMap(
        outer: ConcurrentHashMap[String, ConcurrentHashMap[String, v]],
        key: String
    ): ConcurrentHashMap[String, v] \ IO = {
        let existing = outer.get(key);
        if (not Objects.isNull(existing))
            existing
        else {
            let fresh = new ConcurrentHashMap();
            let prev = outer.putIfAbsent(key, fresh);
            if (Objects.isNull(prev)) fresh else prev
        }
    }

    def getOrCreateDoubleAdder(m: ConcurrentHashMap[String, DoubleAdder], key: String): DoubleAdder \ IO = {
        let existing = m.get(key);
        if (not Objects.isNull(existing))
            existing
        else {
            let fresh = new DoubleAdder();
            let prev = m.putIfAbsent(key, fresh);
            if (Objects.isNull(prev)) fresh else prev
        }
    }

    def getOrCreateAtomicLong(m: ConcurrentHashMap[String, AtomicLong], key: String): AtomicLong \ IO = {
        let existing = m.get(key);
        if (not Objects.isNull(existing))
            existing
        else {
            let fresh = new AtomicLong(JDouble.doubleToRawLongBits(0.0));
            let prev = m.putIfAbsent(key, fresh);
            if (Objects.isNull(prev)) fresh else prev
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

    def getOrCreateHistEntry(
        m: ConcurrentHashMap[String, HistEntry],
        key: String,
        sortedBuckets: List[Float64]
    ): HistEntry \ IO = {
        let existing = m.get(key);
        if (not Objects.isNull(existing))
            existing
        else {
            let addersList = List.map(_ -> new LongAdder(), sortedBuckets);
            let addersArr = unsafe Write[Global] as IO { List.toArray(Global, addersList) };
            let fresh = HistEntry.HistEntry(sortedBuckets, addersArr, new DoubleAdder(), new LongAdder());
            let prev = m.putIfAbsent(key, fresh);
            if (Objects.isNull(prev)) fresh else prev
        }
    }

    def snapshotCounters(
        outer: ConcurrentHashMap[String, ConcurrentHashMap[String, DoubleAdder]]
    ): Map[String, Map[String, Float64]] \ IO = {
        let iter = outer.keySet().iterator();
        def loopOuter(acc: Map[String, Map[String, Float64]]): Map[String, Map[String, Float64]] \ IO =
            if (iter.hasNext()) {
                let mName: String = iter.next();
                let inner = outer.get(mName);
                let innerMap = if (Objects.isNull(inner)) Map.empty() else {
                    let iIter = inner.keySet().iterator();
                    def loopInner(iAcc: Map[String, Float64]): Map[String, Float64] \ IO =
                        if (iIter.hasNext()) {
                            let lKey: String = iIter.next();
                            let adder = inner.get(lKey);
                            let nextIAcc = if (Objects.isNull(adder)) iAcc else Map.insert(lKey, adder.sum(), iAcc);
                            loopInner(nextIAcc)
                        } else iAcc;
                    loopInner(Map.empty())
                };
                loopOuter(Map.insert(mName, innerMap, acc))
            } else acc;
        loopOuter(Map.empty())
    }

    def snapshotGauges(
        outer: ConcurrentHashMap[String, ConcurrentHashMap[String, AtomicLong]]
    ): Map[String, Map[String, Float64]] \ IO = {
        let iter = outer.keySet().iterator();
        def loopOuter(acc: Map[String, Map[String, Float64]]): Map[String, Map[String, Float64]] \ IO =
            if (iter.hasNext()) {
                let mName: String = iter.next();
                let inner = outer.get(mName);
                let innerMap = if (Objects.isNull(inner)) Map.empty() else {
                    let iIter = inner.keySet().iterator();
                    def loopInner(iAcc: Map[String, Float64]): Map[String, Float64] \ IO =
                        if (iIter.hasNext()) {
                            let lKey: String = iIter.next();
                            let atom = inner.get(lKey);
                            let nextIAcc = if (Objects.isNull(atom)) iAcc
                                else Map.insert(lKey, JDouble.longBitsToDouble(atom.get()), iAcc);
                            loopInner(nextIAcc)
                        } else iAcc;
                    loopInner(Map.empty())
                };
                loopOuter(Map.insert(mName, innerMap, acc))
            } else acc;
        loopOuter(Map.empty())
    }

    def snapshotHists(
        outer: ConcurrentHashMap[String, ConcurrentHashMap[String, HistEntry]]
    ): Map[String, Map[String, (List[(Float64, Int64)], Float64, Int64)]] \ IO = {
        let iter = outer.keySet().iterator();
        def loopOuter(acc: Map[String, Map[String, (List[(Float64, Int64)], Float64, Int64)]]): Map[String, Map[String, (List[(Float64, Int64)], Float64, Int64)]] \ IO =
            if (iter.hasNext()) {
                let mName: String = iter.next();
                let inner = outer.get(mName);
                let innerMap = if (Objects.isNull(inner)) Map.empty() else {
                    let iIter = inner.keySet().iterator();
                    def loopInner(iAcc: Map[String, (List[(Float64, Int64)], Float64, Int64)]): Map[String, (List[(Float64, Int64)], Float64, Int64)] \ IO =
                        if (iIter.hasNext()) {
                            let lKey: String = iIter.next();
                            let entry = inner.get(lKey);
                            let nextIAcc = if (Objects.isNull(entry)) iAcc else {
                                let HistEntry.HistEntry(bounds, adders, sumAdder, countAdder) = entry;
                                def readBuckets(idx: Int32, bs: List[Float64], bAcc: List[(Float64, Int64)]): List[(Float64, Int64)] \ IO =
                                    match bs {
                                        case Nil => List.reverse(bAcc)
                                        case bound :: rest =>
                                            let adder = unsafe Read[Global] as IO { Array.get(idx, adders) };
                                            let c = adder.sum();
                                            readBuckets(idx + 1, rest, (bound, c) :: bAcc)
                                    };
                                let bList = readBuckets(0, bounds, Nil);
                                Map.insert(lKey, (bList, sumAdder.sum(), countAdder.sum()), iAcc)
                            };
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

        Map.forEach((mName, series) -> {
            if (not Map.isEmpty(series)) {
                StringBuilder.appendLine("# TYPE ${mName} counter", sb);
                Map.forEach((lKey, v) -> {
                    let lblSuffix = if (String.isEmpty(lKey)) "" else "{${lKey}}";
                    StringBuilder.appendLine("${mName}${lblSuffix} ${formatFloat(v)}", sb)
                }, series)
            } else ()
        }, counters);

        Map.forEach((mName, series) -> {
            if (not Map.isEmpty(series)) {
                StringBuilder.appendLine("# TYPE ${mName} gauge", sb);
                Map.forEach((lKey, v) -> {
                    let lblSuffix = if (String.isEmpty(lKey)) "" else "{${lKey}}";
                    StringBuilder.appendLine("${mName}${lblSuffix} ${formatFloat(v)}", sb)
                }, series)
            } else ()
        }, gauges);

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

    def formatFloat(v: Float64): String = "${v}"

    def formatLabelSet(labels: List[(String, String)]): String =
        labels
            |> List.map(match (k, v) -> (sanitizeLabelName(k), v))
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

    def sanitizeMetricName(raw: String): String = region rc {
        let sb = StringBuilder.empty(rc);
        let len = String.length(raw);
        def loop(i) =
            if (i >= len) ()
            else {
                let c = String.charAt(i, raw);
                let ok = isAsciiAlpha(c) or c == '_' or c == ':' or (i > 0 and Char.isAsciiDigit(c));
                StringBuilder.append(if (ok) c else '_', sb);
                loop(i + 1)
            };
        if (len == 0) "weft_metric" else { loop(0); StringBuilder.toString(sb) }
    }

    def sanitizeLabelName(raw: String): String = region rc {
        let sb = StringBuilder.empty(rc);
        let len = String.length(raw);
        def loop(i) =
            if (i >= len) ()
            else {
                let c = String.charAt(i, raw);
                let ok = isAsciiAlpha(c) or c == '_' or (i > 0 and Char.isAsciiDigit(c));
                StringBuilder.append(if (ok) c else '_', sb);
                loop(i + 1)
            };
        if (len == 0) "label" else { loop(0); StringBuilder.toString(sb) }
    }

}
