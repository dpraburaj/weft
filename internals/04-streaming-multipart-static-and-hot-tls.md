[← Previous: Chapter 03](03-inside-weft-server.md) · [Table of Contents](README.md) · [Next: Chapter 05 →](05-realtime-websockets-pubsub-and-sse.md)

*Part I · Bedrock · Chapter 04*

# Streaming Files, Multipart Boundaries, Byte Ranges & Hot-Reloading TLS

> *Small JSON payloads forgive sloppy memory models. A 500 MiB video stream, a 10,000-part multipart bomb, a 10 KiB `.gz` archive expanding to 4 GiB, or a Certbot renewal firing mid-TLS-handshake will expose every shortcut in minutes.*

Once core HTTP/1.1 and HTTP/2 framing works, four real-world edge workloads immediately test a framework's discipline:
1. **Large uploads**—accepting multi-hundred-megabyte files without buffering them in heap, without letting `/uploads/../api/login` spoof prefix routing, and without leaking orphaned `.tmp` files on disk when a client disconnects or breaches a quota.
2. **Binary `multipart/form-data` forms**—parsing mixed text inputs and binary PNG/PDF uploads in guaranteed *O*(*N* + *M*) linear time without corrupting raw bytes through UTF-8 strings or falling over on part-flooding attacks.
3. **Static assets, HTTP byte ranges, and compression**—serving zero-byte `304 Not Modified` cache hits, seeking into multi-gigabyte `<video>` files via `206 Partial Content` in *O*(1) RAM, negotiating RFC 9110 `Accept-Encoding` `q`-values, weakening strong `ETag`s after gzip so CDNs never corrupt byte ranges, and blocking decompression bombs.
4. **Zero-downtime TLS**—loading Let's Encrypt PEM certificates (`-----BEGIN RSA PRIVATE KEY-----` PKCS#1 as well as PKCS#8 RSA, ECDSA, and Ed25519) without `keytool` or BouncyCastle, and hot-reloading renewed certificates on disk without breaking in-flight JSSE handshakes.

Let's open [`RequestStream.flix`](../src/Weft/RequestStream.flix), [`StreamWriter.flix`](../src/Weft/StreamWriter.flix), [`Multipart.flix`](../src/Weft/Multipart.flix), [`StaticFiles.flix`](../src/Weft/StaticFiles.flix), [`StaticStore.flix`](../src/Weft/StaticStore.flix), [`ByteRange.flix`](../src/Weft/ByteRange.flix), [`Compression.flix`](../src/Weft/Compression.flix), [`TlsConfig.flix`](../src/Weft/TlsConfig.flix), [`Internal/SafeFs.flix`](../src/Weft/Internal/SafeFs.flix), and [`Internal/TlsLoader.flix`](../src/Weft/Internal/TlsLoader.flix) and inspect every mechanism verbatim.

---

## 1. Zero-Buffer Uploads, Path-Spoof Hardening & `.tmp` Cleanup (`RequestStream.flix`)

By default, `Server.flix` buffers incoming request bodies up to `ServerConfig.maxBodyBytes` (`10 MiB`) into `Request.body` so JSON and URL-encoded form codecs can decode them purely. What if `/uploads` needs to stream a 250 MiB dataset directly to disk in 16 KiB chunks—with **zero 250 MiB heap allocation**—while keeping `/api/*` buffered normally?

Look at `Server.startStreaming` ([`src/Weft/Server.flix:151-165`](../src/Weft/Server.flix)):

```flix
pub def startStreaming(
    cfg: ServerConfig,
    streamPrefixes: List[String],
    app: App[{RequestStream, IO}]
): Result[String, ServerHandle] \ IO = {
    let maxBytes64 = Int32.toInt64(ServerConfig.maxBodyBytes(cfg));
    startInternal(cfg, streamPrefixes, WebSocket.empty(), (req, streamOpt) ->
        match streamOpt {
            case Some(inStream) =>
                RequestStream.runFromInputStream(inStream, maxBytes64, () -> app(req))
            case None =>
                RequestStream.runFromBytes(Request.bodyBytes(req), () -> app(req))
        }
    )
}
```

Notice how ergonomic that dual-branch dispatch is: routes matching `streamPrefixes` skip `readBoundedChannel` (`streamOpt == Some(inStream)`) and read directly from Undertow's blocking `InputStream`, while non-matching routes buffer normally into `Request` *and* still have `RequestStream` discharged via `RequestStream.runFromBytes` (`RequestStream.flix:170-189`) so the entire `App[{RequestStream, IO}]` typechecks uniformly!

Now examine the **three sharp edge cases** hardened across `Server.flix`, `RequestStream.flix`, and `SafeFs.flix`:

### 1. Defeating Prefix-Spoofing Traversals (`normalizeStreamPath` & `matchesStreamPrefix`)

Suppose a server tested `String.startsWith({prefix = "/uploads"}, rawPath)` on the raw request URI. Two bugs would bite immediately:
- A client sending percent-encoded `/%75ploads/dataset.tar` (`%75` = `'u'`) would *miss* `startsWith("/uploads")` at the server gate and hit `readBoundedChannel`, while `Router` later percent-decodes `%75` and routes to `/uploads`!
- Worse, an attacker sending `/uploads/../api/login` would **pass** `startsWith("/uploads")`—tricking `Server` into leaving `Request.body` as `Body.Empty`—while dot-segment normalization routes the request to `/api/login` with a mysteriously empty body! And a sloppy prefix check on `"/up"` would falsely match `"/uploads"`.

Look at `Server.normalizeStreamPath` and `Server.matchesStreamPrefix` ([`src/Weft/Server.flix:463-486`](../src/Weft/Server.flix)):

