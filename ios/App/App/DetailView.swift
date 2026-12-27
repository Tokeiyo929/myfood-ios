import SwiftUI
import PhotosUI

struct DetailView: View {
    typealias Field = DetailViewModel.Field
    let recordId: Int
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var scheme
    @FocusState private var focus: Field?
    @State private var showDeleteConfirm = false
    @State private var pendingSwitch: Int?
    @State private var showLeaveConfirm = false
    @State private var expanded = false
    @State private var invalidField: Field?

    private var vm: DetailViewModel { app.detail }
    private var tint: Color { scheme == .dark ? Color.mint : Theme.primary }

    var body: some View {
        @Bindable var vm = app.detail
        let dirty = vm.hasUnsavedChanges
        Group {
            if vm.loaded {
                editor
            } else if let error = vm.loadError {
                ContentUnavailableView {
                    Label("无法打开记录", systemImage: "exclamationmark.triangle")
                } description: { Text(error) } actions: {
                    Button("重试") { Task { await vm.loadAll() } }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .disabled(vm.saving)
        .overlay { if vm.saving { ProgressView().padding().background(.regularMaterial, in: Capsule()) } }
        .navigationTitle(dirty ? "未保存" : "编辑记录")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(vm.saving || dirty)
        .toolbar(.hidden, for: .tabBar)
        .toolbar { actions(protectChanges: vm.saving || dirty) }
        .tint(tint)
        .toast($vm.toast)
        .task(id: recordId) {
            guard !vm.loaded else { return }
            vm.open(recordId: recordId)
            await vm.loadAll()
        }
        .onDisappear { vm.voice.cancel() }
        .confirmationDialog("删除这条记录？此操作不可恢复", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
            Button("删除记录", role: .destructive) { vm.deleteCurrent() }
        }
        .confirmationDialog("有修改尚未保存", isPresented: $showLeaveConfirm, titleVisibility: .visible) {
            Button(pendingSwitch == nil ? "保存并返回" : "保存并切换") { save(leaving: true) }
            Button("放弃修改", role: .destructive) { leave() }
            Button("继续编辑", role: .cancel) {}
        }
        .sheet(isPresented: $vm.showCategoryPicker) { DetailCategoryPicker(vm: vm) }
        .photosPicker(isPresented: $vm.showingPhotoPicker, selection: $vm.pickedItem, matching: .images, preferredItemEncoding: .current)
        .onChange(of: vm.pickedItem) { _, item in vm.handlePickedItem(item) }
        .fullScreenCover(isPresented: $vm.showingCamera) {
            CameraPicker { image in vm.receivePhoto(image) }.ignoresSafeArea()
        }
        .fullScreenCover(isPresented: $vm.ocrPresented) {
            if let ocr = vm.ocrVM {
                OCRPanelView(ocr: ocr) { vm.closeOcr() }
                    .presentationBackground(.black.opacity(0.6))
            }
        }
    }

    @ToolbarContentBuilder private func actions(protectChanges: Bool) -> some ToolbarContent {
        if protectChanges {
            ToolbarItem(placement: .topBarLeading) {
                Button("历史", systemImage: "chevron.backward") { requestLeave(nil) }
                    .labelStyle(.titleAndIcon)
                    .disabled(vm.saving)
            }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Menu {
                Button("从相册换图", systemImage: "photo") { vm.choosePhoto(for: vm.recordId, camera: false) }
                Button("拍照换图", systemImage: "camera") { vm.choosePhoto(for: vm.recordId, camera: true) }
                Divider()
                Button("删除记录", systemImage: "trash", role: .destructive) {
                    focus = nil
                    showDeleteConfirm = true
                }
            } label: { Label("更多", systemImage: "ellipsis.circle") }
            .disabled(!vm.loaded || vm.saving)
            Button("保存") { save() }
                .fontWeight(.semibold)
                .disabled(!vm.loaded || vm.saving || vm.recording)
        }
        ToolbarItemGroup(placement: .keyboard) {
            Button("上一项", systemImage: "chevron.up") { focus = adjacent(-1) }
                .disabled(adjacent(-1) == nil)
            Button("下一项", systemImage: "chevron.down") { focus = adjacent(1) }
                .disabled(adjacent(1) == nil)
            Spacer()
            Button("完成") { focus = nil }
        }
    }

    private func requestLeave(_ id: Int?) {
        guard !vm.saving, id != vm.recordId else { return }
        focus = nil
        pendingSwitch = id
        if vm.hasUnsavedChanges { showLeaveConfirm = true }
        else { leave() }
    }

    private func leave() {
        if let id = pendingSwitch {
            vm.selectRecord(id)
            invalidField = nil
            expanded = false
        } else {
            dismiss()
        }
    }

    private func save(leaving: Bool = false) {
        if let issue = vm.validationIssue {
            reveal(issue)
            return
        }
        focus = nil
        invalidField = nil
        vm.saveDetail { if leaving { leave() } }
    }

    private func reveal(_ issue: DetailViewModel.Issue) {
        vm.page = issue.field.page
        invalidField = issue.field
        // 先挂载目标页的输入框，再让系统滚动到光标位置。
        if issue.field == .preference { vm.toast = issue.message }
        DispatchQueue.main.async { focus = issue.field }
    }

    private var fields: [Field] {
        switch vm.page {
        case .basic:
            var order: [Field] = [.name, .brand, .original, .discount, .weight]
            if expanded { order += [.origin, .manufacturer] }
            return order + [.companions]
        case .taste: return [.comment]
        case .ingredients: return [.ingredient, .amount]
        }
    }

    private func adjacent(_ offset: Int, from field: Field? = nil) -> Field? {
        let order = fields
        guard let field = field ?? focus, let index = order.firstIndex(of: field),
              order.indices.contains(index + offset) else { return nil }
        return order[index + offset]
    }

    private var editor: some View {
        @Bindable var vm = app.detail
        return VStack(spacing: 0) {
            if focus == nil {
                DetailRecordStrip(vm: vm) { requestLeave($0) }
                    .padding(.vertical, 10)
            }
            Picker("编辑分区", selection: $vm.page) {
                ForEach(DetailViewModel.Page.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.bottom, 4)
            .onChange(of: vm.page) { _, page in
                if focus?.page != page { focus = nil }
            }

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        switch vm.page {
                        case .basic: basic
                        case .taste: taste
                        case .ingredients: ingredients
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, 30)
                }
                .id(vm.page)
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: focus) { _, field in
                    guard let field else { return }
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(field, anchor: .center) }
                }
            }
            .id(vm.recordId)
        }
        .frame(maxWidth: 700)
        .frame(maxWidth: .infinity)
        .background(Theme.listBackground)
    }

