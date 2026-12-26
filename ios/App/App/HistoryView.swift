import SwiftUI
import PhotosUI

struct HistoryView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var app = app
        @Bindable var vm = app.history
        NavigationStack(path: $app.historyPath) {
            VStack(spacing: 0) {
                searchField
                recordList
            }
            .background(Theme.listBackground)
            .navigationTitle("历史")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button("从相册选") { vm.showingPhotoPicker = true }.font(.system(size: 15))
                        .disabled(vm.adding)
                    Button("拍照") { vm.showingCamera = true }.font(.system(size: 15))
                        .disabled(vm.adding || !UIImagePickerController.isSourceTypeAvailable(.camera))
                }
            }
            .navigationDestination(for: Int.self) { recordId in
                DetailView(recordId: recordId)
            }
            .toast($vm.toast)
            .keyboardDoneBar()
            .onAppear { vm.onAppear() }
            .onChange(of: vm.needsRefresh) { _, needed in
                if needed && !AutoTest.enabled && app.historyPath.isEmpty && app.tab == .history { vm.onAppear() }
            }
            .photosPicker(isPresented: $vm.showingPhotoPicker, selection: $vm.pickedItem, matching: .images, preferredItemEncoding: .current)
            .onChange(of: vm.pickedItem) { _, item in vm.handlePickedItem(item) }
            .fullScreenCover(isPresented: $vm.showingCamera) {
                CameraPicker { image in vm.quickAdd(image: image) }
                    .ignoresSafeArea()
            }
        }
    }

    private var searchField: some View {
        @Bindable var vm = app.history
        return HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("搜名称、品牌、原料，空格分词", text: $vm.search)
                .font(.system(size: 15))
                .submitLabel(.search)
                .onSubmit {
                    hideKeyboard() // Return=立即搜索并收起，不等 500ms 防抖
                    vm.submitSearch()
                }
            if !vm.search.isEmpty {
                Button("清除搜索", systemImage: "xmark.circle.fill") { vm.search = "" }
                    .labelStyle(.iconOnly).foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var recordList: some View {
        ScrollView {
            LazyVStack(spacing: 10) {
                if app.history.records.isEmpty && app.history.loadError == nil {
                    Text(app.history.loading ? "加载中…" : (app.history.searchQuery.isEmpty ? "暂无记录，拍照或从相册添加" : "没有匹配的记录"))
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 80)
                }
                ForEach(app.history.records, id: \.id) { record in
                    NavigationLink(value: record.id) {
                        RecordCardView(record: record)
                    }
                    .buttonStyle(.plain)
                }
                if let error = app.history.loadError {
                    Text(error).foregroundStyle(.secondary)
                    Button("重试") { Task { await app.history.loadRecords(reset: app.history.records.isEmpty) } }
                } else if app.history.loaded && app.history.hasMore && !app.history.loading {
                    Button("加载更多") { Task { await app.history.loadRecords(reset: false) } }
                        .onAppear { Task { await app.history.loadRecords(reset: false) } }
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 16)
        }
        .refreshable { await app.history.loadRecords(reset: true) }
        .scrollDismissesKeyboard(.interactively)
        .tapToDismissKeyboard()
    }
}
