import Foundation

@main struct DistributionChannelSmoke {
    static func main() {
#if MACPAD_UPDATE_QA
        precondition(DistributionChannel.current == .updateQA)
        precondition(!DistributionChannel.isAppStore && !DistributionChannel.usesDirectDistribution)
#elseif MACPAD_APP_STORE
        precondition(DistributionChannel.current == .appStore)
        precondition(DistributionChannel.isAppStore && !DistributionChannel.usesDirectDistribution)
#elseif MACPAD_DIRECT
        precondition(DistributionChannel.current == .direct)
        precondition(!DistributionChannel.isAppStore && DistributionChannel.usesDirectDistribution)
#else
        precondition(DistributionChannel.current == .development)
        precondition(!DistributionChannel.isAppStore && !DistributionChannel.usesDirectDistribution)
#endif
        print("PASS free distribution channel configuration (\(DistributionChannel.current.rawValue))")
    }
}