    // MARK: - 基本信息

    @ViewBuilder private var basic: some View {
        @Bindable var vm = app.detail
        group("商品", accessory: { scanMenu }) {
            field(.name, "名称", $vm.name, prompt: "填写食物名称")
            Divider()
            field(.brand, "品牌", $vm.brandName)
            Divider()
            Button {
                focus = nil
                vm.showCategoryPicker = true
            } label: {
                HStack {
                    label("类别")
                    Text(vm.selectedCategory.isEmpty ? "选择类别" : vm.selectedCategory)
                        .foregroundStyle(vm.selectedCategory.isEmpty ? Color.secondary : .primary)
                    Spacer()
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .frame(minHeight: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Divider()
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 12))
            layout {
                field(.original, "原价", $vm.priceOrig, unit: "元")
                if !typeSize.isAccessibilitySize { Divider().frame(height: 22) }
                field(.discount, "折扣价", $vm.priceDisc, unit: "元")
            }
            Divider()
            field(.weight, "克重", $vm.weightG, unit: "克")
            Divider()
            Button {
                if focus == .origin || focus == .manufacturer { focus = nil }
                withAnimation { expanded.toggle() }
            } label: {
                HStack {
                    Text("产地与制造商")
                    Spacer()
                    if !expanded {
                        Text([vm.originCountry, vm.manufacturer].filter { !$0.isEmpty }.joined(separator: " · "))
                            .foregroundStyle(.secondary).lineLimit(1)
                    }
                    Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.footnote.weight(.semibold))
                }
                .font(.subheadline)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(tint)
            if expanded {
                Divider()
                field(.origin, "原产地", $vm.originCountry)
                Divider()
                field(.manufacturer, "制造商", $vm.manufacturer)
            }
        }
        group("我的评价", accessory: {
            Text("复购 \(vm.currentRepurchase) 次").font(.footnote).foregroundStyle(.secondary)
        }) {
            choices("偏好", count: AppConfig.shared?.preferences.count ?? 3) {
                ForEach(AppConfig.shared?.preferences ?? [], id: \.value) { pref in
                    DetailChoice(label: pref.label, selected: vm.currentPref?.value == pref.value) {
                        vm.setPrefLevel(pref.level)
                    }
                }
            }
            .id(Field.preference)
            warning(.preference)
            Divider()
            choices("性价比", count: 2) {
                DetailChoice(label: "值", selected: vm.worthIt == "yes") {
                    vm.worthIt = vm.worthIt == "yes" ? "" : "yes"
                }
                DetailChoice(label: "不值", selected: vm.worthIt == "no", color: Theme.bad) {
                    vm.worthIt = vm.worthIt == "no" ? "" : "no"
                }
            }
            Divider()
            field(.companions, "同伴", $vm.companions, prompt: "和谁一起吃")
        }
        if !vm.prevRecordLabel.isEmpty {
            Text(vm.prevRecordLabel).font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 12)
        }
    }

