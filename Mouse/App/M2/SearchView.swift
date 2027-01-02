import MouseModels
import MouseSearch
import SwiftUI

@MainActor
final class SearchViewModel: ObservableObject {
    @Published var keyword = ""
    @Published var results: [VodItem] = []
    @Published var isSearching = false
    @Published var completedSites = 0
    @Published var totalSites = 0
    @Published var errorSites: [String] = []

    private var token: SearchCancelToken?
    private var task: Task<Void, Never>?

    func cancel() {
        token?.cancel()
        task?.cancel()
        isSearching = false
    }

    func start(using model: AppRootModel) {
        let query = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        cancel()

        let token = SearchCancelToken()
        self.token = token
        let aggregator = model.browse.aggregator()
        let sites = model.cmsSites.filter { $0.searchable }
        results = []
        errorSites = []
        completedSites = 0
        totalSites = sites.count
        isSearching = true

        task = Task {
            do {
                for try await batch in aggregator.search(sites: sites, keyword: query, token: token) {
                    if token.isCancelled { break }
                    completedSites = batch.completed
                    if let site = model.cmsSites.first(where: { $0.key == batch.site.key }),
                        batch.errorMessage != nil
                    {
                        errorSites.append(site.name)
                    }
                    for var item in batch.items {
                        item.siteKey = batch.site.key
                        item.siteName = batch.site.name
                        let itemKey = SearchResultRanker.itemKey(item)
                        if !results.contains(where: { SearchResultRanker.itemKey($0) == itemKey }) {
                            results.append(item)
                        }
                    }
                    results = SearchResultRanker(query: query).order(results)
                }
            } catch {
                // Stream ended after cancellation.
            }
            isSearching = false
        }
    }
}
struct SearchTabView: View {
    @EnvironmentObject private var model: AppRootModel
    @StateObject private var viewModel = SearchViewModel()

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("搜索影片名（聚合 \(model.cmsSites.count) 个源）", text: $viewModel.keyword)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit { viewModel.start(using: model) }
                    if viewModel.isSearching {
                        Button("取消") { viewModel.cancel() }
                            .font(.subheadline)
                    } else if !viewModel.keyword.isEmpty {
                        Button("搜索") { viewModel.start(using: model) }
                            .font(.subheadline.weight(.semibold))
                    }
                }
                .padding(12)
                .background(Color(.secondarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal, 16)
                .padding(.top, 8)

                if viewModel.isSearching || viewModel.completedSites > 0 {
                    HStack {
                        Text("已完成 \(viewModel.completedSites)/\(max(viewModel.totalSites, 1)) 个源")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if viewModel.isSearching {
                            ProgressView().scaleEffect(0.7)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 6)
                }

                if viewModel.results.isEmpty {
                    EmptyStateView(
                        icon: "magnifyingglass", title: "输入片名开始搜索",
                        message: "并发搜索当前订阅的所有可搜索 CMS 源，结果实时按相关度排序。"
                    )
                    .frame(maxHeight: .infinity)
                } else {
                    List(Array(viewModel.results.enumerated()), id: \.offset) { _, item in
                        NavigationLink {
                            if let site = siteFor(item: item) {
                                DetailView(item: item, site: site)
                            }
                        } label: {
                            HStack(spacing: 12) {
                                PosterImage(url: item.pic)
                                    .frame(width: 52, height: 72)
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.name).font(.headline).lineLimit(2)
                                    HStack {
                                        if let site = item.siteName {
                                            Text(site).foregroundStyle(Color.accentColor)
                                        }
                                        if let remarks = item.remarks {
                                            Text(remarks).foregroundStyle(.secondary)
                                        }
                                    }
                                    .font(.caption)
                                }
                            }
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("搜索")
            .onDisappear { viewModel.cancel() }
        }
    }

    private func siteFor(item: VodItem) -> Site? {
        if let key = item.siteKey, let match = model.cmsSites.first(where: { $0.key == key }) {
            return match
        }
        return model.selectedSite
    }
}
