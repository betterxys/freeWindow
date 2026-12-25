import AppKit
import SwiftUI
import FreeWindowNextCore

struct PreferencesView: View {
    @State var config: AppConfig
    @State var apiKeyInput: String
    @State var statusMessage: String = ""
    let hotkeyResults: [HotkeyRegistrationResult]
    let isAXTrusted: Bool
    let onSave: (AppConfig, String) -> Void
    let onCalibratePosture: () -> String
    let onRequestAXTrust: () -> Void

    var body: some View {
        Form {
            Section("番茄钟与全自动节奏") {
                Stepper("专注时长：\(config.workMinutes) 分钟", value: $config.workMinutes, in: 5...90, step: 5)
                Stepper("短休时长：\(config.shortBreakMinutes) 分钟", value: $config.shortBreakMinutes, in: 1...30, step: 1)
                Stepper("长休时长（每 4 轮）：\(config.longBreakMinutes) 分钟", value: $config.longBreakMinutes, in: 5...45, step: 5)
                TextField("当前任务标签", text: $config.currentTaskTag)
                Toggle("高频跨屏往返轻提醒（进阶可关）", isOn: $config.thrashAlertEnabled)
            }

            Section("端侧摄像头坐姿与距离提醒（纯内存零存图，开会 ≤1s 释放）") {
                Toggle("启用摄像头在席补充与相对坐姿/距离提醒", isOn: $config.cameraPostureEnabled)
                HStack {
                    Button("一键校准标准坐姿") {
                        statusMessage = onCalibratePosture()
                    }
                    .disabled(!config.cameraPostureEnabled)
                    if let base = config.postureBaseline {
                        Text("已校准：\(base.calibratedAtISO.prefix(16))")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        Text("尚未校准").font(.caption).foregroundColor(.secondary)
                    }
                }
            }

            Section("OpenAI 阶段复盘配置（不依赖 .zshrc，超时 ≤8s 自动降级）") {
                TextField("Base URL", text: $config.openAIBaseURL)
                TextField("Model", text: $config.openAIModel)
                SecureField("API Key（保存于 0600 next-config.json，留空保存可清除）", text: $apiKeyInput)
            }

            Section("权限与快捷键状态") {
                HStack {
                    Text("辅助功能权限（窗口切换）：\(isAXTrusted ? "✅ 已授权" : "⚠️ 未授权（勾选 FreeWindowNext）")")
                    Spacer()
                    if !isAXTrusted {
                        Button("弹窗授权 / 前往开启", action: onRequestAXTrust)
                    }
                }
                ForEach(hotkeyResults, id: \.name) { r in
                    HStack {
                        Text("\(r.name) (\(r.shortcutDisplay))")
                        Spacer()
                        Text(r.succeeded ? "✅ 正常" : "⚠️ 冲突 (code \(r.osStatus))")
                            .foregroundColor(r.succeeded ? .green : .red)
                    }
                    .font(.caption)
                }
            }

            HStack {
                if !statusMessage.isEmpty {
                    Text(statusMessage).font(.caption).foregroundColor(.secondary)
                }
                Spacer()
                Button("保存配置") {
                    onSave(config, apiKeyInput)
                    statusMessage = "已保存（~/.freewindow/next-config.json 0600）"
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .formStyle(.grouped)
        .frame(width: 540, height: 560)
    }
}