```flix
pub def normalizeStreamPath(rawPath: String): String = {
    let decodedSegs = Url.splitPath(rawPath);
    let resolved = List.foldLeft((stack, seg) ->
        if (seg == "." or String.isEmpty(seg)) stack
        else if (seg == "..") match stack { case _ :: rest => rest case Nil => Nil }
        else seg :: stack
    , Nil, decodedSegs) |> List.reverse;
    match resolved {
        case Nil => "/"
        case xs  => "/" + String.intercalate("/", xs)
    }
}

pub def matchesStreamPrefix(prefixes: List[String], rawPath: String): Bool = {
    let normPath = normalizeStreamPath(rawPath);
    List.exists(p -> {
        let trimmed = String.trim(p);
        if (trimmed == "*" or trimmed == "/") true
        else {
            let clean = Url.normalizePath(trimmed);
            normPath == clean or String.startsWith({prefix = "${clean}/"}, normPath)
        }
    }, prefixes)
}
```

`Url.splitPath` percent-decodes every segment first (`%75` → `'u'`), the `List.foldLeft` stack resolves `.` and `..` identically to RFC 3986 dot-segment removal, and `matchesStreamPrefix` requires either exact equality (`normPath == clean`) or a slash boundary (`"${clean}/"`).

### 2. Bounded Buffers, Sticky `eofRef` & Timeout Interruption (`runFromInputStream`)

Open [`src/Weft/RequestStream.flix`](../src/Weft/RequestStream.flix) (`lines 196-243`) and read `runFromInputStream`:

```flix
pub def runFromInputStream(
    stream: InputStream,
    maxBytes: Int64,
    f: Unit -> a \ ef
): a \ (ef - RequestStream) + IO =
    region rc {
        let totalReadRef = Ref.fresh(rc, 0i64);
        let eofRef = Ref.fresh(rc, false);
        run {
            f()
        } with handler RequestStream {
            def readChunkResult(reqSize, k) = {
                let res = if (Ref.get(eofRef))
                    Ok(None)
                else {
                    let bufSize = Int32.min(65536, Int32.max(1, reqSize));
                    let buf = Array.repeat(rc, bufSize, 0i8);
                    let readRes = try {
                        Ok(stream.read(buf, 0, bufSize))
                    } catch {
                        case ex: Exception =>
                            let raw = ex.getMessage();
                            Err(if (Objects.isNull(raw)) "Stream read error" else raw)
                    };
                    match readRes {
                        case Err(msg) =>
                            Ref.put(true, eofRef);
                            Err((Status.badRequest(), "Failed reading request body stream: ${msg}"))
                        case Ok(n) if n < 0 =>
                            Ref.put(true, eofRef);
                            Ok(None)
                        case Ok(n) =>
                            let nextTotal = Ref.get(totalReadRef) + Int32.toInt64(n);
                            if (maxBytes > 0i64 and nextTotal > maxBytes) {
                                Ref.put(true, eofRef);
                                Err((Status.payloadTooLarge(), "Request body stream exceeds maximum allowed size of ${maxBytes} bytes"))
                            } else {
                                Ref.put(nextTotal, totalReadRef);
                                let chunk = if (n == bufSize) Array.toVector(buf)
                                            else Array.toVector(Array.slice(rc, start = 0, end = n, buf));
                                Ok(Some(chunk))
                            }
                    }
                };
                k(res)
            }
        }
    }
```

