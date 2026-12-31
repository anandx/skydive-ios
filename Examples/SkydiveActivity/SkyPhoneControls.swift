import AppIntents
import SwiftUI
import WidgetKit

@main
struct SkyPhoneWidgets: WidgetBundle {
    var body: some Widget {
        SkydiveWidget()
        OpenSkyPhoneControl()
    }
}

struct OpenSkyPhoneControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "OpenSkyPhone") {
            ControlWidgetButton(action: OpenSkyPhoneIntent()) {
                Label("Open SkyPhone", systemImage: "iphone.gen3")
            }
        }
        .displayName("Open SkyPhone")
        .description("Open SkyPhone without starting a sharing session.")
    }
}
