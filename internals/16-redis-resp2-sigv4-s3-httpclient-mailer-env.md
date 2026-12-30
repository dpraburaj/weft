[← Previous: Chapter 15](15-transactional-outbox-workers-and-scheduler.md) · [Table of Contents](README.md) · [Next: Chapter 17 →](17-living-behaviors-pure-bridge-and-contract-fuzz.md)

*Part IV · Relational Persistence, Schema Truth & Wire Drivers · Chapter 16*

# Zero-Dependency Wire Drivers: Hardened Redis RESP2, SigV4 S3, `HttpClient`, `Mailer` & `Env`

> *Pulling in an 80-jar cloud SDK feels free on day one. On day four hundred, you are debugging transitive Netty diamond conflicts and mocking thirty opaque Java builders just to test whether an S3 upload set the right `Content-Type`.*

Open `flix.toml` one more time: **zero Redis client jars, zero AWS SDK jars, zero Apache/OkHttp client jars, zero JavaMail jars, zero dotenv jars.** Yet Weft ships pooled, TLS-verified Redis (`Cache`, `SessionStore`, `RateLimiter`, `PubSub`), path-traversal-proof local and S3/R2/MinIO object storage with presigned URLs, structured concurrent outbound HTTP fan-out, CRLF-hardened transactional mailers, and `.env` startup validation directly inside `src/Weft/`:

- [`src/Weft/Redis/Protocol.flix`](../src/Weft/Redis/Protocol.flix) (`291` lines), [`src/Weft/Redis.flix`](../src/Weft/Redis.flix) (`663` lines), & [`src/Weft/Redis/Adapters.flix`](../src/Weft/Redis/Adapters.flix) (`308` lines)
- [`src/Weft/Cache.flix`](../src/Weft/Cache.flix) (`831` lines) & [`src/Weft/Storage.flix`](../src/Weft/Storage.flix) (`711` lines)
- [`src/Weft/S3Storage.flix`](../src/Weft/S3Storage.flix) (`623` lines) & [`src/Weft/HttpClient.flix`](../src/Weft/HttpClient.flix) (`755` lines)
- [`src/Weft/Email.flix`](../src/Weft/Email.flix) (`244` lines), [`src/Weft/Mailer.flix`](../src/Weft/Mailer.flix) (`220` lines), & [`src/Weft/MailError.flix`](../src/Weft/MailError.flix) (`44` lines)
- [`src/Weft/Env.flix`](../src/Weft/Env.flix) (`249` lines)

Even better: because every protocol layer is factored around algebraic effects, **intricate wire protocols like AWS Signature Version 4 do not even perform `IO`**—`S3Storage.runWithS3` discharges `Weft.Storage` purely into `{HttpClient, Clock}`, letting unit tests verify byte-exact SigV4 canonical requests, presigned URLs, and multi-page XML `ListObjectsV2` continuation loops in memory in `<1ms`!

Let's open each driver and study every wire frame, lock, socket lifecycle, and edge case.

---

## 1. Inside `Weft.Redis`: Five-Bound RESP2 Framing, TLS SAN Checks & Lua Adapters

Redis's **RESP2** (`REdis Serialization Protocol`) looks deceptively simple: `+OK\r\n` (Simple String), `-ERR ...\r\n` (Error), `:42\r\n` (Integer), `$5\r\nhello\r\n` (Bulk String, or `$-1\r\n` for `Null`), and `*2\r\n...` (Array, or `*-1\r\n` for `Null`). Naive 50-line parsers fall into four classic production traps. Let's trace how `Redis/Protocol.flix`, `Redis.flix`, and `Redis/Adapters.flix` defeat every one.

### UTF-8 Byte-Length Framing & The `\r\r\n` Line-Scanner Trap (`Redis/Protocol.flix`)

First, look at outbound framing in `writeCommand` and `writeCommandToBaos` ([`src/Weft/Redis/Protocol.flix`](../src/Weft/Redis/Protocol.flix), `lines 86-103`):

```flix
pub def writeCommand(out: OutputStream, args: List[String]): Unit \ IO = {
    let baos = new ByteArrayOutputStream();
    writeCommandToBaos(baos, args);
    baos.writeTo(out)
}

def writeCommandToBaos(baos: ByteArrayOutputStream, args: List[String]): Unit \ IO = {
    let header = "*${List.length(args)}\r\n".getBytes(StandardCharsets.UTF_8);
    baos.write(header, 0, Array.length(header));
    List.forEach(arg -> {
        let argBytes = arg.getBytes(StandardCharsets.UTF_8);
        let lenHdr = "$${Array.length(argBytes)}\r\n".getBytes(StandardCharsets.UTF_8);
        baos.write(lenHdr, 0, Array.length(lenHdr));
        baos.write(argBytes, 0, Array.length(argBytes));
        baos.write(13);
        baos.write(10)
    }, args)
}
```

Two bugs die right here:
1. **UTF-8 bytes vs. UTF-16 code units:** In JVM `String`s, `String.length("🦀")` is `2` (a UTF-16 surrogate pair), whereas its UTF-8 encoding is `4` bytes! Writing `$2\r\n` followed by 4 UTF-8 bytes leaves 2 stray bytes + `\r\n` unread in Redis's input buffer, desynchronizing every subsequent command on that pooled socket. Encoding `argBytes = arg.getBytes(StandardCharsets.UTF_8)` first ensures `$len` is always exact UTF-8 byte length.
2. **Single-syscall `TCP_NODELAY` write:** Redis sockets enable `setTcpNoDelay(true)` (`Redis.flix:580`) to avoid Nagle's 40ms delayed-ACK latency. Assembling the entire `*argc\r\n...` frame in `ByteArrayOutputStream` and flushing via one `baos.writeTo(out)` hands the kernel a single buffer rather than splitting one command across half a dozen tiny TCP segments.

Second, read `readLineCrlfBounded` verbatim (`Protocol.flix:216-258`):

