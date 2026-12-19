pub mod Weft.PubSub {
    use Weft.InMemoryPubSub
    use Weft.PubSub

    import java.util.Objects
    import java.lang.Exception
    import java.util.concurrent.ConcurrentHashMap
    import java.util.concurrent.atomic.AtomicLong

    ///
    /// Algebraic effect for real-time topic Publish/Subscribe messaging
    /// (pairing naturally with `Weft.WebSocket`, SSE streams, and `Weft.Redis`).
    ///
    /// Handlers:
    /// - `PubSub.runPureRecording` (100% pure region-scoped capture for zero-IO tests)
    /// - `PubSub.runInMemory` (lock-free concurrent topic broker for single-node virtual-thread servers)
    /// - `Redis.runPubSub` (distributed multi-node Redis `PUBLISH` bridge)
    ///
    pub eff PubSub {
        def publish(topic: String, message: String): Int32
        def subscriberCount(topic: String): Int32
    }

    // --- 1. Pure Recording Handler (Zero IO!) ---

    ///
    /// 100% pure region-scoped `PubSub` handler capturing every `(topic, message)` published
    /// in order. Ideal for zero-IO tests!
    ///
    pub def runPureRecording(f: Unit -> a \ ef): (a, List[(String, String)]) \ (ef - PubSub) =
        region rc {
            let logRef = Ref.fresh(rc, Nil);
            let res = run {
                f()
            } with handler PubSub {
                def publish(topic, message, k) = {
                    Ref.transform(xs -> (topic, message) :: xs, logRef);
                    k(0)
                }
                def subscriberCount(_topic, k) = k(0)
            };
            (res, List.reverse(Ref.get(logRef)))
        }

    pub def runPure(f: Unit -> a \ ef): a \ (ef - PubSub) =
        let (res, _) = runPureRecording(f);
        res

    // --- 2. Thread-Safe Concurrent In-Memory Broker ---

    ///
    /// Creates a thread-safe concurrent in-memory `InMemoryPubSub` topic broker.
    ///
    pub def makeInMemory(): InMemoryPubSub \ IO =
        InMemoryPubSub.InMemoryPubSub(new ConcurrentHashMap(), new AtomicLong(0i64))

    ///
    /// Subscribes `listener` to `topic`, returning a unique subscription ID to pass to `unsubscribe`.
    ///
    pub def subscribe(
        broker: InMemoryPubSub,
        topic: String,
        listener: String -> Unit \ IO
    ): String \ IO = {
        let InMemoryPubSub.InMemoryPubSub(topics, nextId) = broker;
        let subId = "sub-${nextId.incrementAndGet()}";
        let existing = topics.get(topic);
        let subs = if (not Objects.isNull(existing)) {
            existing
        } else {
            let fresh = new ConcurrentHashMap();
            let prev = topics.putIfAbsent(topic, fresh);
            if (Objects.isNull(prev)) fresh else prev
        };
        let _ = subs.put(subId, listener);
        subId
    }

    ///
    /// Removes subscription `subId` from `topic`, garbage-collecting empty topic maps
    /// so dynamic per-entity topics do not leak heap memory.
    ///
    pub def unsubscribe(broker: InMemoryPubSub, topic: String, subId: String): Unit \ IO = {
        let InMemoryPubSub.InMemoryPubSub(topics, _) = broker;
        let subs = topics.get(topic);
        if (not Objects.isNull(subs)) {
            let _ = subs.remove(subId);
            if (subs.isEmpty()) {
                let removed = topics.remove(topic, subs);
                if (removed and not subs.isEmpty()) {
                    let prev = topics.putIfAbsent(topic, subs);
                    if (not Objects.isNull(prev)) {
                        prev.putAll(subs)
                    } else ()
                } else ()
            } else ()
        } else ()
    }

    ///
    /// Publishes `message` to all subscribers currently subscribed to `topic`, isolating
    /// exceptions per subscriber so one broken socket never blocks remaining subscribers.
    /// Returns the number of subscribers notified.
    ///
    pub def publishTo(broker: InMemoryPubSub, topic: String, message: String): Int32 \ IO = {
        let InMemoryPubSub.InMemoryPubSub(topics, _) = broker;
        let subs = topics.get(topic);
        if (Objects.isNull(subs))
            0
        else {
            let iter = subs.values().iterator();
            def loop(delivered: Int32): Int32 \ IO =
                if (iter.hasNext()) {
                    let listener: String -> Unit \ IO = iter.next();
                    let ok = try {
                        listener(message);
                        true
                    } catch {
                        case _: Exception => false
                    };
                    loop(if (ok) delivered + 1 else delivered)
                } else {
                    delivered
                };
            loop(0)
        }
    }

    ///
    /// Returns the number of active subscribers on `topic`.
    ///
    pub def countSubscribers(broker: InMemoryPubSub, topic: String): Int32 \ IO = {
        let InMemoryPubSub.InMemoryPubSub(topics, _) = broker;
        let subs = topics.get(topic);
        if (Objects.isNull(subs)) 0 else subs.size()
    }

    ///
    /// Returns the number of currently tracked topics in `broker`.
    ///
    pub def topicCount(broker: InMemoryPubSub): Int32 \ IO = {
        let InMemoryPubSub.InMemoryPubSub(topics, _) = broker;
        topics.size()
    }

    ///
    /// Handles the `PubSub` effect against a shared `InMemoryPubSub` broker.
    ///
    pub def runInMemory(broker: InMemoryPubSub, f: Unit -> a \ ef): a \ (ef - PubSub) + IO =
        run {
            f()
        } with handler PubSub {
            def publish(topic, message, k) = k(publishTo(broker, topic, message))
            def subscriberCount(topic, k)  = k(countSubscribers(broker, topic))
        }

}
