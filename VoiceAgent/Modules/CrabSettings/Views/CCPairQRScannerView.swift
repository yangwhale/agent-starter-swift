#if os(iOS)
@preconcurrency import AVFoundation
import SwiftUI
import UIKit

/// App 内二维码配对扫描器。
///
/// 扫到的 `closecrab://pair?device=…&secret=…` 字符串只在这里解析并直接写入 Keychain，
/// 不经系统 URL scheme 跳转，不输出到日志，也不在界面状态中保留原文。
struct CCPairQRScannerSheet: View {
    let onComplete: (CloseCrabConfig.PairFeedback) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var authState: CameraAuthState = .checking
    @State private var isActive = true
    @State private var errorBanner: String?
    @State private var lastRejectedHash: Int?
    @State private var lastRejectedAt: Date = .distantPast

    private enum CameraAuthState: Equatable {
        case checking
        case authorized
        case denied
        case unavailable(String)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            switch authState {
            case .checking:
                ProgressView()
                    .tint(.white)
            case .authorized:
                CCQRPreviewRepresentable(
                    isRunning: isActive,
                    onCode: handleScanned,
                    onUnavailable: { reason in
                        isActive = false
                        authState = .unavailable(reason)
                    }
                )
                .ignoresSafeArea()
                viewfinderOverlay
            case .denied:
                deniedView
            case let .unavailable(reason):
                unavailableView(reason)
            }

            VStack {
                topBar
                Spacer()
                if let errorBanner {
                    Text(verbatim: errorBanner)
                        .font(.subheadline)
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Color.red.opacity(0.9), in: Capsule())
                        .padding(.horizontal, 24)
                        .padding(.bottom, 32)
                }
            }
        }
        .task {
            await checkCameraPermission()
        }
        .onDisappear {
            isActive = false
        }
    }

    private var topBar: some View {
        HStack {
            Spacer()
            Text(verbatim: "扫码配对")
                .font(.headline)
                .foregroundStyle(.white)
            Spacer()
        }
        .overlay(alignment: .trailing) {
            Button {
                isActive = false
                dismiss()
            } label: {
                Text(verbatim: "关闭")
                    .font(.body.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.black.opacity(0.45), in: Capsule())
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
    }

    private var viewfinderOverlay: some View {
        VStack(spacing: 20) {
            RoundedRectangle(cornerRadius: 20)
                .stroke(Color.white.opacity(0.9), lineWidth: 2.5)
                .frame(width: 250, height: 250)
                .background(Color.clear)
            Text(verbatim: "将终端显示的配对二维码放入框内")
                .font(.subheadline)
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(Color.black.opacity(0.5), in: Capsule())
        }
        .allowsHitTesting(false)
    }

    private var deniedView: some View {
        VStack(spacing: 16) {
            Image(systemName: "camera.fill")
                .font(.system(size: 40))
                .foregroundStyle(.white.opacity(0.7))
            Text(verbatim: "需要相机权限以扫描配对二维码")
                .font(.body)
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            } label: {
                Text(verbatim: "打开系统设置")
                    .font(.body.weight(.semibold))
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(32)
    }

    private func unavailableView(_ reason: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 38))
                .foregroundStyle(.orange)
            Text(verbatim: reason)
                .font(.body)
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
        }
        .padding(32)
    }

    private func checkCameraPermission() async {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            authState = .authorized
        case .notDetermined:
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            authState = granted ? .authorized : .denied
        case .denied, .restricted:
            authState = .denied
        @unknown default:
            authState = .denied
        }
    }

    private func handleScanned(_ raw: String) {
        guard isActive else { return }
        switch CCDeviceAuthRules.parsePairURL(raw) {
        case let .failure(err):
            let now = Date()
            let hash = raw.hashValue
            if hash == lastRejectedHash, now.timeIntervalSince(lastRejectedAt) < 1.5 {
                return
            }
            lastRejectedHash = hash
            lastRejectedAt = now
            let desc = err.localizedDescription
            errorBanner = desc.contains("无效") ? desc : "二维码无效：\(desc)"
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            CCDiagLog.log("CCAuth", "扫码配对无效：\(desc)")

        case let .success(pairing):
            isActive = false
            if let saveErr = CloseCrabConfig.shared.pairDevice(deviceID: pairing.deviceID, secret: pairing.secret) {
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                onComplete(.init(message: saveErr, isError: true))
            } else {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                onComplete(.init(message: "已配对设备 \(pairing.deviceID)", isError: false))
            }
            dismiss()
        }
    }
}

