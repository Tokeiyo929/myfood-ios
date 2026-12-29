import Foundation

// ============ git 式同步 Diff 引擎 ============
// 三方对比模型（对齐 git）：
//   快照 synced.json = 上次同步完成时的远端状态（base）
//   本地 records 缓存 + 离线队列 = 工作区（ours）
//   暂存 remote.json = 静默拉取的远端现状（theirs，只存不应用，等同 git fetch）
// ↑pendingCount = 本地待推送；↓ = 远端新增/变化/删除；⚠ = 同一条记录两边都改（整条二选一解决）。
// 只有首轮基线允许按缺失判断删除。增量中仅采纳服务端显式删除的 ID。

struct FoodChanges {
    static let storageError = APIError(message: "同步数据写入失败，请检查本机存储空间")
    static let checkpoint = "food-sync-v1.json"
    let full: Bool
    var epoch: String
    var cursor: Int
    var items: [[String: Any]] = []
    var deleted = Set<Int>()
    var categories: [[String: Any]]?
    var count: Int { items.count + deleted.count }
    var hasChanges: Bool { full || count > 0 || categories != nil }

    static func savedCursor() -> (String, Int)? {
        guard let state = OfflineStore.loadJSON(name: checkpoint) as? [String: Any],
              let epoch = state["epoch"] as? String, UUID(uuidString: epoch) != nil,
              let cursor = state["cursor"] as? Int, cursor > 0,
              ["records.json", "synced.json", "categories.json"].allSatisfy({
                  FileManager.default.fileExists(atPath: OfflineStore.dir.appendingPathComponent($0).path)
              }) else { return nil }
        return (epoch, cursor)
    }

    func commitCursor() throws {
        guard OfflineStore.saveJSONSync(["epoch": epoch, "cursor": cursor], name: Self.checkpoint)
        else { throw Self.storageError }
    }

    @MainActor
    static func pull(progress: (Int, Int) -> Void) async throws -> FoodChanges {
        let saved = savedCursor()
        do { return try await download(from: saved, progress: progress) }
        catch let error as APIError where error.statusCode == 409 && saved != nil {
            // 仅数据库明确拒绝旧游标时才重建，普通断网或鉴权失败不得回退全量。
            return try await download(from: nil, progress: progress)
        }
    }

    @MainActor
    private static func download(from saved: (String, Int)?, progress: (Int, Int) -> Void) async throws -> FoodChanges {
        let start = saved?.1 ?? 0
        var batch = FoodChanges(full: saved == nil, epoch: saved?.0 ?? "", cursor: start)
        var updated: [Int: [String: Any]] = [:]
        let invalid = APIError(message: "增量数据不完整，请重试")
        var previousHead = start
        while true {
            try Task.checkCancellation()
            var path = "/api/food-sync?after=\(batch.cursor)"
            if !batch.epoch.isEmpty { path += "&epoch=" + batch.epoch }
            let response = try await API.request(path)
            try Task.checkCancellation()
            guard let epoch = response["epoch"] as? String, UUID(uuidString: epoch) != nil,
                  batch.epoch.isEmpty || batch.epoch == epoch,
                  let cursor = response["cursor"] as? Int, cursor >= batch.cursor,
                  let head = response["head"] as? Int, head >= previousHead, cursor <= head,
                  let more = response["more"] as? Bool, more == (cursor < head),
                  let items = response["items"] as? [[String: Any]],
                  let deleted = response["deleted"] as? [Int] else { throw invalid }
            var pageIDs = Set<Int>()
            for item in items {
                guard let id = item["id"] as? Int, id > 0, pageIDs.insert(id).inserted,
                      item["name"] is String, item["modify_at"] is [String] else { throw invalid }
                batch.deleted.remove(id)
                updated[id] = item
            }
            for id in deleted {
                guard id > 0, pageIDs.insert(id).inserted else { throw invalid }
                updated.removeValue(forKey: id)
                batch.deleted.insert(id)
            }
            if let raw = response["categories"] {
                guard let categories = raw as? [[String: Any]], categories.allSatisfy({ $0["name"] is String })
                else { throw invalid }
                batch.categories = categories
            }
            let received = pageIDs.count + (response["categories"] == nil ? 0 : 1)
            guard received <= cursor - batch.cursor,
                  received > 0 || (!more && cursor == batch.cursor) else { throw invalid }
            previousHead = head
            batch.cursor = cursor
            batch.epoch = epoch
            progress(cursor - start, head - start)
            if !more { break }
        }
        guard !batch.full || batch.categories != nil else { throw invalid }
        batch.items = Array(updated.values)
        return batch
    }
}

