import SwiftUI

// 上传归一化：中心裁 1:1（列表/详情条/地图三处均按正方形展示，上传即裁齐、显示零二次裁切）+ 限最大边像素
extension UIImage {
    func squareResized(maxDimension: CGFloat) -> UIImage {
        let pw = size.width * scale, ph = size.height * scale
        guard pw > 0, ph > 0 else { return self }
        let px = max(1, Int(min(maxDimension, min(pw, ph)))) // 不放大：源比上限小就保持原边
        let format = UIGraphicsImageRendererFormat.default()
        // 必须显式 scale=1：默认继承屏幕 scale(2x/3x)，像素尺寸会翻倍/三倍，
        // 1600 上限实际输出 3200/4800px，压缩失效（历史 bug：上传图 2MB+）
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: CGFloat(px), height: CGFloat(px)), format: format)
        return renderer.image { _ in
            // scaledToFill 等价：放大绘制居中，超出画布即被裁掉；draw(in:) 同时烘焙 EXIF 方向
            let r = max(CGFloat(px) / size.width, CGFloat(px) / size.height)
            let dw = size.width * r, dh = size.height * r
            draw(in: CGRect(x: (CGFloat(px) - dw) / 2, y: (CGFloat(px) - dh) / 2, width: dw, height: dh))
        }
    }
}

// 系统相机（SwiftUI 无相机原生组件；仅此一处系统封装，相册已用 PhotosPicker）
struct CameraPicker: UIViewControllerRepresentable {
    var onImage: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let p = UIImagePickerController()
        p.sourceType = .camera
        p.delegate = context.coordinator
        return p
    }
    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker
        init(_ parent: CameraPicker) { self.parent = parent }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let img = info[.originalImage] as? UIImage { parent.onImage(img) }
            parent.dismiss()
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
    }
}
