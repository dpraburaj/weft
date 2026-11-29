pub mod Weft.InMemoryPubSub {
    import java.util.concurrent.ConcurrentHashMap
    import java.util.concurrent.atomic.AtomicLong

    ///
    /// Thread-safe concurrent topic Pub/Sub broker for virtual-thread WebSocket/SSE servers.
    ///
    pub enum InMemoryPubSub {
        case InMemoryPubSub(
            ConcurrentHashMap[String, ConcurrentHashMap[String, String -> Unit \ IO]],
            AtomicLong
        )
    }

}
