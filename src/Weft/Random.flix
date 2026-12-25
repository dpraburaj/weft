pub mod Weft.Random {
    use Weft.Crypto
    use Weft.Random

    import java.security.SecureRandom

    ///
    /// Algebraic effect for cryptographically secure random byte generation.
    ///
    /// Production code handles this with `Random.runWithSecure(sr)` / `Random.runWithSecureRandom` (`IO`);
    /// tests handle it purely and deterministically with `Random.runDeterministic`
    /// or `Random.runFixedSequence` (zero `IO`).
    ///
    pub eff Random {
        def nextBytes(count: Int32): Vector[Int8]
    }

    ///
    /// Generates a lowercase hexadecimal token from `numBytes` random bytes
    /// (length `2 * numBytes`).
    ///
    pub def tokenHex(numBytes: Int32): String \ Random =
        Crypto.hexEncode(Random.nextBytes(numBytes))

    ///
    /// Generates a URL-safe unpadded Base64 token from `numBytes` random bytes.
    /// Ideal for session IDs, CSRF tokens, and password-reset tokens.
    ///
    pub def tokenBase64Url(numBytes: Int32): String \ Random =
        Crypto.base64UrlEncode(Random.nextBytes(numBytes))

    ///
    /// Generates an RFC 4122 Version 4 UUID string from 16 random bytes.
    ///
    pub def uuidV4(): String \ Random = {
        let raw = Random.nextBytes(16);
        let b6 = Int8.bitwiseOr(Int8.bitwiseAnd(Vector.get(6, raw), 15i8), 64i8);   // version 4
        let b8 = Int8.bitwiseOr(Int8.bitwiseAnd(Vector.get(8, raw), 63i8), -128i8); // variant 10xx
        let hex = Crypto.hexEncode(
            Vector.mapWithIndex((i, b) -> if (i == 6) b6 else if (i == 8) b8 else b, raw)
        );
        let p1 = String.slice({start = 0}, {end = 8}, hex);
        let p2 = String.slice({start = 8}, {end = 12}, hex);
        let p3 = String.slice({start = 12}, {end = 16}, hex);
        let p4 = String.slice({start = 16}, {end = 20}, hex);
        let p5 = String.slice({start = 20}, {end = 32}, hex);
        "${p1}-${p2}-${p3}-${p4}-${p5}"
    }

    // --- Handlers ---

    ///
    /// Allocates a reusable thread-safe `SecureRandom` instance once at server startup
    /// for use with `Random.runWithSecure`.
    ///
    pub def makeSecure(): SecureRandom \ IO =
        new SecureRandom()

    ///
    /// Production handler backed by a shared `SecureRandom` instance (avoids per-request allocation).
    ///
    pub def runWithSecure(sr: SecureRandom, f: Unit -> a \ ef): a \ (ef - Random) + IO =
        run {
            f()
        } with handler Random {
            def nextBytes(count, k) =
                if (count <= 0)
                    k(Vector.empty())
                else {
                    let bs = region rc {
                        let arr = Array.repeat(rc, count, 0i8);
                        sr.nextBytes(arr);
                        Array.toVector(arr)
                    };
                    k(bs)
                }
        }

    ///
    /// Production handler backed by a fresh `java.security.SecureRandom`.
    /// For high-throughput servers, prefer `let sr = Random.makeSecure();` + `Random.runWithSecure(sr)`.
    ///
    pub def runWithSecureRandom(f: Unit -> a \ ef): a \ (ef - Random) + IO =
        runWithSecure(new SecureRandom(), f)

    ///
    /// 100% pure deterministic handler backed by a local region SplitMix64 PRNG.
    /// Ideal for reproducible unit tests (NOT for cryptographic production use).
    ///
    pub def runDeterministic(seed: Int64, f: Unit -> a \ ef): a \ (ef - Random) =
        region rc {
            let state = Ref.fresh(rc, seed);
            run {
                f()
            } with handler Random {
                def nextBytes(count, k) =
                    if (count <= 0)
                        k(Vector.empty())
                    else {
                        let bs = generateSplitMixBytes(count, state);
                        k(bs)
                    }
            }
        }

    ///
    /// 100% pure handler returning predetermined byte vectors in order, falling back to
    /// deterministic bytes once the sequence is exhausted.
    ///
    pub def runFixedSequence(chunks: List[Vector[Int8]], f: Unit -> a \ ef): a \ (ef - Random) =
        region rc {
            let queue = Ref.fresh(rc, chunks);
            let fallbackState = Ref.fresh(rc, 42i64);
            run {
                f()
            } with handler Random {
                def nextBytes(count, k) = {
                    let safeCount = Int32.max(0, count);
                    match Ref.get(queue) {
                        case next :: rest =>
                            Ref.put(rest, queue);
                            let nLen = Vector.length(next);
                            let sized = if (nLen == safeCount)
                                next
                            else if (nLen > safeCount)
                                Vector.slice(start = 0, end = safeCount, next)
                            else
                                Vector.append(next, generateSplitMixBytes(safeCount - nLen, fallbackState));
                            k(sized)
                        case Nil =>
                            k(generateSplitMixBytes(safeCount, fallbackState))
                    }
                }
            }
        }

    // --- Internal Helpers ---

    def nextSplitMix64(state: Ref[Int64, r]): Int64 \ {Read[r], Write[r]} = {
        let s = Ref.get(state) + -7046029254386353131i64; // 0x9e3779b97f4a7c15
        Ref.put(s, state);
        let z1 = Int64.bitwiseXor(s, Int64.logicalRightShift({ dist = 30 }, s)) * -4658895280553007687i64;
        let z2 = Int64.bitwiseXor(z1, Int64.logicalRightShift({ dist = 27 }, z1)) * -7723592293110705685i64;
        Int64.bitwiseXor(z2, Int64.logicalRightShift({ dist = 31 }, z2))
    }

    def generateSplitMixBytes(count: Int32, state: Ref[Int64, r]): Vector[Int8] \ {Read[r], Write[r]} =
        region local {
            let arr = Array.repeat(local, count, 0i8);
            def fill(i: Int32, word: Int64, rem: Int32): Unit \ {Read[r], Write[r], Write[local]} = {
                if (i >= count)
                    ()
                else if (rem <= 0)
                    fill(i, nextSplitMix64(state), 8)
                else {
                    let rawByte = Int64.bitwiseAnd(word, 255i64);
                    let signedByte = if (rawByte >= 128i64)
                        Int64.clampToInt8(min = -128i8, max = 127i8, rawByte - 256i64)
                    else
                        Int64.clampToInt8(min = -128i8, max = 127i8, rawByte);
                    Array.put(signedByte, i, arr);
                    fill(i + 1, Int64.logicalRightShift({ dist = 8 }, word), rem - 1)
                }
            };
            fill(0, 0i64, 0);
            Array.toVector(arr)
        }

}
