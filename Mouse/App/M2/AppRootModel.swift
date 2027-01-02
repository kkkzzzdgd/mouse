import Combine

import Foundation

import MouseAppServices

import MouseModels

import MousePersistence

import MouseSupport

@MainActor
final class AppRootModel: ObservableObject {
    @Published var activeSubscription: LoadedSubscription?
    @Published var subscriptions: [SubscriptionEntry] = []
    @Published var selectedSite: Site?
    @Published var isLoadingConfig = false
    @Published var configError: String?

    // Home & Catalog
    @Published var homeItems: [VodItem] = []
    @Published var categories: [VodCategory] = []
    @Published var selectedCategoryID: String = ""
    @Published var catalogItems: [VodItem] = []
    @Published var catalogPage = 1
    @Published var catalogHasMore = true
    @Published var isLoadingHome = false
    @Published var isLoadingCatalog = false
    @Published var homeError: String?

    // Library (history / favorites)
    @Published var history: [HistoryEntry] = []
    @Published var favorites: [FavoriteEntry] = []

    let subscriptionsManager: SubscriptionManager
    let browse: BrowseService

    init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let configDir = appSupport.appendingPathComponent("Mouse", isDirectory: true)
        try? FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        self.subscriptionsManager = SubscriptionManager(storage: FileSubscriptionStorage(directory: configDir))
        do {
            self.browse = BrowseService(
                database: try AppDatabase(url: configDir.appendingPathComponent("library.sqlite")))
        } catch {
            fatalError("Failed to open GRDB database: \(error)")
        }
    }

    var cmsSites: [Site] {
        activeSubscription?.cmsSites ?? []
    }

    func bootstrap() async {
        await reloadSubscriptionList()
        refreshLibrary()
        if activeSubscription == nil {
            await loadActiveSubscription(forceRefresh: false)
        } else if selectedSite == nil, let first = activeSubscription?.cmsSites.first {
            selectSite(first)
        }
    }

    func reloadSubscriptionList() async {
        subscriptions = await subscriptionsManager.entries
    }

    func loadActiveSubscription(forceRefresh: Bool) async {
        isLoadingConfig = true
        configError = nil
        defer { isLoadingConfig = false }
        do {
            let loaded = try await subscriptionsManager.loadActive(forceRefresh: forceRefresh)
            activeSubscription = loaded
            await reloadSubscriptionList()
            if let first = loaded?.cmsSites.first {
                if selectedSite == nil || selectedSite?.key != first.key {
                    selectSite(first)
                }
            }
        } catch {
            configError = error.localizedDescription
        }
    }

    func addSubscription(title: String, address: String) async -> String? {
        do {
            let entry = try await subscriptionsManager.addOrUpdate(title: title, address: address)
            await subscriptionsManager.setActive(id: entry.id)
            await loadActiveSubscription(forceRefresh: true)
            if let configError { return configError }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func activateSubscription(id: UUID) async {
        await subscriptionsManager.setActive(id: id)
        await loadActiveSubscription(forceRefresh: true)
    }

    func deleteSubscription(id: UUID) async {
        await subscriptionsManager.remove(id: id)
        await reloadSubscriptionList()
        activeSubscription = nil
        homeItems = []
        categories = []
        await loadActiveSubscription(forceRefresh: false)
    }

    func selectSite(_ site: Site) {
        selectedSite = site
        Task { await loadHome(for: site) }
    }

    func loadHome(for site: Site) async {
        isLoadingHome = true
        homeError = nil
        defer { isLoadingHome = false }
        do {
            let result = try await browse.home(site)
            categories = result.categories
            homeItems = result.list
            if selectedCategoryID.isEmpty || !result.categories.contains(where: { $0.id == selectedCategoryID }) {
                selectedCategoryID = result.categories.first?.id ?? ""
            }
            catalogItems = []
            catalogPage = 0
            catalogHasMore = true
            if !selectedCategoryID.isEmpty {
                await loadMoreCatalog(site: site)
            }
        } catch {
            homeError = error.localizedDescription
            homeItems = []
        }
    }

    func selectCategory(_ id: String) {
        guard selectedCategoryID != id else { return }
        selectedCategoryID = id
        catalogItems = []
        catalogPage = 0
        catalogHasMore = true
        if let site = selectedSite {
            Task { await loadMoreCatalog(site: site) }
        }
    }

    func loadMoreCatalog(site: Site) async {
        guard !isLoadingCatalog, catalogHasMore, !selectedCategoryID.isEmpty else { return }
        isLoadingCatalog = true
        defer { isLoadingCatalog = false }
        let nextPage = catalogPage + 1
        do {
            let result = try await browse.category(site, id: selectedCategoryID, page: nextPage)
            let existing = Set(catalogItems.map { "\($0.siteKey?.rawValue ?? "")|\($0.id)" })
            let fresh = result.list.filter { !existing.contains("\($0.siteKey?.rawValue ?? "")|\($0.id)") }
            catalogItems.append(contentsOf: fresh)
            catalogPage = result.page
            catalogHasMore = result.page < max(result.pageCount, 1) && !fresh.isEmpty
        } catch {
            homeError = error.localizedDescription
        }
    }

    func refreshLibrary() {
        Task {
            history = (try? await browse.historyEntries()) ?? []
            favorites = (try? await browse.favoriteItems()) ?? []
        }
    }

    func makeDiagnosticReport() -> DiagnosticReport {
        let info = AppBuildInfo.current(isDebug: true)
        var context: [String: String] = [
            "activeSubscription": activeSubscription?.entry.title ?? "none",
            "cmsSiteCount": "\(cmsSites.count)",
        ]
        if let selectedSite { context["selectedSite"] = "\(selectedSite.name) (\(selectedSite.api))" }
        return DiagnosticReport(
            build: info,
            system: [
                "platform": "iOS",
                "deviceModel": uiDeviceModelName(),
            ],
            context: context,
            events: [])
    }
}
private func uiDeviceModelName() -> String {
    #if canImport(UIKit)
    return "iPhone/iPad"
    #else
    return "unknown"
    #endif
}