struct SyncFieldDiff: Identifiable {
    let key: String      // 字段 key（展示名见 SyncDiff.fieldLabel）
    let local: String
    let remote: String
    var id: String { key }
}

// 记录级冲突（foods）
struct FoodConflict: Identifiable {
    let id: Int                   // 服务端记录 id
    let name: String
    let localKind: String         // 有修改 | 已删除
    let remoteKind: String
    let fields: [SyncFieldDiff]   // 本地现值 vs 远端现值的差异明细
}

struct SyncDiffState {
    var pendingCount = 0
    var remoteChangedIds: [Int] = []      // 远端新增或有变化的记录
    var remoteDeletedIds: [Int] = []      // 远端已删除的记录
    var conflicts: [FoodConflict] = []

    var conflictIds: Set<Int> { Set(conflicts.map(\.id)) }
    var remoteChangeCount: Int {
        remoteChangedIds.count + remoteDeletedIds.count
    }
    var hasDiff: Bool { pendingCount > 0 || remoteChangeCount > 0 || !conflicts.isEmpty }
}

enum SyncDiff {
    enum Resolution { case local, remote }

    private static let snapshotFile = "synced.json"
    private static let stashFile = "remote.json"
    // 参与 diff 的记录字段；modify_at/repurchase 是服务端派生（复购计数）、id/client_key 是身份，不比较
    static let foodDiffFields = ["name", "brand_name", "price", "categories", "ingredients",
                                 "flavors", "preference", "worth_it", "freshness", "comment",
                                 "category_rank", "image_path", "image_metadata",
                                 "origin_country", "manufacturer",
                                 "nutrition_flags", "weight_g", "companions"]

    // 在线编辑成功时快照会变化。若下载期间发生写入，不用较早的响应覆盖它。
    private(set) static var generation = 0

    static func apply(_ batch: FoodChanges) throws -> SyncDiffState {
        if !batch.hasChanges { return compute() }
        // 上次未解决的冲突保存在本机。无关变更不覆盖它们，更新版本则替换相应冲突。
        var candidates = batch.items
        var deleted = batch.deleted
        if !batch.full, let stash = OfflineStore.loadJSON(name: stashFile) as? [String: Any],
           let gone = stash["deleted"] as? [Int] {
            let changed = Set(batch.items.compactMap { $0["id"] as? Int }).union(deleted)
            candidates += (stash["foods"] as? [[String: Any]] ?? []).filter {
                guard let id = $0["id"] as? Int else { return false }
                return !changed.contains(id)
            }
            deleted.formUnion(gone.filter { !changed.contains($0) })
        }
        let diff = compute(remote: candidates, deleted: batch.full ? nil : deleted)
        try OfflineStore.applySync(batch)
        if batch.full || batch.count > 0 {
            guard rebuildSnapshot(foods: batch.items, deleted: batch.full ? nil : batch.deleted) else {
                throw FoodChanges.storageError
            }
        }
        let conflicts = diff.conflictIds
        if !conflicts.isEmpty {
            let unresolved = candidates.filter { conflicts.contains($0["id"] as? Int ?? 0) }
            let gone = conflicts.intersection(diff.remoteDeletedIds)
            guard OfflineStore.saveJSONSync(["foods": unresolved, "deleted": Array(gone)], name: stashFile)
            else { throw FoodChanges.storageError }
        } else {
            clearStash()
        }
        try batch.commitCursor()
        return diff
    }

