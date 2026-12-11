import Combine
import StoreKit
#if canImport(MarketplaceKit) && !targetEnvironment(macCatalyst)
  import MarketplaceKit
#endif
import SwiftUI

/// 寄付（アプリ内課金）を管理するクラス
@MainActor
final class DonationManager: ObservableObject {
  static let shared = DonationManager()

  @Published private(set) var products: [Product] = []
  @Published private(set) var purchasedProductIDs = Set<String>()

  private let productIDs = [
    "net.ryuya_dev.net.mochilog.donation.small",
    "net.ryuya_dev.net.mochilog.donation.medium",
    "net.ryuya_dev.net.mochilog.donation.large",
  ]

  @Published private(set) var purchasesAvailable = false
  private var distributionTask: Task<Bool, Never>?
  private var updates: Task<Void, Never>? = nil

  /// Resolve once per process, never persist across installation sources.
  func checkDistribution() async -> Bool {
    if let distributionTask { return await distributionTask.value }
    let task = Task<Bool, Never> {
      #if DEBUG && targetEnvironment(simulator)
        if let source = ProcessInfo.processInfo.environment["MOCHI_TEST_DISTRIBUTOR"] {
          return source == "appStore" || source == "testFlight"
        }
      #endif
      #if canImport(MarketplaceKit) && !targetEnvironment(macCatalyst)
        // iPhone/iPad apps can run on macOS without MarketplaceKit being present.
        // The framework is weak-linked there, so calling it would jump to address 0.
        if ProcessInfo.processInfo.isiOSAppOnMac { return true }
        if #available(iOS 17.4, *) {
          do {
            switch try await AppDistributor.current {
            case .appStore, .testFlight, .other: return true
            case .marketplace: return false
            case .web: return false
            @unknown default: return false
            }
          } catch {
            // Never start a payment when the installation source is unknown.
            return false
          }
        }
      #endif
      return true
    }
    distributionTask = task
    let available = await task.value
    purchasesAvailable = available
    if !available { products = [] }
    return available
  }

  init() {
    updates = Task { [weak self] in
      guard let self, await self.checkDistribution() else { return }
      for await update in Transaction.updates {
        if case .verified(let transaction) = update {
          await transaction.finish()
          await updatePurchasedProducts()
        }
      }
    }
  }

  deinit {
    updates?.cancel()
  }

  @Published var isLoadingProducts = false
  @Published var loadErrorMessage: String?

  /// 商品情報を取得
  func fetchProducts() async {
    guard await checkDistribution() else { return }
    isLoadingProducts = true
    loadErrorMessage = nil
    defer { isLoadingProducts = false }
    do {
      let storeProducts = try await Product.products(for: productIDs)
      self.products = storeProducts.sorted(by: { $0.price < $1.price })
      if self.products.isEmpty {
        self.loadErrorMessage = L10n.string("purchase_error_message", table: "Settings")
      }
    } catch {
      self.loadErrorMessage = error.localizedDescription
      print("Failed to fetch products: \(error)")
    }
  }

  /// 購入処理
  func purchase(_ product: Product) async throws -> Bool {
    guard await checkDistribution() else { return false }
    let result = try await product.purchase()

    switch result {
    case .success(let verification):
      switch verification {
      case .verified(let transaction):
        await transaction.finish()
        await updatePurchasedProducts()
        return true
      case .unverified(_, let error):
        throw error
      }
    case .pending, .userCancelled:
      return false
    @unknown default:
      return false
    }
  }

  /// 購入済み商品の更新
  func updatePurchasedProducts() async {
    guard await checkDistribution() else { return }
    for await result in Transaction.currentEntitlements {
      if case .verified(let transaction) = result {
        purchasedProductIDs.insert(transaction.productID)
      }
    }
  }
}

/// 寄付画面
struct DonationView: View {
  @StateObject private var donationManager = DonationManager.shared
  @Environment(\.dismiss) private var dismiss
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  @State private var isPurchasing = false
  @State private var showingError = false
  @State private var showingThankYouFullScreen = false

