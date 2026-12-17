pub mod Features.Catalog.CatalogStorePure {
    use Features.Catalog.CatalogStore
    use Features.Catalog.InventoryStore
    use Shared.Domain.{
        CatalogFilter, Category, NewVariant, Product, ProductImage, ProductImageMeta
    }
    use Shared.Money
    use weft::Weft.Page
    use weft::Weft.Sql.KeysetPage

    ///
    /// 100% pure region-scoped in-memory `CatalogStore` handler (Products, Gallery Images & Categories).
    /// Delegates default variant creation and stock sync cleanly to `InventoryStore`.
    ///
    pub def runPure(
        seedProducts: List[Product],
        f: Unit -> a \ ef
    ): a \ (ef - CatalogStore) + InventoryStore =
        region rc {
            let prodsRef = Ref.fresh(rc, seedProducts);
            let catsRef = Ref.fresh(rc, defaultSeedCategories());
            let imgsRef = Ref.fresh(rc, Nil);
            let imgBytesRef = Ref.fresh(rc, Map.empty());

            let nextProdId = Ref.fresh(rc, Int32.toInt64(List.length(seedProducts)) + 1i64);
            let nextCatId = Ref.fresh(rc, 10i64);
            let nextImgId = Ref.fresh(rc, 1i64);

            run {
                f()
            } with handler CatalogStore {
                def listProducts(filter, k) = {
                    let active = List.filter(p -> p#status == "active", Ref.get(prodsRef));
                    let filtered = filterProductsPure(filter, Ref.get(catsRef), active);
                    let sorted = sortProductsPure(filter#sort, filtered);
                    let total = Int32.toInt64(List.length(sorted));
                    let offset = (filter#page - 1) * filter#perPage;
                    let slice = sorted |> List.drop(offset) |> List.take(filter#perPage);
                    k(Page.make(slice, filter#page, filter#perPage, total))
                }
                def listProductsKeyset(afterId, perPage, k) = {
                    let limit = Int32.max(1, Int32.min(100, perPage));
                    let sorted = Ref.get(prodsRef) |> List.sortWith((a, b) -> a#id <=> b#id);
                    let filtered = match afterId {
                        case Some(aid) => List.filter(p -> p#id > aid, sorted)
                        case None      => sorted
                    };
                    let hasMore = List.length(filtered) > limit;
                    let pageItems = List.take(limit, filtered);
                    let nextCur = if (hasMore) List.last(pageItems) |> Option.map(p -> "${p#id}") else None;
                    k(KeysetPage.make(pageItems, limit, hasMore, nextCur))
                }
                def listAllProducts(k) = k(Ref.get(prodsRef))
                def findBySlug(slug, k) = k(List.find(p -> p#slug == slug, Ref.get(prodsRef)))
                def findById(pid, k) = k(List.find(p -> p#id == pid, Ref.get(prodsRef)))
                def listRelatedProducts(pid, category, lim, k) = {
                    let rel = Ref.get(prodsRef)
                        |> List.filter(p -> p#status == "active" and p#id != pid and p#category == category)
                        |> List.take(Int32.max(1, lim));
                    k(rel)
                }
                def findImage(pid, k) = {
                    let firstImg = Ref.get(imgsRef) |> List.find(m -> m#productId == pid);
                    match firstImg {
                        case Some(m) => k(Map.get(m#id, Ref.get(imgBytesRef)))
                        case None    => k(None)
                    }
                }
                def listProductImages(pid, k) =
                    k(List.filter(m -> m#productId == pid, Ref.get(imgsRef)))
                def findProductImageById(imgId, k) =
                    k(Map.get(imgId, Ref.get(imgBytesRef)))
                def addProductImage(pid, mime, data, altText, k) = {
                    let id = Ref.get(nextImgId);
                    Ref.put(id + 1i64, nextImgId);
                    let meta: ProductImageMeta = {
                        id = id, productId = pid, imageKey = "products/${pid}/img-${id}",
                        mime = mime, altText = altText, position = Int64.clampToInt32(min = 1, max = 999, id)
                    };
                    Ref.transform(xs -> List.append(xs, meta :: Nil), imgsRef);
                    Ref.transform(m -> Map.insert(id, { mime = mime, data = data }, m), imgBytesRef);
                    Ref.transform(ps -> List.map(p -> if (p#id == pid) { hasImage = true | p } else p, ps), prodsRef);
                    k(id)
                }
                def deleteProductImage(imgId, k) = {
                    let before = List.length(Ref.get(imgsRef));
                    Ref.transform(xs -> List.filter(m -> m#id != imgId, xs), imgsRef);
                    Ref.transform(m -> Map.remove(imgId, m), imgBytesRef);
                    k(List.length(Ref.get(imgsRef)) < before)
                }
                def createProduct(spec, k) = {
                    let pid = Ref.get(nextProdId);
                    Ref.put(pid + 1i64, nextProdId);
                    let defSpec: NewVariant = {
                        productId = pid, title = "Default", sku = spec#sku,
                        option1 = "Default", option2 = "", priceCents = spec#priceCents,
                        compareAtPriceCents = spec#compareAtPriceCents, costCents = spec#priceCents / 2i64,
                        stock = spec#stock, trackInventory = true, weightGrams = 250
                    };
                    let vid = InventoryStore.createVariant(defSpec);
                    let prod: Product = {
                        id = pid, sku = spec#sku, slug = spec#slug, name = spec#name,
                        category = spec#category, vendor = spec#vendor, status = spec#status,
                        tags = spec#tags, description = spec#description,
                        metaTitle = spec#metaTitle, metaDescription = spec#metaDescription,
                        priceCents = spec#priceCents, compareAtPriceCents = spec#compareAtPriceCents,
                        stock = spec#stock, hasImage = Option.nonEmpty(spec#image), imageKey = None,
                        defaultVariantId = vid, variantCount = 1
                    };
                    Ref.transform(xs -> List.append(xs, prod :: Nil), prodsRef);
                    k(pid)
                }
                def updateProduct(pid, inp, k) = {
                    let found = List.find(p -> p#id == pid, Ref.get(prodsRef));
                    match found {
                        case None => k(None)
                        case Some(old) =>
                            let updated: Product = {
                                name = inp#name, category = inp#category, vendor = inp#vendor,
                                status = inp#status, tags = inp#tags, description = inp#description,
                                metaTitle = inp#metaTitle, metaDescription = inp#metaDescription,
                                priceCents = inp#priceCents, compareAtPriceCents = inp#compareAtPriceCents
                                | old
                            };
                            Ref.transform(xs -> List.map(p -> if (p#id == pid) updated else p, xs), prodsRef);
                            k(Some(updated))
                    }
                }
                def updateProductStatus(pid, st, k) = {
                    let exists = List.exists(p -> p#id == pid, Ref.get(prodsRef));
                    Ref.transform(xs -> List.map(p -> if (p#id == pid) { status = st | p } else p, xs), prodsRef);
                    k(exists)
                }
                def deleteProduct(pid, k) = {
                    let before = List.length(Ref.get(prodsRef));
                    Ref.transform(xs -> List.filter(p -> p#id != pid, xs), prodsRef);
                    k(List.length(Ref.get(prodsRef)) < before)
                }
                def updateStock(pid, newStock, k) = {
                    let clamped = Int32.max(0, newStock);
                    let exists = List.exists(p -> p#id == pid, Ref.get(prodsRef));
                    Ref.transform(xs -> List.map(p -> if (p#id == pid) { stock = clamped | p } else p, xs), prodsRef);
                    match InventoryStore.findDefaultVariant(pid) {
                        case Some(v) =>
                            let _ = InventoryStore.setVariantStock(v#id, clamped, "correction", "Main Warehouse", "Quick stock update");
                            ()
                        case None => ()
                    };
                    k(exists)
                }
                def listCategories(k) = k(Ref.get(catsRef))
                def createCategory(slug, name, desc, k) = {
                    let id = Ref.get(nextCatId);
                    Ref.put(id + 1i64, nextCatId);
                    let c: Category = { id = id, slug = slug, name = name, description = desc, position = Int64.clampToInt32(min = 1, max = 999, id), parentId = None };
                    Ref.transform(xs -> List.append(xs, c :: Nil), catsRef);
                    k(id)
                }
                def createSubCategory(slug, name, desc, parentOpt, k) = {
                    let id = Ref.get(nextCatId);
                    Ref.put(id + 1i64, nextCatId);
                    let c: Category = { id = id, slug = slug, name = name, description = desc, position = Int64.clampToInt32(min = 1, max = 999, id), parentId = parentOpt };
                    Ref.transform(xs -> List.append(xs, c :: Nil), catsRef);
                    k(id)
                }
                def deleteCategory(id, k) = {
                    let before = List.length(Ref.get(catsRef));
                    Ref.transform(xs -> List.filter(c -> c#id != id, xs), catsRef);
                    k(List.length(Ref.get(catsRef)) < before)
                }
            }
        }

    def defaultSeedCategories(): List[Category] = {
        let base = List.zipWithIndex(Money.defaultCategories()) |> List.map(match (idx, (slug, name, desc)) -> {
            id = Int32.toInt64(idx + 1), slug = slug, name = name, description = desc, position = idx + 1, parentId = None
        });
        let sub: Category = {
            id = 5i64, slug = "studio-audio", name = "Studio Monitors & IEMs",
            description = "Reference-grade in-ear monitors and studio acoustic gear.", position = 10, parentId = Some(1i64)
        };
        List.append(base, sub :: Nil)
    }

    def expandCategorySlugsPure(selectedSlug: String, cats: List[Category]): List[String] = {
        let trimmed = String.trim(selectedSlug);
        match List.find(c -> c#slug == trimmed, cats) {
            case None => trimmed :: Nil
            case Some(parent) =>
                let childSlugs = cats
                    |> List.filter(c -> c#parentId == Some(parent#id))
                    |> List.map(c -> c#slug);
                trimmed :: childSlugs
        }
    }

    def filterProductsPure(filter: CatalogFilter, cats: List[Category], prods: List[Product]): List[Product] =
        prods
            |> List.filter(p -> match filter#category {
                case Some(c) if not String.isEmpty(String.trim(c)) =>
                    List.memberOf(p#category, expandCategorySlugsPure(c, cats))
                case _ => true
            })
            |> List.filter(p -> match filter#tag {
                case Some(t) => String.contains({substr = String.toLowerCase(t)}, String.toLowerCase(p#tags))
                case None    => true
            })
            |> List.filter(p -> match filter#search {
                case Some(q) =>
                    let lq = String.toLowerCase(q);
                    String.contains({substr = lq}, String.toLowerCase(p#name)) or
                    String.contains({substr = lq}, String.toLowerCase(p#description)) or
                    String.contains({substr = lq}, String.toLowerCase(p#sku)) or
                    String.contains({substr = lq}, String.toLowerCase(p#tags))
                case None => true
            })
            |> List.filter(p -> match filter#minPriceCents {
                case Some(mn) => p#priceCents >= mn
                case None     => true
            })
            |> List.filter(p -> match filter#maxPriceCents {
                case Some(mx) => p#priceCents <= mx
                case None     => true
            })
            |> List.filter(p -> if (filter#inStockOnly) p#stock > 0 else true)

    def sortProductsPure(sort: String, prods: List[Product]): List[Product] =
        match sort {
            case "price_asc"  => List.sortWith((a, b) -> a#priceCents <=> b#priceCents, prods)
            case "price_desc" => List.sortWith((a, b) -> b#priceCents <=> a#priceCents, prods)
            case "newest"     => List.sortWith((a, b) -> b#id <=> a#id, prods)
            case "name"       => List.sortWith((a, b) -> a#name <=> b#name, prods)
            case _            => List.sortWith((a, b) -> a#id <=> b#id, prods)
        }

}