    // MARK: 快照与暂存存取

    // 同步完成后以服务端真值重建快照；仍有未推送改动（待重试/冲突待解决）的记录保留旧基线，
    // 否则其冲突基线被覆盖，下次 compute 不再报 ⚠，drain 会静默推平本地改动
    @discardableResult
    static func rebuildSnapshot(foods: [[String: Any]], deleted: Set<Int>? = nil) -> Bool {
        let dirtyFoods = localDirtyFoodIds()
        let prevFoods = snapshotFoods()
        var f: [String: Any] = [:]
        if let deleted {
            for (id, rec) in prevFoods where !deleted.contains(id) || dirtyFoods.contains(id) {
                f[String(id)] = rec
            }
        }
        for r in foods {
            guard let id = r["id"] as? Int else { continue }
            if !dirtyFoods.contains(id) { f[String(id)] = normalizeFood(r) }
        }
        for id in dirtyFoods where f[String(id)] == nil { // 远端已删但本地有未推送改动：保留旧基线，维持 ⚠ 可见
            if let prev = prevFoods[id] { f[String(id)] = prev }
        }
        return saveSnapshot(foods: f)
    }

    static func stashRemote(foods: [[String: Any]]) {
        // 同步写：runManualSync/compute 紧跟着同步读 stash，write-behind 会读到旧文件
        OfflineStore.saveJSONSync(["time": Date().timeIntervalSince1970, "foods": foods], name: stashFile)
    }

    static func clearStash() {
        try? FileManager.default.removeItem(at: OfflineStore.dir.appendingPathComponent(stashFile))
    }

    // MARK: 规范化比较（图片签名 URL 参数会过期轮换，只比稳定 path）

    static func normalizeImage(_ v: Any) -> Any {
        guard var s = v as? String, !s.isEmpty else { return v }
        if let q = s.firstIndex(of: "?") { s = String(s[..<q]) } // 剥掉签名参数
        if let scheme = s.range(of: "://") { // 剥 scheme://host 只留 path：签名完整 URL 与上传返回的相对 key 归一可比
            let rest = s[scheme.upperBound...]
            if let slash = rest.firstIndex(of: "/") { s = String(rest[slash...]) }
        }
        while s.hasPrefix("/") { s.removeFirst() }
        return s
    }

    static func normalizeFood(_ r: [String: Any]) -> [String: Any] {
        var out: [String: Any] = [:]
        for k in foodDiffFields {
            guard let v = r[k] else { continue }
            out[k] = k == "image_path" ? normalizeImage(v) : v
        }
        if let price = out["price"] as? [Any] {
            out["price"] = price.map { part -> Any in
                if let s = part as? String, let n = Double(s), n.isFinite { return n }
                return part
            }
        }
        // worth_it 对齐服务端存法（worker worthItValue）：Bool/NSNull/缺失 → "yes"/"no"/""，否则快照与远端表单永不等
        if let b = out["worth_it"] as? Bool {
            out["worth_it"] = b ? "yes" : "no"
        } else if out["worth_it"] == nil || out["worth_it"] is NSNull {
            out["worth_it"] = ""
        }
        // freshness 是后加列：旧快照/旧缓存没有该 key，缺失按服务端默认空串归一，避免升级后全量误报"远端更新"
        if out["freshness"] == nil || out["freshness"] is NSNull { out["freshness"] = "" }
        // origin_country/manufacturer 同为后加列，同归一规则
        if out["origin_country"] == nil || out["origin_country"] is NSNull { out["origin_country"] = "" }
        if out["manufacturer"] == nil || out["manufacturer"] is NSNull { out["manufacturer"] = "" }
        // 营养标记/克重/同伴同为后加列；营养标记缺失按空数组归一（服务端 DEFAULT '[]'）
        if out["nutrition_flags"] == nil || out["nutrition_flags"] is NSNull { out["nutrition_flags"] = [] as [Any] }
        if out["weight_g"] == nil || out["weight_g"] is NSNull { out["weight_g"] = "" }
        if out["companions"] == nil || out["companions"] is NSNull { out["companions"] = "" }
        return out
    }

