import SwiftUI

/// Opens the unlock screen; `feature` is the locked tool that asked for it.
struct UnlockPrompt: Identifiable {
    let id = UUID()
    let feature: String?
}

/// The 30-day free trial, the lifetime unlock and Restore. Opens when connecting is turned away
/// (trial not started or ended), from a locked tool (`feature` names it) or from the ⋯ menu.
/// App Review guideline 3.1.1: it says how long the trial is and that it ends without a charge.
struct UnlockView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var pro = AppUnlock.shared
    /// The locked tool that opened this, e.g. "Astro".
    var feature: String?

    private static let features: [(icon: String, title: String, detail: String)] = [
        ("camera.aperture", "Every brand, the whole remote",
         "Olympus, OM System, LUMIX, Nikon, Canon and Sony: live view, every exposure setting, the shutter, video, Bulb and Live Composite"),
        ("photo.on.rectangle", "Your card, on your phone", "Browse, save and auto-save, with geotags and Wi-Fi joining in one tap"),
        ("wand.and.stars", "One-tap setups",
         "Astro, Moon, Fireworks, Landscape, Action, Macro and Star trails set the whole exposure in one tap. Undo, and save your own"),
        ("timer", "Time-lapse", "Interval timer with day-to-night ramping"),
        ("square.stack.3d.down.right", "Bracketing and focus stacking", "Exposure brackets, and focus stacks on LUMIX, Nikon and Canon"),
        ("camera.filters", "Exposure tools", "ND filter calculator, expose to the right and the motion trigger"),
        ("square.grid.3x3.square", "High Res Shot helper", "On Olympus and OM System bodies that have it"),
        ("applewatch", "Apple Watch remote", "Live view, shutter and exposure on your wrist"),
        ("sparkle.magnifyingglass", "Scene suggestions that set things up", "Night sky to Astro, movement to 1/500 s, in one tap"),
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    header
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Self.features, id: \.title) { item in
                            HStack(alignment: .top, spacing: 12) {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 15, weight: .bold))
                                    .foregroundStyle(Theme.green)
                                    .frame(width: 22)
                                    .padding(.top, 3)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title).font(.system(size: 16, weight: .medium)).foregroundStyle(Theme.text)
                                    Text(item.detail).font(.footnote).foregroundStyle(Theme.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .padding(.vertical, 12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .hairRow()
                        }
                    }
                    Label("Nikon, Canon and Sony are in beta: so far tried only on test cameras, not real bodies. Use the free trial to check yours works before you buy.",
                          systemImage: "flask")
                        .font(.footnote)
                        .foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: 560, alignment: .leading)
                .frame(maxWidth: .infinity)
                .padding(20)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { actions }
            .background { AmbientBackground() }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                // 408: the mark and name on the left, Close on the right.
                ToolbarItem(placement: .topBarLeading) {
                    HStack(spacing: 8) {
                        ApertureMark().frame(width: 22, height: 22)
                        Text("Shutterlink").font(.system(size: 15, weight: .semibold))
                    }
                    .fixedSize()
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isHeader)
                }.sharedBackgroundVisibility(.hidden)
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close") { dismiss() }.foregroundStyle(Theme.text)
                }.sharedBackgroundVisibility(.hidden)
            }
        }
        .presentationBackground(Theme.background)
        .tint(Theme.accent)
        .task {
            if pro.products.isEmpty { await pro.loadProducts() }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let feature, !pro.isUnlocked {
                Text(pro.trialUsed ? "Your free trial has ended" : "\(feature) is part of Shutterlink")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.accent)
            }
            if !pro.isUnlocked && feature == nil && pro.trialUsed {
                Text("Your free trial has ended")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.accent)
            }
            SolidHeadline(headline, size: pro.isUnlocked && !pro.inTrial ? 72 : 48,
                          color: pro.isUnlocked && !pro.inTrial ? Theme.green : Theme.text)
            Text(pro.isUnlocked ? pro.statusText
                 : "\(AppUnlock.trialDays) days free, then one purchase for iPhone, iPad, Mac and Apple Watch. Yours to keep, no subscription.")
                .font(.subheadline)
                .foregroundStyle(Theme.secondary)
        }
        .padding(.top, 8)
    }

    private var headline: String {
        if pro.isUnlocked && !pro.inTrial { return "Shutterlink is\nunlocked" }
        if pro.inTrial { return "Enjoying\nthe trial?" }
        if pro.trialUsed { return "Keep shooting\nwith Shutterlink" }
        return "Try everything\nfree for \(AppUnlock.trialDays) days"
    }

    @ViewBuilder private var actions: some View {
        VStack(spacing: 10) {
            if let message = pro.message {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(Theme.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .transition(.blurReplace)
            }
            // Unlocked other than by a trial (bought, early user, TestFlight, a developer build): just Done.
            if pro.isUnlocked && !pro.inTrial {
                Button("Done") { dismiss() }
                    .buttonStyle(.accent)
            } else {
                if !pro.trialUsed {
                    Button {
                        Task {
                            await pro.startTrial()
                            if pro.isUnlocked { dismiss() }
                        }
                    } label: {
                        Text("Start \(AppUnlock.trialDays)-day free trial").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.accent)
                    .disabled(pro.busy || pro.products[AppUnlock.trialID] == nil)
                }
                let buy = Button {
                    Task {
                        await pro.buy()
                        if pro.purchased { dismiss() }
                    }
                } label: {
                    Text(pro.priceText.map { "Unlock for good · \($0)" } ?? "Unlock for good").frame(maxWidth: .infinity)
                }
                .disabled(pro.busy || pro.products[AppUnlock.unlockID] == nil)
                // The trial is the main button until it's used; then buying is.
                if pro.trialUsed {
                    buy.buttonStyle(.accent)
                } else {
                    buy.buttonStyle(.outline)
                }
                HStack {
                    Button("Restore purchase") { Task { await pro.restore() } }
                        .font(.system(size: 15))
                        .foregroundStyle(Theme.secondary)
                        .disabled(pro.busy)
                    Spacer()
                    if pro.busy { ProgressView() }
                }
                if pro.products.isEmpty {
                    Text("Prices load from the App Store.")
                        .font(.caption)
                        .foregroundStyle(Theme.tertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else if !pro.trialUsed {
                    Text("The \(AppUnlock.trialDays)-day trial is free. It isn't a subscription: it ends by itself and nothing is charged. After it, connecting to a camera needs the one-time unlock\(pro.priceText.map { " (\($0))" } ?? "").")
                        .font(.caption)
                        .foregroundStyle(Theme.tertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .frame(maxWidth: 600)
        .frame(maxWidth: .infinity)
        .background(Theme.background.ignoresSafeArea())
        .overlay(alignment: .top) { Hairline() }
        .animation(.smooth, value: pro.message)
    }
}