private struct CCQRPreviewRepresentable: UIViewRepresentable {
    let isRunning: Bool
    let onCode: @MainActor @Sendable (String) -> Void
    let onUnavailable: @MainActor @Sendable (String) -> Void

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

        var previewLayer: AVCaptureVideoPreviewLayer? {
            layer as? AVCaptureVideoPreviewLayer
        }
    }

    nonisolated final class Coordinator: NSObject, AVCaptureMetadataOutputObjectsDelegate, @unchecked Sendable {
        private let session = AVCaptureSession()
        private let queue = DispatchQueue(label: "com.higcp.closecrab.qrscanner")
        private var configured = false
        private var failed = false
        var onCode: (@MainActor @Sendable (String) -> Void)?
        var onUnavailable: (@MainActor @Sendable (String) -> Void)?

        @MainActor
        func attach(to previewLayer: AVCaptureVideoPreviewLayer?) {
            previewLayer?.session = session
            previewLayer?.videoGravity = .resizeAspectFill
        }

        nonisolated func setRunning(_ running: Bool) {
            queue.async { [weak self] in
                guard let self else { return }
                if !running {
                    if self.session.isRunning { self.session.stopRunning() }
                    return
                }
                guard !self.failed else { return }
                if !self.configured {
                    guard self.configureLocked() else {
                        self.failed = true
                        return
                    }
                    self.configured = true
                }
                if !self.session.isRunning {
                    self.session.startRunning()
                }
            }
        }

        private nonisolated func configureLocked() -> Bool {
            let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
                ?? AVCaptureDevice.default(for: .video)
            guard let device else {
                reportUnavailable("未检测到可用摄像头")
                return false
            }
            let input: AVCaptureDeviceInput
            do {
                input = try AVCaptureDeviceInput(device: device)
            } catch {
                reportUnavailable("无法打开摄像头：\(error.localizedDescription)")
                return false
            }
            session.beginConfiguration()
            defer { session.commitConfiguration() }
            if session.canSetSessionPreset(.high) {
                session.sessionPreset = .high
            }
            guard session.canAddInput(input) else {
                reportUnavailable("无法配置摄像头输入")
                return false
            }
            session.addInput(input)

            let output = AVCaptureMetadataOutput()
            guard session.canAddOutput(output) else {
                reportUnavailable("无法配置二维码识别输出")
                return false
            }
            session.addOutput(output)
            guard output.availableMetadataObjectTypes.contains(.qr) else {
                reportUnavailable("当前设备不支持二维码识别")
                return false
            }
            output.setMetadataObjectsDelegate(self, queue: queue)
            output.metadataObjectTypes = [.qr]
            return true
        }

        private nonisolated func reportUnavailable(_ reason: String) {
            let handler = onUnavailable
            Task { @MainActor in handler?(reason) }
        }

        nonisolated func metadataOutput(
            _: AVCaptureMetadataOutput,
            didOutput metadataObjects: [AVMetadataObject],
            from _: AVCaptureConnection
        ) {
            for obj in metadataObjects {
                guard let readable = obj as? AVMetadataMachineReadableCodeObject,
                      readable.type == .qr,
                      let value = readable.stringValue,
                      !value.isEmpty
                else { continue }
                let handler = onCode
                Task { @MainActor in handler?(value) }
                return
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        let c = Coordinator()
        c.onCode = onCode
        c.onUnavailable = onUnavailable
        return c
    }

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        context.coordinator.attach(to: view.previewLayer)
        context.coordinator.setRunning(isRunning)
        return view
    }

    func updateUIView(_: PreviewView, context: Context) {
        context.coordinator.onCode = onCode
        context.coordinator.onUnavailable = onUnavailable
        context.coordinator.setRunning(isRunning)
    }

    static func dismantleUIView(_ uiView: PreviewView, coordinator: Coordinator) {
        coordinator.onCode = nil
        coordinator.onUnavailable = nil
        coordinator.setRunning(false)
        uiView.previewLayer?.session = nil
    }
}
#endif
