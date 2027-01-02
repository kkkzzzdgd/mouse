import MouseModels

import SwiftUI

@MainActor
final class DetailViewModel: ObservableObject {
    @Published var detail: VodDetail?
    @Published var isLoading = false
    @Published var error: String?
    @Published var selectedSourceIndex = 0
    @Published var isFavorite = false
    @Published var copiedTip: String?

    let item: VodItem
    let site: Site?

    init(item: VodItem, site: Site?) {
        self.item = item
        self.site = site
    }

    func load(model: AppRootModel) async {
        guard let site else {
            error = "缺少站点信息"
            return
        }
        isLoading = true
        error = nil
        defer { isLoading = false }
        do {
            let loaded = try await model.browse.detail(site, id: item.id)
            detail = loaded
            selectedSourceIndex = 0
            isFavorite = (try? await model.browse.isFavorite(siteKey: site.key.rawValue, vodID: item.id)) ?? false
            try? await model.browse.recordHistory(detail: loaded, site: site)
            model.refreshLibrary()
        } catch {
            self.error = error.localizedDescription
        }
    }

    func toggleFavorite(model: AppRootModel) async {
        guard let detail, let site else { return }
        isFavorite = (try? await model.browse.toggleFavorite(detail: detail, siteKey: site.key.rawValue)) ?? isFavorite
        model.refreshLibrary()
    }
}
struct DetailView: View {
    @EnvironmentObject private var model: AppRootModel
    @StateObject private var viewModel: DetailViewModel

    init(item: VodItem, site: Site?) {
        _viewModel = StateObject(wrappedValue: DetailViewModel(item: item, site: site))
    }

    var body: some View {
        ScrollView {
            if viewModel.isLoading && viewModel.detail == nil {
                ProgressView("正在加载详情…").padding(.top, 100)
            } else if let detail = viewModel.detail {
                VStack(alignment: .leading, spacing: 16) {
                    header(detail)

                    if !detail.sources.isEmpty {
                        sourcePicker(detail)
                        episodesGrid(detail.sources[viewModel.selectedSourceIndex])
                    }

                    if let content = detail.item.content, !content.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("简介").font(.headline)
                            Text(content)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 16)
                    }
                }
            } else {
                VStack(spacing: 12) {
                    Text(viewModel.error ?? "无法加载详情")
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                    Button("重试") {
                        Task { await viewModel.load(model: model) }
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(.top, 80)
            }
        }
        .navigationTitle(viewModel.detail?.item.name ?? viewModel.item.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    Task { await viewModel.toggleFavorite(model: model) }
                } label: {
                    Image(systemName: viewModel.isFavorite ? "heart.fill" : "heart")
                        .foregroundStyle(viewModel.isFavorite ? .red : .primary)
                }
            }
        }
        .task {
            if viewModel.detail == nil {
                await viewModel.load(model: model)
            }
        }
    }

    private func header(_ detail: VodDetail) -> some View {
        HStack(alignment: .top, spacing: 14) {
            PosterImage(url: detail.item.pic)
                .frame(width: 112, height: 160)
                .clipShape(RoundedRectangle(cornerRadius: 10))

            VStack(alignment: .leading, spacing: 8) {
                Text(detail.item.name).font(.title3.weight(.bold))
                if let year = detail.item.year, !year.isEmpty {
                    Text("年份：\(year)").font(.subheadline).foregroundStyle(.secondary)
                }
                if let area = detail.item.area, !area.isEmpty {
                    Text("地区：\(area)").font(.subheadline).foregroundStyle(.secondary)
                }
                if let remarks = detail.item.remarks, !remarks.isEmpty {
                    Text(remarks).font(.caption.weight(.semibold)).foregroundStyle(Color.accentColor)
                }
                if let actor = detail.item.actor, !actor.isEmpty {
                    Text("主演：\(actor)").font(.caption).foregroundStyle(.secondary).lineLimit(3)
                }
            }
        }
        .padding(16)
    }

    private func sourcePicker(_ detail: VodDetail) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("播放线路").font(.headline).padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Array(detail.sources.enumerated()), id: \.offset) { index, source in
                        Button {
                            viewModel.selectedSourceIndex = index
                        } label: {
                            Text(source.flag.isEmpty ? "线路 \(index + 1)" : source.flag)
                                .font(.subheadline)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(
                                    viewModel.selectedSourceIndex == index
                                        ? Color.accentColor : Color(.secondarySystemBackground)
                                )
                                .foregroundStyle(viewModel.selectedSourceIndex == index ? .white : .primary)
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private func episodesGrid(_ source: PlayFrom) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("选集（共 \(source.episodes.count) 集）").font(.headline).padding(.horizontal, 16)
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 72), spacing: 10)],
                spacing: 10
            ) {
                ForEach(Array(source.episodes.enumerated()), id: \.offset) { _, episode in
                    Button {
                        UIPasteboard.general.string = episode.url
                        viewModel.copiedTip = "已复制地址"
                        Task {
                            try? await Task.sleep(nanoseconds: 1_500_000_000)
                            viewModel.copiedTip = nil
                        }
                    } label: {
                        Text(episode.name)
                            .font(.subheadline)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Color(.secondarySystemBackground))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("episode.button")
                }
            }
            .padding(.horizontal, 16)

            HStack {
                Text("M3 播放器接入中：点选集可复制原始地址")
                    .font(.caption2).foregroundStyle(.secondary)
                if let tip = viewModel.copiedTip {
                    Text("· \(tip)").font(.caption2).foregroundStyle(Color.accentColor)
                }
            }
            .padding(.horizontal, 16)
        }
    }
}
