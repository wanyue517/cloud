import CloudlaneKit
import PDFKit
import SwiftUI
import Vision
import VisionKit

/// 原生文档扫描 + OCR 识别 + 一键转 PDF 上传（VisionKit + Vision + PDFKit + TransferEngine）
struct DocumentScannerToolView: View {
    @State private var showCamera = false
    @State private var scannedImages: [UIImage] = []
    @State private var recognizedText = ""
    @State private var isProcessingOCR = false
    @State private var fileName = "扫描文档_\(Int(Date().timeIntervalSince1970)).pdf"
    @State private var showFolderPicker = false

    var body: some View {
        MoonPage {
            MoonSettingsGroup("") {
                Button {
                    showCamera = true
                } label: {
                    Label(scannedImages.isEmpty ? "开始扫描文档" : "重新扫描文档", systemImage: "doc.viewfinder")
                        .font(.headline)
                }
                .buttonStyle(MoonPrimaryButton())
                .disabled(!VNDocumentCameraViewController.isSupported)

                if !VNDocumentCameraViewController.isSupported {
                    Text("当前设备不支持文档扫描。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if !scannedImages.isEmpty {
                MoonSettingsGroup("已扫描页面（\(scannedImages.count) 页）") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            ForEach(Array(scannedImages.enumerated()), id: \.offset) { idx, img in
                                VStack(spacing: 4) {
                                    Image(uiImage: img)
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: 96, height: 128)
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                    Text("第 \(idx + 1) 页").font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .padding(.vertical, 6)
                    }

                    TextField("PDF 文件名", text: $fileName)

                    Button {
                        showFolderPicker = true
                    } label: {
                        Label("生成 PDF 并上传到云盘", systemImage: "icloud.and.arrow.up.fill")
                            .fontWeight(.semibold)
                    }.buttonStyle(MoonPrimaryButton())
                }

                MoonSettingsGroup("实况文本 OCR 识别结果") {
                    if isProcessingOCR {
                        HStack(spacing: 10) {
                            MoonLoading("")
                            Text("正在离线识别中英文文字...")
                        }
                    } else if recognizedText.isEmpty {
                        Button("提取扫描件文字（OCR）") {
                            Task { await runOCR() }
                        }.buttonStyle(MoonAction())
                    } else {
                        Text(recognizedText)
                            .font(.footnote)
                            .textSelection(.enabled)
                        Button("复制识别文字") {
                            UIPasteboard.general.string = recognizedText
                            ToastCenter.shared.show("已复制识别文字")
                        }.buttonStyle(MoonAction())
                    }
                }
            }
        }
        .moonHeader("文档扫描转 PDF", back: true)
        .sheet(isPresented: $showCamera) {
            VisionDocumentCameraRepresentable { images in
                scannedImages = images
                recognizedText = ""
                showCamera = false
                Task { await runOCR() }
            } onCancel: {
                showCamera = false
            }
        }
        .sheet(isPresented: $showFolderPicker) {
            FolderPickerSheet(title: "选择保存位置", confirmLabel: "上传 PDF") { spaceId, parentId, _ in
                exportAndUploadPDF(spaceId: spaceId, parentId: parentId)
            }
        }
    }

    private func runOCR() async {
        guard !scannedImages.isEmpty else { return }
        isProcessingOCR = true
        defer { isProcessingOCR = false }

        let images = scannedImages
        let text = await Task.detached(priority: .userInitiated) { () -> String in
            var blocks: [String] = []
            for img in images {
                guard let cgImage = img.cgImage else { continue }
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.recognitionLanguages = ["zh-Hans", "en-US"]
                request.usesLanguageCorrection = true
                let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
                try? handler.perform([request])
                let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
                if !lines.isEmpty { blocks.append(lines.joined(separator: "\n")) }
            }
            return blocks.joined(separator: "\n\n---\n\n")
        }.value
        recognizedText = text
    }

    private func exportAndUploadPDF(spaceId: String, parentId: String) {
        let pdf = PDFDocument()
        for (idx, img) in scannedImages.enumerated() {
            if let page = PDFPage(image: img) {
                pdf.insert(page, at: idx)
            }
        }
        let cleanName = fileName.lowercased().hasSuffix(".pdf") ? fileName : "\(fileName).pdf"
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)_\(cleanName)")
        guard pdf.write(to: tempURL) else {
            ToastCenter.shared.show("生成 PDF 失败", isError: true)
            return
        }
        _ = TransferEngine.shared.enqueueUpload(fileURL: tempURL, spaceId: spaceId, parentId: parentId, displayName: cleanName)
        ToastCenter.shared.show("已生成 PDF 并加入上传队列")
    }
}

struct VisionDocumentCameraRepresentable: UIViewControllerRepresentable {
    let onScan: ([UIImage]) -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onScan: onScan, onCancel: onCancel) }

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let vc = VNDocumentCameraViewController()
        vc.delegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ uiViewController: VNDocumentCameraViewController, context: Context) {}

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let onScan: ([UIImage]) -> Void
        let onCancel: () -> Void

        init(onScan: @escaping ([UIImage]) -> Void, onCancel: @escaping () -> Void) {
            self.onScan = onScan
            self.onCancel = onCancel
        }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            var imgs: [UIImage] = []
            for i in 0..<scan.pageCount { imgs.append(scan.imageOfPage(at: i)) }
            onScan(imgs)
        }

        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
            onCancel()
        }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) {
            onCancel()
        }
    }
}
