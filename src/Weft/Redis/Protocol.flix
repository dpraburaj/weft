pub mod Weft.Redis.Protocol {
    use Weft.Body
    use Weft.Redis.RespValue

    import java.io.BufferedInputStream
    import java.io.ByteArrayOutputStream
    import java.io.OutputStream
    import java.nio.charset.StandardCharsets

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
    /// Reads and decodes one RESP2 value from `inStream`.
    ///
    pub def readResp(inStream: BufferedInputStream): Result[String, RespValue] \ IO =
        match readLineCrlf(inStream) {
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
                        match Int32.fromString(rest) {
                            case None => Err("Invalid RESP bulk length: '${rest}'")
                            case Some(len) if len < 0 => Ok(RespValue.Null)
                            case Some(len) =>
                                match readExactBytes(inStream, len) {
                                    case Err(e) => Err(e)
                                    case Ok(payload) =>
                                        // Consume trailing \r\n
                                        let _ = readExactBytes(inStream, 2);
                                        Ok(RespValue.BulkString(Body.utf8String(payload)))
                                }
                        }
                    else if (prefix == '*')
                        match Int32.fromString(rest) {
                            case None => Err("Invalid RESP array length: '${rest}'")
                            case Some(count) if count < 0 => Ok(RespValue.Null)
                            case Some(count) =>
                                def loop(rem: Int32, acc: List[RespValue]): Result[String, RespValue] \ IO =
                                    if (rem <= 0)
                                        Ok(RespValue.Array(List.reverse(acc)))
                                    else
                                        match readResp(inStream) {
                                            case Err(e) => Err(e)
                                            case Ok(v)  => loop(rem - 1, v :: acc)
                                        };
                                loop(count, Nil)
                        }
                    else
                        Err("Unexpected RESP prefix '${prefix}'")
                }
        }

    ///
    /// Reads a CRLF-terminated UTF-8 line from `inStream`.
    ///
    pub def readLineCrlf(inStream: BufferedInputStream): Result[String, String] \ IO = {
        let baos = new ByteArrayOutputStream();
        def loop(): Result[String, String] \ IO = {
            let b = inStream.read();
            if (b < 0)
                Err("Unexpected EOF reading RESP line")
            else if (b == 13) {
                def afterCr(): Result[String, String] \ IO = {
                    let next = inStream.read();
                    if (next == 10)
                        Ok(baos.toString(StandardCharsets.UTF_8))
                    else if (next < 0)
                        Err("Unexpected EOF after CR in RESP line")
                    else if (next == 13) {
                        baos.write(13);
                        afterCr()
                    } else {
                        baos.write(13);
                        baos.write(next);
                        loop()
                    }
                };
                afterCr()
            } else {
                baos.write(b);
                loop()
            }
        };
        loop()
    }

    ///
    /// Reads exactly `count` bytes from `inStream`, returning `Err` on premature EOF.
    ///
    pub def readExactBytes(inStream: BufferedInputStream, count: Int32): Result[String, Vector[Int8]] \ IO =
        if (count <= 0)
            Ok(Vector.empty())
        else region rc {
            let buf: Array[Int8, rc] = Array.repeat(rc, count, 0i8);
            def loop(off) =
                if (off >= count)
                    Ok(Array.toVector(buf))
                else {
                    let n = inStream.read(buf, off, count - off);
                    if (n < 0)
                        Err("Unexpected EOF reading RESP bulk payload")
                    else
                        loop(off + n)
                };
            loop(0)
        }

}
