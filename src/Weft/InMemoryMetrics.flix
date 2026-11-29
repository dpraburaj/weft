pub mod Weft.InMemoryMetrics {
    import java.util.concurrent.ConcurrentHashMap
    import java.util.concurrent.atomic.AtomicLong
    import java.util.concurrent.atomic.DoubleAdder
    import java.util.concurrent.atomic.LongAdder

    ///
    /// Thread-safe, lock-free concurrent metrics registry for virtual-thread production servers.
    /// Backed by JDK `ConcurrentHashMap`, `DoubleAdder`, `LongAdder`, and `AtomicLong` CAS updates.
    ///
    pub enum InMemoryMetrics {
        case InMemoryMetrics(
            ConcurrentHashMap[String, ConcurrentHashMap[String, DoubleAdder]],
            ConcurrentHashMap[String, ConcurrentHashMap[String, AtomicLong]],
            ConcurrentHashMap[String, ConcurrentHashMap[String, HistEntry]]
        )
    }

    ///
    /// Lock-free histogram bucket state (`boundaries`, per-bucket `LongAdder`s, `sum`, `count`).
    ///
    pub enum HistEntry {
        case HistEntry(List[Float64], Array[LongAdder, Static], DoubleAdder, LongAdder)
    }

}