    static func jsonEqual(_ a: Any, _ b: Any) -> Bool {
        switch (a, b) {
        case (is NSNull, is NSNull): return true
        case (let x as NSNumber, let y as NSNumber): return x == y || x.doubleValue == y.doubleValue
        case (let x as String, let y as String): return x == y
        case (let x as [Any], let y as [Any]):
            return x.count == y.count && zip(x, y).allSatisfy { jsonEqual($0.0, $0.1) }
        case (let x as [String: Any], let y as [String: Any]):
            return x.count == y.count && x.allSatisfy { key, v in y[key].map { jsonEqual(v, $0) } ?? false }
        default: return false
        }
    }

    static func recordEqual(_ a: [String: Any], _ b: [String: Any]) -> Bool {
        guard a.count == b.count else { return false }
        return a.allSatisfy { k, v in b[k].map { jsonEqual(v, $0) } ?? false }
    }

    // MARK: 本地脏集（离线队列目标映射回记录 id；负数 id 不会出现在快照/远端，天然无冲突）

    static func localDirtyFoodIds() -> Set<Int> {
        var dirty: Set<Int> = []
        var byKey: [String: Int] = [:]
        for r in OfflineStore.cachedRecords(sorted: false) {
            if let k = r["client_key"] as? String, !k.isEmpty { byKey[k] = r["id"] as? Int ?? 0 }
        }
        for m in OfflineStore.pendingMutations() {
            switch m.kind {
            case "create":
                if let lid = m.localId { dirty.insert(lid) }
                if let k = m.clientKey, let rid = byKey[k] { dirty.insert(rid) }
            case "patch":
                if let sid = m.serverId { dirty.insert(sid) }
                if let k = m.clientKey, let rid = byKey[k] { dirty.insert(rid) }
            case "delete":
                if let sid = m.serverId { dirty.insert(sid) }
            default: break
            }
        }
        return dirty
    }

    static func localDeleteFoodIds() -> Set<Int> {
        Set(OfflineStore.pendingMutations().compactMap { $0.kind == "delete" ? $0.serverId : nil })
    }

    // MARK: 三方对比