  var body: some View {
    NavigationStack {
      List {
        Section {
          VStack(spacing: 16) {
            Image(systemName: "heart.fill")
              .font(.system(size: 60))
              .foregroundColor(.red)
              .padding(.top)

            Text(L10n.string("donation_description", table: "Settings"))
              .font(.body)
              .multilineTextAlignment(.center)
              .padding(.horizontal)
          }
          .frame(maxWidth: .infinity)
          .listRowBackground(Color.clear)
        }

        Section(L10n.string("donation_options", table: "Settings")) {
          if donationManager.isLoadingProducts {
            ProgressView()
              .frame(maxWidth: .infinity)
          } else if donationManager.products.isEmpty {
            VStack(spacing: 12) {
              Text(
                donationManager.loadErrorMessage
                  ?? L10n.string("purchase_error_message", table: "Settings")
              )
              .font(.footnote)
              .foregroundStyle(.secondary)
              .multilineTextAlignment(.center)
              Button(L10n.string("retry", table: "Common")) {
                Task { await donationManager.fetchProducts() }
              }
              .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
          } else {
            ForEach(donationManager.products) { product in
              Button {
                Task {
                  await purchase(product)
                }
              } label: {
                HStack {
                  VStack(alignment: .leading) {
                    Text(Self.localizedName(for: product))
                      .font(.headline)
                    Text(Self.localizedDescription(for: product))
                      .font(.caption)
                      .foregroundColor(.secondary)
                  }
                  Spacer()
                  Text(product.displayPrice)
                    .bold()
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.green.opacity(0.1))
                    .cornerRadius(8)
                }
              }
              .disabled(isPurchasing)
            }
          }
        }
      }
      .navigationTitle(L10n.string("donation_title", table: "Settings"))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(L10n.string("close", table: "Common")) {
            dismiss()
          }
        }
      }
      .task {
        guard await donationManager.checkDistribution() else {
          dismiss()
          return
        }
        await donationManager.fetchProducts()
      }
      .alert(L10n.string("error", table: "Common"), isPresented: $showingError) {
        Button(L10n.string("ok", table: "Common"), role: .cancel) {}
      } message: {
        Text(L10n.string("purchase_error_message", table: "Settings"))
      }
      .fullScreenCover(isPresented: compactThankYouBinding) {
        ThankYouFullScreenView {
          showingThankYouFullScreen = false
          dismiss()
        }
      }
      .sheet(isPresented: regularThankYouBinding) {
        ThankYouFullScreenView {
          showingThankYouFullScreen = false
          dismiss()
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
      }
      .overlay {
        if isPurchasing {
          ZStack {
            Color.black.opacity(0.2)
              .ignoresSafeArea()
            ProgressView()
              .padding()
              .background(.ultraThinMaterial)
              .cornerRadius(8)
          }
        }
      }
    }
  }

  // StoreKit localizes product metadata using the storefront/device language,
  // which can differ from MochiLog's in-app language selection.
  private static func localizedName(for product: Product) -> String {
    switch product.id {
    case "net.ryuya_dev.net.mochilog.donation.small":
      return L10n.string(
        "donation_product_coffee_name", defaultValue: "開発者にコーヒーを奢る", table: "Settings")
    case "net.ryuya_dev.net.mochilog.donation.medium":
      return L10n.string(
        "donation_product_lunch_name", defaultValue: "開発者にランチを奢る", table: "Settings")
    case "net.ryuya_dev.net.mochilog.donation.large":
      return L10n.string(
        "donation_product_dinner_name", defaultValue: "開発者にディナーを奢る", table: "Settings")
    default:
      return product.displayName
    }
  }

  private static func localizedDescription(for product: Product) -> String {
    switch product.id {
    case "net.ryuya_dev.net.mochilog.donation.small":
      return L10n.string(
        "donation_product_coffee_description", defaultValue: "カフェイン注入でバグを修正します。", table: "Settings")
    case "net.ryuya_dev.net.mochilog.donation.medium":
      return L10n.string(
        "donation_product_lunch_description", defaultValue: "お腹が空いてはコードが書けません。", table: "Settings")
    case "net.ryuya_dev.net.mochilog.donation.large":
      return L10n.string(
        "donation_product_dinner_description", defaultValue: "開発の励みになります！今夜はご馳走です。",
        table: "Settings")
    default:
      return product.description
    }
  }

  private func purchase(_ product: Product) async {
    isPurchasing = true
    defer { isPurchasing = false }

    do {
      let success = try await donationManager.purchase(product)
      if success {
        showingThankYouFullScreen = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 5.0) {
          if showingThankYouFullScreen {
            showingThankYouFullScreen = false
            dismiss()
          }
        }
      }
    } catch {
      showingError = true
    }
  }

  private var compactThankYouBinding: Binding<Bool> {
    Binding(
      get: { showingThankYouFullScreen && horizontalSizeClass != .regular },
      set: { newValue in
        showingThankYouFullScreen = newValue
      }
    )
  }

  private var regularThankYouBinding: Binding<Bool> {
    Binding(
      get: { showingThankYouFullScreen && horizontalSizeClass == .regular },
      set: { newValue in
        showingThankYouFullScreen = newValue
      }
    )
  }
}

private struct ThankYouFullScreenView: View {
  let onClose: () -> Void
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    ZStack {
      LinearGradient(
        colors: colorScheme == .dark
          ? [
            Color(red: 0.02, green: 0.18, blue: 0.16),
            Color(red: 0.03, green: 0.26, blue: 0.22),
            Color(red: 0.05, green: 0.34, blue: 0.27),
          ]
          : [
            Color(red: 0.00, green: 0.36, blue: 0.30),
            Color(red: 0.04, green: 0.62, blue: 0.47),
            Color(red: 0.10, green: 0.78, blue: 0.55),
          ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
      )
      .ignoresSafeArea()

      VStack(spacing: 20) {
        Spacer()

        ZStack {
          Circle()
            .fill(Color.white.opacity(0.18))
            .frame(width: 120, height: 120)
          Circle()
            .strokeBorder(Color.white.opacity(0.25), lineWidth: 1)
            .frame(width: 120, height: 120)
          Image(systemName: "heart.fill")
            .font(.system(size: 48, weight: .semibold))
            .foregroundStyle(.white)
        }
        .mochiShadow(color: Color.black.opacity(0.25), radius: 20, x: 0, y: 12)

        VStack(spacing: 8) {
          Text(L10n.string("donation_thanks_title", table: "Settings"))
            .font(.title2.bold())
            .foregroundColor(.white)
          Text(L10n.string("donation_thanks_message", table: "Settings"))
            .font(.body)
            .foregroundColor(.white.opacity(0.95))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 24)
        }

        Spacer()

        Button(action: onClose) {
          Text(L10n.string("close", table: "Common"))
            .font(.headline)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(colorScheme == .dark ? Color.white.opacity(0.9) : Color.white)
            .foregroundColor(
              colorScheme == .dark
                ? Color(red: 0.04, green: 0.32, blue: 0.26)
                : Color(red: 0.02, green: 0.55, blue: 0.42)
            )
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .mochiShadow(color: Color.black.opacity(0.18), radius: 10, x: 0, y: 6)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 28)
      }
    }
  }
}
