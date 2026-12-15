import SwiftUI

/// Connect the plain views to the live model. Changing the language rebuilds them.
struct PanelRoot: View {
    var model: AppModel
    var actions: Actions
    var body: some View {
        PanelView(model: model.dashboard, actions: actions, configBroken: model.configError != nil, isRefreshing: model.isRefreshing)
            .id(model.config.appLanguage)
    }
}

struct MainRoot: View {
    @Bindable var model: AppModel
    var actions: Actions
    var body: some View {
        MainView(model: model.dashboard, actions: actions, selection: $model.selection)
            .id(model.config.appLanguage)
    }
}