    static func compute(remote: [[String: Any]]? = nil, deleted: Set<Int>? = nil) -> SyncDiffState {
        var st = SyncDiffState()
        st.pendingCount = OfflineStore.pendingCount()
        let stash = remote == nil ? OfflineStore.loadJSON(name: stashFile) as? [String: Any] : nil
        guard let stashFoods = remote ?? (stash?["foods"] as? [[String: Any]]) else { return st }
        let removed = deleted ?? (stash?["deleted"] as? [Int]).map { Set($0) }
        let baseFoods = snapshotFoods()
        let remoteFoodsById = Dictionary(stashFoods.compactMap { r in (r["id"] as? Int).map { ($0, r) } },
                                         uniquingKeysWith: { _, n in n })
        let recordsById = Dictionary(OfflineStore.cachedRecords(sorted: false).compactMap { r in (r["id"] as? Int).map { ($0, r) } },
                                     uniquingKeysWith: { _, n in n })
        let dirty = localDirtyFoodIds()
        let localDeletes = localDeleteFoodIds()

        var healedFoods: [[String: Any]] = [] // 自愈记录先收集，循环后批量并入快照（逐条全量写曾把主线程卡爆触发 watchdog 击杀）
        for r in stashFoods {
            guard let id = r["id"] as? Int else { continue }
            let norm = normalizeFood(r)
            if let base = baseFoods[id] {
                if !recordEqual(norm, base) {
                    // 三方判定：stash 与本地工作区一致 → 是自己已同步的内容，自愈陈旧快照，不误报 ↓
                    if let local = recordsById[id], recordEqual(norm, normalizeFood(local)) {
                        healedFoods.append(r)
                    } else {
                        st.remoteChangedIds.append(id)
                    }
                }
            } else if let local = recordsById[id], recordEqual(norm, normalizeFood(local)) {
                healedFoods.append(r) // 快照缺该 id 但本地已有同内容 → 自己推送的，补快照
            } else {
                st.remoteChangedIds.append(id) // 远端新增
            }
        }
        if let removed {
            let targets = Set(OfflineStore.pendingMutations().compactMap(\.serverId))
            st.remoteDeletedIds = removed.filter { baseFoods[$0] != nil || targets.contains($0) }.sorted()
        } else {
            for id in baseFoods.keys where remoteFoodsById[id] == nil { st.remoteDeletedIds.append(id) }
        }

        // 冲突 = 本地有未推送改动 ∩ 远端有变化（含删除）；双方都删除不算冲突（意图一致）
        for id in (Set(st.remoteChangedIds).union(st.remoteDeletedIds)).intersection(dirty).sorted() {
            let remote = remoteFoodsById[id]
            let local = recordsById[id]
            let localDeleted = localDeletes.contains(id)
            if localDeleted && remote == nil { continue }
            if local == nil && !localDeleted { continue } // 队列指向已不存在的记录且非删除，无从对比
            var fields: [SyncFieldDiff] = []
            if let remote, let localRec = local { // 本地已删/远端已删时无对等值可比，明细留空，靠 localKind/remoteKind 说明
                let normRemote = normalizeFood(remote)
                let normLocal = normalizeFood(localRec) // 本地侧同样归一，Bool worth_it/相对图片路径才可与远端可比
                for key in foodDiffFields {
                    switch (normLocal[key], normRemote[key]) {
                    case (nil, nil): continue
                    case (nil, let r?): fields.append(SyncFieldDiff(key: key, local: "（无）", remote: display(r)))
                    case (let l?, nil): fields.append(SyncFieldDiff(key: key, local: display(l), remote: "（无）"))
                    case (let l?, let r?):
                        if !jsonEqual(l, r) { fields.append(SyncFieldDiff(key: key, local: display(l), remote: display(r))) }
                    }
                }
            }
            let name = (local?["name"] as? String) ?? (remote?["name"] as? String) ?? ""
            st.conflicts.append(FoodConflict(
                id: id,
                name: name.isEmpty ? "记录 #\(id)" : name,
                localKind: localDeleted ? "已删除" : "有修改",
                remoteKind: remote == nil ? "已删除" : "有修改",
                fields: fields
            ))
        }

        // 自愈批量落盘：每轮 compute 只做 1-2 次全量序列化写，替代逐条 N 次
        if !healedFoods.isEmpty { snapshotUpsertFoods(healedFoods) }
        return st
    }

    // MARK: 应用远端变化（非冲突部分落到本地缓存；冲突项等解决后再动）

    @discardableResult
    static func applyRemoteChanges() -> Int {
        let st = compute()
        let conflicted = st.conflictIds
        guard let stashRaw = OfflineStore.loadJSON(name: stashFile) as? [String: Any] else { return 0 }
        let stashFoods = stashRaw["foods"] as? [[String: Any]] ?? []
        var applied = 0

        let changedIds = Set(st.remoteChangedIds).subtracting(conflicted)
        let changedRaw = stashFoods.filter { r in
            guard let id = r["id"] as? Int else { return false }
            return changedIds.contains(id)
        }
        if !changedRaw.isEmpty { OfflineStore.mergeRecords(changedRaw); applied += changedRaw.count }
        let deletable = Set(st.remoteDeletedIds).subtracting(conflicted)
        OfflineStore.removeRecords(ids: deletable)
        applied += deletable.count
        return applied
    }