```flix
pub def readLineCrlfBounded(maxBytes: Int32, inStream: BufferedInputStream): Result[String, String] \ IO = {
    let cap = Int32.max(1, maxBytes);
    let baos = new ByteArrayOutputStream();
    def loop(written: Int32): Result[String, String] \ IO = {
        let b = inStream.read();
        if (b < 0)
            Err("Unexpected EOF reading RESP line")
        else if (b == 13) {
            def afterCr(w: Int32): Result[String, String] \ IO = {
                let next = inStream.read();
                if (next == 10)
                    Ok(baos.toString(StandardCharsets.UTF_8))
                else if (next < 0)
                    Err("Unexpected EOF after CR in RESP line")
                else if (next == 13) {
                    if (cap - w < 1)
                        Err("RESP line exceeds maximum length (${cap} bytes)")
                    else {
                        baos.write(13);
                        afterCr(w + 1)
                    }
                } else {
                    if (cap - w < 2)
                        Err("RESP line exceeds maximum length (${cap} bytes)")
                    else {
                        baos.write(13);
                        baos.write(next);
                        loop(w + 2)
                    }
                }
            };
            afterCr(written)
        } else {
            if (cap - written < 1)
                Err("RESP line exceeds maximum length (${cap} bytes)")
            else {
                baos.write(b);
                loop(written + 1)
            }
        }
    };
    loop(0)
}
```

> [!WARNING]
> **Maintainer Landmine: The `\r\r\n` (`13, 13, 10`) State Transition (`lines 230-237`)**
> Trace what happens on input `+hello\r\r\n` (`b == 13`, followed immediately by `next == 13`, followed by `10`). If a naive CRLF scanner wrote `if (next != 10) { baos.write(13); baos.write(next); loop(w + 2) }`, it would swallow the **second** `\r` as an ordinary payload byte and return to `loop`, **missing the `\r\n` terminator and hanging on `inStream.read()` until `SO_TIMEOUT`!** The explicit `else if (next == 13)` branch emits the *first* `13` into `baos` while **staying inside `afterCr(w + 1)`** so the second `13` immediately pairs with `10`!

### Five Simultaneous Inbound DoS Budgets (`readRespWithLimits` & `readExactBytes`)

What if a misconfigured port, corrupted proxy, or untrusted upstream streams pathological bytes back? `readRespWithLimits` (`Protocol.flix:116-204`) enforces **five independent budgets** across all five RESP2 prefixes (`+`, `-`, `:`, `$`, `*`):

```mermaid
flowchart TD
    In["Inbound RESP2 BufferedInputStream"] --> B1["1. maxLineBytes (64 KiB)\nreadLineCrlfBounded (with \\r\\r\\n state)"]
    B1 --> B2["2. maxBulkBytes (64 MiB)\nreadExactBytes in <= 8 KiB chunks + strict trailing CRLF check"]
    B2 --> B3["3. maxArrayLength (100,000)\nRejects '+count', handles *-1 -> Null"]
    B3 --> B4["4. maxDepth (64)\nPrevents StackOverflowError on *1\\r\\n*1..."]
    B4 --> B5["5. Shared Ref[Int64, rc] remainingNodes\nmaxArray + 1 total nodes across ALL nested branches!"]
```

Look closely at how `readAt(depth)` (`lines 124-202`) and `readExactBytes` (`lines 265-289`) interlock:
- **Rejecting `+`-prefixed lengths (`lines 151`, `176`):** `Int32.fromString("+5")` parses as `Some(5)` in Java/Flix, which violates strict RESP2 length grammar (`$5`, never `$+5`). Both `$` and `*` explicitly reject `String.startsWith({prefix = "+"}, rest)`.
- **Chunked ≤ 8 KiB Bulk Reads (`readExactBytes`, `lines 265-289`):** If a malicious peer sends `$67108864\r\n` (12 bytes claiming a 64 MiB payload) and immediately closes the socket, pre-allocating `Array.repeat(rc, 67108864, 0i8)` would burn **64 MiB of heap per 12-byte packet** (a 5,500,000× memory-amplification attack!). Read `readExactBytes` verbatim (`Protocol.flix:265-289`):

  ```flix
  pub def readExactBytes(inStream: BufferedInputStream, count: Int32): Result[String, Vector[Int8]] \ IO =
      if (count <= 0)
          Ok(Vector.empty())
      else region rc {
          let chunkSize = Int32.min(count, 8192);
          let chunk: Array[Int8, rc] = Array.repeat(rc, chunkSize, 0i8);
          let baos = new ByteArrayOutputStream(chunkSize);
          def loop(rem: Int32): Result[String, Vector[Int8]] \ { IO, Read[rc], Write[rc] } =
              if (rem <= 0) {
                  let resBytes = baos.toByteArray();
                  Ok(unsafe Read[Global] as IO { Array.toVector(resBytes) })
              } else {
                  let toRead = Int32.min(rem, chunkSize);
                  let n = inStream.read(chunk, 0, toRead);
                  if (n < 0)
                      Err("Unexpected EOF reading RESP bulk payload")
                  else if (n == 0)
                      loop(rem)
                  else {
                      baos.write(chunk, 0, n);
                      loop(rem - n)
                  }
              };
          loop(count)
      }
  ```

  Both the scratch `Array[Int8, rc]` and the initial `ByteArrayOutputStream(chunkSize)` are clamped to `min(count, 8192)`—so a 48-byte session fetch allocates a tight 48-byte buffer while a spoofed `$67108864\r\n` + EOF allocates 8 KiB and fails cleanly. Immediately afterward, `readAt` (`lines 164-172`) calls `readExactBytes(inStream, 2)` and asserts `Vector.get(0, crlf) == 13i8 and Vector.get(1, crlf) == 10i8` so any off-by-one framing corruption is caught immediately!
- **Tree-Wide `remainingNodes` Counter (`lines 122`, `128-132`):** Bounding `maxDepth = 64` and per-array `maxArray = 100000` is *still* vulnerable to a 2-level `*1000` of `*1000` frame (`1,000,000` total nodes!). Initializing one region counter `let remainingNodes = Ref.fresh(rc, Int32.toInt64(maxArray) + 1i64)` decremented on *every* `readAt` call bounds total AST memory across the entire tree to *O*(`maxArray`).

### Connection Pooling, `SSLSocket` SAN Verification & Idle-EOF Recovery (`Redis.flix`)

Open [`src/Weft/Redis.flix`](../src/Weft/Redis.flix):

