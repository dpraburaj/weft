pub mod Shared.Totp {
    import javax.crypto.Mac
    import javax.crypto.spec.SecretKeySpec
    use weft::Weft.Url

    ///
    /// Pure RFC 6238 / RFC 4226 TOTP (Time-based One-Time Password, 30s period, 6 digits, HMAC-SHA1)
    /// for Enterprise Admin Two-Factor Authentication.
    ///

    def base32Alphabet(): String = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"

    ///
    /// Encodes raw bytes into RFC 4648 unpadded Base32 (used for authenticator app secrets).
    ///
    pub def base32Encode(bytes: Vector[Int8]): String = region rc {
        let sb = StringBuilder.empty(rc);
        let alpha = base32Alphabet();
        let len = Vector.length(bytes);
        def loop(idx: Int32, buffer: Int32, bitsLeft: Int32): Unit \ Write[rc] = {
            if (bitsLeft >= 5) {
                let shift = bitsLeft - 5;
                let code = Int32.bitwiseAnd(Int32.rightShift(buffer, shift), 31);
                StringBuilder.append(String.charAt(code, alpha), sb);
                loop(idx, buffer, shift)
            } else if (idx < len) {
                let b = Int32.bitwiseAnd(Int8.toInt32(Vector.get(idx, bytes)), 255);
                loop(idx + 1, Int32.bitwiseOr(Int32.leftShift(buffer, 8), b), bitsLeft + 8)
            } else if (bitsLeft > 0) {
                let code = Int32.bitwiseAnd(Int32.leftShift(buffer, 5 - bitsLeft), 31);
                StringBuilder.append(String.charAt(code, alpha), sb)
            } else ()
        };
        loop(0, 0, 0);
        StringBuilder.toString(sb)
    }

    ///
    /// Decodes RFC 4648 Base32 (case-insensitive, ignores spaces/hyphens/`=`) into raw bytes.
    ///
    pub def base32Decode(input: String): Result[String, Vector[Int8]] = region rc {
        let out = MutList.empty(rc);
        let cleaned = String.toUpperCase(input)
            |> String.replace({src = " "}, {dst = ""})
            |> String.replace({src = "-"}, {dst = ""})
            |> String.replace({src = "="}, {dst = ""});
        let len = String.length(cleaned);
        def charVal(c: Char): Option[Int32] =
            if (c >= 'A' and c <= 'Z') Some(Char.toBmpCodePoint(c) - Char.toBmpCodePoint('A'))
            else if (c >= '2' and c <= '7') Some(26 + (Char.toBmpCodePoint(c) - Char.toBmpCodePoint('2')))
            else None;
        def loop(idx: Int32, buffer: Int32, bitsLeft: Int32): Result[String, Unit] \ {Read[rc], Write[rc]} = {
            if (idx >= len) Ok(())
            else {
                let c = String.charAt(idx, cleaned);
                match charVal(c) {
                    case None => Err("Invalid Base32 character '${c}'")
                    case Some(v) =>
                        let nextBuf = Int32.bitwiseOr(Int32.leftShift(buffer, 5), v);
                        let nextBits = bitsLeft + 5;
                        if (nextBits >= 8) {
                            let shift = nextBits - 8;
                            let byteVal = Int32.bitwiseAnd(Int32.rightShift(nextBuf, shift), 255);
                            MutList.push(Int32.clampToInt8(min = -128i8, max = 127i8, if (byteVal > 127) byteVal - 256 else byteVal), out);
                            loop(idx + 1, nextBuf, shift)
                        } else
                            loop(idx + 1, nextBuf, nextBits)
                }
            }
        };
        match loop(0, 0, 0) {
            case Err(e) => Err(e)
            case Ok(()) => Ok(MutList.toVector(out))
        }
    }

    ///
    /// Computes RFC 6238 6-digit TOTP code for a Base32 secret at `unixTimeMs` (30-second steps).
    ///
    pub def generateCode(base32Secret: String, unixTimeMs: Int64): Result[String, String] = {
        let step = unixTimeMs / 30000i64;
        generateCodeForStep(base32Secret, step)
    }

    ///
    /// Computes RFC 4226 HOTP 6-digit code for a given 64-bit `counter`.
    ///
    pub def generateCodeForStep(base32Secret: String, counter: Int64): Result[String, String] =
        match base32Decode(base32Secret) {
            case Err(e) => Err(e)
            case Ok(keyBytes) =>
                if (Vector.isEmpty(keyBytes)) Err("Empty TOTP secret")
                else {
                    let msgBytes: Vector[Int8] = Vector#{
                        int64Byte(counter, 56), int64Byte(counter, 48),
                        int64Byte(counter, 40), int64Byte(counter, 32),
                        int64Byte(counter, 24), int64Byte(counter, 16),
                        int64Byte(counter, 8),  int64Byte(counter, 0)
                    };
                    let digest = hmacSha1(keyBytes, msgBytes);
                    if (Vector.length(digest) < 20) Err("HMAC-SHA1 failed")
                    else {
                        let offset = Int32.bitwiseAnd(Int8.toInt32(Vector.get(19, digest)), 15);
                        let b0 = Int32.bitwiseAnd(Int8.toInt32(Vector.get(offset, digest)), 127);
                        let b1 = Int32.bitwiseAnd(Int8.toInt32(Vector.get(offset + 1, digest)), 255);
                        let b2 = Int32.bitwiseAnd(Int8.toInt32(Vector.get(offset + 2, digest)), 255);
                        let b3 = Int32.bitwiseAnd(Int8.toInt32(Vector.get(offset + 3, digest)), 255);
                        let binCode =
                            Int32.bitwiseOr(
                                Int32.bitwiseOr(Int32.leftShift(b0, 24), Int32.leftShift(b1, 16)),
                                Int32.bitwiseOr(Int32.leftShift(b2, 8), b3)
                            );
                        let otp = Int32.modulo(binCode, 1000000);
                        Ok(padLeft6("${otp}"))
                    }
                }
        }

    ///
    /// Verifies a 6-digit TOTP code allowing ±1 time step (30s clock skew) in constant time.
    ///
    pub def verifyCode(base32Secret: String, code: String, unixTimeMs: Int64): Bool = {
        let clean = String.trim(code) |> String.replace({src = " "}, {dst = ""});
        if (String.length(clean) != 6) false
        else {
            let step = unixTimeMs / 30000i64;
            let windows = (step - 1i64) :: step :: (step + 1i64) :: Nil;
            List.exists(s ->
                match generateCodeForStep(base32Secret, s) {
                    case Ok(expected) => constantTimeEq(expected, clean)
                    case Err(_)       => false
                }
            , windows)
        }
    }

    ///
    /// Builds an `otpauth://totp/...` provisioning URI compatible with Google Authenticator / 1Password / Authy.
    ///
    pub def otpAuthUri(issuer: String, accountEmail: String, base32Secret: String): String =
        "otpauth://totp/${Url.encode(issuer)}:${Url.encode(accountEmail)}?secret=${base32Secret}&issuer=${Url.encode(issuer)}&digits=6&period=30"

    def int64Byte(v: Int64, shiftBits: Int32): Int8 = {
        let raw = Int32.bitwiseAnd(Int64.clampToInt32(min = -2147483648, max = 2147483647, Int64.rightShift(v, shiftBits)), 255);
        Int32.clampToInt8(min = -128i8, max = 127i8, if (raw > 127) raw - 256 else raw)
    }

    def padLeft6(s: String): String =
        if (String.length(s) >= 6) s
        else padLeft6("0" + s)

    def constantTimeEq(a: String, b: String): Bool =
        if (String.length(a) != String.length(b)) false
        else {
            let len = String.length(a);
            def loop(i: Int32, acc: Int32): Int32 =
                if (i >= len) acc
                else {
                    let diff = Int32.bitwiseXor(
                        Char.toBmpCodePoint(String.charAt(i, a)),
                        Char.toBmpCodePoint(String.charAt(i, b))
                    );
                    loop(i + 1, Int32.bitwiseOr(acc, diff))
                };
            loop(0, 0) == 0
        }

    def hmacSha1(key: Vector[Int8], msg: Vector[Int8]): Vector[Int8] =
        region rc {
            let keyArr = Vector.toArray(rc, key);
            let msgArr = Vector.toArray(rc, msg);
            unsafe { Read[Global], IO } {
                let algo = "HmacSHA1";
                let mac = Mac.getInstance(algo);
                let spec = new SecretKeySpec(keyArr, algo);
                mac.init(spec);
                let outArr = mac.doFinal(msgArr);
                Array.toVector(outArr)
            }
        }

}
