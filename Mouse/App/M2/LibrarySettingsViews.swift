import MouseAppServices

import MouseModels

import SwiftUI

import UniformTypeIdentifiers

struct LibraryTabView: View {
    @EnvironmentObject private var model: AppRootModel

    var body: some View {
        NavigationStack {
            List {
                Section("收藏") {
                    if model.favorites.isEmpty {
                        Text("还没有收藏").foregroundStyle(.secondary)
                    } else {
                        ForEach(model.favorites, id: \.vodID) { entry in
                            rowLink(
                                siteKey: entry.siteKey, vodID: entry.vodID, name: entry.name, pic: entry.pic,
                                remark: entry.remarks)
                        }
                    }
                }

                Section("观看记录") {
                    if model.history.isEmpty {
                        Text("还没有观看记录").foregroundStyle(.secondary)
                    } else {
                        ForEach(model.history, id: \.vodID) { entry in
                            rowLink(
                                siteKey: entry.siteKey, vodID: entry.vodID, name: entry.name, pic: entry.pic,
                                remark: entry.remarks)
                        }
                    }
                }
            }
            .navigationTitle("我的")
            .onAppear { model.refreshLibrary() }
            .refreshable { model.refreshLibrary() }
        }
    }

    private func rowLink(siteKey: String, vodID: String, name: String, pic: String, remark: String) -> some View {
        let site = model.cmsSites.first { $0.key.rawValue == siteKey } ?? model.selectedSite
        let item = VodItem(id: vodID, name: name, pic: pic, remarks: remark, siteKey: site?.key)
        return NavigationLink {
            DetailView(item: item, site: site)
        } label: {
            HStack(spacing: 12) {
                PosterImage(url: pic).frame(width: 48, height: 68).clipShape(RoundedRectangle(cornerRadius: 6))
                VStack(alignment: .leading) {
                    Text(name).font(.subheadline.weight(.medium))
                    Text(remark).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}
struct SettingsTabView: View {
    @EnvironmentObject private var model: AppRootModel
    @State private var shareItem: ShareItem?

    var body: some View {
        NavigationStack {
            List {
                Section("订阅") {
                    NavigationLink {
                        SubscriptionManagerView()
                    } label: {
                        LabeledContent("订阅管理") {
                            Text("\(model.subscriptions.count) 个").foregroundStyle(.secondary)
                        }
                    }
                }

                Section("诊断") {
                    Button("导出诊断信息（自动脱敏）") {
                        let report = model.makeDiagnosticReport()
                        shareItem = ShareItem(text: report.renderText())
                    }
                }

                Section("关于") {
                    LabeledContent("最低系统", value: "iOS 16.0")
                    LabeledContent("播放内核", value: "AVPlayer + libmpv")
                    LabeledContent("构建方式", value: "xtool 本地构建")
                }
            }
            .navigationTitle("设置")
            .sheet(item: $shareItem) { item in
                ShareSheet(items: [item.text])
            }
        }
    }
}
private struct ShareItem: Identifiable {
    var id: String { text }
    let text: String
}
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
struct SubscriptionManagerView: View {
    @EnvironmentObject private var model: AppRootModel
    @State private var titleInput = ""
    @State private var addressInput = ""
    @State private var errorMessage: String?
    @State private var isSubmitting = false
    @State private var showingFileImporter = false

    var body: some View {
        Form {
            Section {
                TextField("名称（可选，例如：我的主力源）", text: $titleInput)
                TextField("订阅 URL 或直接粘贴 JSON", text: $addressInput, axis: .vertical)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .lineLimit(2...5)
                if let errorMessage {
                    Text(errorMessage).font(.caption).foregroundStyle(.red)
                }
                Button {
                    submit()
                } label: {
                    HStack {
                        Spacer()
                        if isSubmitting { ProgressView() }
                        Text(isSubmitting ? "正在添加并下载…" : "添加并启用")
                        Spacer()
                    }
                }
                .disabled(isSubmitting)

                Button("从本机文件导入配置 JSON") {
                    showingFileImporter = true
                }
            } header: {
                Text("添加新订阅")
            } footer: {
                Text("支持 TVBox JSON、base64 编码、2423 加密、多仓地址、苹果CMS 接口数组，以及带 ;pk; 密钥的加密订阅。")
            }

            if !model.subscriptions.isEmpty {
                Section("已保存的订阅") {
                    ForEach(model.subscriptions) { entry in
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(entry.title).font(.subheadline.weight(.semibold))
                                    if entry.id == model.activeSubscription?.entry.id {
                                        Text("当前").font(.caption2).padding(.horizontal, 6).padding(.vertical, 2)
                                            .background(Color.accentColor.opacity(0.15)).clipShape(Capsule())
                                    }
                                }
                                Text(entry.address).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                Text("\(entry.siteCount) 个站点").font(.caption2).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("使用") {
                                Task { await model.activateSubscription(id: entry.id) }
                            }
                            .font(.subheadline)
                        }
                    }
                    .onDelete { offsets in
                        let ids = offsets.map { model.subscriptions[$0].id }
                        Task {
                            for id in ids { await model.deleteSubscription(id: id) }
                        }
                    }
                }
            }
        }
        .navigationTitle("订阅管理")
        .task { await model.reloadSubscriptionList() }
        .fileImporter(isPresented: $showingFileImporter, allowedContentTypes: [.json, .text, .data]) { result in
            if case .success(let url) = result {
                let didAccess = url.startAccessingSecurityScopedResource()
                defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
                if let text = try? String(contentsOf: url, encoding: .utf8) {
                    addressInput = text
                    if titleInput.isEmpty { titleInput = url.deletingPathExtension().lastPathComponent }
                }
            }
        }
    }

    private func submit() {
        let title = titleInput
        let address = addressInput
        isSubmitting = true
        errorMessage = nil
        Task {
            let error = await model.addSubscription(title: title, address: address)
            isSubmitting = false
            if let error {
                errorMessage = error
            } else {
                addressInput = ""
                titleInput = ""
            }
        }
    }
}