1. **Zero-Fallback URL Parsing (`Redis.fromUrl`, `lines 96-206`):** Supports `redis://` and `rediss://`, bracketed IPv6 literals (`[::1]:6379`), URL-encoded ACL `user:pass@` (`Url.decodePathSegment`, rejecting non-empty `username` paired with an empty password at `lines 133-134`), and `/db` validation—never silently defaulting a typoed URL to `127.0.0.1` or DB `0`.
2. **Java `SSLSocket` Endpoint Identification & IP-Safe SNI (`configureTlsSocket`, `lines 555-567`):**
   ```flix
   def configureTlsSocket(sslSock: SSLSocket, host: String): Unit \ IO = {
       let params = sslSock.getSSLParameters();
       // Enforce RFC 2818 / RFC 6125 certificate hostname (and IP SAN) verification.
       params.setEndpointIdentificationAlgorithm("HTTPS");
       // Explicitly send SNI for valid DNS hostnames; skip for IP literals (RFC 6066).
       try {
           let sni: SNIServerName = unchecked_cast(new SNIHostName(host) as SNIServerName);
           params.setServerNames(Collections.singletonList(sni))
       } catch {
           case _: IllegalArgumentException => ()
       };
       sslSock.setSSLParameters(params)
   }
   ```
   > [!WARNING]
   > **Raw JDK `SSLSocket` Does NOT Verify Certificate Hostnames by Default!**
   > Unlike `java.net.http.HttpClient`, raw `SSLSocketFactory.createSocket(...)` checks CA signatures while leaving `endpointIdentificationAlgorithm = null`—allowing any attacker holding a valid cert for `attacker.example` to MITM `rediss://`! Setting `"HTTPS"` enforces RFC 2818/6125 DNS & IP SAN verification, while the `IllegalArgumentException` catch around `new SNIHostName(host)` skips SNI cleanly when connecting to a raw IP literal (`10.0.0.5` or `::1`, per RFC 6066).
3. **Handshake Cleanup, Fair Pool Permits & Idle-EOF Single Retry (`command` & `openRawConn`, `lines 310-391`, `573-643`):**
   - `openRawConn` tracks `activeSock = new AtomicReference(plainSock)` (updating it to `wrapped` as soon as `ssf.createSocket` wraps the TCP socket in TLS), runs Redis 6+ ACL `AUTH u p` (or legacy `AUTH p`) and `SELECT db` (`c#database > 0`), and closes `activeSock.get()` on any failure.
   - `RedisClient` bounds concurrency with a fair `new Semaphore(c#maxConnections, true)` (`connectTimeoutMs` acquisition bound) and parks warm sockets in a LIFO `LinkedBlockingDeque` (`pollFirst` / `offerFirst`). Notice lines `371-374`: after offering `finalConn` back to `idle`, it re-checks `if (r#closed.get() and r#idle.remove(finalConn)) closeConn(finalConn)` so a concurrent `Redis.close(client)` race can never orphan a socket in `idle`!
   - When `pollOrOpenConn` hands back a cached socket (`fromIdle == true`) that Redis closed while idle (`"Unexpected EOF reading RESP line"` or `"Redis I/O error:..."`), lines `348-363` close the stale socket, open a fresh connection under the same permit, and **retry the command once transparently**. Any socket returning an error is permanently closed so half-read RESP frames can never pollute the pool.

### Lua-Atomic Distributed Primitives & Fallback Discipline (`Redis/Adapters.flix`)

Open [`src/Weft/Redis/Adapters.flix`](../src/Weft/Redis/Adapters.flix) (`lines 20-277`) to see the four atomic Lua scripts powering `Redis.runCache` and `Redis.runRateLimiter`:

```flix
let unlockScript =
    "if redis.call('get', KEYS[1]) == ARGV[1] then return redis.call('del', KEYS[1]) else return 0 end";
let renewScript =
    "if redis.call('get', KEYS[1]) == ARGV[1] then return redis.call('pexpire', KEYS[1], ARGV[2]) else return 0 end";
let pullScript =
    "local v = redis.call('get', KEYS[1]); if v then redis.call('del', KEYS[1]) end; return v";
let hitScript =
    "local c = redis.call('incr', KEYS[1]); " +
    "if c == 1 then redis.call('pexpire', KEYS[1], ARGV[1]) end; " +
    "local t = redis.call('pttl', KEYS[1]); " +
    "if t < 0 then redis.call('pexpire', KEYS[1], ARGV[1]); t = tonumber(ARGV[1]) end; " +
    "return {c, t}";
```

Look at the operational discipline around every one of these adapters:
- **Owner-Checked Lock Renewal & Release (`lines 79-111`):** `acquireLock` runs `SET lk owner PX ttl NX` (`Redis.setNxPx`). If `NX` returns `false`, it runs `renewScript` so the *same* `owner` can extend its own lease atomically without ever stealing another worker's lock. `releaseLock` runs `unlockScript` so a delayed worker whose lock expired 50ms ago can **never `DEL` the lock now held by Worker #2**!
- **Strict `isEvalUnsupported` Fallback (`lines 57-63`, `98-107`, `216-217`, `272-277`):** `pullRaw`, `releaseLock`, and `hit` fall back to multi-step commands *only* when `isEvalUnsupported(msg)` matches `"unknown command"`, `"not allowed"`, or `"noscript"` (restricted proxies where `EVAL` is disabled)—**never on socket timeouts or transient I/O errors**, where issuing a non-atomic `GET` + `DEL` could race!
- **Safe Scoped `Cache.clear()` (`lines 72-75`):** `clear()` is a deliberate no-op on Redis so calling `Cache.clear()` in one service never fires a catastrophic global `FLUSHDB` wiping sessions and rate limits across a shared Redis cluster.
- **Anti-Resurrection `runSessionStore` (`lines 145-153`):** `updateSession` uses `Redis.setPxXx` (`SET weft:sess:<id> <json> PX <ttl> XX`), ensuring a concurrent request finishing right after logout (`DEL`) sees `XX` fail (`false`) and never resurrects the destroyed session (Chapter 10).
- **Self-Healing, Fail-Open `runRateLimiter` (`lines 167-226`):** `hitScript` checks `if t < 0` on `PTTL` so even a key written without a TTL by an external tool self-heals on the next hit instead of blocking a user forever—and if Redis itself is unreachable (`case _ => ...`), `runRateLimiter` **fails open** (`allowed = true`) so a cache blip degrades rate limiting rather than taking down your entire site!

---

## 2. `Weft.Cache` Min-Heap Eviction & `Weft.Storage` Over `SafeFs`

### `Cache.flix`: `Abort`-Safe Lock Cleanup & Bounded Lazy Min-Heaps

Open [`src/Weft/Cache.flix`](../src/Weft/Cache.flix) (`831` lines). Alongside `Cache.runPure` (`lines 355-370`) and `Cache.runWithDb` (`lines 741-829`, Migration `1004` at `lines 714-728`, using single-statement `DELETE FROM _weft_cache WHERE key = ? RETURNING value, expires_at_ms` for `pullRaw` and conditional `INSERT INTO _weft_cache_locks ... ON CONFLICT(name) DO UPDATE ... WHERE _weft_cache_locks.expires_at_ms <= ? OR _weft_cache_locks.owner = ?` for atomic SQL lock steal/renewal!), look closely at two critical pieces of `Cache.flix`:

1. **Releasing Distributed Locks Across Both Algebraic `Abort` and JVM `Throwable` (`lines 174-221`):**
   ```flix
   def withLockResult(
       name: String, owner: String, ttlMs: Int64, f: Unit -> Result[e, a] \ ef
   ): Option[Result[e, a]] \ ef + {Cache, Clock} =
       if (tryLock(name, owner, ttlMs)) {
           let outcome = try {
               f()
           } catch {
               case ex: Throwable =>
                   let _ = unlock(name, owner);
                   rethrow(ex)
           };
           let _ = unlock(name, owner);
           Some(outcome)
       } else {
           None
       }

   pub def withLockOwnerAbort(name: String, owner: String, ttlMs: Int64, f: Unit -> a \ ef): Option[a] \ ef + {Cache, Clock, Abort} =
       match withLockResult(name, owner, ttlMs, () ->
           run {
               Ok(f())
           } with handler Abort {
               def abort(reason, _k) = Err(reason)
           }
       ) {
           case None              => None
           case Some(Ok(v))       => Some(v)
           case Some(Err(reason)) => Abort.abort(reason)
       }
   ```
   Remember Flix's unwinding physics (Chapter 2): performing an algebraic effect like `Abort.abort` unwinds continuation frames *without* throwing a Java `Throwable`, so a bare JVM `try / catch` does not intercept `Abort`! Intercepting `Abort` into `Err(reason)` *inside* `withLockResult` ensures `unlock(name, owner)` runs immediately before `Abort.abort(reason)` is re-raised—preventing an aborted `Scheduler.taskWithoutOverlapping` task from holding its distributed lock stuck until `ttlMs` expires!
2. **Single-Node `Cache.Memory` (`lines 46-55`, `374-707`):**
   - `getRaw` (`lines 550-564`) and `pullRaw` (`lines 584-594`, via atomic single-step `entries.remove(key)`) execute **completely lock-free** on `ConcurrentHashMap`.
   - `putRaw`, `pruneExpired`, `acquireLock`, and `releaseLock` coordinate through `writeLock: ReentrantLock` over two lazy `PriorityQueue` min-heaps (`entryHeap` and `lockHeap`, default `maxEntries = 100,000`). Overwriting an existing key simply pushes a new `(expirySortKey, key)` tuple without *O*(*N*) heap scanning: stale tuples are discarded lazily on `poll()` when `expirySortKey(curExpOpt) != expKey` (`lines 407-412`), and `compactEntryHeapLocked` / `compactLockHeapLocked` (`lines 419-439`, `493-513`) rebuild the heap in *O*(*N*) whenever tombstones exceed `max(128, maxEntries * 2 + 64)`.

### `Storage.flix`: Traversal Sanitization, Atomic Sibling Writes & Symlink Cycle Guards

Open [`src/Weft/Storage.flix`](../src/Weft/Storage.flix) (`711` lines). Every backend—`Storage.runPure` / `runRecording` (`lines 303-342`), `Storage.runInMemory` (`lines 355-367`), `Storage.runWithDir` (`lines 396-417`), and `S3Storage.runWithS3`—normalizes paths through `Storage.sanitizePath` (`lines 191-202`, stripping leading `/`s, rejecting empty paths, `"//"`, trailing `"/"`, backslashes, NUL bytes, and `.` / `..` segments via `SafeFs.sanitizeRelPath(true, stripped)`), infers `contentType` via `Mime.fromPath(clean)`, and bridges seamlessly into HTTP static serving with `ETag` / `304` support via `Storage.runStaticStore` (`lines 170-183`)!

In `Storage.runWithDir(rootDir, f)` (`lines 396-709`):
- Both buffered `writeLocalFile` (`lines 419-447`) and 16 KiB chunked `writeLocalStream` (`lines 539-620`, enforcing `maxBytes` before committing!) validate existing ancestor directories with `SafeFs.prepareWriteTarget` (`NOFOLLOW_LINKS` symlink-escape defense, Chapter 11), stream into a CSPRNG-named sibling temp file (`SafeFs.makeTempSibling(parentDir, "weft-put")` / `"weft-store"`), clean up the `.tmp` file on any exception or `maxBytes` overflow, and publish atomically via `SafeFs.atomicReplace(tmpPath, target)`.
- `walkLocal` (`lines 638-709`) checks `Files.isSymbolicLink(childPath)` *before* `child.isDirectory()`: it **never recurses into symlinked directories** (preventing both infinite directory symlink loops and escapes outside `root`), and includes symlinked regular files only when `childPath.toRealPath(linkOpts).startsWith(root)`.

---

## 3. Pure-Effect AWS SigV4 & Zero-Dep XML Pagination (`S3Storage.flix`)

Open [`src/Weft/S3Storage.flix`](../src/Weft/S3Storage.flix) (`623` lines) and read the signature of `runWithS3` (`line 88`):

```flix
pub def runWithS3(cfg: S3Config, f: Unit -> a \ ef): a \ (ef - Storage) + {HttpClient, Clock}
```

**`IO` does not appear in any function signature in `S3Storage`!** Provider constructors `S3Storage.aws` (`https://s3.${safeRegion}.amazonaws.com`), `S3Storage.r2` (`https://${safeAcct}.r2.cloudflarestorage.com`, `regionName = "auto"`), and `S3Storage.minio` (`lines 58-69`) sanitize host labels via `sanitizeHostLabel` (`lines 379-393`, keeping only `[A-Za-z0-9-]`) so a misconfigured `AWS_REGION` environment variable can never inject URL authorities or paths.

### Line-by-Line Inside AWS Signature Version 4 (`S3Storage.flix:242-487`)

AWS SigV4 rejects requests with a generic `403 SignatureDoesNotMatch` if even a single port number, tilde, header space, or query parameter is out of place. Trace the six exact steps inside `S3Storage.flix`:

