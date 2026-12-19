pub mod Weft.StorageError {
    use Weft.HttpError
    use Weft.StorageError
    use Weft.StorageError.Kind

    ///
    /// Zero-shot algebraic effect for structured file storage errors.
    ///
    pub eff StorageError {
        def raise(kind: Kind, message: String): Void
    }

    ///
    /// Structured categories of file storage failures.
    ///
    pub enum Kind with Eq, ToString {
        case NotFound
        case InvalidPath
        case PermissionDenied
        case IoError
    }

    pub def notFound(msg: String): a \ StorageError =
        StorageError.raise(Kind.NotFound, msg)

    pub def invalidPath(msg: String): a \ StorageError =
        StorageError.raise(Kind.InvalidPath, msg)

    pub def permissionDenied(msg: String): a \ StorageError =
        StorageError.raise(Kind.PermissionDenied, msg)

    pub def ioError(msg: String): a \ StorageError =
        StorageError.raise(Kind.IoError, msg)

    ///
    /// Discharges `StorageError` into `Result[(Kind, String), a]`.
    ///
    pub def runToResult(f: Unit -> a \ ef): Result[(Kind, String), a] \ (ef - StorageError) =
        run {
            Ok(f())
        } with handler StorageError {
            def raise(kind, msg, _k) = Err((kind, msg))
        }

    ///
    /// Translates `StorageError` into appropriate `HttpError` status codes:
    /// - `NotFound` -> `404 Not Found`
    /// - `InvalidPath` -> `400 Bad Request`
    /// - `PermissionDenied` -> `403 Forbidden`
    /// - `IoError` -> `500 Internal Server Error`
    ///
    pub def runToHttpError(f: Unit -> a \ ef): a \ (ef - StorageError) + HttpError =
        run {
            f()
        } with handler StorageError {
            def raise(kind, msg, _k) = match kind {
                case Kind.NotFound         => HttpError.notFound(msg)
                case Kind.InvalidPath      => HttpError.badRequest(msg)
                case Kind.PermissionDenied => HttpError.forbidden(msg)
                case Kind.IoError          => HttpError.internalError(msg)
            }
        }

}