    // MARK: - 口味与评论

    @ViewBuilder private var taste: some View {
        @Bindable var vm = app.detail
        group(vm.editingCommentIndex == nil ? "写评论" : "编辑评论", accessory: {
            if vm.editingCommentIndex != nil {
                Button("取消编辑") { vm.cancelCommentEdit(); focus = nil }
            } else {
                Text(vm.recording ? "正在听…" : "按住话筒说话").font(.footnote).foregroundStyle(.secondary)
            }
        }) {
            HStack(alignment: .bottom, spacing: 12) {
                TextField("记下这次的感受", text: $vm.commentInput, axis: .vertical)
                    .lineLimit(3...6)
                    .focused($focus, equals: .comment)
                    .id(Field.comment)
                VoiceButtonView(recording: vm.recording, onStart: { vm.startVoice() }, onEnd: { vm.stopVoice() })
            }
            .padding(.vertical, 12)
            if vm.editingCommentIndex != nil && vm.commentInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text("保存后将删除这条评论").font(.footnote).foregroundStyle(.red).padding(.bottom, 10)
            }
        }
        group("口味", accessory: {
            Button("重置", systemImage: "arrow.counterclockwise") { vm.resetFlavors() }
                .labelStyle(.titleAndIcon)
        }) {
            DetailFlavorEditor(vm: vm)
        }
        if !vm.comments.isEmpty {
            group("已有评论", accessory: { Text("\(vm.comments.count) 条").foregroundStyle(.secondary) }) {
                ForEach(Array(vm.comments.enumerated()), id: \.offset) { index, comment in
                    if index != 0 { Divider() }
                    HStack {
                        Button { editComment(index) } label: {
                            Text(comment)
                                .foregroundStyle(vm.editingCommentIndex == index ? tint : Color.primary)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("编辑这条评论")
                        Menu {
                            Button("编辑", systemImage: "pencil") { editComment(index) }
                            Button("删除评论", systemImage: "trash", role: .destructive) { vm.deleteComment(index) }
                        } label: {
                            Image(systemName: "ellipsis").frame(width: 44, height: 44)
                        }
                        .accessibilityLabel("评论操作")
                    }
                    .padding(.vertical, 8)
                }
            }
        }
    }

    private func editComment(_ index: Int) {
        vm.editComment(index)
        if vm.editingCommentIndex == index { focus = .comment }
    }

    // MARK: - 原料与营养

