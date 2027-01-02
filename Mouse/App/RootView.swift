import SwiftUI

struct RootView: View {
    var body: some View {
        TabView {
            HomeTabView()
                .tabItem { Label("首页", systemImage: "house.fill") }

            SearchTabView()
                .tabItem { Label("搜索", systemImage: "magnifyingglass") }

            LibraryTabView()
                .tabItem { Label("我的", systemImage: "heart.fill") }

            SettingsTabView()
                .tabItem { Label("设置", systemImage: "gearshape.fill") }
        }
    }
}
