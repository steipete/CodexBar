import AppKit
import CodexBarCore
import SwiftUI

extension StatusItemController {
    var selectedMenuProvider: ProviderInstanceID? {
        get { self.settings.selectedMenuProvider }
        set { self.settings.selectedMenuProvider = newValue }
    }

    var fallbackProvider: UsageProvider? {
        // A configured fleet-backed provider counts as real content, not an empty local installation.
        self.store.enabledProviders().isEmpty && self.menuBarEligibleProviders().isEmpty ? .codex : nil
    }
}

extension ProviderSwitcherSelection {
    var provider: UsageProvider? {
        self.instanceID?.firstPartyProvider
    }

    var instanceID: ProviderInstanceID? {
        switch self {
        case .overview: nil
        case let .provider(instanceID): instanceID
        }
    }
}

struct OverviewMenuCardRowView: View {
    static let showsSectionDividers = false

    let model: UsageMenuCardView.Model
    let storageText: String?
    let width: CGFloat
    var layout: MergedOverviewLayout = .detailed
    @Environment(\.menuItemHighlighted) private var isHighlighted

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if self.usesFullCard {
                UsageMenuCardView(model: self.model, width: self.width)
            } else {
                UsageMenuCardHeaderSectionView(
                    model: self.model,
                    showDivider: Self.showsSectionDividers,
                    width: self.width)
                if self.model.hasUsageContent {
                    UsageMenuCardUsageSectionView(
                        model: self.model,
                        layoutModel: self.model,
                        showBottomDivider: false,
                        bottomPadding: 6,
                        width: self.width,
                        showsSectionDividers: Self.showsSectionDividers,
                        compactMetrics: self.layout == .compact)
                }
            }
            if let storageText {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text("\(L("Storage")):")
                        .font(.footnote)
                        .foregroundStyle(MenuHighlightStyle.secondary(self.isHighlighted))
                    Text(storageText)
                        .font(.footnote)
                        .foregroundStyle(MenuHighlightStyle.secondary(self.isHighlighted))
                        .lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, UsageMenuCardLayout.horizontalPadding)
                .padding(.top, self.model.hasUsageContent ? 0 : 8)
                .padding(.bottom, 6)
                .frame(width: self.width, alignment: .leading)
            }
        }
        .frame(width: self.width, alignment: .leading)
    }

    var usesFullCard: Bool {
        self.layout == .compact && self.model.metrics.isEmpty
    }
}

struct TokenAccountMenuDisplay: Equatable {
    let provider: UsageProvider
    let accounts: [ProviderTokenAccount]
    let snapshots: [TokenAccountUsageSnapshot]
    let activeIndex: Int
    let layout: MultiAccountMenuLayout

    var showAll: Bool {
        self.layout == .stacked
    }

    var showSwitcher: Bool {
        self.layout == .segmented
    }

    static func == (lhs: TokenAccountMenuDisplay, rhs: TokenAccountMenuDisplay) -> Bool {
        lhs.provider == rhs.provider &&
            lhs.accounts.elementsEqual(rhs.accounts) {
                $0.id == $1.id && $0.label == $1.label && $0.externalIdentifier == $1.externalIdentifier &&
                    $0.usageScope == $1.usageScope && $0.organizationID == $1.organizationID &&
                    $0.workspaceID == $1.workspaceID
            } &&
            lhs.activeIndex == rhs.activeIndex &&
            lhs.layout == rhs.layout &&
            lhs.snapshots.elementsEqual(rhs.snapshots) {
                $0.id == $1.id && ($0.snapshot != nil) == ($1.snapshot != nil) &&
                    $0.snapshot?.primary == $1.snapshot?.primary &&
                    $0.snapshot?.secondary == $1.snapshot?.secondary &&
                    $0.error == $1.error && $0.sourceLabel == $1.sourceLabel
            }
    }
}

struct CodexAccountMenuDisplay: Equatable {
    let accounts: [CodexVisibleAccount]
    let snapshots: [CodexAccountUsageSnapshot]
    let activeVisibleAccountID: String?
    let layout: MultiAccountMenuLayout

    var showAll: Bool {
        self.layout == .stacked
    }

    var showSwitcher: Bool {
        self.layout == .segmented
    }

    var workspaceSections: [CodexAccountWorkspaceSection] {
        self.accounts.codexWorkspaceSections()
    }

    var showsWorkspaceGroups: Bool {
        Set(self.workspaceSections.map(\.title)).count > 1
    }

    static func == (lhs: CodexAccountMenuDisplay, rhs: CodexAccountMenuDisplay) -> Bool {
        lhs.accounts == rhs.accounts &&
            lhs.activeVisibleAccountID == rhs.activeVisibleAccountID &&
            lhs.layout == rhs.layout &&
            lhs.snapshots.elementsEqual(rhs.snapshots) {
                $0.id == $1.id && ($0.snapshot != nil) == ($1.snapshot != nil) &&
                    $0.error == $1.error && $0.sourceLabel == $1.sourceLabel &&
                    $0.credits?.codexMonthlyCreditsUsed == $1.credits?.codexMonthlyCreditsUsed &&
                    $0.credits?.codexCreditLimit?.used == $1.credits?.codexCreditLimit?.used &&
                    $0.credits?.codexCreditLimit?.limit == $1.credits?.codexCreditLimit?.limit
            }
    }
}
