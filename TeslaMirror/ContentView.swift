import SwiftUI
import ReplayKit

struct BroadcastPicker: UIViewRepresentable {
    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let picker = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 72, height: 72))
        picker.preferredExtension = "com.local.teslamirror.app.broadcast"
        picker.showsMicrophoneButton = false
        return picker
    }

    func updateUIView(_ uiView: RPSystemBroadcastPickerView, context: Context) {}
}

struct ContentView: View {
    private let steps = [
        "Enable Personal Hotspot",
        "Connect Tesla Wi-Fi with \"Remain Connected in Drive\"",
        "Tap Start Mirroring below",
        "Open http://172.20.10.1:8080 in Tesla browser"
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("TeslaMirror")
                .font(.largeTitle.bold())

            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .top, spacing: 12) {
                    Text("\(index + 1)")
                        .font(.headline)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(Color.accentColor.opacity(0.2)))
                    Text(step)
                        .font(.body)
                }
            }

            Spacer()

            VStack(spacing: 8) {
                BroadcastPicker()
                    .frame(width: 72, height: 72)
                Text("Start Mirroring")
                    .font(.headline)
            }
            .frame(maxWidth: .infinity)

            Spacer()
        }
        .padding(24)
    }
}