    // MARK: 冲突解决（整条二选一）

    static func resolve(_ conflict: FoodConflict, choice: Resolution) {
        let targets = OfflineStore.pendingMutations().filter { m in
            switch m.kind {
            case "patch", "delete": return m.serverId == conflict.id
            default: return false
            }
        }
        let stashRaw = OfflineStore.loadJSON(name: stashFile) as? [String: Any]
        let stashFoods = stashRaw?["foods"] as? [[String: Any]] ?? []
        let remote = stashFoods.first { ($0["id"] as? Int) == conflict.id }
        let remoteGone = remote == nil
        defer {
            if let gone = stashRaw?["deleted"] as? [Int] {
                let remaining = stashFoods.filter { $0["id"] as? Int != conflict.id }
                let missing = gone.filter { $0 != conflict.id }
                if remaining.isEmpty && missing.isEmpty { clearStash() }
                else { OfflineStore.saveJSONSync(["foods": remaining, "deleted": missing], name: stashFile) }
            }
        }

        switch choice {
        case .remote:
            for m in targets {
                OfflineStore.removeMutation(uuid: m.uuid)
                SyncLog.mark(uuid: m.uuid, status: "cancelled")
            }
            if let remote {
                OfflineStore.upsertRecord(remote) // 覆盖/恢复为远端内容
                snapshotUpsertFood(remote)
            } else {
                OfflineStore.removeRecord(id: conflict.id)
                snapshotRemoveFood(id: conflict.id)
            }
            SyncLog.append(kind: "conflict", target: conflict.name,
                           detail: remoteGone ? "采用远端版本（接受删除）" : "采用远端版本", status: "synced")
        case .local:
            // 本地改动保留、队列照常推送；远端变化并入快照基线（git merge 语义）——
            // 否则下轮 compute 仍判"远端有变化∩本地有改动"，冲突永远清不掉，"用本地版本"形同虚设
            if let remote {
                snapshotUpsertFood(remote)
            } else {
                snapshotRemoveFood(id: conflict.id)
            }
            // 远端已删时把本地修改转为重建（create，原图不保证仍在，不带图）
            if remoteGone {
                for m in targets {
                    OfflineStore.removeMutation(uuid: m.uuid)
                    SyncLog.mark(uuid: m.uuid, status: "cancelled")
                }
                if var rec = OfflineStore.record(id: conflict.id) {
                    rec.removeValue(forKey: "id")
                    rec.removeValue(forKey: "client_key")
                    rec.removeValue(forKey: "image_path")
                    rec.removeValue(forKey: "image_metadata")
                    let key = UUID().uuidString
                    rec["client_key"] = key
                    let mutation = PendingMutation.create(record: rec, clientKey: key, localId: conflict.id, localImage: nil)
                    OfflineStore.enqueue(mutation) // localId=旧服务端 id，同步成功后 removeRecord+换新 id
                    SyncLog.append(kind: "create", target: conflict.name,
                                   detail: "远端已删除，本地版本转为重建（不带图片）", status: "pending", linkUUID: mutation.uuid)
                }
            }
            SyncLog.append(kind: "conflict", target: conflict.name, detail: "采用本地版本", status: "synced")
        }
    }

    // MARK: push 成功后的快照增量更新（防止自己推的内容被误报为"远端更新"）

    static func snapshotUpsertFood(_ rec: [String: Any]) {
        snapshotUpsertFoods([rec])
    }

    // 批量版：compute() 自愈循环专用——一次全量读改写。逐条调用时每条都是
    // "读整个快照+全量 JSONSerialization 校验+同步写盘"，N 条自愈曾把主线程卡过
    // scene-update 的 10s 死线被 watchdog 击杀（crash-nov11.ips 0x8BADF00D）
    static func snapshotUpsertFoods(_ recs: [[String: Any]]) {
        guard !recs.isEmpty else { return }
        let raw = snapshotRaw()
        var foods = raw["foods"] as? [String: Any] ?? [:]
        for rec in recs {
            if let id = rec["id"] as? Int { foods[String(id)] = normalizeFood(rec) }
        }
        saveSnapshot(foods: foods)
    }

