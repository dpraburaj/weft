pub mod Weft.Sql.KeysetPage {
    use Weft.Json
    use Weft.Sql.KeysetPage

    ///
    /// Cursor / keyset pagination slice providing O(1) deep pagination without `OFFSET` decay.
    ///
    pub enum KeysetPage[a] {
        case KeysetPage({
            items      = List[a],
            perPage    = Int32,
            hasMore    = Bool,
            nextCursor = Option[String]
        })
    }

    pub def make(
        items: List[a],
        perPage: Int32,
        hasMore: Bool,
        nextCursor: Option[String]
    ): KeysetPage[a] =
        KeysetPage.KeysetPage({
            items      = items,
            perPage    = Int32.max(1, perPage),
            hasMore    = hasMore,
            nextCursor = nextCursor
        })

    pub def items(p: KeysetPage[a]): List[a]            = let KeysetPage.KeysetPage(r) = p; r#items
    pub def perPage(p: KeysetPage[a]): Int32            = let KeysetPage.KeysetPage(r) = p; r#perPage
    pub def hasMore(p: KeysetPage[a]): Bool             = let KeysetPage.KeysetPage(r) = p; r#hasMore
    pub def nextCursor(p: KeysetPage[a]): Option[String] = let KeysetPage.KeysetPage(r) = p; r#nextCursor
    pub def isEmpty(p: KeysetPage[a]): Bool             = List.isEmpty(items(p))
    pub def count(p: KeysetPage[a]): Int32              = List.length(items(p))

    pub def map(f: a -> b \ ef, p: KeysetPage[a]): KeysetPage[b] \ ef = {
        let KeysetPage.KeysetPage(r) = p;
        KeysetPage.KeysetPage({
            items      = List.map(f, r#items),
            perPage    = r#perPage,
            hasMore    = r#hasMore,
            nextCursor = r#nextCursor
        })
    }

    pub def toJson(encodeItem: a -> Json \ ef, p: KeysetPage[a]): Json \ ef = {
        let KeysetPage.KeysetPage(r) = p;
        let encoded = List.map(encodeItem, r#items);
        let cursorJson = match r#nextCursor {
            case Some(c) => Json.str(c)
            case None    => Json.nullValue()
        };
        Json.obj(
            ("items",       Json.arr(encoded)) ::
            ("per_page",    Json.int(r#perPage)) ::
            ("has_more",    Json.bool(r#hasMore)) ::
            ("next_cursor", cursorJson) ::
            Nil
        )
    }

}
