import SwiftUI

struct PasscodeGateView: View {
    @AppStorage("app_passcode") private var savedPasscode: String = "1234"
    @Environment(\.scenePhase) private var scenePhase

    @State private var unlocked = false
    @State private var input = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        ZStack {
            if unlocked {
                ContentView(onLockNow: lockNow)
            } else {
                whiteLockScreen
            }
        }
        .onChange(of: scenePhase) { newPhase in
            if newPhase == .background {
                lockNow()
            } else if newPhase == .active && !unlocked {
                focusKeyboard()
            }
        }
    }

    private var whiteLockScreen: some View {
        ZStack {
            Color.white
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture {
                    input = ""
                    focusKeyboard()
                }

            // White-on-white SecureField guarantees @FocusState opens keyboard reliably on iOS 15-18+.
            SecureField("", text: $input)
                .keyboardType(.numberPad)
                .foregroundColor(.white)
                .tint(.white)
                .focused($isFocused)
                .frame(maxWidth: .infinity, minHeight: 44)
                .padding(.horizontal, 40)
                .onChange(of: input) { value in
                    if value == savedPasscode {
                        isFocused = false
                        input = ""
                        unlocked = true
                    } else if value.count >= max(savedPasscode.count + 4, 12) {
                        input = ""
                    }
                }
        }
        .statusBar(hidden: true)
        .onAppear {
            focusKeyboard()
        }
    }

    private func focusKeyboard() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            if !unlocked {
                isFocused = true
            }
        }
    }

    private func lockNow() {
        input = ""
        isFocused = false
        unlocked = false
    }
}

struct ContentView: View {
    @EnvironmentObject private var callManager: CallManager
    @AppStorage("app_passcode") private var savedPasscode: String = "1234"

    let onLockNow: () -> Void

    @State private var phoneNumber = ""
    @State private var callerName = ""
    @State private var direction: CallDirection = .outgoing
    @State private var incomingDelay = 3

    @State private var enableAutoEnd = true
    @State private var hours = 0
    @State private var minutes = 15
    @State private var seconds = 0

    @State private var newPasscode = ""
    @State private var passMessage = ""

    private var totalAutoEndSeconds: Int {
        hours * 3600 + minutes * 60 + seconds
    }

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("Thông tin cuộc gọi ảo")) {
                    TextField("Số điện thoại (vd 0901234567)", text: $phoneNumber)
                        .keyboardType(.phonePad)
                        .disabled(callManager.isCallActive)

                    TextField("Tên hiển thị (để trống = lấy từ Danh bạ)", text: $callerName)
                        .disabled(callManager.isCallActive)

                    Picker("Loại cuộc gọi", selection: $direction) {
                        ForEach(CallDirection.allCases) { d in
                            Text(d.rawValue).tag(d)
                        }
                    }
                    .pickerStyle(.segmented)
                    .disabled(callManager.isCallActive)

                    if direction == .incoming {
                        Stepper("Đổ chuông sau: \(incomingDelay) giây", value: $incomingDelay, in: 0...30)
                            .disabled(callManager.isCallActive)
                    }
                }

                Section(header: Text("Thời lượng hẹn tự cúp")) {
                    Toggle("Tự động cúp khi đủ thời gian", isOn: $enableAutoEnd)
                        .disabled(callManager.isCallActive)

                    if enableAutoEnd {
                        HStack {
                            Picker("Giờ", selection: $hours) {
                                ForEach(0..<6, id: \.self) { Text("\($0)g").tag($0) }
                            }
                            .pickerStyle(.wheel)

                            Picker("Phút", selection: $minutes) {
                                ForEach(0..<60, id: \.self) { Text("\($0)p").tag($0) }
                            }
                            .pickerStyle(.wheel)

                            Picker("Giây", selection: $seconds) {
                                ForEach(0..<60, id: \.self) { Text("\($0)s").tag($0) }
                            }
                            .pickerStyle(.wheel)
                        }
                        .frame(height: 110)
                        .disabled(callManager.isCallActive)
                    }
                }

                Section(header: Text("Trạng thái")) {
                    HStack {
                        Text(callManager.statusText)
                            .foregroundColor(callManager.isCallActive ? .green : .secondary)
                        Spacer()
                        if callManager.isCallActive {
                            Text(formatClock(callManager.elapsedSeconds))
                                .font(.system(.body, design: .monospaced))
                                .bold()
                        }
                    }

                    if let rem = callManager.remainingSeconds, callManager.isCallActive {
                        HStack {
                            Text("Còn lại trước khi tự cúp")
                                .foregroundColor(.secondary)
                            Spacer()
                            Text(formatClock(rem))
                                .font(.system(.body, design: .monospaced))
                        }
                    }
                }

                Section {
                    if callManager.isCallActive {
                        Button(role: .destructive) {
                            callManager.endActiveCall()
                        } label: {
                            HStack {
                                Spacer()
                                Text("Kết thúc ngay").bold()
                                Spacer()
                            }
                        }
                    } else {
                        Button {
                            hideKeyboard()
                            callManager.startVirtualCall(
                                phoneNumber: phoneNumber,
                                callerName: callerName,
                                direction: direction,
                                autoEndSeconds: enableAutoEnd ? totalAutoEndSeconds : nil,
                                incomingDelaySeconds: incomingDelay
                            )
                        } label: {
                            HStack {
                                Spacer()
                                Text("Bắt đầu cuộc gọi ảo").bold()
                                Spacer()
                            }
                        }
                        .disabled(phoneNumber.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }

                Section(header: Text("Bảo mật (Màn hình trắng)")) {
                    HStack {
                        SecureField("Đổi mật khẩu mới (số)", text: $newPasscode)
                            .keyboardType(.numberPad)
                        Button("Lưu") {
                            let trimmed = newPasscode.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !trimmed.isEmpty {
                                savedPasscode = trimmed
                                newPasscode = ""
                                passMessage = "Đã đổi mật khẩu."
                                hideKeyboard()
                            }
                        }
                        .disabled(newPasscode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    if !passMessage.isEmpty {
                        Text(passMessage)
                            .font(.caption)
                            .foregroundColor(.green)
                    }
                    Button("Khóa màn hình trắng ngay") {
                        hideKeyboard()
                        onLockNow()
                    }
                }
            }
            .navigationTitle("Điện thoại")
        }
        .navigationViewStyle(.stack)
    }

    private func formatClock(_ total: Int) -> String {
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%02d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }

    private func hideKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}
