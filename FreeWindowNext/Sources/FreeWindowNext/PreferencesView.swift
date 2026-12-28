import AppKit
import SwiftUI
import FreeWindowNextCore

struct PostureCalibrationFeedback {
    let baseline: PostureBaseline?
    let message: String
    let isError: Bool
}

struct PreferencesView: View {
    @State var config: AppConfig
    @State var apiKeyInput: String
    @State var statusMessage: String = ""
    @State var taskRules: [DeterministicTaskRule]
    @State private var isCalibrating: Bool = false
    @State private var calibrationMessage: String = ""
    @State private var calibrationIsError: Bool = false
    let hotkeyResults: [HotkeyRegistrationResult]
    let isAXTrusted: Bool
    let isOnACPower: Bool
    let onSave: (AppConfig, String) -> Void
    let onCalibratePosture: (@escaping (PostureCalibrationFeedback) -> Void) -> Void
    let onRequestAXTrust: () -> Void
    let onDeleteTaskRule: (DeterministicTaskRule) -> [DeterministicTaskRule]

    var body: some View {
        Form {
            Section("番茄钟与全自动节奏") {
                Stepper("专注时长：\(config.workMinutes) 分钟", value: $config.workMinutes, in: 5...90, step: 5)
                Stepper("短休时长：\(config.shortBreakMinutes) 分钟", value: $config.shortBreakMinutes, in: 1...30, step: 1)
                Stepper("长休时长（每 4 轮）：\(config.longBreakMinutes) 分钟", value: $config.longBreakMinutes, in: 5...45, step: 5)
                TextField("当前任务标签", text: $config.currentTaskTag, prompt: Text("例如：常规专注"))
                    .textFieldStyle(.roundedBorder)
                Toggle("晨间排期与按变化主动推荐（无变化时自动延续不打断）", isOn: $config.cycleIntentionEnabled)
                Toggle("高频跨屏往返轻提醒（进阶可关）", isOn: $config.thrashAlertEnabled)
            }

            Section("本地确定性任务映射规则（优先级高于 hy4 LLM · 0600）") {
                if taskRules.isEmpty {
                    Text("暂无规则。在晨间排期、番茄钟推荐卡、QuickSwitcher 或手动修改任务标签时勾选「记住此工作区映射」，即可沉淀永久规则。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else {
                    ForEach(taskRules) { rule in
                        HStack(spacing: 8) {
                            Text(rule.kind.displayLabel)
                                .font(.system(size: 10, weight: .bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.14))
                                .foregroundColor(.accentColor)
                                .cornerRadius(4)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(rule.ruleConditionDescription) → \(rule.targetTaskTitle)")
                                    .font(.caption)
                                    .lineLimit(1)
                                Text("标签：\(rule.targetTaskTag) · 命中 \(rule.hitCount) 次")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            Button(role: .destructive) {
                                taskRules = onDeleteTaskRule(rule)
                            } label: {
                                Image(systemName: "trash")
                                    .font(.caption)
                            }
                            .buttonStyle(.borderless)
                            .help("删除此确定性规则")
                        }
                    }
                }
            }

            Section("端侧摄像头坐姿与距离提醒") {
                Toggle("启用摄像头在席补充与相对坐姿/距离提醒", isOn: $config.cameraPostureEnabled)
                Text("仅插电时约每 20 秒间歇采样，拔电/锁屏/开会/勿扰自动关闭，纯内存零存图（当前：\(isOnACPower ? "已插电" : "电池供电，已暂停采样")）")
                    .font(.caption)
                    .foregroundColor(.secondary)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 10) {
                        Button(isCalibrating ? "正在抓帧校准..." : "一键校准标准坐姿") {
                            isCalibrating = true
                            calibrationIsError = false
                            calibrationMessage = "正在唤醒摄像头抓帧，请正视屏幕..."
                            onCalibratePosture { feedback in
                                isCalibrating = false
                                if let base = feedback.baseline {
                                    config.postureBaseline = base
                                }
                                calibrationIsError = feedback.isError
                                calibrationMessage = feedback.message
                            }
                        }
                        .disabled(!config.cameraPostureEnabled || isCalibrating)

                        if let base = config.postureBaseline {
                            Text("已校准（\(base.localHHmmString())）")
                                .font(.caption)
                                .foregroundColor(.green)
                        } else {
                            Text("尚未校准")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }

                    if !calibrationMessage.isEmpty {
                        Text(calibrationMessage)
                            .font(.caption)
                            .foregroundColor(calibrationIsError ? .orange : .green)
                    }
                }
            }

            Section("OpenAI 阶段复盘配置（不依赖 .zshrc，超时 ≤8s 自动降级）") {
                TextField("Base URL", text: $config.openAIBaseURL, prompt: Text("https://tokenlink.woa.com/openapi/v1"))
                    .textFieldStyle(.roundedBorder)
                TextField("Model", text: $config.openAIModel, prompt: Text("hy4.1-flash"))
                    .textFieldStyle(.roundedBorder)
                SecureField("API Key", text: $apiKeyInput, prompt: Text("粘贴 sk-...（保存于 0600 next-config.json，留空保存可清除）"))
                    .textFieldStyle(.roundedBorder)
                Text(apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                     ? "当前未配置 API Key（支持 ⌘V 粘贴；未配置时自动本地降级）"
                     : "已填入 API Key（点击下方「保存配置」后以 0600 权限写入）")
                    .font(.caption)
                    .foregroundColor(.secondary)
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
        .frame(width: 600, height: 700)
    }
}
