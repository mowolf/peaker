import SwiftUI

/// When the peak finder's 3D terrain is lit (`FinderScene.lightDate`): a day and a time of day, noon by default.
/// A small sheet with the terrain usable above it, so the light and the shadows follow the slider.
struct FinderLightView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let scene = model.finderScene
        let date = scene.lightDate
        let calendar = Calendar.current
        let minutes = Double(calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date))
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Light").font(.headline)
                Spacer()
                Button("Noon") { scene.setLight(FinderScene.noon(of: date)) }
                    .buttonStyle(.bordered)
                Button("Now") { scene.setLight(.now) }
                    .buttonStyle(.bordered)
            }
            DatePicker("Date", selection: Binding(get: { date }, set: { day in
                scene.setLight(Self.date(day: day, minutes: minutes))
            }), displayedComponents: .date)
            HStack {
                Text("Time")
                Spacer()
                Text(date, format: .dateTime.hour().minute())
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Slider(value: Binding(get: { minutes }, set: { scene.setLight(Self.date(day: date, minutes: $0)) }),
                   in: 0...(24 * 60 - 10), step: 10)
                .accessibilityLabel("Time")
        }
        .padding(20)
    }

    /// The day of `day` at `minutes` after midnight (local time).
    private static func date(day: Date, minutes: Double) -> Date {
        let m = Int(minutes.rounded())
        return Calendar.current.date(bySettingHour: m / 60, minute: m % 60, second: 0, of: day) ?? day
    }
}
