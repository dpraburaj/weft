pub mod Weft.IntoResponse {
    use Util.Json
    use Weft.IntoResponse
    use Weft.IntoResponse.WithStatus
    use Weft.Response
    use Weft.Status

    ///
    /// Trait for values that can be converted directly into an HTTP `Response`.
    ///
    pub trait IntoResponse[a] {
        pub def intoResponse(x: a): Response
    }

    ///
    /// Wrapper pairing an HTTP `Status` with any `IntoResponse` payload.
    /// E.g., `IntoResponse.withStatus(Status.created(), todoJson)`.
    ///
    pub enum WithStatus[a] {
        case WithStatus(Status, a)
    }

    ///
    /// Pairs an HTTP `Status` with any `IntoResponse` payload.
    ///
    pub def withStatus(st: Status, payload: a): WithStatus[a] =
        WithStatus.WithStatus(st, payload)

    instance IntoResponse[Response] {
        pub def intoResponse(r: Response): Response = r
    }

    instance IntoResponse[String] {
        pub def intoResponse(s: String): Response = Response.text(s)
    }

    instance IntoResponse[Unit] {
        pub def intoResponse(_: Unit): Response = Response.noContent()
    }

    instance IntoResponse[Json] {
        pub def intoResponse(j: Json): Response = Response.encodeJson(j)
    }

    instance IntoResponse[WithStatus[a]] with IntoResponse[a] {
        pub def intoResponse(ws: WithStatus[a]): Response =
            let WithStatus.WithStatus(st, payload) = ws;
            Response.withStatus(st, IntoResponse.intoResponse(payload))
    }
}
