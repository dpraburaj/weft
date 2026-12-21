pub mod Weft.PubSub {
    use Weft.PubSub
    use Weft.PubSub.Memory

    import java.util.Objects
    import java.lang.Throwable
    import java.util.concurrent.ConcurrentHashMap
    import java.util.concurrent.atomic.AtomicLong
    import java.util.concurrent.locks.ReentrantLock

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

    ///
    /// Thread-safe concurrent topic Pub/Sub broker for virtual-thread WebSocket/SSE servers.
    ///
    pub enum Memory {
        case Memory(
            ConcurrentHashMap[String, ConcurrentHashMap[String, String -> Unit \ IO]],
            AtomicLong,
            ReentrantLock
        )
    }

    // --- 1. Pure Recording Handler (Zero IO!) ---

    ///
    /// 100% pure region-scoped `PubSub` handler capturing every `(topic, message)` published
    /// in order. Ideal for zero-IO tests!
    ///
    pub def runRecording(f: Unit -> a \ ef): (a, List[(String, String)]) \ (ef - PubSub) =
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
        let (res, _) = runRecording(f);
        res

    // --- 2. Thread-Safe Concurrent In-Memory Broker ---

    ///
    /// Creates a thread-safe concurrent in-memory `PubSub.Memory` topic broker.
    ///
    pub def makeInMemory(): Memory \ IO =
        Memory.Memory(new ConcurrentHashMap(), new AtomicLong(0i64), new ReentrantLock())

    type alias SubMap   = ConcurrentHashMap[String, String -> Unit \ IO]
    type alias TopicMap = ConcurrentHashMap[String, SubMap]

    def topicsOf(broker: Memory): TopicMap = {
        let Memory.Memory(topics, _, _) = broker;
        topics
    }

    ///
    /// Subscribes `listener` to `topic`, returning a unique subscription ID to pass to `unsubscribe`.
    /// Atomically coordinates topic creation with `unsubscribe` empty-topic GC.
    ///
    pub def subscribe(
        broker: Memory,
        topic: String,
        listener: String -> Unit \ IO
    ): String \ IO = {
        let Memory.Memory(topics, nextId, lock) = broker;
        let subId = "sub-${nextId.incrementAndGet()}";
        lock.lock();
        try {
            let existing = topics.get(topic);
            let subs = if (not Objects.isNull(existing)) {
                existing
            } else {
                let fresh = new ConcurrentHashMap();
                let _ = topics.put(topic, fresh);
                fresh
            };
            let _ = subs.put(subId, listener);
            lock.unlock();
            subId
        } catch {
            case ex: Throwable =>
                lock.unlock();
                throw ex
        }
    }

    ///
    /// Removes subscription `subId` from `topic`, atomically garbage-collecting empty topic maps
    /// so dynamic per-entity topics do not leak heap memory or race with concurrent `subscribe`.
    ///
    pub def unsubscribe(broker: Memory, topic: String, subId: String): Unit \ IO = {
        let Memory.Memory(topics, _, lock) = broker;
        lock.lock();
        try {
            let subs = topics.get(topic);
            if (not Objects.isNull(subs)) {
                let _ = subs.remove(subId);
                if (subs.isEmpty()) {
                    let _ = topics.remove(topic);
                    ()
                } else ()
            } else ();
            lock.unlock()
        } catch {
            case ex: Throwable =>
                lock.unlock();
                throw ex
        }
    }

    ///
    /// Publishes `message` to all subscribers currently subscribed to `topic`, isolating
    /// exceptions per subscriber so one broken socket never blocks remaining subscribers.
    /// Returns the number of subscribers notified.
    ///
    pub def publishTo(broker: Memory, topic: String, message: String): Int32 \ IO = {
        let subs = topicsOf(broker).get(topic);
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
                        case _: Throwable => false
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
    pub def countSubscribers(broker: Memory, topic: String): Int32 \ IO = {
        let subs = topicsOf(broker).get(topic);
        if (Objects.isNull(subs)) 0 else subs.size()
    }

    ///
    /// Returns the number of currently tracked topics in `broker`.
    ///
    pub def topicCount(broker: Memory): Int32 \ IO =
        topicsOf(broker).size()

    ///
    /// Handles the `PubSub` effect against a shared `PubSub.Memory` broker.
    ///
    pub def runInMemory(broker: Memory, f: Unit -> a \ ef): a \ (ef - PubSub) + IO =
        run {
            f()
        } with handler PubSub {
            def publish(topic, message, k) = k(publishTo(broker, topic, message))
            def subscriberCount(topic, k)  = k(countSubscribers(broker, topic))
        }

}
