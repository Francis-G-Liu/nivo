import AppIntents
import SwiftUI
import WidgetKit

/// Talk to Nivo as a control: in Control Center, on the Lock Screen and under the Action Button's
/// Controls. It runs TalkToNivoIntent, which opens Nivo.
struct TalkToNivoControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "NivoTalk") {
            ControlWidgetButton(action: TalkToNivoIntent()) {
                Label(String(localized: "Talk to Nivo", table: "Entry"), systemImage: "waveform.circle")
            }
        }
        .displayName(LocalizedStringResource("Talk to Nivo", table: "Entry"))
        .description(LocalizedStringResource("Opens Nivo and starts talking.", table: "Entry"))
    }
}
