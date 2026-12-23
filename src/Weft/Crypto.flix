pub mod Weft.Crypto {
    use Util.Checksum
    use Util.Codec
    use Weft.Body
    use Weft.Random

    import java.lang.IllegalArgumentException
    import java.security.MessageDigest
    import java.util.Base64
    import javax.crypto.Mac
    import javax.crypto.SecretKeyFactory
    import javax.crypto.spec.PBEKeySpec
    import javax.crypto.spec.SecretKeySpec

    ///
    /// Default PBKDF2-HMAC-SHA256 iteration count (OWASP 2023+ recommendation: 600,000).
    ///
    pub def defaultPasswordIterations(): Int32 = 600000

    ///
    /// Maximum accepted PBKDF2 iteration count during `verifyPassword` to guard against CPU DoS
    /// from malformed/untrusted hash strings.
    ///
    pub def maxPasswordIterations(): Int32 = 5000000

    // --- Hashing & MACs ---

    ///
    /// Computes the SHA-256 digest of `data` (delegates to Flix's `Util.Checksum.sha256`).
    ///
    pub def sha256(data: Vector[Int8]): Vector[Int8] =
        Checksum.sha256(data)

    ///
    /// Computes the lowercase hex-encoded SHA-256 digest of UTF-8 string `s`.
    ///
    pub def sha256Hex(s: String): String =
        hexEncode(sha256(Body.utf8Bytes(s)))

    ///
    /// Computes the HMAC-SHA256 authentication tag over raw bytes `msg` using raw byte key `key`.
    ///
    pub def hmacSha256Bytes(key: Vector[Int8], msg: Vector[Int8]): Vector[Int8] =
        region rc {
            // Per RFC 2104, an empty key is zero-padded to the block size (avoiding JCA's Empty key exception)
            let effectiveKey = if (Vector.isEmpty(key)) Vector#{0i8} else key;
            let keyArr = Vector.toArray(rc, effectiveKey);
            let msgArr = Vector.toArray(rc, msg);
            unsafe { Read[Global], IO } {
                let mac = Mac.getInstance("HmacSHA256");
                let keySpec = new SecretKeySpec(keyArr, "HmacSHA256");
                mac.init(keySpec);
                let out = mac.doFinal(msgArr);
                Array.toVector(out)
            }
        }

    ///
    /// Computes the HMAC-SHA256 authentication tag over raw bytes `message` using `secret`.
    ///
    pub def hmacSha256(secret: String, message: Vector[Int8]): Vector[Int8] =
        hmacSha256Bytes(Body.utf8Bytes(secret), message)

    ///
    /// Computes the lowercase hex-encoded HMAC-SHA256 of UTF-8 string `message`.
    ///
    pub def hmacSha256Hex(secret: String, message: String): String =
        hexEncode(hmacSha256(secret, Body.utf8Bytes(message)))

    ///
    /// Computes the URL-safe unpadded Base64 HMAC-SHA256 of UTF-8 string `message`.
    ///
    pub def hmacSha256Base64Url(secret: String, message: String): String =
        base64UrlEncode(hmacSha256(secret, Body.utf8Bytes(message)))

    // --- Constant-Time Comparisons & Webhook Verification ---

    ///
    /// Compares two byte vectors in constant time to prevent timing attacks.
    ///
    pub def constantTimeEqBytes(a: Vector[Int8], b: Vector[Int8]): Bool =
        region rc {
            let aArr = Vector.toArray(rc, a);
            let bArr = Vector.toArray(rc, b);
            unsafe IO {
                MessageDigest.isEqual(aArr, bArr)
            }
        }

    ///
    /// Compares two UTF-8 strings in constant time to prevent timing attacks.
    ///
    pub def constantTimeEq(a: String, b: String): Bool =
        constantTimeEqBytes(Body.utf8Bytes(a), Body.utf8Bytes(b))

    ///
    /// Verifies a hex-encoded HMAC-SHA256 signature over raw payload bytes in constant time
    /// (ideal for Stripe, GitHub, Razorpay, and other webhook signature checks).
    ///
    pub def verifyHmacHex(secret: String, rawPayload: Vector[Int8], expectedHex: String): Bool = {
        let computed = hexEncode(hmacSha256(secret, rawPayload));
        constantTimeEq(computed, String.toLowerCase(String.trim(expectedHex)))
    }

    // --- Signed Values (HMAC-SHA256) ---

    ///
    /// Signs `value` with `secret`, producing `"<value>.<hmacBase64Url>"`.
    /// Suitable for tamper-evident cookie values and session IDs.
    ///
    pub def signValue(secret: String, value: String): String = {
        let sig = hmacSha256Base64Url(secret, value);
        "${value}.${sig}"
    }

    ///
    /// Verifies a signed string produced by `signValue`, returning `Some(value)` if the
    /// HMAC signature is valid or `None` if tampered or malformed.
    ///
    pub def verifySignedValue(secret: String, signed: String): Option[String] =
        match String.indexOfRight({substr = "."}, signed) {
            case None => None
            case Some(dotIdx) =>
                let value = String.sliceLeft({end = dotIdx}, signed);
                let providedSig = String.sliceRight({start = dotIdx + 1}, signed);
                if (String.isEmpty(providedSig))
                    None
                else {
                    let expectedSig = hmacSha256Base64Url(secret, value);
                    if (constantTimeEq(expectedSig, providedSig)) Some(value) else None
                }
        }

    ///
    /// Verifies a signed string against `primarySecret` first, falling back to `previousSecrets`
    /// in order for zero-downtime secret rotation.
    ///
    /// Returns `Some((value, needsResign))` where `needsResign` is `false` if verified by
    /// `primarySecret` and `true` if verified by one of `previousSecrets` (signaling the
    /// caller to re-issue the token signed with `primarySecret`).
    ///
    pub def verifySignedValueRotating(
        primarySecret: String,
        previousSecrets: List[String],
        signed: String
    ): Option[(String, Bool)] =
        match verifySignedValue(primarySecret, signed) {
            case Some(v) => Some((v, false))
            case None =>
                def tryPrev(xs: List[String]): Option[(String, Bool)] = match xs {
                    case Nil => None
                    case sec :: rest =>
                        match verifySignedValue(sec, signed) {
                            case Some(v) => Some((v, true))
                            case None    => tryPrev(rest)
                        }
                };
                tryPrev(previousSecrets)
        }

    ///
    /// Domain-separated HMAC-SHA256 signing: binds `value` to an explicit `purpose`
    /// (e.g. `"cookie:role"`, `"csrf"`, `"reset-token"`) so a value signed for one
    /// domain/purpose can never validate under a different purpose.
    ///
    pub def signValueForPurpose(secret: String, purpose: String, value: String): String = {
        let sig = hmacSha256Base64Url(secret, "${String.length(purpose)}:${purpose}\u0000${value}");
        "${value}.${sig}"
    }

    ///
    /// Verifies a domain-separated signed value produced by `signValueForPurpose`.
    ///
    pub def verifySignedValueForPurpose(secret: String, purpose: String, signed: String): Option[String] =
        match String.indexOfRight({substr = "."}, signed) {
            case None => None
            case Some(dotIdx) =>
                let value = String.sliceLeft({end = dotIdx}, signed);
                let providedSig = String.sliceRight({start = dotIdx + 1}, signed);
                if (String.isEmpty(providedSig))
                    None
                else {
                    let expectedSig = hmacSha256Base64Url(secret, "${String.length(purpose)}:${purpose}\u0000${value}");
                    if (constantTimeEq(expectedSig, providedSig)) Some(value) else None
                }
        }

    ///
    /// Like `verifySignedValueRotating`, binding verification to `purpose`.
    ///
    pub def verifySignedValueForPurposeRotating(
        primarySecret: String,
        previousSecrets: List[String],
        purpose: String,
        signed: String
    ): Option[(String, Bool)] =
        match verifySignedValueForPurpose(primarySecret, purpose, signed) {
            case Some(v) => Some((v, false))
            case None =>
                def tryPrev(xs: List[String]): Option[(String, Bool)] = match xs {
                    case Nil => None
                    case sec :: rest =>
                        match verifySignedValueForPurpose(sec, purpose, signed) {
                            case Some(v) => Some((v, true))
                            case None    => tryPrev(rest)
                        }
                };
                tryPrev(previousSecrets)
        }

    // --- Password Hashing (PBKDF2-HMAC-SHA256) ---

    ///
    /// Hashes `password` using PBKDF2-HMAC-SHA256 with a 16-byte random salt and
    /// `defaultPasswordIterations()` (600,000 iterations).
    ///
    /// Returns a self-describing encoded string:
    /// `"pbkdf2_sha256$<iterations>$<saltBase64Url>$<hashBase64Url>"`.
    ///
    pub def hashPassword(password: String): String \ Random =
        hashPasswordWithIterations(defaultPasswordIterations(), password)

    ///
    /// Hashes `password` using PBKDF2-HMAC-SHA256 with an explicit iteration count
    /// (useful for fast deterministic unit tests while production uses `hashPassword`).
    ///
    pub def hashPasswordWithIterations(iterations: Int32, password: String): String \ Random = {
        let safeIters = Int32.min(maxPasswordIterations(), Int32.max(1, iterations));
        let salt = Random.nextBytes(16);
        let derived = pbkdf2Sha256(password, salt, safeIters, 32);
        "pbkdf2_sha256\$${safeIters}\$${base64UrlEncode(salt)}\$${base64UrlEncode(derived)}"
    }

    ///
    /// Verifies a plaintext `password` against an encoded hash from `hashPassword` in constant time.
    /// Rejects empty salts, non-positive or excessive iteration counts (`> maxPasswordIterations()`),
    /// and abnormal derived key lengths without throwing.
    ///
    pub def verifyPassword(password: String, encodedHash: String): Bool = {
        let parts = String.splitOn({substr = "$"}, encodedHash);
        match parts {
            case "pbkdf2_sha256" :: iterStr :: saltB64 :: hashB64 :: Nil =>
                match (Int32.fromString(iterStr), base64UrlDecode(saltB64), base64UrlDecode(hashB64)) {
                    case (Some(iters), Ok(salt), Ok(expectedHash))
                        if iters > 0 and iters <= maxPasswordIterations() and
                           Vector.length(salt) > 0 and
                           Vector.length(expectedHash) > 0 and Vector.length(expectedHash) <= 128 =>
                        let derived = pbkdf2Sha256(password, salt, iters, Vector.length(expectedHash));
                        constantTimeEqBytes(derived, expectedHash)
                    case _ => false
                }
            case _ => false
        }
    }

    // --- Encoding Helpers ---

    ///
    /// Encodes bytes into URL-safe Base64 without padding.
    ///
    pub def base64UrlEncode(bs: Vector[Int8]): String =
        if (Vector.isEmpty(bs))
            ""
        else
            region rc {
                let arr = Vector.toArray(rc, bs);
                unsafe IO {
                    let enc = Base64.getUrlEncoder();
                    let unpadded = enc.withoutPadding();
                    unpadded.encodeToString(arr)
                }
            }

    ///
    /// Decodes a URL-safe Base64 string (padded or unpadded) into bytes.
    ///
    pub def base64UrlDecode(s: String): Result[String, Vector[Int8]] =
        if (String.isEmpty(s))
            Ok(Vector.empty())
        else
            try {
                unsafe { Read[Global], IO } {
                    let dec = Base64.getUrlDecoder();
                    Ok(Array.toVector(dec.decode(s)))
                }
            } catch {
                case _: IllegalArgumentException => Err("Invalid Base64URL input")
            }

    ///
    /// Strictly decodes an unpadded canonical RFC 4648 §5 Base64URL string (as mandated by RFC 7515/7519
    /// for JWTs): rejects `=` padding, non-Base64URL characters, invalid lengths (`len % 4 == 1`),
    /// and non-zero trailing pad bits.
    ///
    pub def base64UrlDecodeStrict(s: String): Result[String, Vector[Int8]] = {
        let len = String.length(s);
        let isBase64UrlChar = c ->
            (c >= 'A' and c <= 'Z') or
            (c >= 'a' and c <= 'z') or
            (c >= '0' and c <= '9') or
            c == '-' or c == '_';
        if (len == 0)
            Ok(Vector.empty())
        else if (Int32.modulo(len, 4) == 1 or not String.forAll(isBase64UrlChar, s))
            Err("Invalid canonical Base64URL input")
        else
            match base64UrlDecode(s) {
                case Err(e) => Err(e)
                case Ok(bytes) =>
                    if (base64UrlEncode(bytes) == s) Ok(bytes)
                    else Err("Non-canonical Base64URL encoding (non-zero trailing pad bits)")
            }
    }

    ///
    /// Encodes bytes into a lowercase hexadecimal string (delegates to Flix's `Util.Codec.encodeHex`).
    ///
    pub def hexEncode(bs: Vector[Int8]): String =
        Codec.encodeHex(bs)

    ///
    /// Decodes a hexadecimal string into raw bytes (delegates to Flix's `Util.Codec.decodeHex`).
    ///
    pub def hexDecode(s: String): Result[String, Vector[Int8]] =
        Codec.decodeHex(s)

    // --- Internal Helpers ---

    def pbkdf2Sha256(password: String, salt: Vector[Int8], iterations: Int32, keyBytes: Int32): Vector[Int8] =
        region rc {
            let saltArr = Vector.toArray(rc, salt);
            unsafe { Read[Global], IO } {
                let chars = password.toCharArray();
                let spec = new PBEKeySpec(chars, saltArr, iterations, keyBytes * 8);
                let skf = SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256");
                let secretKey = skf.generateSecret(spec);
                let encoded = secretKey.getEncoded();
                spec.clearPassword();
                Array.toVector(encoded)
            }
        }

}