1. **Virtual-Hosted vs. Path-Style & Default Port Stripping (`resolveEndpointAndPath`, `lines 428-458`):**
   - When `c#pathStyle == true` (default for R2, MinIO, and S3 regional endpoints), `effectiveHost = rawHost` and `rawUri = "/${uriEncodeSegment(c#bucket)}/${encodedKey}"`. When `withPathStyle(false, cfg)` is set (virtual-hosted style), `effectiveHost = "${c#bucket}.${rawHost}"` and `rawUri = "/${encodedKey}"`.
   - Look at lines `443-444`:
     ```flix
     let isDefaultPort = (scheme == "https" and port == 443) or (scheme == "http" and port == 80);
     let hostHeader = if (port > 0 and not isDefaultPort) "${effectiveHost}:${port}" else effectiveHost;
     ```
     HTTP clients omit `:443` on `https` and `:80` on `http` on the wire; signing `host:s3.us-east-1.amazonaws.com:443` fails immediately on AWS, whereas omitting `:9000` on local MinIO (`http://localhost:9000`) fails immediately on MinIO!
2. **RFC 3986 Segment Encoding (`uriEncodeSegment` & `encodeS3Path`, `lines 467-479`):**
   `Url.encode` uses `application/x-www-form-urlencoded` rules (`' ' -> '+'`, `'~' -> '%7E'`, `'*' -> '*'`). AWS SigV4 mandates strict RFC 3986 unreserved encoding: `'+' -> "%20"`, `'*' -> "%2A"`, and `"%7E" -> "~"`, applied per `/`-delimited key segment so object slashes remain unencoded in `canonicalUri`.
3. **Header Folding, Deduplication & Lexicographical Sorting (`canonicalizeHeaderValue` & `mergeSignHeaders`, `lines 395-426`):**
   Header names are trimmed and lowercased; values are trimmed, stripped of `\r` / `\n` / `\u0000`, and internal runs of `' '` or `'\t'` collapse to a single `' '`; duplicate header keys merge with `","` and sort ascending by key (`host`, `x-amz-content-sha256`, `x-amz-date`, plus `content-type` on `PUT` and `x-amz-security-token` when STS `sessionToken` is present).
4. **Canonical Query Sorting (`buildCanonicalQuery`, `lines 460-465`):**
   Encodes `(uriEncodeSegment(k), uriEncodeSegment(v))` first and sorts by the tuple `(encodedKey, encodedValue)` (`continuation-token=...&list-type=2&prefix=...`).
5. **The 4-Step HMAC-SHA256 Key Ladder & Request Signature (`deriveSigningKey` & `computeSigV4Signature`, `lines 350-374`):**
   ```flix
   def computeSigV4Signature(
       amzDate: String, scope: String, signingKey: Vector[Int8], method: Method,
       canonicalUri: String, canonicalQs: String, canonicalHeaders: String,
       signedHeaders: String, payloadHash: String
   ): String = {
       let canonicalRequest =
           "${method}\n${canonicalUri}\n${canonicalQs}\n${canonicalHeaders}\n${signedHeaders}\n${payloadHash}";
       let stringToSign =
           "AWS4-HMAC-SHA256\n${amzDate}\n${scope}\n${Crypto.sha256Hex(canonicalRequest)}";
       Crypto.hexEncode(hmacSha256Raw(signingKey, stringToSign))
   }

   def deriveSigningKey(secretKey: String, dateStamp: String, regionName: String, service: String): Vector[Int8] = {
       let kSecret = Body.utf8Bytes("AWS4${secretKey}");
       let kDate = hmacSha256Raw(kSecret, dateStamp);
       let kRegion = hmacSha256Raw(kDate, regionName);
       let kService = hmacSha256Raw(kRegion, service);
       hmacSha256Raw(kService, "aws4_request")
   }
   ```
