import SwiftUI
import Vision
import ImageIO

// MARK: - OCR 划选面板（原 OcrViewController 移植，Vision 端内识别）

@MainActor
@Observable
final class OCRViewModel {
    private let image: UIImage
    var text = "" // 识别出的全文（按行拼接）
    var target = 0 // 0 产品名 1 品牌 2 原料
    var recognized = false
    var statusText = "识别中…"
    var selectionText = "" // 文本块当前选区
    var onApplyName: ((String) -> Void)?
    var onApplyBrand: ((String) -> Void)?
    var onApplyIngredient: ((String) -> Void)?

    static let targetNames = ["产品名", "品牌", "原料"]

    init(image: UIImage) {
        self.image = image
    }

    // UIImage.Orientation 和 EXIF 的枚举值不同，按方向传给 Vision。
    private var orientation: CGImagePropertyOrientation {
        switch image.imageOrientation {
        case .up: return .up
        case .down: return .down
        case .left: return .left
        case .right: return .right
        case .upMirrored: return .upMirrored
        case .downMirrored: return .downMirrored
        case .leftMirrored: return .leftMirrored
        case .rightMirrored: return .rightMirrored
        @unknown default: return .up
        }
    }

    func recognize() async {
        let handler: VNImageRequestHandler
        if let cg = image.cgImage {
            handler = VNImageRequestHandler(cgImage: cg, orientation: orientation, options: [:])
        } else if let ci = image.ciImage {
            handler = VNImageRequestHandler(ciImage: ci, orientation: orientation, options: [:])
        } else {
            finishRecognition([])
            return
        }
        let lines = await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["zh-Hans"]
            request.usesLanguageCorrection = true
            do { try handler.perform([request]) }
            catch { return [String]() }
            return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        }.value
        finishRecognition(lines)
    }

    private func finishRecognition(_ lines: [String]) {
        let joined = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.joined(separator: "\n")
        guard !joined.isEmpty else {
            statusText = "未识别到文字，换张清晰的图试试"
            return
        }
        text = joined
        recognized = true
        statusText = "长按选中文字，拖两端手柄扩选"
    }

    // 每个选区只提交一次，完成按钮仅关闭面板。
    func applySelection(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        switch target {
        case 0: onApplyName?(text)
        case 1: onApplyBrand?(text)
        default: onApplyIngredient?(text)
        }
        clearSelection()
        statusText = "已填入" + Self.targetNames[target] + "，可继续选择"
    }

    func clearSelection() {
        selectionText = ""
    }
}

// MARK: - OCR 面板视图

struct OCRPanelView: View {
    let ocr: OCRViewModel
    var onClose: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            header
            targetChips
            Text(ocr.statusText).font(.system(size: 12)).foregroundStyle(.secondary)
            // 识别结果文本块：长按选词、拖柄扩选、系统编辑菜单
            SelectableTextView(text: ocr.text, selection: ocr.selectionText, onSelectionChange: { ocr.selectionText = $0 })
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(white: 0.88)))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Text("已选：\(ocr.selectionText.isEmpty ? "（长按文字选中）" : ocr.selectionText)")
                .font(.system(size: 14)).foregroundStyle(Theme.primary)
                .lineLimit(2)
            HStack {
                Spacer()
                Button("填入所选") { ocr.applySelection(ocr.selectionText) }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 44) // HIG：命中区至少 44×44
                    .background(Theme.primary.opacity(ocr.selectionText.isEmpty ? 0.35 : 1), in: Capsule())
                    .disabled(ocr.selectionText.isEmpty)
                Button("清空") { ocr.clearSelection() }
                    .font(.system(size: 13))
                    .foregroundStyle(.red)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 44)
                    .overlay(Capsule().stroke(Color.red.opacity(0.5)))
            }
        }
        .padding(14)
        .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 12))
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task { await ocr.recognize() }
    }

    private var header: some View {
        HStack {
            Text("识别结果").font(.system(size: 16, weight: .bold))
            Spacer()
            Button("完成", action: onClose)
            .font(.system(size: 15, weight: .bold))
            .foregroundStyle(Theme.primary)
        }
    }

    private var targetChips: some View {
        HStack(spacing: 8) {
            ForEach(0..<3, id: \.self) { i in
                Button(OCRViewModel.targetNames[i]) { ocr.target = i }
                    .font(.system(size: 13))
                    .padding(.horizontal, 12).padding(.vertical, 5)
                    .background(ocr.target == i ? Theme.primary : Color(.secondarySystemBackground), in: Capsule())
                    .foregroundStyle(ocr.target == i ? Color.white : Theme.primary)
            }
            Spacer()
        }
    }
}
