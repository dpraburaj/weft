pub mod Weft.Redis.Protocol {
    use Weft.Body
    use Weft.Redis.Protocol.RespLimits
    use Weft.Redis.RespValue

    import java.io.BufferedInputStream
    import java.io.ByteArrayOutputStream
    import java.io.OutputStream
    import java.nio.charset.StandardCharsets

    ///
    /// Defensive bounds applied while parsing untrusted or corrupted RESP2 frames
    /// to prevent memory exhaustion (`OutOfMemoryError`) and stack overflow (`StackOverflowError`).
    ///
    pub enum RespLimits {
        case RespLimits({
            maxLineBytes   = Int32,
            maxBulkBytes   = Int32,
            maxArrayLength = Int32,
            maxDepth       = Int32
        })
    }

    ///
    /// Default maximum byte length of a single CRLF-terminated RESP2 header/status line (64 KiB).
    ///
    pub def defaultMaxLineBytes(): Int32 = 65536

    ///
    /// Default maximum byte length of a single RESP2 bulk string payload (64 MiB).
    ///
    pub def defaultMaxBulkBytes(): Int32 = 67108864

    ///
    /// Default maximum number of elements in a RESP2 array (and total nested elements per frame).
    ///
    pub def defaultMaxArrayLength(): Int32 = 100000

    ///
    /// Default maximum nesting depth for recursive RESP2 arrays.
    ///
    pub def defaultMaxDepth(): Int32 = 64

    ///
    /// Returns the default defensive `RespLimits`.
    ///
    pub def defaultLimits(): RespLimits =
        RespLimits.RespLimits({
            maxLineBytes   = defaultMaxLineBytes(),
            maxBulkBytes   = defaultMaxBulkBytes(),
            maxArrayLength = defaultMaxArrayLength(),
            maxDepth       = defaultMaxDepth()
        })

    pub def withMaxLineBytes(n: Int32, limits: RespLimits): RespLimits =
        let RespLimits.RespLimits(r) = limits;
        RespLimits.RespLimits({ maxLineBytes = Int32.max(1, n) | r })

    pub def withMaxBulkBytes(n: Int32, limits: RespLimits): RespLimits =
        let RespLimits.RespLimits(r) = limits;
        RespLimits.RespLimits({ maxBulkBytes = Int32.max(0, n) | r })

    pub def withMaxArrayLength(n: Int32, limits: RespLimits): RespLimits =
        let RespLimits.RespLimits(r) = limits;
        RespLimits.RespLimits({ maxArrayLength = Int32.max(0, n) | r })

    pub def withMaxDepth(n: Int32, limits: RespLimits): RespLimits =
        let RespLimits.RespLimits(r) = limits;
        RespLimits.RespLimits({ maxDepth = Int32.max(0, n) | r })

    ///
    /// Encodes a Redis command argument list into a UTF-8 byte-accurate RESP2 array frame
    /// using a single `ByteArrayOutputStream` buffer (O(N) amortized allocation).
    ///
    pub def encodeCommand(args: List[String]): Vector[Int8] =
        unsafe { Read[Global], IO } {
            let baos = new ByteArrayOutputStream();
            writeCommandToBaos(baos, args);
            Array.toVector(baos.toByteArray())
        }

    ///
    /// Encodes and writes a Redis command argument list directly to `out` via an intermediate
    /// `ByteArrayOutputStream` so the full frame is handed to the socket in a single write.
    ///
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

    ///
    /// Reads and decodes one RESP2 value from `inStream` using `defaultLimits()`.
    ///
    pub def readResp(inStream: BufferedInputStream): Result[String, RespValue] \ IO =
        readRespWithLimits(defaultLimits(), inStream)

    ///
    /// Reads and decodes one RESP2 value from `inStream` enforcing `limits` (line length,
    /// bulk payload size, array element count, total nested element budget, and nesting depth)
    /// and verifying the trailing `\r\n` terminator on every bulk string.
    ///
    pub def readRespWithLimits(limits: RespLimits, inStream: BufferedInputStream): Result[String, RespValue] \ IO = region rc {
        let RespLimits.RespLimits(lim) = limits;
        let maxLine = Int32.max(1, lim#maxLineBytes);
        let maxBulk = Int32.max(0, lim#maxBulkBytes);
        let maxArray = Int32.max(0, lim#maxArrayLength);
        let maxDepth = Int32.max(0, lim#maxDepth);
        let remainingNodes = Ref.fresh(rc, Int32.toInt64(maxArray) + 1i64);

        def readAt(depth: Int32): Result[String, RespValue] \ { IO, Read[rc], Write[rc] } = {
            if (depth > maxDepth)
                Err("RESP nesting depth exceeds maximum (${maxDepth})")
            else {
                let remBudget = Ref.get(remainingNodes);
                if (remBudget <= 0i64)
                    Err("RESP total element count exceeds maximum (${maxArray})")
                else {
                    Ref.put(remBudget - 1i64, remainingNodes);
                    match readLineCrlfBounded(maxLine, inStream) {
                        case Err(e) => Err(e)
                        case Ok(line) =>
                            if (String.isEmpty(line))
                                Err("Empty RESP frame")
                            else {
                                let prefix = String.charAt(0, line);
                                let rest = String.sliceRight({start = 1}, line);
                                if (prefix == '+')
                                    Ok(RespValue.SimpleString(rest))
                                else if (prefix == '-')
                                    Ok(RespValue.Error(rest))
                                else if (prefix == ':')
                                    match Int64.fromString(rest) {
                                        case Some(n) => Ok(RespValue.Integer(n))
                                        case None    => Err("Invalid RESP integer: '${rest}'")
                                    }
                                else if (prefix == '$')
                                    if (String.startsWith({prefix = "+"}, rest))
                                        Err("Invalid RESP bulk length: '${rest}'")
                                    else
                                        match Int32.fromString(rest) {
                                            case None => Err("Invalid RESP bulk length: '${rest}'")
                                            case Some(len) if len == -1 => Ok(RespValue.Null)
                                            case Some(len) if len < -1 => Err("Invalid RESP bulk length: '${rest}'")
                                            case Some(len) if len > maxBulk =>
                                                Err("RESP bulk payload length (${len}) exceeds maximum (${maxBulk} bytes)")
                                            case Some(len) =>
                                                match readExactBytes(inStream, len) {
                                                    case Err(e) => Err(e)
                                                    case Ok(payload) =>
                                                        match readExactBytes(inStream, 2) {
                                                            case Err(e) =>
                                                                Err("Missing trailing CRLF after RESP bulk payload: ${e}")
                                                            case Ok(crlf) =>
                                                                if (Vector.length(crlf) == 2 and Vector.get(0, crlf) == 13i8 and Vector.get(1, crlf) == 10i8)
                                                                    Ok(RespValue.BulkString(Body.utf8String(payload)))
                                                                else
                                                                    Err("Invalid trailing bytes after RESP bulk payload (expected CRLF)")
                                                        }
                                                }
                                        }
                                else if (prefix == '*')
                                    if (String.startsWith({prefix = "+"}, rest))
                                        Err("Invalid RESP array length: '${rest}'")
                                    else
                                        match Int32.fromString(rest) {
                                            case None => Err("Invalid RESP array length: '${rest}'")
                                            case Some(count) if count == -1 => Ok(RespValue.Null)
                                            case Some(count) if count < -1 => Err("Invalid RESP array length: '${rest}'")
                                            case Some(count) if count > maxArray =>
                                                Err("RESP array length (${count}) exceeds maximum (${maxArray} elements)")
                                            case Some(count) =>
                                                def loop(rem: Int32, acc: List[RespValue]): Result[String, RespValue] \ { IO, Read[rc], Write[rc] } =
                                                    if (rem <= 0)
                                                        Ok(RespValue.Array(List.reverse(acc)))
                                                    else
                                                        match readAt(depth + 1) {
                                                            case Err(e) => Err(e)
                                                            case Ok(v)  => loop(rem - 1, v :: acc)
                                                        };
                                                loop(count, Nil)
                                        }
                                else
                                    Err("Unexpected RESP prefix '${prefix}'")
                            }
                    }
                }
            }
        };
        readAt(0)
    }

    ///
    /// Reads a CRLF-terminated UTF-8 line from `inStream` bounded by `defaultMaxLineBytes()`.
    ///
    pub def readLineCrlf(inStream: BufferedInputStream): Result[String, String] \ IO =
        readLineCrlfBounded(defaultMaxLineBytes(), inStream)

    ///
    /// Reads a CRLF-terminated UTF-8 line from `inStream`, returning `Err` if the line
    /// exceeds `maxBytes` bytes before encountering `\r\n`.
    ///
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

    ///
    /// Reads exactly `count` bytes from `inStream` in bounded 8 KiB chunks (so a spoofed
    /// bulk length followed by EOF never pre-allocates `count` bytes), returning `Err`
    /// on premature EOF.
    ///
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

}
