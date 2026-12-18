import Foundation
import Testing
@testable import Tarsier

struct AppNetworkTrafficTests {
    @Test func interfaceTotalsPreserveHighBitsAndMatchByName() {
        var wifi = ifmibdata()
        wifi.ifmd_name.0 = 101 // en0
        wifi.ifmd_name.1 = 110
        wifi.ifmd_name.2 = 48
        wifi.ifmd_data.ifi_ibytes = (106 << 30) + 700
        wifi.ifmd_data.ifi_obytes = (25 << 30) + 321
        var ethernet = wifi
        ethernet.ifmd_name.2 = 49
        ethernet.ifmd_data.ifi_ibytes = 123
        let counters = NetworkAndDiskCollector.linkCounters(from: [ifmibdata(), ethernet, wifi])
        #expect(counters.count == 2)
        #expect(counters["en0"]?.ifi_ibytes == wifi.ifmd_data.ifi_ibytes)
        #expect(counters["en0"]?.ifi_obytes == wifi.ifmd_data.ifi_obytes)
        #expect(counters["en1"]?.ifi_ibytes == 123)
    }
}
