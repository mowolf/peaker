import SwiftUI

/// When the peak finder's 3D terrain is lit (`FinderScene.lightDate`): a day and a time of day, noon by default.
/// A small sheet with the terrain usable above it, so the light and the shadows follow the slider.
struct FinderLightView: View {
    @Environment(AppModel.self) private var model
    /// Shows a close button: as a card, not a sheet.
    var onClose: (() -> Void)?

    var body: some View {
        let scene = model.finderScene
        let date = scene.lightDate
        let zone = scene.timeZone
        let calendar = FinderScene.calendar(zone)
        let minutes = Double(calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date))
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Light").font(.headline)
                Spacer()
                Button("Noon") { scene.setLight(FinderScene.noon(of: date, in: zone)) }
                    .buttonStyle(.bordered)
                Button("Now") { scene.setLight(.now) }
                    .buttonStyle(.bordered)
                if let onClose {
                    Button("Close", systemImage: "xmark", action: onClose)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.bordered)
                }
            }
            DatePicker("Date", selection: Binding(get: { date }, set: { day in
                scene.setLight(Self.date(day: day, minutes: minutes, in: zone))
            }), displayedComponents: .date)
            .environment(\.timeZone, zone)
            HStack {
                Text("Time")
                Spacer()
                Text(date, format: Self.timeFormat(zone, date: date))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Slider(value: Binding(get: { minutes }, set: { scene.setLight(Self.date(day: date, minutes: $0, in: zone)) }),
                   in: 0...(24 * 60 - 10), step: 10)
                .accessibilityLabel("Time")
                .accessibilityIdentifier("light.time")
        }
        .padding(20)
    }

    /// The day of `day` at `minutes` after midnight, on the place's clock.
    private static func date(day: Date, minutes: Double, in zone: TimeZone) -> Date {
        let m = Int(minutes.rounded())
        return FinderScene.calendar(zone).date(bySettingHour: m / 60, minute: m % 60, second: 0, of: day) ?? day
    }

    /// The time on the place's clock; with its offset ("16:45 GMT+5:45") when the phone's clock differs.
    private static func timeFormat(_ zone: TimeZone, date: Date) -> Date.FormatStyle {
        var style = Date.FormatStyle.dateTime.hour().minute()
        style.timeZone = zone
        if zone.secondsFromGMT(for: date) != TimeZone.current.secondsFromGMT(for: date) {
            style = style.timeZone(.localizedGMT(.short))
        }
        return style
    }
}
