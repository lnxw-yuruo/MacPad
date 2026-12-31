import Foundation

#if MACPAD_UPDATE_QA && (MACPAD_DIRECT || MACPAD_APP_STORE)
#error("Update QA and distribution flags are mutually exclusive")
#endif

#if MACPAD_APP_STORE && MACPAD_DIRECT
#error("App Store and direct distribution flags are mutually exclusive")
#endif

enum DistributionChannel: String, Equatable {
    case development
    case direct
    case appStore = "app-store"
    case updateQA = "update-qa"

    static var current: DistributionChannel {
#if MACPAD_UPDATE_QA
        return .updateQA
#elseif MACPAD_APP_STORE
        return .appStore
#elseif MACPAD_DIRECT
        return .direct
#else
        return .development
#endif
    }

    static var usesDirectDistribution: Bool { current == .direct }
    static var isAppStore: Bool { current == .appStore }
}
