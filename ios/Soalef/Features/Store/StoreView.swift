import SwiftUI
import StoreKit

struct StoreView: View {
    @Environment(StoreService.self) private var store
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var tab = 0

    var body: some View {
        @Bindable var store = store
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    GemBadge(count: session.priv.gems).scaleEffect(1.2).padding(.top, 8)
                    Picker("", selection: $tab) { Text("المجوهرات").tag(0); Text("Plus").tag(1) }.pickerStyle(.segmented)
                    if tab == 0 { gemsGrid } else { plusCard }
                    legal
                }
                .padding(Metrics.pad)
            }
            .background(Palette.background)
            .navigationTitle("المتجر").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("إغلاق") { dismiss() } }
                ToolbarItem(placement: .primaryAction) { Button("استرجاع") { Task { await store.restore() } } }
            }
            .overlay { if store.busy { ProgressView().controlSize(.large) } }
            .disabled(store.busy)
        }
        .task { await store.load() }
        .toast($store.message)
    }

    private var gemsGrid: some View {
        VStack(alignment: .leading, spacing: 12) {
            if session.priv.gems < 0 {
                Text("رصيدك سالب بسبب استرجاع عملية شراء سابقة.").font(.app(.footnote, .semibold)).foregroundStyle(Palette.danger)
            }
            Text("المجوهرات تستخدمها لفلاتر الجنس والدولة بالمطابقة.").font(.app(.subheadline)).foregroundStyle(Palette.secondary)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                ForEach(store.gems) { p in
                    Button { Task { await store.buy(p) } } label: {
                        VStack(spacing: 10) {
                            Image(systemName: "diamond.fill").font(.system(size: 28)).foregroundStyle(Palette.accentText)
                            Text(p.displayName).font(.app(.headline, .bold)).foregroundStyle(Palette.text)
                            Text(p.displayPrice).font(.app(.subheadline, .semibold)).foregroundStyle(Palette.onAccent)
                                .padding(.horizontal, 14).frame(height: 32).background(Palette.orange, in: Capsule())
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 20)
                        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var plusCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Image(systemName: "crown.fill").foregroundStyle(Palette.accentText)
                Text("سوالف Plus").font(.app(.title2, .bold))
            }
            ForEach(["٥٠٠ مجوهرة كل شهر", "فلاتر الجنس والدولة مجاناً", "شارة Plus بملفك"], id: \.self) { f in
                Label(f, systemImage: "checkmark.circle.fill").font(.app(.body)).foregroundStyle(Palette.text)
                    .symbolRenderingMode(.palette)
            }
            if session.priv.isPlus {
                Text("مشترك لحد \(session.priv.plusUntil!.dateValue().formatted(date: .abbreviated, time: .omitted))")
                    .font(.app(.subheadline, .semibold)).foregroundStyle(Palette.accentText)
                if session.priv.canClaimPlusGems {
                    Button("استلم ٥٠٠ مجوهرة هذا الشهر") {
                        Task {
                            do { try await API.call("claimPlusGems"); store.message = "انضافت ٥٠٠ مجوهرة 💎" }
                            catch { store.message = error.localizedDescription }
                        }
                    }
                    .buttonStyle(PrimaryButtonStyle())
                }
                Button("إدارة الاشتراك") {
                    Task { if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene { try? await AppStore.showManageSubscriptions(in: scene) } }
                }
                .buttonStyle(SecondaryButtonStyle())
            } else {
                ForEach(store.plans) { plan in
                    Button { Task { await store.buy(plan) } } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(plan.displayName).font(.app(.headline, .semibold))
                                if let period = plan.subscription?.subscriptionPeriod {
                                    Text("يتجدد تلقائياً كل \(period.unit == .year ? "سنة" : "شهر")").font(.app(.caption)).opacity(0.75)
                                }
                            }
                            Spacer()
                            Text(plan.displayPrice).font(.app(.headline, .bold))
                        }
                        .foregroundStyle(Palette.onAccent).padding(.horizontal, 18).frame(minHeight: 64)
                        .background(Palette.orange, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(20).background(Palette.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    /// Required by App Store guideline 3.1.2 for auto-renewing subscriptions.
    private var legal: some View {
        VStack(spacing: 8) {
            Text("الاشتراك يتجدد تلقائياً بنفس السعر إلا إذا ألغيته قبل ٢٤ ساعة من نهاية المدة. ينخصم المبلغ من حساب Apple ID، وتگدر تدير أو تلغي اشتراكك من إعدادات حسابك بالـ App Store. المجوهرات غير قابلة للاسترجاع أو التحويل لفلوس.")
                .font(.app(.caption)).foregroundStyle(Palette.secondary).multilineTextAlignment(.center)
            HStack(spacing: 16) {
                Link("شروط الاستخدام", destination: Links.terms)
                Link("سياسة الخصوصية", destination: Links.privacy)
            }
            .font(.app(.caption, .semibold)).tint(Palette.accentText)
        }
    }
}