6. **Presigned URLs with Traversal Validation & `[1, 604800]` Clamping (`presignUrlResult`, `lines 242-274`):**
   Read `presignUrlResult` (`S3Storage.flix:242-274`):

   ```flix
   pub def presignUrlResult(
       cfg: S3Config, method: Method, objectKey: String, expiresInSeconds: Int64, nowMs: Int64
   ): Result[String, String] = {
       let S3Config.S3Config(c) = cfg;
       let safeExp = Int64.min(604800i64, Int64.max(1i64, expiresInSeconds));
       match Storage.sanitizePath(objectKey) {
           case Err(msg) => Err(msg)
           case Ok(cleanKey) =>
               let (baseOrigin, hostHeader, canonicalUri) = resolveEndpointAndPath(cfg, Some(cleanKey));
               let (amzDate, scope, signingKey) = buildSigV4Context(cfg, nowMs);
               let baseParams =
                   ("X-Amz-Algorithm", "AWS4-HMAC-SHA256") :: ("X-Amz-Credential", "${c#accessKeyId}/${scope}") ::
                   ("X-Amz-Date", amzDate) :: ("X-Amz-Expires", "${safeExp}") :: ("X-Amz-SignedHeaders", "host") :: Nil;
               let allParams = match c#sessionToken {
                   case Some(tok) => ("X-Amz-Security-Token", tok) :: baseParams
                   case None      => baseParams
               };
               let canonicalQs = buildCanonicalQuery(allParams);
               let signature = computeSigV4Signature(
                   amzDate, scope, signingKey, method, canonicalUri, canonicalQs,
                   "host:${hostHeader}\n", "host", "UNSIGNED-PAYLOAD"
               );
               Ok("${baseOrigin}${canonicalUri}?${canonicalQs}&X-Amz-Signature=${signature}")
       }
   }
   ```

   Notice three subtle invariants: `Storage.sanitizePath(objectKey)` rejects `"../../secret-bucket/keys"` before `resolveEndpointAndPath` ever builds the URI; `safeExp` clamps `expiresInSeconds` to `[1, 604800]` (AWS S3's hard 7-day SigV4 maximum); and `X-Amz-Signature` is appended *after* `computeSigV4Signature` signs `canonicalQs` over `"UNSIGNED-PAYLOAD"` (because a signature cannot sign itself, whereas temporary IAM/STS `X-Amz-Security-Token` *must* be inside `canonicalQs`!).

### Zero-Dependency `ListObjectsV2` XML Extractor & Continuation Loop (`lines 170-204`, `503-615`)

Rather than pulling in `javax.xml` DOM parsers (with their notorious XXE external-entity footguns!), `parseListObjectsV2PageXml` (`S3Storage.flix:506-547`) extracts `<Contents>` items and pagination tokens directly:

```flix
def parseListObjectsV2PageXml(xml: String): (List[StoredFile], Option[String]) = {
    def extractTag(tag: String, chunk: String): Option[String] = {
        let open = "<${tag}>";
        let close = "</${tag}>";
        match String.indexOfLeft({substr = open}, chunk) {
            case None => None
            case Some(s) =>
                let after = String.sliceRight({start = s + String.length(open)}, chunk);
                match String.indexOfLeft({substr = close}, after) {
                    case None    => None
                    case Some(e) => Some(unescapeXml(String.sliceLeft({end = e}, after)))
                }
        }
    };
    def loop(rest: String, acc: List[StoredFile]): List[StoredFile] =
        match String.indexOfLeft({substr = "<Contents>"}, rest) {
            case None => List.sortBy(Storage.filePath, acc)
            case Some(startIdx) =>
                let afterStart = String.sliceRight({start = startIdx + 10}, rest);
                match String.indexOfLeft({substr = "</Contents>"}, afterStart) {
                    case None => List.sortBy(Storage.filePath, acc)
                    case Some(endIdx) =>
                        let block = String.sliceLeft({end = endIdx}, afterStart);
                        let tail = String.sliceRight({start = endIdx + 11}, afterStart);
                        let nextAcc = match extractTag("Key", block) {
                            case None => acc
                            case Some(k) =>
                                let sz = Option.flatMap(Int64.fromString, extractTag("Size", block))
                                    |> Option.getWithDefault(0i64);
                                Storage.makeStoredFile(k, sz, Mime.fromPath(k), 0i64) :: acc
                        };
                        loop(tail, nextAcc)
                }
        };
    let items = loop(xml, Nil);
    let isTruncated = match extractTag("IsTruncated", xml) {
        case Some(v) => String.toLowerCase(String.trim(v)) == "true"
        case None    => false
    };
    let nextTokOpt = if (isTruncated) extractTag("NextContinuationToken", xml) else None;
    (items, nextTokOpt)
}
```

Every extracted tag passes through `unescapeXml` (`lines 549-555`), which decodes decimal and hexadecimal numeric character references (`&#38;`, `&#x26;` via `unescapeNumericXmlEntities`, `lines 557-615`, enforcing valid Unicode `0 < cp <= 0x10FFFF`) followed by `&lt;`, `&gt;`, `&quot;`, `&apos;`, and **`&amp;` last** (`line 555`, so `&amp;lt;` decodes once to literal `"&lt;"`, never double-unescaping to `"<"`!). And notice `nextTokOpt` is gated on `isTruncated == true`: even if a custom S3-compatible server echoes an empty or stale `<NextContinuationToken>` on the final page, `rawList` (`lines 170-204`) stops immediately when `<IsTruncated>` is `"false"` and enforces a 1,000-page ceiling (`1,000,000` objects) against broken upstream pagination loops.

---

## 4. `Weft.HttpClient`: Direct-Style Fan-Out, SSRF Guards & `cancelUnawaited`

Open [`src/Weft/HttpClient.flix`](../src/Weft/HttpClient.flix) (`755` lines). Notice how `eff HttpClient` (`lines 57-61`) and `PendingResponse` (`lines 71-74`) express concurrent intra-request fan-out (`HttpClient.sendAll`, `getAll`, `await2`, `await3`, `awaitAllOrBadGateway`) without polluting route signatures with `IO` or `CompletableFuture`:

```flix
pub eff HttpClient {
    def send(req: ClientRequest): Result[String, ClientResponse]
    def sendAsync(req: ClientRequest): PendingResponse
    def await(pending: PendingResponse): Result[String, ClientResponse]
}

pub enum PendingResponse {
    case Ready(Result[String, ClientResponse])
    case InFlight(CompletableFuture[JHttpResponse[InputStream]], AtomicBoolean, Int64)
}
```

Under `HttpClient.runMock` or `HttpClient.runRecording` (`lines 375-412`), `sendAsync` evaluates `PendingResponse.Ready(responder(req))` deterministically in memory; under `HttpClient.runWithJdkClient` (`lines 507-571`), `sendAsync` dispatches non-blocking NIO I/O via JDK 21's `java.net.http.HttpClient.sendAsync` and returns `PendingResponse.InFlight(cf, cFlag, maxBytes)`.

Look closely at three production defenses in `HttpClient.flix`:

1. **SSRF & Header-Leak Prevention (`followRedirects = false`, `lines 423-436`, `481-482`):**
   `defaultJdkConfig()` configures `HttpClient.Redirect.NEVER`. Automatic 3xx redirects are a classic SSRF bypass (a user-supplied public webhook URL responds `302 Found` → `Location: http://169.254.169.254/latest/meta-data/...`) and risk forwarding `Authorization` headers across origins. Callers opt in explicitly via `HttpClient.withFollowRedirects(true, cfg)` only when desired.
2. **Dual `16 MiB` Response Cap (`readBoundedStream` & `fromJdkResponse`, `lines 620-665`):**
   Checks `Content-Length > maxBytes` (`16,777,216` bytes default) *before* reading body bytes (closing `inStream` immediately on rejection), and then reads chunked/unlabeled streams in 8 KiB blocks inside `readBoundedStream`, aborting the instant `nextTotal > maxBytes` and guaranteeing `inStream.close()` in every normal and error exit path.
3. **The Completed-But-Unawaited `CompletableFuture` Socket-Leak Fix (`cancelUnawaited`, `lines 510-538`):**

```mermaid
sequenceDiagram
    participant Route as "Handler (sendAllOrBadGateway)"
    participant Track as "runWithJdkClient (tracked map)"

    Route->>Track: "sendAsync(req1), sendAsync(req2), sendAsync(req3)"
    Note over Track: "t=3ms: cf2 completes 200 OK (unread InputStream sitting inside cf2!)"
    Note over Track: "t=5ms: await(req1) fails -> raises HttpError(502 Bad Gateway)!"
    Note over Route: "Unwinds out of runWithJdkClient WITHOUT awaiting cf2 or cf3!"
    Track->>Track: "cancelUnawaited() runs on scope exit:"
    Note over Track: "cf3 (!cf.isDone()) -> cFlag.set(true); cf3.cancel(true)"
    Note over Track: "cf2 (cf.isDone() == true!) -> cf2.cancel(true) would be a NO-OP!"
    Note over Track: "Extracts cf2.getNow(null).body().close() -> returns socket to pool!"
```

Read lines `510-538` verbatim:

```flix
def cancelUnawaited(): Unit \ IO = {
    let iter = tracked.entrySet().iterator();
    def loop(): Unit \ IO =
        if (iter.hasNext()) {
            let e = iter.next();
            let cfObj = e.getKey();
            let cFlag = e.getValue();
            let cf: CompletableFuture[JHttpResponse[InputStream]] =
                unchecked_cast(cfObj as CompletableFuture[JHttpResponse[InputStream]]);
            try {
                if (not cf.isDone()) {
                    cFlag.set(true);
                    let _ = cf.cancel(true);
                    ()
                } else if (not cf.isCancelled() and not cf.isCompletedExceptionally()) {
                    let resp = cf.getNow(unchecked_cast(null as JHttpResponse[InputStream]));
                    if (not Objects.isNull(resp)) {
                        let bodyStream = resp.body();
                        if (not Objects.isNull(bodyStream)) bodyStream.close() else ()
                    } else ()
                } else ()
            } catch {
                case _: Exception => ()
            };
            loop()
        } else ();
    loop();
    tracked.clear()
};
```

> [!WARNING]
> **Maintainer Landmine: Never Remove Either `tracked.remove` (`line 557`) or `bodyStream.close()` (`line 528`)!**
> 1. When `HttpClient.await(pending)` *is* called normally, line `557` immediately removes `cf` from `tracked`—so a long-lived `runWithJdkClient` scope executing 100,000 sequential `sendAsync`/`await` calls retains *O*(in-flight) futures rather than leaking `CompletableFuture` references forever!
> 2. When a scope exits early (via algebraic `HttpError` unwinding or a thrown `Throwable`) while `cf2` remains unawaited in `tracked`: if `cf2` already received response headers 2ms earlier (`JBodyHandlers.ofInputStream()`), `cf2.isDone()` is `true`—meaning `cf2.cancel(true)` does **nothing**, while JDK's HTTP/1.1 connection pool (or HTTP/2 stream window) holds the socket checked out waiting for `resp.body().close()`! That `else if` branch closes the unread `InputStream` and returns the connection cleanly to the pool.

---

## 5. Header-Injection-Proof `Email`/`Mailer` & Accumulating `Env` Config

### `Email.flix`, `Mailer.flix`, and `MailError.flix`

Open [`src/Weft/Email.flix`](../src/Weft/Email.flix) (`lines 119-229`) and [`src/Weft/Mailer.flix`](../src/Weft/Mailer.flix) (`lines 49-218`):

- **CRLF/NUL Header-Injection Defense at Every Boundary (`Email.validate`, `Email.flix:119-171`):** Rejects empty recipient lists, blank addresses, and any `\r`, `\n`, or `\u0000` across `sender`, `to`, `cc`, `bcc`, `replyTo`, `subject`, and custom `Headers` keys/values. Notice `Email.fromJson` (`lines 203-229`) *also* runs `validate(...)`, so even a corrupted or manually edited `_weft_jobs` JSON payload cannot smuggle injected headers into a background mail worker!
- **PII-Redacting Dev Logger & Truncated API Errors (`Mailer.flix:129-218`):**
  - `Mailer.runLogging` (`lines 129-149`) validates the email and logs `[Mail #log-1] From: ... | To: ... | Subject: ... | Body: [redacted: text=142 chars, html=890 chars]`—deliberately redacting body text so magic links, OTP codes, and password-reset URLs never leak into centralized log aggregators!
  - `Mailer.runWithHttpApi` (and `Mailer.runWithResend`, `lines 167-218`) pre-validates that `endpoint` starts with `https://` or `http://` with no control characters or spaces, posts `encode(email)` with `HttpClient.withBearer(apiKey)`, extracts `"id"` (defaulting to `"http-ok"`), and runs non-2xx upstream response bodies through `sanitizeUpstreamErrorBody` (`lines 153-160`, stripping `\r`/`\n` and truncating at `160` chars) so verbose HTML 502 error pages from an upstream proxy never flood logs or `_weft_jobs.last_error`.
- **Transactional Outbox Integration (`Mailer.queue` & `Mailer.registerJobHandler`, `lines 49-79`):**
  Calling `Mailer.queue(email)` inside `Db.transactionHttp` dispatches job kind `"weft.mail.send"` atomically alongside your domain SQL writes (Chapter 15). On the worker side, look at `Mailer.registerJobHandler` (`Mailer.flix:68-79`):
  ```flix
  pub def registerJobHandler(reg: Registry[ef]): Registry[ef + {Mailer, JobError}] =
      JobWorker.register(jobKind(), job -> {
          match Email.fromJson(Job.payload(job)) {
              case Err(errMsg) =>
                  JobError.fail("Invalid queued email payload: ${errMsg}")
              case Ok(email) =>
                  MailError.runToJobError(() -> {
                      let _ = send(email);
                      ()
                  })
          }
      }, reg)
  ```
  `MailError.runToJobError` (`MailError.flix:37-42`) translates any upstream `MailError.fail(msg)` into `JobError.fail(msg)`, giving queued transactional emails automatic exponential-backoff retries and dead-letter visibility in `Weft.Admin.Ops`!

### Quote-Aware `.env` Parsing & `Validate` Accumulation (`Env.flix`)

Open [`src/Weft/Env.flix`](../src/Weft/Env.flix) (`lines 30-247`) and examine two sharp pieces of startup engineering:

1. **Multi-Variable Startup Error Accumulation (`Env.require` & `Env.requireInt`, `lines 64-86`):**
   ```flix
   pub def require(name: String): String \ {Sys.Env, Validate} =
       match getNonEmpty(name) {
           case Some(v) => v
           case None =>
               Validate.addError(name, "Missing required environment variable '${name}'");
               ""
       }
   ```
   Because `Env.require` and `Env.requireInt` emit into `Weft.Validate` (returning dummy `""` / `0` and *continuing* rather than short-circuiting!), wrapping your config record constructor in `Validate.toResult` reports **every** missing or malformed environment variable (`DATABASE_URL`, `SESSION_SECRET`, `REDIS_URL`, `PORT`) in a single startup diagnostic instead of playing whack-a-mole across four failed container deploys! (Optional flags use `getOrDefault`, `getIntOrDefault`, `getInt64OrDefault`, and `getBoolOrDefault` accepting `"true"/"1"/"yes"/"on"` and `"false"/"0"/"no"/"off"` at `lines 30-56`.)
2. **The Three Quoting Modes & Whitespace-Guarded `#` Comments (`parseDotEnv`, `unquoteDotEnv`, `stripInlineComment`, `lines 92-114`, `180-247`):**
   Look closely at `unquoteDotEnv` and `stripInlineComment` (`lines 180-247`):
   - `parseDotEnv` trims lines, skips blanks and leading `#` comments, strips optional `"export "` prefixes (`export PORT=8080`), splits on the *first* `"="` (`String.indexOfLeft`), and passes `rawV` to `unquoteDotEnv`.
   - **Double-quoted `"..."` (`lines 186-216`):** Unescapes `\n`, `\r`, `\t`, `\"`, and `\\` (great for multi-line PEM keys in `.env`!) up to the closing unescaped `"`, cleanly ignoring any `# inline comment` after the closing quote.
   - **Single-quoted `'...'` (`lines 217-222`):** Preserves characters literally (no backslash escaping) up to the closing `'`.
   - **Unquoted values (`stripInlineComment`, `lines 229-247`):**
     ```flix
     def stripInlineComment(rawV: String): String = {
         let len = String.length(rawV);
         def findComment(i: Int32): Option[Int32] =
             if (i >= len) None
             else {
                 let c = String.charAt(i, rawV);
                 if (c == '#' and i > 0) {
                     let prev = String.charAt(i - 1, rawV);
                     if (prev == ' ' or prev == '\t') Some(i)
                     else findComment(i + 1)
                 } else {
                     findComment(i + 1)
                 }
             };
         match findComment(0) {
             case Some(idx) => String.trim(String.sliceLeft({end = idx}, rawV))
             case None      => String.trim(rawV)
         }
     }
     ```
     Notice `if (prev == ' ' or prev == '\t')`! If a `.env` parser naively split unquoted values on any `#`, then `DB_PASS=p@ss#99` or `WEBHOOK_URL=https://example.com/hook#frag` would be silently truncated to `p@ss`! Requiring preceding whitespace before `#` strips `PORT=8080 # web port` while keeping `DB_PASS=p@ss#99` intact. Finally, `Env.runWithSystemAndDefaults(defaults, f)` (`lines 151-176`) intercepts `Sys.Env.getVar` to check live OS environment variables first and fall back to `defaults` (`Map.unionWithKey((_, _, sysV) -> sysV, defaults, Sys.Env.getEnv())` on `getEnv`) so container/Kubernetes environment overrides always take precedence over local `.env` files—while `Env.runWithMap` (`lines 121-140`) discharges all 15 `Sys.Env` operations purely in memory for zero-`IO` tests!

---

## 6. Mainstream SDK Comparison & Maintainer Landmines

### Mainstream Comparison: Heavy Cloud SDKs vs. Weft's Effect-Native Wire Drivers

| Driver Layer | Typical JVM / Node / Python Stack | Transitive Footprint & Testing Pain | **Weft Zero-Dep Driver (`src/Weft/`)** |
|---|---|---|---|
| **Redis Client & Distributed Locks** | Lettuce / Jedis + Redisson (Netty, Reactor, Commons Pool2) | ~15–25 MiB of jars; mocking Lua locks or testing RESP corruption requires Testcontainers | **`Redis` + `Protocol` + `Adapters` (`1,262` lines total): 5-bound RESP2, `"HTTPS"` SAN TLS, Lua locks/rate-limits** |
| **Object Storage & Presigned URLs** | `software.amazon.awssdk:s3` / `boto3` / `@aws-sdk/client-s3` | 40+ jars / ~35 MiB; requires LocalStack or brittle HTTP mocks to test uploads & XML pagination | **`Storage` + `S3Storage` (`1,334` lines): zero-`IO` `{HttpClient, Clock}` SigV4, `<1ms` pure `runRecording` tests!** |
| **Outbound HTTP & Concurrent Fan-Out** | OkHttp / Apache HttpClient5 / `axios` + `Promise.all` | Separate connection pools; early `Promise.all` failure leaves sibling streams unread unless wired manually | **`HttpClient` (`755` lines) on JDK 21 NIO: `Redirect.NEVER` SSRF default, 16 MiB cap, `cancelUnawaited` stream cleanup** |
| **Transactional Email** | Spring Mail / Nodemailer / provider-specific SDK jars | Separate sync vs. async APIs; dev mode often leaks reset tokens into stdout logs | **`Email` + `Mailer` + `MailError` (`508` lines): CRLF validation on send & JSON job decode, body-redacting `runLogging`, 1-line outbox queue** |
| **Startup Config & `.env`** | `dotenv-java` + Spring `@Value` fail-on-first-missing-key | Crashes one missing env var at a time across slow container restarts | **`Env` (`249` lines) over `Sys.Env` + `Weft.Validate`: reports all missing/invalid vars in one boot check** |

### Maintainer Landmines Checklist

1. **Never remove `params.setEndpointIdentificationAlgorithm("HTTPS")` in `Redis.configureTlsSocket` (`Redis.flix:558`):** Raw `javax.net.ssl.SSLSocket` disables hostname verification by default; deleting this single line silently opens `rediss://` connections to trivial active MITM attacks.
2. **Never broaden `isEvalUnsupported` in `Redis/Adapters.flix` (`lines 272-277`) to trigger on timeouts or I/O errors:** Falling back from atomic Lua `unlockScript` to two-step `GET` + `DEL` during a latency spike re-introduces the exact lock-stealing race Lua exists to prevent!
3. **Never sort `S3Storage` query parameters *before* percent-encoding (`S3Storage.flix:460-465`) or move `&amp;` ahead of `&lt;` in `unescapeXml` (`line 555`):** AWS SigV4 canonical query strings sort by *RFC 3986 encoded* byte order, and unescaping `&amp;` before `&lt;` creates a double-unescape bug (`&amp;lt;` → `&lt;` → `<`).
4. **Never delete the `cf.isDone()` `bodyStream.close()` branch in `HttpClient.cancelUnawaited` (`HttpClient.flix:524-530`):** Completed-but-unawaited `BodyHandlers.ofInputStream()` futures ignore `cf.cancel(true)` and permanently leak pooled sockets until their `InputStream` is closed.

Now we enter **Part V (Chapters 17–20)**—the summit of Weft's architecture: `\ Assert` living behavior specifications, `bridgePureApp`'s virtual-thread effect bridge, `<2ms` real PostgreSQL rollback clusters, existential-free `Weft.Admin` closure erasure, zero-touch `Tracing` and bounded `Metrics`, `bin/weft`, and your complete solo-maintainer playbook.

---

[← Previous: Chapter 15](15-transactional-outbox-workers-and-scheduler.md) · [Table of Contents](README.md) · [Next: Chapter 17 →](17-living-behaviors-pure-bridge-and-contract-fuzz.md)
