import Foundation
import IOUSBHost
import Testing
@testable import TethersnapKit

/// The transport's pure predicates: IOKit return codes arrive as `NSError`
/// codes that may or may not be sign-extended, and the macros do not import.
@Suite("USB transport predicates")
struct USBMTPTransportTests {
    private func candidate(number: Int, interfaceClass: Int) -> USBMTPTransport.InterfaceSummary {
        USBMTPTransport.InterfaceSummary(
            interfaceNumber: number, interfaceClass: interfaceClass, interfaceSubclass: 1, interfaceProtocol: 1,
            bulkInAddress: 0x81, bulkOutAddress: 0x02, interruptInAddress: nil
        )
    }

    @Test
    func `A still-image interface wins regardless of descriptor order`() throws {
        let vendor = candidate(number: 1, interfaceClass: 0xFF)
        let camera = candidate(number: 2, interfaceClass: 0x06)
        let device = USBMTPTransport.DeviceID(vendorID: 1, productID: 2, name: "Camera", kind: .camera)

        for candidates in [[vendor, camera], [camera, vendor]] {
            #expect(try USBMTPTransport.preferredInterface(in: candidates, for: device).interfaceNumber == 2)
            #expect(try USBMTPTransport.preferredInterface(in: candidates, for: .switch2).interfaceNumber == 2)
        }
    }

    @Test
    func `Only known device IDs allow a vendor interface and unrelated bulk pairs are never claimed`() throws {
        let storage = candidate(number: 0, interfaceClass: 0x08)
        let vendor = candidate(number: 1, interfaceClass: 0xFF)
        let unknown = USBMTPTransport.DeviceID(vendorID: 1, productID: 2, name: "Unlisted")

        #expect(try USBMTPTransport.preferredInterface(in: [storage, vendor], for: .switch1).interfaceNumber == 1)
        #expect(throws: MTPError.self) { try USBMTPTransport.preferredInterface(in: [storage, vendor], for: unknown) }
        #expect(throws: MTPError.self) { try USBMTPTransport.preferredInterface(in: [storage], for: .switch1) }
        #expect(throws: MTPError.self) { try USBMTPTransport.preferredInterface(in: [], for: unknown) }
    }

    private func ioReturn(_ code: UInt32, signExtended: Bool = false) -> NSError {
        let value = signExtended ? Int(Int32(bitPattern: code)) : Int(code)
        return NSError(domain: NSOSStatusErrorDomain, code: value)
    }

    @Test
    func `IOUSBHost stall code is recognized whether or not it arrives sign-extended`() {
        #expect(USBMTPTransport.isPipeStall(ioReturn(0xE000_5000)))
        #expect(USBMTPTransport.isPipeStall(ioReturn(0xE000_5000, signExtended: true)))
    }

    @Test
    func `Legacy IOUSBFamily stall codes are recognized`() {
        #expect(USBMTPTransport.isPipeStall(ioReturn(0xE000_404F)))
        #expect(USBMTPTransport.isPipeStall(ioReturn(0xE000_4007, signExtended: true)))
    }

    @Test
    func `Unrelated errors are not treated as stalls`() {
        #expect(!USBMTPTransport.isPipeStall(ioReturn(0xE000_4051)))
        #expect(!USBMTPTransport.isPipeStall(NSError(domain: NSCocoaErrorDomain, code: 0)))
    }

    @Test
    func `kIOReturnExclusiveAccess is recognized whether or not it arrives sign-extended`() {
        #expect(USBMTPTransport.isExclusiveAccess(ioReturn(0xE000_02C5)))
        #expect(USBMTPTransport.isExclusiveAccess(ioReturn(0xE000_02C5, signExtended: true)))
        #expect(!USBMTPTransport.isExclusiveAccess(ioReturn(0xE000_02C2))) // kIOReturnNotOpen
        #expect(!USBMTPTransport.isExclusiveAccess(ioReturn(0xE000_5000)))
        #expect(!USBMTPTransport.isExclusiveAccess(NSError(domain: NSCocoaErrorDomain, code: 0)))
    }

    @Test(arguments: [-536_870_199, Int(0xE000_02C9)])
    func `An exclusive owner explains the Switch 2 interface init failure on macOS 27`(code: Int) throws {
        var claim = USBMTPTransport.ClaimState(stage: "claiming interface 0")
        let error = NSError(domain: IOUSBHostErrorDomain, code: code)
        #expect(claim.nextInterfaceOptions(exclusiveOwner: nil) == [])

        claim.record(error, exclusiveOwner: "ptpcamerad")
        guard case let .deviceBusy(underlying) = claim.failure else {
            Issue.record("Expected a busy device")
            return
        }
        let cause = try #require(underlying) as NSError
        #expect(cause.domain == IOUSBHostErrorDomain)
        #expect(cause.code == code)
        #expect(claim.failure.localizedDescription == KitStrings.localized("error.device_busy"))
        #expect(TethersnapLog.describe(claim.failure).summary.contains("IOUSBHostErrorDomain \(code)"))
        #expect(claim.nextInterfaceOptions(exclusiveOwner: "ptpcamerad") == .deviceSeize)

        claim.record(error, exclusiveOwner: "ptpcamerad")
        for _ in 0 ..< 50 {
            #expect(claim.nextInterfaceOptions(exclusiveOwner: "ptpcamerad") == nil)
        }
        #expect(claim.nextInterfaceOptions(exclusiveOwner: nil) == [])
        claim.record(error, exclusiveOwner: nil)
        guard case .claimFailed = claim.failure else {
            Issue.record("The last attempt had no owner")
            return
        }
        #expect(claim.failure.localizedDescription.contains(KitStrings.localized("error.claim_retry_hint")))
    }

    @Test
    func `Uncorroborated or unrelated failures keep their stage and never request a release`() {
        let hostError = NSError(domain: IOUSBHostErrorDomain, code: -536_870_199)
        let otherCode = NSError(domain: IOUSBHostErrorDomain, code: Int(0xE000_02C2))
        let cases: [(NSError, String?)] = [(hostError, nil), (hostError, ""), (ioReturn(0xE000_02C9), "client"), (otherCode, "client")]
        for (error, owner) in cases {
            var claim = USBMTPTransport.ClaimState(stage: "opening the device")
            claim.record(error, exclusiveOwner: owner)
            #expect(claim.nextInterfaceOptions(exclusiveOwner: owner) == [])
            guard case let .claimFailed(stage, underlying) = claim.failure else {
                Issue.record("Expected an ordinary claim failure")
                continue
            }
            #expect(stage == "opening the device")
            #expect(underlying as NSError? === error)
            #expect(claim.failure.localizedDescription.contains(KitStrings.localized("error.claim_retry_hint")) == (error === hostError))
        }
    }

    @Test
    func `An explicit exclusive error needs no owner hint and a vanished interface clears a pending request`() {
        var claim = USBMTPTransport.ClaimState(stage: "claiming interface 0")
        claim.record(ioReturn(0xE000_02C5))
        guard case .deviceBusy = claim.failure else {
            Issue.record("Explicit exclusive access should always report busy")
            return
        }
        claim.record(nil)
        #expect(claim.nextInterfaceOptions(exclusiveOwner: nil) == [])
        guard case .claimFailed(_, nil) = claim.failure else {
            Issue.record("Expected a missing interface")
            return
        }
    }
}
