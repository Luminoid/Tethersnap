import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var previewWindow: PreviewWindow?

    var body: some View {
        @Bindable var model = model
        return NavigationSplitView {
            SourceSidebar()
                .navigationSplitViewColumnWidth(min: Layout.sidebarMinWidth, ideal: Layout.sidebarIdealWidth)
        } detail: {
            DetailView()
        }
        .frame(minWidth: Layout.windowMinWidth, minHeight: Layout.windowMinHeight)
        .task { model.start() }
        .onChange(of: model.previewRevision) {
            guard let item = model.previewItem else {
                if let previewWindow, previewWindow.isVisible { previewWindow.close() }
                previewWindow = nil
                return
            }
            let window = previewWindow ?? PreviewWindow()
            previewWindow = window
            window.show(item, model: model)
        }
        .onDisappear { previewWindow?.close() }
        .sheet(isPresented: $model.dateFixSheetPresented) {
            DateFixSheet()
        }
    }
}
