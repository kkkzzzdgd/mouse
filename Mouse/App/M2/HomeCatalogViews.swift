import MouseModels
import SwiftUI

struct HomeTabView: View {
    @EnvironmentObject private var model: AppRootModel

    var body: some View {
        NavigationStack {
            Group {
                if model.activeSubscription == nil {
                    EmptyStateView(
                        icon: "square.stack.3d.up.slash", title: "还没有订阅源",
                        message: "点击右上角齿轮进入「订阅管理」，添加一个 TVBox 配置或苹果CMS 接口地址。")
                } else if model.cmsSites.isEmpty {
                    EmptyStateView(icon: "tray", title: "无可直连站源", message: "当前订阅里没有可直接加载的苹果CMS 接口源。")
                } else {
                    content
                }
            }
            .navigationTitle(model.selectedSite?.name ?? "首页")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Menu {
                        ForEach(model.cmsSites, id: \.key.rawValue) { site in
                            Button(site.name) { model.selectSite(site) }
                        }
                    } label: {
                        Label("换源", systemImage: "chevron.down.circle")
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    NavigationLink {
                        SubscriptionManagerView()
                    } label: {
                        Image(systemName: "gearshape")
                    }
                }
            }
            .task {
                if model.activeSubscription == nil {
                    await model.bootstrap()
                }
            }
        }
    }

    private var content: some View {
        ScrollView {
            if model.isLoadingHome && model.homeItems.isEmpty {
                ProgressView("正在加载首页…")
                    .padding(.top, 80)
            } else if let error = model.homeError, model.homeItems.isEmpty {
                VStack(spacing: 12) {
                    Text(error).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button("重试") {
                        if let site = model.selectedSite { model.selectSite(site) }
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(40)
            } else {
                if !model.categories.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(model.categories, id: \.id) { category in
                                Button {
                                    model.selectCategory(category.id)
                                } label: {
                                    Text(category.name)
                                        .font(.subheadline.weight(.medium))
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 7)
                                        .background(
                                            model.selectedCategoryID == category.id
                                                ? Color.accentColor : Color(.secondarySystemBackground)
                                        )
                                        .foregroundStyle(
                                            model.selectedCategoryID == category.id ? .white : .primary
                                        )
                                        .clipShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                    }
                }

                let displayItems = model.catalogItems.isEmpty ? model.homeItems : model.catalogItems
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 110, maximum: 160), spacing: 12)],
                    spacing: 14
                ) {
                    ForEach(Array(displayItems.enumerated()), id: \.offset) { _, item in
                        NavigationLink {
                            DetailView(item: item, site: model.selectedSite)
                        } label: {
                            PosterCard(item: item)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)

                if !model.catalogItems.isEmpty && model.catalogHasMore {
                    ProgressView()
                        .padding()
                        .onAppear {
                            if let site = model.selectedSite {
                                Task { await model.loadMoreCatalog(site: site) }
                            }
                        }
                }
            }
        }
        .refreshable {
            if let site = model.selectedSite {
                await model.loadHome(for: site)
            }
        }
    }
}
