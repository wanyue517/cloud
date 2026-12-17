import AVFoundation
import CloudlaneKit
import SwiftUI

/// B2-4：扫一扫登录 PC（AVCaptureSession 扫码 -> /v1/auth/qr/:id/scan -> 确认登录）
struct QRScanLoginView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var scannedQrId: String?
    @State private var confirming = false
    @State private var statusMessage = "请将镜头对准电脑端登录二维码"

    var body: some View {
        ZStack {
            if let qrId = scannedQrId {
                MoonlightPageBackground()
                VStack(spacing: 24) {
                    Image(systemName: "desktopcomputer")
                        .font(.system(size: 64))
                        .foregroundStyle(MoonlightTheme.primary)
                    Text("确认登录电脑端")
                        .font(.title2.bold())
                    Text("请确认是本人正在电脑浏览器登录挽月云盘。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)

                    Button {
                        Task { await confirmLogin(qrId: qrId) }
                    } label: {
                        HStack {
                            Spacer()
                            if confirming { MoonLoading("").foregroundStyle(.white) }
                            else { Text("确认登录").fontWeight(.semibold).foregroundStyle(.white) }
                            Spacer()
                        }
                        .frame(height: 50)
                        .background(MoonlightTheme.fabGradient, in: RoundedRectangle(cornerRadius: 16))
                    }
                    .padding(.horizontal, 28)
                    .disabled(confirming)

                    Button("取消", role: .cancel) { dismiss() }
                }
            } else {
                QRCameraPreviewRepresentable { code in
                    handleScannedCode(code)
                }
                .ignoresSafeArea()

                VStack {
                    Spacer()
                    Text(statusMessage)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .background(.black.opacity(0.6), in: Capsule())
                        .padding(.bottom, 48)
                }
            }
        }
        .moonHeader("扫一扫登录", back: true)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func handleScannedCode(_ raw: String) {
        guard scannedQrId == nil else { return }
        // 支持 URL 中包含 qrId/token 或纯二维码 ID
        var extracted = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let comps = URLComponents(string: extracted),
           let q = comps.queryItems?.first(where: { $0.name == "qrId" || $0.name == "id" || $0.name == "token" })?.value {
            extracted = q
        } else if let range = extracted.range(of: "/qr/") {
            extracted = String(extracted[range.upperBound...]).split(separator: "?").first.map(String.init) ?? extracted
        }
        guard !extracted.isEmpty else { return }
        scannedQrId = extracted
        Task { try? await AuthAPI.qrScan(qrId: extracted) }
    }

    private func confirmLogin(qrId: String) async {
        confirming = true
        defer { confirming = false }
        do {
            try await AuthAPI.qrConfirm(qrId: qrId)
            ToastCenter.shared.show("电脑端已登录")
            dismiss()
        } catch {
            ToastCenter.shared.show(error.localizedDescription, isError: true)
        }
    }
}

private struct QRCameraPreviewRepresentable: UIViewControllerRepresentable {
    let onDetected: (String) -> Void

    func makeUIViewController(context: Context) -> QRCameraViewController {
        let vc = QRCameraViewController()
        vc.onDetected = onDetected
        return vc
    }

    func updateUIViewController(_ uiViewController: QRCameraViewController, context: Context) {}
}

private final class QRCameraViewController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onDetected: ((String) -> Void)?
    private let session = AVCaptureSession()
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var didDetect = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else { return }
        session.addInput(input)

        let output = AVCaptureMetadataOutput()
        if session.canAddOutput(output) {
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main)
            output.metadataObjectTypes = [.qr]
        }

        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        layer.frame = view.bounds
        view.layer.addSublayer(layer)
        previewLayer = layer

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.session.startRunning()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if session.isRunning {
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                self?.session.stopRunning()
            }
        }
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard !didDetect,
              let obj = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              let code = obj.stringValue else { return }
        didDetect = true
        session.stopRunning()
        onDetected?(code)
    }
}
