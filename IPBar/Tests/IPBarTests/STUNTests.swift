import XCTest
@testable import IPBar

final class STUNTests: XCTestCase {
    let transaction: [UInt8] = Array(0..<12)

    func response(_ attributes: [UInt8]) -> Data {
        Data([1, 1, UInt8(attributes.count >> 8), UInt8(attributes.count & 255), 0x21, 0x12, 0xa4, 0x42] + transaction + attributes)
    }

    func testXORMappedIPv4() throws {
        let data = response([0, 0x20, 0, 8, 0, 1, 0x21, 0x12, 0xcb ^ 0x21, 0 ^ 0x12, 0x71 ^ 0xa4, 7 ^ 0x42])
        XCTAssertEqual(try STUNQuery.parse(data, transaction: transaction), "203.0.113.7")
    }

    func testMappedFallbackAndUnknownPaddedAttribute() throws {
        let data = response([0x80, 0x22, 0, 1, 65, 0, 0, 0, 0, 1, 0, 8, 0, 1, 0x1f, 0x90, 198, 51, 100, 9])
        XCTAssertEqual(try STUNQuery.parse(data, transaction: transaction), "198.51.100.9")
    }

    func testXORPreferredOverMapped() throws {
        let mapped: [UInt8] = [0, 1, 0, 8, 0, 1, 0, 0, 198, 51, 100, 9]
        let xor: [UInt8] = [0, 0x20, 0, 8, 0, 1, 0, 0, 203 ^ 0x21, 0 ^ 0x12, 113 ^ 0xa4, 7 ^ 0x42]
        XCTAssertEqual(try STUNQuery.parse(response(mapped + xor), transaction: transaction), "203.0.113.7")
    }

    func testXORMappedIPv6() throws {
        let ip: [UInt8] = [0x20, 1, 0x0d, 0xb8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]
        let mask: [UInt8] = [0x21, 0x12, 0xa4, 0x42] + transaction
        let encoded = zip(ip, mask).map { $0 ^ $1 }
        let data = response([0, 0x20, 0, 20, 0, 2, 0, 0] + encoded)
        XCTAssertEqual(try STUNQuery.parse(data, transaction: transaction), "2001:db8::1")
    }

    func testUnrelatedAndTruncatedPackets() throws {
        XCTAssertNil(try STUNQuery.parse(Data([1, 1]), transaction: transaction))
        let data = response([0, 1, 0, 8, 0, 1, 0, 0, 198, 51, 100, 9])
        XCTAssertNil(try STUNQuery.parse(data, transaction: [UInt8](repeating: 255, count: 12)))
        XCTAssertThrowsError(try STUNQuery.parse(data.dropLast(), transaction: transaction))
        XCTAssertThrowsError(try STUNQuery.parse(response([0, 0x20, 0, 8, 0, 1, 0, 0]), transaction: transaction))
    }

    func testErrorResponseIsNotTimeout() {
        var data = response([])
        data[0] = 1
        data[1] = 0x11
        XCTAssertThrowsError(try STUNQuery.parse(data, transaction: transaction))
    }

    @MainActor
    func testDNSVerdictsAndUnknownExit() throws {
        let model = IPBarModel()
        model.exitInfo = .success(ExitInfo(ip: "203.0.113.7", city: nil, region: nil, country: "SG", org: nil, timezone: nil))
        let sg = try JSONDecoder().decode(DNSRecord.self, from: Data(#"{"ip":"1.1.1.1","country":"sg","country_name":"Singapore","asn":13335,"type":"dns"}"#.utf8))
        model.dns = .success(DNSInfo(servers: [sg], observedExit: nil, resolvedCount: 5))
        XCTAssertEqual(model.dnsVerdict.level, .good)
        let us = try JSONDecoder().decode(DNSRecord.self, from: Data(#"{"ip":"8.8.8.8","country":"us","asn":"AS15169","type":"dns"}"#.utf8))
        model.dns = .success(DNSInfo(servers: [sg, us], observedExit: nil, resolvedCount: 5))
        XCTAssertTrue(model.dnsVerdict.isWarning)
        let cn = try JSONDecoder().decode(DNSRecord.self, from: Data(#"{"ip":"223.5.5.5","country":"cn","type":"dns"}"#.utf8))
        model.exitInfo = .failure("离线")
        model.dns = .success(DNSInfo(servers: [cn], observedExit: nil, resolvedCount: 5))
        XCTAssertTrue(model.dnsVerdict.isWarning)
        model.dns = .success(DNSInfo(servers: [sg], observedExit: nil, resolvedCount: 5))
        XCTAssertEqual(model.dnsVerdict.level, .unknown)
        XCTAssertEqual(model.udpVerdict(.address("203.0.113.7")).level, .unknown)
        XCTAssertEqual(model.udpVerdict(.timeout).level, .unknown)
    }
}
