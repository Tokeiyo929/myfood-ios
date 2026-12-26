import SwiftUI
import PhotosUI

// MARK: - 详情视图

struct DetailView: View {
    let recordId: Int
    @Environment(AppModel.self) private var app
    @State private var showDeleteConfirm = false
    @State private var pendingSwitch: Int?
    @State private var showSwitchConfirm = false

    var body: some View {
        @Bindable var vm = app.detail
        Group {
            if app.detail.loaded {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        stripSection
                        basicSection
                        flavorSection
                        commentSection
                        ingredientSection
                        actionSection
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 24)
                }
                .scrollDismissesKeyboard(.interactively)
                .tapToDismissKeyboard()
            } else {
                if let error = vm.loadError {
                    ContentUnavailableView {
                        Label("无法打开记录", systemImage: "exclamationmark.triangle")
                    } description: { Text(error) } actions: {
                        Button("重试") { Task { await vm.loadAll() } }
                    }
                } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            }
        }
        .disabled(vm.saving)
        .overlay { if vm.saving { ProgressView().padding().background(.regularMaterial, in: Capsule()) } }
        .navigationTitle("详情")
        .navigationBarTitleDisplayMode(.inline)
        .toast($vm.toast)
        .keyboardDoneBar()
        .task(id: recordId) {
            guard !vm.loaded else { return }
            vm.open(recordId: recordId)
            await vm.loadAll()
        }
        .onDisappear { vm.voice.cancel() }
        .confirmationDialog("确定要删除这条记录吗？此操作不可恢复", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
            Button("删除", role: .destructive) { vm.deleteCurrent() }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("从相册选择") { vm.choosePhoto(for: vm.recordId, camera: false, mode: .replace) }
                    Button("拍照") { vm.choosePhoto(for: vm.recordId, camera: true, mode: .replace) }
                } label: { Label("更换照片", systemImage: "camera") }
                .disabled(!vm.loaded || vm.saving)
            }
        }
        .photosPicker(isPresented: $vm.showingPhotoPicker, selection: $vm.pickedItem, matching: .images, preferredItemEncoding: .current)
        .onChange(of: vm.pickedItem) { _, item in vm.handlePickedItem(item) }
        .fullScreenCover(isPresented: $vm.showingCamera) {
            CameraPicker { image in
                vm.receivePhoto(image)
            }
            .ignoresSafeArea()
        }
        .fullScreenCover(isPresented: $vm.ocrPresented) {
            if let ocr = vm.ocrVM {
                OCRPanelView(ocr: ocr) { vm.closeOcr() }
                    .presentationBackground(.black.opacity(0.6))
            }
        }
    }

    private var stripSection: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 8) {
                ForEach(app.detail.stripRecords.map { DecoratedRecord(record: $0) }, id: \.id) { row in
                    let rid = row.id
                    let rec = row.record
                    Button {
                        guard rid != app.detail.recordId else { return }
                        if app.detail.hasUnsavedChanges {
                            pendingSwitch = rid
                            showSwitchConfirm = true
                        } else { app.detail.selectRecord(rid) }
                    } label: {
                        VStack(spacing: 3) {
                            RemoteImage(path: rec["image_path"] as? String)
                                .frame(width: 96, height: 96)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10)
                                        .stroke(rid == app.detail.recordId ? Theme.primary : .clear, lineWidth: 2)
                                )
                            Text((rec["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "未命名")
                                .font(.system(size: 11))
                                .lineLimit(1)
                                .frame(width: 96)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(rid == app.detail.recordId ? .isSelected : [])
                    .contextMenu {
                        Button("从相册选择") { app.detail.choosePhoto(for: rid, camera: false, mode: .replace) }
                        Button("拍照") { app.detail.choosePhoto(for: rid, camera: true, mode: .replace) }
                    }
                }
            }
            .padding(.vertical, 4)
        }
        .confirmationDialog("当前修改还没有保存", isPresented: $showSwitchConfirm, titleVisibility: .visible) {
            Button("放弃修改并切换", role: .destructive) {
                if let pendingSwitch { app.detail.selectRecord(pendingSwitch) }
            }
            Button("继续编辑", role: .cancel) {}
        }
    }

    private var basicSection: some View {
        @Bindable var vm = app.detail
        return section("基本信息") {
            HStack {
                Spacer()
                Menu {
                    Button("从相册识别") { vm.choosePhoto(for: vm.recordId, camera: false, mode: .ocr) }
                    Button("拍照识别") { vm.choosePhoto(for: vm.recordId, camera: true, mode: .ocr) }
                } label: {
                    Text("📷 OCR识别")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.primary)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.primary.opacity(0.5)))
                }
            }
            field("产品名称", text: $vm.name)
            field("品牌", text: $vm.brandName)
            field("原产地(选填,如丹东)", text: $vm.originCountry)
            field("制造商(选填)", text: $vm.manufacturer)
            HStack(spacing: 8) {
                field("克重(选填,单位克)", text: $vm.weightG, number: true)
                field("同伴(选填)", text: $vm.companions)
            }
            HStack(spacing: 8) {
                field("原价", text: $vm.priceOrig, number: true)
                field("折扣价(选填)", text: $vm.priceDisc, number: true)
            }
            freshnessPicker(vm)
            nutritionFlagsPicker(vm)
            HStack(spacing: 8) {
                Text("值不值得").font(.system(size: 14, weight: .bold))
                Button {
                    vm.worthIt = vm.worthIt == "yes" ? "" : "yes"
                } label: {
                    Text("值").font(.system(size: 14, weight: .bold))
                        .padding(.horizontal, 14).padding(.vertical, 6)
                        .background(vm.worthDisplay.yes ? Theme.primary : Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
                        .foregroundStyle(vm.worthDisplay.yes ? Color.white : Theme.primary)
                }
                .buttonStyle(.plain)
                Button {
                    vm.worthIt = vm.worthIt == "no" ? "" : "no"
                } label: {
                    Text("不值").font(.system(size: 14, weight: .bold))
                        .padding(.horizontal, 14).padding(.vertical, 6)
                        .background(vm.worthDisplay.no ? Theme.bad : Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
                        .foregroundStyle(vm.worthDisplay.no ? Color.white : Theme.bad)
                }
                .buttonStyle(.plain)
                Spacer()
            }
            HStack(spacing: 6) {
                Text("复购").font(.system(size: 14, weight: .bold))
                Text("\(vm.currentRepurchase) 次").font(.system(size: 14))
                Spacer()
                Text(vm.prevRecordLabel).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            field("搜索产品类别", text: $vm.categorySearch)
                .onChange(of: vm.categorySearch) { _, q in vm.onCategorySearch(q) }
            if !vm.categorySuggestions.isEmpty {
                FlowChips(items: vm.categorySuggestions) { vm.pickCategory($0) }
            }
            if !vm.selectedCategory.isEmpty {
                ChipView(text: "✕ \(vm.selectedCategory)") { vm.selectedCategory = "" }
            }
        }
    }

    private var flavorSection: some View {
        @Bindable var vm = app.detail
        return section("味道与偏好") {
            HStack(alignment: .top, spacing: 12) {
                FlavorWheelView(levels: $vm.flavorLevels)
                .aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: 180)
                PreferenceTrackView(
                    selectedLevel: app.detail.currentPref?.level,
                    onLevel: { app.detail.setPrefLevel($0) }
                )
                .frame(maxWidth: 130)
                .frame(height: 170)
            }
            Button("↻ 重置") { app.detail.resetFlavors() }
                .font(.system(size: 14))
                .foregroundStyle(Theme.primary)
                .frame(maxWidth: .infinity)
                .buttonStyle(.plain)
        }
    }

    private var commentSection: some View {
        @Bindable var vm = app.detail
        return section("评论") {
            ForEach(Array(vm.comments.enumerated()), id: \.offset) { idx, comment in
                HStack(alignment: .top, spacing: 8) {
                    Text("· " + comment)
                        .font(.system(size: 14))
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
                        .onTapGesture { vm.editComment(idx) }
                        .accessibilityAddTraits(.isButton)
                        .accessibilityHint("编辑这条评论")
                    Button("删除") { vm.deleteComment(idx) }
                        .font(.system(size: 13))
                        .foregroundStyle(.red)
                        .buttonStyle(.plain)
                }
            }
            HStack(alignment: .bottom, spacing: 8) {
                ZStack(alignment: .topLeading) {
                    TextEditor(text: $vm.commentInput)
                        .font(.system(size: 14))
                        .scrollContentBackground(.hidden)
                        .frame(minHeight: 60)
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(white: 0.85)))
                    if vm.commentInput.isEmpty {
                        Text("添加评论").font(.body).foregroundStyle(Color(.placeholderText)).padding(10).allowsHitTesting(false)
                    }
                }
                VoiceButtonView(recording: vm.recording, onStart: { vm.startVoice() }, onEnd: { vm.stopVoice() })
            }
            Button {
                vm.saveDetail()
            } label: {
                Text(vm.editingCommentIndex == nil ? "保存记录和评论" : "保存记录并完成编辑")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity).frame(height: 36)
                    .background(Theme.primary, in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
        }
    }

    private var ingredientSection: some View {
        @Bindable var vm = app.detail
        return section("原料") {
            HStack(spacing: 8) {
                field("原料", text: $vm.ingredientSearch)
                field("含量%", text: $vm.ingredientAmount, number: true)
                    .frame(width: 90)
            }
            if let p = vm.ingredientPreview {
                let label = "＋ 确认添加：\(p.name)" + (p.amount.isEmpty ? "" : " (\(p.amount)%)")
                Button(label) {
                    vm.confirmIngredient()
                }
                .font(.system(size: 13))
                .foregroundStyle(Theme.primary)
                .buttonStyle(.plain)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), alignment: .leading)]) {
                ForEach(Array(vm.ingredients.enumerated()), id: \.offset) { index, item in
                    if let name = item["name"] as? String {
                        let amount = (item["amount"] as? NSNumber)?.stringValue ?? item["amount"] as? String ?? ""
                        ChipView(text: "✕ " + name + (amount.isEmpty ? "" : " (\(amount)%)")) {
                            if vm.ingredients.indices.contains(index) { vm.ingredients.remove(at: index) }
                        }
                        .accessibilityLabel("移除原料 \(name)")
                    }
                }
            }
        }
    }

    private var actionSection: some View {
        HStack(spacing: 12) {
            Button { app.detail.saveDetail() } label: {
                Text("保存")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity).frame(height: 44)
                    .background(Theme.primary, in: RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(.plain)
            .disabled(!app.detail.canSave)
            Button { showDeleteConfirm = true } label: {
                Text("删除")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity).frame(height: 44)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(.plain)
        }
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 15, weight: .bold))
            content()
        }
    }

    // 新鲜度单选：四选一、非必填；再次轻点已选项即清除
    private func freshnessPicker(_ vm: DetailViewModel) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("新鲜度").font(.system(size: 14, weight: .bold))
                Text("选填").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), alignment: .leading)], alignment: .leading, spacing: 8) {
                ForEach(FoodFreshness.allCases) { item in
                    let selected = vm.freshness == item.rawValue
                    Button {
                        vm.freshness = selected ? "" : item.rawValue
                    } label: {
                        HStack(spacing: 4) {
                            if selected {
                                Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
                            }
                            Text(item.label)
                                .font(.system(size: 13, weight: selected ? .semibold : .regular))
                                .lineLimit(1)
                        }
                        .foregroundStyle(selected ? Color.white : Theme.primary)
                        .padding(.horizontal, 12)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .background(selected ? Theme.primary : Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(selected ? Theme.primary : Color(.separator)))
                    }
                .buttonStyle(.plain)
                .accessibilityLabel("新鲜度 \(item.label)")
                .accessibilityHint(selected ? "再次轻点清除选择" : "选择\(item.label)")
                .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
    }

    // 营养标记多选：高糖/高油选中红色、高蛋白选中绿色，未选中三者同款中性灰；再次轻点取消
    private func nutritionFlagsPicker(_ vm: DetailViewModel) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("营养标记").font(.system(size: 14, weight: .bold))
                Text("选填,可多选").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), alignment: .leading)], alignment: .leading, spacing: 8) {
                ForEach(NutritionFlag.allCases) { item in
                    let selected = vm.nutritionFlags.contains(item.rawValue)
                    Button {
                        if selected {
                            vm.nutritionFlags.remove(item.rawValue)
                        } else {
                            vm.nutritionFlags.insert(item.rawValue)
                        }
                    } label: {
                        HStack(spacing: 4) {
                            if selected {
                                Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
                            }
                            Text(item.label)
                                .font(.system(size: 13, weight: selected ? .semibold : .regular))
                                .lineLimit(1)
                        }
                        .foregroundStyle(selected ? Color.white : Theme.primary)
                        .padding(.horizontal, 12)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .background(selected ? (item.isGood ? Theme.excellent : Theme.bad) : Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(selected ? (item.isGood ? Theme.excellent : Theme.bad) : Color(.separator)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("营养标记 \(item.label)")
                    .accessibilityHint(selected ? "再次轻点取消标记" : "标记\(item.label)")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
    }

    private func field(_ ph: String, text: Binding<String>, number: Bool = false) -> some View {
        TextField(ph, text: text)
            .font(.system(size: 14))
            .keyboardType(number ? .numbersAndPunctuation : .default)
            .submitLabel(.done)
            .onSubmit { hideKeyboard() } // 表单字段 Return 直接收起
            .padding(.horizontal, 10)
            .frame(height: 40)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(white: 0.88)))
    }
}