    @ViewBuilder private var ingredients: some View {
        @Bindable var vm = app.detail
        group("新鲜度", accessory: { Text("选填").foregroundStyle(.secondary) }) {
            optionRow(count: 4) {
                ForEach(FoodFreshness.allCases) { item in
                    DetailChoice(label: item.label, selected: vm.freshness == item.rawValue) {
                        vm.freshness = vm.freshness == item.rawValue ? "" : item.rawValue
                    }
                }
            }
        }
        group("营养标记", accessory: { Text("可多选").foregroundStyle(.secondary) }) {
            optionRow(count: 3) {
                ForEach(NutritionFlag.allCases) { item in
                    let selected = vm.nutritionFlags.contains(item.rawValue)
                    DetailChoice(label: item.label, selected: selected, color: item.isGood ? Theme.primary : Theme.bad) {
                        if selected { vm.nutritionFlags.remove(item.rawValue) }
                        else { vm.nutritionFlags.insert(item.rawValue) }
                    }
                }
            }
        }
        group("原料", accessory: { scanMenu }) {
            field(.ingredient, "名称", $vm.ingredientSearch, prompt: "填写原料名称")
            Divider()
            field(.amount, "含量", $vm.ingredientAmount, unit: "%")
            Divider()
            Button("添加下一项", systemImage: "plus.circle") {
                if let issue = vm.ingredientIssue { reveal(issue); return }
                vm.confirmIngredient()
                focus = .ingredient
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .disabled(vm.ingredientPreview == nil)
        }
        if !vm.ingredients.isEmpty {
            group("已添加", accessory: { Text("\(vm.ingredients.count) 项").foregroundStyle(.secondary) }) {
                ForEach(Array(vm.ingredients.enumerated()), id: \.offset) { index, item in
                    if let name = item["name"] as? String {
                        let amount = (item["amount"] as? NSNumber)?.stringValue ?? item["amount"] as? String ?? ""
                        if index > 0 { Divider() }
                        HStack {
                            Text(name)
                            Spacer()
                            if !amount.isEmpty { Text(amount + "%").foregroundStyle(.secondary) }
                            Button {
                                if vm.ingredients.indices.contains(index) { vm.ingredients.remove(at: index) }
                            } label: {
                                Image(systemName: "minus.circle").frame(width: 44, height: 44)
                            }
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("移除原料 \(name)")
                        }
                    }
                }
            }
        }
    }

    // MARK: - 通用表单控件

    private var scanMenu: some View {
        Menu {
            Button("从相册识别", systemImage: "photo") { vm.choosePhoto(for: vm.recordId, camera: false, mode: .ocr) }
            Button("拍照识别", systemImage: "camera") { vm.choosePhoto(for: vm.recordId, camera: true, mode: .ocr) }
        } label: { Label("识别文字", systemImage: "text.viewfinder") }
    }

    private func group<Accessory: View, Content: View>(_ title: String, @ViewBuilder accessory: () -> Accessory,
                                                      @ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 6) {
            HStack {
                Text(title).font(.subheadline.weight(.semibold))
                Spacer()
                accessory().font(.subheadline)
            }
            .padding(.horizontal, 6)
            .frame(minHeight: 28)
            VStack(alignment: .leading, spacing: 0) { content() }
                .padding(.horizontal, 16)
                .padding(.vertical, 4)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
        }
    }

    private func label(_ title: String) -> some View {
        Text(title)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: true, vertical: false)
            .frame(minWidth: 52, alignment: .leading)
    }

    private func field(_ id: Field, _ title: String, _ binding: Binding<String>,
                       prompt: String = "选填", unit: String? = nil) -> some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                                                 : AnyLayout(HStackLayout(spacing: 8))
        return VStack(alignment: .leading, spacing: 0) {
            layout {
                label(title)
                HStack(spacing: 4) {
                    TextField(prompt, text: binding)
                        .accessibilityLabel(title)
                        .keyboardType(unit == nil ? .default : .decimalPad)
                        .submitLabel(adjacent(1, from: id) == nil ? .done : .next)
                        .focused($focus, equals: id)
                        .onSubmit { focus = adjacent(1, from: id) }
                        .frame(minHeight: 44)
                    if let unit { Text(unit).font(.subheadline).foregroundStyle(.secondary) }
                }
            }
            .frame(minHeight: 48)
            .contentShape(Rectangle())
            .onTapGesture { focus = id }
            warning(id)
        }
        .id(id)
    }

    @ViewBuilder private func warning(_ id: Field) -> some View {
        if invalidField == id, let issue = vm.validationIssue, issue.field == id {
            Text(issue.message).font(.footnote).foregroundStyle(.red).padding(.bottom, 8)
        }
    }

    private func choices(_ title: String, count: Int, @ViewBuilder content: () -> some View) -> some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                                                 : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            label(title).fixedSize(horizontal: true, vertical: false)
            optionRow(count: count, content: content)
        }
    }

    private func optionRow(count: Int, @ViewBuilder content: () -> some View) -> some View {
        let layout = typeSize.isAccessibilitySize || count > 4
            ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 6))
        return layout { content() }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
    }
}