    static func snapshotPatchFood(id: Int, fields: [String: Any]) {
        let raw = snapshotRaw()
        var foods = raw["foods"] as? [String: Any] ?? [:]
        var existing = foods[String(id)] as? [String: Any] ?? [:]
        // PATCH 只覆盖实际提交的字段，不能把其它字段重置成缺省值。
        for (k, v) in normalizeFood(fields) where fields[k] != nil { existing[k] = v }
        foods[String(id)] = existing
        saveSnapshot(foods: foods)
    }

    static func snapshotRemoveFood(id: Int) {
        let raw = snapshotRaw()
        var foods = raw["foods"] as? [String: Any] ?? [:]
        foods.removeValue(forKey: String(id))
        saveSnapshot(foods: foods)
    }

    // MARK: 展示

    static let fieldLabels = ["name": "名称", "brand_name": "品牌", "price": "价格", "categories": "类别",
                              "ingredients": "原料", "flavors": "味道", "preference": "偏好",
                              "worth_it": "值不值", "freshness": "新鲜度", "comment": "评论", "category_rank": "排名",
                              "image_path": "图片", "image_metadata": "图片信息",
                              "origin_country": "原产地", "manufacturer": "制造商",
                              "nutrition_flags": "营养标记", "weight_g": "克重", "companions": "同伴"]

    static func display(_ v: Any) -> String {
        func truncate(_ s: String) -> String { s.count > 80 ? String(s.prefix(80)) + "…" : s }
        switch v {
        case is NSNull: return "（空）"
        case let s as String: return truncate(s.isEmpty ? "（空）" : s)
        case let n as NSNumber:
            let type = String(cString: n.objCType)
            if type == "c" { return n.boolValue ? "是" : "否" }
            return n.doubleValue == Double(n.intValue) ? String(n.intValue) : String(n.doubleValue)
        case let a as [Any]:
            if let named = a as? [[String: Any]], !named.isEmpty, named.allSatisfy({ $0["name"] is String }) {
                return truncate(named.compactMap { $0["name"] as? String }.joined(separator: "、"))
            }
            return truncate(a.map { display($0) }.joined(separator: " / "))
        case let d as [String: Any]:
            return truncate(d.keys.sorted().map { "\($0): \(display(d[$0]!))" }.joined(separator: ", "))
        default:
            return truncate(String(describing: v))
        }
    }

    // MARK: 私有

    private static func snapshotRaw() -> [String: Any] {
        (OfflineStore.loadJSON(name: snapshotFile) as? [String: Any]) ?? [:]
    }

    private static func snapshotFoods() -> [Int: [String: Any]] {
        var out: [Int: [String: Any]] = [:]
        for (k, v) in (snapshotRaw()["foods"] as? [String: Any]) ?? [:] {
            // 旧快照可能缺后加字段：读取时归一，避免与带默认值的新远端永不等
            if let id = Int(k), let rec = v as? [String: Any] { out[id] = normalizeFood(rec) }
        }
        return out
    }

    @discardableResult
    private static func saveSnapshot(foods: [String: Any]) -> Bool {
        generation &+= 1
        return OfflineStore.saveJSONSync(["foods": foods], name: snapshotFile)
    }
}

// 冲突记录的队列项：同步引擎重放时跳过（留在队列等手动解决）
extension PendingMutation {
    func isConflicted(_ ids: Set<Int>) -> Bool {
        guard !ids.isEmpty else { return false }
        switch kind {
        case "patch", "delete": return serverId.map { ids.contains($0) } ?? false
        default: return false
        }
    }
}