Three subtle defensive details are working together here:
- **Clamping `bufSize` to `[1, 65536]` (`line 211`):** Even if a caller passes `RequestStream.readChunk(500_000_000)`, `runFromInputStream` caps each region allocation at **64 KiB**, preventing single-call heap spikes.
- **Sticky `eofRef` (`lines 203, 208, 222, 225, 230`):** The instant `stream.read` hits EOF (`n < 0`), throws an `IOException` (including when `Server.processExchange`'s `closeStreamOnTimeout` closes `inStream` on a `504` handler timeout!), or exceeds `maxBytes` (`totalReadRef`), `eofRef` latches `true` so subsequent calls never touch a broken or closed `InputStream`.
- **Resuming `k(Err(...))` instead of raising `HttpError` (Golden Law #2):** Look at `RequestStream.copyToLocalFile` (`RequestStream.flix:87-166`):

```mermaid
sequenceDiagram
    participant Route as copyToLocalFile
    participant SafeFs as SafeFs (.weft-upload-*.tmp)
    participant Stream as RequestStream.runFromInputStream

    Route->>SafeFs: prepareWriteTarget (checks ancestor symlinks BEFORE mkdirs!)
    Route->>SafeFs: makeTempSibling (O_CREAT|O_EXCL .weft-upload-*.tmp)
    loop 16 KiB chunks
        Route->>Stream: readChunkResult(16384)
        alt Cumulative bytes <= maxBytes
            Stream-->>Route: k(Ok(Some(chunk)))
            Route->>SafeFs: writeVectorToStream(chunk, fos)
        else Quota breached or socket IOException!
            Stream-->>Route: k(Err((413 Payload Too Large, "..."))) [RESUMES k!]
            Route->>SafeFs: closeAndCleanup() -> fos.close() + safeDelete(.tmp)!
            Route->>Route: NOW raises HttpError.raise(st, msg) cleanly!
        end
    end
    Route->>SafeFs: fos.flush() + fos.close() + atomicReplace(.tmp -> target)
```

If `runFromInputStream` had called `HttpError.payloadTooLarge(...)` directly inside its outer handler (which is installed in `Server.startStreaming`, *outside* `app`!), raising `HttpError` would abandon the continuation `k`, jumping straight out of `copyToLocalFile` and **leaking 50 MiB `.weft-upload-*.tmp` files on disk on every failed upload**! Because `readChunkResult` resumes `k(Err((st, msg)))`, `copyToLocalFile` catches the `Err`, executes `closeAndCleanup()` (`fos.close()` + `SafeFs.safeDelete(tmpPath)`), and *then* raises `HttpError.raise(st, msg)` (or `StorageError.raise(Kind.IoError, msg)` on disk-full errors!).

> [!TIP]
> **Notice `SafeFs.prepareWriteTarget`'s Ancestor-Symlink Pre-Check (`SafeFs.flix:150-206`)**
> Before `copyToLocalFile` creates a single directory, `SafeFs.prepareWriteTarget` runs `existingAncestorOk(parent)` (`SafeFs.flix:168-177`), walking upward with `LinkOption.NOFOLLOW_LINKS` to the deepest already-existing directory and verifying `toRealPath().startsWith(root)` **before** calling `Files.createDirectories(parent)`. Without that pre-check, if `uploads/tenantA` were a symlink pointing to `/etc`, calling `Files.createDirectories("uploads/tenantA/sub")` would create `/etc/sub` on the host filesystem *before* a post-hoc `toRealPath` check rejected the write!

And on the *outbound* side, [`src/Weft/StreamWriter.flix`](../src/Weft/StreamWriter.flix) (`lines 1-94`) wraps two simple `IO` closures (`writeBytes = Vector[Int8] -> Unit \ IO` and `flush = Unit -> Unit \ IO`) inside `enum StreamWriter`, driving chunked file downloads, live SSE (`StreamWriter.sendSse`, `sendSseComment`), and zero-socket `Body.collectBytes` test assertions through one uniform sink.

---

## 2. Linear-Time Binary RFC 7578 `Multipart` Parsing (`Multipart.flix`)

When a browser submits `<form enctype="multipart/form-data">` containing text inputs alongside a PNG image or PDF, two bugs destroy naive multipart parsers:
1. **UTF-8 String Corruption:** Converting the raw HTTP body to a `String` before splitting on `"--" + boundary` replaces every non-UTF-8 byte sequence (`0xFF`, `0x80..0xFE`) in a PNG/JPEG with the 3-byte replacement character `U+FFFD` (`0xEF 0xBF 0xBD`), corrupting every binary upload!
2. **Quadratic CPU DoS & Part-Flooding:** A naive nested-loop byte search over a 10 MiB payload filled with `------...` near-matching a 70-byte boundary takes *O*(*N* × *M*) = 700 million byte comparisons per request, while 250,000 tiny 40-byte empty parts exhaust heap and CPU maps.

Open [`src/Weft/Multipart.flix`](../src/Weft/Multipart.flix) (`547` lines) and trace the four components that make `Multipart.parse` 100% pure, binary-exact, and linear-time:

### 1. Knuth-Morris-Pratt (`indexOfBytes`) in `region rc` (`Multipart.flix:314-357`)

```flix
def indexOfBytes(needle: Vector[Int8], haystack: Vector[Int8], startIdx: Int32): Option[Int32] = {
    let nLen = Vector.length(needle);
    let hLen = Vector.length(haystack);
    if (nLen == 0)
        if (startIdx >= 0 and startIdx <= hLen) Some(startIdx) else None
    else if (startIdx < 0 or startIdx + nLen > hLen) None
    else if (nLen == 1) {
        let target = Vector.get(0, needle);
        def scanOne(i: Int32): Option[Int32] =
            if (i >= hLen) None
            else if (Vector.get(i, haystack) == target) Some(i)
            else scanOne(i + 1);
        scanOne(startIdx)
    } else region rc {
        // Build KMP longest-proper-prefix-suffix (LPS) table in O(M)
        let lps = Array.repeat(rc, nLen, 0);
        def buildLps(i: Int32, prevLen: Int32): Unit \ {Read[rc], Write[rc]} =
            if (i >= nLen) ()
            else if (Vector.get(i, needle) == Vector.get(prevLen, needle)) {
                let nextLen = prevLen + 1;
                Array.put(nextLen, i, lps);
                buildLps(i + 1, nextLen)
            } else if (prevLen > 0) buildLps(i, Array.get(prevLen - 1, lps))
            else { Array.put(0, i, lps); buildLps(i + 1, 0) };
        buildLps(1, 0);
        def kmpScan(i: Int32, j: Int32): Option[Int32] \ Read[rc] =
            if (i >= hLen) None
            else if (Vector.get(i, haystack) == Vector.get(j, needle)) {
                if (j + 1 == nLen) Some(i - j)
                else kmpScan(i + 1, j + 1)
            } else if (j > 0) {
                kmpScan(i, Array.get(j - 1, lps))
            } else {
                kmpScan(i + 1, 0)
            };
        kmpScan(startIdx, 0)
    }
}
```

Look how clean region-imperative Flix is here: `buildLps` precomputes the KMP failure table (`lps: Array[Int32, rc]`) in at most `2 * M` steps, and `kmpScan` **never backs up the haystack cursor `i`**—guaranteeing strict *O*(*N* + *M*) worst-case time against adversarial inputs while remaining 100% pure outside `region rc`!

### 2. Line-Anchored Boundaries & Single-CRLF Trimming (`lines 359-435`)

What if an uploaded binary file happens by sheer coincidence to contain the byte sequence `--boundary` in the middle of a compressed stream without a line break? `findBoundaryAt` (`lines 375-394`) accepts a candidate index `idx` **only** when both anchors hold:
- `isValidBoundaryStart(rawBody, idx, allowStartOfBody)` (`lines 359-361`): `idx == 0` (allowed only for the very first opening boundary!) or the preceding byte `Vector.get(idx - 1, rawBody)` is `10i8` (`'\n'`).
- `isValidBoundaryEnd(rawBody, idx + delimLen, totalLen)` (`lines 363-373`): immediately followed either by the RFC 7578 closing `--` marker (`45i8, 45i8` plus EOF or LWSP/CR/LF) or by optional linear whitespace (`' '` / `'\t'`) and a line break (`\r\n` or `\n`, checked by `skipLwspAndLineBreak` at `lines 396-412`).

And once the next boundary `nextDelimIdx` is located, look at `trimPrecedingLineBreak` (`lines 427-435`):

```flix
def trimPrecedingLineBreak(bs: Vector[Int8], bodyStart: Int32, delimIdx: Int32): Int32 =
    if (delimIdx >= bodyStart + 2 and
        Vector.get(delimIdx - 2, bs) == 13i8 and
        Vector.get(delimIdx - 1, bs) == 10i8)
        delimIdx - 2
    else if (delimIdx >= bodyStart + 1 and Vector.get(delimIdx - 1, bs) == 10i8)
        delimIdx - 1
    else
        delimIdx
```

In RFC 7578, the CRLF immediately before `--boundary` belongs to the *boundary delimiter*, NOT to the part payload! Checking `delimIdx >= bodyStart + 2` and stripping **at most one** `\r\n` (or `\n`) guarantees two things: it never underflows into the part's headers on an empty `0`-byte file upload (`delimIdx == bodyStart + 2`), and if a user's `<textarea>` genuinely ends with two trailing newlines (`"hello\n\n\r\n--boundary"`), only the delimiter `\r\n` is stripped while `"hello\n\n"` is preserved intact!

### 3. Part-Flooding Cap & Quoted `Content-Disposition` State Machine (`lines 156-245, 437-534`)

Inside `parseWithMaxParts` (`lines 169-245`), `partCount >= safeMaxParts` (`defaultMaxParts() = 1000`) rejects part-flooding bombs immediately. For each valid part, `findHeaderEnd` locates the earliest `\r\n\r\n` (`a + 4`) or `\n\n` (`b + 2`), `parsePartHeaders` folds header lines into `Headers`, and `parseContentDisposition` runs `splitBySemicolonOutsideQuotes` (`lines 466-489`)—a 5-argument tail-recursive character scanner tracking `(inQuotes: Bool, escaped: Bool)` so a filename containing a semicolon or escaped quote (`filename="report;final\"v2\".pdf"`) splits and unescapes (`unescapeQuoted`, `lines 519-534`) without breaking parameter parsing! Text parts (`filename` absent) decode `Body.utf8String(payloadBytes)`; file parts (`filename` present) slice `Vector.slice({start = bodyStart}, {end = bodyEnd}, rawBody)` with zero byte alteration.

---

## 3. Dual-Mode `StaticFiles`, 64-Bit FNV-1a vs. Weak ETags & `ByteRange` (`206`)

Open [`src/Weft/StaticFiles.flix`](../src/Weft/StaticFiles.flix) (`412` lines) and [`src/Weft/StaticStore.flix`](../src/Weft/StaticStore.flix) (`85` lines). Notice Weft provides **two complementary static-serving engines** sharing one unified HTTP conditional/range negotiation core (`serveResolvedAsset`, `StaticFiles.flix:248-296`):

### 1. Strong 64-Bit FNV-1a ETags in Pure `StaticStore` (`StaticFiles.flix:134-185`)

When serving embedded assets or running pure zero-IO tests (`StaticFiles.routes(prefix, cfg)` + `StaticStore.runPureWith` / `StaticStore.runWithDir`), `StaticFiles.fileFromBytes` computes a deterministic **strong ETag** (`"\"${len}-${hex}\""`) over the asset bytes using 64-bit FNV-1a:

```flix
def fnv1a64(bs: Vector[Int8]): Int64 = {
    let offsetBasis = -3750763034362895579i64; // 0xcbf29ce484222325
    let prime = 1099511628211i64;             // 0x100000001b3
    let len = Vector.length(bs);
    def loop(i: Int32, h: Int64): Int64 =
        if (i >= len) h
        else {
            let b = Int64.bitwiseAnd(Int8.toInt64(Vector.get(i, bs)), 255i64);
            let next = Int64.bitwiseXor(h, b) * prime;
            loop(i + 1, next)
        };
    loop(0, offsetBasis)
}
```

Look closely at those two numbers and that bitmask:
- The standard unsigned 64-bit FNV-1a offset basis `0xcbf29ce484222325` has bit 63 set (`>= 2⁶³`), so in Flix's signed two's-complement `Int64` literal notation it is written **`-3750763034362895579i64`** (`0xcbf29ce484222325 - 2⁶⁴`), while the FNV prime `0x100000001b3` fits positively as **`1099511628211i64`**. Because two's-complement 64-bit multiplication (`*`) and `bitwiseXor` produce the exact same 64 bits for signed and unsigned integers, `toHex64` (shifting right via unsigned `Int64.logicalRightShift` from bit `60` down to `0`) produces standard 16-hex-character FNV-1a64 digests!
- Crucially, `Int64.bitwiseAnd(Int8.toInt64(Vector.get(i, bs)), 255i64)` masks off sign extension when widening a negative `Int8` (`-128i8..-1i8`) to `Int64`—without `255i64`, every byte `>= 0x80` would flip the top 56 bits of `h` on every XOR!

### 2. Zero-Byte `304` Weak Stat ETags & Seek-Based `FileChannel` `206` Streaming (`serveFileStream`)

For multi-hundred-megabyte videos, PDFs, or release tarballs on disk, hashing every byte before answering a request would defeat streaming. Look at `StaticFiles.routesFromDir` → `serveFileStream` (`StaticFiles.flix:194-246`):

1. **Traversal, symlink & dotfile quarantine:** `sanitizePath(enableDotfiles(cfg), rawRelPath)` (`SafeFs.sanitizeRelPath`) rejects `\`, `\u0000`, `.` / `..`, and any segment starting with `.` (blocking `/.env`, `/.git/config`, `/.DS_Store` by default since `defaultConfig()` sets `enableDotfiles = false`). Then `resolveSafeDiskFile` (`lines 298-311`, falling back cleanly to `indexFile = Some("index.html")` on directory paths) verifies `toRealPath().startsWith(root)` so symlinks pointing outside `rootDir` return `404`.
2. **Metadata-only weak ETag & zero-read `304`:** Reads *only* `BasicFileAttributes` (`attrs.size()` and `attrs.lastModifiedTime().toMillis()`) and formats weak ETag `"W/\"${byteLen}-${mtimeMs}\""`. Inside `serveResolvedAsset` (`lines 256-264`), `etagMatches(inm, etagVal)` (`lines 371-378`, stripping `"W/"` on both sides per RFC 9110 §8.8.3.2 weak comparison and supporting `"*"` or comma-separated ETag lists!) returns `304 Not Modified` (plus `ETag` and `Cache-Control: public, max-age=3600`) **without opening the file or reading a single byte from disk!**
3. **64-bit RFC 9110 `ByteRange.parse` ([`src/Weft/ByteRange.flix:21-77`](../src/Weft/ByteRange.flix)) & `SafeFs.streamFileSlice` ([`src/Weft/Internal/SafeFs.flix:269-310`](../src/Weft/Internal/SafeFs.flix)):**
   When an HTML5 `<video>` player scrubs to `Range: bytes=104857600-`, `ByteRange.parse(rangeHdr, totalLen)` separates three exact RFC 9110 §14.1.2 cases:
   - **`Satisfiable(startPos, endPos)`:** Handles suffix ranges (`bytes=-500` → last 500 bytes, clamped to `totalLength`), open ranges (`bytes=104857600-` → `start..totalLength - 1`), and closed ranges (`bytes=0-1048575`, clamping `endReq >= totalLength` to `totalLength - 1` so Safari's 1 MiB `<video>` probe on a 40 KiB clip succeeds!). `serveResolvedAsset` sets `206 Partial Content`, `Content-Range: bytes start-end/total`, `Accept-Ranges: bytes`, `Last-Modified`, and `Content-Length: ${sliceLen}` (which `Router.toApp`'s `HEAD` fallback preserves verbatim on `HEAD` requests!).
   - **`Unsatisfiable`:** Returned when `totalLength <= 0i64`, `bytes=-0`, or `start >= totalLength` → `416 Range Not Satisfiable` with `Content-Range: bytes */${totalLength}` (and `Last-Modified` suppressed on `416` at `line 286`).
   - **`Ignored`:** Non-`bytes=` units, multi-range `,` headers, or syntactically reversed `bytes=100-50` (`endReq < start`) fall back per RFC 9110 §14.2 to `200 OK` full streaming.

Look inside `SafeFs.streamFileSlice` (`SafeFs.flix:269-310`) when `Body.Stream` executes:

```flix
let ch = FileChannel.open(filePath, opts);
try {
    let actualSize = ch.size();
    if (startOffset < 0i64 or startOffset + length > actualSize) {
        throw new IOException("File truncated before streaming (expected ${startOffset + length} bytes, found ${actualSize})")
    } else ();
    let _ = ch.position(startOffset);
    let chunkBuf: Array[Int8, rc] = Array.repeat(rc, 16384, 0i8);
    let bb = ByteBuffer.wrap(chunkBuf);
    def loop(remaining: Int64): Unit \ {Read[rc], Write[rc], IO} =
        if (remaining <= 0i64) ()
        else {
            let toRead = if (remaining > 16384i64) 16384 else Int64.clampToInt32(min = 1, max = 16384, remaining);
            let _ = bb.clear();
            let _ = bb.limit(toRead);
            let n = ch.read(bb);
            if (n <= 0)
                throw new IOException("Unexpected EOF while streaming file slice (${remaining} bytes remaining)")
            else {
                let slice = if (n == 16384) Array.toVector(chunkBuf)
                            else Array.toVector(Array.slice(rc, start = 0, end = n, chunkBuf));
                StreamWriter.writeBytes(slice, writer);
                loop(remaining - Int32.toInt64(n))
            }
        };
    loop(length);
    ch.close()
} ...
```

Notice how `streamFileSlice` interlocks with `Server.writeResponse` from Chapter 03! If another process truncates the file on disk *after* `serveFileStream` sent `Content-Length: ${sliceLen}` headers, `streamFileSlice` detects `actualSize < startOffset + length` (or `n <= 0` mid-read) and throws `IOException`, causing `Server.writeResponse` to call `exchange.getConnection().close()` instead of leaving the client waiting or caching truncated bytes!

---

## 4. `Weft.Compression`: RFC 9110 `q`-Values, ETag Weakening & 64 MiB Bomb Defense

Open [`src/Weft/Compression.flix`](../src/Weft/Compression.flix) (`373` lines). Three subtle details separate a spec-compliant HTTP compression engine from naive middleware wrappers:

### 1. RFC 9110 `Accept-Encoding` `q`-Value & `*` Wildcard Scoring (`lines 212-228, 333-371`)

Look at `parseAcceptEncoding`, `extractQ`, `encodingQuality`, and `negotiateEncoding`:
- `parseAcceptEncoding` splits comma-separated tokens (`"br;q=1.0, gzip;q=0.8, *;q=0.1"`), lowercases each coding name, and parses `;q=<float>` via `extractQ`—defaulting omitted `q` to `1.0f64` and clamping malformed, negative, `> 1.0f64`, `NaN`, or `Infinite` values to **`0.0f64`**.
- `encodingQuality(name, parsed)` (`lines 363-371`) checks `Map.get(name, parsed)` *first*, falling back to `Map.get("*", parsed)` **only when `name` was not explicitly mentioned**! Thus `Accept-Encoding: gzip;q=0, *;q=0.8` correctly yields `0.0f64` for `"gzip"` (respecting the client's explicit `q=0` opt-out!) and selects `"deflate"` at `0.8f64`. When both `"gzip"` and `"deflate"` have equal positive quality (`gzipQ >= deflateQ`), `"gzip"` wins.

### 2. Why `Compression.middlewareWith` Weakens Strong `ETag`s (`lines 261-329`)

Read lines `292-329` of `src/Weft/Compression.flix`:

```flix
pub def middlewareWith(cfg: Config, app: App[ef]): App[ef] = req -> {
    let res = app(req);
    let code = Status.code(Response.status(res));
    let skipStatus = Request.method(req) == Method.Head or code == 204 or code == 206 or code == 304;
    let hasContentRange = Option.nonEmpty(Response.header("Content-Range", res));
    let alreadyEncoded = Option.nonEmpty(Response.header("Content-Encoding", res));
    if (skipStatus or hasContentRange or alreadyEncoded or hasNoTransform(res) or Response.isStream(res))
        res
    else if (not isCompressibleContentType(Response.header("Content-Type", res)))
        res
    else {
        let minB = minBytes(cfg);
        if (not Body.meetsMinBytes(minB, Response.bodyValue(res)))
            res
        else {
            match negotiateEncoding(cfg, Request.header("Accept-Encoding", req)) {
                case None =>
                    Response.appendVary("Accept-Encoding", res)
                case Some(enc) =>
                    let rawBytes = Response.bodyBytes(res);
                    let rawLen = Vector.length(rawBytes);
                    let compressed = if (enc == "gzip") gzip(rawBytes) else deflate(rawBytes);
                    if (Vector.length(compressed) >= rawLen)
                        Response.appendVary("Accept-Encoding", res)
                    else {
                        let r1 = res
                            |> Response.withBytes(compressed)
                            |> Response.withHeader("Content-Encoding", enc)
                            |> Response.appendVary("Accept-Encoding");
                        match Response.header("ETag", r1) {
                            case Some(et) => Response.withHeader("ETag", weakenEtag(et), r1)
                            case None     => r1
                        }
                    }
            }
        }
    }
}
```

Every guard in that pipeline prevents a real production incident:
- **Never compress `206 Partial Content`, `Content-Range`, `Cache-Control: no-transform` (`hasNoTransform`), or `Body.Stream` (SSE):** Gzipping a `206` byte slice invalidates its `Content-Range` byte offsets, and gzipping `text/event-stream` traps real-time SSE frames inside `Deflater`'s 32 KiB sliding window!
- **Always append `Vary: Accept-Encoding` even when `negotiateEncoding` returns `None` or `compressed >= rawLen`:** Once a response is *eligible* for compression (`isCompressibleContentType` and `meetsMinBytes(256)`), different clients will receive different representations depending on `Accept-Encoding`. Emitting `Vary: Accept-Encoding` on the uncompressed response too prevents Cloudflare/Fastly/nginx from caching the uncompressed response without keying on `Accept-Encoding` (or vice versa)!
- **Strong-to-Weak `ETag` conversion (`weakenEtag`, `lines 261-267`):** Suppose `StaticFiles.routes` produced a **strong** FNV-1a64 ETag `"\"4096-8a1f...\""` on `app.js`, and `Compression.middleware` gzips those 4,096 bytes down to 1,180 bytes. Under RFC 9110 §8.8.3, a **strong** ETag guarantees **octet-for-octet identity**—which reverse proxies and `If-Range` download resumers rely on to splice byte ranges! Leaving `"\"4096-8a1f...\""` strong on the 1,180-byte gzipped payload violates RFC 9110 and causes proxies to splice compressed and uncompressed byte slices together. Converting `"\"4096-8a1f...\""` to **`"W/\"4096-8a1f...\""`** tells caches that the payload is semantically equivalent for `If-None-Match` (`304 Not Modified` still hits!), while forbidding byte-range splicing across representations!

### 3. Overflow-Safe 64 MiB Decompression Bomb Defense (`readStreamBounded`, `lines 96-116`)

When decompressing inbound gzip/deflate payloads via `Compression.gunzip` or `Compression.inflate`, a 10 KiB `.gz` bomb of zeroes expands to 10 GiB in RAM. `readStreamBounded` reads `GZIPInputStream` / `InflaterInputStream` in 8 KiB chunks with `cap = defaultMaxDecompressedBytes()` (`64 MiB`) and checks **`else if (n > cap - total)`**—using subtraction `cap - total` rather than `total + n > cap` so `Int32` addition can never overflow negatively even if a caller passes `maxBytes = Int32.maxValue()`!

---

## 5. Zero-`keytool` ASN.1 DER Wrapping & Generation-Pinned Hot TLS (`TlsLoader.flix`)

Open [`src/Weft/TlsConfig.flix`](../src/Weft/TlsConfig.flix) (`132` lines) and [`src/Weft/Internal/TlsLoader.flix`](../src/Weft/Internal/TlsLoader.flix) (`549` lines). Configuring HTTPS directly on a JVM server used to mean fighting `openssl pkcs12` + `keytool`, failing on standard Let's Encrypt `-----BEGIN RSA PRIVATE KEY-----` (PKCS#1) files, and bouncing the process every 60 days when Certbot renewed certificates.

Let's trace the four mechanisms in `TlsLoader.flix` that eliminate every one of those pain points using zero external crypto jars.

### 1. Byte-by-Byte Trace of `derEncodeLength` & `wrapPkcs1RsaInPkcs8` (`TlsLoader.flix:484-519`)

JDK's `KeyFactory` (`PKCS8EncodedKeySpec`) parses unencrypted PKCS#8 (`-----BEGIN PRIVATE KEY-----`) out of the box across `"RSA" :: "EC" :: "EdDSA" :: Nil` (`decodePkcs8PrivateKey`, `lines 465-478`), while `parsePemPrivateKey` (`lines 433-463`) explicitly catches `ENCRYPTED PRIVATE KEY` blocks with a clear diagnostic.

What about classic PKCS#1 RSA keys (`-----BEGIN RSA PRIVATE KEY-----`)? Under RFC 5208, a PKCS#8 RSA `PrivateKeyInfo` structure is literally an ASN.1 DER `SEQUENCE` wrapping a 3-byte version (`0`), a 15-byte `rsaEncryption` OID `AlgorithmIdentifier`, and an `OCTET STRING` whose payload is **the exact unmodified PKCS#1 DER bytes**! Look at `wrapPkcs1RsaInPkcs8` and `derEncodeLength` (`TlsLoader.flix:484-519`):

```flix
def wrapPkcs1RsaInPkcs8(pkcs1: Array[Int8, Global]): Array[Int8, Global] \ IO = {
    let pkcs1Vec = unsafe Read[Global] as IO { Array.toVector(pkcs1) };
    let pkcs1Len = Vector.length(pkcs1Vec);
    // OCTET STRING wrapping pkcs1
    let octHeader = Vector.append(Vector#{0x04i8}, derEncodeLength(pkcs1Len));
    let octBody = Vector.append(octHeader, pkcs1Vec);
    // Version (INTEGER 0) + AlgorithmIdentifier (rsaEncryption OID 1.2.840.113549.1.1.1 + NULL)
    let prefix = Vector#{
        0x02i8, 0x01i8, 0x00i8,
        0x30i8, 0x0di8,
        0x06i8, 0x09i8, 0x2ai8, -122i8, 0x48i8, -122i8, -9i8, 0x0di8, 0x01i8, 0x01i8, 0x01i8,
        0x05i8, 0x00i8
    };
    let inner = Vector.append(prefix, octBody);
    let outerHeader = Vector.append(Vector#{0x30i8}, derEncodeLength(Vector.length(inner)));
    unsafe Write[Global] as IO { Vector.toArray(Global, Vector.append(outerHeader, inner)) }
}

def derEncodeLength(len: Int32): Vector[Int8] =
    if (len < 128)
        Vector#{toSignedByte(len)}
    else if (len < 256)
        Vector#{-127i8, toSignedByte(len)}
    else if (len < 65536)
        Vector#{
            -126i8,
            toSignedByte(Int32.logicalRightShift({ dist = 8 }, len)),
            toSignedByte(Int32.bitwiseAnd(len, 255))
        }
    else
        Vector#{
            -125i8,
            toSignedByte(Int32.logicalRightShift({ dist = 16 }, len)),
            toSignedByte(Int32.bitwiseAnd(Int32.logicalRightShift({ dist = 8 }, len), 255)),
            toSignedByte(Int32.bitwiseAnd(len, 255))
        }
```

Verify every single byte of that ASN.1 DER envelope so you never have to treat it as magic:
- **ITU-T X.690 DER Length (`derEncodeLength`):** Lengths `0..127` use 1-byte short form (`0x00..0x7F`). Lengths `>= 128` use definite long form `0x80 | numLengthBytes` followed by big-endian length octets:
  - `128..255` (1 byte): `0x81` → signed `Int8` **`-127i8`** (`129 - 256`)
  - `256..65535` (2 bytes, e.g. a 1,192-byte RSA-2048 key): `0x82` → signed `Int8` **`-126i8`** (`130 - 256`)
  - `65536..16777215` (3 bytes): `0x83` → signed `Int8` **`-125i8`** (`131 - 256`).
- **The 18-byte `prefix`:**
  - `0x02, 0x01, 0x00`: Tag `INTEGER` (`0x02`), length `1`, value `0` (PKCS#8 `v1`).
  - `0x30, 0x0d`: Tag `SEQUENCE` (`0x30`), length `13` (`0x0d`) for `AlgorithmIdentifier`.
  - `0x06, 0x09, ...`: Tag `OBJECT IDENTIFIER` (`0x06`), length `9`, encoding OID **`1.2.840.113549.1.1.1`** (`rsaEncryption`): first octet `40*1 + 2 = 42` (`0x2a`); `840 = 6*128 + 72` in base-128 VLQ with continuation bit `0x80` → `0x86` (**`-122i8`**), `0x48`; `113549 = 6*16384 + 119*128 + 13` → `0x86` (**`-122i8`**), `0xf7` (**`-9i8`**), `0x0d`; trailing `.1.1.1` → `0x01, 0x01, 0x01`.
  - `0x05, 0x00`: Tag `NULL` (`0x05`), length `0` (required by RFC 3279 for `rsaEncryption`).
- **`octHeader` + `outerHeader`:** Wraps `pkcs1Vec` in `OCTET STRING` (`0x04i8`), prepends `prefix`, and wraps the whole structure in outer `SEQUENCE` (`0x30i8`).

### 2. Fullchain PEM Splitting & Split-Write Keypair Verification (`lines 323-431, 527-547`)

In `parsePemCertificates` (`lines 413-431`), `extractPemBlocks("CERTIFICATE", pem)` (`lines 527-547`) loops through **all** `-----BEGIN CERTIFICATE-----` ... `-----END CERTIFICATE-----` blocks in `fullchain.pem` in order (`leaf :: intermediate :: Nil`), decoding each via `Base64.getMimeDecoder()` (which ignores `\r\n` line wraps) into an `X.509` `Certificate[]` chain.

Next, before building the in-memory `PKCS12` `KeyStore`, `loadPemX509KeyManager` (`lines 357-388`) runs **`verifyCertificateMatchesKey(firstCert, privKey)`** (`lines 323-355`):
- Selects `"SHA256withRSA"`, `"SHA256withECDSA"` (for `"EC"` / `"ECDSA"`), `"Ed25519"`, `"Ed448"`, or `"EdDSA"` based on `privKey.getAlgorithm()`.
- Signs the 22-byte probe `"weft-tls-keypair-check"` with `privKey` and verifies the signature against the leaf certificate's `cert.getPublicKey()`.
- Why is this essential for hot reload? When Certbot or Kubernetes renews TLS files on disk, `fullchain.pem` is often overwritten a few milliseconds *before* `privkey.pem`! If a handshake triggers a reload check in that split-write window, `verifyCertificateMatchesKey` immediately catches the public/private mismatch, returns `Err("PEM certificate public key does not match private key")`, logs a warning to `weft.tls`, and **keeps serving traffic seamlessly on the previous verified generation** until `privkey.pem` finishes writing!

### 3. SHA-256 `filesStamp` & The 4-Generation `kmByGen` Alias Window (`lines 131-291`)

```mermaid
sequenceDiagram
    participant JSSE as JSSE SSLEngine (Handshake #1)
    participant KM as Reloading X509ExtendedKeyManager
    participant Disk as SHA-256 filesStamp (Non-Blocking tryLock)

    JSSE->>KM: 1. chooseEngineServerAlias("RSA", ...)
    KM->>Disk: nanoTime >= checkInterval -> tryLock() -> Gen 7
    KM-->>JSSE: Returns "__weft_gen_7__:weft"
    Note over Disk: Concurrent thread sees new SHA-256 filesStamp -> loads Gen 8!
    Note over KM: kmByGen retains Gen 5, 6, 7, 8 (prunes <= nextGen - 4)
    JSSE->>KM: 2. getCertificateChain("__weft_gen_7__:weft")
    KM-->>JSSE: resolveAlias -> Gen 7 Certificate Chain!
    JSSE->>KM: 3. getPrivateKey("__weft_gen_7__:weft")
    KM-->>JSSE: resolveAlias -> Gen 7 PrivateKey! (Zero mismatch!)
```

Look at the three concurrency mechanisms inside `makeReloadingKeyManager` (`TlsLoader.flix:131-291`) when `TlsConfig.withAutoReload(checkIntervalMs, cfg)` (clamped `>= 50ms` at `TlsConfig.flix:82`) is active:
1. **SHA-256 content stamping (`filesStamp`, `lines 274-291`):** Filesystem `mtime` often has coarse 1-second (or HFS+/ext4 jiffy) resolution, meaning two fast writes within the same tick—or an atomic symlink flip onto a file with an older timestamp—can fool `mtime`-only checks! `filesStamp` hashes each file's actual bytes (`"${Array.length(bytes)}:${sha256Hex}"` joined with `"|"`, falling back to `"${f.lastModified()}:${f.length()}"` only if unreadable).
2. **Zero handshake stalls (`lastCheckNanosRef` + `reloadLock.tryLock()`, `lines 150-156`):** Between interval ticks (`(nowNanos - prevNanos) < checkIntervalNanos`), `maybeReload()` does **one `AtomicLong.get()` and zero disk I/O**. When the interval expires, **only the single thread winning `reloadLock.tryLock()`** hashes disk files—the other 999 concurrent TLS handshakes skip straight past `tryLock()` without blocking for a single microsecond!
3. **Generation-pinned alias strings (`__weft_gen_${gen}__:${rawAlias}`, `lines 213-229`) + 4-generation window (`lines 170-174`):** During a TLS 1.3 handshake, JSSE calls `chooseEngineServerAlias` first, then calls `getCertificateChain(alias)` and `getPrivateKey(alias)` separately! Tagging the generation ID directly inside the returned alias string (`"__weft_gen_7__:weft"`) and retaining the 4 most recent generations in `kmByGen` (`let pruneBefore = nextGen - 4i64`) guarantees that `resolveAlias` always hands JSSE a matching `(CertChain, PrivateKey)` pair from the exact same generation, while pruning older generations so `kmByGen` never leaks memory over years of renewals!

---

## 6. Mainstream Comparison & Maintainer Field Notes

| Capability | Express + `multer` / `compression` (Node) | Spring Boot / Tomcat | Axum + `tower-http` + `rustls` | **Weft (`RequestStream`, `Multipart`, `StaticFiles`, `TlsLoader`)** |
|---|---|---|---|---|
| **Large Upload Quota Abort** | `multer` writes temp dir; error paths frequently leak orphan temp files unless wired manually | Servlet `MultipartConfigElement` disk temp files; container-specific error hooks | Async `BodyStream` chunks; RAII `Drop` guards need sync unlink care | **`RequestStream.readChunkResult` resumes `k(Err)` so `copyToLocalFile` unlinks `.tmp` before raising `HttpError`** |
| **Binary Multipart Search** | `busboy` streaming Boyer-Moore/byte scanner (C++/JS) | Commons FileUpload / Tomcat stream buffer | `multer-rs` async byte stream | **Pure `Vector[Int8]` KMP (`indexOfBytes` *O*(*N* + *M*)) + `1000`-part flood cap + single-CRLF trim** |
| **Static `304`, `206` & Gzip ETags** | `serve-static` + `compression` | `ResourceHttpRequestHandler` + container gzip | `ServeDir` + `CompressionLayer` | **Pure `StaticStore` (64-bit FNV-1a strong ETag) + zero-read `stat` `304` & `FileChannel` `206` + automatic `W/` ETag weakening** |
| **Decompression Bomb Guard** | `zlib.gunzipSync` OOMs unless `maxOutputLength` explicitly passed | Manual `GZIPInputStream` loops often omit output caps | `async-compression` requires explicit `.take(cap)` wrapper | **`Compression.gunzip` / `inflate` enforce an overflow-safe `64 MiB` 8 KiB-chunked ceiling out of the box** |
| **PEM & Hot TLS Reload** | Manual `fs.watch` + `setSecureContext` (racy on split Certbot writes) | Spring Boot 3.1+ `SslBundle` reloader | `rustls-pemfile` + custom `ResolvesServerCert` | **26-byte ASN.1 DER PKCS#1 wrapper + live signature keypair probe + `__weft_gen_N__` 4-gen alias pinning** |

### Solo Maintainer Debugging Notes
- **Reproducing split-write TLS rotations in unit tests:** Open [`test/TestP0ProductionSafety.flix`](../test/TestP0ProductionSafety.flix) (`line 513`, `testLivePemTlsAndHotCertificateReload`) and [`test/TestHighFindingsBatch1.flix`](../test/TestHighFindingsBatch1.flix) (`line 446`, `testTlsHotReloadPinsCertAndKeyGenerationPerHandshake`). They write PEM pairs to a temporary folder, overwrite `fullchain.pem` *alone* (verifying the server rejects the mismatched pair and continues serving the old cert with zero failed handshakes!), then overwrite `privkey.pem` and verify seamless rotation to the new cert!
- **Adding Brotli or Zstandard in the future:** Standard JDK 21 ships `java.util.zip` (`gzip` and `deflate`) without native Brotli/Zstd codecs, and Golden Law #3 keeps `flix.toml` free of native JNI jars. If a future JDK adds pure `java.util.zip` Zstandard support, wire it into `Compression.negotiateEncoding` with the exact same `readStreamBounded` 64 MiB decompression cap, `weakenEtag` transform, and `Vary: Accept-Encoding` header discipline.

In Chapter 05, we finish Part I by looking at persistent real-time connections: how `UndertowWs`, `PubSub`, and `SseEvent` handle full-duplex WebSockets and server-push streams on virtual threads without event races or off-heap memory leaks.

---

[← Previous: Chapter 03](03-inside-weft-server.md) · [Table of Contents](README.md) · [Next: Chapter 05 →](05-realtime-websockets-pubsub-and-sse.md)
